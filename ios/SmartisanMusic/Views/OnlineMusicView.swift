import CoreImage.CIFilterBuiltins
import SwiftUI

/// 在线音乐二级页路由（歌单详情 / 每日推荐 / 我喜欢 / 云盘 / 搜索结果）
enum OnlineRoute: Hashable {
    case playlist(id: Int64, name: String, cover: String, count: Int)
    case daily
    case liked
    case cloud
    case search
}

struct OnlineMusicView: View {
    @ObservedObject private var store = OnlineStore.shared
    @ObservedObject private var player = PlayerEngine.shared
    @State private var path: [OnlineRoute] = []

    var body: some View {
        NavigationStack(path: $path) {
            rootScreen
                .navigationDestination(for: OnlineRoute.self) { route in
                    destination(route)
                }
        }
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            if store.loggedIn { store.checkSession(autoSync: store.snapshot.updatedAt == .distantPast) }
        }
    }

    private func pop() {
        guard !path.isEmpty else { return }
        path.removeLast()
    }

    @ViewBuilder
    private func destination(_ route: OnlineRoute) -> some View {
        switch route {
        case let .playlist(id, name, cover, count):
            OnlinePlaylistDetailView(
                playlist: NetEasePlaylist(
                    id: id, name: name, coverURL: cover, trackCount: count,
                    isLiked: false, isCreatedByMe: true
                ),
                onBack: pop
            )
        case .daily:
            OnlineSectionSongsView(
                title: "每日推荐",
                songs: store.snapshot.daily,
                fallbackCover: "",
                queueTitle: "每日推荐",
                onBack: pop
            )
        case .liked:
            OnlineSectionSongsView(
                title: "我喜欢的音乐",
                songs: store.snapshot.liked,
                fallbackCover: "",
                queueTitle: "我喜欢的音乐",
                onBack: pop
            )
        case .cloud:
            CloudSongsView(onBack: pop)
        case .search:
            OnlineSearchView(onBack: pop)
        }
    }

    private var rootScreen: some View {
        VStack(spacing: 0) {
            SmartisanNavigationBar(
                title: "在线音乐",
                trailing: AnyView(
                    HStack(spacing: 0) {
                        if store.loggedIn {
                            Button { path.append(.search) } label: {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 17))
                                    .foregroundColor(Color(uiColor: Smartisan.primaryText))
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Button { store.syncAll() } label: {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 16))
                                    .foregroundColor(Color(uiColor: Smartisan.primaryText))
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                )
            )

            if !store.loggedIn {
                NetEaseLoginPanel()
            } else {
                onlineRoot
            }
        }
        .background(Color.clear)
    }

    private var onlineRoot: some View {
        ScrollView {
            VStack(spacing: 0) {
                // 账号行
                HStack(spacing: 12) {
                    ZStack {
                        Circle().fill(Color(red: 0.95, green: 0.92, blue: 0.92))
                        Image(systemName: "person.fill")
                            .foregroundColor(Color(uiColor: Smartisan.accent))
                    }
                    .frame(width: 42, height: 42)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(store.nickname.isEmpty ? "网易云账号" : store.nickname)
                            .font(.system(size: 17, weight: .medium))
                            .foregroundColor(Color(uiColor: Smartisan.primaryText))
                            .lineLimit(1)
                        Text(store.syncing ? "正在同步…" : (store.lastSyncedAt.map { "上次同步 " + Self.timeText($0) } ?? "还没同步"))
                            .font(.system(size: 11))
                            .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                    }
                    Spacer(minLength: 0)
                    Button { store.syncAll() } label: {
                        Text("同步")
                            .font(.system(size: 12))
                            .foregroundColor(Color(uiColor: Smartisan.accent))
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(Color(uiColor: Smartisan.accent).opacity(0.5), lineWidth: 0.5)
                            )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 20)
                .frame(height: 72)
                Hairline(inset: 20)

                sectionHeader("推荐")
                row(title: "每日推荐", subtitle: store.syncing ? "正在加载…" : "每天更新 · \(store.snapshot.daily.count) 首") {
                    path.append(.daily)
                }
                Hairline(inset: 20)
                row(title: "我喜欢的音乐", subtitle: "共 \(store.snapshot.liked.count) 首") {
                    path.append(.liked)
                }
                Hairline(inset: 20)
                row(title: "我的音乐云盘", subtitle: "共 \(store.snapshot.cloud.count) 首") {
                    path.append(.cloud)
                }
                Hairline(inset: 20)

                if !store.snapshot.createdPlaylists.isEmpty {
                    sectionHeader("创建的歌单")
                    ForEach(store.snapshot.createdPlaylists) { playlist in
                        Button {
                            path.append(.playlist(
                                id: playlist.id,
                                name: playlist.name,
                                cover: playlist.coverURL,
                                count: playlist.trackCount
                            ))
                        } label: {
                            HStack(spacing: 12) {
                                CoverView(url: playlist.coverURL, size: 44)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(playlist.name)
                                        .font(.system(size: 16))
                                        .foregroundColor(Color(uiColor: Smartisan.primaryText))
                                        .lineLimit(1)
                                    Text("\(playlist.trackCount) 首")
                                        .font(.system(size: 12))
                                        .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                                }
                                Spacer(minLength: 0)
                                Text("›")
                                    .font(.system(size: 18))
                                    .foregroundColor(Color(white: 0.75))
                            }
                            .padding(.horizontal, 20)
                            .frame(height: 64)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Hairline(inset: 20)
                    }
                }

                if let error = store.errorText {
                    Text(error)
                        .font(.system(size: 11))
                        .foregroundColor(.red)
                        .padding(.horizontal, 16)
                        .padding(.top, 10)
                }
                Color.clear.frame(height: 12)
            }
        }
        .background(Color.clear)
    }

    private func sectionHeader(_ title: String) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 13))
                .foregroundColor(Color(uiColor: Smartisan.secondaryText))
            Spacer()
        }
        .padding(.leading, 20)
        .padding(.trailing, 20)
        .padding(.top, 18)
        .padding(.bottom, 6)
    }

    private func row(title: String, subtitle: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 16))
                        .foregroundColor(Color(uiColor: Smartisan.primaryText))
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Text("›")
                    .font(.system(size: 18))
                    .foregroundColor(Color(white: 0.75))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    static func timeText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(from: date)
    }
}

/// 歌单二级页：曲目列表，点一首播整列。
struct OnlinePlaylistDetailView: View {
    var playlist: NetEasePlaylist
    var onBack: (() -> Void)? = nil
    @ObservedObject private var store = OnlineStore.shared
    @ObservedObject private var player = PlayerEngine.shared
    @State private var loading = false
    @State private var keyword = ""

    private var visibleSongs: [NetEaseSong] {
        let all = store.songs(in: playlist)
        let trimmed = keyword.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return all }
        return all.filter {
            $0.name.localizedCaseInsensitiveContains(trimmed)
                || $0.artist.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let onBack {
                SmartisanNavigationBar(title: playlist.name, showsBack: true, onBack: onBack)
            }
            content
        }
        .background { PaperBackground() }
        .toolbar(.hidden, for: .navigationBar)
    }

    private var content: some View {
        Group {
            if loading && store.songs(in: playlist).isEmpty {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.songs(in: playlist).isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 34))
                        .foregroundColor(Color(uiColor: Smartisan.divider))
                    Text("这个歌单还没有同步到本机")
                        .font(.system(size: 13))
                        .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                    Button("立即同步") { Task { await refresh() } }
                        .font(.system(size: 13))
                        .foregroundColor(Color(uiColor: Smartisan.accent))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Text("共 \(store.songs(in: playlist).count) 首")
                            .font(.system(size: 13))
                            .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                        Spacer(minLength: 0)
                        Button("全部播放") {
                            player.play(
                                songs: store.songs(in: playlist),
                                startIndex: 0,
                                fallbackCoverURL: playlist.coverURL,
                                title: playlist.name
                            )
                            NotificationCenter.default.post(name: .openPlayerRequested, object: nil)
                        }
                        .font(.system(size: 14))
                        .foregroundColor(Color(uiColor: Smartisan.accent))
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)

                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 14))
                            .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                        TextField("在这个歌单里搜索", text: $keyword)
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

                    List {
                        ForEach(Array(visibleSongs.enumerated()), id: \.element.id) { _, song in
                            SongRow(song: song, isCurrent: player.currentSong?.id == song.id) {
                                let all = store.songs(in: playlist)
                                let index = all.firstIndex(where: { $0.id == song.id }) ?? 0
                                player.play(songs: all, startIndex: index, fallbackCoverURL: playlist.coverURL, title: playlist.name)
                                NotificationCenter.default.post(name: .openPlayerRequested, object: nil)
                            }
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                            .listRowBackground(Color.clear)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
        }
        .onAppear {
            if store.songs(in: playlist).isEmpty { Task { await refresh() } }
        }
    }

    private func refresh() async {
        guard playlist.id > 0 else { return }
        loading = true
        let songs = await NetEaseAPI.playlistTracks(playlistId: playlist.id)
        store.cacheTracks(playlistId: playlist.id, songs: songs)
        loading = false
    }
}

/// 登录面板：扫码 / 验证码二选一。
struct NetEaseLoginPanel: View {
    @ObservedObject private var store = OnlineStore.shared
    @State private var mode = 0
    @State private var qrImage: UIImage?
    @State private var qrHint = "正在获取登录二维码…"
    @State private var qrKey = ""
    @State private var pollTask: Task<Void, Never>?
    @State private var phone = ""
    @State private var captcha = ""
    @State private var cooldown = 0
    @State private var sending = false
    @State private var errorText: String?
    @State private var statusText: String?
    @State private var cooldownTask: Task<Void, Never>?
    @State private var loggedIn = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Text("登录网易云")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundColor(Color(uiColor: Smartisan.primaryText))
                    .padding(.top, 24)
                Text("登录后可听每日推荐、我喜欢的音乐和你的歌单。账号凭证只保存在本机。")
                    .font(.system(size: 12))
                    .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)

                Picker("", selection: $mode) {
                    Text("扫码登录").tag(0)
                    Text("验证码登录").tag(1)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 24)
                .onChange(of: mode) { newValue in
                    if newValue == 0 { startQRLogin() } else { pollTask?.cancel() }
                }

                if mode == 0 {
                    qrPanel
                } else {
                    captchaPanel
                }

                if let statusText {
                    Text(statusText).font(.system(size: 12)).foregroundColor(Color(uiColor: Smartisan.accent))
                }
                if let errorText {
                    Text(errorText).font(.system(size: 12)).foregroundColor(.red)
                }
            }
            .padding(.bottom, 40)
        }
        .onAppear { if mode == 0 { startQRLogin() } }
        .onDisappear { pollTask?.cancel() }
    }

    private var qrPanel: some View {
        VStack(spacing: 12) {
            if let qrImage {
                Image(uiImage: qrImage)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 200, height: 200)
                    .padding(12)
                    .background(Color.clear)
                    .overlay(Rectangle().stroke(Color(uiColor: Smartisan.divider), lineWidth: 0.5))
            } else {
                ProgressView().frame(width: 200, height: 200)
            }
            Text(qrHint)
                .font(.system(size: 12))
                .foregroundColor(Color(uiColor: Smartisan.secondaryText))
            Button("重新获取二维码") { startQRLogin() }
                .font(.system(size: 13))
                .foregroundColor(Color(uiColor: Smartisan.accent))
        }
    }

    private var captchaPanel: some View {
        VStack(spacing: 12) {
            TextField("手机号", text: $phone)
                .keyboardType(.numberPad)
                .textFieldStyle(.plain)
                .padding(12)
                .background(Color(red: 0.949, green: 0.941, blue: 0.918))
                .overlay(Rectangle().stroke(Color(uiColor: Smartisan.divider), lineWidth: 0.5))
                .padding(.horizontal, 24)
            HStack(spacing: 8) {
                TextField("短信验证码", text: $captcha)
                    .keyboardType(.numberPad)
                    .textFieldStyle(.plain)
                    .padding(12)
                    .background(Color(red: 0.949, green: 0.941, blue: 0.918))
                    .overlay(Rectangle().stroke(Color(uiColor: Smartisan.divider), lineWidth: 0.5))
                Button(cooldown > 0 ? "\(cooldown)s" : (sending ? "发送中…" : "获取验证码")) {
                    sendCaptcha()
                }
                .font(.system(size: 13))
                .foregroundColor(Color(uiColor: Smartisan.accent))
                .frame(width: 96, height: 44)
                .disabled(cooldown > 0 || sending)
            }
            .padding(.horizontal, 24)
            Button("登录") { loginWithCaptcha() }
                .font(.system(size: 15))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(Color(uiColor: Smartisan.accent))
                .padding(.horizontal, 24)
        }
    }

    private func startQRLogin() {
        pollTask?.cancel()
        qrImage = nil
        qrKey = ""
        qrHint = "正在获取登录二维码…"
        errorText = nil
        pollTask = Task {
            do {
                let key = try await NetEaseAPI.qrKey()
                qrKey = key
                qrImage = Self.makeQRImage("https://music.163.com/login?codekey=\(key)")
                qrHint = "用网易云音乐 App 扫一扫"
                var failures = 0
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    if Task.isCancelled { return }
                    let code: Int
                    do {
                        code = try await NetEaseAPI.qrCheck(key: key)
                        failures = 0
                    } catch {
                        failures += 1
                        if failures >= 5 {
                            qrHint = "轮询失败，请重新获取二维码"
                            return
                        }
                        continue
                    }
                    switch code {
                    case 800:
                        qrHint = "二维码已过期，请重新获取"
                        return
                    case 801:
                        qrHint = "等待扫码…"
                    case 802:
                        qrHint = "已扫码，请在手机上确认登录"
                    case 803:
                        await finishLogin()
                        return
                    default:
                        break
                    }
                }
            } catch {
                qrHint = "二维码获取失败，请重试"
            }
        }
    }

    private func finishLogin() async {
        await store.refreshIdentity()
        if store.loggedIn {
            qrHint = "登录成功"
            store.syncAll()
        } else {
            qrHint = "登录未完成，请重试"
        }
    }

    private func sendCaptcha() {
        let value = phone.trimmingCharacters(in: .whitespaces)
        guard value.count == 11 else {
            errorText = "请先填写 11 位手机号"
            return
        }
        sending = true
        errorText = nil
        Task {
            let ok = await NetEaseAPI.sendCaptcha(phone: value)
            sending = false
            if ok {
                statusText = "验证码已发送，请查收短信"
                cooldown = 60
                cooldownTask?.cancel()
                cooldownTask = Task {
                    while cooldown > 0 && !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        cooldown -= 1
                    }
                }
            } else {
                errorText = "验证码发送失败：网易云风控拦截，建议改用扫码登录"
            }
        }
    }

    private func loginWithCaptcha() {
        let phoneValue = phone.trimmingCharacters(in: .whitespaces)
        let codeValue = captcha.trimmingCharacters(in: .whitespaces)
        guard phoneValue.count == 11, codeValue.count >= 4 else {
            errorText = "手机号或验证码不完整"
            return
        }
        errorText = nil
        Task {
            let ok = await NetEaseAPI.loginByCaptcha(phone: phoneValue, captcha: codeValue)
            if ok {
                await finishLogin()
            } else {
                errorText = "登录失败，请检查验证码是否过期"
            }
        }
    }

    static func makeQRImage(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

/// 在线搜索
struct OnlineSearchView: View {
    var onBack: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var player = PlayerEngine.shared
    @State private var keyword = ""
    @State private var results: [NetEaseSong] = []
    @State private var searching = false

    var body: some View {
        VStack(spacing: 0) {
            SmartisanNavigationBar(title: "搜索", showsBack: onBack != nil, onBack: onBack)
            HStack(spacing: 8) {
                TextField("搜索歌曲", text: $keyword)
                    .textFieldStyle(.plain)
                    .padding(10)
                    .background(Color(red: 0.949, green: 0.941, blue: 0.918))
                    .onSubmit { search() }
                Button("搜索") { search() }
                    .font(.system(size: 14))
                    .foregroundColor(Color(uiColor: Smartisan.accent))
                Button("关闭") {
                    if let onBack { onBack() } else { dismiss() }
                }
                .font(.system(size: 14))
                .foregroundColor(Color(uiColor: Smartisan.secondaryText))
            }
            .padding(12)

            if searching {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if results.isEmpty {
                Text("输入关键词搜索在线歌曲")
                    .font(.system(size: 13))
                    .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(Array(results.enumerated()), id: \.element.id) { index, song in
                        SongRow(song: song, isCurrent: player.currentSong?.id == song.id) {
                            player.play(
                                songs: results,
                                startIndex: index,
                                fallbackCoverURL: "",
                                title: keyword.isEmpty ? "搜索结果" : "搜索：\(keyword)"
                            )
                            NotificationCenter.default.post(name: .openPlayerRequested, object: nil)
                            if let onBack { onBack() } else { dismiss() }
                        }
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
    }

    private func search() {
        let value = keyword.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else { return }
        searching = true
        Task {
            results = await NetEaseAPI.searchSongs(value)
            searching = false
        }
    }
}

/// 云盘二级页：1163 首翻找太费劲，顶部带搜索框，整行可点、左右 16。
struct CloudSongsView: View {
    var onBack: (() -> Void)? = nil
    @ObservedObject private var store = OnlineStore.shared
    @ObservedObject private var player = PlayerEngine.shared
    @State private var keyword = ""

    private var visible: [NetEaseSong] {
        let all = store.snapshot.cloud
        let trimmed = keyword.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return all }
        return all.filter {
            $0.name.localizedCaseInsensitiveContains(trimmed)
                || $0.artist.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let onBack {
                SmartisanNavigationBar(title: "我的音乐云盘", showsBack: true, onBack: onBack)
            }
            HStack(spacing: 10) {
                Text("共 \(store.snapshot.cloud.count) 首")
                    .font(.system(size: 13))
                    .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                Spacer(minLength: 0)
                Button("全部播放") {
                    player.play(songs: store.snapshot.cloud, startIndex: 0, fallbackCoverURL: "", title: "我的音乐云盘")
                    NotificationCenter.default.post(name: .openPlayerRequested, object: nil)
                }
                .font(.system(size: 14))
                .foregroundColor(Color(uiColor: Smartisan.accent))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14))
                    .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                TextField("在云盘里搜索", text: $keyword)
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

            List {
                ForEach(Array(visible.enumerated()), id: \.element.id) { _, song in
                    SongRow(song: song, isCurrent: player.currentSong?.id == song.id) {
                        let all = store.snapshot.cloud
                        let index = all.firstIndex(where: { $0.id == song.id }) ?? 0
                        player.play(songs: all, startIndex: index, fallbackCoverURL: "", title: "我的音乐云盘")
                        NotificationCenter.default.post(name: .openPlayerRequested, object: nil)
                    }
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
        .background { PaperBackground() }
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// 在线分区二级页（每日推荐 / 我喜欢的音乐）：标题 + 首数 + 全部播放 + 可过滤行列表。
struct OnlineSectionSongsView: View {
    var title: String
    var songs: [NetEaseSong]
    var fallbackCover: String
    var queueTitle: String
    var onBack: (() -> Void)?
    @ObservedObject private var player = PlayerEngine.shared
    @State private var keyword = ""

    private var visible: [NetEaseSong] {
        let trimmed = keyword.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return songs }
        return songs.filter {
            $0.name.localizedCaseInsensitiveContains(trimmed)
                || $0.artist.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let onBack {
                SmartisanNavigationBar(title: title, showsBack: true, onBack: onBack)
            }

            HStack(spacing: 10) {
                Text("共 \(songs.count) 首")
                    .font(.system(size: 13))
                    .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                Spacer(minLength: 0)
                Button("全部播放") {
                    guard !songs.isEmpty else { return }
                    player.play(songs: songs, startIndex: 0, fallbackCoverURL: fallbackCover, title: queueTitle)
                    NotificationCenter.default.post(name: .openPlayerRequested, object: nil)
                }
                .font(.system(size: 14))
                .foregroundColor(Color(uiColor: Smartisan.accent))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14))
                    .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                TextField("在这个列表里搜索", text: $keyword)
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

            if songs.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 34))
                        .foregroundColor(Color(uiColor: Smartisan.divider))
                    Text("这个列表还没有同步到本机")
                        .font(.system(size: 13))
                        .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(Array(visible.enumerated()), id: \.element.id) { _, song in
                        SongRow(song: song, isCurrent: player.currentSong?.id == song.id) {
                            let index = songs.firstIndex(where: { $0.id == song.id }) ?? 0
                            player.play(songs: songs, startIndex: index, fallbackCoverURL: fallbackCover, title: queueTitle)
                            NotificationCenter.default.post(name: .openPlayerRequested, object: nil)
                        }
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
    }
}
