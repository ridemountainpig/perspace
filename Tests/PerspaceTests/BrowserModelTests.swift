import XCTest
@testable import Perspace

private func item(_ name: String, dir: Bool = false, size: Int64? = nil, modified: TimeInterval? = nil,
                  kind: String = "", rank: Int) -> FileItem {
    FileItem(url: URL(fileURLWithPath: "/tmp/\(name)"), name: name, isDirectory: dir, isPackage: false,
             modified: modified.map(Date.init(timeIntervalSince1970:)), size: dir ? nil : size, kind: kind,
             isHidden: false, location: nil, nameRank: rank)
}

final class BrowserSortTests: XCTestCase {
    // nameRank is the order by name: a < b < docs < z
    private let a = item("a.txt", size: 30, modified: 300, kind: "Text", rank: 0)
    private let b = item("b.png", size: 10, modified: 100, kind: "Image", rank: 1)
    private let docs = item("docs", dir: true, modified: 200, rank: 2)
    private let z = item("z.txt", size: 20, modified: 400, kind: "Text", rank: 3)

    private func names(_ key: SortKey, asc: Bool = true, foldersFirst: Bool = true, sizes: [URL: Int64] = [:]) -> [String] {
        BrowserModel.sorted([z, docs, b, a], by: key, ascending: asc, foldersFirst: foldersFirst, sizes: sizes).map(\.name)
    }

    func testByName() {
        XCTAssertEqual(names(.name), ["docs", "a.txt", "b.png", "z.txt"])
        XCTAssertEqual(names(.name, foldersFirst: false), ["a.txt", "b.png", "docs", "z.txt"])
    }

    /// Folders stay on top whatever the direction (same as Finder)
    func testFoldersFirstIgnoresDirection() {
        XCTAssertEqual(names(.name, asc: false), ["docs", "z.txt", "b.png", "a.txt"])
        XCTAssertEqual(names(.name, asc: false, foldersFirst: false), ["z.txt", "docs", "b.png", "a.txt"])
    }

    func testByModified() {
        XCTAssertEqual(names(.modified, foldersFirst: false), ["b.png", "docs", "a.txt", "z.txt"])
        XCTAssertEqual(names(.modified, asc: false, foldersFirst: false), ["z.txt", "a.txt", "docs", "b.png"])
    }

    func testBySizeUsesComputedFolderSizes() {
        XCTAssertEqual(names(.size, foldersFirst: false), ["docs", "b.png", "z.txt", "a.txt"], "Folders whose size isn't computed yet sort smallest")
        XCTAssertEqual(names(.size, foldersFirst: false, sizes: [docs.url: 25]), ["b.png", "z.txt", "docs", "a.txt"])
    }

    /// Equal keys fall back to name order in both directions, so the list doesn't reshuffle
    func testTiesBreakByName() {
        let x = item("x", size: 5, rank: 1), y = item("y", size: 5, rank: 0)
        for asc in [true, false] {
            XCTAssertEqual(BrowserModel.sorted([x, y], by: .size, ascending: asc, foldersFirst: false, sizes: [:]).map(\.name), ["y", "x"])
        }
    }

    func testByKindGroupsFoldersUnderTheirDisplayedKind() {
        let sorted = names(.kind, foldersFirst: false)
        XCTAssertEqual(sorted.filter { $0.hasSuffix(".txt") }, ["a.txt", "z.txt"])
        let text = sorted.firstIndex(of: "a.txt")!, image = sorted.firstIndex(of: "b.png")!
        XCTAssertLessThan(image, text, "Image sorts before Text")
        XCTAssertEqual(sorted.firstIndex(of: "z.txt"), text + 1, "Items of the same kind stay together")
    }
}

final class SidebarSlotsTests: XCTestCase {
    private let a = FolderTab(path: "/a"), b = FolderTab(path: "/b"), c = FolderTab(path: "/c"), d = FolderTab(path: "/d")

    private func ids(_ slots: [[FolderTab]]) -> [[UUID]] { slots.map { $0.map(\.id) } }

    func testNoSplitIsOneSlotPerTab() {
        XCTAssertEqual(ids(BrowserModel.sidebarSlots([a, b, c], primary: a.id, secondary: nil)), [[a.id], [b.id], [c.id]])
    }

    func testSplitGroupsAtTheEarlierPositionWithLeftPaneOnTop() {
        XCTAssertEqual(ids(BrowserModel.sidebarSlots([a, b, c, d], primary: b.id, secondary: d.id)), [[a.id], [b.id, d.id], [c.id]])
        XCTAssertEqual(ids(BrowserModel.sidebarSlots([a, b, c, d], primary: d.id, secondary: b.id)), [[a.id], [d.id, b.id], [c.id]],
                       "When the right pane's tab comes first, the group stays at the earlier position with the left pane on top")
    }

    func testInvalidSplitFallsBackToPlainList() {
        XCTAssertEqual(BrowserModel.sidebarSlots([a, b], primary: a.id, secondary: a.id).count, 2)
        XCTAssertEqual(BrowserModel.sidebarSlots([a, b], primary: a.id, secondary: UUID()).count, 2)
    }
}

final class SelectionNamesTests: XCTestCase {
    func testOnlyItemsDirectlyInTheFolderSortedAndCapped() {
        let urls: Set<URL> = [URL(fileURLWithPath: "/data/b.txt"), URL(fileURLWithPath: "/data/a.txt"),
                              URL(fileURLWithPath: "/data/sub/deep.txt"), URL(fileURLWithPath: "/other/c.txt")]
        XCTAssertEqual(BrowserModel.selectionNames(urls, in: "/data"), ["a.txt", "b.txt"])
        XCTAssertEqual(BrowserModel.selectionNames(urls, in: "/data", limit: 1), ["a.txt"])
        XCTAssertTrue(BrowserModel.selectionNames([], in: "/data").isEmpty)
    }
}

/// Navigation and tab handling through a model backed by its own Store (never the real settings)
final class BrowserNavigationTests: XCTestCase {
    private var dir: URL!
    private var store: Store!
    private var workspaceID: UUID!
    private var root: URL!

    override func setUpWithError() throws {
        // Standardized: tab paths are compared as strings, and the temporary folder is reported under /private
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sftests-\(UUID().uuidString)").standardizedFileURL
        root = dir.appendingPathComponent("root")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("one/two"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("other"), withIntermediateDirectories: true)
        store = Store(stateDirectory: dir.appendingPathComponent("state"))
        store.update { $0.defaultFolders = [] }
        workspaceID = store.addWorkspace(named: "A").id
        let tab = FolderTab(path: root.path)
        store.updateWorkspace(workspaceID) { $0.tabs = [tab]; $0.activeTabID = tab.id }
    }

    override func tearDownWithError() throws {
        let defaults = UserDefaults.standard
        for name in ["viewMode", "iconSize", "sortKey", "sortAscending"] {
            defaults.removeObject(forKey: "\(name).\(workspaceID.uuidString)")
            defaults.removeObject(forKey: "\(name).split.\(workspaceID.uuidString)")
        }
        // Flush the save scheduled 0.5 s after the last change: firing after the folder is gone would report a save failure
        store.saveNow()
        store = nil
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeModel(_ pane: BrowserModel.Pane = .primary) -> BrowserModel {
        BrowserModel(workspaceID: workspaceID, pane: pane, store: store)
    }

    private var tab: FolderTab { store.workspace(workspaceID)!.tabs[0] }

    func testNavigateBackForward() {
        let model = makeModel()
        let one = root.appendingPathComponent("one"), two = one.appendingPathComponent("two")
        model.navigate(to: one)
        model.navigate(to: two)
        XCTAssertEqual(tab.currentPath, two.path)
        XCTAssertEqual(tab.backStack, [root.path, one.path])
        XCTAssertTrue(model.canGoBack)
        XCTAssertFalse(model.canGoForward)

        model.goBack()
        XCTAssertEqual(tab.currentPath, one.path)
        XCTAssertEqual(tab.forwardStack, [two.path])
        model.goForward()
        XCTAssertEqual(tab.currentPath, two.path)
        XCTAssertTrue(tab.forwardStack.isEmpty)

        model.goBack()
        model.navigate(to: root)
        XCTAssertTrue(tab.forwardStack.isEmpty, "Navigating somewhere new clears Forward")
        XCTAssertEqual(tab.rootPath, root.path, "The tab's root doesn't change")
    }

    private func waitForLoad(_ model: BrowserModel) {
        let loaded = expectation(description: "loaded")
        model.reload { loaded.fulfill() }
        wait(for: [loaded], timeout: 10)
    }

    /// The selection of the folder being left used to be applied to the other one, selecting a file that only shared the name
    func testBackAndForwardDoNotSelectAFileWithTheSameName() throws {
        let one = root.appendingPathComponent("one")
        for folder in [root!, one] { try Data(count: 1).write(to: folder.appendingPathComponent("README.md")) }
        let model = makeModel()
        model.navigate(to: one)
        waitForLoad(model)
        model.selection = Set(model.items.filter { $0.name == "README.md" }.map(\.url))
        XCTAssertEqual(model.selection.count, 1)

        model.goBack()
        waitForLoad(model)
        XCTAssertEqual(model.selection.map(\.lastPathComponent), ["one"], "Back selects the folder we were in")

        model.selection = Set(model.items.filter { $0.name == "README.md" }.map(\.url))
        model.goForward()
        waitForLoad(model)
        XCTAssertEqual(model.displayedPath, one.path)
        XCTAssertTrue(model.selection.isEmpty)
    }

    func testSelectionOnReturningToAFolder() {
        XCTAssertEqual(BrowserModel.selection(in: "/a", comingFrom: "/a/b/c"), ["b"])
        XCTAssertEqual(BrowserModel.selection(in: "/", comingFrom: "/a"), ["a"])
        XCTAssertEqual(BrowserModel.selection(in: "/a", comingFrom: "/ab/c"), [])
        XCTAssertEqual(BrowserModel.selection(in: "/a/b", comingFrom: "/a"), [])
    }

    func testDeepSearchPredicateTakesQuotes() throws {
        for text in ["it's", "say \"", "a\\b", "a*b?", "my file"] {
            let query = NSMetadataQuery()
            query.searchScopes = [root!]
            query.predicate = try XCTUnwrap(BrowserModel.deepSearchPredicate(for: text))
            XCTAssertTrue(query.start(), text)
            query.stop()
        }
        XCTAssertNil(BrowserModel.deepSearchPredicate(for: "\" '"))
        XCTAssertTrue(BrowserModel.deepSearchMatches("It's here.txt", "it's"))
        XCTAssertFalse(BrowserModel.deepSearchMatches("Items.txt", "it's"))
    }

    func testDeepSearchForOnlyQuotesFinishes() {
        let savedScope = UserDefaults.standard.object(forKey: "searchScope")
        defer { UserDefaults.standard.set(savedScope, forKey: "searchScope") }
        let model = makeModel()
        waitForLoad(model)
        model.searchScope = .subfolders
        model.filter = "\""
        let passed = expectation(description: "search started")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { passed.fulfill() }
        wait(for: [passed], timeout: 10)
        XCTAssertFalse(model.isSearching)
        XCTAssertTrue(model.displayItems.isEmpty)
    }

    func testNavigatingToTheSameFolderAddsNoHistory() {
        let model = makeModel()
        model.navigate(to: root)
        XCTAssertTrue(tab.backStack.isEmpty)
    }

    func testBackStackIsCapped() {
        let model = makeModel()
        let one = root.appendingPathComponent("one")
        for i in 0..<60 { model.navigate(to: i % 2 == 0 ? one : root) }
        XCTAssertEqual(tab.backStack.count, 50)
    }

    func testResetTabReturnsToRoot() {
        let model = makeModel()
        model.navigate(to: root.appendingPathComponent("one"))
        model.resetTab(tab.id)
        XCTAssertEqual(tab.currentPath, root.path)
        XCTAssertEqual(tab.backStack.last, root.appendingPathComponent("one").path)
    }

    func testGoToPath() {
        let model = makeModel()
        XCTAssertFalse(model.goTo(path: "/does/not/exist-\(UUID().uuidString)"))
        XCTAssertFalse(model.goTo(path: "   "))
        XCTAssertTrue(model.goTo(path: "  \(root.appendingPathComponent("one").path)\n"))
        XCTAssertEqual(tab.currentPath, root.appendingPathComponent("one").path)
    }

    func testAddTabsSkipsNonFoldersAndSelectsTheNewTab() throws {
        let model = makeModel()
        let file = dir.appendingPathComponent("file.txt")
        try Data("x".utf8).write(to: file)
        model.addTabs([file])
        XCTAssertEqual(model.tabs.count, 1)

        model.addTabs([dir.appendingPathComponent("other")], at: 0)
        XCTAssertEqual(model.tabs.map(\.rootPath), [dir.appendingPathComponent("other").path, root.path])
        XCTAssertEqual(model.activeTab?.rootPath, dir.appendingPathComponent("other").path)
    }

    func testAPaneLeavingAFolderRecordsItAsUsed() {
        let old = Date(timeIntervalSince1970: 1_000_000_000)
        var right = FolderTab(path: dir.appendingPathComponent("other").path)
        right.lastUsed = old
        let first = tab
        store.updateWorkspace(workspaceID) { $0.tabs = [first, right]; $0.splitTabID = right.id }
        let pane = makeModel(.secondary)
        pane.reload()
        // The right pane closes: its model goes away without loading anything else
        store.updateWorkspace(workspaceID) { $0.splitTabID = nil }
        pane.markShownFolderUsed()
        let done = expectation(description: "recorded on the next pass")
        DispatchQueue.main.async { done.fulfill() }
        wait(for: [done], timeout: 2)
        let used = store.workspace(workspaceID)?.tabs.first { $0.id == right.id }?.lastUsed
        XCTAssertGreaterThan(used ?? old, old)

        // Switching folders in a pane records the one it leaves too
        store.updateWorkspace(workspaceID) { ws in
            for i in ws.tabs.indices { ws.tabs[i].lastUsed = old }
        }
        let model = makeModel()
        model.reload()
        model.selectTab(right.id)
        let again = expectation(description: "recorded on the next pass")
        DispatchQueue.main.async { again.fulfill() }
        wait(for: [again], timeout: 2)
        XCTAssertGreaterThan(store.workspace(workspaceID)?.tabs.first { $0.id == first.id }?.lastUsed ?? old, old)
    }

    func testSetTabOrderKeepsUnlistedTabsAtTheEnd() {
        let model = makeModel()
        let b = FolderTab(path: "/b"), c = FolderTab(path: "/c"), d = FolderTab(path: "/d")
        let first = tab
        store.updateWorkspace(workspaceID) { $0.tabs = [first, b, c, d] }
        model.setTabOrder([c.id, first.id])
        XCTAssertEqual(model.tabs.map(\.id), [c.id, first.id, b.id, d.id])
    }

    func testCloseTabKeepsSplitInvariant() {
        let model = makeModel()
        let b = FolderTab(path: dir.appendingPathComponent("other").path)
        let first = tab
        store.updateWorkspace(workspaceID) { $0.tabs = [first, b]; $0.splitTabID = b.id }
        XCTAssertEqual(model.otherPaneTabID, b.id)
        model.selectTab(b.id)
        XCTAssertEqual(model.activeTab?.id, first.id, "A folder shown in the other pane can't be selected in this pane")
        model.closeTab(first.id)
        let ws = store.workspace(workspaceID)!
        XCTAssertEqual(ws.activeTabID, b.id)
        XCTAssertNil(ws.splitTabID)
    }

    /// Changing column and direction together must sort (and publish the list) once, not twice
    func testSetSortRebuildsOnce() throws {
        for name in ["b.txt", "a.txt", "c.txt"] { try Data(count: 1).write(to: root.appendingPathComponent(name)) }
        let model = makeModel()
        let loaded = expectation(description: "loaded")
        model.reload { loaded.fulfill() }
        wait(for: [loaded], timeout: 10)
        XCTAssertEqual(model.displayItems.map(\.name), ["one", "a.txt", "b.txt", "c.txt"])

        let before = model.displayVersion
        model.setSort(key: .name, ascending: false)
        XCTAssertEqual(model.displayItems.map(\.name), ["one", "c.txt", "b.txt", "a.txt"])
        XCTAssertEqual(model.displayVersion, before + 1)
        model.setSort(key: .name, ascending: false)
        XCTAssertEqual(model.displayVersion, before + 1, "No re-sort when nothing changed")
        XCTAssertEqual(model.sortKey, .name)
        XCTAssertFalse(model.sortAscending)
    }

    /// A filter that hides the new folder used to leave it invisible, and the rename that follows never started
    func testCreatingFolderClearsAFilterThatWouldHideIt() throws {
        try Data(count: 1).write(to: root.appendingPathComponent("report.txt"))
        let model = makeModel()
        model.filter = "report"
        let created = expectation(description: "created")
        var newURL: URL?
        model.createFolder(named: "New Folder") { url in newURL = url; created.fulfill() }
        wait(for: [created], timeout: 10)
        XCTAssertEqual(model.filter, "")
        XCTAssertEqual(newURL?.lastPathComponent, "New Folder")
        XCTAssertTrue(model.displayItems.contains { $0.url == newURL })
        XCTAssertEqual(model.selection, newURL.map { [$0] } ?? [])
    }

    func testCreatingFolderKeepsAFilterThatMatchesIt() {
        let model = makeModel()
        model.filter = "new"
        let created = expectation(description: "created")
        model.createFolder(named: "New Folder") { _ in created.fulfill() }
        wait(for: [created], timeout: 10)
        XCTAssertEqual(model.filter, "new")
    }
}
