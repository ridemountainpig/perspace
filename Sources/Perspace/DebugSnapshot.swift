import AppKit
import ScreenCaptureKit
import SwiftUI

/// For development: when the SF_SNAPSHOT_DIR environment variable is set, render each window to PNG and quit.
/// Needs no Screen Recording permission and doesn't modify workspace settings.
enum DebugSnapshot {
    static func runIfRequested() -> Bool {
        guard let dir = ProcessInfo.processInfo.environment["SF_SNAPSHOT_DIR"] else { return false }
        let out = URL(fileURLWithPath: dir)
        NSApp.appearance = ProcessInfo.processInfo.environment["SF_DARK"] != nil ? NSAppearance(named: .darkAqua) : nil
        guard let ws = Store.shared.state.workspaces.first else { NSApp.terminate(nil); return true }
        let controller = WorkspaceWindowController(workspaceID: ws.id)
        let window = controller.window!
        window.setFrame(NSRect(x: 80, y: 80, width: 1000, height: 640), display: true)
        window.makeKeyAndOrderFront(nil)
        let originalMode = controller.model.viewMode
        controller.model.viewMode = .list

        func shoot(_ w: NSWindow, _ name: String) { capture(w, to: out.appendingPathComponent(name)) }

        var pickerPanel: NSPanel?
        var splitMode: BrowserViewMode?
        var newAlertWindow: NSWindow?
        var batchRename: (panel: NSPanel, form: BatchRenameForm.Model)?
        // In order: list → icons → manager window → settings, waiting for the UI to settle before each capture
        let steps: [(TimeInterval, () -> Void)] = [
            (2.5, { shoot(window, "list.png") }),
            (1.5, { controller.model.viewMode = .icons }),
            (2.0, { shoot(window, "icons.png") }),
            // How it looks with higher background transparency; restore the original value afterwards
            (0.5, { Store.shared.updateWorkspace(ws.id) { $0.transparency = 0.8 } }),
            (1.5, { shoot(window, "glass.png") }),

            (0.5, { Store.shared.updateWorkspace(ws.id) { $0.transparency = ws.transparency } }),
            // Inline rename in icon view: the longest name, which should wrap onto multiple lines
            (0.5, {
                let model = controller.primaryModel
                if let longest = model.displayItems.max(by: { $0.name.count < $1.name.count }) {
                    model.selection = [longest.url]
                    controller.primaryContent.beginInlineRename(longest.url)
                }
            }),
            (1.5, { shoot(window, "rename.png") }),
            (0.5, { controller.window?.makeFirstResponder(nil) }),
            // Batch rename: numbering, and a rule that makes invalid names
            (0.5, {
                let items = controller.primaryModel.displayItems.map { BatchRenamePlan.Item(url: $0.url, isDirectory: $0.isDirectory) }
                let form = BatchRenameForm.Model(items: items, allowHidden: false)
                form.rule.mode = .number
                form.rule.digits = 3
                let panel = BatchRenameForm.makePanel(form)
                panel.center()
                panel.makeKeyAndOrderFront(nil)
                batchRename = (panel, form)
            }),
            (1.5, { if let b = batchRename { shoot(b.panel, "batch-rename.png") } }),
            (1.0, {
                batchRename?.form.rule.mode = .replace
                batchRename?.form.rule.find = "e"
                batchRename?.form.rule.replacement = "/"
            }),
            (1.5, { if let b = batchRename { shoot(b.panel, "batch-rename-problem.png") } }),
            (1.0, { batchRename?.panel.close() }),
            (0.5, { controller.model.viewMode = .list; controller.chrome.toggleSidebar() }),
            (1.5, { shoot(window, "collapsed.png") }),
            (2.5, { controller.chrome.toggleSidebar() }),
            // Split view: the drop indicator while dragging, and the two panes after splitting. Close the split at the end to restore the original state.
            (1.0, { controller.primaryContent.showDropZone(.splitTrailing) }),
            (0.8, { shoot(window, "split-drop.png") }),
            (2.5, {
                controller.primaryContent.showDropZone(nil)
                let current = controller.primaryModel.activeTab?.id
                if let other = ws.tabs.first(where: { $0.id != current }) { controller.chrome.openSplit(other.id, false) }
            }),
            (1.0, {
                // Right pane in icon view: when narrow, the status bar must shorten rather than get clipped
                splitMode = controller.secondaryModel?.viewMode
                controller.secondaryModel?.viewMode = .icons
            }),
            (2.0, {
                shoot(window, "split.png")
                if let splitMode { controller.secondaryModel?.viewMode = splitMode }
                func find(_ v: NSView?) -> ClearDividerSplitView? {
                    guard let v else { return nil }
                    if let sv = v as? ClearDividerSplitView { return sv }
                    return v.subviews.lazy.compactMap { find($0) }.first
                }
                let widths = find(window.contentView)?.arrangedSubviews.map { Int($0.frame.width) } ?? []
                try? "\(widths)".write(to: out.appendingPathComponent("split-widths.txt"), atomically: true, encoding: .utf8)
            }),
            (2.5, { controller.chrome.closePane(.secondary) }),
            (1.5, { shoot(window, "unsplit.png") }),
            (0.5, {
                // Search field with text (rendered separately; the red bar below should be pushed down, not covered)
                for (name, scope) in [("search.png", SearchScope.folder), ("search2.png", SearchScope.subfolders)] {
                    let host = NSHostingView(rootView: VStack(spacing: 8) {
                        SidebarSearchField(text: .constant("IMG"), scope: .constant(scope), isSearching: scope == .subfolders,
                                           focusToken: 0, onSubmit: {}, onCancel: {})
                        Color.red.frame(height: 20)
                    }.frame(width: 200).padding(12).background(Color(nsColor: .windowBackgroundColor)))
                    host.frame.size = host.fittingSize
                    host.layoutSubtreeIfNeeded()
                    if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                        host.cacheDisplay(in: host.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent(name))
                    }
                }
            }),
            (1.5, { controller.model.viewMode = originalMode; ManagerWindowController.shared.show(selecting: ws.id) }),
            (1.5, { if let mw = ManagerWindowController.shared.window { shoot(mw, "manager.png") } }),
            (1.5, { ManagerWindowController.shared.showSettings() }),
            (2.0, { if let mw = ManagerWindowController.shared.window { shoot(mw, "settings.png") } }),
            (1.0, { ManagerWindowController.shared.state.selection = .shortcuts }),
            (2.0, { if let mw = ManagerWindowController.shared.window { shoot(mw, "shortcuts.png") } }),
            (1.5, {
                let view = SpacePickerView(
                    spaceLabel: L("Sample Desktop"), options: Store.shared.state.workspaces.prefix(2).map {
                        .init(id: $0.id, name: $0.name, folders: $0.ownTabs.map(\.title).joined(separator: L(", ")), note: nil)
                    }, canRemember: true, onPick: { _ in }, onNew: {}, onIgnore: {}, onSnooze: {},
                    reopenShortcut: GlobalShortcut.picker.combo?.display ?? GlobalShortcut.toggle.combo?.display, onManage: {})
                let panel = SpacePickerPanel.make(view)
                panel.setFrameOrigin(NSPoint(x: 200, y: 200))
                panel.orderFrontRegardless()
                pickerPanel = panel
            }),
            (1.5, { if let p = pickerPanel { shoot(p, "picker.png") } }),
            (0.5, {
                pickerPanel?.close()
                let form = NewWorkspaceForm.Model(message: L("For the current desktop. Your favorite folders are pinned at the top."))
                form.name = OnboardingModel.suggestions[0].name
                form.symbol = OnboardingModel.suggestions[0].symbol
                let panel = Prompt.makeNewWorkspacePanel(form)
                panel.center()
                panel.orderFrontRegardless()
                newAlertWindow = panel
            }),
            (1.5, {
                guard let w = newAlertWindow else { return }
                shoot(w, "new-workspace.png")
                // With the screen locked the whole dialog may capture blank, so also render the name field and swatches separately
                if let view = w.contentView,
                   let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?
                        .write(to: out.appendingPathComponent("new-workspace-content.png"))
                }
            }),
            (2.0, { NSApp.terminate(nil) }),
        ]
        var delay: TimeInterval = 0
        for (wait, action) in steps {
            delay += wait
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: action)
        }
        return true
    }

    /// Capture this app's own windows with ScreenCaptureKit (including real effects like the glass sidebar; no Screen Recording permission needed);
    /// falls back to cacheDisplay on failure.
    static func capture(_ w: NSWindow, to url: URL) {
        let number = CGWindowID(w.windowNumber)
        Task {
            do {
                guard #available(macOS 14.4, *) else { throw CocoaError(.featureUnsupported) }
                let content = try await SCShareableContent.currentProcess
                guard let scWindow = content.windows.first(where: { $0.windowID == number }) else { throw CocoaError(.fileNoSuchFile) }
                let filter = SCContentFilter(desktopIndependentWindow: scWindow)
                let config = SCStreamConfiguration()
                config.width = Int(scWindow.frame.width * 2)
                config.height = Int(scWindow.frame.height * 2)
                config.showsCursor = false
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                let rep = NSBitmapImageRep(cgImage: image)
                try rep.representation(using: .png, properties: [:])?.write(to: url)
            } catch {
                NSLog("Perspace snapshot: ScreenCaptureKit failed, falling back to cacheDisplay: \(error)")
                await MainActor.run {
                    guard let view = w.contentView?.superview,
                          let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: url)
                }
            }
        }
    }
}
