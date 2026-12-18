import XCTest
@testable import Perspace

final class ChangedRowsTests: XCTestCase {
    private func item(_ name: String, size: Int64? = 1) -> FileItem {
        FileItem(url: URL(fileURLWithPath: "/tmp/\(name)"), name: name, isDirectory: false, isPackage: false, modified: nil,
                 size: size, kind: "", isHidden: false, location: nil, nameRank: 0)
    }

    func testOnlyRowsWhoseContentsChanged() {
        let old = [item("a"), item("b"), item("c")]
        let new = [item("a"), item("b", size: 99), item("c")]
        XCTAssertEqual(FileContentViewController.changedRows(from: old, to: new), IndexSet([1]))
    }

    func testAddedRemovedOrReorderedNeedsAFullReload() {
        let old = [item("a"), item("b")]
        XCTAssertNil(FileContentViewController.changedRows(from: old, to: [item("a")]))
        XCTAssertNil(FileContentViewController.changedRows(from: old, to: [item("b"), item("a")]))
    }
}
