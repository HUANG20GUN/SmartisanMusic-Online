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
        VStack(spacing: 0) {
            ZStack {
                PaperBackground()
                switch selection {
                case 0: OnlineMusicView()
                case 1: SongsView()
                case 2: PlaylistsView()
                default: MoreView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            MiniPlayerBar(onOpen: { showPlayer = true })
            SmartisanTabBar(selection: $selection)
        }
        .background(Color.clear)
        .fullScreenCover(isPresented: $showPlayer) {
            PlayerView()
        }
        .onReceive(NotificationCenter.default.publisher(for: .openPlayerRequested)) { _ in
            showPlayer = true
        }
    }
}

/// 底栏：原版 tabbar 图标 + 选中态，选中深色、未选中灰，顶上 0.5pt 分隔线。
struct SmartisanTabBar: View {
    @Binding var selection: Int

    private let items: [(title: String, icon: String)] = [
        ("在线音乐", "tabbar_online"),
        ("歌曲", "tabbar_song"),
        ("播放列表", "tabbar_playlist"),
        ("更多", "tabbar_more"),
    ]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items.indices, id: \.self) { index in
                Button {
                    guard selection != index else { return }
                    selection = index
                } label: {
                    VStack(spacing: 3) {
                        tabIcon(index: index, selected: selection == index)
                            .frame(width: 26, height: 26)
                        Text(items[index].title)
                            .font(.system(size: 10))
                            .foregroundColor(
                                selection == index
                                    ? Color(uiColor: Smartisan.primaryText)
                                    : Color(uiColor: Smartisan.secondaryText)
                            )
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .background(Color.clear)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color(uiColor: Smartisan.divider))
                .frame(height: 0.5)
        }
    }

    private func tabIcon(index: Int, selected: Bool) -> some View {
        let base = items[index].icon
        let name = selected ? base + "_down" : base
        if let image = Smartisan.image(name) {
            return AnyView(
                Image(uiImage: image.withRenderingMode(.alwaysOriginal))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            )
        }
        return AnyView(
            Image(systemName: "circle")
                .foregroundColor(Color(uiColor: Smartisan.secondaryText))
        )
    }
}

extension Notification.Name {
    static let openPlayerRequested = Notification.Name("smartisan.openPlayer")
}
