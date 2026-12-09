import AppKit
import Darwin
import Foundation
import JarvisCore

@MainActor
final class JarvisAppDelegate: NSObject, NSApplicationDelegate {
    private var viewModel: IslandViewModel!
    private var panelController: NotchPanelController!
    private var commandBarController: CommandBarPanelController!
    private var hoverPeekController: HoverPeekPanelController!
    private var localDashboardServer: LocalDashboardServer!
    private var mainWindowController: MainWindowController!
    private var meetingCompanionController: MeetingCompanionPanelController!
    private var hotKeys: GlobalHotKeyManager!
    private var statusItem: NSStatusItem?
    private var isDrainingForTermination = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGPIPE, SIG_IGN)
        FontLoader.registerBundledFonts()
        setupMainMenu()

        // Warm live FX currency cache & installed app launcher index silently off main thread
        FXRatesStore.shared.refreshIfStale()
        AppLauncherIndex.shared.rescanAsync()

        viewModel = IslandViewModel()
        _ = AmbientPulseEngine.shared
        panelController = NotchPanelController(viewModel: viewModel)
        commandBarController = CommandBarPanelController(viewModel: viewModel)
        hoverPeekController = HoverPeekPanelController(viewModel: viewModel)
        localDashboardServer = LocalDashboardServer(viewModel: viewModel)
        localDashboardServer.start()
        mainWindowController = MainWindowController(viewModel: viewModel)
        meetingCompanionController = MeetingCompanionPanelController(viewModel: viewModel)
        let mainAppearanceHook = viewModel.onAppearanceChanged
        viewModel.onAppearanceChanged = { [weak self] theme in
            mainAppearanceHook?(theme)
            self?.meetingCompanionController.applyAppearance(theme)
        }

        hotKeys = GlobalHotKeyManager(
            voiceShortcut: viewModel.voiceShortcut,
            alsoListenFnSpace: viewModel.alsoListenFnSpace,
            onVoiceToggle: { [weak self] in
                self?.viewModel.toggleVoiceCapture()
            },
            onQuickCapture: { [weak self] in
                self?.viewModel.toggleQuickCapture()
            },
            onOpenMainWindow: { [weak self] in
                self?.mainWindowController.show()
            },
            onCaptureClipboard: { [weak self] in
                self?.viewModel.captureFromClipboard()
            }
        )

        hotKeys.onAccessibilityChanged = { [weak self] granted in
            guard let self else { return }
            self.viewModel.accessibilityGranted = granted
            self.setupMenuBar()
            if granted {
                self.viewModel.showSettingsToast("Accessibility включен")
            }
        }

        hotKeys.onWindowSnap = { [weak self] action in
            self?.viewModel.performWindowSnap(action)
        }

        hotKeys.onBugReportHotkey = { [weak self] in
            self?.viewModel.triggerBugReportHotkey()
        }

        hotKeys.onMeetingOverlayHotkey = { [weak self] in
            self?.viewModel.toggleMeetingCompanionOverlay()
        }

        viewModel.accessibilityGranted = hotKeys.accessibilityGranted
        viewModel.hotkeyConflicts = hotKeys.conflicts

        viewModel.onVoiceShortcutChanged = { [weak self] shortcut, alsoFn in
            guard let self else { return }
            self.hotKeys.applyVoiceShortcut(shortcut, alsoListenFnSpace: alsoFn)
            self.viewModel.hotkeyConflicts = self.hotKeys.conflicts
            self.setupMenuBar()
        }

        viewModel.onRequestAccessibility = { [weak self] in
            self?.hotKeys.promptAccessibilityAndWatch()
        }

        viewModel.onRecordingShortcutChanged = { [weak self] recording in
            self?.hotKeys.isSuspendedForRecording = recording
            self?.mainWindowController.setShortcutRecording(recording)
        }

        viewModel.onOpenMainWindow = { [weak self] dest in
            self?.mainWindowController.show(destination: dest)
        }

        viewModel.onContinuousVoiceChanged = { [weak self] active in
            self?.hotKeys.isContinuousVoiceActive = active
        }

        panelController.show()
        setupMenuBar()

        // Open cleanly to the spatial Stream gallery on interactive launch; stay quiet when launched with `--background`
        if !CommandLine.arguments.contains("--background") {
            mainWindowController.show(destination: .stream)
        }

        // Quietly pre-warm Parakeet TDT v3 Metal shaders 1.5s after launch so voice commands execute in ~150ms (zero 3s cold start!)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.viewModel.parakeetIdleTTL > 0 else { return }
            self.viewModel.parakeet.prewarmAsync()
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        viewModel.handleSmartDrop(.fileURLs(urls, deleteAfterImport: false), normalizedX: 0.5, optionHeld: false, forcePillsForMedia: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            mainWindowController.show()
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isDrainingForTermination, let vm = viewModel else {
            return .terminateNow
        }
        if vm.meetingSession.isRecording || vm.meetingSession.hasPendingPipelineWork {
            isDrainingForTermination = true
            vm.stopLiveMeetingIfNeeded()
            Task { @MainActor in
                await vm.meetingSession.waitForPendingTranscriptionDrain(timeoutSeconds: 6.0)
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        viewModel?.stopLiveMeetingIfNeeded()
        AmbientPulseEngine.shared.flushTelemetryToDisk()
        localDashboardServer?.stop()
        BookProcessController.shared.cancelActive()
        viewModel?.evictWorkersForMemoryPressure()
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // 1) App menu (standard Apple HIG order)
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "Block")
        appMenu.addItem(withTitle: "О Block", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(makeMenuItem("Настройки…", action: #selector(actOpenSettings), key: ",", modifiers: .command))
        appMenu.addItem(.separator())
        let servicesItem = NSMenuItem(title: "Службы", action: nil, keyEquivalent: "")
        let servicesMenu = NSMenu(title: "Службы")
        servicesItem.submenu = servicesMenu
        NSApp.servicesMenu = servicesMenu
        appMenu.addItem(servicesItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Скрыть Block", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = NSMenuItem(title: "Скрыть остальные", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthers)
        appMenu.addItem(withTitle: "Показать все", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(makeMenuItem("Выйти из Block", action: #selector(actQuit), key: "q", modifiers: .command))
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        // 2) File menu (⌘W lives here per macOS HIG)
        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "Файл")
        fileMenu.addItem(makeMenuItem("Поиск и валюты", action: #selector(actQuickCapture), key: " ", modifiers: .command))
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Закрыть окно", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu
        mainMenu.addItem(fileItem)

        // 3) Edit menu (native ⌘Z/⌘X/⌘C/⌘V/⌘A + ⌘F find)
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Правка")
        editMenu.addItem(withTitle: "Отменить", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Повторить", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Вырезать", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Копировать", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Вставить", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Выделить все", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        editMenu.addItem(makeMenuItem("Найти…", action: #selector(actFocusSearch), key: "f", modifiers: .command))
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        // 4) View menu
        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "Вид")
        let toggleSidebar = makeMenuItem("Боковая панель", action: #selector(actToggleSidebar), key: "s", modifiers: [.control, .command])
        viewMenu.addItem(toggleSidebar)
        viewMenu.addItem(.separator())
        viewMenu.addItem(makeMenuItem("Поток", action: #selector(actNavStream), key: "1", modifiers: .command))
        viewMenu.addItem(makeMenuItem("Встречи", action: #selector(actOpenMeetings), key: "2", modifiers: .command))
        viewMenu.addItem(makeMenuItem("Транскрипт поверх звонка", action: #selector(actToggleMeetingOverlay), key: "m", modifiers: [.control, .option]))
        viewMenu.addItem(makeMenuItem("День", action: #selector(actNavDay), key: "3", modifiers: .command))
        viewMenu.addItem(makeMenuItem("Фото", action: #selector(actNavPhotos), key: "4", modifiers: .command))
        viewMenu.addItem(makeMenuItem("Голос", action: #selector(actNavVoice), key: "5", modifiers: .command))
        viewMenu.addItem(makeMenuItem("Текст", action: #selector(actNavNotes), key: "6", modifiers: .command))
        viewItem.submenu = viewMenu
        mainMenu.addItem(viewItem)

        // 5) Window menu
        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Окно")
        windowMenu.addItem(withTitle: "Свернуть", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Изменить масштаб", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowItem.submenu = windowMenu
        NSApp.windowsMenu = windowMenu
        mainMenu.addItem(windowItem)

        NSApp.mainMenu = mainMenu
    }

    private func setupMenuBar() {
        if statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            if let btn = item.button {
                let img = NSImage(systemSymbolName: "square.inset.filled", accessibilityDescription: "Block")
                img?.isTemplate = true
                btn.image = img
            }
            self.statusItem = item
        }

        let menu = NSMenu()
        menu.addItem(makeMenuItem("Открыть Block", action: #selector(actOpenMain), key: "j", modifiers: .option))
        menu.addItem(.separator())

        let voiceLabel = (viewModel.voiceTapBehavior == .commandThenDictation) ? "Голосовая команда" : "Диктовка"
        let voiceItem = makeMenuItem(voiceLabel, action: #selector(actVoice))
        switch viewModel.voiceShortcut.mode {
        case .optionSpace:
            voiceItem.keyEquivalent = " "
            voiceItem.keyEquivalentModifierMask = .option
        case .optionV:
            voiceItem.keyEquivalent = "v"
            voiceItem.keyEquivalentModifierMask = .option
        case .fnSpace, .doubleOption, .custom:
            break
        }
        menu.addItem(voiceItem)
        menu.addItem(makeMenuItem("Поиск и валюты", action: #selector(actQuickCapture), key: " ", modifiers: .command))
        menu.addItem(makeMenuItem("Встречи и транскрипт", action: #selector(actOpenMeetings)))
        menu.addItem(makeMenuItem("Транскрипт поверх звонка", action: #selector(actToggleMeetingOverlay), key: "m", modifiers: [.control, .option]))
        menu.addItem(makeMenuItem("Голосовой баг-пакет", action: #selector(actBugReport), key: "b", modifiers: [.control, .option]))
        menu.addItem(makeMenuItem("Из буфера", action: #selector(actCaptureClipboard), key: "i", modifiers: .option))
        menu.addItem(.separator())
        menu.addItem(makeMenuItem("Настройки…", action: #selector(actOpenSettings), key: ",", modifiers: .command))
        menu.addItem(makeMenuItem("Выйти", action: #selector(actQuit), key: "q", modifiers: .command))

        statusItem?.menu = menu
    }

    private func makeMenuItem(
        _ title: String,
        action: Selector,
        key: String = "",
        modifiers: NSEvent.ModifierFlags = []
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = self
        return item
    }

    @objc private func actOpenMain() { mainWindowController.show(destination: .stream) }
    @objc private func actNavStream() { mainWindowController.show(destination: .stream) }
    @objc private func actOpenMeetings() { mainWindowController.show(destination: .meetings) }
    @objc private func actToggleMeetingOverlay() { viewModel.toggleMeetingCompanionOverlay() }
    @objc private func actNavDay() { mainWindowController.show(destination: .day) }
    @objc private func actNavPhotos() { mainWindowController.show(destination: .photos) }
    @objc private func actNavVoice() { mainWindowController.show(destination: .voice) }
    @objc private func actNavNotes() { mainWindowController.show(destination: .notes) }
    @objc private func actBugReport() { viewModel.triggerBugReportHotkey() }
    @objc private func actOpenSettings() { mainWindowController.show(destination: .settings, settingsSection: .appearance) }
    @objc private func actVoice() { viewModel.toggleVoiceCapture() }
    @objc private func actCaptureClipboard() { viewModel.captureFromClipboard() }
    @objc private func actQuickCapture() { viewModel.toggleQuickCapture() }
    @objc private func actFocusSearch() { mainWindowController.focusSearchField() }
    @objc private func actToggleSidebar() { mainWindowController.toggleSidebar() }
    @objc private func actQuit() { NSApp.terminate(nil) }
}

let app = NSApplication.shared
let delegate = JarvisAppDelegate()
app.delegate = delegate
app.run()
