import XCTest
@testable import Perspace

final class BatchRenamePlanTests: XCTestCase {
    private func item(_ name: String, folder: Bool = false, in dir: String = "/tmp/x") -> BatchRenamePlan.Item {
        .init(url: URL(fileURLWithPath: dir).appendingPathComponent(name, isDirectory: folder), isDirectory: folder)
    }

    private func plan(_ items: [BatchRenamePlan.Item], taken: [String] = [], allowHidden: Bool = false,
                      _ edit: (inout BatchRenameRule) -> Void) -> BatchRenamePlan {
        var rule = BatchRenameRule()
        edit(&rule)
        return BatchRenamePlan(items, rule: rule, taken: Set(taken.map { BatchRenamePlan.key($0, in: "/tmp/x") }), allowHidden: allowHidden)
    }

    private func names(_ plan: BatchRenamePlan) -> [String] { plan.entries.map(\.newName) }

    func testReplaceLeavesTheExtensionAlone() {
        let p = plan([item("txt notes.txt"), item("other.md")]) { $0.find = "TXT"; $0.replacement = "my" }
        XCTAssertEqual(names(p), ["my notes.txt", "other.md"])
        XCTAssertEqual(p.changedCount, 1)
        XCTAssertEqual(p.renames.map(\.destination.lastPathComponent), ["my notes.txt"], "Unchanged items aren't touched")
        XCTAssertFalse(plan([item("txt notes.txt")]) { $0.find = "TXT"; $0.matchCase = true }.canRename)
    }

    func testAddTextGoesBeforeTheExtension() {
        let p = plan([item("a.txt"), item("v1.2", folder: true), item("b.tar.gz"), item("README")]) {
            $0.mode = .add; $0.prefix = "x-"; $0.suffix = "-y"
        }
        XCTAssertEqual(names(p), ["x-a-y.txt", "x-v1.2-y", "x-b-y.tar.gz", "x-README-y"])
        XCTAssertTrue(p.canRename)
    }

    func testNumbersInOrderWithPadding() {
        let items = [item("c.jpg"), item("a.png"), item("b.jpg")]
        XCTAssertEqual(names(plan(items) { $0.mode = .number; $0.baseName = "Trip"; $0.start = 9; $0.digits = 2 }),
                       ["Trip-09.jpg", "Trip-10.png", "Trip-11.jpg"])
        XCTAssertEqual(names(plan(items) { $0.mode = .number; $0.position = .before; $0.separator = " " }),
                       ["1 c.jpg", "2 a.png", "3 b.jpg"])
    }

    func testProblemsBlockTheRename() {
        func problem(_ p: BatchRenamePlan) -> BatchRenamePlan.Problem? {
            XCTAssertFalse(p.canRename)
            return p.entries[0].problem
        }
        XCTAssertEqual(problem(plan([item("a.txt")]) { $0.find = "a" }), .empty)
        XCTAssertEqual(problem(plan([item("a.txt")]) { $0.find = "a"; $0.replacement = "b/c" }), .slash)
        XCTAssertEqual(problem(plan([item("a.txt")]) { $0.mode = .add; $0.prefix = "." }), .hidden)
        XCTAssertTrue(plan([item("a.txt")], allowHidden: true) { $0.mode = .add; $0.prefix = "." }.canRename)
        XCTAssertEqual(problem(plan([item("a1.txt"), item("a.txt")]) { $0.find = "1" }), .duplicate)
        XCTAssertEqual(problem(plan([item("a.txt")], taken: ["B.txt"]) { $0.find = "a"; $0.replacement = "b" }), .taken)
    }

    /// The same name in different folders (search results) isn't a clash
    func testSameNameInDifferentFolders() {
        let p = plan([item("a1.txt"), item("a2.txt", in: "/tmp/y")]) { $0.mode = .add; $0.suffix = "" }
        XCTAssertFalse(p.canRename, "Nothing changes")
        let q = plan([item("1a.txt"), item("1a.txt", in: "/tmp/y")]) { $0.find = "1" }
        XCTAssertEqual(names(q), ["a.txt", "a.txt"])
        XCTAssertTrue(q.canRename)
    }
}

/// Real renames in a temporary folder; every file contains its original name
final class BatchRenameFileTests: XCTestCase {
    private var dir: URL!
    private let center = FileOperationCenter.shared
    private var wasSelfTest = false

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sftests-\(UUID().uuidString)").standardizedFileURL
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for name in ["1", "2", "3"] { try write(name) }
        wasSelfTest = SelfTest.isRunning
        SelfTest.isRunning = true
        center.undoManager.removeAllActions()
    }

    override func tearDownWithError() throws {
        center.undoManager.removeAllActions()
        SelfTest.isRunning = wasSelfTest
        try? FileManager.default.removeItem(at: dir)
    }

    private func write(_ name: String) throws { try Data(name.utf8).write(to: dir.appendingPathComponent(name)) }

    private func pair(_ from: String, _ to: String) -> FileOperationCenter.Pair {
        .init(source: dir.appendingPathComponent(from), destination: dir.appendingPathComponent(to))
    }

    /// Every file's name and contents, so leftover temporary names show up too
    private func files() throws -> [String: String] {
        var result: [String: String] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: dir.path) {
            result[name] = (try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)) ?? "folder"
        }
        return result
    }

    private let original = ["1": "1", "2": "2", "3": "3"]

    /// Each new name is still in use by the next item
    func testShiftedNumbersUndoAndRedoInOneStep() throws {
        try center.rename([pair("1", "2"), pair("2", "3"), pair("3", "4")])
        let shifted = ["2": "1", "3": "2", "4": "3"]
        XCTAssertEqual(try files(), shifted)
        center.undoManager.undo()
        XCTAssertEqual(try files(), original)
        XCTAssertFalse(center.undoManager.canUndo)
        center.undoManager.redo()
        XCTAssertEqual(try files(), shifted)
        center.undoManager.undo()
        XCTAssertEqual(try files(), original)
    }

    func testSwapAndCaseOnlyChange() throws {
        try write("a")
        try center.rename([pair("1", "2"), pair("2", "1"), pair("a", "A")])
        XCTAssertEqual(try files(), ["1": "2", "2": "1", "3": "3", "A": "a"])
        center.undoManager.undo()
        XCTAssertEqual(try files(), original.merging(["a": "a"]) { a, _ in a })
    }

    func testFailurePutsEverythingBack() throws {
        XCTAssertThrowsError(try center.rename([pair("1", "2"), pair("2", "new"), pair("gone", "x")]))
        XCTAssertEqual(try files(), original)
        XCTAssertThrowsError(try center.rename([pair("1", "new"), pair("2", "3")]), "Never overwrites")
        XCTAssertEqual(try files(), original)
        XCTAssertFalse(center.undoManager.canUndo)
    }

    /// One item that can't go back doesn't keep the others from doing so
    func testUndoSkipsWhatChangedSince() throws {
        try center.rename([pair("1", "a"), pair("2", "b"), pair("3", "c")])
        try FileManager.default.removeItem(at: dir.appendingPathComponent("a"))
        try Data("other".utf8).write(to: dir.appendingPathComponent("2"))
        center.undoManager.undo()
        XCTAssertEqual(try files(), ["2": "other", "b": "2", "3": "3"])
        center.undoManager.redo()
        XCTAssertEqual(try files(), ["2": "other", "b": "2", "c": "3"], "Redo only covers what was undone")
    }

    /// An item that stays keeps its name from the next one, all along the chain
    func testUndoOfShiftedNumbersWithTheFirstNameTaken() throws {
        try write("9")
        try center.rename([pair("1", "2"), pair("2", "3"), pair("3", "4"), pair("9", "8")])
        try Data("other".utf8).write(to: dir.appendingPathComponent("1"))
        center.undoManager.undo()
        XCTAssertEqual(try files(), ["1": "other", "2": "1", "3": "2", "4": "3", "9": "9"])
    }

    /// When a folder can't get its name back, a new folder in its place is left alone
    func testUndoDoesNotTouchAReplacementFolder() throws {
        let folder = dir.appendingPathComponent("folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try write("folder/inner")
        try center.rename([pair("folder", "renamed"), pair("folder/inner", "folder/new")])
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try write("folder/new")
        center.undoManager.undo()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["new"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("renamed").path), ["new"])
    }

    func testFinalPathsFollowRenamedFolders() {
        let paths = BatchRenamePlan.finalPaths(of: [pair("folder/inner", "folder/new"), pair("folder", "renamed"), pair("1", "2")])
        XCTAssertEqual(paths, Set(["renamed/new", "renamed", "2"].map { dir.appendingPathComponent($0).path }))
    }

    func testFolderAndItemInsideIt() throws {
        let folder = dir.appendingPathComponent("folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try write("folder/inner")
        try center.rename([pair("folder", "renamed"), pair("folder/inner", "folder/new")])
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("renamed/new").path))
        center.undoManager.undo()
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("inner").path))
        center.undoManager.redo()
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("renamed/new").path))
    }
}
