import AVFoundation
import Foundation

/// 本地导入音乐：文件放在 Documents/LocalMusic，列表按文件名生成条目。
enum LocalMusicStore {
    static func folder() -> URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("LocalMusic", isDirectory: true)
    }

    private static var cache: [NetEaseSong] = []
    private static var cachedAt: Date = .distantPast

    /// 列表页会反复取，5 秒内走缓存，避免每次重绘都扫盘读时长。
    static func loadSongs() -> [NetEaseSong] {
        if Date().timeIntervalSince(cachedAt) < 5 {
            return cache
        }
        let songs = scan()
        cache = songs
        cachedAt = Date()
        return songs
    }

    private static func scan() -> [NetEaseSong] {
        let folder = folder()
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: nil
        ) else { return [] }
        let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "wav", "flac", "aiff", "caf"]
        return files
            .filter { audioExtensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { url in
                let asset = AVURLAsset(url: url)
                let durationMs = Int64(CMTimeGetSeconds(asset.duration) * 1000)
                return NetEaseSong(
                    id: Int64(url.path.hashValue) | 1 << 62,
                    name: url.deletingPathExtension().lastPathComponent,
                    artist: "本地导入",
                    album: "",
                    coverURL: "",
                    durationMs: durationMs > 0 ? durationMs : 0,
                    localFilePath: url.path
                )
            }
    }

    static func count() -> Int { loadSongs().count }

    static func invalidate() {
        cachedAt = .distantPast
    }
}
