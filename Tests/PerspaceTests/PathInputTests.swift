import XCTest
@testable import Perspace

final class PathInputTests: XCTestCase {
    private let home = NSHomeDirectory()

    func testPlainAndTilde() {
        XCTAssertEqual(PathInput.parse("/usr/local/bin"), "/usr/local/bin")
        XCTAssertEqual(PathInput.parse("  /usr/local/bin/  \n"), "/usr/local/bin", "Surrounding whitespace and the trailing slash are dropped")
        XCTAssertEqual(PathInput.parse("~/Downloads"), home + "/Downloads")
        XCTAssertEqual(PathInput.parse("~"), home)
        XCTAssertEqual(PathInput.parse("/"), "/")
    }

    func testQuotes() {
        XCTAssertEqual(PathInput.parse("\"/Users/me/My Folder\""), "/Users/me/My Folder")
        XCTAssertEqual(PathInput.parse("'/Users/me/My Folder'"), "/Users/me/My Folder")
        XCTAssertEqual(PathInput.parse("“~/Documents”"), home + "/Documents")
        XCTAssertEqual(PathInput.parse("`/tmp`"), "/tmp")
        XCTAssertEqual(PathInput.parse("\"/tmp/report \""), "/tmp/report ", "Whitespace inside the quotes is part of the name")
    }

    func testFileURL() {
        XCTAssertEqual(PathInput.parse("file:///Users/me/My%20Folder/"), "/Users/me/My Folder")
        XCTAssertEqual(PathInput.parse("file://localhost/tmp/a.txt"), "/tmp/a.txt")
        XCTAssertEqual(PathInput.parse("file:///Users/me/My Folder"), "/Users/me/My Folder", "Raw spaces aren't a valid URL but are still accepted")
        XCTAssertEqual(PathInput.parse("FILE:///tmp"), "/tmp")
        XCTAssertNil(PathInput.parse("file://server/share/dir"), "Another machine's path isn't a local one")
        XCTAssertNil(PathInput.parse("file://server/share/My Folder"))
    }

    func testShellEscaped() {
        XCTAssertEqual(PathInput.parse("/Users/me/My\\ Folder"), "/Users/me/My Folder")
        XCTAssertEqual(PathInput.parse("~/a\\ \\(1\\)"), home + "/a (1)")
        XCTAssertEqual(PathInput.unescapeShell("ends\\"), "ends\\")
    }

    func testNativeBackslashWinsWhenItExists() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pathinput-\(UUID().uuidString)")
        let literal = root.appendingPathComponent("a\\b")
        try FileManager.default.createDirectory(at: literal, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertEqual(PathInput.existingPath(in: literal.path), literal.standardizedFileURL.path)
        XCTAssertEqual(PathInput.candidates("/x/a\\ b"), ["/x/a\\ b", "/x/a b"])
        XCTAssertEqual(PathInput.candidates("file:///tmp/a%5Cb"), ["/tmp/a\\b"], "A decoded file URL isn't unescaped again")
    }

    func testDotsAreResolved() {
        XCTAssertEqual(PathInput.parse("/usr/local/../bin"), "/usr/bin")
    }

    func testNotAPath() {
        XCTAssertNil(PathInput.parse(""))
        XCTAssertNil(PathInput.parse("hello world"))
        XCTAssertNil(PathInput.parse("Documents/report.pdf"), "Relative paths have nothing to be relative to")
        XCTAssertNil(PathInput.parse("https://example.com/a"))
        XCTAssertNil(PathInput.parse("/tmp/a\n/tmp/b"), "Several lines are not one path")
        XCTAssertNil(PathInput.parse("C:\\Users\\me"))
    }

    func testExistingPath() {
        XCTAssertEqual(PathInput.existingPath(in: "'/tmp'"), URL(fileURLWithPath: "/tmp").standardizedFileURL.path)
        XCTAssertNil(PathInput.existingPath(in: "/no/such/folder-\(UUID().uuidString)"))
    }

    func testCompletion() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pathinput-\(UUID().uuidString)")
        let fm = FileManager.default
        for name in ["Projects", "Programs", "Pictures", "Music", ".hidden"] {
            try fm.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try Data().write(to: root.appendingPathComponent("Proposal.txt"))
        defer { try? fm.removeItem(at: root) }
        let base = (root.path as NSString).abbreviatingWithTildeInPath

        XCTAssertEqual(PathInput.complete(base + "/mu"), base + "/Music/", "A single match completes the folder name and adds a slash")
        XCTAssertEqual(PathInput.complete(base + "/Proj"), base + "/Projects/", "Files aren't offered")
        XCTAssertEqual(PathInput.complete(base + "/pr"), base + "/Pro", "Several matches complete to the common prefix")
        XCTAssertNil(PathInput.complete(base + "/P"), "Nothing more in common")
        XCTAssertNil(PathInput.complete(base + "/zzz"))
        XCTAssertEqual(PathInput.complete(base + "/.h"), base + "/.hidden/", "Hidden folders only when asked for")
        XCTAssertEqual(PathInput.complete("\"" + base + "/mu\""), base + "/Music/", "Quotes are accepted as on Return")
        XCTAssertEqual(PathInput.complete("file://" + root.path + "/mu"), base + "/Music/")
    }

    func testCommonPrefix() {
        XCTAssertEqual(PathInput.commonPrefix("Projects", "proposal"), "Pro")
        XCTAssertEqual(PathInput.commonPrefix("abc", "xyz"), "")
    }
}
