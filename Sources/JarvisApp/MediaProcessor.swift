import AppKit
@preconcurrency import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum VideoCompressPreset: String, Sendable {
    case hevc1080
    case compact720

    public var fileSuffix: String {
        switch self {
        case .hevc1080: return "_hevc"
        case .compact720: return "_720p"
        }
    }

    public var videoBitrate: Int {
        switch self {
        case .hevc1080: return 1_500_000
        case .compact720: return 800_000
        }
    }

    public var audioBitrate: Int {
        switch self {
        case .hevc1080: return 96_000
        case .compact720: return 64_000
        }
    }

    public var maxShortSide: CGFloat? {
        switch self {
        case .hevc1080: return nil
        case .compact720: return 720
        }
    }

    /// Adaptive target video bitrate matching both live UI estimates and the actual VideoToolbox encoder.
    public func effectiveVideoBitrate(shortSide: Int, sourceDataRate: Float) -> Int {
        let base: Int
        switch self {
        case .hevc1080:
            if shortSide >= 1800 {
                base = 4_200_000
            } else if shortSide >= 900 {
                base = 1_500_000
            } else {
                base = 950_000
            }
        case .compact720:
            base = 800_000
        }

        if sourceDataRate > 50_000 {
            let factor = (self == .hevc1080) ? 0.72 : 0.65
            let cap = max(self == .hevc1080 ? 300_000 : 250_000, Int(Double(sourceDataRate) * factor))
            return min(base, cap)
        }
        return base
    }

    public func estimateOutputBytes(durationSec: Double, shortSide: Int, sourceDataRate: Float, hasAudio: Bool) -> Int64 {
        let vRate = effectiveVideoBitrate(shortSide: shortSide, sourceDataRate: sourceDataRate)
        let aRate = hasAudio ? audioBitrate : 0
        let raw = durationSec * Double(vRate + aRate) / 8.0 * 1.03
        return max(32_768, Int64(raw.rounded()))
    }
}

public struct DropFilePreview: Equatable, Sendable {
    public let fileName: String
    public let extraCount: Int
    public let sourceBytes: Int64
    public let headerMeta: String
    public let estimatedHEVCBytes: Int64?
    public let estimated720pBytes: Int64?
    public let estimatedJPGBytes: Int64?
    public let durationText: String?
    public let isScannedPDF: Bool
    public let pageCount: Int?
}

public struct MediaProcessResult: Sendable {
    public let outputURL: URL
    public let sourceBytes: Int64
    public let outputBytes: Int64

    public var summaryText: String {
        let srcMB = Double(sourceBytes) / 1_000_000.0
        let dstMB = Double(outputBytes) / 1_000_000.0
        if srcMB >= 1.0 {
            return String(format: "%.1f -> %.1f МБ", srcMB, dstMB)
        }
        let srcKB = max(1, sourceBytes / 1024)
        let dstKB = max(1, outputBytes / 1024)
        return "\(srcKB) -> \(dstKB) КБ"
    }
}

public enum MediaProcessorError: Error, LocalizedError {
    case noVideoTrack
    case noAudioTrack
    case unreadableImage
    case exportFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noVideoTrack: return "Видеодорожка не найдена"
        case .noAudioTrack: return "Аудиодорожка не найдена"
        case .unreadableImage: return "Не удалось прочитать фото"
        case .exportFailed(let m): return "Ошибка конвертации: \(m)"
        }
    }
}

private final class SendablePumpBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

/// Pure Apple Silicon hardware media processor (VideoToolbox HEVC + AVFoundation Audio PCM + ImageIO).
/// Zero ffmpeg dependency; runs off the main thread and emits live 0..1 progress.
public enum MediaProcessor {
    public static let videoExtensions: Set<String> = ["mp4", "mov", "m4v", "mkv", "avi", "webm"]
    public static let audioExtensions: Set<String> = ["m4a", "mp3", "wav", "aac", "aiff", "caf", "flac", "ogg"]
    public static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "webp", "heic", "tiff", "gif", "bmp", "avif"]

    public static func uniqueOutputURL(nextTo sourceURL: URL, suffix: String, ext: String) -> URL {
        let dir = BookProcessor.outputDirectory(for: sourceURL)
        let stem = sourceURL.deletingPathExtension().lastPathComponent
        var candidate = dir.appendingPathComponent("\(stem)\(suffix).\(ext)")
        var idx = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(stem)\(suffix)_\(idx).\(ext)")
            idx += 1
        }
        return candidate
    }

    /// Ultra-fast (<15ms) header-only metadata probe for live dropzone/pill previews (zero decoding!).
    public static func probeFile(urls: [URL]) async -> DropFilePreview? {
        guard let first = urls.first else { return nil }
        let resolved = first.resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDir), !isDir.boolValue else {
            return nil
        }

        let name = first.lastPathComponent
        let extra = max(0, urls.count - 1)
        let bytes = fileSize(resolved)
        let sizeStr = BookProcessor.formatBytes(bytes)
        let ext = resolved.pathExtension.lowercased()

        // 1) Video header probe (AVURLAsset container header only)
        if videoExtensions.contains(ext) {
            let asset = AVURLAsset(url: resolved)
            let durationSec = (try? await asset.load(.duration)).map { CMTimeGetSeconds($0) } ?? 0
            let vTracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
            let aTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
            let hasAudio = !aTracks.isEmpty

            var shortSide = 1080
            var srcRate: Float = 0
            if let vt = vTracks.first {
                if let nat = try? await vt.load(.naturalSize) {
                    shortSide = max(2, Int(min(abs(nat.width), abs(nat.height))))
                }
                if let dr = try? await vt.load(.estimatedDataRate), dr.isFinite {
                    srcRate = dr
                }
            }

            let resTag: String
            if shortSide >= 1800 { resTag = "4K" }
            else if shortSide >= 900 { resTag = "1080p" }
            else if shortSide >= 600 { resTag = "720p" }
            else { resTag = "\(shortSide)p" }

            let durStr = durationSec.isFinite && durationSec >= 1 ? formatDuration(durationSec) : nil
            let estHEVC = (durationSec.isFinite && durationSec >= 0.5)
                ? VideoCompressPreset.hevc1080.estimateOutputBytes(durationSec: durationSec, shortSide: shortSide, sourceDataRate: srcRate, hasAudio: hasAudio)
                : nil
            let est720 = (durationSec.isFinite && durationSec >= 0.5)
                ? VideoCompressPreset.compact720.estimateOutputBytes(durationSec: durationSec, shortSide: shortSide, sourceDataRate: srcRate, hasAudio: hasAudio)
                : nil

            var parts = [sizeStr, resTag]
            if let durStr { parts.append(durStr) }
            return DropFilePreview(
                fileName: name,
                extraCount: extra,
                sourceBytes: bytes,
                headerMeta: parts.joined(separator: " · "),
                estimatedHEVCBytes: estHEVC,
                estimated720pBytes: est720,
                estimatedJPGBytes: nil,
                durationText: durStr,
                isScannedPDF: false,
                pageCount: nil
            )
        }

        // 2) Audio header probe
        if audioExtensions.contains(ext) {
            let asset = AVURLAsset(url: resolved)
            let durationSec = (try? await asset.load(.duration)).map { CMTimeGetSeconds($0) } ?? 0
            let durStr = durationSec.isFinite && durationSec >= 1 ? formatDuration(durationSec) : nil
            var parts = [sizeStr]
            if let durStr { parts.append(durStr) }
            return DropFilePreview(
                fileName: name,
                extraCount: extra,
                sourceBytes: bytes,
                headerMeta: parts.joined(separator: " · "),
                estimatedHEVCBytes: nil,
                estimated720pBytes: nil,
                estimatedJPGBytes: nil,
                durationText: durStr,
                isScannedPDF: false,
                pageCount: nil
            )
        }

        // 3) Book / PDF fast probe (pages + scanned detection!)
        if let bookFmt = BookProcessor.detectFormat(for: resolved) {
            let info = BookProcessor.quickProbe(url: resolved, format: bookFmt)
            var parts = [sizeStr]
            if let pages = info.pageCount, pages > 0 {
                parts.append("\(pages) стр.")
            }
            if info.isScannedPDF {
                parts.append("скан OCR")
            }
            return DropFilePreview(
                fileName: name,
                extraCount: extra,
                sourceBytes: bytes,
                headerMeta: parts.joined(separator: " · "),
                estimatedHEVCBytes: nil,
                estimated720pBytes: nil,
                estimatedJPGBytes: nil,
                durationText: nil,
                isScannedPDF: info.isScannedPDF,
                pageCount: info.pageCount
            )
        }

        // 4) Image fast header probe (CGImageSource properties, zero pixel decode!)
        if imageExtensions.contains(ext),
           let src = CGImageSourceCreateWithURL(resolved as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let pw = props[kCGImagePropertyPixelWidth] as? Int,
           let ph = props[kCGImagePropertyPixelHeight] as? Int,
           pw > 0 && ph > 0 {
            let maxDim = max(pw, ph)
            let scale = maxDim > 1600 ? (1600.0 / Double(maxDim)) : 1.0
            let outPixels = Double(pw) * scale * Double(ph) * scale
            // Empirical Q78 JPEG bytes per pixel (~0.13 B/px), capped below source size
            let rawEst = Int64(max(24_000, outPixels * 0.13))
            let estJPG = bytes > 0 ? min(max(24_000, Int64(Double(bytes) * 0.62)), rawEst) : rawEst
            return DropFilePreview(
                fileName: name,
                extraCount: extra,
                sourceBytes: bytes,
                headerMeta: "\(sizeStr) · \(pw)×\(ph)",
                estimatedHEVCBytes: nil,
                estimated720pBytes: nil,
                estimatedJPGBytes: estJPG,
                durationText: nil,
                isScannedPDF: false,
                pageCount: nil
            )
        }

        return DropFilePreview(
            fileName: name,
            extraCount: extra,
            sourceBytes: bytes,
            headerMeta: sizeStr,
            estimatedHEVCBytes: nil,
            estimated720pBytes: nil,
            estimatedJPGBytes: nil,
            durationText: nil,
            isScannedPDF: false,
            pageCount: nil
        )
    }

    public static func formatDuration(_ sec: Double) -> String {
        let total = max(0, Int(sec.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }

    public static func compressVideo(
        sourceURL: URL,
        preset: VideoCompressPreset,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> MediaProcessResult {
        let dstURL = uniqueOutputURL(nextTo: sourceURL, suffix: preset.fileSuffix, ext: "mp4")
        let srcBytes = fileSize(sourceURL)
        let asset = AVURLAsset(url: sourceURL)

        let durationSec = max(0.1, CMTimeGetSeconds(try await asset.load(.duration)))
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let vTrack = videoTracks.first else { throw MediaProcessorError.noVideoTrack }

        let natSize = try await vTrack.load(.naturalSize)
        let transform = try await vTrack.load(.preferredTransform)
        let fps = max(24, Int(round(try await vTrack.load(.nominalFrameRate))))
        let srcDataRate = (try? await vTrack.load(.estimatedDataRate)) ?? 0
        let srcShortSide = max(2, Int(min(abs(natSize.width), abs(natSize.height))))
        let targetVideoBitrate = preset.effectiveVideoBitrate(shortSide: srcShortSide, sourceDataRate: srcDataRate)

        var outW = max(2, Int(abs(natSize.width)))
        var outH = max(2, Int(abs(natSize.height)))
        if let maxShort = preset.maxShortSide {
            let shortSide = CGFloat(min(outW, outH))
            if shortSide > maxShort {
                let scale = maxShort / shortSide
                outW = max(2, (Int(round(CGFloat(outW) * scale)) / 2) * 2)
                outH = max(2, (Int(round(CGFloat(outH) * scale)) / 2) * 2)
            }
        }
        outW = (outW / 2) * 2
        outH = (outH / 2) * 2

        let reader = try AVAssetReader(asset: asset)
        let vOutSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ]
        let vReaderOut = AVAssetReaderTrackOutput(track: vTrack, outputSettings: vOutSettings)
        reader.add(vReaderOut)

        var aReaderOut: AVAssetReaderTrackOutput?
        if let aTrack = audioTracks.first {
            let aOutSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
            let out = AVAssetReaderTrackOutput(track: aTrack, outputSettings: aOutSettings)
            reader.add(out)
            aReaderOut = out
        }

        let writer = try AVAssetWriter(outputURL: dstURL, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true

        let vCompSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: outW,
            AVVideoHeightKey: outH,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: targetVideoBitrate,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps * 2
            ]
        ]
        let vWriterIn = AVAssetWriterInput(mediaType: .video, outputSettings: vCompSettings)
        vWriterIn.transform = transform
        writer.add(vWriterIn)

        var aWriterIn: AVAssetWriterInput?
        if aReaderOut != nil {
            let aCompSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVNumberOfChannelsKey: 2,
                AVSampleRateKey: 44100,
                AVEncoderBitRateKey: preset.audioBitrate
            ]
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: aCompSettings)
            writer.add(input)
            aWriterIn = input
        }

        guard reader.startReading(), writer.startWriting() else {
            try? FileManager.default.removeItem(at: dstURL)
            throw MediaProcessorError.exportFailed((reader.error ?? writer.error)?.localizedDescription ?? "start failed")
        }
        writer.startSession(atSourceTime: .zero)

        let vInBox = SendablePumpBox(vWriterIn)
        let vOutBox = SendablePumpBox(vReaderOut)
        let aInBox = aWriterIn.map { SendablePumpBox($0) }
        let aOutBox = aReaderOut.map { SendablePumpBox($0) }
        let readerBox = SendablePumpBox(reader)
        let writerBox = SendablePumpBox(writer)

        final class PumpGuard: @unchecked Sendable {
            let lock = NSLock()
            var cancelled = false
            var videoLeft = false
            var audioLeft = false
        }
        let guardState = PumpGuard()

        await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                let group = DispatchGroup()
                let vQueue = DispatchQueue(label: "dev.block.media.video", qos: .userInitiated)
                group.enter()
                vInBox.value.requestMediaDataWhenReady(on: vQueue) {
                    var lastReported = -1.0
                    while vInBox.value.isReadyForMoreMediaData {
                        let isCancelled = guardState.lock.withLock { guardState.cancelled }
                        if isCancelled || Task.isCancelled {
                            let shouldLeave = guardState.lock.withLock { () -> Bool in
                                guard !guardState.videoLeft else { return false }
                                guardState.videoLeft = true
                                return true
                            }
                            if shouldLeave {
                                vInBox.value.markAsFinished()
                                group.leave()
                            }
                            break
                        }
                        if let sb = vOutBox.value.copyNextSampleBuffer() {
                            let pts = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb))
                            if pts.isFinite {
                                let pct = min(0.99, max(0.0, pts / durationSec))
                                if pct - lastReported >= 0.03 {
                                    lastReported = pct
                                    onProgress(pct)
                                }
                            }
                            vInBox.value.append(sb)
                        } else {
                            let shouldLeave = guardState.lock.withLock { () -> Bool in
                                guard !guardState.videoLeft else { return false }
                                guardState.videoLeft = true
                                return true
                            }
                            if shouldLeave {
                                vInBox.value.markAsFinished()
                                group.leave()
                            }
                            break
                        }
                    }
                }

                if let aInBox, let aOutBox {
                    let aQueue = DispatchQueue(label: "dev.block.media.audio", qos: .userInitiated)
                    group.enter()
                    aInBox.value.requestMediaDataWhenReady(on: aQueue) {
                        while aInBox.value.isReadyForMoreMediaData {
                            let isCancelled = guardState.lock.withLock { guardState.cancelled }
                            if isCancelled || Task.isCancelled {
                                let shouldLeave = guardState.lock.withLock { () -> Bool in
                                    guard !guardState.audioLeft else { return false }
                                    guardState.audioLeft = true
                                    return true
                                }
                                if shouldLeave {
                                    aInBox.value.markAsFinished()
                                    group.leave()
                                }
                                break
                            }
                            if let sb = aOutBox.value.copyNextSampleBuffer() {
                                aInBox.value.append(sb)
                            } else {
                                let shouldLeave = guardState.lock.withLock { () -> Bool in
                                    guard !guardState.audioLeft else { return false }
                                    guardState.audioLeft = true
                                    return true
                                }
                                if shouldLeave {
                                    aInBox.value.markAsFinished()
                                    group.leave()
                                }
                                break
                            }
                        }
                    }
                }

                group.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
                    cont.resume()
                }
            }
        } onCancel: {
            guardState.lock.withLock { guardState.cancelled = true }
            readerBox.value.cancelReading()
            writerBox.value.cancelWriting()
        }

        if Task.isCancelled || guardState.lock.withLock({ guardState.cancelled }) {
            reader.cancelReading()
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: dstURL)
            throw CancellationError()
        }

        await writer.finishWriting()
        guard reader.status == .completed, writer.status == .completed else {
            try? FileManager.default.removeItem(at: dstURL)
            let errMsg = (reader.error ?? writer.error)?.localizedDescription ?? "incomplete export"
            throw MediaProcessorError.exportFailed(errMsg)
        }

        onProgress(1.0)
        return MediaProcessResult(outputURL: dstURL, sourceBytes: srcBytes, outputBytes: fileSize(dstURL))
    }

    /// Extracts audio from ANY video or audio file into a clean 16 kHz mono Int16 WAV for Parakeet STT.
    public static func extractAudioTo16kWav(from sourceURL: URL) async throws -> URL {
        let asset = AVURLAsset(url: sourceURL)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let aTrack = audioTracks.first else { throw MediaProcessorError.noAudioTrack }

        let reader = try AVAssetReader(asset: asset)
        let outSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let trackOut = AVAssetReaderTrackOutput(track: aTrack, outputSettings: outSettings)
        reader.add(trackOut)
        guard reader.startReading() else {
            throw MediaProcessorError.exportFailed(reader.error?.localizedDescription ?? "audio read failed")
        }

        let tmpWav = FileManager.default.temporaryDirectory
            .appendingPathComponent("block-media-\(UUID().uuidString).wav")
        FileManager.default.createFile(atPath: tmpWav.path, contents: nil)
        let fh = try FileHandle(forWritingTo: tmpWav)
        defer { try? fh.close() }

        try fh.write(contentsOf: makeWavHeader(dataBytes: 0, sampleRate: 16_000))
        var totalPCMBytes: UInt32 = 0

        while let sb = trackOut.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sb) else { continue }
            var length = 0
            var ptr: UnsafeMutablePointer<Int8>?
            if CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &ptr) == kCMBlockBufferNoErr,
               let ptr, length > 0 {
                let data = Data(bytes: ptr, count: length)
                try fh.write(contentsOf: data)
                totalPCMBytes &+= UInt32(length)
            }
        }

        try fh.seek(toOffset: 0)
        try fh.write(contentsOf: makeWavHeader(dataBytes: totalPCMBytes, sampleRate: 16_000))
        try fh.synchronize()
        return tmpWav
    }

    public static func compressImageToJPEG(sourceURL: URL, maxDimension: Int = 1600, quality: CGFloat = 0.78) throws -> MediaProcessResult {
        guard let src = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) else {
            throw MediaProcessorError.unreadableImage
        }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            throw MediaProcessorError.unreadableImage
        }

        let dstURL = uniqueOutputURL(nextTo: sourceURL, suffix: "_min", ext: "jpg")
        guard let dest = CGImageDestinationCreateWithURL(dstURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw MediaProcessorError.exportFailed("JPEG encoder unavailable")
        }
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw MediaProcessorError.exportFailed("JPEG write failed")
        }
        return MediaProcessResult(outputURL: dstURL, sourceBytes: fileSize(sourceURL), outputBytes: fileSize(dstURL))
    }

    private static func fileSize(_ url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
    }

    private static func makeWavHeader(dataBytes: UInt32, sampleRate: UInt32) -> Data {
        var h = Data(capacity: 44)
        func u32(_ v: UInt32) { var le = v.littleEndian; h.append(Data(bytes: &le, count: 4)) }
        func u16(_ v: UInt16) { var le = v.littleEndian; h.append(Data(bytes: &le, count: 2)) }
        h.append("RIFF".data(using: .ascii)!)
        u32(36 &+ dataBytes)
        h.append("WAVE".data(using: .ascii)!)
        h.append("fmt ".data(using: .ascii)!)
        u32(16); u16(1); u16(1); u32(sampleRate); u32(sampleRate * 2); u16(2); u16(16)
        h.append("data".data(using: .ascii)!)
        u32(dataBytes)
        return h
    }
}
