import XCTest
@testable import Perspace

/// ⌘K: matching, what's listed, where files are searched, and which keys reach the window behind the palette
final class CommandPaletteTests: XCTestCase {
    private func score(_ text: String, _ query: String) -> Double? { PaletteText(text).score(PaletteText.query(query)) }

    // MARK: Matching

    func testBetterMatchesScoreHigher() throws {
        let exact = try XCTUnwrap(score("Design", "design")), prefix = try XCTUnwrap(score("Designs", "design"))
        let word = try XCTUnwrap(score("My Design", "design")), inside = try XCTUnwrap(score("Redesign", "design"))
        let initials = try XCTUnwrap(score("New Folder", "nf"))
        XCTAssertGreaterThan(exact, prefix)
        XCTAssertGreaterThan(prefix, word)
        XCTAssertGreaterThan(word, inside)
        XCTAssertGreaterThan(inside, initials)
    }

    func testWordStartsMatchButScatteredLettersDoNot() {
        XCTAssertNotNil(score("New Folder", "newfo"))
        XCTAssertNotNil(score("perspace-website", "pw"))
        XCTAssertNotNil(score("BrowserModel", "bm"))
        XCTAssertNotNil(score("新增資料夾", "新夾"))
        XCTAssertNil(score("Downloads", "dls"))
        XCTAssertNil(score("New Folder", "fn"), "In order only")
        XCTAssertNil(score("ab", "abc"))
        XCTAssertNil(score("", "a"))
    }

    func testIgnoresCaseAccentsAndWidth() {
        XCTAssertEqual(score("Résumé", "RESUME"), 100)
        XCTAssertEqual(score("ＡＢＣ", "abc"), 100)
    }

    // MARK: Listing

    private func date(_ t: TimeInterval) -> Date { Date(timeIntervalSince1970: t) }

    private func state() -> AppState {
        var s = AppState()
        var a = Workspace(name: "Alpha"), b = Workspace(name: "Beta")
        a.tabs = [FolderTab(path: "/fav", pinned: true), FolderTab(path: "/work/site"), FolderTab(path: "/work/notes")]
        a.tabs[1].lastUsed = date(10)
        a.tabs[2].lastUsed = date(30)
        b.tabs = [FolderTab(path: "/fav", pinned: true), FolderTab(path: "/other/site")]
        b.tabs[1].lastUsed = date(20)
        s.workspaces = [a, b]
        return s
    }

    private func folders(_ s: AppState, open: Bool = true) -> [PaletteItem] {
        PaletteSource.folders(in: s, current: s.workspaces[0].id, view: { _ in nil }, isOpen: { _ in open })
    }

    func testListsEveryWorkspacesFoldersMostRecentFirstWithFavoritesOnce() {
        let items = folders(state())
        XCTAssertEqual(items.map(\.subtitle), ["/work/notes", "/other/site", "/work/site", "/fav"])
        XCTAssertEqual(items.map { $0.workspace?.name }, [nil, "Beta", nil, nil])
        XCTAssertTrue(items.allSatisfy { $0.note == nil })
        XCTAssertNotNil(folders(state(), open: false)[1].note, "Says so when there's no window to go to")
    }

    func testEveryWordMustMatchAndTheWorkspaceNameCounts() {
        let items = folders(state())
        func found(_ query: String) -> [String?] {
            PaletteSource.sections(query: query, folders: items, workspaces: [], commands: [], files: []).first?.items.map(\.subtitle) ?? []
        }
        XCTAssertEqual(Set(found("site")), ["/work/site", "/other/site"])
        XCTAssertEqual(found("site beta"), ["/other/site"])
        XCTAssertEqual(found("site nothing"), [])
    }

    func testBeforeTypingLeavesOutTheFolderShownAndFiles() {
        let s = state(), active = s.workspaces[0].tabs[2].id
        let files = [PaletteSource.file(URL(fileURLWithPath: "/work/a.txt"))]
        let sections = PaletteSource.sections(query: " ", folders: folders(s), workspaces: [], commands: [], files: files, activeTab: active)
        XCTAssertEqual(sections.map(\.kind), [.folders])
        XCTAssertEqual(sections[0].items.first?.subtitle, "/other/site")
    }

    func testBestSectionComesFirstAndFilesLast() {
        let s = state()
        let workspaces = PaletteSource.workspaces(in: s, current: s.workspaces[0].id, location: { _ in nil })
        XCTAssertEqual(workspaces.map(\.title), ["Beta"])
        let sections = PaletteSource.sections(query: "beta", folders: folders(s), workspaces: workspaces, commands: [],
                                              files: [PaletteSource.file(URL(fileURLWithPath: "/work/beta"))])
        XCTAssertEqual(sections.map(\.kind), [.workspaces, .folders, .files])
    }

    // MARK: Commands

    func testCommandsComeFromTheMenusOnceEach() {
        let main = NSMenu(), top = NSMenuItem(), file = NSMenu(title: "File")
        main.addItem(top)
        top.submenu = file
        file.autoenablesItems = false
        file.addItem(withTitle: "新增資料夾", action: Selector(("a:")), keyEquivalent: "n").keyEquivalentModifierMask = [.command, .shift]
        file.addItem(.separator())
        file.addItem(withTitle: "Duplicate of a", action: Selector(("a:")), keyEquivalent: "")
        file.addItem(withTitle: "Hidden", action: Selector(("b:")), keyEquivalent: "").isHidden = true
        file.addItem(withTitle: "Refused", action: Selector(("c:")), keyEquivalent: "")
        let items = PaletteSource.commands(in: main, english: ["新增資料夾": "New Folder"]) { $0.title != "Refused" }
        XCTAssertEqual(items.map(\.title), ["新增資料夾"])
        XCTAssertEqual(items.first?.note, "⇧⌘N")
        XCTAssertEqual(items.first?.subtitle, "File")
        XCTAssertNotNil(items.first?.score("new fol"), "Its English name finds it too")
        let renamed = PaletteSource.commands(in: main, renamed: [Selector(("a:")): "Back to Start"]) { $0.title != "Refused" }
        XCTAssertNotNil(renamed.first?.score("back to"))
    }

    func testShowHideSidebarTogglesTheSidebarWithoutFocusInTheWindow() {
        let controller = WorkspaceWindowController(workspaceID: UUID())
        var toggled = 0
        controller.chrome.toggleSidebar = { toggled += 1 }
        let item = NSMenuItem(title: "Show/Hide Sidebar", action: #selector(NSSplitViewController.toggleSidebar(_:)), keyEquivalent: "")
        XCTAssertTrue(controller.offersInPalette(item))
        controller.window?.makeFirstResponder(nil)
        controller.runFromPalette(item)
        XCTAssertEqual(toggled, 1)
    }

    // MARK: Files

    func testSearchesTheWorkspacesFoldersButNotAFavoriteHome() {
        var ws = Workspace(name: "A")
        ws.tabs = [FolderTab(path: "/Users/me", pinned: true), FolderTab(path: "/Users/me/Downloads", pinned: true),
                   FolderTab(path: "/work"), FolderTab(path: "/work/site")]
        ws.tabs[1].currentPath = "/elsewhere"
        XCTAssertEqual(PaletteSource.searchRoots(of: ws, home: "/Users/me"), ["/Users/me/Downloads", "/work"])
        ws.tabs = [FolderTab(path: "/Users/me", pinned: true)]
        XCTAssertEqual(PaletteSource.searchRoots(of: ws, home: "/Users/me"), ["/Users/me"], "Nothing else to search")
    }

    func testLeavesOutHiddenFilesAndTheLibrary() {
        func listed(_ path: String, _ root: String, hidden: Bool = false) -> Bool {
            PaletteSource.isListed(path, roots: [root], home: "/Users/me", showHidden: hidden)
        }
        XCTAssertTrue(listed("/work/a.txt", "/work"))
        XCTAssertFalse(listed("/work/.git/config", "/work"))
        XCTAssertTrue(listed("/work/.git/config", "/work", hidden: true))
        XCTAssertTrue(listed("/work/.config/a", "/work/.config"), "A hidden folder that's in the workspace is searched")
        XCTAssertFalse(listed("/Users/me/Library/a", "/Users/me"))
        XCTAssertTrue(listed("/Users/me/Library/Fonts/a", "/Users/me/Library/Fonts"))
        var ws = Workspace(name: "A")
        ws.tabs = [FolderTab(path: "/Users/me"), FolderTab(path: "/Users/me/Library/Fonts")]
        XCTAssertEqual(PaletteSource.searchRoots(of: ws, home: "/Users/me"), ["/Users/me"])
        XCTAssertTrue(PaletteSource.isListed("/Users/me/Library/Fonts/a", roots: Array(PaletteSource.folderPaths(of: ws, home: "/Users/me")),
                                             home: "/Users/me", showHidden: false), "Also when the home folder is there too")
    }

    func testFileSearchNeedsMoreThanOneLetter() {
        XCTAssertFalse(PaletteFileSearch.isWorthSearching(" a "))
        XCTAssertTrue(PaletteFileSearch.isWorthSearching("ab"))
        XCTAssertTrue(PaletteFileSearch.isWorthSearching("圖"))
    }

    func testPathsThatAreNotListedDoNotUseUpTheLimit() {
        let paths = (0..<10).map { "/hidden/\($0)" } + ["/a", "/b", "/c"]
        XCTAssertEqual(PaletteFileSearch.firstAccepted(paths, limit: 2) { !$0.hasPrefix("/hidden") }, ["/a", "/b"])
    }

    func testFilePredicateTakesWildcardsLiterally() {
        let predicate = PaletteFileSearch.predicate(for: "report v*")
        func matches(_ name: String) -> Bool { predicate.evaluate(with: [NSMetadataItemFSNameKey: name]) }
        XCTAssertTrue(matches("Final V* Report.pdf"))
        XCTAssertFalse(matches("report v2.pdf"))
    }

    func testFilePredicateMatchesNamesWithQuotes() {
        let predicate = PaletteFileSearch.predicate(for: "ann's \"draft\"")
        XCTAssertTrue(predicate.evaluate(with: [NSMetadataItemFSNameKey: "Ann's \"Draft\" 2.pdf"]))
        XCTAssertFalse(predicate.evaluate(with: [NSMetadataItemFSNameKey: "Ann's notes.pdf"]))
        XCTAssertFalse(PaletteFileSearch.isWorthSearching("\"\""))
        XCTAssertFalse(PaletteFileSearch.isWorthSearching("' \""))
    }

    /// Spotlight raises an exception for a query it can't take, which would quit the app: run real ones
    func testSpotlightTakesTheQueries() {
        for text in ["do", "do pa", "a*b?", "it's", "\"x\" y", "a\\b", "say \""] {
            let search = PaletteFileSearch()
            let done = expectation(description: text)
            done.assertForOverFulfill = false
            search.onResults = { _, finished in if finished { done.fulfill() } }
            XCTAssertTrue(search.start(text, in: [NSTemporaryDirectory()]), text)
            // Where Spotlight is off it may never finish; being accepted is what matters
            _ = XCTWaiter.wait(for: [done], timeout: 2)
            search.stop()
        }
    }

    // MARK: Keys

    func testMenuShortcutsDoNotReachTheWindowBehind() {
        func command(_ key: String, _ code: UInt16 = 0, _ mods: NSEvent.ModifierFlags) -> PalettePanel.KeyCommand? {
            PalettePanel.keyCommand(characters: key, keyCode: code, modifiers: mods)
        }
        XCTAssertEqual(command("\u{7F}", 51, .command), .text, "⌘⌫ clears the line, it doesn't trash files")
        XCTAssertEqual(command("v", 9, [.command, .option]), .text, "⌥⌘V doesn't move files")
        XCTAssertEqual(command("v", 9, .command), .menu)
        XCTAssertEqual(command("k", 40, .command), .close)
        XCTAssertEqual(command("\r", 36, .command), .pickAlternate)
        XCTAssertNil(command("a", 0, .shift))
    }
}
