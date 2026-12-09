import AppKit
import ApplicationServices
import Carbon
import CoreAudio
import Foundation
import IOKit
import IOKit.hid

public enum VoiceShortcutMode: String, Codable, Equatable, CaseIterable, Sendable {
    case optionSpace
    case optionV
    case fnSpace
    case doubleOption
    case custom
}

public struct ShortcutModifiers: OptionSet, Codable, Equatable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let command = ShortcutModifiers(rawValue: 1 << 0)
    public static let option  = ShortcutModifiers(rawValue: 1 << 1)
    public static let control = ShortcutModifiers(rawValue: 1 << 2)
    public static let shift   = ShortcutModifiers(rawValue: 1 << 3)
    public static let fn      = ShortcutModifiers(rawValue: 1 << 4)

    public init(nsFlags: NSEvent.ModifierFlags) {
        var m: ShortcutModifiers = []
        if nsFlags.contains(.command)  { m.insert(.command) }
        if nsFlags.contains(.option)   { m.insert(.option) }
        if nsFlags.contains(.control)  { m.insert(.control) }
        if nsFlags.contains(.shift)    { m.insert(.shift) }
        if nsFlags.contains(.function) { m.insert(.fn) }
        self = m
    }

    public var carbonFlags: UInt32 {
        var f: UInt32 = 0
        if contains(.command) { f |= UInt32(cmdKey) }
        if contains(.option)  { f |= UInt32(optionKey) }
        if contains(.control) { f |= UInt32(controlKey) }
        if contains(.shift)   { f |= UInt32(shiftKey) }
        return f
    }

    public var symbols: String {
        var s = ""
        if contains(.fn)      { s += "Fn " }
        if contains(.control) { s += "⌃" }
        if contains(.option)  { s += "⌥" }
        if contains(.shift)   { s += "⇧" }
        if contains(.command) { s += "⌘" }
        return s
    }
}

public struct VoiceShortcut: Codable, Equatable, Sendable {
    public var mode: VoiceShortcutMode
    public var customKeyCode: UInt16
    public var customModifiers: ShortcutModifiers

    public init(mode: VoiceShortcutMode, customKeyCode: UInt16 = 49, customModifiers: ShortcutModifiers = [.option]) {
        self.mode = mode
        self.customKeyCode = customKeyCode
        self.customModifiers = customModifiers
    }

    public static let optionSpace  = VoiceShortcut(mode: .optionSpace, customKeyCode: 49, customModifiers: [.option])
    public static let optionV      = VoiceShortcut(mode: .optionV, customKeyCode: 9, customModifiers: [.option])
    public static let fnSpace      = VoiceShortcut(mode: .fnSpace, customKeyCode: 49, customModifiers: [.fn])
    public static let doubleOption = VoiceShortcut(mode: .doubleOption, customKeyCode: 0, customModifiers: [.option])

    public var requiresAccessibility: Bool {
        switch mode {
        case .optionSpace, .optionV:
            return false
        case .fnSpace, .doubleOption:
            return true
        case .custom:
            return customModifiers.contains(.fn)
        }
    }

    public var usesFnKey: Bool {
        mode == .fnSpace || (mode == .custom && customModifiers.contains(.fn))
    }

    public var displayLabel: String {
        switch mode {
        case .optionSpace:  return "⌥ Space"
        case .optionV:      return "⌥ V"
        case .fnSpace:      return "Fn + Space"
        case .doubleOption: return "2× ⌥"
        case .custom:
            let mods = customModifiers.symbols
            let key = KeyCodeLabels.label(for: customKeyCode)
            return mods.isEmpty ? key : "\(mods) \(key)".replacingOccurrences(of: "  ", with: " ")
        }
    }
}

public enum KeyCodeLabels {
    public static func label(for keyCode: UInt16) -> String {
        switch Int(keyCode) {
        case kVK_Space: return "Space"
        case kVK_Return: return "Return"
        case kVK_Tab: return "Tab"
        case kVK_Escape: return "Esc"
        case kVK_Delete: return "⌫"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_ANSI_Grave: return "`"
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        default: return "Key\(keyCode)"
        }
    }
}

public struct DetectedKeyboard: Equatable, Sendable {
    public let name: String
    public let vendorID: Int
    public let isBuiltIn: Bool

    public var isApple: Bool { isBuiltIn || vendorID == 0x05AC }
}

public enum HardwareDiagnostics {
    public static func defaultInputDeviceName() -> String {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID)
        guard status == noErr, deviceID != kAudioObjectUnknown else { return "Не найден" }

        var nameCF: Unmanaged<CFString>?
        var nameSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var nameAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceNameCFString,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let nameStatus = AudioObjectGetPropertyData(deviceID, &nameAddr, 0, nil, &nameSize, &nameCF)
        if nameStatus == noErr, let cf = nameCF?.takeRetainedValue() {
            return cf as String
        }
        return "Системный микрофон"
    }

    public static func connectedKeyboards() -> [DetectedKeyboard] {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let match: [String: Any] = [
            kIOHIDDeviceUsagePageKey as String: kHIDPage_GenericDesktop,
            kIOHIDDeviceUsageKey as String: kHIDUsage_GD_Keyboard
        ]
        IOHIDManagerSetDeviceMatching(manager, match as CFDictionary)
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        defer { IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone)) }

        guard let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else { return [] }
        var seen = Set<String>()
        var result: [DetectedKeyboard] = []
        for dev in devices {
            let name = (IOHIDDeviceGetProperty(dev, kIOHIDProductKey as CFString) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !name.isEmpty, !seen.contains(name) else { continue }
            seen.insert(name)
            let vendor = (IOHIDDeviceGetProperty(dev, kIOHIDVendorIDKey as CFString) as? Int) ?? 0
            let builtIn = (IOHIDDeviceGetProperty(dev, kIOHIDBuiltInKey as CFString) as? Bool) ?? false
            result.append(DetectedKeyboard(name: name, vendorID: vendor, isBuiltIn: builtIn))
        }
        return result
    }

    public static func nonAppleExternalKeyboardName() -> String? {
        let kbs = connectedKeyboards()
        if kbs.contains(where: { $0.isApple }) { return nil }
        return kbs.first?.name
    }
}

public enum AutoPasteHelper {
    /// Pastes the current NSPasteboard string into whichever other app currently has focus.
    /// Never fires when Jarvis itself is active or Accessibility is not granted.
    @MainActor
    public static func pasteIntoFrontmostApp() {
        guard AXIsProcessTrusted(), !NSApp.isActive else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            guard !NSApp.isActive else { return }
            let src = CGEventSource(stateID: .hidSystemState)
            guard let down = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
                  let up = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false) else {
                return
            }
            down.flags = .maskCommand
            up.flags = .maskCommand
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
    }
}

/// Unified global hotkey engine:
/// - Carbon RegisterEventHotKey for zero-permission shortcuts (⌥Space, ⌥V, ⌥N, ⌥J, custom combos)
/// - CGEventTap (when Accessibility is granted) for Fn+Space, Double-Tap ⌥, and custom Fn shortcuts
@MainActor
public final class GlobalHotKeyManager {
    nonisolated(unsafe) private var voiceCarbonRef: EventHotKeyRef?
    nonisolated(unsafe) private var cmdSpaceCarbonRef: EventHotKeyRef?
    nonisolated(unsafe) private var staticCarbonRefs: [EventHotKeyRef?] = []
    nonisolated(unsafe) private var handlerRef: EventHandlerRef?

    private final class TapSharedState: @unchecked Sendable {
        let lock = NSLock()
        var voiceMode: VoiceShortcutMode = .optionSpace
        var alsoFn: Bool = true
        var customKey: UInt16 = 49
        var customMods: ShortcutModifiers = [.option]
        var suspended: Bool = false
        var continuousVoiceActive: Bool = false
        var swallowSpaceUntilUp: Bool = false
        var eventTap: CFMachPort?
        var runLoop: CFRunLoop?
        var optionWasDown = false
        var otherKeyDuringOption = false
        var lastOptionTapTime: CFTimeInterval = 0
    }

    private let tapState = TapSharedState()
    private var tapThread: Thread?
    private var tapIsActiveSwallowing: Bool = false
    private var voiceKeyIsDown: Bool = false
    private var lastVoiceKeyDownAt: CFTimeInterval = 0
    private var runLoopSource: CFRunLoopSource?
    nonisolated(unsafe) private var localMonitor: Any?
    private var axPollTimer: Timer?

    public var onVoiceToggle: () -> Void
    public var onQuickCapture: () -> Void
    public var onOpenMainWindow: () -> Void
    public var onCaptureClipboard: () -> Void
    public var onWindowSnap: ((WindowSnapAction) -> Void)?
    public var onBugReportHotkey: (() -> Void)?
    public var onMeetingOverlayHotkey: (() -> Void)?
    public var onAccessibilityChanged: ((Bool) -> Void)?

    public private(set) var voiceShortcut: VoiceShortcut = .optionSpace
    public private(set) var alsoListenFnSpace: Bool = true
    public private(set) var accessibilityGranted: Bool = false
    public private(set) var conflicts: [String] = []
    public var isSuspendedForRecording: Bool = false {
        didSet { syncTapSnapshot() }
    }
    public var isContinuousVoiceActive: Bool = false {
        didSet {
            tapState.lock.lock()
            let wasActive = tapState.continuousVoiceActive
            tapState.continuousVoiceActive = isContinuousVoiceActive
            if !isContinuousVoiceActive && wasActive &&
                CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_Space)) {
                // Keep swallowing Space auto-repeats until physical keyUp so exiting hold into Command Bar never leaks spaces
                tapState.swallowSpaceUntilUp = true
            }
            tapState.lock.unlock()
        }
    }

    public init(
        voiceShortcut: VoiceShortcut,
        alsoListenFnSpace: Bool,
        onVoiceToggle: @escaping () -> Void,
        onQuickCapture: @escaping () -> Void,
        onOpenMainWindow: @escaping () -> Void,
        onCaptureClipboard: @escaping () -> Void
    ) {
        self.voiceShortcut = voiceShortcut
        self.alsoListenFnSpace = alsoListenFnSpace
        self.onVoiceToggle = onVoiceToggle
        self.onQuickCapture = onQuickCapture
        self.onOpenMainWindow = onOpenMainWindow
        self.onCaptureClipboard = onCaptureClipboard

        installCarbonHandler()
        registerStaticCarbonHotKeys()
        applyVoiceShortcut(voiceShortcut, alsoListenFnSpace: alsoListenFnSpace)
        installLocalFnMonitor()
        _ = refreshAccessibilityAndTap()
    }

    deinit {
        if let ref = voiceCarbonRef { UnregisterEventHotKey(ref) }
        if let ref = cmdSpaceCarbonRef { UnregisterEventHotKey(ref) }
        for ref in staticCarbonRefs { if let ref { UnregisterEventHotKey(ref) } }
        if let handlerRef { RemoveEventHandler(handlerRef) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
    }

    private func installCarbonHandler() {
        var eventTypes = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        let callback: EventHandlerUPP = { _, event, userData in
            guard let userData, let event else { return noErr }
            let kind = GetEventKind(event)
            var hkID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hkID
            )
            if status == noErr {
                let mgr = Unmanaged<GlobalHotKeyManager>.fromOpaque(userData).takeUnretainedValue()
                let id = hkID.id
                MainActor.assumeIsolated {
                    guard !mgr.isSuspendedForRecording else { return }
                    if kind == UInt32(kEventHotKeyReleased) {
                        if id == 10 { mgr.voiceKeyIsDown = false }
                        return
                    }
                    switch id {
                    case 10:
                        // Ignore macOS key-repeat while holding ⌥+Space; guard against dropped release events via physical keyState/timeout
                        let now = CFAbsoluteTimeGetCurrent()
                        let physicallyHeld = CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(mgr.voiceShortcut.customKeyCode))
                        if mgr.voiceKeyIsDown && physicallyHeld && (now - mgr.lastVoiceKeyDownAt) < 1.5 {
                            return
                        }
                        mgr.voiceKeyIsDown = true
                        mgr.lastVoiceKeyDownAt = now
                        mgr.onVoiceToggle()
                    case 20: mgr.onQuickCapture()
                    case 30: mgr.onOpenMainWindow()
                    case 40: mgr.onCaptureClipboard()
                    case 50: mgr.onWindowSnap?(.left)
                    case 51: mgr.onWindowSnap?(.right)
                    case 52: mgr.onWindowSnap?(.top)
                    case 53: mgr.onWindowSnap?(.bottom)
                    case 54: mgr.onWindowSnap?(.maximize)
                    case 55: mgr.onWindowSnap?(.restore)
                    case 56: mgr.onWindowSnap?(.prevDisplay)
                    case 57: mgr.onWindowSnap?(.nextDisplay)
                    case 60: mgr.onBugReportHotkey?()
                    case 61: mgr.onMeetingOverlayHotkey?()
                    default: break
                    }
                }
            }
            return noErr
        }

        _ = InstallEventHandler(GetApplicationEventTarget(), callback, 2, &eventTypes, selfPtr, &handlerRef)
    }

    private func registerStaticCarbonHotKeys() {
        // ⌘Space = Block Command Bar (replaces Raycast & Spotlight by default!)
        if let ref = registerCarbon(id: 20, keyCode: UInt32(kVK_Space), modifiers: UInt32(cmdKey), label: "⌘Space") {
            staticCarbonRefs.append(ref)
        }
        if Self.isSpotlightCommandSpaceEnabled() && !conflicts.contains("⌘Space") {
            conflicts.append("⌘Space")
        }
        // ⌥J = Open/Focus Main Window
        if let ref = registerCarbon(id: 30, keyCode: UInt32(kVK_ANSI_J), modifiers: UInt32(optionKey), label: "⌥J") {
            staticCarbonRefs.append(ref)
        }
        // ⌥I = Capture Image / Clipboard immediately
        if let ref = registerCarbon(id: 40, keyCode: UInt32(kVK_ANSI_I), modifiers: UInt32(optionKey), label: "⌥I") {
            staticCarbonRefs.append(ref)
        }
        // ⌃⌥B = Voice + Active Window Bug Report Packet for AI Agents (block-mcp)
        if let ref = registerCarbon(id: 60, keyCode: UInt32(kVK_ANSI_B), modifiers: UInt32(controlKey | optionKey), label: "⌃⌥B") {
            staticCarbonRefs.append(ref)
        }
        // ⌃⌥M = Instant Show/Hide Floating Meeting Companion Overlay («Поверх звонка») without stopping recording
        if let ref = registerCarbon(id: 61, keyCode: UInt32(kVK_ANSI_M), modifiers: UInt32(controlKey | optionKey), label: "⌃⌥M") {
            staticCarbonRefs.append(ref)
        }

        // Rectangle / Raycast Window Management hotkeys (⌘⌥ + Arrows / Return / Delete, ⌃⌥⌘ + Left/Right)
        let cmdOpt = UInt32(cmdKey | optionKey)
        let ctrlCmdOpt = UInt32(controlKey | cmdKey | optionKey)
        let windowBindings: [(UInt32, Int, UInt32, String)] = [
            (50, kVK_LeftArrow, cmdOpt, "⌘⌥←"),
            (51, kVK_RightArrow, cmdOpt, "⌘⌥→"),
            (52, kVK_UpArrow, cmdOpt, "⌘⌥↑"),
            (53, kVK_DownArrow, cmdOpt, "⌘⌥↓"),
            (54, kVK_Return, cmdOpt, "⌘⌥↩"),
            (55, kVK_Delete, cmdOpt, "⌘⌥⌫"),
            (56, kVK_LeftArrow, ctrlCmdOpt, "⌃⌥⌘←"),
            (57, kVK_RightArrow, ctrlCmdOpt, "⌃⌥⌘→")
        ]
        for (id, key, mods, label) in windowBindings {
            if let ref = registerCarbon(id: id, keyCode: UInt32(key), modifiers: mods, label: label) {
                staticCarbonRefs.append(ref)
            }
        }
    }

    public func applyVoiceShortcut(_ shortcut: VoiceShortcut, alsoListenFnSpace: Bool) {
        self.voiceShortcut = shortcut
        self.alsoListenFnSpace = alsoListenFnSpace

        if let existing = voiceCarbonRef {
            UnregisterEventHotKey(existing)
            voiceCarbonRef = nil
        }
        let staticLabels: Set<String> = ["⌥J", "⌥I", "⌃⌥B", "⌃⌥M", "⌘Space", "⌘⌥←", "⌘⌥→", "⌘⌥↑", "⌘⌥↓", "⌘⌥↩", "⌘⌥⌫", "⌃⌥⌘←", "⌃⌥⌘→"]
        conflicts.removeAll { !staticLabels.contains($0) }

        switch shortcut.mode {
        case .optionSpace:
            voiceCarbonRef = registerCarbon(id: 10, keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey), label: "⌥Space")
        case .optionV:
            voiceCarbonRef = registerCarbon(id: 10, keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(optionKey), label: "⌥V")
        case .custom where !shortcut.customModifiers.contains(.fn):
            voiceCarbonRef = registerCarbon(
                id: 10,
                keyCode: UInt32(shortcut.customKeyCode),
                modifiers: shortcut.customModifiers.carbonFlags,
                label: shortcut.displayLabel
            )
        case .fnSpace, .doubleOption, .custom:
            // Handled via CGEventTap
            break
        }

        syncTapSnapshot()
        _ = refreshAccessibilityAndTap()
    }

    public func applyCommandBarShortcut(useCommandSpace: Bool) {
        if let existing = cmdSpaceCarbonRef {
            UnregisterEventHotKey(existing)
            cmdSpaceCarbonRef = nil
        }
        conflicts.removeAll { $0 == "⌘Space" }
        guard useCommandSpace else { return }
        cmdSpaceCarbonRef = registerCarbon(id: 20, keyCode: UInt32(kVK_Space), modifiers: UInt32(cmdKey), label: "⌘Space")
        if Self.isSpotlightCommandSpaceEnabled() && !conflicts.contains("⌘Space") {
            conflicts.append("⌘Space")
        }
    }

    /// Reads macOS `com.apple.symbolichotkeys` key 64 ("Show Spotlight search") so Settings accurately warns when Spotlight owns ⌘Space.
    private static func isSpotlightCommandSpaceEnabled() -> Bool {
        let plistPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/com.apple.symbolichotkeys.plist").path
        guard let dict = NSDictionary(contentsOfFile: plistPath) as? [String: Any],
              let hotkeys = dict["AppleSymbolicHotKeys"] as? [String: Any],
              let spotlight = hotkeys["64"] as? [String: Any],
              let enabled = spotlight["enabled"] as? Bool else {
            return false
        }
        return enabled
    }

    private func registerCarbon(id: UInt32, keyCode: UInt32, modifiers: UInt32, label: String) -> EventHotKeyRef? {
        var ref: EventHotKeyRef?
        let hkID = EventHotKeyID(signature: OSType(0x4A525653), id: id)
        let status = RegisterEventHotKey(keyCode, modifiers, hkID, GetApplicationEventTarget(), 0, &ref)
        if status != noErr {
            conflicts.append(label)
            return nil
        }
        return ref
    }

    private func installLocalFnMonitor() {
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, !self.isSuspendedForRecording else { return event }
            if !self.accessibilityGranted &&
               (self.voiceShortcut.mode == .fnSpace || self.alsoListenFnSpace) &&
               event.keyCode == 49 &&
               !event.isARepeat &&
               event.modifierFlags.contains(.function) &&
               !event.modifierFlags.contains(.command) &&
               !event.modifierFlags.contains(.control) &&
               !event.modifierFlags.contains(.option) {
                self.onVoiceToggle()
                return nil
            }
            return event
        }
    }

    @discardableResult
    public func refreshAccessibilityAndTap() -> Bool {
        let trusted = AXIsProcessTrusted()
        let changed = (trusted != accessibilityGranted)
        accessibilityGranted = trusted

        if trusted {
            let hasTap: Bool = {
                tapState.lock.lock()
                defer { tapState.lock.unlock() }
                return tapState.eventTap != nil
            }()
            if !hasTap {
                installEventTap()
            }
            axPollTimer?.invalidate()
            axPollTimer = nil
        }

        if changed {
            onAccessibilityChanged?(trusted)
        }
        return trusted
    }

    public func promptAccessibilityAndWatch() {
        let promptKey = "AXTrustedCheckOptionPrompt" as CFString
        let opts = [promptKey: kCFBooleanTrue!] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)

        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }

        axPollTimer?.invalidate()
        axPollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                _ = self?.refreshAccessibilityAndTap()
            }
        }
    }

    private func syncTapSnapshot() {
        tapState.lock.lock()
        tapState.voiceMode = voiceShortcut.mode
        tapState.alsoFn = alsoListenFnSpace
        tapState.customKey = voiceShortcut.customKeyCode
        tapState.customMods = voiceShortcut.customModifiers
        tapState.suspended = isSuspendedForRecording
        let hasTap = tapState.eventTap != nil
        tapState.lock.unlock()

        let wantsSwallow = (voiceShortcut.mode == .optionSpace || voiceShortcut.mode == .fnSpace || alsoListenFnSpace || (voiceShortcut.mode == .custom && voiceShortcut.usesFnKey))
        if hasTap && wantsSwallow != tapIsActiveSwallowing {
            teardownEventTap()
            if accessibilityGranted { installEventTap() }
        }
    }

    private func teardownEventTap() {
        tapState.lock.lock()
        let tap = tapState.eventTap
        let rl = tapState.runLoop
        tapState.eventTap = nil
        tapState.runLoop = nil
        tapState.lock.unlock()

        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let rl {
            CFRunLoopStop(rl)
        }
        runLoopSource = nil
        tapThread = nil
    }

    private final class TapStartBox: @unchecked Sendable {
        let tap: CFMachPort
        let source: CFRunLoopSource?
        let state: TapSharedState
        init(tap: CFMachPort, source: CFRunLoopSource?, state: TapSharedState) {
            self.tap = tap
            self.source = source
            self.state = state
        }
    }

    /// Runs `CGEventTap` on a dedicated background thread so main-thread work NEVER stalls system-wide keyboard input.
    private func installEventTap() {
        tapState.lock.lock()
        let alreadyInstalled = tapState.eventTap != nil
        tapState.lock.unlock()
        guard !alreadyInstalled else { return }

        let wantsSwallow = (voiceShortcut.mode == .optionSpace || voiceShortcut.mode == .fnSpace || alsoListenFnSpace || (voiceShortcut.mode == .custom && voiceShortcut.usesFnKey))
        tapIsActiveSwallowing = wantsSwallow

        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue) | (1 << CGEventType.flagsChanged.rawValue)
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        let callback: CGEventTapCallBack = { _, type, event, userData in
            guard let userData else { return Unmanaged.passUnretained(event) }
            let mgr = Unmanaged<GlobalHotKeyManager>.fromOpaque(userData).takeUnretainedValue()
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            let rawFlags = event.flags.rawValue
            let shouldSwallow = mgr.handleBackgroundTapEvent(type: type, keyCode: keyCode, isRepeat: isRepeat, flags: CGEventFlags(rawValue: rawFlags))
            return shouldSwallow ? nil : Unmanaged.passUnretained(event)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: wantsSwallow ? .defaultTap : .listenOnly,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: selfPtr
        ) else {
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        self.runLoopSource = source

        tapState.lock.lock()
        tapState.eventTap = tap
        tapState.lock.unlock()

        let box = TapStartBox(tap: tap, source: source, state: tapState)
        let thread = Thread {
            Thread.current.name = "dev.block.hotkey-tap"
            let rl = CFRunLoopGetCurrent()
            box.state.lock.lock()
            box.state.runLoop = rl
            box.state.lock.unlock()
            CFRunLoopAddSource(rl, box.source, .commonModes)
            CGEvent.tapEnable(tap: box.tap, enable: true)
            CFRunLoopRun()
        }
        thread.qualityOfService = .userInteractive
        self.tapThread = thread
        thread.start()
    }

    nonisolated private func handleBackgroundTapEvent(type: CGEventType, keyCode: UInt16, isRepeat: Bool, flags: CGEventFlags) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            tapState.lock.lock()
            let tapRef = tapState.eventTap
            tapState.lock.unlock()
            if let tapRef { CGEvent.tapEnable(tap: tapRef, enable: true) }
            return false
        }

        tapState.lock.lock()
        let suspended = tapState.suspended
        let mode = tapState.voiceMode
        let alsoFn = tapState.alsoFn
        let customKey = tapState.customKey
        let customMods = tapState.customMods
        let continuousActive = tapState.continuousVoiceActive
        let swallowUntilUp = tapState.swallowSpaceUntilUp
        tapState.lock.unlock()

        if suspended { return false }

        if type == .keyUp {
            if keyCode == UInt16(kVK_Space) && swallowUntilUp {
                tapState.lock.lock()
                tapState.swallowSpaceUntilUp = false
                tapState.lock.unlock()
                return true
            }
            return false
        }

        if type == .flagsChanged {
            let optDown = flags.contains(.maskAlternate)
            let otherMods = flags.contains(.maskCommand) || flags.contains(.maskControl) || flags.contains(.maskShift)

            if mode == .doubleOption {
                tapState.lock.lock()
                var fire = false
                if optDown && !otherMods && !tapState.optionWasDown {
                    tapState.optionWasDown = true
                    tapState.otherKeyDuringOption = false
                } else if !optDown && tapState.optionWasDown {
                    tapState.optionWasDown = false
                    if !tapState.otherKeyDuringOption && !otherMods {
                        let now = CFAbsoluteTimeGetCurrent()
                        if now - tapState.lastOptionTapTime <= 0.36 {
                            tapState.lastOptionTapTime = 0
                            fire = true
                        } else {
                            tapState.lastOptionTapTime = now
                        }
                    }
                } else if otherMods {
                    tapState.otherKeyDuringOption = true
                }
                tapState.lock.unlock()
                if fire {
                    Task { @MainActor [weak self] in self?.onVoiceToggle() }
                }
            }
            return false
        }

        if type == .keyDown {
            tapState.lock.lock()
            if tapState.optionWasDown { tapState.otherKeyDuringOption = true }
            tapState.lock.unlock()

            // While holding Space in continuous non-stop voice mode (or until physical release after exiting hold),
            // swallow auto-repeated Space so lifting Option early never leaks spaces into active apps or Command Bar.
            if (continuousActive || swallowUntilUp) && isRepeat && keyCode == UInt16(kVK_Space) {
                return true
            }
            guard !isRepeat else { return false }

            let hasFn = flags.contains(.maskSecondaryFn)
            let hasCmd = flags.contains(.maskCommand)
            let hasOpt = flags.contains(.maskAlternate)
            let hasCtrl = flags.contains(.maskControl)
            let hasShift = flags.contains(.maskShift)

            if (mode == .fnSpace || alsoFn) &&
               keyCode == UInt16(kVK_Space) && hasFn && !hasCmd && !hasOpt && !hasCtrl && !hasShift {
                Task { @MainActor [weak self] in self?.onVoiceToggle() }
                return true
            }

            if mode == .custom && customMods.contains(.fn) {
                if keyCode == customKey &&
                   hasFn == customMods.contains(.fn) &&
                   hasCmd == customMods.contains(.command) &&
                   hasOpt == customMods.contains(.option) &&
                   hasCtrl == customMods.contains(.control) &&
                   hasShift == customMods.contains(.shift) {
                    Task { @MainActor [weak self] in self?.onVoiceToggle() }
                    return true
                }
            }
        }

        return false
    }
}
