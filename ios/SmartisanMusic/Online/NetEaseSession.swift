import Foundation
import Security

/// 网易云登录态。MUSIC_U 等同账号密码：只放 Keychain，不写日志、不进任何快照。
final class NetEaseSession {
    static let shared = NetEaseSession()

    static let musicUKey = "MUSIC_U"
    static let csrfKey = "__csrf"

    private let service = "com.smartisan.music.online.ios.session"
    private let cookieAccount = "cookie"
    private let userIdAccount = "user_id"
    private let nicknameAccount = "nickname"
    private let lock = NSLock()

    private var cachedCookie: String?

    var cookie: String {
        get {
            lock.lock()
            defer { lock.unlock() }
            if let cachedCookie { return cachedCookie }
            let value = readKeychain(account: cookieAccount) ?? ""
            cachedCookie = value
            return value
        }
        set {
            lock.lock()
            cachedCookie = newValue
            lock.unlock()
            writeKeychain(account: cookieAccount, value: newValue)
        }
    }

    var userId: Int64 {
        get { Int64(readKeychain(account: userIdAccount) ?? "0") ?? 0 }
        set { writeKeychain(account: userIdAccount, value: String(newValue)) }
    }

    var nickname: String {
        get { readKeychain(account: nicknameAccount) ?? "" }
        set { writeKeychain(account: nicknameAccount, value: newValue) }
    }

    var isLoggedIn: Bool { !cookieValue(Self.musicUKey).isEmpty }

    /// cookie 串拆有序键值对，值里允许有 `=`，只按第一个 `=` 切分。
    func cookiePairs(raw: String? = nil) -> [(key: String, value: String)] {
        let source = raw ?? cookie
        var result: [(key: String, value: String)] = []
        source.split(separator: ";").forEach { segment in
            let part = segment.trimmingCharacters(in: .whitespaces)
            guard !part.isEmpty,
                  let index = part.firstIndex(of: "="),
                  index != part.startIndex else { return }
            let key = String(part[part.startIndex ..< index])
            let value = String(part[part.index(after: index) ..< part.endIndex])
            result.append((key, value))
        }
        return result
    }

    func cookieValue(_ name: String, raw: String? = nil) -> String {
        cookiePairs(raw: raw).first { $0.key == name }?.value ?? ""
    }

    /// 合并 Set-Cookie，只收 MUSIC_U / __csrf / NMTID / MUSIC_ 开头这几类凭证。
    func mergeSetCookies(_ headers: [String]) {
        guard !headers.isEmpty else { return }
        var pairs = cookiePairs().map { ($0.key, $0.value) }
        var changed = false
        for header in headers {
            let first = header.split(separator: ";", maxSplits: 1).first.map(String.init) ?? header
            guard let index = first.firstIndex(of: "="), index != first.startIndex else { continue }
            let name = String(first[first.startIndex ..< index]).trimmingCharacters(in: .whitespaces)
            let value = String(first[first.index(after: index) ..< first.endIndex])
                .trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            let lower = name.lowercased()
            let accepted = lower == "music_u" || lower == "__csrf" || lower == "nmtid" || lower.hasPrefix("music_")
            if accepted {
                if let existing = pairs.firstIndex(where: { $0.0 == name }) {
                    pairs[existing] = (name, value)
                } else {
                    pairs.append((name, value))
                }
                changed = true
            }
        }
        if changed {
            cookie = pairs.map { "\($0.0)=\($0.1)" }.joined(separator: "; ")
        }
    }

    func clearLogin() {
        cookie = ""
        userId = 0
        nickname = ""
        deleteKeychain(account: cookieAccount)
        deleteKeychain(account: userIdAccount)
        deleteKeychain(account: nicknameAccount)
    }

    // MARK: - Keychain

    private func readKeychain(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func writeKeychain(account: String, value: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var insert = query
            insert[kSecValueData as String] = data
            insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(insert as CFDictionary, nil)
        }
    }

    private func deleteKeychain(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
