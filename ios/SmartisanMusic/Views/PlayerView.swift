import SwiftUI
import UIKit

/// 播放页：纸纹底、黑胶盘 + 金属唱针、搓碟手势、锤子红细线进度、原版拟物按键、歌词页。
/// 版式照安卓播放页：顶部歌名/歌手 + 时间进度条，中部大黑胶，底部控制排 + 音量条。
struct PlayerView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var player = PlayerEngine.shared
    @ObservedObject private var store = OnlineStore.shared
    @ObservedObject private var settings = PlaybackSettings.shared

    @State private var showLyrics = false
    @State private var showQueue = false

    // 盘面旋转：按时间戳连续计算，由 TimelineView(.animation) 逐帧驱动
    @State private var rotationBase: Double = 0
    @State private var rotationAnchor: Date = Date()
    @State private var rotationRunning = false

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

    // 轻点 / 拖动 分流
    @State private var pressStartPoint: CGPoint?
    @State private var pressStartAt: Date?
    @State private var scratchActive = false

    // 进度拖动
    @State private var progressDragging = false
    @State private var progressDragValue: Double = 0

    /// 照安卓：1° = 5ms（ScratchCycleDurationMs 1800 / DiscRotationDegrees 360）
    private let msPerDegree: Double = 1800.0 / 360.0
    /// 照安卓 ScratchPlaybackVelocityDegreesPerSecond = 360 * 1000 / 15500
    private let playbackVelocity: Double = 360.0 * 1000.0 / 15500.0
    private let minMotionDegrees: Double = 0.18
    private let maxAngleStep: Double = 54
    private let maxVelocity: Double = 1000
    private let flingMinVelocity: Double = 160
    private let flingFrameDivisor: Double = 1700
    /// 轻点判据：位移 ≤ 8pt 且按住 < 0.35s 视为「点」（切歌词），否则算搓碟
    private let tapMaxDistance: CGFloat = 8
    private let tapMaxDuration: TimeInterval = 0.35

    var body: some View {
        ZStack {
            PaperBackground()
            VStack(spacing: 0) {
                header
                progressRow
                    .padding(.horizontal, 22)
                    .padding(.bottom, 8)
                Hairline()
                if showLyrics {
                    lyricsArea
                } else {
                    turntableArea
                }
                controls
                    .padding(.bottom, 4)
                volumeBar
                    .padding(.horizontal, 26)
                    .padding(.top, 14)
                    .padding(.bottom, 6)
            }
        }
        .onAppear {
            rotationAnchor = Date()
            rotationRunning = player.isPlaying
        }
        .onChange(of: player.isPlaying) { playing in
            let now = Date()
            if playing {
                rotationAnchor = now
                rotationRunning = true
            } else {
                rotationBase = discAngle(at: now)
                rotationRunning = false
            }
        }
        .onDisappear {
            flingTask?.cancel()
            ScratchAudioEngine.shared.stop()
        }
        .sheet(isPresented: $showQueue) { queueSheet }
    }

    // MARK: - 顶栏（歌名/歌手居中，照安卓）

    private var header: some View {
        HStack(spacing: 0) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundColor(Color(uiColor: Smartisan.primaryText))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer(minLength: 0)

            VStack(spacing: 3) {
                Text(player.currentSong?.name ?? "未在播放")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundColor(Color(uiColor: Smartisan.primaryText))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(player.currentSong?.artist ?? "")
                    .font(.system(size: 11))
                    .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                    .lineLimit(1)
            }
            .frame(maxWidth: 200)

            Spacer(minLength: 0)

            if let song = player.currentSong {
                let liked = store.isFavorite(song.id)
                SkeuomorphicPressButton(
                    normalName: liked ? "playing_btn_favorite_cancel" : "playing_btn_favorite_add",
                    downName: liked ? "playing_btn_favorite_cancel_down" : "playing_btn_favorite_add_down",
                    fallbackSymbol: liked ? "heart.fill" : "heart",
                    size: 26
                ) {
                    store.toggleFavorite(songId: song.id)
                }
                .frame(width: 36, height: 44)
                .fixedSize()
            }

            Button { showQueue = true } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: 17))
                    .foregroundColor(Color(uiColor: Smartisan.primaryText))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 2)
        .frame(height: 54)
    }

    // MARK: - 时间 + 进度（顶部，照安卓）

    private var displayPositionMs: Int {
        if progressDragging { return Int(progressDragValue) }
        if let previewMs { return previewMs }
        return player.positionMs
    }

    private var currentProgress: Double {
        let duration = Double(max(player.durationMs, 1))
        return min(max(Double(displayPositionMs) / duration, 0), 1)
    }

    private var progressRow: some View {
        HStack(spacing: 8) {
            Text(timeText(displayPositionMs))
                .font(.system(size: 11))
                .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                .frame(width: 40, alignment: .leading)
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
            .frame(height: 24)
            Text(timeText(player.durationMs))
                .font(.system(size: 11))
                .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                .frame(width: 40, alignment: .trailing)
        }
    }

    // MARK: - 盘面区

    private var turntableArea: some View {
        GeometryReader { proxy in
            let diameter = min(proxy.size.width - 56, proxy.size.height * 0.74)
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                ZStack(alignment: .topTrailing) {
                    turntable(diameter: diameter)
                    needle(diameter: diameter)
                }
                .frame(width: diameter, height: diameter)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func discAngle(at date: Date) -> Double {
        guard rotationRunning else { return rotationBase }
        let dt = date.timeIntervalSince(rotationAnchor)
        return (rotationBase + dt * playbackVelocity).truncatingRemainder(dividingBy: 360)
    }

    private func turntable(diameter: CGFloat) -> some View {
        ZStack {
            Group {
                if let base = Smartisan.image("playing_lp") {
                    Image(uiImage: base)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    Circle().fill(Color(white: 0.12))
                }
            }
            .frame(width: diameter, height: diameter)

            TimelineView(.animation) { context in
                CircularCover(url: coverURL, size: diameter * 0.56)
                    .rotationEffect(.degrees(discAngle(at: context.date) + manualOffset))
                    .clipShape(Circle())
                    .shadow(color: .black.opacity(0.22), radius: 4, y: 2)
            }
            .frame(width: diameter * 0.56, height: diameter * 0.56)
        }
        .frame(width: diameter, height: diameter)
        .contentShape(Circle())
        .gesture(scratchGesture(diameter: diameter))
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

    // MARK: - 搓碟 / 轻点手势

    private func scratchGesture(diameter: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in handleDrag(location: value.location, diameter: diameter) }
            .onEnded { _ in endDrag() }
    }

    private func handleDrag(location: CGPoint, diameter: CGFloat) {
        let now = Date()
        if pressStartPoint == nil {
            pressStartPoint = location
            pressStartAt = now
        }
        guard let start = pressStartPoint else { return }

        if !scratchActive {
            let moved = hypot(location.x - start.x, location.y - start.y)
            guard moved > tapMaxDistance else { return }
            scratchActive = true
            beginScratch(location: location, diameter: diameter, now: now)
            return
        }
        continueScratch(location: location, diameter: diameter, now: now)
    }

    private func beginScratch(location: CGPoint, diameter: CGFloat, now: Date) {
        guard let song = player.currentSong else { return }
        let center = diameter / 2
        let dx = location.x - center
        let dy = location.y - center
        let distance = (dx * dx + dy * dy).squareRoot()
        guard distance > diameter * 0.06 else { return }

        dragAnchorAngle = atan2(dy, dx) * 180 / .pi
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
    }

    private func continueScratch(location: CGPoint, diameter: CGFloat, now: Date) {
        guard player.currentSong != nil, let anchor = dragAnchorAngle else { return }
        let center = diameter / 2
        let angle = atan2(location.y - center, location.x - center) * 180 / .pi

        guard settings.scratchEnabled else {
            // 关掉搓碟：盘只转，不动进度、不出声
            var deltaOff = angle - anchor
            if deltaOff > 180 { deltaOff -= 360 }
            if deltaOff < -180 { deltaOff += 360 }
            dragAnchorAngle = angle
            manualOffset += deltaOff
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
            if !player.isPlaying { player.resumeAfterScratch() }
            throttleSeek(target: target, now: now)
        }
    }

    private func endDrag() {
        let duration = Date().timeIntervalSince(pressStartAt ?? Date())
        let finishedTap = !scratchActive
        pressStartPoint = nil
        pressStartAt = nil

        guard !finishedTap else {
            if duration <= tapMaxDuration {
                withAnimation(.easeInOut(duration: 0.22)) { showLyrics = true }
            }
            return
        }
        scratchActive = false
        endScratch()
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
        // 把这次拖出来的角度并进基准角，避免落定时盘面回跳
        rotationBase = (rotationBase + manualOffset).truncatingRemainder(dividingBy: 360)
        if rotationBase < 0 { rotationBase += 360 }
        rotationAnchor = Date()
        manualOffset = 0
        ScratchAudioEngine.shared.stop()
        if resume { player.resumeAfterScratch() }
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
                player.repeatMode = player.repeatMode == .shuffle ? .sequential : .shuffle
            } label: {
                shuffleIcon.frame(width: 46, height: 46)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 4)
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
                if let image = Smartisan.image("btn_cycle_off") {
                    Image(uiImage: image.withRenderingMode(.alwaysOriginal)).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Image(systemName: "repeat").foregroundColor(Color(uiColor: Smartisan.secondaryText))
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

    private var shuffleIcon: some View {
        Group {
            if let image = Smartisan.image(player.repeatMode == .shuffle ? "btn_shuffle_on" : "btn_shuffle_off") {
                Image(uiImage: image.withRenderingMode(.alwaysOriginal)).resizable().aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "shuffle")
                    .foregroundColor(Color(uiColor: player.repeatMode == .shuffle ? Smartisan.playbackRed : Smartisan.secondaryText))
            }
        }
        .frame(width: 24, height: 24)
    }

    // MARK: - 音量条（照安卓底部那条）

    private var volumeBar: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let knobW: CGFloat = 13
            let knobH: CGFloat = 24
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color(uiColor: Smartisan.divider).opacity(0.55))
                    .frame(height: 4)
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color(white: 0.45))
                    .frame(width: max(0, (width - knobW) * CGFloat(player.volume)), height: 4)
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.white)
                    .overlay(
                        RoundedRectangle(cornerRadius: 3)
                            .stroke(Color(uiColor: Smartisan.divider), lineWidth: 0.5)
                    )
                    .frame(width: knobW, height: knobH)
                    .shadow(color: .black.opacity(0.16), radius: 2, y: 1)
                    .offset(x: max(0, min(width - knobW, (width - knobW) * CGFloat(player.volume) - knobW / 2 + knobW / 2)))
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let v = min(max((value.location.x - knobW / 2) / max(width - knobW, 1), 0), 1)
                        player.volume = Float(v)
                    }
            )
        }
        .frame(height: 34)
    }

    // MARK: - 歌词区（点一下回盘面）

    private var lyricsArea: some View {
        VStack(spacing: 0) {
            LyricsView(player: player, positionMs: displayPositionMs)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(alignment: .top) {
            if let mask = Smartisan.image("mask_playing_lyric") {
                Image(uiImage: mask)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .opacity(0.32)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.22)) { showLyrics = false }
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
                        .listRowBackground(Color.clear)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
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

// MARK: - 歌词（当前行垂直居中，上下渐隐）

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
                GeometryReader { proxy in
                    let current = player.lyrics.currentIndex(at: positionMs)
                    ScrollViewReader { scroller in
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(alignment: .leading, spacing: 20) {
                                Color.clear.frame(height: max(proxy.size.height * 0.5 - 34, 0))
                                ForEach(player.lyrics.lines) { line in
                                    lineView(line, isCurrent: line.id == current)
                                        .id(line.id)
                                }
                                Color.clear.frame(height: max(proxy.size.height * 0.5 - 34, 0))
                            }
                            .padding(.horizontal, 28)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0),
                                    .init(color: .black, location: 0.16),
                                    .init(color: .black, location: 0.84),
                                    .init(color: .clear, location: 1)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .onAppear {
                            scroller.scrollTo(current, anchor: .center)
                        }
                        .onChange(of: current) { value in
                            withAnimation(.easeInOut(duration: 0.3)) {
                                scroller.scrollTo(value, anchor: .center)
                            }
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
                    .font(.system(size: 17, weight: .medium))
            } else {
                Text(line.text)
                    .font(.system(size: isCurrent ? 17 : 15, weight: isCurrent ? .medium : .regular))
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
