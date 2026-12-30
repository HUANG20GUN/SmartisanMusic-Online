import Foundation

/// 侧载安装后「正在播放」卡片点不进 App 的修复（照 YTMACE v0.2.1，MIT）。
///
/// MediaRemote 会给「正在播放」记录一个 parent application（bundle id）。侧载重签名时，
/// 系统认定的 parent 往往是证书里那个 App ID / 旧记录，和磁盘上真实安装的
/// `com.smartisan.music.online.ios` 不一致 —— 点锁屏卡片或灵动岛时系统去找一个
/// 不存在的 App，表现就是「只放大、不进 App」，而且进 App 后岛也不收起。
///
/// YTMACE v0.2.1 的修法是把 parent application 指回 Info.plist 里的真实 Bundle ID：
/// `MRMediaRemoteGetLocalOrigin()` + `MRMediaRemoteSetParentApplication(origin, bundleID)`。
/// 这里搬同一套机制；符号取不到（系统版本差异 / 沙盒限制）就静默跳过，不影响播放。
enum NowPlayingParent {
    private typealias GetLocalOriginFn = @convention(c) () -> UnsafeMutableRawPointer?
    private typealias SetParentApplicationFn = @convention(c) (UnsafeMutableRawPointer?, CFStringRef) -> Void

    private static let fixer: (() -> Void)? = {
        let path = "/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote"
        guard let handle = dlopen(path, RTLD_LAZY) else { return nil }
        guard let originSymbol = dlsym(handle, "MRMediaRemoteGetLocalOrigin"),
              let setParentSymbol = dlsym(handle, "MRMediaRemoteSetParentApplication") else {
            return nil
        }
        let getOrigin = unsafeBitCast(originSymbol, to: GetLocalOriginFn.self)
        let setParent = unsafeBitCast(setParentSymbol, to: SetParentApplicationFn.self)
        guard let bundleID = Bundle.main.infoDictionary?["CFBundleIdentifier"] as? String,
              !bundleID.isEmpty else { return nil }
        return {
            guard let origin = getOrigin() else { return }
            setParent(origin, bundleID as CFString)
        }
    }()

    /// 是否成功拿到 MediaRemote 私有符号（取不到就说明这条修法在本机不可用）
    static var isAvailable: Bool { fixer != nil }

    /// 把「正在播放」的 parent application 指回本机真实 Bundle ID。
    static func apply() {
        guard let fixer else { return }
        if Thread.isMainThread {
            fixer()
        } else {
            DispatchQueue.main.async { fixer() }
        }
    }
}
