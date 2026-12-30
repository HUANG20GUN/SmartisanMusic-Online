import Foundation

/// 直连 music.163.com 的 weapi 客户端。所有 cookie 手动维护，禁用系统 cookie 管理。
final class NetEaseHTTP {
    static let shared = NetEaseHTTP()

    private let baseURL = "https://music.163.com"
    private let referer = "https://music.163.com/"
    private let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 " +
        "(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36 Edg/124.0.0.0"

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 15
        return URLSession(configuration: config)
    }()

    func post(_ path: String, params: [String: Any] = [:]) async throws -> [String: Any] {
        var payload: [String: Any] = [:]
        for (key, value) in params {
            if let flag = value as? Bool {
                payload[key] = flag
            } else if let number = value as? Int {
                payload[key] = number
            } else if let number = value as? Double {
                payload[key] = number
            } else if value is NSNull {
                payload[key] = NSNull()
            } else {
                payload[key] = String(describing: value)
            }
        }
        payload["csrf_token"] = NetEaseSession.shared.cookieValue(NetEaseSession.csrfKey)

        let json = try JSONSerialization.data(withJSONObject: payload, options: [])
        let jsonText = String(data: json, encoding: .utf8) ?? "{}"
        let encrypted = Weapi.encrypt(jsonText)

        guard let url = URL(string: "\(baseURL)/weapi/\(path.hasPrefix("/") ? String(path.dropFirst()) : path)") else {
            throw NetEaseError.badURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue(referer, forHTTPHeaderField: "Referer")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(cookieHeader(), forHTTPHeaderField: "Cookie")
        request.timeoutInterval = 15
        let body = "params=\(percentEncode(encrypted.params))&encSecKey=\(percentEncode(encrypted.encSecKey))"
        request.httpBody = Data(body.utf8)

        NetEaseAPI.lastRequestFailed = false
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            NetEaseAPI.lastRequestFailed = true
            throw error
        }
        if let http = response as? HTTPURLResponse {
            mergeCookies(http)
            guard (200 ... 299).contains(http.statusCode) else {
                throw NetEaseError.http(http.statusCode)
            }
        }
        guard !data.isEmpty else { throw NetEaseError.emptyBody }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NetEaseError.decode
        }
        return object
    }

    /// 封面/音频等二进制资源，失败返回 nil，不抛错。
    func download(_ rawURL: String, timeout: TimeInterval = 12) async -> Data? {
        guard rawURL.hasPrefix("http://") || rawURL.hasPrefix("https://"),
              let url = URL(string: rawURL) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: request) else { return nil }
        if let http = response as? HTTPURLResponse, !(200 ... 299).contains(http.statusCode) {
            return nil
        }
        return data
    }

    private func cookieHeader() -> String {
        var pairs = NetEaseSession.shared.cookiePairs()
        let names = Set(pairs.map(\.key))
        if !names.contains("os") { pairs.append(("os", "pc")) }
        if !names.contains("appver") { pairs.append(("appver", "3.0.18.203152")) }
        if !names.contains("channel") { pairs.append(("channel", "netease")) }
        return pairs.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
    }

    private func mergeCookies(_ response: HTTPURLResponse) {
        var headers: [String] = []
        for (key, value) in response.allHeaderFields {
            guard let name = key as? String, name.lowercased() == "set-cookie" else { continue }
            if let text = value as? String {
                headers.append(text)
            }
        }
        // 系统可能把多条 Set-Cookie 合并进一个字符串，按 cookie 名边界再切一次
        var split: [String] = []
        for header in headers {
            split.append(contentsOf: header.components(separatedBy: ", "))
        }
        NetEaseSession.shared.mergeSetCookies(split.isEmpty ? headers : split)
    }

    private func percentEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

enum NetEaseError: LocalizedError {
    case badURL
    case http(Int)
    case emptyBody
    case decode
    case needLogin

    var errorDescription: String? {
        switch self {
        case .badURL: return "接口地址无效"
        case let .http(code): return "网易云接口 HTTP \(code)"
        case .emptyBody: return "网易云接口返回空内容"
        case .decode: return "网易云返回内容解析失败"
        case .needLogin: return "登录已过期，请重新扫码登录"
        }
    }
}
