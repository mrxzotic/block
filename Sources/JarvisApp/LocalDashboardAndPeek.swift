import AppKit
import Darwin
import Foundation
import JarvisCore
import SwiftUI

// MARK: - Loopback-Only New Tab Dashboard Server (http://127.0.0.1:47777, <2ms, 0 Firewall Prompts)

public final class LocalDashboardServer: @unchecked Sendable {
    public static let port: UInt16 = 47777
    public static let dashboardURL = URL(string: "http://127.0.0.1:47777")!

    private let sessionToken: String
    private let acceptQueue = DispatchQueue(label: "dev.block.local-dashboard", qos: .utility)
    private let clientQueue = DispatchQueue(label: "dev.block.local-dashboard-clients", qos: .userInitiated, attributes: .concurrent)
    private var listenFD: Int32 = -1
    private let stateLock = NSLock()
    private var running = false
    private weak var vm: IslandViewModel?

    public init(viewModel: IslandViewModel) {
        self.vm = viewModel
        var randomBytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, randomBytes.count, &randomBytes)
        self.sessionToken = randomBytes.map { String(format: "%02x", $0) }.joined()
    }

    public func start() {
        stateLock.lock()
        if running {
            stateLock.unlock()
            return
        }
        running = true
        stateLock.unlock()

        acceptQueue.async { [weak self] in
            self?.runAcceptLoop()
        }
    }

    public func stop() {
        stateLock.lock()
        running = false
        let fd = listenFD
        listenFD = -1
        stateLock.unlock()
        if fd >= 0 {
            Darwin.close(fd)
        }
    }

    private func isRunning() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return running
    }

    private func runAcceptLoop() {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return }

        var yes: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = Self.port.bigEndian
        // Strictly bind 127.0.0.1 loopback ONLY (unreachable from LAN, zero macOS firewall popup!)
        addr.sin_addr = in_addr(s_addr: UInt32(0x7F00_0001).bigEndian)

        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRes == 0, Darwin.listen(fd, 16) == 0 else {
            Darwin.close(fd)
            return
        }

        stateLock.lock()
        if !running {
            stateLock.unlock()
            Darwin.close(fd)
            return
        }
        listenFD = fd
        stateLock.unlock()

        while isRunning() {
            var clientAddr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.accept(fd, sa, &len)
                }
            }
            if clientFD < 0 {
                if !isRunning() { break }
                continue
            }
            clientQueue.async { [weak self] in
                self?.handleClient(fd: clientFD)
            }
        }
    }

    private func handleClient(fd: Int32) {
        defer { Darwin.close(fd) }
        var yes: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))

        var tv = timeval(tv_sec: 2, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var buf = [UInt8](repeating: 0, count: 16_384)
        let n = Darwin.read(fd, &buf, buf.count)
        guard n > 0, let reqText = String(bytes: buf[0..<n], encoding: .utf8) else { return }

        let lines = reqText.components(separatedBy: "\r\n")
        guard let reqLine = lines.first else { return }
        let reqParts = reqLine.split(separator: " ")
        guard reqParts.count >= 2 else { return }
        let method = String(reqParts[0]).uppercased()
        let rawTarget = String(reqParts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if line.isEmpty { break }
            if let colon = line.firstIndex(of: ":") {
                let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[k] = v
            }
        }

        let urlComps = URLComponents(string: "http://127.0.0.1\(rawTarget)")
        let path = urlComps?.path ?? "/"

        // Serve root New Tab HTML
        if method == "GET" && (path == "/" || path == "/index.html") {
            let html = Self.dashboardHTML(csrfToken: sessionToken)
            sendResponse(fd: fd, status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(html.utf8))
            return
        }

        // Guard all /api/* routes with per-launch session token & origin validation (prevents cross-site snooping & CSRF)
        if path.hasPrefix("/api/") {
            if let origin = headers["origin"], origin != "http://127.0.0.1:\(Self.port)" {
                sendResponse(fd: fd, status: "403 Forbidden", contentType: "application/json", body: Data(#"{"error":"forbidden_origin"}"#.utf8))
                return
            }
            guard headers["x-block-token"] == sessionToken else {
                sendResponse(fd: fd, status: "403 Forbidden", contentType: "application/json", body: Data(#"{"error":"invalid_token"}"#.utf8))
                return
            }

            final class LockedBox<T>: @unchecked Sendable {
                private let lock = NSLock()
                private var val: T
                init(_ initial: T) { self.val = initial }
                func set(_ v: T) { lock.lock(); val = v; lock.unlock() }
                func get() -> T { lock.lock(); defer { lock.unlock() }; return val }
            }

            if method == "GET" && path == "/api/state" {
                let sem = DispatchSemaphore(value: 0)
                let box = LockedBox(Data("{}".utf8))
                Task { @MainActor [weak self] in
                    if let self {
                        box.set(self.buildStateJSON())
                    }
                    sem.signal()
                }
                _ = sem.wait(timeout: .now() + 2.0)
                sendResponse(fd: fd, status: "200 OK", contentType: "application/json; charset=utf-8", body: box.get())
                return
            }

            if method == "GET" && path == "/api/search" {
                let q = urlComps?.queryItems?.first(where: { $0.name == "q" })?.value ?? ""
                let sem = DispatchSemaphore(value: 0)
                let box = LockedBox(Data("[]".utf8))
                Task { @MainActor [weak self] in
                    if let self {
                        box.set(self.buildSearchJSON(query: q))
                    }
                    sem.signal()
                }
                _ = sem.wait(timeout: .now() + 2.0)
                sendResponse(fd: fd, status: "200 OK", contentType: "application/json; charset=utf-8", body: box.get())
                return
            }

            if method == "POST" && path == "/api/save-radar" {
                let sigID = urlComps?.queryItems?.first(where: { $0.name == "id" })?.value ?? ""
                let sem = DispatchSemaphore(value: 0)
                let box = LockedBox(false)
                Task { @MainActor [weak self] in
                    if let self, let vm = self.vm {
                        box.set(vm.saveRadarSignalToVault(id: sigID))
                    }
                    sem.signal()
                }
                _ = sem.wait(timeout: .now() + 2.0)
                let body = Data((box.get() ? #"{"ok":true}"# : #"{"ok":false}"#).utf8)
                sendResponse(fd: fd, status: "200 OK", contentType: "application/json", body: body)
                return
            }
        }

        sendResponse(fd: fd, status: "404 Not Found", contentType: "text/plain; charset=utf-8", body: Data("Not Found".utf8))
    }

    @MainActor
    private func buildStateJSON() -> Data {
        let pulse = AmbientPulseEngine.shared
        let ledger = pulse.todayLedger
        let fx = FXRatesStore.shared.currentSnapshot().ratesPerUSD

        let usdRub = fx["RUB"] ?? 92.0
        let eurRub = usdRub / max(0.01, fx["EUR"] ?? 0.92)
        let btcUsd = 1.0 / max(1e-9, fx["BTC"] ?? (1.0 / 95000.0))
        let tonUsd = 1.0 / max(1e-9, fx["TON"] ?? (1.0 / 4.8))

        let categories: [[String: Any]] = ledger.sortedCategories.map { item in
            [
                "id": item.category.rawValue,
                "title": item.category.title,
                "short": item.category.shortTitle,
                "color": item.category.hexColor,
                "seconds": Int(round(item.seconds)),
                "duration": DayDurationFormatter.compact(item.seconds),
                "percent": Int(round(item.percent))
            ]
        }

        let slots: [[String: Any]] = ledger.slots.enumerated().map { idx, dict in
            let total = dict.values.reduce(0, +)
            let domKey = dict.max(by: { $0.value < $1.value })?.key ?? ""
            let domCat = DayCategory(rawValue: domKey)
            return [
                "slot": idx,
                "seconds": Int(round(total)),
                "color": domCat?.hexColor ?? ""
            ]
        }

        let apps: [[String: Any]] = ledger.sortedApps.prefix(10).map { app in
            let pct = ledger.totalSeconds > 0 ? Int(round((app.seconds / ledger.totalSeconds) * 100.0)) : 0
            return [
                "name": app.appName,
                "seconds": Int(round(app.seconds)),
                "duration": DayDurationFormatter.compact(app.seconds),
                "percent": pct,
                "category": app.dominantCategory.shortTitle,
                "color": app.dominantCategory.hexColor
            ]
        }

        let contexts: [[String: Any]] = ledger.meaningfulContexts.prefix(12).map { ctx in
            let pct = ledger.totalSeconds > 0 ? Int(round((ctx.seconds / ledger.totalSeconds) * 100.0)) : 0
            return [
                "title": ctx.title,
                "where": ctx.domain.isEmpty ? ctx.appName : "\(ctx.domain) · \(ctx.appName)",
                "url": ctx.urlString ?? "",
                "duration": DayDurationFormatter.compact(ctx.seconds),
                "percent": pct,
                "color": ctx.category.hexColor,
                "category": ctx.category.shortTitle
            ]
        }

        let radar: [[String: Any]] = pulse.radarSignals.prefix(14).map { sig in
            [
                "id": sig.id,
                "kind": sig.kind.rawValue,
                "kindBadge": sig.kind.badgeLabel,
                "kindColor": sig.kind.hexColor,
                "domain": sig.domain,
                "source": sig.sourceLabel,
                "metric": sig.metricBadge,
                "title": sig.title,
                "summary": sig.summary,
                "url": sig.urlString,
                "isDiff": sig.isDiffAlert,
                "saved": sig.savedToVault
            ]
        }

        let payload: [String: Any] = [
            "totalDuration": DayDurationFormatter.hero(ledger.totalSeconds),
            "totalSeconds": Int(round(ledger.totalSeconds)),
            "deepFocusPercent": ledger.deepFocusPercent,
            "liveNowApp": pulse.liveNowApp,
            "liveNowContext": pulse.liveNowContext,
            "liveNowCategory": pulse.liveNowCategory.shortTitle,
            "liveNowColor": pulse.liveNowCategory.hexColor,
            "isAFK": pulse.isUserIdleAFK,
            "fx": [
                "usdRub": String(format: "%.1f ₽", usdRub),
                "eurRub": String(format: "%.1f ₽", eurRub),
                "btcUsd": String(format: "$%.0f", btcUsd),
                "tonUsd": String(format: "$%.2f", tonUsd)
            ],
            "categories": categories,
            "slots": slots,
            "apps": apps,
            "contexts": contexts,
            "radar": radar
        ]

        return (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
    }

    @MainActor
    private func buildSearchJSON(query: String) -> Data {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, let vm else { return Data("[]".utf8) }
        var results: [[String: Any]] = []

        if let calc = InstantCalculator.evaluate(q) {
            results.append([
                "kind": "Калькулятор",
                "title": "\(calc.inputLabel) = \(calc.outputDisplay)",
                "subtitle": calc.subtitle,
                "url": ""
            ])
        }

        let appHits = AppLauncherIndex.shared.search(query: q, limit: 3)
        for app in appHits {
            results.append([
                "kind": app.badge,
                "title": app.title,
                "subtitle": app.appPathForIcon ?? app.subtitle,
                "url": ""
            ])
        }

        let ctxHits = AmbientPulseEngine.shared.searchVisitedContexts(q, limit: 4)
        for c in ctxHits {
            results.append([
                "kind": "Активность · \(DayDurationFormatter.compact(c.seconds))",
                "title": c.title,
                "subtitle": c.domain.isEmpty ? c.appName : "\(c.domain) · \(c.appName)",
                "url": c.urlString ?? ""
            ])
        }

        let vaultHits = (try? vm.engine.search(q, limit: 5, kind: nil)) ?? []
        for h in vaultHits {
            results.append([
                "kind": "Block",
                "title": h.title.isEmpty ? "Заметка" : h.title,
                "subtitle": String(h.snippet.prefix(100)),
                "url": ""
            ])
        }

        return (try? JSONSerialization.data(withJSONObject: results)) ?? Data("[]".utf8)
    }

    private func sendResponse(fd: Int32, status: String, contentType: String, body: Data) {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        var packet = Data(header.utf8)
        packet.append(body)
        packet.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < packet.count {
                let w = Darwin.write(fd, base.advanced(by: sent), packet.count - sent)
                if w <= 0 { break }
                sent += w
            }
        }
    }

    private static func dashboardHTML(csrfToken: String) -> String {
        """
        <!doctype html>
        <html lang="ru">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Block</title>
        <style>
        :root {
          --bg: #0b0b0d;
          --card: #141417;
          --field: rgba(255,255,255,0.06);
          --border: rgba(255,255,255,0.09);
          --ink: #f3f3f5;
          --sec: #a1a1aa;
          --muted: #71717a;
        }
        @media (prefers-color-scheme: light) {
          :root {
            --bg: #f5f4f2;
            --card: #ffffff;
            --field: rgba(0,0,0,0.045);
            --border: rgba(0,0,0,0.09);
            --ink: #141417;
            --sec: #52525b;
            --muted: #8a8a93;
          }
        }
        * { box-sizing: border-box; margin: 0; padding: 0; }
        body {
          background: var(--bg);
          color: var(--ink);
          font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
          -webkit-font-smoothing: antialiased;
          padding: 36px 28px 56px;
        }
        .wrap { max-width: 1080px; margin: 0 auto; display: flex; flex-direction: column; gap: 20px; }
        .top { display: flex; align-items: center; justify-content: space-between; gap: 16px; }
        .brand { display: flex; align-items: center; gap: 11px; font-weight: 600; font-size: 15px; letter-spacing: -0.01em; }
        .fx { display: flex; gap: 14px; font-family: "SF Mono", ui-monospace, monospace; font-size: 12px; color: var(--sec); }
        .fx span b { color: var(--ink); font-weight: 500; }
        .omnibox-wrap { position: relative; }
        .omnibox {
          width: 100%; height: 50px; padding: 0 18px;
          background: var(--card); border: 1px solid var(--border); border-radius: 13px;
          color: var(--ink); font-size: 15px; outline: none;
          transition: border-color .15s;
        }
        .omnibox:focus { border-color: rgba(130,175,255,0.55); }
        .search-drop {
          margin-top: 6px; background: var(--card); border: 1px solid var(--border);
          border-radius: 12px; padding: 6px; display: none; flex-direction: column; gap: 2px;
        }
        .s-row {
          padding: 8px 10px; border-radius: 8px; display: flex; justify-content: space-between;
          align-items: center; gap: 12px; cursor: pointer; text-decoration: none; color: inherit;
        }
        .s-row:hover { background: var(--field); }
        .s-title { font-size: 13px; font-weight: 500; }
        .s-sub { font-size: 11.5px; color: var(--muted); margin-top: 2px; }
        .s-kind { font-family: "SF Mono", ui-monospace, monospace; font-size: 11px; color: var(--sec); white-space: nowrap; }
        .card {
          background: var(--card); border: 1px solid var(--border); border-radius: 14px; padding: 18px 20px;
        }
        .hero-head { display: flex; justify-content: space-between; align-items: baseline; margin-bottom: 14px; flex-wrap: wrap; gap: 10px; }
        .hero-stat { display: flex; align-items: baseline; gap: 12px; }
        .hero-time { font-size: 26px; font-weight: 600; letter-spacing: -0.02em; font-variant-numeric: tabular-nums; }
        .hero-focus { font-family: "SF Mono", ui-monospace, monospace; font-size: 12px; color: var(--sec); }
        .live-pill {
          display: inline-flex; align-items: center; gap: 7px; padding: 4px 10px;
          border-radius: 999px; background: var(--field); font-size: 12px; color: var(--sec); max-width: 420px;
        }
        .live-dot { width: 6px; height: 6px; border-radius: 50%; flex-shrink: 0; }
        .live-txt { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
        .stack-bar {
          display: flex; height: 12px; border-radius: 999px; overflow: hidden;
          background: var(--field); gap: 2px; margin-bottom: 14px;
        }
        .stack-seg { height: 100%; border-radius: 2px; transition: width .3s ease; min-width: 4px; }
        .cats { display: flex; flex-wrap: wrap; gap: 10px 18px; margin-bottom: 16px; }
        .cat-item { display: flex; align-items: center; gap: 7px; font-size: 12.5px; }
        .cat-dot { width: 8px; height: 8px; border-radius: 50%; }
        .cat-pct { font-family: "SF Mono", ui-monospace, monospace; font-weight: 600; }
        .cat-dur { font-family: "SF Mono", ui-monospace, monospace; font-size: 11.5px; color: var(--muted); }
        .slots { display: grid; grid-template-columns: repeat(48, 1fr); gap: 2px; height: 18px; align-items: end; }
        .slot { background: var(--field); border-radius: 2px; min-height: 3px; width: 100%; }
        .slot-labels { display: flex; justify-content: space-between; font-family: "SF Mono", ui-monospace, monospace; font-size: 10px; color: var(--muted); margin-top: 5px; }
        .grid { display: grid; grid-template-columns: 0.9fr 1.25fr 1.15fr; gap: 16px; }
        @media (max-width: 900px) { .grid { grid-template-columns: 1fr; } }
        .sec-h {
          font-family: "SF Mono", ui-monospace, monospace; font-size: 11px; text-transform: uppercase;
          letter-spacing: 0.07em; color: var(--muted); margin-bottom: 12px; display: flex; justify-content: space-between;
        }
        .list { display: flex; flex-direction: column; gap: 9px; }
        .app-row { display: flex; flex-direction: column; gap: 4px; }
        .app-top { display: flex; justify-content: space-between; font-size: 13px; }
        .app-meta { font-family: "SF Mono", ui-monospace, monospace; font-size: 11.5px; color: var(--sec); }
        .mini-track { height: 4px; background: var(--field); border-radius: 99px; overflow: hidden; }
        .mini-fill { height: 100%; border-radius: 99px; }
        .ctx-row {
          display: flex; justify-content: space-between; align-items: flex-start; gap: 10px;
          padding: 7px 8px; margin: 0 -8px; border-radius: 8px; text-decoration: none; color: inherit;
        }
        .ctx-row:hover { background: var(--field); }
        .ctx-main { min-width: 0; flex: 1; }
        .ctx-title { font-size: 13px; font-weight: 500; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
        .ctx-where { font-size: 11.5px; color: var(--muted); margin-top: 2px; display: flex; align-items: center; gap: 6px; }
        .ctx-dur { font-family: "SF Mono", ui-monospace, monospace; font-size: 11.5px; color: var(--sec); white-space: nowrap; }
        .rad-row { display: flex; justify-content: space-between; align-items: flex-start; gap: 10px; padding: 8px 0; border-bottom: 1px solid var(--border); }
        .rad-row:last-child { border-bottom: none; }
        .rad-fav {
          width: 22px; height: 22px; border-radius: 6px; background: rgba(255,255,255,0.92);
          display: flex; align-items: center; justify-content: center; flex-shrink: 0; margin-top: 2px;
          border: 1px solid rgba(0,0,0,0.08); overflow: hidden;
        }
        .rad-fav img { width: 15px; height: 15px; display: block; }
        .rad-a { text-decoration: none; color: inherit; flex: 1; min-width: 0; }
        .rad-meta { display: flex; align-items: center; gap: 6px; font-family: "SF Mono", ui-monospace, monospace; font-size: 10.5px; color: var(--muted); margin-bottom: 3px; flex-wrap: wrap; }
        .rad-badge { font-weight: 700; font-size: 9.5px; padding: 1px 5px; border-radius: 4px; letter-spacing: 0.04em; }
        .rad-t { font-size: 13px; font-weight: 500; line-height: 1.32; }
        .rad-sub { font-size: 11.5px; color: var(--muted); margin-top: 2px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
        .f-pills { display: flex; gap: 4px; }
        .f-pill {
          background: transparent; border: none; color: var(--muted); font-size: 10.5px;
          font-family: "SF Mono", ui-monospace, monospace; padding: 2px 7px; border-radius: 5px; cursor: pointer;
        }
        .f-pill.act { background: var(--field); color: var(--ink); font-weight: 600; }
        .save-btn {
          background: var(--field); border: none; color: var(--sec); border-radius: 6px;
          padding: 4px 8px; font-size: 11px; cursor: pointer; flex-shrink: 0;
        }
        .save-btn:hover { color: var(--ink); }
        </style>
        </head>
        <body>
        <div class="wrap">
          <div class="top">
            <div class="brand">
              <svg width="20" height="20" viewBox="0 0 24 24" fill="none">
                <polygon points="12,2.5 20.2,6.6 12,10.7 3.8,6.6" fill="currentColor" opacity="0.95"/>
                <polygon points="3,7.8 11.2,11.9 11.2,21.1 3,17" fill="currentColor" opacity="0.55"/>
                <polygon points="12.8,11.9 21,7.8 21,17 12.8,21.1" fill="currentColor" opacity="0.28"/>
              </svg>
              <span>Block</span>
            </div>
            <div class="fx" id="fx"></div>
          </div>

          <div class="omnibox-wrap">
            <input id="q" class="omnibox" placeholder="Поиск по Block, истории дня или веб (g / yt / gh / p + запрос)…" autofocus autocomplete="off">
            <div id="sdrop" class="search-drop"></div>
          </div>

          <div class="card">
            <div class="hero-head">
              <div class="hero-stat">
                <div class="hero-time" id="totalTime">0 мин</div>
                <div class="hero-focus" id="focusPct">Глубокий фокус 0%</div>
              </div>
              <div class="live-pill">
                <span class="live-dot" id="liveDot" style="background:#6BAEF5"></span>
                <span class="live-txt" id="liveTxt">Активно</span>
              </div>
            </div>
            <div class="stack-bar" id="stackBar"></div>
            <div class="cats" id="cats"></div>
            <div class="slots" id="slots"></div>
            <div class="slot-labels"><span>00:00</span><span>06:00</span><span>12:00</span><span>18:00</span><span>23:30</span></div>
          </div>

          <div class="grid">
            <div class="card">
              <div class="sec-h"><span>Приложения</span><span>% дня</span></div>
              <div class="list" id="apps"></div>
            </div>
            <div class="card">
              <div class="sec-h"><span>Куда заходил · Что читал</span><span>Время</span></div>
              <div class="list" id="contexts"></div>
            </div>
            <div class="card">
              <div class="sec-h">
                <span>Радар</span>
                <div class="f-pills" id="rfPills">
                  <button class="f-pill act" onclick="setRF('all',this)">Все</button>
                  <button class="f-pill" onclick="setRF('model',this)">Модели</button>
                  <button class="f-pill" onclick="setRF('tool',this)">Тулзы</button>
                  <button class="f-pill" onclick="setRF('event',this)">События</button>
                </div>
              </div>
              <div class="list" id="radar"></div>
            </div>
          </div>
        </div>
        <script>
        const TOKEN = "\(csrfToken)";
        let RADAR_FILTER = 'all';
        let LAST_RADAR = [];
        const esc = s => String(s || "").replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
        function setRF(f, btn) {
          RADAR_FILTER = f;
          document.querySelectorAll('.f-pill').forEach(b => b.classList.remove('act'));
          btn.classList.add('act');
          renderRadar();
        }
        function renderRadar() {
          const filtered = LAST_RADAR.filter(it => {
            if (RADAR_FILTER === 'all') return true;
            if (RADAR_FILTER === 'model') return it.kind === 'model';
            if (RADAR_FILTER === 'tool') return it.kind === 'tool' || it.kind === 'release';
            return it.kind === 'event' || it.kind === 'diff';
          }).slice(0, 9);
          document.getElementById('radar').innerHTML = filtered.map(it => {
            const dom = it.domain || 'news.ycombinator.com';
            const fav = `https://www.google.com/s2/favicons?domain=${encodeURIComponent(dom)}&sz=64`;
            const col = it.kindColor || '#6BAEF5';
            return `<div class="rad-row">
              <div class="rad-fav"><img src="${fav}" alt="" loading="lazy"></div>
              <a class="rad-a" href="${esc(it.url || '#')}">
                <div class="rad-meta">
                  <span class="rad-badge" style="color:${esc(col)};background:${esc(col)}22">${esc(it.kindBadge || 'СИГНАЛ')}</span>
                  <span>${esc(dom)}</span>
                  ${it.metric ? `<span>· ${esc(it.metric)}</span>` : ''}
                </div>
                <div class="rad-t">${esc(it.title)}</div>
                ${it.summary ? `<div class="rad-sub">${esc(it.summary)}</div>` : ''}
              </a>
              <button class="save-btn" onclick="saveSig('${esc(it.id)}', this)">${it.saved ? '✓' : '+'}</button>
            </div>`;
          }).join('') || '<div class="s-sub">Нет сигналов в выбранном фильтре</div>';
        }
        async function loadState() {
          if (document.hidden) return;
          try {
            const r = await fetch('/api/state', { headers: { 'X-Block-Token': TOKEN } });
            const s = await r.json();
            document.getElementById('totalTime').textContent = s.totalDuration || '0 мин';
            document.getElementById('focusPct').textContent = `Глубокий фокус ${s.deepFocusPercent || 0}%`;
            document.getElementById('liveDot').style.background = s.isAFK ? '#71717a' : (s.liveNowColor || '#6BAEF5');
            document.getElementById('liveTxt').textContent = s.isAFK ? 'Пауза (AFK)' : `${s.liveNowApp || 'macOS'} · ${s.liveNowContext || ''}`;
            if (s.fx) {
              document.getElementById('fx').innerHTML =
                `<span>USD <b>${esc(s.fx.usdRub)}</b></span><span>EUR <b>${esc(s.fx.eurRub)}</b></span><span>BTC <b>${esc(s.fx.btcUsd)}</b></span><span>TON <b>${esc(s.fx.tonUsd)}</b></span>`;
            }
            const cats = s.categories || [];
            document.getElementById('stackBar').innerHTML = cats.map(c =>
              `<div class="stack-seg" style="width:${Math.max(1.5, c.percent)}%;background:${esc(c.color)}"></div>`
            ).join('');
            document.getElementById('cats').innerHTML = cats.map(c =>
              `<div class="cat-item"><span class="cat-dot" style="background:${esc(c.color)}"></span><span>${esc(c.title)}</span><span class="cat-pct">${c.percent}%</span><span class="cat-dur">${esc(c.duration)}</span></div>`
            ).join('');
            const slots = s.slots || [];
            const maxSlot = Math.max(60, ...slots.map(x => x.seconds || 0));
            document.getElementById('slots').innerHTML = slots.map(x => {
              const h = x.seconds > 0 ? Math.max(22, Math.round((x.seconds / maxSlot) * 100)) : 16;
              const bg = x.seconds > 0 && x.color ? `background:${esc(x.color)};opacity:0.88` : '';
              return `<div class="slot" style="height:${h}%;${bg}"></div>`;
            }).join('');
            document.getElementById('apps').innerHTML = (s.apps || []).map(a =>
              `<div class="app-row"><div class="app-top"><span>${esc(a.name)}</span><span class="app-meta">${a.percent}% · ${esc(a.duration)}</span></div><div class="mini-track"><div class="mini-fill" style="width:${Math.max(2, a.percent)}%;background:${esc(a.color)}"></div></div></div>`
            ).join('') || '<div class="s-sub">Активность появится через пару секунд</div>';
            document.getElementById('contexts').innerHTML = (s.contexts || []).map(c => {
              const tag = c.url ? 'a' : 'div';
              const href = c.url ? `href="${esc(c.url)}"` : '';
              return `<${tag} ${href} class="ctx-row"><div class="ctx-main"><div class="ctx-title">${esc(c.title)}</div><div class="ctx-where"><span class="cat-dot" style="width:6px;height:6px;background:${esc(c.color)}"></span><span>${esc(c.where)}</span></div></div><div class="ctx-dur">${esc(c.duration)}</div></${tag}>`;
            }).join('') || '<div class="s-sub">Пока нет записей</div>';
            LAST_RADAR = s.radar || [];
            renderRadar();
          } catch (_) {}
        }
        async function saveSig(id, btn) {
          btn.textContent = '✓';
          await fetch('/api/save-radar?id=' + encodeURIComponent(id), { method: 'POST', headers: { 'X-Block-Token': TOKEN } });
        }
        const qInput = document.getElementById('q');
        const sdrop = document.getElementById('sdrop');
        let timer = null;
        qInput.addEventListener('input', () => {
          clearTimeout(timer);
          const v = qInput.value.trim();
          if (!v) { sdrop.style.display = 'none'; return; }
          timer = setTimeout(async () => {
            const r = await fetch('/api/search?q=' + encodeURIComponent(v), { headers: { 'X-Block-Token': TOKEN } });
            const items = await r.json();
            if (!items.length) { sdrop.style.display = 'none'; return; }
            sdrop.innerHTML = items.map(it =>
              `<a class="s-row" href="${esc(it.url || '#')}" onclick="${it.url ? '' : 'return false'}"><div><div class="s-title">${esc(it.title)}</div><div class="s-sub">${esc(it.subtitle)}</div></div><div class="s-kind">${esc(it.kind)}</div></a>`
            ).join('');
            sdrop.style.display = 'flex';
          }, 90);
        });
        qInput.addEventListener('keydown', e => {
          if (e.key === 'Enter') {
            const v = qInput.value.trim();
            if (!v) return;
            if (v.startsWith('yt ')) location.href = 'https://www.youtube.com/results?search_query=' + encodeURIComponent(v.slice(3));
            else if (v.startsWith('gh ')) location.href = 'https://github.com/search?q=' + encodeURIComponent(v.slice(3));
            else if (v.startsWith('p ')) location.href = 'https://www.perplexity.ai/search?q=' + encodeURIComponent(v.slice(2));
            else if (v.startsWith('g ')) location.href = 'https://www.google.com/search?q=' + encodeURIComponent(v.slice(2));
            else if (/^https?:\\/\\//i.test(v)) location.href = v;
            else location.href = 'https://www.google.com/search?q=' + encodeURIComponent(v);
          }
        });
        loadState();
        setInterval(loadState, 4000);
        </script>
        </body>
        </html>
        """
    }
}

// MARK: - Ghost Notch / Top-Edge Hover Peek HUD (Surface 2 of Rethink #1)

final class HoverPeekPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
public final class HoverPeekPanelController {
    private let panel: HoverPeekPanel
    private let containerView: NSView
    private let backdropView: NSVisualEffectView
    private let hosting: NSHostingView<HoverPeekContentView>
    private let vm: IslandViewModel
    private var watchTimer: Timer?
    private var hoverEnteredZoneAt: Date? = nil
    private var hoverLeftPanelAt: Date? = nil
    private var isPresented: Bool = false

    private static let cardWidth: CGFloat = 392
    private static let cardHeight: CGFloat = 316

    public init(viewModel: IslandViewModel) {
        self.vm = viewModel
        let rect = NSRect(x: 0, y: 0, width: Self.cardWidth, height: Self.cardHeight)
        let panel = HoverPeekPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        // Invisible on Zoom / Telemost / Meet screen shares!
        panel.sharingType = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.hidesOnDeactivate = false

        let container = NSView(frame: NSRect(origin: .zero, size: rect.size))
        container.wantsLayer = true
        container.layer?.cornerRadius = 16
        container.layer?.cornerCurve = .continuous
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 0.5
        container.layer?.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor

        let vev = NSVisualEffectView(frame: container.bounds)
        vev.material = .hudWindow
        vev.blendingMode = .behindWindow
        vev.state = .active
        vev.appearance = NSAppearance(named: .darkAqua)
        vev.autoresizingMask = [.width, .height]
        container.addSubview(vev)

        var hostRef: (() -> Void)? = nil
        let root = HoverPeekContentView(
            vm: viewModel,
            pulse: AmbientPulseEngine.shared,
            onDismiss: { hostRef?() }
        )
        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = []
        hosting.frame = vev.bounds
        hosting.autoresizingMask = [.width, .height]
        vev.addSubview(hosting)

        panel.contentView = container
        self.panel = panel
        self.containerView = container
        self.backdropView = vev
        self.hosting = hosting
        hostRef = { [weak self] in self?.dismiss() }

        let timer = Timer.scheduledTimer(withTimeInterval: 0.14, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollCursorZone()
            }
        }
        timer.tolerance = 0.04
        self.watchTimer = timer
    }

    public func dismiss() {
        guard isPresented else { return }
        isPresented = false
        hoverEnteredZoneAt = nil
        hoverLeftPanelAt = nil
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.13
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isPresented else { return }
                self.panel.orderOut(nil)
            }
        })
    }

    private func pollCursorZone() {
        guard vm.notchHoverPeekEnabled else {
            if isPresented { dismiss() }
            return
        }
        if vm.isCommandBarOpen || vm.state != .idle || NSEvent.pressedMouseButtons != 0 {
            if isPresented { dismiss() }
            hoverEnteredZoneAt = nil
            return
        }

        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) else {
            return
        }

        if !isPresented {
            // Strict center top-edge trigger zone (midX +- 86pt, top 5pt) -> zero false triggers on menu items or browser tabs!
            let inTopCenter = (mouse.y >= screen.frame.maxY - 5.0) && (abs(mouse.x - screen.frame.midX) <= 86.0)
            if inTopCenter {
                if let entered = hoverEnteredZoneAt {
                    if Date().timeIntervalSince(entered) >= 0.34 {
                        present(on: screen)
                    }
                } else {
                    hoverEnteredZoneAt = Date()
                }
            } else {
                hoverEnteredZoneAt = nil
            }
        } else {
            let expanded = panel.frame.insetBy(dx: -24, dy: -28)
            let topBridge = NSRect(x: screen.frame.midX - 110, y: panel.frame.maxY, width: 220, height: 48)
            if NSMouseInRect(mouse, expanded, false) || NSMouseInRect(mouse, topBridge, false) {
                hoverLeftPanelAt = nil
            } else if let left = hoverLeftPanelAt {
                if Date().timeIntervalSince(left) >= 0.16 {
                    dismiss()
                }
            } else {
                hoverLeftPanelAt = Date()
            }
        }
    }

    private func present(on screen: NSScreen) {
        guard !isPresented else { return }
        isPresented = true
        hoverEnteredZoneAt = nil
        hoverLeftPanelAt = nil

        let x = round(screen.frame.midX - Self.cardWidth / 2.0)
        let topBarOffset = max(28, screen.frame.maxY - screen.visibleFrame.maxY + 6)
        let y = round(screen.frame.maxY - topBarOffset - Self.cardHeight)
        panel.setFrame(NSRect(x: x, y: y, width: Self.cardWidth, height: Self.cardHeight), display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            panel.animator().alphaValue = 1
        }
    }
}

struct HoverPeekContentView: View {
    @ObservedObject var vm: IslandViewModel
    @ObservedObject var pulse: AmbientPulseEngine
    let onDismiss: () -> Void

    var body: some View {
        let ledger = pulse.todayLedger
        let fx = FXRatesStore.shared.currentSnapshot().ratesPerUSD
        let usdRub = fx["RUB"] ?? 92.0
        let btcUsd = 1.0 / max(1e-9, fx["BTC"] ?? (1.0 / 95000.0))

        VStack(alignment: .leading, spacing: 12) {
            // Top bar: Day active total + focus % + FX + open full Day tab
            HStack(spacing: 8) {
                BlockLogoMark(isDark: true)
                    .frame(width: 15, height: 15)

                Text(DayDurationFormatter.hero(ledger.totalSeconds))
                    .font(.system(size: 14, weight: .semibold))
                    .monospacedDigit()
                    .foregroundColor(Color.white.opacity(0.95))

                Text("· фокус \(ledger.deepFocusPercent)%")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundColor(Color.white.opacity(0.55))

                Spacer()

                Text(String(format: "$ %.1f₽ · ₿ $%.0fk", usdRub, btcUsd / 1000.0))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Color.white.opacity(0.55))

                Button(action: {
                    onDismiss()
                    vm.onOpenMainWindow?(.day)
                }) {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(Color.white.opacity(0.75))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.08))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
            }

            // 100% Stacked Context Proportion Bar + Top Categories
            DayPercentBarView(ledger: ledger, barHeight: 8)

            let cats = ledger.sortedCategories.prefix(4)
            if !cats.isEmpty {
                HStack(spacing: 12) {
                    ForEach(cats, id: \.category.id) { item in
                        HStack(spacing: 5) {
                            Circle()
                                .fill(item.category.swiftUIColor)
                                .frame(width: 6, height: 6)
                            Text("\(item.category.shortTitle) \(Int(round(item.percent)))%")
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundColor(Color.white.opacity(0.82))
                                .lineLimit(1)
                        }
                    }
                }
            }

            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)

            // Smart clipboard pill if available
            if let insight = pulse.currentClipboardInsight {
                Button(action: {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(insight.outputValue, forType: .string)
                    vm.sound.play(.capture)
                    onDismiss()
                }) {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(Color(red: 0.91, green: 0.67, blue: 0.31))
                        Text(insight.title)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(Color.white.opacity(0.90))
                            .lineLimit(1)
                        Spacer()
                        Text(insight.badge)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundColor(Color.white.opacity(0.55))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.07))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            // Recent meaningful visited pages / apps ("Куда заходил · Что читал")
            Text("КУДА ЗАХОДИЛ · ЧТО ЧИТАЛ")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .tracking(0.6)
                .foregroundColor(Color.white.opacity(0.42))

            VStack(spacing: 5) {
                let recent = Array(ledger.meaningfulContexts.prefix(pulse.currentClipboardInsight == nil ? 4 : 3))
                if recent.isEmpty {
                    Text("Собираю контекст активных окон…")
                        .font(.system(size: 12))
                        .foregroundColor(Color.white.opacity(0.45))
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ForEach(recent) { ctx in
                        Button(action: {
                            onDismiss()
                            vm.activateVisitedContext(ctx)
                        }) {
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(ctx.category.swiftUIColor)
                                    .frame(width: 6, height: 6)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(ctx.title)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundColor(Color.white.opacity(0.90))
                                        .lineLimit(1)
                                    Text(ctx.domain.isEmpty ? ctx.appName : "\(ctx.domain) · \(ctx.appName)")
                                        .font(.system(size: 10.5))
                                        .foregroundColor(Color.white.opacity(0.46))
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 6)
                                Text(DayDurationFormatter.compact(ctx.seconds))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(Color.white.opacity(0.60))
                            }
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Spacer(minLength: 0)

            // Footer actions
            HStack {
                Button(action: {
                    onDismiss()
                    vm.openCommandBar()
                }) {
                    Text("⌘ Space · Поиск")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(Color.white.opacity(0.55))
                }
                .buttonStyle(.plain)

                Spacer()

                Button(action: {
                    onDismiss()
                    NSWorkspace.shared.open(LocalDashboardServer.dashboardURL)
                }) {
                    Text("⌘T Дашборд ↗")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(Color.white.opacity(0.65))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

public extension DayCategory {
    var swiftUIColor: Color {
        let (r, g, b) = rgb
        return Color(red: r, green: g, blue: b)
    }
}

public extension RadarSignalKind {
    var swiftUIColor: Color {
        let (r, g, b) = rgb
        return Color(red: r, green: g, blue: b)
    }
}

/// High-contrast 64px cached favicon tile on a neutral ceramic squircle (ensures dark GitHub/Apple & colored favicons pop cleanly).
public struct RadarFaviconTile: View {
    public let domain: String
    public let kind: RadarSignalKind
    public let size: CGFloat
    @ObservedObject private var pulse = AmbientPulseEngine.shared

    public init(domain: String, kind: RadarSignalKind = .event, size: CGFloat = 22) {
        self.domain = domain
        self.kind = kind
        self.size = size
    }

    public var body: some View {
        let _ = pulse.faviconVersion
        let radius = round(size * 0.26)
        if let nsImg = RadarFaviconCache.shared.cachedImage(for: domain) {
            ZStack {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color(white: 0.95))
                Image(nsImage: nsImg)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: round(size * 0.68), height: round(size * 0.68))
            }
            .frame(width: size, height: size)
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(Color.black.opacity(0.10), lineWidth: 0.5)
            )
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(kind.swiftUIColor.opacity(0.16))
                Image(systemName: kind.fallbackSymbol)
                    .font(.system(size: round(size * 0.50), weight: .semibold))
                    .foregroundColor(kind.swiftUIColor)
            }
            .frame(width: size, height: size)
        }
    }
}

/// Shared 100% stacked horizontal proportion bar used in Command Bar, Notch Hover Peek, and Main Day View.
public struct DayPercentBarView: View {
    public let ledger: DayTelemetryLedger
    public let barHeight: CGFloat

    public init(ledger: DayTelemetryLedger, barHeight: CGFloat = 10) {
        self.ledger = ledger
        self.barHeight = barHeight
    }

    public var body: some View {
        let cats = ledger.sortedCategories
        GeometryReader { geo in
            if cats.isEmpty {
                RoundedRectangle(cornerRadius: barHeight / 2, style: .continuous)
                    .fill(Color.primary.opacity(0.08))
            } else {
                let gap: CGFloat = cats.count > 1 ? 2.0 : 0.0
                let usableW = max(10, geo.size.width - gap * CGFloat(max(0, cats.count - 1)))
                HStack(spacing: gap) {
                    ForEach(cats, id: \.category.id) { item in
                        let w = max(4, usableW * CGFloat(item.percent / 100.0))
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .fill(item.category.swiftUIColor)
                            .frame(width: w, height: barHeight)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: barHeight / 2, style: .continuous))
            }
        }
        .frame(height: barHeight)
    }
}
