import AppKit
import SwiftUI

final class JarvisPanel: NSPanel {
    var allowsKeyFocus: Bool = false
    override var canBecomeKey: Bool { allowsKeyFocus }
    override var canBecomeMain: Bool { false }
}

private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Canonical fixed-canvas macOS overlay controller:
/// - Allocates ONE fixed transparent NSPanel canvas (`560×176` detached, `560×156` docked).
/// - NEVER resizes `panel.frame` during state transitions (listening -> thinking -> success -> error -> idle),
///   eliminating AppKit/SwiftUI double-animation frame jumps completely.
/// - SwiftUI owns all composited opacity/scale/morph transitions around a rock-solid pixel anchor.
@MainActor
final class NotchPanelController {
    private let panel: JarvisPanel
    private let vm: IslandViewModel
    private var dragWakeMonitor: DragWakeMonitor?
    private var dragStartOrigin: NSPoint?
    private var customFloatingOrigin: NSPoint?
    nonisolated(unsafe) private var screenObserver: NSObjectProtocol?
    nonisolated(unsafe) private var escapeMonitor: Any?

    init(viewModel: IslandViewModel) {
        self.vm = viewModel

        let initialRect = Self.fixedCanvasFrame(detached: viewModel.isDetached, customOrigin: nil)
        let panel = JarvisPanel(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isMovableByWindowBackground = false
        panel.hidesOnDeactivate = false

        self.panel = panel

        let rootView = IslandRootView(
            vm: viewModel,
            onDragTearChanged: { [weak self] translation in self?.handleDragChanged(translation) },
            onDragTearEnded: { [weak self] translation in self?.handleDragEnded(translation) }
        )
        let hosting = FirstMouseHostingView(rootView: rootView)
        let dropContainer = JarvisDropContainerView(
            contentView: hosting,
            isDropActive: { [weak viewModel] in viewModel?.state == .dropzone },
            onHoverChanged: { [weak viewModel] hovering, normX, kind, urls in
                viewModel?.setDropTargetHovered(hovering, normalizedX: normX, mediaKind: kind, urls: urls)
            },
            onPayloadDropped: { [weak viewModel] payload, normX, optionHeld in
                viewModel?.handleSmartDrop(payload, normalizedX: normX, optionHeld: optionHeld)
            }
        )
        panel.contentView = dropContainer

        self.dragWakeMonitor = DragWakeMonitor(
            onWakeDropzone: { [weak viewModel] mediaKind, urls in viewModel?.beginAutoWakeDropzone(mediaKind: mediaKind, urls: urls) },
            onEndDropzone: { [weak viewModel] in viewModel?.endAutoWakeDropzone() }
        )

        viewModel.onOverlayStateChanged = { [weak self] shouldActivate in
            self?.syncVisibility(activate: shouldActivate)
        }
        viewModel.onDockModeChanged = { [weak self] in
            self?.applyFixedFrameForCurrentMode()
            self?.syncVisibility(activate: false)
        }
        viewModel.onResetFloatingPosition = { [weak self] in
            self?.customFloatingOrigin = nil
            self?.applyFixedFrameForCurrentMode()
        }

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.customFloatingOrigin = nil
                self?.applyFixedFrameForCurrentMode()
            }
        }

        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 { // Escape
                if self.vm.isRecordingShortcut {
                    self.vm.setRecordingShortcut(false)
                    return nil
                }
                if self.vm.state == .listening {
                    self.vm.finishVoiceCapture()
                    return nil
                } else if self.vm.state == .actionPicker {
                    self.vm.cancelPendingDropAction()
                    return nil
                } else if self.vm.state == .screenshotReflex {
                    self.vm.dismissScreenshotReflex()
                    return nil
                } else if case .agentNotify = self.vm.state {
                    self.vm.transition(to: .idle)
                    return nil
                } else if case .thinking = self.vm.state, self.vm.processingProgress != nil {
                    self.vm.cancelActiveOperation()
                    return nil
                } else if self.vm.isQuickCaptureOpen {
                    self.vm.closeQuickCapture()
                    return nil
                }
            }
            // ⌘V inside Quick Capture (⌥N) or Main Window with an image on clipboard -> ingest image immediately!
            if event.keyCode == 9 && event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
                if let payload = PasteboardPayloadExtractor.extract(from: NSPasteboard.general, allowPlainText: false) {
                    if self.vm.isQuickCaptureOpen || self.vm.destination != .settings {
                        self.vm.handleDropPayload(payload)
                        return nil
                    }
                }
            }
            return event
        }
    }

    deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
    }

    func show() {
        applyFixedFrameForCurrentMode()
        syncVisibility(activate: false)
    }

    /// Updates the fixed NSPanel frame ONLY when switching Docked <-> Detached, screen change, or position reset.
    private func applyFixedFrameForCurrentMode() {
        let target = Self.fixedCanvasFrame(
            detached: vm.isDetached,
            customOrigin: vm.isDetached ? customFloatingOrigin : nil
        )
        panel.setFrame(target, display: true)
    }

    /// Orders panel front/out without EVER touching or animating `panel.frame`!
    private func syncVisibility(activate: Bool) {
        if !vm.shouldShowOverlayPanel {
            panel.allowsKeyFocus = false
            if panel.isVisible {
                panel.orderOut(nil)
            }
            return
        }

        panel.allowsKeyFocus = vm.isQuickCaptureOpen || vm.state == .actionPicker
        if (vm.isQuickCaptureOpen || vm.state == .actionPicker) && activate {
            // Keep panel truly non-activating so the user's previous app never loses activation
            panel.makeKeyAndOrderFront(nil)
        } else if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    private func handleDragChanged(_ translation: CGSize) {
        let screen = Self.preferredScreen()
        if dragStartOrigin == nil { dragStartOrigin = panel.frame.origin }
        guard let start = dragStartOrigin else { return }
        let newX = start.x + translation.width
        let newY = min(screen.frame.maxY - panel.frame.height, start.y - translation.height)
        panel.setFrameOrigin(NSPoint(x: newX, y: newY))
    }

    private func handleDragEnded(_ translation: CGSize) {
        defer { dragStartOrigin = nil }
        let screen = Self.preferredScreen()

        if !vm.isDetached {
            if translation.height > 54 {
                customFloatingOrigin = nil
                vm.setDetached(true)
            } else {
                vm.sound.play(.dock)
                applyFixedFrameForCurrentMode()
            }
        } else {
            let distFromTop = screen.frame.maxY - panel.frame.maxY
            if distFromTop < 72 || translation.height < -140 {
                customFloatingOrigin = nil
                vm.setDetached(false)
            } else {
                let clampedX = max(screen.frame.minX + 12, min(screen.frame.maxX - panel.frame.width - 12, panel.frame.origin.x))
                let clampedY = max(screen.frame.minY + 12, min(screen.frame.maxY - panel.frame.height - 24, panel.frame.origin.y))
                customFloatingOrigin = NSPoint(x: clampedX, y: clampedY)
                panel.setFrameOrigin(NSPoint(x: round(clampedX), y: round(clampedY)))
            }
        }
    }

    private static func preferredScreen() -> NSScreen {
        if let notchScreen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) {
            return notchScreen
        }
        return NSScreen.main ?? NSScreen.screens.first!
    }

    /// Fixed-size transparent canvas: guarantees 0.0px window frame movement across all states.
    private static func fixedCanvasFrame(detached: Bool, customOrigin: NSPoint?) -> NSRect {
        let sf = preferredScreen().frame
        let canvasW: CGFloat = 640

        if detached {
            let canvasH: CGFloat = 216
            if let origin = customOrigin {
                return NSRect(x: round(origin.x), y: round(origin.y), width: canvasW, height: canvasH)
            }
            let x = sf.midX - canvasW / 2.0
            let y = sf.minY + max(40, sf.height * 0.07)
            return NSRect(x: round(x), y: round(y), width: canvasW, height: canvasH)
        } else {
            let canvasH: CGFloat = 184
            let x = sf.midX - canvasW / 2.0
            let y = sf.maxY - canvasH
            return NSRect(x: round(x), y: round(y), width: canvasW, height: canvasH)
        }
    }
}
