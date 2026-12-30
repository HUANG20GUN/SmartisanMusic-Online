import SwiftUI

/// 收藏到歌单：列出自建歌单（封面、名字、歌曲数），点一行就把歌加进去。
/// 接口走 weapi `playlist/manipulate/tracks`（op=add、pid、trackIds、imme）。
struct PlaylistPickerView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = OnlineStore.shared
    var song: NetEaseSong

    @State private var busyId: Int64?
    @State private var message: String?
    @State private var succeeded = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundColor(Color(uiColor: Smartisan.primaryText))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Spacer()
                Text("收藏到歌单")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(Color(uiColor: Smartisan.primaryText))
                Spacer()
                Color.clear.frame(width: 44, height: 44)
            }
            .padding(.horizontal, 16)
            .frame(height: 50)
            .overlay(alignment: .bottom) {
                Rectangle().fill(Color(uiColor: Smartisan.divider)).frame(height: 0.5)
            }

            Text("《\(song.name)》→ 选择歌单")
                .font(.system(size: 12))
                .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

            if let message {
                Text(message)
                    .font(.system(size: 13))
                    .foregroundColor(succeeded ? Color(uiColor: Smartisan.accent) : .red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }

            let playlists = store.snapshot.createdPlaylists
            if playlists.isEmpty {
                VStack(spacing: 8) {
                    Text("没有自建歌单")
                        .font(.system(size: 14))
                        .foregroundColor(Color(uiColor: Smartisan.primaryText))
                    Text("去网易云建一个歌单，回到这里下拉刷新即可")
                        .font(.system(size: 12))
                        .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(playlists) { playlist in
                        Button {
                            add(to: playlist)
                        } label: {
                            HStack(spacing: 12) {
                                CoverView(url: playlist.coverURL, size: 44)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(playlist.name)
                                        .font(.system(size: 16))
                                        .foregroundColor(Color(uiColor: Smartisan.primaryText))
                                        .lineLimit(1)
                                    Text("\(playlist.trackCount) 首")
                                        .font(.system(size: 11))
                                        .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                                }
                                Spacer(minLength: 0)
                                if busyId == playlist.id {
                                    ProgressView().scaleEffect(0.8)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                        .listRowBackground(Color.clear)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .background { PaperBackground() }
        .toolbar(.hidden, for: .navigationBar)
        .presentationDetents([.medium, .large])
    }

    private func add(to playlist: NetEasePlaylist) {
        guard busyId == nil else { return }
        busyId = playlist.id
        message = nil
        Task {
            let result = await NetEaseAPI.addTrack(playlistId: playlist.id, songId: song.id)
            busyId = nil
            if result.ok {
                succeeded = true
                message = "已加入《\(playlist.name)》"
                store.noteSongAdded(playlistId: playlist.id, song: song)
                try? await Task.sleep(nanoseconds: 900_000_000)
                dismiss()
            } else if result.alreadyThere {
                succeeded = true
                message = "已在歌单中"
            } else {
                succeeded = false
                message = result.message
            }
        }
    }
}
