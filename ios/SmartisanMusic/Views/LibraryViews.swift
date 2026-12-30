import SwiftUI

/// 全部在线歌曲（每日推荐 + 我喜欢 + 云盘 + 自建歌单去重合并），支持搜索过滤与排序。
struct SongsView: View {
    @ObservedObject private var store = OnlineStore.shared
    @ObservedObject private var player = PlayerEngine.shared
    @State private var keyword = ""
    @State private var alphabetical = false
    @State private var pickerSong: NetEaseSong?
    @State private var showPicker = false

    var body: some View {
        NavigationStack {
            page
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(isPresented: $showPicker) {
                    if let song = pickerSong { PlaylistPickerView(song: song) }
                }
        }
        .onAppear {
            if store.loggedIn && store.snapshot.updatedAt == .distantPast {
                store.syncAll()
            }
        }
    }

    private var page: some View {
        VStack(spacing: 0) {
            SmartisanNavigationBar(
                title: "歌曲",
                trailing: AnyView(
                    Button {
                        alphabetical.toggle()
                    } label: {
                        Text(alphabetical ? "A-Z" : "默认")
                            .font(.system(size: 13))
                            .foregroundColor(Color(uiColor: Smartisan.accent))
                            .frame(width: 52, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                )
            )

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14))
                    .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                TextField("按歌名或歌手过滤", text: $keyword)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                if !keyword.isEmpty {
                    Button {
                        keyword = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(Color(uiColor: Smartisan.divider))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .background(Color(red: 0.949, green: 0.941, blue: 0.918))

            if !store.loggedIn {
                emptyHint("先在「在线音乐」里登录网易云", systemImage: "person.crop.circle.badge.exclamationmark")
            } else if songs.isEmpty {
                emptyHint(store.syncing ? "正在同步歌曲…" : "还没有同步到歌曲，去在线音乐页下拉刷新", systemImage: "music.note")
            } else {
                List {
                    ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                        SongRow(song: song, isCurrent: player.currentSong?.id == song.id) {
                            player.play(
                                songs: songs,
                                startIndex: index,
                                fallbackCoverURL: "",
                                title: "全部歌曲"
                            )
                            NotificationCenter.default.post(name: .openPlayerRequested, object: nil)
                        }
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                        .listRowBackground(Color.clear)
                        .contextMenu {
                            Button("收藏到歌单") {
                                pickerSong = song
                                showPicker = true
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .background(Color.clear)
    }

    private var songs: [NetEaseSong] {
        var list = LocalMusicStore.loadSongs() + store.snapshot.allSongsDeduped
        let trimmed = keyword.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty {
            list = list.filter {
                $0.name.localizedCaseInsensitiveContains(trimmed) ||
                    $0.artist.localizedCaseInsensitiveContains(trimmed)
            }
        }
        if alphabetical {
            list.sort { $0.name.localizedCompare($1.name) == .orderedAscending }
        }
        return list
    }

    private func emptyHint(_ text: String, systemImage: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 34))
                .foregroundColor(Color(uiColor: Smartisan.divider))
            Text(text)
                .font(.system(size: 13))
                .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 播放列表页：直接呈现「当前播放队列」—— 在哪一列里点的歌，这里就是那一列。
/// 顶部显示来源名与歌曲数，当前播放行高亮并自动滚到可见位置。
struct PlaylistsView: View {
    @ObservedObject private var player = PlayerEngine.shared
    @State private var keyword = ""

    var body: some View {
        VStack(spacing: 0) {
            SmartisanNavigationBar(title: "播放列表")

            if player.queue.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 34))
                        .foregroundColor(Color(uiColor: Smartisan.divider))
                    Text("还没有播放歌曲，去在线音乐选一首")
                        .font(.system(size: 13))
                        .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 8) {
                    Text(player.queueTitle.isEmpty ? "当前播放" : player.queueTitle)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(Color(uiColor: Smartisan.primaryText))
                        .lineLimit(1)
                    Text("\(player.queue.count) 首")
                        .font(.system(size: 11))
                        .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                    Spacer(minLength: 0)
                    Text("正在播放 \(player.currentIndex + 1)")
                        .font(.system(size: 11))
                        .foregroundColor(Color(uiColor: Smartisan.accent))
                }
                .padding(.horizontal, 16)
                .frame(height: 36)

                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14))
                        .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                    TextField("在队列里过滤", text: $keyword)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14))
                    if !keyword.isEmpty {
                        Button { keyword = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(Color(uiColor: Smartisan.divider))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 38)
                .background(Color(red: 0.949, green: 0.941, blue: 0.918))

                ScrollViewReader { scroller in
                    List {
                        ForEach(Array(filtered.enumerated()), id: \.element.id) { index, song in
                            SongRow(song: song, isCurrent: song.id == player.currentSong?.id) {
                                if let real = player.queue.firstIndex(where: { $0.id == song.id }) {
                                    player.play(at: real)
                                    NotificationCenter.default.post(name: .openPlayerRequested, object: nil)
                                }
                            }
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                            .listRowBackground(Color.clear)
                            .id(song.id)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .onAppear {
                        if let id = player.currentSong?.id {
                            scroller.scrollTo(id, anchor: .center)
                        }
                    }
                    .onChange(of: player.currentIndex) { _ in
                        if let id = player.currentSong?.id {
                            withAnimation(.easeInOut(duration: 0.25)) {
                                scroller.scrollTo(id, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
        .background(Color.clear)
    }

    private var filtered: [NetEaseSong] {
        let trimmed = keyword.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return player.queue }
        return player.queue.filter {
            $0.name.localizedCaseInsensitiveContains(trimmed)
                || $0.artist.localizedCaseInsensitiveContains(trimmed)
        }
    }
}
