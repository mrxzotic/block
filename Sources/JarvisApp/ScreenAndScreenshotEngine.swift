import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import JarvisCore
@preconcurrency import ScreenCaptureKit

public enum ScreenshotQuickAction: String, CaseIterable, Identifiable, Sendable {
    case tableTSV
    case redactPII
    case removeBackground
    case copyOCRText

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .tableTSV: return "Таблицей"
        case .redactPII: return "Замазать личное"
        case .removeBackground: return "Без фона"
        case .copyOCRText: return "Текст"
        }
    }

    public var icon: String {
        switch self {
        case .tableTSV: return "tablecells"
        case .redactPII: return "eye.slash"
        case .removeBackground: return "person.crop.rectangle.stack"
        case .copyOCRText: return "doc.text.viewfinder"
        }
    }
}

public enum CapturedScreenshotSource: Sendable {
    case file(URL)
    case imageData(Data)
}

/// Tracks Block's own writes to `NSPasteboard.general` so clipboard screenshot detection NEVER self-triggers.
@MainActor
public enum PasteboardWriteTracker {
    public private(set) static var lastSelfChangeCount: Int = -999

    public static func writeString(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        lastSelfChangeCount = pb.changeCount
    }

    public static func writePNGData(_ pngData: Data) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(pngData, forType: .png)
        lastSelfChangeCount = pb.changeCount
    }
}

/// Watches macOS screencapture directory (`com.apple.screencapture` location or `~/Desktop`) + `⌃⌘⇧4` clipboard screenshots.
/// Catches hidden `.Screenshot ... .png` / `.Снимок экрана ... .png` files created immediately during macOS Floating Thumbnail
/// preview (~60ms after mouse release) AND deduplicates the 5-second-later rename to `Screenshot ... .png` via visual hash.
@MainActor
public final class ScreenshotReflexMonitor {
    private let onScreenshotDetected: (CapturedScreenshotSource) -> Void
    private var dirFD: Int32 = -1
    nonisolated(unsafe) private var dirSource: DispatchSourceFileSystemObject?
    nonisolated(unsafe) private var clipboardTimer: Timer?
    private var lastClipboardChangeCount: Int
    private var seenPaths = Set<String>()
    private var recentVisualHashes: [(hash: String, at: Date)] = []
    private let watchedDirectory: URL

    public init(onScreenshotDetected: @escaping (CapturedScreenshotSource) -> Void) {
        self.onScreenshotDetected = onScreenshotDetected
        self.watchedDirectory = Self.resolveScreencaptureDirectory()
        self.lastClipboardChangeCount = NSPasteboard.general.changeCount
        seedExistingFiles()
        startDirectoryWatcher()
        startClipboardScreenshotWatcher()
    }

    deinit {
        dirSource?.cancel()
        clipboardTimer?.invalidate()
    }

    public static func resolveScreencaptureDirectory() -> URL {
        if let suite = UserDefaults(suiteName: "com.apple.screencapture"),
           let custom = suite.string(forKey: "location")?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            let expanded = (custom as NSString).expandingTildeInPath
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue {
                return URL(fileURLWithPath: expanded, isDirectory: true)
            }
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
    }

    public static func isSystemScreenshotFilename(_ fileName: String) -> Bool {
        let clean = fileName.hasPrefix(".") ? String(fileName.dropFirst()) : fileName
        // Fold NFD/diacritics (`é`, `й`) while preserving Cyrillic `й`? Note: `.diacriticInsensitive` folds `й`->`и`,
        // so precompose to NFC first, lowercase, fold Latin diacritics, and normalize all Unicode spaces (`\u{00A0}`, `\u{202F}`) to `" "`!
        let nfcLower = clean.precomposedStringWithCanonicalMapping.lowercased()
            .replacingOccurrences(of: "é", with: "e")
            .replacingOccurrences(of: "e\u{0301}", with: "e")
        let lower = nfcLower.unicodeScalars
            .map { CharacterSet.whitespaces.contains($0) ? " " : String($0) }
            .joined()

        let validExts = [".png", ".jpg", ".jpeg", ".heic", ".tiff"]
        guard validExts.contains(where: { lower.hasSuffix($0) }) else { return false }

        let prefixes = [
            "screenshot ",
            "screen shot ",
            "снимок экрана ",
            "bildschirmfoto ",
            "capture d’ecran ",
            "capture d'ecran ",
            "captura de pantalla "
        ]
        if prefixes.contains(where: { lower.hasPrefix($0) }) {
            return true
        }
        // Custom screencapture prefix + timestamp pattern YYYY-MM-DD
        if lower.range(of: #"\d{4}-\d{2}-\d{2}"#, options: .regularExpression) != nil &&
           (lower.contains("screen") || lower.contains("снимок")) {
            return true
        }
        return false
    }

    public func registerKnownVisualHash(_ hash: String) {
        recordRecentHash(hash, now: Date())
    }

    private func seedExistingFiles() {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: watchedDirectory.path) else { return }
        for name in names where Self.isSystemScreenshotFilename(name) {
            seenPaths.insert(watchedDirectory.appendingPathComponent(name).path)
        }
    }

    private func startDirectoryWatcher() {
        let fd = Darwin.open(watchedDirectory.path, O_EVTONLY)
        guard fd >= 0 else { return }
        self.dirFD = fd

        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .extend],
            queue: .main
        )
        src.setEventHandler { [weak self] in
            // Slight 65ms settle delay so macOS finishes flushing the PNG bytes before we read it
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.065) { [weak self] in
                self?.scanForFreshScreenshotFiles()
            }
        }
        src.setCancelHandler {
            Darwin.close(fd)
        }
        src.resume()
        self.dirSource = src
    }

    private func scanForFreshScreenshotFiles(retryDepth: Int = 0) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: watchedDirectory.path) else { return }
        let now = Date()
        var needsFlushRetry = false

        for name in names where Self.isSystemScreenshotFilename(name) {
            let fullURL = watchedDirectory.appendingPathComponent(name)
            let path = fullURL.path
            guard !seenPaths.contains(path) else { continue }

            guard let attrs = try? fm.attributesOfItem(atPath: path) else { continue }
            let created = (attrs[.creationDate] as? Date) ?? (attrs[.modificationDate] as? Date) ?? .distantPast
            if now.timeIntervalSince(created) > 5.5 {
                seenPaths.insert(path)
                continue
            }

            let size = (attrs[.size] as? Int) ?? 0
            guard size >= 512, let vHash = VisionPipeline.computeVisualHash(from: fullURL) else {
                // File is still being flushed by screencapture -> do NOT mark seen yet; retry shortly!
                needsFlushRetry = true
                continue
            }

            seenPaths.insert(path)

            // Deduplicate `.Screenshot ... .png` -> `Screenshot ... .png` rename via visual hash
            if isDuplicateRecentHash(vHash, now: now) {
                continue
            }
            recordRecentHash(vHash, now: now)

            onScreenshotDetected(.file(fullURL))
            return
        }

        if needsFlushRetry && retryDepth < 4 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                self?.scanForFreshScreenshotFiles(retryDepth: retryDepth + 1)
            }
        }
    }

    private func startClipboardScreenshotWatcher() {
        clipboardTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollClipboardForDirectScreenshot()
            }
        }
        clipboardTimer?.tolerance = 0.15
    }

    private func pollClipboardForDirectScreenshot() {
        let pb = NSPasteboard.general
        let cc = pb.changeCount
        guard cc != lastClipboardChangeCount else { return }
        lastClipboardChangeCount = cc

        // Ignore Block's own clipboard writes
        guard cc != PasteboardWriteTracker.lastSelfChangeCount else { return }

        let types = Set(pb.types ?? [])
        // `⌃⌘⇧4` writes pure PNG/TIFF image data to NSPasteboard WITHOUT `.string` or `.fileURL` or `.html`!
        let hasTextOrFile = types.contains(.string) || types.contains(.fileURL) || types.contains(.html) || types.contains(.URL)
        guard !hasTextOrFile else { return }

        let rawData = pb.data(forType: .png) ?? pb.data(forType: .tiff)
        guard let data = rawData, data.count >= 512,
              let cg = VisionScreenshotTools.loadCGImage(data: data),
              cg.width >= 120, cg.height >= 80 else { return }

        let now = Date()
        let vHash = VisionPipeline.computeVisualHash(cgImage: cg)
        if isDuplicateRecentHash(vHash, now: now) { return }
        recordRecentHash(vHash, now: now)
        onScreenshotDetected(.imageData(data))
    }

    private func isDuplicateRecentHash(_ hash: String, now: Date) -> Bool {
        recentVisualHashes.removeAll { now.timeIntervalSince($0.at) > 14.0 }
        return recentVisualHashes.contains { $0.hash == hash }
    }

    private func recordRecentHash(_ hash: String, now: Date) {
        recentVisualHashes.append((hash, now))
        if recentVisualHashes.count > 20 {
            recentVisualHashes.removeFirst(recentVisualHashes.count - 20)
        }
    }
}

// MARK: - Window Under Cursor & Active Window Inspector (Feature 3 Bug Packets + Feature 4 "Зрение + Речь")

public struct TargetWindowSnapshot: Sendable {
    public let windowID: CGWindowID
    public let ownerPID: pid_t
    public let appName: String
    public let bundleID: String
    public let windowTitle: String
    public let activeURL: String?
    public let domain: String
    public let quartzBounds: CGRect
}

public enum WindowCaptureService {
    private static let browserBundleFragments = [
        "aside", "safari", "chrome", "chromium", "firefox", "yandex", "brave", "arc", "opera", "vivaldi", "zen"
    ]

    private static let sensitiveQueryKeys: Set<String> = [
        "token", "access_token", "refresh_token", "id_token", "api_key", "apikey", "key",
        "secret", "password", "passwd", "pwd", "jwt", "auth", "code", "session", "sig", "signature"
    ]

    /// Resolves the topmost normal application window underneath `cocoaScreenPoint` (`NSEvent.mouseLocation`),
    /// strictly skipping Block's own process windows and floating system HUDs.
    /// When `allowFrontmostFallback` is `false` (default), hovering over empty Desktop returns `nil`
    /// rather than unexpectedly capturing an unrelated window on another part of the screen.
    @MainActor
    public static func resolveWindowUnderCursor(
        at cocoaScreenPoint: NSPoint? = nil,
        allowFrontmostFallback: Bool = false
    ) -> TargetWindowSnapshot? {
        let pt = cocoaScreenPoint ?? NSEvent.mouseLocation
        let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 1080
        let quartzPoint = CGPoint(x: pt.x, y: primaryHeight - pt.y)
        let ownPID = getpid()

        guard let infoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return allowFrontmostFallback ? resolveFrontmostExternalWindow() : nil
        }

        for entry in infoList {
            guard let pidNum = entry[kCGWindowOwnerPID as String] as? Int32, pidNum != ownPID,
                  let layer = entry[kCGWindowLayer as String] as? Int, layer == 0,
                  let widNum = entry[kCGWindowNumber as String] as? UInt32, widNum != 0,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary else {
                continue
            }
            let alpha = (entry[kCGWindowAlpha as String] as? Double) ?? 1.0
            guard alpha > 0.05 else { continue }

            var rect = CGRect.zero
            guard CGRectMakeWithDictionaryRepresentation(boundsDict, &rect),
                  rect.width >= 90, rect.height >= 70 else {
                continue
            }

            if rect.contains(quartzPoint) {
                return buildSnapshot(
                    windowID: CGWindowID(widNum),
                    pid: pidNum,
                    cgTitle: (entry[kCGWindowName as String] as? String) ?? "",
                    ownerNameFallback: (entry[kCGWindowOwnerName as String] as? String) ?? "App",
                    quartzBounds: rect
                )
            }
        }

        return allowFrontmostFallback ? resolveFrontmostExternalWindow() : nil
    }

    @MainActor
    public static func resolveFrontmostExternalWindow(preferredApp: NSRunningApplication? = nil) -> TargetWindowSnapshot? {
        let ownPID = getpid()
        let candidateApp: NSRunningApplication? = {
            if let preferredApp, preferredApp.processIdentifier != ownPID, !preferredApp.isTerminated {
                return preferredApp
            }
            if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != ownPID {
                return front
            }
            return nil
        }()

        guard let infoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }

        for entry in infoList {
            guard let pidNum = entry[kCGWindowOwnerPID as String] as? Int32, pidNum != ownPID,
                  let layer = entry[kCGWindowLayer as String] as? Int, layer == 0,
                  let widNum = entry[kCGWindowNumber as String] as? UInt32, widNum != 0,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary else {
                continue
            }
            if let targetPID = candidateApp?.processIdentifier, pidNum != targetPID {
                continue
            }
            var rect = CGRect.zero
            guard CGRectMakeWithDictionaryRepresentation(boundsDict, &rect),
                  rect.width >= 90, rect.height >= 70 else {
                continue
            }
            return buildSnapshot(
                windowID: CGWindowID(widNum),
                pid: pidNum,
                cgTitle: (entry[kCGWindowName as String] as? String) ?? "",
                ownerNameFallback: (entry[kCGWindowOwnerName as String] as? String) ?? "App",
                quartzBounds: rect
            )
        }
        return nil
    }

    @MainActor
    private static func buildSnapshot(
        windowID: CGWindowID,
        pid: pid_t,
        cgTitle: String,
        ownerNameFallback: String,
        quartzBounds: CGRect
    ) -> TargetWindowSnapshot {
        let running = NSRunningApplication(processIdentifier: pid)
        let appName = running?.localizedName ?? ownerNameFallback
        let bundleID = running?.bundleIdentifier ?? ""
        let axInfo = inspectAXWindow(pid: pid, bundleID: bundleID, appName: appName, targetQuartzBounds: quartzBounds, fallbackTitle: cgTitle)

        return TargetWindowSnapshot(
            windowID: windowID,
            ownerPID: pid,
            appName: appName,
            bundleID: bundleID,
            windowTitle: axInfo.title,
            activeURL: axInfo.url,
            domain: axInfo.domain,
            quartzBounds: quartzBounds
        )
    }

    private static func inspectAXWindow(
        pid: pid_t,
        bundleID: String,
        appName: String,
        targetQuartzBounds: CGRect,
        fallbackTitle: String
    ) -> (title: String, url: String?, domain: String) {
        guard AXIsProcessTrusted() else {
            return (fallbackTitle.isEmpty ? appName : fallbackTitle, nil, "")
        }

        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.35)
        var targetWin: AXUIElement? = nil

        // Match the specific AXWindow whose bounds match `targetQuartzBounds` (critical when cursor hovers a non-focused window!)
        var winsRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &winsRef) == .success,
           let wins = winsRef as? [AXUIElement] {
            var bestDist = CGFloat.greatestFiniteMagnitude
            for w in wins {
                if let frame = readAXQuartzFrame(w) {
                    let dist = hypot(frame.minX - targetQuartzBounds.minX, frame.minY - targetQuartzBounds.minY)
                        + abs(frame.width - targetQuartzBounds.width) * 0.5
                    if dist < bestDist {
                        bestDist = dist
                        targetWin = w
                    }
                }
            }
        }

        if targetWin == nil {
            var focusedRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &focusedRef) == .success,
               let focusedRef {
                targetWin = (focusedRef as! AXUIElement)
            }
        }

        guard let win = targetWin else {
            return (fallbackTitle.isEmpty ? appName : fallbackTitle, nil, "")
        }

        var title = fallbackTitle
        var titleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &titleRef) == .success,
           let t = titleRef as? String, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            title = t.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var rawURL: String? = nil
        var docRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(win, kAXDocumentAttribute as CFString, &docRef) == .success {
            if let s = docRef as? String, !s.isEmpty { rawURL = s }
            else if let u = docRef as? URL { rawURL = u.absoluteString }
        }

        let lowerBundle = bundleID.lowercased()
        let isBrowser = browserBundleFragments.contains { lowerBundle.contains($0) || appName.lowercased().contains($0) }
        if rawURL == nil && isBrowser {
            rawURL = findBrowserURLBounded(root: win, maxNodes: 48, maxDepth: 5)
        }

        let (cleanURL, domain) = sanitizeContextURL(rawURL)
        return (title.isEmpty ? appName : title, cleanURL, domain)
    }

    private static func readAXQuartzFrame(_ win: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(win, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(win, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posRef, let sizeRef else { return nil }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        AXValueGetValue(posRef as! AXValue, .cgPoint, &pt)
        AXValueGetValue(sizeRef as! AXValue, .cgSize, &sz)
        return CGRect(origin: pt, size: sz)
    }

    private static func findBrowserURLBounded(root: AXUIElement, maxNodes: Int, maxDepth: Int) -> String? {
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var visited = 0
        var candidate: String? = nil

        while !queue.isEmpty && visited < maxNodes {
            let (elem, depth) = queue.removeFirst()
            visited += 1

            var roleRef: CFTypeRef?
            let role = (AXUIElementCopyAttributeValue(elem, kAXRoleAttribute as CFString, &roleRef) == .success)
                ? (roleRef as? String ?? "")
                : ""

            if role == "AXWebArea" {
                var urlRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(elem, "AXURL" as CFString, &urlRef) == .success {
                    if let u = urlRef as? URL { return u.absoluteString }
                    if let s = urlRef as? String, !s.isEmpty { return s }
                }
            }

            if (role == "AXTextField" || role == "AXComboBox" || role == "AXStaticText"), candidate == nil {
                var valRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(elem, kAXValueAttribute as CFString, &valRef) == .success,
                   let val = valRef as? String {
                    let v = val.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !v.isEmpty && !v.contains(" ") && v.count <= 600 {
                        if v.hasPrefix("http://") || v.hasPrefix("https://") {
                            candidate = v
                        } else if v.hasPrefix("localhost:") {
                            candidate = "http://\(v)"
                        } else if v.range(of: #"^[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}(/.*)?$"#, options: .regularExpression) != nil {
                            candidate = "https://\(v)"
                        }
                    }
                }
            }

            guard depth < maxDepth else { continue }
            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(elem, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement] {
                for ch in children.prefix(10) {
                    queue.append((ch, depth + 1))
                }
            }
        }
        return candidate
    }

    /// Preserves URL path and safe debugging query parameters (e.g. `?tab=finance&deal=42`) while redacting secret tokens!
    public static func sanitizeContextURL(_ rawURL: String?) -> (url: String?, domain: String) {
        guard let rawURL, !rawURL.isEmpty else { return (nil, "") }
        guard var comps = URLComponents(string: rawURL),
              let scheme = comps.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = comps.host?.lowercased() else {
            return (nil, "")
        }
        comps.user = nil
        comps.password = nil
        comps.fragment = nil
        if let items = comps.queryItems, !items.isEmpty {
            comps.queryItems = items.map { item in
                let lowerName = item.name.lowercased()
                if sensitiveQueryKeys.contains(lowerName) || lowerName.contains("token") || lowerName.contains("secret") || lowerName.contains("key") {
                    return URLQueryItem(name: item.name, value: "[REDACTED]")
                }
                return item
            }
        }
        let cleanHost = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        return (comps.url?.absoluteString, cleanHost)
    }

    /// Captures a high-DPI `CGImage` of `target.windowID` via `ScreenCaptureKit` (`SCScreenshotManager`),
    /// with `/usr/sbin/screencapture -x -o -l <windowID>` fallback.
    public static func captureWindowImage(for target: TargetWindowSnapshot) async -> CGImage? {
        // 1) Fast native ScreenCaptureKit window capture
        if let scImage = await captureViaScreenCaptureKit(windowID: target.windowID) {
            return scImage
        }

        // 2) Fallback: silent macOS screencapture CLI by windowID (`-x` no sound, `-o` no shadow)
        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("block_wincap_\(UUID().uuidString.prefix(8)).png")
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        proc.arguments = ["-x", "-o", "-l", "\(target.windowID)", tmpURL.path]
        do {
            try proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus == 0, FileManager.default.fileExists(atPath: tmpURL.path) {
                return VisionScreenshotTools.loadCGImage(from: tmpURL)
            }
        } catch {}

        return nil
    }

    private static func captureViaScreenCaptureKit(windowID: CGWindowID) async -> CGImage? {
        do {
            let shareable = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let scWin = shareable.windows.first(where: { $0.windowID == windowID }) else {
                return nil
            }
            let filter = SCContentFilter(desktopIndependentWindow: scWin)
            let config = SCStreamConfiguration()
            let scale: CGFloat = filter.pointPixelScale > 0 ? CGFloat(filter.pointPixelScale) : 2.0
            config.width = max(64, Int(scWin.frame.width * scale))
            config.height = max(64, Int(scWin.frame.height * scale))
            config.showsCursor = false
            config.capturesAudio = false
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            return nil
        }
    }
}

// MARK: - Structured Voice + Window Bug Packet Builder & Agent Window Activator (Feature 3)

public enum BugReportCaptureService {
    public static func captureBugPacket(
        transcript: String,
        targetWindow: TargetWindowSnapshot?,
        windowImage: CGImage?,
        engine: JarvisEngine,
        bridge: AgentBridgeStore
    ) throws -> BugReportPacket {
        let meta: BugWindowMetadata? = targetWindow.map {
            BugWindowMetadata(
                appName: $0.appName,
                bundleID: $0.bundleID,
                windowTitle: $0.windowTitle,
                activeURL: $0.activeURL,
                domain: $0.domain
            )
        }
        return try BugReportPacketBuilder.capture(
            transcript: transcript,
            target: meta,
            windowImage: windowImage,
            engine: engine,
            bridge: bridge
        )
    }
}

@MainActor
public enum AgentWindowActivator {
    public static func activate(notification: AgentNotification) {
        if let safeURLStr = AgentBridgeStore.validatedHTTPURLString(notification.urlString),
           let u = URL(string: safeURLStr) {
            NSWorkspace.shared.open(u)
            return
        }

        var targetRunning: NSRunningApplication? = nil
        if let pid = notification.targetPID, pid > 1,
           let byPID = NSRunningApplication(processIdentifier: pid), !byPID.isTerminated {
            targetRunning = byPID
        }
        if targetRunning == nil, let bid = notification.targetBundleID, !bid.isEmpty {
            targetRunning = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first
        }
        if targetRunning == nil, let appPath = notification.targetAppPath, !appPath.isEmpty {
            let norm = URL(fileURLWithPath: appPath).resolvingSymlinksInPath().path
            targetRunning = NSWorkspace.shared.runningApplications.first {
                $0.bundleURL?.resolvingSymlinksInPath().path == norm
            }
        }

        if let app = targetRunning {
            app.unhide()
            app.activate(options: [.activateAllWindows])
            if let winHint = notification.targetWindowTitle, !winHint.isEmpty, AXIsProcessTrusted() {
                raiseMatchingAXWindow(pid: app.processIdentifier, titleSubstring: winHint)
            }
            return
        }

        if let appPath = notification.targetAppPath, FileManager.default.fileExists(atPath: appPath) {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: appPath), configuration: cfg)
            return
        }

        if let bid = notification.targetBundleID,
           let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            NSWorkspace.shared.openApplication(at: appURL, configuration: cfg)
        }
    }

    private static func raiseMatchingAXWindow(pid: pid_t, titleSubstring: String) {
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.35)
        var winsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &winsRef) == .success,
              let wins = winsRef as? [AXUIElement] else { return }
        let needle = titleSubstring.lowercased()
        for w in wins {
            var titleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &titleRef) == .success,
               let t = titleRef as? String,
               t.lowercased().contains(needle) {
                AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                AXUIElementPerformAction(w, kAXRaiseAction as CFString)
                break
            }
        }
    }
}
