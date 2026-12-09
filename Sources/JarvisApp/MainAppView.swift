import AppKit
import JarvisCore
import SwiftUI

/// Hosted inside the content pane of the native `NSSplitViewController`.
/// Routes between Spatial Content Views (Мозаика / Пластинки / Список + Quick Look)
/// and the strict 8pt-Grid centered 720px Settings workspace.
public struct MainAppView: View {
    @ObservedObject var vm: IslandViewModel
    @ObservedObject private var sceneManager = WindowSceneManager.shared

    private var t: ThemeTokens { ThemeTokens(kit: vm.designKit, surface: vm.surface, systemIsDark: vm.systemIsDark) }

    public var body: some View {
        ZStack(alignment: .bottomTrailing) {
            VStack(spacing: 0) {
                // Exact 1px hairline flush to right pane x=0 (eliminates macOS toolbar separator overhang)
                Rectangle()
                    .fill(t.borderColor)
                    .frame(height: Grid.hairline)

                // Clean inline quick-note composer toggled from native '+' toolbar button
                if vm.isInlineComposeOpen && vm.destination != .settings {
                    inlineComposeStrip
                    KitDivider(tokens: t)
                }

                if vm.destination == .settings {
                    settingsWorkspace
                } else if vm.destination == .meetings {
                    MeetingWorkspaceView(vm: vm, meeting: vm.meetingSession)
                } else if vm.destination == .day {
                    DayTelemetryWorkspaceView(vm: vm)
                } else {
                    switch vm.viewMode {
                    case .mosaic:
                        MasonryStreamView(vm: vm)
                    case .deck:
                        VinylDeckView(vm: vm)
                    case .list:
                        CompactListView(vm: vm)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(t.canvasBG.ignoresSafeArea(.all, edges: .top))

            if let qlItem = vm.quickLookItem {
                QuickLookOverlay(vm: vm, item: qlItem)
            }

            if !vm.settingsToast.isEmpty {
                Text(vm.settingsToast)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(t.primaryButtonFG)
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(t.primaryButtonBG)
                    .clipShape(Capsule())
                    .padding(20)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(.easeOut(duration: 0.16), value: vm.settingsToast)
        .animation(.easeOut(duration: 0.16), value: vm.isInlineComposeOpen)
        .animation(.easeOut(duration: 0.16), value: vm.quickLookItem?.id)
        .animation(.easeOut(duration: 0.16), value: vm.destination)
        .animation(.easeOut(duration: 0.16), value: vm.viewMode)
    }

    private var inlineComposeStrip: some View {
        HStack(spacing: 10) {
            TextField("Новая заметка", text: $vm.composeText)
                .textFieldStyle(.plain)
                .font(t.bodyFont())
                .foregroundColor(t.inkPrimary)
                .onSubmit {
                    vm.submitMainWindowCompose()
                    vm.isInlineComposeOpen = false
                }
            Button("Сохранить") {
                vm.submitMainWindowCompose()
                vm.isInlineComposeOpen = false
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(vm.composeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? t.inkMuted : t.inkPrimary)
            .disabled(vm.composeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            Button(action: { vm.isInlineComposeOpen = false }) {
                Image(systemName: "xmark")
                    .font(.system(size: 11))
                    .foregroundColor(t.inkMuted)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, Grid.pageMargin)
        .frame(height: 44)
        .background(t.cardBG)
    }

    // MARK: - Unified Centered 720px Settings Workspace (Strict 8pt Grid!)

    private var settingsWorkspace: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Grid.sectionGap) {
                // Header + native segmented section bar aligned on exact 720px grid
                VStack(alignment: .leading, spacing: 16) {
                    Text(t.formatPageTitle(vm.settingsSection.title))
                        .font(t.pageTitleFont())
                        .tracking(vm.designKit == .nothing ? 1.2 : (vm.designKit == .system ? -0.3 : 0))
                        .foregroundColor(t.inkPrimary)

                    HStack(spacing: 4) {
                        ForEach(SettingsSection.allCases) { sec in
                            let active = vm.settingsSection == sec
                            Button(action: {
                                vm.setRecordingShortcut(false)
                                vm.settingsSection = sec
                                vm.refreshHardwareStatus()
                                if sec == .models { vm.refreshModelCatalog() }
                            }) {
                                Text(sec.title)
                                    .font(vm.designKit == .mono
                                          ? .system(size: 12, weight: active ? .medium : .regular, design: .monospaced)
                                          : .system(size: 12.5, weight: active ? .medium : .regular))
                                    .foregroundColor(active ? t.inkPrimary : t.inkSecondary)
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 28)
                                    .background(active ? t.cardBG : Color.clear)
                                    .clipShape(RoundedRectangle(cornerRadius: vm.designKit == .mono ? 3 : 6, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: vm.designKit == .mono ? 3 : 6, style: .continuous)
                                            .stroke(active ? t.borderColor : Color.clear, lineWidth: Grid.hairline)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(3)
                    .background(t.fieldBG)
                    .clipShape(RoundedRectangle(cornerRadius: vm.designKit == .mono ? 4 : 8, style: .continuous))
                }

                switch vm.settingsSection {
                case .appearance:
                    appearanceSettings
                case .dictation:
                    dictationSettings
                case .island:
                    islandSettings
                case .models:
                    modelsSettings
                }
            }
            .padding(.horizontal, Grid.pageMargin)
            .padding(.top, 24)
            .padding(.bottom, Grid.pageMargin)
            .frame(maxWidth: Grid.settingsMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    // MARK: - Settings: Appearance (Single 3-Track Aligned Grid!)

    private var appearanceSettings: some View {
        VStack(alignment: .leading, spacing: Grid.sectionGap) {
            // 3 equal tracks: Nothing | System | Mono
            VStack(alignment: .leading, spacing: Grid.labelGap) {
                sectionHeader("Стиль")
                HStack(spacing: Grid.gutter) {
                    ForEach(DesignKit.allCases) { kit in
                        kitCard(kit)
                    }
                }
            }

            // Exact same 3 equal tracks: Авто | Темная | Светлая (zero column mismatch!)
            VStack(alignment: .leading, spacing: Grid.labelGap) {
                sectionHeader("Тема")
                HStack(spacing: Grid.gutter) {
                    ForEach(SurfaceTheme.allCases) { theme in
                        themeCard(theme)
                    }
                }
            }

            settingsGroup("Звук") {
                VStack(spacing: 0) {
                    compactToggleRow(
                        icon: "speaker.wave.2",
                        title: "Тактильные звуки",
                        isOn: Binding(get: { vm.soundEnabled }, set: { vm.setSoundEnabled($0) })
                    )
                    if vm.soundEnabled {
                        KitDivider(tokens: t)
                        HStack(spacing: 8) {
                            secondaryButton("Старт") { vm.sound.play(.start) }
                            secondaryButton("Сохранение") { vm.sound.play(.save) }
                            secondaryButton("Ошибка") { vm.sound.play(.error) }
                            Spacer()
                        }
                        .frame(height: Grid.rowHeight)
                    }
                }
            }
        }
    }

    private func kitCard(_ kit: DesignKit) -> some View {
        let selected = vm.designKit == kit
        let previewTokens = ThemeTokens(kit: kit, surface: vm.surface, systemIsDark: vm.systemIsDark)
        return Button(action: { vm.setDesignKit(kit) }) {
            VStack(alignment: .leading, spacing: 12) {
                ZStack(alignment: .bottomLeading) {
                    RoundedRectangle(cornerRadius: max(3, previewTokens.cardRadius - 3), style: .continuous)
                        .fill(previewTokens.canvasBG)
                        .frame(height: 64)
                        .overlay(
                            RoundedRectangle(cornerRadius: max(3, previewTokens.cardRadius - 3), style: .continuous)
                                .stroke(t.borderColor, lineWidth: Grid.hairline)
                        )

                    Text(kit.previewSample)
                        .font(t.previewFont(for: kit, size: 17))
                        .tracking(kit == .nothing ? 1.2 : 0)
                        .foregroundColor(previewTokens.inkPrimary)
                        .lineLimit(1)
                        .padding(12)
                }

                HStack {
                    Text(kit.title)
                        .font(t.rowLabelFont())
                        .foregroundColor(t.inkPrimary)
                        .lineLimit(1)
                    Spacer()
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundColor(t.inkPrimary)
                    }
                }
            }
            .padding(Grid.cardInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(t.cardBG)
            .clipShape(RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous)
                    .stroke(selected ? t.inkPrimary : t.borderColor, lineWidth: selected ? 1.5 : Grid.hairline)
            )
        }
        .buttonStyle(.plain)
    }

    private func themeCard(_ theme: SurfaceTheme) -> some View {
        let selected = vm.surface == theme
        return Button(action: { vm.setSurface(theme) }) {
            VStack(alignment: .leading, spacing: 12) {
                themeSwatch(theme)
                    .frame(height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: max(3, t.cardRadius - 3), style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: max(3, t.cardRadius - 3), style: .continuous)
                            .stroke(t.borderColor, lineWidth: Grid.hairline)
                    )

                HStack {
                    Text(theme.label)
                        .font(t.rowLabelFont())
                        .foregroundColor(t.inkPrimary)
                        .lineLimit(1)
                    Spacer()
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundColor(t.inkPrimary)
                    }
                }
            }
            .padding(Grid.cardInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(t.cardBG)
            .clipShape(RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous)
                    .stroke(selected ? t.inkPrimary : t.borderColor, lineWidth: selected ? 1.5 : Grid.hairline)
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func themeSwatch(_ theme: SurfaceTheme) -> some View {
        switch theme {
        case .auto:
            HStack(spacing: 0) {
                Color(red: 0.96, green: 0.96, blue: 0.97)
                Color(red: 0.08, green: 0.08, blue: 0.09)
            }
        case .obsidian:
            Color(red: 0.07, green: 0.07, blue: 0.08)
        case .paper:
            Color(red: 0.96, green: 0.96, blue: 0.97)
        }
    }

    // MARK: - Settings: Dictation

    private var dictationSettings: some View {
        VStack(alignment: .leading, spacing: Grid.sectionGap) {
            settingsGroup("Клавиша") {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        shortcutPresetPill(.optionSpace, title: "⌥ Space")
                        shortcutPresetPill(.optionV, title: "⌥ V")
                        shortcutPresetPill(.fnSpace, title: "Fn + Space")
                        shortcutPresetPill(.doubleOption, title: "2× ⌥")

                        Button(action: { vm.setRecordingShortcut(!vm.isRecordingShortcut) }) {
                            Text(vm.isRecordingShortcut ? "Нажми…" : (vm.voiceShortcut.mode == .custom ? vm.voiceShortcut.displayLabel : "Своя"))
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .lineLimit(1)
                                .foregroundColor(vm.isRecordingShortcut ? Color.white : (vm.voiceShortcut.mode == .custom ? t.primaryButtonFG : t.inkPrimary))
                                .frame(maxWidth: .infinity)
                                .frame(height: 30)
                                .background(vm.isRecordingShortcut ? t.recordingColor : (vm.voiceShortcut.mode == .custom ? t.primaryButtonBG : t.fieldBG))
                                .clipShape(RoundedRectangle(cornerRadius: min(7, t.controlRadius), style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 10)

                    if !vm.shortcutRecorderMessage.isEmpty {
                        Text(vm.shortcutRecorderMessage)
                            .font(.system(size: 12))
                            .foregroundColor(vm.isRecordingShortcut ? t.inkSecondary : t.burgundyError)
                            .padding(.bottom, 10)
                    }

                    KitDivider(tokens: t)

                    HStack(spacing: 10) {
                        SettingIconTile(symbol: "command", tokens: t)
                        Text("Режим нажатия")
                            .font(t.rowLabelFont())
                            .foregroundColor(t.inkPrimary)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        HStack(spacing: 3) {
                            ForEach(VoiceTapBehavior.allCases) { mode in
                                let active = vm.voiceTapBehavior == mode
                                Button(action: { vm.setVoiceTapBehavior(mode) }) {
                                    Text(mode.shortTitle)
                                        .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                                        .foregroundColor(active ? t.primaryButtonFG : t.inkSecondary)
                                        .lineLimit(1)
                                        .padding(.horizontal, 9)
                                        .frame(height: 26)
                                        .background(active ? t.primaryButtonBG : Color.clear)
                                        .clipShape(RoundedRectangle(cornerRadius: vm.designKit == .mono ? 3 : 6, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(2)
                        .background(t.fieldBG)
                        .clipShape(RoundedRectangle(cornerRadius: vm.designKit == .mono ? 4 : 8, style: .continuous))
                    }
                    .frame(height: Grid.rowHeight)

                    KitDivider(tokens: t)

                    compactToggleRow(
                        icon: "globe",
                        title: "Также Fn + Space",
                        isOn: Binding(get: { vm.alsoListenFnSpace }, set: { vm.setAlsoListenFnSpace($0) })
                    )

                    KitDivider(tokens: t)

                    HStack(spacing: 10) {
                        SettingIconTile(symbol: "hand.raised", tokens: t, accent: vm.accessibilityGranted)
                        Text("Accessibility")
                            .font(t.rowLabelFont())
                            .foregroundColor(t.inkPrimary)
                        Spacer()
                        if vm.accessibilityGranted {
                            HStack(spacing: 6) {
                                Circle().fill(Color(red: 0.20, green: 0.75, blue: 0.48)).frame(width: 7, height: 7)
                                Text("Активно")
                                    .font(.system(size: 12.5))
                                    .foregroundColor(t.inkSecondary)
                            }
                        } else {
                            primaryActionButton("Разрешить") { vm.requestAccessibility() }
                        }
                    }
                    .frame(height: Grid.rowHeight)

                    if let extKB = vm.nonAppleKeyboardName, (vm.voiceShortcut.usesFnKey || vm.alsoListenFnSpace) {
                        KitDivider(tokens: t)
                        HStack(spacing: 8) {
                            Image(systemName: "keyboard")
                                .font(.system(size: 11.5))
                                .foregroundColor(t.inkMuted)
                            Text("\(extKB): Fn не передается в macOS")
                                .font(.system(size: 12))
                                .foregroundColor(t.inkSecondary)
                                .lineLimit(1)
                            Spacer()
                        }
                        .frame(height: 36)
                    }
                }
            }

            settingsGroup("После расшифровки") {
                VStack(spacing: 0) {
                    compactToggleRow(icon: "text.cursor", title: "Автовставка (⌘V)", isOn: Binding(get: { vm.autoPasteTranscript }, set: { vm.setAutoPasteTranscript($0) }))
                    KitDivider(tokens: t)
                    compactToggleRow(icon: "doc.on.clipboard", title: "Копировать в буфер", isOn: Binding(get: { vm.copyTranscriptToClipboard }, set: { vm.setCopyTranscriptToClipboard($0) }))
                    KitDivider(tokens: t)
                    compactToggleRow(icon: "tray.and.arrow.down", title: "Сохранять в ~/Block", isOn: Binding(get: { vm.saveVoiceToVault }, set: { vm.setSaveVoiceToVault($0) }))
                    KitDivider(tokens: t)
                    compactToggleRow(icon: "text.bubble", title: "Показывать превью", isOn: Binding(get: { vm.showTranscriptPreview }, set: { vm.setShowTranscriptPreview($0) }))
                }
            }

            settingsGroup("Микрофон") {
                HStack(spacing: 10) {
                    SettingIconTile(symbol: "mic.fill", tokens: t, accent: vm.micAuthorized)
                    Text(vm.defaultMicName)
                        .font(t.rowLabelFont())
                        .foregroundColor(t.inkPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if vm.micPermissionDenied {
                        secondaryButton("Настройки") { vm.openMicrophoneSettings() }
                    }
                    Button(vm.state == .listening ? "Стоп" : "Тест") {
                        vm.toggleVoiceCapture()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(vm.state == .listening ? Color.white : t.primaryButtonFG)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(vm.state == .listening ? t.recordingColor : t.primaryButtonBG)
                    .clipShape(RoundedRectangle(cornerRadius: min(7, t.controlRadius), style: .continuous))
                }
                .frame(height: Grid.rowHeight)
            }

            VStack(alignment: .leading, spacing: Grid.labelGap) {
                sectionHeader("Анимация голоса")
                HStack(spacing: Grid.gutter) {
                    ForEach(VoiceAnimationStyle.allCases, id: \.rawValue) { style in
                        let active = vm.voiceStyle == style
                        Button(action: { vm.setVoiceStyle(style) }) {
                            VStack(spacing: 10) {
                                voiceStylePreviewGlyph(style, active: active)
                                HStack(spacing: 5) {
                                    Text(style.rawValue)
                                        .font(t.rowLabelFont())
                                        .foregroundColor(active ? t.inkPrimary : t.inkSecondary)
                                        .lineLimit(1)
                                    if active {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.system(size: 13))
                                            .foregroundColor(t.inkPrimary)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, Grid.cardInset)
                            .background(t.cardBG)
                            .clipShape(RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous)
                                    .stroke(active ? t.inkPrimary : t.borderColor, lineWidth: active ? 1.5 : Grid.hairline)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func shortcutPresetPill(_ shortcut: VoiceShortcut, title: String) -> some View {
        let selected = !vm.isRecordingShortcut && vm.voiceShortcut.mode == shortcut.mode
        return Button(action: {
            vm.setRecordingShortcut(false)
            vm.setVoiceShortcut(shortcut)
        }) {
            Text(title)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .lineLimit(1)
                .foregroundColor(selected ? t.primaryButtonFG : t.inkPrimary)
                .frame(maxWidth: .infinity)
                .frame(height: 30)
                .background(selected ? t.primaryButtonBG : t.fieldBG)
                .clipShape(RoundedRectangle(cornerRadius: min(7, t.controlRadius), style: .continuous))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func voiceStylePreviewGlyph(_ style: VoiceAnimationStyle, active: Bool) -> some View {
        let col = active ? t.inkPrimary : t.inkSecondary
        switch style {
        case .dots:
            HStack(spacing: 4) {
                ForEach([1, 2, 3, 2, 1], id: \.self) { h in
                    VStack(spacing: 2.5) {
                        ForEach(0..<h, id: \.self) { _ in
                            Circle().fill(col).frame(width: 3, height: 3)
                        }
                    }
                }
            }
            .frame(height: 18)
        case .bars:
            HStack(spacing: 3.5) {
                ForEach([6, 14, 18, 11, 7], id: \.self) { h in
                    Capsule().fill(col).frame(width: 2.5, height: CGFloat(h))
                }
            }
            .frame(height: 18)
        case .pulse:
            HStack(spacing: 4) {
                Circle().fill(col.opacity(0.28)).frame(width: 4, height: 4)
                Circle().fill(col.opacity(0.60)).frame(width: 6, height: 6)
                Circle().fill(col).frame(width: 8, height: 8)
                Circle().fill(col.opacity(0.60)).frame(width: 6, height: 6)
                Circle().fill(col.opacity(0.28)).frame(width: 4, height: 4)
            }
            .frame(height: 18)
        }
    }

    // MARK: - Settings: Island

    private var islandSettings: some View {
        VStack(alignment: .leading, spacing: Grid.sectionGap) {
            settingsGroup("Отображение") {
                VStack(spacing: 0) {
                    compactRadioRow(selected: vm.isDetached, title: "Только при действии") { vm.setDetached(true) }
                    KitDivider(tokens: t)
                    compactRadioRow(selected: !vm.isDetached, title: "Всегда в челке") { vm.setDetached(false) }
                }
            }

            settingsGroup("Действия при дропе") {
                HStack(spacing: 10) {
                    SettingIconTile(symbol: "cursorarrow.click.2", tokens: t)
                    Text("Видео, аудио и книги")
                        .font(t.rowLabelFont())
                        .foregroundColor(t.inkPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    HStack(spacing: 3) {
                        ForEach(DropActionMode.allCases) { mode in
                            let active = vm.dropActionMode == mode
                            Button(action: { vm.setDropActionMode(mode) }) {
                                Text(mode.title)
                                    .font(.system(size: 12, weight: active ? .semibold : .regular))
                                    .foregroundColor(active ? t.primaryButtonFG : t.inkSecondary)
                                    .lineLimit(1)
                                    .padding(.horizontal, 11)
                                    .frame(height: 26)
                                    .background(active ? t.primaryButtonBG : Color.clear)
                                    .clipShape(RoundedRectangle(cornerRadius: vm.designKit == .mono ? 3 : 6, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(2)
                    .background(t.fieldBG)
                    .clipShape(RoundedRectangle(cornerRadius: vm.designKit == .mono ? 4 : 8, style: .continuous))
                }
                .frame(height: Grid.rowHeight)
            }

            if vm.hotkeyConflicts.contains("⌘Space") {
                settingsGroup("Поиск и валюты") {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 11.5))
                            .foregroundColor(t.burgundyError)
                        Text("⌘ Space занят системным Spotlight")
                            .font(.system(size: 12))
                            .foregroundColor(t.burgundyError)
                        Spacer()
                    }
                    .frame(height: Grid.rowHeight)
                }
            }

            settingsGroup("Радар и поверхности") {
                VStack(spacing: 0) {
                    compactToggleRow(
                        icon: "menubar.arrow.down.rectangle",
                        title: "Шторка из челки по наведению",
                        isOn: Binding(get: { vm.notchHoverPeekEnabled }, set: { vm.setNotchHoverPeekEnabled($0) })
                    )
                    KitDivider(tokens: t)
                    HStack(spacing: 10) {
                        SettingIconTile(symbol: "safari", tokens: t)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Новая вкладка браузера (⌘T)")
                                .font(t.rowLabelFont())
                                .foregroundColor(t.inkPrimary)
                            Text("http://127.0.0.1:47777")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(t.inkMuted)
                        }
                        Spacer()
                        secondaryButton("Копировать") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(LocalDashboardServer.dashboardURL.absoluteString, forType: .string)
                            vm.showSettingsToast("URL скопирован: http://127.0.0.1:47777")
                        }
                        secondaryButton("Открыть") {
                            NSWorkspace.shared.open(LocalDashboardServer.dashboardURL)
                        }
                    }
                    .frame(height: 52)
                }
            }

            settingsGroup("Сцены окон") {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        SettingIconTile(symbol: "macwindow.on.rectangle", tokens: t)
                        TextField("Название сцены (например: Код, Созвон)", text: $sceneManager.newSceneDraftName)
                            .textFieldStyle(.plain)
                            .font(t.rowLabelFont())
                            .foregroundColor(t.inkPrimary)
                            .onSubmit { vm.saveDraftWindowSceneFromSettings() }
                        Spacer(minLength: 6)
                        secondaryButton("Сохранить окна") {
                            vm.saveDraftWindowSceneFromSettings()
                        }
                    }
                    .frame(height: Grid.rowHeight)

                    if !sceneManager.scenes.isEmpty {
                        ForEach(sceneManager.scenes) { scene in
                            KitDivider(tokens: t)
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(scene.name)
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundColor(t.inkPrimary)
                                    Text("\(scene.windows.count) ок. · \(scene.appNamesSummary)")
                                        .font(.system(size: 11))
                                        .foregroundColor(t.inkMuted)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 8)
                                secondaryButton("Включить") {
                                    vm.activateWindowSceneFromUI(scene)
                                }
                                secondaryButton("Обновить") {
                                    let res = sceneManager.saveCurrentScene(named: scene.name)
                                    if case .ok(let msg) = res { vm.showSettingsToast(msg) }
                                    else if case .error(let err) = res { vm.showSettingsToast(err) }
                                }
                                Button(action: {
                                    sceneManager.deleteScene(id: scene.id)
                                    vm.showSettingsToast("Сцена удалена")
                                }) {
                                    Image(systemName: "trash")
                                        .font(.system(size: 11.5))
                                        .foregroundColor(t.inkMuted)
                                        .frame(width: 26, height: 26)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.vertical, 8)
                        }
                    }
                }
            }

            settingsGroup("Система") {
                VStack(spacing: 0) {
                    compactToggleRow(icon: "power", title: "Запуск при входе в macOS", isOn: Binding(get: { vm.launchAtLogin }, set: { vm.setLaunchAtLogin($0) }))
                    KitDivider(tokens: t)
                    HStack(spacing: 10) {
                        SettingIconTile(symbol: "arrow.counterclockwise", tokens: t)
                        Text("Позиция островка")
                            .font(t.rowLabelFont())
                            .foregroundColor(t.inkPrimary)
                        Spacer()
                        secondaryButton("Сбросить") {
                            vm.onResetFloatingPosition?()
                            vm.showSettingsToast("Позиция сброшена")
                        }
                    }
                    .frame(height: Grid.rowHeight)
                }
            }

            settingsGroup("Клавиши") {
                VStack(spacing: 0) {
                    keyInfoRow(icon: "magnifyingglass", title: "Поиск, валюты, приложения", key: "⌘ Space")
                    KitDivider(tokens: t)
                    keyInfoRow(icon: "arrow.up.arrow.down", title: "Раскрыть / свернуть День % и Радар", key: "⌘ Space → ↓ / ↑")
                    KitDivider(tokens: t)
                    keyInfoRow(icon: "globe", title: "Поиск в интернете (3D куб)", key: "⌘ Space → Tab")
                    KitDivider(tokens: t)
                    keyInfoRow(icon: "mic.fill", title: vm.voiceTapBehavior.shortTitle, key: vm.voiceShortcut.displayLabel)
                    KitDivider(tokens: t)
                    keyInfoRow(icon: "rectangle.split.2x1", title: "Окна: влево / вправо / вверх / вниз", key: "⌘ ⌥ ← → ↑ ↓")
                    KitDivider(tokens: t)
                    keyInfoRow(icon: "arrow.up.left.and.arrow.down.right", title: "Весь экран / центр", key: "⌘ ⌥ ↩")
                    KitDivider(tokens: t)
                    keyInfoRow(icon: "arrow.uturn.backward", title: "Вернуть размер окна", key: "⌘ ⌥ ⌫")
                    KitDivider(tokens: t)
                    keyInfoRow(icon: "display.2", title: "Другой монитор", key: "⌃ ⌥ ⌘ ← →")
                    KitDivider(tokens: t)
                    keyInfoRow(icon: "ladybug", title: "Голосовой баг-пакет агенту (block-mcp)", key: "⌃ ⌥ B")
                    KitDivider(tokens: t)
                    keyInfoRow(icon: "photo", title: "Буфер и фото", key: "⌥ I")
                    KitDivider(tokens: t)
                    keyInfoRow(icon: "macwindow", title: "Окно Block", key: "⌥ J")
                }
            }
        }
    }

    // MARK: - Settings: Models

    private var modelsSettings: some View {
        let deleteModel = vm.pendingDeleteModel
        let deleteSizeText = deleteModel.map { SpeechModelManager.formatBytes(vm.modelDiskBytes[$0] ?? 0) } ?? ""

        return VStack(alignment: .leading, spacing: Grid.sectionGap) {
            settingsGroup("По умолчанию") {
                VStack(spacing: 0) {
                    defaultModelRoleRow(
                        icon: "bolt.fill",
                        title: "Команды",
                        keycap: vm.voiceShortcut.displayLabel,
                        current: vm.commandModel,
                        onSelect: { vm.setCommandModel($0) }
                    )
                    KitDivider(tokens: t)
                    defaultModelRoleRow(
                        icon: "waveform",
                        title: "Заметки и диктовка",
                        keycap: "2× \(vm.voiceShortcut.displayLabel)",
                        current: vm.dictationModel,
                        onSelect: { vm.setDictationModel($0) }
                    )
                }
            }

            settingsGroup("Модели") {
                VStack(spacing: 0) {
                    let allModels = SpeechModelID.allCases
                    ForEach(Array(allModels.enumerated()), id: \.element.id) { idx, model in
                        modelCatalogRow(model)
                        if vm.downloadingModel == model {
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Rectangle()
                                        .fill(t.borderColor)
                                        .frame(height: 2)
                                    Rectangle()
                                        .fill(t.inkPrimary)
                                        .frame(width: max(4, geo.size.width * CGFloat(max(0.02, min(1.0, vm.modelDownloadProgress)))), height: 2)
                                        .animation(.easeOut(duration: 0.16), value: vm.modelDownloadProgress)
                                }
                            }
                            .frame(height: 2)
                        } else if idx < allModels.count - 1 {
                            KitDivider(tokens: t)
                        }
                    }
                }
            }

            settingsGroup("Память") {
                let running = vm.hasAnyRunningWorker
                let usedBytes = vm.activeWorkersMemoryBytes
                let totalBytes = max(1, vm.systemTotalMemoryBytes)
                let usedMB = Double(usedBytes) / (1024.0 * 1024.0)
                let usedGB = Double(usedBytes) / (1024.0 * 1024.0 * 1024.0)
                let totalGB = Int(round(Double(totalBytes) / (1024.0 * 1024.0 * 1024.0)))
                let frac = min(1.0, max(0.0, Double(usedBytes) / Double(totalBytes)))

                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Circle()
                            .fill(running ? Color(red: 0.25, green: 0.78, blue: 0.46) : t.inkMuted.opacity(0.35))
                            .frame(width: 7, height: 7)
                        if running {
                            Text(vm.activeWorkersTitle)
                                .font(t.rowLabelFont())
                                .foregroundColor(t.inkPrimary)
                                .lineLimit(1)
                            if usedBytes > 0 {
                                Text(String(format: "· %.0f МБ", usedMB))
                                    .font(.system(size: 12, design: .monospaced))
                                    .monospacedDigit()
                                    .foregroundColor(t.inkMuted)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            secondaryButton("Выгрузить") {
                                vm.evictWorkersForMemoryPressure()
                                vm.showSettingsToast("Модель выгружена из RAM")
                            }
                        } else {
                            Text("Ничего не загружено")
                                .font(t.rowLabelFont())
                                .foregroundColor(t.inkMuted)
                            Spacer()
                        }
                    }
                    .frame(height: Grid.rowHeight)

                    HStack(spacing: 12) {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 2, style: .continuous)
                                    .fill(t.fieldBG)
                                    .frame(height: 4)
                                RoundedRectangle(cornerRadius: 2, style: .continuous)
                                    .fill(t.inkSecondary)
                                    .frame(width: running ? max(6, geo.size.width * CGFloat(frac)) : 0, height: 4)
                                    .animation(.easeOut(duration: 0.2), value: usedBytes)
                            }
                            .frame(maxHeight: .infinity, alignment: .center)
                        }
                        .frame(height: 12)

                        Text(running ? String(format: "%.1f из %d ГБ", usedGB, totalGB) : String(format: "0.0 из %d ГБ", totalGB))
                            .font(.system(size: 11.5, design: .monospaced))
                            .monospacedDigit()
                            .foregroundColor(t.inkMuted)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .padding(.bottom, 12)

                    KitDivider(tokens: t)

                    HStack(spacing: 10) {
                        SettingIconTile(symbol: "timer", tokens: t)
                        Text("Выгружать через")
                            .font(t.rowLabelFont())
                            .foregroundColor(t.inkPrimary)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        HStack(spacing: 3) {
                            ForEach([(0, "Сразу"), (60, "1 мин"), (180, "3 мин"), (600, "10 мин")], id: \.0) { seconds, label in
                                let active = vm.parakeetIdleTTL == seconds
                                Button(action: { vm.setParakeetIdleTTL(seconds) }) {
                                    Text(label)
                                        .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                                        .foregroundColor(active ? t.primaryButtonFG : t.inkSecondary)
                                        .lineLimit(1)
                                        .padding(.horizontal, 9)
                                        .frame(height: 26)
                                        .background(active ? t.primaryButtonBG : Color.clear)
                                        .clipShape(RoundedRectangle(cornerRadius: vm.designKit == .mono ? 3 : 6, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(2)
                        .background(t.fieldBG)
                        .clipShape(RoundedRectangle(cornerRadius: vm.designKit == .mono ? 4 : 8, style: .continuous))
                    }
                    .frame(height: Grid.rowHeight)
                }
            }

            settingsGroup("Конвертер книг") {
                HStack(spacing: 10) {
                    SettingIconTile(symbol: "books.vertical", tokens: t)
                    Text("PDF, EPUB, MOBI, AZW3, FB2, TXT")
                        .font(t.rowLabelFont())
                        .foregroundColor(t.inkPrimary)
                        .lineLimit(1)
                    Spacer()
                    Text(BookProcessor.isEngineAvailable ? "Готов" : "Не найден")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(BookProcessor.isEngineAvailable ? t.inkPrimary : t.inkMuted)
                }
                .frame(height: Grid.rowHeight)
            }

            settingsGroup("Сеть") {
                compactToggleRow(icon: "sparkles", title: "Онлайн-режим", isOn: Binding(get: { vm.isOnline }, set: { vm.setOnline($0) }))
            }

            settingsGroup("ИИ-агенты (block-mcp)") {
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        SettingIconTile(symbol: "bolt.horizontal.circle", tokens: t)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Claude Code и Codex CLI")
                                .font(t.rowLabelFont())
                                .foregroundColor(t.inkPrimary)
                                .lineLimit(1)
                            Text(MCPClientConfigurator.defaultSymlinkURL.path)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(t.inkMuted)
                                .lineLimit(1)
                        }
                        Spacer()
                        let connected = vm.mcpStatus?.isFullyConnected == true
                        Text(vm.mcpStatus?.badgeText ?? "Проверка…")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(connected ? t.inkPrimary : t.inkMuted)
                            .lineLimit(1)
                    }
                    .frame(height: 50)

                    KitDivider(tokens: t)

                    HStack(spacing: 8) {
                        secondaryButton(vm.mcpStatus?.isFullyConnected == true ? "Проверить MCP" : "Подключить в Claude и Codex") {
                            vm.connectAndVerifyMCPFromSettings()
                        }
                        secondaryButton("Конфиг MCP") { vm.copyMCPConfig() }
                        Spacer()
                    }
                    .frame(height: Grid.rowHeight)
                }
            }

            settingsGroup("Хранилище") {
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        SettingIconTile(symbol: "folder", tokens: t)
                        Text(vm.engine.paths.vaultRoot.path)
                            .font(.system(size: 12.5, design: .monospaced))
                            .foregroundColor(t.inkPrimary)
                            .lineLimit(1)
                        Spacer()
                        Text("\(vm.stats?.totalItems ?? 0)")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(t.inkMuted)
                    }
                    .frame(height: Grid.rowHeight)

                    KitDivider(tokens: t)

                    HStack(spacing: 8) {
                        secondaryButton("Папка") { vm.openVaultFolder() }
                        secondaryButton("Индекс") { vm.reindexVault() }
                        secondaryButton("Конфиг MCP") { vm.copyMCPConfig() }
                        Spacer()
                    }
                    .frame(height: Grid.rowHeight)
                }
            }
        }
        .confirmationDialog(
            deleteModel.map { "Удалить \($0.title)?" } ?? "",
            isPresented: Binding(
                get: { vm.pendingDeleteModel != nil },
                set: { if !$0 { vm.pendingDeleteModel = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let m = deleteModel {
                Button("Удалить (\(deleteSizeText))", role: .destructive) {
                    vm.pendingDeleteModel = nil
                    vm.deleteSpeechModel(m)
                }
            }
            Button("Отмена", role: .cancel) {
                vm.pendingDeleteModel = nil
            }
        } message: {
            Text("Модель будет удалена с диска (\(deleteSizeText)). Ее можно скачать снова в любой момент.")
        }
    }

    private func defaultModelRoleRow(
        icon: String,
        title: String,
        keycap: String,
        current: SpeechModelID,
        onSelect: @escaping (SpeechModelID) -> Void
    ) -> some View {
        let installedList = SpeechModelID.allCases.filter { vm.installedModels.contains($0) }
        return HStack(spacing: 10) {
            SettingIconTile(symbol: icon, tokens: t)
            Text(title)
                .font(t.rowLabelFont())
                .foregroundColor(t.inkPrimary)
                .lineLimit(1)
            Text(keycap)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundColor(t.inkMuted)
                .lineLimit(1)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(t.fieldBG)
                .clipShape(RoundedRectangle(cornerRadius: vm.designKit == .mono ? 3 : 5, style: .continuous))
            Spacer(minLength: 8)
            Menu {
                ForEach(installedList) { model in
                    Button(action: { onSelect(model) }) {
                        if model == current {
                            Label("\(model.title) · \(model.speedLabel)", systemImage: "checkmark")
                        } else {
                            Text("\(model.title) · \(model.speedLabel)")
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(current.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(t.inkPrimary)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(t.inkMuted)
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(t.fieldBG)
                .clipShape(RoundedRectangle(cornerRadius: min(7, t.controlRadius), style: .continuous))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .frame(height: Grid.rowHeight)
    }

    private func modelCatalogRow(_ model: SpeechModelID) -> some View {
        let installed = vm.installedModels.contains(model)
        let isDownloading = vm.downloadingModel == model
        let isHovered = vm.hoveredModelID == model
        let diskBytes = vm.modelDiskBytes[model] ?? 0
        let sizeText = installed && diskBytes > 0 ? SpeechModelManager.formatBytes(diskBytes) : model.approxSizeLabel
        let roleSuffix = installed ? vm.roleLabel(for: model) : nil

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(model.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor((installed || isDownloading) ? t.inkPrimary : t.inkSecondary)
                    .lineLimit(1)

                HStack(spacing: 0) {
                    Text("\(model.languageTag) · \(model.speedLabel) · \(sizeText)")
                        .font(.system(size: 11.5, design: .monospaced))
                        .monospacedDigit()
                        .foregroundColor(t.inkMuted)
                        .lineLimit(1)
                    if let roleSuffix {
                        Text(" · \(roleSuffix)")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundColor(t.inkSecondary)
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 10)

            if isDownloading {
                HStack(spacing: 8) {
                    Text(vm.modelDownloadStatus.isEmpty ? "\(Int(round(vm.modelDownloadProgress * 100)))%" : vm.modelDownloadStatus)
                        .font(.system(size: 11.5, design: .monospaced))
                        .monospacedDigit()
                        .foregroundColor(t.inkSecondary)
                        .lineLimit(1)

                    Button(action: { vm.cancelSpeechModelDownload() }) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(t.inkSecondary)
                            .frame(width: 20, height: 20)
                            .background(t.fieldBG)
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Отменить загрузку")
                }
            } else if installed {
                Menu {
                    Button(action: { vm.setCommandModel(model) }) {
                        if vm.commandModel == model {
                            Label("Для команд", systemImage: "checkmark")
                        } else {
                            Text("Для команд")
                        }
                    }
                    Button(action: { vm.setDictationModel(model) }) {
                        if vm.dictationModel == model {
                            Label("Для заметок", systemImage: "checkmark")
                        } else {
                            Text("Для заметок")
                        }
                    }
                    Divider()
                    if let reason = vm.deleteDisabledReason(for: model) {
                        Button(reason) {}
                            .disabled(true)
                    } else {
                        Button("Удалить с диска…", role: .destructive) {
                            vm.pendingDeleteModel = model
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(isHovered ? t.inkPrimary : t.inkMuted)
                        .frame(width: 28, height: 28)
                        .background(isHovered ? t.fieldBG : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: min(7, t.controlRadius), style: .continuous))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .opacity(isHovered ? 1.0 : 0.60)
            } else {
                secondaryButton("Скачать") {
                    vm.downloadSpeechModel(model)
                }
                .disabled(vm.downloadingModel != nil)
                .opacity(vm.downloadingModel != nil ? 0.45 : 1.0)
            }
        }
        .frame(height: 56)
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                vm.hoveredModelID = model
            } else if vm.hoveredModelID == model {
                vm.hoveredModelID = nil
            }
        }
    }

    // MARK: - Strict 8pt Grid Settings Primitives

    private func sectionHeader(_ title: String) -> some View {
        Text(t.formatSectionLabel(title))
            .font(t.sectionLabelFont())
            .tracking(t.sectionLabelTracking())
            .foregroundColor(t.inkMuted)
    }

    private func settingsGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Grid.labelGap) {
            sectionHeader(title)
            content()
                .padding(.horizontal, Grid.cardInset)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(t.cardBG)
                .clipShape(RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous).stroke(t.borderColor, lineWidth: Grid.hairline))
        }
    }

    private func compactToggleRow(icon: String, title: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 10) {
            SettingIconTile(symbol: icon, tokens: t)
            Text(title)
                .font(t.rowLabelFont())
                .foregroundColor(t.inkPrimary)
                .lineLimit(1)
            Spacer(minLength: 10)
            JarvisToggle(isOn: isOn, tokens: t)
        }
        .frame(height: Grid.rowHeight)
    }

    private func compactRadioRow(selected: Bool, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundColor(selected ? t.inkPrimary : t.inkMuted)
                Text(title)
                    .font(t.rowLabelFont())
                    .foregroundColor(t.inkPrimary)
                Spacer()
            }
            .frame(height: Grid.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func keyInfoRow(icon: String, title: String, key: String) -> some View {
        HStack(spacing: 10) {
            SettingIconTile(symbol: icon, tokens: t)
            Text(title)
                .font(t.rowLabelFont())
                .foregroundColor(t.inkPrimary)
            Spacer()
            Text(key)
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .foregroundColor(t.inkSecondary)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(t.fieldBG)
                .clipShape(RoundedRectangle(cornerRadius: vm.designKit == .mono ? 3 : 6, style: .continuous))
        }
        .frame(height: Grid.rowHeight)
    }

    private func primaryActionButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium))
            .lineLimit(1)
            .foregroundColor(t.primaryButtonFG)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(t.primaryButtonBG)
            .clipShape(RoundedRectangle(cornerRadius: min(7, t.controlRadius), style: .continuous))
    }

    private func secondaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium))
            .lineLimit(1)
            .foregroundColor(t.inkPrimary)
            .padding(.horizontal, 11)
            .frame(height: 28)
            .background(t.fieldBG)
            .clipShape(RoundedRectangle(cornerRadius: min(7, t.controlRadius), style: .continuous))
    }
}
