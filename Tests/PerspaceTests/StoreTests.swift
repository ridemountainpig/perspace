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

    func testFavoriteIconIsKeptUntilTheFavoriteIsRemoved() {
        let store = Store(stateDirectory: dir)
        let path = NSHomeDirectory() + "/Desktop"
        store.setFavoriteSymbol("star", for: path)
        XCTAssertEqual(FolderSymbol.symbol(for: path, custom: store.state.favoriteSymbols), "star")
        store.setFavoriteSymbol(nil, for: path)
        XCTAssertEqual(FolderSymbol.symbol(for: path, custom: store.state.favoriteSymbols), "menubar.dock.rectangle",
                       "Back to the standard symbol")
        store.setFavoriteSymbol("star", for: path)
        store.removeFavorite(path)
        XCTAssertNil(store.state.favoriteSymbols[path])
    }

    func testOpenWindowKeepsItsViewAfterUnbinding() throws {
        let store = Store(stateDirectory: dir)
        let ws = store.addWorkspace(named: "A")
        let s1 = space("U1", index: 1), s2 = space("U2", index: 2)
        let snap = snapshot([s1, s2])
        store.bind(ws.id, to: s1, in: snap)
        let view = try XCTUnwrap(store.bind(ws.id, to: s2, in: snap))
        store.openViewIDs = [view]
        store.unbind(ws.id)
        XCTAssertTrue(store.state.views.contains { $0.id == view }, "Its window is still open, so it keeps browsing on its own")
        XCTAssertEqual(store.bind(ws.id, to: s2, in: snap, reusing: view), view, "Using it here again keeps that window as it is")
        store.openViewIDs = []
        store.unbind(ws.id)
        XCTAssertTrue(store.state.views.isEmpty)
    }

    func testNewDesktopGetsAViewWhileAnotherWindowBrowsesTheWorkspaceItself() {
        let store = Store(stateDirectory: dir)
        let ws = store.addWorkspace(named: "A")
        let s1 = space("U1", index: 1)
        XCTAssertNotNil(store.bind(ws.id, to: s1, in: snapshot([s1]), ownStateInUse: true))
    }

    func testPinningAFolderThatIsAlreadyAFavoriteKeepsTheTab() throws {
        let store = Store(stateDirectory: dir)
        let ws = store.addWorkspace(named: "A")
        let downloads = NSHomeDirectory() + "/Downloads"
        var tab = FolderTab(path: downloads)
        tab.backStack = ["/tmp"]
        store.updateWorkspace(ws.id) { $0.tabs.append(tab) }
        store.pinTab(tab.id, in: ws.id)
        XCTAssertEqual(store.workspace(ws.id)?.tabs.first { $0.id == tab.id }?.backStack, ["/tmp"])
    }

    func testWorkspaceCanBeOnSeveralDesktops() {
        let store = Store(stateDirectory: dir)
        let ws = store.addWorkspace(named: "A")
        let s1 = space("U1", index: 1), s2 = space("U2", index: 2)
        let snap = snapshot([s1, s2])
        XCTAssertNil(store.bind(ws.id, to: s1, in: snap), "The first desktop browses the workspace itself")
        let view = store.bind(ws.id, to: s2, in: snap)
        XCTAssertNotNil(view, "A further desktop gets its own view")
        XCTAssertEqual(store.state.bindings.count, 2)
        XCTAssertEqual(store.resolveWorkspace(for: s1, in: snap), ws.id)
        XCTAssertEqual(store.resolveBinding(for: s2, in: snap)?.viewID, view)
        XCTAssertEqual(store.bind(ws.id, to: s2, in: snap), view, "Binding again keeps the same view")
        XCTAssertEqual(store.state.views.count, 1)
    }

    func testBindingAnotherWorkspaceReplacesTheDesktopsOwn() {
        let store = Store(stateDirectory: dir)
        let a = store.addWorkspace(named: "A"), b = store.addWorkspace(named: "B")
        let s1 = space("U1", index: 1), s2 = space("U2", index: 2)
        let snap = snapshot([s1, s2])
        store.bind(a.id, to: s1, in: snap)
        store.bind(a.id, to: s2, in: snap)
        store.bind(b.id, to: s2, in: snap)
        XCTAssertEqual(store.resolveWorkspace(for: s2, in: snap), b.id)
        XCTAssertEqual(store.resolveWorkspace(for: s1, in: snap), a.id)
        XCTAssertTrue(store.state.views.isEmpty, "The replaced desktop's view is dropped")
    }

    func testEachDesktopBrowsesOnItsOwnButSharesFolders() throws {
        let store = Store(stateDirectory: dir)
        let ws = store.addWorkspace(named: "A")
        let s1 = space("U1", index: 1), s2 = space("U2", index: 2)
        let snap = snapshot([s1, s2])
        store.bind(ws.id, to: s1, in: snap)
        let view = try XCTUnwrap(store.bind(ws.id, to: s2, in: snap))
        let tab = try XCTUnwrap(store.workspace(ws.id)?.tabs.first)

        // Browsing in the second desktop's window doesn't move the first one
        store.updateWorkspace(ws.id, view: view) { w in
            w.tabs[0].currentPath = tab.rootPath + "/Sub"
            w.activeTabID = w.tabs[1].id
        }
        XCTAssertEqual(store.workspace(ws.id)?.tabs.first?.currentPath, tab.rootPath)
        XCTAssertEqual(store.workspace(ws.id)?.activeTabID, tab.id)
        XCTAssertEqual(store.workspace(ws.id, view: view)?.tabs.first?.currentPath, tab.rootPath + "/Sub")
        XCTAssertEqual(store.workspace(ws.id, view: view)?.activeTabID, store.workspace(ws.id)?.tabs[1].id)

        // A folder added in one window shows up in the other, starting at its own folder
        store.updateWorkspace(ws.id, view: view) { $0.tabs.append(FolderTab(path: "/tmp")) }
        XCTAssertEqual(store.workspace(ws.id)?.tabs.last?.rootPath, "/tmp")
        store.updateWorkspace(ws.id) { w in w.tabs[w.tabs.count - 1].currentPath = "/tmp/x" }
        XCTAssertEqual(store.workspace(ws.id, view: view)?.tabs.last?.currentPath, "/tmp",
                       "The view keeps its own place in the folder")

        // Renaming and removing are shared
        store.updateWorkspace(ws.id, view: view) { $0.name = "B"; $0.removeTab($0.tabs[0].id) }
        XCTAssertEqual(store.workspace(ws.id)?.name, "B")
        XCTAssertFalse(store.workspace(ws.id)?.tabs.contains { $0.id == tab.id } ?? true)
        XCTAssertNotEqual(store.workspace(ws.id)?.activeTabID, tab.id, "The first window moves off the removed folder")
    }

    func testMovingAWindowKeepsItsView() throws {
        let store = Store(stateDirectory: dir)
        let ws = store.addWorkspace(named: "A")
        let s1 = space("U1", index: 1), s2 = space("U2", index: 2), s3 = space("U3", index: 3)
        let snap = snapshot([s1, s2, s3])
        store.bind(ws.id, to: s1, in: snap)
        let view = try XCTUnwrap(store.bind(ws.id, to: s2, in: snap))
        store.moveBinding(of: ws.id, view: view, to: s3, in: snap)
        XCTAssertNil(store.resolveWorkspace(for: s2, in: snap))
        XCTAssertEqual(store.resolveBinding(for: s3, in: snap)?.viewID, view)
        XCTAssertEqual(store.resolveBinding(for: s1, in: snap)?.viewID, nil)
    }

    func testUnbindingOneDesktopKeepsTheOthers() throws {
        let store = Store(stateDirectory: dir)
        let ws = store.addWorkspace(named: "A")
        let s1 = space("U1", index: 1), s2 = space("U2", index: 2)
        let snap = snapshot([s1, s2])
        store.bind(ws.id, to: s1, in: snap)
        store.bind(ws.id, to: s2, in: snap)
        store.unbind(ws.id, from: s2, in: snap)
        XCTAssertEqual(store.resolveWorkspace(for: s1, in: snap), ws.id)
        XCTAssertNil(store.resolveWorkspace(for: s2, in: snap))
        XCTAssertTrue(store.state.views.isEmpty)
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

    private func pinned(_ id: UUID) -> [String] { store.workspace(id)!.tabs.filter(\.pinned).map(\.rootPath) }
    private func own(_ id: UUID) -> [String] { store.workspace(id)!.ownTabs.map(\.rootPath) }

    func testNewWorkspaceStartsWithFavoritesPinned() {
        let ws = store.addWorkspace(named: "A")
        XCTAssertEqual(ws.tabs.map(\.rootPath), ["/a", "/b", "/c"])
        XCTAssertTrue(ws.tabs.allSatisfy(\.pinned))
        XCTAssertEqual(ws.activeTabID, ws.tabs.first?.id)
    }

    func testFavoriteChangesApplyToEveryWorkspace() {
        let a = store.addWorkspace(named: "A"), b = store.addWorkspace(named: "B")
        store.updateWorkspace(a.id) { $0.tabs.append(FolderTab(path: "/own")) }
        store.addFavorites([URL(fileURLWithPath: "/d")])
        XCTAssertEqual(pinned(a.id), ["/a", "/b", "/c", "/d"])
        XCTAssertEqual(pinned(b.id), ["/a", "/b", "/c", "/d"])
        XCTAssertEqual(own(a.id), ["/own"], "A workspace's own folders stay, below the pinned ones")
        XCTAssertEqual(store.workspace(a.id)!.tabs.last?.rootPath, "/own")

        store.moveFavorites(from: IndexSet(integer: 2), to: 0)
        XCTAssertEqual(pinned(b.id), ["/c", "/a", "/b", "/d"])

        store.removeFavorite("/b")
        XCTAssertEqual(store.state.favoriteFolders, ["/c", "/a", "/d"])
        XCTAssertEqual(pinned(a.id), ["/c", "/a", "/d"])
        XCTAssertEqual(own(a.id), ["/own"])
    }

    func testPinningKeepsEachWorkspacesBrowsingState() {
        let a = store.addWorkspace(named: "A"), b = store.addWorkspace(named: "B")
        store.updateWorkspace(a.id) { $0.tabs[0].currentPath = "/a/deep" }
        store.addFavorites([URL(fileURLWithPath: "/d")])
        XCTAssertEqual(store.workspace(a.id)!.tabs[0].currentPath, "/a/deep", "Re-syncing doesn't reset where a pinned folder is")
        XCTAssertEqual(store.workspace(b.id)!.tabs[0].currentPath, "/a")
    }

    func testNewFavoriteReusesTheWorkspacesOwnTabAtThatFolder() {
        let a = store.addWorkspace(named: "A")
        var tab = FolderTab(path: "/d")
        tab.currentPath = "/d/x"
        store.updateWorkspace(a.id) { $0.tabs.append(tab) }
        store.addFavorites([URL(fileURLWithPath: "/d")])
        let ws = store.workspace(a.id)!
        XCTAssertEqual(ws.tabs.filter { $0.rootPath == "/d" }.count, 1, "Not listed twice")
        XCTAssertEqual(ws.tabs.first { $0.rootPath == "/d" }?.id, tab.id)
        XCTAssertEqual(ws.tabs.first { $0.rootPath == "/d" }?.currentPath, "/d/x")
        XCTAssertTrue(ws.ownTabs.isEmpty)
    }

    func testPinTabPinsItWhereItIsNow() {
        let a = store.addWorkspace(named: "A"), b = store.addWorkspace(named: "B")
        var tab = FolderTab(path: "/x")
        tab.currentPath = "/x/y"
        store.updateWorkspace(a.id) { $0.tabs.append(tab) }
        store.pinTab(tab.id, in: a.id)
        XCTAssertEqual(store.state.favoriteFolders.last, "/x/y")
        let pinnedTab = store.workspace(a.id)!.tabs.first { $0.id == tab.id }
        XCTAssertEqual(pinnedTab?.pinned, true)
        XCTAssertEqual(pinnedTab?.rootPath, "/x/y")
        XCTAssertTrue(store.workspace(a.id)!.ownTabs.isEmpty)
        XCTAssertEqual(pinned(b.id).last, "/x/y")
    }

    func testReorderingKeepsPinnedFoldersFirst() {
        var ws = Workspace(name: "A")
        ws.tabs = [FolderTab(path: "/own1"), FolderTab(path: "/p", pinned: true), FolderTab(path: "/own2")]
        ws.keepPinnedFirst()
        XCTAssertEqual(ws.tabs.map(\.rootPath), ["/p", "/own1", "/own2"])
    }

    func testOldSettingsGetPinnedTabsOnLoad() throws {
        var old = AppState()
        old.favoriteFolders = ["/a"]
        old.defaultFolders = [] // Otherwise decoding merges the built-in default folders into the favorites
        var ws = Workspace(name: "Old")
        ws.tabs = [FolderTab(path: "/own"), FolderTab(path: "/a")]
        old.workspaces = [ws]
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let loadDir = dir.appendingPathComponent("load")
        try FileManager.default.createDirectory(at: loadDir, withIntermediateDirectories: true)
        try encoder.encode(old).write(to: loadDir.appendingPathComponent("state.json"))
        let loaded = Store(stateDirectory: loadDir).state.workspaces[0]
        XCTAssertEqual(loaded.tabs.map(\.rootPath), ["/a", "/own"], "Its own tab at the favorite becomes the pinned one, first")
        XCTAssertEqual(loaded.tabs.map(\.pinned), [true, false])
    }
}
