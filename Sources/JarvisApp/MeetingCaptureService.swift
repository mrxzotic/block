import Accelerate
import AppKit
import AudioToolbox
@preconcurrency import AVFoundation
import CoreAudio
import CoreGraphics
import Foundation
import JarvisCore

/// Strictly `nonisolated` microphone `AVAudioEngine` wrapper.
/// Crucial in Swift 6: `AVAudioNode.installTap` is an ObjC method whose block parameter is NOT annotated `@Sendable`,
/// so defining the tap closure inside any `@MainActor` type would cause Swift 6 to synthesize a runtime
/// `_swift_task_checkIsolatedSwift(MainActor)` check that crashes on the real-time CoreAudio thread!
/// Defining it inside this `nonisolated` class guarantees zero `@MainActor` inheritance.
final class MeetingMicrophoneTap: @unchecked Sendable {
    var onSamples: (@Sendable ([Float], Double, Float) -> Void)?

    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var configObserver: NSObjectProtocol?
    private var running = false

    func start() throws {
        stop()
        try buildAndStartEngine()
    }

    private func buildAndStartEngine() throws {
        let eng = AVAudioEngine()
        let input = eng.inputNode
        let fmt = input.outputFormat(forBus: 0)
        guard fmt.sampleRate > 0, fmt.channelCount > 0 else {
            throw AudioCaptureError.noInputDevice
        }

        let srcRate = fmt.sampleRate
        input.installTap(onBus: 0, bufferSize: 1024, format: fmt) { [weak self] buffer, _ in
            guard let self else { return }
            let mono = Self.extractAVBufferMono(buffer)
            guard !mono.isEmpty else { return }
            var rms: Float = 0
            vDSP_rmsqv(mono, 1, &rms, vDSP_Length(mono.count))
            self.lock.lock()
            let cb = self.onSamples
            self.lock.unlock()
            cb?(mono, srcRate, rms)
        }

        let obs = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: eng,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.handleRouteChange()
        }

        eng.prepare()
        do {
            try eng.start()
        } catch {
            NotificationCenter.default.removeObserver(obs)
            input.removeTap(onBus: 0)
            throw error
        }

        lock.lock()
        self.engine = eng
        self.configObserver = obs
        self.running = true
        lock.unlock()
    }

    private func handleRouteChange() {
        lock.lock()
        let shouldRebuild = running
        lock.unlock()
        guard shouldRebuild else { return }

        // Brief settle delay so macOS finishes switching Bluetooth/USB input profiles before re-querying bus format
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.22) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let stillRunning = self.running
            self.lock.unlock()
            guard stillRunning else { return }
            self.teardownEngineOnly()
            try? self.buildAndStartEngine()
        }
    }

    private func teardownEngineOnly() {
        lock.lock()
        let obs = configObserver
        let eng = engine
        configObserver = nil
        engine = nil
        lock.unlock()

        if let obs {
            NotificationCenter.default.removeObserver(obs)
        }
        if let eng {
            eng.inputNode.removeTap(onBus: 0)
            eng.stop()
        }
    }

    func stop() {
        lock.lock()
        running = false
        lock.unlock()
        teardownEngineOnly()
    }

    deinit {
        stop()
    }

    private static func extractAVBufferMono(_ buffer: AVAudioPCMBuffer) -> [Float] {
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return [] }
        let ch = max(1, Int(buffer.format.channelCount))
        if let fData = buffer.floatChannelData {
            if ch == 1 {
                return Array(UnsafeBufferPointer(start: fData[0], count: frames))
            }
            var mono = [Float](repeating: 0, count: frames)
            let inv = 1.0 / Float(ch)
            for c in 0..<ch {
                let ptr = fData[c]
                for i in 0..<frames { mono[i] += ptr[i] * inv }
            }
            return mono
        }
        if let iData = buffer.int16ChannelData {
            var mono = [Float](repeating: 0, count: frames)
            let scale = 1.0 / (32768.0 * Float(ch))
            if buffer.format.isInterleaved {
                let ptr = iData[0]
                for i in 0..<frames {
                    var sum: Float = 0
                    for c in 0..<ch { sum += Float(ptr[i * ch + c]) }
                    mono[i] = sum * scale
                }
            } else {
                for c in 0..<ch {
                    let ptr = iData[c]
                    for i in 0..<frames { mono[i] += Float(ptr[i]) * scale }
                }
            }
            return mono
        }
        return []
    }
}

/// Pure native macOS 14.2+/15+ `AudioHardwareCreateProcessTap` system audio tap (Zero BlackHole, Zero Bots).
/// Taps global output audio while excluding Block's own PID so UI chimes never leak into meeting transcripts,
/// and automatically rebuilds the aggregate tap when default output route OR sample-rate/stream-format changes
/// (e.g. AirPods switching in-place from A2DP 48 kHz to HFP 16/24 kHz without changing device UID).
final class CoreAudioSystemTap: @unchecked Sendable {
    var onSamples: (@Sendable ([Float], Double, Float) -> Void)?
    var onRebuildError: (@Sendable (String) -> Void)?
    var onRouteChanged: (@Sendable () -> Void)?

    private let ioQueue = DispatchQueue(label: "dev.block.system-audio-tap", qos: .userInteractive)
    private let routeQueue = DispatchQueue(label: "dev.block.system-audio-route", qos: .userInitiated)
    private let lock = NSLock()
    private var tapObjectID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateDeviceID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var routeListenerBlock: AudioObjectPropertyListenerBlock?
    private var deviceFormatListenerBlock: AudioObjectPropertyListenerBlock?
    private var observedFormatDeviceID: AudioDeviceID = AudioDeviceID(kAudioObjectUnknown)
    private var routeRebuildWorkItem: DispatchWorkItem?
    private var running = false
    private var activeOutputDeviceID: AudioDeviceID = AudioDeviceID(kAudioObjectUnknown)
    private var activeOutputUID: String?
    private var activeOutputNominalRate: Float64 = 0
    private var receivedNonZeroAudio = false

    var hasReceivedNonZeroAudio: Bool {
        lock.lock()
        defer { lock.unlock() }
        return receivedNonZeroAudio
    }

    func start() throws {
        stop()
        lock.lock()
        receivedNonZeroAudio = false
        lock.unlock()
        try buildAndStartTap()
        installDefaultOutputRouteListener()
        installOutputDeviceFormatListener(deviceID: Self.defaultOutputDeviceID())
    }

    func rebuildTapNow() {
        routeQueue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let stillRunning = self.running
            if stillRunning {
                self.receivedNonZeroAudio = false
            }
            self.lock.unlock()
            guard stillRunning else { return }
            self.performTapRebuildWithRetry()
        }
    }

    private func performTapRebuildWithRetry() {
        lock.lock()
        guard running else {
            lock.unlock()
            return
        }
        receivedNonZeroAudio = false
        lock.unlock()

        removeOutputDeviceFormatListener()
        teardownAudioObjectsOnly()

        do {
            try buildAndStartTap()
            installOutputDeviceFormatListener(deviceID: Self.defaultOutputDeviceID())
            lock.lock()
            let routeCB = onRouteChanged
            lock.unlock()
            routeCB?()
        } catch {
            // Bluetooth A2DP <-> HFP profile switches can transiently lock CoreAudio for ~350ms; retry once before surfacing warning
            routeQueue.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let stillRunning = self.running
                if stillRunning {
                    self.receivedNonZeroAudio = false
                }
                self.lock.unlock()
                guard stillRunning else { return }
                self.teardownAudioObjectsOnly()
                do {
                    try self.buildAndStartTap()
                    self.installOutputDeviceFormatListener(deviceID: Self.defaultOutputDeviceID())
                    self.lock.lock()
                    let routeCB = self.onRouteChanged
                    self.lock.unlock()
                    routeCB?()
                } catch let retryError {
                    self.lock.lock()
                    let errCB = self.onRebuildError
                    self.lock.unlock()
                    errCB?(retryError.localizedDescription)
                }
            }
        }
    }

    private func buildAndStartTap() throws {
        let excludeIDs = Self.ownProcessAudioObjectIDs()
        let tapDesc = CATapDescription(monoGlobalTapButExcludeProcesses: excludeIDs)
        tapDesc.name = "Block Meeting System Tap"
        tapDesc.isPrivate = true
        tapDesc.muteBehavior = .unmuted

        var createdTapID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(tapDesc, &createdTapID)
        guard tapStatus == noErr, createdTapID != kAudioObjectUnknown else {
            throw NSError(
                domain: "CoreAudioSystemTap",
                code: Int(tapStatus),
                userInfo: [NSLocalizedDescriptionKey: "Нет доступа к системному звуку (код \(tapStatus))"]
            )
        }

        let tapUID = Self.readTapUID(tapID: createdTapID) ?? tapDesc.uuid.uuidString
        let tapASBD = Self.readTapFormat(tapID: createdTapID)
        let sampleRate = (tapASBD?.mSampleRate ?? 0) > 0 ? tapASBD!.mSampleRate : 48_000.0
        let outDevID = Self.defaultOutputDeviceID()
        let outUID = Self.readDeviceUID(deviceID: outDevID)
        let outNominalRate = Self.readDeviceNominalOrStreamSampleRate(deviceID: outDevID)

        var aggDict: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Block Private Meeting Tap",
            kAudioAggregateDeviceUIDKey: "com.alexkornev.block.meetingtap.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapUID,
                    kAudioSubTapDriftCompensationKey: true
                ]
            ]
        ]
        if let outUID, !outUID.isEmpty {
            aggDict[kAudioAggregateDeviceMainSubDeviceKey] = outUID
        }

        var createdAggID = AudioObjectID(kAudioObjectUnknown)
        let aggStatus = AudioHardwareCreateAggregateDevice(aggDict as CFDictionary, &createdAggID)
        guard aggStatus == noErr, createdAggID != kAudioObjectUnknown else {
            AudioHardwareDestroyProcessTap(createdTapID)
            throw NSError(
                domain: "CoreAudioSystemTap",
                code: Int(aggStatus),
                userInfo: [NSLocalizedDescriptionKey: "Не удалось создать аудио-мост (код \(aggStatus))"]
            )
        }

        let actualFormat = Self.readDeviceInputFormat(deviceID: createdAggID) ?? tapASBD
        let effectiveRate = (actualFormat?.mSampleRate ?? 0) > 0 ? actualFormat!.mSampleRate : sampleRate
        let isFloat = ((actualFormat?.mFormatFlags ?? kAudioFormatFlagIsFloat) & kAudioFormatFlagIsFloat) != 0
        let bitsPerChannel = actualFormat?.mBitsPerChannel ?? 32

        var createdProcID: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(&createdProcID, createdAggID, ioQueue) { [weak self] _, inInputData, _, _, _ in
            guard let self else { return }
            let mono = Self.extractMonoFloat(from: inInputData, isFloat: isFloat, bitsPerChannel: bitsPerChannel)
            guard !mono.isEmpty else { return }
            var rms: Float = 0
            vDSP_rmsqv(mono, 1, &rms, vDSP_Length(mono.count))
            if !rms.isFinite { rms = 0 }
            self.lock.lock()
            if rms > 1e-6 {
                self.receivedNonZeroAudio = true
            }
            let cb = self.onSamples
            self.lock.unlock()
            cb?(mono, effectiveRate, rms)
        }

        guard procStatus == noErr, let procID = createdProcID else {
            AudioHardwareDestroyAggregateDevice(createdAggID)
            AudioHardwareDestroyProcessTap(createdTapID)
            throw NSError(
                domain: "CoreAudioSystemTap",
                code: Int(procStatus),
                userInfo: [NSLocalizedDescriptionKey: "Не удалось запустить поток системного звука"]
            )
        }

        let startStatus = AudioDeviceStart(createdAggID, procID)
        guard startStatus == noErr else {
            AudioDeviceDestroyIOProcID(createdAggID, procID)
            AudioHardwareDestroyAggregateDevice(createdAggID)
            AudioHardwareDestroyProcessTap(createdTapID)
            throw NSError(
                domain: "CoreAudioSystemTap",
                code: Int(startStatus),
                userInfo: [NSLocalizedDescriptionKey: "Доступ к системному звуку отклонен macOS"]
            )
        }

        lock.lock()
        self.tapObjectID = createdTapID
        self.aggregateDeviceID = createdAggID
        self.ioProcID = procID
        self.activeOutputDeviceID = outDevID
        self.activeOutputUID = outUID
        self.activeOutputNominalRate = outNominalRate
        self.receivedNonZeroAudio = false
        self.running = true
        lock.unlock()
    }

    private func installDefaultOutputRouteListener() {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            self.scheduleRouteRebuild()
        }
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, routeQueue, block) == noErr {
            lock.lock()
            self.routeListenerBlock = block
            lock.unlock()
        }
    }

    private func installOutputDeviceFormatListener(deviceID: AudioDeviceID) {
        removeOutputDeviceFormatListener()
        guard deviceID != kAudioObjectUnknown else { return }

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            self.scheduleRouteRebuild()
        }
        var rateAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var fmtAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamFormat,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        let r1 = AudioObjectAddPropertyListenerBlock(deviceID, &rateAddr, routeQueue, block)
        let r2 = AudioObjectAddPropertyListenerBlock(deviceID, &fmtAddr, routeQueue, block)
        if r1 == noErr || r2 == noErr {
            lock.lock()
            self.deviceFormatListenerBlock = block
            self.observedFormatDeviceID = deviceID
            lock.unlock()
        }
    }

    private func removeOutputDeviceFormatListener() {
        lock.lock()
        let block = deviceFormatListenerBlock
        let devID = observedFormatDeviceID
        deviceFormatListenerBlock = nil
        observedFormatDeviceID = AudioDeviceID(kAudioObjectUnknown)
        lock.unlock()

        if let block, devID != kAudioObjectUnknown {
            var rateAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyNominalSampleRate,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var fmtAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreamFormat,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            _ = AudioObjectRemovePropertyListenerBlock(devID, &rateAddr, routeQueue, block)
            _ = AudioObjectRemovePropertyListenerBlock(devID, &fmtAddr, routeQueue, block)
        }
    }

    private func removeDefaultOutputRouteListener() {
        removeOutputDeviceFormatListener()
        lock.lock()
        let block = routeListenerBlock
        routeListenerBlock = nil
        routeRebuildWorkItem?.cancel()
        routeRebuildWorkItem = nil
        lock.unlock()

        if let block {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            _ = AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, routeQueue, block)
        }
    }

    private func scheduleRouteRebuild() {
        lock.lock()
        guard running else {
            lock.unlock()
            return
        }
        routeRebuildWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let stillRunning = self.running
            let prevDevID = self.activeOutputDeviceID
            let prevUID = self.activeOutputUID
            let prevRate = self.activeOutputNominalRate
            self.lock.unlock()
            guard stillRunning else { return }

            let nextDevID = Self.defaultOutputDeviceID()
            let nextUID = Self.readDeviceUID(deviceID: nextDevID)
            let nextRate = Self.readDeviceNominalOrStreamSampleRate(deviceID: nextDevID)
            let rateChanged = (prevRate > 0 && nextRate > 0 && abs(nextRate - prevRate) > 1.0)
            guard nextUID != prevUID || nextDevID != prevDevID || rateChanged else {
                // Still notify route observer in case data-source ('ispk' <-> 'hdpn' 3.5mm jack) toggled on same BuiltIn device
                self.lock.lock()
                let routeCB = self.onRouteChanged
                self.lock.unlock()
                routeCB?()
                return
            }
            self.performTapRebuildWithRetry()
        }
        routeRebuildWorkItem = work
        lock.unlock()
        routeQueue.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func teardownAudioObjectsOnly() {
        lock.lock()
        let wasRunning = running
        let aggID = aggregateDeviceID
        let tapID = tapObjectID
        let procID = ioProcID
        aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
        tapObjectID = AudioObjectID(kAudioObjectUnknown)
        ioProcID = nil
        lock.unlock()

        if aggID != kAudioObjectUnknown {
            if let procID {
                if wasRunning {
                    _ = AudioDeviceStop(aggID, procID)
                }
                _ = AudioDeviceDestroyIOProcID(aggID, procID)
            }
            _ = AudioHardwareDestroyAggregateDevice(aggID)
        }
        if tapID != kAudioObjectUnknown {
            _ = AudioHardwareDestroyProcessTap(tapID)
        }
    }

    func stop() {
        removeDefaultOutputRouteListener()
        lock.lock()
        let wasRunning = running
        running = false
        let aggID = aggregateDeviceID
        let tapID = tapObjectID
        let procID = ioProcID
        aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
        tapObjectID = AudioObjectID(kAudioObjectUnknown)
        ioProcID = nil
        lock.unlock()

        if aggID != kAudioObjectUnknown {
            if let procID {
                if wasRunning {
                    _ = AudioDeviceStop(aggID, procID)
                }
                _ = AudioDeviceDestroyIOProcID(aggID, procID)
            }
            _ = AudioHardwareDestroyAggregateDevice(aggID)
        }
        if tapID != kAudioObjectUnknown {
            _ = AudioHardwareDestroyProcessTap(tapID)
        }
    }

    deinit {
        stop()
    }

    // MARK: - CoreAudio Property & Buffer Helpers

    private static func ownProcessAudioObjectIDs() -> [AudioObjectID] {
        var pid: pid_t = getpid()
        var procObjID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let st = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            UInt32(MemoryLayout<pid_t>.size),
            &pid,
            &size,
            &procObjID
        )
        if st == noErr && procObjID != kAudioObjectUnknown {
            return [procObjID]
        }
        return []
    }

    private static func readTapUID(tapID: AudioObjectID) -> String? {
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let st = AudioObjectGetPropertyData(tapID, &addr, 0, nil, &size, &cfStr)
        guard st == noErr, let val = cfStr?.takeRetainedValue() else { return nil }
        return val as String
    }

    private static func readTapFormat(tapID: AudioObjectID) -> AudioStreamBasicDescription? {
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let st = AudioObjectGetPropertyData(tapID, &addr, 0, nil, &size, &asbd)
        return st == noErr ? asbd : nil
    }

    private static func readDeviceInputFormat(deviceID: AudioObjectID) -> AudioStreamBasicDescription? {
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamFormat,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        let st = AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &asbd)
        return st == noErr ? asbd : nil
    }

    private static func defaultOutputDeviceID() -> AudioDeviceID {
        var devID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &devID) == noErr else {
            return AudioDeviceID(kAudioObjectUnknown)
        }
        return devID
    }

    private static func readDeviceUID(deviceID: AudioDeviceID) -> String? {
        guard deviceID != kAudioObjectUnknown else { return nil }
        var uidCF: Unmanaged<CFString>?
        var uidSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var uidAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(deviceID, &uidAddr, 0, nil, &uidSize, &uidCF) == noErr,
              let uid = uidCF?.takeRetainedValue() else { return nil }
        return uid as String
    }

    private static func readDeviceName(deviceID: AudioDeviceID) -> String {
        guard deviceID != kAudioObjectUnknown else { return "" }
        var nameCF: Unmanaged<CFString>?
        var nameSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var nameAddr = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(deviceID, &nameAddr, 0, nil, &nameSize, &nameCF) == noErr,
              let name = nameCF?.takeRetainedValue() else { return "" }
        return name as String
    }

    private static func readDeviceNominalOrStreamSampleRate(deviceID: AudioDeviceID) -> Float64 {
        guard deviceID != kAudioObjectUnknown else { return 0 }
        var nominal: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        var nomAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectGetPropertyData(deviceID, &nomAddr, 0, nil, &size, &nominal) == noErr, nominal > 0 {
            return nominal
        }
        var asbd = AudioStreamBasicDescription()
        var asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var fmtAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamFormat,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectGetPropertyData(deviceID, &fmtAddr, 0, nil, &asbdSize, &asbd) == noErr, asbd.mSampleRate > 0 {
            return asbd.mSampleRate
        }
        return 0
    }

    static func isCurrentDefaultOutputHeadphones() -> Bool {
        let devID = defaultOutputDeviceID()
        guard devID != kAudioObjectUnknown else { return false }

        var transport: UInt32 = 0
        var tSize = UInt32(MemoryLayout<UInt32>.size)
        var tAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        _ = AudioObjectGetPropertyData(devID, &tAddr, 0, nil, &tSize, &transport)

        var dataSrc: UInt32 = 0
        var dsSize = UInt32(MemoryLayout<UInt32>.size)
        var dsAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDataSource,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        let hasDS = (AudioObjectHasProperty(devID, &dsAddr) &&
                     AudioObjectGetPropertyData(devID, &dsAddr, 0, nil, &dsSize, &dataSrc) == noErr)

        let uid = readDeviceUID(deviceID: devID) ?? ""
        let name = readDeviceName(deviceID: devID)
        return AudioOutputRouteClassifier.isHeadphonesOutput(
            transportType: transport,
            dataSourceFourCC: hasDS ? dataSrc : nil,
            deviceUID: uid,
            deviceName: name
        )
    }

    static func isDefaultOutputDeviceRunningAudio() -> Bool {
        let devID = defaultOutputDeviceID()
        guard devID != kAudioObjectUnknown else { return false }

        var running: UInt32 = 0
        var runSize = UInt32(MemoryLayout<UInt32>.size)
        var runAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(devID, &runAddr, 0, nil, &runSize, &running) == noErr else { return false }
        return running != 0
    }

    static func extractMonoFloat(
        from bufferListPtr: UnsafePointer<AudioBufferList>,
        isFloat: Bool,
        bitsPerChannel: UInt32
    ) -> [Float] {
        let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: bufferListPtr))
        guard !abl.isEmpty else { return [] }

        if isFloat && bitsPerChannel == 32 {
            if abl.count > 1 {
                let first = abl[0]
                guard first.mData != nil else { return [] }
                let frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size
                guard frames > 0 else { return [] }
                var mono = [Float](repeating: 0, count: frames)
                let inv = 1.0 / Float(abl.count)
                for buf in abl {
                    guard let ptr = buf.mData?.assumingMemoryBound(to: Float.self) else { continue }
                    let n = min(frames, Int(buf.mDataByteSize) / MemoryLayout<Float>.size)
                    for i in 0..<n {
                        let v = ptr[i]
                        if v.isFinite { mono[i] += v * inv }
                    }
                }
                return mono
            } else {
                let buf = abl[0]
                let ch = max(1, Int(buf.mNumberChannels))
                guard let ptr = buf.mData?.assumingMemoryBound(to: Float.self) else { return [] }
                let totalSamples = Int(buf.mDataByteSize) / MemoryLayout<Float>.size
                let frames = totalSamples / ch
                guard frames > 0 else { return [] }
                var mono = [Float](repeating: 0, count: frames)
                if ch == 1 {
                    for i in 0..<frames {
                        let v = ptr[i]
                        mono[i] = v.isFinite ? v : 0
                    }
                    return mono
                }
                let inv = 1.0 / Float(ch)
                for f in 0..<frames {
                    var sum: Float = 0
                    for c in 0..<ch {
                        let v = ptr[f * ch + c]
                        if v.isFinite { sum += v }
                    }
                    mono[f] = sum * inv
                }
                return mono
            }
        } else if !isFloat && bitsPerChannel == 32 {
            // 32-bit signed integer PCM (common on external USB-C DACs & aggregate bridges): NEVER reinterpret Int32 bits as IEEE Float!
            let scale: Float = 1.0 / 2_147_483_648.0
            if abl.count > 1 {
                let first = abl[0]
                guard first.mData != nil else { return [] }
                let frames = Int(first.mDataByteSize) / MemoryLayout<Int32>.size
                guard frames > 0 else { return [] }
                var mono = [Float](repeating: 0, count: frames)
                let inv = scale / Float(abl.count)
                for buf in abl {
                    guard let ptr = buf.mData?.assumingMemoryBound(to: Int32.self) else { continue }
                    let n = min(frames, Int(buf.mDataByteSize) / MemoryLayout<Int32>.size)
                    for i in 0..<n { mono[i] += Float(ptr[i]) * inv }
                }
                return mono
            } else {
                let buf = abl[0]
                let ch = max(1, Int(buf.mNumberChannels))
                guard let ptr = buf.mData?.assumingMemoryBound(to: Int32.self) else { return [] }
                let totalSamples = Int(buf.mDataByteSize) / MemoryLayout<Int32>.size
                let frames = totalSamples / ch
                guard frames > 0 else { return [] }
                var mono = [Float](repeating: 0, count: frames)
                let inv = scale / Float(ch)
                for f in 0..<frames {
                    var sum: Float = 0
                    for c in 0..<ch { sum += Float(ptr[f * ch + c]) }
                    mono[f] = sum * inv
                }
                return mono
            }
        } else if bitsPerChannel == 16 {
            if abl.count > 1 {
                let first = abl[0]
                guard first.mData != nil else { return [] }
                let frames = Int(first.mDataByteSize) / MemoryLayout<Int16>.size
                guard frames > 0 else { return [] }
                var mono = [Float](repeating: 0, count: frames)
                let scale = 1.0 / (32768.0 * Float(abl.count))
                for buf in abl {
                    guard let ptr = buf.mData?.assumingMemoryBound(to: Int16.self) else { continue }
                    let n = min(frames, Int(buf.mDataByteSize) / MemoryLayout<Int16>.size)
                    for i in 0..<n { mono[i] += Float(ptr[i]) * scale }
                }
                return mono
            } else {
                let buf = abl[0]
                let ch = max(1, Int(buf.mNumberChannels))
                guard let ptr = buf.mData?.assumingMemoryBound(to: Int16.self) else { return [] }
                let totalSamples = Int(buf.mDataByteSize) / MemoryLayout<Int16>.size
                let frames = totalSamples / ch
                guard frames > 0 else { return [] }
                var mono = [Float](repeating: 0, count: frames)
                let scale = 1.0 / (32768.0 * Float(ch))
                for f in 0..<frames {
                    var sum: Float = 0
                    for c in 0..<ch { sum += Float(ptr[f * ch + c]) }
                    mono[f] = sum * scale
                }
                return mono
            }
        }

        return []
    }
}

/// Dedicated ~15 Hz audio level publisher isolated from `MeetingSessionController`
/// so real-time meter redraws never invalidate the transcript `LazyVStack` or `TextEditor`.
@MainActor
public final class MeetingAudioLevels: ObservableObject {
    @Published public var micLevel: Float = 0
    @Published public var systemLevel: Float = 0

    public init() {}

    public func reset() {
        micLevel = 0
        systemLevel = 0
    }
}

/// Dedicated 1 Hz live elapsed-time publisher isolated from `MeetingSessionController.currentDocument`
/// so ticking `0:01 -> 0:02` NEVER triggers `LazyVStack` or `TextEditor` invalidations on long calls.
@MainActor
public final class MeetingLiveClock: ObservableObject {
    @Published public var elapsedSeconds: Double = 0

    public init() {}

    public func reset() {
        elapsedSeconds = 0
    }
}

/// High-level Granola-style Live Meeting Coordinator:
/// - Captures Mic ("Вы" / saved user name) + System Audio (`CoreAudioSystemTap`) simultaneously
/// - Performs loudspeaker acoustic bleed suppression (auto-disabled on headphones!) + word-level echo deduplication + 32-dim MFCC voiceprint speaker clustering
/// - Streams utterances through warm local `GigaAM v3` (or selected dictation model) in real time
/// - Persists debounced checkpoints to `~/Block/meetings/...md` and `AgentBridgeStore` with zero-drop tail drain
@MainActor
public final class MeetingSessionController: ObservableObject {
    private static let localSpeakerNameKey = "block.meeting.localSpeakerName"

    @Published public var isRecording: Bool = false
    @Published public var systemAudioActive: Bool = false
    @Published public var canOfferAudioPermissionHint: Bool = false
    @Published public var isSystemMicMuted: Bool = false
    @Published public var isHeadphonesOutput: Bool = false
    @Published public var statusWarning: String = ""
    @Published public var transcribingChunksCount: Int = 0
    @Published public var asrFailureCount: Int = 0

    @Published public var currentDocument: MeetingDocument? = nil
    @Published public var currentVaultItem: VaultItem? = nil
    @Published public var savedMeetings: [SearchHit] = []

    public let levels = MeetingAudioLevels()
    public let clock = MeetingLiveClock()

    // UI state for MeetingWorkspaceView & Floating Companion Overlay (zero @State macro!)
    @Published public var activeTab: MeetingWorkspaceTab = .transcript
    @Published public var speakerFilterID: String? = nil
    @Published public var renamingSpeakerID: String? = nil
    @Published public var renameDraftText: String = ""
    @Published public var isAddingSection: Bool = false
    @Published public var pendingSectionAnchorUtteranceID: String? = nil
    @Published public var newSectionDraftTitle: String = ""
    @Published public var quickNoteDraft: String = ""
    @Published public var followLiveBottom: Bool = true

    public enum MeetingWorkspaceTab: String, CaseIterable, Identifiable {
        case transcript
        case notes

        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .transcript: return "Транскрипт"
            case .notes: return "Заметки"
            }
        }
    }

    /// Holds the document + vault item + per-session voiceprint clusterer so post-stop tail flushes
    /// cluster against the exact speakers of that session and persist cleanly even if the user navigates away.
    private final class SessionDocumentTarget {
        let sessionID: UUID
        var document: MeetingDocument
        var vaultItem: VaultItem?
        let voiceprintClusterer = OnlineVoiceprintClusterer(maxRemoteSpeakers: 6)
        var asrFailures: Int = 0
        let createdAt = Date()

        init(sessionID: UUID, document: MeetingDocument, vaultItem: VaultItem? = nil) {
            self.sessionID = sessionID
            self.document = document
            self.vaultItem = vaultItem
        }
    }

    private let engine: JarvisEngine
    private let bridge: AgentBridgeStore
    private let workerProvider: @MainActor () -> ParakeetWorkerClient
    private let onVaultUpdated: @MainActor (String?) -> Void

    // Serialized exclusively on `audioQueue`
    private final class SegmenterBox: @unchecked Sendable {
        var mic = RealtimeSpeechSegmenter(role: .mic)
        var sys = RealtimeSpeechSegmenter(role: .system)
        func reset(meetingStartedMonotonic: CFAbsoluteTime) {
            mic = RealtimeSpeechSegmenter(role: .mic, meetingStartedMonotonic: meetingStartedMonotonic)
            sys = RealtimeSpeechSegmenter(role: .system, meetingStartedMonotonic: meetingStartedMonotonic)
        }
    }

    // Lock-protected ~15 Hz throttle for level meter dispatches from real-time audio callbacks
    private final class MeterThrottle: @unchecked Sendable {
        private let lock = NSLock()
        private var lastMicDispatch: CFAbsoluteTime = 0
        private var lastSysDispatch: CFAbsoluteTime = 0

        func shouldDispatch(isMic: Bool, now: CFAbsoluteTime) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if isMic {
                guard now - lastMicDispatch >= 0.066 else { return false }
                lastMicDispatch = now
                return true
            } else {
                guard now - lastSysDispatch >= 0.066 else { return false }
                lastSysDispatch = now
                return true
            }
        }

        func reset() {
            lock.lock()
            lastMicDispatch = 0
            lastSysDispatch = 0
            lock.unlock()
        }
    }

    // Shared lock-protected rolling system RMS for loudspeaker-to-mic bleed suppression (auto-bypassed on headphones!)
    private final class BleedTracker: @unchecked Sendable {
        private let lock = NSLock()
        private var smoothedSystemRMS: Double = 0
        private var headphonesMode: Bool = false

        var isHeadphonesActive: Bool {
            lock.lock()
            defer { lock.unlock() }
            return headphonesMode
        }

        func setHeadphonesMode(_ isHeadphones: Bool) {
            lock.lock()
            headphonesMode = isHeadphones
            lock.unlock()
        }

        func updateSystemRMS(_ rms: Float) {
            lock.lock()
            let r = Double(rms)
            smoothedSystemRMS = (r > smoothedSystemRMS)
                ? (smoothedSystemRMS * 0.45 + r * 0.55)
                : (smoothedSystemRMS * 0.88 + r * 0.12)
            lock.unlock()
        }

        func currentMicBleedGate() -> Double {
            lock.lock()
            let isHP = headphonesMode
            let sys = smoothedSystemRMS
            lock.unlock()
            return MeetingBleedGateCalculator.micBleedGate(smoothedSystemRMS: sys, isHeadphones: isHP)
        }

        func reset(isHeadphones: Bool = false) {
            lock.lock()
            smoothedSystemRMS = 0
            headphonesMode = isHeadphones
            lock.unlock()
        }
    }

    private let audioQueue = DispatchQueue(label: "dev.block.meeting-segmenter", qos: .userInitiated)
    private let segmenters = SegmenterBox()
    private let meterThrottle = MeterThrottle()
    private let bleedTracker = BleedTracker()
    private let tailTracker = MeetingTailPipelineTracker()

    private var micTap: MeetingMicrophoneTap?
    private var systemTap: CoreAudioSystemTap?
    private var durationTimer: Timer?
    private var debouncePersistTask: Task<Void, Never>?
    private var checkpointDebounce = MeetingCheckpointDebounceState(maxWaitSeconds: 8.0)
    private var sessionID = UUID()
    private var lastStoppedSessionID: UUID? = nil
    private var sessionTargets: [UUID: SessionDocumentTarget] = [:]
    private var silentSystemTapWhileOutputRunningSeconds: Int = 0
    private var hasShownQuietOutputHintForCurrentRoute: Bool = false

    public init(
        engine: JarvisEngine,
        bridge: AgentBridgeStore,
        workerProvider: @escaping @MainActor () -> ParakeetWorkerClient,
        onVaultUpdated: @escaping @MainActor (String?) -> Void
    ) {
        self.engine = engine
        self.bridge = bridge
        self.workerProvider = workerProvider
        self.onVaultUpdated = onVaultUpdated
        self.refreshSavedMeetingsList()
    }

    public func refreshSavedMeetingsList() {
        savedMeetings = (try? engine.recent(limit: 100, kind: .meeting)) ?? []
    }

    public var savedLocalSpeakerName: String {
        get {
            let s = UserDefaults.standard.string(forKey: Self.localSpeakerNameKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return s.isEmpty ? "Вы" : s
        }
        set {
            let clean = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.isEmpty { return }
            UserDefaults.standard.set(clean, forKey: Self.localSpeakerNameKey)
        }
    }

    public func loadSavedMeeting(_ item: VaultItem) {
        guard !isRecording else { return }
        flushPendingDebouncedCheckpoint()

        if let existingTarget = sessionTargets.values.first(where: {
            $0.vaultItem?.id == item.id || $0.document.id == item.id
        }) {
            let hasInFlightTail = tailTracker.inFlightCount(for: existingTarget.sessionID) > 0
            sessionID = existingTarget.sessionID
            if !hasInFlightTail {
                let latestItem = (FileManager.default.fileExists(atPath: item.filePath)
                    ? (try? engine.store.parseFile(at: URL(fileURLWithPath: item.filePath)))
                    : nil) ?? item
                if existingTarget.vaultItem?.contentHash != latestItem.contentHash {
                    var refreshed = MeetingMarkdownCodec.parse(from: latestItem)
                    if refreshed.id != latestItem.id { refreshed.id = latestItem.id }
                    existingTarget.document = refreshed
                    existingTarget.vaultItem = latestItem
                } else if existingTarget.vaultItem == nil {
                    existingTarget.vaultItem = latestItem
                }
            } else if existingTarget.vaultItem == nil {
                existingTarget.vaultItem = item
            }
            currentVaultItem = existingTarget.vaultItem ?? item
            currentDocument = existingTarget.document
        } else {
            let latestItem = (FileManager.default.fileExists(atPath: item.filePath)
                ? (try? engine.store.parseFile(at: URL(fileURLWithPath: item.filePath)))
                : nil) ?? item
            let loadedSessionID = UUID()
            sessionID = loadedSessionID
            var doc = MeetingMarkdownCodec.parse(from: latestItem)
            if doc.id != latestItem.id { doc.id = latestItem.id }
            let target = SessionDocumentTarget(sessionID: loadedSessionID, document: doc, vaultItem: latestItem)
            sessionTargets[loadedSessionID] = target
            currentVaultItem = latestItem
            currentDocument = doc
        }

        statusWarning = ""
        canOfferAudioPermissionHint = false
        isSystemMicMuted = false
        speakerFilterID = nil
        renamingSpeakerID = nil
        isAddingSection = false
    }

    public func unmuteSystemMicrophone() {
        _ = VoiceCommandRouter.unmuteInputMicrophoneIfMuted()
        isSystemMicMuted = VoiceCommandRouter.isInputMicrophoneMuted()
        if !isSystemMicMuted && statusWarning == "Микрофон заглушен в системе" {
            statusWarning = systemAudioActive ? "" : "Системный звук не разрешен - сейчас пишется только ваш микрофон"
        }
    }

    public func startMeeting(suggestedTitle: String? = nil) async -> Bool {
        if isRecording { return true }
        flushPendingDebouncedCheckpoint()

        // 1) Check Microphone authorization
        let auth = AVCaptureDevice.authorizationStatus(for: .audio)
        if auth == .notDetermined {
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            if !granted {
                statusWarning = "Нет доступа к микрофону"
                return false
            }
        } else if auth == .denied || auth == .restricted {
            statusWarning = "Разрешите микрофон в Настройках macOS"
            return false
        }

        let now = Date()
        let monotonicStart = CFAbsoluteTimeGetCurrent()
        let timeFmt = DateFormatter()
        timeFmt.locale = Locale(identifier: "ru_RU")
        timeFmt.dateFormat = "HH:mm"
        let autoTitle = Self.deriveInitialMeetingTitle(suggested: suggestedTitle, fallbackTime: timeFmt.string(from: now))
        let localName = savedLocalSpeakerName

        let initialDoc = MeetingDocument(
            title: autoTitle,
            startedAt: now,
            durationSeconds: 0,
            speakers: [
                MeetingSpeaker(id: "local_user", name: localName, colorIndex: 0, isLocalUser: true)
            ],
            utterances: [],
            sections: [],
            notes: ""
        )

        let mySession = UUID()
        self.sessionID = mySession
        let target = SessionDocumentTarget(sessionID: mySession, document: initialDoc, vaultItem: nil)
        // Prune only oldest finished idle historical targets so any recent post-stop tail target remains intact
        if sessionTargets.count > 6 {
            let oldestKeys = sessionTargets.values
                .filter { tailTracker.inFlightCount(for: $0.sessionID) == 0 }
                .sorted { $0.createdAt < $1.createdAt }
                .dropLast(4)
                .map(\.sessionID)
            for k in oldestKeys {
                tailTracker.unregisterSessionIfIdle(k)
                sessionTargets.removeValue(forKey: k)
            }
        }
        tailTracker.registerSession(mySession)
        sessionTargets[mySession] = target

        let headphonesNow = CoreAudioSystemTap.isCurrentDefaultOutputHeadphones()
        self.currentDocument = initialDoc
        self.currentVaultItem = nil
        self.activeTab = .transcript
        self.speakerFilterID = nil
        self.renamingSpeakerID = nil
        self.isAddingSection = false
        self.pendingSectionAnchorUtteranceID = nil
        self.quickNoteDraft = ""
        self.followLiveBottom = true
        self.asrFailureCount = 0
        self.isHeadphonesOutput = headphonesNow
        self.isSystemMicMuted = VoiceCommandRouter.isInputMicrophoneMuted()
        self.statusWarning = self.isSystemMicMuted ? "Микрофон заглушен в системе" : ""
        self.silentSystemTapWhileOutputRunningSeconds = 0
        self.hasShownQuietOutputHintForCurrentRoute = false
        self.levels.reset()
        self.clock.reset()

        self.bleedTracker.reset(isHeadphones: headphonesNow)
        self.meterThrottle.reset()
        let segBox = self.segmenters
        self.audioQueue.sync {
            segBox.reset(meetingStartedMonotonic: monotonicStart)
        }

        workerProvider().prewarmAsync()

        // 2) Start strictly nonisolated Mic AVAudioEngine wrapper
        let mTap = MeetingMicrophoneTap()
        let throttle = self.meterThrottle
        let bleed = self.bleedTracker
        mTap.onSamples = { [weak self, segBox, throttle, bleed] mono, srcRate, rms in
            guard let self else { return }
            let nowMono = CFAbsoluteTimeGetCurrent()
            if throttle.shouldDispatch(isMic: true, now: nowMono) {
                let level = min(1.0, pow(rms * 8.0, 0.82))
                Task { @MainActor [weak self] in
                    guard let self, self.sessionID == mySession, self.isRecording else { return }
                    self.levels.micLevel = level
                }
            }
            let bleedGate = bleed.currentMicBleedGate()
            let hpAtCapture = bleed.isHeadphonesActive
            self.audioQueue.async { [weak self, segBox] in
                guard let self else { return }
                let completed = segBox.mic.append(
                    monoSamples: mono,
                    sourceSampleRate: srcRate,
                    bleedSuppressionGate: bleedGate,
                    nowMonotonic: nowMono
                )
                for seg in completed {
                    self.enqueueSegmentForTranscription(seg, session: mySession, isHeadphonesAtCapture: hpAtCapture)
                }
            }
        }

        do {
            try mTap.start()
            self.micTap = mTap
        } catch {
            statusWarning = "Ошибка микрофона: \(error.localizedDescription)"
            return false
        }

        // 3) Start Native CoreAudio System Process Tap (degrades gracefully if permission not yet granted!)
        let sysTap = CoreAudioSystemTap()
        sysTap.onRouteChanged = { [weak self, bleed] in
            let hp = CoreAudioSystemTap.isCurrentDefaultOutputHeadphones()
            bleed.setHeadphonesMode(hp)
            Task { @MainActor [weak self] in
                guard let self, self.sessionID == mySession, self.isRecording else { return }
                self.isHeadphonesOutput = hp
                self.silentSystemTapWhileOutputRunningSeconds = 0
                self.hasShownQuietOutputHintForCurrentRoute = false
                if self.statusWarning.hasPrefix("Сбой переключения системного звука") {
                    self.statusWarning = self.isSystemMicMuted ? "Микрофон заглушен в системе" : ""
                }
            }
        }
        sysTap.onRebuildError = { [weak self] errMsg in
            Task { @MainActor [weak self] in
                guard let self, self.sessionID == mySession, self.isRecording else { return }
                self.systemAudioActive = false
                self.canOfferAudioPermissionHint = true
                let clean = errMsg
                    .replacingOccurrences(of: "\u{0451}", with: "е")
                    .replacingOccurrences(of: "\u{2014}", with: "-")
                    .replacingOccurrences(of: "\u{2013}", with: "-")
                self.statusWarning = "Сбой переключения системного звука: \(clean)"
            }
        }
        sysTap.onSamples = { [weak self, segBox, throttle, bleed] mono, rate, rms in
            guard let self else { return }
            bleed.updateSystemRMS(rms)
            let nowMono = CFAbsoluteTimeGetCurrent()
            if throttle.shouldDispatch(isMic: false, now: nowMono) {
                let level = min(1.0, pow(rms * 7.5, 0.82))
                Task { @MainActor [weak self] in
                    guard let self, self.sessionID == mySession, self.isRecording else { return }
                    self.levels.systemLevel = level
                }
            }
            let hpAtCapture = bleed.isHeadphonesActive
            self.audioQueue.async { [weak self, segBox] in
                guard let self else { return }
                let completed = segBox.sys.append(
                    monoSamples: mono,
                    sourceSampleRate: rate,
                    nowMonotonic: nowMono
                )
                for seg in completed {
                    self.enqueueSegmentForTranscription(seg, session: mySession, isHeadphonesAtCapture: hpAtCapture)
                }
            }
        }

        do {
            try sysTap.start()
            self.systemTap = sysTap
            self.systemAudioActive = true
            self.canOfferAudioPermissionHint = false
        } catch {
            self.systemTap = nil
            self.systemAudioActive = false
            self.canOfferAudioPermissionHint = true
            self.statusWarning = "Системный звук не разрешен - сейчас пишется только ваш микрофон"
        }

        self.isRecording = true
        _ = persistCheckpoint(markLiveActive: true)

        durationTimer?.invalidate()
        durationTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRecording, let doc = self.currentDocument else { return }
                // Update ONLY `clock.elapsedSeconds` + background `target.document.durationSeconds` —
                // NEVER mutate `self.currentDocument` at 1 Hz, preventing full LazyVStack & TextEditor redraws!
                let elapsed = max(doc.durationSeconds, Date().timeIntervalSince(doc.startedAt))
                self.clock.elapsedSeconds = elapsed
                self.sessionTargets[self.sessionID]?.document.durationSeconds = elapsed

                let hpNow = CoreAudioSystemTap.isCurrentDefaultOutputHeadphones()
                if hpNow != self.isHeadphonesOutput {
                    self.isHeadphonesOutput = hpNow
                    self.bleedTracker.setHeadphonesMode(hpNow)
                }

                let quietAccessHint = "Пока нет звука от собеседников - если они уже говорят, проверьте доступ к записи звука экрана"
                let quietRoomHint = "Пока в звонке тишина - реплики собеседников появятся, когда они начнут говорить"

                let mutedNow = VoiceCommandRouter.isInputMicrophoneMuted()
                if mutedNow != self.isSystemMicMuted {
                    self.isSystemMicMuted = mutedNow
                    if mutedNow && (self.statusWarning.isEmpty || self.statusWarning == quietAccessHint || self.statusWarning == quietRoomHint) {
                        self.statusWarning = "Микрофон заглушен в системе"
                    } else if !mutedNow && self.statusWarning == "Микрофон заглушен в системе" {
                        self.statusWarning = ""
                    }
                }

                // Calm silence / permission detector for `AudioHardwareCreateProcessTap`:
                // Zoom and Google Meet keep the output device running (`DeviceIsRunningSomewhere == true`) even when
                // everyone on the call is quiet for the first 10-20s. Never mark `systemAudioActive = false` or show an
                // alarmist "blocked" error after 5s of silence; check `CGPreflightScreenCaptureAccess()` and show a calm
                // one-time dismissible hint only after >= 22s of active output with zero samples while keeping `systemAudioActive` intact.
                if let sTap = self.systemTap {
                    if sTap.hasReceivedNonZeroAudio {
                        self.silentSystemTapWhileOutputRunningSeconds = 0
                        self.hasShownQuietOutputHintForCurrentRoute = false
                        self.canOfferAudioPermissionHint = false
                        if !self.systemAudioActive {
                            self.systemAudioActive = true
                        }
                        if self.statusWarning == quietAccessHint || self.statusWarning == quietRoomHint {
                            self.statusWarning = self.isSystemMicMuted ? "Микрофон заглушен в системе" : ""
                        }
                    } else if CoreAudioSystemTap.isDefaultOutputDeviceRunningAudio() {
                        self.silentSystemTapWhileOutputRunningSeconds += 1
                        if self.silentSystemTapWhileOutputRunningSeconds >= 22 && !self.hasShownQuietOutputHintForCurrentRoute {
                            let screenAudioGranted = CGPreflightScreenCaptureAccess()
                            if self.statusWarning.isEmpty {
                                self.hasShownQuietOutputHintForCurrentRoute = true
                                self.canOfferAudioPermissionHint = !screenAudioGranted
                                self.statusWarning = screenAudioGranted ? quietRoomHint : quietAccessHint
                            }
                        }
                    } else {
                        self.silentSystemTapWhileOutputRunningSeconds = 0
                    }
                }
            }
        }

        return true
    }

    public var hasPendingPipelineWork: Bool {
        isRecording || tailTracker.totalInFlightCount > 0 || transcribingChunksCount > 0 || debouncePersistTask != nil
    }

    public var hasInFlightSegmentsForLastStoppedSession: Bool {
        guard let last = lastStoppedSessionID else { return false }
        return tailTracker.inFlightCount(for: last) > 0
    }

    public func dismissWarning() {
        statusWarning = ""
        if systemAudioActive {
            canOfferAudioPermissionHint = false
        }
    }

    /// Drains any pending `audioQueue` segment flushes and awaits in-flight ASR tail segments up to `timeoutSeconds`,
    /// guaranteeing final spoken words hit `~/Block/meetings/*.md` before app exit evicts Python ASR workers.
    public func waitForPendingTranscriptionDrain(timeoutSeconds: Double = 4.5) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            audioQueue.async {
                cont.resume()
            }
        }
        _ = await tailTracker.waitForDrain(timeoutSeconds: timeoutSeconds)
        flushPendingDebouncedCheckpoint()
    }

    /// Awaits completion of any in-flight tail segments for the session just stopped by `stopMeeting()`
    /// and verifies final persistence + non-zero ASR result.
    public func finalizeStoppedMeetingAfterDrain(timeoutSeconds: Double = 4.5) async -> Bool {
        guard let stoppedID = lastStoppedSessionID else { return true }
        let deadline = CFAbsoluteTimeGetCurrent() + max(0.1, timeoutSeconds)
        while CFAbsoluteTimeGetCurrent() < deadline {
            if tailTracker.inFlightCount(for: stoppedID) == 0 { break }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        guard let target = sessionTargets[stoppedID] else { return true }
        let isViewing = (sessionID == stoppedID)
        let persistedOK = isViewing
            ? persistCheckpoint(markLiveActive: false, refreshList: true)
            : persistTarget(target, markLiveActive: false, updateBridge: !isRecording, refreshList: true)
        if target.document.utterances.isEmpty && target.asrFailures > 0 {
            if isViewing && statusWarning.isEmpty {
                statusWarning = "Не удалось распознать речь (ошибок ASR: \(target.asrFailures))"
            }
            return false
        }
        return persistedOK
    }

    @discardableResult
    public func stopMeeting() -> Bool {
        guard isRecording else { return true }
        debouncePersistTask?.cancel()
        debouncePersistTask = nil

        let finishingSession = sessionID
        lastStoppedSessionID = finishingSession
        isRecording = false
        durationTimer?.invalidate()
        durationTimer = nil
        levels.reset()

        micTap?.stop()
        micTap = nil
        systemTap?.stop()
        systemTap = nil
        systemAudioActive = false
        canOfferAudioPermissionHint = false

        if var doc = currentDocument {
            let finalElapsed = max(max(doc.durationSeconds, clock.elapsedSeconds), Date().timeIntervalSince(doc.startedAt))
            doc.durationSeconds = finalElapsed
            clock.elapsedSeconds = finalElapsed
            currentDocument = doc
            sessionTargets[finishingSession]?.document = doc
        }

        // Flush any final unspoken tail segments from both mic & system audio SYNCHRONOUSLY on `audioQueue`
        // so `tailTracker` holds exact in-flight slots before `stopMeeting()` evaluates completion!
        let segBox = self.segmenters
        let stopMonotonic = CFAbsoluteTimeGetCurrent()
        let hpAtStop = self.bleedTracker.isHeadphonesActive
        audioQueue.sync {
            let tailMic = segBox.mic.flushRemaining(nowMonotonic: stopMonotonic)
            let tailSys = segBox.sys.flushRemaining(nowMonotonic: stopMonotonic)
            for seg in [tailMic, tailSys].compactMap({ $0 }) {
                self.enqueueSegmentForTranscription(seg, session: finishingSession, isHeadphonesAtCapture: hpAtStop)
            }
        }

        let persistedOK = persistCheckpoint(markLiveActive: false, refreshList: true)
        let sessionFailures = sessionTargets[finishingSession]?.asrFailures ?? asrFailureCount
        if let doc = currentDocument, doc.utterances.isEmpty && sessionFailures > 0 && tailTracker.inFlightCount(for: finishingSession) == 0 {
            if statusWarning.isEmpty {
                statusWarning = "Не удалось распознать речь (ошибок ASR: \(sessionFailures))"
            }
            return false
        }
        return persistedOK
    }

    nonisolated private func enqueueSegmentForTranscription(
        _ segment: RealtimeSpeechSegmenter.CompletedSegment,
        session: UUID,
        isHeadphonesAtCapture: Bool
    ) {
        // Reserve an in-flight slot synchronously on `audioQueue` BEFORE `Task { @MainActor }`:
        // segments sliced right before `stopMeeting()` are NEVER dropped when `isRecording` flips to `false`!
        guard tailTracker.tryBeginSegment(for: session) else { return }

        let wavURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("block_mtg_\(UUID().uuidString.prefix(8)).wav")
        guard Self.write16kMonoWav(samples: segment.samples16k, to: wavURL) else {
            tailTracker.finishSegment(for: session)
            return
        }

        // Extract acoustic voiceprint vector off-main, WITHOUT mutating cluster centroids yet!
        // Centroid assignment happens ONLY after ASR confirms non-empty spoken text, preventing
        // hold music, notification chimes, or coughs from spawning phantom speakers.
        let extractedVoiceprint: (vector: [Float], voicedSeconds: Double)? = (segment.role == .system)
            ? OnlineVoiceprintClusterer.extractVoiceprint(samples: segment.samples16k, sampleRate: 16_000)
            : nil

        Task { @MainActor [weak self] in
            defer {
                self?.tailTracker.finishSegment(for: session)
                try? FileManager.default.removeItem(at: wavURL)
            }
            guard let self, let target = self.sessionTargets[session] else {
                return
            }

            self.transcribingChunksCount += 1
            let worker = self.workerProvider()
            let hotwords = worker.backend.supportsHotwords ? VoiceCommandRouter.contextualVocabulary() : nil

            defer {
                self.transcribingChunksCount = max(0, self.transcribingChunksCount - 1)
            }

            let rawTranscribedText: String
            do {
                rawTranscribedText = try await worker.transcribe(wavURL: wavURL, hotwords: hotwords).text
            } catch {
                self.asrFailureCount += 1
                target.asrFailures += 1
                if self.sessionID == session {
                    self.statusWarning = MeetingTailPipelineTracker.formatASRErrorWarning(
                        startOffsetSeconds: segment.startOffsetSeconds,
                        errorDescription: error.localizedDescription
                    )
                }
                return
            }

            let text = rawTranscribedText.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\u{0451}", with: "е")
                .replacingOccurrences(of: "\u{0401}", with: "Е")
            guard !text.isEmpty else { return }

            let isViewingThisSession = (self.sessionID == session)
            var doc = isViewingThisSession ? (self.currentDocument ?? target.document) : target.document
            if self.isRecording && isViewingThisSession {
                doc.durationSeconds = max(doc.durationSeconds, self.clock.elapsedSeconds)
            }

            let speakerID: String
            let speakerName: String
            let colorIndex: Int
            let isLocal: Bool

            if segment.role == .mic {
                speakerID = "local_user"
                isLocal = true
                colorIndex = 0
                speakerName = doc.speakers.first(where: { $0.id == speakerID })?.name ?? self.savedLocalSpeakerName
            } else {
                let cluster: OnlineVoiceprintClusterer.ClusterAssignment
                if let vp = extractedVoiceprint {
                    cluster = target.voiceprintClusterer.assignRemoteSpeaker(voiceprint: vp.vector, voicedDurationSeconds: vp.voicedSeconds)
                } else {
                    cluster = OnlineVoiceprintClusterer.ClusterAssignment(speakerID: "remote_1", speakerIndex: 1, colorIndex: 1, similarity: 1.0)
                }
                speakerID = cluster.speakerID
                isLocal = false
                colorIndex = cluster.colorIndex
                if let existing = doc.speakers.first(where: { $0.id == speakerID }) {
                    speakerName = existing.name
                } else {
                    speakerName = "Спикер \(cluster.speakerIndex)"
                }
            }

            let utterance = MeetingUtterance(
                speakerID: speakerID,
                speakerName: speakerName,
                colorIndex: colorIndex,
                isLocalUser: isLocal,
                startOffsetSeconds: segment.startOffsetSeconds,
                endOffsetSeconds: segment.endOffsetSeconds,
                text: text
            )
            doc.appendOrMergeUtterance(utterance, suppressAcousticEcho: !isHeadphonesAtCapture)
            target.document = doc

            if isViewingThisSession {
                self.currentDocument = doc
                if self.isRecording {
                    // Debounce disk + SQLite vector upserts during active speech so rapid turns never stall MainActor
                    self.scheduleDebouncedCheckpoint(delayNanoseconds: 2_000_000_000)
                } else {
                    // Post-stop tail utterance completed after user pressed «Завершить»: flush to disk immediately!
                    _ = self.persistCheckpoint(markLiveActive: false, refreshList: true)
                }
            } else {
                // User already opened another saved meeting while post-stop tail finished transcribing:
                // persist directly into `target` on disk without clobbering `self.currentDocument`,
                // and still update `live_meeting.json` if no newer live recording has started!
                let shouldUpdateBridge = !self.isRecording
                _ = self.persistTarget(target, markLiveActive: false, updateBridge: shouldUpdateBridge, refreshList: true)
            }
        }
    }

    // MARK: - Editing & Vault Persistence

    public func appendQuickNote() {
        let raw = quickNoteDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{0451}", with: "е")
            .replacingOccurrences(of: "\u{0401}", with: "Е")
        guard !raw.isEmpty, var doc = currentDocument else {
            quickNoteDraft = ""
            return
        }
        quickNoteDraft = ""
        let stamp: String
        if isRecording {
            let sec = max(clock.elapsedSeconds, Date().timeIntervalSince(doc.startedAt))
            stamp = "[\(MeetingTimeFormatter.mmss(sec))] "
        } else {
            stamp = ""
        }
        let line = "- \(stamp)\(raw)"
        if doc.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            doc.notes = line
        } else {
            doc.notes += "\n" + line
        }
        currentDocument = doc
        sessionTargets[sessionID]?.document = doc
        scheduleDebouncedCheckpoint(delayNanoseconds: 350_000_000)
    }

    public func updateTitle(_ newTitle: String) {
        guard var doc = currentDocument else { return }
        let clean = newTitle
            .replacingOccurrences(of: "\u{0451}", with: "е")
            .replacingOccurrences(of: "\u{0401}", with: "Е")
            .replacingOccurrences(of: "\u{2014}", with: "-")
            .replacingOccurrences(of: "\u{2013}", with: "-")
        guard doc.title != clean else { return }
        doc.title = clean
        currentDocument = doc
        sessionTargets[sessionID]?.document = doc
        scheduleDebouncedCheckpoint(delayNanoseconds: 500_000_000)
    }

    public func updateNotes(_ newNotes: String) {
        guard var doc = currentDocument, doc.notes != newNotes else { return }
        doc.notes = newNotes
        currentDocument = doc
        sessionTargets[sessionID]?.document = doc
        scheduleDebouncedCheckpoint(delayNanoseconds: 650_000_000)
    }

    private func scheduleDebouncedCheckpoint(delayNanoseconds: UInt64 = 1_800_000_000) {
        debouncePersistTask?.cancel()
        debouncePersistTask = nil

        let decision = checkpointDebounce.registerMutation(
            requestedDelayNanoseconds: delayNanoseconds,
            nowMonotonic: CFAbsoluteTimeGetCurrent()
        )
        switch decision {
        case .flushImmediately:
            _ = persistCheckpoint(markLiveActive: isRecording, refreshList: false)
        case .sleepNanoseconds(let sleepNs):
            debouncePersistTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: sleepNs)
                guard !Task.isCancelled, let self else { return }
                self.debouncePersistTask = nil
                _ = self.persistCheckpoint(markLiveActive: self.isRecording, refreshList: false)
            }
        }
    }

    private func flushPendingDebouncedCheckpoint() {
        guard debouncePersistTask != nil || checkpointDebounce.firstDirtyMonotonic != nil else { return }
        debouncePersistTask?.cancel()
        debouncePersistTask = nil
        checkpointDebounce.markPersisted()
        _ = persistCheckpoint(markLiveActive: isRecording, refreshList: true)
    }

    public func speakersForReassignment() -> [MeetingSpeaker] {
        guard var doc = currentDocument else { return [] }
        doc.ensureLocalSpeakerRegistered(defaultName: savedLocalSpeakerName)
        return doc.speakers
    }

    public func reassignUtteranceSpeaker(utteranceID: String, toSpeakerID targetSpeakerID: String) {
        guard var doc = currentDocument else { return }
        doc.ensureLocalSpeakerRegistered(defaultName: savedLocalSpeakerName)
        guard doc.reassignUtteranceSpeaker(utteranceID: utteranceID, toSpeakerID: targetSpeakerID) else { return }
        if let filter = speakerFilterID, !doc.utterances.contains(where: { $0.speakerID == filter }) {
            speakerFilterID = nil
        }
        currentDocument = doc
        sessionTargets[sessionID]?.document = doc
        _ = persistCheckpoint(markLiveActive: isRecording)
    }

    public func reassignUtteranceToNewSpeaker(utteranceID: String) {
        guard var doc = currentDocument,
              let created = doc.reassignUtteranceToNewSpeaker(utteranceID: utteranceID) else {
            return
        }
        if let filter = speakerFilterID, !doc.utterances.contains(where: { $0.speakerID == filter }) {
            speakerFilterID = nil
        }
        currentDocument = doc
        sessionTargets[sessionID]?.document = doc
        _ = persistCheckpoint(markLiveActive: isRecording)
        beginRenamingSpeaker(created.id, currentName: created.name)
    }

    public func beginRenamingSpeaker(_ speakerID: String, currentName: String) {
        renamingSpeakerID = speakerID
        renameDraftText = currentName
    }

    public func commitSpeakerRename() {
        guard let spkID = renamingSpeakerID, var doc = currentDocument else {
            renamingSpeakerID = nil
            return
        }
        let clean = renameDraftText.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{0451}", with: "е")
            .replacingOccurrences(of: "\u{0401}", with: "Е")
        renamingSpeakerID = nil
        renameDraftText = ""
        guard !clean.isEmpty else { return }

        doc.renameSpeaker(id: spkID, to: clean)
        if spkID == "local_user" {
            savedLocalSpeakerName = clean
        }
        currentDocument = doc
        sessionTargets[sessionID]?.document = doc
        _ = persistCheckpoint(markLiveActive: isRecording)
    }

    public func beginAddingSection(beforeUtteranceID: String? = nil) {
        renamingSpeakerID = nil
        pendingSectionAnchorUtteranceID = beforeUtteranceID
        isAddingSection = true
    }

    public func commitNewSection() {
        guard var doc = currentDocument else {
            isAddingSection = false
            pendingSectionAnchorUtteranceID = nil
            return
        }
        let title = newSectionDraftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitAnchor = pendingSectionAnchorUtteranceID
        isAddingSection = false
        pendingSectionAnchorUtteranceID = nil
        newSectionDraftTitle = ""
        guard !title.isEmpty else { return }

        let anchorID: String?
        if let explicitAnchor {
            anchorID = explicitAnchor
        } else if isRecording {
            anchorID = nil
        } else {
            // On a saved meeting: place the very first header at top if none exists there yet, otherwise append cleanly
            let hasTopHeader = doc.sections.contains { $0.beforeUtteranceID == doc.utterances.first?.id && doc.utterances.first != nil }
            anchorID = hasTopHeader ? nil : doc.utterances.first?.id
        }
        doc.addSection(title: title, beforeUtteranceID: anchorID)
        currentDocument = doc
        sessionTargets[sessionID]?.document = doc
        _ = persistCheckpoint(markLiveActive: isRecording)
    }

    public func toggleSectionCollapsed(_ sectionID: String) {
        guard var doc = currentDocument,
              let idx = doc.sections.firstIndex(where: { $0.id == sectionID }) else { return }
        doc.sections[idx].isCollapsed.toggle()
        currentDocument = doc
        sessionTargets[sessionID]?.document = doc
    }

    public func formattedPlainTranscriptForCopy() -> String {
        guard let doc = currentDocument else { return "" }
        var lines: [String] = [doc.title, ""]
        var emitted = Set<String>()
        for u in doc.utterances {
            for sec in doc.sections where sec.beforeUtteranceID == u.id && !emitted.contains(sec.id) {
                emitted.insert(sec.id)
                lines.append("\(sec.number). \(sec.title)")
                lines.append("")
            }
            lines.append("\(u.speakerName) \(u.formattedTimestamp)")
            lines.append(u.text)
            lines.append("")
        }
        for sec in doc.sections where !emitted.contains(sec.id) {
            lines.append("\(sec.number). \(sec.title)")
            lines.append("")
        }
        if !doc.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("Заметки:")
            lines.append(doc.notes.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func openSystemAudioPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    @discardableResult
    private func persistCheckpoint(markLiveActive: Bool = true, refreshList: Bool = true) -> Bool {
        debouncePersistTask?.cancel()
        debouncePersistTask = nil
        checkpointDebounce.markPersisted()
        guard var doc = currentDocument else { return true }
        if markLiveActive {
            doc.durationSeconds = max(doc.durationSeconds, max(clock.elapsedSeconds, Date().timeIntervalSince(doc.startedAt)))
        }
        let target: SessionDocumentTarget
        if let existingTarget = sessionTargets[sessionID] {
            existingTarget.document = doc
            if currentVaultItem != nil {
                existingTarget.vaultItem = currentVaultItem
            }
            target = existingTarget
        } else {
            let adHoc = SessionDocumentTarget(sessionID: sessionID, document: doc, vaultItem: currentVaultItem)
            sessionTargets[sessionID] = adHoc
            target = adHoc
        }

        let ok = persistTarget(target, markLiveActive: markLiveActive, updateBridge: true, refreshList: refreshList)
        currentVaultItem = target.vaultItem
        return ok
    }

    @discardableResult
    private func persistTarget(_ target: SessionDocumentTarget, markLiveActive: Bool, updateBridge: Bool, refreshList: Bool = true) -> Bool {
        let doc = target.document
        let safeTitle = doc.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Встреча"
            : doc.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let markdownBody = MeetingMarkdownCodec.serializeBody(doc)

        var persistedOK = true
        let hasContent = !doc.utterances.isEmpty || !doc.sections.isEmpty || !doc.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasContent || target.vaultItem != nil {
            do {
                if var existing = target.vaultItem, FileManager.default.fileExists(atPath: existing.filePath) {
                    let titleChanged = (existing.title != safeTitle)
                    existing.title = safeTitle
                    existing.body = markdownBody
                    existing.tags = Array(Set(existing.tags + ["meeting"])).sorted()
                    let saved = try engine.store.updateItem(existing)
                    try? engine.index.upsert(saved)
                    target.vaultItem = saved
                    if refreshList || titleChanged {
                        refreshSavedMeetingsList()
                    }
                    onVaultUpdated(saved.id)
                } else {
                    let created = try engine.store.saveCapture(
                        kind: .meeting,
                        title: safeTitle,
                        body: markdownBody,
                        tags: ["meeting"],
                        provenance: .local
                    )
                    try? engine.index.upsert(created)
                    target.vaultItem = created
                    refreshSavedMeetingsList()
                    onVaultUpdated(created.id)
                }
            } catch {
                persistedOK = false
                statusWarning = "Ошибка сохранения встречи: \(error.localizedDescription)"
            }
        }

        if updateBridge {
            let snap = LiveMeetingSnapshot(
                id: target.vaultItem?.id ?? doc.id,
                isRecording: markLiveActive,
                title: safeTitle,
                startedAt: doc.startedAt,
                durationSeconds: doc.durationSeconds,
                speakerCount: doc.activeSpeakerCount,
                utterances: doc.utterances,
                sections: doc.sections,
                notes: doc.notes,
                vaultItemID: target.vaultItem?.id,
                markdownPath: target.vaultItem?.filePath
            )
            bridge.writeLiveMeetingSnapshot(snap)
        }
        return persistedOK
    }

    // MARK: - Helpers

    private static func deriveInitialMeetingTitle(suggested: String?, fallbackTime: String) -> String {
        if let s = suggested?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
            return s.replacingOccurrences(of: "\u{2014}", with: "-").replacingOccurrences(of: "\u{2013}", with: "-")
        }
        let pulse = AmbientPulseEngine.shared
        if pulse.liveNowCategory == .calls && !pulse.liveNowContext.isEmpty {
            let ctx = pulse.liveNowContext
                .replacingOccurrences(of: "\u{2014}", with: "-")
                .replacingOccurrences(of: "\u{2013}", with: "-")
                .replacingOccurrences(of: "\u{0451}", with: "е")
            return ctx
        }
        return "Встреча · \(fallbackTime)"
    }

    nonisolated private static func write16kMonoWav(samples: [Float], to url: URL) -> Bool {
        guard !samples.isEmpty else { return false }
        var pcm = [Int16]()
        pcm.reserveCapacity(samples.count)
        for s in samples {
            let safe = s.isFinite ? s : 0
            let clamped = max(-1.0, min(1.0, safe))
            pcm.append(Int16(clamped * 32767.0).littleEndian)
        }
        let dataBytes = UInt32(pcm.count * 2)
        var wav = Data(capacity: 44 + Int(dataBytes))
        func u32(_ v: UInt32) { var le = v.littleEndian; wav.append(Data(bytes: &le, count: 4)) }
        func u16(_ v: UInt16) { var le = v.littleEndian; wav.append(Data(bytes: &le, count: 2)) }
        wav.append("RIFF".data(using: .ascii)!)
        u32(36 &+ dataBytes)
        wav.append("WAVEfmt ".data(using: .ascii)!)
        u32(16)
        u16(1)
        u16(1)
        u32(16_000)
        u32(32_000)
        u16(2)
        u16(16)
        wav.append("data".data(using: .ascii)!)
        u32(dataBytes)
        pcm.withUnsafeBytes { wav.append(contentsOf: $0) }
        do {
            try wav.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
