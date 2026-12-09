import CoreGraphics
import Darwin
import Foundation

public enum AgentNotificationLevel: String, Codable, CaseIterable, Sendable {
    case info
    case success
    case warning
    case error
    case question
}

public struct CallerHostAppInfo: Codable, Equatable, Sendable {
    public let pid: Int32
    public let appName: String
    public let appBundlePath: String
    public let bundleID: String?

    public init(pid: Int32, appName: String, appBundlePath: String, bundleID: String?) {
        self.pid = pid
        self.appName = appName
        self.appBundlePath = appBundlePath
        self.bundleID = bundleID
    }
}

public struct AgentNotification: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public var agentName: String
    public var title: String
    public var message: String
    public var level: AgentNotificationLevel
    public var targetBundleID: String?
    public var targetAppPath: String?
    public var targetPID: Int32?
    public var targetWindowTitle: String?
    public var filePath: String?
    public var urlString: String?
    public var createdAt: Date
    public var isRead: Bool

    public init(
        id: String = ULID.generate(),
        agentName: String,
        title: String,
        message: String,
        level: AgentNotificationLevel = .info,
        targetBundleID: String? = nil,
        targetAppPath: String? = nil,
        targetPID: Int32? = nil,
        targetWindowTitle: String? = nil,
        filePath: String? = nil,
        urlString: String? = nil,
        createdAt: Date = Date(),
        isRead: Bool = false
    ) {
        self.id = id
        self.agentName = agentName
        self.title = title
        self.message = message
        self.level = level
        self.targetBundleID = targetBundleID
        self.targetAppPath = targetAppPath
        self.targetPID = targetPID
        self.targetWindowTitle = targetWindowTitle
        self.filePath = filePath
        self.urlString = urlString
        self.createdAt = createdAt
        self.isRead = isRead
    }
}

public enum BugReportStatus: String, Codable, CaseIterable, Sendable {
    case open
    case resolved
}

public struct BugReportPacket: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public var status: BugReportStatus
    public var title: String
    public var transcript: String
    public var appName: String
    public var bundleID: String
    public var windowTitle: String
    public var activeURL: String?
    public var domain: String
    public var screenshotPath: String?
    public var ocrText: String
    public var vaultItemID: String
    public var markdownPath: String
    public var resolutionNote: String?
    public var createdAt: Date
    public var resolvedAt: Date?

    public init(
        id: String = ULID.generate(),
        status: BugReportStatus = .open,
        title: String,
        transcript: String,
        appName: String,
        bundleID: String,
        windowTitle: String,
        activeURL: String? = nil,
        domain: String = "",
        screenshotPath: String? = nil,
        ocrText: String = "",
        vaultItemID: String = "",
        markdownPath: String = "",
        resolutionNote: String? = nil,
        createdAt: Date = Date(),
        resolvedAt: Date? = nil
    ) {
        self.id = id
        self.status = status
        self.title = title
        self.transcript = transcript
        self.appName = appName
        self.bundleID = bundleID
        self.windowTitle = windowTitle
        self.activeURL = activeURL
        self.domain = domain
        self.screenshotPath = screenshotPath
        self.ocrText = ocrText
        self.vaultItemID = vaultItemID
        self.markdownPath = markdownPath
        self.resolutionNote = resolutionNote
        self.createdAt = createdAt
        self.resolvedAt = resolvedAt
    }
}

public struct LiveMeetingSnapshot: Codable, Equatable, Sendable {
    public let id: String
    public var isRecording: Bool
    public var title: String
    public var startedAt: Date
    public var durationSeconds: Double
    public var speakerCount: Int
    public var utterances: [MeetingUtterance]
    public var sections: [MeetingSection]
    public var notes: String
    public var vaultItemID: String?
    public var markdownPath: String?
    public var updatedAt: Date

    public init(
        id: String,
        isRecording: Bool,
        title: String,
        startedAt: Date,
        durationSeconds: Double,
        speakerCount: Int,
        utterances: [MeetingUtterance],
        sections: [MeetingSection],
        notes: String,
        vaultItemID: String?,
        markdownPath: String?,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.isRecording = isRecording
        self.title = title
        self.startedAt = startedAt
        self.durationSeconds = durationSeconds
        self.speakerCount = speakerCount
        self.utterances = utterances
        self.sections = sections
        self.notes = notes
        self.vaultItemID = vaultItemID
        self.markdownPath = markdownPath
        self.updatedAt = updatedAt
    }
}

/// Durable, crash-safe cross-process IPC bridge between `block-mcp` (stdio agent tools) and `Block.app` (Island & Vault).
public final class AgentBridgeStore: @unchecked Sendable {
    public static let distributedNotifyName = Notification.Name("com.alexkornev.block.agentNotify")
    public static let distributedBugName = Notification.Name("com.alexkornev.block.bugCaptured")

    public let paths: JarvisPaths
    public let rootDir: URL
    public let notificationsDir: URL
    public let bugsDir: URL
    public let liveMeetingFile: URL

    private let fm = FileManager.default
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    public init(paths: JarvisPaths = JarvisPaths()) {
        self.paths = paths
        self.rootDir = paths.agentBridgeDirectory
        self.notificationsDir = rootDir.appendingPathComponent("notifications", isDirectory: true)
        self.bugsDir = rootDir.appendingPathComponent("bugs", isDirectory: true)
        self.liveMeetingFile = rootDir.appendingPathComponent("live_meeting.json")
        ensureDirectories()
    }

    public func ensureDirectories() {
        try? fm.createDirectory(at: notificationsDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: bugsDir, withIntermediateDirectories: true)
    }

    // MARK: - 1. Agent -> Island Notifications (`block_notify`)

    @discardableResult
    public func postNotification(
        agentName: String,
        title: String,
        message: String,
        level: AgentNotificationLevel = .info,
        targetBundleID: String? = nil,
        targetAppPath: String? = nil,
        targetPID: Int32? = nil,
        targetWindowTitle: String? = nil,
        filePath: String? = nil,
        urlString: String? = nil,
        broadcastDistributed: Bool = true
    ) throws -> AgentNotification {
        ensureDirectories()

        let autoCaller = (targetBundleID == nil && targetAppPath == nil)
            ? Self.detectCallerHostApp(fromPID: getppid())
            : nil

        let cleanAgent = Self.sanitizeDisplayText(agentName.isEmpty ? (autoCaller?.appName ?? "Agent") : agentName, maxLen: 36)
        let cleanTitle = Self.sanitizeDisplayText(title.isEmpty ? cleanAgent : title, maxLen: 96)
        let cleanMessage = Self.sanitizeDisplayText(message, maxLen: 240)
        let safeURL = Self.validatedHTTPURLString(urlString)

        let note = AgentNotification(
            agentName: cleanAgent,
            title: cleanTitle,
            message: cleanMessage,
            level: level,
            targetBundleID: targetBundleID ?? autoCaller?.bundleID,
            targetAppPath: targetAppPath ?? autoCaller?.appBundlePath,
            targetPID: targetPID ?? autoCaller?.pid,
            targetWindowTitle: targetWindowTitle.map { Self.sanitizeDisplayText($0, maxLen: 140) },
            filePath: filePath,
            urlString: safeURL
        )

        let fileURL = notificationsDir.appendingPathComponent("\(note.id).json")
        let data = try encoder.encode(note)
        try data.write(to: fileURL, options: .atomic)
        pruneNotificationsIfNeeded(keepMax: 45)

        if broadcastDistributed {
            DistributedNotificationCenter.default().postNotificationName(
                Self.distributedNotifyName,
                object: nil,
                userInfo: ["id": note.id, "bridge_dir": rootDir.path],
                deliverImmediately: true
            )
        }
        return note
    }

    public func listNotifications(limit: Int = 20, unreadOnly: Bool = false) -> [AgentNotification] {
        guard let urls = try? fm.contentsOfDirectory(at: notificationsDir, includingPropertiesForKeys: nil) else {
            return []
        }
        var items: [AgentNotification] = []
        for u in urls where u.pathExtension == "json" {
            if let data = try? Data(contentsOf: u),
               let parsed = try? decoder.decode(AgentNotification.self, from: data) {
                if unreadOnly && parsed.isRead { continue }
                items.append(parsed)
            }
        }
        items.sort { $0.createdAt > $1.createdAt }
        return Array(items.prefix(max(1, limit)))
    }

    public func getNotification(id: String) -> AgentNotification? {
        let safeID = Self.sanitizeID(id)
        guard !safeID.isEmpty else { return nil }
        let u = notificationsDir.appendingPathComponent("\(safeID).json")
        guard let data = try? Data(contentsOf: u) else { return nil }
        return try? decoder.decode(AgentNotification.self, from: data)
    }

    public func markNotificationRead(id: String) {
        let safeID = Self.sanitizeID(id)
        guard !safeID.isEmpty else { return }
        let u = notificationsDir.appendingPathComponent("\(safeID).json")
        guard let data = try? Data(contentsOf: u),
              var note = try? decoder.decode(AgentNotification.self, from: data) else { return }
        guard !note.isRead else { return }
        note.isRead = true
        if let encoded = try? encoder.encode(note) {
            try? encoded.write(to: u, options: .atomic)
        }
    }

    private func pruneNotificationsIfNeeded(keepMax: Int) {
        guard let urls = try? fm.contentsOfDirectory(at: notificationsDir, includingPropertiesForKeys: [.contentModificationDateKey]) else {
            return
        }
        let jsons = urls.filter { $0.pathExtension == "json" }
        guard jsons.count > keepMax else { return }
        let sorted = jsons.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da > db
        }
        for stale in sorted.dropFirst(keepMax) {
            try? fm.removeItem(at: stale)
        }
    }

    // MARK: - 2. Voice & Screen Bug Packets -> Agents (`block_bugs_list` / `block_bug_get` / `block_bug_resolve`)

    @discardableResult
    public func saveBugPacket(_ packet: BugReportPacket, broadcastDistributed: Bool = true) throws -> BugReportPacket {
        ensureDirectories()
        var sanitized = packet
        sanitized.title = Self.redactAPIKeysInText(packet.title)
        sanitized.transcript = Self.redactAPIKeysInText(packet.transcript)
        sanitized.windowTitle = Self.redactAPIKeysInText(packet.windowTitle)
        if let activeURL = packet.activeURL {
            sanitized.activeURL = Self.redactAPIKeysInText(activeURL)
        }
        sanitized.ocrText = Self.redactAPIKeysInText(packet.ocrText)
        let fileURL = bugsDir.appendingPathComponent("\(sanitized.id).json")
        let data = try encoder.encode(sanitized)
        try data.write(to: fileURL, options: .atomic)
        if broadcastDistributed {
            DistributedNotificationCenter.default().postNotificationName(
                Self.distributedBugName,
                object: nil,
                userInfo: ["id": sanitized.id],
                deliverImmediately: true
            )
        }
        return sanitized
    }

    public func listBugs(status: BugReportStatus? = nil, limit: Int = 20) -> [BugReportPacket] {
        guard let urls = try? fm.contentsOfDirectory(at: bugsDir, includingPropertiesForKeys: nil) else {
            return []
        }
        var out: [BugReportPacket] = []
        for u in urls where u.pathExtension == "json" {
            if let data = try? Data(contentsOf: u),
               let pkt = try? decoder.decode(BugReportPacket.self, from: data) {
                if let status, pkt.status != status { continue }
                out.append(pkt)
            }
        }
        out.sort { $0.createdAt > $1.createdAt }
        return Array(out.prefix(max(1, limit)))
    }

    public func getBug(id: String) -> BugReportPacket? {
        let safeID = Self.sanitizeID(id)
        guard !safeID.isEmpty else { return nil }
        let exactURL = bugsDir.appendingPathComponent("\(safeID).json")
        if let data = try? Data(contentsOf: exactURL),
           let pkt = try? decoder.decode(BugReportPacket.self, from: data) {
            return pkt
        }
        let all = listBugs(status: nil, limit: 200)
        if let exactCaseInsensitive = all.first(where: { $0.id.lowercased() == safeID.lowercased() }) {
            return exactCaseInsensitive
        }
        // Require >= 6-char suffix AND unambiguous unique match so short strings like "a" never resolve a random bug
        guard safeID.count >= 6 else { return nil }
        let suffixMatches = all.filter { $0.id.lowercased().hasSuffix(safeID.lowercased()) }
        return suffixMatches.count == 1 ? suffixMatches[0] : nil
    }

    public func resolveBug(id: String, note: String?, engine: JarvisEngine? = nil) throws -> BugReportPacket? {
        guard var pkt = getBug(id: id) else { return nil }
        pkt.status = .resolved
        pkt.resolvedAt = Date()
        if let note, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            pkt.resolutionNote = Self.sanitizeDisplayText(note, maxLen: 500)
        }
        let fileURL = bugsDir.appendingPathComponent("\(pkt.id).json")
        let data = try encoder.encode(pkt)
        try data.write(to: fileURL, options: .atomic)

        if let engine, !pkt.vaultItemID.isEmpty, var item = try? engine.get(id: pkt.vaultItemID) {
            if FileManager.default.fileExists(atPath: item.filePath),
               let liveOnDisk = try? engine.store.parseFile(at: URL(fileURLWithPath: item.filePath)) {
                item = liveOnDisk
            }
            let stamp = ISO8601DateFormatter().string(from: Date())
            let noteLine = pkt.resolutionNote.map { "\n\nResolved (\(stamp)): \($0)" } ?? "\n\nResolved (\(stamp))"
            if !item.body.contains("Resolved (") {
                item.body += noteLine
            }
            item.tags = Array(Set(item.tags + ["resolved"])).sorted()
            if let persisted = try? engine.store.updateItem(item) {
                try? engine.index.upsert(persisted)
            }
        }
        return pkt
    }

    // MARK: - 3. Live Meeting Context Bridge

    public func writeLiveMeetingSnapshot(_ snapshot: LiveMeetingSnapshot?) {
        ensureDirectories()
        guard let snapshot else {
            try? fm.removeItem(at: liveMeetingFile)
            return
        }
        if let data = try? encoder.encode(snapshot) {
            try? data.write(to: liveMeetingFile, options: .atomic)
        }
    }

    public func readLiveMeetingSnapshot() -> LiveMeetingSnapshot? {
        guard let data = try? Data(contentsOf: liveMeetingFile) else { return nil }
        return try? decoder.decode(LiveMeetingSnapshot.self, from: data)
    }

    // MARK: - Parent Process `.app` Walker (Auto-detects Ghostty / Antigravity / Cursor / Terminal / Claude)

    public static func detectCallerHostApp(fromPID startPID: Int32) -> CallerHostAppInfo? {
        var cur = startPID
        var visited = Set<Int32>()

        for _ in 0..<12 {
            guard cur > 1, visited.insert(cur).inserted else { break }
            if let execPath = processPath(pid: cur) {
                if let appRange = execPath.range(of: ".app/", options: .backwards) ?? (execPath.hasSuffix(".app") ? execPath.range(of: ".app", options: .backwards) : nil) {
                    let bundleEnd = execPath.index(appRange.lowerBound, offsetBy: 4)
                    let bundlePath = String(execPath[..<bundleEnd])
                    let bundleURL = URL(fileURLWithPath: bundlePath)
                    let appName = bundleURL.deletingPathExtension().lastPathComponent
                    // Skip Block.app itself so `block-mcp` finds the outer IDE / Terminal that spawned it
                    if appName.lowercased() != "block" {
                        let plistURL = bundleURL.appendingPathComponent("Contents/Info.plist")
                        let dict = NSDictionary(contentsOf: plistURL) as? [String: Any]
                        let bid = dict?["CFBundleIdentifier"] as? String
                        return CallerHostAppInfo(pid: cur, appName: appName, appBundlePath: bundlePath, bundleID: bid)
                    }
                }
            }
            guard let ppid = parentPID(of: cur), ppid > 1, ppid != cur else { break }
            cur = ppid
        }
        return nil
    }

    private static func processPath(pid: Int32) -> String? {
        var buf = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let ret = buf.withUnsafeMutableBytes { raw in
            proc_pidpath(pid, raw.baseAddress, UInt32(raw.count))
        }
        guard ret > 0 else { return nil }
        return String(decoding: buf.prefix(Int(ret)), as: UTF8.self)
    }

    private static func parentPID(of pid: Int32) -> Int32? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        let status = sysctl(&mib, 4, &info, &size, nil, 0)
        guard status == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }

    public static func sanitizeDisplayText(_ raw: String, maxLen: Int) -> String {
        let cleaned = raw
            .replacingOccurrences(of: "\u{0451}", with: "е")
            .replacingOccurrences(of: "\u{0401}", with: "Е")
            .replacingOccurrences(of: "\u{2014}", with: "-")
            .replacingOccurrences(of: "\u{2013}", with: "-")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        if cleaned.count <= maxLen { return cleaned }
        return String(cleaned.prefix(max(1, maxLen - 1))) + "…"
    }

    private static func sanitizeID(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        return String(raw.unicodeScalars.filter { allowed.contains($0) })
    }

    /// Strictly allows only `http://` and `https://` URLs with a valid host (blocks `file://`, `ssh://`, `x-apple.systempreferences:`, etc.).
    public static func validatedHTTPURLString(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url.absoluteString
    }

    /// Scrubs high-confidence secret API keys/JWTs from window OCR before storing in MCP-readable bug packets.
    public static func redactAPIKeysInText(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        let matches = VisionScreenshotTools.findPIIMatches(in: text)
            .filter { ["api_key", "jwt", "token", "secret"].contains($0.kind) }
        guard !matches.isEmpty else { return text }
        var out = text
        for m in matches.reversed() {
            out.replaceSubrange(m.range, with: "[REDACTED_SECRET]")
        }
        return out
    }
}

// MARK: - Zero-Leak Bug Packet Builder (Vault + FTS5 + AgentBridge)

public struct BugWindowMetadata: Equatable, Sendable {
    public let appName: String
    public let bundleID: String
    public let windowTitle: String
    public let activeURL: String?
    public let domain: String

    public init(
        appName: String,
        bundleID: String,
        windowTitle: String,
        activeURL: String? = nil,
        domain: String = ""
    ) {
        self.appName = appName
        self.bundleID = bundleID
        self.windowTitle = windowTitle
        self.activeURL = activeURL
        self.domain = domain
    }
}

public enum BugReportPacketBuilder {
    public static let secretKindsFilter: Set<String> = ["api_key", "jwt", "token", "secret"]

    /// Builds and persists a structured bug packet with strict zero-leak guarantees:
    /// 1) Runs `redactPII` on pixels FIRST; if pixel redaction fails/throws, drops the image attachment completely
    ///    instead of ever falling back to saving raw unredacted PNG pixels.
    /// 2) Runs Vision OCR ONLY on the already-redacted `redacted.cgImage`, never on the raw input `CGImage`.
    /// 3) Scrubs `ocrText`, `cleanTranscript`, `windowTitle`, and `activeURL` through `AgentBridgeStore.redactAPIKeysInText`
    ///    BEFORE writing into `VaultStore` (`~/Block`) and `SearchIndex` (FTS5 / `block_get` / `block_search`).
    public static func capture(
        transcript: String,
        target: BugWindowMetadata?,
        windowImage: CGImage?,
        engine: JarvisEngine,
        bridge: AgentBridgeStore,
        broadcastDistributed: Bool = true,
        redactorOverride: ((CGImage) throws -> PIIRedactionResult)? = nil
    ) throws -> BugReportPacket {
        let normalizedTranscript = transcript
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{0451}", with: "е")
            .replacingOccurrences(of: "\u{0401}", with: "Е")
        let cleanTranscript = AgentBridgeStore.redactAPIKeysInText(normalizedTranscript)

        let appName = target?.appName ?? "macOS"
        let bundleID = target?.bundleID ?? ""
        let rawWinTitle = target?.windowTitle ?? appName
        let winTitle = AgentBridgeStore.redactAPIKeysInText(rawWinTitle)
        let activeURL = target?.activeURL.map { AgentBridgeStore.redactAPIKeysInText($0) }
        let domain = target?.domain ?? ""

        let id = ULID.generate()
        var screenshotAbsPath: String? = nil
        var assetRelPath: String? = nil
        var redactedImageHash: String? = nil
        var ocrText = ""

        if let cg = windowImage {
            do {
                let redacted: PIIRedactionResult
                if let redactorOverride {
                    redacted = try redactorOverride(cg)
                } else {
                    redacted = try VisionScreenshotTools.redactPII(in: cg, kindsFilter: secretKindsFilter)
                }
                try FileManager.default.createDirectory(at: engine.paths.assetsDirectory, withIntermediateDirectories: true)
                let fileName = "bug-\(id.lowercased()).png"
                let assetURL = engine.paths.assetsDirectory.appendingPathComponent(fileName)
                try redacted.pngData.write(to: assetURL, options: .atomic)
                screenshotAbsPath = assetURL.path
                assetRelPath = "assets/\(fileName)"
                redactedImageHash = VisionPipeline.computeVisualHash(cgImage: redacted.cgImage)

                // Run OCR strictly on the ALREADY-REDACTED image and scrub any residual text matches!
                let postRedactionOCR = VisionScreenshotTools.extractCleanOCRText(from: redacted.cgImage)
                ocrText = AgentBridgeStore.redactAPIKeysInText(postRedactionOCR)
            } catch {
                // Fail-closed privacy invariant: if pixel redaction fails, NEVER save raw PNG or raw OCR!
                screenshotAbsPath = nil
                assetRelPath = nil
                redactedImageHash = nil
                ocrText = ""
            }
        }

        let shortSummary = cleanTranscript.isEmpty
            ? "Баг · \(winTitle)"
            : (cleanTranscript.count <= 76 ? "Баг: \(cleanTranscript)" : "Баг: \(String(cleanTranscript.prefix(73)))…")

        var mdLines: [String] = []
        if !cleanTranscript.isEmpty {
            mdLines.append(cleanTranscript)
            mdLines.append("")
        }
        mdLines.append("- Приложение: \(appName) (\(bundleID.isEmpty ? "local" : bundleID))")
        mdLines.append("- Окно: \(winTitle)")
        if let activeURL, !activeURL.isEmpty {
            mdLines.append("- URL: \(activeURL)")
        }
        if let screenshotAbsPath {
            mdLines.append("- Скриншот: \(screenshotAbsPath)")
        }

        let appTag = appName.lowercased().replacingOccurrences(of: #"[^a-zа-я0-9_-]"#, with: "", options: .regularExpression)
        var tags = ["bug", "agent"]
        if !appTag.isEmpty { tags.append(appTag) }

        let vaultItem = try engine.store.saveCapture(
            kind: .task,
            title: shortSummary,
            body: mdLines.joined(separator: "\n"),
            tags: tags,
            provenance: .local,
            assetRelativePath: assetRelPath,
            imageHash: redactedImageHash,
            ocrText: ocrText.isEmpty ? nil : ocrText
        )
        try engine.index.upsert(vaultItem)

        let packet = BugReportPacket(
            id: id,
            status: .open,
            title: shortSummary,
            transcript: cleanTranscript,
            appName: appName,
            bundleID: bundleID,
            windowTitle: winTitle,
            activeURL: activeURL,
            domain: domain,
            screenshotPath: screenshotAbsPath,
            ocrText: ocrText,
            vaultItemID: vaultItem.id,
            markdownPath: vaultItem.filePath
        )
        return try bridge.saveBugPacket(packet, broadcastDistributed: broadcastDistributed)
    }
}

// MARK: - Lossless Claude Code + Codex MCP Configurator & Live JSON-RPC Health Checker

public struct MCPIntegrationStatus: Equatable, Sendable {
    public let symlinkPath: String
    public let targetBinaryPath: String
    public let symlinkReady: Bool
    public let claudeConfigured: Bool
    public let codexConfigured: Bool
    public let handshakeOK: Bool
    public let toolCount: Int
    public let errorDetail: String?

    public var isFullyConnected: Bool {
        symlinkReady && claudeConfigured && codexConfigured && handshakeOK
    }

    public var badgeText: String {
        if isFullyConnected {
            return "Claude · Codex · \(toolCount) тулов"
        }
        var parts: [String] = []
        if claudeConfigured { parts.append("Claude") }
        if codexConfigured { parts.append("Codex") }
        if parts.isEmpty { return "Не подключен" }
        return parts.joined(separator: " · ") + (handshakeOK ? " · ОК" : " · проверьте бинарник")
    }
}

public enum MCPClientConfigurator {
    public static var defaultSymlinkURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/block-mcp")
    }

    public static var defaultClaudeConfigURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude.json")
    }

    public static var defaultCodexConfigURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/config.toml")
    }

    public static func resolveBundledMCPBinaryURL() -> URL {
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/block-mcp")
        if FileManager.default.isExecutableFile(atPath: bundled.path) {
            return bundled
        }
        let distApp = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("dist/Block.app/Contents/MacOS/block-mcp")
        if FileManager.default.isExecutableFile(atPath: distApp.path) {
            return distApp
        }
        return bundled
    }

    /// Ensures `~/.local/bin/block-mcp` symlink points to `targetBinaryURL`.
    public static func ensureSymlink(
        targetBinaryURL: URL = resolveBundledMCPBinaryURL(),
        symlinkURL: URL = defaultSymlinkURL
    ) throws {
        let fm = FileManager.default
        let binDir = symlinkURL.deletingLastPathComponent()
        try fm.createDirectory(at: binDir, withIntermediateDirectories: true)

        if let existingDest = try? fm.destinationOfSymbolicLink(atPath: symlinkURL.path),
           existingDest == targetBinaryURL.path {
            return
        }
        // Remove stale symlink or regular file at symlinkURL before creating link
        if fm.fileExists(atPath: symlinkURL.path) || (try? fm.attributesOfItem(atPath: symlinkURL.path)) != nil {
            try fm.removeItem(at: symlinkURL)
        }
        try fm.createSymbolicLink(atPath: symlinkURL.path, withDestinationPath: targetBinaryURL.path)
    }

    /// Losslessly adds/updates `mcpServers.block` in `~/.claude.json`, preserving all existing keys and POSIX `0600` permissions.
    public static func configureClaudeJSON(
        at fileURL: URL = defaultClaudeConfigURL,
        commandPath: String = defaultSymlinkURL.path
    ) throws {
        let fm = FileManager.default
        let existingPerms: Int = {
            if let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
               let num = attrs[.posixPermissions] as? NSNumber {
                return num.intValue
            }
            return 0o600
        }()

        if isClaudeConfigured(at: fileURL, expectedCommandPath: commandPath) {
            return
        }

        // Prefer Python 3 stdlib json when available so exact key insertion order across large ~/.claude.json is preserved 1:1;
        // fall back cleanly to Foundation JSONSerialization when running in minimal environments.
        if fm.isExecutableFile(atPath: "/usr/bin/python3") {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            proc.arguments = [
                "-c",
                """
                import json, os, pathlib, sys, tempfile
                p = pathlib.Path(sys.argv[1])
                cmd = sys.argv[2]
                mode = int(sys.argv[3])
                p.parent.mkdir(parents=True, exist_ok=True)
                doc = json.loads(p.read_text(encoding="utf-8")) if p.exists() and p.stat().st_size > 0 else {}
                if not isinstance(doc, dict):
                    raise ValueError("Top-level claude.json is not an object")
                mcp = doc.get("mcpServers")
                if not isinstance(mcp, dict):
                    mcp = {}
                mcp["block"] = {"type": "stdio", "command": cmd, "args": ["--allow-write"]}
                doc["mcpServers"] = mcp
                raw = json.dumps(doc, indent=2, ensure_ascii=False) + "\\n"
                fd, tmp = tempfile.mkstemp(dir=str(p.parent), prefix=".claude.tmp.")
                try:
                    with os.fdopen(fd, "w", encoding="utf-8") as f:
                        f.write(raw)
                    os.chmod(tmp, mode)
                    os.replace(tmp, str(p))
                except Exception:
                    if os.path.exists(tmp):
                        os.unlink(tmp)
                    raise
                """,
                fileURL.path,
                commandPath,
                String(existingPerms)
            ]
            proc.standardOutput = Pipe()
            proc.standardError = Pipe()
            try proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus == 0 {
                return
            }
        }

        var root: [String: Any] = [:]
        if fm.fileExists(atPath: fileURL.path) {
            let raw = try Data(contentsOf: fileURL)
            if !raw.isEmpty {
                guard let parsed = try JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
                    throw NSError(domain: "MCPClientConfigurator", code: 1, userInfo: [NSLocalizedDescriptionKey: "Некорректный формат .claude.json"])
                }
                root = parsed
            }
        } else {
            try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        }

        var mcpServers = (root["mcpServers"] as? [String: Any]) ?? [:]
        mcpServers["block"] = [
            "type": "stdio",
            "command": commandPath,
            "args": ["--allow-write"]
        ]
        root["mcpServers"] = mcpServers

        var outData = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .withoutEscapingSlashes])
        outData.append(0x0A)
        try outData.write(to: fileURL, options: .atomic)
        try? fm.setAttributes([.posixPermissions: NSNumber(value: existingPerms)], ofItemAtPath: fileURL.path)
    }

    /// Surgically adds/updates `[mcp_servers.block]` in `~/.codex/config.toml` while preserving every other line, comment, and POSIX `0600` mode.
    public static func configureCodexTOML(
        at fileURL: URL = defaultCodexConfigURL,
        commandPath: String = defaultSymlinkURL.path
    ) throws {
        let fm = FileManager.default
        let existingPerms: Int = {
            if let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
               let num = attrs[.posixPermissions] as? NSNumber {
                return num.intValue
            }
            return 0o600
        }()

        try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""

        let blockSectionLines = [
            "[mcp_servers.block]",
            "command = \"\(escapeTOMLString(commandPath))\"",
            "args = [\"--allow-write\"]"
        ]

        let normalizedOriginal = original
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines: [String] = normalizedOriginal.isEmpty ? [] : normalizedOriginal.components(separatedBy: "\n")
        let scanned = scanTOMLLines(lines)

        var outLines: [String] = []
        var foundBlockSection = false
        var skippingOldBlockBody = false
        var lastMCPServerSectionEndIdx: Int? = nil
        var insideAnyMCPSection = false

        for item in scanned {
            if let header = item.header {
                if skippingOldBlockBody {
                    skippingOldBlockBody = false
                }
                if insideAnyMCPSection {
                    lastMCPServerSectionEndIdx = outLines.count
                    insideAnyMCPSection = false
                }
                if !header.isArrayOfTables && header.segments == ["mcp_servers", "block"] {
                    foundBlockSection = true
                    skippingOldBlockBody = true
                    outLines.append(contentsOf: blockSectionLines)
                    continue
                }
                if !header.isArrayOfTables && header.segments.first == "mcp_servers" {
                    insideAnyMCPSection = true
                }
            }

            if skippingOldBlockBody {
                continue
            }
            outLines.append(item.rawLine)
        }
        if insideAnyMCPSection {
            lastMCPServerSectionEndIdx = outLines.count
        }

        if foundBlockSection {
            // Ensure clean blank line before the next [table] or [[array_of_tables]] header if needed
            let rescannedOut = scanTOMLLines(outLines)
            var normalized: [String] = []
            for i in rescannedOut.indices {
                if i > 0,
                   rescannedOut[i].header != nil,
                   outLines[i - 1] == "args = [\"--allow-write\"]" {
                    normalized.append("")
                }
                normalized.append(outLines[i])
            }
            outLines = normalized
        } else if let insertIdx = lastMCPServerSectionEndIdx {
            var insertion: [String] = []
            if insertIdx > 0 && !outLines[insertIdx - 1].trimmingCharacters(in: .whitespaces).isEmpty {
                insertion.append("")
            }
            insertion.append(contentsOf: blockSectionLines)
            if insertIdx < outLines.count && !outLines[insertIdx].trimmingCharacters(in: .whitespaces).isEmpty {
                insertion.append("")
            }
            outLines.insert(contentsOf: insertion, at: insertIdx)
        } else {
            if !outLines.isEmpty && !(outLines.last?.trimmingCharacters(in: .whitespaces).isEmpty ?? true) {
                outLines.append("")
            }
            outLines.append(contentsOf: blockSectionLines)
            outLines.append("")
        }

        var rendered = outLines.joined(separator: "\n")
        if !rendered.hasSuffix("\n") {
            rendered.append("\n")
        }
        try Data(rendered.utf8).write(to: fileURL, options: .atomic)
        try? fm.setAttributes([.posixPermissions: NSNumber(value: existingPerms)], ofItemAtPath: fileURL.path)
    }

    public static func isClaudeConfigured(
        at fileURL: URL = defaultClaudeConfigURL,
        expectedCommandPath: String = defaultSymlinkURL.path
    ) -> Bool {
        guard let data = try? Data(contentsOf: fileURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let mcp = root["mcpServers"] as? [String: Any],
              let block = mcp["block"] as? [String: Any],
              let cmd = block["command"] as? String else {
            return false
        }
        let args = (block["args"] as? [String]) ?? []
        return cmd == expectedCommandPath && args.contains("--allow-write")
    }

    public static func isCodexConfigured(
        at fileURL: URL = defaultCodexConfigURL,
        expectedCommandPath: String = defaultSymlinkURL.path
    ) -> Bool {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return false }
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let scanned = scanTOMLLines(normalized.components(separatedBy: "\n"))

        var inBlock = false
        var blockStrippedLines: [String] = []
        for item in scanned {
            if let header = item.header {
                inBlock = (!header.isArrayOfTables && header.segments == ["mcp_servers", "block"])
                continue
            }
            if inBlock {
                let s = item.stripped.trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty {
                    blockStrippedLines.append(s)
                }
            }
        }
        guard !blockStrippedLines.isEmpty else { return false }
        let joinedBlock = blockStrippedLines.joined(separator: "\n")

        let escapedDouble = "\"\(escapeTOMLString(expectedCommandPath))\""
        let literalSingle = "'\(expectedCommandPath)'"
        let hasCmd = blockStrippedLines.contains { line in
            guard line.hasPrefix("command"), let eq = line.firstIndex(of: "=") else { return false }
            let rhs = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            return rhs == escapedDouble || rhs == literalSingle
        }

        var hasWriteArg = false
        if let rx = try? NSRegularExpression(pattern: #"(?m)^args\s*=\s*\[([^\]]*)\]"#),
           let m = rx.firstMatch(in: joinedBlock, range: NSRange(location: 0, length: (joinedBlock as NSString).length)) {
            let argsInner = (joinedBlock as NSString).substring(with: m.range(at: 1))
            hasWriteArg = argsInner.contains("\"--allow-write\"") || argsInner.contains("'--allow-write'")
        }
        return hasCmd && hasWriteArg
    }

    internal struct TOMLTableHeader: Equatable {
        let segments: [String]
        let isArrayOfTables: Bool

        var canonicalName: String {
            segments.joined(separator: ".")
        }
    }

    private struct ScannedTOMLLine {
        let rawLine: String
        let stripped: String
        let header: TOMLTableHeader?
    }

    private enum TOMLStringMode {
        case none
        case basicSingle
        case literalSingle
        case basicMulti
        case literalMulti
    }

    /// Stateful document-wide TOML scanner tracking multiline `"""` / `'''` strings, single-line strings,
    /// `#` comments, and `[` / `{` nesting depth across lines so bracket characters inside multiline strings
    /// can never corrupt section detection or swallow `[[array_of_tables]]` blocks.
    private static func scanTOMLLines(_ lines: [String]) -> [ScannedTOMLLine] {
        var stringMode: TOMLStringMode = .none
        var bracketDepth = 0
        var out: [ScannedTOMLLine] = []
        out.reserveCapacity(lines.count)

        for rawLine in lines {
            let startedAtTopLevel = (stringMode == .none && bracketDepth == 0)
            let chars = Array(rawLine)
            var stripped = ""
            stripped.reserveCapacity(chars.count)
            var i = 0

            while i < chars.count {
                let c = chars[i]
                switch stringMode {
                case .none:
                    if c == "#" {
                        i = chars.count
                        break
                    }
                    if i + 2 < chars.count && c == "\"" && chars[i + 1] == "\"" && chars[i + 2] == "\"" {
                        stringMode = .basicMulti
                        stripped.append("\"\"\"")
                        i += 3
                    } else if i + 2 < chars.count && c == "'" && chars[i + 1] == "'" && chars[i + 2] == "'" {
                        stringMode = .literalMulti
                        stripped.append("'''")
                        i += 3
                    } else if c == "\"" {
                        stringMode = .basicSingle
                        stripped.append(c)
                        i += 1
                    } else if c == "'" {
                        stringMode = .literalSingle
                        stripped.append(c)
                        i += 1
                    } else {
                        if c == "[" || c == "{" {
                            bracketDepth += 1
                        } else if c == "]" || c == "}" {
                            bracketDepth = max(0, bracketDepth - 1)
                        }
                        stripped.append(c)
                        i += 1
                    }

                case .basicSingle:
                    if c == "\\" && i + 1 < chars.count {
                        stripped.append(c)
                        stripped.append(chars[i + 1])
                        i += 2
                    } else {
                        if c == "\"" { stringMode = .none }
                        stripped.append(c)
                        i += 1
                    }

                case .literalSingle:
                    if c == "'" { stringMode = .none }
                    stripped.append(c)
                    i += 1

                case .basicMulti:
                    if c == "\\" && i + 1 < chars.count {
                        stripped.append(c)
                        stripped.append(chars[i + 1])
                        i += 2
                    } else if i + 2 < chars.count && c == "\"" && chars[i + 1] == "\"" && chars[i + 2] == "\"" {
                        var qCount = 0
                        while i + qCount < chars.count && chars[i + qCount] == "\"" && qCount < 5 {
                            qCount += 1
                        }
                        for _ in 0..<qCount { stripped.append("\"") }
                        stringMode = .none
                        i += qCount
                    } else {
                        stripped.append(c)
                        i += 1
                    }

                case .literalMulti:
                    if i + 2 < chars.count && c == "'" && chars[i + 1] == "'" && chars[i + 2] == "'" {
                        var qCount = 0
                        while i + qCount < chars.count && chars[i + qCount] == "'" && qCount < 5 {
                            qCount += 1
                        }
                        for _ in 0..<qCount { stripped.append("'") }
                        stringMode = .none
                        i += qCount
                    } else {
                        stripped.append(c)
                        i += 1
                    }
                }
            }

            // Single-line strings cannot span newlines in TOML; recover cleanly if a line had a stray quote
            if stringMode == .basicSingle || stringMode == .literalSingle {
                stringMode = .none
            }

            let endedAtTopLevel = (stringMode == .none && bracketDepth == 0)
            let header = (startedAtTopLevel && endedAtTopLevel) ? parseTOMLTableHeader(fromStripped: stripped) : nil
            out.append(ScannedTOMLLine(rawLine: rawLine, stripped: stripped, header: header))
        }
        return out
    }

    internal static func parseTOMLTableHeader(_ rawLine: String) -> TOMLTableHeader? {
        scanTOMLLines([rawLine]).first?.header
    }

    private static func parseTOMLTableHeader(fromStripped stripped: String) -> TOMLTableHeader? {
        let clean = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.hasPrefix("[") && clean.hasSuffix("]") else { return nil }

        let isArray: Bool
        let inner: String
        if clean.hasPrefix("[[") || clean.hasSuffix("]]") {
            guard clean.hasPrefix("[["), clean.hasSuffix("]]"), clean.count >= 4 else {
                return nil
            }
            isArray = true
            inner = String(clean.dropFirst(2).dropLast(2))
        } else {
            guard clean.count >= 3 else { return nil }
            isArray = false
            inner = String(clean.dropFirst(1).dropLast(1))
        }

        guard let segments = parseTOMLHeaderKeySegments(inner), !segments.isEmpty else { return nil }
        return TOMLTableHeader(segments: segments, isArrayOfTables: isArray)
    }

    private static func parseTOMLHeaderKeySegments(_ inner: String) -> [String]? {
        let chars = Array(inner)
        var i = 0
        func skipHorizontalWS() {
            while i < chars.count && (chars[i] == " " || chars[i] == "\t") { i += 1 }
        }

        skipHorizontalWS()
        guard i < chars.count else { return nil }

        var segments: [String] = []
        while i < chars.count {
            skipHorizontalWS()
            guard i < chars.count else { return nil } // trailing dot

            let c = chars[i]
            if c == "\"" {
                i += 1
                var seg = ""
                var closed = false
                while i < chars.count {
                    if chars[i] == "\\" {
                        guard i + 1 < chars.count else { return nil }
                        let next = chars[i + 1]
                        switch next {
                        case "\"": seg.append("\"")
                        case "\\": seg.append("\\")
                        case "n": seg.append("\n")
                        case "t": seg.append("\t")
                        case "r": seg.append("\r")
                        default: seg.append(next)
                        }
                        i += 2
                    } else if chars[i] == "\"" {
                        closed = true
                        i += 1
                        break
                    } else {
                        seg.append(chars[i])
                        i += 1
                    }
                }
                guard closed else { return nil }
                segments.append(seg)
            } else if c == "'" {
                i += 1
                var seg = ""
                var closed = false
                while i < chars.count {
                    if chars[i] == "'" {
                        closed = true
                        i += 1
                        break
                    }
                    seg.append(chars[i])
                    i += 1
                }
                guard closed else { return nil }
                segments.append(seg)
            } else {
                var seg = ""
                while i < chars.count {
                    let ch = chars[i]
                    let isBare = ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_" || ch == "-")
                    if isBare {
                        seg.append(ch)
                        i += 1
                    } else {
                        break
                    }
                }
                guard !seg.isEmpty else { return nil }
                segments.append(seg)
            }

            skipHorizontalWS()
            if i == chars.count {
                break
            }
            guard chars[i] == "." else {
                // Rejects array literals (`["a", "b"]`), extra brackets (`[a] [b]`), assignments, etc.
                return nil
            }
            i += 1
            skipHorizontalWS()
            guard i < chars.count else { return nil } // trailing dot `[foo.]`
        }

        return segments
    }

    /// Runs a live JSON-RPC 2.0 stdio handshake (`initialize` + `tools/list`) against the `block-mcp` binary.
    public static func verifyMCPBinaryHandshake(commandPath: String, vaultPaths: JarvisPaths? = nil) -> (ok: Bool, toolCount: Int, error: String?) {
        guard FileManager.default.isExecutableFile(atPath: commandPath) else {
            return (false, 0, "Бинарник block-mcp не найден: \(commandPath)")
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: commandPath)
        proc.arguments = ["--allow-write"]
        if let vaultPaths {
            var env = ProcessInfo.processInfo.environment
            env["BLOCK_VAULT_DIR"] = vaultPaths.vaultRoot.path
            env["BLOCK_INDEX_DIR"] = vaultPaths.indexDirectory.path
            proc.environment = env
        }

        let inPipe = Pipe()
        let outPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = Pipe()

        do {
            try proc.run()
            let payload = """
            {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"block-healthcheck","version":"1.0"}}}
            {"jsonrpc":"2.0","id":2,"method":"tools/list"}
            
            """
            try inPipe.fileHandleForWriting.write(contentsOf: Data(payload.utf8))
            try inPipe.fileHandleForWriting.close()

            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else {
                return (false, 0, "Код выхода block-mcp: \(proc.terminationStatus)")
            }
            let lines = String(decoding: outData, as: UTF8.self)
                .split(separator: "\n", omittingEmptySubsequences: true)
                .map(String.init)
            guard lines.count >= 2,
                  let listObj = try? JSONSerialization.jsonObject(with: Data(lines[1].utf8)) as? [String: Any],
                  let res = listObj["result"] as? [String: Any],
                  let tools = res["tools"] as? [[String: Any]] else {
                return (false, 0, "Некорректный JSON-RPC ответ от block-mcp")
            }
            let names = Set(tools.compactMap { $0["name"] as? String })
            let ok = names.contains("block_notify") && names.contains("block_bug_get") && names.contains("block_search")
            return (ok, tools.count, ok ? nil : "Отсутствуют базовые MCP тулы")
        } catch {
            return (false, 0, error.localizedDescription)
        }
    }

    public static func inspectStatus(
        targetBinaryURL: URL = resolveBundledMCPBinaryURL(),
        symlinkURL: URL = defaultSymlinkURL,
        claudeURL: URL = defaultClaudeConfigURL,
        codexURL: URL = defaultCodexConfigURL,
        runHandshake: Bool = true,
        vaultPaths: JarvisPaths? = nil
    ) -> MCPIntegrationStatus {
        let fm = FileManager.default
        let linkDest = try? fm.destinationOfSymbolicLink(atPath: symlinkURL.path)
        let symlinkReady = (linkDest != nil && fm.isExecutableFile(atPath: symlinkURL.path))
        let claudeOK = isClaudeConfigured(at: claudeURL, expectedCommandPath: symlinkURL.path)
        let codexOK = isCodexConfigured(at: codexURL, expectedCommandPath: symlinkURL.path)

        let probeTarget = symlinkReady ? symlinkURL.path : targetBinaryURL.path
        let probe: (ok: Bool, toolCount: Int, error: String?) = runHandshake
            ? verifyMCPBinaryHandshake(commandPath: probeTarget, vaultPaths: vaultPaths)
            : (ok: symlinkReady, toolCount: symlinkReady ? 10 : 0, error: nil)
        return MCPIntegrationStatus(
            symlinkPath: symlinkURL.path,
            targetBinaryPath: targetBinaryURL.path,
            symlinkReady: symlinkReady,
            claudeConfigured: claudeOK,
            codexConfigured: codexOK,
            handshakeOK: probe.ok,
            toolCount: probe.toolCount,
            errorDetail: probe.error
        )
    }

    @discardableResult
    public static func configureAndVerifyAll(
        targetBinaryURL: URL = resolveBundledMCPBinaryURL(),
        symlinkURL: URL = defaultSymlinkURL,
        claudeURL: URL = defaultClaudeConfigURL,
        codexURL: URL = defaultCodexConfigURL,
        vaultPaths: JarvisPaths? = nil
    ) throws -> MCPIntegrationStatus {
        if FileManager.default.isExecutableFile(atPath: targetBinaryURL.path) {
            try ensureSymlink(targetBinaryURL: targetBinaryURL, symlinkURL: symlinkURL)
        }
        let cmdPath = FileManager.default.isExecutableFile(atPath: symlinkURL.path) ? symlinkURL.path : targetBinaryURL.path
        try configureClaudeJSON(at: claudeURL, commandPath: cmdPath)
        try configureCodexTOML(at: codexURL, commandPath: cmdPath)
        return inspectStatus(
            targetBinaryURL: targetBinaryURL,
            symlinkURL: symlinkURL,
            claudeURL: claudeURL,
            codexURL: codexURL,
            runHandshake: true,
            vaultPaths: vaultPaths
        )
    }

    private static func escapeTOMLString(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}

// MARK: - Window Scene Entry & Per-Window Interleaved Z-Order Model

public struct SavedWindowEntry: Codable, Equatable, Sendable {
    public let bundleID: String
    public var appName: String
    public var appPath: String?
    public var windowTitleHint: String
    public var windowIndex: Int
    public var displayIndex: Int
    public var normX: Double
    public var normY: Double
    public var normW: Double
    public var normH: Double
    public var zOrder: Int

    public init(
        bundleID: String,
        appName: String,
        appPath: String?,
        windowTitleHint: String,
        windowIndex: Int,
        displayIndex: Int,
        normX: Double,
        normY: Double,
        normW: Double,
        normH: Double,
        zOrder: Int
    ) {
        self.bundleID = bundleID
        self.appName = appName
        self.appPath = appPath
        self.windowTitleHint = windowTitleHint
        self.windowIndex = windowIndex
        self.displayIndex = displayIndex
        self.normX = normX
        self.normY = normY
        self.normW = normW
        self.normH = normH
        self.zOrder = zOrder
    }
}

public enum WindowSceneZOrder {
    /// Returns window entries ordered strictly back-to-front by individual window `zOrder`
    /// (highest `zOrder` = deepest background window first; `zOrder == 0` = frontmost window LAST!)
    /// so interleaved multi-app window stacks (`Browser [z=0] -> Editor [z=1] -> Browser [z=2]`)
    /// raise in exact reverse sequence and never lose the true frontmost window.
    public static func sortBackToFront(_ entries: [SavedWindowEntry]) -> [SavedWindowEntry] {
        entries.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.zOrder != rhs.element.zOrder {
                    return lhs.element.zOrder > rhs.element.zOrder
                }
                if lhs.element.windowIndex != rhs.element.windowIndex {
                    return lhs.element.windowIndex > rhs.element.windowIndex
                }
                return lhs.offset > rhs.offset
            }
            .map(\.element)
    }

    /// Two-pass window title + fallback index matcher for `WindowManager.restoreWindowEntries`:
    /// - Pass 1 (Global Exact): matches `liveTitle.lowercased() == needle` across all free windows first so a 24-char prefix
    ///   collision (`"Project Plan - Archive"` vs `"Project Plan"`) NEVER steals an exact window!
    /// - Pass 2 (Global Prefix): matches remaining unbound entries by prefix (`hasPrefix(prefix24)` first, then `contains(prefix24)`).
    /// - Pass 3 (Index Fallback): binds remaining unbound entries by `windowIndex` (if unused) or first unused live window.
    public static func matchWindowsByTitleAndIndex(
        savedEntries: [(originalIndex: Int, entry: SavedWindowEntry)],
        liveWindowTitles: [String]
    ) -> [Int: Int] {
        guard !savedEntries.isEmpty, !liveWindowTitles.isEmpty else { return [:] }
        let sortedEntries = savedEntries.sorted { $0.entry.windowIndex < $1.entry.windowIndex }
        let normalizedLive = liveWindowTitles.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

        var chosenWindowByOriginalIndex: [Int: Int] = [:]
        var usedWinIndices = Set<Int>()

        // Pass 1: Global exact title match (also handles 100-char `windowTitleHint` truncation cap)
        for (origIdx, item) in sortedEntries {
            let needle = item.windowTitleHint.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !needle.isEmpty else { continue }
            if let exactIdx = normalizedLive.indices.first(where: { idx in
                guard !usedWinIndices.contains(idx) else { return false }
                let t = normalizedLive[idx]
                guard !t.isEmpty else { return false }
                if t == needle { return true }
                return needle.count == 100 && t.count > 100 && String(t.prefix(100)) == needle
            }) {
                usedWinIndices.insert(exactIdx)
                chosenWindowByOriginalIndex[origIdx] = exactIdx
            }
        }

        // Pass 2: Global longest-prefix match among remaining free windows (`hasPrefix` with longest shared prefix wins; `contains` last)
        for (origIdx, item) in sortedEntries where chosenWindowByOriginalIndex[origIdx] == nil {
            let needle = item.windowTitleHint.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard needle.count >= 3 else { continue }
            let minRequiredPrefix = min(24, needle.count)

            var bestIdx: Int? = nil
            var bestCommonLen = 0
            var isAmbiguousTie = false

            for idx in normalizedLive.indices where !usedWinIndices.contains(idx) && !normalizedLive[idx].isEmpty {
                let live = normalizedLive[idx]
                let commonLen = commonCharacterPrefixLength(needle, live)
                guard commonLen >= minRequiredPrefix else { continue }
                if commonLen > bestCommonLen {
                    bestCommonLen = commonLen
                    bestIdx = idx
                    isAmbiguousTie = false
                } else if commonLen == bestCommonLen {
                    if idx == item.windowIndex {
                        bestIdx = idx
                        isAmbiguousTie = false
                    } else if bestIdx != item.windowIndex {
                        isAmbiguousTie = true
                    }
                }
            }

            let prefixNeedle = String(needle.prefix(24))
            let matchIdx: Int?
            if let bestIdx, !isAmbiguousTie {
                matchIdx = bestIdx
            } else if prefixNeedle.count >= 3 {
                let containsHits = normalizedLive.indices.filter { idx in
                    !usedWinIndices.contains(idx) && !normalizedLive[idx].isEmpty && normalizedLive[idx].contains(prefixNeedle)
                }
                matchIdx = (containsHits.count == 1) ? containsHits[0] : containsHits.first(where: { $0 == item.windowIndex })
            } else {
                matchIdx = nil
            }

            if let matchIdx {
                usedWinIndices.insert(matchIdx)
                chosenWindowByOriginalIndex[origIdx] = matchIdx
            }
        }

        // Pass 3: Fallback to `windowIndex` or first remaining free window
        for (origIdx, item) in sortedEntries where chosenWindowByOriginalIndex[origIdx] == nil {
            let fallbackIdx: Int?
            if item.windowIndex >= 0 && item.windowIndex < normalizedLive.count && !usedWinIndices.contains(item.windowIndex) {
                fallbackIdx = item.windowIndex
            } else {
                fallbackIdx = normalizedLive.indices.first(where: { !usedWinIndices.contains($0) })
            }
            if let fallbackIdx {
                usedWinIndices.insert(fallbackIdx)
                chosenWindowByOriginalIndex[origIdx] = fallbackIdx
            }
        }

        return chosenWindowByOriginalIndex
    }

    private static func commonCharacterPrefixLength(_ a: String, _ b: String) -> Int {
        var count = 0
        var ia = a.startIndex
        var ib = b.startIndex
        while ia < a.endIndex && ib < b.endIndex && a[ia] == b[ib] {
            count += 1
            ia = a.index(after: ia)
            ib = b.index(after: ib)
        }
        return count
    }
}
