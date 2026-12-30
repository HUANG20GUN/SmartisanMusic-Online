import Foundation

/// 网易云业务接口。路径与参数与安卓 `NetEaseApi.kt` 逐字一致。
enum NetEaseAPI {
    static let likedPlaylistSpecialType = 5
    private static let urlBatchSize = 100
    private static let songDetailBatchSize = 500
    private static let playlistTrackLimit = 1000
    private static let qualityLevel = "exhigh"
    /// 最近一次请求是否网络层失败（用于把「网络失败」和「没版权」区分开）
    static var lastRequestFailed = false

    // MARK: - 登录

    static func qrKey() async throws -> String {
        let json = try await NetEaseHTTP.shared.post("login/qrcode/unikey", params: ["type": "3"])
        guard let key = json["unikey"] as? String, !key.isEmpty else {
            throw NetEaseError.decode
        }
        return key
    }

    /// 800 过期、801 等待、802 已扫码、803 成功
    static func qrCheck(key: String) async throws -> Int {
        let json = try await NetEaseHTTP.shared.post(
            "login/qrcode/client/login",
            params: ["key": key, "type": "3"]
        )
        return code(json)
    }

    static func sendCaptcha(phone: String) async -> Bool {
        do {
            let json = try await NetEaseHTTP.shared.post(
                "sms/captcha/sent",
                params: ["cellphone": phone, "ctcode": "86"]
            )
            return code(json) == 200
        } catch {
            return false
        }
    }

    static func loginByCaptcha(phone: String, captcha: String) async -> Bool {
        do {
            let json = try await NetEaseHTTP.shared.post(
                "w/login/cellphone",
                params: [
                    "type": "1",
                    "https": "true",
                    "phone": phone,
                    "countrycode": "86",
                    "captcha": captcha,
                    "rememberLogin": "true",
                ]
            )
            return code(json) == 200
        } catch {
            return false
        }
    }

    static func fetchAccount() async -> NetEaseAccount? {
        guard let json = try? await NetEaseHTTP.shared.post("nuser/account/get") else { return nil }
        guard let profile = json["profile"] as? [String: Any],
              let userId = int64(profile["userId"]), userId > 0 else { return nil }
        return NetEaseAccount(userId: userId, nickname: profile["nickname"] as? String ?? "")
    }

    /// 冷启动校验：拿不到 userId 视为登录过期。
    static func loginStatus() async -> Bool {
        guard let json = try? await NetEaseHTTP.shared.post("w/nuser/account/get") else { return false }
        if code(json) == NetEaseAPI.needLoginCode { return false }
        if let profile = json["profile"] as? [String: Any], let userId = int64(profile["userId"]), userId > 0 {
            return true
        }
        return false
    }

    static let needLoginCode = 301

    @discardableResult
    static func refreshLogin() async -> Bool {
        guard NetEaseSession.shared.isLoggedIn else { return false }
        guard let json = try? await NetEaseHTTP.shared.post("login/token/refresh") else { return false }
        return code(json) == 200
    }

    // MARK: - 歌单

    static func myPlaylists() async throws -> [NetEasePlaylist] {
        let json = try await NetEaseHTTP.shared.post(
            "user/playlist",
            params: [
                "uid": String(NetEaseSession.shared.userId),
                "limit": String(playlistTrackLimit),
                "offset": "0",
                "includeVideo": "false",
            ]
        )
        guard let array = json["playlist"] as? [[String: Any]] else { return [] }
        let myId = NetEaseSession.shared.userId
        return array.compactMap { item in
            guard let id = int64(item["id"]), id > 0 else { return nil }
            let creatorId = int64((item["creator"] as? [String: Any])?["userId"]) ?? 0
            let subscribed = item["subscribed"] as? Bool ?? false
            return NetEasePlaylist(
                id: id,
                name: item["name"] as? String ?? "",
                coverURL: item["coverImgUrl"] as? String ?? "",
                trackCount: (item["trackCount"] as? NSNumber)?.intValue ?? 0,
                isLiked: (item["specialType"] as? NSNumber)?.intValue == likedPlaylistSpecialType,
                isCreatedByMe: !subscribed && creatorId == myId
            )
        }
    }

    static func playlistTracks(playlistId: Int64) async -> [NetEaseSong] {
        guard playlistId > 0 else { return [] }
        guard let detail = try? await NetEaseHTTP.shared.post(
            "v6/playlist/detail",
            params: ["id": String(playlistId), "n": String(playlistTrackLimit), "s": "8"]
        ) else { return [] }
        guard let playlist = detail["playlist"] as? [String: Any] else { return [] }
        if let trackIds = playlist["trackIds"] as? [[String: Any]], !trackIds.isEmpty {
            var ids: [Int64] = []
            for item in trackIds {
                if let id = int64(item["id"]), id > 0 { ids.append(id) }
                if ids.count >= playlistTrackLimit { break }
            }
            return await songDetails(ids)
        }
        if let tracks = playlist["tracks"] as? [[String: Any]] {
            return tracks.compactMap(parseSong)
        }
        return []
    }

    static func songDetails(_ ids: [Int64]) async -> [NetEaseSong] {
        guard !ids.isEmpty else { return [] }
        var result: [Int64: NetEaseSong] = [:]
        var start = 0
        while start < ids.count {
            let end = min(start + songDetailBatchSize, ids.count)
            let batch = Array(ids[start ..< end])
            let condition = "[" + batch.map { "{\"id\":\($0)}" }.joined(separator: ",") + "]"
            if let json = try? await NetEaseHTTP.shared.post("v3/song/detail", params: ["c": condition]),
               let songs = json["songs"] as? [[String: Any]] {
                for item in songs {
                    if let song = parseSong(item) { result[song.id] = song }
                }
            }
            start = end
        }
        return ids.compactMap { result[$0] }
    }

    // MARK: - 每日推荐 / 搜索 / 红心 / 云盘 / 歌词

    static func dailySongs() async -> [NetEaseSong] {
        guard let json = try? await NetEaseHTTP.shared.post("v3/discovery/recommend/songs"),
              let data = json["data"] as? [String: Any],
              let array = data["dailySongs"] as? [[String: Any]] else { return [] }
        return array.compactMap(parseSong)
    }

    static func searchSongs(_ keyword: String) async -> [NetEaseSong] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard let json = try? await NetEaseHTTP.shared.post(
            "search/get",
            params: ["s": trimmed, "type": "1", "limit": "40", "offset": "0"]
        ) else { return [] }
        guard let result = json["result"] as? [String: Any],
              let songs = result["songs"] as? [[String: Any]] else { return [] }
        return songs.compactMap(parseSong)
    }

    static func likedIds() async -> Set<Int64> {
        guard let json = try? await NetEaseHTTP.shared.post(
            "song/like/get",
            params: ["uid": String(NetEaseSession.shared.userId)]
        ) else { return [] }
        var ids = Set<Int64>()
        if let array = json["ids"] as? [Any] {
            for item in array {
                if let value = int64(item), value > 0 { ids.insert(value) }
            }
        }
        return ids
    }

    static func like(songId: Int64, liked: Bool) async -> Bool {
        guard songId > 0 else { return false }
        guard let json = try? await NetEaseHTTP.shared.post(
            "radio/like",
            params: ["alg": "itembased", "trackId": String(songId), "like": liked, "time": "3"]
        ) else { return false }
        return code(json) == 200
    }

    /// 收藏到歌单：weapi `playlist/manipulate/tracks`，op=add。
    /// 网易云要求 trackIds 传 JSON 数组字符串，imme 立即生效。
    static func addTrack(playlistId: Int64, songId: Int64) async -> (ok: Bool, alreadyThere: Bool, message: String) {
        guard playlistId > 0, songId > 0 else { return (false, false, "歌单或歌曲无效") }
        guard let json = try? await NetEaseHTTP.shared.post(
            "playlist/manipulate/tracks",
            params: [
                "op": "add",
                "pid": String(playlistId),
                "trackIds": "[\(songId)]",
                "imme": "true",
            ]
        ) else {
            return (false, false, "网络请求失败，稍后重试")
        }
        if code(json) == needLoginCode {
            return (false, false, "登录已过期，请重新登录")
        }
        if code(json) == 200 {
            return (true, false, "")
        }
        let message = (json["message"] as? String) ?? ""
        let bodyCode = (json["body"] as? [String: Any]).flatMap { ($0["code"] as? NSNumber)?.intValue }
        if bodyCode == 200 { return (true, false, "") }
        if bodyCode == 502 || bodyCode == 521 || message.contains("已") || message.contains("重复") {
            return (false, true, "已在歌单中")
        }
        return (false, false, message.isEmpty ? "加入失败（code \(code(json))）" : message)
    }

    static func cloudSongs() async -> [NetEaseSong] {
        var result: [Int64: NetEaseSong] = [:]
        var offset = 0
        let limit = 200
        while offset < 2000 {
            guard let json = try? await NetEaseHTTP.shared.post(
                "v1/cloud/get",
                params: ["limit": String(limit), "offset": String(offset)]
            ) else { break }
            guard let array = json["data"] as? [[String: Any]] else { break }
            if array.isEmpty { break }
            for item in array {
                let songObject = (item["simpleSong"] as? [String: Any])
                    ?? (item["song"] as? [String: Any])
                    ?? item
                if let song = parseSong(songObject) { result[song.id] = song }
            }
            if array.count < limit { break }
            offset += limit
        }
        return Array(result.values)
    }

    static func lyric(songId: Int64) async -> String? {
        guard songId > 0 else { return nil }
        guard let json = try? await NetEaseHTTP.shared.post(
            "song/lyric",
            params: ["id": String(songId), "tv": "-1", "lv": "-1", "rv": "-1", "kv": "-1", "_nmclfl": "1"]
        ) else { return nil }
        func pick(_ node: String) -> String? {
            guard let object = json[node] as? [String: Any] else { return nil }
            let text = object["lyric"] as? String ?? ""
            return text.isEmpty || text == "null" ? nil : text
        }
        return pick("yrc") ?? pick("lrc")
    }

    // MARK: - 播放地址

    static func songURLs(_ ids: [Int64], level: String = qualityLevel) async -> [Int64: String] {
        guard !ids.isEmpty else { return [:] }
        var result: [Int64: String] = [:]
        var unique: [Int64] = []
        var seen = Set<Int64>()
        for id in ids where !seen.contains(id) {
            seen.insert(id)
            unique.append(id)
        }
        var index = 0
        while index < unique.count {
            let end = min(index + urlBatchSize, unique.count)
            let batch = Array(unique[index ..< end])
            let idsText = "[" + batch.map(String.init).joined(separator: ",") + "]"
            if let json = try? await NetEaseHTTP.shared.post(
                "song/enhance/player/url/v1",
                params: ["ids": idsText, "level": level, "encodeType": "flac"]
            ), let array = json["data"] as? [[String: Any]] {
                for item in array {
                    guard let id = int64(item["id"]), id > 0 else { continue }
                    let url = item["url"] as? String ?? ""
                    if url.hasPrefix("http") { result[id] = url }
                }
            }
            index = end
        }
        return result
    }

    // MARK: - 解析

    static func code(_ json: [String: Any]) -> Int {
        (json["code"] as? NSNumber)?.intValue ?? 0
    }

    static func int64(_ value: Any?) -> Int64? {
        if let number = value as? NSNumber { return number.int64Value }
        if let text = value as? String { return Int64(text) }
        return nil
    }

    static func parseSong(_ item: [String: Any]) -> NetEaseSong? {
        guard let id = int64(item["id"]), id > 0 else { return nil }
        var artist = ""
        if let array = item["ar"] as? [[String: Any]] {
            artist = joinNames(array)
        } else if let array = item["artists"] as? [[String: Any]] {
            artist = joinNames(array)
        }
        let albumObject = (item["al"] as? [String: Any]) ?? (item["album"] as? [String: Any])
        var duration = int64(item["dt"]) ?? 0
        if duration <= 0 { duration = int64(item["duration"]) ?? 0 }
        return NetEaseSong(
            id: id,
            name: item["name"] as? String ?? "",
            artist: artist,
            album: albumObject?["name"] as? String ?? "",
            coverURL: albumObject?["picUrl"] as? String ?? "",
            durationMs: duration
        )
    }

    private static func joinNames(_ array: [[String: Any]]) -> String {
        array.compactMap { ($0["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } }
            .joined(separator: "/")
    }
}
