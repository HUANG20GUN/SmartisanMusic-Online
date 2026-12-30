import AVFoundation
import Foundation

/// 搓碟音引擎：照安卓 `ScratchSoundController.kt` 的取样模型重写。
///
/// 与旧实现（固定 1.8s 片段循环 + Varispeed）的区别：
/// - 按住盘面解当前进度 **-12s .. +18s** 的 PCM 窗口（30s，44100Hz 立体声 Float32）；
/// - `AVAudioEngine` + `AVAudioSourceNode` 自定义渲染回调，播放头按 **拖动映射的目标进度** 定位，
///   每输出一帧前进 `rate` 个源帧（正负号=方向），线性插值取样、增益 1.08；
/// - 速率公式照安卓 `scratchPlaybackRatePermille`：`1800 × |Δ角度| / (360 × Δt)`，上限 6 倍；
/// - 位置距窗口边缘 < 4s 时异步入新窗口，换窗期间继续用旧 buffer，声音不断；
/// - 解码或引擎失败 → `mode = .jump`，由调用方退回「跳针式」（120ms 一次 seek + 保持出声）。
final class ScratchAudioEngine {
    static let shared = ScratchAudioEngine()

    enum Mode: Equatable {
        case idle
        case pcm
        case jump
    }

    /// 只有主线程写；渲染回调不读它。
    private(set) var mode: Mode = .idle

    // 常量，照安卓
    private let cycleMs: Double = 1800
    private let windowBeforeMs: Int = 12_000
    private let windowAfterMs: Int = 18_000
    private let refreshDistanceMs: Int = 4_000
    private let maxRatePermille: Double = 6_000
    private let outputGain: Float = 1.08
    private let outputSampleRate: Double = 44_100

    private let engine = AVAudioEngine()
    private var sourceNode: AVAudioSourceNode?
    private var format: AVAudioFormat?
    private var attached = false

    // 共享状态（渲染回调与主线程/解码线程之间）
    private let lock = NSLock()
    private var sharedBuffer: ScratchBuffer?
    private var sharedPlaying = false
    private var sharedPositionMs = 0
    private var sharedRate: Double = 0
    private var sharedResetGeneration = 0

    // 只在音频渲染线程访问
    private var cursor: Double = 0
    private var appliedBufferId: Int = -1
    private var appliedResetGeneration: Int = -1

    // 解码调度（主线程 + 后台）
    private let decodeQueue = DispatchQueue(label: "scratch.decode", qos: .userInitiated)
    private var decoding = false
    private var pendingPositionMs: Int?
    private var currentSourceKey = ""
    private var currentFileURL: URL?
    private var lastRefreshRequestAt = Date.distantPast
    private var prepareToken = 0

    private init() {}

    // MARK: - 对外接口

    /// 按住盘面时调用：后台拿本地文件 + 解窗口，全程不阻塞主线程。
    func warm(song: NetEaseSong, positionMs: Int, playURL: String?) {
        prepareToken += 1
        let token = prepareToken
        decoding = true
        pendingPositionMs = nil
        decodeQueue.async { [weak self] in
            guard let self else { return }
            guard let fileURL = self.ensureLocalFile(song: song, playURL: playURL) else {
                DispatchQueue.main.async {
                    guard self.prepareToken == token else { return }
                    self.decoding = false
                    self.mode = .jump
                }
                return
            }
            let start = max(0, positionMs - self.windowBeforeMs)
            let samples = ScratchPCMDecoder.decodeWindow(
                fileURL: fileURL,
                startMs: start,
                durationMs: self.windowBeforeMs + self.windowAfterMs,
                sampleRate: self.outputSampleRate
            )
            DispatchQueue.main.async {
                guard self.prepareToken == token else { return }
                self.decoding = false
                self.currentSourceKey = fileURL.path
                self.currentFileURL = fileURL
                if let samples, samples.count > 2048 {
                    let buffer = ScratchBuffer(
                        sourceKey: fileURL.path,
                        sampleRate: self.outputSampleRate,
                        windowStartMs: start,
                        frames: samples
                    )
                    self.lock.lock()
                    self.sharedBuffer = buffer
                    self.lock.unlock()
                    self.mode = .pcm
                } else {
                    self.mode = .jump
                }
                if let pending = self.pendingPositionMs {
                    self.pendingPositionMs = nil
                    self.requestWindow(positionMs: pending, force: true)
                }
            }
        }
    }

    /// 开始出声：位置对齐到 positionMs。
    func begin(positionMs: Int) {
        lock.lock()
        sharedPositionMs = max(0, positionMs)
        sharedPlaying = true
        sharedRate = 0
        sharedResetGeneration += 1
        lock.unlock()
        guard ensureEngine() else {
            mode = .jump
            return
        }
        if mode == .idle { mode = .pcm }
    }

    /// 拖动每一帧调用：目标进度 + 角度增量 + 帧间隔。
    /// 速率照安卓 `scratchPlaybackRatePermille`，上限 6 倍。
    func update(positionMs: Int, deltaAngleDegrees: Double, deltaTimeMs: Double) {
        let magnitude = abs(deltaAngleDegrees)
        var rate: Double = 0
        if magnitude >= 0.05 {
            let clampedDelta = min(max(deltaTimeMs, 8), 72)
            let permille = cycleMs * magnitude / (360 * clampedDelta) * 1000
            rate = min(permille, maxRatePermille) / 1000
            if deltaAngleDegrees < 0 { rate = -rate }
        }
        lock.lock()
        sharedPositionMs = max(0, positionMs)
        sharedRate = rate
        if rate == 0 { sharedResetGeneration += 1 }
        lock.unlock()
        requestWindow(positionMs: positionMs, force: false)
    }

    func stop() {
        lock.lock()
        sharedPlaying = false
        sharedRate = 0
        lock.unlock()
    }

    func release() {
        stop()
        if attached, engine.isRunning { engine.stop() }
    }

    // MARK: - 窗口解码

    private func requestWindow(positionMs: Int, force: Bool) {
        guard mode != .jump, let fileURL = currentFileURL else { return }
        lock.lock()
        let current = sharedBuffer
        lock.unlock()

        if !force, let current, current.covers(positionMs), !current.needsRefresh(positionMs) {
            return
        }
        if decoding {
            pendingPositionMs = positionMs
            return
        }
        // 换窗节流：0.6s 内不重复发起（force 除外）
        if !force, Date().timeIntervalSince(lastRefreshRequestAt) < 0.6, let current, current.covers(positionMs) {
            return
        }
        lastRefreshRequestAt = Date()
        decoding = true
        let start = max(0, positionMs - windowBeforeMs)
        let key = currentSourceKey
        decodeQueue.async { [weak self] in
            guard let self else { return }
            let samples = ScratchPCMDecoder.decodeWindow(
                fileURL: fileURL,
                startMs: start,
                durationMs: self.windowBeforeMs + self.windowAfterMs,
                sampleRate: self.outputSampleRate
            )
            DispatchQueue.main.async {
                self.decoding = false
                if let samples, samples.count > 2048, self.currentSourceKey == key {
                    let buffer = ScratchBuffer(
                        sourceKey: key,
                        sampleRate: self.outputSampleRate,
                        windowStartMs: start,
                        frames: samples
                    )
                    self.lock.lock()
                    self.sharedBuffer = buffer
                    self.lock.unlock()
                    if self.mode != .pcm { self.mode = .pcm }
                } else if self.mode == .pcm || self.mode == .idle {
                    // 解不出来就退跳针式，但不允许静音骗人
                    self.mode = .jump
                }
                if let pending = self.pendingPositionMs {
                    self.pendingPositionMs = nil
                    self.requestWindow(positionMs: pending, force: true)
                }
            }
        }
    }

    /// 在线曲目先落本地文件再解码；本地导入直接用原文件。
    private func ensureLocalFile(song: NetEaseSong, playURL: String?) -> URL? {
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
        guard let data = try? Data(contentsOf: remote, options: .mappedIfSafe), data.count > 32 * 1024 else {
            return nil
        }
        guard (try? data.write(to: file, options: .atomic)) != nil else { return nil }
        return file
    }

    // MARK: - 引擎与渲染回调

    private func ensureEngine() -> Bool {
        if attached {
            if !engine.isRunning {
                do { try engine.start() } catch { attached = false; return false }
            }
            return engine.isRunning
        }
        guard let format = AVAudioFormat(standardFormatWithSampleRate: outputSampleRate, channels: 2) else {
            return false
        }
        self.format = format
        let node = AVAudioSourceNode(format: format) { [weak self] _, _, frameCount, audioBufferList -> OSStatus in
            guard let self else { return noErr }
            return self.render(frameCount: frameCount, audioBufferList: audioBufferList)
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        sourceNode = node
        attached = true
        do {
            engine.prepare()
            try engine.start()
            return engine.isRunning
        } catch {
            attached = false
            return false
        }
    }

    private func render(frameCount: AVAudioFrameCount, audioBufferList: UnsafeMutablePointer<AudioBufferList>) -> OSStatus {
        let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
        func silence() {
            for buffer in abl {
                if let data = buffer.mData {
                    memset(data, 0, Int(buffer.mDataByteSize))
                }
            }
        }

        lock.lock()
        let buffer = sharedBuffer
        let playing = sharedPlaying
        let position = sharedPositionMs
        let rate = sharedRate
        let generation = sharedResetGeneration
        lock.unlock()

        guard playing, let buffer, abs(rate) > 0.001, buffer.frameCount > 8 else {
            silence()
            if playing, buffer == nil, mode != .jump {
                DispatchQueue.main.async { [weak self] in
                    self?.requestWindow(positionMs: position, force: false)
                }
            }
            return noErr
        }

        let targetCursor = buffer.sampleIndex(for: position)
        if appliedBufferId != buffer.id || appliedResetGeneration != generation {
            cursor = targetCursor
            appliedBufferId = buffer.id
            appliedResetGeneration = generation
        } else if abs(targetCursor - cursor) > outputSampleRate * 0.06 {
            // 手指位置和播放头差太多时直接对齐，保证「拖到哪听到哪」
            cursor = targetCursor
        }

        let step = rate
        let lastFrame = buffer.frameCount - 1
        let channels = abl.count
        let leftPtr = abl.count > 0 ? abl[0].mData?.assumingMemoryBound(to: Float.self) : nil
        let rightPtr = abl.count > 1 ? abl[1].mData?.assumingMemoryBound(to: Float.self) : leftPtr
        guard let leftPtr, let rightPtr else {
            silence()
            return noErr
        }
        let samples = buffer.frames
        let n = Int(frameCount)
        for frame in 0 ..< n {
            let index = cursor
            if index < 0 || index > Double(lastFrame) {
                leftPtr[frame] = 0
                rightPtr[frame] = 0
                continue
            }
            let base = Int(index)
            let next = min(base + 1, lastFrame)
            let frac = Float(index - Double(base))
            let l0 = samples[base * 2]
            let r0 = samples[base * 2 + 1]
            let l1 = samples[next * 2]
            let r1 = samples[next * 2 + 1]
            leftPtr[frame] = min(max((l0 + (l1 - l0) * frac) * outputGain, -1), 1)
            rightPtr[frame] = min(max((r0 + (r1 - r0) * frac) * outputGain, -1), 1)
            cursor += step
        }
        if channels > 2 {
            for extra in 2 ..< channels {
                if let data = abl[extra].mData { memset(data, 0, Int(abl[extra].mDataByteSize)) }
            }
        }

        // 越界或跑到窗口边缘时补窗（异步，声音不断）
        let positionNow = buffer.ms(forSample: cursor)
        if positionNow < buffer.windowStartMs || positionNow > buffer.windowEndMs {
            DispatchQueue.main.async { [weak self] in
                self?.requestWindow(positionMs: position, force: true)
            }
        }
        return noErr
    }
}

/// 解码出来的 PCM 窗口：44100Hz 立体声交错 Float32。
final class ScratchBuffer {
    let id: Int
    let sourceKey: String
    let sampleRate: Double
    let windowStartMs: Int
    let frames: [Float]

    private static var nextId = 0

    init(sourceKey: String, sampleRate: Double, windowStartMs: Int, frames: [Float]) {
        ScratchBuffer.nextId += 1
        id = ScratchBuffer.nextId
        self.sourceKey = sourceKey
        self.sampleRate = sampleRate
        self.windowStartMs = windowStartMs
        self.frames = frames
    }

    var frameCount: Int { frames.count / 2 }

    var windowEndMs: Int {
        windowStartMs + Int(Double(frameCount) * 1000 / sampleRate)
    }

    func covers(_ positionMs: Int) -> Bool {
        positionMs >= windowStartMs && positionMs <= windowEndMs
    }

    /// 距离窗口任一边缘小于 4 秒就该换窗（窗口起点为 0 时不算左侧）
    func needsRefresh(_ positionMs: Int) -> Bool {
        (windowStartMs > 0 && positionMs - windowStartMs < 4_000)
            || (windowEndMs - positionMs < 4_000)
    }

    func sampleIndex(for positionMs: Int) -> Double {
        let localMs = Double(max(positionMs, windowStartMs) - windowStartMs)
        let index = localMs * sampleRate / 1000
        return min(max(index, 0), Double(max(frameCount - 1, 0)))
    }

    func ms(forSample sample: Double) -> Int {
        Int(Double(windowStartMs) + sample * 1000 / sampleRate)
    }
}

/// AVAssetReader 解指定区间为 44100Hz 立体声交错 Float32。
enum ScratchPCMDecoder {
    static func decodeWindow(
        fileURL: URL,
        startMs: Int,
        durationMs: Int,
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
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 2,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)

        let assetDuration = asset.duration
        let assetMs = assetDuration.isNumeric ? Int(CMTimeGetSeconds(assetDuration) * 1000) : 0
        let start = max(0, startMs)
        let end = assetMs > 0 ? min(start + durationMs, assetMs) : start + durationMs
        guard end > start else { return nil }
        reader.timeRange = CMTimeRange(
            start: CMTime(value: CMTimeValue(start), timescale: 1000),
            duration: CMTime(value: CMTimeValue(end - start), timescale: 1000)
        )
        guard reader.startReading() else { return nil }

        let expectedFrames = Int(sampleRate * Double(end - start) / 1000)
        var result = [Float]()
        result.reserveCapacity(expectedFrames * 2)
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
                result.append(contentsOf: floats)
            }
            if result.count >= expectedFrames * 2 { break }
        }
        reader.cancelReading()
        guard result.count > 4096 else { return nil }
        return result
    }
}
