import AppKit
import ApplicationServices
import AudioToolbox
import CoreAudio
import Darwin
import Foundation
import IOKit.hidsystem

public enum VoiceTapBehavior: String, CaseIterable, Identifiable, Sendable {
    case commandThenDictation   // 1x = Mac Voice Command (default), 2x = Voice Note / Dictation
    case dictationThenCommand   // 1x = Voice Note / Dictation, 2x = Mac Voice Command
    case autoDetect             // 1x = Auto-detect Mac Command vs Dictation

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .commandThenDictation: return "1× Команда · 2× Запись"
        case .dictationThenCommand: return "1× Запись · 2× Команда"
        case .autoDetect: return "Авто"
        }
    }

    public var shortTitle: String {
        switch self {
        case .commandThenDictation: return "Команда / 2× Запись"
        case .dictationThenCommand: return "Запись / 2× Команда"
        case .autoDetect: return "Авто"
        }
    }
}

public enum ActiveVoiceIntent: Equatable, Sendable {
    case dictation
    case command
    case auto
    case bugReport
}

public enum ScreenVoiceIntent: Equatable, Sendable {
    case grabText
    case grabTableTSV
    case calculateSum
    case redactPII
    case removeBackground
    case rememberScreen
    case bugReport(explanation: String)
}

public enum VoiceCommandResult: Sendable {
    case executed(String)
    case openCommandBar(prefill: String)
    case openBlockWindow
    case startMeeting(title: String?)
    case stopMeeting
    case openMeetingsWindow
    case openMeetingOverlay
    case closeMeetingOverlay
    case screenVoiceAction(ScreenVoiceIntent)
    case notACommand
    case failed(String)
}

public enum PartialMatchTiming: Equatable, Sendable {
    /// Unambiguous leaf command: execute immediately after short stability debounce (150-220ms).
    case fastLeaf(debounceMs: Int)
    /// Open-ended or prefix-ambiguous command (numbers, FX, search, settings parent): wait ~520-600ms after last speech update.
    case openEnded(debounceMs: Int)
    /// Not a complete command yet.
    case none
}

/// 100% local, zero-latency (<1ms) macOS voice command router + pure native executors:
/// - CoreAudio/AudioToolbox for speaker volume, speaker mute, and hardware microphone mute (0 osascript)
/// - SkyLight `SLSSetAppearanceThemeLegacy` for instant dark/light mode (0 Automation TCC prompts)
/// - `SACLockScreenImmediate` for genuine immediate screen lock
/// - Native HID media & brightness keys, Accessibility AXUIElement window tiling, and instant NSWorkspace app activation
public enum VoiceCommandRouter {

    /// Builds contextual vocabulary hints for Apple's on-device `SFSpeechRecognizer(ru-RU)`
    /// so beam search strongly favors every installed Mac app and Russian voice command.
    public static func contextualVocabulary() -> [String] {
        var vocab: [String] = [
            "открой", "закрой", "запусти", "переключи", "включи", "выключи",
            "телега", "телегу", "телеграм", "слак", "асайд", "браузер", "сафари",
            "спотифай", "спотик", "зум", "яндекс", "телемост", "сонос", "хапп",
            "клод", "чатгпт", "антигравити", "файндер", "заметки", "календарь",
            "почта", "терминал", "битварден", "пароли", "тейлскейл", "амнезия", "впн",
            "потише", "погромче", "громкость", "выключи звук", "включи звук",
            "микрофон", "замьють", "размьють", "замьють микрофон", "размьють микрофон",
            "темная тема", "светлая тема", "смени тему", "переключи тему",
            "пауза", "следующий трек", "предыдущий трек", "дальше",
            "окно влево", "окно вправо", "на весь экран", "окно по центру", "сверни окно",
            "ярче", "темнее", "поярче", "потемнее",
            "скриншот", "сделай скрин", "заблокируй экран",
            "вайфай", "блютуз", "настройки", "настройки звука", "настройки экрана",
            "долларов", "рублей", "евро", "биткоин", "юаней", "дирхамов", "процентов",
            "найди в блоке", "открой блок", "погугли", "ютуб", "гитхаб",
            "встреча", "созвон", "транскрипт", "транскрипт поверх", "поверх звонка", "покажи транскрипт", "запиши встречу", "останови встречу",
            "забери текст", "таблицей", "посчитай сумму", "запомни экран", "замажь личное", "без фона",
            "баг", "багрепорт", "сохрани сцену", "режим кода", "сцена созвон"
        ]
        for entry in AppLauncherIndex.shared.allEntries() {
            vocab.append(entry.name)
            if entry.localizedName != entry.name {
                vocab.append(entry.localizedName)
            }
        }
        // Preserve order and deduplicate
        var seen = Set<String>()
        return vocab.filter { seen.insert($0.lowercased()).inserted }
    }

    /// Classifies a live streaming partial transcript so unambiguous leaf commands execute in ~160-200ms
    /// without waiting for a long silence timeout, while numeric/FX/search queries wait cleanly for trailing words.
    public static func classifyPartial(_ utterance: String) -> PartialMatchTiming {
        let norm = normalize(utterance)
        guard !norm.isEmpty else { return .none }
        let tokens = norm.split(separator: " ").map(String.init)
        let wordSet = Set(tokens)

        // 1) Microphone mute/unmute
        let mentionsMic = wordSet.contains("микрофон") || wordSet.contains("микро") || wordSet.contains("mic") || wordSet.contains("microphone")
        if mentionsMic {
            let anyAction: Set<String> = ["включи", "включить", "размьють", "размьют", "размуть", "анмьют", "верни", "unmute", "on", "enable", "замьють", "замьют", "замуть", "мьют", "мут", "заглуши", "выключи", "выключить", "выруби", "отключи", "mute", "off", "disable"]
            if !wordSet.isDisjoint(with: anyAction) {
                return .fastLeaf(debounceMs: 160)
            }
            return .openEnded(debounceMs: 520)
        }
        if matchesAny(norm, exact: ["замьють", "заглуши", "мьют", "mute", "размьють", "анмьют", "unmute"]) {
            return .fastLeaf(debounceMs: 220)
        }

        // 2) Speaker volume (numeric = wait for trailing digits; relative/mute = fast leaf)
        if wordSet.contains("громкость") || wordSet.contains("звук") || wordSet.contains("volume") {
            let withDigits = replaceRussianSpokenNumbers(norm)
            if withDigits.range(of: #"\b\d{1,3}\b"#, options: .regularExpression) != nil {
                return .openEnded(debounceMs: 520)
            }
        }
        if containsAny(norm, ["погромче", "громче", "еще громче", "прибавь звук", "увеличь звук", "звук на максимум", "volume up", "louder",
                              "потише", "тише", "еще тише", "убавь звук", "уменьши звук", "сделай тише", "volume down", "quieter",
                              "выключи звук", "выруби звук", "отключи звук", "убери звук", "без звука", "включи звук", "верни звук", "mute audio", "mute sound"]) {
            return .fastLeaf(debounceMs: 190)
        }

        // 3) Brightness
        if containsAny(norm, ["ярче", "поярче", "экран ярче", "яркость выше", "brightness up",
                              "темнее", "потемнее", "экран темнее", "яркость ниже", "brightness down"]) {
            return .fastLeaf(debounceMs: 200)
        }

        // 4) Appearance theme
        if containsAny(norm, ["темная тема", "темную тему", "темный режим", "dark mode",
                              "светлая тема", "светлую тему", "светлый режим", "light mode",
                              "выключи темную", "переключи тему", "смени тему", "поменяй тему", "toggle dark"]) {
            return .fastLeaf(debounceMs: 160)
        }

        // 5) Media
        if matchesAny(norm, exact: ["пауза", "стоп", "продолжи", "дальше музыка", "включи музыку", "выключи музыку", "поставь на паузу", "сними с паузы", "play", "pause", "play pause", "дальше", "следующий", "next", "скип", "пропусти", "назад", "предыдущий", "previous"]) ||
           containsAny(norm, ["поставь на паузу", "на паузу", "включи музыку", "останови музыку", "следующий трек", "следующую песню", "переключи трек", "next track", "предыдущий трек", "предыдущую песню", "previous track"]) {
            return .fastLeaf(debounceMs: 180)
        }

        // 6) Window tiling & hiding
        if extractWindowSnapAction(norm: norm, strictAutoMode: false) != nil ||
           containsAny(norm, ["сверни окно", "скрой окно", "спрячь окно", "hide window"]) ||
           matchesAny(norm, exact: ["сверни"]) {
            return .fastLeaf(debounceMs: 180)
        }

        // 7) Lock screen & screenshot
        if containsAny(norm, ["заблокируй экран", "заблокируй мак", "заблокируй комп", "локни мак", "локни экран", "lock screen", "lock mac",
                              "сделай скрин", "сделай скриншот", "снимок экрана", "take screenshot"]) ||
           matchesAny(norm, exact: ["скрин", "скриншот", "screenshot"]) {
            return .fastLeaf(debounceMs: 220)
        }

        // 7b) Voice Bug Report, Meeting Recording, Screen+Cursor ("Зрение + Речь"), and Window Scenes
        if extractBugReportExplanation(raw: utterance, norm: norm) != nil {
            return .openEnded(debounceMs: 680)
        }
        if extractMeetingVoiceIntent(norm: norm) != nil {
            if norm.hasPrefix("запиши встречу ") || norm.hasPrefix("начни встречу ") {
                return .openEnded(debounceMs: 560)
            }
            return .fastLeaf(debounceMs: 200)
        }
        if extractScreenVoiceIntent(norm: norm) != nil {
            return .fastLeaf(debounceMs: 200)
        }
        if extractSceneSaveName(norm: norm) != nil || extractSceneDeleteName(norm: norm) != nil {
            return .openEnded(debounceMs: 560)
        }
        if extractSceneActivateQuery(norm: norm) != nil {
            return .openEnded(debounceMs: 420)
        }

        // 8) Spoken FX / Math (open-ended because user may still say "... в евро" or "... минус 13 процентов")
        if trySpokenFXOrCalc(utterance, norm: norm) != nil {
            return .openEnded(debounceMs: 560)
        }

        // 9) Search in Block / Google (open-ended query)
        let openPrefixes = ["найди в блоке ", "поищи в блоке ", "найди в заметках ", "покажи записи про ", "найди ", "поищи ", "find ", "search ", "погугли ", "загугли ", "гугл "]
        if openPrefixes.contains(where: { norm.hasPrefix($0) && norm.count > $0.count }) {
            return .openEnded(debounceMs: 620)
        }

        // 10) Open Block / Command Bar / Quick Web
        if containsAny(norm, ["открой блок", "покажи блок", "открой копилку", "open block",
                              "командная строка", "открой поиск", "спотлайт", "рейкаст",
                              "открой ютуб", "открой youtube", "открой гитхаб", "открой github"]) {
            return .fastLeaf(debounceMs: 180)
        }

        // 11) Specific System Settings leaf panes vs root Settings (root waits in case user adds "звука"/"экрана")
        let leafSettings = ["вайфай", "вай фай", "wi fi", "wifi", "блютуз", "блютус", "bluetooth",
                            "настройки звука", "звук настройки", "sound settings",
                            "настройки экрана", "настройки дисплея", "монитор настройки", "display settings",
                            "настройки клавиатуры", "клавиатура настройки", "keyboard settings",
                            "приватность", "конфиденциальность", "privacy settings",
                            "настройки сети", "настройки впн", "network settings"]
        if containsAny(norm, leafSettings) {
            return .fastLeaf(debounceMs: 200)
        }
        if containsAny(norm, ["настройки мака", "системные настройки", "открой настройки", "system settings"]) {
            return .openEnded(debounceMs: 500)
        }

        // 12) Quit / Open Installed App (Quit requires strict exact/alias match, zero fuzzy kills!)
        let quitVerbs: Set<String> = ["закрой", "закрыть", "выруби", "вырубить", "заверши", "выключи", "прибей", "убей", "quit", "close", "kill"]
        if let targetRaw = extractTargetAroundVerb(tokens: tokens, verbs: quitVerbs) {
            let targetQuery = cleanAppTarget(targetRaw, allowFuzzy: false)
            if let appURL = resolveInstalledApp(for: targetQuery, allowFuzzy: false) {
                let stem = appURL.deletingPathExtension().lastPathComponent.lowercased()
                return hasLongerSiblingApp(prefix: stem) ? .openEnded(debounceMs: 480) : .fastLeaf(debounceMs: 200)
            }
        }

        let openVerbs: Set<String> = [
            "открой", "открыть", "запусти", "запустить", "включи", "вруби", "переключи", "переключись",
            "перейди", "покажи", "дай", "open", "launch", "switch", "start"
        ]
        if let targetRaw = extractTargetAroundVerb(tokens: tokens, verbs: openVerbs) {
            let targetQuery = cleanAppTarget(targetRaw)
            if let appURL = resolveInstalledApp(for: targetQuery) {
                let stem = appURL.deletingPathExtension().lastPathComponent.lowercased()
                return hasLongerSiblingApp(prefix: stem) ? .openEnded(debounceMs: 480) : .fastLeaf(debounceMs: 180)
            }
        }

        // Bare 1-3 word app nickname or acoustic alias ("телега", "слак", "till you go") -> slight debounce
        if tokens.count <= 3 {
            let targetQuery = cleanAppTarget(norm)
            if let appURL = resolveInstalledApp(for: targetQuery) {
                let stem = appURL.deletingPathExtension().lastPathComponent.lowercased()
                return hasLongerSiblingApp(prefix: stem) ? .openEnded(debounceMs: 480) : .fastLeaf(debounceMs: 240)
            }
        }

        return .none
    }

    private static func hasLongerSiblingApp(prefix: String) -> Bool {
        let entries = AppLauncherIndex.shared.allEntries()
        return entries.contains { $0.lowerName != prefix && $0.lowerName.hasPrefix(prefix) }
    }

    public static func routeAndExecute(
        utterance: String,
        strictAutoMode: Bool
    ) async -> VoiceCommandResult {
        let trimmed = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .notACommand }

        let norm = normalize(trimmed)
        guard !norm.isEmpty else { return .notACommand }

        let tokens = norm.split(separator: " ").map(String.init)
        let wordSet = Set(tokens)
        let wordCount = tokens.count

        // 0) Voice Bug Report ("баг: кнопка оплаты не нажимается..." - allowed to be any sentence length!)
        if let bugExplanation = extractBugReportExplanation(raw: trimmed, norm: norm) {
            return .screenVoiceAction(.bugReport(explanation: bugExplanation))
        }

        // In auto mode, reject long prose sentences so normal dictation never misfires
        if strictAutoMode && wordCount > 7 {
            return .notACommand
        }

        // 0b) Live Meeting Start / Stop / Open Transcript (Granola-style local meetings)
        if let mtgRes = extractMeetingVoiceIntent(norm: norm) {
            return mtgRes
        }

        // 0c) Screen + Cursor Voice Intelligence ("Зрение + Речь": забери текст / таблицей / посчитай сумму / запомни экран / замажь личное / без фона)
        if let screenIntent = extractScreenVoiceIntent(norm: norm) {
            return .screenVoiceAction(screenIntent)
        }

        // 1) Hardware Microphone Mute / Unmute (token-level matching so "microphone" NEVER matches "on")
        let mentionsMic = wordSet.contains("микрофон") || wordSet.contains("микро") || wordSet.contains("mic") || wordSet.contains("microphone")
        if mentionsMic {
            let unmuteTokens: Set<String> = ["включи", "включить", "размьють", "размьют", "размуть", "анмьют", "верни", "unmute", "on", "enable"]
            let muteTokens: Set<String> = ["замьють", "замьют", "замуть", "мьют", "мут", "заглуши", "выключи", "выключить", "выруби", "отключи", "mute", "off", "disable"]
            if !wordSet.isDisjoint(with: unmuteTokens) {
                let muted = setInputMicrophoneMute(mode: "unmute")
                return .executed(muted ? "Микрофон заглушен" : "Микрофон включен")
            }
            if !wordSet.isDisjoint(with: muteTokens) {
                let muted = setInputMicrophoneMute(mode: "mute")
                return .executed(muted ? "Микрофон заглушен" : "Микрофон включен")
            }
            if !strictAutoMode {
                let muted = setInputMicrophoneMute(mode: "toggle")
                return .executed(muted ? "Микрофон заглушен" : "Микрофон включен")
            }
        }

        if matchesAny(norm, exact: ["замьють", "заглуши", "мьют", "mute"]) {
            let muted = setInputMicrophoneMute(mode: "mute")
            return .executed(muted ? "Микрофон заглушен" : "Микрофон включен")
        }
        if matchesAny(norm, exact: ["размьють", "анмьют", "unmute"]) {
            let muted = setInputMicrophoneMute(mode: "unmute")
            return .executed(muted ? "Микрофон заглушен" : "Микрофон включен")
        }

        // 2) Speaker Volume & Mute (pure CoreAudio / AudioToolbox)
        if wordSet.contains("громкость") || wordSet.contains("звук") || wordSet.contains("volume") {
            let withDigits = replaceRussianSpokenNumbers(norm)
            if let rx = try? NSRegularExpression(pattern: #"\b(\d{1,3})\b"#) {
                let ns = withDigits as NSString
                if let m = rx.firstMatch(in: withDigits, range: NSRange(location: 0, length: ns.length)),
                   let targetPct = Int(ns.substring(with: m.range(at: 1))),
                   targetPct >= 0 && targetPct <= 100 {
                    if let actual = setOutputVolume(percent: targetPct) {
                        return .executed("Громкость \(actual)%")
                    }
                }
            }
        }
        if containsAny(norm, ["погромче", "громче", "прибавь звук", "увеличь звук", "звук на максимум", "volume up", "louder"]) {
            let delta: Float32 = norm.contains("максимум") ? 1.0 : 0.15
            if let pct = adjustOutputVolume(delta: delta) {
                return .executed("Громкость \(pct)%")
            }
            return .failed("Нет доступа к громкости")
        }
        if containsAny(norm, ["потише", "тише", "убавь звук", "уменьши звук", "сделай тише", "volume down", "quieter"]) {
            if let pct = adjustOutputVolume(delta: -0.15) {
                return .executed("Громкость \(pct)%")
            }
            return .failed("Нет доступа к громкости")
        }
        if containsAny(norm, ["выключи звук", "выруби звук", "отключи звук", "убери звук", "без звука", "включи звук", "верни звук", "mute audio", "mute sound"]) {
            if let muted = toggleOutputMute() {
                return .executed(muted ? "Звук выключен" : "Звук включен")
            }
            return .failed("Нет доступа к звуку")
        }

        // 3) Display Brightness (HID keys)
        if containsAny(norm, ["ярче", "поярче", "экран ярче", "яркость выше", "brightness up"]) {
            sendMediaKey(keyType: Int32(NX_KEYTYPE_BRIGHTNESS_UP))
            sendMediaKey(keyType: Int32(NX_KEYTYPE_BRIGHTNESS_UP))
            return .executed("Экран ярче")
        }
        if containsAny(norm, ["темнее", "потемнее", "экран темнее", "яркость ниже", "brightness down"]) {
            sendMediaKey(keyType: Int32(NX_KEYTYPE_BRIGHTNESS_DOWN))
            sendMediaKey(keyType: Int32(NX_KEYTYPE_BRIGHTNESS_DOWN))
            return .executed("Экран темнее")
        }

        // 4) Dark / Light Theme (SkyLight instant toggle, zero Automation TCC)
        if containsAny(norm, ["выключи темную", "светлая тема", "светлую тему", "светлый режим", "light mode"]) {
            if let isDark = setMacOSAppearance(mode: "light") {
                return .executed(isDark ? "Темная тема" : "Светлая тема")
            }
            return .failed("Не удалось сменить тему")
        }
        if containsAny(norm, ["темная тема", "темную тему", "темный режим", "dark mode"]) {
            if let isDark = setMacOSAppearance(mode: "dark") {
                return .executed(isDark ? "Темная тема" : "Светлая тема")
            }
            return .failed("Не удалось сменить тему")
        }
        if containsAny(norm, ["переключи тему", "смени тему", "поменяй тему", "toggle dark"]) {
            if let isDark = setMacOSAppearance(mode: "toggle") {
                return .executed(isDark ? "Темная тема" : "Светлая тема")
            }
            return .failed("Не удалось сменить тему")
        }

        // 5) Media Controls (Spotify / Music / YouTube)
        if matchesAny(norm, exact: ["пауза", "стоп", "продолжи", "дальше музыка", "включи музыку", "выключи музыку", "поставь на паузу", "сними с паузы", "play", "pause", "play pause"]) ||
           containsAny(norm, ["поставь на паузу", "на паузу", "включи музыку", "останови музыку"]) {
            sendMediaKey(keyType: Int32(NX_KEYTYPE_PLAY))
            return .executed("Пауза / Старт")
        }
        if containsAny(norm, ["следующий трек", "следующую песню", "переключи трек", "next track"]) ||
           (!strictAutoMode && matchesAny(norm, exact: ["дальше", "следующий", "next", "скип", "пропусти"])) {
            sendMediaKey(keyType: Int32(NX_KEYTYPE_NEXT))
            return .executed("Следующий трек")
        }
        if containsAny(norm, ["предыдущий трек", "предыдущую песню", "previous track"]) ||
           (!strictAutoMode && matchesAny(norm, exact: ["назад", "предыдущий", "previous"])) {
            sendMediaKey(keyType: Int32(NX_KEYTYPE_PREVIOUS))
            return .executed("Предыдущий трек")
        }

        // 6) Window Tiling & Hide (supports compound "<app> окно вправо" AND standalone tiling via WindowManager!)
        if let (snapAction, prefixAppHint) = extractWindowSnapAction(norm: norm, strictAutoMode: strictAutoMode) {
            if let appHint = prefixAppHint, !appHint.isEmpty {
                let cleanedApp = cleanAppTarget(appHint)
                if let appURL = resolveInstalledApp(for: cleanedApp) {
                    let appName = appURL.deletingPathExtension().lastPathComponent
                    await MainActor.run { openAndBringToFront(appURL: appURL) }
                    try? await Task.sleep(for: .milliseconds(160))
                    let snapRes = await MainActor.run { WindowManager.shared.perform(snapAction) }
                    switch snapRes {
                    case .ok(let label): return .executed("\(appName) · \(label)")
                    case .error(let msg): return .failed(msg)
                    }
                }
            }
            let snapRes = await MainActor.run { WindowManager.shared.perform(snapAction) }
            switch snapRes {
            case .ok(let label): return .executed(label)
            case .error(let msg): return .failed(msg)
            }
        }
        if containsAny(norm, ["сверни окно", "скрой окно", "спрячь окно", "hide window"]) ||
           (!strictAutoMode && matchesAny(norm, exact: ["сверни"])) {
            let hidden = await MainActor.run { hideFrontmostApp() }
            return hidden ? .executed("Окно скрыто") : .failed("Нечего скрывать")
        }

        // 7) Genuine Lock Screen & Screenshot (guard against negation like "не заблокируй экран"!)
        let hasNegation = wordSet.contains("не") || wordSet.contains("don") || wordSet.contains("dont") || wordSet.contains("not")
        if !hasNegation && matchesAny(norm, exact: ["заблокируй экран", "заблокируй мак", "заблокируй комп", "локни мак", "локни экран", "lock screen", "lock mac"]) {
            lockMacScreen()
            return .executed("Экран заблокирован")
        }
        if containsAny(norm, ["сделай скрин", "сделай скриншот", "снимок экрана", "take screenshot"]) ||
           (!strictAutoMode && matchesAny(norm, exact: ["скрин", "скриншот", "screenshot"])) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            proc.arguments = ["-i", "-c"]
            try? proc.run()
            return .executed("Выделите область скриншота")
        }

        // 8) Live Currency / Math by Voice
        if let calc = trySpokenFXOrCalc(trimmed, norm: norm) {
            await MainActor.run {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(calc.copyValue, forType: .string)
            }
            return .executed("\(calc.outputDisplay) · в буфере")
        }

        // 9) Search in Google / Quick Web Shortcuts
        for gPrefix in ["погугли ", "загугли ", "гугл "] {
            if norm.hasPrefix(gPrefix) {
                let q = String(norm.dropFirst(gPrefix.count)).trimmingCharacters(in: .whitespaces)
                if !q.isEmpty,
                   let encoded = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                   let url = URL(string: "https://www.google.com/search?q=\(encoded)") {
                    _ = await MainActor.run { NSWorkspace.shared.open(url) }
                    return .executed("Google · \(q)")
                }
            }
        }
        if containsAny(norm, ["открой ютуб", "открой youtube"]) {
            if let url = URL(string: "https://www.youtube.com") {
                _ = await MainActor.run { NSWorkspace.shared.open(url) }
            }
            return .executed("Открыто · YouTube")
        }
        if containsAny(norm, ["открой гитхаб", "открой github"]) {
            if let url = URL(string: "https://github.com") {
                _ = await MainActor.run { NSWorkspace.shared.open(url) }
            }
            return .executed("Открыто · GitHub")
        }

        // 10) Search inside Block Vault
        let searchPrefixes = ["найди в блоке ", "поищи в блоке ", "найди в заметках ", "покажи записи про ", "найди ", "поищи ", "find ", "search "]
        for prefix in searchPrefixes {
            if norm.hasPrefix(prefix) {
                let q = String(norm.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                if !q.isEmpty {
                    return .openCommandBar(prefill: q)
                }
            }
        }

        // 11) Open Block / Command Bar
        if containsAny(norm, ["открой блок", "покажи блок", "открой копилку", "open block"]) {
            return .openBlockWindow
        }
        if containsAny(norm, ["командная строка", "открой поиск", "спотлайт", "рейкаст"]) {
            return .openCommandBar(prefill: "")
        }

        // 11b) Window Scenes ("сохрани сцену Код", "режим кода", "сцена созвон", "удали сцену Код")
        if let saveSceneName = extractSceneSaveName(norm: norm) {
            let res = await MainActor.run { WindowSceneManager.shared.saveCurrentScene(named: saveSceneName) }
            switch res {
            case .ok(let msg): return .executed(msg)
            case .error(let err): return .failed(err)
            }
        }
        if let delSceneName = extractSceneDeleteName(norm: norm) {
            let deleted = await MainActor.run { WindowSceneManager.shared.deleteScene(matching: delSceneName) }
            return deleted ? .executed("Сцена «\(delSceneName)» удалена") : .failed("Сцена «\(delSceneName)» не найдена")
        }
        if let activateSceneQuery = extractSceneActivateQuery(norm: norm) {
            let matchedScene = await MainActor.run { WindowSceneManager.shared.findScene(matching: activateSceneQuery) }
            if let scene = matchedScene {
                let res = await WindowSceneManager.shared.activateScene(scene)
                switch res {
                case .ok(let msg): return .executed(msg)
                case .error(let err): return .failed(err)
                }
            } else {
                return .failed("Сцена «\(activateSceneQuery)» не найдена")
            }
        }

        // 12) macOS System Settings Panes
        let settingTriggers: [(keywords: [String], title: String, link: String)] = [
            (["вайфай", "вай фай", "wi fi", "wifi"], "Wi-Fi", "x-apple.systempreferences:com.apple.wifi-settings-extension"),
            (["блютуз", "блютус", "bluetooth"], "Bluetooth", "x-apple.systempreferences:com.apple.BluetoothSettings"),
            (["настройки звука", "звук настройки", "sound settings"], "Звук", "x-apple.systempreferences:com.apple.Sound-Settings.extension"),
            (["настройки экрана", "настройки дисплея", "монитор настройки", "display settings"], "Дисплеи", "x-apple.systempreferences:com.apple.Displays-Settings.extension"),
            (["настройки клавиатуры", "клавиатура настройки", "keyboard settings"], "Клавиатура", "x-apple.systempreferences:com.apple.Keyboard-Settings.extension"),
            (["приватность", "конфиденциальность", "privacy settings"], "Конфиденциальность", "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension"),
            (["настройки сети", "настройки впн", "network settings"], "Сеть", "x-apple.systempreferences:com.apple.Network-Settings.extension"),
            (["настройки мака", "системные настройки", "открой настройки", "system settings"], "Настройки macOS", "x-apple.systempreferences:")
        ]
        for s in settingTriggers {
            if containsAny(norm, s.keywords) {
                if let url = URL(string: s.link) {
                    _ = await MainActor.run { NSWorkspace.shared.open(url) }
                }
                return .executed(s.title)
            }
        }

        // 13) Quit Running Application (STRICT exact/alias only - NEVER fuzzy-kill an unrelated app!)
        let quitVerbs: Set<String> = ["закрой", "закрыть", "выруби", "вырубить", "заверши", "выключи", "прибей", "убей", "quit", "close", "kill"]
        if let targetRaw = extractTargetAroundVerb(tokens: tokens, verbs: quitVerbs) {
            let targetQuery = cleanAppTarget(targetRaw, allowFuzzy: false)
            if let appURL = resolveInstalledApp(for: targetQuery, allowFuzzy: false) {
                let appName = appURL.deletingPathExtension().lastPathComponent
                if appName.lowercased() == "finder" || appName.lowercased() == "block" {
                    return .failed("Нельзя закрыть \(appName)")
                }
                let ok = await MainActor.run { quitApp(named: appName) }
                return ok ? .executed("Закрыто · \(appName)") : .failed("\(appName) не запущено")
            }
        }

        // 14) Open / Switch to Installed Application (verb at start OR end + phonetic Cyrillic-to-Latin fallback)
        let openVerbs: Set<String> = [
            "открой", "открыть", "запусти", "запустить", "включи", "вруби", "переключи", "переключись",
            "перейди", "покажи", "дай", "open", "launch", "switch", "start"
        ]
        if let targetRaw = extractTargetAroundVerb(tokens: tokens, verbs: openVerbs) {
            let targetQuery = cleanAppTarget(targetRaw)
            if let appURL = resolveInstalledApp(for: targetQuery) {
                let appName = appURL.deletingPathExtension().lastPathComponent
                await MainActor.run { openAndBringToFront(appURL: appURL) }
                return .executed("Открыто · \(appName)")
            }
        }

        if !strictAutoMode && wordCount <= 3 {
            let targetQuery = cleanAppTarget(norm)
            if let appURL = resolveInstalledApp(for: targetQuery) {
                let appName = appURL.deletingPathExtension().lastPathComponent
                await MainActor.run { openAndBringToFront(appURL: appURL) }
                return .executed("Открыто · \(appName)")
            }
        }

        if !strictAutoMode {
            let preview = trimmed.count <= 34 ? trimmed : String(trimmed.prefix(32)) + "…"
            return .failed("Не понял: \(preview)")
        }

        return .notACommand
    }

    // MARK: - Text Normalization, Phonetic Russian->Latin App Matching & Spoken Numbers

    public static func extractBugReportExplanation(raw: String, norm: String) -> String? {
        let lowerRaw = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "\u{0451}", with: "е")
        let rawPrefixes = ["баг:", "баг -", "багрепорт:", "баг репорт:", "bug:", "bug report:"]
        for p in rawPrefixes where lowerRaw.hasPrefix(p) {
            let body = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).dropFirst(p.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            return body
        }

        let normPrefixes = ["баг репорт ", "багрепорт ", "запиши баг ", "сохрани баг ", "отправь баг ", "баг ", "bug report ", "record bug "]
        for p in normPrefixes where norm.hasPrefix(p) {
            return String(norm.dropFirst(p.count)).trimmingCharacters(in: .whitespaces)
        }
        if matchesAny(norm, exact: ["баг", "багрепорт", "баг репорт", "запиши баг", "bug report"]) {
            return ""
        }
        return nil
    }

    public static func extractMeetingVoiceIntent(norm: String) -> VoiceCommandResult? {
        let stopPhrases = [
            "останови встречу", "заверши встречу", "закончи встречу", "стоп встречи", "останови запись встречи",
            "останови звонок", "закончи звонок", "останови созвон", "заверши созвон", "stop meeting"
        ]
        if containsAny(norm, stopPhrases) {
            return .stopMeeting
        }

        let startPrefixes = [
            "запиши встречу ", "начни встречу ", "начни запись встречи ", "запиши созвон ", "запиши звонок "
        ]
        for p in startPrefixes where norm.hasPrefix(p) {
            let customTitle = String(norm.dropFirst(p.count)).trimmingCharacters(in: .whitespaces)
            return .startMeeting(title: customTitle.isEmpty ? nil : customTitle)
        }

        let startPhrases = [
            "начни встречу", "запиши встречу", "начни запись встречи", "запусти встречу", "новая встреча",
            "запиши звонок", "запиши созвон", "начни созвон", "транскрибируй встречу", "транскрибируй звонок", "start meeting"
        ]
        if containsAny(norm, startPhrases) {
            return .startMeeting(title: nil)
        }

        let hideOverlayPhrases = [
            "скрой транскрипт", "убери транскрипт", "закрой транскрипт", "скрой окно звонка"
        ]
        if containsAny(norm, hideOverlayPhrases) {
            return .closeMeetingOverlay
        }

        let overlayPhrases = [
            "транскрипт поверх", "поверх звонка", "поверх окон", "плавающий транскрипт",
            "компактный транскрипт", "мини транскрипт", "окно транскрипта",
            "покажи транскрипт", "живой транскрипт"
        ]
        if containsAny(norm, overlayPhrases) {
            return .openMeetingOverlay
        }

        let openPhrases = [
            "открой встречи", "открой встречу", "покажи встречу", "открой транскрипт"
        ]
        if containsAny(norm, openPhrases) {
            return .openMeetingsWindow
        }
        return nil
    }

    public static func extractScreenVoiceIntent(norm: String) -> ScreenVoiceIntent? {
        if matchesAny(norm, exact: ["таблицей", "в таблицу", "в эксель", "table"]) ||
           containsAny(norm, ["забери таблицу", "скопируй таблицу", "таблица с экрана", "таблицу с экрана", "распознай таблицу", "copy table"]) {
            return .grabTableTSV
        }
        if containsAny(norm, ["посчитай сумму", "сумма на экране", "посчитай числа", "сложи числа", "сколько тут всего", "посчитай итог", "сумму на экране", "sum numbers"]) {
            return .calculateSum
        }
        if containsAny(norm, ["забери текст", "скопируй текст", "текст с экрана", "текст под курсором", "прочитай экран", "распознай текст", "вытащи текст", "текст с окна", "grab text", "copy text"]) ||
           matchesAny(norm, exact: ["ocr", "распознай экран"]) {
            return .grabText
        }
        if containsAny(norm, ["запомни экран", "сохрани экран", "сохрани окно", "запомни окно", "сохрани слайд", "запомни слайд", "запомни это", "в копилку экран", "save screen", "remember screen"]) {
            return .rememberScreen
        }
        if containsAny(norm, ["замажь личное", "замазать личное", "скрой личное", "скрой ключи", "заблюрь личное", "заблюрь экран", "redact screen"]) {
            return .redactPII
        }
        if matchesAny(norm, exact: ["без фона", "убери фон", "вырежи фон", "вырежи объект"]) ||
           containsAny(norm, ["убери фон с", "вырежи без фона", "remove background"]) {
            return .removeBackground
        }
        return nil
    }

    public static func extractSceneSaveName(norm: String) -> String? {
        let prefixes = [
            "сохрани сцену ", "запомни сцену ", "создай сцену ", "запиши сцену ",
            "сохрани раскладку ", "запомни раскладку ", "save scene "
        ]
        for p in prefixes where norm.hasPrefix(p) {
            let name = String(norm.dropFirst(p.count)).trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { return capitalizedFirst(name) }
        }
        return nil
    }

    public static func extractSceneDeleteName(norm: String) -> String? {
        let prefixes = ["удали сцену ", "стереть сцену ", "delete scene "]
        for p in prefixes where norm.hasPrefix(p) {
            let name = String(norm.dropFirst(p.count)).trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { return name }
        }
        return nil
    }

    public static func extractSceneActivateQuery(norm: String) -> String? {
        // Avoid colliding with "темный режим" / "светлый режим"
        if norm.contains("темный режим") || norm.contains("светлый режим") { return nil }
        let prefixes = [
            "включи сцену ", "открой сцену ", "запусти сцену ", "восстанови сцену ",
            "сцена ", "включи режим ", "режим ", "раскладка ", "scene "
        ]
        for p in prefixes where norm.hasPrefix(p) {
            let name = String(norm.dropFirst(p.count)).trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { return name }
        }
        return nil
    }

    private static func capitalizedFirst(_ s: String) -> String {
        guard let first = s.first else { return s }
        return String(first).uppercased() + s.dropFirst()
    }

    public static func normalize(_ raw: String) -> String {
        var s = raw.lowercased()
            .replacingOccurrences(of: "\u{0451}", with: "е")
            .replacingOccurrences(of: "-ка", with: "")
        let allowed = CharacterSet.alphanumerics.union(.whitespaces).union(CharacterSet(charactersIn: "$€£₽%+-*/.,"))
        s = String(s.unicodeScalars.map { allowed.contains($0) ? Character($0) : " " })
        let trimPunct = CharacterSet(charactersIn: ".,!?;:")
        let leadingFillers: Set<String> = ["пожалуйста", "плиз", "please", "давай", "ну", "эй", "а", "так", "слушай", "короче", "быстро"]
        let trailingPoliteFillers: Set<String> = ["пожалуйста", "плиз", "please"]
        var words: [String] = s.split(whereSeparator: { $0.isWhitespace }).compactMap { sub in
            var tok = String(sub).trimmingCharacters(in: trimPunct)
            if tok.count > 1 && tok.contains("-") && tok.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) }) {
                tok = tok.replacingOccurrences(of: "-", with: "")
            }
            return tok.isEmpty ? nil : tok
        }
        while let first = words.first {
            if leadingFillers.contains(first) {
                words.removeFirst()
            } else if first == "блок" && words.count >= 2 {
                // Leading wake-word ("Блок, открой телегу" -> "открой телегу"), NEVER strips trailing "открой блок" / "сцену Блок"!
                words.removeFirst()
            } else {
                break
            }
        }
        while let last = words.last, trailingPoliteFillers.contains(last) && words.count >= 2 {
            words.removeLast()
        }
        return words.joined(separator: " ")
    }

    /// Extracts target phrase either AFTER a verb ("открой телегу") OR BEFORE a trailing verb ("телегу открой").
    private static func extractTargetAroundVerb(tokens: [String], verbs: Set<String>) -> String? {
        let stopWords: Set<String> = ["на", "в", "мне", "пожалуйста", "плиз", "приложение", "программу", "прогу", "app", "to"]
        for (idx, tok) in tokens.enumerated() where verbs.contains(tok) {
            let after = tokens.dropFirst(idx + 1).filter { !stopWords.contains($0) }
            if !after.isEmpty {
                return after.joined(separator: " ")
            }
            if idx > 0 {
                let before = tokens.prefix(idx).filter { !stopWords.contains($0) }
                if !before.isEmpty {
                    return before.joined(separator: " ")
                }
            }
        }
        return nil
    }

    private static func cleanAppTarget(_ raw: String, allowFuzzy: Bool = true) -> String {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let nicknameMap: [String: String] = [
            "телега": "telegram", "телегу": "telegram", "телеге": "telegram", "телегой": "telegram", "телег": "telegram",
            "телигу": "telegram", "телига": "telegram", "тилегу": "telegram", "тилега": "telegram",
            "телеграм": "telegram", "телеграмм": "telegram", "телеграма": "telegram", "телеграмма": "telegram",
            "телеграме": "telegram", "телеграмме": "telegram", "телеграмму": "telegram",
            "тг": "telegram", "tg": "telegram",
            "till you go": "telegram", "telega": "telegram", "telego": "telegram", "to lego": "telegram",
            "слак": "slack", "слаке": "slack", "слэк": "slack", "слэке": "slack", "слаг": "slack", "slag": "slack",
            "зум": "zoom.us", "зума": "zoom.us", "зуме": "zoom.us", "zoom": "zoom.us",
            "браузер": "aside", "браузере": "aside", "брауз": "aside", "browser": "aside",
            "асайд": "aside", "асайде": "aside", "асайт": "aside", "ассид": "aside", "асит": "aside", "a side": "aside", "as if": "aside",
            "сафари": "safari", "сафаре": "safari", "safari": "safari", "фаерфокс": "firefox", "файрфокс": "firefox", "лису": "firefox", "лиса": "firefox",
            "яндекс": "yandex", "яндекс браузер": "yandex", "телемост": "yandex.telemost", "яндекс телемост": "yandex.telemost",
            "спотифай": "spotify", "спотик": "spotify", "спотифи": "spotify", "музыку": "spotify", "музыка": "spotify",
            "заметки": "notes", "заметку": "notes", "календарь": "calendar", "почту": "mail", "почта": "mail",
            "файндер": "finder", "проводник": "finder",
            "терминал": "terminal", "консоль": "terminal",
            "настройки": "system settings", "настройку": "system settings",
            "пароли": "bitwarden", "битварден": "bitwarden", "битвард": "bitwarden",
            "впн": "tailscale", "тейлскейл": "tailscale", "амнезия": "amneziavpn", "амнезию": "amneziavpn",
            "клод": "claude", "клода": "claude", "клот": "claude", "клауд": "claude", "плот": "claude", "clod": "claude",
            "чатгпт": "chatgpt", "чат гпт": "chatgpt", "гпт": "chatgpt", "жпт": "chatgpt",
            "кодекс": "codex", "кодек": "codex", "кодакс": "codex", "кодес": "codex", "codex": "codex",
            "антигравити": "antigravity", "анти гравити": "antigravity", "антигравитация": "antigravity", "антиграв": "antigravity", "аги": "antigravity",
            "anti grave": "antigravity", "anti gravity": "antigravity",
            "сонос": "sonos", "колонка": "sonos", "колонки": "sonos",
            "экспресс": "express", "експресс": "express",
            "хапп": "happ", "хэпп": "happ",
            "обсбот": "obsbot_center", "камера": "obsbot_center", "вебка": "obsbot_center"
        ]
        if let direct = nicknameMap[q] { return direct }

        // Fuzzy nickname fallback (strict: distance <= 1 for 4-6 chars, <= 2 for >=7 chars; disabled for Quit!)
        if allowFuzzy && q.count >= 4 {
            let maxAllowed = q.count >= 7 ? 2 : 1
            var bestTarget: String? = nil
            var bestDist = maxAllowed + 1
            let phonQ = phoneticFold(q)
            for (nick, target) in nicknameMap where nick.count >= 4 && abs(nick.count - q.count) <= maxAllowed {
                let d = editDistance(phonQ, phoneticFold(nick))
                if d < bestDist {
                    bestDist = d
                    bestTarget = target
                }
            }
            if let bestTarget { return bestTarget }
        }
        return q
    }

    /// Folds Russian voiced/unvoiced consonant confusions (к/г, т/д, п/б, с/з, ф/в, о/а, и/е/ы)
    /// so acoustic near-misses like "слаг"->"слак", "асайт"->"асайд", "клот"->"клод" resolve reliably.
    private static func phoneticFold(_ s: String) -> String {
        let map: [Character: Character] = [
            "г": "к", "д": "т", "б": "п", "з": "с", "в": "ф",
            "о": "а", "ы": "и", "э": "е", "\u{0451}": "е",
            "c": "k", "g": "k", "d": "t", "b": "p", "z": "s", "v": "f", "y": "i"
        ]
        return String(s.lowercased().map { map[$0] ?? $0 })
    }

    public static func cyrillicToLatinPhonetic(_ s: String) -> String {
        let map: [Character: String] = [
            "а": "a", "б": "b", "в": "v", "г": "g", "д": "d", "е": "e", "ж": "zh", "з": "z",
            "и": "i", "й": "y", "к": "k", "л": "l", "м": "m", "н": "n", "о": "o", "п": "p",
            "р": "r", "с": "s", "т": "t", "у": "u", "ф": "f", "х": "h", "ц": "ts", "ч": "ch",
            "ш": "sh", "щ": "sh", "ъ": "", "ы": "i", "ь": "", "э": "e", "ю": "yu", "я": "ya"
        ]
        var out = ""
        out.reserveCapacity(s.count)
        for ch in s.lowercased() {
            if let rep = map[ch] {
                out.append(rep)
            } else {
                out.append(ch)
            }
        }
        return out
    }

    public static func resolveInstalledApp(for query: String, allowFuzzy: Bool = true) -> URL? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard q.count >= 3 else { return nil }

        // Reject noise / filler words so random misheard words NEVER launch unrelated apps (e.g. "Clear" -> Pearcleaner)
        let noiseWords: Set<String> = [
            "the", "and", "you", "for", "are", "but", "not", "all", "can", "had", "her", "was", "one",
            "our", "out", "has", "his", "how", "man", "new", "now", "old", "see", "two", "way", "who",
            "well", "yeah", "okay", "hey", "clear", "clean", "open", "close", "stop", "yes", "hello",
            "привет", "пока", "давай", "ладно", "хорошо", "спасибо", "просто", "ничего", "короче"
        ]
        if noiseWords.contains(q) { return nil }

        let entries = AppLauncherIndex.shared.allEntries()
        let stemmed = (q.count >= 5) ? String(q.dropLast(1)) : q
        let hasCyrillic = q.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
        let latFull = hasCyrillic ? cyrillicToLatinPhonetic(q) : q
        let latStem = hasCyrillic ? cyrillicToLatinPhonetic(stemmed) : stemmed

        // 1) Exact match on app name, localized name, or known alias (NEVER loose subsequence!)
        for entry in entries {
            let cleanName = entry.lowerName.replacingOccurrences(of: ".us", with: "")
            if entry.lowerName == q || cleanName == q || entry.lowerLocalized == q ||
               entry.lowerName == latFull || cleanName == latFull ||
               entry.aliases.contains(where: { $0.lowercased() == q }) {
                return entry.url
            }
        }

        // 2) Strong prefix match (>= 4 chars, word-boundary safe)
        if q.count >= 4 {
            for cand in [q, stemmed, latFull, latStem] where cand.count >= 4 {
                if let hit = entries.first(where: {
                    $0.lowerName.hasPrefix(cand) || $0.lowerLocalized.hasPrefix(cand)
                }) {
                    return hit.url
                }
            }
        }

        // 3) Tight phonetic edit-distance match on full app stem (disabled for destructive Quit commands!)
        if allowFuzzy && latFull.count >= 4 {
            var bestEntry: IndexedAppEntry? = nil
            var bestScore = Int.max
            for entry in entries {
                let target = entry.lowerName
                    .replacingOccurrences(of: ".us", with: "")
                    .replacingOccurrences(of: "_", with: " ")
                guard target.count >= 4 else { continue }
                let maxDist = target.count >= 7 ? 2 : 1
                let foldT = phoneticFold(target)
                for cand in [latFull, latStem] where abs(cand.count - target.count) <= maxDist {
                    let d = editDistance(phoneticFold(cand), foldT)
                    if d <= maxDist && d < bestScore {
                        bestScore = d
                        bestEntry = entry
                    }
                }
            }
            if let bestEntry { return bestEntry.url }
        }

        return nil
    }

    private static func editDistance(_ a: String, _ b: String) -> Int {
        let s = Array(a), t = Array(b)
        let n = s.count, m = t.count
        if n == 0 { return m }
        if m == 0 { return n }
        var prev = Array(0...m)
        var curr = Array(repeating: 0, count: m + 1)
        for i in 1...n {
            curr[0] = i
            for j in 1...m {
                let cost = (s[i - 1] == t[j - 1]) ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
            }
            swap(&prev, &curr)
        }
        return prev[m]
    }

    /// Converts common Russian spoken number words ("сто пятьдесят" -> "150", "пять тысяч" -> "5000") so voice FX & volume work naturally.
    public static func replaceRussianSpokenNumbers(_ text: String) -> String {
        let units: [String: Int] = [
            "ноль": 0, "один": 1, "одна": 1, "одну": 1, "два": 2, "две": 2, "три": 3, "четыре": 4,
            "пять": 5, "шесть": 6, "семь": 7, "восемь": 8, "девять": 9, "десять": 10,
            "одиннадцать": 11, "двенадцать": 12, "тринадцать": 13, "четырнадцать": 14, "пятнадцать": 15,
            "шестнадцать": 16, "семнадцать": 17, "восемнадцать": 18, "девятнадцать": 19,
            "двадцать": 20, "тридцать": 30, "сорок": 40, "пятьдесят": 50,
            "шестьдесят": 60, "семьдесят": 70, "восемьдесят": 80, "девяносто": 90,
            "сто": 100, "двести": 200, "триста": 300, "четыреста": 400, "пятьсот": 500,
            "шестьсот": 600, "семьсот": 700, "восемьсот": 800, "девятьсот": 900
        ]
        let mults: [String: Int] = [
            "тысяча": 1000, "тысячи": 1000, "тысяч": 1000, "тыщу": 1000, "тыщи": 1000,
            "миллион": 1_000_000, "миллиона": 1_000_000, "миллионов": 1_000_000
        ]

        let words = text.split(separator: " ").map(String.init)
        var out: [String] = []
        var acc = 0
        var group = 0
        var inNum = false

        func flushNum() {
            if inNum {
                out.append("\(acc + group)")
                acc = 0
                group = 0
                inNum = false
            }
        }

        for w in words {
            if w == "полтора" || w == "полторы" {
                flushNum()
                out.append("1.5")
            } else if let v = units[w] {
                group += v
                inNum = true
            } else if let m = mults[w] {
                let factor = (group == 0 && !inNum) ? 1 : max(1, group)
                acc += factor * m
                group = 0
                inNum = true
            } else {
                flushNum()
                out.append(w)
            }
        }
        flushNum()
        return out.joined(separator: " ")
    }

    private static func matchesAny(_ norm: String, exact: [String]) -> Bool {
        exact.contains(norm)
    }

    private static func containsAny(_ norm: String, _ phrases: [String]) -> Bool {
        phrases.contains(where: { norm.contains($0) })
    }

    // MARK: - Spoken FX / Math Parser

    private static func trySpokenFXOrCalc(_ raw: String, norm: String) -> InstantCalcResult? {
        if let direct = InstantCalculator.evaluate(raw) { return direct }

        var cleaned = replaceRussianSpokenNumbers(norm)
        let leadNoise = [
            "сколько будет", "сколько стоит", "сколько это", "переведи", "конвертируй",
            "посчитай", "скажи курс", "какой курс", "курс", "по курсу"
        ]
        for n in leadNoise {
            cleaned = cleaned.replacingOccurrences(of: n, with: " ")
        }
        // Spoken Russian math operators
        let opReplacements: [(String, String)] = [
            (" умножить на ", " * "), (" умножить ", " * "), (" на ", " "),
            (" разделить на ", " / "), (" поделить на ", " / "), (" делить на ", " / "),
            (" плюс ", " + "), (" минус ", " - "),
            (" процентов", "%"), (" процента", "%"), (" процент", "%")
        ]
        cleaned = " " + cleaned.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") + " "
        for (k, v) in opReplacements {
            if k == " на " { continue }
            cleaned = cleaned.replacingOccurrences(of: k, with: v)
        }
        cleaned = cleaned.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")

        if let res = InstantCalculator.evaluate(cleaned) { return res }

        let singleRates: [String: String] = [
            "доллара": "1 usd", "доллар": "1 usd", "бакса": "1 usd", "usd": "1 usd",
            "евро": "1 eur", "eur": "1 eur",
            "битка": "1 btc", "биткоина": "1 btc", "биткоин": "1 btc", "btc": "1 btc",
            "эфира": "1 eth", "эфир": "1 eth", "eth": "1 eth",
            "тона": "1 ton", "тон": "1 ton", "ton": "1 ton",
            "юаня": "1 cny", "юань": "1 cny", "дирхама": "1 aed", "фунта": "1 gbp", "лиры": "1 try"
        ]
        if let expr = singleRates[cleaned], let res = InstantCalculator.evaluate(expr) {
            return res
        }
        return nil
    }

    // MARK: - Pure Native CoreAudio / AudioToolbox Volume & Mute (Zero osascript)

    private static func defaultAudioDevice(input: Bool) -> AudioDeviceID? {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let st = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID)
        guard st == noErr, deviceID != kAudioObjectUnknown else { return nil }
        return deviceID
    }

    private static func setOutputVolume(percent: Int) -> Int? {
        guard let dev = defaultAudioDevice(input: false) else { return nil }
        var volAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var target = Float32(max(0, min(100, percent))) / 100.0
        let size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectSetPropertyData(dev, &volAddr, 0, nil, size, &target) == noErr else { return nil }
        return Int(round(target * 100))
    }

    private static func adjustOutputVolume(delta: Float32) -> Int? {
        guard let dev = defaultAudioDevice(input: false) else { return nil }
        var volAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var cur: Float32 = 0.5
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(dev, &volAddr, 0, nil, &size, &cur) == noErr else { return nil }

        var next = max(0.0, min(1.0, cur + delta))
        guard AudioObjectSetPropertyData(dev, &volAddr, 0, nil, size, &next) == noErr else { return nil }

        var muteAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var unmute: UInt32 = 0
        if AudioObjectHasProperty(dev, &muteAddr) {
            _ = AudioObjectSetPropertyData(dev, &muteAddr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &unmute)
        }
        return Int(round(next * 100))
    }

    private static func toggleOutputMute() -> Bool? {
        guard let dev = defaultAudioDevice(input: false) else { return nil }
        var muteAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(dev, &muteAddr) {
            var muted: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(dev, &muteAddr, 0, nil, &size, &muted) == noErr {
                var next: UInt32 = (muted == 0) ? 1 : 0
                if AudioObjectSetPropertyData(dev, &muteAddr, 0, nil, size, &next) == noErr {
                    return next != 0
                }
            }
        }
        var volAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var cur: Float32 = 0.5
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(dev, &volAddr, 0, nil, &size, &cur) == noErr else { return nil }
        let key = "block.out.prevVolume"
        if cur > 0.01 {
            UserDefaults.standard.set(Double(cur), forKey: key)
            var zero: Float32 = 0
            _ = AudioObjectSetPropertyData(dev, &volAddr, 0, nil, size, &zero)
            return true
        } else {
            let saved = Float32(UserDefaults.standard.double(forKey: key))
            var restore: Float32 = saved > 0.05 ? saved : 0.5
            _ = AudioObjectSetPropertyData(dev, &volAddr, 0, nil, size, &restore)
            return false
        }
    }

    /// Non-destructively checks if the default hardware input microphone is currently muted (or <= 1% volume).
    public static func isInputMicrophoneMuted() -> Bool {
        guard let dev = defaultAudioDevice(input: true) else { return false }
        var muteAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(dev, &muteAddr) {
            var cur: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(dev, &muteAddr, 0, nil, &size, &cur) == noErr, cur != 0 {
                return true
            }
        }
        var volAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var curVol: Float32 = 1.0
        var size = UInt32(MemoryLayout<Float32>.size)
        if AudioObjectGetPropertyData(dev, &volAddr, 0, nil, &size, &curVol) == noErr, curVol <= 0.01 {
            return true
        }
        return false
    }

    /// Checks if the default hardware input microphone is currently muted (or 0% volume),
    /// and unmutes it cleanly if so (prevents self-muting voice commands from permanently deafening Block).
    public static func unmuteInputMicrophoneIfMuted() -> Bool {
        guard let dev = defaultAudioDevice(input: true) else { return false }
        var muteAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var isSettable = DarwinBoolean(false)
        if AudioObjectHasProperty(dev, &muteAddr),
           AudioObjectIsPropertySettable(dev, &muteAddr, &isSettable) == noErr,
           isSettable.boolValue {
            var cur: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(dev, &muteAddr, 0, nil, &size, &cur) == noErr, cur != 0 {
                _ = setInputMicrophoneMute(mode: "unmute")
                return true
            }
        }
        var volAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var curVol: Float32 = 1.0
        var size = UInt32(MemoryLayout<Float32>.size)
        if AudioObjectGetPropertyData(dev, &volAddr, 0, nil, &size, &curVol) == noErr, curVol <= 0.01 {
            _ = setInputMicrophoneMute(mode: "unmute")
            return true
        }
        return false
    }

    private static func setInputMicrophoneMute(mode: String) -> Bool {
        guard let dev = defaultAudioDevice(input: true) else { return false }

        var muteAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var isSettable = DarwinBoolean(false)
        if AudioObjectHasProperty(dev, &muteAddr),
           AudioObjectIsPropertySettable(dev, &muteAddr, &isSettable) == noErr,
           isSettable.boolValue {
            var cur: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            _ = AudioObjectGetPropertyData(dev, &muteAddr, 0, nil, &size, &cur)
            var next: UInt32
            switch mode {
            case "mute": next = 1
            case "unmute": next = 0
            default: next = (cur == 0) ? 1 : 0
            }
            if AudioObjectSetPropertyData(dev, &muteAddr, 0, nil, size, &next) == noErr {
                return next != 0
            }
        }

        var volAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var curVol: Float32 = 0.7
        var size = UInt32(MemoryLayout<Float32>.size)
        _ = AudioObjectGetPropertyData(dev, &volAddr, 0, nil, &size, &curVol)
        let currentlyMuted = curVol <= 0.01

        let shouldMute: Bool
        switch mode {
        case "mute": shouldMute = true
        case "unmute": shouldMute = false
        default: shouldMute = !currentlyMuted
        }

        let prevKey = "block.mic.prevInputScalar"
        if shouldMute {
            if curVol > 0.05 { UserDefaults.standard.set(Double(curVol), forKey: prevKey) }
            var zero: Float32 = 0.0
            _ = AudioObjectSetPropertyData(dev, &volAddr, 0, nil, size, &zero)
            return true
        } else {
            let saved = Float32(UserDefaults.standard.double(forKey: prevKey))
            var restore: Float32 = (saved >= 0.15 && saved <= 1.0) ? saved : 0.75
            _ = AudioObjectSetPropertyData(dev, &volAddr, 0, nil, size, &restore)
            return false
        }
    }

    // MARK: - Instant Appearance Switch (SkyLight -> 0 TCC prompts)

    private static func setMacOSAppearance(mode: String) -> Bool? {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY) else {
            return nil
        }
        defer { dlclose(handle) }

        typealias GetFn = @convention(c) () -> Bool
        typealias SetFn = @convention(c) (Bool) -> Void
        guard let getSym = dlsym(handle, "SLSGetAppearanceThemeLegacy"),
              let setSym = dlsym(handle, "SLSSetAppearanceThemeLegacy") else {
            return nil
        }
        let getDark = unsafeBitCast(getSym, to: GetFn.self)
        let setDark = unsafeBitCast(setSym, to: SetFn.self)

        let cur = getDark()
        let next: Bool
        switch mode {
        case "dark": next = true
        case "light": next = false
        default: next = !cur
        }
        setDark(next)
        return next
    }

    // MARK: - Genuine Immediate Screen Lock (`SACLockScreenImmediate`)

    private static func lockMacScreen() {
        if let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY) {
            defer { dlclose(handle) }
            if let sym = dlsym(handle, "SACLockScreenImmediate") {
                typealias LockFn = @convention(c) () -> Void
                let fn = unsafeBitCast(sym, to: LockFn.self)
                fn()
                return
            }
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        proc.arguments = ["displaysleepnow"]
        try? proc.run()
    }

    // MARK: - App Activation, Media/Brightness Keys, Window Tiling & App Termination

    @MainActor
    private static func openAndBringToFront(appURL: URL) {
        let targetPath = appURL.resolvingSymlinksInPath().path
        if let running = NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleURL?.resolvingSymlinksInPath().path == targetPath
        }) {
            running.unhide()
            running.activate(options: [.activateAllWindows])
        }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        NSWorkspace.shared.openApplication(at: appURL, configuration: cfg)
    }

    @MainActor
    private static func hideFrontmostApp() -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.bundleIdentifier != Bundle.main.bundleIdentifier else {
            return false
        }
        return front.hide()
    }

    @MainActor
    private static func quitApp(named name: String) -> Bool {
        let targetLower = name.lowercased()
        var terminated = false
        for app in NSWorkspace.shared.runningApplications {
            let local = (app.localizedName ?? "").lowercased()
            let stem = app.bundleURL?.deletingPathExtension().lastPathComponent.lowercased() ?? ""
            if local == targetLower || stem == targetLower {
                app.terminate()
                terminated = true
            }
        }
        return terminated
    }

    private static func sendMediaKey(keyType: Int32) {
        func post(down: Bool) {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00)
            let data1 = Int((keyType << 16) | ((down ? 0xA : 0xB) << 8))
            if let ev = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1,
                data2: -1
            )?.cgEvent {
                ev.post(tap: .cghidEventTap)
            }
        }
        post(down: true)
        post(down: false)
    }

    private static func extractWindowSnapAction(norm: String, strictAutoMode: Bool) -> (WindowSnapAction, String?)? {
        let phraseTable: [(phrases: [String], action: WindowSnapAction)] = [
            (["окно налево", "окно влево", "влево половину", "налево экран", "window left", "tile left"], .left),
            (["окно направо", "окно вправо", "вправо половину", "направо экран", "window right", "tile right"], .right),
            (["окно наверх", "окно вверх", "вверх половину", "window top", "tile top"], .top),
            (["окно вниз", "вниз половину", "window bottom", "tile bottom"], .bottom),
            (["на весь экран", "разверни окно", "максимизируй", "maximize window", "full screen"], .maximize),
            (["окно по центру", "отцентрируй окно", "center window"], .center),
            (["верни окно", "верни размер", "восстанови окно", "restore window"], .restore),
            (["следующий экран", "на другой экран", "другой монитор", "next display"], .nextDisplay),
            (["предыдущий экран", "previous display"], .prevDisplay)
        ]
        for (phrases, action) in phraseTable {
            for p in phrases {
                if let range = norm.range(of: p) {
                    let prefix = String(norm[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                    let cleanPrefix = prefix
                        .replacingOccurrences(of: "открой ", with: "")
                        .trimmingCharacters(in: .whitespaces)
                    return (action, cleanPrefix.isEmpty ? nil : cleanPrefix)
                }
            }
        }
        if !strictAutoMode {
            let exactShort: [String: WindowSnapAction] = [
                "налево": .left, "влево": .left, "left": .left,
                "направо": .right, "вправо": .right, "right": .right,
                "наверх": .top, "вверх": .top, "top": .top,
                "вниз": .bottom, "bottom": .bottom,
                "разверни": .maximize, "максимум": .maximize, "maximize": .maximize,
                "центр": .center
            ]
            if let direct = exactShort[norm] {
                return (direct, nil)
            }
            // Compound "<app> влево / вправо / вверх / вниз" (e.g. "телега влево", "асайд вправо")
            let tokens = norm.split(separator: " ").map(String.init)
            if tokens.count == 2, let tail = tokens.last, let act = exactShort[tail] {
                return (act, tokens[0])
            }
        }
        return nil
    }
}
