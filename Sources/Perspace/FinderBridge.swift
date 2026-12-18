import AppKit

/// Hands work off to Finder while trying to stay on the current desktop.
///
/// When a window already has the same folder open, Finder brings that window forward, which jumps to another desktop.
/// So we use AppleScript to explicitly create a *new* Finder window (the first time triggers an Automation permission prompt).
/// Only on failure do we fall back to NSWorkspace, which may jump desktops.
///
/// AppleScript waits for Finder to respond (and the first time, for the user to grant permission); on the main thread that would freeze the whole app,
/// so it runs on a background serial queue, returning to the main thread only for the fallback.
enum FinderBridge {
    private static let queue = DispatchQueue(label: "Perspace.finder", qos: .userInitiated)

    private static func escape(_ path: String) -> String {
        path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    private static func run(_ source: String, fallback: @escaping () -> Void) {
        queue.async {
            var error: NSDictionary?
            let ok: Bool
            if let script = NSAppleScript(source: source) {
                _ = script.executeAndReturnError(&error)
                if let error { NSLog("Perspace AppleScript error: \(error)") }
                ok = error == nil
            } else {
                ok = false
            }
            if !ok { DispatchQueue.main.async(execute: fallback) }
        }
    }

    static func openFolderHere(_ url: URL) {
        let src = """
        tell application "Finder"
            make new Finder window to (POSIX file "\(escape(url.path))" as alias)
            activate
        end tell
        """
        run(src) { NSWorkspace.shared.open(url) }
    }

    /// ⌘I: ask Finder to open the Get Info window
    static func showInfo(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        // Finder opens one Get Info window per item
        if urls.count > 5, !Prompt.confirm(L("Open %d Get Info windows?", urls.count),
                                           message: L("Finder opens a separate window for each selected item."), ok: L("Open All")) {
            return
        }
        let items = urls.map { "open information window of (POSIX file \"\(escape($0.path))\" as alias)" }
            .joined(separator: "\n")
        let src = """
        tell application "Finder"
            \(items)
            activate
        end tell
        """
        run(src) { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }

    static func revealHere(_ urls: [URL]) {
        guard let first = urls.first else { return }
        let dir = first.deletingLastPathComponent()
        // Items spread across different folders (e.g. results from searching subfolders): one Finder window can't select them all,
        // and AppleScript would fail only after opening the window, then open a second one. Let the system handle it directly.
        if Set(urls.map { $0.deletingLastPathComponent().standardizedFileURL.path }).count > 1 {
            NSWorkspace.shared.activateFileViewerSelecting(urls)
            return
        }
        let items = urls.map { "(POSIX file \"\(escape($0.path))\" as alias)" }.joined(separator: ", ")
        let src = """
        tell application "Finder"
            set w to make new Finder window to (POSIX file "\(escape(dir.path))" as alias)
            select {\(items)}
            activate
        end tell
        """
        run(src) { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }
}
