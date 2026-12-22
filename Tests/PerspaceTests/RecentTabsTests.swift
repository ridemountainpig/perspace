import XCTest
@testable import Perspace

/// ⌃Tab's order: most recently shown first, held still while ⌃ is down
final class RecentTabsTests: XCTestCase {
    private let a = UUID(), b = UUID(), c = UUID(), d = UUID()
    private var tabs: [UUID] { [a, b, c, d] }

    private func recent(_ shown: UUID...) -> RecentTabs {
        var r = RecentTabs()
        shown.forEach { r.note($0) }
        return r
    }

    /// Tap ⌃Tab, release, tap again: back and forth between the last two folders
    func testTappingTogglesBetweenTheLastTwo() {
        var r = recent(a, d, b)
        XCTAssertEqual(r.step(1, from: b, in: tabs), d)
        r.note(d) // the window reports the folder it now shows
        r.finish()
        XCTAssertEqual(r.step(1, from: d, in: tabs), b)
        r.finish()
        XCTAssertEqual(r.order, [b, d, a])
    }

    func testHoldingGoesFurtherBackAndWraps() {
        var r = recent(a, d, b)
        XCTAssertEqual(r.step(1, from: b, in: tabs), d)
        r.note(d)
        XCTAssertEqual(r.step(1, from: d, in: tabs), a)
        r.note(a)
        XCTAssertEqual(r.step(1, from: a, in: tabs), c, "A folder not shown yet comes last")
        XCTAssertEqual(r.step(1, from: c, in: tabs), b)
        XCTAssertEqual(r.step(1, from: b, in: tabs), d)
        XCTAssertEqual(r.step(1, from: d, in: tabs), a)
        r.finish()
        XCTAssertEqual(r.order, [a, b, d], "Only the folder landed on moves; those passed through keep their place")
    }

    func testShiftGoesTheOtherWay() {
        var r = recent(d, c, b, a)
        XCTAssertEqual(r.step(1, from: a, in: tabs), b)
        XCTAssertEqual(r.step(1, from: b, in: tabs), c)
        XCTAssertEqual(r.step(-1, from: c, in: tabs), b)
        XCTAssertEqual(r.step(-1, from: b, in: tabs), a)
        XCTAssertEqual(r.step(-1, from: a, in: tabs), d, "From the start it wraps to the least recent one")
    }

    /// After a relaunch nothing is recorded: it goes down the sidebar from the current folder
    func testStartsFromTheSidebarOrder() {
        var r = RecentTabs()
        XCTAssertEqual(r.step(1, from: c, in: tabs), d)
        XCTAssertEqual(r.step(1, from: d, in: tabs), a)
        XCTAssertEqual(r.step(1, from: a, in: tabs), b)
        XCTAssertEqual(r.step(1, from: b, in: tabs), c)
    }

    func testSkipsTheOtherPaneButKeepsItsPlace() {
        var r = recent(a, c, b)
        XCTAssertEqual(r.step(1, from: b, in: tabs, skipping: c), a)
        r.finish()
        XCTAssertEqual(r.order, [a, b, c])
    }

    func testNothingToSwitchTo() {
        var r = RecentTabs()
        XCTAssertNil(r.step(1, from: a, in: [a]))
        XCTAssertNil(r.step(-1, from: a, in: [a, b], skipping: b))
    }

    func testClosedFoldersAreSkipped() {
        var r = recent(a, d, c, b)
        XCTAssertEqual(r.step(1, from: b, in: [a, b, d]), d, "Closed before the switch")
        XCTAssertEqual(r.step(1, from: d, in: [b, d]), b, "Closed while ⌃ is held")
    }

    /// Clicking another folder while ⌃ is still held ends the switch, and the next press starts from there
    func testChoosingAnotherFolderEndsTheSwitch() {
        var r = recent(d, c, b, a)
        XCTAssertEqual(r.step(1, from: a, in: tabs), b)
        r.note(b)
        r.note(d)
        XCTAssertEqual(r.order, [d, b, a, c])
        XCTAssertEqual(r.step(1, from: d, in: tabs), b)
    }
}
