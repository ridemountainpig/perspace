import XCTest
@testable import Perspace

/// Closing folders that haven't been used for a while, and reopening closed folders (⇧⌘T, 「最近關閉的資料夾」)
final class AutoCloseTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func hoursAgo(_ h: Double) -> Date { now.addingTimeInterval(-h * 3600) }

    /// Workspace A: a pinned favorite, then own folders /active (shown), /old (used 3 days ago), /recent (1 hour ago), /unknown (never recorded)
    private func state(hours: Int? = 24) -> (AppState, Workspace) {
        var s = AppState()
        s.favoriteFolders = ["/fav"]
        s.defaultFolders = []
        s.autoCloseHours = hours
        var a = Workspace(name: "A")
        var fav = FolderTab(path: "/fav", pinned: true); fav.lastUsed = hoursAgo(1000)
        var active = FolderTab(path: "/active"); active.lastUsed = hoursAgo(500)
        var old = FolderTab(path: "/old"); old.lastUsed = hoursAgo(72); old.currentPath = "/old/sub"
        var recent = FolderTab(path: "/recent"); recent.lastUsed = hoursAgo(1)
        let unknown = FolderTab(path: "/unknown")
        a.tabs = [fav, active, old, recent, unknown]
        a.activeTabID = active.id
        s.workspaces = [a]
        return (s, a)
    }

    private func paths(_ s: AppState, _ id: UUID) -> [String] { s.workspace(id)!.tabs.map(\.rootPath) }

    func testClosesOnlyUnusedOwnFoldersAndKeepsThemForReopening() throws {
        var (s, a) = state()
        XCTAssertEqual(s.closeStaleTabs(now: now), 1)
        XCTAssertEqual(paths(s, a.id), ["/fav", "/active", "/recent", "/unknown"])
        XCTAssertEqual(s.recentlyClosed.map(\.tab.rootPath), ["/old"])
        XCTAssertEqual(s.recentlyClosed.first?.tab.currentPath, "/old/sub", "It's kept where it was")
        XCTAssertEqual(s.recentlyClosed.first?.workspaceID, a.id)
    }

    func testFoldersOnScreenAndUnrecordedOnesCountAsUsedNow() throws {
        var (s, a) = state()
        s.closeStaleTabs(now: now)
        let tabs = try XCTUnwrap(s.workspace(a.id)?.tabs)
        XCTAssertEqual(tabs.first { $0.rootPath == "/active" }?.lastUsed, now)
        XCTAssertEqual(tabs.first { $0.rootPath == "/unknown" }?.lastUsed, now, "Turning this on never closes everything at once")
        XCTAssertEqual(tabs.first { $0.rootPath == "/fav" }?.lastUsed, hoursAgo(1000), "Favorites are left alone")
    }

    func testRightPaneAndOtherDesktopsWindowsAreKept() throws {
        var (s, a) = state()
        s.updateWorkspace(a.id) { $0.splitTabID = $0.tabs[2].id }
        XCTAssertEqual(s.closeStaleTabs(now: now), 0)

        (s, a) = state()
        var view = WorkspaceView(copying: a)
        view.activeTabID = a.tabs[2].id // /old, shown in another desktop's window
        s.views = [view]
        XCTAssertEqual(s.closeStaleTabs(now: now), 0)
        XCTAssertTrue(paths(s, a.id).contains("/old"))

        (s, a) = state()
        XCTAssertEqual(s.closeStaleTabs(now: now.addingTimeInterval(48 * 3600)), 2, "Later, more folders go stale")
        XCTAssertFalse(paths(s, a.id).contains("/recent"))
    }

    func testNeverByDefault() {
        var (s, a) = state(hours: nil)
        let before = s
        XCTAssertEqual(s.closeStaleTabs(now: now), 0)
        XCTAssertEqual(s, before)
        XCTAssertNil(AppState().autoCloseHours)
        (s, a) = state(hours: 0)
        XCTAssertEqual(s.closeStaleTabs(now: now), 0)
        XCTAssertEqual(paths(s, a.id).count, 5)
    }

    func testClosingByHandIsKeptToo() throws {
        var (s, a) = state(hours: nil)
        XCTAssertFalse(s.closeTab(a.tabs[0].id, in: a.id), "Pinned favorites aren't closed this way")
        XCTAssertTrue(s.closeTab(a.tabs[3].id, in: a.id, at: now))
        XCTAssertTrue(s.closeTab(a.tabs[2].id, in: a.id, at: now))
        XCTAssertEqual(s.recentlyClosed.map(\.tab.rootPath), ["/old", "/recent"], "Newest first")
    }

    func testReopenBringsBackTheMostRecentOrThePickedOne() throws {
        var (s, a) = state(hours: nil)
        var b = Workspace(name: "B")
        b.tabs = [FolderTab(path: "/b")]
        s.workspaces.append(b)
        s.closeTab(a.tabs[2].id, in: a.id, at: now)
        s.closeTab(a.tabs[3].id, in: a.id, at: now)
        s.closeTab(b.tabs[0].id, in: b.id, at: now)

        let last = try XCTUnwrap(s.takeClosedFolder(for: a.id, at: now))
        XCTAssertEqual(last.rootPath, "/recent", "The most recently closed folder of this workspace, not another's")
        XCTAssertEqual(last.lastUsed, now)
        let picked = try XCTUnwrap(s.takeClosedFolder(a.tabs[2].id, for: a.id, at: now))
        XCTAssertEqual(picked.currentPath, "/old/sub")
        XCTAssertNil(s.takeClosedFolder(for: a.id, at: now))
        XCTAssertEqual(s.recentlyClosed.map(\.tab.rootPath), ["/b"])
    }

    func testRecentlyClosedIsCappedAndForgetsDeletedWorkspaces() {
        var (s, a) = state(hours: nil)
        for i in 0..<(AppState.recentlyClosedLimit + 5) {
            s.recordClosed(FolderTab(path: "/f\(i)"), from: a.id, at: now)
        }
        XCTAssertEqual(s.recentlyClosed.count, AppState.recentlyClosedLimit)
        XCTAssertEqual(s.recentlyClosed.first?.tab.rootPath, "/f\(AppState.recentlyClosedLimit + 4)")
        s.recordClosed(FolderTab(path: "/gone"), from: UUID(), at: now)
        s.closeStaleTabs(now: now)
        XCTAssertFalse(s.recentlyClosed.contains { $0.tab.rootPath == "/gone" })
    }

    func testMarkUsedSkipsRewritesWithinAMinute() {
        var ws = Workspace(name: "A")
        ws.tabs = [FolderTab(path: "/x")]
        let id = ws.tabs[0].id
        ws.markUsed(id, at: now)
        XCTAssertEqual(ws.tabs[0].lastUsed, now)
        ws.markUsed(id, at: now.addingTimeInterval(30))
        XCTAssertEqual(ws.tabs[0].lastUsed, now)
        ws.markUsed(id, at: now.addingTimeInterval(90))
        XCTAssertEqual(ws.tabs[0].lastUsed, now.addingTimeInterval(90))
    }

    func testSettingsRoundTripAndOldFilesDecode() throws {
        var (s, a) = state()
        s.closeTab(a.tabs[2].id, in: a.id, at: now)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        lossyDecodeSkipped = 0
        let back = try decoder.decode(AppState.self, from: encoder.encode(s))
        XCTAssertEqual(back.autoCloseHours, 24)
        XCTAssertEqual(back.recentlyClosed, s.recentlyClosed)
        XCTAssertEqual(back.workspaces[0].tabs.map(\.lastUsed), s.workspaces[0].tabs.map(\.lastUsed))

        let old = try decoder.decode(AppState.self, from: Data(#"{"workspaces": [{"id": "11111111-1111-1111-1111-111111111111", "tabs": [{"rootPath": "/x"}]}]}"#.utf8))
        XCTAssertNil(old.autoCloseHours)
        XCTAssertTrue(old.recentlyClosed.isEmpty)
        XCTAssertNil(old.workspaces[0].tabs[0].lastUsed)
        XCTAssertEqual(lossyDecodeSkipped, 0)
    }
}
