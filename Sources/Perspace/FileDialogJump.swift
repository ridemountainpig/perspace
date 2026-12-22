import AppKit
import Carbon
import Foundation

// Finding another app's Open or Save dialog, and sending it to a folder. Everything here talks to another process and may
// wait for it, so it runs in the background; FileDialogStrip.swift has the main-thread part and the list beside the dialog.

// MARK: - Finding the dialog

/// The few things needed to recognize a dialog, so the search can be tested without another app
protocol DialogElement {
    var identifier: String? { get }
    var parent: Self? { get }
    /// Sheets attached directly to this window (or sheet)
    var sheets: [Self] { get }
}

enum FileDialogSearch {
    /// The identifiers AppKit gives its Open and Save dialogs, in every app and language
    static let identifiers: Set<String> = ["open-panel", "save-panel"]

    /// The dialog that the focused window belongs to: the window itself, a window it's attached to (the dialog's own
    /// Go to Folder sheet has the focus), or a sheet attached to it (some apps report the document window as focused).
    /// Only looks at windows, never at what's inside them: walking a web page would be slow, and is none of our business.
    static func dialog<E: DialogElement>(from focused: E) -> E? {
        var current: E? = focused
        for _ in 0..<4 {
            guard let element = current else { break }
            if isDialog(element) { return element }
            current = element.parent
        }
        for sheet in focused.sheets {
            if isDialog(sheet) { return sheet }
            if let nested = sheet.sheets.first(where: isDialog) { return nested }
        }
        return nil
    }

    private static func isDialog<E: DialogElement>(_ element: E) -> Bool {
        element.identifier.map(identifiers.contains) ?? false
    }
}

/// An accessibility element of another app
struct AXNode: DialogElement, Equatable {
    let element: AXUIElement

    static func app(_ pid: pid_t) -> AXNode { AXNode(element: AXUIElementCreateApplication(pid)) }

    /// An app that stopped responding must not hold us up: the default is several seconds per question.
    /// Set on the system-wide element, it applies to every element in this process.
    static func limitWaiting() { AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.4) }

    static func == (a: AXNode, b: AXNode) -> Bool { CFEqual(a.element, b.element) }

    private func value(_ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success ? result : nil
    }

    func node(_ attribute: String) -> AXNode? {
        guard let v = value(attribute), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return AXNode(element: v as! AXUIElement)
    }

    func string(_ attribute: String) -> String? { value(attribute) as? String }

    var identifier: String? { string(kAXIdentifierAttribute) }
    var role: String? { string(kAXRoleAttribute) }
    var parent: AXNode? { node(kAXParentAttribute) }

    var children: [AXNode] {
        guard let list = value(kAXChildrenAttribute) as? [AnyObject] else { return [] }
        return list.prefix(60).compactMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? AXNode(element: $0 as! AXUIElement) : nil }
    }

    var sheets: [AXNode] { children.filter { $0.role == kAXSheetRole } }

    /// In screen coordinates measured from the top left of the primary display
    var frame: CGRect? {
        var origin = CGPoint.zero, size = CGSize.zero
        guard let p = value(kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = value(kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID(),
              AXValueGetValue(p as! AXValue, .cgPoint, &origin), AXValueGetValue(s as! AXValue, .cgSize, &size),
              size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: origin, size: size)
    }
}

/// An Open or Save dialog on screen
struct FileDialog: Equatable {
    let pid: pid_t
    let node: AXNode
    /// Measured from the top left of the primary display
    let frame: CGRect

    /// The dialog that has the keyboard in this app, if any
    static func focused(in pid: pid_t) -> FileDialog? {
        guard let window = AXNode.app(pid).node(kAXFocusedWindowAttribute),
              let node = FileDialogSearch.dialog(from: window), let frame = node.frame else { return nil }
        return FileDialog(pid: pid, node: node, frame: frame)
    }
}

// MARK: - Going to a folder

/// What a jump needs from the dialog and the keyboard, so its order of steps can be tested without another app
protocol FileDialogDriver: AnyObject {
    /// The dialog is still there and its app still has the keyboard
    var dialogHasKeyboard: Bool { get }
    var modifiersHeld: Bool { get }
    /// What the dialog's Go to Folder field says; nil unless that field has the keyboard
    var focusedPathField: String? { get }
    func pressGoToFolder()
    func setPathField(_ path: String)
    func pressReturn()
    func wait(_ seconds: TimeInterval)
}

/// Sends a dialog to a folder with its own Go to Folder (⇧⌘G): the only way that works in every app, since macOS has no way to ask for it.
///
/// Return is the dangerous key here: in the dialog itself it saves or opens, and in another app it could send a message.
/// So it's pressed once, and only when the Go to Folder field was just seen to have the keyboard with exactly our path in it.
/// When anything looks different we stop and leave the dialog as it is, without trying to put things back.
enum FileDialogJump {
    enum Outcome: Equatable {
        case arrived
        /// The dialog or its app lost the keyboard, or modifier keys stayed down: nothing more was pressed
        case interrupted
        /// Go to Folder didn't open, or didn't take the path
        case unavailable
        /// Return was pressed but Go to Folder is still open (e.g. the folder is gone)
        case unconfirmed
    }

    private static let step: TimeInterval = 0.03

    static func run(to path: String, with driver: FileDialogDriver) -> Outcome {
        // A key the user still holds would change what ours mean
        guard wait(1, driver, until: { !driver.modifiersHeld }), driver.dialogHasKeyboard else { return .interrupted }
        if driver.focusedPathField == nil {
            driver.pressGoToFolder()
            guard wait(1.5, driver, until: { driver.focusedPathField != nil }) else {
                return driver.dialogHasKeyboard ? .unavailable : .interrupted
            }
        }
        driver.setPathField(path)
        guard wait(0.5, driver, until: { driver.focusedPathField == path }) else {
            return driver.dialogHasKeyboard ? .unavailable : .interrupted
        }
        guard !driver.modifiersHeld, driver.dialogHasKeyboard, driver.focusedPathField == path else { return .interrupted }
        driver.pressReturn()
        return wait(2, driver, until: { driver.focusedPathField == nil }) ? .arrived : .unconfirmed
    }

    private static func wait(_ limit: TimeInterval, _ driver: FileDialogDriver, until done: () -> Bool) -> Bool {
        for _ in 0..<Int((limit / step).rounded(.up)) {
            if done() { return true }
            driver.wait(step)
        }
        return done()
    }
}

/// The real dialog and keyboard
final class AXFileDialogDriver: FileDialogDriver {
    private let dialog: FileDialog
    private let gKey: CGKeyCode

    /// `gKey`: where G is on the current keyboard layout (see KeyCombo.keyCode(for:)), read on the main thread beforehand
    init(dialog: FileDialog, gKey: CGKeyCode) {
        self.dialog = dialog
        self.gKey = gKey
    }

    var dialogHasKeyboard: Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == dialog.pid,
              let window = AXNode.app(dialog.pid).node(kAXFocusedWindowAttribute) else { return false }
        return FileDialogSearch.dialog(from: window) == dialog.node
    }

    var modifiersHeld: Bool {
        !CGEventSource.flagsState(.hidSystemState).intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl]).isEmpty
    }

    var focusedPathField: String? {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == dialog.pid, let field = pathField else { return nil }
        return field.string(kAXValueAttribute) ?? ""
    }

    private var pathField: AXNode? {
        guard let focused = AXNode.app(dialog.pid).node(kAXFocusedUIElementAttribute),
              focused.identifier == "PathTextField" else { return nil }
        return focused
    }

    /// ⌘ and ⇧ are pressed and released as keys of their own. A G that merely says they're down would leave the system
    /// believing they still are: the next Return, and everything the user types, would become a ⇧⌘ shortcut.
    func pressGoToFolder() {
        post(CGKeyCode(kVK_Command), down: true, flags: .maskCommand)
        post(CGKeyCode(kVK_Shift), down: true, flags: [.maskCommand, .maskShift])
        post(gKey, down: true, flags: [.maskCommand, .maskShift])
        post(gKey, down: false, flags: [.maskCommand, .maskShift])
        post(CGKeyCode(kVK_Shift), down: false, flags: .maskCommand)
        post(CGKeyCode(kVK_Command), down: false, flags: [])
    }

    func setPathField(_ path: String) {
        guard let field = pathField else { return }
        AXUIElementSetAttributeValue(field.element, kAXValueAttribute as CFString, path as CFString)
    }

    func pressReturn() {
        post(CGKeyCode(kVK_Return), down: true, flags: [])
        post(CGKeyCode(kVK_Return), down: false, flags: [])
    }

    func wait(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

    /// Posted like a real key press, not to the app: the dialog is drawn by a separate system process, so keys sent to the app don't reach it
    private func post(_ key: CGKeyCode, down: Bool, flags: CGEventFlags) {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down)
        event?.flags = flags
        event?.post(tap: .cghidEventTap)
        // Without a gap the dialog can miss the key
        Thread.sleep(forTimeInterval: 0.012)
    }
}
