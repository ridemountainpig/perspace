import Carbon
import Foundation

/// Whether registering the two built-in global hotkeys failed (usually taken by another app, e.g. Alfred or Raycast also use ⌥Space)
enum BuiltInShortcuts {
    static var toggleFailed = false
    static var managerFailed = false
}

/// Global hotkeys via Carbon's RegisterEventHotKey; no Accessibility permission needed.
/// Several can be registered at once, each identified by id (⌥Space shows the workspace, ⇧⌥Space opens the manager window).
final class HotKey {
    private static var actions: [UInt32: () -> Void] = [:]
    private static var handlerRef: EventHandlerRef?
    private static var nextID: UInt32 = 1

    private var hotKeyRef: EventHotKeyRef?
    private let id: UInt32

    init?(keyCode: UInt32 = UInt32(kVK_Space), modifiers: UInt32 = UInt32(optionKey), action: @escaping () -> Void) {
        Self.installHandlerIfNeeded()
        id = Self.nextID
        Self.nextID += 1
        let hotKeyID = EventHotKeyID(signature: OSType(0x5346_4C44), id: id) // 'SFLD'
        let status = RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
        guard status == noErr else {
            NSLog("Perspace: couldn't register the hotkey (it may conflict with another app)")
            return nil
        }
        Self.actions[id] = action
    }

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        Self.actions[id] = nil
    }

    private static func installHandlerIfNeeded() {
        guard handlerRef == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard status == noErr, let action = HotKey.actions[hotKeyID.id] else { return noErr }
            DispatchQueue.main.async { action() }
            return noErr
        }, 1, &spec, nil, &handlerRef)
    }
}
