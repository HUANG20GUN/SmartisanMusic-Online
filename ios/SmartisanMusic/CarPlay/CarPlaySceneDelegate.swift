import CarPlay
import UIKit

/// CarPlay 场景：模板不允许自由画 UI，这里用系统模板把手机上的歌单和播放状态复现出来。
/// 与手机共用 PlayerEngine / OnlineStore 单例，不另起一套播放逻辑。
@MainActor
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interfaceController: CPInterfaceController?
    private var tabBar: CPTabBarTemplate?
    private var lists: [String: CPListTemplate] = [:]
    private var refreshTimer: Timer?
    private var nowPlayingButtonRow: [CPNowPlayingButton] = []

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        self.interfaceController = interfaceController
        let tabs = makeTabBar()
        tabBar = tabs
        interfaceController.setRootTemplate(tabs, animated: true, completion: nil)
        startRefreshTimer()
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnect interfaceController: CPInterfaceController
    ) {
        refreshTimer?.invalidate()
        refreshTimer = nil
        self.interfaceController = nil
        tabBar = nil
        lists.removeAll()
    }

    // MARK: - 模板构建

    private func makeTabBar() -> CPTabBarTemplate {
        let daily = makeListTemplate(key: "daily", title: "每日推荐", songs: OnlineStore.shared.snapshot.daily)
        let liked = makeListTemplate(key: "liked", title: "我喜欢的音乐", songs: OnlineStore.shared.snapshot.liked)
        let playlists = makePlaylistTemplate()
        let cloud = makeListTemplate(key: "cloud", title: "云盘音乐", songs: OnlineStore.shared.snapshot.cloud)
        lists["daily"] = daily
        lists["liked"] = liked
        lists["cloud"] = cloud
        return CPTabBarTemplate(templates: [daily, liked, playlists, cloud])
    }

    private func makeListTemplate(key: String, title: String, songs: [NetEaseSong]) -> CPListTemplate {
        let section = CPListSection(items: makeItems(songs: songs))
        let template = CPListTemplate(title: title, sections: [section])
        template.tabImage = tabIcon(for: key)
        return template
    }

    private func makePlaylistTemplate() -> CPListTemplate {
        let playlists = OnlineStore.shared.snapshot.createdPlaylists
        var items: [CPListItem] = []
        if playlists.isEmpty {
            items.append(CPListItem(text: "还没有同步到自建歌单", detailText: "请先在手机上登录网易云", image: nil))
        } else {
            for playlist in playlists {
                let item = CPListItem(
                    text: playlist.name,
                    detailText: "\(OnlineStore.shared.songs(in: playlist).count) 首",
                    image: placeholderArtwork()
                )
                item.handler = { [weak self] _, completion in
                    Task { @MainActor in
                        self?.pushSongs(title: playlist.name, songs: OnlineStore.shared.songs(in: playlist))
                        completion()
                    }
                }
                items.append(item)
            }
        }
        let section = CPListSection(items: items)
        let template = CPListTemplate(title: "我的歌单", sections: [section])
        template.tabImage = tabIcon(for: "playlist")
        lists["playlist"] = template
        return template
    }

    private func makeItems(songs: [NetEaseSong]) -> [CPListItem] {
        guard !songs.isEmpty else {
            return [CPListItem(text: "这个列表还没有同步到歌曲", detailText: "请先在手机上同步", image: placeholderArtwork())]
        }
        let player = PlayerEngine.shared
        return songs.enumerated().map { index, song in
            let isPlaying = player.currentSong?.id == song.id
            let cached = song.coverURL.isEmpty ? nil : ArtworkCache.shared.cachedImage(for: song.coverURL)
            let item = CPListItem(
                text: song.name,
                detailText: isPlaying ? "正在播放 · " + song.artist : song.artist,
                image: cached ?? placeholderArtwork()
            )
            item.handler = { [weak self] _, completion in
                Task { @MainActor in
                    PlayerEngine.shared.play(songs: songs, startIndex: index)
                    self?.pushNowPlaying()
                    completion()
                }
            }
            return item
        }
    }

    private func pushSongs(title: String, songs: [NetEaseSong]) {
        let section = CPListSection(items: makeItems(songs: songs))
        let template = CPListTemplate(title: title, sections: [section])
        interfaceController?.pushTemplate(template, animated: true, completion: nil)
    }

    private func pushNowPlaying() {
        let template = CPNowPlayingTemplate.shared
        template.updateNowPlayingButtons(nowPlayingButtons())
        if let top = interfaceController?.topTemplate, top === template { return }
        interfaceController?.pushTemplate(template, animated: true, completion: nil)
    }

    // MARK: - 正在播放按钮

    private func nowPlayingButtons() -> [CPNowPlayingButton] {
        let player = PlayerEngine.shared
        var buttons: [CPNowPlayingButton] = []

        let likeImage = Smartisan.image("playing_btn_favorite_cancel")
            ?? Smartisan.image("playing_btn_favorite_add")
            ?? UIImage(systemName: "heart.fill")
        let likeButton = CPNowPlayingImageButton(image: likeImage ?? UIImage()) { [weak self] _ in
            Task { @MainActor in
                if let song = PlayerEngine.shared.currentSong {
                    OnlineStore.shared.toggleFavorite(songId: song.id)
                }
                CPNowPlayingTemplate.shared.updateNowPlayingButtons(self?.nowPlayingButtons() ?? [])
            }
        }
        buttons.append(likeButton)

        let shuffle = CPNowPlayingShuffleButton { _ in
            Task { @MainActor in
                PlayerEngine.shared.repeatMode = PlayerEngine.shared.repeatMode == .shuffle ? .sequential : .shuffle
                CPNowPlayingTemplate.shared.updateNowPlayingButtons(self.nowPlayingButtons())
            }
        }
        shuffle.isSelected = player.repeatMode == .shuffle
        buttons.append(shuffle)

        let repeatButton = CPNowPlayingImageButton(
            image: UIImage(systemName: player.repeatMode == .single ? "repeat.1" : "repeat") ?? UIImage()
        ) { [weak self] _ in
            Task { @MainActor in
                if PlayerEngine.shared.repeatMode == .single {
                    PlayerEngine.shared.repeatMode = .sequential
                } else {
                    PlayerEngine.shared.repeatMode = .single
                }
                CPNowPlayingTemplate.shared.updateNowPlayingButtons(self?.nowPlayingButtons() ?? [])
            }
        }
        repeatButton.isSelected = player.repeatMode == .single
        buttons.append(repeatButton)

        return buttons
    }

    // MARK: - 刷新

    private func startRefreshTimer() {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            self?.refreshTemplates()
        }
    }

    private func refreshTemplates() {
        let store = OnlineStore.shared
        update(listKey: "daily", songs: store.snapshot.daily, title: "每日推荐")
        update(listKey: "liked", songs: store.snapshot.liked, title: "我喜欢的音乐")
        update(listKey: "cloud", songs: store.snapshot.cloud, title: "云盘音乐")
        if let playlistTemplate = lists["playlist"] {
            let items = store.snapshot.createdPlaylists.map { playlist -> CPListItem in
                let item = CPListItem(
                    text: playlist.name,
                    detailText: "\(store.songs(in: playlist).count) 首",
                    image: placeholderArtwork()
                )
                item.handler = { [weak self] _, completion in
                    Task { @MainActor in
                        self?.pushSongs(title: playlist.name, songs: OnlineStore.shared.songs(in: playlist))
                        completion()
                    }
                }
                return item
            }
            let section = CPListSection(
                items: items.isEmpty
                    ? [CPListItem(text: "还没有同步到自建歌单", detailText: "请先在手机上登录网易云", image: placeholderArtwork())]
                    : items
            )
            playlistTemplate.updateSections([section])
        }
        CPNowPlayingTemplate.shared.updateNowPlayingButtons(nowPlayingButtons())
    }

    private func update(listKey: String, songs: [NetEaseSong], title: String) {
        guard let template = lists[listKey] else { return }
        let section = CPListSection(items: makeItems(songs: songs))
        template.updateSections([section])
    }

    // MARK: - 资源

    private func tabIcon(for key: String) -> UIImage? {
        let names: [String: String] = [
            "daily": "tabbar_song",
            "liked": "playing_btn_favorite_cancel",
            "cloud": "tabbar_online",
            "playlist": "tabbar_playlist",
        ]
        guard let name = names[key], let image = Smartisan.image(name) else { return nil }
        return image.withRenderingMode(.alwaysOriginal)
            .resized(to: CGSize(width: 28, height: 28))
    }

    private func placeholderArtwork() -> UIImage? {
        guard let image = Smartisan.image("noalbumcover_220") else { return nil }
        return image.resized(to: CGSize(width: 44, height: 44))
    }
}

extension UIImage {
    func resized(to size: CGSize) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { _ in
            draw(in: CGRect(origin: .zero, size: size))
        }
    }
}
