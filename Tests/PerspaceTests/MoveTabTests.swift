import XCTest
@testable import Perspace

/// Moving one of a workspace's own folders to another workspace (sidebar 「移到工作區」 and dragging onto a workspace button)
final class MoveTabTests: XCTestCase {
    private func state() -> (AppState, a: Workspace, b: Workspace) {
        var s = AppState()
        s.favoriteFolders = ["/fav"]
        s.defaultFolders = []
        var a = Workspace(name: "A"), b = Workspace(name: "B")
        a.tabs = [FolderTab(path: "/fav", pinned: true), FolderTab(path: "/one"), FolderTab(path: "/two")]
        a.activeTabID = a.tabs[1].id
        b.tabs = [FolderTab(path: "/fav", pinned: true), FolderTab(path: "/three")]
        b.activeTabID = b.tabs[1].id
        s.workspaces = [a, b]
        return (s, a, b)
    }

    func testMovesTheFolderWithItsPlaceToTheEndOfTheTarget() throws {
        var (s, a, b) = state()
        let tab = a.tabs[1]
        s.updateWorkspace(a.id) { $0.tabs[1].currentPath = "/one/deep"; $0.tabs[1].backStack = ["/one"] }

        XCTAssertTrue(s.moveTab(tab.id, from: a.id, to: b.id))

        let source = try XCTUnwrap(s.workspace(a.id)), target = try XCTUnwrap(s.workspace(b.id))
        XCTAssertEqual(source.tabs.map(\.rootPath), ["/fav", "/two"])
        XCTAssertNotEqual(source.activeTabID, tab.id, "The source moves off the folder that left")
        XCTAssertEqual(target.tabs.map(\.rootPath), ["/fav", "/three", "/one"])
        let moved = try XCTUnwrap(target.tabs.last)
        XCTAssertEqual(moved.id, tab.id)
        XCTAssertEqual(moved.currentPath, "/one/deep")
        XCTAssertEqual(moved.backStack, ["/one"])
        XCTAssertFalse(moved.pinned)
        XCTAssertEqual(target.activeTabID, b.tabs[1].id, "The target keeps showing what it showed")
    }

    func testPinnedFavoritesDoNotMove() {
        var (s, a, b) = state()
        let before = s
        XCTAssertFalse(s.moveTab(a.tabs[0].id, from: a.id, to: b.id))
        XCTAssertEqual(s, before)
    }

    func testMovingToItsOwnWorkspaceOrAMissingOneDoesNothing() {
        var (s, a, _) = state()
        let before = s
        XCTAssertFalse(s.moveTab(a.tabs[1].id, from: a.id, to: a.id))
        XCTAssertFalse(s.moveTab(a.tabs[1].id, from: a.id, to: UUID()))
        XCTAssertEqual(s, before)
    }

    func testSplitFolderLeavesTheSplit() throws {
        var (s, a, b) = state()
        s.updateWorkspace(a.id) { $0.splitTabID = $0.tabs[2].id }
        XCTAssertTrue(s.moveTab(a.tabs[2].id, from: a.id, to: b.id))
        let source = try XCTUnwrap(s.workspace(a.id))
        XCTAssertNil(source.splitTabID)
        XCTAssertEqual(source.activeTabID, a.tabs[1].id)
    }

    func testMovingFromAFurtherDesktopsWindowTakesThatWindowsPlace() throws {
        var (s, a, b) = state()
        var viewA = WorkspaceView(copying: a)
        let viewB = WorkspaceView(copying: b)
        viewA.positions[1].currentPath = "/one/here"
        s.views = [viewA, viewB]
        let tab = a.tabs[1]

        XCTAssertTrue(s.moveTab(tab.id, from: a.id, view: viewA.id, to: b.id))

        XCTAssertEqual(s.workspace(b.id)?.tabs.last?.currentPath, "/one/here", "The folder goes where the moving window had it")
        XCTAssertEqual(s.workspace(b.id, view: viewB.id)?.tabs.last?.currentPath, "/one/here",
                       "The target's other windows start there too")
        XCTAssertFalse(s.views.first { $0.id == viewA.id }!.positions.contains { $0.tabID == tab.id })
        XCTAssertFalse(s.workspace(a.id, view: viewA.id)!.tabs.contains { $0.id == tab.id })
    }

    func testOtherWindowsShowingTheFolderMoveOffItForGood() throws {
        var (s, a, b) = state()
        var view = WorkspaceView(copying: a)
        view.activeTabID = a.tabs[1].id
        view.splitTabID = a.tabs[2].id
        s.views = [view]

        XCTAssertTrue(s.moveTab(a.tabs[1].id, from: a.id, to: b.id))
        let stored = try XCTUnwrap(s.views.first)
        XCTAssertEqual(stored.activeTabID, a.tabs[2].id, "The right pane's folder moves to the left")
        XCTAssertNil(stored.splitTabID)

        // Moved back later, it doesn't take over that window again
        XCTAssertTrue(s.moveTab(a.tabs[1].id, from: b.id, to: a.id))
        XCTAssertEqual(s.workspace(a.id, view: view.id)?.activeTabID, a.tabs[2].id)
        XCTAssertNil(s.workspace(a.id, view: view.id)?.splitTabID)
    }
}
