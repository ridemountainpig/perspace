import AppKit
import XCTest
@testable import Perspace

final class WorkspaceThemeTests: XCTestCase {
    func testHexParsing() {
        XCTAssertNotNil(NSColor(hex: "#3B8FE8"))
        XCTAssertNotNil(NSColor(hex: " 3b8fe8 "), "The # is optional and surrounding whitespace is trimmed")
        XCTAssertNil(NSColor(hex: "#3B8FE"))
        XCTAssertNil(NSColor(hex: "#GGGGGG"))
        XCTAssertNil(NSColor(hex: "+12345"), "A signed value isn't a color code")
        XCTAssertNil(NSColor(hex: ""))
    }

    func testHexRoundTrip() {
        for hex in ["#000000", "#FFFFFF", "#3B8FE8", "#EC5F67"] {
            XCTAssertEqual(NSColor(hex: hex)?.hexString?.uppercased(), hex)
        }
    }

    func testInvalidOrMissingColorFallsBackByIndex() {
        var ws = Workspace(name: "A")
        XCTAssertEqual(WorkspaceTheme.of(ws, index: 1).hex, WorkspaceTheme.presets[1].hex)
        ws.colorHex = "nope"
        XCTAssertEqual(WorkspaceTheme.of(ws, index: 2).hex, WorkspaceTheme.presets[2].hex)
        XCTAssertEqual(WorkspaceTheme.of(ws, index: WorkspaceTheme.presets.count).hex, WorkspaceTheme.presets[0].hex, "Wraps around past the number of presets")
        ws.colorHex = "#123456"
        XCTAssertEqual(WorkspaceTheme.of(ws, index: 0).hex, "#123456")
    }

    func testSuggestedHexSkipsUsedColors() {
        XCTAssertEqual(WorkspaceTheme.suggestedHex(for: []), WorkspaceTheme.presets[0].hex)
        var a = Workspace(name: "A"), b = Workspace(name: "B")
        a.colorHex = WorkspaceTheme.presets[0].hex.lowercased()
        b.colorHex = WorkspaceTheme.presets[1].hex
        XCTAssertEqual(WorkspaceTheme.suggestedHex(for: [a, b]), WorkspaceTheme.presets[2].hex, "Comparison is case-insensitive")
    }

    func testSuggestedHexWhenAllPresetsAreUsed() {
        let all = WorkspaceTheme.presets.map { preset -> Workspace in
            var ws = Workspace(name: preset.name)
            ws.colorHex = preset.hex
            return ws
        }
        XCTAssertEqual(WorkspaceTheme.suggestedHex(for: all), WorkspaceTheme.presets[all.count % WorkspaceTheme.presets.count].hex)
    }
}
