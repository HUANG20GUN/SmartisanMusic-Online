import Foundation

/// 播放相关开关。搓碟默认开，关掉后拖盘只转不动进度。
@MainActor
final class PlaybackSettings: ObservableObject {
    static let shared = PlaybackSettings()

    private static let scratchKey = "playback.scratchEnabled"

    @Published var scratchEnabled: Bool {
        didSet { UserDefaults.standard.set(scratchEnabled, forKey: Self.scratchKey) }
    }

    private init() {
        if UserDefaults.standard.object(forKey: Self.scratchKey) == nil {
            scratchEnabled = true
        } else {
            scratchEnabled = UserDefaults.standard.bool(forKey: Self.scratchKey)
        }
    }
}
