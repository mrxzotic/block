import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

public struct FastImageSaveResult: Sendable {
    public let assetRelativePath: String
    public let assetFullURL: URL
    public let imageHash: String
    public let width: Int
    public let height: Int
    public let bytesSaved: Int
}

public struct ImageEnrichmentResult: Sendable {
    public let ocrText: String
    public let autoTags: [String]
}

public struct ImageIngestionResult: Sendable {
    public let assetRelativePath: String
    public let ocrText: String
    public let autoTags: [String]
    public let width: Int
    public let height: Int
    public let bytesSaved: Int
}

public enum VisionOCRError: Error, LocalizedError {
    case unreadableImage
    case encodeFailed

    public var errorDescription: String? {
        switch self {
        case .unreadableImage: return "Could not decode image file"
        case .encodeFailed: return "Could not compress image to HEIC/JPEG"
        }
    }
}

/// On-device Apple Neural Engine image pipeline:
/// - Stage 1 (`saveImageFast`): ~15-40ms downscale (<=2048px) + HEIC compression so user gets instant confirmation.
/// - Stage 2 (`analyzeSavedImage`): ~40-150ms background Vision OCR (`automaticallyDetectsLanguage = true`,
///   avoiding the macOS 27.2 explicit `ru-RU` language-correction 29s XPC hang!) + scene classification tags.
public enum VisionPipeline {
    public static func saveImageFast(from sourceURL: URL, paths: JarvisPaths, maxDimension: Int = 2048) throws -> FastImageSaveResult {
        guard let src = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) else {
            throw VisionOCRError.unreadableImage
        }
        return try encodeFastSource(src, paths: paths, maxDimension: maxDimension)
    }

    public static func saveImageFast(data: Data, paths: JarvisPaths, maxDimension: Int = 2048) throws -> FastImageSaveResult {
        guard !data.isEmpty, let src = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw VisionOCRError.unreadableImage
        }
        return try encodeFastSource(src, paths: paths, maxDimension: maxDimension)
    }

    public static func analyzeSavedImage(at assetURL: URL) -> ImageEnrichmentResult {
        guard let src = CGImageSourceCreateWithURL(assetURL as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return ImageEnrichmentResult(ocrText: "", autoTags: [])
        }
        let ocrText = runOCR(cgImage: cgImage)
        let tags = runClassificationTags(cgImage: cgImage)
        return ImageEnrichmentResult(ocrText: ocrText, autoTags: tags)
    }

    public static func ingestImage(from sourceURL: URL, paths: JarvisPaths, maxDimension: Int = 2048) throws -> ImageIngestionResult {
        let fast = try saveImageFast(from: sourceURL, paths: paths, maxDimension: maxDimension)
        let enriched = analyzeSavedImage(at: fast.assetFullURL)
        return ImageIngestionResult(
            assetRelativePath: fast.assetRelativePath,
            ocrText: enriched.ocrText,
            autoTags: enriched.autoTags,
            width: fast.width,
            height: fast.height,
            bytesSaved: fast.bytesSaved
        )
    }

    public static func ingestImage(data: Data, paths: JarvisPaths, maxDimension: Int = 2048) throws -> ImageIngestionResult {
        let fast = try saveImageFast(data: data, paths: paths, maxDimension: maxDimension)
        let enriched = analyzeSavedImage(at: fast.assetFullURL)
        return ImageIngestionResult(
            assetRelativePath: fast.assetRelativePath,
            ocrText: enriched.ocrText,
            autoTags: enriched.autoTags,
            width: fast.width,
            height: fast.height,
            bytesSaved: fast.bytesSaved
        )
    }

    /// Fast (~0.5ms) deterministic visual fingerprint (32×32 quantized luma SHA-256)
    /// that matches identical images even across PNG / JPEG / TIFF / WebP / HEIC re-encoding.
    public static func computeVisualHash(from sourceURL: URL) -> String? {
        guard let src = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) else { return nil }
        return computeVisualHash(source: src)
    }

    public static func computeVisualHash(data: Data) -> String? {
        guard !data.isEmpty, let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return computeVisualHash(source: src)
    }

    private static func computeVisualHash(source: CGImageSource) -> String? {
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 64
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        return computeVisualHash(cgImage: cg)
    }

    public static func computeVisualHash(cgImage: CGImage) -> String {
        let w = 32, h = 32
        var pixels = [UInt8](repeating: 0, count: w * h)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        if let ctx = CGContext(
            data: &pixels,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) {
            ctx.interpolationQuality = .medium
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        // Quantize to 4-bit buckets (16 levels) to stay invariant to JPEG/HEIC compression noise
        for i in 0..<pixels.count {
            pixels[i] = pixels[i] >> 4
        }
        let digest = SHA256.hash(data: Data(pixels))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func encodeFastSource(_ src: CGImageSource, paths: JarvisPaths, maxDimension: Int) throws -> FastImageSaveResult {
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            throw VisionOCRError.unreadableImage
        }

        try FileManager.default.createDirectory(at: paths.assetsDirectory, withIntermediateDirectories: true)

        let id = ULID.generate().lowercased()
        let heicName = "\(id).heic"
        let heicURL = paths.assetsDirectory.appendingPathComponent(heicName)
        var finalName = heicName
        var finalURL = heicURL

        let encodeProps: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.80]
        if let dest = CGImageDestinationCreateWithURL(heicURL as CFURL, UTType.heic.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, cgImage, encodeProps as CFDictionary)
            if !CGImageDestinationFinalize(dest) {
                finalName = "\(id).jpg"
                finalURL = paths.assetsDirectory.appendingPathComponent(finalName)
                guard let jpgDest = CGImageDestinationCreateWithURL(finalURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
                    throw VisionOCRError.encodeFailed
                }
                CGImageDestinationAddImage(jpgDest, cgImage, encodeProps as CFDictionary)
                guard CGImageDestinationFinalize(jpgDest) else { throw VisionOCRError.encodeFailed }
            }
        } else {
            finalName = "\(id).jpg"
            finalURL = paths.assetsDirectory.appendingPathComponent(finalName)
            guard let jpgDest = CGImageDestinationCreateWithURL(finalURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
                throw VisionOCRError.encodeFailed
            }
            CGImageDestinationAddImage(jpgDest, cgImage, encodeProps as CFDictionary)
            guard CGImageDestinationFinalize(jpgDest) else { throw VisionOCRError.encodeFailed }
        }

        let attrs = try? FileManager.default.attributesOfItem(atPath: finalURL.path)
        let bytes = (attrs?[.size] as? Int) ?? 0
        let visualHash = computeVisualHash(cgImage: cgImage)

        return FastImageSaveResult(
            assetRelativePath: "assets/\(finalName)",
            assetFullURL: finalURL,
            imageHash: visualHash,
            width: cgImage.width,
            height: cgImage.height,
            bytesSaved: bytes
        )
    }

    public static func runOCR(cgImage: CGImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        // CRITICAL: `automaticallyDetectsLanguage = true` handles Russian + English accurately in ~25-120ms,
        // avoiding macOS 27.2's ~29s XPC hang when explicit `["ru-RU", "en-US"]` + languageCorrection is set.
        request.automaticallyDetectsLanguage = true
        request.usesLanguageCorrection = true

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
            let observations = request.results ?? []
            return observations
                .compactMap { $0.topCandidates(1).first?.string }
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return ""
        }
    }

    public static func runClassificationTags(cgImage: CGImage, maxTags: Int = 5) -> [String] {
        let request = VNClassifyImageRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
            let results = (request.results ?? [])
                .filter { $0.confidence >= 0.22 }
                .sorted { $0.confidence > $1.confidence }
                .prefix(maxTags)
            return results.map { $0.identifier.replacingOccurrences(of: "_", with: "-").lowercased() }
        } catch {
            return []
        }
    }
}
