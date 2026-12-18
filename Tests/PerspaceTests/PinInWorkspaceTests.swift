import XCTest
@testable import Perspace

/// Folders pinned in one workspace (Arc's pinned tabs) and the temporary ones below them (Arc's Today)
final class PinInWorkspaceTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func hoursAgo(_ h: Double) -> Date { now.addingTimeInterval(-h * 3600) }

    /// Workspace A: a favorite, then own folders /a /b /c (all unused for 3 days), /a shown
    private func state() -> (AppState, Workspace) {
        var s = AppState()
        s.favoriteFolders = ["/fav"]
        s.defaultFolders = []
        s.autoCloseHours = 24
        var a = Workspace(name: "A")
        let fav = FolderTab(path: "/fav", pinned: true)
        a.tabs = [fav] + ["/a", "/b", "/c"].map { path in
            var t = FolderTab(path: path)
            t.lastUsed = hoursAgo(72)
            return t
        }
        a.activeTabID = a.tabs[1].id
        s.workspaces = [a]
        return (s, a)
    }

    private func paths(_ s: AppState, _ id: UUID) -> [String] { s.workspace(id)!.tabs.map(\.rootPath) }
    private func tab(_ s: AppState, _ id: UUID, _ path: String) -> FolderTab? {
        s.workspace(id)?.tabs.first { $0.rootPath == path || $0.currentPath == path }
    }

    func testPinnedFolderMovesToTheEndOfThePinnedSection() throws {
        var (s, a) = state()
        let c = a.tabs[3].id, b = a.tabs[2].id
        s.updateWorkspace(a.id) { $0.setKept(c, true) }
        XCTAssertEqual(paths(s, a.id), ["/fav", "/c", "/a", "/b"])
        s.updateWorkspace(a.id) { $0.setKept(b, true) }
        XCTAssertEqual(paths(s, a.id), ["/fav", "/c", "/b", "/a"])
        XCTAssertEqual(s.workspace(a.id)?.keptTabs.map(\.rootPath), ["/c", "/b"])
        XCTAssertEqual(s.workspace(a.id)?.temporaryTabs.map(\.rootPath), ["/a"])

        // Unpinned: back to the top of the temporary folders
        s.updateWorkspace(a.id) { $0.setKept(c, false) }
        XCTAssertEqual(paths(s, a.id), ["/fav", "/b", "/c", "/a"])
        XCTAssertEqual(tab(s, a.id, "/c")?.kept, false)
    }

    func testPinningStartsFromWhereTheFolderIsNowAndKeepsItsName() throws {
        var (s, a) = state()
        let b = a.tabs[2].id
        s.updateWorkspace(a.id) { ws in
            ws.tabs[2].backStack = ["/b"]
            ws.tabs[2].currentPath = "/b/sub"
        }
        s.updateWorkspace(a.id) { $0.setKept(b, true) }
        let pinned = try XCTUnwrap(s.workspace(a.id)?.tabs.first { $0.id == b })
        XCTAssertEqual(pinned.rootPath, "/b/sub")
        XCTAssertEqual(pinned.backStack, ["/b"], "History stays")
        XCTAssertTrue(pinned.anchored)

        s.updateWorkspace(a.id) { $0.tabs[1].currentPath = "/b/sub/deeper" }
        XCTAssertEqual(s.workspace(a.id)?.tabs[1].title, "sub", "Named after where it was pinned, like a favorite")
        XCTAssertEqual(s.workspace(a.id)?.tabs[3].title, "c", "A temporary folder is named after where it is")
    }

    func testFavoritesCantBePinnedInAWorkspace() {
        var (s, a) = state()
        let fav = a.tabs[0].id
        s.updateWorkspace(a.id) { $0.setKept(fav, true) }
        XCTAssertEqual(s.workspace(a.id)?.tabs[0].kept, false)
        XCTAssertEqual(paths(s, a.id), ["/fav", "/a", "/b", "/c"])
    }

    func testPinnedFoldersAreNeverClosedForGoingUnused() {
        var (s, a) = state()
        let b = a.tabs[2].id
        s.updateWorkspace(a.id) { $0.setKept(b, true) }
        XCTAssertEqual(s.closeStaleTabs(now: now), 1)
        XCTAssertEqual(paths(s, a.id), ["/fav", "/b", "/a"])
        XCTAssertEqual(s.recentlyClosed.map(\.tab.rootPath), ["/c"])
    }

    func testClearClosesTemporaryFoldersAndReopensThemInOrder() throws {
        var (s, a) = state()
        let b = a.tabs[2].id
        s.updateWorkspace(a.id) { $0.setKept(b, true) }
        XCTAssertEqual(s.closeTemporaryTabs(in: a.id, at: now), 2)
        XCTAssertEqual(paths(s, a.id), ["/fav", "/b"])
        XCTAssertNotNil(s.workspace(a.id)?.activeTabID, "The shown folder was closed: another one is shown")

        s.reopenClosedFolder(in: a.id, at: now)
        s.reopenClosedFolder(in: a.id, at: now)
        XCTAssertEqual(paths(s, a.id), ["/fav", "/b", "/a", "/c"], "⇧⌘T brings them back in their order")
        XCTAssertEqual(s.closeTemporaryTabs(in: UUID(), at: now), 0)
    }

    func testClearKeepsEveryFolderReopenablePastTheLimit() {
        var (s, a) = state()
        let count = AppState.recentlyClosedLimit + 5
        s.updateWorkspace(a.id) { ws in ws.tabs += (0..<count).map { FolderTab(path: "/t\($0)") } }
        XCTAssertEqual(s.closeTemporaryTabs(in: a.id, at: now), count + 3)
        XCTAssertEqual(s.recentlyClosed.count, count + 3)
        XCTAssertEqual(s.recentlyClosed.first?.tab.rootPath, "/a", "The top folder comes back first")
    }

    func testPinnedFolderReopensPinned() {
        var (s, a) = state()
        let b = a.tabs[2].id
        s.updateWorkspace(a.id) { $0.setKept(b, true) }
        s.closeTab(b, in: a.id, at: now)
        XCTAssertEqual(s.recentlyClosed.first?.tab.kept, true)
        s.reopenClosedFolder(in: a.id, at: now)
        XCTAssertEqual(tab(s, a.id, "/b")?.kept, true)
        XCTAssertEqual(paths(s, a.id), ["/fav", "/b", "/a", "/c"], "Back among the pinned ones")
    }

    func testMovedPinnedFolderStaysAmongThePinnedOnes() {
        var (s, a) = state()
        var b = Workspace(name: "B")
        b.tabs = [FolderTab(path: "/fav", pinned: true), FolderTab(path: "/t")]
        s.workspaces.append(b)
        s.updateWorkspace(a.id) { $0.setKept(a.tabs[2].id, true) }
        XCTAssertTrue(s.moveTab(a.tabs[2].id, from: a.id, to: b.id))
        XCTAssertEqual(paths(s, b.id), ["/fav", "/b", "/t"])
    }

    func testReorderKeepsSectionsInOrder() {
        var (s, a) = state()
        let c = a.tabs[3].id
        s.updateWorkspace(a.id) { $0.setKept(c, true) }
        s.updateWorkspace(a.id) { ws in
            ws.tabs.reverse()
            ws.keepPinnedFirst()
        }
        XCTAssertEqual(paths(s, a.id), ["/fav", "/c", "/b", "/a"])
    }

    func testBecomingAFavoriteDropsThePin() {
        var (s, a) = state()
        let b = a.tabs[2].id
        s.updateWorkspace(a.id) { $0.setKept(b, true) }
        s.favoriteFolders.append("/b")
        s.syncPinnedTabs()
        let t = s.workspace(a.id)?.tabs.first { $0.id == b }
        XCTAssertEqual(t?.pinned, true)
        XCTAssertEqual(t?.kept, false)
    }

    func testRoundTripAndOldFiles() throws {
        var (s, a) = state()
        s.updateWorkspace(a.id) { $0.setKept(a.tabs[2].id, true) }
        let data = try JSONEncoder().encode(s.workspace(a.id)!)
        let decoded = try JSONDecoder().decode(Workspace.self, from: data)
        XCTAssertEqual(decoded.keptTabs.map(\.rootPath), ["/b"])

        let old = #"{"rootPath":"/x","currentPath":"/x"}"#.data(using: .utf8)!
        XCTAssertEqual(try JSONDecoder().decode(FolderTab.self, from: old).kept, false)
    }
}
