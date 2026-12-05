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

/// Global hotkey for "Show workspace picker": can be changed or disabled in Settings.
final class PickerShortcut: ObservableObject {
    static let shared = PickerShortcut()
    static let defaultCombo = KeyCombo(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey))

    private let keyCodeKey = "pickerHotKey.keyCode"
    private let modifiersKey = "pickerHotKey.modifiers"
    private let disabledKey = "pickerHotKey.disabled"

    /// nil means disabled
    @Published private(set) var combo: KeyCombo?
    /// Whether registering the current combination failed (usually a conflict with another app)
    @Published private(set) var registrationFailed = false
    private var hotKey: HotKey?

    private init() {
        let d = UserDefaults.standard
        if d.bool(forKey: disabledKey) {
            combo = nil
        } else if d.object(forKey: keyCodeKey) != nil {
            // Use truncatingIfNeeded: a hand-corrupted setting (negative number) won't crash at launch
            combo = KeyCombo(keyCode: UInt32(truncatingIfNeeded: d.integer(forKey: keyCodeKey)),
                             modifiers: UInt32(truncatingIfNeeded: d.integer(forKey: modifiersKey)))
        } else {
            combo = Self.defaultCombo
        }
    }

    /// Called at app launch
    func register() {
        hotKey = nil
        registrationFailed = false
        guard let combo else { return }
        hotKey = HotKey(keyCode: combo.keyCode, modifiers: combo.modifiers) {
            WindowCoordinator.shared.togglePickerForActiveSpace()
        }
        registrationFailed = hotKey == nil
    }

    /// Paused while recording a new hotkey; otherwise pressing the current combination would trigger it instead of being recorded.
    func suspend() { hotKey = nil }

    func set(_ newValue: KeyCombo?) {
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
}

/// Hotkey recorder button in Settings: click, then press the new combination; Esc cancels, ⌫ disables the hotkey.
struct ShortcutRecorder: View {
    @ObservedObject var shortcut = PickerShortcut.shared
    @State private var recording = false
    @State private var monitor: Any?
    @State private var hint: String?

    var body: some View {
        HStack(spacing: 6) {
            if let hint {
                Text(hint).font(.caption).foregroundStyle(.orange)
            } else if shortcut.registrationFailed {
                Text(L("無法使用，可能和其他 App 衝突")).font(.caption).foregroundStyle(.orange)
            }
            Button(action: toggleRecording) {
                Text(recording ? L("請按下快捷鍵…") : (shortcut.combo?.display ?? L("未設定")))
                    .frame(minWidth: 110)
            }
            .help(L("點一下後按下新的組合（需要 ⌘、⌃ 或 ⌥）。Esc 取消，⌫ 關閉這個快捷鍵。"))
            if shortcut.combo != PickerShortcut.defaultCombo {
                Button(L("預設")) { stop(); shortcut.set(PickerShortcut.defaultCombo) }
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
            } else if plain && (event.keyCode == UInt16(kVK_Delete) || event.keyCode == UInt16(kVK_ForwardDelete)) {
                stop(apply: nil, clear: true)
            } else if let combo = KeyCombo(event: event) {
                if Self.reserved.contains(combo) {
                    hint = L("%@ 已被 Perspace 使用", combo.display)
                } else {
                    stop(apply: combo)
                }
            } else {
                hint = L("需要搭配 ⌘、⌃ 或 ⌥")
            }
            return nil
        }
    }

    private func stop(apply combo: KeyCombo? = nil, clear: Bool = false) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard recording else { return }
        recording = false
        if let combo {
            hint = nil
            shortcut.set(combo)
        } else if clear {
            hint = nil
            shortcut.set(nil)
        } else {
            shortcut.register()
        }
    }

    /// The app's fixed global hotkeys
    private static let reserved: [KeyCombo] = [
        KeyCombo(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey)),
        KeyCombo(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey | shiftKey)),
    ]
}
