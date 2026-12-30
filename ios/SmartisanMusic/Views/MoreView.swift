import SwiftUI
import UniformTypeIdentifiers

/// 更多：账号、音质说明、本地导入、关于、清除缓存。
struct MoreView: View {
    @ObservedObject private var store = OnlineStore.shared
    @ObservedObject private var settings = PlaybackSettings.shared
    @State private var showImporter = false
    @State private var importedCount = 0
    @State private var message: String?

    var body: some View {
        VStack(spacing: 0) {
            SmartisanNavigationBar(title: "更多")
            List {
                Section {
                    HStack(spacing: 12) {
                        ZStack {
                            Circle().fill(Color(red: 0.95, green: 0.92, blue: 0.92))
                            Image(systemName: "person.fill")
                                .foregroundColor(Color(uiColor: Smartisan.accent))
                        }
                        .frame(width: 46, height: 46)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(store.loggedIn ? (store.nickname.isEmpty ? "网易云账号" : store.nickname) : "未登录")
                                .font(.system(size: 16))
                                .foregroundColor(Color(uiColor: Smartisan.primaryText))
                            Text(store.loggedIn ? "已连接网易云" : "去「在线音乐」扫码登录")
                                .font(.system(size: 12))
                                .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                        }
                        Spacer(minLength: 0)
                        if store.loggedIn {
                            Button("退出") { store.logout() }
                                .font(.system(size: 13))
                                .foregroundColor(Color(uiColor: Smartisan.accent))
                        }
                    }
                    .frame(height: 64)
                }
                .listRowBackground(Color.white.opacity(0.6))

                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("搓碟")
                                .font(.system(size: 15))
                                .foregroundColor(Color(uiColor: Smartisan.primaryText))
                            Text("在播放页按住黑胶盘拖动可搓碟；关掉后拖盘只转不改进度")
                                .font(.system(size: 11))
                                .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                        }
                        Spacer(minLength: 8)
                        Toggle("", isOn: $settings.scratchEnabled)
                            .labelsHidden()
                            .tint(Color(uiColor: Smartisan.accent))
                    }
                    .padding(.vertical, 4)
                }
                .listRowBackground(Color.white.opacity(0.6))

                Section {
                    cell("导入本地音乐", detail: importedCount > 0 ? "已导入 \(importedCount) 首" : "从文件选择音频") {
                        showImporter = true
                    }
                    cell("音质说明", detail: "固定 exhigh") {}
                    cell("清除封面缓存", detail: "释放磁盘占用") { clearCache() }
                }
                .listRowBackground(Color.white.opacity(0.6))

                Section {
                    HStack {
                        Text("版本")
                            .font(.system(size: 15))
                            .foregroundColor(Color(uiColor: Smartisan.primaryText))
                        Spacer()
                        Text(appVersion)
                            .font(.system(size: 13))
                            .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                    }
                    .frame(height: 44)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("关于")
                            .font(.system(size: 15))
                            .foregroundColor(Color(uiColor: Smartisan.primaryText))
                        Text("锤子音乐复刻（在线版）iOS 客户端。界面与交互向安卓版看齐，在线能力直连网易云，不经过任何自建服务器。")
                            .font(.system(size: 12))
                            .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                    }
                    .padding(.vertical, 6)
                }
                .listRowBackground(Color.white.opacity(0.6))

                if let message {
                    Section { Text(message).font(.system(size: 12)).foregroundColor(Color(uiColor: Smartisan.secondaryText)) }
                }
                if let error = store.errorText {
                    Section { Text(error).font(.system(size: 12)).foregroundColor(.red) }
                }
            }
            .listStyle(.insetGrouped)
        }
        .background(Color.clear)
        .onAppear { importedCount = LocalMusicStore.count() }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.audio],
            allowsMultipleSelection: true
        ) { result in
            importFiles(result)
        }
    }

    private func cell(_ title: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.system(size: 15))
                    .foregroundColor(Color(uiColor: Smartisan.primaryText))
                Spacer()
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundColor(Color(uiColor: Smartisan.secondaryText))
            }
            .frame(height: 44)
        }
        .buttonStyle(.plain)
    }

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }

    private func clearCache() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let folder = caches.appendingPathComponent("online-artwork", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        message = "封面缓存已清除"
    }

    private func importFiles(_ result: Result<[URL], Error>) {
        guard case let .success(urls) = result else { return }
        var imported = 0
        for url in urls {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let folder = documents.appendingPathComponent("LocalMusic", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let destination = folder.appendingPathComponent(url.lastPathComponent)
            try? FileManager.default.removeItem(at: destination)
            do {
                try FileManager.default.copyItem(at: url, to: destination)
                imported += 1
            } catch {
                continue
            }
        }
        importedCount = LocalMusicStore.count()
        LocalMusicStore.invalidate()
        message = imported > 0 ? "已导入 \(imported) 首，可在歌曲页播放" : "导入失败，请换一个音频文件试试"
    }
}
