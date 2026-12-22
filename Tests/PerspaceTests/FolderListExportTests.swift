import XCTest
@testable import Perspace

/// A workspace's folder list exported as Markdown
final class FolderListExportTests: XCTestCase {
    private func markdown(_ ws: Workspace) -> String {
        FolderListExport.markdown(for: ws) { ($0 as NSString).lastPathComponent }
    }

    func testListsFoldersInTheSidebarsSectionsAndOrder() {
        var ws = Workspace(name: "Dev")
        var kept = FolderTab(path: "/work/app")
        kept.kept = true
        ws.tabs = [FolderTab(path: "/fav", pinned: true), kept, FolderTab(path: "/loose"), FolderTab(path: "/grouped")]
        ws.addGroup(named: "Client", with: [ws.tabs[3].id])

        XCTAssertEqual(markdown(ws), """
        # Dev

        ## Favorite Folders

        - **fav** — `/fav`

        ## Pinned in This Workspace

        - **app** — `/work/app`

        ## Temporary Folders

        - Client
          - **grouped** — `/grouped`
        - **loose** — `/loose`

        """)
    }

    func testLeavesOutEmptySections() {
        var ws = Workspace(name: "Dev")
        XCTAssertEqual(markdown(ws), "# Dev\n")
        ws.tabs = [FolderTab(path: "/a")]
        XCTAssertEqual(markdown(ws), "# Dev\n\n## Temporary Folders\n\n- **a** — `/a`\n")
    }

    func testPinnedFoldersUseTheirStartAndTemporaryOnesWhereTheyAre() {
        var ws = Workspace(name: "Dev")
        var kept = FolderTab(path: "/kept")
        kept.kept = true
        kept.currentPath = "/kept/deep"
        var temporary = FolderTab(path: "/temp")
        temporary.currentPath = "/temp/deep"
        ws.tabs = [kept, temporary]
        let text = markdown(ws)
        XCTAssertTrue(text.contains("- **kept** — `/kept`\n"))
        XCTAssertTrue(text.contains("- **deep** — `/temp/deep`\n"))
    }

    func testCustomNameAndHomeFolder() {
        var ws = Workspace(name: "Dev")
        var tab = FolderTab(path: NSHomeDirectory() + "/src")
        tab.customName = "Website"
        ws.tabs = [tab]
        XCTAssertTrue(markdown(ws).contains("- **Website** — `~/src`\n"))
    }

    func testSpecialCharactersStayAsTyped() {
        XCTAssertEqual(FolderListExport.escaped("my_app *new* [1]"), "my\\_app \\*new\\* \\[1\\]")
        XCTAssertEqual(FolderListExport.escaped("two\nlines"), "two lines")
        XCTAssertEqual(FolderListExport.code("/a_b"), "`/a_b`")
        XCTAssertEqual(FolderListExport.code("/a`b``c"), "``` /a`b``c ```")
    }

    func testFileName() {
        XCTAssertEqual(FolderListExport.fileName(for: Workspace(name: "專案 A")), "專案 A.md")
        XCTAssertEqual(FolderListExport.fileName(for: Workspace(name: "a/b:c")), "a-b-c.md")
    }
}
