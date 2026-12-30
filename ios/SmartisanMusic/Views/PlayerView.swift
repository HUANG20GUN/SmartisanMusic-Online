import SwiftUI
import UIKit

/// 播放页：照安卓 `PlaybackScreen.kt` / `PlaybackTurntableStage.kt` 的比例排布。
/// 顶栏歌名歌手居中 → 凹槽进度条（已播 / -剩余）→ 大黑胶（盘径≈屏宽、封面 0.375、金属轴心）
/// → 金属唱针（宽 73.3/360、高 310/360 盘径，绕枢轴 48/73.3、28/310 转）→ 控制排 → 凹槽音量条。
struct PlayerView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var player = PlayerEngine.shared
    @ObservedObject private var store = OnlineStore.shared
    @ObservedObject private var settings = PlaybackSettings.shared

    @State private var showLyrics = false
    @State private var showQueue = false
    @State private var showPlaylistPicker = false
    @State private var pickerSong: NetEaseSong?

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

    // 照安卓常量
    private let msPerDegree: Double = 1800.0 / 360.0
    private let playbackVelocity: Double = 360.0 * 1000.0 / 15_500.0
    private let minMotionDegrees: Double = 0.18
    private let maxAngleStep: Double = 54
    private let maxVelocity: Double = 1000
    private let flingMinVelocity: Double = 160
    private let flingFrameDivisor: Double = 1700
    private let tapMaxDistance: CGFloat = 8
    private let tapMaxDuration: TimeInterval = 0.35
    /// 舞台高宽比 (356.5938 + 52) / 360
    private let stageHeightRatio: CGFloat = 408.5938 / 360
    /// 封面圆 / 盘径 = 405 / 1080
    private let coverRatio: CGFloat = 405.0 / 1080.0
    /// 轴心 / 盘径 = 62 / 1080
    private let axisRatio: CGFloat = 62.0 / 1080.0

    var body: some View {
        ZStack {
            PaperBackground()
            VStack(spacing: 0) {
                header
                progressRow
                    .padding(.horizontal, 14)
                    .padding(.top, 2)
                    .padding(.bottom, 6)
                if showLyrics {
                    lyricsArea
                } else {
                    turntableArea
                }
                controls
                    .padding(.bottom, 4)
                volumeBar
                    .padding(.horizontal, 26)
                    .padding(.top, 16)
                    .padding(.bottom, 6)
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 40)
                .onEnded { value in
                    // 只在页面上部下滑关闭，避免和盘面搓碟抢手势
                    let screenHeight = UIScreen.main.bounds.height
                    guard value.startLocation.y < screenHeight * 0.32 else { return }
                    if value.translation.height > 120, abs(value.translation.width) < 120 {
                        dismiss()
                    }
                }
        )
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
        .sheet(isPresented: $showPlaylistPicker) {
            if let song = pickerSong {
                PlaylistPickerView(song: song)
            }
        }
    }

    // MARK: - 顶栏（歌名/歌手居中，照安卓）

    private var header: some View {
        ZStack {
            VStack(spacing: 3) {
                Text(player.currentSong?.name ?? "未在播放")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(Color(uiColor: Smartisan.primaryText))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(player.currentSong?.artist ?? "")
                    .font(.system(size: 11))
                    .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                    .lineLimit(1)
            }
            .padding(.horizontal, 64)

            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundColor(Color(uiColor: Smartisan.primaryText))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Spacer()
                Button { showQueue = true } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 17))
                        .foregroundColor(Color(uiColor: Smartisan.primaryText))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(height: 54)
    }

    // MARK: - 进度（凹槽轨道 + 白色圆滑块，右侧负剩余）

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
                .font(.system(size: 12))
                .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                .frame(width: 44, alignment: .leading)
            GrooveProgressBar(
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
            .frame(height: 20)
            Text("-" + timeText(max(player.durationMs - displayPositionMs, 0)))
                .font(.system(size: 12))
                .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                .frame(width: 50, alignment: .trailing)
        }
    }

    // MARK: - 盘面区

    private var turntableArea: some View {
        GeometryReader { proxy in
            let diameter = min(proxy.size.width, proxy.size.height / stageHeightRatio)
            VStack(spacing: 0) {
                ZStack(alignment: .topTrailing) {
                    turntable(diameter: diameter)
                    needle(diameter: diameter)
                }
                .overlay(alignment: .topLeading) {
                    moreButton(diameter: diameter)
                }
                .frame(width: diameter, height: diameter * 1070.0 / 1080.0)
                .frame(maxWidth: .infinity)
                .padding(.top, 16)
                Spacer(minLength: 0)
            }
        }
    }

    private func discAngle(at date: Date) -> Double {
        guard rotationRunning else { return rotationBase }
        let dt = date.timeIntervalSince(rotationAnchor)
        return (rotationBase + dt * playbackVelocity).truncatingRemainder(dividingBy: 360)
    }

    private func turntable(diameter: CGFloat) -> some View {
        ZStack {
            if let base = Smartisan.image("playing_lp") {
                Image(uiImage: base)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: diameter, height: diameter * 1070.0 / 1080.0)
            } else {
                Circle().fill(Color(white: 0.12))
            }

            TimelineView(.animation) { context in
                ZStack {
                    CircularCover(url: coverURL, size: diameter * coverRatio)
                        .rotationEffect(.degrees(discAngle(at: context.date) + manualOffset))
                        .shadow(color: .black.opacity(0.22), radius: 4, y: 2)
                    // 金属轴心，压在封面圆之上（照安卓 62/1080）
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Color(white: 0.62), Color(white: 0.30), Color(white: 0.55)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .overlay(Circle().stroke(Color.white.opacity(0.55), lineWidth: 0.8))
                        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                        .frame(width: diameter * axisRatio, height: diameter * axisRatio)
                }
            }
            .frame(width: diameter * coverRatio, height: diameter * coverRatio)
        }
        .frame(width: diameter, height: diameter * 1070.0 / 1080.0)
        .contentShape(Circle())
        .gesture(scratchGesture(diameter: diameter))
    }

    /// 盘面左上角的「更多」：红心 / 收藏到歌单 / 搓碟开关（照安卓 12dp、38dp 边距，按钮 31dp）
    private func moreButton(diameter: CGFloat) -> some View {
        Menu {
            if let song = player.currentSong {
                let liked = store.isFavorite(song.id)
                Button(liked ? "取消喜欢" : "喜欢") {
                    store.toggleFavorite(songId: song.id)
                }
                Button("收藏到歌单") {
                    pickerSong = song
                    showPlaylistPicker = true
                }
            }
            Toggle("搓碟", isOn: Binding(
                get: { settings.scratchEnabled },
                set: { settings.scratchEnabled = $0 }
            ))
        } label: {
            Group {
                if let image = Smartisan.image("more_btn") {
                    Image(uiImage: image.withRenderingMode(.alwaysOriginal))
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15))
                        .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                }
            }
            .frame(width: diameter * 31.0 / 360, height: diameter * 31.0 / 360)
            .contentShape(Rectangle())
        }
        .offset(x: diameter * 12.0 / 360, y: diameter * 38.0 / 360)
    }

    private var needleAngle: Double {
        guard player.currentSong != nil else { return 0 }
        if previewMs != nil { return 12 + 22.3 * currentProgress }
        return player.positionMs > 0 || player.isPlaying ? 12 + 22.3 * currentProgress : 0
    }

    /// 唱针照安卓：整体宽 73.3/360、高 310/360 盘径，右距 2.5/360、上距 25.5/360，
    /// 绕枢轴 (48, 28) 旋转（占针框 48/73.3、28/310 处）。
    private func needle(diameter: CGFloat) -> some View {
        let w = diameter * 73.3 / 360
        let h = diameter * 310.0 / 360
        return ZStack(alignment: .top) {
            if let baseImage = Smartisan.image("needle_base") {
                Image(uiImage: baseImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: w * 0.62)
            }
            VStack(spacing: -h * 0.012) {
                if let top = Smartisan.image("needle_top") {
                    Image(uiImage: top)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: w * 0.56)
                }
                if let arm = Smartisan.image("needle_arm") {
                    Image(uiImage: arm)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: w * 0.30)
                }
            }
            .padding(.top, h * 0.06)
        }
        .frame(width: w, height: h, alignment: .top)
        .shadow(color: .black.opacity(0.22), radius: 6, x: 2, y: 4)
        .rotationEffect(.degrees(needleAngle), anchor: UnitPoint(x: 48.0 / 73.3, y: 28.0 / 310.0))
        .offset(x: -diameter * 2.5 / 360, y: diameter * 25.5 / 360)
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
        ScratchAudioEngine.shared.begin(positionMs: player.positionMs)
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
        let dtMs = dt * 1000
        velocity = min(max(delta / dt, -maxVelocity), maxVelocity)
        lastMoveAt = now
        manualOffset += delta

        let target = Int((Double(dragStartPosition) + manualOffset * msPerDegree).rounded())
            .clamped(0, max(player.durationMs, 1))
        if previewMs != target { previewMs = target }

        if ScratchAudioEngine.shared.mode == .pcm {
            // 播放头按手指位置走，速率照安卓公式（1800×|Δ|/(360×Δt)，上限 6 倍）
            ScratchAudioEngine.shared.update(positionMs: target, deltaAngleDegrees: delta, deltaTimeMs: dtMs)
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
                        if ScratchAudioEngine.shared.mode == .pcm {
                            ScratchAudioEngine.shared.update(
                                positionMs: target,
                                deltaAngleDegrees: deltaAngle,
                                deltaTimeMs: frameMs
                            )
                        }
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
                modeIcon.frame(width: 44, height: 44).contentShape(Rectangle())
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
                shuffleIcon.frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 4)
    }

    private var modeIcon: some View {
        Group {
            if player.repeatMode == .single, let image = Smartisan.image("btn_repeat_on") {
                Image(uiImage: image.withRenderingMode(.alwaysOriginal)).resizable().aspectRatio(contentMode: .fit)
            } else if let image = Smartisan.image("btn_cycle_off") {
                Image(uiImage: image.withRenderingMode(.alwaysOriginal)).resizable().aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "repeat")
                    .foregroundColor(Color(uiColor: Smartisan.secondaryText))
            }
        }
        .frame(width: 22, height: 22)
        .opacity(0.72)
    }

    private var shuffleIcon: some View {
        Group {
            if let image = Smartisan.image(player.repeatMode == .shuffle ? "btn_shuffle_on" : "btn_shuffle_off") {
                Image(uiImage: image.withRenderingMode(.alwaysOriginal)).resizable().aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "shuffle")
                    .foregroundColor(Color(uiColor: Smartisan.secondaryText))
            }
        }
        .frame(width: 22, height: 22)
        .opacity(player.repeatMode == .shuffle ? 1 : 0.72)
    }

    // MARK: - 音量条（凹槽 + 方形滑块）

    private var volumeBar: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let knobW: CGFloat = 13
            let knobH: CGFloat = 22
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(white: 0.902))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(Color(white: 0.84), lineWidth: 0.5)
                    )
                    .frame(height: 14)
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(white: 0.52))
                    .frame(width: max(0, (width - knobW - 10) * CGFloat(player.volume)), height: 4)
                    .padding(.leading, 5)
                RoundedRectangle(cornerRadius: 3)
                    .fill(
                        LinearGradient(colors: [Color.white, Color(white: 0.95)], startPoint: .top, endPoint: .bottom)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 3)
                            .stroke(Color(white: 0.80), lineWidth: 0.5)
                    )
                    .frame(width: knobW, height: knobH)
                    .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                    .offset(x: max(0, min(width - knobW, (width - knobW) * CGFloat(player.volume))))
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let v = min(max(value.location.x / max(width, 1), 0), 1)
                        player.volume = Float(v)
                    }
            )
        }
        .frame(height: 30)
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
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                        .listRowBackground(Color.clear)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .background { PaperBackground() }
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

// MARK: - 凹槽进度条（灰槽 + 深灰已播 + 白色圆滑块，拖动放大）

struct GrooveProgressBar: View {
    var progress: Double
    var onEditingChanged: (Bool) -> Void
    var onChanged: (Double) -> Void

    @State private var dragging = false

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let knob: CGFloat = dragging ? 15 : 11
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(white: 0.905))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(Color(white: 0.845), lineWidth: 0.5)
                    )
                    .frame(height: 14)
                Capsule()
                    .fill(Color(white: 0.45))
                    .frame(width: max(0, (width - 12) * progress), height: 3)
                    .padding(.leading, 6)
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().stroke(Color(white: 0.80), lineWidth: 0.6))
                    .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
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
