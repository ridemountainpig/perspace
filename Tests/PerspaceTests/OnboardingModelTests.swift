import XCTest
@testable import Perspace

/// The welcome tour's data model: which desktops get a workspace, what gets created/bound when continuing,
/// and that paging back and forth never duplicates or leaks workspaces. Uses its own Store and a fake desktop list.
final class OnboardingModelTests: XCTestCase {
    private var dir: URL!
    private var folder: URL!
    private var store: Store!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sftests-\(UUID().uuidString)")
        folder = dir.appendingPathComponent("Projects")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = Store(stateDirectory: dir)
        store.update { $0.defaultFolders = [self.folder.path]; $0.favoriteFolders = [] }
    }

    override func tearDownWithError() throws {
        // Flush the save scheduled 0.5 s after the last change: firing after the folder is gone would report a save failure,
        // in whichever later test runs the main run loop
        store.saveNow()
        store = nil
        try? FileManager.default.removeItem(at: dir)
    }

    private func space(_ n: Int) -> SpaceInfo {
        SpaceInfo(id: UInt64(n), key: SpaceKey(spaceUUID: "S\(n)", displayUUID: "D1", index: n),
                  isFullscreen: false, displayOrdinal: 1)
    }

    /// Three desktops; the user is on desktop 1
    private func snapshot(current: Int = 1) -> SpaceSnapshot {
        let spaces = (1...3).map(space)
        return SpaceSnapshot(current: spaces[current - 1], spaces: spaces, displayCount: 1)
    }

    private func model(_ snap: SpaceSnapshot? = nil) -> OnboardingModel {
        OnboardingModel(store: store, snapshot: snap ?? snapshot())
    }

    /// Steps from welcome to the shortcuts page (which commits the setup page on the way)
    private func goToShortcuts(_ m: OnboardingModel) {
        while m.step != .shortcuts { XCTAssertFalse(m.advance()) }
    }

    func testInitialPlans() {
        let m = model()
        XCTAssertEqual(m.plans.count, 3)
        XCTAssertEqual(m.selected.id, 1, "Starts on the current desktop")
        XCTAssertEqual(m.plans.map(\.mode), [.create, .later, .later], "Only the current desktop gets a workspace by default")
        XCTAssertEqual(m.plans[0].draft.folders, [folder.path], "Drafts start with the default folders")
        XCTAssertNotEqual(m.plans[0].draft.name, m.plans[1].draft.name, "Each desktop suggests a different name")
    }

    func testCurrentDesktopCannotBeLater() {
        let m = model()
        m.setMode(.later)
        XCTAssertEqual(m.selected.mode, .create)
    }

    func testBlankNameBlocksContinue() {
        let m = model()
        m.step = .setup
        m.name = "   "
        XCTAssertFalse(m.canContinue)
        XCTAssertFalse(m.advance())
        XCTAssertEqual(m.step, .setup)
        XCTAssertTrue(store.state.workspaces.isEmpty, "Nothing is saved while blocked")
        m.name = "Dev"
        XCTAssertTrue(m.canContinue)
    }

    func testFinishingCreatesAndBindsWorkspace() throws {
        let m = model()
        m.step = .setup
        m.name = "  Dev  "
        m.symbol = "hammer.fill"
        goToShortcuts(m)
        let ws = try XCTUnwrap(store.state.workspaces.first)
        XCTAssertEqual(store.state.workspaces.count, 1)
        XCTAssertEqual(ws.name, "Dev", "Name is trimmed")
        XCTAssertEqual(ws.symbol, "hammer.fill")
        XCTAssertEqual(ws.tabs.map(\.rootPath), [folder.path])
        XCTAssertEqual(ws.activeTabID, ws.tabs.first?.id)
        XCTAssertEqual(store.resolveWorkspace(for: space(1), in: snapshot(), refresh: false), ws.id, "Bound to the current desktop")
        XCTAssertNil(store.resolveWorkspace(for: space(2), in: snapshot(), refresh: false), "Other desktops stay unbound")

        m.askOnUnbound = false
        XCTAssertTrue(m.advance(), "Continuing on the last page finishes")
        XCTAssertFalse(store.state.askOnUnboundDesktop)
    }

    func testPagingBackAndForthDoesNotDuplicate() throws {
        let m = model()
        m.step = .setup
        m.name = "Dev"
        goToShortcuts(m)
        let id = try XCTUnwrap(store.state.workspaces.first?.id)
        m.back()
        XCTAssertEqual(m.step, .setup)
        m.name = "Code"
        m.colorHex = WorkspaceTheme.presets[4].hex
        goToShortcuts(m)
        XCTAssertEqual(store.state.workspaces.map(\.id), [id], "The same workspace is updated, not a second one created")
        XCTAssertEqual(store.state.workspaces.first?.name, "Code")
        XCTAssertEqual(store.state.workspaces.first?.colorHex, WorkspaceTheme.presets[4].hex)
        XCTAssertEqual(store.state.bindings.count, 1)
    }

    func testOtherDesktopCreatedThenSwitchedToLaterIsDeleted() {
        let m = model()
        m.step = .setup
        m.select(2)
        m.setMode(.create)
        goToShortcuts(m)
        XCTAssertEqual(store.state.workspaces.count, 2)
        XCTAssertEqual(store.state.bindings.count, 2)

        m.back()
        m.select(2)
        m.setMode(.later)
        goToShortcuts(m)
        XCTAssertEqual(store.state.workspaces.count, 1, "The workspace the tour made for desktop 2 is removed again")
        XCTAssertNil(store.resolveWorkspace(for: space(2), in: snapshot(), refresh: false))
    }

    func testExistingBoundDesktopSwitchedToLaterKeepsWorkspace() {
        let existing = store.addWorkspace(named: "Writing")
        store.bind(existing.id, to: space(2), in: snapshot())
        let m = model()
        XCTAssertEqual(m.plans[1].mode, .existing(existing.id), "A bound desktop starts with its workspace")
        XCTAssertEqual(m.plans[1].draft.name, "Writing")
        m.step = .setup
        m.select(2)
        m.setMode(.later)
        goToShortcuts(m)
        XCTAssertNotNil(store.workspace(existing.id), "The workspace itself is kept")
        XCTAssertNil(store.binding(for: existing.id), "…but no longer bound to desktop 2")
    }

    func testTwoTabsStartedAtTheSameFolderStayTwoTabs() throws {
        let existing = store.addWorkspace(named: "Main")
        let root = dir.appendingPathComponent("Projects").path
        var moved = FolderTab(path: root)
        moved.currentPath = dir.appendingPathComponent("Other").path
        let still = FolderTab(path: root)
        store.updateWorkspace(existing.id) { $0.tabs += [still, moved] }
        let m = model()
        m.step = .setup
        m.setMode(.existing(existing.id))
        XCTAssertEqual(m.folders, [root, moved.currentPath], "Listed where each tab is now, so no folder shows twice")
        goToShortcuts(m)
        let own = try XCTUnwrap(store.workspace(existing.id)?.ownTabs)
        XCTAssertEqual(own.map(\.id), [still.id, moved.id], "Both tabs kept, each once")
    }

    func testUseExistingOnCurrentDesktop() {
        let existing = store.addWorkspace(named: "Writing")
        let m = model()
        m.step = .setup
        XCTAssertEqual(m.availableWorkspaces.map(\.id), [existing.id])
        m.setMode(.existing(existing.id))
        XCTAssertEqual(m.name, "Writing", "The editor shows the existing workspace")
        goToShortcuts(m)
        XCTAssertEqual(store.state.workspaces.count, 1, "No new workspace is created")
        XCTAssertEqual(store.resolveWorkspace(for: space(1), in: snapshot(), refresh: false), existing.id)
    }

    func testExistingWorkspaceCanBeChosenForTwoDesktops() {
        let existing = store.addWorkspace(named: "Writing")
        let m = model()
        m.setMode(.existing(existing.id))
        m.select(2)
        XCTAssertEqual(m.availableWorkspaces.map(\.id), [existing.id], "A workspace can be on several desktops")
    }

    func testWorkspaceTheTourCreatesForOneDesktopIsNotOfferedToAnother() throws {
        let m = model()
        m.step = .setup
        m.select(2)
        m.setMode(.create)
        goToShortcuts(m)
        let created = try XCTUnwrap(m.plans.first { !$0.isCurrent }?.createdID)
        m.back()
        m.select(1)
        XCTAssertFalse(m.availableWorkspaces.contains { $0.id == created })
    }

    func testDraftRestoredAfterTryingExisting() {
        let existing = store.addWorkspace(named: "Writing")
        let m = model()
        m.name = "My Draft"
        m.setMode(.existing(existing.id))
        m.setMode(.create)
        XCTAssertEqual(m.name, "My Draft")
    }

    func testDuplicateNamesAreMadeUnique() {
        _ = store.addWorkspace(named: "Dev")
        let m = model()
        m.step = .setup
        m.name = "Dev"
        goToShortcuts(m)
        XCTAssertEqual(Set(store.state.workspaces.map(\.name)), ["Dev", "Dev 2"])
    }

    func testWithoutSpaceInformation() {
        let m = OnboardingModel(store: store, snapshot: nil)
        XCTAssertEqual(m.plans.count, 1, "Manual mode: a single unbound workspace")
        m.step = .setup
        goToShortcuts(m)
        XCTAssertEqual(store.state.workspaces.count, 1)
        XCTAssertTrue(store.state.bindings.isEmpty)
    }

    func testFoldersAddAndRemove() throws {
        let m = model()
        let other = dir.appendingPathComponent("Other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        m.addFolders([other, other, dir.appendingPathComponent("missing")])
        XCTAssertEqual(m.folders, [folder.path, other.path], "No duplicates, missing folders skipped")
        m.removeFolder(folder.path)
        XCTAssertEqual(m.folders, [other.path])
    }
}
