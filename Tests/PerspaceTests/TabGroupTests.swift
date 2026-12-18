import XCTest
@testable import Perspace

/// Groups of temporary folders in the sidebar
final class TabGroupTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// Workspace A: a favorite, kept /k, then temporary /a /b /c (/a shown)
    private func state() -> (AppState, Workspace) {
        var s = AppState()
        s.favoriteFolders = ["/fav"]
        s.defaultFolders = []
        var a = Workspace(name: "A")
        var k = FolderTab(path: "/k"); k.kept = true
        a.tabs = [FolderTab(path: "/fav", pinned: true), k] + ["/a", "/b", "/c"].map { FolderTab(path: $0) }
        a.activeTabID = a.tabs[2].id
        s.workspaces = [a]
        return (s, a)
    }

    private func paths(_ s: AppState, _ id: UUID) -> [String] { s.workspace(id)!.tabs.map(\.rootPath) }
    private func id(_ a: Workspace, _ path: String) -> UUID { a.tabs.first { $0.rootPath == path }!.id }
    private func group(_ s: AppState, _ a: Workspace, _ path: String) -> UUID? {
        s.workspace(a.id)!.tabs.first { $0.rootPath == path }?.groupID
    }

    func testGroupedFoldersComeFirstAmongTheTemporaryOnes() throws {
        var (s, a) = state()
        var g: UUID!
        s.updateWorkspace(a.id) { g = $0.addGroup(named: "  Docs ", with: [self.id(a, "/c")]) }
        XCTAssertEqual(s.workspace(a.id)?.groups.map(\.name), ["Docs"])
        XCTAssertEqual(paths(s, a.id), ["/fav", "/k", "/c", "/a", "/b"])
        s.updateWorkspace(a.id) { $0.setGroup(self.id(a, "/a"), g) }
        XCTAssertEqual(paths(s, a.id), ["/fav", "/k", "/c", "/a", "/b"], "Joins at the end of the group")
        XCTAssertEqual(s.workspace(a.id)?.tabs(in: g).map(\.rootPath), ["/c", "/a"])

        s.updateWorkspace(a.id) { $0.setGroup(self.id(a, "/c"), nil) }
        XCTAssertEqual(paths(s, a.id), ["/fav", "/k", "/a", "/c", "/b"], "Leaves to the top of the folders in no group")
        XCTAssertNil(group(s, a, "/c"))
    }

    func testGroupOrderAndEmptyName() {
        var (s, a) = state()
        var g1: UUID!, g2: UUID!
        s.updateWorkspace(a.id) { ws in
            g1 = ws.addGroup(named: "One", with: [self.id(a, "/b")])
            g2 = ws.addGroup(named: "", with: [self.id(a, "/c")])
        }
        XCTAssertEqual(s.workspace(a.id)?.groups.last?.name, L("New Group"))
        XCTAssertEqual(paths(s, a.id), ["/fav", "/k", "/b", "/c", "/a"])
        s.updateWorkspace(a.id) { $0.moveGroup(g2, toIndex: 0) }
        XCTAssertEqual(paths(s, a.id), ["/fav", "/k", "/c", "/b", "/a"])
        s.updateWorkspace(a.id) { $0.renameGroup(g1, to: "Renamed") }
        XCTAssertEqual(s.workspace(a.id)?.groups.map(\.name), [L("New Group"), "Renamed"])
    }

    func testUngroupKeepsTheFolders() {
        var (s, a) = state()
        var g: UUID!
        s.updateWorkspace(a.id) { g = $0.addGroup(named: "G", with: [self.id(a, "/b"), self.id(a, "/c")]) }
        s.updateWorkspace(a.id) { $0.ungroup(g) }
        XCTAssertTrue(s.workspace(a.id)!.groups.isEmpty)
        XCTAssertEqual(paths(s, a.id), ["/fav", "/k", "/b", "/c", "/a"])
        XCTAssertTrue(s.workspace(a.id)!.tabs.allSatisfy { $0.groupID == nil })
    }

    func testPinnedFoldersAndFavoritesCantBeGrouped() {
        var (s, a) = state()
        var g: UUID!
        s.updateWorkspace(a.id) { g = $0.addGroup(named: "G", with: [self.id(a, "/k"), self.id(a, "/fav")]) }
        XCTAssertTrue(s.workspace(a.id)!.tabs(in: g).isEmpty)

        // Pinning a grouped folder takes it out of the group
        s.updateWorkspace(a.id) { $0.setGroup(self.id(a, "/b"), g) }
        s.updateWorkspace(a.id) { $0.setKept(self.id(a, "/b"), true) }
        XCTAssertNil(group(s, a, "/b"))
        XCTAssertEqual(paths(s, a.id), ["/fav", "/k", "/b", "/a", "/c"])
    }

    func testGroupStaysWhenItsFoldersCloseAndTheyReopenIntoIt() throws {
        var (s, a) = state()
        var g: UUID!
        s.updateWorkspace(a.id) { g = $0.addGroup(named: "G", with: [self.id(a, "/b"), self.id(a, "/c")]) }
        XCTAssertEqual(s.closeTemporaryTabs(in: a.id, at: now), 3)
        XCTAssertEqual(s.workspace(a.id)?.groups.map(\.id), [g], "The group stays, empty")
        s.reopenClosedFolder(in: a.id, at: now) // /b
        s.reopenClosedFolder(in: a.id, at: now) // /c
        s.reopenClosedFolder(in: a.id, at: now) // /a
        XCTAssertEqual(paths(s, a.id), ["/fav", "/k", "/b", "/c", "/a"])
        XCTAssertEqual(group(s, a, "/b"), g)

        // A folder whose group is gone reopens in no group
        s.closeTab(id(a, "/b"), in: a.id, at: now)
        s.updateWorkspace(a.id) { $0.ungroup(g) }
        s.reopenClosedFolder(in: a.id, at: now)
        XCTAssertNil(group(s, a, "/b"))
    }

    func testNewFoldersGoBelowTheGroups() {
        var (s, a) = state()
        s.updateWorkspace(a.id) { _ = $0.addGroup(named: "G", with: [self.id(a, "/c")]) }
        s.updateWorkspace(a.id) { ws in
            ws.tabs.insert(FolderTab(path: "/new"), at: 2) // Dropped at the top of the temporary folders
            ws.keepPinnedFirst()
        }
        XCTAssertEqual(paths(s, a.id), ["/fav", "/k", "/c", "/new", "/a", "/b"])
    }

    func testSidebarSections() {
        var (s, a) = state()
        var g: UUID!
        s.updateWorkspace(a.id) { g = $0.addGroup(named: "G", with: [self.id(a, "/c")]) }
        let ws = s.workspace(a.id)!
        let sections = BrowserModel.sidebarSections(ws.tabs, groups: ws.groups, primary: ws.activeTabID, secondary: nil)
        XCTAssertEqual(sections.kept.map { $0.map(\.rootPath) }, [["/k"]])
        XCTAssertEqual(sections.groups.map(\.group.id), [g])
        XCTAssertEqual(sections.groups.first?.slots.map { $0.map(\.rootPath) }, [["/c"]])
        XCTAssertEqual(sections.loose.map { $0.map(\.rootPath) }, [["/a"], ["/b"]])
        XCTAssertEqual(sections.all.count, 4)

        // An empty group is still listed
        var empty = ws
        empty.ungroup(g)
        empty.addGroup(named: "Empty")
        let e = BrowserModel.sidebarSections(empty.tabs, groups: empty.groups, primary: nil, secondary: nil)
        XCTAssertEqual(e.groups.count, 1)
        XCTAssertTrue(e.groups[0].slots.isEmpty)
    }

    func testMovedToAnotherWorkspaceLeavesItsGroup() {
        var (s, a) = state()
        var b = Workspace(name: "B")
        b.tabs = [FolderTab(path: "/fav", pinned: true)]
        s.workspaces.append(b)
        s.updateWorkspace(a.id) { _ = $0.addGroup(named: "G", with: [self.id(a, "/b")]) }
        XCTAssertTrue(s.moveTab(id(a, "/b"), from: a.id, to: b.id))
        XCTAssertNil(s.workspace(b.id)?.tabs.last?.groupID)
    }

    func testRoundTripAndMissingGroups() throws {
        var (s, a) = state()
        s.updateWorkspace(a.id) { ws in
            let g = ws.addGroup(named: "G", with: [self.id(a, "/b")])
            ws.setGroupCollapsed(g, true)
        }
        let data = try JSONEncoder().encode(s.workspace(a.id)!)
        let decoded = try JSONDecoder().decode(Workspace.self, from: data)
        XCTAssertEqual(decoded.groups.first?.collapsed, true)
        XCTAssertEqual(decoded.tabs(in: decoded.groups[0].id).map(\.rootPath), ["/b"])

        // A folder in a group the file doesn't have: out of it
        var orphan = s.workspace(a.id)!
        orphan.groups = []
        let reread = try JSONDecoder().decode(Workspace.self, from: JSONEncoder().encode(orphan))
        XCTAssertTrue(reread.tabs.allSatisfy { $0.groupID == nil })
    }
}
