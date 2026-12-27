import AppKit
import XCTest
@testable import Perspace

/// Edit > Undo / ⌘Z go through the key window, not through FileOperationCenter.undoManager directly.
/// NSWindow's built-in undo: ignores a Swift override of undoManager, so these tests cover that window path.
final class WindowUndoTests: XCTestCase {
    private var dir: URL!
    private let center = FileOperationCenter.shared
    private var wasSelfTest = false

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sfundo-\(UUID().uuidString)").standardizedFileURL
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: dir.appendingPathComponent("src.txt"))
        wasSelfTest = SelfTest.isRunning
        SelfTest.isRunning = true
        center.undoManager.removeAllActions()
        _ = NSApplication.shared
    }

    override func tearDownWithError() throws {
        center.undoManager.removeAllActions()
        SelfTest.isRunning = wasSelfTest
        try? FileManager.default.removeItem(at: dir)
    }

    private func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path)
    }

    private func makeWorkspaceWindow() -> (WorkspaceWindow, FileTableView, NSTextField) {
        let window = WorkspaceWindow(
            contentRect: NSRect(x: 40, y: 40, width: 420, height: 280),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        return attachFileArea(to: window)
    }

    private func makeLittleWindow() -> (LittlePerspacePanel, FileTableView, NSTextField) {
        let window = LittlePerspacePanel(
            contentRect: NSRect(x: 80, y: 80, width: 420, height: 280),
            styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        return attachFileArea(to: window)
    }

    private func attachFileArea<W: NSWindow>(to window: W) -> (W, FileTableView, NSTextField) {
        let table = FileTableView(frame: NSRect(x: 0, y: 36, width: 420, height: 244))
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name")))
        let field = NSTextField(frame: NSRect(x: 8, y: 6, width: 400, height: 24))
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 280))
        box.addSubview(table)
        box.addSubview(field)
        window.contentView = box
        window.makeKeyAndOrderFront(nil)
        XCTAssertTrue(window.makeFirstResponder(table), "The file list must be able to take focus")
        return (window, table, field)
    }

    private func undoItem() -> NSMenuItem {
        NSMenuItem(title: L("Undo"), action: #selector(WorkspaceWindow.undo(_:)), keyEquivalent: "z")
    }

    private func redoItem() -> NSMenuItem {
        NSMenuItem(title: L("Redo"), action: #selector(WorkspaceWindow.redo(_:)), keyEquivalent: "z")
    }

    private func validateUndo(on window: NSWindow) -> (Bool, String) {
        let item = undoItem()
        return (window.validateMenuItem(item), item.title)
    }

    private func validateRedo(on window: NSWindow) -> (Bool, String) {
        let item = redoItem()
        return (window.validateMenuItem(item), item.title)
    }

    func testRenameUndoThroughWorkspaceWindowMenuAndAction() throws {
        let (window, _, _) = makeWorkspaceWindow()
        try center.rename(dir.appendingPathComponent("src.txt"), to: dir.appendingPathComponent("renamed-now.txt"))
        XCTAssertTrue(exists("renamed-now.txt"))
        XCTAssertTrue(center.undoManager.canUndo)

        let (enabled, title) = validateUndo(on: window)
        XCTAssertTrue(enabled, "Edit > Undo must enable after a rename while the file list is focused")
        XCTAssertEqual(title, center.undoManager.undoMenuItemTitle)

        XCTAssertTrue(window.responds(to: #selector(WorkspaceWindow.undo(_:))))
        window.undo(nil)
        XCTAssertTrue(exists("src.txt"))
        XCTAssertFalse(exists("renamed-now.txt"))

        let (redoEnabled, redoTitle) = validateRedo(on: window)
        XCTAssertTrue(redoEnabled, "Edit > Redo must enable after undoing a rename")
        XCTAssertEqual(redoTitle, center.undoManager.redoMenuItemTitle)
        window.redo(nil)
        XCTAssertTrue(exists("renamed-now.txt"))
        XCTAssertFalse(exists("src.txt"))
    }

    func testPasteCopyUndoThroughWorkspaceWindow() {
        let (window, _, _) = makeWorkspaceWindow()
        let finished = expectation(description: "copy")
        center.transfer([dir.appendingPathComponent("src.txt")], into: dir, copy: true) { done in
            XCTAssertEqual(done.map(\.lastPathComponent), ["src 2.txt"])
            finished.fulfill()
        }
        wait(for: [finished], timeout: 20)
        XCTAssertTrue(exists("src 2.txt"))

        let (enabled, title) = validateUndo(on: window)
        XCTAssertTrue(enabled, "Edit > Undo must enable after a paste/copy")
        XCTAssertEqual(title, center.undoManager.undoMenuItemTitle)

        window.undo(nil)
        XCTAssertFalse(exists("src 2.txt"), "Undoing a copy moves the pasted file to the Trash")
        XCTAssertTrue(exists("src.txt"))
    }

    func testFileUndoStaysAvailableAfterLeavingATextField() throws {
        let (window, table, field) = makeWorkspaceWindow()
        try center.rename(dir.appendingPathComponent("src.txt"), to: dir.appendingPathComponent("renamed-now.txt"))

        XCTAssertTrue(window.makeFirstResponder(field))
        XCTAssertTrue(window.firstResponder is NSText)
        (field.currentEditor() as? NSTextView)?.insertText("xyz", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(validateUndo(on: window).0, "Typing undo stays available while the name field is focused")

        XCTAssertTrue(window.makeFirstResponder(table))
        XCTAssertFalse(window.firstResponder is NSText)
        let (enabled, _) = validateUndo(on: window)
        XCTAssertTrue(enabled, "After inline rename ends, Edit > Undo must offer the file rename again")
        window.undo(nil)
        XCTAssertTrue(exists("src.txt"))
        XCTAssertFalse(exists("renamed-now.txt"))
    }

    func testTextUndoWhileTypingDoesNotUndoTheFileOperation() throws {
        let (window, table, field) = makeWorkspaceWindow()
        try center.rename(dir.appendingPathComponent("src.txt"), to: dir.appendingPathComponent("renamed-now.txt"))

        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.insertText("xyz", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(editor.string, "xyz")

        window.undo(nil)
        XCTAssertEqual(editor.string, "", "⌘Z while typing must undo the text, not the file rename")
        XCTAssertTrue(exists("renamed-now.txt"))
        XCTAssertFalse(exists("src.txt"))

        XCTAssertTrue(window.makeFirstResponder(table))
        window.undo(nil)
        XCTAssertTrue(exists("src.txt"))
    }

    func testLittlePerspaceWindowUndoFollowsTheSamePath() throws {
        let (window, _, _) = makeLittleWindow()
        try center.rename(dir.appendingPathComponent("src.txt"), to: dir.appendingPathComponent("renamed-now.txt"))
        XCTAssertTrue(validateUndo(on: window).0)
        window.undo(nil)
        XCTAssertTrue(exists("src.txt"))
        XCTAssertTrue(validateRedo(on: window).0)
        window.redo(nil)
        XCTAssertTrue(exists("renamed-now.txt"))
    }
}
