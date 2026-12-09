import AppKit
import ApplicationServices
import CoreGraphics
import CryptoKit
import Foundation
import JarvisCore

// MARK: - Rethink #1 & Day % Telemetry Models

public enum CommandDeckTab: String, CaseIterable, Identifiable, Sendable {
    case day
    case activity
    case radar

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .day: return "День %"
        case .activity: return "Куда заходил"
        case .radar: return "Радар"
        }
    }

    public var icon: String {
        switch self {
        case .day: return "chart.bar.xaxis"
        case .activity: return "safari"
        case .radar: return "dot.radiowaves.left.and.right"
        }
    }
}

public enum CommandBarMode: Equatable, Sendable {
    case launcher
    case webSearch
}

public enum DayCategory: String, CaseIterable, Codable, Identifiable, Sendable {
    case codeAgents = "code_agents"
    case reading = "reading"
    case business = "business"
    case comms = "comms"
    case calls = "calls"
    case media = "media"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .codeAgents: return "Код и агенты"
        case .reading: return "Чтение и ресерч"
        case .business: return "Бизнес и доки"
        case .comms: return "Чаты и почта"
        case .calls: return "Созвоны"
        case .media: return "Контент и медиа"
        }
    }

    public var shortTitle: String {
        switch self {
        case .codeAgents: return "Код"
        case .reading: return "Чтение"
        case .business: return "Бизнес"
        case .comms: return "Чаты"
        case .calls: return "Созвоны"
        case .media: return "Медиа"
        }
    }

    public var icon: String {
        switch self {
        case .codeAgents: return "terminal"
        case .reading: return "book.pages"
        case .business: return "briefcase"
        case .comms: return "bubble.left.and.bubble.right"
        case .calls: return "waveform.badge.mic"
        case .media: return "play.rectangle"
        }
    }

    public var hexColor: String {
        switch self {
        case .codeAgents: return "#6BAEF5"
        case .reading: return "#E8AB4F"
        case .business: return "#5CC79E"
        case .comms: return "#A68AF0"
        case .calls: return "#ED707A"
        case .media: return "#D68F70"
        }
    }

    public var rgb: (Double, Double, Double) {
        switch self {
        case .codeAgents: return (0.420, 0.682, 0.961)
        case .reading:    return (0.910, 0.671, 0.310)
        case .business:   return (0.361, 0.780, 0.620)
        case .comms:      return (0.651, 0.541, 0.941)
        case .calls:      return (0.929, 0.439, 0.478)
        case .media:      return (0.839, 0.561, 0.439)
        }
    }

    public var isDeepFocus: Bool {
        switch self {
        case .codeAgents, .reading, .business: return true
        case .comms, .calls, .media: return false
        }
    }
}

public struct AppUsageRecord: Codable, Identifiable, Equatable, Sendable {
    public var id: String { bundleID }
    public let bundleID: String
    public var appName: String
    public var appPath: String?
    public var seconds: Double
    public var categorySeconds: [String: Double]
    public var lastActiveAt: Date

    public var dominantCategory: DayCategory {
        let best = categorySeconds.max(by: { $0.value < $1.value })?.key ?? DayCategory.business.rawValue
        return DayCategory(rawValue: best) ?? .business
    }
}

public struct VisitedContextRecord: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public var title: String
    public var domain: String
    public var urlString: String?
    public var appName: String
    public var bundleID: String
    public var appPath: String?
    public var category: DayCategory
    public var seconds: Double
    public var visits: Int
    public var firstVisitedAt: Date
    public var lastVisitedAt: Date

    public var isReadingOrWeb: Bool {
        !domain.isEmpty || category == .reading
    }
}

public struct DayTelemetryLedger: Codable, Equatable, Sendable {
    public let dateKey: String // YYYY-MM-DD
    public var totalSeconds: Double
    public var categorySeconds: [String: Double]
    /// 48 half-hour slots (00:00..23:30), mapping DayCategory.rawValue -> seconds
    public var slots: [[String: Double]]
    public var apps: [String: AppUsageRecord]
    public var contexts: [String: VisitedContextRecord]

    public static func empty(dateKey: String) -> DayTelemetryLedger {
        DayTelemetryLedger(
            dateKey: dateKey,
            totalSeconds: 0,
            categorySeconds: [:],
            slots: Array(repeating: [:], count: 48),
            apps: [:],
            contexts: [:]
        )
    }

    public func seconds(for cat: DayCategory) -> Double {
        categorySeconds[cat.rawValue] ?? 0
    }

    public func percent(for cat: DayCategory) -> Double {
        guard totalSeconds > 0 else { return 0 }
        return (seconds(for: cat) / totalSeconds) * 100.0
    }

    public var deepFocusPercent: Int {
        guard totalSeconds > 0 else { return 0 }
        let focusSec = DayCategory.allCases.filter(\.isDeepFocus).reduce(0.0) { $0 + seconds(for: $1) }
        return Int(round((focusSec / totalSeconds) * 100.0))
    }

    public var sortedCategories: [(category: DayCategory, seconds: Double, percent: Double)] {
        guard totalSeconds > 0 else { return [] }
        return DayCategory.allCases.compactMap { cat in
            let sec = seconds(for: cat)
            guard sec >= 1 else { return nil }
            return (cat, sec, (sec / totalSeconds) * 100.0)
        }
        .sorted { $0.seconds > $1.seconds }
    }

    public var sortedApps: [AppUsageRecord] {
        apps.values
            .filter { $0.seconds >= 2 }
            .sorted { $0.seconds > $1.seconds }
    }

    /// Meaningful visited contexts / read articles (filters out <4s transient Alt-Tab flashes when rich data exists).
    public var meaningfulContexts: [VisitedContextRecord] {
        let all = contexts.values.sorted { $0.seconds > $1.seconds }
        let filtered = all.filter { $0.seconds >= 6 }
        return filtered.isEmpty ? Array(all.prefix(25)) : Array(filtered.prefix(40))
    }

    /// Chronological recent stream ("куда только что заходил / что читал").
    public var recentContexts: [VisitedContextRecord] {
        let all = contexts.values.sorted { $0.lastVisitedAt > $1.lastVisitedAt }
        let filtered = all.filter { $0.seconds >= 4 }
        return filtered.isEmpty ? Array(all.prefix(20)) : Array(filtered.prefix(30))
    }
}

public enum DayDurationFormatter {
    public static func compact(_ seconds: Double) -> String {
        let s = max(0, Int(round(seconds)))
        if s < 60 {
            return "\(max(1, s)) сек"
        }
        let mins = s / 60
        if mins < 60 {
            return "\(mins) мин"
        }
        let h = mins / 60
        let m = mins % 60
        return m == 0 ? "\(h) ч" : "\(h) ч \(m) м"
    }

    public static func hero(_ seconds: Double) -> String {
        let s = max(0, Int(round(seconds)))
        if s < 60 { return "\(s) сек" }
        let mins = s / 60
        if mins < 60 { return "\(mins) мин" }
        let h = mins / 60
        let m = mins % 60
        return m == 0 ? "\(h) ч" : "\(h) ч \(m) мин"
    }
}

// MARK: - Clipboard, Breadcrumb & Radar Models

public struct ClipboardInsight: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case cleanURL
        case timestamp
        case jwt
        case base64
        case hexColor
    }

    public let kind: Kind
    public let badge: String
    public let title: String
    public let subtitle: String
    public let outputValue: String
    public let openURL: URL?
}

public struct ClipboardEntry: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let text: String
    public let preview: String
    public let sourceApp: String
    public let capturedAt: Date
}

public enum RadarSignalKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case model
    case tool
    case release
    case event
    case diff

    public var id: String { rawValue }

    public var badgeLabel: String {
        switch self {
        case .model: return "МОДЕЛЬ"
        case .tool: return "ТУЛЗА"
        case .release: return "РЕЛИЗ"
        case .event: return "СОБЫТИЕ"
        case .diff: return "DIFF"
        }
    }

    public var hexColor: String {
        switch self {
        case .model: return "#E8AB4F"
        case .tool: return "#6BAEF5"
        case .release: return "#5CC79E"
        case .event: return "#A68AF0"
        case .diff: return "#ED707A"
        }
    }

    public var rgb: (Double, Double, Double) {
        switch self {
        case .model: return (0.910, 0.671, 0.310)
        case .tool: return (0.420, 0.682, 0.961)
        case .release: return (0.361, 0.780, 0.620)
        case .event: return (0.651, 0.541, 0.941)
        case .diff: return (0.929, 0.439, 0.478)
        }
    }

    public var fallbackSymbol: String {
        switch self {
        case .model: return "cube.transparent.fill"
        case .tool: return "wrench.and.screwdriver.fill"
        case .release: return "shippingbox.fill"
        case .event: return "bolt.fill"
        case .diff: return "bolt.badge.clock.fill"
        }
    }
}

public enum RadarFilterTab: String, CaseIterable, Identifiable, Sendable {
    case all
    case models
    case tools
    case events

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return "Все"
        case .models: return "Модели"
        case .tools: return "Тулзы"
        case .events: return "События"
        }
    }

    public func matches(_ kind: RadarSignalKind) -> Bool {
        switch self {
        case .all: return true
        case .models: return kind == .model
        case .tools: return kind == .tool || kind == .release
        case .events: return kind == .event || kind == .diff
        }
    }
}

public struct RadarSource: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case huggingFaceTrending
        case githubReleases
        case hackerNews
        case telegramChannel
        case rss
        case pageDiff
    }

    public let id: String
    public var kind: Kind
    public var label: String
    public var target: String
    public var enabled: Bool
    public var lastHash: String?
    public var lastSnippet: String?
}

public struct RadarSignal: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public var kind: RadarSignalKind
    public let sourceLabel: String
    public let domain: String
    public var title: String
    public var summary: String
    public let metricBadge: String
    public let urlString: String
    public let publishedAt: Date
    public var impactScore: Int
    public let isDiffAlert: Bool
    public var savedToVault: Bool
}

public struct CuratedSignalEntry: Codable, Sendable {
    public let keep: Bool
    public let kindRaw: String
    public let ruTitle: String
    public let ruSummary: String
    public let score: Int
}

// MARK: - High-DPI Favicon Disk + RAM Cache (64px PNGs, Zero Duplicate Fetches)

public final class RadarFaviconCache: @unchecked Sendable {
    public static let shared = RadarFaviconCache()

    private let memCache = NSCache<NSString, NSImage>()
    private let lock = NSLock()
    private var inFlight = Set<String>()
    private var failedDomains = Set<String>()
    private let cacheDir: URL

    private init() {
        memCache.countLimit = 192
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/Block/favicons", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.cacheDir = dir
    }

    public static func cleanDomain(from urlString: String, fallback: String = "") -> String {
        if let u = URL(string: urlString), let h = u.host?.lowercased(), !h.isEmpty {
            return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
        }
        let f = fallback.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return f.hasPrefix("www.") ? String(f.dropFirst(4)) : f
    }

    private func diskURL(for domain: String) -> URL {
        let safe = domain.replacingOccurrences(of: #"[^a-zA-Z0-9._-]"#, with: "_", options: .regularExpression)
        return cacheDir.appendingPathComponent("\(safe).png")
    }

    public func cachedImage(for rawDomain: String) -> NSImage? {
        let domain = rawDomain.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !domain.isEmpty, domain.contains(".") else { return nil }
        let key = domain as NSString
        if let hit = memCache.object(forKey: key) {
            return hit
        }
        let fileURL = diskURL(for: domain)
        if let data = try? Data(contentsOf: fileURL),
           let img = NSImage(data: data),
           img.size.width >= 10 {
            memCache.setObject(img, forKey: key)
            return img
        }
        prefetchIfNeeded(domain: domain)
        return nil
    }

    public func cachedPNGData(for rawDomain: String) -> Data? {
        let domain = rawDomain.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !domain.isEmpty, domain.contains(".") else { return nil }
        let fileURL = diskURL(for: domain)
        if let data = try? Data(contentsOf: fileURL), !data.isEmpty {
            return data
        }
        prefetchIfNeeded(domain: domain)
        return nil
    }

    public func prefetchIfNeeded(domain: String) {
        let d = domain.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !d.isEmpty, d.contains(".") else { return }
        let fileURL = diskURL(for: d)
        if FileManager.default.fileExists(atPath: fileURL.path) { return }

        let shouldStart = lock.withLock { () -> Bool in
            if inFlight.contains(d) || failedDomains.contains(d) {
                return false
            }
            inFlight.insert(d)
            return true
        }
        guard shouldStart else { return }

        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            defer {
                self.lock.withLock {
                    _ = self.inFlight.remove(d)
                }
            }

            let encoded = d.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? d
            let endpoints = [
                "https://www.google.com/s2/favicons?domain=\(encoded)&sz=64",
                "https://icons.duckduckgo.com/ip3/\(encoded).ico"
            ]

            for ep in endpoints {
                guard let u = URL(string: ep) else { continue }
                var req = URLRequest(url: u)
                req.timeoutInterval = 6
                if let (data, resp) = try? await URLSession.shared.data(for: req),
                   let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                   data.count >= 120,
                   let img = NSImage(data: data),
                   img.size.width >= 10 {
                    try? data.write(to: fileURL, options: .atomic)
                    self.memCache.setObject(img, forKey: d as NSString)
                    await MainActor.run {
                        AmbientPulseEngine.shared.bumpFaviconVersion()
                    }
                    return
                }
            }

            self.lock.withLock {
                _ = self.failedDomains.insert(d)
            }
        }
    }
}

// MARK: - Smart Zero-Latency Clipboard Decoder (Pure Local, 0 Network)

public enum SmartClipboardDecoder {
    private static let trackingParams: Set<String> = [
        "utm_source", "utm_medium", "utm_campaign", "utm_term", "utm_content", "utm_id",
        "fbclid", "gclid", "dclid", "msclkid", "igshid", "yclid", "ysclid", "mc_cid",
        "mc_eid", "oly_enc_id", "oly_anon_id", "_hsenc", "_hsmi", "vero_id", "mkt_tok",
        "ref_src", "ref_url", "spm", "si", "feature"
    ]

    public static func inspect(_ raw: String) -> ClipboardInsight? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.count <= 8192 else { return nil }

        if (s.hasPrefix("http://") || s.hasPrefix("https://")),
           !s.contains(where: { $0.isWhitespace }),
           var comps = URLComponents(string: s),
           let items = comps.queryItems, !items.isEmpty {
            let filtered = items.filter { !trackingParams.contains($0.name.lowercased()) && !$0.name.lowercased().hasPrefix("utm_") }
            if filtered.count < items.count {
                let removedCount = items.count - filtered.count
                comps.queryItems = filtered.isEmpty ? nil : filtered
                if let clean = comps.url?.absoluteString, clean != s {
                    return ClipboardInsight(
                        kind: .cleanURL,
                        badge: "Чистая ссылка",
                        title: clean,
                        subtitle: "Убрано трекеров: \(removedCount) · ↩ копировать",
                        outputValue: clean,
                        openURL: comps.url
                    )
                }
            }
        }

        if s.range(of: #"^\d{10}(\d{3})?$"#, options: .regularExpression) != nil,
           let val = Double(s) {
            let sec = s.count == 13 ? (val / 1000.0) : val
            if sec >= 978_307_200 && sec <= 4_102_444_800 {
                let date = Date(timeIntervalSince1970: sec)
                let df = DateFormatter()
                df.locale = Locale(identifier: "ru_RU")
                df.dateFormat = "d MMM yyyy, HH:mm:ss"
                let localStr = df.string(from: date)

                let utcDF = DateFormatter()
                utcDF.locale = Locale(identifier: "en_US_POSIX")
                utcDF.timeZone = TimeZone(secondsFromGMT: 0)
                utcDF.dateFormat = "yyyy-MM-dd HH:mm:ss 'UTC'"
                let utcStr = utcDF.string(from: date)

                let rel = relativeRussian(from: date)
                return ClipboardInsight(
                    kind: .timestamp,
                    badge: "Unix время",
                    title: "\(localStr) (\(rel))",
                    subtitle: "\(utcStr) · ↩ копировать",
                    outputValue: localStr,
                    openURL: nil
                )
            }
        }

        let parts = s.split(separator: ".")
        if parts.count == 3,
           s.hasPrefix("eyJ"),
           !s.contains(where: { $0.isWhitespace }),
           let payloadData = decodeBase64URL(String(parts[1])),
           let obj = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any] {
            var summaryBits: [String] = []
            if let sub = obj["sub"] { summaryBits.append("sub: \(sub)") }
            if let email = obj["email"] { summaryBits.append("\(email)") }
            if let role = obj["role"] { summaryBits.append("role: \(role)") }
            if let exp = obj["exp"] as? Double {
                let expDate = Date(timeIntervalSince1970: exp)
                let expired = expDate < Date()
                summaryBits.append(expired ? "истек \(relativeRussian(from: expDate))" : "жив (\(relativeRussian(from: expDate)))")
            }
            let prettyData = (try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])) ?? payloadData
            let pretty = String(data: prettyData, encoding: .utf8) ?? ""
            let title = summaryBits.isEmpty ? "JWT Payload (\(obj.keys.count) полей)" : summaryBits.joined(separator: " · ")
            return ClipboardInsight(
                kind: .jwt,
                badge: "JWT декодер",
                title: title,
                subtitle: "Локальный разбор без сети · ↩ копировать JSON",
                outputValue: pretty,
                openURL: nil
            )
        }

        if s.range(of: #"^#[0-9a-fA-F]{6}$"#, options: .regularExpression) != nil {
            let hex = String(s.dropFirst())
            if let num = UInt32(hex, radix: 16) {
                let r = (num >> 16) & 0xFF
                let g = (num >> 8) & 0xFF
                let b = (num) & 0xFF
                let rgb = "rgb(\(r), \(g), \(b))"
                let swiftColor = String(format: "Color(red: %.3f, green: %.3f, blue: %.3f)", Double(r) / 255.0, Double(g) / 255.0, Double(b) / 255.0)
                return ClipboardInsight(
                    kind: .hexColor,
                    badge: s.uppercased(),
                    title: "\(rgb)  ·  \(swiftColor)",
                    subtitle: "Цвет из буфера · ↩ копировать RGB",
                    outputValue: rgb,
                    openURL: nil
                )
            }
        }

        if s.count >= 16 && s.count <= 2048 && s.count % 4 == 0,
           s.range(of: #"^[A-Za-z0-9+/]+={0,2}$"#, options: .regularExpression) != nil,
           let data = Data(base64Encoded: s),
           let decoded = String(data: data, encoding: .utf8) {
            let clean = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
            let printable = clean.unicodeScalars.allSatisfy { !$0.properties.isDefaultIgnorableCodePoint && ($0.value >= 32 || $0 == "\n" || $0 == "\t") }
            if printable && clean.count >= 4 && clean != s {
                let oneLine = clean.replacingOccurrences(of: "\n", with: " ")
                return ClipboardInsight(
                    kind: .base64,
                    badge: "Base64",
                    title: String(oneLine.prefix(90)),
                    subtitle: "Декодировано локально · ↩ копировать",
                    outputValue: clean,
                    openURL: nil
                )
            }
        }

        return nil
    }

    private static func decodeBase64URL(_ raw: String) -> Data? {
        var b64 = raw
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = b64.count % 4
        if rem > 0 {
            b64.append(String(repeating: "=", count: 4 - rem))
        }
        return Data(base64Encoded: b64)
    }

    public static func relativeRussian(from date: Date) -> String {
        let diff = Int(round(date.timeIntervalSinceNow))
        let absDiff = abs(diff)
        if absDiff < 45 { return "только что" }
        let mins = absDiff / 60
        if mins < 60 {
            return diff < 0 ? "\(mins) мин назад" : "через \(mins) мин"
        }
        let hours = mins / 60
        if hours < 24 {
            return diff < 0 ? "\(hours) ч назад" : "через \(hours) ч"
        }
        let days = hours / 24
        return diff < 0 ? "\(days) дн назад" : "через \(days) дн"
    }
}

// MARK: - Ambient Pulse & Day Telemetry Engine

@MainActor
public final class AmbientPulseEngine: ObservableObject {
    public static let shared = AmbientPulseEngine()

    @Published public private(set) var todayLedger: DayTelemetryLedger
    @Published public private(set) var availableDayKeys: [String] = []
    @Published public var selectedDayKey: String
    @Published public private(set) var selectedDayLedger: DayTelemetryLedger

    @Published public private(set) var liveNowApp: String = ""
    @Published public private(set) var liveNowContext: String = ""
    @Published public private(set) var liveNowCategory: DayCategory = .codeAgents
    @Published public private(set) var isUserIdleAFK: Bool = false

    @Published public private(set) var radarSignals: [RadarSignal] = []
    @Published public private(set) var radarSources: [RadarSource] = []
    @Published public var radarFilter: RadarFilterTab = .all
    @Published public private(set) var faviconVersion: Int = 0
    @Published public private(set) var clipboardHistory: [ClipboardEntry] = []
    @Published public private(set) var currentClipboardInsight: ClipboardInsight? = nil
    @Published public private(set) var currentClipboardPreview: String = ""
    @Published public private(set) var isRefreshingRadar: Bool = false
    @Published public private(set) var lastRadarUpdatedAt: Date? = nil

    private let storageDir: URL
    private let telemetryDir: URL
    private let radarFileURL: URL
    private let sourcesFileURL: URL
    private let curatedCacheFileURL: URL
    private let clipboardFileURL: URL

    private var lastTickAt: Date = Date()
    private var lastTelemetrySaveAt: Date = .distantPast
    private var activeContextKey: String = ""
    private var isScreenSleeping: Bool = false
    private var lastNonBlockApp: NSRunningApplication? = nil

    private var lastPasteboardChangeCount: Int = -1
    private var telemetryTimer: Timer?
    private var radarTimer: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []

    private static let excludedBundleIDs: Set<String> = [
        "com.bitwarden.desktop",
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.apple.keychainaccess",
        "com.apple.SecurityAgent",
        "com.apple.loginwindow"
    ]

    private static let browserBundleFragments: [String] = [
        "aside", "safari", "chrome", "chromium", "firefox", "yandex", "brave", "arc", "opera", "vivaldi", "zen"
    ]

    private static let browserWindowSuffixes: [String] = [
        " - Aside", " \u{2014} Aside", " · Aside",
        " - Google Chrome", " \u{2014} Google Chrome",
        " - Safari", " \u{2014} Safari",
        " - Mozilla Firefox", " \u{2014} Mozilla Firefox",
        " - Arc", " \u{2014} Arc",
        " - Brave", " \u{2014} Brave",
        " - Яндекс Браузер", " \u{2014} Яндекс Браузер"
    ]

    private static let concealedTypes: [NSPasteboard.PasteboardType] = [
        NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"),
        NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType"),
        NSPasteboard.PasteboardType("com.agilebits.onepassword")
    ]

    private init() {
        let appSupport = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Block", isDirectory: true)
        let telemDir = appSupport.appendingPathComponent("day_telemetry", isDirectory: true)
        try? FileManager.default.createDirectory(at: telemDir, withIntermediateDirectories: true)

        self.storageDir = appSupport
        self.telemetryDir = telemDir
        self.radarFileURL = appSupport.appendingPathComponent("radar_signals_v2.json")
        self.sourcesFileURL = appSupport.appendingPathComponent("radar_sources_v2.json")
        self.curatedCacheFileURL = appSupport.appendingPathComponent("radar_curated_v2.json")
        self.clipboardFileURL = appSupport.appendingPathComponent("clipboard_ring.json")

        let todayKey = Self.dateKey(for: Date())
        let loadedToday = Self.loadLedgerFromDisk(dateKey: todayKey, dir: telemDir) ?? .empty(dateKey: todayKey)
        self.todayLedger = loadedToday
        self.selectedDayKey = todayKey
        self.selectedDayLedger = loadedToday

        loadPersistedState()
        refreshAvailableDays()
        startObservers()
    }

    public static func dateKey(for date: Date) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        return df.string(from: date)
    }

    public func selectDay(_ key: String) {
        selectedDayKey = key
        if key == todayLedger.dateKey {
            selectedDayLedger = todayLedger
        } else if let loaded = Self.loadLedgerFromDisk(dateKey: key, dir: telemetryDir) {
            selectedDayLedger = loaded
        } else {
            selectedDayLedger = .empty(dateKey: key)
        }
    }

    public func displayLabel(forDayKey key: String) -> String {
        let today = Self.dateKey(for: Date())
        if key == today { return "Сегодня" }
        if let yest = Calendar.current.date(byAdding: .day, value: -1, to: Date()),
           key == Self.dateKey(for: yest) {
            return "Вчера"
        }
        let inDF = DateFormatter()
        inDF.locale = Locale(identifier: "en_US_POSIX")
        inDF.dateFormat = "yyyy-MM-dd"
        if let d = inDF.date(from: key) {
            let outDF = DateFormatter()
            outDF.locale = Locale(identifier: "ru_RU")
            outDF.dateFormat = "d MMM"
            return outDF.string(from: d)
        }
        return key
    }

    private func refreshAvailableDays() {
        let today = Self.dateKey(for: Date())
        var keys = Set<String>([today])
        if let files = try? FileManager.default.contentsOfDirectory(at: telemetryDir, includingPropertiesForKeys: nil) {
            for f in files where f.pathExtension == "json" {
                let stem = f.deletingPathExtension().lastPathComponent
                if stem.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil {
                    keys.insert(stem)
                }
            }
        }
        availableDayKeys = keys.sorted(by: >)
    }

    private static func loadLedgerFromDisk(dateKey: String, dir: URL) -> DayTelemetryLedger? {
        let url = dir.appendingPathComponent("\(dateKey).json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(DayTelemetryLedger.self, from: data)
    }

    public func flushTelemetryToDisk() {
        let url = telemetryDir.appendingPathComponent("\(todayLedger.dateKey).json")
        if let data = try? JSONEncoder().encode(todayLedger) {
            try? data.write(to: url, options: .atomic)
            lastTelemetrySaveAt = Date()
        }
    }

    public func bumpFaviconVersion() {
        faviconVersion &+= 1
    }

    public var filteredRadarSignals: [RadarSignal] {
        radarSignals.filter { radarFilter.matches($0.kind) }
    }

    private static func defaultSources() -> [RadarSource] {
        [
            RadarSource(id: "hf.trending", kind: .huggingFaceTrending, label: "Hugging Face", target: "trending", enabled: true, lastHash: nil, lastSnippet: nil),
            RadarSource(id: "gh.claude_code", kind: .githubReleases, label: "Claude Code", target: "anthropics/claude-code", enabled: true, lastHash: nil, lastSnippet: nil),
            RadarSource(id: "gh.codex", kind: .githubReleases, label: "Codex CLI", target: "openai/codex", enabled: true, lastHash: nil, lastSnippet: nil),
            RadarSource(id: "gh.llama_cpp", kind: .githubReleases, label: "llama.cpp", target: "ggml-org/llama.cpp", enabled: true, lastHash: nil, lastSnippet: nil),
            RadarSource(id: "gh.ollama", kind: .githubReleases, label: "Ollama", target: "ollama/ollama", enabled: true, lastHash: nil, lastSnippet: nil),
            RadarSource(id: "gh.mlx_lm", kind: .githubReleases, label: "MLX LM", target: "ml-explore/mlx-lm", enabled: true, lastHash: nil, lastSnippet: nil),
            RadarSource(id: "gh.uv", kind: .githubReleases, label: "uv", target: "astral-sh/uv", enabled: true, lastHash: nil, lastSnippet: nil),
            RadarSource(id: "gh.remotion", kind: .githubReleases, label: "Remotion", target: "remotion-dev/remotion", enabled: true, lastHash: nil, lastSnippet: nil),
            RadarSource(id: "hn.builders", kind: .hackerNews, label: "HN", target: "front_page", enabled: true, lastHash: nil, lastSnippet: nil),
            RadarSource(id: "rss.simonw", kind: .rss, label: "Simon Willison", target: "https://simonwillison.net/atom/everything/", enabled: true, lastHash: nil, lastSnippet: nil)
        ]
    }

    private func loadPersistedState() {
        let dec = JSONDecoder()
        if let data = try? Data(contentsOf: sourcesFileURL),
           let loaded = try? dec.decode([RadarSource].self, from: data),
           !loaded.isEmpty {
            self.radarSources = loaded
        } else {
            // Migrate any user-added Telegram / pageDiff / custom RSS sources from v1 while dropping corporate PR feeds
            var base = Self.defaultSources()
            let legacyURL = storageDir.appendingPathComponent("radar_sources.json")
            if let oldData = try? Data(contentsOf: legacyURL),
               let oldList = try? dec.decode([RadarSource].self, from: oldData) {
                for old in oldList where old.kind == .telegramChannel || old.kind == .pageDiff ||
                    (old.kind == .rss && !old.target.contains("openai.com/news") && !old.target.contains("simonwillison.net")) {
                    if !base.contains(where: { $0.target.lowercased() == old.target.lowercased() }) {
                        base.insert(old, at: 0)
                    }
                }
            }
            self.radarSources = base
            saveSources()
        }

        if let data = try? Data(contentsOf: radarFileURL),
           let loaded = try? dec.decode([RadarSignal].self, from: data) {
            self.radarSignals = loaded
            for sig in loaded.prefix(16) {
                RadarFaviconCache.shared.prefetchIfNeeded(domain: sig.domain)
            }
        }

        for coreDomain in ["google.com", "ya.ru", "youtube.com", "github.com", "huggingface.co", "news.ycombinator.com", "simonwillison.net"] {
            RadarFaviconCache.shared.prefetchIfNeeded(domain: coreDomain)
        }

        if let data = try? Data(contentsOf: clipboardFileURL),
           let loaded = try? dec.decode([ClipboardEntry].self, from: data) {
            self.clipboardHistory = loaded
        }
    }

    private func saveSources() {
        if let data = try? JSONEncoder().encode(radarSources) {
            try? data.write(to: sourcesFileURL, options: .atomic)
        }
    }

    private func saveSignals() {
        if let data = try? JSONEncoder().encode(Array(radarSignals.prefix(40))) {
            try? data.write(to: radarFileURL, options: .atomic)
        }
    }

    private func saveClipboard() {
        if let data = try? JSONEncoder().encode(Array(clipboardHistory.prefix(35))) {
            try? data.write(to: clipboardFileURL, options: .atomic)
        }
    }

    private func startObservers() {
        let nc = NSWorkspace.shared.notificationCenter

        workspaceObservers.append(nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let app, app.bundleIdentifier != Bundle.main.bundleIdentifier {
                    self.lastNonBlockApp = app
                }
                self.tickActiveContext()
            }
        })

        workspaceObservers.append(nc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isScreenSleeping = true
                self?.flushTelemetryToDisk()
            }
        })

        workspaceObservers.append(nc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isScreenSleeping = false
                self?.lastTickAt = Date()
            }
        })

        workspaceObservers.append(NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.flushTelemetryToDisk()
            }
        })

        if let front = NSWorkspace.shared.frontmostApplication,
           front.bundleIdentifier != Bundle.main.bundleIdentifier {
            lastNonBlockApp = front
        }

        // Coalesced 2.0s heartbeat for precision Day % + Context + Clipboard integer counter check (~0.01% CPU)
        lastTickAt = Date()
        tickActiveContext()
        syncClipboardNow()
        let timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.tickActiveContext()
                self.syncClipboardNow()
            }
        }
        timer.tolerance = 0.4
        telemetryTimer = timer

        if radarSignals.isEmpty {
            refreshRadarNow()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { [weak self] in
                self?.refreshRadarIfStale(maxAge: 1800)
            }
        }
        radarTimer = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshRadarIfStale(maxAge: 1700)
            }
        }
    }

    // MARK: - Core Day % & Context Heartbeat

    private func tickActiveContext() {
        let now = Date()
        let dt = min(5.0, max(0.2, now.timeIntervalSince(lastTickAt)))
        lastTickAt = now

        // Midnight rollover check
        let currentKey = Self.dateKey(for: now)
        if currentKey != todayLedger.dateKey {
            flushTelemetryToDisk()
            let wasViewingToday = (selectedDayKey == todayLedger.dateKey)
            todayLedger = Self.loadLedgerFromDisk(dateKey: currentKey, dir: telemetryDir) ?? .empty(dateKey: currentKey)
            refreshAvailableDays()
            if wasViewingToday {
                selectedDayKey = currentKey
                selectedDayLedger = todayLedger
            }
        }

        guard !isScreenSleeping, !Self.isSessionLocked() else {
            isUserIdleAFK = true
            return
        }

        guard var targetApp = NSWorkspace.shared.frontmostApplication else { return }
        // When Block's transient Command Bar is open over another app, keep attributing to the underlying work app
        // unless Block's own main window is explicitly key & main.
        if targetApp.bundleIdentifier == Bundle.main.bundleIdentifier {
            let mainWinActive = NSApp.windows.contains { $0.isVisible && $0.canBecomeMain && $0.isKeyWindow }
            if !mainWinActive, let underlying = lastNonBlockApp, !underlying.isTerminated {
                targetApp = underlying
            }
        }

        guard let bundleID = targetApp.bundleIdentifier,
              !Self.excludedBundleIDs.contains(bundleID) else {
            return
        }

        let appName = targetApp.localizedName ?? bundleID
        let appPath = targetApp.bundleURL?.path
        let pid = targetApp.processIdentifier

        let inspect = Self.inspectWindowContext(pid: pid, bundleID: bundleID, appName: appName)
        if inspect.isPrivate {
            return
        }

        let category = Self.classifyContext(
            bundleID: bundleID,
            appName: appName,
            windowTitle: inspect.cleanTitle,
            domain: inspect.domain
        )

        let hidIdle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        let idleLimit: Double = (category == .calls || category == .media) ? 1800.0 : 180.0
        if hidIdle > idleLimit {
            isUserIdleAFK = true
            return
        }
        isUserIdleAFK = false

        // Live HUD status
        liveNowApp = appName
        liveNowContext = inspect.cleanTitle.isEmpty ? (inspect.domain.isEmpty ? appName : inspect.domain) : inspect.cleanTitle
        liveNowCategory = category

        // 1) Total & Category seconds
        todayLedger.totalSeconds += dt
        todayLedger.categorySeconds[category.rawValue, default: 0] += dt

        // 2) 48 Half-hour timeline slot
        let comps = Calendar.current.dateComponents([.hour, .minute], from: now)
        let slotIdx = min(47, max(0, (comps.hour ?? 0) * 2 + ((comps.minute ?? 0) >= 30 ? 1 : 0)))
        if todayLedger.slots.count == 48 {
            todayLedger.slots[slotIdx][category.rawValue, default: 0] += dt
        }

        // 3) Per-App usage record
        var appRec = todayLedger.apps[bundleID] ?? AppUsageRecord(
            bundleID: bundleID,
            appName: appName,
            appPath: appPath,
            seconds: 0,
            categorySeconds: [:],
            lastActiveAt: now
        )
        appRec.appName = appName
        if appPath != nil { appRec.appPath = appPath }
        appRec.seconds += dt
        appRec.categorySeconds[category.rawValue, default: 0] += dt
        appRec.lastActiveAt = now
        todayLedger.apps[bundleID] = appRec

        // 4) Per-Context / Read Page / Window record ("куда заходил · что читал · что делал")
        let displayTitle = inspect.cleanTitle.isEmpty
            ? (inspect.domain.isEmpty ? appName : inspect.domain)
            : inspect.cleanTitle
        let normalizedKeySource = "\(bundleID)|\(inspect.domain.lowercased())|\(displayTitle.lowercased().prefix(90))"
        let ctxID = Self.shortHash(normalizedKeySource)
        let isNewTransition = (activeContextKey != ctxID)
        activeContextKey = ctxID

        var ctxRec = todayLedger.contexts[ctxID] ?? VisitedContextRecord(
            id: ctxID,
            title: displayTitle,
            domain: inspect.domain,
            urlString: inspect.sanitizedURL,
            appName: appName,
            bundleID: bundleID,
            appPath: appPath,
            category: category,
            seconds: 0,
            visits: 0,
            firstVisitedAt: now,
            lastVisitedAt: now
        )
        ctxRec.title = displayTitle
        if !inspect.domain.isEmpty { ctxRec.domain = inspect.domain }
        if let u = inspect.sanitizedURL { ctxRec.urlString = u }
        ctxRec.category = category
        ctxRec.seconds += dt
        ctxRec.lastVisitedAt = now
        if isNewTransition || ctxRec.visits == 0 {
            ctxRec.visits += 1
        }
        todayLedger.contexts[ctxID] = ctxRec

        // Keep max 160 contexts per day (pruning shortest <3s noise if exceeded)
        if todayLedger.contexts.count > 180 {
            let keep = todayLedger.contexts.values
                .sorted { $0.seconds > $1.seconds }
                .prefix(140)
            todayLedger.contexts = Dictionary(uniqueKeysWithValues: keep.map { ($0.id, $0) })
        }

        if selectedDayKey == todayLedger.dateKey {
            selectedDayLedger = todayLedger
        }

        if now.timeIntervalSince(lastTelemetrySaveAt) >= 20.0 {
            flushTelemetryToDisk()
        }
    }

    private static func isSessionLocked() -> Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        if let locked = dict["CGSSessionScreenIsLocked"] as? Bool, locked { return true }
        return false
    }

    private struct WindowInspection {
        let cleanTitle: String
        let sanitizedURL: String?
        let domain: String
        let isPrivate: Bool
    }

    /// Bounded (<0.4ms) pure AXUIElement window title + browser URL/domain extractor (zero AppleScript / zero TCC prompts).
    private static func inspectWindowContext(pid: pid_t, bundleID: String, appName: String) -> WindowInspection {
        guard AXIsProcessTrusted() else {
            return WindowInspection(cleanTitle: appName, sanitizedURL: nil, domain: "", isPrivate: false)
        }

        let appElem = AXUIElementCreateApplication(pid)
        var winRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElem, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
              let winObj = winRef else {
            return WindowInspection(cleanTitle: appName, sanitizedURL: nil, domain: "", isPrivate: false)
        }
        let win = winObj as! AXUIElement

        var rawTitle = ""
        var titleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &titleRef) == .success,
           let t = titleRef as? String {
            rawTitle = t.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let lowerTitle = rawTitle.lowercased()
        if lowerTitle.contains("incognito") || lowerTitle.contains("инкогнито") ||
           lowerTitle.contains("private browsing") || lowerTitle.contains("частный доступ") {
            return WindowInspection(cleanTitle: "", sanitizedURL: nil, domain: "", isPrivate: true)
        }

        var cleanTitle = rawTitle
        for suffix in browserWindowSuffixes where cleanTitle.hasSuffix(suffix) {
            cleanTitle = String(cleanTitle.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Check AXDocument first (works instantly in Safari, Preview, Xcode, Pages, etc.)
        var rawURL: String? = nil
        var docRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(win, kAXDocumentAttribute as CFString, &docRef) == .success {
            if let docStr = docRef as? String, !docStr.isEmpty {
                rawURL = docStr
            } else if let docURL = docRef as? URL {
                rawURL = docURL.absoluteString
            }
        }

        // For browsers without AXDocument on window, run a strictly bounded shallow BFS (max 42 nodes, depth <= 5)
        // to locate AXWebArea's AXURL or toolbar address bar value.
        let lowerBundle = bundleID.lowercased()
        let isBrowser = browserBundleFragments.contains { lowerBundle.contains($0) || appName.lowercased().contains($0) }
        if rawURL == nil && isBrowser {
            rawURL = findBrowserURLBounded(root: win, maxNodes: 42, maxDepth: 5)
        }

        let (sanitized, domain) = sanitizeURLAndDomain(rawURL: rawURL, fallbackTitle: cleanTitle, isBrowser: isBrowser)
        return WindowInspection(cleanTitle: cleanTitle, sanitizedURL: sanitized, domain: domain, isPrivate: false)
    }

    private static func findBrowserURLBounded(root: AXUIElement, maxNodes: Int, maxDepth: Int) -> String? {
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var visited = 0
        var toolbarCandidate: String? = nil

        while !queue.isEmpty && visited < maxNodes {
            let (elem, depth) = queue.removeFirst()
            visited += 1

            var roleRef: CFTypeRef?
            let role = (AXUIElementCopyAttributeValue(elem, kAXRoleAttribute as CFString, &roleRef) == .success)
                ? (roleRef as? String ?? "")
                : ""

            // AXWebArea often carries AXURL directly
            if role == "AXWebArea" {
                var urlRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(elem, "AXURL" as CFString, &urlRef) == .success {
                    if let u = urlRef as? URL { return u.absoluteString }
                    if let s = urlRef as? String, !s.isEmpty { return s }
                }
            }

            // Address bar text field inside browser chrome
            if (role == "AXTextField" || role == "AXComboBox" || role == "AXStaticText"), toolbarCandidate == nil {
                var valRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(elem, kAXValueAttribute as CFString, &valRef) == .success,
                   let val = valRef as? String {
                    let v = val.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !v.isEmpty && !v.contains(" ") && v.count <= 512 {
                        if v.hasPrefix("http://") || v.hasPrefix("https://") {
                            toolbarCandidate = v
                        } else if v.range(of: #"^[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}(/.*)?$"#, options: .regularExpression) != nil {
                            toolbarCandidate = "https://\(v)"
                        }
                    }
                }
            }

            guard depth < maxDepth else { continue }
            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(elem, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement] {
                for child in children.prefix(10) {
                    queue.append((child, depth + 1))
                }
            }
        }
        return toolbarCandidate
    }

    /// Strips query params & fragments so tokens/keys never touch disk, and extracts clean domain.
    private static func sanitizeURLAndDomain(rawURL: String?, fallbackTitle: String, isBrowser: Bool) -> (String?, String) {
        if let rawURL, !rawURL.isEmpty {
            if rawURL.hasPrefix("file://"), let u = URL(string: rawURL) {
                return (nil, u.lastPathComponent)
            }
            if var comps = URLComponents(string: rawURL),
               let scheme = comps.scheme?.lowercased(),
               (scheme == "http" || scheme == "https"),
               let host = comps.host?.lowercased() {
                let cleanHost = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
                comps.query = nil
                comps.fragment = nil
                comps.user = nil
                comps.password = nil
                return (comps.url?.absoluteString, cleanHost)
            }
        }

        // Infer well-known domains from browser tab titles when custom browser skin hides AXURL
        if isBrowser {
            let t = fallbackTitle.lowercased()
            let knownTitleDomains: [(String, String)] = [
                ("github", "github.com"),
                ("youtube", "youtube.com"),
                ("hacker news", "news.ycombinator.com"),
                ("habr", "habr.com"),
                ("хабр", "habr.com"),
                ("google docs", "docs.google.com"),
                ("google таблицы", "sheets.google.com"),
                ("google sheets", "sheets.google.com"),
                ("figma", "figma.com"),
                ("amocrm", "amocrm.ru"),
                ("basecamp", "basecamp.com"),
                ("huggingface", "huggingface.co"),
                ("hugging face", "huggingface.co"),
                ("claude", "claude.ai"),
                ("chatgpt", "chatgpt.com"),
                ("perplexity", "perplexity.ai"),
                ("substack", "substack.com"),
                ("arxiv", "arxiv.org"),
                ("reddit", "reddit.com"),
                ("threads", "threads.net"),
                ("localhost", "localhost")
            ]
            for (needle, dom) in knownTitleDomains where t.contains(needle) {
                return (nil, dom)
            }
        }
        return (nil, "")
    }

    public static func classifyContext(
        bundleID: String,
        appName: String,
        windowTitle: String,
        domain: String
    ) -> DayCategory {
        let b = bundleID.lowercased()
        let a = appName.lowercased()
        let t = windowTitle.lowercased()
        let d = domain.lowercased()

        // 1) Calls & Video Meetings
        if b.contains("zoom") || b.contains("telemost") || b.contains("facetime") || b.contains("teams") ||
           d.contains("meet.google.") || d.contains("zoom.us") || d.contains("telemost") ||
           t.contains("google meet") || t.contains("телемост") || t.contains("zoom meeting") {
            return .calls
        }

        // 2) Comms (Chats & Email)
        if b.contains("telegram") || b.contains("slack") || b.contains("apple.mail") || b.contains("mobilesms") ||
           b.contains("whatsapp") || b.contains("discord") || b.contains("mimestream") || b.contains("spark") ||
           d == "t.me" || d.contains("telegram.org") || d.contains("slack.com") || d.contains("mail.google.com") {
            return .comms
        }

        // 3) Code & AI Agents
        let codeApps = ["antigravity", "codex", "claude", "terminal", "iterm", "warp", "ghostty", "cursor", "vscode", "dt.xcode", "docker", "tableplus", "orbstack", "zed"]
        if codeApps.contains(where: { b.contains($0) || a.contains($0) }) {
            return .codeAgents
        }
        let codeDomains = ["github.com", "gitlab.com", "localhost", "127.0.0.1", "cloudflare.com", "coolify", "npmjs.com", "crates.io", "pkg.go.dev", "developer.apple.com", "stackoverflow.com", "console.cloud.google.com", "platform.openai.com"]
        if codeDomains.contains(where: { d.contains($0) }) || t.contains("pull request") || t.contains(" localhost") {
            return .codeAgents
        }

        // 4) Business, Deals, Docs, Finance & Ops
        let bizApps = ["ticktick", "basecamp", "notion", "linear", "excel", "numbers", "pages", "keynote", "microsoft.word", "powerpoint", "1c", "obsidian", "alexkornev.block"]
        if bizApps.contains(where: { b.contains($0) || a.contains($0) }) {
            return .business
        }
        let bizSignals = ["amocrm", "basecamp", "docs.google.com", "sheets.google.com", "drive.google.com", "stripe.com", "figma.com", "miro.com", "calendar.google.com", "медиаплан", "p&l", "договор", "таблиц"]
        if bizSignals.contains(where: { d.contains($0) || t.contains($0) }) {
            return .business
        }

        // 5) Media, Video & Social Feeds
        let mediaApps = ["spotify", "apple.music", "sonos", "vlc", "iina", "quicktime", "finalcut", "capcut"]
        if mediaApps.contains(where: { b.contains($0) || a.contains($0) }) {
            return .media
        }
        let mediaDomains = ["youtube.com", "youtu.be", "twitch.tv", "netflix.com", "kinopoisk.ru", "x.com", "twitter.com", "threads.net", "instagram.com"]
        if mediaDomains.contains(where: { d.contains($0) }) || t.contains("youtube") {
            return .media
        }

        // 6) Reading, Research & Browsers / PDFs
        let isBrowser = browserBundleFragments.contains { b.contains($0) || a.contains($0) }
        if isBrowser || b.contains("preview") || b.contains("books") || b.contains("skim") || b.contains("pdf") {
            return .reading
        }

        return .business
    }

    private static func shortHash(_ s: String) -> String {
        let digest = SHA256.hash(data: Data(s.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Executive summary string fed into `Tab` -> Ask AI when the user asks "На что ушел день?".
    public func buildDayTelemetrySummaryForAI(ledger: DayTelemetryLedger? = nil) -> String {
        let l = ledger ?? todayLedger
        guard l.totalSeconds >= 5 else {
            return "Трекинг дня только запущен (накоплено меньше минуты)."
        }
        var lines: [String] = []
        lines.append("Дата: \(l.dateKey), активное время за экраном: \(DayDurationFormatter.hero(l.totalSeconds)), глубокий фокус: \(l.deepFocusPercent)%.")
        let cats = l.sortedCategories.map { "\($0.category.title): \(Int(round($0.percent)))% (\(DayDurationFormatter.compact($0.seconds)))" }
        lines.append("Разбивка по контекстам: " + cats.joined(separator: ", ") + ".")
        let topApps = l.sortedApps.prefix(7).map { rec -> String in
            let pct = Int(round((rec.seconds / max(1, l.totalSeconds)) * 100))
            return "\(rec.appName) \(pct)% (\(DayDurationFormatter.compact(rec.seconds)))"
        }
        if !topApps.isEmpty {
            lines.append("Топ приложений: " + topApps.joined(separator: ", ") + ".")
        }
        let topCtx = l.meaningfulContexts.prefix(10).map { c -> String in
            let wherePart = c.domain.isEmpty ? c.appName : "\(c.domain) (\(c.appName))"
            return "«\(c.title)» [\(wherePart)] - \(DayDurationFormatter.compact(c.seconds))"
        }
        if !topCtx.isEmpty {
            lines.append("Куда заходил и что читал: " + topCtx.joined(separator: "; ") + ".")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Search Visited Contexts ("вчера", "сегодня", domain, page title, app)

    public func searchVisitedContexts(_ query: String, limit: Int = 5) -> [VisitedContextRecord] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var targetLedger = todayLedger
        if q.contains("вчера"),
           let yest = Calendar.current.date(byAdding: .day, value: -1, to: Date()),
           let loaded = Self.loadLedgerFromDisk(dateKey: Self.dateKey(for: yest), dir: telemetryDir) {
            targetLedger = loaded
        }
        let tokens = q
            .replacingOccurrences(of: "вчера", with: "")
            .replacingOccurrences(of: "сегодня", with: "")
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)

        let pool = targetLedger.meaningfulContexts
        if tokens.isEmpty { return Array(pool.prefix(limit)) }
        return pool.filter { rec in
            let hay = "\(rec.title) \(rec.domain) \(rec.appName) \(rec.category.title)".lowercased()
            return tokens.allSatisfy { hay.contains($0) }
        }
        .prefix(limit)
        .map { $0 }
    }

    // MARK: - Clipboard Watcher

    public func syncClipboardNow() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastPasteboardChangeCount else { return }
        lastPasteboardChangeCount = pb.changeCount

        if let types = pb.types, types.contains(where: { Self.concealedTypes.contains($0) }) {
            currentClipboardInsight = nil
            currentClipboardPreview = ""
            return
        }
        if let frontBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
           Self.excludedBundleIDs.contains(frontBundle) {
            return
        }

        guard let raw = pb.string(forType: .string) else {
            currentClipboardInsight = nil
            currentClipboardPreview = ""
            return
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            currentClipboardInsight = nil
            currentClipboardPreview = ""
            return
        }

        currentClipboardInsight = SmartClipboardDecoder.inspect(trimmed)
        let oneLine = trimmed
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        currentClipboardPreview = String(oneLine.prefix(84))

        let cappedText = String(trimmed.prefix(4000))
        if clipboardHistory.first?.text != cappedText {
            clipboardHistory.removeAll { $0.text == cappedText }
            let appName = NSWorkspace.shared.frontmostApplication?.localizedName ?? "macOS"
            let entry = ClipboardEntry(
                id: UUID().uuidString,
                text: cappedText,
                preview: String(oneLine.prefix(110)),
                sourceApp: appName == "Block" ? "macOS" : appName,
                capturedAt: Date()
            )
            clipboardHistory.insert(entry, at: 0)
            if clipboardHistory.count > 35 {
                clipboardHistory = Array(clipboardHistory.prefix(35))
            }
            saveClipboard()
        }
    }

    // MARK: - Dynamic Radar Source Management & Background Fetcher

    public func tryAddSourceFromCommand(_ rawInput: String) -> String? {
        let s = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = s.lowercased()

        if s.hasPrefix("@") && !s.contains(" ") && s.count >= 4 {
            let slug = String(s.dropFirst())
            return registerSource(kind: .telegramChannel, label: "TG · @\(slug)", target: slug)
        }
        if let range = s.range(of: #"^https?://t\.me/(?:s/)?([A-Za-z0-9_]{4,})/?$"#, options: .regularExpression) {
            let urlStr = String(s[range])
            let slug = urlStr.trimmingCharacters(in: CharacterSet(charactersIn: "/")).components(separatedBy: "/").last ?? ""
            if !slug.isEmpty && slug != "s" {
                return registerSource(kind: .telegramChannel, label: "TG · @\(slug)", target: slug)
            }
        }

        for prefix in ["следи ", "следить ", "радар ", "watch "] {
            if lower.hasPrefix(prefix) {
                let rest = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if rest.hasPrefix("http://") || rest.hasPrefix("https://"), let u = URL(string: rest) {
                    let host = (u.host ?? rest).replacingOccurrences(of: "www.", with: "")
                    return registerSource(kind: .pageDiff, label: "Diff · \(host)", target: rest)
                }
                if rest.hasPrefix("@") && rest.count >= 4 {
                    let slug = String(rest.dropFirst())
                    return registerSource(kind: .telegramChannel, label: "TG · @\(slug)", target: slug)
                }
            }
        }

        // GitHub repo releases shorthand: "gh owner/repo" or "https://github.com/owner/repo/releases"
        if lower.hasPrefix("gh ") && s.dropFirst(3).contains("/") && !s.dropFirst(3).contains(" ") {
            let repo = String(s.dropFirst(3)).trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            let shortName = repo.split(separator: "/").last.map(String.init) ?? repo
            return registerSource(kind: .githubReleases, label: shortName, target: repo)
        }
        if let repoMatch = Self.firstRegexCapture(#"^https?://github\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)/releases/?$"#, in: s) {
            let shortName = repoMatch.split(separator: "/").last.map(String.init) ?? repoMatch
            return registerSource(kind: .githubReleases, label: shortName, target: repoMatch)
        }

        if lower.hasPrefix("rss ") {
            let rest = String(s.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
            if let u = URL(string: rest), (rest.hasPrefix("http://") || rest.hasPrefix("https://")) {
                let host = (u.host ?? "RSS").replacingOccurrences(of: "www.", with: "")
                return registerSource(kind: .rss, label: host, target: rest)
            }
        }
        if (lower.hasPrefix("http://") || lower.hasPrefix("https://")) && !s.contains(" "),
           (lower.hasSuffix(".xml") || lower.hasSuffix("/rss") || lower.hasSuffix("/feed") || lower.contains("/atom")),
           let u = URL(string: s) {
            let host = (u.host ?? "RSS").replacingOccurrences(of: "www.", with: "")
            return registerSource(kind: .rss, label: host, target: s)
        }

        return nil
    }

    private func registerSource(kind: RadarSource.Kind, label: String, target: String) -> String {
        if radarSources.contains(where: { $0.kind == kind && $0.target.lowercased() == target.lowercased() }) {
            refreshRadarNow()
            return "Уже на радаре · \(label)"
        }
        let src = RadarSource(
            id: "\(kind.rawValue).\(UUID().uuidString.prefix(8))",
            kind: kind,
            label: label,
            target: target,
            enabled: true,
            lastHash: nil,
            lastSnippet: nil
        )
        radarSources.insert(src, at: 0)
        saveSources()
        refreshRadarNow()
        return "Добавлено на радар · \(label)"
    }

    public func markSignalSaved(id: String) {
        if let idx = radarSignals.firstIndex(where: { $0.id == id }) {
            radarSignals[idx].savedToVault = true
            saveSignals()
        }
    }

    public func refreshRadarIfStale(maxAge: TimeInterval = 1800) {
        if let last = lastRadarUpdatedAt, Date().timeIntervalSince(last) < maxAge {
            return
        }
        refreshRadarNow()
    }

    public func refreshRadarNow() {
        guard !isRefreshingRadar else { return }
        isRefreshingRadar = true
        let sourcesSnapshot = radarSources.filter { $0.enabled }
        let existingSavedIDs = Set(radarSignals.filter { $0.savedToVault }.map { $0.id })
        let cacheURL = curatedCacheFileURL

        Task.detached(priority: .utility) { [weak self] in
            var collected: [RadarSignal] = []
            var updatedSources = sourcesSnapshot

            for i in 0..<updatedSources.count {
                let src = updatedSources[i]
                switch src.kind {
                case .huggingFaceTrending:
                    collected.append(contentsOf: await Self.fetchHuggingFaceTrending())
                case .githubReleases:
                    collected.append(contentsOf: await Self.fetchGitHubReleases(repo: src.target, label: src.label))
                case .hackerNews:
                    collected.append(contentsOf: await Self.fetchHackerNews(label: src.label))
                case .telegramChannel:
                    collected.append(contentsOf: await Self.fetchTelegramPublicChannel(slug: src.target, label: src.label))
                case .rss:
                    collected.append(contentsOf: await Self.fetchRSS(urlString: src.target, label: src.label))
                case .pageDiff:
                    if let (diffSignal, newHash, newSnippet) = await Self.checkPageDiff(source: src) {
                        updatedSources[i].lastHash = newHash
                        updatedSources[i].lastSnippet = newSnippet
                        if let diffSignal { collected.append(diffSignal) }
                    }
                }
            }

            // Hard deterministic anti-PR / anti-manifesto filter + deduplication
            var seen = Set<String>()
            var candidates: [RadarSignal] = []
            for var item in collected {
                if !item.isDiffAlert && Self.isCorporatePROrEssayNoise(title: item.title, summary: item.summary, url: item.urlString) {
                    continue
                }
                let key = item.urlString.isEmpty ? item.title.lowercased() : item.urlString.lowercased()
                if seen.insert(key).inserted {
                    if existingSavedIDs.contains(item.id) { item.savedToVault = true }
                    candidates.append(item)
                }
            }

            let curated = Self.rankAndFilterSignalsLocally(candidates: candidates)
            let _ = cacheURL

            let finalSignals = Array(curated.prefix(28))
            let finalUpdatedSources = updatedSources

            for sig in finalSignals.prefix(18) {
                RadarFaviconCache.shared.prefetchIfNeeded(domain: sig.domain)
            }

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isRefreshingRadar = false
                if !finalSignals.isEmpty {
                    self.radarSignals = finalSignals
                    self.lastRadarUpdatedAt = Date()
                    self.saveSignals()
                }
                for upd in finalUpdatedSources where upd.kind == .pageDiff {
                    if let idx = self.radarSources.firstIndex(where: { $0.id == upd.id }) {
                        self.radarSources[idx].lastHash = upd.lastHash
                        self.radarSources[idx].lastSnippet = upd.lastSnippet
                    }
                }
                self.saveSources()
            }
        }
    }

    // MARK: - Deterministic Anti-PR & Anti-Essay Filter

    nonisolated private static let noisePatterns: [String] = [
        "joint statement", "statement from", "statement on", "dario amodei", "amodei",
        "machines of loving grace", "safety framework", "responsible scaling", "preparedness framework",
        "board of directors", "system card", "governance", "ai safety institute", "policy paper",
        "white house", "senate", "congress", "regulation", "executive order", "copyright lawsuit",
        "sued by", "sues ", "lawsuit", "election", "obituary", "passes away", "died at", "manifesto",
        "why i left", "why i quit", "alignment forum", "ethics of ai", "partnership with",
        "pelican riding a bicycle", "weeknotes", "open letter", "antitrust", "ftc ", "doj ",
        "eu ai act", "subpoena", "tariff", "biography", "memoir",
        "ask hn:", "tell hn:", "who is hiring", "who wants to be hired", "burned out", "burnout",
        "chat control", "the eu ", "european union", "surveillance", "layoff", "laid off"
    ]

    nonisolated private static func isCorporatePROrEssayNoise(title: String, summary: String, url: String) -> Bool {
        let hay = "\(title) \(summary) \(url)".lowercased()
        for pat in noisePatterns where hay.contains(pat) {
            return true
        }
        return false
    }

    // MARK: - 100% Local Deterministic Signal Scorer & Diversity Ranker (Zero AI Dependency)

    nonisolated private static func rankAndFilterSignalsLocally(candidates: [RadarSignal]) -> [RadarSignal] {
        guard !candidates.isEmpty else { return [] }

        let modelKeywords = [
            "qwen", "deepseek", "llama", "gemma", "mistral", "flux", "whisper", "gigaam",
            "parakeet", "claude", "gpt-", "o3", "o4", "gemini", "weights", "open-weight",
            "moe", "vlm", "asr", "tts", "gguf", "mlx", "onnx", "safetensors", "huggingface"
        ]
        let toolKeywords = [
            "show hn", "launch hn", "release", "released", "v1.", "v2.", "v3.", "v0.",
            "cli", "sdk", "mcp", "open source", "open-source", "github", "agent", "ide",
            "compiler", "runtime", "postgres", "sqlite", "wasm", "webassembly", "macos",
            "apple silicon", "terminal", "browser", "framework", "benchmark"
        ]

        var scored: [RadarSignal] = []
        for var sig in candidates {
            if sig.isDiffAlert {
                sig.impactScore = 10
                scored.append(sig)
                continue
            }

            let hay = "\(sig.title) \(sig.summary) \(sig.domain)".lowercased()
            var bonus = 0
            let hasModelSignal = modelKeywords.contains { hay.contains($0) }
            let hasToolSignal = toolKeywords.contains { hay.contains($0) }

            if hasModelSignal {
                bonus += 2
                if sig.kind == .event { sig.kind = .model }
            }
            if hasToolSignal {
                bonus += 2
                if sig.kind == .event && !hasModelSignal { sig.kind = .tool }
            }

            // Require real substance for generic HN/RSS articles that aren't models, releases, tools, or major product launches
            let launchDomains: Set<String> = ["blog.google", "deepmind.google", "github.com", "huggingface.co", "arxiv.org", "apple.com", "machinelearning.apple.com", "developers.cloudflare.com", "blog.cloudflare.com"]
            if sig.sourceLabel == "HN" && !hasModelSignal && !hasToolSignal && !launchDomains.contains(sig.domain) {
                continue
            }
            if sig.sourceLabel == "Simon Willison" && !hasModelSignal && !hasToolSignal {
                continue
            }

            sig.title = sanitizeTypography(sig.title)
            sig.summary = sanitizeTypography(sig.summary)
            sig.impactScore = min(10, sig.impactScore + bonus)
            scored.append(sig)
        }

        // Sort by impact & recency, then interleave so top 8 shows a lively mix of Models, Releases, Tools & Events
        let sorted = scored.sorted { a, b in
            if a.isDiffAlert != b.isDiffAlert { return a.isDiffAlert && !b.isDiffAlert }
            if a.impactScore != b.impactScore { return a.impactScore > b.impactScore }
            return a.publishedAt > b.publishedAt
        }

        var buckets: [RadarSignalKind: [RadarSignal]] = [:]
        for item in sorted {
            buckets[item.kind, default: []].append(item)
        }
        let order: [RadarSignalKind] = [.diff, .model, .release, .tool, .event]
        var interleaved: [RadarSignal] = []
        var addedAny = true
        while addedAny {
            addedAny = false
            for k in order {
                if var list = buckets[k], !list.isEmpty {
                    interleaved.append(list.removeFirst())
                    buckets[k] = list
                    addedAny = true
                }
            }
        }
        return interleaved
    }

    nonisolated private static func sanitizeTypography(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{0451}", with: "е")
            .replacingOccurrences(of: "\u{0401}", with: "Е")
            .replacingOccurrences(of: "\u{2014}", with: " - ")
            .replacingOccurrences(of: "\u{2013}", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - High-Signal Source Fetchers (HF Trending Models, GitHub Releases, Builder HN, TG, RSS)

    nonisolated private static func fetchHuggingFaceTrending() async -> [RadarSignal] {
        guard let url = URL(string: "https://huggingface.co/api/models?sort=trendingScore&limit=14") else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }

        let mirrorOrgs: Set<String> = ["unsloth", "bartowski", "mlx-community", "atomicchat", "lmstudio-community", "mradermacher", "ggml-org", "ista-daslab", "redhatai", "NousResearch".lowercased()]
        let quantRegex = #"-(?:gguf|gsq|awq|gptq|4bit|8bit|fp8|fp4|int4|int8|mlx|bnb|exl2|nvfp4|uncensored|instruct-gguf).*$"#

        // Prioritize canonical non-quant repos & higher-star models before quant mirrors
        let prioritized = arr.sorted { a, b in
            let idA = ((a["id"] as? String) ?? "").lowercased()
            let idB = ((b["id"] as? String) ?? "").lowercased()
            let isQuantA = idA.range(of: quantRegex, options: .regularExpression) != nil || mirrorOrgs.contains(idA.split(separator: "/").first.map(String.init) ?? "")
            let isQuantB = idB.range(of: quantRegex, options: .regularExpression) != nil || mirrorOrgs.contains(idB.split(separator: "/").first.map(String.init) ?? "")
            if isQuantA != isQuantB { return !isQuantA }
            let likesA = (a["likes"] as? Int) ?? 0
            let likesB = (b["likes"] as? Int) ?? 0
            return likesA > likesB
        }

        var seenStems = Set<String>()
        var out: [RadarSignal] = []

        for item in prioritized {
            guard let modelID = item["id"] as? String, modelID.contains("/") else { continue }
            let parts = modelID.split(separator: "/", maxSplits: 1).map(String.init)
            var stem = parts[1].lowercased()
            stem = stem.replacingOccurrences(of: quantRegex, with: "", options: .regularExpression)
            if !seenStems.insert(stem).inserted { continue }

            let likes = (item["likes"] as? Int) ?? 0
            let downloads = (item["downloads"] as? Int) ?? 0
            guard likes >= 40 else { continue }

            let pipe = (item["pipeline_tag"] as? String) ?? "model"
            let pipeRu: String = {
                switch pipe {
                case "text-generation": return "LLM"
                case "image-text-to-text": return "Multimodal VLM"
                case "automatic-speech-recognition": return "ASR Речь"
                case "text-to-speech", "audio-to-audio": return "Аудио / TTS"
                case "text-to-image": return "Генерация картинок"
                case "text-to-video", "image-to-video": return "Видео-модель"
                default: return pipe
                }
            }()

            let likesStr = likes >= 1000 ? String(format: "%.1fk ★", Double(likes) / 1000.0) : "\(likes) ★"
            let dlStr = downloads >= 1000 ? String(format: "%.0fk скач.", Double(downloads) / 1000.0) : ""
            let meta = [pipeRu, dlStr].filter { !$0.isEmpty }.joined(separator: " · ")

            out.append(RadarSignal(
                id: "hf.\(modelID)",
                kind: .model,
                sourceLabel: "Hugging Face",
                domain: "huggingface.co",
                title: modelID,
                summary: meta,
                metricBadge: likesStr,
                urlString: "https://huggingface.co/\(modelID)",
                publishedAt: Date(),
                impactScore: likes >= 1500 ? 9 : 8,
                isDiffAlert: false,
                savedToVault: false
            ))
            if out.count >= 4 { break }
        }
        return out
    }

    nonisolated private static func fetchGitHubReleases(repo: String, label: String) async -> [RadarSignal] {
        let cleanRepo = repo.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard cleanRepo.contains("/"),
              let url = URL(string: "https://github.com/\(cleanRepo)/releases.atom") else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let xml = String(data: data, encoding: .utf8) else { return [] }

        let entries = xml.components(separatedBy: "<entry>")
        var out: [RadarSignal] = []
        let isoFmt = ISO8601DateFormatter()

        for chunk in entries.dropFirst().prefix(8) {
            guard let rawTitle = firstRegexCapture(#"<title[^>]*>([\s\S]*?)</title>"#, in: chunk) else { continue }
            let versionTitle = stripHTML(rawTitle)
            guard !versionTitle.isEmpty else { continue }

            // Skip alpha/beta/nightly/canary pre-release noise to surface real stable drops
            let lowerV = versionTitle.lowercased()
            if lowerV.contains("alpha") || lowerV.contains("beta") || lowerV.contains("nightly") || lowerV.contains("canary") || lowerV.contains("-dev") || lowerV.contains("-rc") {
                continue
            }

            var pubDate = Date()
            if let updatedStr = firstRegexCapture(#"<updated>([^<]+)</updated>"#, in: chunk),
               let d = isoFmt.date(from: updatedStr.trimmingCharacters(in: .whitespacesAndNewlines)) {
                pubDate = d
            }
            // Only keep fresh releases from the last 10 days!
            if Date().timeIntervalSince(pubDate) > 10 * 86_400 {
                continue
            }

            let link = firstRegexCapture(#"<link[^>]*href="([^"]+)"#, in: chunk) ?? "https://github.com/\(cleanRepo)/releases"
            let contentRaw = firstRegexCapture(#"<content[^>]*>([\s\S]*?)</content>"#, in: chunk) ?? ""
            let notes = String(stripHTML(contentRaw).prefix(160))

            let fullTitle = versionTitle.lowercased().contains(label.lowercased())
                ? versionTitle
                : "\(label) \(versionTitle)"

            out.append(RadarSignal(
                id: "gh.\(cleanRepo).\(versionTitle)",
                kind: .release,
                sourceLabel: "GitHub",
                domain: "github.com",
                title: fullTitle,
                summary: notes.isEmpty ? "Новый релиз \(cleanRepo)" : notes,
                metricBadge: SmartClipboardDecoder.relativeRussian(from: pubDate),
                urlString: link,
                publishedAt: pubDate,
                impactScore: 8,
                isDiffAlert: false,
                savedToVault: false
            ))
            if out.count >= 1 { break } // Max 1 latest fresh release per watched repo
        }
        return out
    }

    nonisolated private static func fetchHackerNews(label: String) async -> [RadarSignal] {
        guard let url = URL(string: "https://hn.algolia.com/api/v1/search?tags=front_page&numericFilters=points>75&hitsPerPage=16") else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hits = json["hits"] as? [[String: Any]] else { return [] }

        var out: [RadarSignal] = []
        for h in hits {
            guard let rawTitle = h["title"] as? String, !rawTitle.isEmpty else { continue }
            let title = decodeHTMLEntities(rawTitle)
            let objID = (h["objectID"] as? String) ?? UUID().uuidString
            let link = (h["url"] as? String) ?? "https://news.ycombinator.com/item?id=\(objID)"
            if isCorporatePROrEssayNoise(title: title, summary: "", url: link) { continue }

            let points = (h["points"] as? Int) ?? 0
            let comments = (h["num_comments"] as? Int) ?? 0
            let ts = (h["created_at_i"] as? Double).map { Date(timeIntervalSince1970: $0) } ?? Date()
            let targetDomain = RadarFaviconCache.cleanDomain(from: link, fallback: "news.ycombinator.com")

            let inferredKind: RadarSignalKind = {
                let low = title.lowercased()
                if low.hasPrefix("show hn") || low.contains("cli") || low.contains("open-source") || low.contains("sdk") || targetDomain == "github.com" {
                    return .tool
                }
                if low.contains("llm") || low.contains("model") || low.contains("qwen") || low.contains("llama") || low.contains("whisper") || targetDomain == "huggingface.co" {
                    return .model
                }
                return .event
            }()

            out.append(RadarSignal(
                id: "hn.\(objID)",
                kind: inferredKind,
                sourceLabel: label,
                domain: targetDomain,
                title: title,
                summary: "\(targetDomain) · \(comments) комм",
                metricBadge: "\(points) pts",
                urlString: link,
                publishedAt: ts,
                impactScore: points >= 300 ? 8 : 7,
                isDiffAlert: false,
                savedToVault: false
            ))
            if out.count >= 8 { break }
        }
        return out
    }

    nonisolated private static func fetchTelegramPublicChannel(slug: String, label: String) async -> [RadarSignal] {
        let cleanSlug = slug.trimmingCharacters(in: CharacterSet(charactersIn: "@/ "))
        guard !cleanSlug.isEmpty,
              let url = URL(string: "https://t.me/s/\(cleanSlug)") else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let html = String(data: data, encoding: .utf8) else { return [] }

        let blocks = html.components(separatedBy: "tgme_widget_message_wrap")
        var out: [RadarSignal] = []
        for block in blocks.dropFirst().suffix(5).reversed() {
            var postURL = "https://t.me/\(cleanSlug)"
            if let postMatch = firstRegexCapture(#"data-post="([^"]+)""#, in: block) {
                postURL = "https://t.me/\(postMatch)"
            }
            guard let textHTML = firstRegexCapture(#"<div class="tgme_widget_message_text[^"]*"[^>]*>([\s\S]*?)</div>"#, in: block) else {
                continue
            }
            let plain = stripHTML(textHTML)
            guard plain.count >= 12 else { continue }
            let lines = plain.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let firstLine = lines.first ?? plain
            let title = String(firstLine.prefix(92))
            let rest = lines.dropFirst().joined(separator: " ")
            let summary = String((rest.isEmpty ? plain.dropFirst(min(plain.count, 92)) : Substring(rest)).prefix(110))

            var pubDate = Date()
            if let iso = firstRegexCapture(#"datetime="([^"]+)""#, in: block) {
                let isoFmt = ISO8601DateFormatter()
                if let parsed = isoFmt.date(from: iso) { pubDate = parsed }
            }

            out.append(RadarSignal(
                id: "tg.\(postURL)",
                kind: .event,
                sourceLabel: label,
                domain: "t.me",
                title: title,
                summary: summary.trimmingCharacters(in: .whitespacesAndNewlines),
                metricBadge: "@\(cleanSlug)",
                urlString: postURL,
                publishedAt: pubDate,
                impactScore: 8,
                isDiffAlert: false,
                savedToVault: false
            ))
        }
        return out
    }

    nonisolated private static func fetchRSS(urlString: String, label: String) async -> [RadarSignal] {
        guard let url = URL(string: urlString) else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let xml = String(data: data, encoding: .utf8) else { return [] }

        let isAtom = xml.contains("<entry")
        let tag = isAtom ? "entry" : "item"
        let chunks = xml.components(separatedBy: "<\(tag)")
        var out: [RadarSignal] = []

        for chunk in chunks.dropFirst().prefix(5) {
            guard let rawTitle = firstRegexCapture(#"<title[^>]*>([\s\S]*?)</title>"#, in: chunk) else { continue }
            let title = stripHTML(rawTitle)
            guard !title.isEmpty else { continue }
            if title.hasPrefix("Quoting ") || title.lowercased().hasPrefix("links for ") { continue }

            var link = ""
            if isAtom {
                link = firstRegexCapture(#"<link[^>]*href="([^"]+)"#, in: chunk) ?? ""
            } else {
                link = stripHTML(firstRegexCapture(#"<link[^>]*>([\s\S]*?)</link>"#, in: chunk) ?? "")
            }
            if isCorporatePROrEssayNoise(title: title, summary: "", url: link) { continue }

            let descRaw = firstRegexCapture(#"<(?:summary|description)[^>]*>([\s\S]*?)</(?:summary|description)>"#, in: chunk) ?? ""
            let summary = String(stripHTML(descRaw).prefix(120))
            let dom = RadarFaviconCache.cleanDomain(from: link, fallback: url.host ?? "rss")

            out.append(RadarSignal(
                id: "rss.\(link.isEmpty ? title : link)",
                kind: .tool,
                sourceLabel: label,
                domain: dom,
                title: String(title.prefix(96)),
                summary: summary,
                metricBadge: dom,
                urlString: link,
                publishedAt: Date(),
                impactScore: 7,
                isDiffAlert: false,
                savedToVault: false
            ))
        }
        return out
    }

    nonisolated private static func checkPageDiff(source: RadarSource) async -> (RadarSignal?, String, String)? {
        guard let url = URL(string: source.target) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let html = String(data: data, encoding: .utf8) else { return nil }

        let noScripts = html
            .replacingOccurrences(of: #"<script[\s\S]*?</script>"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"<style[\s\S]*?</style>"#, with: " ", options: .regularExpression)
        let plain = stripHTML(noScripts)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        guard plain.count >= 20 else { return nil }

        let capped = String(plain.prefix(24_000))
        let digest = SHA256.hash(data: Data(capped.utf8)).compactMap { String(format: "%02x", $0) }.joined()
        let snippet = String(capped.prefix(140))
        let dom = RadarFaviconCache.cleanDomain(from: source.target)

        if let prevHash = source.lastHash, prevHash != digest {
            let sig = RadarSignal(
                id: "diff.\(source.id).\(digest.prefix(8))",
                kind: .diff,
                sourceLabel: source.label,
                domain: dom,
                title: "Изменилась страница · \(source.label.replacingOccurrences(of: "Diff · ", with: ""))",
                summary: snippet,
                metricBadge: "DIFF",
                urlString: source.target,
                publishedAt: Date(),
                impactScore: 10,
                isDiffAlert: true,
                savedToVault: false
            )
            return (sig, digest, snippet)
        }
        return (nil, digest, snippet)
    }

    nonisolated private static func firstRegexCapture(_ pattern: String, in text: String) -> String? {
        guard let rx = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = text as NSString
        guard let m = rx.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges >= 2 else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    nonisolated private static func stripHTML(_ html: String) -> String {
        let withBreaks = html
            .replacingOccurrences(of: "<![CDATA[", with: "")
            .replacingOccurrences(of: "]]>", with: "")
            .replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
        return decodeHTMLEntities(withBreaks)
            .split(whereSeparator: { $0 == " " || $0 == "\t" })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated private static func decodeHTMLEntities(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }
}
