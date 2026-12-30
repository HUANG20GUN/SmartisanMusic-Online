import SwiftUI
import UniformTypeIdentifiers

/// 更多：账号、播放设置（搓碟/音质/定时关闭）、本地导入、缓存、关于。
/// 版式照安卓 MorePage：浅纸纹底 + 细线分组 + 16/20 边距行 + 13sp 灰色分组标题，不用系统设置风。
struct MoreView: View {
    @ObservedObject private var store = OnlineStore.shared
    @ObservedObject private var settings = PlaybackSettings.shared
    @ObservedObject private var player = PlayerEngine.shared
    @State private var showImporter = false
    @State private var importedCount = 0
    @State private var message: String?
    @State private var cacheText = "计算中…"

    var body: some View {
        VStack(spacing: 0) {
            SmartisanNavigationBar(title: "更多")
            ScrollView {
                VStack(spacing: 0) {
                    // 账号
                    HStack(spacing: 12) {
                        ZStack {
                            Circle().fill(Color(red: 0.95, green: 0.92, blue: 0.92))
                            Image(systemName: "person.fill")
                                .foregroundColor(Color(uiColor: Smartisan.accent))
                        }
                        .frame(width: 44, height: 44)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(store.loggedIn ? (store.nickname.isEmpty ? "网易云账号" : store.nickname) : "未登录")
                                .font(.system(size: 17, weight: .medium))
                                .foregroundColor(Color(uiColor: Smartisan.primaryText))
                                .lineLimit(1)
                            Text(store.loggedIn ? "已连接网易云" : "去「在线音乐」扫码登录")
                                .font(.system(size: 12))
                                .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                        }
                        Spacer(minLength: 0)
                        if store.loggedIn {
                            Button { store.logout() } label: {
                                Text("退出登录")
                                    .font(.system(size: 13))
                                    .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
                    Hairline(inset: 20)

                    groupTitle("播放")

                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("搓碟")
                                .font(.system(size: 16))
                                .foregroundColor(Color(uiColor: Smartisan.primaryText))
                            Text("按住黑胶拖动，按位置出声；关掉后拖盘只转不改进度")
                                .font(.system(size: 12))
                                .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                                .lineLimit(2)
                        }
                        Spacer(minLength: 8)
                        Toggle("", isOn: $settings.scratchEnabled)
                            .labelsHidden()
                            .tint(Color(uiColor: Smartisan.accent))
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    Hairline(inset: 20)

                    Menu {
                        ForEach(AudioQuality.allCases, id: \.self) { item in
                            Button {
                                player.quality = item
                                message = "音质已切换为\(item.title)，下一首生效"
                            } label: {
                                if player.quality == item {
                                    Label(item.title, systemImage: "checkmark")
                                } else {
                                    Text(item.title)
                                }
                            }
                        }
                    } label: {
                        settingRow(title: "音质选择", detail: player.quality.title)
                    }
                    Hairline(inset: 20)

                    Menu {
                        Button("15 分钟") { player.scheduleSleep(minutes: 15) }
                        Button("30 分钟") { player.scheduleSleep(minutes: 30) }
                        Button("45 分钟") { player.scheduleSleep(minutes: 45) }
                        Button("60 分钟") { player.scheduleSleep(minutes: 60) }
                        Button("播完当前歌曲") { player.scheduleSleep(minutes: -1) }
                        if player.sleepTimerText != nil {
                            Button("取消定时") { player.scheduleSleep(minutes: 0) }
                        }
                    } label: {
                        settingRow(title: "定时关闭", detail: player.sleepTimerText ?? "未开启")
                    }
                    Hairline(inset: 20)

                    groupTitle("内容")

                    Button {
                        showImporter = true
                    } label: {
                        settingRow(title: "导入本地音乐", detail: importedCount > 0 ? "已导入 \(importedCount) 首" : "从文件选择音频")
                    }
                    .buttonStyle(.plain)
                    Hairline(inset: 20)

                    groupTitle("存储")

                    settingRow(title: "缓存占用", detail: cacheText)
                    Hairline(inset: 20)
                    Button {
                        clearCache()
                    } label: {
                        HStack {
                            Text("清理缓存")
                                .font(.system(size: 16))
                                .foregroundColor(Color(uiColor: Smartisan.accent))
                            Spacer()
                        }
                        .padding(.horizontal, 20)
                        .frame(height: 52)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Hairline(inset: 20)

                    groupTitle("关于")

                    settingRow(title: "版本", detail: appVersion)
                    Hairline(inset: 20)
                    Text("锤子音乐复刻（在线版）iOS 客户端。界面与交互向安卓版看齐，在线能力直连网易云，不经过任何自建服务器。")
                        .font(.system(size: 12))
                        .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 14)

                    if let message {
                        Text(message)
                            .font(.system(size: 12))
                            .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 20)
                            .padding(.top, 8)
                    }
                    if let error = store.errorText {
                        Text(error)
                            .font(.system(size: 12))
                            .foregroundColor(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 20)
                            .padding(.top, 8)
                    }
                    Color.clear.frame(height: 24)
                }
            }
        }
        .background(Color.clear)
        .onAppear {
            importedCount = LocalMusicStore.count()
            refreshCacheText()
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.audio],
            allowsMultipleSelection: true
        ) { result in
            importFiles(result)
        }
    }

    private func groupTitle(_ title: String) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 13))
                .foregroundColor(Color(uiColor: Smartisan.secondaryText))
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 6)
    }

    private func settingRow(title: String, detail: String) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 16))
                .foregroundColor(Color(uiColor: Smartisan.primaryText))
            Spacer(minLength: 0)
            Text(detail)
                .font(.system(size: 13))
                .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                .lineLimit(1)
        }
        .padding(.horizontal, 20)
        .frame(height: 52)
        .contentShape(Rectangle())
    }

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.2.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }

    private static func cacheFolders() -> [(String, URL)] {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return [
            ("封面", caches.appendingPathComponent("online-artwork", isDirectory: true)),
            ("搓碟", caches.appendingPathComponent("scratch", isDirectory: true)),
            ("歌词", caches.appendingPathComponent("lyrics", isDirectory: true)),
        ]
    }

    private static func sizeText(_ url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            total += Int64(size)
        }
        return total
    }

    private func refreshCacheText() {
        let folders = Self.cacheFolders()
        Task.detached {
            var parts: [String] = []
            var total: Int64 = 0
            for (name, url) in folders {
                let size = Self.sizeText(url)
                total += size
                parts.append("\(name) \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))")
            }
            let text = "\(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))（" + parts.joined(separator: " · ") + "）"
            await MainActor.run { cacheText = text }
        }
    }

    private func clearCache() {
        for (_, url) in Self.cacheFolders() {
            try? FileManager.default.removeItem(at: url)
        }
        ArtworkCache.shared.removeAll()
        message = "缓存已清理"
        refreshCacheText()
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
