import XCTest
@testable import Perspace

/// The workspace switcher at the bottom of the sidebar: buttons while they fit, the rest in a "…" menu
final class WorkspaceSwitcherTests: XCTestCase {
    /// The narrowest sidebar (184pt) minus the row's 8pt leading padding
    private let narrowest: CGFloat = 176

    func testEveryWorkspaceGetsAButtonWhenTheyFit() {
        let slots = WorkspaceSidebar.switcherSlots(count: 4, current: 0, width: narrowest)
        XCTAssertEqual(slots.shown, [0, 1, 2, 3])
        XCTAssertEqual(slots.hidden, [])
    }

    func testTheRestGoIntoTheMenu() {
        let slots = WorkspaceSidebar.switcherSlots(count: 6, current: 0, width: narrowest)
        XCTAssertEqual(slots.shown, [0, 1, 2, 3])
        XCTAssertEqual(slots.hidden, [4, 5])
    }

    func testTheCurrentWorkspaceAlwaysGetsAButton() {
        let slots = WorkspaceSidebar.switcherSlots(count: 10, current: 7, width: narrowest)
        XCTAssertEqual(slots.shown, [0, 1, 2, 7])
        XCTAssertEqual(slots.hidden, [3, 4, 5, 6, 8, 9])
    }

    func testAWiderSidebarShowsMore() {
        // The widest sidebar (320pt)
        let slots = WorkspaceSidebar.switcherSlots(count: 12, current: nil, width: 312)
        XCTAssertEqual(slots.shown.count, 8)
        XCTAssertEqual(slots.shown.count + slots.hidden.count, 12)
    }

    func testTheRowFitsItsWidth() {
        // Buttons 28pt + 2pt spacing each, the "…" menu 22pt + 2pt, the gear 28pt + 2pt
        for width in stride(from: CGFloat(176), through: 312, by: 1) {
            for count in 1...15 {
                let slots = WorkspaceSidebar.switcherSlots(count: count, current: count - 1, width: width)
                let used = CGFloat(slots.shown.count) * 30 + (slots.hidden.isEmpty ? 0 : 24) + 30
                XCTAssertLessThanOrEqual(used, width, "\(count) workspaces in \(width)pt")
                XCTAssertTrue(slots.shown.contains(count - 1))
            }
        }
    }

    func testTheDropListShowsEveryWorkspaceWhenItFits() {
        XCTAssertEqual(WorkspaceOverflowDropList.capacity(count: 3, maxHeight: 400), 3)
    }

    func testATallDropListScrollsWithinTheWindow() {
        // The shortest window (340pt) minus the switcher row and the title bar area
        let maxHeight: CGFloat = 340 - 40 - 52
        for count in 2...40 {
            let rows = WorkspaceOverflowDropList.capacity(count: count, maxHeight: maxHeight)
            let scrolls = rows < count
            XCTAssertLessThanOrEqual(WorkspaceOverflowDropList.height(rows: rows, arrows: scrolls), maxHeight, "\(count) workspaces")
            XCTAssertGreaterThanOrEqual(rows, 1)
        }
        XCTAssertLessThan(WorkspaceOverflowDropList.capacity(count: 21, maxHeight: maxHeight), 21)
    }
}
