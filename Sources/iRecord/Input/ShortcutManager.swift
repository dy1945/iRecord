import AppKit
import Carbon.HIToolbox

/// A captured key combination: a virtual key code plus Carbon modifier flags.
/// Persisted as JSON; rendered for display with the standard ⌃⌥⇧⌘ glyphs.
struct KeyCombo: Codable, Equatable {
    var keyCode: UInt32
    var carbonModifiers: UInt32

    var isEmpty: Bool { keyCode == 0 && carbonModifiers == 0 }

    /// Translate Cocoa modifier flags (from an `NSEvent`) to Carbon flags.
    static func carbonFlags(from cocoa: NSEvent.ModifierFlags) -> UInt32 {
        var flags: UInt32 = 0
        if cocoa.contains(.control) { flags |= UInt32(controlKey) }
        if cocoa.contains(.option)  { flags |= UInt32(optionKey) }
        if cocoa.contains(.shift)   { flags |= UInt32(shiftKey) }
        if cocoa.contains(.command) { flags |= UInt32(cmdKey) }
        return flags
    }

    /// True when at least one of ⌃⌥⌘ is held — required for a safe global hotkey
    /// (a bare key, or Shift-only, would swallow normal typing system-wide).
    var hasRequiredModifier: Bool {
        carbonModifiers & (UInt32(controlKey) | UInt32(optionKey) | UInt32(cmdKey)) != 0
    }

    var displayString: String {
        guard !isEmpty else { return "" }
        var s = ""
        if carbonModifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if carbonModifiers & UInt32(optionKey)  != 0 { s += "⌥" }
        if carbonModifiers & UInt32(shiftKey)   != 0 { s += "⇧" }
        if carbonModifiers & UInt32(cmdKey)     != 0 { s += "⌘" }
        s += Self.keyName(for: keyCode)
        return s
    }

    /// Human-readable name for a virtual key code (US layout for the letter/number
    /// rows, plus the common special keys).
    static func keyName(for code: UInt32) -> String {
        if let name = specialKeyNames[code] { return name }
        if let name = ansiKeyNames[code] { return name }
        return "Key \(code)"
    }

    private static let specialKeyNames: [UInt32: String] = [
        UInt32(kVK_Return): "↩", UInt32(kVK_Tab): "⇥", UInt32(kVK_Space): L10n.tr("Space", "空格"),
        UInt32(kVK_Delete): "⌫", UInt32(kVK_ForwardDelete): "⌦", UInt32(kVK_Escape): "⎋",
        UInt32(kVK_LeftArrow): "←", UInt32(kVK_RightArrow): "→",
        UInt32(kVK_UpArrow): "↑", UInt32(kVK_DownArrow): "↓",
        UInt32(kVK_Home): "↖", UInt32(kVK_End): "↘", UInt32(kVK_PageUp): "⇞", UInt32(kVK_PageDown): "⇟",
        UInt32(kVK_F1): "F1", UInt32(kVK_F2): "F2", UInt32(kVK_F3): "F3", UInt32(kVK_F4): "F4",
        UInt32(kVK_F5): "F5", UInt32(kVK_F6): "F6", UInt32(kVK_F7): "F7", UInt32(kVK_F8): "F8",
        UInt32(kVK_F9): "F9", UInt32(kVK_F10): "F10", UInt32(kVK_F11): "F11", UInt32(kVK_F12): "F12"
    ]

    private static let ansiKeyNames: [UInt32: String] = [
        UInt32(kVK_ANSI_A): "A", UInt32(kVK_ANSI_B): "B", UInt32(kVK_ANSI_C): "C", UInt32(kVK_ANSI_D): "D",
        UInt32(kVK_ANSI_E): "E", UInt32(kVK_ANSI_F): "F", UInt32(kVK_ANSI_G): "G", UInt32(kVK_ANSI_H): "H",
        UInt32(kVK_ANSI_I): "I", UInt32(kVK_ANSI_J): "J", UInt32(kVK_ANSI_K): "K", UInt32(kVK_ANSI_L): "L",
        UInt32(kVK_ANSI_M): "M", UInt32(kVK_ANSI_N): "N", UInt32(kVK_ANSI_O): "O", UInt32(kVK_ANSI_P): "P",
        UInt32(kVK_ANSI_Q): "Q", UInt32(kVK_ANSI_R): "R", UInt32(kVK_ANSI_S): "S", UInt32(kVK_ANSI_T): "T",
        UInt32(kVK_ANSI_U): "U", UInt32(kVK_ANSI_V): "V", UInt32(kVK_ANSI_W): "W", UInt32(kVK_ANSI_X): "X",
        UInt32(kVK_ANSI_Y): "Y", UInt32(kVK_ANSI_Z): "Z",
        UInt32(kVK_ANSI_0): "0", UInt32(kVK_ANSI_1): "1", UInt32(kVK_ANSI_2): "2", UInt32(kVK_ANSI_3): "3",
        UInt32(kVK_ANSI_4): "4", UInt32(kVK_ANSI_5): "5", UInt32(kVK_ANSI_6): "6", UInt32(kVK_ANSI_7): "7",
        UInt32(kVK_ANSI_8): "8", UInt32(kVK_ANSI_9): "9",
        UInt32(kVK_ANSI_Minus): "-", UInt32(kVK_ANSI_Equal): "=",
        UInt32(kVK_ANSI_LeftBracket): "[", UInt32(kVK_ANSI_RightBracket): "]",
        UInt32(kVK_ANSI_Backslash): "\\", UInt32(kVK_ANSI_Semicolon): ";", UInt32(kVK_ANSI_Quote): "'",
        UInt32(kVK_ANSI_Comma): ",", UInt32(kVK_ANSI_Period): ".", UInt32(kVK_ANSI_Slash): "/",
        UInt32(kVK_ANSI_Grave): "`"
    ]
}

/// The recorder actions that can be bound to a global hotkey.
enum ShortcutAction: String, CaseIterable, Codable {
    case toggleAreaRecording
    case recordFullScreen
    case pauseResume
    case screenshotArea
    case screenshotScrolling
    case screenshotFullScreen
    case pinFromClipboard
    case togglePins
    case recordWindow

    var title: String {
        switch self {
        case .toggleAreaRecording: return L10n.tr("Start / Stop (Area)", "开始/停止（区域）")
        case .recordFullScreen:    return L10n.tr("Record Full Screen", "录制全屏")
        case .pauseResume:         return L10n.tr("Pause / Resume", "暂停/继续")
        case .screenshotArea:      return L10n.tr("Screenshot (Area)", "区域截图")
        case .screenshotScrolling: return L10n.tr("Scrolling Screenshot", "滚动截图")
        case .screenshotFullScreen: return L10n.tr("Screenshot (Full Screen)", "全屏截图")
        case .pinFromClipboard:    return L10n.tr("Pin Clipboard Image", "贴图（剪贴板）")
        case .togglePins:          return L10n.tr("Hide / Show Pins", "隐藏/显示贴图")
        case .recordWindow:        return L10n.tr("Record Window", "窗口录制")
        }
    }

    var symbol: String {
        switch self {
        case .toggleAreaRecording: return "crop"
        case .recordFullScreen:    return "display"
        case .pauseResume:         return "playpause"
        case .screenshotArea:      return "camera.viewfinder"
        case .screenshotScrolling: return "rectangle.expand.vertical"
        case .screenshotFullScreen: return "camera"
        case .pinFromClipboard:    return "pin"
        case .togglePins:          return "eye"
        case .recordWindow:        return "macwindow"
        }
    }

    /// Stable, non-zero id used as the Carbon `EventHotKeyID`.
    var hotKeyID: UInt32 { UInt32((Self.allCases.firstIndex(of: self) ?? 0) + 1) }

    /// Seeded on first launch only. ⌃⌘ combos are uncommon as global hotkeys;
    /// the area screenshot uses ⌘E instead.
    var defaultCombo: KeyCombo? {
        let ctrlCmd = UInt32(controlKey) | UInt32(cmdKey)
        switch self {
        case .toggleAreaRecording: return KeyCombo(keyCode: UInt32(kVK_ANSI_R), carbonModifiers: ctrlCmd)
        case .recordFullScreen:    return nil
        case .pauseResume:         return KeyCombo(keyCode: UInt32(kVK_ANSI_P), carbonModifiers: ctrlCmd)
        case .screenshotArea:      return KeyCombo(keyCode: UInt32(kVK_ANSI_E), carbonModifiers: UInt32(cmdKey))
        case .screenshotScrolling: return KeyCombo(keyCode: UInt32(kVK_ANSI_S), carbonModifiers: ctrlCmd)
        case .screenshotFullScreen: return nil
        case .pinFromClipboard:    return KeyCombo(keyCode: UInt32(kVK_ANSI_V), carbonModifiers: ctrlCmd)
        case .togglePins:          return KeyCombo(keyCode: UInt32(kVK_ANSI_H), carbonModifiers: ctrlCmd)
        case .recordWindow:        return nil
        }
    }
}

/// Registers global hotkeys via Carbon's `RegisterEventHotKey`, which works
/// app-wide without Accessibility permission. Persists bindings to UserDefaults
/// and invokes `onTrigger` on the main actor when a hotkey fires.
@MainActor
final class ShortcutManager: ObservableObject {
    static let shared = ShortcutManager()

    @Published private(set) var combos: [ShortcutAction: KeyCombo] = [:]
    /// Bindings the system refused, usually because something else holds them.
    @Published private(set) var unavailable: Set<ShortcutAction> = []

    /// Set by the app to perform the bound action.
    var onTrigger: ((ShortcutAction) -> Void)?

    private var hotKeyRefs: [ShortcutAction: EventHotKeyRef] = [:]
    private var handlerRef: EventHandlerRef?
    private var sessionKeys: [UInt32: (ref: EventHotKeyRef, action: () -> Void)] = [:]
    private let firstSessionKeyID: UInt32 = 1000
    private let signature: OSType = 0x69526563 // 'iRec'
    private let defaultsKey = "shortcuts.v1"
    private let seededV2Key = "shortcuts.seeded.v2"
    private let migratedV3Key = "shortcuts.migrated.v3"
    private let defaults = UserDefaults.standard

    private init() {
        load()
        installHandler()
        registerAll()
    }

    func combo(for action: ShortcutAction) -> KeyCombo? { combos[action] }

    /// Assigns (or clears, when `combo` is nil/empty) the hotkey for an action and
    /// re-registers it immediately.
    func setCombo(_ combo: KeyCombo?, for action: ShortcutAction) {
        unregister(action)
        if let combo, !combo.isEmpty {
            combos[action] = combo
            register(action, combo)
        } else {
            combos[action] = nil
        }
        // The combination this action gave up may be one another was waiting for.
        for waiting in unavailable where waiting != action {
            if let combo = combos[waiting] { register(waiting, combo) }
        }
        save()
    }

    // MARK: - Session keys

    /// Takes over bare keys such as Return for the length of one operation, so
    /// they reach iRecord instead of the app in front. Needs no permission.
    /// Returns false when a key couldn't be taken; the others still work.
    @discardableResult
    func beginSessionKeys(_ keys: [(keyCode: Int, action: () -> Void)]) -> Bool {
        endSessionKeys()
        var complete = true
        for (index, key) in keys.enumerated() {
            let id = firstSessionKeyID + UInt32(index)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(key.keyCode), 0, EventHotKeyID(signature: signature, id: id),
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                sessionKeys[id] = (ref, key.action)
            } else {
                complete = false
                NSLog("[shortcuts] FAILED to take key %d (status %d)", key.keyCode, status)
            }
        }
        return complete
    }

    func endSessionKeys() {
        for key in sessionKeys.values { UnregisterEventHotKey(key.ref) }
        sessionKeys = [:]
    }

    // MARK: - Carbon registration

    private func installHandler() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData -> OSStatus in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var hkID = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &hkID)
            guard status == noErr else { return status }
            let manager = Unmanaged<ShortcutManager>.fromOpaque(userData).takeUnretainedValue()
            manager.handleHotKey(id: hkID.id)
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handlerRef)
    }

    private func registerAll() {
        for (action, combo) in combos { register(action, combo) }
    }

    private func register(_ action: ShortcutAction, _ combo: KeyCombo) {
        guard !combo.isEmpty else { return }
        let id = EventHotKeyID(signature: signature, id: action.hotKeyID)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(combo.keyCode, combo.carbonModifiers, id,
                                         GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref {
            hotKeyRefs[action] = ref
            unavailable.remove(action)
            NSLog("[shortcuts] registered %@ = %@", action.rawValue, combo.displayString)
        } else {
            // eventHotKeyExistsErr (-9878): the combo is already taken.
            unavailable.insert(action)
            NSLog("[shortcuts] FAILED to register %@ = %@ (status %d — likely taken by another app)",
                  action.rawValue, combo.displayString, status)
        }
    }

    private func unregister(_ action: ShortcutAction) {
        unavailable.remove(action)
        if let ref = hotKeyRefs[action] {
            UnregisterEventHotKey(ref)
            hotKeyRefs[action] = nil
        }
    }

    /// Carbon dispatches hotkey events on the main run loop; hop to the main actor
    /// for isolation correctness before touching state.
    nonisolated private func handleHotKey(id: UInt32) {
        Task { @MainActor in
            if let key = self.sessionKeys[id] { key.action(); return }
            guard let action = ShortcutAction.allCases.first(where: { $0.hotKeyID == id }) else { return }
            NSLog("[shortcuts] fired %@", action.rawValue)
            self.onTrigger?(action)
        }
    }

    // MARK: - Persistence

    private func load() {
        if let data = defaults.data(forKey: defaultsKey),
           let decoded = try? JSONDecoder().decode([String: KeyCombo].self, from: data) {
            for (raw, combo) in decoded {
                if let action = ShortcutAction(rawValue: raw) { combos[action] = combo }
            }
            // Seed defaults for actions added after the user's first launch
            // (without resurrecting combos the user deliberately cleared).
            if !defaults.bool(forKey: seededV2Key) {
                for action in ShortcutAction.allCases where combos[action] == nil {
                    if let def = action.defaultCombo { combos[action] = def }
                }
                defaults.set(true, forKey: seededV2Key)
                save()
            }
        } else {
            // First launch: seed defaults.
            for action in ShortcutAction.allCases {
                if let def = action.defaultCombo { combos[action] = def }
            }
            defaults.set(true, forKey: seededV2Key)
            save()
        }
        migrateAreaScreenshotDefault()
    }

    /// v3: the area-screenshot factory default changed ⌃⌘A → ⌘E. Move users who
    /// still hold the old default; leave custom bindings untouched.
    private func migrateAreaScreenshotDefault() {
        guard !defaults.bool(forKey: migratedV3Key) else { return }
        let oldDefault = KeyCombo(keyCode: UInt32(kVK_ANSI_A),
                                  carbonModifiers: UInt32(controlKey) | UInt32(cmdKey))
        if combos[.screenshotArea] == oldDefault, let newDefault = ShortcutAction.screenshotArea.defaultCombo {
            combos[.screenshotArea] = newDefault
            save()
        }
        defaults.set(true, forKey: migratedV3Key)
    }

    private func save() {
        let raw = Dictionary(uniqueKeysWithValues: combos.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(raw) {
            defaults.set(data, forKey: defaultsKey)
        }
    }
}

/// Drives the "press a key combo" capture flow used by the shortcuts UI. While
/// capturing, a local key-down monitor swallows the event and stores the combo.
@MainActor
final class ShortcutRecorder: ObservableObject {
    @Published var capturingAction: ShortcutAction?
    private var monitor: Any?

    func begin(_ action: ShortcutAction) {
        end()
        capturingAction = action
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handle(event)
            return nil // swallow while recording
        }
    }

    func cancel() { end() }

    private func handle(_ event: NSEvent) {
        guard let action = capturingAction else { return }
        if event.keyCode == UInt16(kVK_Escape) { end(); return }

        let cocoa = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let combo = KeyCombo(keyCode: UInt32(event.keyCode),
                             carbonModifiers: KeyCombo.carbonFlags(from: cocoa))
        guard combo.hasRequiredModifier else {
            NSSound.beep() // needs ⌃⌥⌘ to be a safe global hotkey
            return
        }
        ShortcutManager.shared.setCombo(combo, for: action)
        end()
    }

    private func end() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        capturingAction = nil
    }
}
