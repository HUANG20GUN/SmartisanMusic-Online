import AVFoundation
import Foundation

/// 搓碟音：解码当前曲目附近 1.8 秒 PCM（照安卓 `ScratchPlaybackCycleMs`），
/// 用 AVAudioPlayerNode 循环播放，AVAudioUnitVarispeed 按拖动速度变速；
/// 倒放用一份反向 PCM 的 buffer 实现（Varispeed 本身只支持正速率）。
/// 解码或播放失败时由调用方退回「跳针式」（小步长 seek + 短暂播放）。
@MainActor
final class ScratchAudioEngine {
    static let shared = ScratchAudioEngine()

    enum Mode {
        case idle
        case pcm
        case jump
    }

    private(set) var mode: Mode = .idle
    /// 循环片段长度，照安卓 ScratchCycleDurationMs = 1800。
    private let cycleMs: Double = 1800
    private let sampleRate: Double = 44100

    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let varispeed = AVAudioUnitVarispeed()
    private var format: AVAudioFormat?
    private var attached = false

    private var forwardBuffer: AVAudioPCMBuffer?
    private var reverseBuffer: AVAudioPCMBuffer?
    private var preparedSongId: Int64 = 0
    private var preparedCenterMs: Int = -1
    private var preparedURL: String = ""
    private var playingReverse = false
    private var playing = false

    private var prepareTask: Task<Void, Never>?

    private init() {}

    // MARK: - 准备

    /// 预解码当前曲目在 positionMs 附近的循环片段；已在附近时直接复用。
    func warm(song: NetEaseSong, positionMs: Int, playURL: String?) {
        if preparedSongId == song.id,
           preparedURL == (playURL ?? ""),
           abs(preparedCenterMs - positionMs) < 8000,
           forwardBuffer != nil {
            return
        }
        prepareTask?.cancel()
        preparedSongId = song.id
        preparedURL = playURL ?? ""
        preparedCenterMs = positionMs
        forwardBuffer = nil
        reverseBuffer = nil
        mode = .idle

        prepareTask = Task { @MainActor in
            guard let fileURL = await ensureLocalFile(song: song, playURL: playURL) else {
                mode = .jump
                return
            }
            if Task.isCancelled { return }
            let centerSeconds = Double(positionMs) / 1000
            let start = max(0, centerSeconds - cycleMs / 2000)
            let result = await ScratchDecoder.decode(
                fileURL: fileURL,
                startSeconds: start,
                durationSeconds: cycleMs / 1000,
                sampleRate: sampleRate
            )
            if Task.isCancelled { return }
            guard let result else {
                mode = .jump
                return
            }
            forwardBuffer = makeBuffer(samples: result, reversed: false)
            reverseBuffer = makeBuffer(samples: result, reversed: true)
            mode = forwardBuffer == nil ? .jump : .pcm
        }
    }

    /// 在线曲目先落成本地文件再解码；本地导入直接用原文件。
    private func ensureLocalFile(song: NetEaseSong, playURL: String?) async -> URL? {
        if let path = song.localFilePath {
            let url = path.hasPrefix("file://") ? URL(string: path) : URL(fileURLWithPath: path)
            if let url, FileManager.default.fileExists(atPath: url.path) { return url }
        }
        guard let playURL, let remote = URL(string: playURL) else { return nil }
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let folder = caches.appendingPathComponent("scratch", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ext = remote.pathExtension.isEmpty ? "mp3" : remote.pathExtension
        let file = folder.appendingPathComponent("\(song.id).\(ext)")
        if FileManager.default.fileExists(atPath: file.path),
           let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int,
           size > 64 * 1024 {
            return file
        }
        guard let data = await NetEaseHTTP.shared.download(playURL, timeout: 15), data.count > 32 * 1024 else {
            return nil
        }
        guard (try? data.write(to: file, options: .atomic)) != nil else { return nil }
        return file
    }

    private func makeBuffer(samples: [Float], reversed: Bool) -> AVAudioPCMBuffer? {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else { return nil }
        self.format = format
        let frames = samples.count / 2
        guard frames > 256 else { return nil }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else {
            return nil
        }
        buffer.frameLength = AVAudioFrameCount(frames)
        guard let channels = buffer.floatChannelData else { return nil }
        if reversed {
            for frame in 0 ..< frames {
                let src = frames - 1 - frame
                channels[0][frame] = samples[src * 2]
                channels[1][frame] = samples[src * 2 + 1]
            }
        } else {
            for frame in 0 ..< frames {
                channels[0][frame] = samples[frame * 2]
                channels[1][frame] = samples[frame * 2 + 1]
            }
        }
        return buffer
    }

    // MARK: - 播放控制

    /// direction > 0 正放，< 0 倒放；rate 是相对原速的倍率。
    func begin(direction: Float, rate: Float) {
        guard mode == .pcm else { return }
        guard ensureEngine() else {
            mode = .jump
            return
        }
        let reverse = direction < 0
        if !playing || reverse != playingReverse {
            playerNode.stop()
            let buffer = reverse ? reverseBuffer : forwardBuffer
            guard let buffer else {
                mode = .jump
                return
            }
            playerNode.scheduleBuffer(buffer, at: nil, options: .loops, completionHandler: nil)
            playingReverse = reverse
            playing = true
        }
        varispeed.rate = clampedRate(rate)
        if !playerNode.isPlaying { playerNode.play() }
    }

    func update(direction: Float, rate: Float) {
        begin(direction: direction, rate: rate)
    }

    func stop() {
        playing = false
        playerNode.stop()
    }

    private func clampedRate(_ rate: Float) -> Float {
        min(max(rate, 0.35), 3.6)
    }

    private func ensureEngine() -> Bool {
        if attached {
            if !engine.isRunning { try? engine.start() }
            return engine.isRunning
        }
        guard let format else { return false }
        engine.attach(playerNode)
        engine.attach(varispeed)
        engine.connect(playerNode, to: varispeed, format: format)
        engine.connect(varispeed, to: engine.mainMixerNode, format: format)
        attached = true
        do {
            try engine.start()
            return engine.isRunning
        } catch {
            attached = false
            return false
        }
    }
}

/// AVAssetReader 解码指定区间为 Float32 非交错 PCM。
enum ScratchDecoder {
    static func decode(
        fileURL: URL,
        startSeconds: Double,
        durationSeconds: Double,
        sampleRate: Double
    ) async -> [Float]? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: decodeSync(
                    fileURL: fileURL,
                    startSeconds: startSeconds,
                    durationSeconds: durationSeconds,
                    sampleRate: sampleRate
                ))
            }
        }
    }

    private static func decodeSync(
        fileURL: URL,
        startSeconds: Double,
        durationSeconds: Double,
        sampleRate: Double
    ) -> [Float]? {
        let asset = AVURLAsset(url: fileURL)
        guard let track = asset.tracks(withMediaType: .audio).first else { return nil }
        guard let reader = try? AVAssetReader(asset: asset) else { return nil }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: true,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 2,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        let startTime = CMTime(seconds: max(0, startSeconds), preferredTimescale: 1000)
        reader.timeRange = CMTimeRange(start: startTime, duration: CMTime(seconds: durationSeconds, preferredTimescale: 1000))
        guard reader.startReading() else { return nil }

        var left: [Float] = []
        var right: [Float] = []
        let target = Int(sampleRate * durationSeconds)
        left.reserveCapacity(target)
        right.reserveCapacity(target)

        while let sample = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            guard length > 0 else { continue }
            var data = [UInt8](repeating: 0, count: length)
            let status = data.withUnsafeMutableBytes { raw -> OSStatus in
                guard let base = raw.baseAddress else { return -1 }
                return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: base)
            }
            guard status == noErr else { continue }
            data.withUnsafeBytes { raw in
                let floats = raw.bindMemory(to: Float.self)
                let frames = floats.count / 2
                var index = 0
                while index < frames {
                    left.append(floats[index * 2])
                    right.append(floats[index * 2 + 1])
                    index += 1
                }
            }
            if left.count >= target { break }
        }
        reader.cancelReading()
        let frames = min(left.count, right.count, target)
        guard frames > 1024 else { return nil }
        var interleaved = [Float](repeating: 0, count: frames * 2)
        for i in 0 ..< frames {
            interleaved[i * 2] = left[i]
            interleaved[i * 2 + 1] = right[i]
        }
        return interleaved
    }
}
