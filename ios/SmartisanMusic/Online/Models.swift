import Foundation

struct NetEaseSong: Codable, Identifiable, Hashable {
    let id: Int64
    var name: String
    var artist: String
    var album: String
    var coverURL: String
    var durationMs: Int64
    /// 本地导入的文件路径（在线歌曲为空）
    var localFilePath: String? = nil

    var durationText: String {
        let total = max(0, durationMs / 1000)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

struct NetEasePlaylist: Codable, Identifiable, Hashable {
    let id: Int64
    var name: String
    var coverURL: String
    var trackCount: Int
    var isLiked: Bool
    var isCreatedByMe: Bool
}

struct NetEaseAccount {
    var userId: Int64
    var nickname: String
}

/// 本地持久化的同步结果。断网时列表照常可看，播放仍需联网解析地址。
struct OnlineLibrarySnapshot: Codable {
    var updatedAt: Date = .distantPast
    var daily: [NetEaseSong] = []
    var likedPlaylistId: Int64 = 0
    var liked: [NetEaseSong] = []
    var cloud: [NetEaseSong] = []
    /// 自建歌单，键是歌单 id
    var createdPlaylists: [NetEasePlaylist] = []
    var playlistSongs: [Int64: [NetEaseSong]] = [:]

    var allSongsDeduped: [NetEaseSong] {
        var seen = Set<Int64>()
        var result: [NetEaseSong] = []
        let pools = [daily, liked, cloud] + createdPlaylists.map { playlistSongs[$0.id] ?? [] }
        for pool in pools {
            for song in pool where !seen.contains(song.id) {
                seen.insert(song.id)
                result.append(song)
            }
        }
        return result
    }
}

enum RepeatMode: String, Codable {
    case sequential
    case shuffle
    case single

    var next: RepeatMode {
        switch self {
        case .sequential: return .shuffle
        case .shuffle: return .single
        case .single: return .sequential
        }
    }

    var title: String {
        switch self {
        case .sequential: return "列表循环"
        case .shuffle: return "随机播放"
        case .single: return "单曲循环"
        }
    }
}
