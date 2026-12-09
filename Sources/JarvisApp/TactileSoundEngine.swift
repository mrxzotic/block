@preconcurrency import AVFoundation
import Foundation

public enum TactileSfx: String, CaseIterable, Sendable {
    case start
    case stop
    case detach
    case dock
    case capture
    case save
    case error
}

/// Route-change-safe tactile micro-SFX engine.
/// Always verifies `engine.isRunning` and rebuilds cleanly on `.AVAudioEngineConfigurationChange`
/// (e.g. AirPods flipping to HFP when mic opens) so `player.play()` never throws an NSException.
@MainActor
public final class TactileSoundEngine {
    public var enabled: Bool = true
    public var volume: Float = 0.30

    private var engine = AVAudioEngine()
    private var player = AVAudioPlayerNode()
    private let format: AVAudioFormat
    private var buffers: [TactileSfx: AVAudioPCMBuffer] = [:]
    nonisolated(unsafe) private var configObserver: NSObjectProtocol?

    public init() {
        self.format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        attachNodes()
        preloadBuffers()
        installConfigObserver()
    }

    deinit {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
        }
    }

    private func attachNodes() {
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
    }

    private func installConfigObserver() {
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.rebuildEngineAfterRouteChange()
            }
        }
    }

    private func rebuildEngineAfterRouteChange() {
        player.stop()
        engine.stop()
        if let obs = configObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        engine = AVAudioEngine()
        player = AVAudioPlayerNode()
        attachNodes()
        installConfigObserver()
    }

    public func play(_ sfx: TactileSfx) {
        guard enabled, volume > 0.001, let buffer = buffers[sfx] else { return }
        if !engine.isRunning {
            engine.prepare()
            do {
                try engine.start()
            } catch {
                rebuildEngineAfterRouteChange()
                return
            }
        }
        guard engine.isRunning else { return }
        engine.mainMixerNode.outputVolume = min(1.0, max(0.0, volume))
        player.stop()
        player.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
        player.play()
    }

    private func preloadBuffers() {
        let customDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Jarvis/sfx", isDirectory: true)
        for kind in TactileSfx.allCases {
            buffers[kind] = loadCustomBuffer(dir: customDir, name: kind.rawValue) ?? synthesize(kind)
        }
    }

    private func loadCustomBuffer(dir: URL, name: String) -> AVAudioPCMBuffer? {
        for ext in ["caf", "wav", "m4a"] {
            let url = dir.appendingPathComponent("\(name).\(ext)")
            guard FileManager.default.fileExists(atPath: url.path),
                  let file = try? AVAudioFile(forReading: url) else { continue }
            let frames = AVAudioFrameCount(file.length)
            guard let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else { continue }
            do {
                try file.read(into: buf)
                if buf.format.sampleRate == format.sampleRate && buf.format.channelCount == 1 {
                    return buf
                }
            } catch {
                continue
            }
        }
        return nil
    }

    private func synthesize(_ kind: TactileSfx) -> AVAudioPCMBuffer {
        let sr: Float = 48_000
        let duration: Float
        switch kind {
        case .start: duration = 0.055
        case .stop: duration = 0.068
        case .detach: duration = 0.062
        case .dock: duration = 0.055
        case .capture: duration = 0.042
        case .save: duration = 0.145
        case .error: duration = 0.130
        }

        let count = Int(sr * duration)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
        buffer.frameLength = AVAudioFrameCount(count)
        guard let ch = buffer.floatChannelData?[0] else { return buffer }

        var rng: UInt64 = 0x9E3779B97F4A7C15 ^ UInt64(kind.rawValue.hashValue & 0xFFFF)
        func nextNoise() -> Float {
            rng = rng &* 6364136223846793005 &+ 1
            let u = Float((rng >> 33) & 0x7FFFFFFF) / Float(0x7FFFFFFF)
            return u * 2.0 - 1.0
        }

        var lp1: Float = 0
        var phase1: Float = 0
        var phase2: Float = 0

        for i in 0..<count {
            let t = Float(i) / sr
            var sample: Float = 0
            switch kind {
            case .start:
                let envN = exp(-t / 0.009)
                let rawN = nextNoise() * envN
                lp1 += 0.35 * (rawN - lp1)
                let f = 420 * pow(140.0 / 420.0, min(1, t / 0.042))
                phase1 += 2 * .pi * f / sr
                sample = (rawN - lp1 * 0.65) * 0.52 + sin(phase1) * exp(-t / 0.012) * 0.34
            case .stop:
                let envN = exp(-t / 0.012)
                let rawN = nextNoise() * envN
                lp1 += 0.22 * (rawN - lp1)
                let f = 290 * pow(95.0 / 290.0, min(1, t / 0.055))
                phase1 += 2 * .pi * f / sr
                sample = lp1 * 0.48 + sin(phase1) * exp(-t / 0.018) * 0.38
            case .detach:
                let f = 220 * pow(540.0 / 220.0, min(1, t / 0.05))
                phase1 += 2 * .pi * f / sr
                let pop = sin(phase1) * exp(-t / 0.016) * 0.48
                let snap = t > 0.008 ? nextNoise() * exp(-(t - 0.008) / 0.006) * 0.28 : 0
                sample = pop + snap
            case .dock:
                let f = 480 * pow(155.0 / 480.0, min(1, t / 0.045))
                phase1 += 2 * .pi * f / sr
                sample = sin(phase1) * exp(-t / 0.014) * 0.48 + nextNoise() * exp(-t / 0.006) * 0.30
            case .capture:
                let env = exp(-t / 0.007)
                let f = 560 * pow(230.0 / 560.0, min(1, t / 0.03))
                phase1 += 2 * .pi * f / sr
                sample = nextNoise() * env * 0.42 + sin(phase1) * env * 0.25
            case .save:
                let f = 215 * pow(74.0 / 215.0, min(1, t / 0.085))
                phase1 += 2 * .pi * f / sr
                let wood = sin(phase1) * exp(-t / 0.024) * 0.62 + nextNoise() * exp(-t / 0.007) * 0.20
                let shimT = max(0, t - 0.012)
                let f2 = 660 * pow(880.0 / 660.0, min(1, shimT / 0.11))
                phase2 += 2 * .pi * f2 / sr
                let shimmer = t > 0.012 ? sin(phase2) * exp(-shimT / 0.042) * 0.14 : 0
                sample = wood + shimmer
            case .error:
                let pulse1 = t < 0.048 ? (sin(2 * .pi * (150 - t * 900) * t) * exp(-t / 0.012) * 0.55 + nextNoise() * exp(-t / 0.006) * 0.22) : 0
                let t2 = t - 0.068
                let pulse2 = t2 >= 0 ? (sin(2 * .pi * (132 - t2 * 700) * t2) * exp(-t2 / 0.014) * 0.55 + nextNoise() * exp(-t2 / 0.006) * 0.20) : 0
                sample = pulse1 + pulse2
            }
            ch[i] = max(-0.95, min(0.95, sample))
        }
        return buffer
    }
}
