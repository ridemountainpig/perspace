import CoreServices
import XCTest
@testable import Perspace

final class DirectoryWatcherTests: XCTestCase {
    private let modified = FSEventStreamEventFlags(kFSEventStreamEventFlagItemModified)

    func testOnlyDirectChildrenCount() {
        let prefix = "/tmp/watched/"
        XCTAssertTrue(DirectoryWatcher.isDirectChildModification(path: "/tmp/watched/a.txt", flags: modified, folderPrefix: prefix))
        XCTAssertFalse(DirectoryWatcher.isDirectChildModification(path: "/tmp/watched/sub/a.txt", flags: modified, folderPrefix: prefix),
                       "Deeper changes don't trigger a refresh")
        XCTAssertFalse(DirectoryWatcher.isDirectChildModification(path: "/tmp/watched", flags: modified, folderPrefix: prefix))
        XCTAssertFalse(DirectoryWatcher.isDirectChildModification(path: "/tmp/watched2/a.txt", flags: modified, folderPrefix: prefix),
                       "A different folder whose name shares the prefix")
    }

    func testCreationAloneIsLeftToTheVnodeSource() {
        let created = FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated)
        XCTAssertFalse(DirectoryWatcher.isDirectChildModification(path: "/tmp/watched/a.txt", flags: created, folderPrefix: "/tmp/watched/"))
    }

    func testDroppedEventsAlwaysRefresh() {
        let rescan = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs)
        XCTAssertTrue(DirectoryWatcher.isDirectChildModification(path: "/tmp/watched/sub/deep", flags: rescan, folderPrefix: "/tmp/watched/"))
    }

    private func makeFolder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sftests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testReportsNewItems() throws {
        let dir = try makeFolder()
        let changed = expectation(description: "change")
        changed.assertForOverFulfill = false
        let watcher = DirectoryWatcher(path: dir.path) { invalidated in
            XCTAssertFalse(invalidated)
            changed.fulfill()
        }
        XCTAssertNotNil(watcher)
        try Data(count: 10).write(to: dir.appendingPathComponent("new.bin"))
        wait(for: [changed], timeout: 10)
    }

    /// An existing file growing in place (cp in Terminal, a log being appended) used to go unnoticed, leaving a stale size in the list
    func testReportsExistingFileGrowing() throws {
        let dir = try makeFolder()
        let file = dir.appendingPathComponent("grow.bin")
        try Data(count: 10).write(to: file)

        let settled = expectation(description: "creation events drained")
        var armed = false
        let changed = expectation(description: "modification")
        changed.assertForOverFulfill = false
        let watcher = DirectoryWatcher(path: dir.path) { _ in if armed { changed.fulfill() } }
        XCTAssertNotNil(watcher)
        // Let the stream start and any events from creating the file pass before appending
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { settled.fulfill() }
        wait(for: [settled], timeout: 5)
        armed = true
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(count: 1_000_000))
        try handle.close()
        wait(for: [changed], timeout: 15)
    }

    func testReportsWhichItemWasWrittenTo() throws {
        let dir = try makeFolder()
        let file = dir.appendingPathComponent("grow.bin")
        try Data(count: 10).write(to: file)

        let settled = expectation(description: "creation events drained")
        var armed = false
        let modified = expectation(description: "modified by name")
        modified.assertForOverFulfill = false
        var reported = Set<String>()
        let watcher = DirectoryWatcher(path: dir.path, onChange: { _ in }, onModified: { names in
            guard armed else { return }
            reported.formUnion(names)
            modified.fulfill()
        })
        XCTAssertNotNil(watcher)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { settled.fulfill() }
        wait(for: [settled], timeout: 5)
        armed = true
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(count: 1_000_000))
        try handle.close()
        wait(for: [modified], timeout: 15)
        XCTAssertEqual(reported, ["grow.bin"])
    }

    func testReportsFolderRemovalAsInvalidated() throws {
        let dir = try makeFolder()
        let gone = expectation(description: "invalidated")
        gone.assertForOverFulfill = false
        let watcher = DirectoryWatcher(path: dir.path) { invalidated in if invalidated { gone.fulfill() } }
        XCTAssertNotNil(watcher)
        try FileManager.default.removeItem(at: dir)
        wait(for: [gone], timeout: 10)
    }

    func testMissingFolderFailsToInitialize() {
        XCTAssertNil(DirectoryWatcher(path: "/does/not/exist-\(UUID().uuidString)") { _ in })
    }
}
