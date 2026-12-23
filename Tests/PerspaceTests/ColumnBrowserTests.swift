import AppKit
import XCTest
@testable import Perspace

final class ColumnPathTests: XCTestCase {
    func testChainListsEveryFolderDownToTheCurrentOne() {
        XCTAssertEqual(ColumnPath.chain(from: "/a", to: "/a/b/c"), ["/a", "/a/b", "/a/b/c"])
        XCTAssertEqual(ColumnPath.chain(from: "/", to: "/a/b"), ["/", "/a", "/a/b"])
        XCTAssertEqual(ColumnPath.chain(from: "/a", to: "/a"), ["/a"])
        XCTAssertEqual(ColumnPath.chain(from: "/a", to: "/ab"), ["/ab"], "A folder whose name shares the prefix isn't inside")
    }

    func testBaseStaysWhileBrowsingBelowIt() {
        XCTAssertEqual(ColumnPath.base(previous: nil, root: "/r", current: "/r/x/y"), "/r")
        XCTAssertEqual(ColumnPath.base(previous: "/r", root: "/r", current: "/r/x"), "/r")
        // Going above the tab's folder moves the first column up, and coming back down keeps it there
        XCTAssertEqual(ColumnPath.base(previous: "/r", root: "/r", current: "/"), "/")
        XCTAssertEqual(ColumnPath.base(previous: "/", root: "/r", current: "/r/x"), "/")
        // Somewhere else entirely
        XCTAssertEqual(ColumnPath.base(previous: "/r", root: "/r", current: "/other/x"), "/other/x")
        XCTAssertEqual(ColumnPath.base(previous: "/other/x", root: "/r", current: "/r/x"), "/r")
    }
}

/// Drives the real column view in an offscreen window
final class ColumnBrowserTests: XCTestCase {
    private var dir: URL!
    private var root: URL!
    private var store: Store!
    private var workspaceID: UUID!
    private var window: NSWindow!
    private var model: BrowserModel!
    private var controller: FileContentViewController!

    private var browser: ColumnBrowser { controller.columnBrowser }
    private var names: [String] { browser.columns.map { ($0.path as NSString).lastPathComponent } }

    override func setUpWithError() throws {
        _ = NSApplication.shared
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sftests-\(UUID().uuidString)").standardizedFileURL
        root = dir.appendingPathComponent("root")
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("one/two/three"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("empty"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: root.appendingPathComponent("one/inside.txt"))
        try Data("x".utf8).write(to: root.appendingPathComponent("top.txt"))
        store = Store(stateDirectory: dir.appendingPathComponent("state"))
        store.update { $0.defaultFolders = [] }
        workspaceID = store.addWorkspace(named: "A").id
        let tab = FolderTab(path: root.path)
        store.updateWorkspace(workspaceID) { $0.tabs = [tab]; $0.activeTabID = tab.id }

        model = BrowserModel(workspaceID: workspaceID, store: store)
        model.viewMode = .columns
        controller = FileContentViewController(model: model, chrome: ChromeState(theme: WorkspaceTheme(hex: "#3B8FE8", strength: 0.5, symbol: "folder.fill")))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 1000, height: 600))
        window.layoutIfNeeded()
        waitUntil("the folder is listed") { self.browser.columns.first?.rows.count == 3 }
    }

    override func tearDownWithError() throws {
        window.contentViewController = nil
        window.close()
        controller = nil
        model = nil
        UserDefaults.standard.removeObject(forKey: "viewMode.\(workspaceID.uuidString)")
        store.saveNow()
        store = nil
        try? FileManager.default.removeItem(at: dir)
    }

    private func waitUntil(_ what: String, _ condition: @escaping () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date(timeIntervalSinceNow: 10)
        while !condition() {
            guard Date() < deadline else { return XCTFail("Timed out waiting until \(what)", file: file, line: line) }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        }
    }

    /// Selects a row as a click would (the table reports it like any user change)
    private func click(_ name: String, column: Int) throws {
        let target = browser.columns[column]
        let row = try XCTUnwrap(target.rows.firstIndex { $0.name == name })
        target.table.selectRowIndexes([row], byExtendingSelection: false)
    }

    private func press(_ keyCode: UInt16) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode))
        controller.activeView.keyDown(with: event)
    }

    private func openOne() throws {
        try click("one", column: 0)
        waitUntil("the selected folder is listed in the next column") { self.browser.columns.count == 2 && self.browser.columns[1].rows.count == 2 }
    }

    func testSelectingAFolderListsItInTheNextColumnWithoutLeaving() throws {
        try openOne()
        XCTAssertEqual(names, ["root", "one"])
        XCTAssertEqual(browser.activeIndex, 0)
        XCTAssertEqual(model.currentURL?.path, root.path)

        try click("top.txt", column: 0)
        waitUntil("the next column is gone") { self.names == ["root"] }
    }

    /// The clicked item must be the selection immediately: a ⌘⌫ right after the click must not act on the folder selected before
    func testClickingInTheNextColumnTakesEffectAtOnce() throws {
        try openOne()
        try click("inside.txt", column: 1)
        XCTAssertEqual(model.currentURL?.path, root.appendingPathComponent("one").path)
        XCTAssertEqual(controller.targetURLs().map(\.lastPathComponent), ["inside.txt"])
        XCTAssertEqual(browser.activeIndex, 1)
        XCTAssertEqual(browser.columns[0].selectedURLs.map(\.lastPathComponent), ["one"], "The open folder stays highlighted")
        XCTAssertTrue(model.canGoBack)

        // The background read that follows changes nothing
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
        XCTAssertEqual(controller.targetURLs().map(\.lastPathComponent), ["inside.txt"])
        XCTAssertEqual(names, ["root", "one"])
    }

    func testClickingAnEarlierColumnGoesBackThere() throws {
        try openOne()
        try click("two", column: 1)
        waitUntil("the third column is listed") { self.names == ["root", "one", "two"] && self.browser.columns[2].rows.count == 1 }
        try click("empty", column: 0)
        XCTAssertEqual(model.currentURL?.path, root.path)
        XCTAssertEqual(controller.targetURLs().map(\.lastPathComponent), ["empty"])
        waitUntil("the clicked folder replaces the other columns") { self.names == ["root", "empty"] && self.browser.columns[1].isLoaded }
    }

    func testArrowKeysMoveBetweenColumns() throws {
        try openOne()
        try press(124)
        XCTAssertEqual(model.currentURL?.lastPathComponent, "one")
        XCTAssertEqual(controller.targetURLs().map(\.lastPathComponent), ["two"], "→ selects the first item")
        try press(123)
        XCTAssertEqual(model.currentURL?.path, root.path)
        XCTAssertEqual(controller.targetURLs().map(\.lastPathComponent), ["one"], "← selects the folder we were in")
        try press(123)
        XCTAssertEqual(model.currentURL?.path, root.path, "← in the first column stays")
    }

    func testTheOtherColumnsFollowChangesOnDisk() throws {
        try openOne()
        try Data("x".utf8).write(to: root.appendingPathComponent("one/new.txt"))
        waitUntil("the new file shows up in the column that isn't current") { self.browser.columns[1].rows.contains { $0.name == "new.txt" } }
        XCTAssertEqual(browser.activeIndex, 0)
    }

    func testOnlyColumnsOnScreenAreRead() throws {
        window.setContentSize(NSSize(width: 260, height: 600))
        window.layoutIfNeeded()
        model.navigate(to: root.appendingPathComponent("one/two/three"))
        waitUntil("the deep folder is shown") { self.names == ["root", "one", "two", "three"] && self.browser.activeIndex == 3 }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
        XCTAssertFalse(browser.columns[1].isLoaded, "Scrolled out of view: not read")
        browser.scrollView.contentView.scroll(to: .zero)
        waitUntil("scrolling back reads it") { self.browser.columns[0].isLoaded && self.browser.columns[0].rows.count == 3 }
    }

    func testSwitchingToListAndBackKeepsTheFirstColumn() throws {
        model.navigate(to: root.appendingPathComponent("one/two"))
        waitUntil("the columns lead to the folder") { self.names == ["root", "one", "two"] }
        model.viewMode = .list
        waitUntil("the columns are gone") { self.browser.columns.isEmpty }
        model.viewMode = .columns
        waitUntil("the columns are back") { self.names == ["root", "one", "two"] }
    }
}
