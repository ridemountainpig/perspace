import XCTest
@testable import Perspace

/// Naming a workspace's folder and picking its icon in the sidebar
final class TabNameAndIconTests: XCTestCase {
    /// Workspace A: a favorite, then own folders /p/src and /q/src
    private func state() -> (AppState, Workspace) {
        var s = AppState()
        s.favoriteFolders = ["/fav"]
        s.defaultFolders = []
        var a = Workspace(name: "A")
        a.tabs = [FolderTab(path: "/fav", pinned: true), FolderTab(path: "/p/src"), FolderTab(path: "/q/src")]
        a.activeTabID = a.tabs[1].id
        s.workspaces = [a]
        return (s, a)
    }

    private func tab(_ s: AppState, _ a: Workspace, _ i: Int) -> FolderTab { s.workspace(a.id)!.tabs.first { $0.id == a.tabs[i].id }! }

    func testRenameShowsTheCustomNameAndResetsWithEmptyOrTheFolderName() {
        var (s, a) = state()
        s.updateWorkspace(a.id) { $0.setCustomName(a.tabs[1].id, "  Perspace src ") }
        XCTAssertEqual(tab(s, a, 1).title, "Perspace src")
        XCTAssertEqual(tab(s, a, 1).folderTitle, "src")
        XCTAssertEqual(tab(s, a, 2).title, "src")

        s.updateWorkspace(a.id) { $0.setCustomName(a.tabs[1].id, "") }
        XCTAssertNil(tab(s, a, 1).customName)
        s.updateWorkspace(a.id) { $0.setCustomName(a.tabs[1].id, "src") }
        XCTAssertNil(tab(s, a, 1).customName, "Its own name isn't a custom one")
    }

    func testTheNameStaysWhileBrowsingAndPinning() {
        var (s, a) = state()
        let id = a.tabs[1].id
        s.updateWorkspace(a.id) { ws in
            ws.setCustomName(id, "App")
            ws.tabs[1].currentPath = "/p/src/views"
        }
        XCTAssertEqual(tab(s, a, 1).title, "App")
        s.updateWorkspace(a.id) { $0.setKept(id, true) }
        XCTAssertEqual(tab(s, a, 1).title, "App")
    }

    func testFavoritesCantBeRenamedHere() {
        var (s, a) = state()
        s.updateWorkspace(a.id) { ws in
            ws.setCustomName(a.tabs[0].id, "Mine")
            ws.setSymbol(a.tabs[0].id, "star")
        }
        XCTAssertNil(tab(s, a, 0).customName)
        XCTAssertNil(tab(s, a, 0).symbol)
    }

    func testIconAndBecomingAFavorite() {
        var (s, a) = state()
        let id = a.tabs[1].id
        s.updateWorkspace(a.id) { ws in
            ws.setSymbol(id, "hammer")
            ws.setCustomName(id, "App")
        }
        XCTAssertEqual(tab(s, a, 1).symbol, "hammer")
        s.updateWorkspace(a.id) { $0.setSymbol(id, nil) }
        XCTAssertNil(tab(s, a, 1).symbol)

        s.updateWorkspace(a.id) { $0.setSymbol(id, "hammer") }
        s.favoriteFolders.append("/p/src")
        s.syncPinnedTabs()
        let fav = tab(s, a, 1)
        XCTAssertTrue(fav.pinned)
        XCTAssertNil(fav.customName, "A favorite is named after its folder in every workspace")
        XCTAssertNil(fav.symbol)
    }

    func testRoundTripAndOldFiles() throws {
        var (s, a) = state()
        s.updateWorkspace(a.id) { ws in
            ws.setCustomName(a.tabs[1].id, "App")
            ws.setSymbol(a.tabs[1].id, "hammer")
        }
        let data = try JSONEncoder().encode(s.workspace(a.id)!)
        let decoded = try JSONDecoder().decode(Workspace.self, from: data)
        XCTAssertEqual(decoded.tabs[1].customName, "App")
        XCTAssertEqual(decoded.tabs[1].symbol, "hammer")

        let old = #"{"rootPath":"/x","currentPath":"/x"}"#.data(using: .utf8)!
        let tab = try JSONDecoder().decode(FolderTab.self, from: old)
        XCTAssertNil(tab.customName)
        XCTAssertNil(tab.symbol)
    }
}
