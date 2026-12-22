import AppKit

// Debug builds only: it turns the feature on without asking and drives another app's dialog
#if DEBUG

/// For development: with SF_DIALOGTEST=1, wait for an Open or Save dialog in the app in front, click the first folder listed
/// beside it with the mouse, report whether the dialog went there, and quit. Needs the Accessibility permission (for the
/// terminal, when run from one). With SF_DIALOGTEST_HOLD=<seconds> it stays that long afterwards, for a screenshot.
enum DebugDialogTest {
    static func runIfRequested() -> Bool {
        let env = ProcessInfo.processInfo.environment
        guard env["SF_DIALOGTEST"] != nil else { return false }
        setvbuf(stdout, nil, _IONBF, 0)
        // Run outside its app bundle, Perspace would come to the front at launch and take the keyboard from the dialog
        NSApp.setActivationPolicy(.accessory)
        let strip = FileDialogStrip.shared
        guard strip.isTrusted else {
            print("DIALOGTEST FAILED: no Accessibility permission")
            exit(2)
        }
        strip.startForTest()
        let started = Date()
        var clicked: Date?
        Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { timer in
            func finish(_ passed: Bool, _ detail: String) {
                timer.invalidate()
                print(detail)
                print(passed ? "DIALOGTEST PASSED" : "DIALOGTEST FAILED")
                DispatchQueue.main.asyncAfter(deadline: .now() + (Double(env["SF_DIALOGTEST_HOLD"] ?? "") ?? 0)) { exit(passed ? 0 : 1) }
            }
            if let clicked {
                let time = Date().timeIntervalSince(clicked)
                switch strip.statusForTest {
                case .arrived(let path): finish(true, "arrived in \(path) after \(time)s")
                case .failed(let path): finish(false, "didn't get to \(path), gave up after \(time)s")
                case .idle, .jumping: if time > 10 { finish(false, "the click did nothing: \(strip.statusForTest)") }
                }
            } else if let dialog = strip.dialog, let panel = strip.panelForTest, panel.isVisible {
                print("dialog: \(dialog.node.identifier ?? "?") role=\(dialog.node.role ?? "?") frame=\(dialog.frame) after \(Date().timeIntervalSince(started))s")
                clicked = Date()
                // Once the list has been drawn
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { click(firstRowOf: panel) }
            } else if Date().timeIntervalSince(started) > 30 {
                finish(false, "no dialog found in \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")")
            }
        }
        return true
    }

    private static func click(firstRowOf panel: NSPanel) {
        let height = NSScreen.screens.first?.frame.height ?? 0
        let point = CGPoint(x: panel.frame.midX,
                            y: height - panel.frame.maxY + FileDialogStripLayout.headerHeight + FileDialogStripLayout.rowHeight / 2)
        for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
            Thread.sleep(forTimeInterval: 0.03)
        }
    }
}

#endif
