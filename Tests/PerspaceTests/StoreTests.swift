import XCTest
@testable import Perspace

/// Store's backup behavior when loading the settings file, and the matching rules for desktop bindings. Each test uses its own temp folder and never touches real settings.
final class StoreLoadTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sftests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func writeState(_ json: String) throws {
        try Data(json.utf8).write(to: dir.appendingPathComponent("state.json"))
    }

    private func backups(_ prefix: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(prefix) }
    }

    func testMissingFileStartsEmpty() throws {
        let store = Store(stateDirectory: dir)
        XCTAssertTrue(store.state.workspaces.isEmpty)
        XCTAssertFalse(store.loadFailed)
        XCTAssertFalse(store.savingBlocked)
    }

    func testSaveAndReload() throws {
        let store = Store(stateDirectory: dir)
        let ws = store.addWorkspace(named: "Dev")
        store.saveNow()
        let again = Store(stateDirectory: dir)
        XCTAssertEqual(again.state.workspaces.map(\.id), [ws.id])
        XCTAssertEqual(try backups("state."), ["state.json"], "A valid settings file isn't backed up")
    }

    func testCorruptFileIsBackedUp() throws {
        try writeState("{ not json")
        let store = Store(stateDirectory: dir)
        XCTAssertTrue(store.loadFailed)
        XCTAssertTrue(store.state.workspaces.isEmpty)
        XCTAssertEqual(try backups("state.corrupt-").count, 1)
        XCTAssertFalse(store.savingBlocked)
    }

    func testWrongTypeIsBackedUpBeforeSaving() throws {
        let original = #"{"workspaces": {"oops": true}}"#
        try writeState(original)
        let store = Store(stateDirectory: dir)
        XCTAssertFalse(store.loadFailed)
        let partial = try backups("state.partial-")
        XCTAssertEqual(partial.count, 1)
        let saved = try String(contentsOf: dir.appendingPathComponent(partial[0]), encoding: .utf8)
        XCTAssertEqual(saved, original, "The backup holds the original content")
    }

    func testNewerSchemaIsBackedUp() throws {
        try writeState(#"{"schemaVersion": 99, "workspaces": []}"#)
        _ = Store(stateDirectory: dir)
        XCTAssertEqual(try backups("state.newer-v99-").count, 1)
    }

    func testUniqueName() throws {
        let store = Store(stateDirectory: dir)
        store.addWorkspace(named: "Dev")
        store.addWorkspace(named: "Dev")
        XCTAssertEqual(store.state.workspaces.map(\.name), ["Dev", "Dev 2"])
        XCTAssertEqual(store.uniqueName("  Dev  "), "Dev 3")
    }
}

final class SpaceBindingTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sftests-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func space(_ uuid: String, display: String = "D1", index: Int, id: UInt64 = 0) -> SpaceInfo {
        SpaceInfo(id: id, key: SpaceKey(spaceUUID: uuid, displayUUID: display, index: index),
                  isFullscreen: false, displayOrdinal: 1)
    }

    private func snapshot(_ spaces: [SpaceInfo], current: Int = 0) -> SpaceSnapshot {
        SpaceSnapshot(current: spaces[current], spaces: spaces, displayCount: 1)
    }

    func testMatchesByUUID() {
        let stored = SpaceKey(spaceUUID: "A", displayUUID: "D1", index: 1)
        let live = SpaceKey(spaceUUID: "A", displayUUID: "D2", index: 5)
        XCTAssertTrue(Store.matches(stored, live, liveUUIDs: ["A"], allowIndexFallback: false))
    }

    func testIndexFallbackOnlyWhenStoredUUIDIsGone() {
        let stored = SpaceKey(spaceUUID: "OLD", displayUUID: "D1", index: 2)
        let live = SpaceKey(spaceUUID: "NEW", displayUUID: "D1", index: 2)
        XCTAssertTrue(Store.matches(stored, live, liveUUIDs: ["NEW"], allowIndexFallback: true))
        XCTAssertFalse(Store.matches(stored, live, liveUUIDs: ["NEW", "OLD"], allowIndexFallback: true),
                       "The old UUID still exists, so it's a different desktop")
        XCTAssertFalse(Store.matches(stored, live, liveUUIDs: ["NEW"], allowIndexFallback: false))
        XCTAssertFalse(Store.matches(stored, SpaceKey(spaceUUID: "NEW", displayUUID: "D2", index: 2),
                                     liveUUIDs: ["NEW"], allowIndexFallback: true), "Different display")
    }

    func testBindAndResolve() {
        let store = Store(stateDirectory: dir)
        let ws = store.addWorkspace(named: "A")
        let s1 = space("U1", index: 1), s2 = space("U2", index: 2)
        let snap = snapshot([s1, s2])
        store.bind(ws.id, to: s1, in: snap)
        XCTAssertEqual(store.resolveWorkspace(for: s1, in: snap), ws.id)
        XCTAssertNil(store.resolveWorkspace(for: s2, in: snap))
    }

    func testRebindMovesWorkspace() {
        let store = Store(stateDirectory: dir)
        let ws = store.addWorkspace(named: "A")
        let s1 = space("U1", index: 1), s2 = space("U2", index: 2)
        let snap = snapshot([s1, s2])
        store.bind(ws.id, to: s1, in: snap)
        store.bind(ws.id, to: s2, in: snap)
        XCTAssertEqual(store.state.bindings.count, 1, "A workspace binds to only one desktop")
        XCTAssertEqual(store.resolveWorkspace(for: s2, in: snap), ws.id)
    }

    /// After a restart all UUIDs change: reconnect to the original workspace by "display + desktop index", and update to the new UUID
    func testAllUUIDsRegenerated() {
        let store = Store(stateDirectory: dir)
        let ws = store.addWorkspace(named: "A")
        let old = space("OLD1", index: 2)
        store.bind(ws.id, to: old, in: snapshot([space("OLD0", index: 1), old]))

        let new = space("NEW1", index: 2)
        let after = snapshot([space("NEW0", index: 1), new])
        XCTAssertEqual(store.resolveWorkspace(for: new, in: after), ws.id)
        XCTAssertEqual(store.state.bindings.first?.key.spaceUUID, "NEW1", "The binding is updated to the new UUID")
    }

    /// Desktops are visited one at a time. Reconnecting the first one must not make the others look like "deleted desktops":
    /// its refreshed UUID used to switch off the index fallback, and every other workspace lost its desktop.
    func testAllUUIDsRegeneratedWithSeveralBindings() {
        let store = Store(stateDirectory: dir)
        let a = store.addWorkspace(named: "A"), b = store.addWorkspace(named: "B"), c = store.addWorkspace(named: "C")
        let o1 = space("OLD1", index: 1), o2 = space("OLD2", index: 2), o3 = space("OLD3", index: 3)
        let before = snapshot([o1, o2, o3])
        store.bind(a.id, to: o1, in: before)
        store.bind(b.id, to: o2, in: before)
        store.bind(c.id, to: o3, in: before)

        let n1 = space("NEW1", index: 1), n2 = space("NEW2", index: 2), n3 = space("NEW3", index: 3)
        let after = snapshot([n1, n2, n3])
        XCTAssertEqual(store.resolveWorkspace(for: n2, in: after), b.id)
        XCTAssertEqual(store.resolveWorkspace(for: n1, in: after), a.id)
        XCTAssertEqual(store.resolveWorkspace(for: n3, in: after), c.id)
        XCTAssertEqual(Set(store.state.bindings.map(\.key.spaceUUID)), ["NEW1", "NEW2", "NEW3"])
    }

    func testIgnoredDesktopSurvivesUUIDRegeneration() {
        let store = Store(stateDirectory: dir)
        let a = store.addWorkspace(named: "A")
        let o1 = space("OLD1", index: 1), o2 = space("OLD2", index: 2)
        let before = snapshot([o1, o2])
        store.bind(a.id, to: o1, in: before)
        store.ignore(o2, in: before)

        let n1 = space("NEW1", index: 1), n2 = space("NEW2", index: 2)
        let after = snapshot([n1, n2])
        XCTAssertEqual(store.resolveWorkspace(for: n1, in: after), a.id)
        XCTAssertTrue(store.isIgnored(n2, in: after))
        XCTAssertNil(store.resolveWorkspace(for: n2, in: after))
    }

    /// Binding a workspace on a regenerated desktop stores a fresh UUID; the others must still be reconnected afterwards
    func testBindingAfterRegenerationKeepsOtherDesktops() {
        let store = Store(stateDirectory: dir)
        let a = store.addWorkspace(named: "A"), b = store.addWorkspace(named: "B"), c = store.addWorkspace(named: "C")
        let o1 = space("OLD1", index: 1), o2 = space("OLD2", index: 2), o3 = space("OLD3", index: 3)
        let before = snapshot([o1, o2, o3])
        store.bind(a.id, to: o1, in: before)
        store.bind(b.id, to: o2, in: before)

        let n1 = space("NEW1", index: 1), n2 = space("NEW2", index: 2), n3 = space("NEW3", index: 3)
        let after = snapshot([n1, n2, n3])
        store.bind(c.id, to: n3, in: after)
        XCTAssertEqual(store.resolveWorkspace(for: n1, in: after), a.id)
        XCTAssertEqual(store.resolveWorkspace(for: n2, in: after), b.id)
        XCTAssertEqual(store.resolveWorkspace(for: n3, in: after), c.id)
    }

    /// The fallback is decided per display: stable UUIDs on one display say nothing about another display whose UUIDs all changed
    func testRegenerationIsDecidedPerDisplay() {
        let store = Store(stateDirectory: dir)
        let a = store.addWorkspace(named: "A"), b = store.addWorkspace(named: "B")
        let d1 = space("U1", display: "D1", index: 1), old = space("OLD", display: "D2", index: 1)
        store.bind(a.id, to: d1, in: snapshot([d1, old]))
        store.bind(b.id, to: old, in: snapshot([d1, old]))

        let new = space("NEW", display: "D2", index: 1)
        let after = snapshot([d1, new])
        XCTAssertEqual(store.resolveWorkspace(for: new, in: after), b.id)
        XCTAssertEqual(store.resolveWorkspace(for: d1, in: after), a.id)
    }

    /// Display-only lookups (menu bar, tour) must not rewrite bindings, even when every UUID changed
    func testResolveWithoutRefreshDoesNotRewriteBindings() {
        let store = Store(stateDirectory: dir)
        let a = store.addWorkspace(named: "A")
        let old = space("OLD1", index: 1)
        store.bind(a.id, to: old, in: snapshot([old]))
        let new = space("NEW1", index: 1)
        XCTAssertEqual(store.resolveWorkspace(for: new, in: snapshot([new]), refresh: false), a.id)
        XCTAssertEqual(store.state.bindings.first?.key.spaceUUID, "OLD1")
    }

    func testDeletingWorkspaceRemovesItsBinding() {
        let store = Store(stateDirectory: dir)
        let a = store.addWorkspace(named: "A"), b = store.addWorkspace(named: "B")
        let s1 = space("U1", index: 1), s2 = space("U2", index: 2)
        let snap = snapshot([s1, s2])
        store.bind(a.id, to: s1, in: snap)
        store.bind(b.id, to: s2, in: snap)
        store.deleteWorkspace(a.id)
        XCTAssertNil(store.workspace(a.id))
        XCTAssertNil(store.binding(for: a.id))
        XCTAssertNil(store.resolveWorkspace(for: s1, in: snap))
        XCTAssertEqual(store.resolveWorkspace(for: s2, in: snap), b.id)
    }

    /// After deleting a desktop, the desktop that shifts into its position must not take over its workspace
    func testDeletedDesktopIsNotTakenOver() {
        let store = Store(stateDirectory: dir)
        let a = store.addWorkspace(named: "A"), b = store.addWorkspace(named: "B")
        let s1 = space("U1", index: 1), s2 = space("U2", index: 2), s3 = space("U3", index: 3)
        let snap = snapshot([s1, s2, s3])
        store.bind(a.id, to: s1, in: snap)
        store.bind(b.id, to: s2, in: snap)

        // Delete U2; U3 shifts into position 2
        let moved = space("U3", index: 2)
        let after = snapshot([s1, moved])
        XCTAssertNil(store.resolveWorkspace(for: moved, in: after))
        XCTAssertEqual(store.resolveWorkspace(for: s1, in: after), a.id)
    }

    /// Pressing 「這個桌面不需要」 ("No workspace for this desktop") on a bound desktop: the binding must also be removed so the workspace doesn't reopen on its own
    func testIgnoringBoundDesktopUnbindsIt() {
        let store = Store(stateDirectory: dir)
        let a = store.addWorkspace(named: "A"), b = store.addWorkspace(named: "B")
        let s1 = space("U1", index: 1), s2 = space("U2", index: 2)
        let snap = snapshot([s1, s2])
        store.bind(a.id, to: s1, in: snap)
        store.bind(b.id, to: s2, in: snap)

        store.ignore(s1, in: snap)
        XCTAssertNil(store.resolveWorkspace(for: s1, in: snap))
        XCTAssertTrue(store.isIgnored(s1, in: snap))
        XCTAssertNil(store.binding(for: a.id))
        XCTAssertEqual(store.resolveWorkspace(for: s2, in: snap), b.id, "Other desktops' bindings are unaffected")
        XCTAssertNotNil(store.workspace(a.id), "The workspace itself is kept")
    }

    func testIgnoreTwiceAddsOneEntry() {
        let store = Store(stateDirectory: dir)
        let s1 = space("U1", index: 1)
        store.ignore(s1, in: snapshot([s1]))
        store.ignore(s1, in: snapshot([s1]))
        XCTAssertEqual(store.state.ignoredSpaces.count, 1)
    }

    func testIgnoredDesktop() {
        let store = Store(stateDirectory: dir)
        let s1 = space("U1", index: 1), s2 = space("U2", index: 2)
        let snap = snapshot([s1, s2])
        store.ignore(s1)
        XCTAssertTrue(store.isIgnored(s1, in: snap))
        XCTAssertFalse(store.isIgnored(s2, in: snap))
        // Once bound, it's no longer "no workspace"
        let ws = store.addWorkspace(named: "A")
        store.bind(ws.id, to: s1, in: snap)
        XCTAssertFalse(store.isIgnored(s1, in: snap))
    }
}

final class StoreFavoritesTests: XCTestCase {
    private var dir: URL!
    private var store: Store!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sftests-\(UUID().uuidString)")
        store = Store(stateDirectory: dir)
        store.update { $0.favoriteFolders = ["/a", "/b", "/c"]; $0.defaultFolders = [] }
    }

    override func tearDownWithError() throws {
        // Flush the save scheduled 0.5 s after the last change: firing after the folder is gone would report a save failure
        store.saveNow()
        store = nil
        try? FileManager.default.removeItem(at: dir)
    }

    func testAddFavoritesSkipsDuplicates() {
        store.addFavorites([URL(fileURLWithPath: "/b"), URL(fileURLWithPath: "/d")])
        XCTAssertEqual(store.state.favoriteFolders, ["/a", "/b", "/c", "/d"])
        XCTAssertTrue(store.isFavorite("/d"))
    }

    func testDefaultsFollowFavoritesOrder() {
        store.setDefault("/c", true)
        store.setDefault("/a", true)
        XCTAssertEqual(store.state.defaultFolders, ["/a", "/c"], "Order follows the favorite folders, not the order they were checked")
        store.setDefault("/a", false)
        XCTAssertEqual(store.state.defaultFolders, ["/c"])
    }

    func testMovingFavoritesReordersDefaults() {
        store.setDefault("/a", true)
        store.setDefault("/c", true)
        store.moveFavorites(from: IndexSet(integer: 2), to: 0)
        XCTAssertEqual(store.state.favoriteFolders, ["/c", "/a", "/b"])
        XCTAssertEqual(store.state.defaultFolders, ["/c", "/a"])
    }

    func testRemovingFavoriteAlsoRemovesDefault() {
        store.setDefault("/b", true)
        store.removeFavorite("/b")
        XCTAssertEqual(store.state.favoriteFolders, ["/a", "/c"])
        XCTAssertTrue(store.state.defaultFolders.isEmpty)
    }

    func testNewWorkspaceGetsExistingDefaultFoldersOnly() throws {
        let real = dir.appendingPathComponent("real")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        store.update { $0.defaultFolders = [real.path, "/does/not/exist-\(UUID().uuidString)"] }
        let ws = store.addWorkspace(named: "A")
        XCTAssertEqual(ws.tabs.map(\.rootPath), [real.path])
        XCTAssertEqual(ws.activeTabID, ws.tabs.first?.id)
    }
}
