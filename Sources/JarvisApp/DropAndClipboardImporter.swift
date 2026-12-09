import AppKit
import Foundation
import UniformTypeIdentifiers

public enum DropMediaKind: Equatable, Sendable {
    case image
    case video
    case audio
    case book(BookSourceFormat)
    case other
}

public enum DropPayload: Sendable {
    case fileURLs([URL], deleteAfterImport: Bool = false)
    case imageData(Data, sourceHint: String)
    case remoteImageURL(URL)
    case plainText(String)

    public var primaryMediaKind: DropMediaKind {
        switch self {
        case .fileURLs(let urls, _):
            for url in urls {
                let ext = url.pathExtension.lowercased()
                if MediaProcessor.videoExtensions.contains(ext) { return .video }
                if MediaProcessor.audioExtensions.contains(ext) { return .audio }
                if let bookFmt = BookProcessor.detectFormat(for: url) { return .book(bookFmt) }
                if MediaProcessor.imageExtensions.contains(ext) { return .image }
            }
            return .other
        case .imageData, .remoteImageURL:
            return .image
        case .plainText:
            return .other
        }
    }
}

/// Extracts images/files/URLs from BOTH `NSDraggingInfo.draggingPasteboard` (Chrome, Safari, Aside, Arc,
/// Finder, Telegram, Figma, Photos) and `NSPasteboard.general` (`⌘C` / `⌥I` / `⌘V`).
public enum PasteboardPayloadExtractor {
    private static let pngType = NSPasteboard.PasteboardType.png
    private static let tiffType = NSPasteboard.PasteboardType.tiff
    private static let jpegType = NSPasteboard.PasteboardType("public.jpeg")
    private static let webpType = NSPasteboard.PasteboardType("org.webmproject.webp")
    private static let heicType = NSPasteboard.PasteboardType("public.heic")
    private static let imageType = NSPasteboard.PasteboardType("public.image")
    private static let promisedContentType = NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-content-type")
    private static let promisedURLType = NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-url")

    public static var registeredDragTypes: [NSPasteboard.PasteboardType] {
        var types: [NSPasteboard.PasteboardType] = [
            .fileURL,
            pngType,
            tiffType,
            jpegType,
            webpType,
            heicType,
            imageType,
            .URL,
            .html,
            promisedContentType,
            promisedURLType
        ]
        for promised in NSFilePromiseReceiver.readableDraggedTypes {
            let pt = NSPasteboard.PasteboardType(promised)
            if !types.contains(pt) { types.append(pt) }
        }
        return types
    }

    /// Fast heuristic used during global `.leftMouseDragged` to decide whether to auto-wake the Dropzone.
    /// Deliberately ignores plain text selection and window drags so there are ZERO false wakes!
    public static func isDroppableMediaDrag(_ pb: NSPasteboard) -> Bool {
        guard let types = pb.types, !types.isEmpty else { return false }
        let typeSet = Set(types)

        if typeSet.contains(pngType) ||
           typeSet.contains(tiffType) ||
           typeSet.contains(jpegType) ||
           typeSet.contains(webpType) ||
           typeSet.contains(heicType) ||
           typeSet.contains(imageType) ||
           typeSet.contains(promisedContentType) ||
           typeSet.contains(promisedURLType) {
            return true
        }

        if typeSet.contains(.fileURL) {
            return true
        }

        // Browsers (Chrome/Safari/Aside) often drag images with `public.html` containing `<img ...>`
        if typeSet.contains(.html), let html = pb.string(forType: .html), html.localizedCaseInsensitiveContains("<img") {
            return true
        }

        if typeSet.contains(.URL), let urlStr = pb.string(forType: .URL)?.lowercased() {
            let imageExts = [".png", ".jpg", ".jpeg", ".webp", ".heic", ".gif", ".avif"]
            if imageExts.contains(where: { urlStr.contains($0) }) {
                return true
            }
        }

        return false
    }

    public static func extractDraggedFileURLs(_ pb: NSPasteboard) -> [URL] {
        guard let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] else {
            return []
        }
        return urls.filter { $0.isFileURL }
    }

    public static func detectMediaKind(_ pb: NSPasteboard) -> DropMediaKind {
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            for url in urls {
                let ext = url.pathExtension.lowercased()
                if MediaProcessor.videoExtensions.contains(ext) { return .video }
                if MediaProcessor.audioExtensions.contains(ext) { return .audio }
                if let bookFmt = BookProcessor.detectFormat(for: url) { return .book(bookFmt) }
                if MediaProcessor.imageExtensions.contains(ext) { return .image }
            }
            if !urls.isEmpty { return .other }
        }
        if isDroppableMediaDrag(pb) { return .image }
        return .other
    }

    public static func extract(from pb: NSPasteboard, allowPlainText: Bool = false) -> DropPayload? {
        // 1) Local file URLs (Finder, Desktop, macOS Screenshot thumbnail, Telegram — supports multi-file drop!)
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            let valid = urls.filter { $0.isFileURL && FileManager.default.fileExists(atPath: $0.path) }
            if !valid.isEmpty {
                return .fileURLs(valid, deleteAfterImport: false)
            }
        }

        // 2) Raw image bytes (Chrome/Safari/Aside/Figma/Screenshots)
        let imageTypes: [(NSPasteboard.PasteboardType, String)] = [
            (pngType, "Скриншот"),
            (jpegType, "Изображение"),
            (webpType, "Изображение"),
            (heicType, "Изображение"),
            (imageType, "Изображение"),
            (tiffType, "Изображение")
        ]
        for (pType, hint) in imageTypes {
            if let data = pb.data(forType: pType), !data.isEmpty {
                return .imageData(data, sourceHint: hint)
            }
        }

        // 3) NSImage pasteboard fallback
        if let img = NSImage(pasteboard: pb), let tiff = img.tiffRepresentation, !tiff.isEmpty {
            return .imageData(tiff, sourceHint: "Изображение")
        }

        // 4) Browser HTML `<img src="...">` (handles both `data:image/...;base64,...` and `https://...`)
        if let html = pb.string(forType: .html), let src = extractImgSrc(from: html) {
            if src.hasPrefix("data:image/"), let comma = src.firstIndex(of: ",") {
                let b64 = String(src[src.index(after: comma)...])
                if let decoded = Data(base64Encoded: b64, options: .ignoreUnknownCharacters), !decoded.isEmpty {
                    return .imageData(decoded, sourceHint: "Из браузера")
                }
            } else if let url = URL(string: src), let scheme = url.scheme?.lowercased(), (scheme == "https" || scheme == "http") {
                return .remoteImageURL(url)
            }
        }

        // 5) Remote URL from browser drag or clipboard
        if let urlStr = pb.string(forType: .URL)?.trimmingCharacters(in: .whitespacesAndNewlines),
           let url = URL(string: urlStr),
           let scheme = url.scheme?.lowercased(),
           (scheme == "https" || scheme == "http") {
            return .remoteImageURL(url)
        }

        // 6) Plain text (only for explicit clipboard capture ⌥I)
        if allowPlainText, let text = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            return .plainText(text)
        }

        return nil
    }

    private static func extractImgSrc(from html: String) -> String? {
        let pattern = #"<img[^>]+src\s*=\s*["']([^"']+)["']"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = html as NSString
        guard let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > 1 else { return nil }
        let raw = ns.substring(with: match.range(at: 1))
        return raw.replacingOccurrences(of: "&amp;", with: "&")
    }
}

/// Passive global drag monitor (ZERO Accessibility required, 0.0% idle CPU):
/// Watches `NSPasteboard(name: .drag).changeCount` during `.leftMouseDragged` and auto-wakes
/// the Jarvis dropzone ONLY when dragging a real file or browser image.
@MainActor
public final class DragWakeMonitor {
    private let onWakeDropzone: (DropMediaKind, [URL]) -> Void
    private let onEndDropzone: () -> Void

    nonisolated(unsafe) private var globalMonitor: Any?
    nonisolated(unsafe) private var localMonitor: Any?
    private var releaseWatchdog: Timer?
    private var lastCheckedChangeCount: Int
    private var dragOriginPoint: NSPoint?
    private var currentDragEligible = false
    private var currentDragKind: DropMediaKind = .image
    private var currentDragURLs: [URL] = []
    private var isWoken = false

    public init(onWakeDropzone: @escaping (DropMediaKind, [URL]) -> Void, onEndDropzone: @escaping () -> Void) {
        self.onWakeDropzone = onWakeDropzone
        self.onEndDropzone = onEndDropzone
        self.lastCheckedChangeCount = NSPasteboard(name: .drag).changeCount
        startMonitoring()
    }

    deinit {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
    }

    private func startMonitoring() {
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] event in
            let type = event.type
            Task { @MainActor [weak self] in
                self?.handleMouseEvent(type)
            }
        }

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] event in
            let type = event.type
            Task { @MainActor [weak self] in
                self?.handleMouseEvent(type)
            }
            return event
        }
    }

    private func handleMouseEvent(_ type: NSEvent.EventType) {
        if type == .leftMouseUp {
            dragOriginPoint = nil
            currentDragEligible = false
            scheduleDismissIfWoken()
            return
        }

        // .leftMouseDragged
        let pb = NSPasteboard(name: .drag)
        let count = pb.changeCount
        if count != lastCheckedChangeCount {
            lastCheckedChangeCount = count
            dragOriginPoint = NSEvent.mouseLocation
            // Do not auto-wake dropzone when user drags inside Block's own window
            let eligible = !NSApp.isActive && PasteboardPayloadExtractor.isDroppableMediaDrag(pb)
            currentDragEligible = eligible
            if eligible {
                currentDragKind = PasteboardPayloadExtractor.detectMediaKind(pb)
                currentDragURLs = PasteboardPayloadExtractor.extractDraggedFileURLs(pb)
            } else {
                currentDragURLs = []
            }
        }

        guard currentDragEligible, !isWoken else { return }

        // Require at least 14px drag travel so accidental micro-clicks never flicker the dropzone
        if let origin = dragOriginPoint {
            let cur = NSEvent.mouseLocation
            let dist = hypot(cur.x - origin.x, cur.y - origin.y)
            guard dist >= 14 else { return }
        }

        isWoken = true
        onWakeDropzone(currentDragKind, currentDragURLs)
        startReleaseWatchdog()
    }

    /// Cocoa Drag Manager can consume `.leftMouseUp` when dropping onto another app;
    /// this tiny watchdog runs ONLY while the dropzone is awake and checks `pressedMouseButtons`.
    private func startReleaseWatchdog() {
        releaseWatchdog?.invalidate()
        releaseWatchdog = Timer.scheduledTimer(withTimeInterval: 0.22, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isWoken else { return }
                if (NSEvent.pressedMouseButtons & 1) == 0 {
                    self.scheduleDismissIfWoken()
                }
            }
        }
    }

    private func scheduleDismissIfWoken() {
        guard isWoken else { return }
        isWoken = false
        releaseWatchdog?.invalidate()
        releaseWatchdog = nil
        // Short 180ms grace window so NSDraggingDestination.performDragOperation finishes first on real drops
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            self?.onEndDropzone()
        }
    }
}

/// Native AppKit `NSDraggingDestination` wrapper so drops from Chrome, Safari, Aside Browser,
/// Photos (file promises), Telegram, Figma, and Finder ALWAYS work reliably.
@MainActor
final class JarvisDropContainerView: NSView {
    private let onHoverChanged: (Bool, CGFloat?, DropMediaKind?, [URL]?) -> Void
    private let onPayloadDropped: (DropPayload, CGFloat, Bool) -> Void
    private let isDropActive: () -> Bool
    private let promiseQueue: OperationQueue = {
        let q = OperationQueue()
        q.qualityOfService = .userInitiated
        return q
    }()

    init(
        contentView: NSView,
        isDropActive: @escaping () -> Bool = { true },
        onHoverChanged: @escaping (Bool, CGFloat?, DropMediaKind?, [URL]?) -> Void,
        onPayloadDropped: @escaping (DropPayload, CGFloat, Bool) -> Void
    ) {
        self.isDropActive = isDropActive
        self.onHoverChanged = onHoverChanged
        self.onPayloadDropped = onPayloadDropped
        super.init(frame: contentView.bounds)

        contentView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentView)
        NSLayoutConstraint.activate([
            contentView.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentView.topAnchor.constraint(equalTo: topAnchor),
            contentView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        registerForDraggedTypes(PasteboardPayloadExtractor.registeredDragTypes)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if isDropActive() {
            return super.hitTest(point)
        }
        return subviews.first?.hitTest(point)
    }

    private func normalizedX(for sender: NSDraggingInfo) -> CGFloat {
        let localPt = convert(sender.draggingLocation, from: nil)
        // Map across the centered 468pt drop pad inside the 640pt canvas cleanly
        let padW = min(bounds.width, 468)
        let padMinX = (bounds.width - padW) / 2.0
        guard padW > 1 else { return 0.5 }
        return min(1.0, max(0.0, (localPt.x - padMinX) / padW))
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let pb = sender.draggingPasteboard
        guard PasteboardPayloadExtractor.isDroppableMediaDrag(pb) || PasteboardPayloadExtractor.extract(from: pb) != nil else {
            return []
        }
        let kind = PasteboardPayloadExtractor.detectMediaKind(pb)
        let urls = PasteboardPayloadExtractor.extractDraggedFileURLs(pb)
        onHoverChanged(true, normalizedX(for: sender), kind, urls)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        onHoverChanged(true, normalizedX(for: sender), nil, nil)
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onHoverChanged(false, nil, nil, nil)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        onHoverChanged(false, nil, nil, nil)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let normX = normalizedX(for: sender)
        let optionHeld = NSEvent.modifierFlags.contains(.option)
        onHoverChanged(false, nil, nil, nil)
        let pb = sender.draggingPasteboard

        if let promises = pb.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver],
           let firstPromise = promises.first,
           PasteboardPayloadExtractor.extract(from: pb) == nil {
            let destDir = FileManager.default.temporaryDirectory.appendingPathComponent("block-drops-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
            firstPromise.receivePromisedFiles(atDestination: destDir, options: [:], operationQueue: promiseQueue) { [weak self] url, error in
                guard error == nil else {
                    try? FileManager.default.removeItem(at: destDir)
                    return
                }
                Task { @MainActor [weak self] in
                    self?.onPayloadDropped(.fileURLs([url], deleteAfterImport: true), normX, optionHeld)
                }
            }
            return true
        }

        if let payload = PasteboardPayloadExtractor.extract(from: pb) {
            onPayloadDropped(payload, normX, optionHeld)
            return true
        }

        if let promises = pb.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver],
           let firstPromise = promises.first {
            let destDir = FileManager.default.temporaryDirectory.appendingPathComponent("block-drops-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
            firstPromise.receivePromisedFiles(atDestination: destDir, options: [:], operationQueue: promiseQueue) { [weak self] url, error in
                guard error == nil else {
                    try? FileManager.default.removeItem(at: destDir)
                    return
                }
                Task { @MainActor [weak self] in
                    self?.onPayloadDropped(.fileURLs([url], deleteAfterImport: true), normX, optionHeld)
                }
            }
            return true
        }

        return false
    }
}
