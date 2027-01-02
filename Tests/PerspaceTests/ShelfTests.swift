import XCTest
@testable import Perspace

final class ShelfTests: XCTestCase {
    private var dir: URL!
    private var src: URL!
    private var dst: URL!
    private var wasSelfTest = false

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sftests-\(UUID().uuidString)")
            .standardizedFileURL.resolvingSymlinksInPath()
        src = dir.appendingPathComponent("src")
        dst = dir.appendingPathComponent("dst")
        for folder in [src!, dst!] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        // Error dialogs are printed instead of shown (see FileOperationTests)
        wasSelfTest = SelfTest.isRunning
        SelfTest.isRunning = true
    }

    override func tearDownWithError() throws {
        FileOperationCenter.shared.conflictResolver = nil
        FileOperationCenter.shared.undoManager.removeAllActions()
        SelfTest.isRunning = wasSelfTest
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeStore() -> Store { Store(stateDirectory: dir.appendingPathComponent("state")) }

    @discardableResult
    private func file(_ name: String, in folder: URL? = nil, text: String = "hello") throws -> URL {
        let url = (folder ?? src).appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// Waits until the background check has caught up
    private func wait(_ what: String, until condition: @escaping () -> Bool) {
        let done = expectation(description: what)
        func poll() {
            if condition() { done.fulfill() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: poll) }
        }
        poll()
        wait(for: [done], timeout: 10)
    }

    private func transferAll(_ shelf: Shelf, into folder: URL, copy: Bool) {
        let done = expectation(description: "transfer")
        shelf.transferAll(into: LittlePerspaceController.makeModel(startingAt: folder.path), copy: copy) { done.fulfill() }
        wait(for: [done], timeout: 20)
    }

    // MARK: Contents

    func testEachFileIsThereOnceInTheOrderAdded() throws {
        let shelf = Shelf(store: makeStore())
        let a = try file("a.txt"), b = try file("b.txt")
        shelf.add([b, a])
        shelf.add([a, src.appendingPathComponent("x/../b.txt")])
        XCTAssertEqual(shelf.items.map(\.name), ["b.txt", "a.txt"])
    }

    func testStopsAtTheLimit() {
        var state = AppState()
        XCTAssertEqual(state.addToShelf((0..<98).map { "/f\($0)" }), 0)
        // One that's there already doesn't count as not fitting
        XCTAssertEqual(state.addToShelf(["/f0", "/g1", "/g2", "/g3", "/f1"]), 1)
        XCTAssertEqual(state.shelf.count, AppState.shelfLimit)
        XCTAssertEqual(state.shelf.last?.path, "/g2")
    }

    func testIsSavedWithTheSettings() throws {
        let a = try file("a.txt")
        let store = makeStore()
        Shelf(store: store).add([a])
        store.saveNow()
        let reopened = Shelf(store: makeStore())
        XCTAssertEqual(reopened.items.map(\.path), [a.path])
    }

    func testABrokenEntryDoesNotLoseTheOthers() throws {
        let json = #"{"shelf": [{"path": "/a"}, {"nope": 1}, {"path": "/b"}]}"#
        let state = try JSONDecoder().decode(AppState.self, from: Data(json.utf8))
        XCTAssertEqual(state.shelf.map(\.path), ["/a", "/b"])
    }

    func testRemovingAndClearingLeaveTheFilesAlone() throws {
        let shelf = Shelf(store: makeStore())
        let a = try file("a.txt"), b = try file("b.txt")
        shelf.add([a, b])
        shelf.remove([a.path])
        XCTAssertEqual(shelf.items.map(\.name), ["b.txt"])
        shelf.clear()
        XCTAssertTrue(shelf.items.isEmpty)
        XCTAssertTrue(exists(a) && exists(b))
    }

    // MARK: Where the items are

    /// Deleted, or on a disk that isn't connected: the item stays and can be used again once the file is back
    func testAMissingItemComesBack() throws {
        let shelf = Shelf(store: makeStore())
        let a = try file("a.txt"), b = try file("b.txt")
        shelf.add([a, b])
        wait("icons") { shelf.icons.count == 2 }
        try FileManager.default.removeItem(at: a)
        wait("missing") { shelf.missing == [a.path] }
        XCTAssertEqual(shelf.available.map(\.path), [b.path])
        XCTAssertEqual(shelf.items.count, 2)
        try file("a.txt")
        wait("back") { shelf.missing.isEmpty }
        XCTAssertEqual(shelf.available.map(\.path), [a.path, b.path])
    }

    func testFollowsARenamedFile() throws {
        let a = try file("a.txt")
        let item = ShelfItem(path: a.path, bookmark: Shelf.scan([ShelfItem(path: a.path)]).bookmarks[a.path])
        XCTAssertNotNil(item.bookmark)
        let renamed = dst.appendingPathComponent("renamed.txt")
        try FileManager.default.moveItem(at: a, to: renamed)
        let scan = Shelf.scan([item])
        XCTAssertEqual(scan.moved, [a.path: renamed.path])
        XCTAssertTrue(scan.missing.isEmpty)
    }

    func testTwoItemsNeverEndUpAtTheSamePlace() {
        var state = AppState()
        _ = state.addToShelf(["/a", "/b"])
        state.followShelf(["/a": "/b"], bookmarks: [:])
        XCTAssertEqual(state.shelf.map(\.path), ["/b"])
    }

    // MARK: Moving and copying everything

    func testMoveAllEmptiesTheShelf() throws {
        let shelf = Shelf(store: makeStore())
        let a = try file("a.txt"), here = try file("here.txt", in: dst)
        shelf.add([a, here])
        transferAll(shelf, into: dst, copy: false)
        XCTAssertTrue(exists(dst.appendingPathComponent("a.txt")) && !exists(a))
        XCTAssertTrue(exists(here))
        XCTAssertTrue(shelf.items.isEmpty)
    }

    func testCopyAllKeepsTheShelf() throws {
        let shelf = Shelf(store: makeStore())
        let a = try file("a.txt")
        shelf.add([a])
        transferAll(shelf, into: dst, copy: true)
        XCTAssertTrue(exists(dst.appendingPathComponent("a.txt")) && exists(a))
        XCTAssertEqual(shelf.items.map(\.path), [a.path])
    }

    func testASkippedItemStaysOnTheShelf() throws {
        let shelf = Shelf(store: makeStore())
        let a = try file("a.txt"), b = try file("b.txt")
        try file("a.txt", in: dst, text: "other")
        shelf.add([a, b])
        FileOperationCenter.shared.conflictResolver = { _ in (.skip, false) }
        transferAll(shelf, into: dst, copy: false)
        XCTAssertEqual(shelf.items.map(\.path), [a.path])
        XCTAssertTrue(exists(a))
        XCTAssertEqual(try String(contentsOf: dst.appendingPathComponent("a.txt"), encoding: .utf8), "other")
    }

    /// The shelf can hold files of the same name from different folders, one of them from the folder it's copied to
    func testReplacingNeverTrashesAnotherItemOfTheBatch() throws {
        FileOperationCenter.shared.conflictResolver = { _ in (.replace, true) }
        let shelf = Shelf(store: makeStore())
        let a = try file("a.txt", text: "A"), b = try file("a.txt", in: dst, text: "B")
        shelf.add([a, b])
        transferAll(shelf, into: dst, copy: true)
        for url in try FileManager.default.contentsOfDirectory(at: dst, includingPropertiesForKeys: nil) {
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "B", url.lastPathComponent)
        }
        XCTAssertTrue(exists(b))

        // A folder that would be replaced while one of its files is still waiting to be moved
        for parent in [src!, dst!] {
            try FileManager.default.createDirectory(at: parent.appendingPathComponent("folder"), withIntermediateDirectories: true)
        }
        let inside = try file("inside.txt", in: dst.appendingPathComponent("folder"))
        shelf.clear()
        shelf.add([src.appendingPathComponent("folder"), inside])
        transferAll(shelf, into: dst, copy: false)
        XCTAssertTrue(exists(dst.appendingPathComponent("inside.txt")))
        XCTAssertEqual(shelf.items.map(\.path), [src.appendingPathComponent("folder").path])
    }

    /// Moving the folder takes the file inside along
    func testItemsInsideAnotherItemAreNotMovedTwice() {
        let urls = ["/x/folder", "/x/folder/deep/a.txt", "/x/folder 2/b.txt"].map { URL(fileURLWithPath: $0) }
        XCTAssertEqual(Shelf.outermost(urls).map(\.path), ["/x/folder", "/x/folder 2/b.txt"])
    }

    func testItemsInsideAMovedFolderLeaveTheShelfWithIt() throws {
        let shelf = Shelf(store: makeStore())
        let folder = src.appendingPathComponent("folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        shelf.add([folder, try file("inside.txt", in: folder)])
        transferAll(shelf, into: dst, copy: false)
        XCTAssertTrue(exists(dst.appendingPathComponent("folder/inside.txt")))
        XCTAssertTrue(shelf.items.isEmpty)
        // A folder that wasn't moved takes nothing along, nor does one whose name only starts the same
        XCTAssertEqual(Shelf.taken(along: [("/x/f", "/y/f 2")], of: ["/x/f/a", "/x/f b", "/z/f"]), ["/x/f/a", "/y/f 2/a"])
    }

    // MARK: The pile and its list

    func testItIsThereOnlyWithItemsOrDuringADrag() throws {
        let shelf = Shelf(store: makeStore())
        let bar = ShelfView(shelf: shelf)
        XCTAssertFalse(bar.isWanted)
        shelf.add([try file("a.txt")])
        XCTAssertTrue(bar.isWanted)
        shelf.clear()
        XCTAssertFalse(bar.isWanted)
        bar.fileDragOver()
        XCTAssertTrue(bar.isWanted)
        wait("no mouse button is held") { !bar.isWanted }
    }

    func testDeleteKeyTakesTheSelectedItemOffTheShelfOnly() throws {
        let shelf = Shelf(store: makeStore())
        let a = try file("a.txt"), b = try file("b.txt")
        shelf.add([a, b])
        let bar = ShelfView(shelf: shelf)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 70), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = bar
        bar.setOpen(true)
        XCTAssertTrue(window.makeFirstResponder(bar)) // Selects the first item
        let delete = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51))
        bar.keyDown(with: delete)
        XCTAssertEqual(shelf.items.map(\.path), [b.path])
        XCTAssertTrue(exists(a))
    }

    func testARenamedItemStaysSelected() throws {
        let store = makeStore()
        let shelf = Shelf(store: store)
        let a = try file("a.txt"), b = try file("b.txt")
        shelf.add([a, b])
        wait("bookmarks") { store.state.shelf.allSatisfy { $0.bookmark != nil } }
        let bar = ShelfView(shelf: shelf)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 70), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = bar
        bar.setOpen(true)
        XCTAssertTrue(window.makeFirstResponder(bar)) // Selects the first item
        let renamed = src.appendingPathComponent("renamed.txt")
        try FileManager.default.moveItem(at: a, to: renamed)
        wait("followed") { shelf.items.first?.path == renamed.path }
        let delete = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51))
        bar.keyDown(with: delete)
        XCTAssertEqual(shelf.items.map(\.path), [b.path])
        XCTAssertTrue(exists(renamed))
    }

    func testTheListOpensAndClosesAgainWhenEmptied() throws {
        let shelf = Shelf(store: makeStore())
        let bar = ShelfView(shelf: shelf)
        bar.setOpen(true)
        XCTAssertFalse(bar.isOpen) // Nothing to list
        let a = try file("a.txt")
        shelf.add([a])
        XCTAssertFalse(bar.isOpen)
        bar.setOpen(true)
        XCTAssertTrue(bar.isOpen)
        shelf.clear()
        XCTAssertFalse(bar.isOpen || bar.isWanted)
        shelf.add([a])
        XCTAssertFalse(bar.isOpen)
        XCTAssertTrue(bar.isWanted)
    }

    func testClicksBesideTheCardGoToTheFilesBehind() throws {
        let shelf = Shelf(store: makeStore())
        shelf.add([try file("a.txt")])
        let bar = ShelfView(shelf: shelf)
        let size = ShelfLayout.size(.open, items: 1)
        bar.frame = NSRect(origin: .zero, size: size)
        XCTAssertNil(bar.hitTest(NSPoint(x: 40, y: 40))) // Closed: only the pile in the corner
        XCTAssertNotNil(bar.hitTest(NSPoint(x: size.width - 40, y: 40)))
        bar.setOpen(true)
        XCTAssertNotNil(bar.hitTest(NSPoint(x: 40, y: size.height - 30)))
        XCTAssertNil(bar.hitTest(NSPoint(x: 5, y: 40))) // The margin for the shadow
    }

    func testWhiteTextIsReadableOnEveryPresetColor() throws {
        for preset in WorkspaceTheme.presets {
            let theme = WorkspaceTheme(hex: preset.hex, strength: 0.5, symbol: "folder")
            let c = try XCTUnwrap(theme.fill.usingColorSpace(.sRGB))
            func linear(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            let luminance = 0.2126 * linear(c.redComponent) + 0.7152 * linear(c.greenComponent) + 0.0722 * linear(c.blueComponent)
            XCTAssertGreaterThanOrEqual(1.05 / (luminance + 0.05), 4.49, preset.name)
        }
    }

    /// A copy that finishes while the shelf has the keyboard selects the new files behind it
    func testCommandDeleteLeavesTheFilesAloneWhileTheShelfHasTheKeyboard() throws {
        let a = try file("a.txt")
        let shelf = Shelf(store: makeStore())
        shelf.add([a])
        let bar = ShelfView(shelf: shelf)
        let controller = LittlePerspaceController(startingAt: a.deletingLastPathComponent().path)
        let window = try XCTUnwrap(controller.window)
        window.contentView?.addSubview(bar)
        let item = NSMenuItem(title: "", action: #selector(LittlePerspaceController.sfTrash(_:)), keyEquivalent: "")
        func wait(_ done: () -> Bool) {
            let end = Date().addingTimeInterval(5)
            while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        }
        wait { controller.model.items.contains { $0.name == "a.txt" } } // Loading clears the selection
        controller.model.selection = Set(controller.model.items.filter { $0.name == "a.txt" }.map(\.url))
        wait { !controller.content.targetURLs().isEmpty }
        XCTAssertEqual(controller.content.targetURLs().map(\.lastPathComponent), ["a.txt"]) // What ⌘⌫ would trash
        XCTAssertTrue(controller.validateMenuItem(item))
        bar.setOpen(true)
        XCTAssertTrue(window.makeFirstResponder(bar))
        XCTAssertFalse(controller.validateMenuItem(item))
        controller.sfTrash(nil)
        // One of its buttons
        final class Focusable: NSView { override var acceptsFirstResponder: Bool { true } }
        let button = Focusable()
        bar.addSubview(button)
        XCTAssertTrue(window.makeFirstResponder(button))
        XCTAssertFalse(controller.validateMenuItem(item))
        controller.sfTrash(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertTrue(FileManager.default.fileExists(atPath: a.path))
    }

    func testTheListFitsInLittlePerspaceAtItsSmallest() {
        let card = ShelfLayout.cardFrame(.open, items: 20, in: CGRect(x: 0, y: 0, width: 462, height: 218))
        XCTAssertGreaterThanOrEqual(card.minX, 0)
        XCTAssertLessThanOrEqual(card.maxY, 218)
        XCTAssertGreaterThanOrEqual(card.height - ShelfLayout.listChrome, 2 * ShelfLayout.rowHeight - 4)
    }
}
