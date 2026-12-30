import AVFoundation
import CarPlay
import Combine
import MediaPlayer
import UIKit

/// 音质档位：默认极高；无损解析不到自动降极高。
enum AudioQuality: String, CaseIterable, Codable {
    case standard
    case exhigh
    case lossless

    var level: String {
        switch self {
        case .standard: return "standard"
        case .exhigh: return "exhigh"
        case .lossless: return "lossless"
        }
    }

    var title: String {
        switch self {
        case .standard: return "标准"
        case .exhigh: return "极高"
        case .lossless: return "无损"
        }
    }
}

/// 播放引擎：自己维护队列，只有真要播的那首才解析播放地址（地址约 20 分钟失效）。
@MainActor
final class PlayerEngine: ObservableObject {
    static let shared = PlayerEngine()

    @Published private(set) var queue: [NetEaseSong] = []
    /// 队列来源名（歌单名 / 每日推荐 / 搜索结果 …），播放列表页顶部显示
    @Published private(set) var queueTitle: String = ""
    @Published private(set) var currentIndex: Int = -1
    @Published private(set) var isPlaying = false
    @Published private(set) var positionMs: Int = 0
    @Published private(set) var durationMs: Int = 0
    @Published private(set) var lyrics: ParsedLyrics = .empty
    @Published var repeatMode: RepeatMode = .sequential
    @Published private(set) var statusText: String?
    @Published private(set) var isLoading = false
    /// 系统音量（底部音量条直接控制系统音量；AVPlayer.volume 固定 1.0 不参与音量）
    @Published private(set) var volume: Float = SystemVolume.shared.value
    /// 音质，切换后下一首生效
    @Published var quality: AudioQuality = .exhigh {
        didSet {
            UserDefaults.standard.set(quality.rawValue, forKey: "playback.quality")
            // 换档后已缓存的地址要重解析
            urlCache.removeAll()
        }
    }
    /// 定时关闭状态文案（nil 表示没开）
    @Published private(set) var sleepTimerText: String?

    /// 歌曲没有专辑封面时用它兜底（点歌单播放时是歌单封面）
    @Published private(set) var fallbackCover: String = ""

    private let player = AVPlayer()
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var failedObserver: NSObjectProtocol?
    private var urlCache: [Int64: (url: String, expires: Date)] = [:]
    private var prefetching = Set<Int64>()
    private var lyricsCache: [Int64: ParsedLyrics] = [:]
    private var artworkTask: Task<Void, Never>?
    /// 当前曲目的锁屏封面常驻（每次 updateNowPlaying 都带上，切歌才换）
    private var currentArtwork: UIImage?
    private var pendingResumeMs: Int = 0
    private var restoredSongId: Int64 = 0
    private var stopAfterCurrent = false
    private var sleepTask: Task<Void, Never>?
    private var volumeObserver: AnyCancellable?
    private var volumeDragging = false
    private var volumeIgnoreUntil: Date = .distantPast
    /// App 在前台时暂存 Now Playing（前台不显示灵动岛卡片），退到后台立刻还原
    private var appActive = false
    private var heldNowPlaying: [String: Any]?

    private var restoreURL: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("playback-state.json")
    }

    private struct RestoredState: Codable {
        var queue: [NetEaseSong]
        var index: Int
        var positionMs: Int
        var repeatMode: RepeatMode
        var queueTitle: String?
    }

    private init() {
        configureAudioSession()
        addObservers()
        player.volume = 1.0
        // 系统音量（侧边键 / 控制中心）变化 → 同步到播放页音量条
        volumeObserver = SystemVolume.shared.$value.sink { [weak self] value in
            Task { @MainActor in
                guard let self else { return }
                if self.volumeDragging { return }                      // 拖动期间滑块只跟手指
                if Date() < self.volumeIgnoreUntil,
                   abs(self.volume - value) < 0.2 { return }           // 吞掉自己设置后的量化回声
                guard abs(self.volume - value) > 0.001 else { return }
                self.volume = value
            }
        }
        appActive = UIApplication.shared.applicationState == .active
        observeAppActive()
        if let raw = UserDefaults.standard.string(forKey: "playback.quality"),
           let stored = AudioQuality(rawValue: raw) {
            quality = stored
        }
        restoreState()
    }

    var currentSong: NetEaseSong? {
        guard queue.indices.contains(currentIndex) else { return nil }
        return queue[currentIndex]
    }

    var hasQueue: Bool { !queue.isEmpty }

    // MARK: - 队列播放

    func play(
        songs: [NetEaseSong],
        startIndex: Int = 0,
        autoPlay: Bool = true,
        fallbackCoverURL: String = "",
        title: String = ""
    ) {
        guard !songs.isEmpty else { return }
        fallbackCover = fallbackCoverURL
        queue = songs
        queueTitle = title
        currentIndex = min(max(startIndex, 0), songs.count - 1)
        positionMs = 0
        pendingResumeMs = 0
        loadCurrent(autoPlay: autoPlay)
        persistState()
    }

    func togglePlayPause() {
        guard hasQueue else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
            updateNowPlaying()
        } else {
            if player.currentItem == nil {
                loadCurrent(autoPlay: true)
            } else {
                player.play()
                isPlaying = true
                updateNowPlaying()
            }
        }
    }

    func next(userInitiated: Bool = true) {
        guard !queue.isEmpty else { return }
        stopAfterCurrent = false
        if repeatMode == .shuffle, queue.count > 1 {
            var index = currentIndex
            while index == currentIndex { index = Int.random(in: 0 ..< queue.count) }
            currentIndex = index
        } else {
            currentIndex = (currentIndex + 1) % queue.count
        }
        loadCurrent(autoPlay: true)
    }

    func previous() {
        guard !queue.isEmpty else { return }
        if positionMs > 3000 {
            seek(to: 0)
            return
        }
        currentIndex = (currentIndex - 1 + queue.count) % queue.count
        loadCurrent(autoPlay: true)
    }

    func play(at index: Int) {
        guard queue.indices.contains(index) else { return }
        currentIndex = index
        loadCurrent(autoPlay: true)
    }

    func seek(to positionMs: Int) {
        let time = CMTime(value: CMTimeValue(max(0, positionMs)), timescale: 1000)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        self.positionMs = max(0, positionMs)
        updateNowPlaying()
    }

    /// 拖音量条 → 改系统音量。拖动期间值完全跟手指走（不等 KVO 回报），
    /// 系统音量本身是 16 级硬件档，KVO 回报是量化值，所以拖动期间必须屏蔽它。
    func setVolume(_ value: Float) {
        let clamped = min(max(value, 0), 1)
        volume = clamped
        SystemVolume.shared.set(clamped)
    }

    func beginVolumeDrag() {
        volumeDragging = true
    }

    /// 松手：滑块停在手指位置；随后 0.35 秒内吞掉自己这次设置造成的量化回声，不回跳。
    func endVolumeDrag() {
        volumeDragging = false
        volumeIgnoreUntil = Date().addingTimeInterval(0.35)
    }

    func cycleRepeatMode() {
        repeatMode = repeatMode.next
        persistState()
    }

    func clearStatus() {
        statusText = nil
    }

    // MARK: - 加载

    private func loadCurrent(autoPlay: Bool) {
        guard let song = currentSong else { return }
        isLoading = true
        statusText = nil
        let songId = song.id
        let index = currentIndex

        Task {
            let url = await resolveURL(songId: songId)
            guard currentIndex == index else { return }
            guard let url, let playURL = URL(string: url) else {
                isLoading = false
                if !NetEaseSession.shared.isLoggedIn {
                    statusText = "登录已过期，请到「在线音乐」重新登录后重试"
                } else if NetEaseAPI.lastRequestFailed {
                    statusText = "网络请求失败，正在跳下一首（可稍后重试）"
                } else {
                    statusText = "《\(song.name)》没有可播地址（版权或会员限制），已跳过"
                }
                skipToNextAfterFailure()
                return
            }
            let item = AVPlayerItem(url: playURL)
            player.replaceCurrentItem(with: item)
            durationMs = Int(song.durationMs)
            positionMs = 0
            observeFailure(for: item)
            isLoading = false
            // 冷启动恢复：回到上次听的位置（暂停状态）
            if pendingResumeMs > 0, songId == restoredSongId {
                let resume = pendingResumeMs
                pendingResumeMs = 0
                _ = await player.seek(
                    to: CMTime(value: CMTimeValue(resume), timescale: 1000),
                    toleranceBefore: .zero,
                    toleranceAfter: .zero
                )
                positionMs = resume
            }
            if autoPlay {
                player.play()
                isPlaying = true
            }
            updateNowPlaying()
            loadArtwork(for: song)
            loadLyrics(songId: songId)
            persistState()
        }
    }

    /// 整列都解析不出来时停住并提示，不要无限跳。
    private func skipToNextAfterFailure() {
        guard !queue.isEmpty else { return }
        let attempted = currentIndex
        var next = (currentIndex + 1) % queue.count
        var guardCount = 0
        while next == attempted, guardCount < queue.count {
            next = (next + 1) % queue.count
            guardCount += 1
        }
        if queue.count == 1 {
            isPlaying = false
            return
        }
        currentIndex = next
        loadCurrent(autoPlay: true)
    }

    /// 搓碟开始时按需解析地址（没有缓存就现解析一次）
    func audioURL(for songId: Int64) async -> String? {
        if let cached = urlCache[songId], cached.expires > Date() { return cached.url }
        return await resolveURL(songId: songId)
    }

    /// 搓碟按下时暂停，避免和搓碟音打架
    func pauseForScratch() {
        guard isPlaying else { return }
        player.pause()
        isPlaying = false
        updateNowPlaying()
    }

    func resumeAfterScratch() {
        guard player.currentItem != nil else { return }
        player.play()
        isPlaying = true
        updateNowPlaying()
    }

    /// 已缓存的播放地址（搓碟解码用，没有就让调用方自己解析）
    func cachedAudioURL(for songId: Int64) -> String? {
        if let cached = urlCache[songId], cached.expires > Date() { return cached.url }
        return nil
    }

    private func resolveURL(songId: Int64) async -> String? {
        if let song = queue.first(where: { $0.id == songId }), let path = song.localFilePath {
            return path.hasPrefix("file://") ? path : "file://" + path
        }
        if let cached = urlCache[songId], cached.expires > Date() {
            return cached.url
        }
        var map = await NetEaseAPI.songURLs([songId], level: quality.level)
        var url = map[songId]
        if url == nil, quality == .lossless {
            // 无损解析不到（没买/没版权）自动降极高，不然会无声
            map = await NetEaseAPI.songURLs([songId], level: AudioQuality.exhigh.level)
            url = map[songId]
            if url != nil { statusText = "无损不可用，已自动降为极高音质" }
        }
        guard let url else { return nil }
        urlCache[songId] = (url, Date().addingTimeInterval(8 * 60))
        return url
    }

    /// 过半就提前解析下一首，切歌/自动下一首不等网络（地址约 20 分钟过期，不提早太多）
    private func prefetchNextIfNeeded() {
        guard isPlaying, repeatMode != .single, queue.count > 1 else { return }
        guard durationMs > 20_000, positionMs * 100 / max(durationMs, 1) >= 55 else { return }
        let nextIndex = (currentIndex + 1) % queue.count
        let next = queue[nextIndex]
        if let path = next.localFilePath, !path.isEmpty { return }
        if let cached = urlCache[next.id], cached.expires > Date() { return }
        guard !prefetching.contains(next.id) else { return }
        prefetching.insert(next.id)
        Task {
            let map = await NetEaseAPI.songURLs([next.id], level: quality.level)
            if let url = map[next.id] {
                urlCache[next.id] = (url, Date().addingTimeInterval(8 * 60))
            }
            prefetching.remove(next.id)
        }
    }

    private func observeFailure(for item: AVPlayerItem) {
        if let failedObserver { NotificationCenter.default.removeObserver(failedObserver) }
        failedObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                // 重新解析一次地址重试，还失败就跳下一首
                if let song = self.currentSong {
                    self.urlCache[song.id] = nil
                    self.statusText = "播放中断，正在重试下一首"
                    self.next()
                }
            }
        }
    }

    // MARK: - 观察者

    private func addObservers() {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor in
                guard let self else { return }
                let ms = Int(CMTimeGetSeconds(time) * 1000)
                if ms >= 0 { self.positionMs = ms }
                if let itemDuration = self.player.currentItem?.duration,
                   itemDuration.isNumeric, CMTimeGetSeconds(itemDuration) > 0 {
                    self.durationMs = Int(CMTimeGetSeconds(itemDuration) * 1000)
                }
                self.updateNowPlaying()
                self.prefetchNextIfNeeded()
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.stopAfterCurrent {
                    self.stopAfterCurrent = false
                    self.player.pause()
                    self.isPlaying = false
                    self.sleepTimerText = nil
                    self.updateNowPlaying()
                    return
                }
                if self.repeatMode == .single {
                    self.seek(to: 0)
                    self.player.play()
                    self.isPlaying = true
                } else {
                    self.next()
                }
            }
        }
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [])
        try? session.setActive(true)

        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            Task { @MainActor in
                guard let self,
                      let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
                if type == .began {
                    self.isPlaying = false
                    self.updateNowPlaying()
                } else if let optionRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt,
                          AVAudioSession.InterruptionOptions(rawValue: optionRaw).contains(.shouldResume) {
                    self.player.play()
                    self.isPlaying = true
                    self.updateNowPlaying()
                }
            }
        }
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            Task { @MainActor in
                guard let self,
                      let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                      AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
                self.player.pause()
                self.isPlaying = false
                self.updateNowPlaying()
            }
        }
    }

    // MARK: - 定时关闭

    /// minutes < 0 表示「播完当前歌曲」
    func scheduleSleep(minutes: Int) {
        sleepTask?.cancel()
        sleepTask = nil
        stopAfterCurrent = false
        if minutes == 0 {
            sleepTimerText = nil
            return
        }
        if minutes < 0 {
            stopAfterCurrent = true
            sleepTimerText = "播完当前歌曲后暂停"
            return
        }
        sleepTimerText = "\(minutes) 分钟后暂停"
        sleepTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(minutes) * 60 * 1_000_000_000)
            guard !Task.isCancelled, let self else { return }
            await self.fadeOutAndPause()
        }
    }

    /// 到点淡出：只调 AVPlayer.volume（App 内乘数，12 步降到 0），暂停后恢复 1.0，
    /// 不动系统音量，避免和音量条打架。
    private func fadeOutAndPause() async {
        for step in stride(from: 1.0, through: 0.0, by: -1.0 / 12.0) {
            player.volume = Float(max(step, 0))
            try? await Task.sleep(nanoseconds: 60_000_000)
        }
        player.pause()
        player.volume = 1.0
        isPlaying = false
        sleepTimerText = nil
        sleepTask = nil
        updateNowPlaying()
    }

    // MARK: - 锁屏 / 控制中心

    private func setupRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            Task { @MainActor in
                if !self.isPlaying {
                    if self.player.currentItem == nil { self.loadCurrent(autoPlay: true) }
                    else { self.player.play(); self.isPlaying = true; self.updateNowPlaying() }
                }
            }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.player.pause()
                self?.isPlaying = false
                self?.updateNowPlaying()
            }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(to: Int(event.positionTime * 1000)) }
            return .success
        }
    }

    func updateNowPlaying() {
        guard let song = currentSong else {
            heldNowPlaying = nil
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.name,
            MPMediaItemPropertyArtist: song.artist,
            MPMediaItemPropertyAlbumTitle: song.album,
            MPMediaItemPropertyPlaybackDuration: Double(max(durationMs, Int(song.durationMs))) / 1000,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(positionMs) / 1000,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyIsLiveStream: false,
        ]
        if let artwork = currentArtwork {
            // 如实按原图像素报 boundsSize（歌曲封面实测 1080×1080），并按系统请求尺寸给图，
            // 系统才敢在锁屏把封面铺满；拿小图冒充大图系统就不给全屏。
            let pixelSize = CGSize(width: artwork.size.width * artwork.scale,
                                   height: artwork.size.height * artwork.scale)
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: pixelSize) { requested in
                ArtworkScaler.shared.image(artwork, fitting: requested)
            }
        }

        if appActive && !carPlayConnected {
            // App 在前台：不交给系统，灵动岛/锁屏卡片随前台收起；退后台立刻还原。
            // 接了 CarPlay 时不能按，否则车机的「正在播放」会空。
            heldNowPlaying = info
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }

        applyNowPlaying(info)
    }

    private var carPlayConnected: Bool {
        UIApplication.shared.connectedScenes.contains { $0 is CPTemplateApplicationScene }
    }

    /// 真正写系统「正在播放」：补状态字段并把 parent application 指回本机 Bundle ID。
    private func applyNowPlaying(_ info: [String: Any]) {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
        // 侧载重签名后「正在播放」的 parent application 常和真实 Bundle ID 不一致，
        // 点灵动岛/锁屏卡片就会进不去 App（YTMACE v0.2.1 同款修法）
        NowPlayingParent.apply()
    }

    /// 前台/后台切换：前台按住 Now Playing，退到后台立刻还原。
    private func observeAppActive() {
        let center = NotificationCenter.default
        center.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.appActive = true
                if self.currentSong != nil {
                    MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
                }
            }
        }
        center.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.appActive = false
                if let held = self.heldNowPlaying {
                    self.applyNowPlaying(held)
                } else {
                    self.updateNowPlaying()
                }
            }
        }
    }

    /// 锁屏封面优先级：歌曲封面 → fallbackCover（歌单封面）→ 默认黑胶图，保证不空白。
    /// 一律取原图（去掉 ?param= 缩略参数），云盘歌没有封面时走歌单封面/黑胶兜底。
    private func loadArtwork(for song: NetEaseSong) {
        artworkTask?.cancel()
        let rawPrimary = song.coverURL.isEmpty ? fallbackCover : song.coverURL
        let primary = CoverURLs.original(rawPrimary)
        // 先换成高清黑胶兜底，避免切歌瞬间锁屏还挂着上一首的封面
        currentArtwork = UIImage(named: "playing_lp")
        updateNowPlaying()
        if let cached = ArtworkCache.shared.cachedImage(for: primary), !cached.size.equalTo(.zero) {
            currentArtwork = cached
            updateNowPlaying()
            return
        }
        artworkTask = Task {
            var image: UIImage?
            if !primary.isEmpty {
                image = await ArtworkCache.shared.image(for: primary)
            }
            if image == nil, !song.coverURL.isEmpty {
                image = await ArtworkCache.shared.image(for: CoverURLs.original(song.coverURL))
            }
            guard currentSong?.id == song.id else { return }
            currentArtwork = image ?? UIImage(named: "playing_lp")
            // 异步加载完立刻补报给系统，锁屏全屏封面跟着换
            updateNowPlaying()
        }
    }

    // MARK: - 歌词

    func loadLyrics(songId: Int64) {
        if let cached = lyricsCache[songId] {
            lyrics = cached
            return
        }
        lyrics = .empty
        let currentName = currentSong?.name ?? ""
        let currentArtist = currentSong?.artist ?? ""
        Task {
            var raw = await NetEaseAPI.lyric(songId: songId)
            var parsed = LyricsParser.parse(raw)
            // 云盘/本地导入的曲目往往没有歌词 id：按歌名+歌手搜索一次，命中同名同歌手再取歌词
            if parsed.isEmpty, !currentName.isEmpty {
                let matches = await NetEaseAPI.searchSongs(currentName)
                let target = matches.first { song in
                    song.name.caseInsensitiveCompare(currentName) == .orderedSame
                        && (currentArtist.isEmpty
                            || song.artist.localizedCaseInsensitiveContains(currentArtist)
                            || currentArtist.localizedCaseInsensitiveContains(song.artist))
                } ?? matches.first { $0.name.caseInsensitiveCompare(currentName) == .orderedSame }
                if let target {
                    raw = await NetEaseAPI.lyric(songId: target.id)
                    parsed = LyricsParser.parse(raw)
                }
            }
            lyricsCache[songId] = parsed
            guard currentSong?.id == songId else { return }
            lyrics = parsed
        }
    }

    // MARK: - 状态持久化

    private func persistState() {
        let state = RestoredState(
            queue: Array(queue.prefix(200)),
            index: currentIndex,
            positionMs: positionMs,
            repeatMode: repeatMode,
            queueTitle: queueTitle
        )
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: restoreURL, options: .atomic)
    }

    /// 冷启动恢复队列与进度，但不自动出声。
    private func restoreState() {
        setupRemoteCommands()
        guard let data = try? Data(contentsOf: restoreURL),
              let state = try? JSONDecoder().decode(RestoredState.self, from: data),
              !state.queue.isEmpty else { return }
        queue = state.queue
        currentIndex = min(max(state.index, 0), state.queue.count - 1)
        repeatMode = state.repeatMode
        queueTitle = state.queueTitle ?? "上次播放"
        positionMs = state.positionMs
        pendingResumeMs = state.positionMs > 3000 ? state.positionMs : 0
        restoredSongId = state.queue[currentIndex].id
        durationMs = state.queue[currentIndex].durationMs > 0
            ? Int(state.queue[currentIndex].durationMs) : 0
        loadArtwork(for: state.queue[currentIndex])
        updateNowPlaying()
        loadLyrics(songId: state.queue[currentIndex].id)
    }
}

/// 封面缓存：内存 + 磁盘，主线程不联网。
final class ArtworkCache {
    static let shared = ArtworkCache()

    private let memory = NSCache<NSString, UIImage>()
    private let directory: URL

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        directory = caches.appendingPathComponent("online-artwork", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func removeAll() {
        memory.removeAllObjects()
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func cachedImage(for url: String) -> UIImage? {
        guard !url.isEmpty else { return nil }
        return memory.object(forKey: url as NSString)
    }

    func image(for url: String) async -> UIImage? {
        guard !url.isEmpty else { return nil }
        if let cached = memory.object(forKey: url as NSString) { return cached }
        let key = abs(url.hashValue)
        let file = directory.appendingPathComponent("\(key).img")
        if let data = try? Data(contentsOf: file), let image = UIImage(data: data) {
            memory.setObject(image, forKey: url as NSString)
            return image
        }
        guard let data = await NetEaseHTTP.shared.download(url, timeout: 8),
              let image = UIImage(data: data) else { return nil }
        memory.setObject(image, forKey: url as NSString)
        try? data.write(to: file, options: .atomic)
        return image
    }
}

/// 网易云图床的高清封面地址：剥掉已有的 `?param=` 缩略参数，直接拿原图。
/// 实测（2026-12-30）：歌曲封面原图 1080×1080，加 `?param=200y200` 会降到 200×200，
/// 所以锁屏要原图，不能带着缩略参数。
enum CoverURLs {
    static func original(_ raw: String) -> String {
        guard !raw.isEmpty, var comps = URLComponents(string: raw) else { return raw }
        guard var items = comps.queryItems, !items.isEmpty else { return raw }
        let kept = items.filter { $0.name != "param" }
        guard kept.count != items.count else { return raw }
        items = kept
        comps.queryItems = items.isEmpty ? nil : items
        return comps.string ?? raw
    }
}

/// 系统按需索取封面图：它要多大就给多大，小请求走缓存缩放，大请求（锁屏全屏）给原图。
final class ArtworkScaler {
    static let shared = ArtworkScaler()

    private let cache = NSCache<NSString, UIImage>()

    func image(_ base: UIImage, fitting size: CGSize) -> UIImage {
        let pixel = CGSize(width: base.size.width * base.scale, height: base.size.height * base.scale)
        let target = size.width > 1 && size.height > 1 ? size : pixel
        // 请求尺寸已经接近原图就直接给原图，不重画
        if target.width >= pixel.width * 0.9, target.height >= pixel.height * 0.9 {
            return base
        }
        let key = "\(ObjectIdentifier(base).hashValue)-\(Int(target.width))x\(Int(target.height))" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = false
        let rendered = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            base.draw(in: CGRect(origin: .zero, size: target))
        }
        cache.setObject(rendered, forKey: key)
        return rendered
    }
}
