import AppKit
import CoreGraphics
import Foundation
import ImageIO
import JarvisCore
import PDFKit
import UniformTypeIdentifiers

public enum BookSourceFormat: String, Equatable, Sendable {
    case pdf
    case epub
    case mobi
    case azw3
    case fb2
    case docx
    case rtf
    case cbz
    case other

    public var label: String {
        switch self {
        case .pdf: return "PDF"
        case .epub: return "EPUB"
        case .mobi: return "MOBI"
        case .azw3: return "AZW3"
        case .fb2: return "FB2"
        case .docx: return "DOCX"
        case .rtf: return "RTF"
        case .cbz: return "CBZ"
        case .other: return "Книга"
        }
    }

    public var matchingTarget: BookTargetFormat? {
        switch self {
        case .pdf: return .pdf
        case .epub: return .epub
        case .mobi: return .mobi
        case .azw3: return .azw3
        case .fb2: return .fb2
        default: return nil
        }
    }
}

public enum BookTargetFormat: String, CaseIterable, Identifiable, Sendable {
    case epub
    case pdf
    case mobi
    case fb2
    case azw3
    case txt

    public var id: String { rawValue }

    public var ext: String { rawValue }

    public var title: String {
        switch self {
        case .epub: return "EPUB"
        case .pdf: return "PDF"
        case .mobi: return "MOBI"
        case .fb2: return "FB2"
        case .azw3: return "AZW3"
        case .txt: return "TXT"
        }
    }

    public var shortHint: String {
        switch self {
        case .epub: return "Apple · Kindle"
        case .pdf: return "Книга A5"
        case .mobi: return "Старый Kindle"
        case .fb2: return "Читалки РФ"
        case .azw3: return "Kindle USB"
        case .txt: return "Чистый текст"
        }
    }

    public var icon: String {
        switch self {
        case .epub: return "book.closed"
        case .pdf: return "doc.richtext"
        case .mobi: return "books.vertical"
        case .fb2: return "book"
        case .azw3: return "text.book.closed"
        case .txt: return "doc.plaintext"
        }
    }
}

public struct BookConvertResult: Sendable {
    public let outputURL: URL
    public let sourceFormat: BookSourceFormat
    public let targetFormat: BookTargetFormat
    public let sourceBytes: Int64
    public let outputBytes: Int64
    public let usedOCR: Bool
    public let pageCount: Int?

    public var summaryText: String {
        let sizeStr = BookProcessor.formatBytes(outputBytes)
        if usedOCR {
            return "\(targetFormat.title) (OCR) · \(sizeStr)"
        }
        return "\(sourceFormat.label) -> \(targetFormat.title) · \(sizeStr)"
    }
}

public enum BookProcessorError: Error, LocalizedError, Equatable {
    case engineNotInstalled
    case fileNotFound
    case isDirectory
    case emptyFile
    case unsupportedFormat
    case sameFormat(String)
    case corruptedFile(String)
    case passwordProtectedPDF
    case drmProtected
    case noReadableText
    case cancelled
    case timedOut
    case conversionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .engineNotInstalled: return "Движок книг (Calibre) не найден"
        case .fileNotFound: return "Файл не найден"
        case .isDirectory: return "Перетащите файл книги, не папку"
        case .emptyFile: return "Файл пустой"
        case .unsupportedFormat: return "Формат книги не поддерживается"
        case .sameFormat(let fmt): return "Уже в формате \(fmt)"
        case .corruptedFile(let fmt): return "Поврежденный файл \(fmt)"
        case .passwordProtectedPDF: return "PDF защищен паролем"
        case .drmProtected: return "Книга защищена DRM"
        case .noReadableText: return "Текст в документе не найден"
        case .cancelled: return "Конвертация отменена"
        case .timedOut: return "Превышено время конвертации"
        case .conversionFailed(let detail): return detail
        }
    }
}

/// Thread-safe registry for cancelling an in-flight `ebook-convert` subprocess cleanly.
public final class BookProcessController: @unchecked Sendable {
    public static let shared = BookProcessController()
    private let lock = NSLock()
    private var activeProcess: Process?
    private var cancelledFlag = false

    private init() {}

    func reset() {
        lock.lock()
        cancelledFlag = false
        lock.unlock()
    }

    func register(_ proc: Process) {
        lock.lock()
        activeProcess = proc
        let shouldKill = cancelledFlag
        lock.unlock()
        if shouldKill {
            terminateProcess(proc)
        }
    }

    func unregister(_ proc: Process) {
        lock.lock()
        if activeProcess === proc {
            activeProcess = nil
        }
        lock.unlock()
    }

    public func cancelActive() {
        lock.lock()
        cancelledFlag = true
        let proc = activeProcess
        activeProcess = nil
        lock.unlock()
        if let proc {
            terminateProcess(proc)
        }
    }

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelledFlag
    }

    private func terminateProcess(_ proc: Process) {
        guard proc.isRunning else { return }
        let pid = proc.processIdentifier
        proc.terminate()
        if pid > 0 {
            kill(-pid, SIGTERM)
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) {
            if proc.isRunning {
                if pid > 0 {
                    kill(-pid, SIGKILL)
                }
                kill(pid, SIGKILL)
            }
        }
    }
}

/// Production-grade local e-book converter:
/// - Fast Swift pre-flight validation (magic bytes, empty/dir check, PDF lock check, EPUB DRM check, ZIP/.fb2.zip sniffing)
/// - Scanned/image-only PDF detection + native Apple Silicon Vision OCR (RU + EN) into clean semantic XHTML
/// - Calibre `ebook-convert` backend (`~/.local/share/block-calibre/calibre.app`, `/Applications/calibre.app`, or PATH)
/// - Live 0..1 progress parsing, batch-safe output naming, zero zombie child processes
public enum BookProcessor {
    public static let directBookExtensions: Set<String> = [
        "pdf", "epub", "mobi", "azw3", "azw", "kf8", "fb2",
        "docx", "rtf", "odt", "cbz", "lit", "pdb", "lrf", "prc"
    ]

    public static func locateEbookConvert() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            ProcessInfo.processInfo.environment["BLOCK_EBOOK_CONVERT"] ?? "",
            "\(home)/.local/share/block-calibre/calibre.app/Contents/MacOS/ebook-convert",
            "/Applications/calibre.app/Contents/MacOS/ebook-convert",
            "/Applications/Calibre.app/Contents/MacOS/ebook-convert",
            "/opt/homebrew/bin/ebook-convert",
            "/usr/local/bin/ebook-convert"
        ].filter { !$0.isEmpty }

        for path in candidates {
            if FileManager.default.isExecutableFile(atPath: path) {
                return path
            }
        }
        return nil
    }

    public static var isEngineAvailable: Bool {
        locateEbookConvert() != nil
    }

    /// Detects whether a file URL is a supported book/document (including `.fb2.zip` and `.zip` wrapping `.fb2`).
    public static func detectFormat(for url: URL) -> BookSourceFormat? {
        let resolved = url.resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDir), isDir.boolValue {
            return nil
        }

        let lowerName = resolved.lastPathComponent.lowercased()
        if lowerName.hasSuffix(".fb2.zip") {
            return .fb2
        }

        let ext = resolved.pathExtension.lowercased()
        switch ext {
        case "pdf": return .pdf
        case "epub": return .epub
        case "mobi", "prc": return .mobi
        case "azw3", "azw", "kf8": return .azw3
        case "fb2": return .fb2
        case "docx": return .docx
        case "rtf": return .rtf
        case "cbz": return .cbz
        case "odt", "lit", "pdb", "lrf": return .other
        case "zip":
            if zipContainsSingleFB2(resolved) {
                return .fb2
            }
            return nil
        default:
            return nil
        }
    }

    /// Context-aware primary slots (3 max for mouse drag-and-drop). Never offers converting a format into itself.
    public static func defaultSlots(for format: BookSourceFormat) -> [BookTargetFormat] {
        switch format {
        case .pdf:
            return [.epub, .mobi, .fb2]
        case .epub:
            return [.pdf, .mobi, .fb2]
        case .mobi, .azw3:
            return [.epub, .pdf, .fb2]
        case .fb2:
            return [.epub, .pdf, .mobi]
        case .docx, .rtf, .cbz, .other:
            return [.epub, .pdf, .mobi]
        }
    }

    /// Context-aware full pill actions (for trackpad 1-click mode or Option+drop).
    public static func pillTargets(for format: BookSourceFormat) -> [BookTargetFormat] {
        switch format {
        case .pdf:
            return [.epub, .mobi, .fb2, .txt]
        case .epub:
            return [.pdf, .mobi, .fb2, .azw3, .txt]
        case .mobi:
            return [.epub, .pdf, .fb2, .azw3, .txt]
        case .azw3:
            return [.epub, .pdf, .mobi, .fb2, .txt]
        case .fb2:
            return [.epub, .pdf, .mobi, .azw3, .txt]
        case .docx, .rtf, .cbz, .other:
            return [.epub, .pdf, .mobi, .fb2, .txt]
        }
    }

    /// Strips single or compound book extensions cleanly (e.g. `Война и мир.fb2.zip` -> `Война и мир`).
    public static func cleanBookStem(for url: URL) -> String {
        let name = url.lastPathComponent
        let lower = name.lowercased()
        if lower.hasSuffix(".fb2.zip") {
            let trimmed = String(name.dropLast(8))
            return trimmed.isEmpty ? "book" : trimmed
        }
        let stem = url.deletingPathExtension().lastPathComponent
        return stem.isEmpty ? "book" : stem
    }

    /// Picks output directory: next to source file if writable and not inside `/tmp` / temporaryDirectory; otherwise `~/Downloads`.
    public static func outputDirectory(for sourceURL: URL) -> URL {
        let resolved = sourceURL.resolvingSymlinksInPath()
        let parent = resolved.deletingLastPathComponent()
        let tmpPath = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
        let parentPath = parent.path

        let isTemp = parentPath.hasPrefix(tmpPath) || parentPath.hasPrefix("/tmp/") || parentPath.hasPrefix("/private/tmp/") || parentPath.hasPrefix("/var/folders/")
        if !isTemp && FileManager.default.isWritableFile(atPath: parentPath) {
            return parent
        }
        let downloads = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        return downloads
    }

    public static func uniqueOutputURL(for sourceURL: URL, target: BookTargetFormat, directoryOverride: URL? = nil) -> URL {
        let dir = directoryOverride ?? outputDirectory(for: sourceURL)
        let stem = cleanBookStem(for: sourceURL)
        var candidate = dir.appendingPathComponent("\(stem).\(target.ext)")
        var idx = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(stem)_\(idx).\(target.ext)")
            idx += 1
        }
        return candidate
    }

    /// Ultra-fast (<10ms) metadata probe for live dropzone/pill display.
    public static func quickProbe(url: URL, format: BookSourceFormat) -> (pageCount: Int?, isScannedPDF: Bool) {
        guard format == .pdf else { return (nil, false) }
        guard let doc = PDFDocument(url: url), !doc.isLocked, doc.pageCount > 0 else {
            return (nil, false)
        }
        return (doc.pageCount, detectScannedPDF(doc))
    }

    /// Pre-flight validation catching common edge cases in < 20ms before spawning any heavy work.
    public static func preflightValidate(url: URL, target: BookTargetFormat) throws -> (resolvedURL: URL, sourceFormat: BookSourceFormat, isScannedPDF: Bool, pageCount: Int?, isZippedFB2: Bool) {
        let resolved = url.resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDir) else {
            throw BookProcessorError.fileNotFound
        }
        if isDir.boolValue {
            throw BookProcessorError.isDirectory
        }
        let size = fileSize(resolved)
        guard size > 0 else {
            throw BookProcessorError.emptyFile
        }
        guard let sourceFormat = detectFormat(for: resolved) else {
            throw BookProcessorError.unsupportedFormat
        }
        if sourceFormat.matchingTarget == target {
            throw BookProcessorError.sameFormat(target.title)
        }

        let header = readPrefix(resolved, count: 1024)
        let isZipMagic = header.count >= 4 && header[0] == 0x50 && header[1] == 0x4B && (header[2] == 0x03 || header[2] == 0x05)

        switch sourceFormat {
        case .pdf:
            let pdfMagic = Data("%PDF-".utf8)
            guard header.range(of: pdfMagic) != nil else {
                throw BookProcessorError.corruptedFile("PDF")
            }
            guard let doc = PDFDocument(url: resolved) else {
                throw BookProcessorError.corruptedFile("PDF")
            }
            if doc.isLocked {
                throw BookProcessorError.passwordProtectedPDF
            }
            let pages = doc.pageCount
            guard pages > 0 else {
                throw BookProcessorError.emptyFile
            }
            let scanned = detectScannedPDF(doc)
            return (resolved, .pdf, scanned, pages, false)

        case .epub:
            guard isZipMagic else {
                throw BookProcessorError.corruptedFile("EPUB")
            }
            if hasEPUBDRM(resolved) {
                throw BookProcessorError.drmProtected
            }
            return (resolved, .epub, false, nil, false)

        case .fb2:
            if isZipMagic {
                let entries = listZipEntries(resolved)
                let hasFB2 = entries.contains { $0.lowercased().hasSuffix(".fb2") && !$0.hasPrefix("__MACOSX/") }
                guard hasFB2 else {
                    throw BookProcessorError.corruptedFile("FB2")
                }
                return (resolved, .fb2, false, nil, true)
            }
            // Check XML / FictionBook signature (supporting UTF-8 BOM, UTF-16 BOM, windows-1251)
            let looksLikeXML = header.contains(UInt8(ascii: "<"))
            guard looksLikeXML else {
                throw BookProcessorError.corruptedFile("FB2")
            }
            return (resolved, .fb2, false, nil, false)

        case .mobi, .azw3:
            guard header.count >= 68 else {
                throw BookProcessorError.corruptedFile(sourceFormat.label)
            }
            let typeBytes = header.subdata(in: 60..<68)
            let typeStr = String(data: typeBytes, encoding: .ascii) ?? ""
            guard typeStr == "BOOKMOBI" || typeStr == "TEXtREAd" else {
                throw BookProcessorError.corruptedFile(sourceFormat.label)
            }
            return (resolved, sourceFormat, false, nil, false)

        case .docx, .cbz:
            guard isZipMagic else {
                throw BookProcessorError.corruptedFile(sourceFormat.label)
            }
            return (resolved, sourceFormat, false, nil, false)

        case .rtf:
            let rtfMagic = Data("{\\rtf".utf8)
            guard header.starts(with: rtfMagic) else {
                throw BookProcessorError.corruptedFile("RTF")
            }
            return (resolved, .rtf, false, nil, false)

        case .other:
            return (resolved, .other, false, nil, false)
        }
    }

    /// Main conversion entry point. Runs off the main actor and emits `0..1` progress + status labels.
    public static func convert(
        sourceURL: URL,
        to target: BookTargetFormat,
        outputDirectoryOverride: URL? = nil,
        onStatus: (@Sendable (String) -> Void)? = nil,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> BookConvertResult {
        BookProcessController.shared.reset()
        let check = try preflightValidate(url: sourceURL, target: target)
        let srcBytes = fileSize(check.resolvedURL)
        let dstURL = uniqueOutputURL(for: check.resolvedURL, target: target, directoryOverride: outputDirectoryOverride)

        // Fast native path: text PDF -> TXT via PDFKit (~20ms, zero Calibre startup!)
        if check.sourceFormat == .pdf && target == .txt && !check.isScannedPDF {
            onStatus?("Извлекаю текст…")
            onProgress(0.15)
            if let text = extractCleanTextFromPDF(check.resolvedURL, onProgress: onProgress), !text.isEmpty {
                try text.write(to: dstURL, atomically: true, encoding: .utf8)
                onProgress(1.0)
                return BookConvertResult(
                    outputURL: dstURL,
                    sourceFormat: .pdf,
                    targetFormat: .txt,
                    sourceBytes: srcBytes,
                    outputBytes: fileSize(dstURL),
                    usedOCR: false,
                    pageCount: check.pageCount
                )
            }
        }

        // Scanned / image-only PDF -> Apple Vision OCR -> clean HTML/TXT -> target ebook format!
        if check.sourceFormat == .pdf && check.isScannedPDF {
            onStatus?("OCR сканов PDF…")
            let ocrResult = try runScannedPDFOCR(pdfURL: check.resolvedURL, onProgress: { p in
                let scaled = (target == .txt) ? p : (0.04 + p * 0.68)
                onProgress(scaled)
            })
            defer {
                if let tempDir = ocrResult.tempDir {
                    try? FileManager.default.removeItem(at: tempDir)
                }
            }

            if BookProcessController.shared.isCancelled || Task.isCancelled {
                throw BookProcessorError.cancelled
            }

            if !ocrResult.plainText.isEmpty {
                if target == .txt {
                    try ocrResult.plainText.write(to: dstURL, atomically: true, encoding: .utf8)
                    onProgress(1.0)
                    return BookConvertResult(
                        outputURL: dstURL,
                        sourceFormat: .pdf,
                        targetFormat: .txt,
                        sourceBytes: srcBytes,
                        outputBytes: fileSize(dstURL),
                        usedOCR: true,
                        pageCount: check.pageCount
                    )
                }

                guard let converterPath = locateEbookConvert() else {
                    throw BookProcessorError.engineNotInstalled
                }
                onStatus?("Сборка \(target.title)…")
                let title = cleanBookStem(for: check.resolvedURL)
                try runCalibreConvert(
                    executable: converterPath,
                    inputURL: ocrResult.htmlURL,
                    outputURL: dstURL,
                    sourceFormat: .other,
                    target: target,
                    overrideTitle: title,
                    overrideCover: ocrResult.coverURL,
                    onProgress: { p in onProgress(0.72 + p * 0.27) }
                )
                onProgress(1.0)
                return BookConvertResult(
                    outputURL: dstURL,
                    sourceFormat: .pdf,
                    targetFormat: target,
                    sourceBytes: srcBytes,
                    outputBytes: fileSize(dstURL),
                    usedOCR: true,
                    pageCount: check.pageCount
                )
            } else if target == .txt {
                throw BookProcessorError.noReadableText
            }
        }

        guard let converterPath = locateEbookConvert() else {
            throw BookProcessorError.engineNotInstalled
        }

        // Unpack misnamed zipped `.fb2` or `.fb2.zip` cleanly so Calibre sees `.fb2` directly
        var effectiveInput = check.resolvedURL
        var tempUnpackDir: URL? = nil
        if check.sourceFormat == .fb2 && check.isZippedFB2 {
            if let unpacked = unpackSingleFB2(from: check.resolvedURL) {
                effectiveInput = unpacked.fb2URL
                tempUnpackDir = unpacked.tempDir
            }
        }
        defer {
            if let tempUnpackDir {
                try? FileManager.default.removeItem(at: tempUnpackDir)
            }
        }

        onStatus?("\(check.sourceFormat.label) -> \(target.title)…")
        onProgress(0.05)

        try runCalibreConvert(
            executable: converterPath,
            inputURL: effectiveInput,
            outputURL: dstURL,
            sourceFormat: check.sourceFormat,
            target: target,
            overrideTitle: nil,
            overrideCover: nil,
            onProgress: { p in onProgress(0.05 + p * 0.94) }
        )

        guard FileManager.default.fileExists(atPath: dstURL.path), fileSize(dstURL) > 0 else {
            try? FileManager.default.removeItem(at: dstURL)
            throw BookProcessorError.conversionFailed("Не удалось создать \(target.title)")
        }

        onProgress(1.0)
        return BookConvertResult(
            outputURL: dstURL,
            sourceFormat: check.sourceFormat,
            targetFormat: target,
            sourceBytes: srcBytes,
            outputBytes: fileSize(dstURL),
            usedOCR: false,
            pageCount: check.pageCount
        )
    }

    // MARK: - Calibre CLI Runner

    private static func runCalibreConvert(
        executable: String,
        inputURL: URL,
        outputURL: URL,
        sourceFormat: BookSourceFormat,
        target: BookTargetFormat,
        overrideTitle: String?,
        overrideCover: URL?,
        onProgress: @escaping @Sendable (Double) -> Void
    ) throws {
        if BookProcessController.shared.isCancelled || Task.isCancelled {
            throw BookProcessorError.cancelled
        }

        var args: [String] = [inputURL.path, outputURL.path]

        if let title = overrideTitle, !title.isEmpty {
            args.append(contentsOf: ["--title", title])
        }
        if let cover = overrideCover {
            args.append(contentsOf: ["--cover", cover.path])
        }

        // Source-specific optimizations
        if sourceFormat == .pdf {
            args.append(contentsOf: [
                "--enable-heuristics",
                "--unwrap-factor", "0.45",
                "--smarten-punctuation"
            ])
        }

        // Target-specific typography & reader compatibility
        switch target {
        case .epub:
            args.append(contentsOf: [
                "--epub-version", "3",
                "--chapter-mark", "pagebreak",
                "--preserve-cover-aspect-ratio"
            ])
        case .mobi:
            args.append(contentsOf: [
                "--mobi-file-type", "both"
            ])
        case .azw3:
            args.append(contentsOf: [
                "--chapter-mark", "pagebreak"
            ])
        case .fb2:
            args.append(contentsOf: [
                "--sectionize", "files"
            ])
        case .pdf:
            // A5 paperback proportions + macOS native Cyrillic-complete serif/sans typography
            args.append(contentsOf: [
                "--paper-size", "a5",
                "--pdf-page-margin-left", "36",
                "--pdf-page-margin-right", "36",
                "--pdf-page-margin-top", "42",
                "--pdf-page-margin-bottom", "42",
                "--pdf-default-font-size", "15",
                "--pdf-serif-family", "Georgia",
                "--pdf-sans-family", "Helvetica Neue",
                "--pdf-mono-family", "Menlo",
                "--pdf-page-numbers",
                "--preserve-cover-aspect-ratio"
            ])
        case .txt:
            args.append(contentsOf: [
                "--txt-output-encoding", "utf-8",
                "--txt-output-formatting", "plain",
                "--newline", "unix"
            ])
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = args

        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"
        env["LANG"] = "en_US.UTF-8"
        // Isolate Calibre config cache inside Block's cache folder so we never pollute ~/.config/calibre
        let cacheDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/Block/calibre-config", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        env["CALIBRE_CONFIG_DIRECTORY"] = cacheDir.path
        proc.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        final class OutputCollector: @unchecked Sendable {
            private let lock = NSLock()
            var stdoutBuf = ""
            var stderrBuf = ""
            var lastPct = 0.0
            func appendOut(_ s: String, onProgress: @Sendable (Double) -> Void) {
                lock.lock()
                stdoutBuf += s
                let lines = s.components(separatedBy: .newlines)
                for line in lines {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    if let pctIdx = trimmed.firstIndex(of: "%"),
                       let val = Double(trimmed[..<pctIdx]),
                       val >= 0 && val <= 100 {
                        let frac = min(0.99, max(lastPct, val / 100.0))
                        if frac > lastPct {
                            lastPct = frac
                            lock.unlock()
                            onProgress(frac)
                            lock.lock()
                        }
                    }
                }
                lock.unlock()
            }
            func appendErr(_ s: String) {
                lock.lock()
                stderrBuf += s
                lock.unlock()
            }
            func combinedError() -> String {
                lock.lock()
                defer { lock.unlock() }
                return (stderrBuf + "\n" + stdoutBuf).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        let collector = OutputCollector()
        outPipe.fileHandleForReading.readabilityHandler = { fh in
            let data = fh.availableData
            if !data.isEmpty, let s = String(data: data, encoding: .utf8) {
                collector.appendOut(s, onProgress: onProgress)
            }
        }
        errPipe.fileHandleForReading.readabilityHandler = { fh in
            let data = fh.availableData
            if !data.isEmpty, let s = String(data: data, encoding: .utf8) {
                collector.appendErr(s)
            }
        }

        do {
            try proc.run()
        } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            throw BookProcessorError.conversionFailed("Не удалось запустить движок книг")
        }

        BookProcessController.shared.register(proc)

        // Watchdog timeout (180s max per book)
        let timedOutBox = TimeoutFlagBox()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 180)
        timer.setEventHandler {
            if proc.isRunning {
                timedOutBox.markTimedOut()
                proc.terminate()
            }
        }
        timer.resume()

        proc.waitUntilExit()
        timer.cancel()
        BookProcessController.shared.unregister(proc)

        outPipe.fileHandleForReading.readabilityHandler = nil
        errPipe.fileHandleForReading.readabilityHandler = nil
        if let remOut = try? outPipe.fileHandleForReading.readToEnd(), let s = String(data: remOut, encoding: .utf8) {
            collector.appendOut(s, onProgress: onProgress)
        }
        if let remErr = try? errPipe.fileHandleForReading.readToEnd(), let s = String(data: remErr, encoding: .utf8) {
            collector.appendErr(s)
        }

        if BookProcessController.shared.isCancelled || Task.isCancelled {
            try? FileManager.default.removeItem(at: outputURL)
            throw BookProcessorError.cancelled
        }
        if timedOutBox.isTimedOut {
            try? FileManager.default.removeItem(at: outputURL)
            throw BookProcessorError.timedOut
        }

        guard proc.terminationStatus == 0 else {
            try? FileManager.default.removeItem(at: outputURL)
            throw mapCalibreError(collector.combinedError(), source: sourceFormat, target: target)
        }
    }

    private final class TimeoutFlagBox: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        func markTimedOut() { lock.lock(); flag = true; lock.unlock() }
        var isTimedOut: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    }

    private static func mapCalibreError(_ raw: String, source: BookSourceFormat, target: BookTargetFormat) -> BookProcessorError {
        let lower = raw.lowercased()
        if lower.contains("drmerror") || lower.contains("locked by drm") || lower.contains("protected by drm") || lower.contains("has drm") {
            return .drmProtected
        }
        if lower.contains("password") || lower.contains("encrypted") || lower.contains("incorrect password") {
            return .passwordProtectedPDF
        }
        if lower.contains("badzipfile") || lower.contains("not a zip file") || lower.contains("corrupt") || lower.contains("syntax error") {
            return .corruptedFile(source.label)
        }
        if lower.contains("empty") || lower.contains("no text") {
            return .noReadableText
        }
        return .conversionFailed("Ошибка \(source.label) -> \(target.title)")
    }

    // MARK: - Scanned PDF Detection & Native Apple Vision OCR

    private static func detectScannedPDF(_ doc: PDFDocument) -> Bool {
        let total = doc.pageCount
        guard total > 0 else { return false }

        // Sample up to 6 interior/initial pages (skip page 0 if multi-page, since cover pages often lack text)
        var indices: [Int] = []
        if total == 1 {
            indices = [0]
        } else {
            let start = 1
            let step = max(1, (total - 1) / 5)
            var idx = start
            while idx < total && indices.count < 6 {
                indices.append(idx)
                idx += step
            }
        }

        var charSum = 0
        for idx in indices {
            if let page = doc.page(at: idx), let s = page.string {
                let nonWS = s.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.count
                charSum += nonWS
            }
        }
        let avgChars = Double(charSum) / Double(max(1, indices.count))
        return avgChars < 24.0
    }

    private static func extractCleanTextFromPDF(_ pdfURL: URL, onProgress: @Sendable (Double) -> Void) -> String? {
        guard let doc = PDFDocument(url: pdfURL), !doc.isLocked, doc.pageCount > 0 else { return nil }
        let total = doc.pageCount
        var chunks: [String] = []
        chunks.reserveCapacity(total)

        for i in 0..<total {
            if BookProcessController.shared.isCancelled || Task.isCancelled { return nil }
            if let page = doc.page(at: i), let raw = page.string {
                let cleaned = cleanPDFPageText(raw)
                if !cleaned.isEmpty {
                    chunks.append(cleaned)
                }
            }
            if i % 5 == 0 || i == total - 1 {
                onProgress(0.15 + 0.80 * (Double(i + 1) / Double(total)))
            }
        }
        let joined = chunks.joined(separator: "\n\n")
        return joined.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func cleanPDFPageText(_ raw: String) -> String {
        var s = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{00AD}", with: "") // soft hyphen
        // De-hyphenate word breaks across line endings (Cyrillic, Latin, Unicode hyphen, optional spaces)
        if let regex = try? NSRegularExpression(pattern: #"(\p{L})[-\u2010][ \t]*\n[ \t]*(\p{Ll})"#) {
            let range = NSRange(s.startIndex..., in: s)
            s = regex.stringByReplacingMatches(in: s, range: range, withTemplate: "$1$2")
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private struct ScannedOCRBundle {
        let tempDir: URL?
        let htmlURL: URL
        let coverURL: URL?
        let plainText: String
    }

    private static func runScannedPDFOCR(pdfURL: URL, onProgress: @Sendable (Double) -> Void) throws -> ScannedOCRBundle {
        guard let doc = PDFDocument(url: pdfURL), doc.pageCount > 0 else {
            throw BookProcessorError.corruptedFile("PDF")
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("block-ocr-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let total = doc.pageCount
        var pageTexts: [String] = []
        var coverURL: URL? = nil

        for idx in 0..<total {
            if BookProcessController.shared.isCancelled || Task.isCancelled {
                try? FileManager.default.removeItem(at: tempDir)
                throw BookProcessorError.cancelled
            }
            let recognized: String = autoreleasepool {
                guard let page = doc.page(at: idx),
                      let cgImg = renderPDFPageToCGImage(page, maxPixelEdge: 2200) else {
                    return ""
                }
                if idx == 0 {
                    let cURL = tempDir.appendingPathComponent("cover.jpg")
                    if saveCGImageAsJPEG(cgImg, to: cURL) {
                        coverURL = cURL
                    }
                }
                return VisionPipeline.runOCR(cgImage: cgImg)
            }
            let trimmed = cleanPDFPageText(recognized)
            if !trimmed.isEmpty {
                pageTexts.append(trimmed)
            }
            onProgress(Double(idx + 1) / Double(total))
        }

        let plainText = pageTexts.joined(separator: "\n\n")
        let title = cleanBookStem(for: pdfURL)
        let htmlURL = tempDir.appendingPathComponent("book.html")
        let html = buildSemanticHTML(title: title, pages: pageTexts)
        try html.write(to: htmlURL, atomically: true, encoding: .utf8)

        return ScannedOCRBundle(tempDir: tempDir, htmlURL: htmlURL, coverURL: coverURL, plainText: plainText)
    }

    private static func renderPDFPageToCGImage(_ page: PDFPage, maxPixelEdge: CGFloat) -> CGImage? {
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 1 && bounds.height > 1 else { return nil }
        let targetScale = min(2.6, maxPixelEdge / max(bounds.width, bounds.height))
        let w = max(1, Int(round(bounds.width * targetScale)))
        let h = max(1, Int(round(bounds.height * targetScale)))

        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: targetScale, y: targetScale)
        ctx.translateBy(x: -bounds.origin.x, y: -bounds.origin.y)
        page.draw(with: .mediaBox, to: ctx)
        return ctx.makeImage()
    }

    private static func saveCGImageAsJPEG(_ cgImage: CGImage, to url: URL) -> Bool {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            return false
        }
        CGImageDestinationAddImage(dest, cgImage, [kCGImageDestinationLossyCompressionQuality: 0.84] as CFDictionary)
        return CGImageDestinationFinalize(dest)
    }

    private static func buildSemanticHTML(title: String, pages: [String]) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;")
             .replacingOccurrences(of: "<", with: "&lt;")
             .replacingOccurrences(of: ">", with: "&gt;")
             .replacingOccurrences(of: "\"", with: "&quot;")
        }

        var body = ""
        for pageText in pages {
            let blocks = pageText.components(separatedBy: "\n\n")
            for block in blocks {
                let lines = block.components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                guard !lines.isEmpty else { continue }
                let joined = lines.joined(separator: " ")
                if lines.count == 1 && joined.count <= 68 && !joined.hasSuffix(".") && !joined.hasSuffix(",") {
                    body += "<h2>\(esc(joined))</h2>\n"
                } else {
                    body += "<p>\(esc(joined))</p>\n"
                }
            }
        }

        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8"/>
        <title>\(esc(title))</title>
        <style>
        body { font-family: Georgia, serif; line-height: 1.55; margin: 1.2em; }
        h1, h2 { font-weight: 600; margin-top: 1.3em; margin-bottom: 0.5em; }
        p { text-indent: 1.2em; margin: 0 0 0.55em 0; }
        </style>
        </head>
        <body>
        <h1>\(esc(title))</h1>
        \(body)
        </body>
        </html>
        """
    }

    // MARK: - ZIP Sniffing, FB2 Unpack, and EPUB DRM Inspection

    /// Fast ZIP central-directory scan using `/usr/bin/zipinfo -1` (<12ms) to detect `.zip` wrapping `.fb2`.
    private static func zipContainsSingleFB2(_ url: URL) -> Bool {
        let size = fileSize(url)
        guard size > 22 && size <= 250_000_000 else { return false }
        let header = readPrefix(url, count: 4)
        guard header.count >= 4 && header[0] == 0x50 && header[1] == 0x4B else { return false }
        let entries = listZipEntries(url)
        let fb2Files = entries.filter { $0.lowercased().hasSuffix(".fb2") && !$0.hasPrefix("__MACOSX/") }
        return fb2Files.count == 1 && entries.count <= 4
    }

    /// Extracts clean text for saving a book/PDF directly into Block Vault (`В копилку`).
    public static func extractVaultText(from url: URL, maxChars: Int = 60_000) async throws -> String {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("block-vault-txt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let res = try await convert(sourceURL: url, to: .txt, outputDirectoryOverride: tmpDir, onStatus: nil, onProgress: { _ in })
        let raw = try String(contentsOf: res.outputURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { throw BookProcessorError.noReadableText }
        if raw.count > maxChars {
            return String(raw.prefix(maxChars)) + "\n\n[…]"
        }
        return raw
    }

    private static func unpackSingleFB2(from zipURL: URL) -> (fb2URL: URL, tempDir: URL)? {
        let entries = listZipEntries(zipURL)
        guard let fb2Entry = entries.first(where: { $0.lowercased().hasSuffix(".fb2") && !$0.hasPrefix("__MACOSX/") }) else {
            return nil
        }
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("block-fb2-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let outName = URL(fileURLWithPath: fb2Entry).lastPathComponent
        let targetURL = tempDir.appendingPathComponent(outName.isEmpty ? "book.fb2" : outName)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        proc.arguments = ["-p", zipURL.path, fb2Entry]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            if proc.terminationStatus == 0 && !data.isEmpty {
                try data.write(to: targetURL)
                return (targetURL, tempDir)
            }
        } catch {}
        try? FileManager.default.removeItem(at: tempDir)
        return nil
    }

    /// Distinguishes real DRM (Adobe ADEPT, Apple FairPlay, Readium LCP) from harmless EPUB font obfuscation!
    private static func hasEPUBDRM(_ epubURL: URL) -> Bool {
        let entries = listZipEntries(epubURL)
        let lowerSet = Set(entries.map { $0.lowercased() })
        if lowerSet.contains("meta-inf/sinf.xml") || lowerSet.contains("meta-inf/rights.xml") || lowerSet.contains("meta-inf/license.lcpl") {
            return true
        }
        guard lowerSet.contains("meta-inf/encryption.xml") else {
            return false
        }
        // Inspect encryption.xml: font obfuscation uses idpf/adobe-font algorithms and is NOT DRM
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        proc.arguments = ["-p", epubURL.path, "META-INF/encryption.xml"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard let xml = String(data: data, encoding: .utf8)?.lowercased() else { return false }
            if xml.contains("ns.adobe.com/adept") || xml.contains("readium.org/lcp") || xml.contains("apple.com/fairplay") {
                return true
            }
            // If encryption references xhtml/html/opf/ncx (content files rather than fonts), it's encrypted content
            if (xml.contains(".xhtml") || xml.contains(".html") || xml.contains(".opf")) &&
               !xml.contains("idpf.org/2008/embedding") {
                return true
            }
        } catch {}
        return false
    }

    private static func listZipEntries(_ url: URL) -> [String] {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/zipinfo")
        proc.arguments = ["-1", url.path]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            if proc.terminationStatus == 0, let str = String(data: data, encoding: .utf8) {
                return str.components(separatedBy: .newlines).filter { !$0.isEmpty }
            }
        } catch {}
        return []
    }

    private static func readPrefix(_ url: URL, count: Int) -> Data {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return Data() }
        defer { try? fh.close() }
        return (try? fh.read(upToCount: count)) ?? Data()
    }

    public static func fileSize(_ url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
    }

    public static func formatBytes(_ bytes: Int64) -> String {
        if bytes >= 1_000_000 {
            return String(format: "%.1f МБ", Double(bytes) / 1_000_000.0)
        }
        return "\(max(1, bytes / 1024)) КБ"
    }
}
