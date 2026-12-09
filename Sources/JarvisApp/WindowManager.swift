import AppKit
import ApplicationServices
import Foundation
import JarvisCore

public enum WindowSnapAction: String, CaseIterable, Sendable {
    case left          // ⌘⌥← : Left 1/2 -> 2/3 -> 1/3 -> 1/2
    case right         // ⌘⌥→ : Right 1/2 -> 2/3 -> 1/3 -> 1/2
    case top           // ⌘⌥↑ : Top 1/2 -> 2/3 -> 1/3 -> 1/2
    case bottom        // ⌘⌥↓ : Bottom 1/2 -> 2/3 -> 1/3 -> 1/2
    case maximize      // ⌘⌥↩ : Full 100% -> Center 80%x86% -> Restore
    case center        // Center 76%x84%
    case restore       // ⌘⌥⌫ : Restore pre-tile frame
    case nextDisplay   // ⌃⌥⌘→ : Move to next monitor
    case prevDisplay   // ⌃⌥⌘← : Move to previous monitor
    case topLeft       // Quarter top-left
    case topRight      // Quarter top-right
    case bottomLeft    // Quarter bottom-left
    case bottomRight   // Quarter bottom-right

    public var title: String {
        switch self {
        case .left: return "Окно влево"
        case .right: return "Окно вправо"
        case .top: return "Окно вверх"
        case .bottom: return "Окно вниз"
        case .maximize: return "На весь экран"
        case .center: return "Окно по центру"
        case .restore: return "Вернуть размер окна"
        case .nextDisplay: return "На следующий экран"
        case .prevDisplay: return "На предыдущий экран"
        case .topLeft: return "Левый верхний угол"
        case .topRight: return "Правый верхний угол"
        case .bottomLeft: return "Левый нижний угол"
        case .bottomRight: return "Правый нижний угол"
        }
    }
}

public enum WindowSnapResult: Sendable {
    case ok(String)
    case error(String)
}

/// Pure native macOS Accessibility (`AXUIElement`) window manager modeled after Rectangle & Raycast:
/// - Repeated presses on ⌘⌥← / ⌘⌥→ / ⌘⌥↑ / ⌘⌥↓ smoothly cycle 1/2 -> 2/3 -> 1/3 -> 1/2
/// - Repeated press on ⌘⌥↩ cycles Maximize (100%) -> Center (80%x86%) -> Restore
/// - ⌘⌥⌫ restores the window's original pre-snap floating frame
/// - ⌃⌥⌘← / ⌃⌥⌘→ moves the window cleanly across displays keeping relative proportions
/// - Temporarily disables `AXEnhancedUserInterface` (fixes Chrome/Electron/Slack/Safari resize glitches)
/// - Uses size -> position -> size + post-clamping so min-width windows never hang off-screen
@MainActor
public final class WindowManager {
    public static let shared = WindowManager()

    private struct WindowCycleState {
        var lastAction: WindowSnapAction
        var stepIndex: Int
        var lastAppliedRect: CGRect
        var updatedAt: Date
    }

    // Private CGS window ID lookup for stable per-window tracking even when titles change
    private typealias AXGetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private let getWindowIDFn: AXGetWindowFn?

    private var savedFloatingFrames: [String: CGRect] = [:]
    private var cycleStates: [String: WindowCycleState] = [:]
    private let cycleOrderFractions: [CGFloat] = [0.5, 2.0 / 3.0, 1.0 / 3.0]
    private let fractionLabels: [String] = ["1/2", "2/3", "1/3"]

    private init() {
        if let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow") {
            self.getWindowIDFn = unsafeBitCast(sym, to: AXGetWindowFn.self)
        } else {
            self.getWindowIDFn = nil
        }
    }

    @discardableResult
    public func perform(_ action: WindowSnapAction) -> WindowSnapResult {
        guard AXIsProcessTrusted() else {
            return .error("Нужен доступ Accessibility для окон")
        }

        guard let frontApp = resolveTargetApplication() else {
            return .error("Активное окно не найдено")
        }

        let appEl = AXUIElementCreateApplication(frontApp.processIdentifier)
        AXUIElementSetMessagingTimeout(appEl, 0.35)
        guard let winEl = resolveTargetWindow(of: appEl) else {
            return .error("Окно не найдено")
        }

        // Guard against native macOS fullscreen windows
        if isFullScreen(winEl) {
            return .error("Окно в полноэкранном режиме")
        }

        guard let currentAXRect = readAXFrame(winEl) else {
            return .error("Не удалось прочитать геометрию окна")
        }

        let screens = NSScreen.screens
        guard let primaryScreen = screens.first else {
            return .error("Экран не найден")
        }
        let primaryH = primaryScreen.frame.height
        let currentCocoaRect = axToCocoa(currentAXRect, primaryHeight: primaryH)
        let activeScreen = bestScreen(for: currentCocoaRect, screens: screens) ?? primaryScreen
        let vis = activeScreen.visibleFrame

        let winKey = windowKey(pid: frontApp.processIdentifier, window: winEl)

        switch action {
        case .restore:
            guard let saved = savedFloatingFrames.removeValue(forKey: winKey) else {
                return .error("Нет сохраненного размера")
            }
            cycleStates.removeValue(forKey: winKey)
            let applied = applyAXFrame(cocoaToAX(saved, primaryHeight: primaryH), to: winEl, appElement: appEl, visibleAX: cocoaToAX(vis, primaryHeight: primaryH))
            return applied ? .ok("Размер восстановлен") : .error("Окно не изменяет размер")

        case .nextDisplay, .prevDisplay:
            guard screens.count > 1 else {
                return .error("Подключен один экран")
            }
            let curIdx = screens.firstIndex(of: activeScreen) ?? 0
            let nextIdx = (action == .nextDisplay)
                ? (curIdx + 1) % screens.count
                : (curIdx - 1 + screens.count) % screens.count
            let targetVis = screens[nextIdx].visibleFrame

            // Preserve relative position & scale across displays of different sizes
            let relX = vis.width > 0 ? (currentCocoaRect.minX - vis.minX) / vis.width : 0
            let relY = vis.height > 0 ? (currentCocoaRect.minY - vis.minY) / vis.height : 0
            let relW = vis.width > 0 ? min(1.0, currentCocoaRect.width / vis.width) : 0.7
            let relH = vis.height > 0 ? min(1.0, currentCocoaRect.height / vis.height) : 0.8

            let newW = round(targetVis.width * relW)
            let newH = round(targetVis.height * relH)
            let newX = round(max(targetVis.minX, min(targetVis.maxX - newW, targetVis.minX + targetVis.width * relX)))
            let newY = round(max(targetVis.minY, min(targetVis.maxY - newH, targetVis.minY + targetVis.height * relY)))
            let targetCocoa = CGRect(x: newX, y: newY, width: newW, height: newH)

            cycleStates.removeValue(forKey: winKey)
            let applied = applyAXFrame(cocoaToAX(targetCocoa, primaryHeight: primaryH), to: winEl, appElement: appEl, visibleAX: cocoaToAX(targetVis, primaryHeight: primaryH))
            return applied ? .ok(action == .nextDisplay ? "Следующий экран" : "Предыдущий экран") : .error("Не удалось перенести окно")

        case .left, .right, .top, .bottom:
            saveOriginalFrameIfUntiled(winKey: winKey, currentCocoaRect: currentCocoaRect, visibleFrame: vis)
            let stepIdx = nextCycleStep(for: action, winKey: winKey, currentAXRect: currentAXRect, visibleFrame: vis, primaryH: primaryH)
            let frac = cycleOrderFractions[stepIdx]
            let targetCocoa = Self.computeEdgeRect(action: action, fraction: frac, in: vis)
            let targetAX = cocoaToAX(targetCocoa, primaryHeight: primaryH)
            let applied = applyAXFrame(targetAX, to: winEl, appElement: appEl, visibleAX: cocoaToAX(vis, primaryHeight: primaryH))
            if applied {
                let finalRect = readAXFrame(winEl) ?? targetAX
                cycleStates[winKey] = WindowCycleState(lastAction: action, stepIndex: stepIdx, lastAppliedRect: finalRect, updatedAt: Date())
                return .ok("\(action.title) · \(fractionLabels[stepIdx])")
            }
            return .error("Окно не изменяет размер")

        case .maximize:
            saveOriginalFrameIfUntiled(winKey: winKey, currentCocoaRect: currentCocoaRect, visibleFrame: vis)
            let fullAX = cocoaToAX(vis, primaryHeight: primaryH)
            let centerCocoa = Self.computeCenterRect(in: vis, widthRatio: 0.80, heightRatio: 0.86)
            let centerAX = cocoaToAX(centerCocoa, primaryHeight: primaryH)

            // Cycle: Full (100%) -> Center (80% x 86%) -> Restore original frame
            if framesRoughlyMatch(currentAXRect, fullAX, tolerance: 24) {
                let applied = applyAXFrame(centerAX, to: winEl, appElement: appEl, visibleAX: fullAX)
                if applied {
                    cycleStates[winKey] = WindowCycleState(lastAction: .maximize, stepIndex: 1, lastAppliedRect: readAXFrame(winEl) ?? centerAX, updatedAt: Date())
                    return .ok("Окно по центру")
                }
                return .error("Окно не изменяет размер")
            } else if framesRoughlyMatch(currentAXRect, centerAX, tolerance: 24),
                      let saved = savedFloatingFrames.removeValue(forKey: winKey) {
                cycleStates.removeValue(forKey: winKey)
                let applied = applyAXFrame(cocoaToAX(saved, primaryHeight: primaryH), to: winEl, appElement: appEl, visibleAX: fullAX)
                return applied ? .ok("Размер восстановлен") : .error("Окно не изменяет размер")
            } else {
                let applied = applyAXFrame(fullAX, to: winEl, appElement: appEl, visibleAX: fullAX)
                if applied {
                    cycleStates[winKey] = WindowCycleState(lastAction: .maximize, stepIndex: 0, lastAppliedRect: readAXFrame(winEl) ?? fullAX, updatedAt: Date())
                    return .ok("На весь экран")
                }
                return .error("Окно не изменяет размер")
            }

        case .center:
            saveOriginalFrameIfUntiled(winKey: winKey, currentCocoaRect: currentCocoaRect, visibleFrame: vis)
            let centerCocoa = Self.computeCenterRect(in: vis, widthRatio: 0.74, heightRatio: 0.82)
            let targetAX = cocoaToAX(centerCocoa, primaryHeight: primaryH)
            cycleStates.removeValue(forKey: winKey)
            let applied = applyAXFrame(targetAX, to: winEl, appElement: appEl, visibleAX: cocoaToAX(vis, primaryHeight: primaryH))
            return applied ? .ok("Окно по центру") : .error("Окно не изменяет размер")

        case .topLeft, .topRight, .bottomLeft, .bottomRight:
            saveOriginalFrameIfUntiled(winKey: winKey, currentCocoaRect: currentCocoaRect, visibleFrame: vis)
            let targetCocoa = Self.computeQuarterRect(action: action, in: vis)
            let targetAX = cocoaToAX(targetCocoa, primaryHeight: primaryH)
            cycleStates.removeValue(forKey: winKey)
            let applied = applyAXFrame(targetAX, to: winEl, appElement: appEl, visibleAX: cocoaToAX(vis, primaryHeight: primaryH))
            return applied ? .ok(action.title) : .error("Окно не изменяет размер")
        }
    }

    // MARK: - Pure Geometry Math (Unit-Testable)

    public static func computeEdgeRect(action: WindowSnapAction, fraction: CGFloat, in vis: CGRect) -> CGRect {
        let f = min(1.0, max(0.2, fraction))
        switch action {
        case .left:
            let w = round(vis.width * f)
            return CGRect(x: round(vis.minX), y: round(vis.minY), width: w, height: round(vis.height))
        case .right:
            let w = round(vis.width * f)
            return CGRect(x: round(vis.maxX - w), y: round(vis.minY), width: w, height: round(vis.height))
        case .top:
            // In Cocoa Y-up coordinates, top half has minY = vis.maxY - h
            let h = round(vis.height * f)
            return CGRect(x: round(vis.minX), y: round(vis.maxY - h), width: round(vis.width), height: h)
        case .bottom:
            let h = round(vis.height * f)
            return CGRect(x: round(vis.minX), y: round(vis.minY), width: round(vis.width), height: h)
        default:
            return vis
        }
    }

    public static func computeCenterRect(in vis: CGRect, widthRatio: CGFloat, heightRatio: CGFloat) -> CGRect {
        let w = round(vis.width * widthRatio)
        let h = round(vis.height * heightRatio)
        let x = round(vis.minX + (vis.width - w) / 2.0)
        let y = round(vis.minY + (vis.height - h) / 2.0)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    public static func computeQuarterRect(action: WindowSnapAction, in vis: CGRect) -> CGRect {
        let w = round(vis.width / 2.0)
        let h = round(vis.height / 2.0)
        switch action {
        case .topLeft:
            return CGRect(x: round(vis.minX), y: round(vis.maxY - h), width: w, height: h)
        case .topRight:
            return CGRect(x: round(vis.maxX - w), y: round(vis.maxY - h), width: w, height: h)
        case .bottomLeft:
            return CGRect(x: round(vis.minX), y: round(vis.minY), width: w, height: h)
        case .bottomRight:
            return CGRect(x: round(vis.maxX - w), y: round(vis.minY), width: w, height: h)
        default:
            return vis
        }
    }

    // MARK: - Cycle State & Original Frame Tracking

    private func nextCycleStep(
        for action: WindowSnapAction,
        winKey: String,
        currentAXRect: CGRect,
        visibleFrame vis: CGRect,
        primaryH: CGFloat
    ) -> Int {
        // 1) Check recent cycle memory FIRST (handles apps with min-width clamping like Spotify/System Settings)
        if let prev = cycleStates[winKey],
           prev.lastAction == action,
           framesRoughlyMatch(currentAXRect, prev.lastAppliedRect, tolerance: 24) {
            return (prev.stepIndex + 1) % cycleOrderFractions.count
        }

        // 2) Fallback: detect actual live geometry against 1/2, 2/3, 1/3 (works even after app restart)
        for (idx, frac) in cycleOrderFractions.enumerated() {
            let expectedAX = cocoaToAX(Self.computeEdgeRect(action: action, fraction: frac, in: vis), primaryHeight: primaryH)
            if framesRoughlyMatch(currentAXRect, expectedAX, tolerance: 24) {
                return (idx + 1) % cycleOrderFractions.count
            }
        }
        return 0
    }

    private func saveOriginalFrameIfUntiled(winKey: String, currentCocoaRect: CGRect, visibleFrame vis: CGRect) {
        if savedFloatingFrames[winKey] != nil { return }
        if cycleStates[winKey] != nil { return }
        // Don't overwrite if already maximized
        let fullW = abs(currentCocoaRect.width - vis.width) < 24 && abs(currentCocoaRect.height - vis.height) < 24
        if !fullW {
            if savedFloatingFrames.count > 64 {
                savedFloatingFrames.removeAll()
            }
            savedFloatingFrames[winKey] = currentCocoaRect
        }
    }

    private func framesRoughlyMatch(_ a: CGRect, _ b: CGRect, tolerance: CGFloat) -> Bool {
        abs(a.minX - b.minX) <= tolerance &&
        abs(a.minY - b.minY) <= tolerance &&
        abs(a.width - b.width) <= tolerance &&
        abs(a.height - b.height) <= tolerance
    }

    // MARK: - Low-Level AXUIElement Helpers

    private func resolveTargetApplication() -> NSRunningApplication? {
        if let front = NSWorkspace.shared.frontmostApplication {
            return front
        }
        return nil
    }

    private func resolveTargetWindow(of appEl: AXUIElement) -> AXUIElement? {
        var winObj: CFTypeRef?
        if AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &winObj) == .success,
           let winObj {
            return (winObj as! AXUIElement)
        }
        if AXUIElementCopyAttributeValue(appEl, kAXMainWindowAttribute as CFString, &winObj) == .success,
           let winObj {
            return (winObj as! AXUIElement)
        }
        return nil
    }

    private func windowKey(pid: pid_t, window: AXUIElement) -> String {
        if let fn = getWindowIDFn {
            var wid: CGWindowID = 0
            if fn(window, &wid) == .success && wid != 0 {
                return "\(pid):\(wid)"
            }
        }
        var titleObj: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &titleObj)
        let title = (titleObj as? String) ?? "main"
        return "\(pid):\(title)"
    }

    private func isFullScreen(_ winEl: AXUIElement) -> Bool {
        var val: CFTypeRef?
        if AXUIElementCopyAttributeValue(winEl, "AXFullScreen" as CFString, &val) == .success,
           let num = val as? NSNumber {
            return num.boolValue
        }
        return false
    }

    private func readAXFrame(_ winEl: AXUIElement) -> CGRect? {
        var posVal: CFTypeRef?
        var sizeVal: CFTypeRef?
        guard AXUIElementCopyAttributeValue(winEl, kAXPositionAttribute as CFString, &posVal) == .success,
              AXUIElementCopyAttributeValue(winEl, kAXSizeAttribute as CFString, &sizeVal) == .success,
              let posVal, let sizeVal else {
            return nil
        }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        AXValueGetValue(posVal as! AXValue, .cgPoint, &pt)
        AXValueGetValue(sizeVal as! AXValue, .cgSize, &sz)
        return CGRect(origin: pt, size: sz)
    }

    /// Applies `targetAX` using Rectangle/Raycast's battle-tested sequence:
    /// 1) Temporarily disable `AXEnhancedUserInterface` (fixes Chrome/Electron/Slack/Safari smooth-resize bugs)
    /// 2) Set size -> set position -> set size (handles cross-monitor DPI & min-width constraints)
    /// 3) Read back actual size & clamp position inside `visibleAX` so min-width windows never overhang off-screen!
    @discardableResult
    private func applyAXFrame(_ targetAX: CGRect, to winEl: AXUIElement, appElement: AXUIElement, visibleAX: CGRect) -> Bool {
        // 1) Save & temporarily disable AXEnhancedUserInterface
        var enhancedObj: CFTypeRef?
        var wasEnhanced = false
        if AXUIElementCopyAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, &enhancedObj) == .success,
           let num = enhancedObj as? NSNumber, num.boolValue {
            wasEnhanced = true
            AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
        }
        defer {
            if wasEnhanced {
                AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            }
        }

        // 2) Size -> Position -> Size
        var sz = targetAX.size
        var pt = targetAX.origin
        if let sizeVal = AXValueCreate(.cgSize, &sz) {
            AXUIElementSetAttributeValue(winEl, kAXSizeAttribute as CFString, sizeVal)
        }
        let posErr: AXError
        if let posVal = AXValueCreate(.cgPoint, &pt) {
            posErr = AXUIElementSetAttributeValue(winEl, kAXPositionAttribute as CFString, posVal)
        } else {
            posErr = .failure
        }
        let sizeErr: AXError
        if let sizeVal = AXValueCreate(.cgSize, &sz) {
            sizeErr = AXUIElementSetAttributeValue(winEl, kAXSizeAttribute as CFString, sizeVal)
        } else {
            sizeErr = .failure
        }

        // 3) Read back actual size: if app enforced a larger minWidth/minHeight, pull position cleanly back inside visibleAX
        if let actual = readAXFrame(winEl) {
            var clampedX = actual.minX
            var clampedY = actual.minY
            if actual.maxX > visibleAX.maxX + 2 {
                clampedX = max(visibleAX.minX, visibleAX.maxX - actual.width)
            }
            if actual.maxY > visibleAX.maxY + 2 {
                clampedY = max(visibleAX.minY, visibleAX.maxY - actual.height)
            }
            if abs(clampedX - actual.minX) > 2 || abs(clampedY - actual.minY) > 2 {
                var fixedPt = CGPoint(x: round(clampedX), y: round(clampedY))
                if let fixedVal = AXValueCreate(.cgPoint, &fixedPt) {
                    AXUIElementSetAttributeValue(winEl, kAXPositionAttribute as CFString, fixedVal)
                }
            }
        }

        return posErr == .success || sizeErr == .success
    }

    private func cocoaToAX(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(
            x: round(rect.minX),
            y: round(primaryHeight - rect.maxY),
            width: round(rect.width),
            height: round(rect.height)
        )
    }

    private func axToCocoa(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.minX,
            y: primaryHeight - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    private func bestScreen(for cocoaRect: CGRect, screens: [NSScreen]) -> NSScreen? {
        var best: NSScreen? = nil
        var bestArea: CGFloat = -1
        for scr in screens {
            let inter = scr.frame.intersection(cocoaRect)
            let area = inter.isNull ? 0 : (inter.width * inter.height)
            if area > bestArea {
                bestArea = area
                best = scr
            }
        }
        return best
    }

    // MARK: - Window Scene Frame Helpers

    public func captureVisibleStandardWindows() -> [SavedWindowEntry] {
        guard AXIsProcessTrusted() else { return [] }
        let screens = NSScreen.screens
        guard let primaryScreen = screens.first else { return [] }
        let primaryH = primaryScreen.frame.height
        let ownPID = getpid()

        let excludedBundles: Set<String> = [
            "com.bitwarden.desktop",
            "com.1password.1password",
            "com.apple.SecurityAgent",
            "com.apple.loginwindow",
            "com.apple.controlcenter",
            "com.apple.notificationcenterui",
            "com.apple.dock"
        ]

        // Preserve real per-window interleaved front-to-back Z-order from CGWindowListCopyWindowInfo
        guard let cgList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        struct CandidateAXWindow {
            let axRect: CGRect
            let title: String
            let perAppIdx: Int
            var used: Bool
        }

        struct AppAXInventory {
            let bundleID: String
            let appName: String
            let appPath: String?
            var windows: [CandidateAXWindow]
            var emittedCount: Int
        }

        var inventories: [pid_t: AppAXInventory] = [:]
        var blockedPIDs = Set<pid_t>()
        var pidOrder: [pid_t] = []

        func loadInventory(for pid: pid_t) -> AppAXInventory? {
            if let cached = inventories[pid] { return cached }
            if blockedPIDs.contains(pid) { return nil }
            guard let app = NSRunningApplication(processIdentifier: pid),
                  app.activationPolicy == .regular,
                  !app.isHidden,
                  let bundleID = app.bundleIdentifier,
                  bundleID != Bundle.main.bundleIdentifier,
                  !excludedBundles.contains(bundleID) else {
                blockedPIDs.insert(pid)
                return nil
            }

            let appName = app.localizedName ?? bundleID
            let appPath = app.bundleURL?.path
            let appEl = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appEl, 0.35)

            var winsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &winsRef) == .success,
                  let axWins = winsRef as? [AXUIElement] else {
                blockedPIDs.insert(pid)
                return nil
            }

            var candidates: [CandidateAXWindow] = []
            var perAppIdx = 0
            for win in axWins {
                var minRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(win, kAXMinimizedAttribute as CFString, &minRef) == .success,
                   (minRef as? NSNumber)?.boolValue == true {
                    continue
                }
                if isFullScreen(win) { continue }

                var roleRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(win, kAXSubroleAttribute as CFString, &roleRef) == .success,
                   let subrole = roleRef as? String,
                   subrole != (kAXStandardWindowSubrole as String) {
                    continue
                }

                guard let axRect = readAXFrame(win), axRect.width >= 160, axRect.height >= 120 else {
                    continue
                }

                var titleRef: CFTypeRef?
                let winTitle = (AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &titleRef) == .success)
                    ? ((titleRef as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
                    : ""

                candidates.append(CandidateAXWindow(axRect: axRect, title: winTitle, perAppIdx: perAppIdx, used: false))
                perAppIdx += 1
            }

            guard !candidates.isEmpty else {
                blockedPIDs.insert(pid)
                return nil
            }
            let inv = AppAXInventory(bundleID: bundleID, appName: appName, appPath: appPath, windows: candidates, emittedCount: 0)
            inventories[pid] = inv
            pidOrder.append(pid)
            return inv
        }

        var entries: [SavedWindowEntry] = []
        var zOrder = 0

        func appendEntry(inv: AppAXInventory, cand: CandidateAXWindow) -> Bool {
            let cocoaRect = axToCocoa(cand.axRect, primaryHeight: primaryH)
            let scr = bestScreen(for: cocoaRect, screens: screens) ?? primaryScreen
            let dispIdx = screens.firstIndex(of: scr) ?? 0
            let vis = scr.visibleFrame
            guard vis.width > 0, vis.height > 0 else { return false }

            let normX = min(1.0, max(0.0, Double((cocoaRect.minX - vis.minX) / vis.width)))
            let normY = min(1.0, max(0.0, Double((cocoaRect.minY - vis.minY) / vis.height)))
            let normW = min(1.0, max(0.10, Double(cocoaRect.width / vis.width)))
            let normH = min(1.0, max(0.10, Double(cocoaRect.height / vis.height)))

            entries.append(SavedWindowEntry(
                bundleID: inv.bundleID,
                appName: inv.appName,
                appPath: inv.appPath,
                windowTitleHint: String(cand.title.prefix(100)),
                windowIndex: cand.perAppIdx,
                displayIndex: dispIdx,
                normX: normX,
                normY: normY,
                normW: normW,
                normH: normH,
                zOrder: zOrder
            ))
            zOrder += 1
            return true
        }

        // 1) Walk individual CGWindow entries front-to-back so interleaved apps keep exact per-window Z-order
        for cgEntry in cgList {
            if entries.count >= 18 { break }
            guard let pid = cgEntry[kCGWindowOwnerPID as String] as? Int32, pid != ownPID,
                  let layer = cgEntry[kCGWindowLayer as String] as? Int, layer == 0,
                  var inv = loadInventory(for: pid),
                  inv.emittedCount < 4 else {
                continue
            }

            let cgBounds: CGRect? = {
                guard let dict = cgEntry[kCGWindowBounds as String] as? NSDictionary else { return nil }
                return CGRect(dictionaryRepresentation: dict)
            }()
            if let b = cgBounds, (b.width < 140 || b.height < 100) {
                continue
            }
            let cgTitle = ((cgEntry[kCGWindowName as String] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

            var bestIdx: Int? = nil
            var bestDist: CGFloat = .greatestFiniteMagnitude
            for (idx, cand) in inv.windows.enumerated() where !cand.used {
                if let b = cgBounds {
                    let dist = abs(cand.axRect.minX - b.minX)
                        + abs(cand.axRect.minY - b.minY)
                        + abs(cand.axRect.width - b.width)
                        + abs(cand.axRect.height - b.height)
                    let titleBonus: CGFloat = (!cgTitle.isEmpty && cand.title == cgTitle) ? -25.0 : 0
                    if dist <= 64.0 && (dist + titleBonus) < bestDist {
                        bestDist = dist + titleBonus
                        bestIdx = idx
                    }
                } else if !cgTitle.isEmpty && cand.title == cgTitle {
                    bestIdx = idx
                    break
                }
            }

            if let matchIdx = bestIdx {
                inv.windows[matchIdx].used = true
                if appendEntry(inv: inv, cand: inv.windows[matchIdx]) {
                    inv.emittedCount += 1
                }
                inventories[pid] = inv
            }
        }

        // 2) Append any remaining visible standard AX windows not matched by CGWindowBounds
        for pid in pidOrder {
            if entries.count >= 18 { break }
            guard var inv = inventories[pid] else { continue }
            for idx in inv.windows.indices where !inv.windows[idx].used && inv.emittedCount < 4 {
                inv.windows[idx].used = true
                if appendEntry(inv: inv, cand: inv.windows[idx]) {
                    inv.emittedCount += 1
                }
                if entries.count >= 18 { break }
            }
            inventories[pid] = inv
        }

        return entries
    }

    @discardableResult
    public func restoreWindowEntries(_ entries: [SavedWindowEntry]) -> Int {
        guard AXIsProcessTrusted(), !entries.isEmpty else { return 0 }
        let screens = NSScreen.screens
        guard let primaryScreen = screens.first else { return 0 }
        let primaryH = primaryScreen.frame.height

        struct ResolvedWindowTarget {
            let entry: SavedWindowEntry
            let app: NSRunningApplication
            let appEl: AXUIElement
            let winEl: AXUIElement
        }

        // 1) Resolve each SavedWindowEntry to its concrete AXUIElement per bundleID (so multi-window apps don't collide)
        let grouped = Dictionary(grouping: entries.enumerated().map { ($0.offset, $0.element) }, by: { $0.1.bundleID })
        var resolvedByOriginalIndex: [Int: ResolvedWindowTarget] = [:]

        for (bid, indexedAppEntries) in grouped {
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first else {
                continue
            }
            app.unhide()
            let appEl = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(appEl, 0.35)
            var winsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &winsRef) == .success,
                  let axWins = winsRef as? [AXUIElement], !axWins.isEmpty else {
                continue
            }

            var standardWins: [AXUIElement] = []
            for w in axWins where !isFullScreen(w) {
                var roleRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(w, kAXSubroleAttribute as CFString, &roleRef) == .success,
                   let subrole = roleRef as? String,
                   subrole != (kAXStandardWindowSubrole as String) {
                    continue
                }
                standardWins.append(w)
            }
            guard !standardWins.isEmpty else { continue }

            let liveTitles: [String] = standardWins.map { w in
                var tRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &tRef) == .success,
                   let t = tRef as? String {
                    return t.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                return ""
            }

            let bindingInput = indexedAppEntries.map { (originalIndex: $0.0, entry: $0.1) }
            let boundIndices = WindowSceneZOrder.matchWindowsByTitleAndIndex(
                savedEntries: bindingInput,
                liveWindowTitles: liveTitles
            )
            for (origIdx, item) in indexedAppEntries {
                guard let wIdx = boundIndices[origIdx], wIdx >= 0, wIdx < standardWins.count else { continue }
                resolvedByOriginalIndex[origIdx] = ResolvedWindowTarget(
                    entry: item,
                    app: app,
                    appEl: appEl,
                    winEl: standardWins[wIdx]
                )
            }
        }

        // 2) Order individual windows strictly back-to-front by `zOrder` (deepest first, zOrder == 0 frontmost LAST!)
        let backToFrontIndices = entries.indices.sorted { lhs, rhs in
            let a = entries[lhs]
            let b = entries[rhs]
            if a.zOrder != b.zOrder { return a.zOrder > b.zOrder }
            if a.windowIndex != b.windowIndex { return a.windowIndex > b.windowIndex }
            return lhs > rhs
        }
        let orderedTargets = backToFrontIndices.compactMap { resolvedByOriginalIndex[$0] }
        guard !orderedTargets.isEmpty else { return 0 }

        var restoredCount = 0
        var prevPID: pid_t? = nil

        for (idx, target) in orderedTargets.enumerated() {
            let item = target.entry
            let winEl = target.winEl
            let appEl = target.appEl

            AXUIElementSetAttributeValue(winEl, kAXMinimizedAttribute as CFString, kCFBooleanFalse)

            let targetScreen = (item.displayIndex >= 0 && item.displayIndex < screens.count)
                ? screens[item.displayIndex]
                : (NSScreen.main ?? primaryScreen)
            let vis = targetScreen.visibleFrame
            let targetCocoa = Self.denormalizeRect(
                normX: item.normX,
                normY: item.normY,
                normW: item.normW,
                normH: item.normH,
                in: vis
            )
            let targetAX = cocoaToAX(targetCocoa, primaryHeight: primaryH)
            let visAX = cocoaToAX(vis, primaryHeight: primaryH)
            if applyAXFrame(targetAX, to: winEl, appElement: appEl, visibleAX: visAX) {
                restoredCount += 1
            }

            if let prevPID, prevPID != target.app.processIdentifier {
                usleep(8_000)
            }
            prevPID = target.app.processIdentifier

            // Raise individual windows via Accessibility Z-order WITHOUT activating intermediate apps (zero focus flicker!).
            // Activate ONLY once on the single topmost final window (`idx == orderedTargets.count - 1`).
            if idx == orderedTargets.count - 1 {
                AXUIElementSetAttributeValue(winEl, kAXMainAttribute as CFString, kCFBooleanTrue)
                AXUIElementPerformAction(winEl, kAXRaiseAction as CFString)
                target.app.activate(options: [])
                AXUIElementSetAttributeValue(winEl, kAXMainAttribute as CFString, kCFBooleanTrue)
                AXUIElementPerformAction(winEl, kAXRaiseAction as CFString)
            } else {
                AXUIElementPerformAction(winEl, kAXRaiseAction as CFString)
            }
        }

        return restoredCount
    }

    public static func denormalizeRect(normX: Double, normY: Double, normW: Double, normH: Double, in vis: CGRect) -> CGRect {
        let w = round(vis.width * CGFloat(min(1.0, max(0.10, normW))))
        let h = round(vis.height * CGFloat(min(1.0, max(0.10, normH))))
        let rawX = vis.minX + vis.width * CGFloat(min(1.0, max(0.0, normX)))
        let rawY = vis.minY + vis.height * CGFloat(min(1.0, max(0.0, normY)))
        let clampedX = round(max(vis.minX, min(vis.maxX - w, rawX)))
        let clampedY = round(max(vis.minY, min(vis.maxY - h, rawY)))
        return CGRect(x: clampedX, y: clampedY, width: w, height: h)
    }
}

// MARK: - Feature 5: Named Window Scenes ("Сцены окон": "сохрани сцену Код", "режим кода", "сцена созвон")

public struct WindowScene: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public var name: String
    public var windows: [SavedWindowEntry]
    public var updatedAt: Date

    public init(id: String = ULID.generate(), name: String, windows: [SavedWindowEntry], updatedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.windows = windows
        self.updatedAt = updatedAt
    }

    public var appNamesSummary: String {
        var unique: [String] = []
        for w in windows where !unique.contains(w.appName) {
            unique.append(w.appName)
        }
        return unique.prefix(4).joined(separator: ", ")
    }
}

@MainActor
public final class WindowSceneManager: ObservableObject {
    public static let shared = WindowSceneManager()

    @Published public private(set) var scenes: [WindowScene] = []
    @Published public var newSceneDraftName: String = ""

    private let fileURL: URL

    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? JarvisPaths().windowScenesFile
        loadFromDisk()
    }

    public func loadFromDisk() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([WindowScene].self, from: data) else {
            scenes = []
            return
        }
        scenes = decoded.sorted { $0.updatedAt > $1.updatedAt }
    }

    private func saveToDisk() {
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(scenes) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    @discardableResult
    public func saveCurrentScene(named rawName: String) -> WindowSnapResult {
        guard AXIsProcessTrusted() else {
            return .error("Нужен доступ Accessibility для сцен окон")
        }
        let cleanName = Self.cleanSceneName(rawName)
        guard !cleanName.isEmpty else {
            return .error("Укажите название сцены")
        }

        let captured = WindowManager.shared.captureVisibleStandardWindows()
        guard !captured.isEmpty else {
            return .error("Нет открытых окон для сохранения")
        }

        return upsertScene(named: cleanName, windows: captured)
    }

    @discardableResult
    public func upsertScene(named rawName: String, windows: [SavedWindowEntry]) -> WindowSnapResult {
        let cleanName = Self.cleanSceneName(rawName)
        guard !cleanName.isEmpty, !windows.isEmpty else {
            return .error("Пустая сцена")
        }

        // Match strictly by exact case-insensitive normalized name on save so "Работа" never overwrites "Работа дома"!
        if let existingIdx = scenes.firstIndex(where: { $0.name.lowercased() == cleanName.lowercased() }) {
            scenes[existingIdx].name = cleanName
            scenes[existingIdx].windows = windows
            scenes[existingIdx].updatedAt = Date()
        } else {
            scenes.insert(WindowScene(name: cleanName, windows: windows), at: 0)
        }
        scenes.sort { $0.updatedAt > $1.updatedAt }
        saveToDisk()
        return .ok("Сцена «\(cleanName)» · \(windows.count) ок.")
    }

    public func deleteScene(id: String) {
        scenes.removeAll { $0.id == id }
        saveToDisk()
    }

    @discardableResult
    public func deleteScene(matching query: String) -> Bool {
        guard let hit = findScene(matching: query) else { return false }
        deleteScene(id: hit.id)
        return true
    }

    public func findScene(matching rawQuery: String) -> WindowScene? {
        let q = Self.cleanSceneName(rawQuery)
        guard !q.isEmpty else { return nil }
        // 1) Exact case-insensitive match
        if let exact = scenes.first(where: { $0.name.lowercased() == q.lowercased() }) {
            return exact
        }
        // 2) Full word-count-preserving Russian stem match ("кода" <-> "Код", "работы дома" <-> "Работа дома")
        if let stemExact = scenes.first(where: { Self.matchesSceneName(query: q, sceneName: $0.name) }) {
            return stemExact
        }
        // 3) Unambiguous single-token match against multi-word scene name ONLY when exactly 1 scene contains that stemmed word
        let qWords = q.lowercased().split(whereSeparator: { $0.isWhitespace }).map { Self.russianStem(String($0)) }
        if qWords.count == 1, let qw = qWords.first, qw.count >= 3 {
            let candidates = scenes.filter { sc in
                let sWords = Self.cleanSceneName(sc.name).lowercased()
                    .split(whereSeparator: { $0.isWhitespace })
                    .map { Self.russianStem(String($0)) }
                return sWords.contains(qw)
            }
            if candidates.count == 1 {
                return candidates[0]
            }
        }
        return nil
    }

    public func activateScene(matching rawQuery: String) async -> WindowSnapResult {
        guard AXIsProcessTrusted() else {
            return .error("Нужен доступ Accessibility для сцен окон")
        }
        guard let scene = findScene(matching: rawQuery) else {
            return .error("Сцена «\(Self.cleanSceneName(rawQuery))» не найдена")
        }
        return await activateScene(scene)
    }

    public func activateScene(_ scene: WindowScene) async -> WindowSnapResult {
        guard AXIsProcessTrusted() else {
            return .error("Нужен доступ Accessibility для сцен окон")
        }
        guard !scene.windows.isEmpty else {
            return .error("В сцене нет окон")
        }

        // 1) Launch any missing applications in the scene
        var launchedAny = false
        let uniqueBundles = Set(scene.windows.map(\.bundleID))
        for bid in uniqueBundles {
            if NSRunningApplication.runningApplications(withBundleIdentifier: bid).isEmpty {
                let sample = scene.windows.first { $0.bundleID == bid }
                let appURL: URL? = sample?.appPath.flatMap { FileManager.default.fileExists(atPath: $0) ? URL(fileURLWithPath: $0) : nil }
                    ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid)
                if let appURL {
                    let cfg = NSWorkspace.OpenConfiguration()
                    cfg.activates = false
                    _ = try? await NSWorkspace.shared.openApplication(at: appURL, configuration: cfg)
                    launchedAny = true
                }
            }
        }

        if launchedAny {
            // Poll up to ~2.25s until newly launched apps not only spawn their process,
            // but actually expose at least one AXWindow ready to be positioned!
            for _ in 0..<15 {
                try? await Task.sleep(for: .milliseconds(150))
                let allHaveWindows = uniqueBundles.allSatisfy { bid in
                    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first else {
                        return false
                    }
                    return Self.appExposesAnyAXWindow(pid: app.processIdentifier)
                }
                if allHaveWindows {
                    try? await Task.sleep(for: .milliseconds(120))
                    break
                }
            }
        }

        // 2) Restore normalized window frames across displays
        let count = WindowManager.shared.restoreWindowEntries(scene.windows)
        if count > 0 {
            return .ok("Сцена «\(scene.name)» · \(count) ок.")
        }
        return .error("Не удалось расставить окна сцены «\(scene.name)»")
    }

    // MARK: - Russian Inflection-Tolerant Scene Name Matcher ("кода" <-> "Код", "созвона" <-> "Созвон")

    public static func cleanSceneName(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{0451}", with: "е")
            .replacingOccurrences(of: "\u{0401}", with: "Е")
            .replacingOccurrences(of: "\"", with: "")
            .replacingOccurrences(of: "«", with: "")
            .replacingOccurrences(of: "»", with: "")
    }

    public static func russianStem(_ word: String) -> String {
        let lower = word.lowercased().replacingOccurrences(of: "\u{0451}", with: "е")
        guard lower.count >= 4 else { return lower }
        let suffixes = ["ами", "ями", "ому", "ему", "ого", "его", "ой", "ей", "ом", "ем", "ам", "ям", "ах", "ях", "ов", "ев", "ии", "ия", "ию", "у", "ю", "а", "я", "е", "ы", "и"]
        for suf in suffixes where lower.hasSuffix(suf) && (lower.count - suf.count) >= 3 {
            return String(lower.dropLast(suf.count))
        }
        return lower
    }

    private static func appExposesAnyAXWindow(pid: pid_t) -> Bool {
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.25)
        var winsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &winsRef) == .success,
              let wins = winsRef as? [AXUIElement] else {
            return false
        }
        return !wins.isEmpty
    }

    public static func matchesSceneName(query: String, sceneName: String) -> Bool {
        let q = cleanSceneName(query).lowercased()
        let s = cleanSceneName(sceneName).lowercased()
        guard !q.isEmpty, !s.isEmpty else { return false }
        if q == s { return true }

        let qWords = q.split(whereSeparator: { $0.isWhitespace }).map { russianStem(String($0)) }
        let sWords = s.split(whereSeparator: { $0.isWhitespace }).map { russianStem(String($0)) }
        return qWords == sWords
    }
}
