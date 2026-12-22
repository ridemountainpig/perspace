import XCTest
@testable import Perspace

/// The folder list beside other apps' Open and Save dialogs: recognizing a dialog, what's listed, where the list goes,
/// and above all when Return may be pressed
final class FileDialogSearchTests: XCTestCase {
    private final class Element: DialogElement {
        let identifier: String?
        private(set) weak var parent: Element?
        private(set) var sheets: [Element] = []

        init(_ identifier: String?, sheets: [Element] = []) {
            self.identifier = identifier
            self.sheets = sheets
            sheets.forEach { $0.parent = self }
        }
    }

    func testDialogInItsOwnWindow() {
        let open = Element("open-panel")
        XCTAssertTrue(FileDialogSearch.dialog(from: open) === open)
    }

    func testDialogAttachedToTheFocusedWindow() {
        let save = Element("save-panel")
        let window = Element("document", sheets: [Element(nil), save])
        XCTAssertTrue(FileDialogSearch.dialog(from: window) === save)
    }

    /// While Go to Folder is open it has the focus, and the dialog is what it's attached to
    func testGoToFolderBelongsToItsDialog() {
        let goTo = Element("GoToWindow")
        let save = Element("save-panel", sheets: [goTo])
        let window = Element(nil, sheets: [save])
        XCTAssertTrue(FileDialogSearch.dialog(from: goTo) === save)
        XCTAssertTrue(FileDialogSearch.dialog(from: window) === save)
    }

    func testOtherWindowsAndSheetsAreNotDialogs() {
        XCTAssertNil(FileDialogSearch.dialog(from: Element(nil, sheets: [Element("print"), Element(nil)])))
    }
}

final class FileDialogJumpTests: XCTestCase {
    /// A pretend dialog; `log` records the keys pressed
    private final class Driver: FileDialogDriver {
        var dialogHasKeyboard = true
        var modifiersHeld = false
        var focusedPathField: String?
        var opensGoToFolder = true
        var takesPath = true
        var closesOnReturn = true
        var log: [String] = []
        var waited: TimeInterval = 0
        var onWait: ((Driver) -> Void)?

        func pressGoToFolder() {
            log.append("go")
            if opensGoToFolder { focusedPathField = "/old" }
        }
        func setPathField(_ path: String) { if takesPath { focusedPathField = path } }
        func pressReturn() {
            log.append("return")
            if closesOnReturn { focusedPathField = nil }
        }
        func wait(_ seconds: TimeInterval) {
            waited += seconds
            onWait?(self)
        }
    }

    func testGoesToTheFolder() {
        let d = Driver()
        XCTAssertEqual(FileDialogJump.run(to: "/tmp/設計", with: d), .arrived)
        XCTAssertEqual(d.log, ["go", "return"])
    }

    func testUsesGoToFolderThatIsAlreadyOpen() {
        let d = Driver()
        d.focusedPathField = "/half"
        XCTAssertEqual(FileDialogJump.run(to: "/tmp", with: d), .arrived)
        XCTAssertEqual(d.log, ["return"], "⇧⌘G again would close it")
    }

    func testPressesNothingWhenTheDialogIsGone() {
        let d = Driver()
        d.dialogHasKeyboard = false
        XCTAssertEqual(FileDialogJump.run(to: "/tmp", with: d), .interrupted)
        XCTAssertEqual(d.log, [])
    }

    func testPressesNothingWhileAModifierIsHeld() {
        let d = Driver()
        d.modifiersHeld = true
        XCTAssertEqual(FileDialogJump.run(to: "/tmp", with: d), .interrupted)
        XCTAssertEqual(d.log, [])
    }

    func testWaitsForModifiersToBeReleased() {
        let d = Driver()
        d.modifiersHeld = true
        d.onWait = { if $0.waited > 0.2 { $0.modifiersHeld = false } }
        XCTAssertEqual(FileDialogJump.run(to: "/tmp", with: d), .arrived)
    }

    func testNoReturnWhenGoToFolderDoesNotOpen() {
        let d = Driver()
        d.opensGoToFolder = false
        XCTAssertEqual(FileDialogJump.run(to: "/tmp", with: d), .unavailable)
        XCTAssertEqual(d.log, ["go"])
    }

    func testNoReturnWhenTheFieldHasAnotherPath() {
        let d = Driver()
        d.takesPath = false
        XCTAssertEqual(FileDialogJump.run(to: "/tmp", with: d), .unavailable)
        XCTAssertEqual(d.log, ["go"])
    }

    /// The user switches to a chat app while Go to Folder is opening: Return there could send a message
    func testNoReturnAfterSwitchingAway() {
        let d = Driver()
        d.opensGoToFolder = false
        d.onWait = { if $0.waited > 0.1 { $0.dialogHasKeyboard = false } }
        XCTAssertEqual(FileDialogJump.run(to: "/tmp", with: d), .interrupted)
        XCTAssertEqual(d.log, ["go"])
    }

    func testReturnIsNeverPressedTwice() {
        let d = Driver()
        d.closesOnReturn = false
        XCTAssertEqual(FileDialogJump.run(to: "/tmp", with: d), .unconfirmed)
        XCTAssertEqual(d.log, ["go", "return"])
    }
}

final class FileDialogFolderTests: XCTestCase {
    func testWorkspaceFoldersThenFavoritesWithoutRepeats() {
        var ws = Workspace(name: "W")
        ws.tabs = [FolderTab(path: "/fav", pinned: true), FolderTab(path: "/a"), FolderTab(path: "/b")]
        ws.activeTabID = ws.tabs[2].id
        let list = FileDialogFolder.list(for: ws, favorites: ["/fav", "/a"])
        XCTAssertEqual(list.map(\.path), ["/b", "/a", "/fav"])
        XCTAssertEqual(list.map(\.isCurrent), [true, false, false])
    }

    /// A pinned folder keeps its name wherever it was browsed to, so it's listed where the name says; where it is now comes on top
    func testPinnedFolderIsListedAtItsStart() {
        var ws = Workspace(name: "W")
        var kept = FolderTab(path: "/project")
        kept.kept = true
        kept.currentPath = "/project/art"
        var temporary = FolderTab(path: "/tmp")
        temporary.currentPath = "/tmp/deep"
        ws.tabs = [kept, temporary]
        ws.activeTabID = kept.id
        let list = FileDialogFolder.list(for: ws, favorites: [])
        XCTAssertEqual(list.map(\.path), ["/project/art", "/project", "/tmp/deep"])
        XCTAssertEqual(list.map(\.name), ["art", "project", "deep"])
    }

    func testNoWorkspaceListsFavorites() {
        XCTAssertEqual(FileDialogFolder.list(for: nil, favorites: ["/x", "/y"]).map(\.path), ["/x", "/y"])
    }
}

final class FileDialogStripLayoutTests: XCTestCase {
    private typealias Layout = FileDialogStripLayout
    private let screen = CGRect(x: 0, y: 0, width: 1440, height: 875)

    func testCoordinatesAreFlipped() {
        XCTAssertEqual(Layout.flipped(CGRect(x: 10, y: 100, width: 800, height: 400), primaryHeight: 900),
                       CGRect(x: 10, y: 400, width: 800, height: 400))
        // A display above the primary one
        XCTAssertEqual(Layout.flipped(CGRect(x: 0, y: -500, width: 100, height: 100), primaryHeight: 900).minY, 1300)
    }

    func testRightOfTheDialogWithTopsLinedUp() {
        let dialog = CGRect(x: 300, y: 300, width: 800, height: 450)
        let f = Layout.frame(beside: dialog, rows: 5, in: screen)
        XCTAssertGreaterThan(f.minX, dialog.maxX)
        XCTAssertEqual(f.maxY, dialog.maxY)
    }

    func testLeftWhenThereIsNoRoomOnTheRight() {
        let dialog = CGRect(x: 600, y: 300, width: 800, height: 450)
        XCTAssertLessThan(Layout.frame(beside: dialog, rows: 5, in: screen).maxX, dialog.minX)
    }

    func testStaysOnScreen() {
        for dialog in [screen, CGRect(x: -400, y: -300, width: 500, height: 320), CGRect(x: 1300, y: 800, width: 500, height: 320)] {
            for rows in [0, 5, 200] {
                XCTAssertTrue(screen.contains(Layout.frame(beside: dialog, rows: rows, in: screen)), "\(dialog) \(rows)")
            }
        }
    }
}
