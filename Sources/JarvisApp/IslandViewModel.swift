import AppKit
@preconcurrency import AVFoundation
import Carbon
import Combine
import Foundation
import JarvisCore
import ServiceManagement
import SwiftUI

public enum IslandVisualState: Equatable {
    case idle
    case listening
    case thinking(String)
    case dropzone
    case actionPicker
    case screenshotReflex
    case agentNotify(AgentNotification)
    case success(String)
    case error(String)
}

public enum DropActionMode: String, CaseIterable, Identifiable, Sendable {
    case slots
    case pills

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .slots: return "Слоты"
        case .pills: return "Кнопки"
        }
    }
}

public enum DropActionOption: String, Identifiable, Sendable {
    case compressHEVC
    case compress720p
    case transcribeMedia
    case compressImageJPG
    case ocrOnly
    case bookEPUB
    case bookPDF
    case bookMOBI
    case bookFB2
    case bookAZW3
    case bookTXT
    case saveVault

    public var id: String { rawValue }

    public var bookTarget: BookTargetFormat? {
        switch self {
        case .bookEPUB: return .epub
        case .bookPDF: return .pdf
        case .bookMOBI: return .mobi
        case .bookFB2: return .fb2
        case .bookAZW3: return .azw3
        case .bookTXT: return .txt
        default: return nil
        }
    }

    public static func from(bookTarget: BookTargetFormat) -> DropActionOption {
        switch bookTarget {
        case .epub: return .bookEPUB
        case .pdf: return .bookPDF
        case .mobi: return .bookMOBI
        case .fb2: return .bookFB2
        case .azw3: return .bookAZW3
        case .txt: return .bookTXT
        }
    }

    public var title: String {
        switch self {
        case .compressHEVC: return "HEVC"
        case .compress720p: return "720p"
        case .transcribeMedia: return "В текст"
        case .compressImageJPG: return "Сжать JPG"
        case .ocrOnly: return "OCR в буфер"
        case .bookEPUB: return "EPUB"
        case .bookPDF: return "PDF"
        case .bookMOBI: return "MOBI"
        case .bookFB2: return "FB2"
        case .bookAZW3: return "AZW3"
        case .bookTXT: return "TXT"
        case .saveVault: return "В копилку"
        }
    }

    public var icon: String {
        switch self {
        case .compressHEVC: return "film"
        case .compress720p: return "arrow.down.right.and.arrow.up.left"
        case .transcribeMedia: return "waveform"
        case .compressImageJPG: return "photo"
        case .ocrOnly: return "doc.text.viewfinder"
        case .bookEPUB: return "book.closed"
        case .bookPDF: return "doc.richtext"
        case .bookMOBI: return "books.vertical"
        case .bookFB2: return "book"
        case .bookAZW3: return "text.book.closed"
        case .bookTXT: return "doc.plaintext"
        case .saveVault: return "tray.and.arrow.down"
        }
    }
}

public enum VoiceAnimationStyle: String, CaseIterable {
    case bars = "Бары"
    case dots = "Точки"
    case pulse = "Импульс"

    public func next() -> VoiceAnimationStyle {
        let all = Self.allCases
        let idx = all.firstIndex(of: self) ?? 0
        return all[(idx + 1) % all.count]
    }
}

public enum SurfaceTheme: String, CaseIterable, Identifiable {
    case auto
    case obsidian
    case paper

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .auto: return "Авто"
        case .obsidian: return "Темная"
        case .paper: return "Светлая"
        }
    }
}

public enum SidebarDestination: String, CaseIterable, Identifiable {
    case stream
    case meetings
    case day
    case photos
    case voice
    case notes
    case settings

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .stream: return "Поток"
        case .meetings: return "Встречи"
        case .day: return "День"
        case .photos: return "Фото"
        case .voice: return "Голос"
        case .notes: return "Текст"
        case .settings: return "Настройки"
        }
    }

    public var icon: String {
        switch self {
        case .stream: return "square.grid.2x2"
        case .meetings: return "person.2.wave.2"
        case .day: return "chart.bar.xaxis"
        case .photos: return "photo.on.rectangle"
        case .voice: return "waveform"
        case .notes: return "doc.text"
        case .settings: return "gearshape"
        }
    }

    public var filterKind: CaptureKind? {
        switch self {
        case .meetings: return .meeting
        case .photos: return .image
        case .voice: return .voice
        case .notes: return .note
        case .stream, .day, .settings: return nil
        }
    }
}

public enum SettingsSection: String, CaseIterable, Identifiable {
    case dictation
    case island
    case models
    case appearance

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .dictation: return "Диктовка"
        case .island: return "Островок"
        case .models: return "Модели"
        case .appearance: return "Оформление"
        }
    }
}

public enum ContentViewMode: String, CaseIterable, Identifiable {
    case mosaic
    case deck
    case list

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .mosaic: return "Мозаика"
        case .deck: return "Пластинки"
        case .list: return "Список"
        }
    }

    public var icon: String {
        switch self {
        case .mosaic: return "square.grid.2x2"
        case .deck: return "square.stack"
        case .list: return "list.bullet"
        }
    }
}

@MainActor
public final class IslandViewModel: ObservableObject {
    private enum PrefKey {
        static let isDetached = "jarvis.isDetached"
        static let voiceStyle = "jarvis.voiceStyle"
        static let designKit = "jarvis.designKit"
        static let surface = "jarvis.surface"
        static let isOnline = "jarvis.isOnline"
        static let soundEnabled = "jarvis.soundEnabled"
        static let copyClipboard = "jarvis.copyClipboard"
        static let autoPaste = "jarvis.autoPaste"
        static let saveVoiceVault = "jarvis.saveVoiceVault"
        static let showTranscriptPreview = "jarvis.showTranscriptPreview"
        static let alsoListenFnSpace = "jarvis.alsoListenFnSpace"
        static let voiceShortcut = "jarvis.voiceShortcut"
        static let parakeetIdleTTL = "jarvis.parakeetIdleTTL"
        static let commandModel = "jarvis.commandModel"
        static let dictationModel = "jarvis.dictationModel"
        static let contentViewMode = "jarvis.contentViewMode"
        static let dropActionMode = "jarvis.dropActionMode"
        static let voiceTapBehavior = "jarvis.voiceTapBehavior"
        static let useCommandSpaceForBar = "jarvis.useCommandSpaceForBar"
        static let notchHoverPeekEnabled = "jarvis.notchHoverPeekEnabled"
    }

    // Visual & overlay state
    @Published public var state: IslandVisualState = .idle
    @Published public var isDetached: Bool = true
    @Published public var isQuickCaptureOpen: Bool = false
    @Published public var isDropTargetHovered: Bool = false
    @Published public var activeDragMediaKind: DropMediaKind = .image
    @Published public var hoveredSlotIndex: Int? = nil
    @Published public var pendingDropPayload: DropPayload? = nil
    @Published public var pendingActionOptions: [DropActionOption] = []
    @Published public var pendingDropTitle: String = ""
    @Published public var pendingDropMediaKind: DropMediaKind = .other
    @Published public var activeDragPreview: DropFilePreview? = nil
    @Published public var processingProgress: Double? = nil
    private var activeBackgroundTask: Task<Void, Never>? = nil
    private var previewProbeTask: Task<Void, Never>? = nil
    @Published public var overlayVisible: Bool = false
    public private(set) var panelMounted: Bool = false
    @Published public var lastTranscriptPreview: String = ""
    @Published public var lastSavedItemID: String? = nil
    @Published public var lastExportedFileURL: URL? = nil
    @Published public var errorShakeOffset: CGFloat = 0

    // Persisted settings
    @Published public var voiceStyle: VoiceAnimationStyle = .dots
    @Published public var designKit: DesignKit = .nothing
    @Published public var surface: SurfaceTheme = .obsidian
    @Published public var dropActionMode: DropActionMode = .slots
    @Published public var voiceTapBehavior: VoiceTapBehavior = .commandThenDictation
    @Published public var useCommandSpaceForBar: Bool = false
    @Published public var activeVoiceIntent: ActiveVoiceIntent = .command
    @Published public var liveCommandTranscript: String = ""
    @Published public var liveCommandFeedback: String = ""
    @Published public var isContinuousHoldMode: Bool = false
    private var lastVoiceHotkeyAt: Date = .distantPast
    private var isStartingVoice: Bool = false
    private var streamingCommandActive: Bool = false
    private var commandStreamTask: Task<Void, Never>? = nil
    private var feedbackClearTask: Task<Void, Never>? = nil

    // Floating Block Command Bar (Spotlight / Raycast replacement + Rethink #1 2nd Layer & Tab Web Search Mode)
    @Published public var isCommandBarOpen: Bool = false
    @Published public var commandBarIsDark: Bool = true
    @Published public var commandQuery: String = ""
    @Published public var commandCalcResult: InstantCalcResult? = nil
    @Published public var commandItems: [CommandPaletteItem] = []
    @Published public var commandBarHeight: CGFloat = CommandBarView.inputHeight
    @Published public var commandSelectedIndex: Int = 0
    @Published public var commandBarMode: CommandBarMode = .launcher
    @Published public var commandBarCubeTurns: Double = 0
    @Published public var isCommandDeckExpanded: Bool = false
    @Published public var commandDeckTab: CommandDeckTab = .day
    @Published public var commandDeckSelectedIndex: Int = 0
    @Published public var webSearchSelectedIndex: Int = 0
    @Published public var notchHoverPeekEnabled: Bool = true
    @Published public var isOnline: Bool = false
    @Published public var soundEnabled: Bool = true
    @Published public var launchAtLogin: Bool = false
    @Published public var copyTranscriptToClipboard: Bool = true
    @Published public var autoPasteTranscript: Bool = true
    @Published public var saveVoiceToVault: Bool = true
    @Published public var showTranscriptPreview: Bool = true
    @Published public var voiceShortcut: VoiceShortcut = .optionSpace
    @Published public var alsoListenFnSpace: Bool = true
    @Published public var parakeetIdleTTL: Int = 600
    @Published public var commandModel: SpeechModelID = .gigaamV3
    @Published public var dictationModel: SpeechModelID = .gigaamV3
    @Published public var installedModels: Set<SpeechModelID> = []
    @Published public var modelDiskBytes: [SpeechModelID: Int64] = [:]
    @Published public var downloadingModel: SpeechModelID? = nil
    @Published public var modelDownloadProgress: Double = 0
    @Published public var modelDownloadStatus: String = ""
    @Published public var workerStatusTick: Int = 0
    @Published public var hoveredModelID: SpeechModelID? = nil
    @Published public var pendingDeleteModel: SpeechModelID? = nil

    // Main app window state
    @Published public var destination: SidebarDestination = .stream
    @Published public var settingsSection: SettingsSection = .appearance
    @Published public var viewMode: ContentViewMode = .mosaic
    @Published public var systemIsDark: Bool = true
    @Published public var notesSearchText: String = ""
    @Published public var hits: [SearchHit] = []
    @Published public var deckIndex: Int = 0
    @Published public var quickLookItem: VaultItem? = nil
    @Published public var selectedHitID: String? = nil
    @Published public var selectedItem: VaultItem? = nil
    @Published public var stats: VaultStats?
    @Published public var quickInputText: String = ""
    @Published public var composeText: String = ""
    @Published public var isInlineComposeOpen: Bool = false

    // Hardware & permission live diagnostics
    @Published public var accessibilityGranted: Bool = false
    @Published public var micPermissionDenied: Bool = false
    @Published public var micAuthorized: Bool = false
    @Published public var defaultMicName: String = "Системный микрофон"
    @Published public var nonAppleKeyboardName: String? = nil
    @Published public var hotkeyConflicts: [String] = []

    // Custom shortcut recorder state (no @State in SwiftUI views!)
    @Published public var isRecordingShortcut: Bool = false
    @Published public var shortcutRecorderMessage: String = ""

    // Settings feedback banner
    @Published public var settingsToast: String = ""
    @Published public var isMeetingCompanionVisible: Bool = false
    @Published public var mcpStatus: MCPIntegrationStatus? = nil

    // Live audio visualization
    @Published public var audioBands: [Float] = Array(repeating: 0, count: 12)
    @Published public var audioLoudness: Float = 0
    @Published public var stateStartedAt: Date = Date()

    public let engine: JarvisEngine
    public let agentBridge: AgentBridgeStore
    public private(set) var meetingSession: MeetingSessionController!
    public let sound = TactileSoundEngine()
    public let audio = AudioCaptureEngine()
    public var parakeet: ParakeetWorkerClient
    private var dictationWorker: ParakeetWorkerClient? = nil
    private var activeDownloadProcess: Process? = nil
    private var downloadCancelledByUser: Bool = false

    private var meetingCancellable: AnyCancellable?
    private var screenshotMonitor: ScreenshotReflexMonitor?
    private var pendingScreenshotSource: CapturedScreenshotSource?
    private var transientCapsuleHovered: Bool = false
    private var transientBannerHovered: Bool = false
    private var isTransientOverlayHovered: Bool { transientCapsuleHovered || transientBannerHovered }
    private var cursorTargetAtVoiceStart: TargetWindowSnapshot?
    private var preCapturedBugImageTask: Task<CGImage?, Never>?
    private var preCommandBarFrontApp: NSRunningApplication?
    nonisolated(unsafe) private var distributedNotifyObserver: NSObjectProtocol?
    private var bridgeDirSource: DispatchSourceFileSystemObject?
    private var seenAgentNotificationIDs = Set<String>()

    // Callbacks wired by AppDelegate / Controllers
    public var onOverlayStateChanged: ((Bool) -> Void)? // bool = shouldActivateApp
    public var onDockModeChanged: (() -> Void)?
    public var onVoiceShortcutChanged: ((VoiceShortcut, Bool) -> Void)?
    public var onRequestAccessibility: (() -> Void)?
    public var onRecordingShortcutChanged: ((Bool) -> Void)?
    public var onResetFloatingPosition: (() -> Void)?
    public var onOpenMainWindow: ((SidebarDestination?) -> Void)?
    public var onAppearanceChanged: ((SurfaceTheme) -> Void)?
    public var onToolbarSyncNeeded: (() -> Void)?
    public var onCommandBarChanged: ((Bool) -> Void)?
    public var onCommandBarContentResized: (() -> Void)?
    public var onCommandBarShortcutChanged: ((Bool) -> Void)?
    public var onContinuousVoiceChanged: ((Bool) -> Void)?
    public var onMeetingCompanionChanged: ((Bool) -> Void)?
    public var onFocusMeetingCompanionRename: (() -> Void)?

    private var memoryPressureSource: DispatchSourceMemoryPressure?
    private var settleTask: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var activeOperationID = UUID()

    /// Core visibility invariant:
    /// - Docked in notch: always visible quietly at top edge
    /// - Detached: COMPLETELY HIDDEN while idle; shown smoothly via `overlayVisible` only while active.
    public var shouldShowOverlayPanel: Bool {
        if !isDetached { return true }
        return panelMounted
    }

    public init() {
        do {
            self.engine = try JarvisEngine()
        } catch {
            fatalError("Failed to initialize JarvisEngine: \(error)")
        }
        self.agentBridge = AgentBridgeStore(paths: self.engine.paths)

        let ud = UserDefaults.standard
        let ttl = ud.object(forKey: PrefKey.parakeetIdleTTL) as? Int ?? 600
        self.parakeetIdleTTL = ttl

        var initialInstalled = Set<SpeechModelID>()
        var initialBytes: [SpeechModelID: Int64] = [:]
        for m in SpeechModelID.allCases {
            if SpeechModelManager.isInstalled(m) {
                initialInstalled.insert(m)
                initialBytes[m] = SpeechModelManager.installedBytes(m)
            }
        }
        self.installedModels = initialInstalled
        self.modelDiskBytes = initialBytes

        var resolvedCommandModel: SpeechModelID = .gigaamV3
        if let rawCmd = ud.string(forKey: PrefKey.commandModel), let parsed = SpeechModelID(rawValue: rawCmd) {
            resolvedCommandModel = parsed
        }
        if !initialInstalled.isEmpty && !initialInstalled.contains(resolvedCommandModel) {
            resolvedCommandModel = SpeechModelID.allCases.first { initialInstalled.contains($0) } ?? .gigaamV3
        }
        self.commandModel = resolvedCommandModel

        var resolvedDictationModel: SpeechModelID = .gigaamV3
        if let rawDict = ud.string(forKey: PrefKey.dictationModel), let parsed = SpeechModelID(rawValue: rawDict) {
            resolvedDictationModel = parsed
        }
        if !initialInstalled.isEmpty && !initialInstalled.contains(resolvedDictationModel) {
            resolvedDictationModel = resolvedCommandModel
        }
        self.dictationModel = resolvedDictationModel

        self.parakeet = ParakeetWorkerClient(backend: resolvedCommandModel, idleTTLSeconds: max(30, ttl))
        self.parakeet.onStatusChanged = { [weak self] in
            Task { @MainActor [weak self] in
                self?.workerStatusTick &+= 1
            }
        }

        // Default to detached/auto-hide when no physical notch screen is present
        let hasNotchScreen = NSScreen.screens.contains { $0.safeAreaInsets.top > 0 }
        if ud.object(forKey: PrefKey.isDetached) != nil {
            self.isDetached = ud.bool(forKey: PrefKey.isDetached)
        } else {
            self.isDetached = !hasNotchScreen
        }
        self.panelMounted = !self.isDetached
        self.overlayVisible = !self.isDetached

        if let rawStyle = ud.string(forKey: PrefKey.voiceStyle), let st = VoiceAnimationStyle(rawValue: rawStyle) {
            self.voiceStyle = st
        }
        if let rawKit = ud.string(forKey: PrefKey.designKit), let kit = DesignKit(rawValue: rawKit) {
            self.designKit = kit
        }
        if let rawSurf = ud.string(forKey: PrefKey.surface), let sf = SurfaceTheme(rawValue: rawSurf) {
            self.surface = sf
        }
        if let rawMode = ud.string(forKey: PrefKey.contentViewMode), let vmMode = ContentViewMode(rawValue: rawMode) {
            self.viewMode = vmMode
        }
        if let rawDrop = ud.string(forKey: PrefKey.dropActionMode), let dm = DropActionMode(rawValue: rawDrop) {
            self.dropActionMode = dm
        }
        if let rawTap = ud.string(forKey: PrefKey.voiceTapBehavior), let tb = VoiceTapBehavior(rawValue: rawTap) {
            self.voiceTapBehavior = tb
        }
        self.useCommandSpaceForBar = ud.bool(forKey: PrefKey.useCommandSpaceForBar)
        self.notchHoverPeekEnabled = ud.object(forKey: PrefKey.notchHoverPeekEnabled) as? Bool ?? true
        self.systemIsDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        self.isOnline = ud.bool(forKey: PrefKey.isOnline)
        self.soundEnabled = ud.object(forKey: PrefKey.soundEnabled) as? Bool ?? true
        self.sound.enabled = self.soundEnabled
        self.copyTranscriptToClipboard = ud.object(forKey: PrefKey.copyClipboard) as? Bool ?? true
        self.autoPasteTranscript = ud.object(forKey: PrefKey.autoPaste) as? Bool ?? true
        self.saveVoiceToVault = ud.object(forKey: PrefKey.saveVoiceVault) as? Bool ?? true
        self.showTranscriptPreview = ud.object(forKey: PrefKey.showTranscriptPreview) as? Bool ?? true
        self.alsoListenFnSpace = ud.object(forKey: PrefKey.alsoListenFnSpace) as? Bool ?? true

        if let data = ud.data(forKey: PrefKey.voiceShortcut),
           let decoded = try? JSONDecoder().decode(VoiceShortcut.self, from: data) {
            self.voiceShortcut = decoded
        } else {
            self.voiceShortcut = .optionSpace
        }

        audio.onLevels = { [weak self] bands, loud in
            Task { @MainActor [weak self] in
                guard let self, self.state == .listening else { return }
                self.audioBands = bands
                self.audioLoudness = loud
            }
        }

        audio.onInterrupted = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.state == .listening else { return }
                _ = try? self.audio.stopRecording()
                self.transition(to: .error("Аудиоустройство сменилось"))
            }
        }

        setupMemoryPressureObserver()
        setupMeetingAndBridgeControllers()
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
        refreshHardwareStatus()
        refreshResults()
        refreshMCPStatusAsync(runHandshake: false)
    }

    private func setupMeetingAndBridgeControllers() {
        let bridgeRef = self.agentBridge
        self.meetingSession = MeetingSessionController(
            engine: self.engine,
            bridge: bridgeRef,
            workerProvider: { [weak self] in
                guard let self else { return ParakeetWorkerClient(backend: .gigaamV3) }
                return self.workerForDictation()
            },
            onVaultUpdated: { [weak self] savedID in
                guard let self else { return }
                if let savedID { self.selectedHitID = savedID }
                self.refreshResults()
            }
        )
        self.meetingCancellable = self.meetingSession.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }

        // Seed existing agent notification IDs so startup doesn't replay old notifications
        for existing in bridgeRef.listNotifications(limit: 50) {
            seenAgentNotificationIDs.insert(existing.id)
        }

        distributedNotifyObserver = DistributedNotificationCenter.default().addObserver(
            forName: AgentBridgeStore.distributedNotifyName,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let id = note.userInfo?["id"] as? String
            Task { @MainActor [weak self] in
                self?.checkIncomingAgentNotifications(hintID: id)
            }
        }

        let dirFD = Darwin.open(bridgeRef.notificationsDir.path, O_EVTONLY)
        if dirFD >= 0 {
            let src = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: dirFD,
                eventMask: [.write, .rename],
                queue: .main
            )
            src.setEventHandler { [weak self] in
                self?.checkIncomingAgentNotifications(hintID: nil)
            }
            src.setCancelHandler { Darwin.close(dirFD) }
            src.resume()
            self.bridgeDirSource = src
        }

        self.screenshotMonitor = ScreenshotReflexMonitor { [weak self] source in
            self?.presentScreenshotReflex(source: source)
        }
    }

    private func setupMemoryPressureObserver() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.evictWorkersForMemoryPressure()
            }
        }
        source.resume()
        self.memoryPressureSource = source
    }

    public func evictWorkersForMemoryPressure() {
        parakeet.terminateNow()
        dictationWorker?.terminateNow()
        dictationWorker = nil
        workerStatusTick &+= 1
    }

    public func workerForDictation() -> ParakeetWorkerClient {
        if dictationModel == commandModel {
            return parakeet
        }
        if let existing = dictationWorker, existing.backend == dictationModel {
            return existing
        }
        dictationWorker?.terminateNow()
        let fresh = ParakeetWorkerClient(backend: dictationModel, idleTTLSeconds: max(30, parakeetIdleTTL))
        fresh.onStatusChanged = { [weak self] in
            Task { @MainActor [weak self] in
                self?.workerStatusTick &+= 1
            }
        }
        dictationWorker = fresh
        return fresh
    }

    public func worker(for intent: ActiveVoiceIntent) -> ParakeetWorkerClient {
        switch intent {
        case .dictation, .bugReport: return workerForDictation()
        case .command, .auto: return parakeet
        }
    }

    public var hasAnyRunningWorker: Bool {
        _ = workerStatusTick
        return parakeet.isRunning || (dictationWorker?.isRunning == true)
    }

    public var activeWorkersTitle: String {
        _ = workerStatusTick
        let cmdUp = parakeet.isRunning
        let dictUp = (dictationWorker?.isRunning == true) && (dictationWorker?.backend != parakeet.backend)
        if cmdUp && dictUp, let dw = dictationWorker {
            return "\(parakeet.backend.title) + \(dw.backend.title)"
        }
        if cmdUp { return parakeet.backend.title }
        if dictUp, let dw = dictationWorker { return dw.backend.title }
        return ""
    }

    public var activeWorkersMemoryBytes: UInt64 {
        _ = workerStatusTick
        var total = parakeet.residentMemoryBytes
        if let dw = dictationWorker, dw.backend != parakeet.backend {
            total &+= dw.residentMemoryBytes
        }
        return total
    }

    public var systemTotalMemoryBytes: UInt64 {
        ProcessInfo.processInfo.physicalMemory
    }

    public func isModelAssigned(_ model: SpeechModelID) -> Bool {
        commandModel == model || dictationModel == model
    }

    public func roleLabel(for model: SpeechModelID) -> String? {
        let isCmd = commandModel == model
        let isDict = dictationModel == model
        if isCmd && isDict { return "Команды и заметки" }
        if isCmd { return "Команды" }
        if isDict { return "Заметки" }
        return nil
    }

    public func deleteDisabledReason(for model: SpeechModelID) -> String? {
        if commandModel == model && dictationModel == model {
            return "Используется для команд и заметок"
        }
        if commandModel == model {
            return "Используется для команд"
        }
        if dictationModel == model {
            return "Используется для заметок"
        }
        if installedModels.count <= 1 {
            return "Последняя модель"
        }
        return nil
    }

    public var totalModelsDiskBytes: Int64 {
        modelDiskBytes.values.reduce(0, +)
    }

    public func refreshModelCatalog() {
        Task.detached(priority: .utility) { [weak self] in
            var installed = Set<SpeechModelID>()
            var sizes: [SpeechModelID: Int64] = [:]
            for m in SpeechModelID.allCases {
                if SpeechModelManager.isInstalled(m) {
                    installed.insert(m)
                    sizes[m] = SpeechModelManager.installedBytes(m)
                }
            }
            let finalInstalled = installed
            let finalSizes = sizes
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.installedModels = finalInstalled
                self.modelDiskBytes = finalSizes
                self.workerStatusTick &+= 1
            }
        }
    }

    public func setCommandModel(_ model: SpeechModelID) {
        guard installedModels.contains(model) else {
            showSettingsToast("Сначала скачай \(model.title)")
            return
        }
        guard commandModel != model else { return }
        commandModel = model
        UserDefaults.standard.set(model.rawValue, forKey: PrefKey.commandModel)

        parakeet.terminateNow()
        parakeet = ParakeetWorkerClient(backend: model, idleTTLSeconds: max(30, parakeetIdleTTL))
        parakeet.onStatusChanged = { [weak self] in
            Task { @MainActor [weak self] in
                self?.workerStatusTick &+= 1
            }
        }
        if dictationModel == model {
            dictationWorker?.terminateNow()
            dictationWorker = nil
        }
        if parakeetIdleTTL > 0 {
            parakeet.prewarmAsync()
        }
        workerStatusTick &+= 1
        sound.play(.capture)
        showSettingsToast("Команды · \(model.title)")
    }

    public func setDictationModel(_ model: SpeechModelID) {
        guard installedModels.contains(model) else {
            showSettingsToast("Сначала скачай \(model.title)")
            return
        }
        guard dictationModel != model else { return }
        dictationModel = model
        UserDefaults.standard.set(model.rawValue, forKey: PrefKey.dictationModel)

        dictationWorker?.terminateNow()
        dictationWorker = nil
        workerStatusTick &+= 1
        sound.play(.capture)
        showSettingsToast("Заметки · \(model.title)")
    }

    public func downloadSpeechModel(_ model: SpeechModelID) {
        guard downloadingModel == nil else {
            showSettingsToast("Дождись текущей загрузки")
            return
        }
        downloadingModel = model
        modelDownloadProgress = 0.01
        modelDownloadStatus = "Подключаюсь…"
        downloadCancelledByUser = false
        sound.play(.capture)

        let proc = SpeechModelManager.startDownload(
            model,
            pythonPath: parakeet.pythonPath,
            workerScriptPath: parakeet.workerScriptPath,
            onProgress: { [weak self] pct, status in
                Task { @MainActor [weak self] in
                    guard let self, self.downloadingModel == model else { return }
                    self.modelDownloadProgress = pct
                    if !status.isEmpty {
                        self.modelDownloadStatus = status
                    }
                }
            },
            onFinish: { [weak self] result in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let wasCancelled = self.downloadCancelledByUser
                    self.activeDownloadProcess = nil
                    self.downloadingModel = nil
                    self.modelDownloadProgress = 0
                    self.modelDownloadStatus = ""
                    self.downloadCancelledByUser = false

                    let hadNone = self.installedModels.isEmpty
                    var installed = Set<SpeechModelID>()
                    var sizes: [SpeechModelID: Int64] = [:]
                    for m in SpeechModelID.allCases where SpeechModelManager.isInstalled(m) {
                        installed.insert(m)
                        sizes[m] = SpeechModelManager.installedBytes(m)
                    }
                    self.installedModels = installed
                    self.modelDiskBytes = sizes

                    switch result {
                    case .success:
                        if hadNone && installed.contains(model) {
                            self.setCommandModel(model)
                            self.setDictationModel(model)
                        }
                        self.sound.play(.save)
                        let sz = SpeechModelManager.formatBytes(sizes[model] ?? 0)
                        self.showSettingsToast("Скачано · \(model.title) (\(sz))")
                    case .failure(let err):
                        if wasCancelled || (err is CancellationError) {
                            self.sound.play(.stop)
                            self.showSettingsToast("Загрузка отменена")
                        } else {
                            self.sound.play(.error)
                            self.showSettingsToast("Ошибка загрузки · \(model.title)")
                        }
                    }
                }
            }
        )
        activeDownloadProcess = proc
    }

    public func cancelSpeechModelDownload() {
        guard let proc = activeDownloadProcess else { return }
        downloadCancelledByUser = true
        if proc.isRunning {
            proc.terminate()
        }
        activeDownloadProcess = nil
        downloadingModel = nil
        modelDownloadProgress = 0
        modelDownloadStatus = ""
    }

    public func deleteSpeechModel(_ model: SpeechModelID) {
        guard downloadingModel != model else { return }
        guard installedModels.contains(model) else { return }
        guard installedModels.count > 1 else {
            sound.play(.error)
            showSettingsToast("Должна остаться хотя бы одна модель")
            return
        }

        if parakeet.backend == model {
            parakeet.terminateNow()
        }
        if dictationWorker?.backend == model {
            dictationWorker?.terminateNow()
            dictationWorker = nil
        }

        Task.detached(priority: .userInitiated) { [weak self] in
            let freedResult: Result<Int64, Error> = Result {
                try SpeechModelManager.deleteModel(model)
            }
            var installed = Set<SpeechModelID>()
            var sizes: [SpeechModelID: Int64] = [:]
            for m in SpeechModelID.allCases where SpeechModelManager.isInstalled(m) {
                installed.insert(m)
                sizes[m] = SpeechModelManager.installedBytes(m)
            }
            let finalInstalled = installed
            let finalSizes = sizes
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.installedModels = finalInstalled
                self.modelDiskBytes = finalSizes

                let fallback = finalInstalled.contains(.gigaamV3)
                    ? .gigaamV3
                    : (SpeechModelID.allCases.first { finalInstalled.contains($0) } ?? .gigaamV3)

                if self.commandModel == model {
                    self.commandModel = fallback
                    UserDefaults.standard.set(fallback.rawValue, forKey: PrefKey.commandModel)
                    self.parakeet = ParakeetWorkerClient(backend: fallback, idleTTLSeconds: max(30, self.parakeetIdleTTL))
                    self.parakeet.onStatusChanged = { [weak self] in
                        Task { @MainActor [weak self] in
                            self?.workerStatusTick &+= 1
                        }
                    }
                    if self.parakeetIdleTTL > 0 { self.parakeet.prewarmAsync() }
                }
                if self.dictationModel == model {
                    self.dictationModel = fallback
                    UserDefaults.standard.set(fallback.rawValue, forKey: PrefKey.dictationModel)
                    self.dictationWorker?.terminateNow()
                    self.dictationWorker = nil
                }

                self.workerStatusTick &+= 1
                switch freedResult {
                case .success(let freed):
                    self.sound.play(.stop)
                    self.showSettingsToast("Удалено · \(model.title) (\(SpeechModelManager.formatBytes(freed)))")
                case .failure:
                    self.sound.play(.error)
                    self.showSettingsToast("Не удалось удалить \(model.title)")
                }
            }
        }
    }

    public func refreshHardwareStatus() {
        accessibilityGranted = AXIsProcessTrusted()
        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        micAuthorized = (micStatus == .authorized)
        micPermissionDenied = (micStatus == .denied || micStatus == .restricted)
        defaultMicName = HardwareDiagnostics.defaultInputDeviceName()
        nonAppleKeyboardName = HardwareDiagnostics.nonAppleExternalKeyboardName()
    }

    // MARK: - Settings Persistence

    public func setDetached(_ detached: Bool, silent: Bool = false) {
        hideTask?.cancel()
        if isDetached != detached {
            isDetached = detached
            UserDefaults.standard.set(detached, forKey: PrefKey.isDetached)
            if !silent { sound.play(detached ? .detach : .dock) }
        }
        if detached {
            isQuickCaptureOpen = false
            panelMounted = (state != .idle)
            overlayVisible = (state != .idle)
        } else {
            panelMounted = true
            overlayVisible = true
        }
        onDockModeChanged?()
    }

    public func openQuickCapture() {
        hideTask?.cancel()
        settleTask?.cancel()
        if state != .listening && state != .thinking("") {
            state = .idle
            lastTranscriptPreview = ""
        }
        isQuickCaptureOpen = true
        sound.play(.capture)
        presentOverlayCleanly(activate: true)
    }

    public func closeQuickCapture() {
        guard isQuickCaptureOpen else { return }
        if isDetached && state == .idle {
            dismissDetachedOverlayCleanly()
        } else {
            isQuickCaptureOpen = false
            quickInputText = ""
            onOverlayStateChanged?(false)
        }
    }

    public func toggleQuickCapture() {
        toggleCommandBar()
    }

    public func setVoiceTapBehavior(_ behavior: VoiceTapBehavior) {
        voiceTapBehavior = behavior
        UserDefaults.standard.set(behavior.rawValue, forKey: PrefKey.voiceTapBehavior)
        sound.play(.capture)
    }

    public func setUseCommandSpaceForBar(_ enabled: Bool) {
        useCommandSpaceForBar = enabled
        UserDefaults.standard.set(enabled, forKey: PrefKey.useCommandSpaceForBar)
        onCommandBarShortcutChanged?(enabled)
    }

    public func setNotchHoverPeekEnabled(_ enabled: Bool) {
        notchHoverPeekEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: PrefKey.notchHoverPeekEnabled)
        sound.play(.capture)
    }

    // MARK: - Block Command Bar 2.0 (Omnibox + ↓/↑ Day % & Radar Deck + Tab 3D Web Search Mode)

    public struct WebSearchProviderOption: Identifiable, Equatable, Sendable {
        public let id: String
        public let title: String
        public let subtitle: String
        public let badge: String
        public let domain: String
        public let url: URL
    }

    public var webSearchOptions: [WebSearchProviderOption] {
        let q = commandQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let shortQ = String(q.prefix(44))
        let encoded = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        var list: [WebSearchProviderOption] = []

        if let direct = Self.directSiteURL(for: q) {
            let host = RadarFaviconCache.cleanDomain(from: direct.absoluteString, fallback: "google.com")
            list.append(WebSearchProviderOption(
                id: "direct",
                title: "Открыть сайт: \(host)",
                subtitle: direct.absoluteString,
                badge: "Сайт ↗",
                domain: host,
                url: direct
            ))
        }

        let googleURL = q.isEmpty
            ? URL(string: "https://www.google.com")!
            : (URL(string: "https://www.google.com/search?q=\(encoded)") ?? URL(string: "https://www.google.com")!)
        list.append(WebSearchProviderOption(
            id: "google",
            title: q.isEmpty ? "Поиск в Google" : "Google: «\(shortQ)»",
            subtitle: q.isEmpty ? "Введите запрос и нажмите ↩" : "Открыть результаты в браузере · google.com",
            badge: "Google ↗",
            domain: "google.com",
            url: googleURL
        ))

        let yandexURL = q.isEmpty
            ? URL(string: "https://ya.ru")!
            : (URL(string: "https://yandex.ru/search/?text=\(encoded)") ?? URL(string: "https://ya.ru")!)
        list.append(WebSearchProviderOption(
            id: "yandex",
            title: q.isEmpty ? "Поиск в Яндексе" : "Яндекс: «\(shortQ)»",
            subtitle: "Русскоязычный поиск · ya.ru",
            badge: "Яндекс ↗",
            domain: "ya.ru",
            url: yandexURL
        ))

        let ytURL = q.isEmpty
            ? URL(string: "https://www.youtube.com")!
            : (URL(string: "https://www.youtube.com/results?search_query=\(encoded)") ?? URL(string: "https://www.youtube.com")!)
        list.append(WebSearchProviderOption(
            id: "youtube",
            title: q.isEmpty ? "Поиск на YouTube" : "YouTube: «\(shortQ)»",
            subtitle: "Видео, разборы и каналы · youtube.com",
            badge: "YouTube ↗",
            domain: "youtube.com",
            url: ytURL
        ))

        let ghURL = q.isEmpty
            ? URL(string: "https://github.com")!
            : (URL(string: "https://github.com/search?q=\(encoded)") ?? URL(string: "https://github.com")!)
        list.append(WebSearchProviderOption(
            id: "github",
            title: q.isEmpty ? "Поиск на GitHub" : "GitHub: «\(shortQ)»",
            subtitle: "Репозитории, релизы и код · github.com",
            badge: "GitHub ↗",
            domain: "github.com",
            url: ghURL
        ))

        return list
    }

    private static func directSiteURL(for raw: String) -> URL? {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !q.contains(where: { $0.isWhitespace }) else { return nil }
        if q.lowercased().hasPrefix("http://") || q.lowercased().hasPrefix("https://") {
            if let u = URL(string: q), u.host != nil { return u }
            return nil
        }
        // Domain-like pattern (e.g. github.com, news.ycombinator.com, localhost:3000)
        if q.lowercased().hasPrefix("localhost:") {
            return URL(string: "http://\(q)")
        }
        if q.range(of: #"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+(/[A-Za-z0-9._~:/?#\[\]@!$&'()*+,;=%-]*)?$"#, options: .regularExpression) != nil {
            let parts = q.split(separator: "/")[0].split(separator: ".")
            if let tld = parts.last, tld.count >= 2 && tld.allSatisfy({ $0.isLetter }) {
                return URL(string: "https://\(q)")
            }
        }
        return nil
    }

    public func openCommandBar(prefill: String = "", startInWebMode: Bool = false) {
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() {
            preCommandBarFrontApp = front
        }
        AmbientPulseEngine.shared.syncClipboardNow()
        FXRatesStore.shared.refreshIfStale { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isCommandBarOpen else { return }
                self.refreshCommandBarResults()
            }
        }
        webSearchSelectedIndex = 0
        commandBarMode = startInWebMode ? .webSearch : .launcher
        let oddTurn = abs(Int(round(commandBarCubeTurns))) % 2 == 1
        if startInWebMode && !oddTurn {
            commandBarCubeTurns += 1
        } else if !startInWebMode && oddTurn {
            commandBarCubeTurns -= 1
        }
        isCommandDeckExpanded = false
        commandDeckSelectedIndex = 0
        commandQuery = prefill
        commandSelectedIndex = 0
        refreshCommandBarResults()
        isCommandBarOpen = true
        sound.play(.capture)
        onCommandBarChanged?(true)
    }

    public func closeCommandBar() {
        guard isCommandBarOpen else { return }
        isCommandBarOpen = false
        onCommandBarChanged?(false)
    }

    public func toggleCommandBar() {
        if isCommandBarOpen {
            closeCommandBar()
        } else {
            openCommandBar()
        }
    }

    /// `Tab` switches smoothly between local Launcher and 3D Web Search mode.
    public func toggleCommandBarTabMode() {
        webSearchSelectedIndex = 0
        if commandBarMode == .launcher {
            withAnimation(.spring(response: 0.44, dampingFraction: 0.82)) {
                commandBarCubeTurns += 1
                commandBarMode = .webSearch
            }
        } else {
            withAnimation(.spring(response: 0.44, dampingFraction: 0.82)) {
                commandBarCubeTurns -= 1
                commandBarMode = .launcher
            }
        }
        sound.play(.capture)
        refreshCommandBarResults()
    }

    public func handleCommandBarEscape() {
        if commandBarMode == .webSearch {
            withAnimation(.spring(response: 0.40, dampingFraction: 0.84)) {
                commandBarCubeTurns -= 1
                commandBarMode = .launcher
            }
            refreshCommandBarResults()
            return
        }
        if commandQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && isCommandDeckExpanded {
            withAnimation(.easeOut(duration: 0.16)) {
                isCommandDeckExpanded = false
                commandDeckSelectedIndex = 0
            }
            refreshCommandBarResults()
            return
        }
        closeCommandBar()
    }

    public func handleCommandBarHorizontalArrow(delta: Int) -> Bool {
        guard commandBarMode == .launcher,
              commandQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              isCommandDeckExpanded else {
            return false
        }
        let all = CommandDeckTab.allCases
        let curIdx = all.firstIndex(of: commandDeckTab) ?? 0
        let nextIdx = (curIdx + delta + all.count) % all.count
        commandDeckTab = all[nextIdx]
        commandDeckSelectedIndex = 0
        sound.play(.capture)
        refreshCommandBarResults()
        return true
    }

    public func setCommandDeckTab(_ tab: CommandDeckTab) {
        commandDeckTab = tab
        commandDeckSelectedIndex = 0
        isCommandDeckExpanded = true
        sound.play(.capture)
        refreshCommandBarResults()
    }

    public func setRadarFilter(_ filter: RadarFilterTab) {
        AmbientPulseEngine.shared.radarFilter = filter
        commandDeckSelectedIndex = 0
        sound.play(.capture)
        refreshCommandBarResults()
    }

    public var currentDeckSelectableCount: Int {
        let pulse = AmbientPulseEngine.shared
        let insightRow = (pulse.currentClipboardInsight != nil) ? 1 : 0
        switch commandDeckTab {
        case .day:
            let appRows = min(4, pulse.todayLedger.sortedApps.count)
            return insightRow + appRows + 1 // +1 for "Открыть полный разбор дня"
        case .activity:
            let rows = min(5, pulse.todayLedger.meaningfulContexts.count)
            return insightRow + max(1, rows)
        case .radar:
            let rows = min(5, pulse.filteredRadarSignals.count)
            return insightRow + max(1, rows)
        }
    }

    public func moveCommandSelection(delta: Int) {
        if commandBarMode == .webSearch {
            let count = webSearchOptions.count
            guard count > 0 else { return }
            webSearchSelectedIndex = (webSearchSelectedIndex + delta + count) % count
            return
        }

        let q = commandQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty {
            if !isCommandDeckExpanded {
                if delta > 0 {
                    // Down Arrow on calm 54px bar smoothly pulls down the 2nd-layer Day % & Radar Deck!
                    isCommandDeckExpanded = true
                    commandDeckSelectedIndex = 0
                    sound.play(.capture)
                    refreshCommandBarResults()
                }
                return
            } else {
                let count = currentDeckSelectableCount
                if delta < 0 && commandDeckSelectedIndex <= 0 {
                    // Up Arrow from row 0 folds the Deck right back up into the silent 54px bar!
                    isCommandDeckExpanded = false
                    commandDeckSelectedIndex = 0
                    sound.play(.capture)
                    refreshCommandBarResults()
                    return
                }
                guard count > 0 else { return }
                commandDeckSelectedIndex = max(0, min(count - 1, commandDeckSelectedIndex + delta))
                return
            }
        }

        let total = totalCommandSelectableCount
        guard total > 0 else { return }
        commandSelectedIndex = (commandSelectedIndex + delta + total) % total
    }

    public func refreshCommandBarResults() {
        let q = commandQuery.trimmingCharacters(in: .whitespacesAndNewlines)

        if commandBarMode == .webSearch {
            commandCalcResult = nil
            commandItems = []
            let optsCount = webSearchOptions.count
            if webSearchSelectedIndex >= optsCount {
                webSearchSelectedIndex = 0
            }
            commandBarHeight = CommandBarView.exactWebSearchHeight(optionCount: optsCount)
            onCommandBarContentResized?()
            return
        }

        // In Launcher mode, typing collapses the zero-query deck cleanly
        if !q.isEmpty && isCommandDeckExpanded {
            isCommandDeckExpanded = false
        }

        commandCalcResult = InstantCalculator.evaluate(q)

        if q.isEmpty {
            commandItems = []
            commandSelectedIndex = 0
            if isCommandDeckExpanded {
                let maxSel = max(0, currentDeckSelectableCount - 1)
                if commandDeckSelectedIndex > maxSel { commandDeckSelectedIndex = 0 }
                commandBarHeight = CommandBarView.exactDeckHeight(
                    tab: commandDeckTab,
                    pulse: AmbientPulseEngine.shared
                )
            } else {
                commandBarHeight = CommandBarView.inputHeight
            }
            onCommandBarContentResized?()
            return
        }

        var items: [CommandPaletteItem] = []

        if commandCalcResult == nil {
            let maxLocalSlots = CommandBarView.maxVisibleRows - 1

            // 1) Smart clipboard instant match if user typed "буфер" / "jwt" / "utm"
            if let insight = AmbientPulseEngine.shared.currentClipboardInsight,
               ["буфер", "ссылк", "jwt", "unix", "base64", "utm"].contains(where: { q.lowercased().contains($0) }) {
                items.append(CommandPaletteItem(
                    id: "clip.insight",
                    title: insight.title,
                    subtitle: insight.subtitle,
                    badge: insight.badge,
                    appPathForIcon: nil,
                    sfSymbol: "doc.on.clipboard",
                    vaultThumbnailPath: nil,
                    action: .copyText(insight.outputValue, feedback: "\(insight.badge) · скопировано")
                ))
            }

            // 2) Direct URL / domain hit if query looks like a domain
            if let direct = Self.directSiteURL(for: q) {
                let host = RadarFaviconCache.cleanDomain(from: direct.absoluteString, fallback: "google.com")
                items.append(CommandPaletteItem(
                    id: "web.direct",
                    title: "Открыть сайт: \(host)",
                    subtitle: direct.absoluteString,
                    badge: "Сайт ↗",
                    appPathForIcon: nil,
                    sfSymbol: "safari",
                    vaultThumbnailPath: nil,
                    faviconDomain: host,
                    action: .openURL(direct)
                ))
            }

            // 3) Apps & macOS System Settings (includes Cryptex Safari.app & natural verbs)
            let appMatches = AppLauncherIndex.shared.search(query: q, limit: 4)
            for app in appMatches where items.count < maxLocalSlots {
                items.append(app)
            }

            // 3b) Saved Window Scenes ("сцена", "режим", or scene name match)
            let lowerQ = q.lowercased()
            for scene in WindowSceneManager.shared.scenes where items.count < maxLocalSlots {
                let sLower = scene.name.lowercased()
                if lowerQ.contains("сцен") || lowerQ.contains("режим") || sLower.contains(lowerQ) || WindowSceneManager.matchesSceneName(query: q, sceneName: scene.name) {
                    items.append(CommandPaletteItem(
                        id: "scene.run.\(scene.id)",
                        title: "Сцена: \(scene.name)",
                        subtitle: "\(scene.windows.count) ок. · \(scene.appNamesSummary)",
                        badge: "Сцена",
                        appPathForIcon: nil,
                        sfSymbol: "macwindow.on.rectangle",
                        vaultThumbnailPath: nil,
                        action: .activateWindowScene(scene.name)
                    ))
                }
            }

            // 4) Visited Day Contexts ("вчера", "сегодня", domains, read articles)
            let ctxMatches = AmbientPulseEngine.shared.searchVisitedContexts(q, limit: 2)
            for ctx in ctxMatches where items.count < maxLocalSlots {
                let whereLabel = ctx.domain.isEmpty ? ctx.appName : "\(ctx.domain) · \(ctx.appName)"
                items.append(CommandPaletteItem(
                    id: "ctx.\(ctx.id)",
                    title: ctx.title,
                    subtitle: "\(whereLabel) · \(DayDurationFormatter.compact(ctx.seconds))",
                    badge: ctx.category.shortTitle,
                    appPathForIcon: ctx.domain.isEmpty ? ctx.appPath : nil,
                    sfSymbol: ctx.category.icon,
                    vaultThumbnailPath: nil,
                    faviconDomain: ctx.domain.isEmpty ? nil : ctx.domain,
                    action: .activateVisitedContext(ctx)
                ))
            }

            // 5) Hybrid FTS5 + gated Vector search over ~/Block
            let remaining = max(0, maxLocalSlots - items.count)
            if remaining > 0 {
                let vaultHits = (try? engine.search(q, limit: remaining, kind: nil)) ?? []
                for hit in vaultHits {
                    items.append(makeVaultCommandItem(hit))
                }
            }

            // 6) Explicit, unmistakable Web Search row(s) with real Google / Yandex favicons
            let noLocalMatches = items.isEmpty
            if let gURL = Self.webSearchURL(for: q) {
                let lower = q.lowercased()
                let isYT = lower.hasPrefix("yt ")
                let isGH = lower.hasPrefix("gh ")
                let isYa = lower.hasPrefix("ya ") || lower.hasPrefix("я ")
                let favDomain = isYT ? "youtube.com" : (isGH ? "github.com" : (isYa ? "ya.ru" : "google.com"))
                let engineTitle = isYT ? "YouTube" : (isGH ? "GitHub" : (isYa ? "Яндексе" : "Google"))
                let cleanTerm = (isYT || isGH || lower.hasPrefix("ya ")) ? String(q.dropFirst(3))
                    : ((lower.hasPrefix("g ") || lower.hasPrefix("я ")) ? String(q.dropFirst(2)) : q)

                items.append(CommandPaletteItem(
                    id: "web.primary",
                    title: "Искать в \(engineTitle): «\(String(cleanTerm.prefix(42)))»",
                    subtitle: "Открыть в браузере · нажми Tab для выбора поисковика",
                    badge: "В интернете ↗",
                    appPathForIcon: nil,
                    sfSymbol: "globe",
                    vaultThumbnailPath: nil,
                    faviconDomain: favDomain,
                    action: .openURL(gURL)
                ))
            }

            if noLocalMatches,
               !q.lowercased().hasPrefix("ya "),
               !q.lowercased().hasPrefix("я "),
               let term = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
               let yaURL = URL(string: "https://yandex.ru/search/?text=\(term)") {
                items.append(CommandPaletteItem(
                    id: "web.yandex",
                    title: "Искать в Яндексе: «\(String(q.prefix(42)))»",
                    subtitle: "Открыть результаты на ya.ru",
                    badge: "В интернете ↗",
                    appPathForIcon: nil,
                    sfSymbol: "globe",
                    vaultThumbnailPath: nil,
                    faviconDomain: "ya.ru",
                    action: .openURL(yaURL)
                ))
            }
        }

        let capped = Array(items.prefix(CommandBarView.maxVisibleRows))
        commandItems = capped
        commandBarHeight = CommandBarView.exactHeight(calc: commandCalcResult, items: capped)

        let total = totalCommandSelectableCount
        if total == 0 {
            commandSelectedIndex = 0
        } else if commandSelectedIndex >= total {
            commandSelectedIndex = 0
        }
        onCommandBarContentResized?()
    }

    private static func webSearchURL(for raw: String) -> URL? {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return nil }
        let lower = q.lowercased()
        if lower.hasPrefix("yt ") {
            let term = String(q.dropFirst(3)).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            return URL(string: "https://www.youtube.com/results?search_query=\(term)")
        }
        if lower.hasPrefix("gh ") {
            let term = String(q.dropFirst(3)).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            return URL(string: "https://github.com/search?q=\(term)")
        }
        if lower.hasPrefix("ya ") {
            let term = String(q.dropFirst(3)).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            return URL(string: "https://yandex.ru/search/?text=\(term)")
        }
        if lower.hasPrefix("я ") {
            let term = String(q.dropFirst(2)).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            return URL(string: "https://yandex.ru/search/?text=\(term)")
        }
        let clean = lower.hasPrefix("g ") ? String(q.dropFirst(2)) : q
        let term = clean.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        return URL(string: "https://www.google.com/search?q=\(term)")
    }

    public func executeDeckRow(at rowIndex: Int) {
        let pulse = AmbientPulseEngine.shared
        var idx = rowIndex
        if let insight = pulse.currentClipboardInsight {
            if idx == 0 {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(insight.outputValue, forType: .string)
                closeCommandBar()
                sound.play(.capture)
                lastTranscriptPreview = "\(insight.badge) · скопировано"
                transition(to: .success(lastTranscriptPreview))
                return
            }
            idx -= 1
        }

        switch commandDeckTab {
        case .day:
            let apps = Array(pulse.todayLedger.sortedApps.prefix(4))
            if idx >= 0 && idx < apps.count {
                let app = apps[idx]
                closeCommandBar()
                if let p = app.appPath {
                    NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: p), configuration: NSWorkspace.OpenConfiguration())
                } else {
                    onOpenMainWindow?(.day)
                }
            } else {
                closeCommandBar()
                onOpenMainWindow?(.day)
            }

        case .activity:
            let items = Array(pulse.todayLedger.meaningfulContexts.prefix(5))
            if idx >= 0 && idx < items.count {
                let ctx = items[idx]
                closeCommandBar()
                activateVisitedContext(ctx)
            } else {
                closeCommandBar()
                onOpenMainWindow?(.day)
            }

        case .radar:
            let sigs = Array(pulse.filteredRadarSignals.prefix(5))
            if idx >= 0 && idx < sigs.count, let u = URL(string: sigs[idx].urlString) {
                closeCommandBar()
                sound.play(.capture)
                NSWorkspace.shared.open(u)
            }
        }
    }

    public func activateVisitedContext(_ ctx: VisitedContextRecord) {
        sound.play(.capture)
        if let uStr = ctx.urlString, let u = URL(string: uStr) {
            NSWorkspace.shared.open(u)
            return
        }
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: ctx.bundleID).first {
            running.activate(options: [])
            return
        }
        if let p = ctx.appPath {
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: p), configuration: NSWorkspace.OpenConfiguration())
        }
    }

    @discardableResult
    public func saveRadarSignalToVault(id: String) -> Bool {
        let pulse = AmbientPulseEngine.shared
        guard let sig = pulse.radarSignals.first(where: { $0.id == id }) else { return false }
        let body = sig.urlString.isEmpty
            ? "[\(sig.sourceLabel)] \(sig.title)\n\(sig.summary)"
            : "[\(sig.sourceLabel)] \(sig.title)\n\(sig.urlString)\n\(sig.summary)"
        if let saved = try? engine.captureText(body, kind: .note, title: sig.title, provenance: .local) {
            pulse.markSignalSaved(id: id)
            selectedHitID = saved.id
            refreshResults()
            sound.play(.save)
            return true
        }
        return false
    }

    public func executeCommandBarItem(at visualIndex: Int) {
        if commandBarMode == .webSearch {
            let opts = webSearchOptions
            guard visualIndex >= 0 && visualIndex < opts.count else { return }
            webSearchSelectedIndex = visualIndex
            executeSelectedCommandBarItem()
            return
        }
        let total = totalCommandSelectableCount
        guard visualIndex >= 0 && visualIndex < total else { return }
        commandSelectedIndex = visualIndex
        executeSelectedCommandBarItem()
    }

    public func copySelectedCommandBarItem() {
        if let calc = commandCalcResult, commandSelectedIndex == 0 {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(calc.copyValue, forType: .string)
            closeCommandBar()
            sound.play(.capture)
            lastSavedItemID = nil
            lastExportedFileURL = nil
            lastTranscriptPreview = "\(calc.outputDisplay) · скопировано"
            transition(to: .success(lastTranscriptPreview))
            return
        }
        let rowOffset = (commandCalcResult != nil) ? 1 : 0
        let idx = commandSelectedIndex - rowOffset
        guard idx >= 0 && idx < commandItems.count else { return }
        let item = commandItems[idx]

        let copyText: String
        switch item.action {
        case .openVaultHit(let hit):
            if let full = try? engine.get(id: hit.id) {
                copyText = (full.ocrText?.isEmpty == false ? full.ocrText! : full.body)
            } else {
                copyText = hit.snippet
            }
        case .copyText(let s, _):
            copyText = s
        default:
            copyText = item.title
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(copyText, forType: .string)
        closeCommandBar()
        sound.play(.capture)
        lastSavedItemID = nil
        lastExportedFileURL = nil
        lastTranscriptPreview = "Скопировано"
        transition(to: .success("Скопировано"))
    }

    public func autocompleteSelectedCommandBarItem() {
        if let calc = commandCalcResult, commandSelectedIndex == 0 {
            commandQuery = calc.copyValue
            refreshCommandBarResults()
            return
        }
        let rowOffset = (commandCalcResult != nil) ? 1 : 0
        let idx = commandSelectedIndex - rowOffset
        guard idx >= 0 && idx < commandItems.count else { return }
        let item = commandItems[idx]
        if case .saveQuickNote = item.action { return }
        commandQuery = item.title
        refreshCommandBarResults()
    }

    private var totalCommandSelectableCount: Int {
        commandItems.count + (commandCalcResult != nil ? 1 : 0)
    }

    public func saveCommandQueryAsNote() {
        // In unfolded Radar deck with empty query, Cmd+Return saves the highlighted Radar signal to ~/Block!
        let trimmed = commandQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty && commandBarMode == .launcher && isCommandDeckExpanded && commandDeckTab == .radar {
            let pulse = AmbientPulseEngine.shared
            let offset = (pulse.currentClipboardInsight != nil) ? 1 : 0
            let idx = commandDeckSelectedIndex - offset
            let sigs = Array(pulse.filteredRadarSignals.prefix(5))
            if idx >= 0 && idx < sigs.count {
                if saveRadarSignalToVault(id: sigs[idx].id) {
                    lastTranscriptPreview = "Сохранено в Block · \(sigs[idx].sourceLabel)"
                    closeCommandBar()
                    transition(to: .success(lastTranscriptPreview))
                }
                return
            }
        }

        guard !trimmed.isEmpty else {
            closeCommandBar()
            return
        }
        commandQuery = ""
        closeCommandBar()
        captureTextItem(trimmed, showOverlayFeedback: true)
    }

    public func executeSelectedCommandBarItem() {
        let trimmed = commandQuery.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1) Web Search Mode (`Tab`): open highlighted search provider / direct URL in browser
        if commandBarMode == .webSearch {
            if !trimmed.isEmpty, let addedMsg = AmbientPulseEngine.shared.tryAddSourceFromCommand(trimmed) {
                commandQuery = ""
                closeCommandBar()
                sound.play(.save)
                lastTranscriptPreview = addedMsg
                transition(to: .success(addedMsg))
                return
            }
            let opts = webSearchOptions
            guard !opts.isEmpty else { return }
            let idx = max(0, min(opts.count - 1, webSearchSelectedIndex))
            let targetURL = opts[idx].url
            closeCommandBar()
            sound.play(.capture)
            NSWorkspace.shared.open(targetURL)
            return
        }

        // 2) Instant Radar Source Registration (`@telegram_channel`, `следи https://...`, `rss https://...`, `gh owner/repo`)
        if !trimmed.isEmpty, let addedMsg = AmbientPulseEngine.shared.tryAddSourceFromCommand(trimmed) {
            commandQuery = ""
            closeCommandBar()
            sound.play(.save)
            lastTranscriptPreview = addedMsg
            transition(to: .success(addedMsg))
            return
        }

        // 3) Explicit web search bangs (`g `, `ya `, `я `, `yt `, `gh `)
        let lower = trimmed.lowercased()
        if lower.hasPrefix("g ") || lower.hasPrefix("ya ") || lower.hasPrefix("я ") || lower.hasPrefix("yt ") || lower.hasPrefix("gh ") {
            if let u = Self.webSearchURL(for: trimmed) {
                closeCommandBar()
                sound.play(.capture)
                NSWorkspace.shared.open(u)
                return
            }
        }

        // 4) Unfolded 2nd-Layer Deck (`↓` when query is empty)
        if trimmed.isEmpty && isCommandDeckExpanded {
            executeDeckRow(at: commandDeckSelectedIndex)
            return
        }

        if let calc = commandCalcResult, commandSelectedIndex == 0 {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(calc.copyValue, forType: .string)
            closeCommandBar()
            sound.play(.capture)
            lastSavedItemID = nil
            lastExportedFileURL = nil
            lastTranscriptPreview = "\(calc.outputDisplay) · скопировано"
            transition(to: .success(lastTranscriptPreview))
            return
        }

        let rowOffset = (commandCalcResult != nil) ? 1 : 0
        let idx = commandSelectedIndex - rowOffset
        guard idx >= 0 && idx < commandItems.count else {
            return
        }

        let item = commandItems[idx]
        closeCommandBar()

        switch item.action {
        case .copyText(let text, let feedback):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            sound.play(.capture)
            lastTranscriptPreview = feedback
            transition(to: .success(feedback))

        case .launchApp(let appURL):
            AppLauncherIndex.shared.recordLaunch(id: item.id)
            sound.play(.capture)
            NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())

        case .openURL(let url):
            AppLauncherIndex.shared.recordLaunch(id: item.id)
            sound.play(.capture)
            NSWorkspace.shared.open(url)

        case .openVaultHit(let hit):
            if hit.kind == .meeting {
                if !meetingSession.isRecording, let full = try? engine.get(id: hit.id) {
                    meetingSession.loadSavedMeeting(full)
                }
                onOpenMainWindow?(.meetings)
            } else {
                onOpenMainWindow?(.stream)
                openQuickLook(for: hit)
            }

        case .openBlockSettings:
            onOpenMainWindow?(.settings)

        case .openBlockMain:
            onOpenMainWindow?(.stream)

        case .openBlockDay:
            onOpenMainWindow?(.day)

        case .openBlockMeetings:
            onOpenMainWindow?(.meetings)

        case .toggleMeetingOverlay:
            toggleMeetingCompanionOverlay()

        case .startMeeting(let title):
            startLiveMeeting(suggestedTitle: title)

        case .stopMeeting:
            stopLiveMeeting()

        case .saveWindowScene(let sceneName):
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                let res = WindowSceneManager.shared.saveCurrentScene(named: sceneName)
                switch res {
                case .ok(let msg):
                    self?.lastTranscriptPreview = msg
                    self?.transition(to: .success(msg))
                case .error(let err):
                    self?.transition(to: .error(err))
                }
            }

        case .activateWindowScene(let sceneQuery):
            Task { [weak self] in
                let res = await WindowSceneManager.shared.activateScene(matching: sceneQuery)
                guard let self else { return }
                switch res {
                case .ok(let msg):
                    self.lastTranscriptPreview = msg
                    self.transition(to: .success(msg))
                case .error(let err):
                    self.transition(to: .error(err))
                }
            }

        case .captureBugReport(let explanation):
            let targetWin = WindowCaptureService.resolveFrontmostExternalWindow(preferredApp: preCommandBarFrontApp)
                ?? WindowCaptureService.resolveWindowUnderCursor()
            if explanation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                triggerBugReportHotkey(explicitTarget: targetWin)
            } else {
                executeScreenVoiceIntent(.bugReport(explanation: explanation), targetSnapshot: targetWin)
            }

        case .activateVisitedContext(let ctx):
            activateVisitedContext(ctx)

        case .saveQuickNote(let text):
            captureTextItem(text, showOverlayFeedback: true)

        case .windowSnap(let action):
            performWindowSnap(action, fromCommandBar: true)
        }
    }

    public func performWindowSnap(_ action: WindowSnapAction, fromCommandBar: Bool = false) {
        let run: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            let res = WindowManager.shared.perform(action)
            switch res {
            case .ok:
                self.sound.play(.capture)
            case .error(let msg):
                if !AXIsProcessTrusted() {
                    self.transition(to: .error(msg))
                }
            }
        }
        if fromCommandBar {
            // Wait 60ms for previousApp focus restoration after Command Bar hides
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: run)
        } else {
            run()
        }
    }

    private func makeVaultCommandItem(_ hit: SearchHit) -> CommandPaletteItem {
        let cleanTitle: String = {
            let t = hit.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.range(of: #"^[0-9a-fA-F_-]{14,}$"#, options: .regularExpression) != nil {
                return hit.kind == .image ? "Фото" : t
            }
            return t.isEmpty ? "Запись" : t
        }()

        let thumbPath: String? = (hit.kind == .image) ? hit.assetRelativePath.flatMap { assetURL(forRelativePath: $0)?.path } : nil
        let symbol: String
        let badge: String
        switch hit.kind {
        case .voice: symbol = "waveform"; badge = "Голос"
        case .image: symbol = "photo"; badge = "Фото"
        case .task: symbol = "checkmark.circle"; badge = "Задача"
        case .meeting: symbol = "person.2.wave.2"; badge = "Встреча"
        default: symbol = "doc.text"; badge = "Block"
        }

        var sub = hit.snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        if sub.hasPrefix("Сохранено изображение") {
            let tags = hit.tags.filter { $0 != "image" && !$0.contains(".") }.prefix(3).map { "#\($0)" }.joined(separator: " ")
            sub = tags
        }
        let subtitle = (sub == cleanTitle) ? "" : sub

        return CommandPaletteItem(
            id: "vault.\(hit.id)",
            title: cleanTitle,
            subtitle: subtitle,
            badge: badge,
            appPathForIcon: nil,
            sfSymbol: symbol,
            vaultThumbnailPath: thumbPath,
            action: .openVaultHit(hit)
        )
    }

    public func setVoiceShortcut(_ shortcut: VoiceShortcut) {
        voiceShortcut = shortcut
        if let data = try? JSONEncoder().encode(shortcut) {
            UserDefaults.standard.set(data, forKey: PrefKey.voiceShortcut)
        }
        onVoiceShortcutChanged?(shortcut, alsoListenFnSpace)
        showSettingsToast("Хоткей диктовки: \(shortcut.displayLabel)")
    }

    public func setAlsoListenFnSpace(_ enabled: Bool) {
        alsoListenFnSpace = enabled
        UserDefaults.standard.set(enabled, forKey: PrefKey.alsoListenFnSpace)
        onVoiceShortcutChanged?(voiceShortcut, enabled)
    }

    public func setVoiceStyle(_ style: VoiceAnimationStyle) {
        voiceStyle = style
        UserDefaults.standard.set(style.rawValue, forKey: PrefKey.voiceStyle)
        sound.play(.capture)
    }

    public func cycleVoiceStyle() {
        setVoiceStyle(voiceStyle.next())
    }

    public func setDesignKit(_ kit: DesignKit) {
        designKit = kit
        UserDefaults.standard.set(kit.rawValue, forKey: PrefKey.designKit)
        sound.play(.capture)
    }

    public func setSurface(_ theme: SurfaceTheme) {
        surface = theme
        UserDefaults.standard.set(theme.rawValue, forKey: PrefKey.surface)
        onAppearanceChanged?(theme)
        sound.play(.capture)
    }

    public func toggleSurface() {
        setSurface(surface == .paper ? .obsidian : .paper)
    }

    public func setDestination(_ dest: SidebarDestination) {
        setRecordingShortcut(false)
        quickLookItem = nil
        destination = dest
        deckIndex = 0
        if dest == .settings {
            refreshHardwareStatus()
            refreshModelCatalog()
        } else {
            refreshResults()
            if dest == .meetings,
               meetingSession.currentDocument == nil,
               let firstMtg = meetingSession.savedMeetings.first ?? hits.first(where: { $0.kind == .meeting }),
               let full = try? engine.get(id: firstMtg.id) {
                meetingSession.loadSavedMeeting(full)
            }
        }
        onToolbarSyncNeeded?()
    }

    public func setViewMode(_ mode: ContentViewMode) {
        viewMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: PrefKey.contentViewMode)
        if deckIndex >= hits.count { deckIndex = max(0, hits.count - 1) }
        onToolbarSyncNeeded?()
    }

    public func stepDeck(_ delta: Int) {
        guard !hits.isEmpty else { return }
        let next = max(0, min(hits.count - 1, deckIndex + delta))
        if next != deckIndex {
            deckIndex = next
            selectedHitID = hits[next].id
            sound.play(.capture)
        }
    }

    public func openQuickLook(for hit: SearchHit) {
        selectedHitID = hit.id
        if hit.kind == .meeting, !meetingSession.isRecording, let full = try? engine.get(id: hit.id) {
            setDestination(.meetings)
            meetingSession.loadSavedMeeting(full)
            return
        }
        quickLookItem = try? engine.get(id: hit.id)
    }

    public func closeQuickLook() {
        quickLookItem = nil
    }

    public func countFor(destination dest: SidebarDestination) -> Int {
        guard let st = stats else { return 0 }
        switch dest {
        case .stream: return st.totalItems
        case .meetings: return st.byKind[CaptureKind.meeting.rawValue] ?? 0
        case .photos: return st.byKind[CaptureKind.image.rawValue] ?? 0
        case .voice: return st.byKind[CaptureKind.voice.rawValue] ?? 0
        case .notes: return (st.byKind[CaptureKind.note.rawValue] ?? 0) + (st.byKind[CaptureKind.task.rawValue] ?? 0)
        case .day, .settings: return 0
        }
    }

    public var resolvedIsLight: Bool {
        switch surface {
        case .auto: return !systemIsDark
        case .paper: return true
        case .obsidian: return false
        }
    }

    public func setOnline(_ online: Bool) {
        isOnline = online
        UserDefaults.standard.set(online, forKey: PrefKey.isOnline)
        sound.play(online ? .start : .stop)
    }

    public func toggleOnline() { setOnline(!isOnline) }

    public func setSoundEnabled(_ enabled: Bool) {
        soundEnabled = enabled
        sound.enabled = enabled
        UserDefaults.standard.set(enabled, forKey: PrefKey.soundEnabled)
        if enabled { sound.play(.capture) }
    }

    public func setDropActionMode(_ mode: DropActionMode) {
        dropActionMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: PrefKey.dropActionMode)
        sound.play(.capture)
    }

    public func revealLastExportedInFinder() {
        guard let url = lastExportedFileURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            showSettingsToast(launchAtLogin ? "Автозапуск включен" : "Автозапуск выключен")
        } catch {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            showSettingsToast("Перенеси Block.app в /Applications для автозапуска")
        }
    }

    public func undoLastSave() {
        guard let id = lastSavedItemID else { return }
        lastSavedItemID = nil
        do {
            try engine.delete(id: id)
            refreshResults()
            sound.play(.stop)
            lastTranscriptPreview = "Отменено"
            transition(to: .idle)
            showSettingsToast("Сохранение отменено")
        } catch {
            transition(to: .idle)
        }
    }

    public func setCopyTranscriptToClipboard(_ enabled: Bool) {
        copyTranscriptToClipboard = enabled
        UserDefaults.standard.set(enabled, forKey: PrefKey.copyClipboard)
    }

    public func setAutoPasteTranscript(_ enabled: Bool) {
        autoPasteTranscript = enabled
        UserDefaults.standard.set(enabled, forKey: PrefKey.autoPaste)
        if enabled && !accessibilityGranted {
            requestAccessibility()
        }
    }

    public func setSaveVoiceToVault(_ enabled: Bool) {
        saveVoiceToVault = enabled
        UserDefaults.standard.set(enabled, forKey: PrefKey.saveVoiceVault)
    }

    public func setShowTranscriptPreview(_ enabled: Bool) {
        showTranscriptPreview = enabled
        UserDefaults.standard.set(enabled, forKey: PrefKey.showTranscriptPreview)
    }

    public func setParakeetIdleTTL(_ seconds: Int) {
        parakeetIdleTTL = seconds
        UserDefaults.standard.set(seconds, forKey: PrefKey.parakeetIdleTTL)
        parakeet.terminateNow()
        dictationWorker?.terminateNow()
        dictationWorker = nil
        parakeet = ParakeetWorkerClient(backend: commandModel, idleTTLSeconds: max(30, seconds))
        parakeet.onStatusChanged = { [weak self] in
            Task { @MainActor [weak self] in
                self?.workerStatusTick &+= 1
            }
        }
        workerStatusTick &+= 1
        showSettingsToast(seconds == 0 ? "Модель выгружается сразу после диктовки" : "Автовыгрузка через \(seconds / 60) мин")
    }

    public func requestAccessibility() {
        onRequestAccessibility?()
    }

    public func setRecordingShortcut(_ recording: Bool) {
        isRecordingShortcut = recording
        shortcutRecorderMessage = recording ? "Нажми комбинацию клавиш" : ""
        onRecordingShortcutChanged?(recording)
    }

    public func showSettingsToast(_ message: String) {
        toastTask?.cancel()
        settingsToast = message
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.4))
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in self?.settingsToast = "" }
        }
    }

    // MARK: - Vault Notes & Quick Capture

    public func refreshResults() {
        do {
            let kindFilter = destination.filterKind
            hits = try engine.search(notesSearchText, limit: 80, kind: kindFilter)
            stats = try engine.stats()
            meetingSession?.refreshSavedMeetingsList()
            if hits.isEmpty {
                deckIndex = 0
                selectedHitID = nil
                selectedItem = nil
                quickLookItem = nil
            } else {
                if deckIndex >= hits.count { deckIndex = max(0, hits.count - 1) }
                if let selID = selectedHitID, hits.contains(where: { $0.id == selID }) {
                    selectedItem = try? engine.get(id: selID)
                    if quickLookItem?.id == selID { quickLookItem = selectedItem }
                } else {
                    selectedHitID = hits.first?.id
                    selectedItem = selectedHitID.flatMap { try? engine.get(id: $0) }
                }
            }
        } catch {
            hits = []
            selectedItem = nil
        }
    }

    public func selectHit(_ hit: SearchHit) {
        selectedHitID = hit.id
        selectedItem = try? engine.get(id: hit.id)
    }

    public func deleteSelectedHit(_ hit: SearchHit) {
        do {
            try engine.delete(id: hit.id)
            if selectedHitID == hit.id {
                selectedHitID = nil
                selectedItem = nil
            }
            if quickLookItem?.id == hit.id {
                quickLookItem = nil
            }
            refreshResults()
            sound.play(.stop)
            showSettingsToast("Перемещено в корзину")
        } catch {
            showSettingsToast("Не удалось удалить")
        }
    }

    public func copyTextToClipboard(_ text: String) {
        PasteboardWriteTracker.writeString(text)
        sound.play(.capture)
        showSettingsToast("Скопировано")
    }

    public func submitQuickCapture() {
        let trimmed = quickInputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            closeQuickCapture()
            return
        }
        quickInputText = ""
        isQuickCaptureOpen = false
        captureTextItem(trimmed, showOverlayFeedback: true)
    }

    public func submitMainWindowCompose() {
        let trimmed = composeText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        composeText = ""
        captureTextItem(trimmed, showOverlayFeedback: false)
        showSettingsToast("Сохранено в копилку")
    }

    public func captureTextItem(_ text: String, showOverlayFeedback: Bool) {
        sound.play(.capture)
        let opID: UUID? = showOverlayFeedback ? beginOperation() : nil
        if showOverlayFeedback {
            transition(to: .thinking(""))
        }

        let provenance: Provenance = isOnline ? .cloud : .local
        Task.detached(priority: .userInitiated) { [engine] in
            do {
                let saved = try engine.captureText(text, provenance: provenance)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.selectedHitID = saved.id
                    self.refreshResults()
                    if showOverlayFeedback, let opID, self.activeOperationID == opID {
                        self.lastTranscriptPreview = ""
                        self.transition(to: .success(""))
                    }
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    if showOverlayFeedback, let opID, self.activeOperationID == opID {
                        self.transition(to: .error(error.localizedDescription))
                    } else {
                        self.showSettingsToast("Ошибка сохранения заметки")
                    }
                }
            }
        }
    }

    // MARK: - Voice Recording + Real-Time Streaming Parakeet Commands + Dictation

    private static func appendVoiceLog(_ line: String) {
        let logURL = URL(fileURLWithPath: "/tmp/block_voice.log")
        let ts = ISO8601DateFormatter().string(from: Date())
        let entry = "[\(ts)] \(line)\n"
        if let data = entry.data(using: .utf8) {
            if let attrs = try? FileManager.default.attributesOfItem(atPath: logURL.path),
               let sz = attrs[.size] as? Int, sz > 48_000 {
                try? data.write(to: logURL, options: .atomic)
            } else if FileManager.default.fileExists(atPath: logURL.path),
                      let fh = try? FileHandle(forWritingTo: logURL) {
                _ = try? fh.seekToEnd()
                try? fh.write(contentsOf: data)
                try? fh.close()
            } else {
                try? data.write(to: logURL, options: .atomic)
            }
        }
    }

    private func defaultIntentForSingleTap() -> ActiveVoiceIntent {
        switch voiceTapBehavior {
        case .commandThenDictation: return .command
        case .dictationThenCommand: return .dictation
        case .autoDetect: return .auto
        }
    }

    private func cancelLiveCommandSession() {
        commandStreamTask?.cancel()
        commandStreamTask = nil
        feedbackClearTask?.cancel()
        feedbackClearTask = nil
        streamingCommandActive = false
        liveCommandTranscript = ""
        liveCommandFeedback = ""
        if isContinuousHoldMode {
            isContinuousHoldMode = false
        }
        onContinuousVoiceChanged?(false)
    }

    private func isVoiceKeyPhysicallyHeld() -> Bool {
        guard voiceShortcut.mode != .doubleOption else { return false }
        let keyCode: CGKeyCode
        switch voiceShortcut.mode {
        case .optionSpace, .fnSpace: keyCode = CGKeyCode(kVK_Space)
        case .optionV: keyCode = CGKeyCode(kVK_ANSI_V)
        case .custom: keyCode = CGKeyCode(voiceShortcut.customKeyCode)
        case .doubleOption: return false
        }
        guard CGEventSource.keyState(.combinedSessionState, key: keyCode) else { return false }
        // Without Accessibility CGEventTap to swallow bare Space repeats, require Option still held for ⌥+Space hold mode
        if voiceShortcut.mode == .optionSpace && !accessibilityGranted {
            return CGEventSource.flagsState(.combinedSessionState).contains(.maskAlternate)
        }
        return true
    }

    private func flashContinuousFeedback(_ message: String) {
        feedbackClearTask?.cancel()
        liveCommandFeedback = message
        feedbackClearTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                if self?.liveCommandFeedback == message {
                    self?.liveCommandFeedback = ""
                }
            }
        }
    }

    public func toggleVoiceCapture() {
        if isCommandBarOpen {
            closeCommandBar()
        }

        let now = Date()
        let doubleTapWindow = min(0.48, max(0.38, NSEvent.doubleClickInterval))

        // Synchronous double-tap check: works even while AVAudioEngine is still starting (fixes 150ms race!)
        if (isStartingVoice || state == .listening),
           voiceTapBehavior != .autoDetect,
           now.timeIntervalSince(lastVoiceHotkeyAt) <= doubleTapWindow {
            lastVoiceHotkeyAt = .distantPast
            let nextIntent: ActiveVoiceIntent = (activeVoiceIntent == .command) ? .dictation : .command
            activeVoiceIntent = nextIntent
            sound.play(.capture)
            Self.appendVoiceLog("double_tap -> intent=\(nextIntent)")

            if nextIntent == .dictation {
                cancelLiveCommandSession()
                workerForDictation().prewarmAsync()
            } else if state == .listening && !isStartingVoice {
                startLiveCommandStream(opID: activeOperationID)
            }
            return
        }

        if isStartingVoice {
            isStartingVoice = false
            _ = beginOperation()
            cancelLiveCommandSession()
            audio.cancelRecording()
            transition(to: .idle)
            return
        }

        switch state {
        case .listening:
            if streamingCommandActive {
                let heard = liveCommandTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
                if !heard.isEmpty {
                    executeLiveVoiceCommand(text: heard, opID: activeOperationID)
                    return
                }
                // User stopped before first streaming poll returned -> finish & transcribe full WAV
                cancelLiveCommandSession()
            }
            finishVoiceCapture()
        case .idle, .success, .error, .actionPicker, .screenshotReflex, .agentNotify:
            pendingDropPayload = nil
            pendingActionOptions = []
            pendingScreenshotSource = nil
            preCapturedBugImageTask = nil
            cursorTargetAtVoiceStart = WindowCaptureService.resolveWindowUnderCursor(at: NSEvent.mouseLocation)
            cancelLiveCommandSession()
            lastVoiceHotkeyAt = now
            isStartingVoice = true
            activeVoiceIntent = defaultIntentForSingleTap()
            lastTranscriptPreview = ""
            isQuickCaptureOpen = false
            audioBands = Array(repeating: 0, count: 12)
            audioLoudness = 0
            let opID = beginOperation()
            sound.play(.start)
            transition(to: .listening)
            Self.appendVoiceLog("start intent=\(activeVoiceIntent)")
            Task { await requestPermissionAndStartVoice(opID: opID) }
        case .thinking, .dropzone:
            return
        }
    }

    private func requestPermissionAndStartVoice(opID: UUID) async {
        let auth = AVCaptureDevice.authorizationStatus(for: .audio)
        switch auth {
        case .authorized:
            micAuthorized = true
            micPermissionDenied = false
        case .notDetermined:
            NSApp.activate(ignoringOtherApps: true)
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            micAuthorized = granted
            micPermissionDenied = !granted
            if !granted {
                isStartingVoice = false
                if activeOperationID == opID { transition(to: .error("Нет доступа к микрофону")) }
                return
            }
        case .denied, .restricted:
            micAuthorized = false
            micPermissionDenied = true
            isStartingVoice = false
            if activeOperationID == opID { transition(to: .error("Нет доступа к микрофону")) }
            return
        @unknown default:
            isStartingVoice = false
            if activeOperationID == opID { transition(to: .error("Микрофон недоступен")) }
            return
        }

        guard activeOperationID == opID else {
            isStartingVoice = false
            return
        }

        // Auto-unmute if hardware mic was previously muted by voice command (prevents permanently deaf sessions!)
        if VoiceCommandRouter.unmuteInputMicrophoneIfMuted() {
            Self.appendVoiceLog("auto_unmuted_input_mic")
        }

        // Ensure warm local ASR worker is ready (GigaAM v3 ~35ms on CPU!)
        worker(for: activeVoiceIntent).prewarmAsync()

        do {
            _ = try audio.startRecording()
            isStartingVoice = false
            guard activeOperationID == opID else {
                audio.cancelRecording()
                return
            }
            if activeVoiceIntent == .command {
                startLiveCommandStream(opID: opID)
            }
        } catch {
            isStartingVoice = false
            cancelLiveCommandSession()
            Self.appendVoiceLog("audio_start_err: \(error.localizedDescription)")
            if activeOperationID == opID {
                transition(to: .error(error.localizedDescription))
            }
        }
    }

    /// Real-time streaming command loop using warm local Parakeet TDT v3 (~90ms per decode on M4).
    /// - Tap `⌥ Space` once -> executes one command in milliseconds and dismisses cleanly
    /// - Hold `Space` (`⌥ Space`, keep holding Space) -> listens & reacts NON-STOP across back-to-back commands until released!
    private func startLiveCommandStream(opID: UUID) {
        cancelLiveCommandSession()
        streamingCommandActive = true
        onContinuousVoiceChanged?(true)
        let snapURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("block_live_cmd_\(opID.uuidString.prefix(6)).wav")

        commandStreamTask = Task { [weak self] in
            defer { try? FileManager.default.removeItem(at: snapURL) }
            guard let self else { return }

            let sessionStart = Date()
            var windowStart = sessionStart
            var lastDecodedSamples = 0
            var lastText = ""
            var lastTextChangedAt = Date()
            var lastLeafConfirmText = ""
            var everHeldContinuously = false
            var executedCountInHold = 0
            var consecutivePollErrors = 0

            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(140))
                guard !Task.isCancelled else { return }
                guard self.activeOperationID == opID,
                      self.state == .listening,
                      self.activeVoiceIntent == .command,
                      self.streamingCommandActive else { return }

                let now = Date()
                let totalElapsed = now.timeIntervalSince(sessionStart)
                let windowElapsed = now.timeIntervalSince(windowStart)
                let keyHeld = self.isVoiceKeyPhysicallyHeld()

                // Promote to non-stop continuous hold mode as soon as Space is held past 360ms
                if keyHeld && totalElapsed >= 0.36 && !everHeldContinuously {
                    everHeldContinuously = true
                    self.isContinuousHoldMode = true
                    Self.appendVoiceLog("hold_mode_entered")
                }

                let stats = self.audio.liveStats()

                // User released Space after holding continuously: flush any in-progress final utterance or exit immediately
                if everHeldContinuously && !keyHeld {
                    Self.appendVoiceLog("hold_released executed=\(executedCountInHold) hasSpeech=\(stats.hasSpeech) samples=\(stats.sampleCount)")
                    if stats.hasSpeech && stats.sampleCount >= 4000 {
                        var finalText = lastText
                        let hotwords = self.commandModel.supportsHotwords ? VoiceCommandRouter.contextualVocabulary() : nil
                        if stats.sampleCount > lastDecodedSamples,
                           self.audio.snapshotLiveWav(to: snapURL) != nil,
                           let res = try? await self.parakeet.transcribe(wavURL: snapURL, hotwords: hotwords) {
                            let c = res.text.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !c.isEmpty { finalText = c }
                        }
                        if !finalText.isEmpty {
                            self.executeLiveVoiceCommand(text: finalText, opID: opID)
                            return
                        }
                    }
                    self.cancelLiveCommandSession()
                    self.audio.cancelRecording()
                    self.transition(to: .idle)
                    return
                }

                if !stats.hasSpeech {
                    // In continuous hold mode, never timeout while Space is still held!
                    if !keyHeld && windowElapsed > 5.0 {
                        Self.appendVoiceLog("timeout_no_speech elapsed=\(Int(windowElapsed * 1000))ms peak=\(String(format: "%.5f", stats.peakRMS)) floor=\(String(format: "%.5f", stats.noiseFloor))")
                        self.cancelLiveCommandSession()
                        self.audio.cancelRecording()
                        self.transition(to: .idle)
                        return
                    }
                    continue
                }

                // Clear previous inline feedback as soon as user begins speaking the next command
                if !self.liveCommandFeedback.isEmpty && stats.sampleCount >= 4000 {
                    self.liveCommandFeedback = ""
                }

                let newSamples = stats.sampleCount - lastDecodedSamples
                let silenceEnded = stats.trailingSilenceMs >= 260
                let shouldDecode = silenceEnded || (newSamples >= 3800 && stats.sampleCount >= 4400)

                var currentText = lastText
                if shouldDecode {
                    guard let snapStats = self.audio.snapshotLiveWav(to: snapURL) else { continue }
                    lastDecodedSamples = snapStats.sampleCount
                    do {
                        let hotwords = self.commandModel.supportsHotwords ? VoiceCommandRouter.contextualVocabulary() : nil
                        let res = try await self.parakeet.transcribe(wavURL: snapURL, hotwords: hotwords)
                        guard !Task.isCancelled,
                              self.activeOperationID == opID,
                              self.state == .listening,
                              self.activeVoiceIntent == .command,
                              self.streamingCommandActive else { return }
                        let cleaned = res.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        consecutivePollErrors = 0
                        Self.appendVoiceLog("poll ms=\(res.elapsedMs) samples=\(snapStats.sampleCount) sil=\(snapStats.trailingSilenceMs)ms peak=\(String(format: "%.4f", snapStats.peakRMS)) hold=\(keyHeld) text='\(cleaned)'")
                        if !cleaned.isEmpty {
                            currentText = cleaned
                            self.liveCommandTranscript = cleaned
                            if cleaned != lastText {
                                lastText = cleaned
                                lastTextChangedAt = Date()
                            }
                        }
                    } catch {
                        consecutivePollErrors += 1
                        Self.appendVoiceLog("poll_err(\(consecutivePollErrors)): \(error.localizedDescription)")
                        if consecutivePollErrors >= 3 {
                            self.cancelLiveCommandSession()
                            self.audio.cancelRecording()
                            self.transition(to: .error("\(self.commandModel.title) недоступен"))
                            return
                        }
                        continue
                    }
                }

                guard !currentText.isEmpty else {
                    if silenceEnded && stats.trailingSilenceMs >= 650 {
                        Self.appendVoiceLog("empty_after_speech peak=\(String(format: "%.4f", stats.peakRMS))")
                        if self.isVoiceKeyPhysicallyHeld() {
                            self.audio.trimLiveWindow(removingFirstSamples: lastDecodedSamples)
                            windowStart = Date()
                            lastDecodedSamples = 0
                            lastText = ""
                            lastLeafConfirmText = ""
                            continue
                        }
                        self.cancelLiveCommandSession()
                        self.audio.cancelRecording()
                        self.transition(to: .error("Не расслышал"))
                        return
                    }
                    continue
                }

                let cls = VoiceCommandRouter.classifyPartial(currentText)
                let postStats = self.audio.liveStats()
                let stableMs = Int(Date().timeIntervalSince(lastTextChangedAt) * 1000)
                let pastDoubleTap = totalElapsed >= 0.40 || executedCountInHold > 0

                var readyToFire = false
                switch cls {
                case .fastLeaf(let debounceMs):
                    // Wait for real end-of-word silence (>=200ms) or confirmed repeated hypothesis
                    // so multi-syllable words like "Антигравити" never fire prematurely mid-word!
                    if pastDoubleTap && (postStats.trailingSilenceMs >= 200 || (currentText == lastLeafConfirmText && stableMs >= debounceMs && postStats.trailingSilenceMs >= 80)) {
                        readyToFire = true
                    }
                    lastLeafConfirmText = currentText

                case .openEnded(let debounceMs):
                    if pastDoubleTap && (postStats.trailingSilenceMs >= 380 || stableMs >= debounceMs) {
                        readyToFire = true
                    }

                case .none:
                    if pastDoubleTap && (postStats.trailingSilenceMs >= 520 || stableMs >= 900) {
                        readyToFire = true
                    }
                }

                guard readyToFire else { continue }

                if self.isVoiceKeyPhysicallyHeld() {
                    // CONTINUOUS NON-STOP EXECUTION: fire immediately, flush PCM window, keep listening!
                    let cmdRes = await VoiceCommandRouter.routeAndExecute(
                        utterance: currentText,
                        strictAutoMode: false
                    )
                    Self.appendVoiceLog("hold_exec text='\(currentText)' -> \(cmdRes)")
                    guard !Task.isCancelled,
                          self.activeOperationID == opID,
                          self.state == .listening,
                          self.streamingCommandActive else { return }

                    switch cmdRes {
                    case .executed(let summary):
                        // If user muted the input mic, exit hold cleanly instead of staying in a deaf loop
                        if summary == "Микрофон заглушен" {
                            self.cancelLiveCommandSession()
                            self.audio.cancelRecording()
                            self.lastTranscriptPreview = summary
                            self.transition(to: .success(summary))
                            return
                        }
                        executedCountInHold += 1
                        self.sound.play(.save)
                        self.liveCommandTranscript = ""
                        self.flashContinuousFeedback(summary)
                        // Trim ONLY consumed samples so any beginning of command #2 is preserved seamlessly!
                        self.audio.trimLiveWindow(removingFirstSamples: lastDecodedSamples)
                        windowStart = Date()
                        lastDecodedSamples = 0
                        lastText = ""
                        lastLeafConfirmText = ""
                        lastTextChangedAt = Date()
                    case .openCommandBar(let prefill):
                        self.cancelLiveCommandSession()
                        self.audio.cancelRecording()
                        self.transition(to: .idle)
                        self.openCommandBar(prefill: prefill)
                        return
                    case .openBlockWindow:
                        self.cancelLiveCommandSession()
                        self.audio.cancelRecording()
                        self.transition(to: .idle)
                        self.onOpenMainWindow?(.stream)
                        return
                    case .startMeeting(let title):
                        self.cancelLiveCommandSession()
                        self.audio.cancelRecording()
                        self.startLiveMeeting(suggestedTitle: title)
                        return
                    case .stopMeeting:
                        self.cancelLiveCommandSession()
                        self.audio.cancelRecording()
                        self.stopLiveMeeting()
                        return
                    case .openMeetingsWindow:
                        self.cancelLiveCommandSession()
                        self.audio.cancelRecording()
                        self.transition(to: .idle)
                        self.onOpenMainWindow?(.meetings)
                        return
                    case .openMeetingOverlay:
                        self.cancelLiveCommandSession()
                        self.audio.cancelRecording()
                        self.transition(to: .idle)
                        self.setMeetingCompanionVisible(true)
                        return
                    case .closeMeetingOverlay:
                        self.cancelLiveCommandSession()
                        self.audio.cancelRecording()
                        self.transition(to: .idle)
                        self.setMeetingCompanionVisible(false)
                        return
                    case .screenVoiceAction(let screenIntent):
                        let snap = self.cursorTargetAtVoiceStart
                        self.cancelLiveCommandSession()
                        self.audio.cancelRecording()
                        self.executeScreenVoiceIntent(screenIntent, targetSnapshot: snap)
                        return
                    case .failed, .notACommand:
                        // In continuous hold mode, quietly discard unrecognized room chatter without buzzing errors
                        self.liveCommandTranscript = ""
                        self.audio.trimLiveWindow(removingFirstSamples: lastDecodedSamples)
                        windowStart = Date()
                        lastDecodedSamples = 0
                        lastText = ""
                        lastLeafConfirmText = ""
                        lastTextChangedAt = Date()
                    }
                } else {
                    // Normal single-tap execution: stop audio, execute, show toast & close
                    self.executeLiveVoiceCommand(text: currentText, opID: opID)
                    return
                }
            }
        }
    }

    private func executeLiveVoiceCommand(text: String, opID: UUID) {
        guard activeOperationID == opID else { return }
        let execOpID = beginOperation()
        cancelLiveCommandSession()
        audio.cancelRecording()

        Task { [weak self] in
            guard let self else { return }
            let cmdRes = await VoiceCommandRouter.routeAndExecute(
                utterance: text,
                strictAutoMode: false
            )
            Self.appendVoiceLog("exec text='\(text)' -> \(cmdRes)")
            guard self.activeOperationID == execOpID else { return }
            switch cmdRes {
            case .executed(let summary):
                self.lastSavedItemID = nil
                self.lastExportedFileURL = nil
                self.lastTranscriptPreview = summary
                self.transition(to: .success(summary))
            case .openCommandBar(let prefill):
                self.transition(to: .idle)
                self.openCommandBar(prefill: prefill)
            case .openBlockWindow:
                self.transition(to: .idle)
                self.onOpenMainWindow?(.stream)
            case .startMeeting(let title):
                self.startLiveMeeting(suggestedTitle: title)
            case .stopMeeting:
                self.stopLiveMeeting()
            case .openMeetingsWindow:
                self.transition(to: .idle)
                self.onOpenMainWindow?(.meetings)
            case .openMeetingOverlay:
                self.transition(to: .idle)
                self.setMeetingCompanionVisible(true)
            case .closeMeetingOverlay:
                self.transition(to: .idle)
                self.setMeetingCompanionVisible(false)
            case .screenVoiceAction(let screenIntent):
                self.executeScreenVoiceIntent(screenIntent, targetSnapshot: self.cursorTargetAtVoiceStart)
            case .failed(let msg):
                self.transition(to: .error(msg))
            case .notACommand:
                let preview = text.count <= 34 ? text : String(text.prefix(32)) + "…"
                self.transition(to: .error("Не понял: \(preview)"))
            }
        }
    }

    public func finishVoiceCapture() {
        if streamingCommandActive {
            let heard = liveCommandTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
            if !heard.isEmpty {
                executeLiveVoiceCommand(text: heard, opID: activeOperationID)
                return
            }
            // Clicked stop before first poll returned -> fall through and transcribe the recorded WAV
            cancelLiveCommandSession()
        }
        cancelLiveCommandSession()
        let opID = beginOperation()
        let wavURL: URL?
        do {
            wavURL = try audio.stopRecording()
        } catch AudioCaptureError.emptyRecording, AudioCaptureError.noSpeechDetected {
            // Accidental tap or keyboard clicks without real speech -> dismiss silently
            transition(to: .idle)
            return
        } catch {
            transition(to: .error(error.localizedDescription))
            return
        }

        guard let wavURL else {
            transition(to: .idle)
            return
        }

        let intent = activeVoiceIntent
        lastVoiceHotkeyAt = .distantPast
        sound.play(.stop)
        transition(to: .thinking(intent == .command ? "Выполняю…" : "Расшифровка…"))

        let provenance: Provenance = isOnline ? .cloud : .local
        let shouldSave = saveVoiceToVault
        let shouldCopy = copyTranscriptToClipboard
        let shouldPaste = autoPasteTranscript
        let shouldShowPreview = showTranscriptPreview
        let ttl = parakeetIdleTTL
        let activeWorker = worker(for: intent)
        let hotwords = activeWorker.backend.supportsHotwords ? VoiceCommandRouter.contextualVocabulary() : nil

        Task { [weak self] in
            guard let self else { return }
            defer { try? FileManager.default.removeItem(at: wavURL) }
            do {
                let res = try await activeWorker.transcribe(wavURL: wavURL, hotwords: hotwords)
                guard self.activeOperationID == opID else { return }

                let text = res.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty {
                    self.transition(to: .error("Не расслышал"))
                    return
                }

                // Dedicated Voice Bug Report mode (⌃⌥B): package pre-captured window screenshot + URL + GigaAM transcript!
                if intent == .bugReport {
                    let preImg = await self.preCapturedBugImageTask?.value
                    self.preCapturedBugImageTask = nil
                    let targetWin = self.cursorTargetAtVoiceStart
                    self.finalizeBugReportCapture(transcript: text, targetWindow: targetWin, preCapturedImage: preImg, opID: opID)
                    if ttl == 0 { activeWorker.terminateNow() }
                    return
                }

                // Even in dictation-first mode (`1x Запись`), honor explicit `"баг: ..."` and unambiguous short screen-cursor intents
                if intent == .dictation {
                    let normDict = VoiceCommandRouter.normalize(text)
                    if let bugDesc = VoiceCommandRouter.extractBugReportExplanation(raw: text, norm: normDict) {
                        self.executeScreenVoiceIntent(.bugReport(explanation: bugDesc), targetSnapshot: self.cursorTargetAtVoiceStart)
                        if ttl == 0 { activeWorker.terminateNow() }
                        return
                    }
                    let wordCount = normDict.split(separator: " ").count
                    if wordCount <= 4, let screenIntent = VoiceCommandRouter.extractScreenVoiceIntent(norm: normDict) {
                        self.executeScreenVoiceIntent(screenIntent, targetSnapshot: self.cursorTargetAtVoiceStart)
                        if ttl == 0 { activeWorker.terminateNow() }
                        return
                    }
                }

                // Local-first Mac Voice Command routing (0ms offline!)
                if intent == .command || intent == .auto {
                    let cmdRes = await VoiceCommandRouter.routeAndExecute(
                        utterance: text,
                        strictAutoMode: intent == .auto
                    )
                    guard self.activeOperationID == opID else { return }
                    switch cmdRes {
                    case .executed(let summary):
                        self.lastSavedItemID = nil
                        self.lastExportedFileURL = nil
                        self.lastTranscriptPreview = summary
                        self.transition(to: .success(summary))
                        if ttl == 0 { activeWorker.terminateNow() }
                        return
                    case .openCommandBar(let prefill):
                        self.transition(to: .idle)
                        self.openCommandBar(prefill: prefill)
                        return
                    case .openBlockWindow:
                        self.transition(to: .idle)
                        self.onOpenMainWindow?(.stream)
                        return
                    case .startMeeting(let title):
                        self.startLiveMeeting(suggestedTitle: title)
                        if ttl == 0 { activeWorker.terminateNow() }
                        return
                    case .stopMeeting:
                        self.stopLiveMeeting()
                        if ttl == 0 { activeWorker.terminateNow() }
                        return
                    case .openMeetingsWindow:
                        self.transition(to: .idle)
                        self.onOpenMainWindow?(.meetings)
                        if ttl == 0 { activeWorker.terminateNow() }
                        return
                    case .openMeetingOverlay:
                        self.transition(to: .idle)
                        self.setMeetingCompanionVisible(true)
                        if ttl == 0 { activeWorker.terminateNow() }
                        return
                    case .closeMeetingOverlay:
                        self.transition(to: .idle)
                        self.setMeetingCompanionVisible(false)
                        if ttl == 0 { activeWorker.terminateNow() }
                        return
                    case .screenVoiceAction(let screenIntent):
                        self.executeScreenVoiceIntent(screenIntent, targetSnapshot: self.cursorTargetAtVoiceStart)
                        if ttl == 0 { activeWorker.terminateNow() }
                        return
                    case .failed(let msg):
                        self.transition(to: .error(msg))
                        return
                    case .notACommand:
                        break
                    }
                }

                if shouldCopy || shouldPaste {
                    PasteboardWriteTracker.writeString(text)
                }

                if shouldPaste {
                    AutoPasteHelper.pasteIntoFrontmostApp()
                }

                self.lastTranscriptPreview = shouldShowPreview ? text : ""
                self.transition(to: .success(text))

                if ttl == 0 {
                    activeWorker.terminateNow()
                }

                // Persist to Markdown vault + SQLite index off the critical paste latency path
                if shouldSave {
                    let engineRef = self.engine
                    Task.detached(priority: .utility) { [weak self] in
                        if let saved = try? engineRef.captureText(text, kind: .voice, provenance: provenance) {
                            await MainActor.run { [weak self] in
                                guard let self else { return }
                                self.selectedHitID = saved.id
                                self.refreshResults()
                            }
                        }
                    }
                }
            } catch {
                guard self.activeOperationID == opID else { return }
                self.transition(to: .error("Ошибка распознавания"))
            }
        }
    }

    public func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Smart Drag & Drop (Magnetic Slots vs Action Pills) + Hardware Media & Book Processing

    public var activeDropSlots: [DropActionOption] {
        guard dropActionMode == .slots else { return [] }
        switch activeDragMediaKind {
        case .video: return [.compressHEVC, .compress720p, .transcribeMedia]
        case .audio: return [.transcribeMedia, .saveVault]
        case .book(let fmt): return BookProcessor.defaultSlots(for: fmt).map(DropActionOption.from)
        case .image, .other: return []
        }
    }

    public func beginAutoWakeDropzone(mediaKind: DropMediaKind = .image, urls: [URL] = []) {
        guard state == .idle && !isQuickCaptureOpen else { return }
        activeDragMediaKind = mediaKind
        isDropTargetHovered = false
        hoveredSlotIndex = nil
        startPreviewProbe(for: urls)
        transition(to: .dropzone)
    }

    public func endAutoWakeDropzone() {
        isDropTargetHovered = false
        hoveredSlotIndex = nil
        if state == .dropzone {
            previewProbeTask?.cancel()
            activeDragPreview = nil
            transition(to: .idle)
        }
    }

    public func setDropTargetHovered(_ hovering: Bool, normalizedX: CGFloat? = nil, mediaKind: DropMediaKind? = nil, urls: [URL]? = nil) {
        if hovering {
            if let mediaKind {
                activeDragMediaKind = mediaKind
            }
            if let urls, !urls.isEmpty, activeDragPreview?.fileName != urls.first?.lastPathComponent {
                startPreviewProbe(for: urls)
            }
            if state == .idle && !isDetached {
                transition(to: .dropzone)
            }
            if state == .dropzone {
                let slots = activeDropSlots
                let newSlotIdx: Int?
                if !slots.isEmpty, let nx = normalizedX {
                    let clamped = min(0.999, max(0.0, nx))
                    newSlotIdx = Int(clamped * CGFloat(slots.count))
                } else {
                    newSlotIdx = nil
                }

                if !isDropTargetHovered || newSlotIdx != hoveredSlotIndex {
                    isDropTargetHovered = true
                    hoveredSlotIndex = newSlotIdx
                    sound.play(.capture)
                }
            }
        } else {
            isDropTargetHovered = false
            hoveredSlotIndex = nil
            if state == .dropzone && !isDetached {
                previewProbeTask?.cancel()
                activeDragPreview = nil
                transition(to: .idle)
            }
        }
    }

    private func startPreviewProbe(for urls: [URL]) {
        previewProbeTask?.cancel()
        guard !urls.isEmpty else {
            activeDragPreview = nil
            return
        }
        let first = urls[0]
        let quickBytes = BookProcessor.fileSize(first.resolvingSymlinksInPath())
        if quickBytes > 0 {
            activeDragPreview = DropFilePreview(
                fileName: first.lastPathComponent,
                extraCount: max(0, urls.count - 1),
                sourceBytes: quickBytes,
                headerMeta: BookProcessor.formatBytes(quickBytes),
                estimatedHEVCBytes: nil,
                estimated720pBytes: nil,
                estimatedJPGBytes: nil,
                durationText: nil,
                isScannedPDF: false,
                pageCount: nil
            )
        } else {
            activeDragPreview = nil
        }

        previewProbeTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let probed = await MediaProcessor.probeFile(urls: urls) else { return }
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self else { return }
                if self.state == .dropzone || self.state == .actionPicker {
                    self.activeDragPreview = probed
                }
            }
        }
    }

    /// Context-aware micro-subtitle for Slots (`compact: false`) and Action Pills (`compact: true`).
    public func subtitle(for option: DropActionOption, compact: Bool) -> String {
        let preview = activeDragPreview
        switch option {
        case .compressHEVC:
            if let est = preview?.estimatedHEVCBytes {
                let sz = "~\(BookProcessor.formatBytes(est))"
                if !compact, let src = preview?.sourceBytes, src > est {
                    let pct = max(1, Int(round((1.0 - Double(est) / Double(src)) * 100)))
                    return "\(sz) (-\(pct)%)"
                }
                return sz
            }
            return compact ? "1080p" : "Исходное · H.265"

        case .compress720p:
            if let est = preview?.estimated720pBytes {
                let sz = "~\(BookProcessor.formatBytes(est))"
                if !compact, let src = preview?.sourceBytes, src > est {
                    let pct = max(1, Int(round((1.0 - Double(est) / Double(src)) * 100)))
                    return "\(sz) (-\(pct)%)"
                }
                return sz
            }
            return compact ? "Легкий" : "720p · легкий"

        case .transcribeMedia:
            if let dur = preview?.durationText {
                return compact ? dur : "Речь · \(dur)"
            }
            return compact ? "Речь" : "Речь -> текст"

        case .compressImageJPG:
            if let est = preview?.estimatedJPGBytes {
                return "~\(BookProcessor.formatBytes(est))"
            }
            return "До 1600 px"

        case .ocrOnly:
            return "Текст с фото"

        case .bookEPUB, .bookPDF, .bookMOBI, .bookFB2, .bookAZW3, .bookTXT:
            return option.bookTarget?.shortHint ?? ""

        case .saveVault:
            return "В Block"
        }
    }

    /// Routes dropped payload according to `dropActionMode` (Mouse Slots vs Trackpad Pills) & Option-modifier.
    public func handleSmartDrop(_ payload: DropPayload, normalizedX: CGFloat, optionHeld: Bool, forcePillsForMedia: Bool = false) {
        isDropTargetHovered = false
        hoveredSlotIndex = nil
        let kind = payload.primaryMediaKind

        // 1) Video, Audio, or E-Book files:
        switch kind {
        case .video, .audio, .book:
            let slots: [DropActionOption]
            switch kind {
            case .video:
                slots = [.compressHEVC, .compress720p, .transcribeMedia]
            case .audio:
                slots = [.transcribeMedia, .saveVault]
            case .book(let fmt):
                slots = BookProcessor.defaultSlots(for: fmt).map(DropActionOption.from)
            default:
                slots = []
            }

            if !forcePillsForMedia && dropActionMode == .slots && !optionHeld && !slots.isEmpty {
                let idx = min(slots.count - 1, max(0, Int(min(0.999, max(0.0, normalizedX)) * CGFloat(slots.count))))
                pendingDropPayload = payload
                executeDropAction(slots[idx])
                return
            } else {
                presentActionPicker(for: payload, kind: kind)
                return
            }
        case .image:
            // 2) Holding Option (⌥) while dropping an image opens Image Action Pill (Compress JPG / OCR / Vault)
            if optionHeld {
                presentActionPicker(for: payload, kind: .image)
                return
            }
        case .other:
            break
        }

        // 3) Default image / note / URL -> instant 0-click save!
        handleDropPayload(payload)
    }

    private func presentActionPicker(for payload: DropPayload, kind: DropMediaKind) {
        pendingDropPayload = payload
        pendingDropMediaKind = kind
        switch kind {
        case .video:
            pendingActionOptions = [.compressHEVC, .compress720p, .transcribeMedia, .saveVault]
        case .audio:
            pendingActionOptions = [.transcribeMedia, .saveVault]
        case .book(let fmt):
            var opts = BookProcessor.pillTargets(for: fmt).map(DropActionOption.from)
            if fmt == .pdf || fmt == .docx || fmt == .rtf {
                opts.append(.saveVault)
            }
            pendingActionOptions = opts
        case .image:
            pendingActionOptions = [.compressImageJPG, .ocrOnly, .saveVault]
        case .other:
            pendingActionOptions = [.saveVault]
        }

        if case .fileURLs(let urls, _) = payload, let first = urls.first {
            if urls.count > 1 {
                pendingDropTitle = "\(first.lastPathComponent) +\(urls.count - 1)"
            } else {
                pendingDropTitle = first.lastPathComponent
            }
            if activeDragPreview?.fileName != first.lastPathComponent {
                startPreviewProbe(for: urls)
            }
        } else {
            pendingDropTitle = kind == .image ? "Фото" : "Файл"
            activeDragPreview = nil
        }

        sound.play(.capture)
        transition(to: .actionPicker)
    }

    public func cancelPendingDropAction() {
        if case .fileURLs(let urls, let deleteAfter) = pendingDropPayload, deleteAfter {
            for u in urls { try? FileManager.default.removeItem(at: u) }
        }
        previewProbeTask?.cancel()
        activeDragPreview = nil
        pendingDropPayload = nil
        pendingActionOptions = []
        pendingDropTitle = ""
        pendingDropMediaKind = .other
        transition(to: .idle)
    }

    public func cancelActiveOperation() {
        _ = beginOperation()
        activeBackgroundTask?.cancel()
        activeBackgroundTask = nil
        BookProcessController.shared.cancelActive()
        processingProgress = nil
        transition(to: .idle)
    }

    public func executeDropAction(_ option: DropActionOption) {
        guard let payload = pendingDropPayload else {
            transition(to: .idle)
            return
        }
        previewProbeTask?.cancel()
        activeDragPreview = nil
        pendingDropPayload = nil
        pendingActionOptions = []
        pendingDropTitle = ""
        pendingDropMediaKind = .other

        if let target = option.bookTarget {
            guard case .fileURLs(let urls, let deleteAfter) = payload, !urls.isEmpty else {
                transition(to: .error("Нужен файл книги"))
                return
            }
            runBookConversion(sourceURLs: urls, target: target, deleteSourcesAfter: deleteAfter)
            return
        }

        switch option {
        case .saveVault:
            handleDropPayload(payload)

        case .compressHEVC, .compress720p:
            guard case .fileURLs(let urls, let deleteAfter) = payload, let srcURL = urls.first else {
                transition(to: .error("Нужен видеофайл"))
                return
            }
            let preset: VideoCompressPreset = (option == .compressHEVC) ? .hevc1080 : .compact720
            runVideoCompression(sourceURL: srcURL, preset: preset, deleteSourceAfter: deleteAfter)

        case .transcribeMedia:
            guard case .fileURLs(let urls, let deleteAfter) = payload, let srcURL = urls.first else {
                transition(to: .error("Нужен медиафайл"))
                return
            }
            runMediaTranscription(sourceURL: srcURL, deleteSourceAfter: deleteAfter)

        case .compressImageJPG:
            guard case .fileURLs(let urls, let deleteAfter) = payload, let srcURL = urls.first else {
                transition(to: .error("Нужен файл фото"))
                return
            }
            runImageJPEGCompression(sourceURL: srcURL, deleteSourceAfter: deleteAfter)

        case .ocrOnly:
            runImageOCROnly(payload: payload)

        case .bookEPUB, .bookPDF, .bookMOBI, .bookFB2, .bookAZW3, .bookTXT:
            break
        }
    }

    private func runBookConversion(sourceURLs: [URL], target: BookTargetFormat, deleteSourcesAfter: Bool) {
        let opID = beginOperation()
        activeBackgroundTask?.cancel()
        BookProcessController.shared.cancelActive()
        lastSavedItemID = nil
        lastExportedFileURL = nil
        processingProgress = 0.02
        sound.play(.start)

        // Filter to valid book files if a mixed batch was dropped
        let bookURLs = sourceURLs.filter { BookProcessor.detectFormat(for: $0) != nil }
        let candidates = bookURLs.isEmpty ? sourceURLs : bookURLs
        let totalCount = candidates.count
        transition(to: .thinking(totalCount > 1 ? "Книги -> \(target.title) (1/\(totalCount))…" : "Конвертация в \(target.title)…"))

        activeBackgroundTask = Task.detached(priority: .userInitiated) { [weak self] in
            defer {
                if deleteSourcesAfter {
                    for u in sourceURLs { try? FileManager.default.removeItem(at: u) }
                }
            }

            var results: [BookConvertResult] = []
            var skippedSameFormat = 0
            var firstError: Error? = nil

            for (idx, srcURL) in candidates.enumerated() {
                if Task.isCancelled { return }
                let fileIndex = idx

                let statusHandler: @Sendable (String) -> Void = { [weak self] msg in
                    Task { @MainActor [weak self] in
                        guard let self, self.activeOperationID == opID else { return }
                        let prefix = totalCount > 1 ? "(\(fileIndex + 1)/\(totalCount)) " : ""
                        self.transition(to: .thinking(prefix + msg))
                    }
                }
                let progressHandler: @Sendable (Double) -> Void = { [weak self] pct in
                    let overall = (Double(fileIndex) + pct) / Double(max(1, totalCount))
                    Task { @MainActor [weak self] in
                        guard let self, self.activeOperationID == opID else { return }
                        self.processingProgress = max(0.02, min(0.99, overall))
                    }
                }

                do {
                    let res = try await BookProcessor.convert(
                        sourceURL: srcURL,
                        to: target,
                        onStatus: statusHandler,
                        onProgress: progressHandler
                    )
                    results.append(res)
                } catch BookProcessorError.cancelled {
                    return
                } catch BookProcessorError.sameFormat {
                    skippedSameFormat += 1
                    if firstError == nil { firstError = BookProcessorError.sameFormat(target.title) }
                } catch {
                    if firstError == nil { firstError = error }
                }
            }

            await MainActor.run { [weak self] in
                guard let self, self.activeOperationID == opID else { return }
                self.processingProgress = nil
                self.activeBackgroundTask = nil

                if results.isEmpty {
                    let msg = (firstError as? LocalizedError)?.errorDescription ?? firstError?.localizedDescription ?? "Ошибка конвертации"
                    self.transition(to: .error(msg))
                    return
                }

                let urls = results.map(\.outputURL)
                self.lastExportedFileURL = urls.first
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects(urls.map { $0 as NSURL })

                let summary: String
                if results.count == 1, let only = results.first {
                    summary = only.summaryText
                } else {
                    let totalBytes = results.reduce(Int64(0)) { $0 + $1.outputBytes }
                    let extra = skippedSameFormat > 0 ? " (пропущено \(skippedSameFormat))" : ""
                    summary = "\(results.count) шт. -> \(target.title) · \(BookProcessor.formatBytes(totalBytes))\(extra)"
                }

                self.lastTranscriptPreview = summary
                self.transition(to: .success(summary))
            }
        }
    }

    private func runVideoCompression(sourceURL: URL, preset: VideoCompressPreset, deleteSourceAfter: Bool = false) {
        let opID = beginOperation()
        activeBackgroundTask?.cancel()
        lastSavedItemID = nil
        lastExportedFileURL = nil
        processingProgress = 0.02
        sound.play(.start)
        transition(to: .thinking(preset == .hevc1080 ? "Сжатие HEVC…" : "Сжатие 720p…"))

        let progressHandler: @Sendable (Double) -> Void = { [weak self] pct in
            Task { @MainActor [weak self] in
                guard let self, self.activeOperationID == opID else { return }
                self.processingProgress = pct
            }
        }

        activeBackgroundTask = Task.detached(priority: .userInitiated) { [weak self] in
            defer {
                if deleteSourceAfter { try? FileManager.default.removeItem(at: sourceURL) }
            }
            do {
                let res = try await MediaProcessor.compressVideo(sourceURL: sourceURL, preset: preset, onProgress: progressHandler)
                await MainActor.run { [weak self] in
                    guard let self, self.activeOperationID == opID else { return }
                    self.processingProgress = nil
                    self.activeBackgroundTask = nil
                    self.lastExportedFileURL = res.outputURL
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects([res.outputURL as NSURL])
                    let summary = res.summaryText
                    self.lastTranscriptPreview = summary
                    self.transition(to: .success(summary))
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self, self.activeOperationID == opID else { return }
                    self.processingProgress = nil
                    self.activeBackgroundTask = nil
                    self.transition(to: .error(error.localizedDescription))
                }
            }
        }
    }

    private func runMediaTranscription(sourceURL: URL, deleteSourceAfter: Bool = false) {
        let opID = beginOperation()
        lastSavedItemID = nil
        lastExportedFileURL = nil
        processingProgress = nil
        sound.play(.start)
        let mediaWorker = workerForDictation()
        let hotwords = mediaWorker.backend.supportsHotwords ? VoiceCommandRouter.contextualVocabulary() : nil
        mediaWorker.prewarmAsync()
        transition(to: .thinking("Извлекаю речь…"))

        let provenance: Provenance = isOnline ? .cloud : .local
        let engineRef = self.engine
        let ttl = parakeetIdleTTL

        Task { [weak self] in
            defer {
                if deleteSourceAfter { try? FileManager.default.removeItem(at: sourceURL) }
            }
            guard let self else { return }
            do {
                let wavURL = try await MediaProcessor.extractAudioTo16kWav(from: sourceURL)
                defer { try? FileManager.default.removeItem(at: wavURL) }
                guard self.activeOperationID == opID else { return }

                self.transition(to: .thinking("Расшифровка…"))
                let res = try await mediaWorker.transcribe(wavURL: wavURL, hotwords: hotwords)
                guard self.activeOperationID == opID else { return }

                let text = res.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else {
                    self.transition(to: .error("Речь не найдена"))
                    return
                }

                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                if ttl == 0 { mediaWorker.terminateNow() }

                self.lastTranscriptPreview = text
                self.transition(to: .success(text))

                let stem = sourceURL.deletingPathExtension().lastPathComponent
                Task.detached(priority: .utility) { [weak self] in
                    if let saved = try? engineRef.captureText(text, kind: .voice, title: stem, provenance: provenance) {
                        await MainActor.run { [weak self] in
                            self?.selectedHitID = saved.id
                            self?.refreshResults()
                        }
                    }
                }
            } catch {
                guard self.activeOperationID == opID else { return }
                self.transition(to: .error(error.localizedDescription))
            }
        }
    }

    private func runImageJPEGCompression(sourceURL: URL, deleteSourceAfter: Bool = false) {
        let opID = beginOperation()
        lastSavedItemID = nil
        lastExportedFileURL = nil
        transition(to: .thinking("Сжатие JPG…"))

        Task.detached(priority: .userInitiated) { [weak self] in
            defer {
                if deleteSourceAfter { try? FileManager.default.removeItem(at: sourceURL) }
            }
            do {
                let res = try MediaProcessor.compressImageToJPEG(sourceURL: sourceURL)
                await MainActor.run { [weak self] in
                    guard let self, self.activeOperationID == opID else { return }
                    self.lastExportedFileURL = res.outputURL
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects([res.outputURL as NSURL])
                    self.lastTranscriptPreview = res.summaryText
                    self.transition(to: .success(res.summaryText))
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self, self.activeOperationID == opID else { return }
                    self.transition(to: .error(error.localizedDescription))
                }
            }
        }
    }

    private func runImageOCROnly(payload: DropPayload) {
        let opID = beginOperation()
        lastSavedItemID = nil
        lastExportedFileURL = nil
        transition(to: .thinking("Распознаю текст…"))

        Task.detached(priority: .userInitiated) { [weak self] in
            let text: String
            switch payload {
            case .fileURLs(let urls, _):
                if let url = urls.first {
                    text = VisionPipeline.analyzeSavedImage(at: url).ocrText
                } else {
                    text = ""
                }
            case .imageData(let data, _):
                if let src = CGImageSourceCreateWithData(data as CFData, nil),
                   let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                    text = VisionPipeline.runOCR(cgImage: cg)
                } else {
                    text = ""
                }
            default:
                text = ""
            }
            await MainActor.run { [weak self] in
                guard let self, self.activeOperationID == opID else { return }
                let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if clean.isEmpty {
                    self.transition(to: .error("Текст не найден"))
                } else {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(clean, forType: .string)
                    self.lastTranscriptPreview = clean
                    self.transition(to: .success(clean))
                }
            }
        }
    }

    public func captureFromClipboard() {
        guard let payload = PasteboardPayloadExtractor.extract(from: NSPasteboard.general, allowPlainText: true) else {
            transition(to: .error("Буфер пуст"))
            return
        }
        handleDropPayload(payload)
    }

    public func handleDroppedURLs(_ urls: [URL]) {
        guard !urls.isEmpty else {
            transition(to: .idle)
            return
        }
        handleDropPayload(.fileURLs(urls, deleteAfterImport: false))
    }

    /// 2-stage instant ingestion:
    /// - Stage 1 (~15-40ms): downscale + HEIC save + Markdown/SQLite insert -> IMMEDIATE pearl confirmation!
    /// - Stage 2 (background): Apple Vision OCR (`automaticallyDetectsLanguage`) + scene tags -> silent in-place update!
    public func handleDropPayload(_ payload: DropPayload) {
        sound.play(.capture)
        isQuickCaptureOpen = false
        isDropTargetHovered = false
        let opID = beginOperation()
        lastTranscriptPreview = ""

        let isRemote: Bool
        if case .remoteImageURL = payload { isRemote = true } else { isRemote = false }
        transition(to: .thinking(isRemote ? "Загружаю…" : "Сохраняю…"))

        let provenance: Provenance = isOnline ? .cloud : .local
        let engineRef = self.engine
        let showPreview = self.showTranscriptPreview

        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                var savedItems: [VaultItem] = []
                var duplicateItems: [VaultItem] = []
                var pendingOCR: [(VaultItem, URL, String)] = []

                switch payload {
                case .fileURLs(let urls, let deleteAfter):
                    let imageExts: Set<String> = ["png", "jpg", "jpeg", "webp", "heic", "tiff", "gif", "bmp", "avif"]
                    for url in urls {
                        defer {
                            if deleteAfter { try? FileManager.default.removeItem(at: url) }
                        }
                        let ext = url.pathExtension.lowercased()
                        if imageExts.contains(ext) {
                            switch try engineRef.captureImageFast(from: url, provenance: provenance) {
                            case .saved(let item, let assetURL, let dims):
                                savedItems.append(item)
                                pendingOCR.append((item, assetURL, dims))
                            case .duplicate(let existing):
                                duplicateItems.append(existing)
                            }
                        } else if let bookFmt = BookProcessor.detectFormat(for: url) {
                            let extracted = try await BookProcessor.extractVaultText(from: url)
                            let title = BookProcessor.cleanBookStem(for: url)
                            let item = try engineRef.captureText(
                                extracted,
                                kind: .note,
                                title: title,
                                tags: ["book", bookFmt.rawValue],
                                provenance: provenance
                            )
                            savedItems.append(item)
                        } else if let text = try? String(contentsOf: url, encoding: .utf8), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            let item = try engineRef.captureText(text, kind: .note, title: url.deletingPathExtension().lastPathComponent, provenance: provenance)
                            savedItems.append(item)
                        } else if let rawData = try? Data(contentsOf: url), !rawData.isEmpty,
                                  let outcome = try? engineRef.captureImageDataFast(rawData, sourceHint: url.deletingPathExtension().lastPathComponent, provenance: provenance) {
                            switch outcome {
                            case .saved(let item, let assetURL, let dims):
                                savedItems.append(item)
                                pendingOCR.append((item, assetURL, dims))
                            case .duplicate(let existing):
                                duplicateItems.append(existing)
                            }
                        }
                    }
                    if savedItems.isEmpty && duplicateItems.isEmpty {
                        await MainActor.run { [weak self] in
                            guard let self, self.activeOperationID == opID else { return }
                            self.transition(to: .error("Неподдерживаемый файл"))
                        }
                        return
                    }

                case .imageData(let data, let hint):
                    switch try engineRef.captureImageDataFast(data, sourceHint: hint, provenance: provenance) {
                    case .saved(let item, let assetURL, let dims):
                        savedItems.append(item)
                        pendingOCR.append((item, assetURL, dims))
                    case .duplicate(let existing):
                        duplicateItems.append(existing)
                    }

                case .remoteImageURL(let remoteURL):
                    var req = URLRequest(url: remoteURL)
                    req.timeoutInterval = 10
                    req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", forHTTPHeaderField: "User-Agent")
                    if let (data, resp) = try? await URLSession.shared.data(for: req),
                       data.count <= 25 * 1024 * 1024,
                       let http = resp as? HTTPURLResponse,
                       (200..<300).contains(http.statusCode),
                       let outcome = try? engineRef.captureImageDataFast(
                           data,
                           sourceHint: remoteURL.deletingPathExtension().lastPathComponent.isEmpty ? "Из браузера" : remoteURL.deletingPathExtension().lastPathComponent,
                           note: nil,
                           tags: [remoteURL.host ?? "web"].filter { !$0.isEmpty },
                           provenance: provenance
                       ) {
                        switch outcome {
                        case .saved(let item, let assetURL, let dims):
                            savedItems.append(item)
                            pendingOCR.append((item, assetURL, dims))
                        case .duplicate(let existing):
                            duplicateItems.append(existing)
                        }
                    } else {
                        let item = try engineRef.captureText(remoteURL.absoluteString, kind: .note, title: remoteURL.host ?? remoteURL.absoluteString, tags: ["link"], provenance: provenance)
                        savedItems.append(item)
                    }

                case .plainText(let text):
                    let item = try engineRef.captureText(text, provenance: provenance)
                    savedItems.append(item)
                }

                // Pure duplicate -> do NOT save copy, highlight existing item and show "Уже в копилке"!
                if savedItems.isEmpty, let existing = duplicateItems.first {
                    let existingID = existing.id
                    await MainActor.run { [weak self] in
                        guard let self, self.activeOperationID == opID else { return }
                        self.selectedHitID = existingID
                        self.lastSavedItemID = nil
                        self.refreshResults()
                        self.lastTranscriptPreview = "Уже в копилке"
                        self.transition(to: .success("Уже в копилке"))
                    }
                    return
                }

                // Stage 1 complete -> IMMEDIATE feedback + Undo support!
                let bannerText: String
                if savedItems.count > 1 {
                    bannerText = duplicateItems.isEmpty
                        ? "Сохранено · \(savedItems.count) шт."
                        : "Сохранено · \(savedItems.count) (пропущено дублей: \(duplicateItems.count))"
                } else {
                    bannerText = "Сохранено · \(savedItems[0].title)"
                }
                let newestID = savedItems.last?.id
                let undoID = (savedItems.count == 1) ? savedItems[0].id : nil

                await MainActor.run { [weak self] in
                    guard let self, self.activeOperationID == opID else { return }
                    if let newestID { self.selectedHitID = newestID }
                    self.lastSavedItemID = undoID
                    self.refreshResults()
                    self.lastTranscriptPreview = showPreview ? bannerText : ""
                    self.transition(to: .success(bannerText))
                }

                // Stage 2: Silent background Vision OCR + scene tags (~40-150ms)
                if !pendingOCR.isEmpty {
                    let jobs = pendingOCR
                    Task.detached(priority: .utility) { [weak self] in
                        for (item, assetURL, dims) in jobs {
                            _ = try? engineRef.enrichImageItem(item, assetURL: assetURL, dimensions: dims)
                        }
                        await MainActor.run { [weak self] in
                            self?.refreshResults()
                        }
                    }
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self, self.activeOperationID == opID else { return }
                    self.transition(to: .error("Ошибка импорта"))
                }
            }
        }
    }

    public func assetURL(for item: VaultItem) -> URL? {
        guard let rel = item.assetRelativePath, !rel.isEmpty else { return nil }
        return assetURL(forRelativePath: rel)
    }

    public func assetURL(forRelativePath rel: String) -> URL? {
        guard !rel.isEmpty else { return nil }
        let url = engine.paths.vaultRoot.appendingPathComponent(rel)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: - State Machine

    private func beginOperation() -> UUID {
        let id = UUID()
        activeOperationID = id
        return id
    }

    public func transition(to next: IslandVisualState) {
        settleTask?.cancel()
        hideTask?.cancel()
        if state == .listening && next != .listening {
            cancelLiveCommandSession()
            if audio.isRecording {
                audio.cancelRecording()
            }
        }

        // In detached mode, returning to idle fades the current content out FIRST
        // so the user NEVER sees a ghostly grey idle dot flash during fade-out!
        if next == .idle && isDetached && !isQuickCaptureOpen {
            dismissDetachedOverlayCleanly()
            return
        }

        state = next
        stateStartedAt = Date()
        onToolbarSyncNeeded?()
        if next == .idle {
            lastTranscriptPreview = ""
            lastSavedItemID = nil
            lastExportedFileURL = nil
            processingProgress = nil
        }
        if next != .idle {
            presentOverlayCleanly(activate: next == .actionPicker)
        }

        switch next {
        case .success(let preview):
            sound.play(.save)
            let opID = activeOperationID
            let isQuickCommand = (lastExportedFileURL == nil && lastSavedItemID == nil && activeVoiceIntent == .command)
            let holdSeconds: Double = (lastExportedFileURL != nil) ? 4.2 : (isQuickCommand || preview.isEmpty ? 1.6 : 2.6)
            settleTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(holdSeconds))
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, self.activeOperationID == opID, case .success = self.state else { return }
                    self.transition(to: .idle)
                }
            }
        case .actionPicker:
            let opID = activeOperationID
            settleTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(12.0))
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, self.activeOperationID == opID, self.state == .actionPicker else { return }
                    self.cancelPendingDropAction()
                }
            }
        case .screenshotReflex:
            scheduleTransientDismiss(seconds: 2.6)
        case .agentNotify(let note):
            sound.play(note.level == .error ? .error : .save)
            let hold: Double = (note.level == .question || note.level == .error) ? 8.5 : 5.2
            scheduleTransientDismiss(seconds: hold)
        case .error:
            sound.play(.error)
            let opID = activeOperationID
            settleTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2.6))
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, self.activeOperationID == opID, case .error = self.state else { return }
                    self.transition(to: .idle)
                }
            }
        default:
            break
        }
    }

    /// Canonical entrance: mount hidden panel at opacity 0 first, then animate 0->1 on next runloop tick
    /// so SwiftUI NEVER pops on frame 1.
    private func presentOverlayCleanly(activate: Bool) {
        hideTask?.cancel()
        if !isDetached {
            panelMounted = true
            overlayVisible = true
            onOverlayStateChanged?(activate)
            return
        }
        if !panelMounted {
            overlayVisible = false
            panelMounted = true
            onOverlayStateChanged?(activate)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.panelMounted else { return }
                self.overlayVisible = true
            }
        } else {
            overlayVisible = true
            onOverlayStateChanged?(activate)
        }
    }

    /// Canonical exit: keep final visual content frozen while SwiftUI fades composited alpha to 0,
    /// then reset state to `.idle` & order panel out AFTER it is 100% invisible.
    private func dismissDetachedOverlayCleanly() {
        hideTask?.cancel()
        let opID = activeOperationID
        overlayVisible = false
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(210))
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.activeOperationID == opID, !self.overlayVisible else { return }
                self.panelMounted = false
                self.isQuickCaptureOpen = false
                self.quickInputText = ""
                self.state = .idle
                self.lastTranscriptPreview = ""
                self.lastSavedItemID = nil
                self.lastExportedFileURL = nil
                self.processingProgress = nil
                self.onOverlayStateChanged?(false)
            }
        }
    }

    // MARK: - Vault & MCP Utilities

    public func openVaultFolder() {
        NSWorkspace.shared.open(engine.paths.vaultRoot)
    }

    public func openHitInFinder(_ hit: SearchHit) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: hit.filePath)])
    }

    public func openHit(_ hit: SearchHit) {
        NSWorkspace.shared.open(URL(fileURLWithPath: hit.filePath))
    }

    public func reindexVault() {
        do {
            let count = try engine.reindex()
            refreshResults()
            sound.play(.save)
            showSettingsToast("Переиндексировано: \(count)")
        } catch {
            showSettingsToast("Ошибка индексации")
        }
    }

    public func copyMCPConfig() {
        let symlinkPath = MCPClientConfigurator.defaultSymlinkURL.path
        let mcpPath = FileManager.default.isExecutableFile(atPath: symlinkPath)
            ? symlinkPath
            : MCPClientConfigurator.resolveBundledMCPBinaryURL().path
        let snippet = """
        {
          "block": {
            "command": "\(mcpPath)",
            "args": ["--allow-write"]
          }
        }
        """
        PasteboardWriteTracker.writeString(snippet)
        sound.play(.save)
        showSettingsToast("Конфиг MCP скопирован")
    }

    public func refreshMCPStatusAsync(runHandshake: Bool = false) {
        let paths = engine.paths
        Task.detached(priority: .utility) { [weak self] in
            let status = MCPClientConfigurator.inspectStatus(runHandshake: runHandshake, vaultPaths: paths)
            await MainActor.run { [weak self] in
                self?.mcpStatus = status
            }
        }
    }

    public func connectAndVerifyMCPFromSettings() {
        let paths = engine.paths
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let status = try MCPClientConfigurator.configureAndVerifyAll(vaultPaths: paths)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.mcpStatus = status
                    if status.isFullyConnected {
                        self.sound.play(.save)
                        self.showSettingsToast("MCP подключен: Claude + Codex (\(status.toolCount) тулов)")
                    } else {
                        self.sound.play(.error)
                        self.showSettingsToast(status.errorDetail ?? "Проверьте сборку block-mcp")
                    }
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.sound.play(.error)
                    self.showSettingsToast("Ошибка настройки MCP: \(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: - Feature 1: Granola-Style Live Multi-Speaker Meetings & Floating Call Overlay

    public func setMeetingCompanionVisible(_ visible: Bool) {
        if isMeetingCompanionVisible != visible {
            isMeetingCompanionVisible = visible
        }
        onMeetingCompanionChanged?(visible)
    }

    public func toggleMeetingCompanionOverlay() {
        setMeetingCompanionVisible(!isMeetingCompanionVisible)
    }

    public func expandCompanionToFullMeetingsWorkspace() {
        setMeetingCompanionVisible(false)
        onOpenMainWindow?(.meetings)
    }

    public func startLiveMeeting(suggestedTitle: String? = nil, preferCompanionOverlay: Bool? = nil) {
        let mainWindowActive = NSApp.isActive && NSApp.windows.contains { $0.isVisible && $0.canBecomeMain }
        let useCompanion = preferCompanionOverlay ?? !mainWindowActive
        if useCompanion {
            setMeetingCompanionVisible(true)
        } else {
            onOpenMainWindow?(.meetings)
        }
        Task { [weak self] in
            guard let self else { return }
            let ok = await self.meetingSession.startMeeting(suggestedTitle: suggestedTitle)
            if ok {
                self.sound.play(.start)
                self.lastTranscriptPreview = "Идет запись встречи"
                self.transition(to: .success("Идет запись встречи"))
            } else {
                self.transition(to: .error(self.meetingSession.statusWarning.isEmpty ? "Не удалось начать встречу" : self.meetingSession.statusWarning))
            }
        }
    }

    public func stopLiveMeeting() {
        guard meetingSession.isRecording else { return }
        let immediateOK = meetingSession.stopMeeting()
        sound.play(.stop)

        if meetingSession.hasInFlightSegmentsForLastStoppedSession {
            let opID = beginOperation()
            transition(to: .thinking("Сохраняю хвост встречи…"))
            Task { @MainActor [weak self] in
                guard let self else { return }
                let finalOK = await self.meetingSession.finalizeStoppedMeetingAfterDrain(timeoutSeconds: 4.5)
                self.refreshResults()
                guard self.activeOperationID == opID else { return }
                if finalOK {
                    let title = self.meetingSession.currentDocument?.title ?? "Встреча"
                    self.lastTranscriptPreview = "Сохранено · \(title)"
                    self.transition(to: .success(self.lastTranscriptPreview))
                } else {
                    let err = self.meetingSession.statusWarning.isEmpty ? "Ошибка сохранения встречи" : self.meetingSession.statusWarning
                    self.transition(to: .error(err))
                }
            }
            return
        }

        refreshResults()
        if immediateOK {
            let title = meetingSession.currentDocument?.title ?? "Встреча"
            lastTranscriptPreview = "Сохранено · \(title)"
            transition(to: .success(lastTranscriptPreview))
        } else {
            let err = meetingSession.statusWarning.isEmpty ? "Ошибка сохранения встречи" : meetingSession.statusWarning
            transition(to: .error(err))
        }
    }

    public func stopLiveMeetingIfNeeded() {
        if meetingSession?.isRecording == true {
            meetingSession.stopMeeting()
        }
    }

    // MARK: - Feature 2: 2.5-Second Island Reflex on System Screenshot (`⌘⇧4` / `⌃⌘⇧4`)

    public func presentScreenshotReflex(source: CapturedScreenshotSource) {
        // Never interrupt an active voice command or file drop session
        guard state != .listening, state != .dropzone, state != .actionPicker else { return }
        if case .thinking = state { return }

        _ = beginOperation()
        transientCapsuleHovered = false
        transientBannerHovered = false
        pendingScreenshotSource = source
        transition(to: .screenshotReflex)
    }

    public func dismissScreenshotReflex() {
        pendingScreenshotSource = nil
        transientCapsuleHovered = false
        transientBannerHovered = false
        if state == .screenshotReflex {
            transition(to: .idle)
        }
    }

    public func setTransientCapsuleHovered(_ hovering: Bool) {
        transientCapsuleHovered = hovering
        updateTransientHoverTimer()
    }

    public func setTransientBannerHovered(_ hovering: Bool) {
        transientBannerHovered = hovering
        updateTransientHoverTimer()
    }

    private func updateTransientHoverTimer() {
        if isTransientOverlayHovered {
            settleTask?.cancel()
        } else {
            if state == .screenshotReflex {
                scheduleTransientDismiss(seconds: 0.9)
            } else if case .agentNotify = state {
                scheduleTransientDismiss(seconds: 1.4)
            }
        }
    }

    private func scheduleTransientDismiss(seconds: Double) {
        settleTask?.cancel()
        let opID = activeOperationID
        settleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.activeOperationID == opID, !self.isTransientOverlayHovered else { return }
                switch self.state {
                case .screenshotReflex:
                    self.pendingScreenshotSource = nil
                    self.transition(to: .idle)
                case .agentNotify:
                    self.transition(to: .idle)
                default:
                    break
                }
            }
        }
    }

    public func executeScreenshotQuickAction(_ action: ScreenshotQuickAction) {
        guard let src = pendingScreenshotSource else {
            transition(to: .idle)
            return
        }
        pendingScreenshotSource = nil
        transientCapsuleHovered = false
        transientBannerHovered = false
        let opID = beginOperation()
        sound.play(.capture)

        let label: String
        switch action {
        case .tableTSV: label = "Собираю таблицу…"
        case .redactPII: label = "Скрываю личное…"
        case .removeBackground: label = "Вырезаю объект…"
        case .copyOCRText: label = "Распознаю текст…"
        }
        transition(to: .thinking(label))

        Task.detached(priority: .userInitiated) { [weak self] in
            let cgImage: CGImage? = {
                switch src {
                case .file(let url):
                    if let direct = VisionScreenshotTools.loadCGImage(from: url) { return direct }
                    // Handle macOS Floating Thumbnail rename `.Screenshot ...` -> `Screenshot ...` mid-click
                    let name = url.lastPathComponent
                    if name.hasPrefix(".") {
                        let renamed = url.deletingLastPathComponent().appendingPathComponent(String(name.dropFirst()))
                        return VisionScreenshotTools.loadCGImage(from: renamed)
                    }
                    return nil
                case .imageData(let data):
                    return VisionScreenshotTools.loadCGImage(data: data)
                }
            }()

            guard let cg = cgImage else {
                await MainActor.run { [weak self] in
                    guard let self, self.activeOperationID == opID else { return }
                    self.transition(to: .error("Не удалось прочитать скриншот"))
                }
                return
            }

            switch action {
            case .tableTSV:
                let table = VisionScreenshotTools.extractTableTSV(from: cg)
                await MainActor.run { [weak self] in
                    guard let self, self.activeOperationID == opID else { return }
                    guard !table.isEmpty else {
                        self.transition(to: .error("Таблица или текст не найдены"))
                        return
                    }
                    PasteboardWriteTracker.writeString(table.tsv)
                    let msg = "Таблица \(table.rowCount)×\(table.columnCount) · в буфере (⌘V)"
                    self.lastTranscriptPreview = msg
                    self.transition(to: .success(msg))
                }

            case .redactPII:
                do {
                    let red = try VisionScreenshotTools.redactPII(in: cg)
                    let redHash = red.redactedCount > 0 ? VisionPipeline.computeVisualHash(cgImage: red.cgImage) : ""
                    await MainActor.run { [weak self] in
                        guard let self, self.activeOperationID == opID else { return }
                        guard red.redactedCount > 0 else {
                            // Never overwrite clipboard or disk with an unredacted screenshot under a misleading success toast!
                            let msg = "Совпадений не найдено (оригинал не изменен)"
                            self.lastTranscriptPreview = msg
                            self.transition(to: .error(msg))
                            return
                        }
                        var updatedDiskFile = false
                        if case .file(let originalURL) = src {
                            // Register redacted visual hash FIRST so overwriting the Desktop screenshot file never self-retriggers the reflex!
                            self.screenshotMonitor?.registerKnownVisualHash(redHash)
                            let fm = FileManager.default
                            let targetFileURL: URL = {
                                if fm.fileExists(atPath: originalURL.path) { return originalURL }
                                let name = originalURL.lastPathComponent
                                if name.hasPrefix(".") {
                                    let unhidden = originalURL.deletingLastPathComponent().appendingPathComponent(String(name.dropFirst()))
                                    if fm.fileExists(atPath: unhidden.path) { return unhidden }
                                }
                                return originalURL
                            }()
                            if (try? red.pngData.write(to: targetFileURL, options: .atomic)) != nil {
                                updatedDiskFile = true
                            }
                        }
                        PasteboardWriteTracker.writePNGData(red.pngData)
                        let msg = updatedDiskFile
                            ? "Скрыто данных: \(red.redactedCount) · файл и буфер обновлены"
                            : "Скрыто данных: \(red.redactedCount) · скрин в буфере"
                        self.lastTranscriptPreview = msg
                        self.transition(to: .success(msg))
                    }
                } catch {
                    await MainActor.run { [weak self] in
                        guard let self, self.activeOperationID == opID else { return }
                        self.transition(to: .error("Ошибка обработки скриншота"))
                    }
                }

            case .removeBackground:
                let cutoutPNG = VisionScreenshotTools.extractForegroundCutoutPNG(from: cg)
                await MainActor.run { [weak self] in
                    guard let self, self.activeOperationID == opID else { return }
                    guard let png = cutoutPNG else {
                        self.transition(to: .error("Объект на переднем плане не найден"))
                        return
                    }
                    PasteboardWriteTracker.writePNGData(png)
                    let msg = "Без фона · PNG в буфере"
                    self.lastTranscriptPreview = msg
                    self.transition(to: .success(msg))
                }

            case .copyOCRText:
                let text = VisionScreenshotTools.extractCleanOCRText(from: cg)
                await MainActor.run { [weak self] in
                    guard let self, self.activeOperationID == opID else { return }
                    guard !text.isEmpty else {
                        self.transition(to: .error("Текст не найден"))
                        return
                    }
                    PasteboardWriteTracker.writeString(text)
                    self.lastTranscriptPreview = text
                    self.transition(to: .success(text))
                }
            }
        }
    }

    // MARK: - Feature 3: Bidirectional AI Agent Bridge (`block_notify` + Voice Bug Packets)

    private func checkIncomingAgentNotifications(hintID: String?) {
        let candidate: AgentNotification?
        if let hintID, !seenAgentNotificationIDs.contains(hintID),
           let direct = agentBridge.getNotification(id: hintID) {
            candidate = direct
        } else {
            let unread = agentBridge.listNotifications(limit: 10, unreadOnly: true)
            candidate = unread.first { !seenAgentNotificationIDs.contains($0.id) }
        }

        guard let note = candidate else { return }
        seenAgentNotificationIDs.insert(note.id)

        // Do not clobber active voice recording
        guard state != .listening else { return }
        _ = beginOperation()
        transientCapsuleHovered = false
        transientBannerHovered = false
        transition(to: .agentNotify(note))
    }

    public func activateAgentNotification(_ note: AgentNotification) {
        agentBridge.markNotificationRead(id: note.id)
        transientCapsuleHovered = false
        transientBannerHovered = false
        sound.play(.capture)
        transition(to: .idle)
        AgentWindowActivator.activate(notification: note)
    }

    /// Triggered by `⌃⌥B` or Command Bar `Записать голосовой баг-пакет`:
    /// snapshots the active external window + URL IMMEDIATELY, then listens for the user's GigaAM voice explanation.
    public func triggerBugReportHotkey(explicitTarget: TargetWindowSnapshot? = nil) {
        if isCommandBarOpen {
            closeCommandBar()
        }
        if state == .listening && activeVoiceIntent == .bugReport {
            finishVoiceCapture()
            return
        }

        let target = explicitTarget
            ?? WindowCaptureService.resolveFrontmostExternalWindow()
            ?? WindowCaptureService.resolveWindowUnderCursor(at: NSEvent.mouseLocation)
        cursorTargetAtVoiceStart = target
        if let target {
            preCapturedBugImageTask = Task.detached(priority: .userInitiated) {
                await WindowCaptureService.captureWindowImage(for: target)
            }
        } else {
            preCapturedBugImageTask = nil
        }

        pendingDropPayload = nil
        pendingActionOptions = []
        pendingScreenshotSource = nil
        cancelLiveCommandSession()
        isStartingVoice = true
        activeVoiceIntent = .bugReport
        lastTranscriptPreview = ""
        isQuickCaptureOpen = false
        audioBands = Array(repeating: 0, count: 12)
        audioLoudness = 0
        let opID = beginOperation()
        sound.play(.start)
        transition(to: .listening)
        Task { await requestPermissionAndStartVoice(opID: opID) }
    }

    private func finalizeBugReportCapture(
        transcript: String,
        targetWindow: TargetWindowSnapshot?,
        preCapturedImage: CGImage?,
        opID: UUID
    ) {
        let engineRef = self.engine
        let bridgeRef = self.agentBridge

        Task.detached(priority: .userInitiated) { [weak self] in
            var img = preCapturedImage
            if img == nil, let targetWindow {
                img = await WindowCaptureService.captureWindowImage(for: targetWindow)
            }

            do {
                let pkt = try BugReportCaptureService.captureBugPacket(
                    transcript: transcript,
                    targetWindow: targetWindow,
                    windowImage: img,
                    engine: engineRef,
                    bridge: bridgeRef
                )
                await MainActor.run { [weak self] in
                    guard let self, self.activeOperationID == opID else { return }
                    self.selectedHitID = pkt.vaultItemID
                    self.lastSavedItemID = pkt.vaultItemID
                    self.refreshResults()
                    let msg = "Баг-пакет #\(pkt.id.suffix(6).lowercased()) · в block-mcp"
                    self.lastTranscriptPreview = msg
                    self.transition(to: .success(msg))
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self, self.activeOperationID == opID else { return }
                    self.transition(to: .error("Ошибка сохранения баг-пакета"))
                }
            }
        }
    }

    // MARK: - Feature 4: Voice Over Screen / Cursor ("Зрение + Речь")

    public func executeScreenVoiceIntent(_ intent: ScreenVoiceIntent, targetSnapshot: TargetWindowSnapshot?) {
        let resolvedTarget = targetSnapshot ?? WindowCaptureService.resolveWindowUnderCursor(at: NSEvent.mouseLocation, allowFrontmostFallback: false)
        let opID = beginOperation()

        if case .bugReport(let explanation) = intent {
            let bugTarget = resolvedTarget ?? WindowCaptureService.resolveFrontmostExternalWindow()
            transition(to: .thinking("Упаковываю баг…"))
            finalizeBugReportCapture(transcript: explanation, targetWindow: bugTarget, preCapturedImage: nil, opID: opID)
            return
        }

        guard let target = resolvedTarget else {
            transition(to: .error("Окно под курсором не найдено"))
            return
        }

        let thinkingMsg: String
        switch intent {
        case .grabText: thinkingMsg = "Читаю окно…"
        case .grabTableTSV: thinkingMsg = "Собираю таблицу…"
        case .calculateSum: thinkingMsg = "Считаю числа…"
        case .redactPII: thinkingMsg = "Скрываю личное…"
        case .removeBackground: thinkingMsg = "Вырезаю объект…"
        case .rememberScreen: thinkingMsg = "Сохраняю экран…"
        case .bugReport: thinkingMsg = "Упаковываю баг…"
        }
        transition(to: .thinking(thinkingMsg))

        let engineRef = self.engine
        let provenance: Provenance = isOnline ? .cloud : .local

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let cg = await WindowCaptureService.captureWindowImage(for: target) else {
                await MainActor.run { [weak self] in
                    guard let self, self.activeOperationID == opID else { return }
                    self.transition(to: .error("Нужен доступ к записи экрана"))
                }
                return
            }

            switch intent {
            case .grabText:
                let ocr = VisionScreenshotTools.extractCleanOCRText(from: cg)
                await MainActor.run { [weak self] in
                    guard let self, self.activeOperationID == opID else { return }
                    guard !ocr.isEmpty else {
                        self.transition(to: .error("Текст в окне не найден"))
                        return
                    }
                    PasteboardWriteTracker.writeString(ocr)
                    let lines = ocr.components(separatedBy: "\n").count
                    let msg = "Текст (\(lines) стр.) · в буфере"
                    self.lastTranscriptPreview = msg
                    self.transition(to: .success(msg))
                }

            case .grabTableTSV:
                let table = VisionScreenshotTools.extractTableTSV(from: cg)
                await MainActor.run { [weak self] in
                    guard let self, self.activeOperationID == opID else { return }
                    guard !table.isEmpty else {
                        self.transition(to: .error("Таблица в окне не найдена"))
                        return
                    }
                    PasteboardWriteTracker.writeString(table.tsv)
                    let msg = "Таблица \(table.rowCount)×\(table.columnCount) · в буфере (⌘V)"
                    self.lastTranscriptPreview = msg
                    self.transition(to: .success(msg))
                }

            case .calculateSum:
                let summary = VisionScreenshotTools.extractAndSumNumbers(from: cg)
                await MainActor.run { [weak self] in
                    guard let self, self.activeOperationID == opID else { return }
                    guard let summary else {
                        self.transition(to: .error("Числа в окне не найдены"))
                        return
                    }
                    PasteboardWriteTracker.writeString(summary.copyValue)
                    let msg = "Сумма (\(summary.count) чис.): \(summary.formattedSum) · в буфере"
                    self.lastTranscriptPreview = msg
                    self.transition(to: .success(msg))
                }

            case .redactPII:
                if let red = try? VisionScreenshotTools.redactPII(in: cg) {
                    await MainActor.run { [weak self] in
                        guard let self, self.activeOperationID == opID else { return }
                        guard red.redactedCount > 0 else {
                            let msg = "Совпадений не найдено (оригинал не изменен)"
                            self.lastTranscriptPreview = msg
                            self.transition(to: .error(msg))
                            return
                        }
                        PasteboardWriteTracker.writePNGData(red.pngData)
                        let msg = "Скрыто: \(red.redactedCount) · скрин в буфере"
                        self.lastTranscriptPreview = msg
                        self.transition(to: .success(msg))
                    }
                } else {
                    await MainActor.run { [weak self] in
                        guard let self, self.activeOperationID == opID else { return }
                        self.transition(to: .error("Ошибка обработки"))
                    }
                }

            case .removeBackground:
                let png = VisionScreenshotTools.extractForegroundCutoutPNG(from: cg)
                await MainActor.run { [weak self] in
                    guard let self, self.activeOperationID == opID else { return }
                    guard let png else {
                        self.transition(to: .error("Объект не найден"))
                        return
                    }
                    PasteboardWriteTracker.writePNGData(png)
                    let msg = "Без фона · PNG в буфере"
                    self.lastTranscriptPreview = msg
                    self.transition(to: .success(msg))
                }

            case .rememberScreen:
                guard let pngData = VisionScreenshotTools.encodePNG(cg) else {
                    await MainActor.run { [weak self] in
                        guard let self, self.activeOperationID == opID else { return }
                        self.transition(to: .error("Ошибка сохранения экрана"))
                    }
                    return
                }
                let ocr = VisionScreenshotTools.extractCleanOCRText(from: cg)
                let cleanTitle = target.windowTitle.isEmpty ? target.appName : target.windowTitle
                var bodyParts = ["Окно: \(cleanTitle) (\(target.appName))"]
                if let u = target.activeURL, !u.isEmpty {
                    bodyParts.append("URL: \(u)")
                }
                var tags = ["screen", target.appName.lowercased().replacingOccurrences(of: " ", with: "-")]
                if !target.domain.isEmpty { tags.append(target.domain) }

                if let fast = try? VisionPipeline.saveImageFast(data: pngData, paths: engineRef.paths),
                   let saved = try? engineRef.store.saveCapture(
                       kind: .image,
                       title: cleanTitle,
                       body: bodyParts.joined(separator: "\n"),
                       tags: tags,
                       provenance: provenance,
                       assetRelativePath: fast.assetRelativePath,
                       imageHash: fast.imageHash,
                       ocrText: ocr.isEmpty ? nil : ocr
                   ) {
                    try? engineRef.index.upsert(saved)
                    await MainActor.run { [weak self] in
                        guard let self, self.activeOperationID == opID else { return }
                        self.selectedHitID = saved.id
                        self.lastSavedItemID = saved.id
                        self.refreshResults()
                        let msg = "Сохранено · \(cleanTitle)"
                        self.lastTranscriptPreview = msg
                        self.transition(to: .success(msg))
                    }
                } else {
                    await MainActor.run { [weak self] in
                        guard let self, self.activeOperationID == opID else { return }
                        self.transition(to: .error("Не удалось сохранить экран"))
                    }
                }

            case .bugReport:
                break
            }
        }
    }

    // MARK: - Feature 5: Window Scenes UI Helpers

    public func saveDraftWindowSceneFromSettings() {
        let name = WindowSceneManager.shared.newSceneDraftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            showSettingsToast("Введите название сцены")
            return
        }
        let res = WindowSceneManager.shared.saveCurrentScene(named: name)
        switch res {
        case .ok(let msg):
            WindowSceneManager.shared.newSceneDraftName = ""
            sound.play(.save)
            showSettingsToast(msg)
        case .error(let err):
            sound.play(.error)
            showSettingsToast(err)
        }
    }

    public func activateWindowSceneFromUI(_ scene: WindowScene) {
        Task { [weak self] in
            let res = await WindowSceneManager.shared.activateScene(scene)
            guard let self else { return }
            switch res {
            case .ok(let msg):
                self.sound.play(.save)
                self.showSettingsToast(msg)
            case .error(let err):
                self.sound.play(.error)
                self.showSettingsToast(err)
            }
        }
    }
}
