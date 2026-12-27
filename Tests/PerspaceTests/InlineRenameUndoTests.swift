import AppKit
import XCTest
@testable import Perspace

/// Renaming in place, in a real workspace window: Undo must act on file steps again once text editing ends
final class InlineRenameUndoTests: XCTestCase {
    private var dir: URL!
    private var root: URL!
    private var store: Store!
    private var workspaceID: UUID!
    private var window: WorkspaceWindow!
    private var content: FileContentViewController!
    private var model: BrowserModel!
    private let undo = FileOperationCenter.shared.undoManager
    private var wasSelfTest = false

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sftests-\(UUID().uuidString)").standardizedFileURL
        root = dir.appendingPathComponent("root")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = Store(stateDirectory: dir.appendingPathComponent("state"))
        store.update { $0.defaultFolders = [] }
        workspaceID = store.addWorkspace(named: "A").id
        let tab = FolderTab(path: root.path)
        store.updateWorkspace(workspaceID) { $0.tabs = [tab]; $0.activeTabID = tab.id }
        wasSelfTest = SelfTest.isRunning
        SelfTest.isRunning = true
        undo.removeAllActions()

        model = BrowserModel(workspaceID: workspaceID, pane: .primary, store: store)
        content = FileContentViewController(model: model, chrome: ChromeState(theme: WorkspaceTheme.of(id: workspaceID)))
        window = WorkspaceWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                                 styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = content
        window.setContentSize(NSSize(width: 900, height: 600))
        window.layoutIfNeeded()
    }

    override func tearDownWithError() throws {
        window.close()
        window = nil
        content = nil
        model = nil
        undo.removeAllActions()
        SelfTest.isRunning = wasSelfTest
        for name in ["viewMode", "iconSize", "sortKey", "sortAscending"] {
            UserDefaults.standard.removeObject(forKey: "\(name).\(workspaceID.uuidString)")
        }
        store.saveNow()
        store = nil
        try? FileManager.default.removeItem(at: dir)
    }

    private func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: root.appendingPathComponent(name).path) }

    private func waitUntil(_ what: String, _ condition: @escaping () -> Bool) {
        let done = expectation(for: NSPredicate { _, _ in condition() }, evaluatedWith: nil)
        done.expectationDescription = what
        wait(for: [done], timeout: 10)
    }

    /// The undo steps for making and naming the file must both survive the end of text editing.
    /// (Undoing the creation itself moves the file to the Trash, which the SF_SELFTEST run covers.)
    private func checkNamingANewFile(in window: NSWindow, _ content: FileContentViewController, _ model: BrowserModel) throws {
        content.newFile(withExtension: "txt")
        waitUntil("renaming started") { window.firstResponder is NSTextView }
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        editor.insertText("notes", replacementRange: editor.selectedRange())
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        waitUntil("renamed") { self.exists("notes.txt") && model.items.contains { $0.name == "notes.txt" } }

        XCTAssertFalse(window.firstResponder is NSText, "Focus goes back to the file list")
        // Through the window, as Edit > Undo and ⌘Z do: it must act on the file steps again, not on the text that was typed
        let item = NSMenuItem(title: "", action: Selector(("undo:")), keyEquivalent: "")
        XCTAssertTrue(window.validateMenuItem(item), "Edit > Undo is enabled")
        XCTAssertEqual(undo.undoActionName, L("Rename"))
        window.perform(item.action, with: nil)
        XCTAssertFalse(exists("notes.txt"))
        XCTAssertTrue(exists("\(L("untitled")).txt"), "⌘Z undoes the name first")
        XCTAssertTrue(window.validateMenuItem(item), "The step that made the file is still there")
        XCTAssertEqual(undo.undoActionName, L("New File"))
    }

    /// While the name is being typed, Undo belongs to the text, not to the files
    func testUndoWhileNamingActsOnTheText() throws {
        content.newFile(withExtension: "txt")
        waitUntil("renaming started") { self.window.firstResponder is NSTextView }
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        let original = editor.string
        editor.insertText("notes", replacementRange: editor.selectedRange())
        XCTAssertEqual(editor.string, "notes.txt")
        let item = NSMenuItem(title: "", action: Selector(("undo:")), keyEquivalent: "")
        XCTAssertTrue(window.validateMenuItem(item))
        window.perform(item.action, with: nil)
        XCTAssertEqual(editor.string, original)
        XCTAssertTrue(exists(original), "The new file is left alone")
        XCTAssertEqual(undo.undoActionName, L("New File"))
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    }

    func testNamingANewFileKeepsUndoInListView() throws {
        model.viewMode = .list
        try checkNamingANewFile(in: window, content, model)
    }

    func testNamingANewFileKeepsUndoInIconView() throws {
        model.viewMode = .icons
        try checkNamingANewFile(in: window, content, model)
    }

    func testNamingANewFileKeepsUndoInLittlePerspace() throws {
        let little = LittlePerspaceController(startingAt: root.path)
        let panel = try XCTUnwrap(little.window)
        panel.delegate = nil // Closing it mustn't save this folder as the one to open next time
        defer { panel.close() }
        panel.layoutIfNeeded()
        try checkNamingANewFile(in: panel, little.content, little.model)
    }
}
