import AppKit
import XCTest
@testable import Perspace

/// Folders that open while dragged files rest on them: when they open, and where the pane ends up afterwards
class SpringLoadingTestCase: XCTestCase {
    var dir: URL!
    var store: Store!
    var workspaceID: UUID!
    var mouseDown = true
    private var dialogWatch: Timer?

    override func setUpWithError() throws {
        _ = NSApplication.shared
        // These tests run the main run loop, so an unexpected dialog would wait forever for a click: close it and fail instead
        let watch = Timer(timeInterval: 0.1, repeats: true) { _ in
            guard let dialog = NSApp.modalWindow else { return }
            func texts(_ view: NSView) -> [String] {
                [(view as? NSTextField)?.stringValue].compactMap { $0 } + view.subviews.flatMap(texts)
            }
            XCTFail("Unexpected dialog: \(dialog.contentView.map(texts) ?? [])")
            NSApp.abortModal()
        }
        RunLoop.main.add(watch, forMode: .common)
        dialogWatch = watch
        mouseDown = true
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sftests-\(UUID().uuidString)").standardizedFileURL
        for sub in ["files/a/deep/deeper", "files/b"] {
            try FileManager.default.createDirectory(at: dir.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        try Data("x".utf8).write(to: dir.appendingPathComponent("files/a/file.txt"))
        store = Store(stateDirectory: dir.appendingPathComponent("state"))
        store.update { $0.defaultFolders = []; $0.favoriteFolders = [] }
        let ws = store.addWorkspace(named: "A")
        workspaceID = ws.id
        store.updateWorkspace(ws.id) {
            $0.tabs = [FolderTab(path: self.path("a")), FolderTab(path: self.path("b"))]
            $0.tabs[0].selection = ["file.txt"]
            $0.activeTabID = $0.tabs[0].id
        }
    }

    override func tearDownWithError() throws {
        for name in ["viewMode", "iconSize", "sortKey", "sortAscending"] {
            UserDefaults.standard.removeObject(forKey: "\(name).\(workspaceID.uuidString)")
        }
        store.saveNow() // Flush the delayed save before the folder is gone
        store = nil
        dialogWatch?.invalidate()
        // The settings folder stays: a view still being released can hold the store, and its delayed save would report a failure
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("files"))
    }

    func path(_ sub: String) -> String { url(sub).path }
    func url(_ sub: String) -> URL { dir.appendingPathComponent("files/\(sub)").standardizedFileURL }
    func makeLoader(delay: TimeInterval? = 0.05) -> SpringLoader {
        SpringLoader(delay: { delay }, isMouseDown: { [unowned self] in self.mouseDown }, dropGrace: 0.1)
    }

    func spin(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
    func wait(_ what: String, until done: () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
        let end = Date().addingTimeInterval(5)
        while !done(), Date() < end { spin(0.02) }
        XCTAssertTrue(done(), what, file: file, line: line)
    }
}

final class SpringLoaderTests: SpringLoadingTestCase {
    private let a = SpringLoader.Target.folder(.primary, "/a"), b = SpringLoader.Target.folder(.primary, "/b")

    func testOpensAfterRestingAndOnlyOnce() {
        let loader = makeLoader()
        var opened = 0
        for x in 0..<3 { loader.hover(a, at: NSPoint(x: x, y: 0)) { opened += 1 } }
        XCTAssertEqual(opened, 0)
        wait("opened") { opened == 1 }
        loader.hover(a, at: NSPoint(x: 2, y: 0)) { opened += 1 }
        spin(0.2)
        XCTAssertEqual(opened, 1)
    }

    func testMovingOnOrLeavingCancels() {
        let loader = makeLoader(delay: 0.15)
        var opened: [String] = []
        loader.hover(a, at: .zero) { opened.append("a") }
        spin(0.03)
        loader.hover(b, at: NSPoint(x: 0, y: 30)) { opened.append("b") }
        wait("opened b") { !opened.isEmpty }
        spin(0.2)
        XCTAssertEqual(opened, ["b"])

        loader.hover(a, at: NSPoint(x: 0, y: 60)) { opened.append("a") }
        loader.stopHovering()
        spin(0.3)
        XCTAssertEqual(opened, ["b"])
    }

    /// A new folder showing up under a resting cursor must not open by itself
    func testNextFolderNeedsTheCursorToMove() {
        let loader = makeLoader()
        var opened: [String] = []
        loader.hover(a, at: .zero) { opened.append("a") }
        wait("opened a") { opened == ["a"] }
        loader.hover(b, at: .zero) { opened.append("b") }
        spin(0.2)
        XCTAssertEqual(opened, ["a"])
        loader.hover(b, at: NSPoint(x: 20, y: 0)) { opened.append("b") }
        wait("opened b") { opened == ["a", "b"] }
    }

    func testDoesNothingWhenTurnedOffOrReleased() {
        var opened = 0
        makeLoader(delay: nil).hover(a, at: .zero) { opened += 1 }
        let loader = makeLoader()
        loader.hover(a, at: .zero) { opened += 1 }
        mouseDown = false
        spin(0.2)
        XCTAssertEqual(opened, 0)
    }
}

final class SpringBrowsingTests: SpringLoadingTestCase {
    private func makeModel() -> BrowserModel {
        let model = BrowserModel(workspaceID: workspaceID, store: store)
        wait("loaded") { model.displayedPath == self.path("a") }
        return model
    }

    func testRevertRestoresFolderHistoryAndSelection() {
        let model = makeModel()
        model.springOpen(url("a/deep"))
        wait("sprang open") { model.displayedPath == self.path("a/deep") }
        model.springOpen(url("a/deep/deeper"))
        model.revertSpring()
        wait("back") { model.displayedPath == self.path("a") }
        XCTAssertEqual(model.activeTab?.currentPath, path("a"))
        XCTAssertEqual(model.activeTab?.backStack, [])
        XCTAssertEqual(model.selection.map(\.lastPathComponent), ["file.txt"])
    }

    func testKeepingLeavesOneStepBack() {
        let model = makeModel()
        model.springOpen(url("a/deep"))
        model.springOpen(url("a/deep/deeper"))
        model.keepSpring()
        XCTAssertEqual(model.activeTab?.currentPath, path("a/deep/deeper"))
        XCTAssertEqual(model.activeTab?.backStack, [path("a")])
        model.revertSpring() // Nothing left to revert
        XCTAssertEqual(model.activeTab?.currentPath, path("a/deep/deeper"))
    }

    func testRevertReturnsToTheFirstTab() {
        let model = makeModel(), tabs = model.tabs
        model.springOpen(url("a/deep"))
        model.springSelect(tabs[1].id)
        XCTAssertEqual(model.activeTab?.id, tabs[1].id)
        model.revertSpring()
        XCTAssertEqual(model.activeTab?.id, tabs[0].id)
        XCTAssertEqual(model.activeTab?.currentPath, path("a"))
    }

    func testDroppingInAnotherTabStaysThereAndPutsTheFirstOneBack() {
        let model = makeModel(), tabs = model.tabs
        model.springOpen(url("a/deep"))
        model.springSelect(tabs[1].id)
        model.keepSpring()
        XCTAssertEqual(model.activeTab?.id, tabs[1].id)
        XCTAssertEqual(model.tabs[0].currentPath, path("a"))
        XCTAssertEqual(model.tabs[0].backStack, [])
    }

    /// e.g. dropping a folder into the sidebar opens it as a new tab: don't pull the pane away from it
    func testRevertLeavesATabOpenedMeanwhile() {
        let model = makeModel(), tabs = model.tabs
        model.springSelect(tabs[1].id)
        model.addTabs([url("a/deep")])
        let added = model.activeTab?.id
        model.revertSpring()
        XCTAssertEqual(model.activeTab?.id, added)
    }

    func testReleasingElsewhereGoesBackAndDroppingStays() {
        let model = makeModel()
        for dropped in [false, true] {
            mouseDown = true
            let loader = makeLoader()
            loader.hover(.folder(.primary, path("a/deep")), at: .zero) { loader.open(self.url("a/deep"), in: model) }
            wait("sprang open") { model.activeTab?.currentPath == self.path("a/deep") }
            if dropped { loader.dropped(in: model) }
            mouseDown = false
            spin(0.6)
            XCTAssertEqual(model.activeTab?.currentPath, path(dropped ? "a/deep" : "a"))
        }
    }
}

final class SpringDragTests: SpringLoadingTestCase {
    /// The file list's own drag callbacks: resting on a row opens it, and a drop goes to the folder that was highlighted
    /// even if the rows have changed since
    func testRestingOnARowOpensItAndDropsThere() throws {
        let model = BrowserModel(workspaceID: workspaceID, store: store)
        model.viewMode = .list
        let chrome = ChromeState(theme: WorkspaceTheme.of(id: workspaceID), springLoader: makeLoader())
        let content = FileContentViewController(model: model, chrome: chrome)
        let table = try XCTUnwrap(Self.find(FileTableView.self, in: content.view))
        wait("listed") { table.numberOfRows == 2 } // deep, file.txt

        let file = url("b/drag.txt")
        try Data("x".utf8).write(to: file)
        let info = FakeDraggingInfo(files: [file])
        let operation = content.tableView(table, validateDrop: info, proposedRow: 0, proposedDropOperation: .on)
        XCTAssertFalse(operation.isEmpty)
        wait("sprang open") { model.displayedPath == self.path("a/deep") && table.numberOfRows == 1 }

        // Row 0 is now "deeper", but what was highlighted is "deep"
        XCTAssertTrue(content.tableView(table, acceptDrop: info, row: 0, dropOperation: .on))
        wait("moved") { FileManager.default.fileExists(atPath: self.path("a/deep/drag.txt")) }
        mouseDown = false
        spin(0.4)
        XCTAssertEqual(model.activeTab?.currentPath, path("a/deep"))
    }

    func testFilesOverASidebarRowStillReachTheList() {
        final class Destination: NSView {
            var calls: [String] = []
            override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { calls.append("entered"); return .copy }
            override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { calls.append("updated"); return .copy }
            override func draggingExited(_ sender: NSDraggingInfo?) { calls.append("exited") }
            override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { calls.append("prepare"); return true }
            override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { calls.append("perform"); return true }
        }
        let list = Destination(), cell = NSView(), row = SidebarRowHandle()
        list.registerForDraggedTypes([.fileURL])
        list.addSubview(cell)
        cell.addSubview(row)
        XCTAssertTrue(row.registeredDraggedTypes.isEmpty, "Rows that aren't folders take no part in file drags")
        row.springTabID = UUID()
        XCTAssertEqual(row.registeredDraggedTypes, [.fileURL])
        var over: [Bool] = []
        row.onFilesOver = { over.append($0) }

        let info = FakeDraggingInfo(files: [url("a")])
        XCTAssertEqual(row.draggingEntered(info), .copy)
        XCTAssertEqual(row.draggingUpdated(info), .copy)
        row.draggingExited(info)
        XCTAssertTrue(row.prepareForDragOperation(info))
        XCTAssertTrue(row.performDragOperation(info))
        XCTAssertEqual(list.calls, ["entered", "updated", "exited", "prepare", "perform"])
        XCTAssertEqual(over, [true, false, false])
    }

    private static func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for sub in view.subviews { if let match = find(type, in: sub) { return match } }
        return nil
    }
}

private final class FakeDraggingInfo: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    var draggingLocation = NSPoint.zero
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { [.move, .copy] }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    init(files: [URL]) {
        draggingPasteboard = NSPasteboard(name: NSPasteboard.Name("PerspaceTests-\(UUID().uuidString)"))
        super.init()
        draggingPasteboard.clearContents()
        draggingPasteboard.writeObjects(files as [NSURL])
    }

    deinit { draggingPasteboard.releaseGlobally() }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    func resetSpringLoading() {}
}
