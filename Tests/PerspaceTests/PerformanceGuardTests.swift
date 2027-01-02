import Combine
import XCTest
@testable import Perspace

/// Performance-related behavior: no notifications or re-reads when nothing changed. These regressions don't break features, only slow things down, so tests guard them.
final class StoreNoOpUpdateTests: XCTestCase {
    private var dir: URL!
    private var bag: Set<AnyCancellable> = []

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sftests-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        bag.removeAll()
        try? FileManager.default.removeItem(at: dir)
    }

    func testUpdateThatChangesNothingDoesNotPublish() {
        let store = Store(stateDirectory: dir)
        let ws = store.addWorkspace(named: "A")
        var published = 0
        store.$state.dropFirst().sink { _ in published += 1 }.store(in: &bag)

        store.update { _ in }
        store.updateWorkspace(UUID()) { $0.name = "Nonexistent workspace" }
        store.updateWorkspace(ws.id) { $0.name = "A" }
        XCTAssertEqual(published, 0)

        store.updateWorkspace(ws.id) { $0.name = "B" }
        XCTAssertEqual(published, 1)
        XCTAssertEqual(store.workspace(ws.id)?.name, "B")
    }

    /// The sidebar rebuilds only when what it uses changes: selection, back/forward history, and other workspaces' tabs don't count
    func testSidebarIgnoresSelectionAndOtherWorkspacesTabs() throws {
        let store = Store(stateDirectory: dir)
        let mine = store.addWorkspace(named: "mine")
        let other = store.addWorkspace(named: "other")
        store.updateWorkspace(mine.id) { $0.tabs = [FolderTab(path: "/tmp")] }
        store.updateWorkspace(other.id) { $0.tabs = [FolderTab(path: "/tmp")] }

        let observer = SidebarStoreObserver(workspaceID: mine.id, store: store)
        var changes = 0
        observer.objectWillChange.sink { changes += 1 }.store(in: &bag)

        store.updateWorkspace(mine.id) { $0.tabs[0].selection = ["a.txt"] }
        store.updateWorkspace(mine.id) { $0.tabs[0].backStack = ["/"] }
        store.updateWorkspace(other.id) { $0.tabs[0].currentPath = "/usr" }
        XCTAssertEqual(changes, 0)

        store.updateWorkspace(mine.id) { $0.tabs[0].currentPath = "/usr" }
        XCTAssertEqual(changes, 1)
        store.updateWorkspace(other.id) { $0.name = "renamed" }
        XCTAssertEqual(changes, 2, "The workspace switcher shows other workspaces' names")
    }
}

final class CommonTagsTests: XCTestCase {
    private let a = URL(fileURLWithPath: "/tmp/a"), b = URL(fileURLWithPath: "/tmp/b"), c = URL(fileURLWithPath: "/tmp/c")

    func testUsesKnownTagsWithoutDiskReads() {
        var reads = 0
        let common = BrowserModel.commonTags(of: [a, b], known: [a: ["Red", "Blue"], b: ["Red"]], ready: true) { _ in
            reads += 1; return []
        }
        XCTAssertEqual(common, [FinderTags.canonicalName("Red")])
        XCTAssertEqual(reads, 0)
    }

    func testReadyMeansMissingIsUntagged() {
        var reads = 0
        let common = BrowserModel.commonTags(of: [a, b], known: [a: ["Red"]], ready: true) { _ in reads += 1; return ["Red"] }
        XCTAssertTrue(common.isEmpty)
        XCTAssertEqual(reads, 0)
    }

    /// The most common case: select-all on many untagged files. Reading should stop at the first file without tags.
    func testStopsAtFirstEmptyIntersection() {
        let urls = (0..<10_000).map { URL(fileURLWithPath: "/tmp/f\($0)") }
        var reads = 0
        let common = BrowserModel.commonTags(of: urls, known: [:], ready: false) { _ in reads += 1; return [] }
        XCTAssertTrue(common.isEmpty)
        XCTAssertEqual(reads, 1)
    }

    func testCapsDiskReads() {
        let urls = (0..<1_000).map { URL(fileURLWithPath: "/tmp/f\($0)") }
        var reads = 0
        let common = BrowserModel.commonTags(of: urls, known: [:], ready: false, maxDiskReads: 50) { _ in
            reads += 1; return ["Red"]
        }
        XCTAssertTrue(common.isEmpty, "Not checked when reading doesn't finish")
        XCTAssertEqual(reads, 50)
    }

    func testReadsFromDiskWhenNotReady() {
        let common = BrowserModel.commonTags(of: [a, b, c], known: [a: ["Red", "Green"]], ready: false) { _ in ["Green"] }
        XCTAssertEqual(common, [FinderTags.canonicalName("Green")])
    }

    func testEmptySelection() {
        XCTAssertTrue(BrowserModel.commonTags(of: [], known: [:], ready: false).isEmpty)
    }
}

final class SelectedTotalSizeTests: XCTestCase {
    private func item(_ name: String, size: Int64?, dir: Bool = false) -> FileItem {
        FileItem(url: URL(fileURLWithPath: "/tmp/\(name)"), name: name, isDirectory: dir, isPackage: false,
                 modified: nil, size: size, kind: "", isHidden: false, location: nil, nameRank: 0)
    }

    func testSumsWhenAllKnown() {
        let items = [item("a", size: 10), item("b", size: 32)]
        XCTAssertEqual(BrowserModel.totalSize(items) { $0.size }, 42)
    }

    /// Don't show the total while some folders are still being sized; otherwise the number keeps climbing and is wrong at first
    func testNilWhenAnySizeUnknown() {
        let items = [item("a", size: 10), item("folder", size: nil, dir: true)]
        XCTAssertNil(BrowserModel.totalSize(items) { $0.size })
    }

    func testNilForEmptySelection() {
        XCTAssertNil(BrowserModel.totalSize([]) { $0.size })
    }
}

/// A model backed by its own Store and a temporary folder, for the behavior that keeps work off screen and off the main thread
final class BackgroundWorkTests: XCTestCase {
    private var dir: URL!
    private var root: URL!
    private var store: Store!
    private var workspaceID: UUID!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sftests-\(UUID().uuidString)").standardizedFileURL
        root = dir.appendingPathComponent("root")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(count: 10).write(to: root.appendingPathComponent("a.txt"))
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
        }
        store.saveNow()
        store = nil
        try? FileManager.default.removeItem(at: dir)
    }

    private func loadedModel() -> BrowserModel {
        let model = BrowserModel(workspaceID: workspaceID, store: store)
        waitForLoad(model)
        return model
    }

    private func waitForLoad(_ model: BrowserModel) {
        let loaded = expectation(description: "loaded")
        model.reload { loaded.fulfill() }
        wait(for: [loaded], timeout: 10)
    }

    private func pause(_ seconds: TimeInterval) {
        let passed = expectation(description: "pause")
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { passed.fulfill() }
        wait(for: [passed], timeout: seconds + 10)
    }

    /// A window that isn't on screen doesn't follow its folder; shown again, it reads it once
    func testSuspendedModelStopsWatchingAndCatchesUp() throws {
        let model = loadedModel()
        XCTAssertEqual(model.items.map(\.name), ["a.txt"])

        model.setSuspended(true)
        try Data(count: 10).write(to: root.appendingPathComponent("b.txt"))
        pause(1.5)
        XCTAssertEqual(model.items.map(\.name), ["a.txt"], "No refresh while off screen")

        model.setSuspended(false)
        waitForLoad(model)
        XCTAssertEqual(Set(model.items.map(\.name)), ["a.txt", "b.txt"])
    }

    func testWatchesAgainAfterResuming() throws {
        let model = loadedModel()
        model.setSuspended(true)
        model.setSuspended(false)
        waitForLoad(model)
        try Data(count: 10).write(to: root.appendingPathComponent("c.txt"))
        pause(2)
        XCTAssertEqual(Set(model.items.map(\.name)), ["a.txt", "c.txt"])
    }

    private func waitForTags(_ tags: [String], in model: BrowserModel) {
        let shown = expectation(for: NSPredicate { _, _ in model.fileTags.values.first ?? [] == tags }, evaluatedWith: nil)
        wait(for: [shown], timeout: 15)
    }

    /// As Finder does it: no notification from the app, and the file's size and date stay the same
    func testTagsChangedByAnotherAppShowUp() {
        let model = loadedModel()
        waitForTags([], in: model)
        let file = root.appendingPathComponent("a.txt")
        pause(1)
        FileOperationCenter.setTags(["Work"], on: file)
        waitForTags(["Work"], in: model)
        FileOperationCenter.setTags([], on: file)
        waitForTags([], in: model)
    }

    func testTagsChangedWhileOffScreenShowUpAgain() {
        let model = loadedModel()
        model.setSuspended(true)
        FileOperationCenter.setTags(["Work"], on: root.appendingPathComponent("a.txt"))
        pause(1.5)
        XCTAssertTrue(model.fileTags.isEmpty)
        model.setSuspended(false)
        waitForTags(["Work"], in: model)
    }

    /// Writing to a listed file rereads just that one
    func testSizeOfAGrowingFileIsFollowed() throws {
        let model = loadedModel()
        pause(1)
        let handle = try FileHandle(forWritingTo: root.appendingPathComponent("a.txt"))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(count: 50))
        try handle.close()
        let grown = expectation(for: NSPredicate { _, _ in model.items.first?.size == 60 }, evaluatedWith: nil)
        wait(for: [grown], timeout: 15)
    }

    /// Every open pane hears about a tag change; one that doesn't list the file has nothing to read
    func testTagChangeElsewhereIsIgnored() {
        let model = loadedModel()
        let elsewhere = URL(fileURLWithPath: "/tmp/sftests-elsewhere-\(UUID().uuidString)")
        NotificationCenter.default.post(name: FileOperationCenter.tagsDidChange, object: [elsewhere])
        XCTAssertNil(model.fileTags[elsewhere])
    }

    func testExistingDestinationsListsOnlyTakenNames() {
        let incoming = [URL(fileURLWithPath: "/elsewhere/a.txt"), URL(fileURLWithPath: "/elsewhere/new.txt")]
        XCTAssertEqual(FileOperationCenter.existingDestinations(for: incoming, in: root), [root.appendingPathComponent("a.txt").path])
    }

    /// Store remembers the workspace it worked out, but never past a change
    func testWorkspaceLookupFollowsUpdates() {
        XCTAssertEqual(store.workspace(workspaceID)?.name, "A")
        store.updateWorkspace(workspaceID) { $0.name = "B" }
        XCTAssertEqual(store.workspace(workspaceID)?.name, "B")
        store.deleteWorkspace(workspaceID)
        XCTAssertNil(store.workspace(workspaceID))
    }

    /// The scheduled save is written in the background; saveNow still leaves the latest settings on disk before it returns
    func testSaveNowWritesLatestState() throws {
        store.updateWorkspace(workspaceID) { $0.name = "Saved" }
        store.saveNow()
        let reloaded = Store(stateDirectory: dir.appendingPathComponent("state"))
        XCTAssertEqual(reloaded.workspace(workspaceID)?.name, "Saved")
    }
}
