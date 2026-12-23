import XCTest
@testable import Perspace

final class FolderMovesTests: XCTestCase {
    func testMapsTheFolderAndWhatIsInsideIt() {
        let moved = FolderMoves(moves: ["/a": "/b"])
        XCTAssertEqual(moved.map("/a"), "/b")
        XCTAssertEqual(moved.map("/a/x/y"), "/b/x/y")
        XCTAssertEqual(moved.map("/ab"), "/ab", "A different folder whose name shares the prefix")
        XCTAssertEqual(moved.map("/"), "/")
    }

    func testDeepestMoveWinsAndEachPathIsMappedOnce() {
        let nested = FolderMoves(moves: ["/a": "/b", "/a/x": "/c"])
        XCTAssertEqual(nested.map("/a/x/1"), "/c/1")
        XCTAssertEqual(nested.map("/a/y"), "/b/y")
        let chain = FolderMoves(moves: ["/a": "/b", "/b": "/c"])
        XCTAssertEqual(chain.map("/a"), "/b", "A folder that took over another's old name isn't mixed up with it")
        XCTAssertEqual(chain.map("/b"), "/c")
    }

    func testEverythingFollows() throws {
        var s = AppState()
        s.defaultFolders = ["/p/fav"]
        s.favoriteFolders = ["/p/fav", "/other"]
        s.favoriteSymbols = ["/p/fav": "star"]
        var ws = Workspace(name: "A")
        var tab = FolderTab(path: "/p/work")
        tab.currentPath = "/p/work/src"
        tab.backStack = ["/p/work", "/other"]
        tab.forwardStack = ["/p/work/src/deep"]
        tab.selection = ["main.swift"]
        ws.tabs = [tab, FolderTab(path: "/p/closed")]
        ws.syncPinned(s.favoriteFolders)
        ws.activeTabID = tab.id
        s.workspaces = [ws]
        let view = WorkspaceView(copying: ws)
        s.views = [view]
        s.closeTab(ws.tabs.first { $0.rootPath == "/p/closed" }!.id, in: ws.id)
        let pinnedID = s.workspaces[0].tabs[0].id

        s.followMoves(FolderMoves(moves: ["/p": "/q"]))

        for seen in [s.workspace(ws.id)!, s.workspace(ws.id, view: view.id)!] {
            let t = try XCTUnwrap(seen.tabs.first { $0.id == tab.id })
            XCTAssertEqual(t.rootPath, "/q/work")
            XCTAssertEqual(t.currentPath, "/q/work/src")
            XCTAssertEqual(t.backStack, ["/q/work", "/other"])
            XCTAssertEqual(t.forwardStack, ["/q/work/src/deep"])
            XCTAssertEqual(t.selection, ["main.swift"])
            XCTAssertEqual(seen.activeTabID, tab.id)
        }
        XCTAssertEqual(s.favoriteFolders, ["/q/fav", "/other"])
        XCTAssertEqual(s.defaultFolders, ["/q/fav"])
        XCTAssertEqual(s.favoriteSymbols, ["/q/fav": "star"])
        XCTAssertEqual(s.workspaces[0].tabs[0].id, pinnedID, "The favorite's tab is kept, not replaced")
        XCTAssertEqual(s.workspaces[0].tabs[0].rootPath, "/q/fav")
        XCTAssertEqual(s.recentlyClosed.first?.tab.rootPath, "/q/closed")
        XCTAssertEqual(s.recentlyClosed.first?.viewPositions.first?.position.currentPath, "/q/closed")
    }

    func testFixedFoldersAreNotTracked() {
        var s = AppState()
        s.favoriteFolders = [NSHomeDirectory(), NSHomeDirectory() + "/Downloads", NSHomeDirectory() + "/Downloads/Sub"]
        XCTAssertEqual(s.trackedFolderPaths, [NSHomeDirectory() + "/Downloads/Sub"])
    }

    func testABrokenBookmarkOnlySkipsItself() throws {
        let json = #"{"folderBookmarks": {"/a": {"data": "AAAA", "fileNumber": 1, "created": 2}, "/b": 3}}"#
        let s = try JSONDecoder().decode(AppState.self, from: Data(json.utf8))
        XCTAssertEqual(Array(s.folderBookmarks.keys), ["/a"])
    }

    func testTrash() {
        XCTAssertTrue(FolderBookmark.isInTrash("/Users/a/.Trash/x"))
        XCTAssertTrue(FolderBookmark.isInTrash("/Volumes/USB/.Trashes/501/x"))
        XCTAssertFalse(FolderBookmark.isInTrash("/Users/a/Trash/x"))
    }
}

/// Real folders renamed and moved on disk
final class FolderFollowerTests: XCTestCase {
    private var dir: URL!
    private var store: Store!
    private var workspaceID: UUID!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        dir = fm.temporaryDirectory.appendingPathComponent("sftests-\(UUID().uuidString)").standardizedFileURL
        for name in ["work/src", "elsewhere"] {
            try fm.createDirectory(at: dir.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        store = Store(stateDirectory: dir.appendingPathComponent("state"))
        store.update { $0.defaultFolders = []; $0.favoriteFolders = [] }
        workspaceID = store.addWorkspace(named: "A").id
        let tab = FolderTab(path: path("work"))
        store.updateWorkspace(workspaceID) { $0.tabs = [tab]; $0.activeTabID = tab.id }
    }

    override func tearDownWithError() throws {
        store.saveNow() // Flush the scheduled save before the folder goes away
        store = nil
        try? fm.removeItem(at: dir)
    }

    private func path(_ name: String) -> String { dir.appendingPathComponent(name).path }
    private func move(_ from: String, _ to: String) throws { try fm.moveItem(atPath: path(from), toPath: path(to)) }
    private var tab: FolderTab { store.workspace(workspaceID)!.tabs[0] }

    private func scan() -> FolderFollower.Scan {
        FolderFollower.scan(store.state.trackedFolderPaths, bookmarks: store.state.folderBookmarks)
    }

    private func waitUntil(_ what: String, _ condition: @escaping () -> Bool) {
        let done = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
        done.expectationDescription = what
        wait(for: [done], timeout: 15)
    }

    func testFollowsARename() throws {
        XCTAssertFalse(store.follow(scan()))
        XCTAssertNotNil(store.state.folderBookmarks[path("work")])
        XCTAssertTrue(scan().bookmarks.isEmpty, "A current bookmark isn't made again")

        try move("work", "renamed")
        XCTAssertTrue(store.follow(scan()))
        XCTAssertEqual(tab.rootPath, path("renamed"))
        XCTAssertEqual(tab.currentPath, path("renamed"))
        XCTAssertEqual(Array(store.state.folderBookmarks.keys), [path("renamed")])

        // And again, from the renewed bookmark
        try move("renamed", "elsewhere/again")
        XCTAssertTrue(store.follow(scan()))
        XCTAssertEqual(tab.rootPath, path("elsewhere/again"))
    }

    /// Renamed while Perspace wasn't running: the bookmark comes from the settings file
    func testFollowsAfterRelaunch() throws {
        store.follow(scan())
        store.saveNow()
        try move("work", "renamed")
        store = Store(stateDirectory: dir.appendingPathComponent("state"))
        XCTAssertTrue(store.follow(scan()))
        XCTAssertEqual(tab.rootPath, path("renamed"))
    }

    func testFollowsWhenAFolderAboveIsRenamed() throws {
        store.updateWorkspace(workspaceID) { [self] in $0.tabs[0].rootPath = path("work/src"); $0.tabs[0].currentPath = path("work/src") }
        store.follow(scan())
        try move("work", "renamed")
        XCTAssertTrue(store.follow(scan()))
        XCTAssertEqual(tab.rootPath, path("renamed/src"))
    }

    func testFollowsAChangeOfCaseOnly() throws {
        store.follow(scan())
        try move("work", "work-tmp")
        try move("work-tmp", "Work")
        XCTAssertTrue(store.follow(scan()))
        XCTAssertEqual(tab.rootPath, path("Work"))
        XCTAssertTrue(scan().moved.isEmpty)
    }

    func testFollowsAChangeOfCaseAbove() throws {
        store.updateWorkspace(workspaceID) { [self] in $0.tabs[0].rootPath = path("work/src"); $0.tabs[0].currentPath = path("work/src") }
        store.follow(scan())
        try move("work", "work-tmp")
        try move("work-tmp", "Work")
        XCTAssertTrue(store.follow(scan()))
        XCTAssertEqual(tab.rootPath, path("Work/src"))
    }

    func testStaysWhenAnotherFolderTookThePlace() throws {
        store.follow(scan())
        let old = store.state.folderBookmarks[path("work")]
        try move("work", "work.old")
        try fm.createDirectory(atPath: path("work"), withIntermediateDirectories: true)
        XCTAssertFalse(store.follow(scan()))
        XCTAssertEqual(tab.rootPath, path("work"))
        XCTAssertNotEqual(store.state.folderBookmarks[path("work")], old, "From now on the new folder is the one to follow")
    }

    func testDeletedOrTrashedIsNotFollowed() throws {
        store.follow(scan())
        try fm.createDirectory(atPath: path(".Trash"), withIntermediateDirectories: true)
        try move("work", ".Trash/work")
        XCTAssertFalse(store.follow(scan()))
        XCTAssertEqual(tab.rootPath, path("work"))
        XCTAssertNotNil(store.state.folderBookmarks[path("work")], "Kept, in case it's put back somewhere")
        try fm.removeItem(atPath: path(".Trash/work"))
        XCTAssertFalse(store.follow(scan()))
    }

    /// The window showing the folder reloads from its new place, instead of saying it can't find it
    func testOpenWindowFollows() throws {
        try Data("x".utf8).write(to: dir.appendingPathComponent("work/file.txt"))
        store.follow(scan())
        let model = BrowserModel(workspaceID: workspaceID, store: store)
        waitUntil("loaded") { model.displayedPath == self.path("work") }
        try move("work", "renamed")
        waitUntil("followed") { model.displayedPath == self.path("renamed") }
        XCTAssertNil(model.missingPath)
        XCTAssertEqual(Set(model.items.map(\.name)), ["file.txt", "src"])
    }

    /// The subfolder being browsed is renamed: stay in it, with the history, rather than going back to the tab's first folder
    func testOpenWindowStaysInARenamedSubfolder() throws {
        store.updateWorkspace(workspaceID) { [self] in $0.tabs[0].currentPath = path("work/src"); $0.tabs[0].backStack = [path("work")] }
        store.follow(scan())
        let model = BrowserModel(workspaceID: workspaceID, store: store)
        waitUntil("loaded") { model.displayedPath == self.path("work/src") }
        try move("work/src", "work/sources")
        waitUntil("followed") { model.displayedPath == self.path("work/sources") }
        XCTAssertEqual(tab.rootPath, path("work"))
        XCTAssertEqual(tab.backStack, [path("work")])
    }

    /// With no window showing the folder, the running follower notices by itself, also when a folder above it is renamed
    func testRunningFollowerNotices() throws {
        store.updateWorkspace(workspaceID) { [self] in $0.tabs[0].rootPath = path("work/src"); $0.tabs[0].currentPath = path("work/src") }
        let follower = FolderFollower(store: store)
        follower.start()
        waitUntil("bookmarked") { self.store.state.folderBookmarks[self.path("work/src")] != nil }
        try move("work", "renamed")
        waitUntil("followed") { self.tab.rootPath == self.path("renamed/src") }
        withExtendedLifetime(follower) {}
    }
}
