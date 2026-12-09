import AppKit
import JarvisCore
import SwiftUI

/// Lightweight in-memory cache for CommandBar thumbnails & app icons (never hits disk on keystroke).
public final class CommandIconCache: @unchecked Sendable {
    public static let shared = CommandIconCache()
    private let cache = NSCache<NSString, NSImage>()
    private init() {
        cache.countLimit = 128
    }

    public func appIcon(for path: String) -> NSImage {
        let key = "app:\(path)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let icon = NSWorkspace.shared.icon(forFile: path)
        icon.size = NSSize(width: 24, height: 24)
        cache.setObject(icon, forKey: key)
        return icon
    }

    public func thumbnail(for path: String) -> NSImage? {
        let key = "thumb:\(path)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 64,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: 24, height: 24))
        cache.setObject(img, forKey: key)
        return img
    }
}

// MARK: - True 3D Beveled-Seam Dimetric Block Monolith (Animatable 90° Tab Turn + 60fps 3D Spin)

public struct BlockLogoMark: View {
    public let isDark: Bool
    public var yawRadians: Double
    public var isWebTint: Bool
    public var isSpinning: Bool

    public init(isDark: Bool, yawRadians: Double = 0, isWebTint: Bool = false, isSpinning: Bool = false) {
        self.isDark = isDark
        self.yawRadians = yawRadians
        self.isWebTint = isWebTint
        self.isSpinning = isSpinning
    }

    public var body: some View {
        if isSpinning {
            TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { tl in
                let spin = yawRadians + tl.date.timeIntervalSinceReferenceDate * 2.8
                BlockCube3DCanvas(isDark: isDark, yawRadians: spin, tintMix: isWebTint ? 1.0 : 0.0)
            }
        } else {
            BlockCube3DCanvas(isDark: isDark, yawRadians: yawRadians, tintMix: isWebTint ? 1.0 : 0.0)
        }
    }
}

private struct BlockCube3DCanvas: View, Animatable {
    let isDark: Bool
    var yawRadians: Double
    var tintMix: Double

    nonisolated var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(yawRadians, tintMix) }
        set {
            yawRadians = newValue.first
            tintMix = newValue.second
        }
    }

    var body: some View {
        Canvas { context, size in
            let s = min(size.width, size.height) / 24.0
            let ox = (size.width - 24.0 * s) / 2.0
            let oy = (size.height - 24.0 * s) / 2.0

            let theta = (.pi / 4.0) + yawRadians
            let cosT = cos(theta)
            let sinT = sin(theta)
            let scaleX = 9.0 / sqrt(2.0)
            let scaleZ = 4.5 / sqrt(2.0)
            let scaleY = 5.0
            let cr: CGFloat = 0.72 * s
            let f = 0.84 // 3D face inset creating authentic negative-space bevel seams across all rotations

            func project(_ x: Double, _ y: Double, _ z: Double) -> CGPoint {
                let x1 = x * cosT - z * sinT
                let z1 = x * sinT + z * cosT
                let sx = 12.0 + scaleX * x1
                let sy = 12.0 - scaleY * y + scaleZ * z1
                return CGPoint(x: ox + CGFloat(sx) * s, y: oy + CGFloat(sy) * s)
            }

            func blendedColor(alpha: Double) -> Color {
                let clampedA = max(0.05, min(1.0, alpha))
                let monoR = isDark ? 1.0 : 0.06
                let monoG = isDark ? 1.0 : 0.06
                let monoB = isDark ? 1.0 : 0.07

                // Crisp ocean-sky blue monolith tint when Tab (Web Search mode) is active
                let webR = isDark ? 0.38 : 0.12
                let webG = isDark ? 0.70 : 0.44
                let webB = isDark ? 0.99 : 0.88

                let m = max(0.0, min(1.0, tintMix))
                let r = monoR * (1.0 - m) + webR * m
                let g = monoG * (1.0 - m) + webG * m
                let b = monoB * (1.0 - m) + webB * m
                return Color(red: r, green: g, blue: b).opacity(clampedA)
            }

            // 4 vertical side faces with outward normals (nx, nz) and 3D inset quad vertices
            let sideFaces: [(nx: Double, nz: Double, verts: [(Double, Double, Double)])] = [
                (1, 0,  [(1,  f,  f), (1,  f, -f), (1, -f, -f), (1, -f,  f)]),
                (-1, 0, [(-1, f, -f), (-1, f,  f), (-1, -f, f), (-1, -f, -f)]),
                (0, 1,  [(-f, f,  1), (f,  f,  1), (f, -f,  1), (-f, -f, 1)]),
                (0, -1, [(f,  f, -1), (-f, f, -1), (-f, -f, -1), (f, -f, -1)])
            ]

            var visibleSides: [(zDepth: Double, poly: [CGPoint], alpha: Double)] = []
            for face in sideFaces {
                let nz1 = face.nx * sinT + face.nz * cosT
                guard nz1 > 0.02 else { continue } // Back-face culling
                let nx1 = face.nx * cosT - face.nz * sinT
                let baseShade = (isDark ? 0.415 : 0.38) - 0.195 * nx1
                let edgeFade = min(1.0, nz1 / 0.14)
                let pts = face.verts.map { project($0.0, $0.1, $0.2) }
                visibleSides.append((zDepth: nz1, poly: pts, alpha: baseShade * edgeFade))
            }

            // Painter's order for side faces, then overhead-lit top diamond face
            visibleSides.sort { $0.zDepth < $1.zDepth }
            for side in visibleSides {
                context.fill(Self.roundedPolygon(side.poly, radius: cr), with: .color(blendedColor(alpha: side.alpha)))
            }

            let topVerts: [(Double, Double, Double)] = [
                (-f, 1, -f), (f, 1, -f), (f, 1, f), (-f, 1, f)
            ]
            let topPts = topVerts.map { project($0.0, $0.1, $0.2) }
            context.fill(Self.roundedPolygon(topPts, radius: cr), with: .color(blendedColor(alpha: isDark ? 0.95 : 0.88)))
        }
    }

    private static func roundedPolygon(_ pts: [CGPoint], radius: CGFloat) -> Path {
        var path = Path()
        let n = pts.count
        guard n >= 3 else { return path }
        for i in 0..<n {
            let prev = pts[(i - 1 + n) % n]
            let curr = pts[i]
            let next = pts[(i + 1) % n]
            let v1 = CGPoint(x: prev.x - curr.x, y: prev.y - curr.y)
            let v2 = CGPoint(x: next.x - curr.x, y: next.y - curr.y)
            let l1 = max(0.001, hypot(v1.x, v1.y))
            let l2 = max(0.001, hypot(v2.x, v2.y))
            let r = min(radius, min(l1, l2) * 0.35)
            let pStart = CGPoint(x: curr.x + v1.x / l1 * r, y: curr.y + v1.y / l1 * r)
            let pEnd = CGPoint(x: curr.x + v2.x / l2 * r, y: curr.y + v2.y / l2 * r)
            if i == 0 {
                path.move(to: pStart)
            } else {
                path.addLine(to: pStart)
            }
            path.addQuadCurve(to: pEnd, control: curr)
        }
        path.closeSubpath()
        return path
    }
}

// MARK: - Command Bar View (Omnibox + ↓/↑ Day % & Radar Deck + Tab 3D Web Search)

public struct CommandBarView: View {
    @ObservedObject var vm: IslandViewModel
    @ObservedObject private var pulse = AmbientPulseEngine.shared

    public static let width: CGFloat = 560
    public static let inputHeight: CGFloat = 54
    public static let calcHeight: CGFloat = 64
    public static let singleLineRowHeight: CGFloat = 36
    public static let twoLineRowHeight: CGFloat = 44
    public static let listVerticalPadding: CGFloat = 6
    public static let maxVisibleRows: Int = 6

    private static let deckHeaderHeight: CGFloat = 38
    private static let deckInsightHeight: CGFloat = 46
    private static let deckDayHeroHeight: CGFloat = 94
    private static let deckDayAppRowHeight: CGFloat = 38
    private static let deckContextRowHeight: CGFloat = 42
    private static let deckRadarFilterBarHeight: CGFloat = 32
    private static let deckRadarRowHeight: CGFloat = 46
    private static let webSearchRowHeight: CGFloat = 44

    private var isDark: Bool { vm.commandBarIsDark }
    private var t: ThemeTokens { ThemeTokens(kit: vm.designKit, isLight: !isDark) }
    private var webAccent: Color {
        isDark ? Color(red: 0.36, green: 0.66, blue: 0.98) : Color(red: 0.14, green: 0.46, blue: 0.88)
    }

    public static func showsSubtitle(for item: CommandPaletteItem) -> Bool {
        !item.subtitle.isEmpty && !item.subtitle.hasPrefix("/")
    }

    public static func rowHeight(for item: CommandPaletteItem) -> CGFloat {
        showsSubtitle(for: item) ? twoLineRowHeight : singleLineRowHeight
    }

    public static func exactHeight(calc: InstantCalcResult?, items: [CommandPaletteItem]) -> CGFloat {
        var h = inputHeight
        if calc != nil {
            h += 1 + calcHeight
        }
        let capped = items.prefix(maxVisibleRows)
        if !capped.isEmpty {
            let rowsTotal = capped.reduce(CGFloat(0)) { $0 + rowHeight(for: $1) }
            h += 1 + listVerticalPadding * 2 + rowsTotal
        }
        return h
    }

    @MainActor
    public static func exactDeckHeight(tab: CommandDeckTab, pulse: AmbientPulseEngine) -> CGFloat {
        var h = inputHeight + 1 + deckHeaderHeight + 1
        if pulse.currentClipboardInsight != nil {
            h += deckInsightHeight + 1
        }
        switch tab {
        case .day:
            let appCount = min(4, pulse.todayLedger.sortedApps.count)
            h += deckDayHeroHeight + 1 + listVerticalPadding * 2 + CGFloat(appCount + 1) * deckDayAppRowHeight
        case .activity:
            let count = max(1, min(5, pulse.todayLedger.meaningfulContexts.count))
            h += listVerticalPadding * 2 + CGFloat(count) * deckContextRowHeight
        case .radar:
            let count = max(1, min(5, pulse.filteredRadarSignals.count))
            h += deckRadarFilterBarHeight + 1 + listVerticalPadding * 2 + CGFloat(count) * deckRadarRowHeight
        }
        return h
    }

    public static func exactWebSearchHeight(optionCount: Int) -> CGFloat {
        let rows = max(1, optionCount)
        return inputHeight + 1 + listVerticalPadding * 2 + CGFloat(rows) * webSearchRowHeight
    }

    private var selectedRowFill: Color {
        vm.designKit == .system
            ? Color(nsColor: .selectedContentBackgroundColor)
            : (isDark ? Color.white.opacity(0.095) : Color.black.opacity(0.065))
    }

    private func primaryInk(selected: Bool) -> Color {
        (selected && vm.designKit == .system) ? Color.white : t.inkPrimary
    }

    private func secondaryInk(selected: Bool) -> Color {
        (selected && vm.designKit == .system) ? Color.white.opacity(0.80) : t.inkMuted
    }

    public var body: some View {
        let queryTrimmed = vm.commandQuery.trimmingCharacters(in: .whitespacesAndNewlines)

        VStack(spacing: 0) {
            // Top input bar (rock-solid 54px, smooth ambient shift on Tab)
            HStack(spacing: 12) {
                Button(action: { vm.toggleCommandBarTabMode() }) {
                    BlockLogoMark(
                        isDark: isDark,
                        yawRadians: vm.commandBarCubeTurns * (.pi / 2.0),
                        isWebTint: vm.commandBarMode == .webSearch,
                        isSpinning: pulse.isRefreshingRadar
                    )
                    .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .help("Переключить локальный поиск и поиск в интернете (Tab)")

                TextField(
                    vm.commandBarMode == .webSearch
                        ? "Поиск в интернете (Google, Яндекс, YouTube, GitHub)…"
                        : "Block · приложения, заметки, валюты или веб",
                    text: $vm.commandQuery
                )
                .textFieldStyle(.plain)
                .font(vm.designKit == .mono
                      ? .system(size: 15.5, weight: .regular, design: .monospaced)
                      : .system(size: 16, weight: .regular))
                .foregroundColor(t.inkPrimary)
                .onSubmit { vm.executeSelectedCommandBarItem() }

                if vm.commandBarMode == .webSearch {
                    if !queryTrimmed.isEmpty {
                        Button(action: {
                            vm.commandQuery = ""
                            vm.refreshCommandBarResults()
                        }) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 13.5))
                                .foregroundColor(t.inkMuted.opacity(0.85))
                        }
                        .buttonStyle(.plain)
                    }

                    Button(action: { vm.toggleCommandBarTabMode() }) {
                        HStack(spacing: 4) {
                            Text("⇥")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            Text("локально")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundColor(webAccent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(webAccent.opacity(isDark ? 0.15 : 0.12))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                } else if queryTrimmed.isEmpty {
                    // Affordances for ↓/↑ 2nd layer and Tab Web Search mode
                    HStack(spacing: 6) {
                        Button(action: {
                            vm.isCommandDeckExpanded.toggle()
                            vm.commandDeckSelectedIndex = 0
                            vm.sound.play(.capture)
                            vm.refreshCommandBarResults()
                        }) {
                            Text(vm.isCommandDeckExpanded ? "↑ свернуть" : "↓ день %")
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundColor(t.inkMuted.opacity(0.82))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(t.fieldBG)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)

                        Button(action: { vm.toggleCommandBarTabMode() }) {
                            HStack(spacing: 4) {
                                Image(systemName: "globe")
                                    .font(.system(size: 10, weight: .medium))
                                Text("⇥ интернет")
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                            }
                            .foregroundColor(webAccent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(webAccent.opacity(isDark ? 0.13 : 0.10))
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                } else {
                    Button(action: { vm.toggleCommandBarTabMode() }) {
                        HStack(spacing: 4) {
                            Image(systemName: "globe")
                                .font(.system(size: 10, weight: .medium))
                            Text("⇥ интернет")
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                        }
                        .foregroundColor(webAccent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(webAccent.opacity(isDark ? 0.14 : 0.10))
                        .clipShape(Capsule())
                        .fixedSize()
                    }
                    .buttonStyle(.plain)

                    if vm.commandCalcResult == nil {
                        Button(action: { vm.saveCommandQueryAsNote() }) {
                            Text("⌘↩ в заметку")
                                .font(.system(size: 11, weight: .regular))
                                .foregroundColor(t.inkMuted.opacity(0.85))
                                .lineLimit(1)
                                .fixedSize()
                        }
                        .buttonStyle(.plain)
                    }

                    Button(action: {
                        vm.commandQuery = ""
                        vm.refreshCommandBarResults()
                    }) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13.5))
                            .foregroundColor(t.inkMuted.opacity(0.85))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .frame(height: Self.inputHeight)
            .background(
                LinearGradient(
                    colors: [
                        webAccent.opacity(vm.commandBarMode == .webSearch ? (isDark ? 0.11 : 0.08) : 0),
                        Color.clear
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .animation(.easeInOut(duration: 0.22), value: vm.commandBarMode)

            if vm.commandBarMode == .webSearch {
                hairlineDivider
                webSearchModeBody
            } else if queryTrimmed.isEmpty && vm.isCommandDeckExpanded {
                hairlineDivider
                secondLayerDeckBody
            } else {
                if let calc = vm.commandCalcResult {
                    hairlineDivider
                    calcHeroCard(calc)
                        .frame(height: Self.calcHeight)
                }

                if !vm.commandItems.isEmpty {
                    let rowOffset = (vm.commandCalcResult != nil) ? 1 : 0
                    hairlineDivider
                    VStack(spacing: 0) {
                        ForEach(Array(vm.commandItems.enumerated()), id: \.element.id) { idx, item in
                            let visualIdx = idx + rowOffset
                            commandRow(item, selected: visualIdx == vm.commandSelectedIndex)
                                .frame(height: Self.rowHeight(for: item))
                                .onTapGesture {
                                    vm.commandSelectedIndex = visualIdx
                                    vm.executeSelectedCommandBarItem()
                                }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, Self.listVerticalPadding)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: vm.commandQuery) { _, _ in
            vm.refreshCommandBarResults()
        }
    }

    // MARK: - Tab Mode: Dedicated Web Search Providers (Google, Yandex, YouTube, GitHub, Direct URL)

    private var webSearchModeBody: some View {
        let options = vm.webSearchOptions
        return VStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.element.id) { idx, opt in
                let selected = idx == vm.webSearchSelectedIndex
                HStack(spacing: 11) {
                    RadarFaviconTile(domain: opt.domain, kind: .tool, size: 22)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(opt.title)
                            .font(.system(size: 13, weight: selected ? .semibold : .medium))
                            .foregroundColor(primaryInk(selected: selected))
                            .lineLimit(1)
                        Text(opt.subtitle)
                            .font(.system(size: 11))
                            .foregroundColor(secondaryInk(selected: selected))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    Text(opt.badge)
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(selected && vm.designKit == .system ? Color.white : webAccent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            (selected && vm.designKit == .system)
                                ? Color.white.opacity(0.18)
                                : webAccent.opacity(isDark ? 0.15 : 0.11)
                        )
                        .clipShape(Capsule())
                }
                .padding(.horizontal, 10)
                .frame(height: Self.webSearchRowHeight)
                .background(selected ? selectedRowFill : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: vm.designKit == .mono ? 4 : 8, style: .continuous))
                .contentShape(Rectangle())
                .onTapGesture {
                    vm.webSearchSelectedIndex = idx
                    vm.executeSelectedCommandBarItem()
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, Self.listVerticalPadding)
    }

    // MARK: - Down-Arrow 2nd-Layer Deck (День % | Куда заходил | Радар)

    private var secondLayerDeckBody: some View {
        let fx = FXRatesStore.shared.currentSnapshot().ratesPerUSD
        let usdRub = fx["RUB"] ?? 92.0
        let btcUsd = 1.0 / max(1e-9, fx["BTC"] ?? (1.0 / 95000.0))
        let hasInsight = pulse.currentClipboardInsight != nil
        let rowOffset = hasInsight ? 1 : 0

        return VStack(spacing: 0) {
            // Deck Tab Header (← / → or click)
            HStack(spacing: 6) {
                ForEach(CommandDeckTab.allCases) { tab in
                    let active = vm.commandDeckTab == tab
                    Button(action: { vm.setCommandDeckTab(tab) }) {
                        HStack(spacing: 5) {
                            Image(systemName: tab.icon)
                                .font(.system(size: 10.5, weight: .medium))
                            Text(tab.title)
                                .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                        }
                        .foregroundColor(active ? t.inkPrimary : t.inkMuted)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(active ? selectedRowFill : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: vm.designKit == .mono ? 3 : 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                if vm.commandDeckTab == .radar {
                    Button(action: { pulse.refreshRadarNow() }) {
                        Text(pulse.isRefreshingRadar ? "обновляю…" : "⌘R")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(t.inkMuted)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(String(format: "$ %.1f₽  ·  ₿ $%.0fk", usdRub, btcUsd / 1000.0))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(t.inkMuted)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: Self.deckHeaderHeight)

            hairlineDivider

            // Pinned Smart Clipboard Decoder Row #0 (if dirty UTM URL / timestamp / JWT / Base64 detected)
            if let insight = pulse.currentClipboardInsight {
                let selected = vm.commandDeckSelectedIndex == 0
                HStack(spacing: 10) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(webAccent)
                        .frame(width: 20, height: 20)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(insight.title)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(t.inkPrimary)
                            .lineLimit(1)
                        Text(insight.subtitle)
                            .font(.system(size: 10.5))
                            .foregroundColor(t.inkMuted)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Text(insight.badge)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundColor(webAccent)
                }
                .padding(.horizontal, 16)
                .frame(height: Self.deckInsightHeight)
                .background(selected ? selectedRowFill : webAccent.opacity(0.05))
                .contentShape(Rectangle())
                .onTapGesture {
                    vm.commandDeckSelectedIndex = 0
                    vm.executeDeckRow(at: 0)
                }
                hairlineDivider
            }

            switch vm.commandDeckTab {
            case .day:
                deckDayContent(rowOffset: rowOffset)
            case .activity:
                deckActivityContent(rowOffset: rowOffset)
            case .radar:
                deckRadarContent(rowOffset: rowOffset)
            }
        }
    }

    private func deckDayContent(rowOffset: Int) -> some View {
        let ledger = pulse.todayLedger
        let apps = Array(ledger.sortedApps.prefix(4))

        return VStack(spacing: 0) {
            // Day % Hero Strip
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(DayDurationFormatter.hero(ledger.totalSeconds))
                        .font(.system(size: 18, weight: .semibold))
                        .monospacedDigit()
                        .foregroundColor(t.inkPrimary)

                    Text("фокус \(ledger.deepFocusPercent)%")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(t.inkMuted)

                    Spacer()

                    if !pulse.liveNowApp.isEmpty {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(pulse.isUserIdleAFK ? t.inkMuted : pulse.liveNowCategory.swiftUIColor)
                                .frame(width: 6, height: 6)
                            Text(pulse.isUserIdleAFK ? "Пауза" : pulse.liveNowApp)
                                .font(.system(size: 11.5))
                                .foregroundColor(t.inkSecondary)
                                .lineLimit(1)
                        }
                    }
                }

                DayPercentBarView(ledger: ledger, barHeight: 9)

                HStack(spacing: 12) {
                    ForEach(ledger.sortedCategories.prefix(4), id: \.category.id) { item in
                        HStack(spacing: 5) {
                            Circle()
                                .fill(item.category.swiftUIColor)
                                .frame(width: 6, height: 6)
                            Text("\(item.category.shortTitle) \(Int(round(item.percent)))%")
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundColor(t.inkSecondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .frame(height: Self.deckDayHeroHeight)

            hairlineDivider

            // Top Apps + Open Full Day Analytics Row
            VStack(spacing: 0) {
                ForEach(Array(apps.enumerated()), id: \.element.id) { idx, app in
                    let vIdx = rowOffset + idx
                    let selected = vm.commandDeckSelectedIndex == vIdx
                    let pct = ledger.totalSeconds > 0 ? Int(round((app.seconds / ledger.totalSeconds) * 100.0)) : 0
                    HStack(spacing: 10) {
                        if let p = app.appPath {
                            Image(nsImage: CommandIconCache.shared.appIcon(for: p))
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 18, height: 18)
                        } else {
                            Circle()
                                .fill(app.dominantCategory.swiftUIColor)
                                .frame(width: 8, height: 8)
                                .frame(width: 18, height: 18)
                        }

                        Text(app.appName)
                            .font(.system(size: 13, weight: selected ? .medium : .regular))
                            .foregroundColor(t.inkPrimary)
                            .lineLimit(1)

                        Spacer(minLength: 8)

                        // Mini proportional bar
                        ZStack(alignment: .leading) {
                            Capsule().fill(t.fieldBG).frame(width: 64, height: 4)
                            Capsule()
                                .fill(app.dominantCategory.swiftUIColor)
                                .frame(width: max(4, 64 * CGFloat(pct) / 100.0), height: 4)
                        }

                        Text("\(pct)% · \(DayDurationFormatter.compact(app.seconds))")
                            .font(.system(size: 11.5, design: .monospaced))
                            .monospacedDigit()
                            .foregroundColor(t.inkMuted)
                            .frame(width: 96, alignment: .trailing)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: Self.deckDayAppRowHeight)
                    .background(selected ? selectedRowFill : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: vm.designKit == .mono ? 4 : 8, style: .continuous))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        vm.commandDeckSelectedIndex = vIdx
                        vm.executeDeckRow(at: vIdx)
                    }
                }

                let fullRowIdx = rowOffset + apps.count
                let fullSelected = vm.commandDeckSelectedIndex == fullRowIdx
                HStack(spacing: 10) {
                    Image(systemName: "chart.bar.xaxis")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(t.inkSecondary)
                        .frame(width: 18, height: 18)
                    Text("Открыть полный разбор дня · 24ч шкала и страницы")
                        .font(.system(size: 12.5, weight: fullSelected ? .medium : .regular))
                        .foregroundColor(t.inkSecondary)
                        .lineLimit(1)
                    Spacer()
                    Text("↩")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(t.inkMuted)
                }
                .padding(.horizontal, 10)
                .frame(height: Self.deckDayAppRowHeight)
                .background(fullSelected ? selectedRowFill : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: vm.designKit == .mono ? 4 : 8, style: .continuous))
                .contentShape(Rectangle())
                .onTapGesture {
                    vm.commandDeckSelectedIndex = fullRowIdx
                    vm.executeDeckRow(at: fullRowIdx)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, Self.listVerticalPadding)
        }
    }

    private func deckActivityContent(rowOffset: Int) -> some View {
        let items = Array(pulse.todayLedger.meaningfulContexts.prefix(5))
        let totalSec = max(1, pulse.todayLedger.totalSeconds)

        return VStack(spacing: 0) {
            if items.isEmpty {
                HStack {
                    Text("Переключайся между окнами и сайтами - контекст собирается автоматически")
                        .font(.system(size: 12.5))
                        .foregroundColor(t.inkMuted)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .frame(height: Self.deckContextRowHeight)
            } else {
                ForEach(Array(items.enumerated()), id: \.element.id) { idx, ctx in
                    let vIdx = rowOffset + idx
                    let selected = vm.commandDeckSelectedIndex == vIdx
                    let pct = Int(round((ctx.seconds / totalSec) * 100.0))
                    HStack(spacing: 10) {
                        if !ctx.domain.isEmpty {
                            RadarFaviconTile(domain: ctx.domain, kind: .event, size: 20)
                        } else if let p = ctx.appPath {
                            Image(nsImage: CommandIconCache.shared.appIcon(for: p))
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 18, height: 18)
                                .frame(width: 20, height: 20)
                        } else {
                            Circle()
                                .fill(ctx.category.swiftUIColor)
                                .frame(width: 7, height: 7)
                                .frame(width: 20)
                        }

                        VStack(alignment: .leading, spacing: 1) {
                            Text(ctx.title)
                                .font(.system(size: 13, weight: selected ? .medium : .regular))
                                .foregroundColor(t.inkPrimary)
                                .lineLimit(1)
                            Text(ctx.domain.isEmpty ? "\(ctx.appName) · \(ctx.category.title)" : "\(ctx.domain) · \(ctx.appName)")
                                .font(.system(size: 11))
                                .foregroundColor(t.inkMuted)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 8)

                        Text("\(pct)% · \(DayDurationFormatter.compact(ctx.seconds))")
                            .font(.system(size: 11.5, design: .monospaced))
                            .monospacedDigit()
                            .foregroundColor(t.inkSecondary)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: Self.deckContextRowHeight)
                    .background(selected ? selectedRowFill : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: vm.designKit == .mono ? 4 : 8, style: .continuous))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        vm.commandDeckSelectedIndex = vIdx
                        vm.executeDeckRow(at: vIdx)
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, Self.listVerticalPadding)
    }

    private func deckRadarContent(rowOffset: Int) -> some View {
        let sigs = Array(pulse.filteredRadarSignals.prefix(5))

        return VStack(spacing: 0) {
            // High-signal category filter bar (Все · Модели · Тулзы · События)
            HStack(spacing: 5) {
                ForEach(RadarFilterTab.allCases) { fTab in
                    let active = pulse.radarFilter == fTab
                    Button(action: { vm.setRadarFilter(fTab) }) {
                        Text(fTab.title)
                            .font(.system(size: 11, weight: active ? .semibold : .regular))
                            .foregroundColor(active ? t.inkPrimary : t.inkMuted)
                            .padding(.horizontal, 8)
                            .frame(height: 22)
                            .background(active ? selectedRowFill : Color.clear)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                Text("@канал · gh owner/repo")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(t.inkMuted.opacity(0.80))
            }
            .padding(.horizontal, 12)
            .frame(height: Self.deckRadarFilterBarHeight)

            hairlineDivider

            VStack(spacing: 0) {
                if sigs.isEmpty {
                    HStack {
                        Text(pulse.isRefreshingRadar ? "Загружаю релизы моделей и тулзов…" : "Нет сигналов в выбранном фильтре · нажми ⌘R")
                            .font(.system(size: 12.5))
                            .foregroundColor(t.inkMuted)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .frame(height: Self.deckRadarRowHeight)
                } else {
                    ForEach(Array(sigs.enumerated()), id: \.element.id) { idx, sig in
                        let vIdx = rowOffset + idx
                        let selected = vm.commandDeckSelectedIndex == vIdx
                        HStack(spacing: 10) {
                            RadarFaviconTile(domain: sig.domain, kind: sig.kind, size: 22)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(sig.title)
                                    .font(.system(size: 12.8, weight: selected ? .semibold : .medium))
                                    .foregroundColor(t.inkPrimary)
                                    .lineLimit(1)

                                HStack(spacing: 6) {
                                    Text(sig.kind.badgeLabel)
                                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                        .foregroundColor(sig.kind.swiftUIColor)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(sig.kind.swiftUIColor.opacity(isDark ? 0.16 : 0.13))
                                        .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))

                                    Text(sig.sourceLabel)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(t.inkSecondary)
                                        .lineLimit(1)

                                    if !sig.metricBadge.isEmpty {
                                        Text("· \(sig.metricBadge)")
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundColor(t.inkMuted)
                                            .lineLimit(1)
                                    } else if !sig.summary.isEmpty {
                                        Text("· \(sig.summary)")
                                            .font(.system(size: 11))
                                            .foregroundColor(t.inkMuted)
                                            .lineLimit(1)
                                    }
                                }
                            }

                            Spacer(minLength: 8)

                            Button(action: { _ = vm.saveRadarSignalToVault(id: sig.id) }) {
                                Text(sig.savedToVault ? "✓" : "⌘↩")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundColor(sig.savedToVault ? sig.kind.swiftUIColor : t.inkMuted)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: Self.deckRadarRowHeight)
                        .background(selected ? selectedRowFill : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: vm.designKit == .mono ? 4 : 8, style: .continuous))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            vm.commandDeckSelectedIndex = vIdx
                            vm.executeDeckRow(at: vIdx)
                        }
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, Self.listVerticalPadding)
        }
    }

    // MARK: - Launcher Primitives

    private var hairlineDivider: some View {
        Rectangle()
            .fill(isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.08))
            .frame(height: 1)
    }

    private func calcHeroCard(_ calc: InstantCalcResult) -> some View {
        let selected = vm.commandSelectedIndex == 0
        return Button(action: {
            vm.commandSelectedIndex = 0
            vm.executeSelectedCommandBarItem()
        }) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 2.5) {
                    Text(calc.inputLabel)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(selected && vm.designKit == .system ? Color.white.opacity(0.90) : t.inkSecondary)
                        .lineLimit(1)
                    Text(calc.subtitle)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(secondaryInk(selected: selected))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .trailing, spacing: 2) {
                    Text(calc.outputDisplay)
                        .font(.system(size: 20, weight: .medium, design: vm.designKit == .mono ? .monospaced : .default))
                        .monospacedDigit()
                        .foregroundColor(primaryInk(selected: selected))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text("↩ копировать")
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundColor(secondaryInk(selected: selected))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(selected ? selectedRowFill : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func commandRow(_ item: CommandPaletteItem, selected: Bool) -> some View {
        HStack(spacing: 10) {
            rowIcon(item, selected: selected)

            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(vm.designKit == .mono
                          ? .system(size: 12.5, weight: selected ? .semibold : .regular, design: .monospaced)
                          : .system(size: 13, weight: selected ? .medium : .regular))
                    .foregroundColor(primaryInk(selected: selected))
                    .lineLimit(1)

                if Self.showsSubtitle(for: item) {
                    Text(item.subtitle)
                        .font(.system(size: 11))
                        .foregroundColor(secondaryInk(selected: selected))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            if item.id.hasPrefix("web.") {
                Text(item.badge)
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(selected && vm.designKit == .system ? Color.white : webAccent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        (selected && vm.designKit == .system)
                            ? Color.white.opacity(0.18)
                            : webAccent.opacity(isDark ? 0.16 : 0.11)
                    )
                    .clipShape(Capsule())
                    .lineLimit(1)
            } else {
                Text(item.badge)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundColor(secondaryInk(selected: selected))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .frame(maxHeight: .infinity)
        .background(selected ? selectedRowFill : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: vm.designKit == .mono ? 4 : 8, style: .continuous))
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func rowIcon(_ item: CommandPaletteItem, selected: Bool) -> some View {
        if let appPath = item.appPathForIcon {
            Image(nsImage: CommandIconCache.shared.appIcon(for: appPath))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 20, height: 20)
        } else if let thumbPath = item.vaultThumbnailPath,
                  let nsImg = CommandIconCache.shared.thumbnail(for: thumbPath) {
            Image(nsImage: nsImg)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 20, height: 20)
                .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
        } else if let favDomain = item.faviconDomain, !favDomain.isEmpty {
            RadarFaviconTile(domain: favDomain, kind: .tool, size: 21)
        } else {
            Image(systemName: item.sfSymbol ?? "magnifyingglass")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(selected && vm.designKit == .system ? Color.white : t.inkSecondary)
                .frame(width: 20, height: 20)
        }
    }
}
