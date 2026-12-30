import AVFoundation
import Combine
import MediaPlayer
import UIKit

/// 播放引擎：自己维护队列，只有真要播的那首才解析播放地址（地址约 20 分钟失效）。
@MainActor
final class PlayerEngine: ObservableObject {
    static let shared = PlayerEngine()

    @Published private(set) var queue: [NetEaseSong] = []
    @Published private(set) var currentIndex: Int = -1
    @Published private(set) var isPlaying = false
    @Published private(set) var positionMs: Int = 0
    @Published private(set) var durationMs: Int = 0
    @Published private(set) var lyrics: ParsedLyrics = .empty
    @Published var repeatMode: RepeatMode = .sequential
    @Published var statusText: String?
    @Published private(set) var isLoading = false
    /// 播放器音量（底部音量条用）
    @Published var volume: Float = 1.0 {
        didSet { player.volume = min(max(volume, 0), 1) }
    }

    /// 歌曲没有专辑封面时用它兜底（点歌单播放时是歌单封面）
    @Published private(set) var fallbackCover: String = ""

    private let player = AVPlayer()
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var failedObserver: NSObjectProtocol?
    private var urlCache: [Int64: (url: String, expires: Date)] = [:]
    private var lyricsCache: [Int64: ParsedLyrics] = [:]
    private var artworkTask: Task<Void, Never>?
    private var restoreURL: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("playback-state.json")
    }

    private struct RestoredState: Codable {
        var queue: [NetEaseSong]
        var index: Int
        var positionMs: Int
        var repeatMode: RepeatMode
    }

    private init() {
        configureAudioSession()
        addObservers()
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
        fallbackCoverURL: String = ""
    ) {
        guard !songs.isEmpty else { return }
        fallbackCover = fallbackCoverURL
        queue = songs
        currentIndex = min(max(startIndex, 0), songs.count - 1)
        positionMs = 0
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

    func cycleRepeatMode() {
        repeatMode = repeatMode.next
        persistState()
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
                statusText = "《\(song.name)》无法播放（版权或会员限制），已跳过"
                skipToNextAfterFailure()
                return
            }
            let item = AVPlayerItem(url: playURL)
            player.replaceCurrentItem(with: item)
            durationMs = Int(song.durationMs)
            positionMs = 0
            observeFailure(for: item)
            isLoading = false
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
            statusText = "整列歌曲都无法播放，可能是版权或会员限制"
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
        // 先解析当前这首，再顺手预热下一首
        let map = await NetEaseAPI.songURLs([songId])
        guard let url = map[songId] else { return nil }
        urlCache[songId] = (url, Date().addingTimeInterval(8 * 60))
        if queue.indices.contains(currentIndex + 1) {
            let nextId = queue[currentIndex + 1].id
            if urlCache[nextId] == nil {
                Task {
                    let nextMap = await NetEaseAPI.songURLs([nextId])
                    if let nextURL = nextMap[nextId] {
                        urlCache[nextId] = (nextURL, Date().addingTimeInterval(8 * 60))
                    }
                }
            }
        }
        return url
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
                    self.statusText = "播放中断，正在重试"
                    self.loadCurrent(autoPlay: true)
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
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.repeatMode == .single {
                    self.seek(to: 0)
                    self.player.play()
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
        ]
        if let artwork = ArtworkCache.shared.cachedImage(for: song.coverURL) {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: artwork.size) { _ in artwork }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func loadArtwork(for song: NetEaseSong) {
        artworkTask?.cancel()
        guard !song.coverURL.isEmpty else { return }
        artworkTask = Task {
            guard let image = await ArtworkCache.shared.image(for: song.coverURL) else { return }
            guard currentSong?.id == song.id else { return }
            var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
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
            repeatMode: repeatMode
        )
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: restoreURL, options: .atomic)
    }

    /// 冷启动恢复队列，但不要自动出声。
    private func restoreState() {
        setupRemoteCommands()
        guard let data = try? Data(contentsOf: restoreURL),
              let state = try? JSONDecoder().decode(RestoredState.self, from: data),
              !state.queue.isEmpty else { return }
        queue = state.queue
        currentIndex = min(max(state.index, 0), state.queue.count - 1)
        repeatMode = state.repeatMode
        positionMs = state.positionMs
        durationMs = queue[currentIndex].durationMs > 0
            ? Int(queue[currentIndex].durationMs) : 0
        updateNowPlaying()
        loadLyrics(songId: queue[currentIndex].id)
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
