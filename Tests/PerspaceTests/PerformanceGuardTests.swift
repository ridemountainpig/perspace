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
