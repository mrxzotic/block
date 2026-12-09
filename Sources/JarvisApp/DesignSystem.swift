import AppKit
import CoreText
import SwiftUI

/// Strict 8pt architectural layout grid (Apple HIG + Braun / Material 3 discipline).
public enum Grid {
    public static let u: CGFloat = 8
    public static let labelGap: CGFloat = 8
    public static let gutter: CGFloat = 16
    public static let cardInset: CGFloat = 16
    public static let pageMargin: CGFloat = 32
    public static let sectionGap: CGFloat = 32
    public static let rowHeight: CGFloat = 44
    public static let settingsMaxWidth: CGFloat = 720
    public static let detailTextMaxWidth: CGFloat = 640

    @MainActor
    public static var hairline: CGFloat {
        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        return 1.0 / max(1.0, scale)
    }
}

/// Registers bundled Cyrillic dot-matrix font (`MatrixSansPrint-Regular.ttf`).
public enum FontLoader {
    public static let nothingFontName = "MatrixSansPrint-Regular"

    @MainActor
    private static var registered = false

    @MainActor
    public static func registerBundledFonts() {
        guard !registered else { return }
        registered = true

        var candidates: [URL] = []
        if let resURL = Bundle.main.resourceURL {
            candidates.append(resURL.appendingPathComponent("Fonts/MatrixSansPrint-Regular.ttf"))
        }
        let devPath = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/Fonts/MatrixSansPrint-Regular.ttf")
        candidates.append(devPath)

        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            break
        }
    }
}

/// Balanced multi-column Masonry layout (Cosmos / MyMind / Apple Photos aesthetic).
/// Places each card into the currently shortest column with exact Grid.gutter spacing.
public struct MasonryLayout: Layout {
    public var columns: Int
    public var spacing: CGFloat

    public init(columns: Int = 3, spacing: CGFloat = Grid.gutter) {
        self.columns = max(1, columns)
        self.spacing = spacing
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let totalW = proposal.width ?? 720
        guard !subviews.isEmpty else { return CGSize(width: totalW, height: 0) }
        let colW = max(120, (totalW - spacing * CGFloat(columns - 1)) / CGFloat(columns))
        var heights = Array(repeating: CGFloat(0), count: columns)

        for sub in subviews {
            let col = heights.enumerated().min(by: { $0.element < $1.element })?.offset ?? 0
            let sz = sub.sizeThatFits(ProposedViewSize(width: colW, height: nil))
            heights[col] += (heights[col] > 0 ? spacing : 0) + sz.height
        }
        return CGSize(width: totalW, height: heights.max() ?? 0)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let colW = max(120, (bounds.width - spacing * CGFloat(columns - 1)) / CGFloat(columns))
        var heights = Array(repeating: CGFloat(0), count: columns)

        for sub in subviews {
            let col = heights.enumerated().min(by: { $0.element < $1.element })?.offset ?? 0
            let sz = sub.sizeThatFits(ProposedViewSize(width: colW, height: nil))
            let x = bounds.minX + CGFloat(col) * (colW + spacing)
            let y = bounds.minY + heights[col] + (heights[col] > 0 ? spacing : 0)
            sub.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: colW, height: sz.height))
            heights[col] = (y - bounds.minY) + sz.height
        }
    }
}

/// Horizontal-wrapping SwiftUI Layout for tag pills.
public struct TagFlowLayout: Layout {
    public var hSpacing: CGFloat = 6
    public var vSpacing: CGFloat = 6

    public init(hSpacing: CGFloat = 6, vSpacing: CGFloat = 6) {
        self.hSpacing = hSpacing
        self.vSpacing = vSpacing
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var curX: CGFloat = 0
        var curY: CGFloat = 0
        var rowH: CGFloat = 0
        var totalW: CGFloat = 0

        for sub in subviews {
            let sz = sub.sizeThatFits(.unspecified)
            if curX > 0 && curX + sz.width > maxW {
                curX = 0
                curY += rowH + vSpacing
                rowH = 0
            }
            curX += sz.width + hSpacing
            rowH = max(rowH, sz.height)
            totalW = max(totalW, curX - hSpacing)
        }
        return CGSize(width: min(totalW, maxW), height: curY + rowH)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var curX = bounds.minX
        var curY = bounds.minY
        var rowH: CGFloat = 0

        for sub in subviews {
            let sz = sub.sizeThatFits(.unspecified)
            if curX > bounds.minX && curX + sz.width > bounds.maxX {
                curX = bounds.minX
                curY += rowH + vSpacing
                rowH = 0
            }
            sub.place(at: CGPoint(x: curX, y: curY), proposal: ProposedViewSize(sz))
            curX += sz.width + hSpacing
            rowH = max(rowH, sz.height)
        }
    }
}

public enum DesignKit: String, CaseIterable, Identifiable, Sendable {
    case nothing
    case system
    case mono

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .nothing: return "Nothing"
        case .system: return "System"
        case .mono: return "Mono"
        }
    }

    public var previewSample: String {
        switch self {
        case .nothing: return "BLOCK"
        case .system: return "Block"
        case .mono: return "BLOCK"
        }
    }
}

public struct ThemeTokens {
    public let kit: DesignKit
    public let isLight: Bool

    public init(kit: DesignKit, surface: SurfaceTheme, systemIsDark: Bool) {
        self.kit = kit
        switch surface {
        case .auto: self.isLight = !systemIsDark
        case .paper: self.isLight = true
        case .obsidian: self.isLight = false
        }
    }

    public init(kit: DesignKit, isLight: Bool) {
        self.kit = kit
        self.isLight = isLight
    }

    // MARK: - Surface Palette (Zero Shadows, Crisp Tonal Separation)

    public var canvasBG: Color {
        switch (kit, isLight) {
        case (.nothing, false): return Color(red: 0.047, green: 0.047, blue: 0.051)
        case (.nothing, true):  return Color(red: 0.961, green: 0.957, blue: 0.949)
        case (.system, false):  return Color(red: 0.110, green: 0.110, blue: 0.118)
        case (.system, true):   return Color(red: 0.965, green: 0.965, blue: 0.973)
        case (.mono, false):    return Color(red: 0.071, green: 0.071, blue: 0.071)
        case (.mono, true):     return Color(red: 0.965, green: 0.961, blue: 0.949)
        }
    }

    public var cardBG: Color {
        switch (kit, isLight) {
        case (.nothing, false): return Color(red: 0.086, green: 0.086, blue: 0.094)
        case (.nothing, true):  return Color.white
        case (.system, false):  return Color(red: 0.149, green: 0.149, blue: 0.161)
        case (.system, true):   return Color.white
        case (.mono, false):    return Color(red: 0.106, green: 0.106, blue: 0.106)
        case (.mono, true):     return Color.white
        }
    }

    public var fieldBG: Color {
        isLight ? Color.black.opacity(0.05) : Color.white.opacity(0.07)
    }

    public var pillSelectedBG: Color {
        isLight ? Color.black.opacity(0.075) : Color.white.opacity(0.10)
    }

    public var borderColor: Color {
        isLight ? Color.black.opacity(0.10) : Color.white.opacity(0.11)
    }

    public var inkPrimary: Color {
        isLight ? Color(red: 0.082, green: 0.082, blue: 0.090) : Color(red: 0.953, green: 0.953, blue: 0.961)
    }

    public var inkSecondary: Color {
        isLight ? Color(red: 0.369, green: 0.369, blue: 0.392) : Color(red: 0.635, green: 0.635, blue: 0.667)
    }

    public var inkMuted: Color {
        isLight ? Color(red: 0.525, green: 0.525, blue: 0.553) : Color(red: 0.455, green: 0.455, blue: 0.482)
    }

    public var primaryButtonBG: Color {
        isLight ? Color(red: 0.098, green: 0.098, blue: 0.106) : Color(red: 0.949, green: 0.949, blue: 0.957)
    }

    public var primaryButtonFG: Color {
        isLight ? Color.white : Color(red: 0.075, green: 0.075, blue: 0.082)
    }

    /// Single purposeful accent per kit (used sparingly: active sidebar dot, toggle ON, active waveform)
    public var accentColor: Color {
        switch kit {
        case .nothing: return Color(red: 0.843, green: 0.098, blue: 0.129) // Nothing red
        case .system:  return Color(red: 0.0, green: 0.478, blue: 1.0)     // Apple system blue
        case .mono:    return Color(red: 0.878, green: 0.608, blue: 0.243) // Braun amber
        }
    }

    public var recordingColor: Color {
        kit == .nothing ? Color(red: 0.843, green: 0.098, blue: 0.129) : Color(red: 0.898, green: 0.545, blue: 0.204)
    }

    public var burgundyError: Color {
        Color(red: 0.780, green: 0.149, blue: 0.255)
    }

    // MARK: - Distinct Kit Geometry

    public var cardRadius: CGFloat {
        switch kit {
        case .nothing: return 12
        case .system:  return 10
        case .mono:    return 4
        }
    }

    public var controlRadius: CGFloat {
        switch kit {
        case .nothing: return 999
        case .system:  return 7
        case .mono:    return 4
        }
    }

    public var usesDottedDividers: Bool { kit == .nothing }

    // MARK: - Distinct Kit Typography (Body = 13pt regular, Zero Serifs)

    public func pageTitleFont() -> Font {
        switch kit {
        case .nothing: return .custom(FontLoader.nothingFontName, size: 22)
        case .system:  return .system(size: 22, weight: .semibold, design: .default)
        case .mono:    return .system(size: 19, weight: .semibold, design: .monospaced)
        }
    }

    public func formatPageTitle(_ raw: String) -> String {
        kit == .nothing ? raw.uppercased() : raw
    }

    public func sectionLabelFont() -> Font {
        switch kit {
        case .nothing: return .custom(FontLoader.nothingFontName, size: 11)
        case .system:  return .system(size: 11.5, weight: .semibold, design: .default)
        case .mono:    return .system(size: 11, weight: .medium, design: .monospaced)
        }
    }

    public func sectionLabelTracking() -> CGFloat {
        switch kit {
        case .nothing: return 1.2
        case .system:  return 0
        case .mono:    return 0.8
        }
    }

    public func formatSectionLabel(_ raw: String) -> String {
        kit == .system ? raw : raw.uppercased()
    }

    public func rowLabelFont() -> Font {
        switch kit {
        case .mono: return .system(size: 12.5, weight: .regular, design: .monospaced)
        case .nothing, .system: return .system(size: 13, weight: .regular, design: .default)
        }
    }

    public func bodyFont() -> Font {
        switch kit {
        case .mono: return .system(size: 12.5, weight: .regular, design: .monospaced)
        case .nothing, .system: return .system(size: 13, weight: .regular, design: .default)
        }
    }

    public func previewFont(for kitOption: DesignKit, size: CGFloat) -> Font {
        switch kitOption {
        case .nothing: return .custom(FontLoader.nothingFontName, size: size)
        case .system:  return .system(size: size, weight: .semibold, design: .default)
        case .mono:    return .system(size: size - 2, weight: .semibold, design: .monospaced)
        }
    }
}

/// Crisp tactile switch (Apple HIG / Braun).
public struct JarvisToggle: View {
    @Binding var isOn: Bool
    let tokens: ThemeTokens

    public init(isOn: Binding<Bool>, tokens: ThemeTokens) {
        self._isOn = isOn
        self.tokens = tokens
    }

    private var trackFill: Color {
        if isOn { return tokens.accentColor }
        return tokens.isLight ? Color.black.opacity(0.14) : Color.white.opacity(0.16)
    }

    public var body: some View {
        Button(action: { isOn.toggle() }) {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule(style: .continuous)
                    .fill(trackFill)
                    .frame(width: 36, height: 20)

                Circle()
                    .fill(Color.white)
                    .frame(width: 16, height: 16)
                    .padding(2)
            }
            .animation(.spring(response: 0.20, dampingFraction: 0.82), value: isOn)
        }
        .buttonStyle(.plain)
    }
}

public struct SettingIconTile: View {
    let symbol: String
    let tokens: ThemeTokens
    var accent: Bool = false

    public var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: tokens.kit == .mono ? 3 : 6, style: .continuous)
                .fill(accent ? tokens.accentColor.opacity(0.14) : tokens.fieldBG)
                .frame(width: 24, height: 24)
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(accent ? tokens.accentColor : tokens.inkSecondary)
        }
    }
}

/// Pixel-exact hairline divider (`1 / backingScaleFactor` in System/Mono, dotted in Nothing).
public struct KitDivider: View {
    let tokens: ThemeTokens

    public init(tokens: ThemeTokens) {
        self.tokens = tokens
    }

    public var body: some View {
        if tokens.usesDottedDividers {
            GeometryReader { geo in
                Path { p in
                    p.move(to: CGPoint(x: 0, y: 0.5))
                    p.addLine(to: CGPoint(x: geo.size.width, y: 0.5))
                }
                .stroke(
                    tokens.borderColor.opacity(1.2),
                    style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [1.2, 4.0])
                )
            }
            .frame(height: 1)
        } else {
            Rectangle()
                .fill(tokens.borderColor)
                .frame(height: Grid.hairline)
        }
    }
}
