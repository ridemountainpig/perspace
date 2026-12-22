import AppKit
import Carbon
import SwiftUI

/// A customizable global hotkey (Carbon keyCode + modifiers), stored in UserDefaults.
struct KeyCombo: Equatable {
    var keyCode: UInt32
    var modifiers: UInt32

    var display: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃ " }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥ " }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧ " }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘ " }
        return s + Self.keyName(keyCode)
    }

    /// Create from a key event. Requires at least one of ⌘, ⌃, ⌥ so it doesn't hijack normal typing.
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var mods: UInt32 = 0
        if flags.contains(.command) { mods |= UInt32(cmdKey) }
        if flags.contains(.option) { mods |= UInt32(optionKey) }
        if flags.contains(.control) { mods |= UInt32(controlKey) }
        if flags.contains(.shift) { mods |= UInt32(shiftKey) }
        guard mods & UInt32(cmdKey | optionKey | controlKey) != 0 else { return nil }
        keyCode = UInt32(event.keyCode)
        modifiers = mods
    }

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    private static func keyName(_ code: UInt32) -> String {
        switch Int(code) {
        case kVK_Space: return "Space"
        case kVK_Return: return "Return"
        case kVK_Tab: return "⇥"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_Escape: return "Esc"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_Home: return "↖"
        case kVK_End: return "↘"
        case kVK_PageUp: return "⇞"
        case kVK_PageDown: return "⇟"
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
        default: break
        }
        // Get the character for the current keyboard layout (e.g. kVK_ANSI_P → "P")
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "#\(code)" }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = data.withUnsafeBytes { raw -> OSStatus in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return -1 }
            return UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, 4, &length, &chars)
        }
        guard status == noErr, length > 0 else { return "#\(code)" }
        return String(utf16CodeUnits: chars, count: length).uppercased()
    }
}

/// A customizable global hotkey, stored in UserDefaults under `<id>.keyCode` / `<id>.modifiers` / `<id>.disabled`.
/// ⌥Space (show workspace) and ⇧⌥Space (manager) are common picks for other apps too, so every one can be re-recorded.
final class GlobalShortcut: ObservableObject {
    /// Show or hide the current desktop's workspace (default ⌥Space)
    static let toggle = GlobalShortcut(id: "toggleHotKey", default: KeyCombo(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey)),
                                       canDisable: false) { WindowCoordinator.shared.toggleForActiveSpace() }
    /// Open the manager window (default ⇧⌥Space)
    static let manager = GlobalShortcut(id: "managerHotKey", default: KeyCombo(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey | shiftKey)),
                                        canDisable: true) { ManagerWindowController.shared.show() }
    /// Show 「這個桌面要用哪個工作區？」 ("Which workspace for this desktop?") (default ⌃⌥Space)
    static let picker = GlobalShortcut(id: "pickerHotKey", default: KeyCombo(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey)),
                                       canDisable: true) { WindowCoordinator.shared.togglePickerForActiveSpace() }
    /// Open or close Little Perspace, the small window for a quick look at a folder (default ⌃⇧Space)
    static let little = GlobalShortcut(id: "littleHotKey", default: KeyCombo(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | shiftKey)),
                                       canDisable: true) { LittlePerspaceController.toggle() }
    static let all = [toggle, manager, picker, little]

    let defaultCombo: KeyCombo
    /// The main hotkey can't be turned off: it's the only keyboard way to bring a workspace back
    let canDisable: Bool
    private let action: () -> Void
    private let keyCodeKey: String
    private let modifiersKey: String
    private let disabledKey: String

    /// nil means disabled
    @Published private(set) var combo: KeyCombo?
    /// Whether registering the current combination failed (usually a conflict with another app)
    @Published private(set) var registrationFailed = false
    private var hotKey: HotKey?

    private init(id: String, default combo: KeyCombo, canDisable: Bool, action: @escaping () -> Void) {
        defaultCombo = combo
        self.canDisable = canDisable
        self.action = action
        keyCodeKey = id + ".keyCode"
        modifiersKey = id + ".modifiers"
        disabledKey = id + ".disabled"
        let d = UserDefaults.standard
        if canDisable && d.bool(forKey: disabledKey) {
            self.combo = nil
        } else if d.object(forKey: keyCodeKey) != nil {
            // Use truncatingIfNeeded: a hand-corrupted setting (negative number) won't crash at launch
            self.combo = KeyCombo(keyCode: UInt32(truncatingIfNeeded: d.integer(forKey: keyCodeKey)),
                                  modifiers: UInt32(truncatingIfNeeded: d.integer(forKey: modifiersKey)))
        } else {
            self.combo = combo
        }
    }

    /// The combination as shown in text, e.g. "⌥ Space"; 「未設定」 ("Not set") when disabled
    var display: String { combo?.display ?? L("Not Set") }

    /// Called at app launch
    func register() {
        hotKey = nil
        registrationFailed = false
        guard let combo else { return }
        hotKey = HotKey(keyCode: combo.keyCode, modifiers: combo.modifiers, action: action)
        registrationFailed = hotKey == nil
    }

    static func registerAll() { all.forEach { $0.register() } }

    /// Paused while recording a new hotkey; otherwise pressing the current combination would trigger it instead of being recorded.
    func suspend() { hotKey = nil }

    func set(_ newValue: KeyCombo?) {
        guard newValue != nil || canDisable else { return }
        let d = UserDefaults.standard
        if let newValue {
            d.set(Int(newValue.keyCode), forKey: keyCodeKey)
            d.set(Int(newValue.modifiers), forKey: modifiersKey)
            d.set(false, forKey: disabledKey)
        } else {
            d.set(true, forKey: disabledKey)
        }
        combo = newValue
        register()
    }

    /// Key equivalent for showing this hotkey next to a menu item (menus only display it; the global hotkey does the work)
    var menuKeyEquivalent: (key: String, modifiers: NSEvent.ModifierFlags)? {
        guard let combo else { return nil }
        let key: String
        if combo.keyCode == UInt32(kVK_Space) {
            key = " "
        } else {
            let name = combo.display.split(separator: " ").last.map(String.init) ?? ""
            guard name.count == 1 else { return nil }
            key = name.lowercased()
        }
        var flags: NSEvent.ModifierFlags = []
        if combo.modifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        if combo.modifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if combo.modifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        if combo.modifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        return (key, flags)
    }

    /// Keycaps for drawing the combination: one per modifier, then the key (Space has an empty face and a caption)
    var keycaps: [(face: String, caption: String)] {
        guard let combo else { return [] }
        var caps: [(String, String)] = []
        if combo.modifiers & UInt32(controlKey) != 0 { caps.append(("⌃", "control")) }
        if combo.modifiers & UInt32(optionKey) != 0 { caps.append(("⌥", "option")) }
        if combo.modifiers & UInt32(shiftKey) != 0 { caps.append(("⇧", "shift")) }
        if combo.modifiers & UInt32(cmdKey) != 0 { caps.append(("⌘", "command")) }
        if combo.keyCode == UInt32(kVK_Space) {
            caps.append(("", "space"))
        } else {
            caps.append((combo.display.split(separator: " ").last.map(String.init) ?? "", ""))
        }
        return caps
    }
}

/// Hotkey recorder button in Settings: click, then press the new combination; Esc cancels, ⌫ disables the hotkey.
struct ShortcutRecorder: View {
    @ObservedObject var shortcut: GlobalShortcut
    @State private var recording = false
    @State private var monitor: Any?
    @State private var hint: String?

    var body: some View {
        HStack(spacing: 6) {
            if let hint {
                Text(hint).font(.caption).foregroundStyle(.orange)
            } else if shortcut.registrationFailed {
                Text(L("Unavailable. It may conflict with another app.")).font(.caption).foregroundStyle(.orange)
            }
            Button(action: toggleRecording) {
                Text(recording ? L("Press a shortcut…") : shortcut.display)
                    .frame(minWidth: 110)
            }
            .help(shortcut.canDisable ? L("Click, then press a new combination (requires ⌘, ⌃, or ⌥). Esc to cancel, ⌫ to turn off this shortcut.")
                                      : L("Click, then press a new combination (needs ⌘, ⌃, or ⌥). Esc cancels."))
            if shortcut.combo != shortcut.defaultCombo {
                Button(L("Default")) {
                    stop()
                    let combo = shortcut.defaultCombo
                    if GlobalShortcut.all.contains(where: { $0 !== shortcut && $0.combo == combo }) {
                        hint = L("%@ is already used by Perspace", combo.display)
                    } else {
                        shortcut.set(shortcut.defaultCombo)
                    }
                }
            }
        }
        .onDisappear { stop() }
        // Recording must stop when the Settings window closes or loses focus: while recording, it intercepts all of the app's key presses
        // (onDisappear doesn't necessarily fire when Settings closes, since the window isn't deallocated)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            if recording { stop() }
        }
    }

    private func toggleRecording() {
        if recording { stop(); return }
        recording = true
        hint = nil
        shortcut.suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let plain = mods.isEmpty
            // ⌘W and ⌘Q still close the window / quit as usual and aren't recorded as hotkeys
            if mods == .command, let key = event.charactersIgnoringModifiers?.lowercased(), key == "w" || key == "q" {
                stop()
                return event
            }
            if plain && event.keyCode == UInt16(kVK_Escape) {
                stop()
            } else if plain && shortcut.canDisable && (event.keyCode == UInt16(kVK_Delete) || event.keyCode == UInt16(kVK_ForwardDelete)) {
                stop(apply: nil, clear: true)
            } else if let combo = KeyCombo(event: event) {
                if mods == .command {
                    // ⌘ plus a key (⌘C, ⌘V, ⌘Tab…) would take that shortcut away from every app
                    hint = L("⌘ alone would take that shortcut away from other apps. Add another modifier.")
                } else if GlobalShortcut.all.contains(where: { $0 !== shortcut && $0.combo == combo }) {
                    hint = L("%@ is already used by Perspace", combo.display)
                } else {
                    stop(apply: combo)
                }
            } else {
                hint = L("Requires ⌘, ⌃, or ⌥")
            }
            return nil
        }
    }

    private func stop(apply combo: KeyCombo? = nil, clear: Bool = false) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard recording else { return }
        recording = false
        hint = nil
        if let combo {
            shortcut.set(combo)
        } else if clear {
            shortcut.set(nil)
        } else {
            shortcut.register()
        }
    }
}
