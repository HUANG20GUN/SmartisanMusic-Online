import SwiftUI

/// 全部在线歌曲（每日推荐 + 我喜欢 + 云盘 + 自建歌单去重合并），支持搜索过滤与排序。
struct SongsView: View {
    @ObservedObject private var store = OnlineStore.shared
    @ObservedObject private var player = PlayerEngine.shared
    @State private var keyword = ""
    @State private var alphabetical = false

    var body: some View {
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
                            player.play(songs: songs, startIndex: index, fallbackCoverURL: "")
                            NotificationCenter.default.post(name: .openPlayerRequested, object: nil)
                        }
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .background(Color.clear)
        .onAppear {
            if store.loggedIn && store.snapshot.updatedAt == .distantPast {
                store.syncAll()
            }
        }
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

/// 播放列表页：每日推荐 / 我喜欢 / 云盘 / 自建歌单，点进去看歌曲。
struct PlaylistsView: View {
    @ObservedObject private var store = OnlineStore.shared
    @ObservedObject private var player = PlayerEngine.shared
    @State private var opened: Entry?

    struct Entry: Identifiable, Hashable {
        var id: String
        var title: String
        var subtitle: String
        var coverURL: String
        var songs: [NetEaseSong]
    }

    var body: some View {
        VStack(spacing: 0) {
            SmartisanNavigationBar(
                title: opened?.title ?? "播放列表",
                showsBack: opened != nil,
                onBack: { opened = nil }
            )
            if let opened {
                songList(opened.songs)
            } else {
                List {
                    ForEach(entries) { entry in
                        Button {
                            self.opened = entry
                        } label: {
                            HStack(spacing: 12) {
                                CoverView(url: entry.coverURL, size: 52)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(entry.title)
                                        .font(.system(size: 16))
                                        .foregroundColor(Color(uiColor: Smartisan.primaryText))
                                    Text(entry.subtitle)
                                        .font(.system(size: 12))
                                        .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12))
                                    .foregroundColor(Color(uiColor: Smartisan.divider))
                            }
                            .frame(height: 68)
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .background(Color.clear)
    }

    private var entries: [Entry] {
        var list: [Entry] = [
            Entry(id: "daily", title: "每日推荐", subtitle: "\(store.snapshot.daily.count) 首", coverURL: "", songs: store.snapshot.daily),
            Entry(id: "liked", title: "我喜欢的音乐", subtitle: "\(store.snapshot.liked.count) 首", coverURL: "", songs: store.snapshot.liked),
            Entry(id: "cloud", title: "我的音乐云盘", subtitle: "\(store.snapshot.cloud.count) 首", coverURL: "", songs: store.snapshot.cloud),
        ]
        for playlist in store.snapshot.createdPlaylists {
            list.append(
                Entry(
                    id: "playlist-\(playlist.id)",
                    title: playlist.name,
                    subtitle: "\(store.songs(in: playlist).count) 首",
                    coverURL: playlist.coverURL,
                    songs: store.songs(in: playlist)
                )
            )
        }
        return list
    }

    private func songList(_ songs: [NetEaseSong]) -> some View {
        Group {
            if songs.isEmpty {
                Text("这个列表还没有同步到歌曲")
                    .font(.system(size: 13))
                    .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                        SongRow(song: song, isCurrent: player.currentSong?.id == song.id) {
                            player.play(songs: songs, startIndex: index, fallbackCoverURL: "")
                            NotificationCenter.default.post(name: .openPlayerRequested, object: nil)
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
}
