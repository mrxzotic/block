import AppKit
import JarvisCore
import SwiftUI

/// Granola-style Live & Saved Multi-Speaker Meeting Workspace.
/// Modeled directly on the user's reference screenshot:
/// - Large editable meeting title
/// - Metadata pills row (`3 спикера`, `dd.MM.yyyy HH:mm`, `47 мин` / live timer)
/// - `Транскрипт` / `Заметки` underline tab bar
/// - Collapsible numbered topic sections (`1. ...`, `2. ...`)
/// - Color-coded speaker names + timestamps (`Александр 1:05`, `Виктор 1:13`, `Сергей 2:09`) with 1-click inline rename
/// - Zero `@State` macro, zero `ё`, zero `—` dashes.
public struct MeetingWorkspaceView: View {
    @ObservedObject var vm: IslandViewModel
    @ObservedObject var meeting: MeetingSessionController

    private var t: ThemeTokens { ThemeTokens(kit: vm.designKit, surface: vm.surface, systemIsDark: vm.systemIsDark) }

    public init(vm: IslandViewModel, meeting: MeetingSessionController) {
        self.vm = vm
        self.meeting = meeting
    }

    public var body: some View {
        VStack(spacing: 0) {
            topMeetingsBar
            KitDivider(tokens: t)

            if let doc = meeting.currentDocument {
                activeDocumentStage(doc)
            } else {
                emptyMeetingsLanding
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(t.canvasBG)
    }

    // MARK: - Top Control Strip (Saved Meetings Picker + Start/Stop Recording)

    private var topMeetingsBar: some View {
        let meetingHits = meeting.savedMeetings

        return HStack(spacing: 10) {
            if !meetingHits.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(meetingHits) { hit in
                            let isSelected = (meeting.currentVaultItem?.id == hit.id) || (meeting.currentDocument?.id == hit.id)
                            Button(action: {
                                guard !meeting.isRecording else {
                                    vm.showSettingsToast("Сначала завершите текущую запись")
                                    return
                                }
                                if let full = try? vm.engine.get(id: hit.id) {
                                    meeting.loadSavedMeeting(full)
                                }
                            }) {
                                HStack(spacing: 6) {
                                    Image(systemName: "person.2")
                                        .font(.system(size: 10.5))
                                    Text(hit.title.isEmpty ? "Встреча" : hit.title)
                                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                                        .lineLimit(1)
                                }
                                .foregroundColor(isSelected ? t.inkPrimary : t.inkSecondary)
                                .padding(.horizontal, 10)
                                .frame(height: 26)
                                .background(isSelected ? t.pillSelectedBG : t.fieldBG)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            } else {
                Text("Живой транскрипт звонков без ботов и BlackHole")
                    .font(.system(size: 12))
                    .foregroundColor(t.inkMuted)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Button(action: { vm.toggleMeetingCompanionOverlay() }) {
                HStack(spacing: 5) {
                    Image(systemName: vm.isMeetingCompanionVisible ? "pip.fill" : "pip")
                        .font(.system(size: 11, weight: .semibold))
                    Text("Поверх звонка")
                        .font(.system(size: 12, weight: vm.isMeetingCompanionVisible ? .semibold : .medium))
                }
                .foregroundColor(vm.isMeetingCompanionVisible ? t.inkPrimary : t.inkSecondary)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(vm.isMeetingCompanionVisible ? t.pillSelectedBG : t.fieldBG)
                .clipShape(RoundedRectangle(cornerRadius: min(7, t.controlRadius), style: .continuous))
            }
            .buttonStyle(.plain)
            .help("Плавающее окно живого транскрипта поверх Zoom / Meet (⌃⌥M быстро скрыть или показать)")

            if meeting.isRecording {
                HStack(spacing: 8) {
                    LiveDualMeterPill(
                        levels: meeting.levels,
                        systemAudioActive: meeting.systemAudioActive,
                        isHeadphonesOutput: meeting.isHeadphonesOutput,
                        micColor: speakerColor(for: 0),
                        sysColor: speakerColor(for: 1),
                        mutedColor: t.inkMuted,
                        fieldBG: t.fieldBG
                    )
                    Button(action: { vm.stopLiveMeeting() }) {
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(Color.white)
                                .frame(width: 8, height: 8)
                            Text("Завершить")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background(t.recordingColor)
                        .clipShape(RoundedRectangle(cornerRadius: min(7, t.controlRadius), style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            } else {
                Button(action: { vm.startLiveMeeting(preferCompanionOverlay: false) }) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(t.recordingColor)
                            .frame(width: 7, height: 7)
                        Text("Начать встречу")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundColor(t.primaryButtonFG)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(t.primaryButtonBG)
                    .clipShape(RoundedRectangle(cornerRadius: min(7, t.controlRadius), style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, Grid.pageMargin)
        .frame(height: 46)
        .background(t.cardBG.opacity(0.65))
    }

    // MARK: - Editorial Document Card (Reference Screenshot Layout)

    private func activeDocumentStage(_ doc: MeetingDocument) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if !meeting.statusWarning.isEmpty {
                        warningBanner
                    }

                    // 1) Editable Large Bold Title
                    TextField(
                        "Название встречи",
                        text: Binding(
                            get: { doc.title },
                            set: { meeting.updateTitle($0) }
                        )
                    )
                    .textFieldStyle(.plain)
                    .font(.system(size: 24, weight: .bold, design: vm.designKit == .mono ? .monospaced : .default))
                    .foregroundColor(t.inkPrimary)

                    // 2) Metadata Pills Row (`3 спикера` | `21.04.2026 15:30` | `47 мин`) + Quick Actions
                    metadataPillsRow(doc)

                    // 3) Inline Speaker Rename or Section Creation Bar (when active)
                    if meeting.renamingSpeakerID != nil {
                        speakerRenameBar
                            .id("meeting-inline-edit-bar")
                    } else if meeting.isAddingSection {
                        addSectionBar
                            .id("meeting-inline-edit-bar")
                    }

                    // 4) Underline Tab Bar (`Транскрипт` | `Заметки`) + Speaker Filter Chips
                    tabsHeaderRow(doc)

                    // 5) Body Content
                    if meeting.activeTab == .transcript {
                        transcriptFeed(doc)
                    } else {
                        notesEditor(doc)
                    }

                    Color.clear
                        .frame(height: 1)
                        .id("meeting-bottom-anchor")
                }
                .padding(32)
                .frame(maxWidth: 780, alignment: .leading)
                .background(t.cardBG)
                .clipShape(RoundedRectangle(cornerRadius: t.cardRadius + 2, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: t.cardRadius + 2, style: .continuous)
                        .stroke(t.borderColor, lineWidth: Grid.hairline)
                )
                .padding(.horizontal, Grid.pageMargin)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .onChange(of: "\(doc.utterances.count):\(doc.utterances.last?.text.count ?? 0)") { _, _ in
                if meeting.isRecording && meeting.followLiveBottom {
                    withAnimation(.easeOut(duration: 0.18)) {
                        proxy.scrollTo("meeting-bottom-anchor", anchor: .bottom)
                    }
                }
            }
            .onChange(of: "\(meeting.renamingSpeakerID ?? ""):\(meeting.isAddingSection)") { _, _ in
                if meeting.renamingSpeakerID != nil || meeting.isAddingSection {
                    withAnimation(.easeOut(duration: 0.18)) {
                        proxy.scrollTo("meeting-inline-edit-bar", anchor: .top)
                    }
                }
            }
        }
    }

    private var isCalmQuietRoomHint: Bool {
        meeting.systemAudioActive && !meeting.isSystemMicMuted && !meeting.canOfferAudioPermissionHint && meeting.statusWarning.hasPrefix("Пока ")
    }

    private var warningBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: isCalmQuietRoomHint ? "info.circle" : "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundColor(isCalmQuietRoomHint ? t.inkSecondary : Color(red: 0.92, green: 0.56, blue: 0.18))
            Text(meeting.statusWarning)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(t.inkPrimary)
            Spacer()
            if meeting.isSystemMicMuted && meeting.isRecording {
                Button("Включить микрофон") { meeting.unmuteSystemMicrophone() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(t.accentColor)
            } else if (!meeting.systemAudioActive || meeting.canOfferAudioPermissionHint) && meeting.isRecording {
                Button(meeting.systemAudioActive ? "Проверить доступ" : "Разрешить звук") { meeting.openSystemAudioPrivacySettings() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(t.accentColor)
            }
            Button(action: { meeting.dismissWarning() }) {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(t.inkMuted)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(t.fieldBG)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func metadataPillsRow(_ doc: MeetingDocument) -> some View {
        HStack(spacing: 8) {
            // Pill 1: Overlapping colored speaker circles + count (`3 спикера`)
            HStack(spacing: 7) {
                overlappingSpeakerDots(doc)
                Text(MeetingTimeFormatter.russianSpeakersCount(doc.activeSpeakerCount))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(t.inkPrimary)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(t.fieldBG)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

            // Pill 2: Date & Time (`21.04.2026 15:30`)
            HStack(spacing: 6) {
                Image(systemName: "calendar")
                    .font(.system(size: 11.5))
                    .foregroundColor(t.inkMuted)
                Text(Self.dateFmt.string(from: doc.startedAt))
                    .font(.system(size: 12.5, weight: .regular))
                    .monospacedDigit()
                    .foregroundColor(t.inkSecondary)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(t.fieldBG)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

            // Pill 3: Duration (`47 мин` or isolated 1 Hz live timer)
            HStack(spacing: 6) {
                if meeting.isRecording {
                    TimelineView(.animation(minimumInterval: 0.5)) { tl in
                        let pulse = 0.45 + 0.55 * (0.5 + 0.5 * sin(tl.date.timeIntervalSinceReferenceDate * 4.2))
                        Circle()
                            .fill(t.recordingColor.opacity(pulse))
                            .frame(width: 7, height: 7)
                    }
                    LiveMeetingTimerText(
                        clock: meeting.clock,
                        fallbackSeconds: doc.durationSeconds,
                        font: .system(size: 12.5, weight: .semibold, design: .monospaced),
                        color: t.inkPrimary
                    )
                } else {
                    Image(systemName: "clock")
                        .font(.system(size: 11.5))
                        .foregroundColor(t.inkMuted)
                    Text(MeetingTimeFormatter.durationPill(doc.durationSeconds))
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundColor(t.inkSecondary)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(t.fieldBG)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

            Spacer(minLength: 8)

            Button(action: {
                if meeting.isAddingSection {
                    meeting.isAddingSection = false
                    meeting.pendingSectionAnchorUtteranceID = nil
                } else {
                    meeting.beginAddingSection(beforeUtteranceID: nil)
                }
            }) {
                HStack(spacing: 4) {
                    Image(systemName: "plus")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("Раздел")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundColor(t.inkSecondary)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(t.fieldBG)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)

            Button(action: {
                let text = meeting.formattedPlainTranscriptForCopy()
                guard !text.isEmpty else { return }
                vm.copyTextToClipboard(text)
            }) {
                HStack(spacing: 5) {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11))
                    Text("Копировать")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundColor(t.inkSecondary)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(t.fieldBG)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    private func overlappingSpeakerDots(_ doc: MeetingDocument) -> some View {
        let activeSpeakers: [MeetingSpeaker] = {
            let used = Set(doc.utterances.map(\.speakerID))
            let filtered = doc.speakers.filter { used.isEmpty || used.contains($0.id) }
            return Array((filtered.isEmpty ? doc.speakers : filtered).prefix(4))
        }()

        return HStack(spacing: -5) {
            ForEach(Array(activeSpeakers.enumerated()), id: \.element.id) { _, spk in
                let col = speakerColor(for: spk.colorIndex)
                ZStack {
                    Circle()
                        .fill(col)
                        .frame(width: 18, height: 18)
                    Text(String(spk.name.prefix(1)).uppercased())
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(.white)
                }
                .overlay(Circle().stroke(t.cardBG, lineWidth: 1.5))
            }
        }
    }

    private var speakerRenameBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "person.text.rectangle")
                .font(.system(size: 12.5))
                .foregroundColor(t.inkSecondary)
            TextField("Имя спикера (например: Виктор)", text: $meeting.renameDraftText)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundColor(t.inkPrimary)
                .onSubmit { meeting.commitSpeakerRename() }
            Button("Сохранить") { meeting.commitSpeakerRename() }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(t.inkPrimary)
            Button(action: { meeting.renamingSpeakerID = nil }) {
                Image(systemName: "xmark")
                    .font(.system(size: 11))
                    .foregroundColor(t.inkMuted)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(t.fieldBG)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var addSectionBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "list.number")
                .font(.system(size: 12.5))
                .foregroundColor(t.inkSecondary)
            TextField("Название раздела (например: Открытые вопросы и техника)", text: $meeting.newSectionDraftTitle)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundColor(t.inkPrimary)
                .onSubmit { meeting.commitNewSection() }
            Button("Добавить") { meeting.commitNewSection() }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(t.inkPrimary)
            Button(action: {
                meeting.isAddingSection = false
                meeting.pendingSectionAnchorUtteranceID = nil
            }) {
                Image(systemName: "xmark")
                    .font(.system(size: 11))
                    .foregroundColor(t.inkMuted)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(t.fieldBG)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func tabsHeaderRow(_ doc: MeetingDocument) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 22) {
                ForEach(MeetingSessionController.MeetingWorkspaceTab.allCases) { tab in
                    let active = meeting.activeTab == tab
                    Button(action: { meeting.activeTab = tab }) {
                        VStack(spacing: 8) {
                            HStack(spacing: 6) {
                                Image(systemName: tab == .transcript ? "bubble.left.and.bubble.right.fill" : "note.text")
                                    .font(.system(size: 11.5))
                                Text(tab.title)
                                    .font(.system(size: 13, weight: active ? .semibold : .medium))
                            }
                            .foregroundColor(active ? t.inkPrimary : t.inkMuted)

                            Rectangle()
                                .fill(active ? t.inkPrimary : Color.clear)
                                .frame(height: 2)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                // Speaker filter chips when >= 2 speakers exist
                let usedIDs = Set(doc.utterances.map(\.speakerID))
                let visibleSpeakers = doc.speakers.filter { usedIDs.contains($0.id) }
                if visibleSpeakers.count >= 2 && meeting.activeTab == .transcript {
                    HStack(spacing: 5) {
                        Button(action: { meeting.speakerFilterID = nil }) {
                            Text("Все")
                                .font(.system(size: 11.5, weight: meeting.speakerFilterID == nil ? .semibold : .regular))
                                .foregroundColor(meeting.speakerFilterID == nil ? t.inkPrimary : t.inkMuted)
                                .padding(.horizontal, 8)
                                .frame(height: 22)
                                .background(meeting.speakerFilterID == nil ? t.pillSelectedBG : Color.clear)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)

                        ForEach(visibleSpeakers) { spk in
                            let active = meeting.speakerFilterID == spk.id
                            let col = speakerColor(for: spk.colorIndex)
                            Button(action: { meeting.speakerFilterID = active ? nil : spk.id }) {
                                HStack(spacing: 4) {
                                    Circle().fill(col).frame(width: 6, height: 6)
                                    Text(spk.name)
                                        .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                                }
                                .foregroundColor(active ? col : t.inkSecondary)
                                .padding(.horizontal, 8)
                                .frame(height: 22)
                                .background(active ? col.opacity(0.14) : Color.clear)
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            KitDivider(tokens: t)
        }
    }

    // MARK: - Speaker-Attributed Transcript Feed (With Collapsible Chapters)

    @ViewBuilder
    private func transcriptFeed(_ doc: MeetingDocument) -> some View {
        if doc.utterances.isEmpty && doc.sections.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    if meeting.isRecording {
                        ProgressView()
                            .controlSize(.small)
                        Text(meeting.transcribingChunksCount > 0 ? "Распознаю первую реплику (GigaAM v3)…" : "Слушаю ваш микрофон и участников звонка…")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundColor(t.inkSecondary)
                    } else {
                        Text("В этой встрече пока нет реплик.")
                            .font(.system(size: 13.5))
                            .foregroundColor(t.inkMuted)
                    }
                }
                if meeting.isRecording {
                    Text("Говорите свободно - реплики по спикерам с таймкодами появляются прямо по ходу разговора. Нажмите на имя спикера, чтобы подписать человека.")
                        .font(.system(size: 12.5))
                        .foregroundColor(t.inkMuted)
                }
            }
            .padding(.vertical, 24)
        } else {
            let blocks = buildDisplayBlocks(doc)
            LazyVStack(alignment: .leading, spacing: 18) {
                ForEach(blocks) { block in
                    switch block {
                    case .section(let sec):
                        sectionHeaderRow(sec)
                    case .utterance(let u):
                        utteranceRow(u)
                    }
                }

                if meeting.transcribingChunksCount > 0 {
                    HStack(spacing: 7) {
                        Circle()
                            .fill(t.accentColor.opacity(0.75))
                            .frame(width: 6, height: 6)
                        Text("Расшифровка реплики…")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(t.inkMuted)
                    }
                    .padding(.top, 4)
                }
            }
            .padding(.top, 4)
        }
    }

    private enum DisplayBlock: Identifiable {
        case section(MeetingSection)
        case utterance(MeetingUtterance)

        var id: String {
            switch self {
            case .section(let s): return "sec_\(s.id)"
            case .utterance(let u): return "utt_\(u.id)"
            }
        }
    }

    private func buildDisplayBlocks(_ doc: MeetingDocument) -> [DisplayBlock] {
        var out: [DisplayBlock] = []
        var emittedSections = Set<String>()
        var currentlyCollapsed = false

        for u in doc.utterances {
            let matchingSections = doc.sections.filter { $0.beforeUtteranceID == u.id && !emittedSections.contains($0.id) }
            for sec in matchingSections {
                emittedSections.insert(sec.id)
                out.append(.section(sec))
                currentlyCollapsed = sec.isCollapsed
            }
            if currentlyCollapsed { continue }
            if let filter = meeting.speakerFilterID, u.speakerID != filter { continue }
            out.append(.utterance(u))
        }

        for sec in doc.sections where !emittedSections.contains(sec.id) {
            out.append(.section(sec))
        }
        return out
    }

    private func sectionHeaderRow(_ sec: MeetingSection) -> some View {
        Button(action: { meeting.toggleSectionCollapsed(sec.id) }) {
            HStack(spacing: 8) {
                Text("\(sec.number). \(sec.title)")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundColor(t.inkPrimary)
                Spacer()
                Image(systemName: sec.isCollapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(t.inkMuted)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func utteranceRow(_ u: MeetingUtterance) -> some View {
        let color = speakerColor(for: u.colorIndex)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Button(action: {
                    meeting.beginRenamingSpeaker(u.speakerID, currentName: u.speakerName)
                }) {
                    Text(u.speakerName)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(color)
                }
                .buttonStyle(.plain)
                .help("Нажмите, чтобы переименовать спикера")

                Text(u.formattedTimestamp)
                    .font(.system(size: 13, weight: .regular))
                    .monospacedDigit()
                    .foregroundColor(color.opacity(0.72))

                Spacer()
            }

            Text(u.text)
                .font(.system(size: 14.5, weight: .regular))
                .lineSpacing(4.5)
                .foregroundColor(t.inkPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .contextMenu {
            Menu("Назначить спикера") {
                ForEach(meeting.speakersForReassignment()) { spk in
                    Button(action: {
                        meeting.reassignUtteranceSpeaker(utteranceID: u.id, toSpeakerID: spk.id)
                    }) {
                        if spk.id == u.speakerID {
                            Label(spk.name, systemImage: "checkmark")
                        } else {
                            Text(spk.name)
                        }
                    }
                }
                Divider()
                Button("Новый спикер…") {
                    meeting.reassignUtteranceToNewSpeaker(utteranceID: u.id)
                }
            }
            Button("Переименовать спикера…") {
                meeting.beginRenamingSpeaker(u.speakerID, currentName: u.speakerName)
            }
            Button("Вставить раздел перед этой репликой…") {
                meeting.beginAddingSection(beforeUtteranceID: u.id)
            }
            Button("Копировать реплику") {
                vm.copyTextToClipboard("\(u.speakerName) [\(u.formattedTimestamp)]: \(u.text)")
            }
        }
    }

    private func notesEditor(_ doc: MeetingDocument) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Заметки и договоренности по встрече (сохраняются локально в тот же Markdown-файл ~/Block/meetings):")
                .font(.system(size: 12))
                .foregroundColor(t.inkMuted)

            TextEditor(
                text: Binding(
                    get: { doc.notes },
                    set: { meeting.updateNotes($0) }
                )
            )
            .font(.system(size: 14))
            .foregroundColor(t.inkPrimary)
            .scrollContentBackground(.hidden)
            .padding(12)
            .frame(minHeight: 280)
            .background(t.fieldBG)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    // MARK: - Empty Landing State

    private var emptyMeetingsLanding: some View {
        VStack(spacing: 16) {
            Spacer()
            ZStack {
                Circle()
                    .fill(t.fieldBG)
                    .frame(width: 56, height: 56)
                Image(systemName: "person.2.wave.2.fill")
                    .font(.system(size: 22))
                    .foregroundColor(t.inkPrimary)
            }

            Text("Встречи и живой транскрипт")
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(t.inkPrimary)

            Text("Block перехватывает системный звук звонка (Zoom, Google Meet, Телемост, Telegram) и ваш микрофон напрямую на устройстве без BlackHole и ботов в звонке. Реплики по спикерам с таймкодами идут в реальном времени.")
                .font(.system(size: 13))
                .foregroundColor(t.inkSecondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .frame(maxWidth: 460)

            Button(action: { vm.startLiveMeeting(preferCompanionOverlay: false) }) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(t.recordingColor)
                        .frame(width: 8, height: 8)
                    Text("Начать запись встречи")
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundColor(t.primaryButtonFG)
                .padding(.horizontal, 18)
                .frame(height: 36)
                .background(t.primaryButtonBG)
                .clipShape(RoundedRectangle(cornerRadius: min(9, t.controlRadius), style: .continuous))
            }
            .buttonStyle(.plain)
            .padding(.top, 4)

            Text("Или скажите в ⌥ Space: «запиши встречу» / «останови встречу»")
                .font(.system(size: 11.5))
                .foregroundColor(t.inkMuted)

            Spacer()
        }
        .padding(Grid.pageMargin)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Reference Screenshot Speaker Palette (High-Contrast on Both Paper & Obsidian)

    private func speakerColor(for index: Int) -> Color {
        MeetingSpeakerPalette.color(for: index, isLight: t.isLight)
    }

    private static let dateFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "dd.MM.yyyy HH:mm"
        return f
    }()
}

enum MeetingSpeakerPalette {
    static func color(for index: Int, isLight: Bool) -> Color {
        switch abs(index) % 6 {
        case 0:
            // Emerald Green ("Александр 1:05")
            return isLight ? Color(red: 0.145, green: 0.635, blue: 0.267) : Color(red: 0.290, green: 0.840, blue: 0.455)
        case 1:
            // Warm Orange ("Виктор 1:13")
            return isLight ? Color(red: 0.886, green: 0.455, blue: 0.114) : Color(red: 0.984, green: 0.573, blue: 0.235)
        case 2:
            // Royal Purple ("Сергей 2:09")
            return isLight ? Color(red: 0.545, green: 0.322, blue: 0.886) : Color(red: 0.682, green: 0.518, blue: 0.980)
        case 3:
            // Ocean Blue
            return isLight ? Color(red: 0.145, green: 0.455, blue: 0.886) : Color(red: 0.376, green: 0.647, blue: 0.980)
        case 4:
            // Crimson Rose
            return isLight ? Color(red: 0.835, green: 0.184, blue: 0.380) : Color(red: 0.969, green: 0.424, blue: 0.569)
        default:
            // Deep Teal
            return isLight ? Color(red: 0.055, green: 0.580, blue: 0.533) : Color(red: 0.176, green: 0.831, blue: 0.749)
        }
    }
}

/// Isolated 1 Hz timer leaf view: ONLY this tiny 5-char `Text` re-evaluates once per second during calls!
struct LiveMeetingTimerText: View {
    @ObservedObject var clock: MeetingLiveClock
    var fallbackSeconds: Double = 0
    let font: Font
    let color: Color

    var body: some View {
        Text(MeetingTimeFormatter.mmss(max(fallbackSeconds, clock.elapsedSeconds)))
            .font(font)
            .monospacedDigit()
            .foregroundColor(color)
            .lineLimit(1)
    }
}

private struct LiveDualMeterPill: View {
    @ObservedObject var levels: MeetingAudioLevels
    let systemAudioActive: Bool
    var isHeadphonesOutput: Bool = false
    let micColor: Color
    let sysColor: Color
    let mutedColor: Color
    let fieldBG: Color

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                Image(systemName: "mic.fill")
                    .font(.system(size: 10))
                    .foregroundColor(micColor)
                Capsule()
                    .fill(micColor.opacity(0.28 + Double(levels.micLevel) * 0.72))
                    .frame(width: 15, height: 5)
            }
            .help("Ваш микрофон")

            HStack(spacing: 4) {
                let sysIcon = !systemAudioActive
                    ? "speaker.slash.fill"
                    : (isHeadphonesOutput ? "headphones" : "speaker.wave.2.fill")
                Image(systemName: sysIcon)
                    .font(.system(size: 10))
                    .foregroundColor(systemAudioActive ? sysColor : mutedColor)
                Capsule()
                    .fill((systemAudioActive ? sysColor : mutedColor).opacity(0.28 + Double(levels.systemLevel) * 0.72))
                    .frame(width: 15, height: 5)
            }
            .help(systemAudioActive
                  ? (isHeadphonesOutput ? "Звук звонка (наушники - без эхо-гейта)" : "Системный звук звонка")
                  : "Системный звук не подключен")
        }
        .padding(.horizontal, 9)
        .frame(height: 25)
        .background(fieldBG)
        .clipShape(Capsule())
    }
}

// MARK: - Granola-Style Floating Call Companion Panel («Поверх звонка», ~368x488, sharingType = .none)

final class MeetingCompanionPanel: NSPanel {
    var onEscapeKey: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Enables standard clipboard/undo key equivalents (`⌘X`, `⌘C`, `⌘V`, `⌘A`, `⌘Z`, `⇧⌘Z`) and `Escape`
    /// inside `.nonactivatingPanel` text fields even when Zoom / Meet / Browser owns the macOS menu bar!
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isKeyWindow {
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if event.keyCode == 53 && mods.isEmpty { // Escape
                onEscapeKey?()
                makeFirstResponder(nil)
                return true
            }
            if let chars = event.charactersIgnoringModifiers?.lowercased() {
                if mods == .command {
                    switch chars {
                    case "x":
                        if NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self) { return true }
                    case "c":
                        if NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self) { return true }
                    case "v":
                        if NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self) { return true }
                    case "a":
                        if NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self) { return true }
                    case "z":
                        if NSApp.sendAction(Selector(("undo:")), to: nil, from: self) { return true }
                    default:
                        break
                    }
                } else if mods == [.command, .shift], chars == "z" {
                    if NSApp.sendAction(Selector(("redo:")), to: nil, from: self) { return true }
                }
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Compact floating live transcript companion card (`level = .floating`) that stays visible above Zoom,
/// Google Meet, Aside Browser, Telegram, and presentation slides during active calls.
/// Sets `panel.sharingType = .none` and pairs with global `⌃⌥M` instant hide/show without stopping capture.
@MainActor
public final class MeetingCompanionPanelController: NSObject, NSWindowDelegate {
    public static let defaultWidth: CGFloat = 368
    public static let defaultHeight: CGFloat = 488

    private let vm: IslandViewModel
    private var panel: MeetingCompanionPanel?
    private var hasPlacedInitialFrame = false

    public var sharingType: NSWindow.SharingType {
        panel?.sharingType ?? .none
    }

    public var isVisible: Bool {
        panel?.isVisible ?? false
    }

    public init(viewModel: IslandViewModel) {
        self.vm = viewModel
        super.init()

        viewModel.onMeetingCompanionChanged = { [weak self] visible in
            guard let self else { return }
            if visible {
                self.show()
            } else {
                self.hide()
            }
        }

        viewModel.onFocusMeetingCompanionRename = { [weak self] in
            self?.focusRenameTextField()
        }
    }

    public func focusRenameTextField(retryCount: Int = 2) {
        guard let panel, panel.isVisible else { return }
        panel.makeKey()
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, panel.isVisible,
                  self.vm.meetingSession.renamingSpeakerID != nil,
                  let content = panel.contentView else { return }
            // Match specifically the speaker-rename NSTextField ("Имя спикера") so we NEVER focus the meeting title field
            // if SwiftUI's NSHostingView needs one extra runloop tick after `.contextMenu` dismissal!
            if let tf = Self.findEditableTextField(in: content, placeholder: "Имя спикера") {
                panel.makeFirstResponder(tf)
                if let editor = panel.fieldEditor(false, for: tf) as? NSTextView {
                    editor.selectAll(nil)
                }
            } else if retryCount > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
                    self?.focusRenameTextField(retryCount: retryCount - 1)
                }
            }
        }
    }

    private static func findEditableTextField(in view: NSView, placeholder: String) -> NSTextField? {
        if let tf = view as? NSTextField, tf.isEditable, tf.placeholderString == placeholder {
            return tf
        }
        for sub in view.subviews {
            if let hit = findEditableTextField(in: sub, placeholder: placeholder) { return hit }
        }
        return nil
    }

    public func show() {
        if panel == nil {
            createPanel()
        }
        guard let panel else { return }
        applyAppearance(vm.surface)

        if !hasPlacedInitialFrame {
            placeAtDefaultScreenCorner(panel)
            hasPlacedInitialFrame = true
        } else {
            clampIntoVisibleScreen(panel)
        }

        panel.orderFrontRegardless()
        if !vm.isMeetingCompanionVisible {
            vm.isMeetingCompanionVisible = true
        }
    }

    public func hide() {
        if let panel, panel.isVisible {
            panel.orderOut(nil)
        }
        if vm.isMeetingCompanionVisible {
            vm.isMeetingCompanionVisible = false
        }
    }

    public func applyAppearance(_ theme: SurfaceTheme) {
        guard let panel else { return }
        switch theme {
        case .auto:
            panel.appearance = nil
        case .paper:
            panel.appearance = NSAppearance(named: .aqua)
        case .obsidian:
            panel.appearance = NSAppearance(named: .darkAqua)
        }
    }

    private func createPanel() {
        let rect = NSRect(x: 0, y: 0, width: Self.defaultWidth, height: Self.defaultHeight)
        let p = MeetingCompanionPanel(
            contentRect: rect,
            styleMask: [.titled, .resizable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.title = "Block · Поверх звонка"
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.titlebarSeparatorStyle = .none
        p.standardWindowButton(.closeButton)?.isHidden = true
        p.standardWindowButton(.miniaturizeButton)?.isHidden = true
        p.standardWindowButton(.zoomButton)?.isHidden = true

        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.becomesKeyOnlyIfNeeded = true
        p.isMovableByWindowBackground = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        // Exclude from standard legacy/window capture (`sharingType = .none`); paired with `⌃⌥M` quick-hide for full-screen ScreenCaptureKit
        p.sharingType = .none
        p.minSize = NSSize(width: 316, height: 356)
        p.maxSize = NSSize(width: 580, height: 860)
        p.delegate = self
        p.onEscapeKey = { [weak self] in
            self?.vm.meetingSession.renamingSpeakerID = nil
        }

        let root = MeetingCompanionOverlayView(vm: vm, meeting: vm.meetingSession)
        let hosting = NSHostingView(rootView: root)
        hosting.autoresizingMask = [.width, .height]
        p.contentView = hosting
        p.setFrameAutosaveName("BlockMeetingCompanionOverlay")

        self.panel = p
    }

    private func placeAtDefaultScreenCorner(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first!
        let vf = screen.visibleFrame
        let w = max(panel.minSize.width, min(vf.width - 32, panel.frame.width > 0 ? panel.frame.width : Self.defaultWidth))
        let h = max(panel.minSize.height, min(vf.height - 40, panel.frame.height > 0 ? panel.frame.height : Self.defaultHeight))
        let x = round(vf.maxX - w - 20)
        let y = round(vf.maxY - h - 24)
        panel.setFrame(NSRect(x: x, y: y, width: w, height: h), display: false)
    }

    private func clampIntoVisibleScreen(_ panel: NSPanel) {
        let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first!
        let vf = screen.visibleFrame
        var f = panel.frame
        if f.maxX > vf.maxX { f.origin.x = vf.maxX - f.width - 12 }
        if f.minX < vf.minX { f.origin.x = vf.minX + 12 }
        if f.maxY > vf.maxY { f.origin.y = vf.maxY - f.height - 12 }
        if f.minY < vf.minY { f.origin.y = vf.minY + 12 }
        panel.setFrame(f, display: false)
    }

    public func windowWillClose(_ notification: Notification) {
        if vm.isMeetingCompanionVisible {
            vm.isMeetingCompanionVisible = false
        }
    }
}

/// SwiftUI view for the compact floating call companion card («Поверх звонка»).
/// Zero `@State` macro, zero `ё`, zero `—`.
struct MeetingCompanionOverlayView: View {
    @ObservedObject var vm: IslandViewModel
    @ObservedObject var meeting: MeetingSessionController

    private var t: ThemeTokens { ThemeTokens(kit: vm.designKit, surface: vm.surface, systemIsDark: vm.systemIsDark) }

    var body: some View {
        VStack(spacing: 0) {
            companionTopBar
            KitDivider(tokens: t)

            if !meeting.statusWarning.isEmpty {
                companionWarningStrip
                KitDivider(tokens: t)
            }

            if meeting.renamingSpeakerID != nil {
                companionRenameBar
                KitDivider(tokens: t)
            }

            if let doc = meeting.currentDocument {
                companionTitleRow(doc)
                KitDivider(tokens: t)
                companionTranscriptScroll(doc)
                KitDivider(tokens: t)
                companionQuickNoteRow
            } else {
                companionEmptyState
            }

            KitDivider(tokens: t)
            companionFooterActions
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(t.cardBG.opacity(0.97))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(t.borderColor, lineWidth: 1)
        )
    }

    private var companionTopBar: some View {
        HStack(spacing: 8) {
            if meeting.isRecording {
                HStack(spacing: 6) {
                    TimelineView(.animation(minimumInterval: 0.5)) { tl in
                        let pulse = 0.45 + 0.55 * (0.5 + 0.5 * sin(tl.date.timeIntervalSinceReferenceDate * 4.2))
                        Circle()
                            .fill(t.recordingColor.opacity(pulse))
                            .frame(width: 7, height: 7)
                    }
                    LiveMeetingTimerText(
                        clock: meeting.clock,
                        fallbackSeconds: meeting.currentDocument?.durationSeconds ?? 0,
                        font: .system(size: 12, weight: .semibold, design: .monospaced),
                        color: t.inkPrimary
                    )
                }
            } else {
                HStack(spacing: 5) {
                    Image(systemName: "person.2.wave.2")
                        .font(.system(size: 11))
                        .foregroundColor(t.inkSecondary)
                    Text("Поверх звонка")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(t.inkPrimary)
                }
            }

            Button(action: { vm.setMeetingCompanionVisible(false) }) {
                HStack(spacing: 4) {
                    Image(systemName: "eye.slash")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text("Скрыть ⌃⌥M")
                        .font(.system(size: 10.5, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundColor(t.inkSecondary)
                .padding(.horizontal, 8)
                .frame(height: 21)
                .background(t.fieldBG)
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Мгновенно скрыть или вернуть окно (⌃⌥M). Запись встречи продолжится в фоне.")

            Spacer(minLength: 4)

            if meeting.isRecording {
                LiveDualMeterPill(
                    levels: meeting.levels,
                    systemAudioActive: meeting.systemAudioActive,
                    isHeadphonesOutput: meeting.isHeadphonesOutput,
                    micColor: MeetingSpeakerPalette.color(for: 0, isLight: t.isLight),
                    sysColor: MeetingSpeakerPalette.color(for: 1, isLight: t.isLight),
                    mutedColor: t.inkMuted,
                    fieldBG: t.fieldBG
                )
            }

            Button(action: { vm.setMeetingCompanionVisible(false) }) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(t.inkMuted)
                    .frame(width: 22, height: 22)
                    .background(t.fieldBG)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Скрыть плавающее окно (запись продолжится)")
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
    }

    private var isCalmQuietRoomHint: Bool {
        meeting.systemAudioActive && !meeting.isSystemMicMuted && !meeting.canOfferAudioPermissionHint && meeting.statusWarning.hasPrefix("Пока ")
    }

    private var companionWarningStrip: some View {
        HStack(spacing: 7) {
            Image(systemName: isCalmQuietRoomHint ? "info.circle" : "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundColor(isCalmQuietRoomHint ? t.inkSecondary : Color(red: 0.92, green: 0.56, blue: 0.18))
            Text(meeting.statusWarning)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(t.inkPrimary)
                .lineLimit(2)
            Spacer(minLength: 4)
            if meeting.isSystemMicMuted && meeting.isRecording {
                Button("Вкл.") { meeting.unmuteSystemMicrophone() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(t.accentColor)
            } else if (!meeting.systemAudioActive || meeting.canOfferAudioPermissionHint) && meeting.isRecording {
                Button("Доступ") { meeting.openSystemAudioPrivacySettings() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(t.accentColor)
            }
            Button(action: { meeting.dismissWarning() }) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(t.inkMuted)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(t.fieldBG.opacity(0.85))
    }

    private var companionRenameBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "person.text.rectangle")
                .font(.system(size: 11.5))
                .foregroundColor(t.inkSecondary)
            TextField("Имя спикера", text: $meeting.renameDraftText)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundColor(t.inkPrimary)
                .onSubmit { meeting.commitSpeakerRename() }
            Button("ОК") { meeting.commitSpeakerRename() }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(t.inkPrimary)
            Button(action: { meeting.renamingSpeakerID = nil }) {
                Image(systemName: "xmark")
                    .font(.system(size: 10))
                    .foregroundColor(t.inkMuted)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(t.fieldBG)
    }

    private func companionTitleRow(_ doc: MeetingDocument) -> some View {
        HStack(spacing: 8) {
            TextField(
                "Название встречи",
                text: Binding(
                    get: { doc.title },
                    set: { meeting.updateTitle($0) }
                )
            )
            .textFieldStyle(.plain)
            .font(.system(size: 13.5, weight: .semibold))
            .foregroundColor(t.inkPrimary)
            .lineLimit(1)

            Spacer(minLength: 4)

            Text(MeetingTimeFormatter.russianSpeakersCount(doc.activeSpeakerCount))
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(t.inkMuted)
                .padding(.horizontal, 7)
                .frame(height: 20)
                .background(t.fieldBG)
                .clipShape(Capsule())
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
    }

    private func companionTranscriptScroll(_ doc: MeetingDocument) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                if doc.utterances.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            if meeting.isRecording {
                                ProgressView()
                                    .controlSize(.small)
                                Text(meeting.transcribingChunksCount > 0 ? "Распознаю первую реплику…" : "Слушаю звонок и микрофон…")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundColor(t.inkSecondary)
                            } else {
                                Text("Пока нет реплик")
                                    .font(.system(size: 12.5))
                                    .foregroundColor(t.inkMuted)
                            }
                        }
                        if meeting.isRecording {
                            Text("Кликните на имя любого спикера, чтобы подписать собеседника прямо по ходу звонка.")
                                .font(.system(size: 11.5))
                                .foregroundColor(t.inkMuted)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                } else {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(doc.utterances) { u in
                            let col = MeetingSpeakerPalette.color(for: u.colorIndex, isLight: t.isLight)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Button(action: {
                                        meeting.beginRenamingSpeaker(u.speakerID, currentName: u.speakerName)
                                        vm.onFocusMeetingCompanionRename?()
                                    }) {
                                        Text(u.speakerName)
                                            .font(.system(size: 12.5, weight: .semibold))
                                            .foregroundColor(col)
                                    }
                                    .buttonStyle(.plain)
                                    .help("Переименовать спикера")

                                    Text(u.formattedTimestamp)
                                        .font(.system(size: 11.5, weight: .regular))
                                        .monospacedDigit()
                                        .foregroundColor(col.opacity(0.74))

                                    Spacer()
                                }

                                Text(u.text)
                                    .font(.system(size: 13.5, weight: .regular))
                                    .lineSpacing(3.2)
                                    .foregroundColor(t.inkPrimary)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .contextMenu {
                                Menu("Назначить спикера") {
                                    ForEach(meeting.speakersForReassignment()) { spk in
                                        Button(action: {
                                            meeting.reassignUtteranceSpeaker(utteranceID: u.id, toSpeakerID: spk.id)
                                        }) {
                                            if spk.id == u.speakerID {
                                                Label(spk.name, systemImage: "checkmark")
                                            } else {
                                                Text(spk.name)
                                            }
                                        }
                                    }
                                    Divider()
                                    Button("Новый спикер…") {
                                        meeting.reassignUtteranceToNewSpeaker(utteranceID: u.id)
                                        vm.onFocusMeetingCompanionRename?()
                                    }
                                }
                                Button("Переименовать спикера…") {
                                    meeting.beginRenamingSpeaker(u.speakerID, currentName: u.speakerName)
                                    vm.onFocusMeetingCompanionRename?()
                                }
                                Button("Копировать реплику") {
                                    vm.copyTextToClipboard("\(u.speakerName) [\(u.formattedTimestamp)]: \(u.text)")
                                }
                            }
                        }

                        if meeting.transcribingChunksCount > 0 {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(t.accentColor.opacity(0.8))
                                    .frame(width: 5.5, height: 5.5)
                                Text("Расшифровка…")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundColor(t.inkMuted)
                            }
                        }

                        Color.clear
                            .frame(height: 1)
                            .id("companion-bottom-anchor")
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 11)
                }
            }
            .onChange(of: "\(doc.utterances.count):\(doc.utterances.last?.text.count ?? 0)") { _, _ in
                if meeting.isRecording && meeting.followLiveBottom {
                    withAnimation(.easeOut(duration: 0.16)) {
                        proxy.scrollTo("companion-bottom-anchor", anchor: .bottom)
                    }
                }
            }
        }
    }

    private var companionQuickNoteRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "note.text.badge.plus")
                .font(.system(size: 12))
                .foregroundColor(t.inkMuted)
            TextField("Быстрая заметка в протокол…", text: $meeting.quickNoteDraft)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundColor(t.inkPrimary)
                .frame(maxWidth: .infinity)
                .onSubmit { meeting.appendQuickNote() }
            if !meeting.quickNoteDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button(action: { meeting.appendQuickNote() }) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 15))
                        .foregroundColor(t.inkPrimary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(t.fieldBG.opacity(0.55))
    }

    private var companionEmptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "person.2.wave.2.fill")
                .font(.system(size: 20))
                .foregroundColor(t.inkSecondary)
            Text("Живой транскрипт поверх звонка")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundColor(t.inkPrimary)
            Text("Реплики по людям прямо поверх Zoom, Meet или браузера. Нажмите ⌃⌥M, чтобы мгновенно скрыть или вернуть карточку.")
                .font(.system(size: 12))
                .foregroundColor(t.inkSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18)
            Button(action: { vm.startLiveMeeting(preferCompanionOverlay: true) }) {
                HStack(spacing: 6) {
                    Circle().fill(t.recordingColor).frame(width: 7, height: 7)
                    Text("Начать запись")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .foregroundColor(t.primaryButtonFG)
                .padding(.horizontal, 14)
                .frame(height: 30)
                .background(t.primaryButtonBG)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var companionFooterActions: some View {
        HStack(spacing: 8) {
            Button(action: { vm.expandCompanionToFullMeetingsWorkspace() }) {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("Развернуть")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundColor(t.inkSecondary)
                .padding(.horizontal, 10)
                .frame(height: 27)
                .background(t.fieldBG)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)

            if meeting.currentDocument != nil {
                Button(action: {
                    let txt = meeting.formattedPlainTranscriptForCopy()
                    guard !txt.isEmpty else { return }
                    vm.copyTextToClipboard(txt)
                }) {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11))
                        .foregroundColor(t.inkSecondary)
                        .frame(width: 27, height: 27)
                        .background(t.fieldBG)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("Копировать транскрипт")
            }

            Spacer(minLength: 4)

            if meeting.isRecording {
                Button(action: { vm.stopLiveMeeting() }) {
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.white)
                            .frame(width: 7.5, height: 7.5)
                        Text("Завершить")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 11)
                    .frame(height: 27)
                    .background(t.recordingColor)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
            } else {
                Button(action: { vm.startLiveMeeting(preferCompanionOverlay: true) }) {
                    HStack(spacing: 5) {
                        Circle().fill(t.recordingColor).frame(width: 6.5, height: 6.5)
                        Text("Начать")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundColor(t.primaryButtonFG)
                    .padding(.horizontal, 11)
                    .frame(height: 27)
                    .background(t.primaryButtonBG)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 42)
    }
}
