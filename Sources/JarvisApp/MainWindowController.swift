import AppKit
import Carbon
import SwiftUI

private extension NSToolbarItem.Identifier {
    static let viewMode = NSToolbarItem.Identifier("block.viewMode")
    static let search = NSToolbarItem.Identifier("block.search")
    static let addNote = NSToolbarItem.Identifier("block.addNote")
    static let dictation = NSToolbarItem.Identifier("block.dictation")
}

/// 100% native macOS window controller:
/// - Real `NSSplitViewController` with `NSSplitViewItem(sidebarWithViewController:)` (full-height vibrancy behind traffic lights)
/// - Real `.unified` `NSToolbar` with `.toggleSidebar`, `.sidebarTrackingSeparator`, native view switcher (`Мозаика / Пластинки / Список`), `NSSearchToolbarItem`, `+`, and `mic`
/// - Explicit `window.appearance` sync (`NSAppearance(.aqua / .darkAqua / nil)`) so Light/Dark/Auto sidebar glass is ALWAYS crystal clear!
@MainActor
final class MainWindowController: NSObject, NSWindowDelegate, NSToolbarDelegate, NSSearchFieldDelegate {
    private let vm: IslandViewModel
    private var window: NSWindow?
    private var splitController: NSSplitViewController?
    private var viewModeGroup: NSToolbarItemGroup?
    private var searchToolbarItem: NSSearchToolbarItem?
    private var dictationToolbarItem: NSToolbarItem?
    private var appearanceObservation: NSKeyValueObservation?

    nonisolated(unsafe) private var shortcutRecorderMonitor: Any?
    nonisolated(unsafe) private var navigationKeyMonitor: Any?
    nonisolated(unsafe) private var activeObserver: NSObjectProtocol?

    init(viewModel: IslandViewModel) {
        self.vm = viewModel
        super.init()

        viewModel.onAppearanceChanged = { [weak self] theme in
            self?.applyWindowAppearance(theme)
        }
        viewModel.onToolbarSyncNeeded = { [weak self] in
            self?.syncToolbarControls()
        }

        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.vm.refreshHardwareStatus()
                self?.vm.refreshResults()
                self?.syncSystemAppearance()
            }
        }

        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.syncSystemAppearance()
            }
        }

        installNavigationKeyMonitor()
    }

    deinit {
        if let shortcutRecorderMonitor { NSEvent.removeMonitor(shortcutRecorderMonitor) }
        if let navigationKeyMonitor { NSEvent.removeMonitor(navigationKeyMonitor) }
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
    }

    func show(destination: SidebarDestination? = nil, settingsSection: SettingsSection? = nil) {
        if let destination {
            vm.setDestination(destination)
        }
        if let settingsSection {
            vm.settingsSection = settingsSection
        }
        vm.refreshHardwareStatus()
        vm.refreshResults()

        if window == nil {
            createWindow()
        }

        applyWindowAppearance(vm.surface)
        syncToolbarControls()

        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func syncSystemAppearance() {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if vm.systemIsDark != dark {
            vm.systemIsDark = dark
        }
    }

    private func applyWindowAppearance(_ theme: SurfaceTheme) {
        guard let window else { return }
        switch theme {
        case .auto:
            window.appearance = nil
        case .paper:
            window.appearance = NSAppearance(named: .aqua)
        case .obsidian:
            window.appearance = NSAppearance(named: .darkAqua)
        }
        syncSystemAppearance()
    }

    private func createWindow() {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 980, height: 650),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Block"
        win.titleVisibility = .hidden
        win.toolbarStyle = .unified
        win.titlebarAppearsTransparent = true
        win.titlebarSeparatorStyle = .none
        win.minSize = NSSize(width: 780, height: 520)
        win.isReleasedWhenClosed = false
        win.delegate = self

        // Native NSSplitViewController: genuine full-height macOS sidebar + content pane
        let splitVC = NSSplitViewController()

        let sidebarVC = NSHostingController(rootView: SidebarView(vm: vm))
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarVC)
        sidebarItem.minimumThickness = 196
        sidebarItem.maximumThickness = 256
        sidebarItem.canCollapse = true
        sidebarItem.titlebarSeparatorStyle = .none
        splitVC.addSplitViewItem(sidebarItem)

        let contentHosting = NSHostingView(rootView: MainAppView(vm: vm))
        let dropContainer = JarvisDropContainerView(
            contentView: contentHosting,
            isDropActive: { true },
            onHoverChanged: { _, _, _, _ in },
            onPayloadDropped: { [weak self] payload, _, optionHeld in
                guard let self else { return }
                if self.vm.destination == .settings || self.vm.destination == .day || self.vm.destination == .meetings {
                    self.vm.setDestination(.stream)
                }
                self.vm.handleSmartDrop(payload, normalizedX: 0.5, optionHeld: optionHeld, forcePillsForMedia: true)
            }
        )
        let contentVC = NSViewController()
        contentVC.view = dropContainer
        let contentItem = NSSplitViewItem(viewController: contentVC)
        contentItem.minimumThickness = 520
        contentItem.titlebarSeparatorStyle = .none
        splitVC.addSplitViewItem(contentItem)

        win.contentViewController = splitVC
        self.splitController = splitVC

        let toolbar = NSToolbar(identifier: "block.main.toolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        win.toolbar = toolbar

        win.center()
        win.setFrameAutosaveName("BlockMainWindow")
        self.window = win
        applyWindowAppearance(vm.surface)
    }

    func focusSearchField() {
        if vm.destination == .settings || vm.destination == .day || vm.destination == .meetings {
            vm.setDestination(.stream)
        }
        searchToolbarItem?.beginSearchInteraction()
    }

    func toggleSidebar() {
        splitController?.toggleSidebar(nil)
    }

    // MARK: - Native Unified NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [
            .toggleSidebar,
            .sidebarTrackingSeparator,
            .viewMode,
            .flexibleSpace,
            .search,
            .addNote,
            .dictation
        ]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch itemIdentifier {
        case .viewMode:
            let images = ContentViewMode.allCases.compactMap {
                NSImage(systemSymbolName: $0.icon, accessibilityDescription: $0.title)
            }
            let labels = ContentViewMode.allCases.map(\.title)
            let group = NSToolbarItemGroup(
                itemIdentifier: itemIdentifier,
                images: images,
                selectionMode: .selectOne,
                labels: labels,
                target: self,
                action: #selector(actViewModeChanged(_:))
            )
            group.selectedIndex = ContentViewMode.allCases.firstIndex(of: vm.viewMode) ?? 0
            group.label = "Вид"
            self.viewModeGroup = group
            return group

        case .search:
            let item = NSSearchToolbarItem(itemIdentifier: itemIdentifier)
            item.searchField.placeholderString = "Поиск"
            item.searchField.delegate = self
            item.preferredWidthForSearchField = 210
            self.searchToolbarItem = item
            return item

        case .addNote:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.isBordered = true
            item.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "Новая заметка")
            item.target = self
            item.action = #selector(actToggleInlineCompose)
            item.label = "Новая заметка"
            item.toolTip = "Новая заметка"
            return item

        case .dictation:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.isBordered = true
            item.image = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: "Диктовка")
            item.target = self
            item.action = #selector(actToggleDictation)
            item.label = "Диктовка"
            item.toolTip = "Диктовка (\(vm.voiceShortcut.displayLabel))"
            self.dictationToolbarItem = item
            return item

        default:
            return nil
        }
    }

    private func syncToolbarControls() {
        let isCustomPane = (vm.destination == .settings || vm.destination == .day || vm.destination == .meetings)
        viewModeGroup?.isEnabled = !isCustomPane
        viewModeGroup?.selectedIndex = ContentViewMode.allCases.firstIndex(of: vm.viewMode) ?? 0
        searchToolbarItem?.isEnabled = !isCustomPane

        if let item = dictationToolbarItem {
            let listening = vm.state == .listening
            let sym = listening ? "stop.fill" : "mic.fill"
            let cfg = listening ? NSImage.SymbolConfiguration(paletteColors: [.systemRed]) : nil
            let base = NSImage(systemSymbolName: sym, accessibilityDescription: "Диктовка")
            item.image = cfg.flatMap { base?.withSymbolConfiguration($0) } ?? base
            item.toolTip = "Диктовка (\(vm.voiceShortcut.displayLabel))"
        }
    }

    @objc private func actViewModeChanged(_ sender: NSToolbarItemGroup) {
        let idx = sender.selectedIndex
        guard idx >= 0 && idx < ContentViewMode.allCases.count else { return }
        vm.setViewMode(ContentViewMode.allCases[idx])
    }

    @objc private func actToggleInlineCompose() {
        if vm.destination == .settings || vm.destination == .day || vm.destination == .meetings {
            vm.setDestination(.stream)
        }
        vm.isInlineComposeOpen.toggle()
    }

    @objc private func actToggleDictation() {
        vm.toggleVoiceCapture()
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSSearchField else { return }
        if vm.notesSearchText != field.stringValue {
            vm.notesSearchText = field.stringValue
            vm.refreshResults()
        }
    }

    // MARK: - Deck Arrow Keys & Quick Look Esc/Space

    private func installNavigationKeyMonitor() {
        navigationKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, !self.vm.isRecordingShortcut else { return event }
            guard self.window?.isKeyWindow == true else { return event }

            // Never hijack keys while typing inside a search field or text input
            if self.window?.firstResponder is NSTextView {
                return event
            }

            if event.keyCode == UInt16(kVK_ANSI_F),
               event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
                self.focusSearchField()
                return nil
            }

            if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
                let navMap: [Int: SidebarDestination] = [
                    kVK_ANSI_1: .stream,
                    kVK_ANSI_2: .meetings,
                    kVK_ANSI_3: .day,
                    kVK_ANSI_4: .photos,
                    kVK_ANSI_5: .voice,
                    kVK_ANSI_6: .notes
                ]
                if let dest = navMap[Int(event.keyCode)] {
                    self.vm.setDestination(dest)
                    return nil
                }
            }

            if event.keyCode == UInt16(kVK_Escape) {
                if self.vm.quickLookItem != nil {
                    self.vm.closeQuickLook()
                    return nil
                }
                if self.vm.isInlineComposeOpen {
                    self.vm.isInlineComposeOpen = false
                    return nil
                }
            }

            if self.vm.destination != .settings && self.vm.viewMode == .deck && self.vm.quickLookItem == nil {
                if event.keyCode == UInt16(kVK_LeftArrow) {
                    self.vm.stepDeck(-1)
                    return nil
                }
                if event.keyCode == UInt16(kVK_RightArrow) {
                    self.vm.stepDeck(1)
                    return nil
                }
                if event.keyCode == UInt16(kVK_Space),
                   event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty,
                   self.vm.deckIndex < self.vm.hits.count {
                    self.vm.openQuickLook(for: self.vm.hits[self.vm.deckIndex])
                    return nil
                }
            }
            return event
        }
    }

    // MARK: - Live Custom Shortcut Recorder

    func setShortcutRecording(_ active: Bool) {
        if let monitor = shortcutRecorderMonitor {
            NSEvent.removeMonitor(monitor)
            shortcutRecorderMonitor = nil
        }
        guard active else { return }

        shortcutRecorderMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.vm.isRecordingShortcut else { return event }

            if event.keyCode == UInt16(kVK_Escape) {
                self.vm.setRecordingShortcut(false)
                return nil
            }

            let mods = ShortcutModifiers(nsFlags: event.modifierFlags)
            let isFunctionKey = [
                kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6,
                kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12
            ].contains(Int(event.keyCode))

            if event.keyCode == UInt16(kVK_Space) && mods.isEmpty {
                if let kb = self.vm.nonAppleKeyboardName {
                    self.vm.shortcutRecorderMessage = "\(kb) не передает Fn. Выбери ⌥ Space, ⌥ V или F5."
                } else {
                    self.vm.shortcutRecorderMessage = "Нужен модификатор (⌥, ⌃, ⌘) или F1-F12."
                }
                self.vm.sound.play(.error)
                return nil
            }

            if mods.isEmpty && !isFunctionKey {
                self.vm.shortcutRecorderMessage = "Добавь модификатор (⌥, ⌃, ⌘, ⇧) или нажми F1-F12."
                self.vm.sound.play(.error)
                return nil
            }

            let recorded: VoiceShortcut
            if event.keyCode == UInt16(kVK_Space) && mods == [.option] {
                recorded = .optionSpace
            } else if event.keyCode == UInt16(kVK_ANSI_V) && mods == [.option] {
                recorded = .optionV
            } else if event.keyCode == UInt16(kVK_Space) && mods == [.fn] {
                recorded = .fnSpace
            } else {
                recorded = VoiceShortcut(mode: .custom, customKeyCode: event.keyCode, customModifiers: mods)
            }

            self.vm.setRecordingShortcut(false)
            self.vm.setVoiceShortcut(recorded)
            return nil
        }
    }

    func windowWillClose(_ notification: Notification) {
        vm.setRecordingShortcut(false)
        vm.closeQuickLook()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            if self.window?.isVisible != true {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }
}
