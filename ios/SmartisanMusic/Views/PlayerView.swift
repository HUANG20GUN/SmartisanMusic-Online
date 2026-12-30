import SwiftUI
import UIKit

/// 播放页：纸纹底、黑胶盘 + 金属唱针、搓碟手势、锤子红细线进度、原版拟物按键、歌词页。
struct PlayerView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var player = PlayerEngine.shared
    @ObservedObject private var store = OnlineStore.shared
    @ObservedObject private var settings = PlaybackSettings.shared

    @State private var showLyrics = false
    @State private var showQueue = false

    // 盘面
    @State private var autoRotation: Double = 0
    @State private var manualOffset: Double = 0
    @State private var dragAnchorAngle: Double?
    @State private var dragStartPosition: Int = 0
    @State private var lastSeekPosition: Int = 0
    @State private var lastSeekAt: Date = .distantPast
    @State private var lastMoveAt: Date = .distantPast
    @State private var velocity: Double = 0
    @State private var previewMs: Int?
    @State private var flingTask: Task<Void, Never>?
    @State private var wasPlayingBeforeScratch = false

    // 进度拖动
    @State private var progressDragging = false
    @State private var progressDragValue: Double = 0

    private let ticker = Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()

    /// 照安卓：1° = 5ms（ScratchCycleDurationMs 1800 / DiscRotationDegrees 360）
    private let msPerDegree: Double = 1800.0 / 360.0
    /// 照安卓 ScratchPlaybackVelocityDegreesPerSecond = 360 * 1000 / 15500
    private let playbackVelocity: Double = 360.0 * 1000.0 / 15500.0
    private let minMotionDegrees: Double = 0.18
    private let maxAngleStep: Double = 54
    private let maxVelocity: Double = 1000
    private let flingMinVelocity: Double = 160
    private let flingFrameDivisor: Double = 1700

    var body: some View {
        ZStack {
            PaperBackground()
            VStack(spacing: 0) {
                header
                if showLyrics {
                    lyricsArea
                } else {
                    coverArea
                }
            }
        }
        .onReceive(ticker) { _ in
            guard player.isPlaying, !showLyrics else { return }
            // 15.5 秒一圈，照安卓 PlaybackDiscCycleDurationMs
            autoRotation = (autoRotation + 360.0 * 0.05 / 15.5).truncatingRemainder(dividingBy: 360)
        }
        .onDisappear {
            flingTask?.cancel()
            ScratchAudioEngine.shared.stop()
        }
        .sheet(isPresented: $showQueue) { queueSheet }
    }

    // MARK: - 顶栏

    private var header: some View {
        HStack(spacing: 0) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(Color(uiColor: Smartisan.primaryText))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            Spacer()
            Text(showLyrics ? "歌词" : "正在播放")
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(Color(uiColor: Smartisan.primaryText))
            Spacer()
            Button { withAnimation(.easeInOut(duration: 0.2)) { showLyrics.toggle() } } label: {
                Text(showLyrics ? "封面" : "歌词")
                    .font(.system(size: 13))
                    .foregroundColor(Color(uiColor: Smartisan.accent))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            Button { showQueue = true } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: 16))
                    .foregroundColor(Color(uiColor: Smartisan.primaryText))
                    .frame(width: 38, height: 44)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
    }

    // MARK: - 盘面

    private var coverArea: some View {
        GeometryReader { proxy in
            let diameter = min(proxy.size.width - 80, proxy.size.height * 0.64)
            VStack(spacing: 0) {
                Spacer(minLength: 4)
                turntable(diameter: diameter)
                    .frame(width: diameter, height: diameter)

                songTitle
                    .padding(.top, 24)
                    .padding(.horizontal, 26)

                progressSection
                    .padding(.top, 16)
                    .padding(.horizontal, 22)

                controls
                    .padding(.top, 14)

                Spacer(minLength: 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func turntable(diameter: CGFloat) -> some View {
        ZStack(alignment: .topTrailing) {
            ZStack {
                if let base = Smartisan.image("playing_lp") {
                    Image(uiImage: base)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    Circle().fill(Color(white: 0.12))
                }
                CircularCover(url: coverURL, size: diameter * 0.56)
                    .rotationEffect(.degrees(autoRotation + manualOffset))
                    .clipShape(Circle())
                    .shadow(color: .black.opacity(0.22), radius: 4, y: 2)
            }
            .frame(width: diameter, height: diameter)
            .contentShape(Circle())
            .gesture(scratchGesture(diameter: diameter))

            needle(diameter: diameter)
        }
        .frame(width: diameter, height: diameter)
    }

    private var needleAngle: Double {
        guard player.currentSong != nil else { return 0 }
        if previewMs != nil { return 12 + 22.3 * currentProgress }
        return player.positionMs > 0 || player.isPlaying ? 12 + 22.3 * currentProgress : 0
    }

    private func needle(diameter: CGFloat) -> some View {
        let height = diameter * 0.94
        return ZStack(alignment: .top) {
            if let baseImage = Smartisan.image("needle_base") {
                Image(uiImage: baseImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: height * 0.28)
            }
            VStack(spacing: -height * 0.02) {
                if let top = Smartisan.image("needle_top") {
                    Image(uiImage: top)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: height * 0.19)
                }
                if let arm = Smartisan.image("needle_arm") {
                    Image(uiImage: arm)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: height * 0.32)
                }
            }
        }
        .frame(height: height)
        .shadow(color: .black.opacity(0.24), radius: 7, x: 3, y: 5)
        .rotationEffect(.degrees(needleAngle), anchor: .top)
        .offset(x: -diameter * 0.05, y: -diameter * 0.03)
        .allowsHitTesting(false)
    }

    // MARK: - 搓碟手势

    private func scratchGesture(diameter: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in handleScratch(location: value.location, diameter: diameter) }
            .onEnded { _ in endScratch() }
    }

    private func handleScratch(location: CGPoint, diameter: CGFloat) {
        guard let song = player.currentSong else { return }
        let center = diameter / 2
        let dx = location.x - center
        let dy = location.y - center
        let distance = (dx * dx + dy * dy).squareRoot()
        guard distance > diameter * 0.06 else { return }

        let now = Date()
        let angle = atan2(dy, dx) * 180 / .pi

        guard let anchor = dragAnchorAngle else {
            dragAnchorAngle = angle
            dragStartPosition = player.positionMs
            lastSeekPosition = player.positionMs
            lastSeekAt = now
            lastMoveAt = now
            velocity = 0
            previewMs = player.positionMs
            manualOffset = 0
            wasPlayingBeforeScratch = player.isPlaying
            guard settings.scratchEnabled else { return }
            ScratchAudioEngine.shared.warm(
                song: song,
                positionMs: player.positionMs,
                playURL: player.cachedAudioURL(for: song.id)
            )
            if wasPlayingBeforeScratch { player.pauseForScratch() }
            return
        }

        guard settings.scratchEnabled else {
            // 关掉搓碟：盘只转，不动进度、不出声
            autoRotation = (autoRotation + 0.4).truncatingRemainder(dividingBy: 360)
            dragAnchorAngle = angle
            return
        }

        var delta = angle - anchor
        if delta > 180 { delta -= 360 }
        if delta < -180 { delta += 360 }
        dragAnchorAngle = angle
        if abs(delta) > maxAngleStep { delta = delta > 0 ? maxAngleStep : -maxAngleStep }
        guard abs(delta) >= minMotionDegrees else { return }

        let dt = max(now.timeIntervalSince(lastMoveAt), 0.008)
        velocity = min(max(delta / dt, -maxVelocity), maxVelocity)
        lastMoveAt = now
        manualOffset += delta

        let target = Int((Double(dragStartPosition) + manualOffset * msPerDegree).rounded())
            .clamped(0, max(player.durationMs, 1))
        if previewMs != target { previewMs = target }

        let rate = Float(abs(velocity) / playbackVelocity)
        let direction = Float(delta > 0 ? 1 : -1)
        if ScratchAudioEngine.shared.mode == .pcm {
            ScratchAudioEngine.shared.update(direction: direction, rate: rate)
            throttleSeek(target: target, now: now)
        } else {
            // 引擎还在准备或已判定不可用：跳针式，小步长 seek + 保持播放出声
            if !player.isPlaying { player.resumeAfterScratch() }
            throttleSeek(target: target, now: now)
        }
    }

    private func throttleSeek(target: Int, now: Date) {
        let elapsed = now.timeIntervalSince(lastSeekAt)
        guard elapsed >= 0.12, abs(target - lastSeekPosition) > 40 else { return }
        lastSeekAt = now
        lastSeekPosition = target
        player.seek(to: target)
    }

    private func endScratch() {
        guard dragAnchorAngle != nil else { return }
        dragAnchorAngle = nil
        ScratchAudioEngine.shared.stop()
        flingTask?.cancel()

        let startPosition = previewMs ?? player.positionMs
        let releaseVelocity = min(max(velocity, -maxVelocity), maxVelocity)
        let resume = wasPlayingBeforeScratch
        velocity = 0

        guard settings.scratchEnabled, abs(releaseVelocity) >= flingMinVelocity else {
            settleScratch(position: startPosition, resume: resume)
            return
        }

        var durationMs = abs(releaseVelocity) * 1.5
        if releaseVelocity < 0 && resume { durationMs *= 1.2 }
        let keyframes: [Double] = releaseVelocity < 0
            ? (resume ? [releaseVelocity, releaseVelocity * 2 / 3, releaseVelocity / 3, 0, -releaseVelocity * 0.2] : [releaseVelocity, 0])
            : [releaseVelocity, playbackVelocity]

        flingTask = Task { @MainActor in
            var position = startPosition
            var elapsed: Double = 0
            var previousVelocity = keyframes.first ?? 0
            while !Task.isCancelled && elapsed < durationMs {
                try? await Task.sleep(nanoseconds: 16_000_000)
                if Task.isCancelled { return }
                let frameMs = 16.0
                elapsed += frameMs
                let currentVelocity = interpolateKeyframes(keyframes, elapsedMs: elapsed, durationMs: durationMs)
                let deltaAngle = ((previousVelocity + currentVelocity) * frameMs) / flingFrameDivisor
                previousVelocity = currentVelocity
                if abs(deltaAngle) >= minMotionDegrees {
                    manualOffset += deltaAngle
                    let target = Int((Double(position) + deltaAngle * msPerDegree).rounded())
                        .clamped(0, max(player.durationMs, 1))
                    if target != position {
                        position = target
                        previewMs = position
                        throttleSeek(target: position, now: Date())
                    }
                }
            }
            settleScratch(position: position, resume: resume)
        }
    }

    private func interpolateKeyframes(_ keyframes: [Double], elapsedMs: Double, durationMs: Double) -> Double {
        guard !keyframes.isEmpty else { return 0 }
        guard keyframes.count > 1, durationMs > 0 else { return keyframes.last ?? 0 }
        let fraction = min(max(elapsedMs / durationMs, 0), 1) * Double(keyframes.count - 1)
        let index = min(Int(fraction), keyframes.count - 2)
        let segment = fraction - Double(index)
        return keyframes[index] + (keyframes[index + 1] - keyframes[index]) * segment
    }

    private func settleScratch(position: Int, resume: Bool) {
        let target = position.clamped(0, max(player.durationMs, 1))
        player.seek(to: target)
        previewMs = nil
        manualOffset = 0
        ScratchAudioEngine.shared.stop()
        if resume { player.resumeAfterScratch() }
    }

    // MARK: - 歌名 / 红心

    private var songTitle: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text(player.currentSong?.name ?? "未在播放")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundColor(Color(uiColor: Smartisan.primaryText))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(player.currentSong?.artist ?? "")
                    .font(.system(size: 12))
                    .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let song = player.currentSong {
                let liked = store.isFavorite(song.id)
                SkeuomorphicPressButton(
                    normalName: liked ? "playing_btn_favorite_cancel" : "playing_btn_favorite_add",
                    downName: liked ? "playing_btn_favorite_cancel_down" : "playing_btn_favorite_add_down",
                    fallbackSymbol: liked ? "heart.fill" : "heart",
                    size: 30
                ) {
                    store.toggleFavorite(songId: song.id)
                }
                .fixedSize()
            }
        }
    }

    // MARK: - 进度

    private var displayPositionMs: Int {
        if progressDragging { return Int(progressDragValue) }
        if let previewMs { return previewMs }
        return player.positionMs
    }

    private var currentProgress: Double {
        let duration = Double(max(player.durationMs, 1))
        return min(max(Double(displayPositionMs) / duration, 0), 1)
    }

    private var progressSection: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                Text(timeText(displayPositionMs))
                    .font(.system(size: 10))
                    .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                    .frame(width: 38, alignment: .leading)
                SmartisanProgressBar(
                    progress: currentProgress,
                    onEditingChanged: { editing in
                        if editing {
                            progressDragging = true
                            progressDragValue = Double(displayPositionMs)
                        } else {
                            progressDragging = false
                            player.seek(to: Int(progressDragValue))
                        }
                    },
                    onChanged: { value in
                        progressDragValue = value * Double(max(player.durationMs, 1))
                    }
                )
                .frame(height: 26)
                Text(timeText(player.durationMs))
                    .font(.system(size: 10))
                    .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                    .frame(width: 38, alignment: .trailing)
            }
        }
    }

    // MARK: - 控制排

    private var controls: some View {
        HStack(spacing: 0) {
            Menu {
                Button("列表循环") { player.repeatMode = .sequential }
                Button("随机播放") { player.repeatMode = .shuffle }
                Button("单曲循环") { player.repeatMode = .single }
            } label: {
                modeIcon.frame(width: 46, height: 46)
            }

            Spacer(minLength: 0)

            SkeuomorphicPressButton(
                normalName: "btn_playing_prev",
                downName: "btn_playing_prev_down",
                fallbackSymbol: "backward.fill",
                size: 54
            ) { player.previous() }

            Spacer(minLength: 0)

            SkeuomorphicPressButton(
                normalName: player.isPlaying ? "btn_playing_pause" : "btn_playing_play",
                downName: player.isPlaying ? "btn_playing_pause_down" : "btn_playing_play_down",
                fallbackSymbol: player.isPlaying ? "pause.fill" : "play.fill",
                size: 76
            ) { player.togglePlayPause() }

            Spacer(minLength: 0)

            SkeuomorphicPressButton(
                normalName: "btn_playing_next",
                downName: "btn_playing_next_down",
                fallbackSymbol: "forward.fill",
                size: 54
            ) { player.next() }

            Spacer(minLength: 0)

            Button {
                withAnimation(.easeInOut(duration: 0.2)) { showLyrics.toggle() }
            } label: {
                Group {
                    if let lyric = Smartisan.image("more_icon_lyric") {
                        Image(uiImage: lyric.withRenderingMode(.alwaysOriginal))
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                    } else {
                        Image(systemName: "text.alignleft")
                            .font(.system(size: 16))
                            .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                    }
                }
                .frame(width: 24, height: 24)
                .frame(width: 46, height: 46)
                .opacity(showLyrics ? 1 : 0.7)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
    }

    private var modeIcon: some View {
        Group {
            switch player.repeatMode {
            case .sequential:
                if let image = Smartisan.image("btn_cycle_off") {
                    Image(uiImage: image.withRenderingMode(.alwaysOriginal)).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Image(systemName: "repeat").foregroundColor(Color(uiColor: Smartisan.secondaryText))
                }
            case .shuffle:
                if let image = Smartisan.image("btn_shuffle_on") {
                    Image(uiImage: image.withRenderingMode(.alwaysOriginal)).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Image(systemName: "shuffle").foregroundColor(Color(uiColor: Smartisan.playbackRed))
                }
            case .single:
                if let image = Smartisan.image("btn_repeat_on") {
                    Image(uiImage: image.withRenderingMode(.alwaysOriginal)).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Image(systemName: "repeat.1").foregroundColor(Color(uiColor: Smartisan.playbackRed))
                }
            }
        }
        .frame(width: 24, height: 24)
    }

    // MARK: - 歌词

    private var lyricsArea: some View {
        VStack(spacing: 0) {
            LyricsView(player: player, positionMs: player.positionMs)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            controls.padding(.vertical, 14)
        }
        .background(alignment: .top) {
            if let mask = Smartisan.image("mask_playing_lyric") {
                Image(uiImage: mask)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .opacity(0.45)
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: - 队列

    private var queueSheet: some View {
        VStack(spacing: 0) {
            SmartisanNavigationBar(title: "播放队列")
            if player.queue.isEmpty {
                Text("队列是空的")
                    .font(.system(size: 13))
                    .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(Array(player.queue.enumerated()), id: \.element.id) { index, song in
                        SongRow(song: song, isCurrent: index == player.currentIndex) {
                            player.play(at: index)
                        }
                        .listRowInsets(EdgeInsets())
                    }
                }
                .listStyle(.plain)
            }
        }
    }

    private var coverURL: String {
        guard let song = player.currentSong else { return "" }
        if !song.coverURL.isEmpty { return song.coverURL }
        return player.fallbackCover
    }

    private func timeText(_ ms: Int) -> String {
        let total = max(0, ms / 1000)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - 圆形封面

struct CircularCover: View {
    var url: String
    var size: CGFloat
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
            } else if let placeholder = Smartisan.image("playing_cover_lp") {
                Image(uiImage: placeholder).resizable().aspectRatio(contentMode: .fill)
            } else {
                Circle().fill(Color(white: 0.9))
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .task(id: url) {
            guard !url.isEmpty else { return }
            if let cached = ArtworkCache.shared.cachedImage(for: url) {
                image = cached
                return
            }
            image = await ArtworkCache.shared.image(for: url)
        }
    }
}

// MARK: - 锤子进度条（红细线 + 白色圆滑块，拖动放大）

struct SmartisanProgressBar: View {
    var progress: Double
    var onEditingChanged: (Bool) -> Void
    var onChanged: (Double) -> Void

    @State private var dragging = false

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let knob: CGFloat = dragging ? 16 : 10
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color(uiColor: Smartisan.divider).opacity(0.75))
                    .frame(height: 2)
                Capsule()
                    .fill(Color(uiColor: Smartisan.playbackRed))
                    .frame(width: max(0, width * progress), height: 2)
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().stroke(Color(uiColor: Smartisan.divider), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                    .frame(width: knob, height: knob)
                    .offset(x: max(0, min(width - knob, width * progress - knob / 2)))
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !dragging {
                            dragging = true
                            onEditingChanged(true)
                        }
                        onChanged(Double(min(max(value.location.x / width, 0), 1)))
                    }
                    .onEnded { _ in
                        dragging = false
                        onEditingChanged(false)
                    }
            )
        }
    }
}

// MARK: - 歌词

struct LyricsView: View {
    @ObservedObject var player: PlayerEngine
    var positionMs: Int

    var body: some View {
        Group {
            if player.currentSong == nil {
                placeholder("未在播放")
            } else if player.lyrics.isEmpty {
                placeholder("暂无歌词")
            } else {
                let current = player.lyrics.currentIndex(at: positionMs)
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 16) {
                            ForEach(player.lyrics.lines) { line in
                                lineView(line, isCurrent: line.id == current)
                                    .id(line.id)
                            }
                            Color.clear.frame(height: 40)
                        }
                        .padding(.horizontal, 30)
                        .padding(.top, 36)
                    }
                    .onChange(of: current) { value in
                        withAnimation(.easeInOut(duration: 0.25)) {
                            proxy.scrollTo(value, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 14))
            .foregroundColor(Color(uiColor: Smartisan.secondaryText))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func lineView(_ line: LyricLine, isCurrent: Bool) -> some View {
        let sung = isCurrent ? player.lyrics.sungCharacterCount(at: positionMs) : -1
        return Group {
            if isCurrent && sung >= 0 && sung <= line.text.count {
                let splitIndex = line.text.index(line.text.startIndex, offsetBy: sung)
                (Text(String(line.text[line.text.startIndex ..< splitIndex]))
                    .foregroundColor(Color(uiColor: Smartisan.playbackRed))
                    + Text(String(line.text[splitIndex...]))
                    .foregroundColor(Color(uiColor: Smartisan.primaryText)))
                    .font(.system(size: 16, weight: .medium))
            } else {
                Text(line.text)
                    .font(.system(size: isCurrent ? 16 : 15, weight: isCurrent ? .medium : .regular))
                    .foregroundColor(
                        isCurrent
                            ? Color(uiColor: Smartisan.primaryText)
                            : Color(uiColor: Smartisan.secondaryText)
                    )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .multilineTextAlignment(.leading)
    }
}

extension Int {
    func clamped(_ lower: Int, _ upper: Int) -> Int {
        Swift.min(Swift.max(self, lower), upper)
    }
}
