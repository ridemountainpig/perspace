import XCTest
@testable import Perspace

final class UniqueDestinationTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sftests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func touch(_ name: String) throws { try Data().write(to: dir.appendingPathComponent(name)) }

    private func unique(_ name: String, avoiding: Set<String> = []) -> String {
        FileOperationCenter.uniqueDestination(for: name, in: dir, avoiding: avoiding).lastPathComponent
    }

    func testFreeNameIsKept() {
        XCTAssertEqual(unique("a.txt"), "a.txt")
    }

    func testNumberGoesBeforeTheExtension() throws {
        try touch("a.txt")
        XCTAssertEqual(unique("a.txt"), "a 2.txt")
        try touch("a 2.txt")
        XCTAssertEqual(unique("a.txt"), "a 3.txt")
    }

    func testNameWithoutExtension() throws {
        try touch("notes")
        XCTAssertEqual(unique("notes"), "notes 2")
    }

    /// Names reserved earlier in the same batch count as taken, even though nothing is on disk yet
    func testAvoidsNamesPlannedInTheSameBatch() throws {
        let planned: Set<String> = [dir.appendingPathComponent("a.txt").path, dir.appendingPathComponent("a 2.txt").path]
        XCTAssertEqual(unique("a.txt", avoiding: planned), "a 3.txt")
    }
}

/// Real copies, moves and renames in a temporary folder. Nothing here goes through the Trash
/// (undoing a copy or replacing an item does, and that is covered by the SF_SELFTEST run instead).
final class FileOperationTests: XCTestCase {
    private var dir: URL!
    private var src: URL!
    private var dst: URL!
    private let center = FileOperationCenter.shared
    private var wasSelfTest = false

    override func setUpWithError() throws {
        // Standardized: results are compared against the standardized paths the operations report
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sftests-\(UUID().uuidString)").standardizedFileURL
        src = dir.appendingPathComponent("src")
        dst = dir.appendingPathComponent("dst")
        try FileManager.default.createDirectory(at: src.appendingPathComponent("folder"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dst, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: src.appendingPathComponent("a.txt"))
        try Data("inner".utf8).write(to: src.appendingPathComponent("folder/inner.txt"))
        // Error dialogs are printed instead of shown, so a failure can't block the test run on a modal alert
        wasSelfTest = SelfTest.isRunning
        SelfTest.isRunning = true
        center.undoManager.removeAllActions()
    }

    override func tearDownWithError() throws {
        center.conflictResolver = nil
        center.undoManager.removeAllActions()
        SelfTest.isRunning = wasSelfTest
        try? FileManager.default.removeItem(at: dir)
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private func text(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    private func transfer(_ urls: [URL], into target: URL, copy: Bool) -> [URL] {
        let finished = expectation(description: "transfer")
        var result: [URL] = []
        center.transfer(urls, into: target, copy: copy) { done in
            result = done
            finished.fulfill()
        }
        wait(for: [finished], timeout: 20)
        return result
    }

    /// Undo/redo of a move runs as a background job: wait for the job list to drain
    private func waitForJobs() {
        let idle = expectation(description: "jobs finished")
        func poll() {
            if center.jobs.isEmpty { idle.fulfill() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: poll) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: poll)
        wait(for: [idle], timeout: 20)
    }

    func testCopyFileAndFolder() {
        let done = transfer([src.appendingPathComponent("a.txt"), src.appendingPathComponent("folder")], into: dst, copy: true)
        XCTAssertEqual(Set(done.map(\.lastPathComponent)), ["a.txt", "folder"])
        XCTAssertEqual(text(dst.appendingPathComponent("a.txt")), "hello")
        XCTAssertEqual(text(dst.appendingPathComponent("folder/inner.txt")), "inner")
        XCTAssertTrue(exists(src.appendingPathComponent("a.txt")), "The source is still there")
        XCTAssertTrue(center.undoManager.canUndo)
    }

    func testDuplicateInSameFolderGetsANewName() {
        let done = transfer([src.appendingPathComponent("a.txt")], into: src, copy: true)
        XCTAssertEqual(done.map(\.lastPathComponent), ["a 2.txt"])
        XCTAssertEqual(text(src.appendingPathComponent("a 2.txt")), "hello")
    }

    func testMoveWithinTheSameFolderDoesNothing() {
        XCTAssertTrue(transfer([src.appendingPathComponent("a.txt")], into: src, copy: false).isEmpty)
        XCTAssertTrue(exists(src.appendingPathComponent("a.txt")))
        XCTAssertFalse(center.undoManager.canUndo)
    }

    func testConflictKeepBoth() throws {
        try Data("old".utf8).write(to: dst.appendingPathComponent("a.txt"))
        var asked: [String] = []
        center.conflictResolver = { name in asked.append(name); return (.keepBoth, false) }
        let done = transfer([src.appendingPathComponent("a.txt")], into: dst, copy: true)
        XCTAssertEqual(asked, ["a.txt"])
        XCTAssertEqual(done.map(\.lastPathComponent), ["a 2.txt"])
        XCTAssertEqual(text(dst.appendingPathComponent("a.txt")), "old", "The existing item is untouched")
        XCTAssertEqual(text(dst.appendingPathComponent("a 2.txt")), "hello")
    }

    func testConflictSkipAndStop() throws {
        try Data("old".utf8).write(to: dst.appendingPathComponent("a.txt"))
        center.conflictResolver = { _ in (.skip, false) }
        XCTAssertTrue(transfer([src.appendingPathComponent("a.txt")], into: dst, copy: true).isEmpty)
        XCTAssertEqual(text(dst.appendingPathComponent("a.txt")), "old")

        center.conflictResolver = { _ in (.stop, false) }
        let done = transfer([src.appendingPathComponent("a.txt"), src.appendingPathComponent("folder")], into: dst, copy: true)
        XCTAssertTrue(done.isEmpty)
        XCTAssertFalse(exists(dst.appendingPathComponent("folder")), "After stopping, the remaining items are skipped")
    }

    /// "Apply to all" asks once and reuses the answer for the remaining conflicts
    func testConflictChoiceAppliedToAll() throws {
        try Data("old".utf8).write(to: dst.appendingPathComponent("a.txt"))
        try FileManager.default.createDirectory(at: dst.appendingPathComponent("folder"), withIntermediateDirectories: true)
        var asked = 0
        center.conflictResolver = { _ in asked += 1; return (.keepBoth, true) }
        let done = transfer([src.appendingPathComponent("a.txt"), src.appendingPathComponent("folder")], into: dst, copy: true)
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(Set(done.map(\.lastPathComponent)), ["a 2.txt", "folder 2"])
    }

    func testFolderCannotBeMovedIntoItself() {
        let folder = src.appendingPathComponent("folder")
        XCTAssertTrue(transfer([folder], into: folder, copy: false).isEmpty)
        XCTAssertTrue(transfer([src], into: folder, copy: true).isEmpty)
        XCTAssertTrue(exists(folder.appendingPathComponent("inner.txt")))
    }

    func testMoveUndoRedo() {
        let moved = dst.appendingPathComponent("folder"), original = src.appendingPathComponent("folder")
        XCTAssertEqual(transfer([original], into: dst, copy: false).map(\.lastPathComponent), ["folder"])
        XCTAssertTrue(exists(moved.appendingPathComponent("inner.txt")))
        XCTAssertFalse(exists(original))

        center.undoManager.undo()
        waitForJobs()
        XCTAssertTrue(exists(original.appendingPathComponent("inner.txt")))
        XCTAssertFalse(exists(moved))
        XCTAssertTrue(center.undoManager.canRedo)

        center.undoManager.redo()
        waitForJobs()
        XCTAssertTrue(exists(moved.appendingPathComponent("inner.txt")))
        XCTAssertFalse(exists(original))
    }

    func testRenameUndoRedo() throws {
        let old = src.appendingPathComponent("a.txt"), new = src.appendingPathComponent("b.txt")
        try center.rename(old, to: new)
        XCTAssertTrue(exists(new))
        XCTAssertFalse(exists(old))
        center.undoManager.undo()
        XCTAssertTrue(exists(old))
        XCTAssertFalse(exists(new))
        center.undoManager.redo()
        XCTAssertTrue(exists(new))
    }

    func testRenameOntoExistingItemFailsWithoutOverwriting() throws {
        try Data("other".utf8).write(to: src.appendingPathComponent("b.txt"))
        XCTAssertThrowsError(try center.rename(src.appendingPathComponent("a.txt"), to: src.appendingPathComponent("b.txt")))
        XCTAssertEqual(text(src.appendingPathComponent("b.txt")), "other")
        XCTAssertEqual(text(src.appendingPathComponent("a.txt")), "hello")
    }

    func testCreateFolder() throws {
        let folder = dst.appendingPathComponent("new")
        try center.createFolder(folder)
        XCTAssertTrue(exists(folder))
        XCTAssertThrowsError(try center.createFolder(folder), "Fails if it already exists instead of overwriting")
    }

    func testNewFolderWithSelectionUndoesInOneStep() throws {
        try Data("other".utf8).write(to: src.appendingPathComponent("b.txt"))
        let folder = src.appendingPathComponent("New Folder With Items")
        let moved = center.createFolder(folder, moving: [src.appendingPathComponent("a.txt"), src.appendingPathComponent("folder")])
        XCTAssertEqual(moved?.map(\.lastPathComponent), ["a.txt", "folder"])
        XCTAssertEqual(text(folder.appendingPathComponent("a.txt")), "hello")
        XCTAssertTrue(exists(folder.appendingPathComponent("folder/inner.txt")))
        XCTAssertFalse(exists(src.appendingPathComponent("a.txt")))
        XCTAssertTrue(exists(src.appendingPathComponent("b.txt")), "Items that weren't selected stay put")

        center.undoManager.undo()
        XCTAssertEqual(text(src.appendingPathComponent("a.txt")), "hello")
        XCTAssertTrue(exists(src.appendingPathComponent("folder/inner.txt")))
        XCTAssertFalse(exists(folder), "One undo also removes the folder")
        XCTAssertFalse(center.undoManager.canUndo)

        center.undoManager.redo()
        XCTAssertEqual(text(folder.appendingPathComponent("a.txt")), "hello")
        XCTAssertFalse(exists(src.appendingPathComponent("a.txt")))
    }

    /// Naming the folder right after it's made is part of the same step
    func testNamingTheNewFolderIsFoldedIntoItsUndo() throws {
        let folder = src.appendingPathComponent("New Folder With Items"), named = src.appendingPathComponent("Notes")
        center.createFolder(folder, moving: [src.appendingPathComponent("a.txt")])
        try center.rename(folder, to: named)
        XCTAssertEqual(text(named.appendingPathComponent("a.txt")), "hello")

        center.undoManager.undo()
        XCTAssertEqual(text(src.appendingPathComponent("a.txt")), "hello")
        XCTAssertFalse(exists(named))
        XCTAssertFalse(exists(folder))
        XCTAssertFalse(center.undoManager.canUndo)

        center.undoManager.redo()
        XCTAssertEqual(text(named.appendingPathComponent("a.txt")), "hello", "Redo brings back the named folder")

        // A later rename is a step of its own again
        let renamed = src.appendingPathComponent("Archive")
        try center.rename(named, to: renamed)
        center.undoManager.undo()
        XCTAssertTrue(exists(named.appendingPathComponent("a.txt")))
        XCTAssertFalse(exists(renamed))
    }

    func testNewFolderWithSelectionKeepsFolderThatGotOtherItems() throws {
        let folder = src.appendingPathComponent("New Folder With Items")
        center.createFolder(folder, moving: [src.appendingPathComponent("a.txt")])
        try Data("new".utf8).write(to: folder.appendingPathComponent("added later.txt"))
        center.undoManager.undo()
        XCTAssertEqual(text(src.appendingPathComponent("a.txt")), "hello")
        XCTAssertEqual(text(folder.appendingPathComponent("added later.txt")), "new", "Undo never deletes what it didn't move")
    }

    /// After a full undo, a folder that shows up under the same name isn't ours: redo doesn't move the items into it
    func testRedoDoesNotAdoptAFolderMadeByOthers() throws {
        let folder = src.appendingPathComponent("New Folder With Items")
        center.createFolder(folder, moving: [src.appendingPathComponent("a.txt")])
        center.undoManager.undo()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        center.undoManager.redo()
        XCTAssertEqual(text(src.appendingPathComponent("a.txt")), "hello")
        XCTAssertFalse(exists(folder.appendingPathComponent("a.txt")))
        XCTAssertTrue(exists(folder))
    }

    func testCompressAndExtract() throws {
        let zipped = expectation(description: "compress")
        var archive: URL?
        center.compress([src.appendingPathComponent("folder")]) { archive = $0.first; zipped.fulfill() }
        wait(for: [zipped], timeout: 30)
        let zip = try XCTUnwrap(archive)
        XCTAssertEqual(zip.lastPathComponent, "folder.zip")

        // The original is still there, so the extracted copy gets a new name
        let unzipped = expectation(description: "extract")
        var extracted: URL?
        center.extract(zip) { extracted = $0.first; unzipped.fulfill() }
        wait(for: [unzipped], timeout: 30)
        let out = try XCTUnwrap(extracted)
        XCTAssertEqual(out.lastPathComponent, "folder 2")
        XCTAssertEqual(text(out.appendingPathComponent("inner.txt")), "inner")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: src.path).filter { $0.hasPrefix(".Perspace-extract-") }
        XCTAssertTrue(leftovers.isEmpty, "The temporary folder is cleaned up")
    }

    func testArchiveDetection() {
        XCTAssertTrue(FileOperationCenter.isArchive(URL(fileURLWithPath: "/x/a.ZIP")))
        XCTAssertTrue(FileOperationCenter.isArchive(URL(fileURLWithPath: "/x/a.tar.gz")))
        XCTAssertFalse(FileOperationCenter.isArchive(URL(fileURLWithPath: "/x/a.txt")))
        XCTAssertFalse(FileOperationCenter.isArchive(URL(fileURLWithPath: "/x/zip")))
    }
}
