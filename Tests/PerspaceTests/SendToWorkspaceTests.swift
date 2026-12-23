import AppKit
import XCTest
@testable import Perspace

/// Sending files to another workspace's folder (file context menu 「搬到其他工作區」)
final class SendToWorkspaceTests: XCTestCase {
    private let here = Workspace(name: "Here")

    private func state(_ tabs: [FolderTab]) -> AppState {
        var s = AppState()
        var other = Workspace(name: "Other")
        other.tabs = tabs
        s.workspaces = [here, other]
        return s
    }

    /// Runs an item's action directly: NSMenu.performActionForItem sends it through the running app, which unit tests don't have
    private func pick(_ item: NSMenuItem) {
        guard let action = item.action else { return XCTFail("\(item.title) has no action") }
        _ = item.target?.perform(action)
    }

    private func folders(_ tabs: [FolderTab], sending paths: [String] = ["/src/a.txt"],
                         exists: (String) -> Bool = { _ in true }) -> [SendToWorkspace.Folder] {
        SendToWorkspace.destinations(for: paths.map { URL(fileURLWithPath: $0) }, from: here.id, in: state(tabs), exists: exists)[0].folders
    }

    func testListsOtherWorkspacesWithTheirOwnFolders() {
        let s = state([FolderTab(path: "/fav", pinned: true), FolderTab(path: "/one"), FolderTab(path: "/two")])
        let found = SendToWorkspace.destinations(for: [URL(fileURLWithPath: "/src/a.txt")], from: here.id, in: s, exists: { _ in true })
        XCTAssertEqual(found.map(\.name), ["Other"], "Not the workspace the files are in")
        XCTAssertEqual(found[0].folders.map(\.path), ["/one", "/two"], "Favorites are in every workspace already")
    }

    /// The destination is the folder the sidebar name stands for
    func testPinnedFolderIsWhereItStartsAndTemporaryOneWhereItIs() {
        var kept = FolderTab(path: "/kept"), temporary = FolderTab(path: "/temp")
        kept.kept = true
        kept.currentPath = "/kept/deep"
        temporary.currentPath = "/temp/deep"
        temporary.customName = "Named"
        let found = folders([kept, temporary])
        XCTAssertEqual(found.map(\.path), ["/kept", "/temp/deep"])
        XCTAssertEqual(found.map(\.title), ["kept", "Named"])
    }

    func testSameFolderIsListedOnceAndSameNamesAreToldApart() {
        let found = folders([FolderTab(path: "/a/src"), FolderTab(path: "/b/src"), FolderTab(path: "/a/src"), FolderTab(path: "/c")])
        XCTAssertEqual(found.map(\.title), ["src — a", "src — b", "c"])
    }

    func testUnavailableFolders() {
        let tabs = [FolderTab(path: "/src"), FolderTab(path: "/src/folder/inner"), FolderTab(path: "/gone"), FolderTab(path: "/ok")]
        let found = folders(tabs, sending: ["/src/folder"], exists: { $0 != "/gone" })
        XCTAssertEqual(found.map(\.isAvailable), [false, false, false, true])
    }

    /// Search results come from several folders: the ones already there stay out of it
    func testSendsOnlyWhatIsNotThereYet() {
        let urls = ["/src/a.txt", "/dst/b.txt", "/dst-2"].map { URL(fileURLWithPath: $0) }
        XCTAssertEqual(SendToWorkspace.sendable(urls, to: "/dst").map(\.path), ["/src/a.txt", "/dst-2"])
    }

    func testMenuMovesAndCopiesWithOption() throws {
        let file = URL(fileURLWithPath: "/src/a.txt")
        var sent: [(urls: [URL], folder: String, copy: Bool)] = []
        let menu = try XCTUnwrap(SendToWorkspace.menu(for: [file], from: here.id, in: state([FolderTab(path: "/one")])) {
            sent.append(($0, $1.path, $2))
        })
        XCTAssertEqual(menu.items.map(\.title), ["Other"])
        let submenu = try XCTUnwrap(menu.items[0].submenu)
        submenu.delegate?.menuNeedsUpdate?(submenu)
        let move = submenu.items[0], copy = submenu.items[1]
        XCTAssertFalse(move.isAlternate)
        XCTAssertTrue(copy.isAlternate)
        XCTAssertEqual(copy.keyEquivalentModifierMask, .option)

        pick(move)
        pick(copy)
        XCTAssertEqual(sent.map(\.copy), [false, true])
        XCTAssertEqual(sent.map(\.folder), ["/one", "/one"])
        XCTAssertEqual(sent.map(\.urls), [[file], [file]])
    }

    /// The quick action button's menu puts the folder used last on top
    func testQuickMenuOffersTheLastFolderFirst() {
        let file = URL(fileURLWithPath: "/src/a.txt")
        var sent: [String] = []
        func menu(recent: String?) -> NSMenu {
            SendToWorkspace.quickMenu(for: [file], from: here.id, in: state([FolderTab(path: "/one"), FolderTab(path: "/two")]),
                                      recent: recent, exists: { _ in true }, send: { sent.append("\($1.path) \($2)") }, chooseFolder: { sent.append("other \($0)") })
        }
        let found = menu(recent: "/two")
        XCTAssertEqual(found.items.map(\.isSeparatorItem), [false, false, true, false, true, false, false])
        for i in [0, 1, 5, 6] { pick(found.items[i]) }
        XCTAssertEqual(sent, ["/two false", "/two true", "other false", "other true"])
        XCTAssertEqual(menu(recent: "/elsewhere").items.count, 4, "Not a folder of another workspace any more")
        XCTAssertEqual(menu(recent: nil).items.count, 4)
    }

    func testNoMenuWithoutAnotherWorkspace() {
        var s = AppState()
        s.workspaces = [here]
        XCTAssertNil(SendToWorkspace.menu(for: [URL(fileURLWithPath: "/src/a.txt")], from: here.id, in: s) { _, _, _ in })
    }
}
