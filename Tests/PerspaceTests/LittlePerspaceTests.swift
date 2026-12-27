import XCTest
@testable import Perspace

final class LittlePerspaceTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sftests-\(UUID().uuidString)")
            .standardizedFileURL.resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func load(_ model: BrowserModel) {
        let loaded = expectation(description: "loaded")
        model.reload { loaded.fulfill() }
        wait(for: [loaded], timeout: 10)
    }

    private func makeStore() -> Store { Store(stateDirectory: dir.appendingPathComponent("state")) }

    func testBrowsesWithoutTouchingAnyWorkspace() {
        let before = Store.shared.state
        let model = LittlePerspaceController.makeModel(startingAt: dir.path)
        load(model)
        XCTAssertEqual(model.items.map(\.name), ["sub"])
        model.navigate(to: dir.appendingPathComponent("sub"))
        XCTAssertEqual(model.currentURL?.lastPathComponent, "sub")
        XCTAssertTrue(model.canGoBack)
        XCTAssertEqual(Store.shared.state, before)
        XCTAssertTrue(model.store.savingBlocked, "Nothing it browses is written to the settings")
    }

    /// Closed at a folder that's gone by the next time (deleted, or on an ejected disk)
    func testMissingFolderFallsBackToHome() {
        let model = LittlePerspaceController.makeModel(startingAt: dir.appendingPathComponent("gone").path)
        load(model)
        XCTAssertEqual(model.currentURL?.path, NSHomeDirectory())
        XCTAssertNil(model.missingPath)
    }

    func testFrameIsCenteredAndFitsTheScreen() {
        let screen = NSRect(x: 100, y: 50, width: 1000, height: 600)
        let frame = LittlePerspaceController.centeredFrame(size: NSSize(width: 680, height: 440), in: screen)
        XCTAssertEqual(frame.midX, screen.midX)
        XCTAssertTrue(screen.contains(frame))
        XCTAssertEqual(LittlePerspaceController.centeredFrame(size: NSSize(width: 2000, height: 900), in: screen), screen)
    }

    /// Adding a folder to another workspace doesn't change what that workspace shows
    func testAddFoldersToWorkspace() throws {
        let store = makeStore()
        let ws = store.addWorkspace(named: "A")
        store.updateWorkspace(ws.id) { w in
            let tab = FolderTab(path: "/tmp")
            w.tabs.append(tab)
            w.activeTabID = tab.id
        }
        let active = store.workspace(ws.id)?.activeTabID
        store.addFolders([dir], to: ws.id)
        let after = try XCTUnwrap(store.workspace(ws.id))
        XCTAssertEqual(after.temporaryTabs.map(\.currentPath), ["/tmp", dir.path])
        XCTAssertNotNil(after.temporaryTabs.last?.lastUsed, "Not closed right away as unused")
        XCTAssertEqual(after.activeTabID, active)
    }

    /// "Add as Workspace Folder" must not add a tab to the little window's own throwaway workspace
    func testAddingAFolderGoesToTheWorkspaceNotTheWindow() {
        let model = LittlePerspaceController.makeModel(startingAt: dir.path)
        let chrome = ChromeState(theme: WorkspaceTheme(hex: "#8A8F98", strength: 0.5, symbol: "folder"))
        var added: [URL] = []
        chrome.little = LittlePerspaceActions(close: {}, goToFolder: {}, addToWorkspace: { added = $0 })
        FileContentViewController(model: model, chrome: chrome).addSelectionAsTabs()
        XCTAssertEqual(added.map(\.path), [dir.path])
        XCTAssertEqual(model.tabs.count, 1)
    }

    /// ⌘L, as in the workspace windows
    func testCommandLEditsThePath() throws {
        let controller = LittlePerspaceController(startingAt: dir.path)
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
            characters: "l", charactersIgnoringModifiers: "l", isARepeat: false, keyCode: 37))
        XCTAssertEqual(controller.window?.performKeyEquivalent(with: event), true)
        XCTAssertTrue(controller.model.isEditingPath)
    }

    func testDefaultShortcutsDiffer() {
        let combos = GlobalShortcut.all.map(\.defaultCombo.display)
        XCTAssertEqual(Set(combos).count, combos.count)
    }
}
