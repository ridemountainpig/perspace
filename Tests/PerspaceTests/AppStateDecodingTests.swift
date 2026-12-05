import XCTest
@testable import Perspace

/// Lenient decoding of the settings file (state.json): broken parts must be skipped *and recorded*, so Store backs up the original file before saving.
final class AppStateDecodingTests: XCTestCase {
    private func decode(_ json: String) throws -> AppState {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        lossyDecodeSkipped = 0
        return try decoder.decode(AppState.self, from: Data(json.utf8))
    }

    private let wsID = "11111111-1111-1111-1111-111111111111"
    private let tabID = "22222222-2222-2222-2222-222222222222"

    func testRoundTrip() throws {
        var ws = Workspace(name: "Dev")
        var tab = FolderTab(path: "/tmp/a")
        tab.selection = ["x.txt"]
        ws.tabs = [tab, FolderTab(path: "/tmp/b")]
        ws.activeTabID = tab.id
        ws.colorHex = "#FF0000"
        var state = AppState()
        state.workspaces = [ws]
        state.bindings = [SpaceBinding(workspaceID: ws.id, key: SpaceKey(spaceUUID: "S1", displayUUID: "D1", index: 2),
                                       lastSeen: Date(timeIntervalSince1970: 1_700_000_000))]
        state.onboardingVersion = 3

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let json = String(decoding: try encoder.encode(state), as: UTF8.self)
        let back = try decode(json)
        XCTAssertEqual(back.workspaces, state.workspaces)
        XCTAssertEqual(back.bindings, state.bindings)
        XCTAssertEqual(back.onboardingVersion, 3)
        XCTAssertEqual(lossyDecodeSkipped, 0)
    }

    func testEmptyObjectUsesDefaultsWithoutSkips() throws {
        let s = try decode("{}")
        XCTAssertTrue(s.workspaces.isEmpty)
        XCTAssertEqual(s.schemaVersion, AppState.currentSchemaVersion)
        XCTAssertNil(s.onboardingVersion)
        XCTAssertTrue(s.askOnUnboundDesktop)
        XCTAssertEqual(lossyDecodeSkipped, 0, "Missing fields use defaults and don't count as corrupt")
    }

    func testBadWorkspaceIsSkippedAndCounted() throws {
        let s = try decode("""
        {"workspaces": [{"id": "\(wsID)", "name": "OK"}, {"name": "no id"}]}
        """)
        XCTAssertEqual(s.workspaces.map(\.name), ["OK"])
        XCTAssertEqual(lossyDecodeSkipped, 1)
    }

    /// This used to become an empty array without being counted: no backup, and the next save would wipe all workspaces
    func testWrongTypeForWorkspacesIsCounted() throws {
        let s = try decode(#"{"workspaces": {"oops": true}}"#)
        XCTAssertTrue(s.workspaces.isEmpty)
        XCTAssertGreaterThan(lossyDecodeSkipped, 0)
    }

    func testWrongTypeForTopLevelFieldsIsCounted() throws {
        _ = try decode(#"{"bindings": "x", "favoriteFolders": 3, "askOnUnboundDesktop": "yes"}"#)
        XCTAssertEqual(lossyDecodeSkipped, 3)
    }

    func testWrongTypeForTabsIsCounted() throws {
        let s = try decode("""
        {"workspaces": [{"id": "\(wsID)", "name": "A", "tabs": "nope"}]}
        """)
        XCTAssertEqual(s.workspaces.count, 1)
        XCTAssertTrue(s.workspaces[0].tabs.isEmpty)
        XCTAssertGreaterThan(lossyDecodeSkipped, 0)
    }

    func testTabWithOnlyCurrentPathAndInvalidActiveTab() throws {
        let s = try decode("""
        {"workspaces": [{"id": "\(wsID)", "name": "A",
          "tabs": [{"id": "\(tabID)", "currentPath": "/tmp/x"}],
          "activeTabID": "33333333-3333-3333-3333-333333333333",
          "splitTabID": "\(tabID)"}]}
        """)
        let ws = try XCTUnwrap(s.workspaces.first)
        XCTAssertEqual(ws.tabs.first?.rootPath, "/tmp/x")
        XCTAssertEqual(ws.activeTabID, ws.tabs.first?.id, "A missing activeTabID falls back to the first tab")
        XCTAssertNil(ws.splitTabID, "The right pane can't show the same tab as the left")
    }

    func testExistingUsersSkipOnboarding() throws {
        let s = try decode("""
        {"workspaces": [{"id": "\(wsID)", "name": "A"}]}
        """)
        XCTAssertEqual(s.onboardingVersion, 1)
    }

    func testDefaultFoldersAreAlwaysFavorites() throws {
        let s = try decode(#"{"defaultFolders": ["/tmp/d"], "favoriteFolders": ["/tmp/f"]}"#)
        XCTAssertEqual(s.favoriteFolders, ["/tmp/d", "/tmp/f"])
    }
}

final class WorkspaceTests: XCTestCase {
    func testRemoveActiveTabPromotesSplit() {
        var ws = Workspace(name: "A")
        let a = FolderTab(path: "/a"), b = FolderTab(path: "/b"), c = FolderTab(path: "/c")
        ws.tabs = [a, b, c]
        ws.activeTabID = a.id
        ws.splitTabID = c.id
        ws.removeTab(a.id)
        XCTAssertEqual(ws.activeTabID, c.id)
        XCTAssertNil(ws.splitTabID)
    }

    func testRemoveSplitTabKeepsActive() {
        var ws = Workspace(name: "A")
        let a = FolderTab(path: "/a"), b = FolderTab(path: "/b")
        ws.tabs = [a, b]
        ws.activeTabID = a.id
        ws.splitTabID = b.id
        ws.removeTab(b.id)
        XCTAssertEqual(ws.activeTabID, a.id)
        XCTAssertNil(ws.splitTabID)
    }

    func testRemoveLastTab() {
        var ws = Workspace(name: "A")
        let a = FolderTab(path: "/a")
        ws.tabs = [a]
        ws.activeTabID = a.id
        ws.removeTab(a.id)
        XCTAssertNil(ws.activeTabID)
        XCTAssertTrue(ws.tabs.isEmpty)
    }
}
