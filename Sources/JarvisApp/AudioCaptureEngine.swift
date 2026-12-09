import Accelerate
@preconcurrency import AVFoundation
import Darwin
import Foundation

public struct LiveAudioStats: Sendable {
    public let hasSpeech: Bool
    public let trailingSilenceMs: Int
    public let sampleCount: Int
    public let peakRMS: Double
    public let noiseFloor: Double
}

public enum AudioCaptureError: Error, LocalizedError {
    case noInputDevice
    case permissionDenied
    case emptyRecording
    case noSpeechDetected
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noInputDevice: return "Микрофон не найден"
        case .permissionDenied: return "Нет доступа к микрофону"
        case .emptyRecording: return "Пустая запись (тишина)"
        case .noSpeechDetected: return "Речь не обнаружена"
        case .writeFailed(let msg): return "Ошибка записи: \(msg)"
        }
    }
}

/// Crash-safe streaming 16 kHz mono Int16 RIFF WAV writer with zero AVAudioConverter dependency.
/// Handles any hardware mic format (e.g., 32 kHz 2-ch USB OBSBOT, 48 kHz built-in, 16 kHz AirPods HFP)
/// via deterministic downmix + linear interpolation on copied tap frames.
private final class StreamingWavWriter {
    let url: URL
    private let handle: FileHandle
    private var totalPCMBytes: UInt32 = 0
    private var resamplePhase: Double = 0
    private var lastSample: Float = 0
    private var hasLastSample: Bool = false
    private(set) var writeError: Error?

    // Adaptive 20ms VAD energy tracker (320 samples @ 16 kHz) + in-memory PCM buffer for <0.3ms live snapshots
    private var livePCM = Data()
    private var vadSumSq: Double = 0
    private var vadWindowSamples: Int = 0
    private var currentVoicedRun: Int = 0
    private var trailingSilenceFrames: Int = 0
    private var noiseFloor: Double = 0.0010
    private var warmupFrames: Int = 0
    private(set) var hasDetectedSpeech: Bool = false
    private(set) var voicedFrameCount: Int = 0
    private(set) var maxConsecutiveVoicedFrames: Int = 0
    private(set) var peakWindowRMS: Double = 0

    init(url: URL) throws {
        self.url = url
        FileManager.default.createFile(atPath: url.path, contents: nil)
        self.handle = try FileHandle(forWritingTo: url)
        try handle.write(contentsOf: Self.makeHeader(dataBytes: 0, sampleRate: 16_000))
    }

    func appendMonoFloat(_ samples: [Float], sourceSampleRate: Double) {
        guard writeError == nil, !samples.isEmpty, sourceSampleRate > 0 else { return }

        let step = sourceSampleRate / 16_000.0
        var out = [Int16]()
        out.reserveCapacity(Int(Double(samples.count) / step) + 4)

        var pos = resamplePhase
        let count = samples.count

        while pos < Double(count) {
            let idx = Int(pos)
            let frac = Float(pos - Double(idx))
            let s0: Float = (idx == 0 && hasLastSample && pos < 1.0) ? lastSample : samples[min(idx, count - 1)]
            let s1: Float = samples[min(idx + 1, count - 1)]
            let interp = s0 + (s1 - s0) * frac
            let clamped = max(-1.0, min(1.0, interp))
            out.append(Int16(clamped * 32767.0).littleEndian)
            // Update 20ms VAD window (320 samples @ 16 kHz)
            let d = Double(clamped)
            vadSumSq += d * d
            vadWindowSamples += 1
            if vadWindowSamples >= 320 {
                let rms = sqrt(vadSumSq / Double(vadWindowSamples))
                if rms > peakWindowRMS { peakWindowRMS = rms }
                warmupFrames += 1

                // Smoothly calibrate ambient room floor (handles both -80 dBFS studio mics & noisy laptop mics)
                if warmupFrames <= 4 {
                    noiseFloor = warmupFrames == 1 ? max(0.00015, min(0.025, rms)) : (noiseFloor * 0.5 + min(0.025, rms) * 0.5)
                } else if !hasDetectedSpeech && rms < max(0.0022, noiseFloor * 2.5) {
                    noiseFloor = max(0.00015, min(0.025, noiseFloor * 0.90 + rms * 0.10))
                } else if rms < noiseFloor * 1.6 {
                    noiseFloor = max(0.00015, min(0.025, noiseFloor * 0.96 + rms * 0.04))
                }

                let speechThreshold = max(0.0028, noiseFloor * 3.8)
                if rms >= speechThreshold {
                    voicedFrameCount += 1
                    currentVoicedRun += 1
                    trailingSilenceFrames = 0
                    if currentVoicedRun > maxConsecutiveVoicedFrames {
                        maxConsecutiveVoicedFrames = currentVoicedRun
                    }
                    if currentVoicedRun >= 3 && voicedFrameCount >= 4 {
                        hasDetectedSpeech = true
                    }
                } else {
                    currentVoicedRun = 0
                    if hasDetectedSpeech {
                        trailingSilenceFrames += 1
                    }
                }
                vadSumSq = 0
                vadWindowSamples = 0
            }
            pos += step
        }

        resamplePhase = pos - Double(count)
        lastSample = samples[count - 1]
        hasLastSample = true

        guard !out.isEmpty else { return }
        let data = out.withUnsafeBytes { Data($0) }
        // Before speech onset, keep a rolling 0.5s pre-roll ring buffer (never freezes after 12s silence in hold mode!).
        // Once speech starts, accumulate up to 16 seconds of active speech.
        if !hasDetectedSpeech {
            livePCM.append(data)
            let preRollLimit = 16_000 * 2 / 2 // 0.5s = 16,000 bytes
            if livePCM.count > preRollLimit {
                livePCM.removeFirst(livePCM.count - preRollLimit)
            }
        } else if livePCM.count < 16_000 * 2 * 16 {
            livePCM.append(data)
        }
        do {
            try handle.write(contentsOf: data)
            totalPCMBytes &+= UInt32(data.count)
        } catch {
            writeError = error
        }
    }

    func currentStats() -> LiveAudioStats {
        LiveAudioStats(
            hasSpeech: hasDetectedSpeech,
            trailingSilenceMs: trailingSilenceFrames * 20,
            sampleCount: livePCM.count / 2,
            peakRMS: peakWindowRMS,
            noiseFloor: noiseFloor
        )
    }

    func writeSnapshotWav(to targetURL: URL) -> LiveAudioStats? {
        guard !livePCM.isEmpty else { return nil }
        var wav = Self.makeHeader(dataBytes: UInt32(livePCM.count), sampleRate: 16_000)
        wav.append(livePCM)
        do {
            try wav.write(to: targetURL, options: .atomic)
            return currentStats()
        } catch {
            return nil
        }
    }

    /// Removes ONLY the samples up through `consumedSamples` (preserving any newly spoken syllables of command #2!)
    /// and cleanly recomputes speech/silence VAD state on the kept remainder.
    func trimLiveWindow(removingFirstSamples consumedSamples: Int) {
        let removeBytes = min(livePCM.count, max(0, consumedSamples * 2))
        if removeBytes >= livePCM.count {
            livePCM.removeAll(keepingCapacity: true)
        } else if removeBytes > 0 {
            livePCM.removeFirst(removeBytes)
        }

        vadSumSq = 0
        vadWindowSamples = 0
        currentVoicedRun = 0
        trailingSilenceFrames = 0
        hasDetectedSpeech = false
        voicedFrameCount = 0
        maxConsecutiveVoicedFrames = 0
        peakWindowRMS = 0

        // Re-evaluate VAD on any preserved trailing audio so the start of command #2 is never lost!
        let remainingSamples = livePCM.count / 2
        guard remainingSamples >= 320 else { return }
        let speechThreshold = max(0.0028, noiseFloor * 3.8)
        livePCM.withUnsafeBytes { raw in
            let ptr = raw.bindMemory(to: Int16.self)
            var offset = 0
            while offset + 320 <= remainingSamples {
                var sumSq: Double = 0
                for i in 0..<320 {
                    let s = Double(Int16(littleEndian: ptr[offset + i])) / 32768.0
                    sumSq += s * s
                }
                let rms = sqrt(sumSq / 320.0)
                if rms > peakWindowRMS { peakWindowRMS = rms }
                if rms >= speechThreshold {
                    voicedFrameCount += 1
                    currentVoicedRun += 1
                    trailingSilenceFrames = 0
                    if currentVoicedRun > maxConsecutiveVoicedFrames {
                        maxConsecutiveVoicedFrames = currentVoicedRun
                    }
                    if currentVoicedRun >= 3 && voicedFrameCount >= 4 {
                        hasDetectedSpeech = true
                    }
                } else {
                    currentVoicedRun = 0
                    if hasDetectedSpeech { trailingSilenceFrames += 1 }
                }
                offset += 320
            }
        }
    }

    func finalizeAndClose() throws -> Int {
        defer { try? handle.close() }
        if let err = writeError { throw AudioCaptureError.writeFailed(err.localizedDescription) }
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: Self.makeHeader(dataBytes: totalPCMBytes, sampleRate: 16_000))
        try handle.synchronize()
        return Int(totalPCMBytes / 2) // 16-bit mono sample count
    }

    private static func makeHeader(dataBytes: UInt32, sampleRate: UInt32) -> Data {
        var h = Data(capacity: 44)
        func appendU32(_ v: UInt32) { var le = v.littleEndian; h.append(Data(bytes: &le, count: 4)) }
        func appendU16(_ v: UInt16) { var le = v.littleEndian; h.append(Data(bytes: &le, count: 2)) }
        h.append("RIFF".data(using: .ascii)!)
        appendU32(36 &+ dataBytes)
        h.append("WAVE".data(using: .ascii)!)
        h.append("fmt ".data(using: .ascii)!)
        appendU32(16)
        appendU16(1) // PCM
        appendU16(1) // mono
        appendU32(sampleRate)
        appendU32(sampleRate * 2) // byteRate
        appendU16(2) // blockAlign
        appendU16(16) // bitsPerSample
        h.append("data".data(using: .ascii)!)
        appendU32(dataBytes)
        return h
    }
}

/// Captures live microphone audio with a fresh AVAudioEngine per session, synchronous buffer copying
/// off the real-time audio thread, route-change interruption notifications, and 12-band Accelerate FFT.
public final class AudioCaptureEngine: @unchecked Sendable {
    public var onLevels: (@Sendable ([Float], Float) -> Void)?
    public var onInterrupted: (@Sendable () -> Void)?

    private let writeQueue = DispatchQueue(label: "dev.jarvis.audio-write", qos: .userInitiated)
    private let stateLock = NSLock()
    private var engine: AVAudioEngine?
    private var configObserver: NSObjectProtocol?
    private var writer: StreamingWavWriter?
    private var activeSessionActive = false
    private var currentWavURL: URL?

    public init() {}

    public var isRecording: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return activeSessionActive
    }

    public func startRecording() throws -> URL {
        _ = try? stopRecording()

        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("jarvis_voice_\(UUID().uuidString.prefix(8)).wav")

        let freshEngine = AVAudioEngine()
        let inputNode = freshEngine.inputNode
        let hwFormat = inputNode.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            throw AudioCaptureError.noInputDevice
        }

        let wavWriter = try StreamingWavWriter(url: tmpURL)

        writeQueue.sync {
            self.writer = wavWriter
        }

        stateLock.lock()
        self.engine = freshEngine
        self.currentWavURL = tmpURL
        self.activeSessionActive = true
        stateLock.unlock()

        let obs = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: freshEngine,
            queue: nil
        ) { [weak self] _ in
            guard let self, self.isRecording else { return }
            self.onInterrupted?()
        }
        stateLock.lock()
        self.configObserver = obs
        stateLock.unlock()

        let srcRate = hwFormat.sampleRate
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: hwFormat) { [weak self] buffer, _ in
            guard let self else { return }
            // Copy & downmix synchronously on the tap thread before AVAudioEngine reuses `buffer`
            let mono = Self.extractMonoFloatCopy(from: buffer)
            guard !mono.isEmpty else { return }

            // Compute real-time 12-band FFT + RMS loudness
            if mono.count >= 256 {
                var rms: Float = 0
                vDSP_rmsqv(mono, 1, &rms, vDSP_Length(mono.count))
                let loudness = min(1.0, pow(rms * 8.5, 0.85))
                let bands = Self.computeBands(samples: mono)
                self.onLevels?(bands, loudness)
            }

            // Append copied Float array on serial writeQueue
            self.writeQueue.async { [weak self] in
                self?.writer?.appendMonoFloat(mono, sourceSampleRate: srcRate)
            }
        }

        freshEngine.prepare()
        do {
            try freshEngine.start()
        } catch {
            _ = try? stopRecording()
            try? FileManager.default.removeItem(at: tmpURL)
            throw error
        }
        return tmpURL
    }

    public func stopRecording() throws -> URL? {
        stateLock.lock()
        let wasActive = activeSessionActive
        activeSessionActive = false
        let eng = engine
        let obs = configObserver
        let url = currentWavURL
        engine = nil
        configObserver = nil
        currentWavURL = nil
        stateLock.unlock()

        if let obs { NotificationCenter.default.removeObserver(obs) }
        if let eng {
            eng.inputNode.removeTap(onBus: 0)
            eng.stop()
        }

        guard wasActive else { return nil }

        // Drain ALL queued tap buffers BEFORE closing WAV header so final syllables are never cut off!
        var sampleCount = 0
        var voicedFrames = 0
        var maxRun = 0
        var peakRMS: Double = 0
        var detectedSpeech = false
        var finalizeErr: Error?
        writeQueue.sync {
            if let w = self.writer {
                do {
                    sampleCount = try w.finalizeAndClose()
                    voicedFrames = w.voicedFrameCount
                    maxRun = w.maxConsecutiveVoicedFrames
                    peakRMS = w.peakWindowRMS
                    detectedSpeech = w.hasDetectedSpeech
                } catch {
                    finalizeErr = error
                }
            }
            self.writer = nil
        }

        if let finalizeErr {
            if let url { try? FileManager.default.removeItem(at: url) }
            throw finalizeErr
        }

        guard let url, sampleCount >= 3200 else { // < 0.20s accidental tap
            if let url { try? FileManager.default.removeItem(at: url) }
            throw AudioCaptureError.emptyRecording
        }

        // Adaptive anti-hallucination speech gate: accepts quiet studio mics while rejecting pure silence/clicks
        let hasSustainedSpeech = detectedSpeech || (maxRun >= 3 && voicedFrames >= 4 && peakRMS >= 0.0032)
        guard hasSustainedSpeech else {
            try? FileManager.default.removeItem(at: url)
            throw AudioCaptureError.noSpeechDetected
        }
        return url
    }

    public func liveStats() -> LiveAudioStats {
        writeQueue.sync {
            writer?.currentStats() ?? LiveAudioStats(hasSpeech: false, trailingSilenceMs: 0, sampleCount: 0, peakRMS: 0, noiseFloor: 0)
        }
    }

    /// Writes the in-memory 16 kHz mono PCM captured so far to a temp WAV (<0.3ms) for real-time streaming Parakeet inference.
    public func snapshotLiveWav(to targetURL: URL) -> LiveAudioStats? {
        writeQueue.sync {
            writer?.writeSnapshotWav(to: targetURL)
        }
    }

    /// Removes only already-decoded samples from the live PCM buffer between consecutive non-stop commands
    /// so the beginning of command #2 spoken during command #1 execution is preserved seamlessly.
    public func trimLiveWindow(removingFirstSamples consumedSamples: Int) {
        writeQueue.sync {
            writer?.trimLiveWindow(removingFirstSamples: consumedSamples)
        }
    }

    /// Immediately aborts an in-flight recording (e.g. on ⌥+Space double-tap) and deletes the temp WAV silently.
    public func cancelRecording() {
        if let url = try? stopRecording() {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private static func extractMonoFloatCopy(from buffer: AVAudioPCMBuffer) -> [Float] {
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return [] }
        let chCount = Int(buffer.format.channelCount)

        if let floatData = buffer.floatChannelData {
            if chCount == 1 {
                return Array(UnsafeBufferPointer(start: floatData[0], count: frames))
            }
            var mono = [Float](repeating: 0, count: frames)
            let inv = 1.0 / Float(chCount)
            for c in 0..<chCount {
                let ptr = floatData[c]
                for i in 0..<frames {
                    mono[i] += ptr[i] * inv
                }
            }
            return mono
        }

        if let int16Data = buffer.int16ChannelData {
            var mono = [Float](repeating: 0, count: frames)
            let scale = 1.0 / (32768.0 * Float(max(1, chCount)))
            if buffer.format.isInterleaved {
                let ptr = int16Data[0]
                for i in 0..<frames {
                    var sum: Float = 0
                    for c in 0..<chCount { sum += Float(ptr[i * chCount + c]) }
                    mono[i] = sum * scale
                }
            } else {
                for c in 0..<chCount {
                    let ptr = int16Data[c]
                    for i in 0..<frames { mono[i] += Float(ptr[i]) * scale }
                }
            }
            return mono
        }

        return []
    }

    private static func computeBands(samples: [Float]) -> [Float] {
        let n = 512
        let log2n = vDSP_Length(9)
        guard let fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            return Array(repeating: 0, count: 12)
        }
        defer { vDSP_destroy_fftsetup(fftSetup) }

        var windowed = [Float](repeating: 0, count: n)
        var win = [Float](repeating: 0, count: n)
        vDSP_hann_window(&win, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        let copyCount = min(samples.count, n)
        for i in 0..<copyCount { windowed[i] = samples[i] * win[i] }

        var real = [Float](repeating: 0, count: n / 2)
        var imag = [Float](repeating: 0, count: n / 2)
        var mags = [Float](repeating: 0, count: n / 2)

        real.withUnsafeMutableBufferPointer { rBuf in
            imag.withUnsafeMutableBufferPointer { iBuf in
                var split = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)
                windowed.withUnsafeBytes { rawPtr in
                    let complexPtr = rawPtr.bindMemory(to: DSPComplex.self)
                    vDSP_ctoz(complexPtr.baseAddress!, 2, &split, 1, vDSP_Length(n / 2))
                }
                vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &mags, 1, vDSP_Length(n / 2))
            }
        }

        var bands = [Float](repeating: 0, count: 12)
        let edges = [2, 4, 6, 9, 12, 16, 21, 27, 34, 42, 52, 64, 78]
        for b in 0..<12 {
            var sum: Float = 0
            let lo = edges[b]
            let hi = min(mags.count - 1, edges[b + 1])
            for k in lo...hi { sum += sqrt(max(0, mags[k])) }
            let avg = sum / Float(max(1, hi - lo + 1))
            bands[b] = min(1.0, pow(avg * 0.16, 0.78))
        }
        return bands
    }
}

/// Curated local speech recognition models supported by Block's unified ASR worker.
public enum SpeechModelID: String, CaseIterable, Identifiable, Codable, Sendable {
    case gigaamV3 = "gigaam_v3"
    case qwen3ASR06B = "qwen3_asr_06b"
    case whisperTurbo = "whisper_turbo"
    case whisperSmall = "whisper_small"
    case parakeetV3 = "parakeet_v3"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .gigaamV3: return "GigaAM v3"
        case .qwen3ASR06B: return "Qwen3-ASR 0.6B"
        case .whisperTurbo: return "Whisper v3 Turbo"
        case .whisperSmall: return "Whisper Small"
        case .parakeetV3: return "Parakeet TDT v3"
        }
    }

    public var vendor: String {
        switch self {
        case .gigaamV3: return "Сбер"
        case .qwen3ASR06B: return "Alibaba"
        case .whisperTurbo, .whisperSmall: return "OpenAI"
        case .parakeetV3: return "NVIDIA"
        }
    }

    public var speedLabel: String {
        switch self {
        case .gigaamV3: return "35 мс"
        case .qwen3ASR06B: return "185 мс"
        case .whisperTurbo: return "320 мс"
        case .whisperSmall: return "210 мс"
        case .parakeetV3: return "110 мс"
        }
    }

    public var languageTag: String {
        switch self {
        case .gigaamV3: return "RU"
        case .qwen3ASR06B: return "RU+EN"
        case .whisperTurbo, .whisperSmall: return "99 яз"
        case .parakeetV3: return "EN/EU"
        }
    }

    public var approxSizeLabel: String {
        switch self {
        case .gigaamV3: return "~890 МБ"
        case .qwen3ASR06B: return "~1.0 ГБ"
        case .whisperTurbo: return "~1.6 ГБ"
        case .whisperSmall: return "~480 МБ"
        case .parakeetV3: return "~2.5 ГБ"
        }
    }

    public var summary: String {
        switch self {
        case .gigaamV3: return "Лучший русский, мгновенный отклик на CPU"
        case .qwen3ASR06B: return "Русский + английские термины (MLX + словарь)"
        case .whisperTurbo: return "Точная диктовка и 99 языков (MLX)"
        case .whisperSmall: return "Компактная, легкая для RAM (MLX)"
        case .parakeetV3: return "Быстрая английская и европейская речь (MLX)"
        }
    }

    public var badgeText: String? {
        switch self {
        case .gigaamV3: return "RU · Топ"
        case .qwen3ASR06B: return "RU + EN"
        default: return nil
        }
    }

    public var hfCacheDirName: String {
        switch self {
        case .gigaamV3: return "models--istupakov--gigaam-v3-onnx"
        case .qwen3ASR06B: return "models--mlx-community--Qwen3-ASR-0.6B-8bit"
        case .whisperTurbo: return "models--mlx-community--whisper-large-v3-turbo"
        case .whisperSmall: return "models--mlx-community--whisper-small-mlx"
        case .parakeetV3: return "models--mlx-community--parakeet-tdt-0.6b-v3"
        }
    }

    public var supportsHotwords: Bool {
        switch self {
        case .qwen3ASR06B, .whisperTurbo, .whisperSmall: return true
        case .gigaamV3, .parakeetV3: return false
        }
    }

    public var requiredFilePrefixes: [String] {
        switch self {
        case .gigaamV3:
            return ["v3_e2e_rnnt_encoder", "v3_e2e_rnnt_decoder", "v3_e2e_rnnt_joint", "v3_e2e_rnnt_vocab"]
        case .qwen3ASR06B, .parakeetV3:
            return ["model.safetensors"]
        case .whisperTurbo, .whisperSmall:
            return []
        }
    }
}

/// Manages local Hugging Face cache inspection (including HF Hub 2.x symlinked global blobs),
/// safe disk-reclaiming deletion, and streaming downloads for all local ASR models.
public enum SpeechModelManager {
    public static var hfHubRoot: URL {
        let env = ProcessInfo.processInfo.environment
        if let explicit = env["HF_HUB_CACHE"], !explicit.isEmpty {
            return URL(fileURLWithPath: explicit, isDirectory: true)
        }
        if let hfHome = env["HF_HOME"], !hfHome.isEmpty {
            return URL(fileURLWithPath: hfHome, isDirectory: true).appendingPathComponent("hub", isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cache/huggingface/hub", isDirectory: true)
    }

    public static func repoDirectory(for id: SpeechModelID) -> URL {
        hfHubRoot.appendingPathComponent(id.hfCacheDirName, isDirectory: true)
    }

    public static func isInstalled(_ id: SpeechModelID) -> Bool {
        let fm = FileManager.default
        let snapshotsDir = repoDirectory(for: id).appendingPathComponent("snapshots", isDirectory: true)
        guard let revisions = try? fm.contentsOfDirectory(at: snapshotsDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return false
        }

        let weightExtensions: Set<String> = ["onnx", "safetensors", "npz", "bin"]
        for rev in revisions {
            guard let files = try? fm.contentsOfDirectory(at: rev, includingPropertiesForKeys: nil, options: []) else {
                continue
            }
            var hasLargeWeight = false
            var presentNames: [String] = []

            for f in files {
                let resolved = f.resolvingSymlinksInPath().standardizedFileURL
                guard fm.fileExists(atPath: resolved.path),
                      let vals = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      vals.isRegularFile == true,
                      let sz = vals.fileSize, sz > 0 else {
                    continue
                }
                let name = f.lastPathComponent
                presentNames.append(name)
                if weightExtensions.contains(f.pathExtension.lowercased()) && sz >= 10 * 1024 * 1024 {
                    hasLargeWeight = true
                }
            }

            guard hasLargeWeight else { continue }
            let req = id.requiredFilePrefixes
            if req.isEmpty || req.allSatisfy({ prefix in presentNames.contains(where: { $0.hasPrefix(prefix) }) }) {
                return true
            }
        }
        return false
    }

    /// Computes true logical disk size in bytes, following HF Hub 2.x double symlinks into `hub/blobs/`.
    public static func installedBytes(_ id: SpeechModelID) -> Int64 {
        let fm = FileManager.default
        let repoDir = repoDirectory(for: id)
        guard fm.fileExists(atPath: repoDir.path) else { return 0 }

        var seenPaths = Set<String>()
        var total: Int64 = 0

        let blobsDir = repoDir.appendingPathComponent("blobs", isDirectory: true)
        let scanRoots: [URL] = fm.fileExists(atPath: blobsDir.path)
            ? [blobsDir]
            : [repoDir.appendingPathComponent("snapshots", isDirectory: true)]

        for root in scanRoots {
            guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: nil, options: []) else { continue }
            for case let fileURL as URL in enumerator {
                let resolved = fileURL.resolvingSymlinksInPath().standardizedFileURL
                guard let vals = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      vals.isRegularFile == true,
                      let sz = vals.fileSize, sz > 0 else {
                    continue
                }
                if seenPaths.insert(resolved.path).inserted {
                    total += Int64(sz)
                }
            }
        }
        return total
    }

    public static func formatBytes(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0 МБ" }
        let mb = Double(bytes) / 1_000_000.0
        if mb >= 1000.0 {
            return String(format: "%.2f ГБ", mb / 1000.0)
        }
        return String(format: "%.0f МБ", max(1.0, mb))
    }

    /// Deletes a model's repo directory AND safely reclaims any unreferenced global blobs in `hub/blobs/`.
    @discardableResult
    public static func deleteModel(_ id: SpeechModelID) throws -> Int64 {
        let fm = FileManager.default
        let repoDir = repoDirectory(for: id)
        guard fm.fileExists(atPath: repoDir.path) else { return 0 }

        let beforeBytes = installedBytes(id)
        let globalBlobsRoot = hfHubRoot
            .appendingPathComponent("blobs", isDirectory: true)
            .resolvingSymlinksInPath()
            .standardizedFileURL
        let globalBlobsPrefix = globalBlobsRoot.path + "/"

        // 1) Collect all global blobs referenced by the repo being deleted
        var candidateGlobalBlobs = Set<String>()
        let repoBlobsDir = repoDir.appendingPathComponent("blobs", isDirectory: true)
        if let items = try? fm.contentsOfDirectory(at: repoBlobsDir, includingPropertiesForKeys: nil, options: []) {
            for item in items {
                let resolved = item.resolvingSymlinksInPath().standardizedFileURL.path
                if resolved.hasPrefix(globalBlobsPrefix) {
                    candidateGlobalBlobs.insert(resolved)
                }
            }
        }

        // 2) Delete the repo directory itself
        try fm.removeItem(at: repoDir)

        // 3) Scan ALL remaining models--* directories so shared global blobs are NEVER broken
        if !candidateGlobalBlobs.isEmpty,
           let hubEntries = try? fm.contentsOfDirectory(at: hfHubRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            var stillReferenced = Set<String>()
            for entry in hubEntries where entry.lastPathComponent.hasPrefix("models--") {
                let otherBlobs = entry.appendingPathComponent("blobs", isDirectory: true)
                if let items = try? fm.contentsOfDirectory(at: otherBlobs, includingPropertiesForKeys: nil, options: []) {
                    for item in items {
                        let resolved = item.resolvingSymlinksInPath().standardizedFileURL.path
                        if resolved.hasPrefix(globalBlobsPrefix) {
                            stillReferenced.insert(resolved)
                        }
                    }
                }
            }

            let orphaned = candidateGlobalBlobs.subtracting(stillReferenced)
            for path in orphaned {
                let url = URL(fileURLWithPath: path)
                try? fm.removeItem(at: url)
                // Clean up empty 2-char hash bucket directory if now empty
                let parent = url.deletingLastPathComponent()
                if parent.path != globalBlobsRoot.path,
                   let rem = try? fm.contentsOfDirectory(atPath: parent.path), rem.isEmpty {
                    try? fm.removeItem(at: parent)
                }
            }
        }

        return beforeBytes
    }

    public static func startDownload(
        _ id: SpeechModelID,
        pythonPath: String,
        workerScriptPath: String,
        onProgress: @escaping @Sendable (Double, String) -> Void,
        onFinish: @escaping @Sendable (Result<Void, Error>) -> Void
    ) -> Process {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: pythonPath)
        proc.arguments = [workerScriptPath, "--download", id.rawValue]
        var env = ProcessInfo.processInfo.environment
        env["HF_HUB_OFFLINE"] = "0"
        env["PYTHONUNBUFFERED"] = "1"
        proc.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        final class DownloadState: @unchecked Sendable {
            private let lock = NSLock()
            private var stdoutBuf = Data()
            private var stderrBuf = Data()
            private var reportedError: String? = nil
            private var finishedCalled = false

            func appendStdout(_ chunk: Data) -> [String] {
                lock.lock()
                defer { lock.unlock() }
                stdoutBuf.append(chunk)
                var lines: [String] = []
                while let nl = stdoutBuf.firstRange(of: Data([0x0A])) {
                    let ld = stdoutBuf.subdata(in: 0..<nl.lowerBound)
                    stdoutBuf.removeSubrange(0..<nl.upperBound)
                    if let s = String(data: ld, encoding: .utf8) { lines.append(s) }
                }
                return lines
            }

            func appendStderr(_ chunk: Data) {
                lock.lock()
                defer { lock.unlock() }
                stderrBuf.append(chunk)
                if stderrBuf.count > 4096 { stderrBuf.removeFirst(stderrBuf.count - 4096) }
            }

            func setReportedError(_ msg: String) {
                lock.lock()
                reportedError = msg
                lock.unlock()
            }

            func errorSummary() -> String {
                lock.lock()
                defer { lock.unlock() }
                return reportedError ?? (String(data: stderrBuf, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Ошибка загрузки")
            }

            func claimFinish() -> Bool {
                lock.lock()
                defer { lock.unlock() }
                if finishedCalled { return false }
                finishedCalled = true
                return true
            }
        }

        let state = DownloadState()

        outPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            let lines = state.appendStdout(chunk)
            for line in lines {
                guard let data = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let event = obj["event"] as? String else { continue }
                if event == "progress" {
                    let pct = (obj["pct"] as? Double) ?? 0
                    var statusText = (obj["status"] as? String) ?? ""
                    if statusText.isEmpty,
                       let dl = obj["downloaded_mb"] as? Double,
                       let tot = obj["total_mb"] as? Double, tot > 0 {
                        statusText = String(format: "%.0f / %.0f МБ", dl, tot)
                    }
                    onProgress(max(0, min(1, pct)), statusText)
                } else if event == "error" {
                    let err = (obj["error"] as? String) ?? "Ошибка загрузки"
                    state.setReportedError(err)
                }
            }
        }

        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            state.appendStderr(chunk)
        }

        proc.terminationHandler = { p in
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            guard state.claimFinish() else { return }
            if p.terminationStatus == 0 {
                onFinish(.success(()))
            } else if p.terminationReason == .uncaughtSignal {
                onFinish(.failure(CancellationError()))
            } else {
                let msg = state.errorSummary()
                onFinish(.failure(NSError(domain: "SpeechModelDownload", code: Int(p.terminationStatus), userInfo: [NSLocalizedDescriptionKey: msg])))
            }
        }

        do {
            try proc.run()
        } catch {
            if state.claimFinish() {
                onFinish(.failure(error))
            }
        }
        return proc
    }
}

/// Hardened isolated multi-backend local ASR worker client (GigaAM v3, Qwen3-ASR, Whisper, Parakeet):
/// - Continuously drains stderr (prevents 64 KB pipe buffer deadlocks).
/// - Uses throwing `write(contentsOf:)` + automatic 1x respawn-and-retry on TTL/EOF race.
/// - `terminateNow()` kills immediately off-queue under `stateLock` with 1s SIGKILL escalation.
public final class ParakeetWorkerClient: @unchecked Sendable {
    public struct TranscriptionResult: Sendable {
        public let text: String
        public let elapsedMs: Int
    }

    private let rpcQueue = DispatchQueue(label: "dev.jarvis.parakeet-rpc", qos: .userInitiated)
    private let stateLock = NSLock()
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var generation: UInt64 = 0
    private var isReady = false

    private var stdoutBuffer = Data()
    private var lineQueue: [(gen: UInt64, line: String)] = []
    private let lineSemaphore = DispatchSemaphore(value: 0)
    private var stderrTail = Data()

    public let backend: SpeechModelID
    public let pythonPath: String
    public let workerScriptPath: String
    public let idleTTLSeconds: Int
    public var onStatusChanged: (@Sendable () -> Void)?

    public init(
        backend: SpeechModelID = .gigaamV3,
        pythonPath: String? = nil,
        workerScriptPath: String? = nil,
        idleTTLSeconds: Int = 180
    ) {
        self.backend = backend
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        self.pythonPath = pythonPath ?? "\(home)/.local/share/parakeet-mlx/bin/python"
        if let explicit = workerScriptPath {
            self.workerScriptPath = explicit
        } else if let bundled = Bundle.main.resourceURL?.appendingPathComponent("parakeet_worker.py").path,
                  FileManager.default.fileExists(atPath: bundled) {
            self.workerScriptPath = bundled
        } else {
            self.workerScriptPath = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("scripts/parakeet_worker.py").path
        }
        self.idleTTLSeconds = idleTTLSeconds
    }

    public var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return process?.isRunning == true
    }

    /// Real physical memory footprint (`ri_phys_footprint`, matching macOS Activity Monitor) in bytes.
    public var residentMemoryBytes: UInt64 {
        stateLock.lock()
        let pid = (process?.isRunning == true) ? process?.processIdentifier ?? 0 : 0
        stateLock.unlock()
        guard pid > 0 else { return 0 }
        var info = rusage_info_v4()
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rptr in
                proc_pid_rusage(pid, RUSAGE_INFO_V4, rptr)
            }
        }
        guard kr == 0 else { return 0 }
        return info.ri_phys_footprint
    }

    /// Spawns and warms the isolated local ASR worker in parallel while the user is speaking.
    public func prewarmAsync() {
        rpcQueue.async { [weak self] in
            guard let self else { return }
            _ = try? self.ensureRunningUnlocked()
        }
    }

    /// Immediately kills the worker process WITHOUT queuing behind an active transcription.
    public func terminateNow() {
        stateLock.lock()
        let proc = process
        let stdin = stdinHandle
        process = nil
        stdinHandle = nil
        isReady = false
        generation &+= 1
        lineQueue.removeAll()
        stdoutBuffer.removeAll()
        stateLock.unlock()

        try? stdin?.close()
        if let proc, proc.isRunning {
            let pid = proc.processIdentifier
            proc.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.0) {
                if proc.isRunning && pid > 0 {
                    kill(pid, SIGKILL)
                }
            }
        }
        lineSemaphore.signal()
        onStatusChanged?()
    }

    public func transcribe(wavURL: URL, hotwords: [String]? = nil) async throws -> TranscriptionResult {
        try await withCheckedThrowingContinuation { cont in
            rpcQueue.async { [weak self] in
                guard let self else {
                    cont.resume(throwing: NSError(domain: "ASRWorker", code: -1))
                    return
                }
                // Automatic 1x respawn-and-retry if the worker just exited on idle TTL
                var lastErr: Error?
                for attempt in 0..<2 {
                    do {
                        let result = try self.transcribeOnceUnlocked(wavURL: wavURL, hotwords: hotwords)
                        cont.resume(returning: result)
                        return
                    } catch {
                        lastErr = error
                        self.terminateNow()
                        if attempt == 0 { continue }
                    }
                }
                cont.resume(throwing: lastErr ?? NSError(domain: "ASRWorker", code: -2))
            }
        }
    }

    private func transcribeOnceUnlocked(wavURL: URL, hotwords: [String]?) throws -> TranscriptionResult {
        let gen = try ensureRunningUnlocked()
        let reqID = String(UUID().uuidString.prefix(8))
        var payload: [String: Any] = ["id": reqID, "wav_path": wavURL.path]
        if let hotwords, !hotwords.isEmpty, backend.supportsHotwords {
            payload["hotwords"] = hotwords
        }
        var line = try JSONSerialization.data(withJSONObject: payload)
        line.append(0x0A)

        stateLock.lock()
        let stdin = stdinHandle
        stateLock.unlock()
        guard let stdin else {
            throw NSError(domain: "ASRWorker", code: 20, userInfo: [NSLocalizedDescriptionKey: "Worker stdin closed"])
        }
        try stdin.write(contentsOf: line)

        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline {
            guard let item = popLine(timeout: 1.0) else {
                if !isGenerationAlive(gen) {
                    throw NSError(domain: "ASRWorker", code: 21, userInfo: [NSLocalizedDescriptionKey: "Worker exited: \(recentStderr())"])
                }
                continue
            }
            guard item.gen == gen else { continue }
            guard let data = item.line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }

            if obj["event"] as? String == "idle_exit" {
                throw NSError(domain: "ASRWorker", code: 22, userInfo: [NSLocalizedDescriptionKey: "Worker idle exit"])
            }
            if (obj["id"] as? String) == reqID {
                if (obj["ok"] as? Bool) == true {
                    let text = (obj["text"] as? String) ?? ""
                    let ms = (obj["elapsed_ms"] as? Int) ?? 0
                    return TranscriptionResult(text: text, elapsedMs: ms)
                } else {
                    let msg = (obj["error"] as? String) ?? "STT error"
                    throw NSError(domain: "ASRWorker", code: 23, userInfo: [NSLocalizedDescriptionKey: msg])
                }
            }
        }
        throw NSError(domain: "ASRWorker", code: 24, userInfo: [NSLocalizedDescriptionKey: "STT timeout"])
    }

    private func ensureRunningUnlocked() throws -> UInt64 {
        stateLock.lock()
        if process?.isRunning == true && isReady {
            let g = generation
            stateLock.unlock()
            return g
        }
        stateLock.unlock()

        terminateNow()

        guard FileManager.default.fileExists(atPath: pythonPath) else {
            throw NSError(domain: "ASRWorker", code: 10, userInfo: [NSLocalizedDescriptionKey: "ASR python missing"])
        }
        guard FileManager.default.fileExists(atPath: workerScriptPath) else {
            throw NSError(domain: "ASRWorker", code: 11, userInfo: [NSLocalizedDescriptionKey: "Worker script missing"])
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: pythonPath)
        proc.arguments = [workerScriptPath, "--backend", backend.rawValue, "--idle-ttl", "\(idleTTLSeconds)"]
        var env = ProcessInfo.processInfo.environment
        env["HF_HUB_OFFLINE"] = "1"
        env["PYTHONUNBUFFERED"] = "1"
        proc.environment = env

        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        stateLock.lock()
        generation &+= 1
        let myGen = generation
        stdoutBuffer.removeAll()
        lineQueue.removeAll()
        stderrTail.removeAll()
        stateLock.unlock()

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                self?.lineSemaphore.signal()
                return
            }
            self?.appendStdout(chunk, gen: myGen)
        }

        // Continuously drain stderr into bounded 4 KB ring so MLX/HF/ONNX warnings can never deadlock the pipe!
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            self?.appendStderr(chunk)
        }

        try proc.run()

        stateLock.lock()
        self.process = proc
        self.stdinHandle = inPipe.fileHandleForWriting
        stateLock.unlock()

        let deadline = Date().addingTimeInterval(40)
        while Date() < deadline {
            if let item = popLine(timeout: 0.5),
               item.gen == myGen,
               let data = item.line.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if obj["event"] as? String == "ready" {
                    stateLock.lock()
                    if generation == myGen { isReady = true }
                    stateLock.unlock()
                    onStatusChanged?()
                    return myGen
                }
                if obj["event"] as? String == "error" {
                    let msg = (obj["error"] as? String) ?? "Init failed"
                    terminateNow()
                    throw NSError(domain: "ASRWorker", code: 12, userInfo: [NSLocalizedDescriptionKey: msg])
                }
            }
            if !proc.isRunning {
                let err = recentStderr()
                terminateNow()
                throw NSError(domain: "ASRWorker", code: 13, userInfo: [NSLocalizedDescriptionKey: "Worker died: \(err)"])
            }
        }
        terminateNow()
        throw NSError(domain: "ASRWorker", code: 14, userInfo: [NSLocalizedDescriptionKey: "\(backend.title) load timeout"])
    }

    private func isGenerationAlive(_ gen: UInt64) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return generation == gen && process?.isRunning == true
    }

    private func appendStdout(_ chunk: Data, gen: UInt64) {
        stateLock.lock()
        guard gen == generation else { stateLock.unlock(); return }
        stdoutBuffer.append(chunk)
        while let nl = stdoutBuffer.firstRange(of: Data([0x0A])) {
            let lineData = stdoutBuffer.subdata(in: 0..<nl.lowerBound)
            stdoutBuffer.removeSubrange(0..<nl.upperBound)
            if let s = String(data: lineData, encoding: .utf8) {
                lineQueue.append((gen: gen, line: s))
                lineSemaphore.signal()
            }
        }
        stateLock.unlock()
    }

    private func appendStderr(_ chunk: Data) {
        stateLock.lock()
        stderrTail.append(chunk)
        if stderrTail.count > 4096 {
            stderrTail.removeFirst(stderrTail.count - 4096)
        }
        stateLock.unlock()
    }

    private func recentStderr() -> String {
        stateLock.lock()
        let copy = stderrTail
        stateLock.unlock()
        return String(data: copy, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private func popLine(timeout: TimeInterval) -> (gen: UInt64, line: String)? {
        guard lineSemaphore.wait(timeout: .now() + timeout) == .success else { return nil }
        stateLock.lock()
        defer { stateLock.unlock() }
        return lineQueue.isEmpty ? nil : lineQueue.removeFirst()
    }
}
