import AppKit
import Carbon
import SwiftUI

final class CommandBarPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Calm, top-pinned Command Bar panel (Cmd+Space, replaces Raycast & Spotlight):
/// - Anchors its top edge at ergonomic upper-center (22% down from top of active visibleFrame)
///   and expands cleanly downward so the input bar never jumps and hit #1 sits right under the caret
/// - Uses direct frame + autoresizingMask (no AutoLayout constraints fighting `sizingOptions = []`)
///   plus single-source `vm.commandBarHeight` so SwiftUI and AppKit never desync or clip
/// - Tracks live macOS system appearance via `NSApp.effectiveAppearance` (works in Dark, Light, and Auto)
@MainActor
final class CommandBarPanelController: NSObject, NSWindowDelegate {
    private let panel: CommandBarPanel
    private let containerView: NSView
    private let hosting: NSHostingView<CommandBarView>
    private let backdropView: NSVisualEffectView
    private let vm: IslandViewModel
    private var pinnedTopY: CGFloat = 0
    private var pinnedCenterX: CGFloat = 0
    private var activeVisibleFrame: NSRect = .zero
    private var isProgrammaticResize: Bool = false
    private var lastShownAt: Date = .distantPast
    private var previousApp: NSRunningApplication?
    nonisolated(unsafe) private var keyMonitor: Any?

    private static let barWidth: CGFloat = CommandBarView.width

    init(viewModel: IslandViewModel) {
        self.vm = viewModel

        let initialRect = NSRect(x: 0, y: 0, width: Self.barWidth, height: CommandBarView.inputHeight)
        let panel = CommandBarPanel(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false

        self.panel = panel

        let container = NSView(frame: NSRect(origin: .zero, size: initialRect.size))
        container.autoresizingMask = [.width, .height]
        container.wantsLayer = true
        container.layer?.cornerRadius = 16
        container.layer?.cornerCurve = .continuous
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 0.5

        let vev = NSVisualEffectView(frame: container.bounds)
        vev.material = .hudWindow
        vev.blendingMode = .behindWindow
        vev.state = .active
        vev.autoresizingMask = [.width, .height]
        container.addSubview(vev)

        let hosting = NSHostingView(rootView: CommandBarView(vm: viewModel))
        hosting.sizingOptions = []
        hosting.translatesAutoresizingMaskIntoConstraints = true
        hosting.frame = vev.bounds
        hosting.autoresizingMask = [.width, .height]
        vev.addSubview(hosting)

        self.containerView = container
        self.hosting = hosting
        self.backdropView = vev
        super.init()
        panel.delegate = self
        panel.contentView = container

        viewModel.onCommandBarChanged = { [weak self] open in
            if open {
                self?.show()
            } else {
                self?.hide()
            }
        }
        viewModel.onCommandBarContentResized = { [weak self] in
            self?.resizeToFitContent()
        }

        installKeyMonitor()
    }

    deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    private func isMacOSDarkMode() -> Bool {
        NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    func show() {
        lastShownAt = Date()
        if let front = NSWorkspace.shared.frontmostApplication,
           front.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousApp = front
        } else {
            previousApp = nil
        }

        syncSystemAppearance()
        anchorToActiveScreen()
        resizeToFitContent()

        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        focusSearchTextField()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.vm.isCommandBarOpen else { return }
            self.resizeToFitContent()
            self.panel.makeKeyAndOrderFront(nil)
            self.focusSearchTextField()
        }
    }

    func hide() {
        if panel.isVisible {
            panel.orderOut(nil)
        }
        if let prev = previousApp, !prev.isTerminated {
            previousApp = nil
            let mainKey = NSApp.windows.contains { $0.isVisible && $0 !== panel && $0.isKeyWindow && $0.canBecomeMain }
            if !mainKey {
                prev.activate(options: [])
            }
        } else {
            previousApp = nil
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard Date().timeIntervalSince(lastShownAt) > 0.25 else { return }
        if vm.isCommandBarOpen {
            vm.closeCommandBar()
        }
    }

    func windowDidMove(_ notification: Notification) {
        guard !isProgrammaticResize, panel.isVisible else { return }
        pinnedCenterX = round(panel.frame.midX)
        pinnedTopY = round(panel.frame.maxY)
    }

    private func syncSystemAppearance() {
        let dark = isMacOSDarkMode()
        if vm.commandBarIsDark != dark {
            vm.commandBarIsDark = dark
        }
        panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        updateChromeStyle(isDark: dark)
    }

    private func updateChromeStyle(isDark: Bool) {
        let r: CGFloat = vm.designKit == .mono ? 8 : 16
        containerView.layer?.cornerRadius = r
        if vm.commandBarMode == .webSearch {
            containerView.layer?.borderWidth = 0.95
            containerView.layer?.borderColor = NSColor(
                calibratedRed: 0.36,
                green: 0.66,
                blue: 0.98,
                alpha: isDark ? 0.52 : 0.62
            ).cgColor
        } else {
            containerView.layer?.borderWidth = 0.5
            containerView.layer?.borderColor = (isDark
                ? NSColor.white.withAlphaComponent(0.10)
                : NSColor.black.withAlphaComponent(0.10)).cgColor
        }
    }

    private func anchorToActiveScreen() {
        let mouseLoc = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first!
        activeVisibleFrame = screen.visibleFrame
        pinnedCenterX = round(activeVisibleFrame.midX)
        // Classic ergonomic macOS launcher anchor: 22% down from top of visible screen, growing downward
        pinnedTopY = round(activeVisibleFrame.maxY - round(activeVisibleFrame.height * 0.22))
    }

    private func resizeToFitContent() {
        updateChromeStyle(isDark: vm.commandBarIsDark)

        let vf = activeVisibleFrame.width > 0
            ? activeVisibleFrame
            : (NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900))
        let maxSafeH = max(CommandBarView.inputHeight, vf.height - 96)
        let clampedH = round(min(vm.commandBarHeight, maxSafeH))

        let x = round((pinnedCenterX > 0 ? pinnedCenterX : vf.midX) - Self.barWidth / 2.0)
        let topAnchor = pinnedTopY > 0 ? pinnedTopY : round(vf.maxY - round(vf.height * 0.22))
        let y = round(max(vf.minY + 32, topAnchor - clampedH))
        let targetRect = NSRect(x: x, y: y, width: Self.barWidth, height: clampedH)

        if panel.frame != targetRect {
            isProgrammaticResize = true
            panel.setFrame(targetRect, display: true)
            isProgrammaticResize = false
            let bounds = NSRect(origin: .zero, size: targetRect.size)
            containerView.frame = bounds
            backdropView.frame = bounds
            hosting.frame = bounds
            containerView.layoutSubtreeIfNeeded()
            backdropView.layoutSubtreeIfNeeded()
            hosting.layoutSubtreeIfNeeded()
            panel.invalidateShadow()
        }
    }

    private func focusSearchTextField() {
        if let tf = findTextField(in: hosting) {
            panel.makeFirstResponder(tf)
            if let editor = panel.fieldEditor(false, for: tf) as? NSTextView {
                let len = (tf.stringValue as NSString).length
                editor.selectedRange = NSRange(location: len, length: 0)
            }
        }
    }

    private func findTextField(in view: NSView) -> NSTextField? {
        if let tf = view as? NSTextField, tf.isEditable { return tf }
        for sub in view.subviews {
            if let hit = findTextField(in: sub) { return hit }
        }
        return nil
    }

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.vm.isCommandBarOpen, self.panel.isKeyWindow else { return event }

            if let tv = self.panel.firstResponder as? NSTextView, tv.hasMarkedText() {
                return event
            }

            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

            if event.keyCode == UInt16(kVK_Escape) {
                self.vm.handleCommandBarEscape()
                if self.vm.isCommandBarOpen {
                    self.focusSearchTextField()
                }
                return nil
            }
            if event.keyCode == UInt16(kVK_DownArrow) || (event.keyCode == UInt16(kVK_ANSI_N) && mods == .control) {
                self.vm.moveCommandSelection(delta: 1)
                return nil
            }
            if event.keyCode == UInt16(kVK_UpArrow) || (event.keyCode == UInt16(kVK_ANSI_P) && mods == .control) {
                self.vm.moveCommandSelection(delta: -1)
                return nil
            }
            if event.keyCode == UInt16(kVK_LeftArrow) && mods.isEmpty {
                if self.vm.handleCommandBarHorizontalArrow(delta: -1) {
                    return nil
                }
            }
            if event.keyCode == UInt16(kVK_RightArrow) && mods.isEmpty {
                if self.vm.handleCommandBarHorizontalArrow(delta: 1) {
                    return nil
                }
            }
            if event.keyCode == UInt16(kVK_Tab) && (mods.isEmpty || mods == .shift) {
                self.vm.toggleCommandBarTabMode()
                self.focusSearchTextField()
                return nil
            }
            if event.keyCode == UInt16(kVK_ANSI_R) && mods == .command {
                AmbientPulseEngine.shared.refreshRadarNow()
                self.vm.sound.play(.capture)
                return nil
            }
            if (event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter)),
               mods.contains(.command) {
                self.vm.saveCommandQueryAsNote()
                return nil
            }
            if event.keyCode == UInt16(kVK_ANSI_C) && mods == .command {
                let hasTextSelection = (self.panel.firstResponder as? NSTextView)?.selectedRange().length ?? 0 > 0
                if !hasTextSelection {
                    self.vm.copySelectedCommandBarItem()
                    return nil
                }
            }
            if mods == .command {
                let digitKeys: [Int: Int] = [
                    kVK_ANSI_1: 0, kVK_ANSI_2: 1, kVK_ANSI_3: 2,
                    kVK_ANSI_4: 3, kVK_ANSI_5: 4, kVK_ANSI_6: 5,
                    kVK_ANSI_7: 6, kVK_ANSI_8: 7, kVK_ANSI_9: 8
                ]
                if let targetIdx = digitKeys[Int(event.keyCode)] {
                    self.vm.executeCommandBarItem(at: targetIdx)
                    return nil
                }
            }
            if event.keyCode == UInt16(kVK_ANSI_V), mods == .command {
                let pb = NSPasteboard.general
                if pb.string(forType: .string) == nil,
                   let payload = PasteboardPayloadExtractor.extract(from: pb, allowPlainText: false) {
                    self.vm.closeCommandBar()
                    self.vm.handleDropPayload(payload)
                    return nil
                }
            }
            return event
        }
    }
}
