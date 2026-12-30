import SwiftUI

/// 播放页：黑胶唱盘、唱针、进度、控制、歌词、队列。
struct PlayerView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var player = PlayerEngine.shared
    @ObservedObject private var store = OnlineStore.shared
    @State private var showLyrics = false
    @State private var showQueue = false
    @State private var rotation: Double = 0
    @State private var dragging = false
    @State private var dragValue: Double = 0
    private let ticker = Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            header
            GeometryReader { proxy in
                let discSize = min(proxy.size.width - 72, proxy.size.height * 0.62)
                VStack(spacing: 14) {
                    if showLyrics {
                        LyricsView(player: player, positionMs: player.positionMs)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        turntable(discSize: discSize)
                        Spacer(minLength: 0)
                        songInfo
                        progressBar
                        controls
                        Spacer(minLength: 0)
                    }
                }
                .padding(.bottom, 8)
            }
        }
        .background(Color.white)
        .onReceive(ticker) { _ in
            guard player.isPlaying else { return }
            rotation = (rotation + 0.55).truncatingRemainder(dividingBy: 360)
        }
        .sheet(isPresented: $showQueue) {
            queueSheet
        }
    }

    private var header: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundColor(Color(uiColor: Smartisan.primaryText))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            Spacer()
            Text("正在播放")
                .font(.system(size: 14))
                .foregroundColor(Color(uiColor: Smartisan.secondaryText))
            Spacer()
            Button { showQueue = true } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: 16))
                    .foregroundColor(Color(uiColor: Smartisan.primaryText))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 4)
    }

    private func turntable(discSize: CGFloat) -> some View {
        ZStack(alignment: .top) {
            ZStack {
                if let base = Smartisan.image("playing_lp") {
                    Image(uiImage: base)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    Circle().fill(Color(white: 0.12))
                }
                if let song = player.currentSong {
                    CoverView(url: song.coverURL, size: discSize * 0.52, cornerRadius: discSize * 0.26)
                        .rotationEffect(.degrees(rotation))
                        .clipShape(Circle())
                }
            }
            .frame(width: discSize, height: discSize)

            if let needle = Smartisan.image("needle_shadow2") {
                Image(uiImage: needle)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(height: discSize * 0.42)
                    .offset(x: discSize * 0.30, y: -discSize * 0.04)
                    .rotationEffect(.degrees(player.isPlaying ? 8 : -6), anchor: .topTrailing)
                    .animation(.easeInOut(duration: 0.35), value: player.isPlaying)
            }
        }
    }

    private var songInfo: some View {
        VStack(spacing: 4) {
            Text(player.currentSong?.name ?? "未在播放")
                .font(.system(size: 19, weight: .medium))
                .foregroundColor(Color(uiColor: Smartisan.primaryText))
                .lineLimit(1)
            Text(player.currentSong?.artist ?? "")
                .font(.system(size: 13))
                .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                .lineLimit(1)
        }
        .padding(.horizontal, 32)
        .overlay(alignment: .trailing) {
            if let song = player.currentSong {
                Button { store.toggleFavorite(songId: song.id) } label: {
                    let liked = store.isFavorite(song.id)
                    Image(uiImage: Smartisan.image(liked ? "playing_btn_favorite_cancel" : "playing_btn_favorite_add")
                        ?? UIImage())
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                .padding(.trailing, 16)
            }
        }
    }

    private var progressBar: some View {
        VStack(spacing: 4) {
            Slider(
                value: Binding(
                    get: { dragging ? dragValue : Double(player.positionMs) },
                    set: { dragValue = $0 }
                ),
                in: 0 ... Double(max(player.durationMs, 1000)),
                onEditingChanged: { editing in
                    if editing {
                        dragging = true
                        dragValue = Double(player.positionMs)
                    } else {
                        dragging = false
                        player.seek(to: Int(dragValue))
                    }
                }
            )
            .tint(Color(uiColor: Smartisan.playbackRed))
            .padding(.horizontal, 24)
            HStack {
                Text(timeText(dragging ? Int(dragValue) : player.positionMs))
                Spacer()
                Text(timeText(player.durationMs))
            }
            .font(.system(size: 11))
            .foregroundColor(Color(uiColor: Smartisan.secondaryText))
            .padding(.horizontal, 28)
        }
    }

    private var controls: some View {
        HStack(spacing: 26) {
            Button { player.cycleRepeatMode() } label: {
                Image(systemName: player.repeatMode == .single ? "repeat.1" : "repeat")
                    .font(.system(size: 17))
                    .foregroundColor(
                        player.repeatMode == .sequential
                            ? Color(uiColor: Smartisan.secondaryText)
                            : Color(uiColor: Smartisan.playbackRed)
                    )
            }
            .buttonStyle(.plain)

            SkeuomorphicButton(imageName: "btn_playing_prev", fallbackSymbol: "backward.fill", size: 52) {
                player.previous()
            }
            SkeuomorphicButton(
                imageName: player.isPlaying ? "btn_playing_pause" : "btn_playing_play",
                fallbackSymbol: player.isPlaying ? "pause.fill" : "play.fill",
                size: 64
            ) {
                player.togglePlayPause()
            }
            SkeuomorphicButton(imageName: "btn_playing_next", fallbackSymbol: "forward.fill", size: 52) {
                player.next()
            }

            Button { showLyrics.toggle() } label: {
                Image(systemName: "text.alignleft")
                    .font(.system(size: 17))
                    .foregroundColor(
                        showLyrics ? Color(uiColor: Smartisan.playbackRed) : Color(uiColor: Smartisan.secondaryText)
                    )
            }
            .buttonStyle(.plain)
        }
    }

    private var queueSheet: some View {
        VStack(spacing: 0) {
            SmartisanNavigationBar(title: "播放队列", showsBack: false)
            if player.queue.isEmpty {
                Text("队列是空的").font(.system(size: 13))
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

    private func timeText(_ ms: Int) -> String {
        let total = max(0, ms / 1000)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// 歌词页：逐行滚动高亮，逐字歌词做行内高亮。
struct LyricsView: View {
    @ObservedObject var player: PlayerEngine
    var positionMs: Int

    var body: some View {
        Group {
            if player.lyrics.isEmpty {
                Text(player.currentSong == nil ? "未在播放" : "这首歌暂时没有歌词")
                    .font(.system(size: 13))
                    .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let current = player.lyrics.currentIndex(at: positionMs)
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(player.lyrics.lines) { line in
                                lineView(line, isCurrent: line.id == current)
                                    .id(line.id)
                            }
                        }
                        .padding(.horizontal, 28)
                        .padding(.vertical, 24)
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
