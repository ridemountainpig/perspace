import AppKit
import XCTest
@testable import Perspace

final class WindowFrameFittingTests: XCTestCase {
    private let small = NSRect(x: 0, y: 0, width: 1024, height: 640)

    func testFrameThatFitsIsKept() {
        let frame = NSRect(x: 100, y: 50, width: 800, height: 500)
        XCTAssertEqual(WindowCoordinator.fitted(frame, in: small), frame)
    }

    func testWiderThanSmallerScreenIsClampedInside() {
        // Saved on a 1280×800 screen, restored on 1024×640: it still intersects but would overflow the right edge
        let frame = NSRect(x: 100, y: 50, width: 1100, height: 700)
        let fitted = WindowCoordinator.fitted(frame, in: small)
        XCTAssertEqual(fitted, NSRect(x: 0, y: 0, width: 1024, height: 640))
        XCTAssertTrue(small.contains(fitted))
    }

    func testOverflowingEdgeIsMovedBackInsideKeepingSize() {
        let frame = NSRect(x: 600, y: 300, width: 800, height: 500)
        let fitted = WindowCoordinator.fitted(frame, in: small)
        XCTAssertEqual(fitted, NSRect(x: 224, y: 140, width: 800, height: 500))
    }

    func testFrameOffTheDisplayIsCentered() {
        // The display moved in the arrangement: the saved origin is on the other side of the old layout
        let frame = NSRect(x: 1600, y: 100, width: 800, height: 500)
        XCTAssertEqual(WindowCoordinator.fitted(frame, in: small), NSRect(x: 112, y: 70, width: 800, height: 500))
    }

    func testOffsetVisibleFrame() {
        // A secondary display left of the main one, with the menu bar taken off its visible frame
        let visible = NSRect(x: -1440, y: 0, width: 1440, height: 875)
        let frame = NSRect(x: -200, y: 600, width: 1000, height: 600)
        let fitted = WindowCoordinator.fitted(frame, in: visible)
        XCTAssertEqual(fitted, NSRect(x: -1000, y: 275, width: 1000, height: 600))
        XCTAssertTrue(visible.contains(fitted))
    }
}
