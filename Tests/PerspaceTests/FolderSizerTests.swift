import XCTest
@testable import Perspace

/// Folder sizes: the callback must always fire once done (the UI can't stay stuck on 「計算中…」 ("Calculating…")), and the cache is invalidated by modification date.
final class FolderSizerTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sftests-\(UUID().uuidString)")
        let sub = dir.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data(count: 1000).write(to: dir.appendingPathComponent("a.bin"))
        try Data(count: 500).write(to: sub.appendingPathComponent("b.bin"))
    }

    override func tearDownWithError() throws {
        FolderSizer.shared.invalidate(dir)
        try? FileManager.default.removeItem(at: dir)
    }

    private func compute(_ url: URL, modified: Date? = nil) -> Int64?? {
        let done = expectation(description: "completion")
        var result: Int64??
        FolderSizer.shared.compute(url, modified: modified) { size in
            result = .some(size)
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        return result
    }

    func testComputesTotalAndCaches() throws {
        let modified = Date(timeIntervalSince1970: 1)
        let size = try XCTUnwrap(compute(dir, modified: modified) ?? nil)
        XCTAssertGreaterThanOrEqual(size, 1500, "Includes files in subfolders")
        XCTAssertEqual(FolderSizer.shared.cachedSize(for: dir, modified: modified), size)
        XCTAssertNil(FolderSizer.shared.cachedSize(for: dir, modified: Date(timeIntervalSince1970: 2)),
                     "Cache is invalidated when the folder's modification date changes")
        FolderSizer.shared.invalidate(dir)
        XCTAssertNil(FolderSizer.shared.cachedSize(for: dir, modified: modified))
    }

    /// Previously an unreadable folder never called back, so its row showed 「計算中…」 ("Calculating…") forever
    func testMissingFolderStillCompletes() {
        let missing = dir.appendingPathComponent("does-not-exist")
        XCTAssertNotNil(compute(missing), "Must always call back (size may be nil or 0)")
    }
}
