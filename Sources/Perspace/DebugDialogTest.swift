import AppKit

// Debug builds only: it turns the feature on without asking and drives another app's dialog
#if DEBUG

/// For development: with SF_DIALOGTEST=<folder>, wait for an Open or Save dialog in the app in front, take it to that folder
/// the way a click in the list does, report, and quit. Needs the Accessibility permission (for the terminal, when run from one).
/// With SF_DIALOGTEST_HOLD=<seconds> it stays that long afterwards, for a screenshot.
enum DebugDialogTest {
    static func runIfRequested() -> Bool {
        let env = ProcessInfo.processInfo.environment
        guard let target = env["SF_DIALOGTEST"] else { return false }
        setvbuf(stdout, nil, _IONBF, 0)
        let strip = FileDialogStrip.shared
        guard strip.isTrusted else {
            print("DIALOGTEST FAILED: no Accessibility permission")
            exit(2)
        }
        strip.startForTest()
        let started = Date()
        Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { timer in
            if let dialog = strip.dialog {
                timer.invalidate()
                print("dialog: \(dialog.node.identifier ?? "?") role=\(dialog.node.role ?? "?") frame=\(dialog.frame) after \(Date().timeIntervalSince(started))s")
                let clicked = Date()
                strip.jump(to: target) { outcome in
                    print("jump: \(outcome) in \(Date().timeIntervalSince(clicked))s")
                    print(outcome == .arrived ? "DIALOGTEST PASSED" : "DIALOGTEST FAILED")
                    DispatchQueue.main.asyncAfter(deadline: .now() + (Double(env["SF_DIALOGTEST_HOLD"] ?? "") ?? 0)) {
                        exit(outcome == .arrived ? 0 : 1)
                    }
                }
            } else if Date().timeIntervalSince(started) > 30 {
                print("DIALOGTEST FAILED: no dialog found in \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")")
                exit(1)
            }
        }
        return true
    }
}

#endif
