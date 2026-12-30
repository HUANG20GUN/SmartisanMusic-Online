import SwiftUI
import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // 预热在线数据，离线时读本地快照
        _ = OnlineStore.shared
        _ = PlayerEngine.shared
        return true
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        if connectingSceneSession.role == UISceneSession.Role(rawValue: "CPTemplateApplicationSceneSessionRoleApplication") {
            let configuration = UISceneConfiguration(name: "CarPlay", sessionRole: connectingSceneSession.role)
            configuration.delegateClass = CarPlaySceneDelegate.self
            return configuration
        }
        let configuration = UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var keepAliveTimer: Timer?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        let root = RootView()
        window.rootViewController = UIHostingController(rootView: root)
        window.makeKeyAndVisible()
        self.window = window

        Task { @MainActor in
            OnlineStore.shared.checkSession()
        }
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        startKeepAlive()
        Task { @MainActor in
            OnlineStore.shared.checkSession(autoSync: false)
            _ = await NetEaseAPI.refreshLogin()
        }
    }

    func sceneWillResignActive(_ scene: UIScene) {
        keepAliveTimer?.invalidate()
        keepAliveTimer = nil
    }

    /// 保活：启动 60 秒后刷一次，之后每 15 分钟一次；后台被挂起时不强求。
    private func startKeepAlive() {
        keepAliveTimer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { _ in
            Task { _ = await NetEaseAPI.refreshLogin() }
        }
        keepAliveTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
            Task { _ = await NetEaseAPI.refreshLogin() }
        }
    }
}

struct RootView: View {
    @State private var selection = 0
    @State private var showPlayer = false

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $selection) {
                OnlineMusicView()
                    .tabItem { Label("在线音乐", image: "tabbar_online") }
                    .tag(0)
                SongsView()
                    .tabItem { Label("歌曲", image: "tabbar_song") }
                    .tag(1)
                PlaylistsView()
                    .tabItem { Label("播放列表", image: "tabbar_playlist") }
                    .tag(2)
                MoreView()
                    .tabItem { Label("更多", image: "tabbar_more") }
                    .tag(3)
            }
            .tint(Color(uiColor: Smartisan.playbackRed))

            MiniPlayerBar(onOpen: { showPlayer = true })
                .padding(.bottom, 50)
        }
        .fullScreenCover(isPresented: $showPlayer) {
            PlayerView()
        }
        .onReceive(NotificationCenter.default.publisher(for: .openPlayerRequested)) { _ in
            showPlayer = true
        }
    }
}

extension Notification.Name {
    static let openPlayerRequested = Notification.Name("smartisan.openPlayer")
}
