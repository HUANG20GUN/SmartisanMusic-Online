import Foundation

/// 在线数据仓库：负责登录态校验、同步、红心，以及同步结果的本地持久化。
@MainActor
final class OnlineStore: ObservableObject {
    static let shared = OnlineStore()

    @Published var snapshot = OnlineLibrarySnapshot()
    @Published var loggedIn = false
    @Published var nickname = ""
    @Published var likedIds = Set<Int64>()
    @Published var syncing = false
    @Published var lastSyncedAt: Date?
    @Published var errorText: String?
    @Published var statusText: String?

    private var syncTask: Task<Void, Never>?

    private var storeURL: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("online-library.json")
    }

    private init() {
        loadLocal()
        loggedIn = NetEaseSession.shared.isLoggedIn
        nickname = NetEaseSession.shared.nickname
    }

    // MARK: - 本地存储

    func loadLocal() {
        guard let data = try? Data(contentsOf: storeURL) else { return }
        if let decoded = try? JSONDecoder().decode(OnlineLibrarySnapshot.self, from: data) {
            snapshot = decoded
            lastSyncedAt = decoded.updatedAt == .distantPast ? nil : decoded.updatedAt
        }
    }

    private func saveLocal() {
        snapshot.updatedAt = Date()
        lastSyncedAt = snapshot.updatedAt
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: storeURL, options: .atomic)
    }

    // MARK: - 会话

    /// 冷启动 / 回前台时校验登录态；过期则清登录态并提示。
    func checkSession(autoSync: Bool = true) {
        Task {
            guard NetEaseSession.shared.isLoggedIn else {
                loggedIn = false
                nickname = ""
                return
            }
            let ok = await NetEaseAPI.loginStatus()
            if !ok {
                NetEaseSession.shared.clearLogin()
                loggedIn = false
                nickname = ""
                errorText = "登录已过期，请重新扫码登录"
                return
            }
            await refreshIdentity()
            if autoSync { syncAll() }
        }
    }

    func refreshIdentity() async {
        if let account = await NetEaseAPI.fetchAccount() {
            NetEaseSession.shared.userId = account.userId
            NetEaseSession.shared.nickname = account.nickname
            nickname = account.nickname
        }
        loggedIn = NetEaseSession.shared.isLoggedIn
        if loggedIn {
            likedIds = await NetEaseAPI.likedIds()
        }
    }

    func logout() {
        NetEaseSession.shared.clearLogin()
        loggedIn = false
        nickname = ""
        likedIds = []
        // 退出登录保留已同步的歌单数据（离线仍可看列表），只清登录态
        statusText = "已退出登录，已同步的歌单数据保留在本机"
    }

    // MARK: - 同步

    func syncAll() {
        guard NetEaseSession.shared.isLoggedIn else { return }
        syncTask?.cancel()
        syncTask = Task {
            syncing = true
            defer { syncing = false }
            var next = snapshot

            let daily = await NetEaseAPI.dailySongs()
            if !daily.isEmpty || next.daily.isEmpty { next.daily = daily }

            if let playlists = try? await NetEaseAPI.myPlaylists(), !playlists.isEmpty {
                let liked = playlists.first { $0.isLiked }
                let created = playlists.filter { $0.isCreatedByMe && !$0.isLiked }
                if let liked {
                    next.likedPlaylistId = liked.id
                    let tracks = await NetEaseAPI.playlistTracks(playlistId: liked.id)
                    if !tracks.isEmpty || next.liked.isEmpty { next.liked = tracks }
                }
                next.createdPlaylists = created
                for playlist in created {
                    if Task.isCancelled { break }
                    let tracks = await NetEaseAPI.playlistTracks(playlistId: playlist.id)
                    // 同步失败（空）不清掉旧数据
                    if !tracks.isEmpty || next.playlistSongs[playlist.id] == nil {
                        next.playlistSongs[playlist.id] = tracks
                    }
                }
            }

            let cloud = await NetEaseAPI.cloudSongs()
            if !cloud.isEmpty || next.cloud.isEmpty { next.cloud = cloud }

            snapshot = next
            saveLocal()
            likedIds = await NetEaseAPI.likedIds()
            errorText = nil
        }
    }

    /// 二级歌单临时拉到曲目后写回本地缓存（不改变同步时间以外的结构）。
    func cacheTracks(playlistId: Int64, songs: [NetEaseSong]) {
        guard !songs.isEmpty else { return }
        snapshot.playlistSongs[playlistId] = songs
        saveLocal()
    }

    // MARK: - 红心

    /// 收藏到歌单成功后，本地把曲目与数量更新掉（不重新全量同步）
    func noteSongAdded(playlistId: Int64, song: NetEaseSong) {
        guard let index = snapshot.createdPlaylists.firstIndex(where: { $0.id == playlistId }) else { return }
        snapshot.createdPlaylists[index].trackCount += 1
        var songs = snapshot.playlistSongs[playlistId] ?? []
        if !songs.contains(where: { $0.id == song.id }) {
            songs.append(song)
        }
        snapshot.playlistSongs[playlistId] = songs
        saveLocal()
    }

    func isFavorite(_ songId: Int64) -> Bool { likedIds.contains(songId) }

    /// 先改 UI，接口失败回滚并提示。
    func toggleFavorite(songId: Int64) {
        guard songId > 0 else { return }
        let target = !likedIds.contains(songId)
        if target { likedIds.insert(songId) } else { likedIds.remove(songId) }
        Task {
            let ok = await NetEaseAPI.like(songId: songId, liked: target)
            if !ok {
                if target { likedIds.remove(songId) } else { likedIds.insert(songId) }
                errorText = "收藏失败，请确认登录状态是否有效"
            }
        }
    }

    // MARK: - 查询

    var likedPlaylist: NetEasePlaylist? {
        snapshot.createdPlaylists.first { $0.isLiked }
    }

    func songs(in playlist: NetEasePlaylist) -> [NetEaseSong] {
        if playlist.isLiked { return snapshot.liked }
        return snapshot.playlistSongs[playlist.id] ?? []
    }

    func playlist(_ id: Int64) -> NetEasePlaylist? {
        if id == snapshot.likedPlaylistId {
            return NetEasePlaylist(
                id: id, name: "我喜欢的音乐", coverURL: "", trackCount: snapshot.liked.count,
                isLiked: true, isCreatedByMe: false
            )
        }
        return snapshot.createdPlaylists.first { $0.id == id }
    }
}
