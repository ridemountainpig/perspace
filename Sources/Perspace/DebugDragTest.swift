import AppKit

// Debug builds only: it modifies workspace settings and sends synthetic mouse events
#if DEBUG

/// For development: when SF_DRAGTEST=1 is set, test dragging sidebar folders with synthetic mouse events
/// (drag onto the file area to split, drag to reorder, click to select), print the results, restore workspace settings, and quit.
/// Events go through the window's sendEvent, using real hit-testing and event dispatch; no Accessibility permission needed.
enum DebugDragTest {
    static var isRunning = false
    static func runIfRequested() -> Bool {
        guard ProcessInfo.processInfo.environment["SF_DRAGTEST"] != nil else { return false }
        setvbuf(stdout, nil, _IONBF, 0)
        // The test modifies workspace settings (restored only at the end): a crash midway would leave them in the real settings, so only run against an SF_STATE_DIR copy
        guard ProcessInfo.processInfo.environment["SF_STATE_DIR"] != nil else {
            print("DRAGTEST SKIPPED: also set SF_STATE_DIR to a copy of the settings (your real settings are left alone)")
            exit(1)
        }
        isRunning = true
        guard let ws = Store.shared.state.workspaces.first(where: { $0.tabs.count >= 3 }) else {
            print("DRAGTEST SKIPPED: needs a workspace with at least 3 folders")
            exit(0)
        }
        let original = ws
        // Start from an unsplit state (restored at the end)
        Store.shared.updateWorkspace(ws.id) { $0.splitTabID = nil }
        let ratioKey = "splitRatio.\(ws.id.uuidString)"
        let originalRatio = UserDefaults.standard.object(forKey: ratioKey)
        UserDefaults.standard.removeObject(forKey: ratioKey)
        let controller = WorkspaceWindowController(workspaceID: ws.id)
        let window = controller.window!
        window.setFrame(NSRect(x: 80, y: 80, width: 1100, height: 680), display: true)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        var failures = 0
        func check(_ ok: Bool, _ name: String) {
            print(ok ? "PASS \(name)" : "FAIL \(name)")
            if !ok { failures += 1 }
        }
        func restore() {
            Store.shared.updateWorkspace(ws.id) { $0 = original }
            if let originalRatio { UserDefaults.standard.set(originalRatio, forKey: ratioKey) } else { UserDefaults.standard.removeObject(forKey: ratioKey) }
        }

        var eventNumber = 0
        func makeEvent(_ type: NSEvent.EventType, _ p: NSPoint, clicks: Int = 1) -> NSEvent? {
            eventNumber += 1
            return NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: window.windowNumber, context: nil, eventNumber: eventNumber,
                                      clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1)
        }
        func send(_ type: NSEvent.EventType, _ p: NSPoint, clicks: Int = 1) {
            guard let e = makeEvent(type, p, clicks: clicks) else { return }
            window.sendEvent(e)
        }
        func center(of view: NSView) -> NSPoint {
            let r = view.convert(view.bounds, to: nil)
            return NSPoint(x: r.midX - 20, y: r.midY)
        }
        func drag(from a: NSPoint, to b: NSPoint) {
            send(.leftMouseDown, a)
            for i in 1...12 {
                let t = CGFloat(i) / 12
                send(.leftMouseDragged, NSPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
            send(.leftMouseUp, b)
        }
        func findSplitView(_ view: NSView?) -> ClearDividerSplitView? {
            guard let view else { return nil }
            if let sv = view as? ClearDividerSplitView { return sv }
            for sub in view.subviews { if let found = findSplitView(sub) { return found } }
            return nil
        }
        func row(_ id: UUID) -> SidebarRowHandle? { SidebarRowHandle.rows(in: window).first { $0.tabID == id } }

        let steps: [(TimeInterval, () -> Void)] = [
            (2.0, {
                print("rows found: \(SidebarRowHandle.rows(in: window).count) of \(controller.primaryModel.tabs.count)")
                // 1. Drag onto the right half of the file area: splits, with the dragged folder in the right pane
                let active = controller.primaryModel.activeTab?.id
                guard let tab = controller.primaryModel.tabs.first(where: { $0.id != active }), let r = row(tab.id) else {
                    check(false, "Found a draggable folder row"); return
                }
                let pane = controller.primaryContent.view
                let target = pane.convert(NSPoint(x: pane.bounds.width * 0.8, y: pane.bounds.midY), to: nil)
                drag(from: center(of: r), to: target)
                print("dragged \(tab.title)")
            }),
            (1.5, {
                let ws = controller.primaryModel.workspace
                check(controller.secondaryModel != nil, "Dragging to the right half opens the right pane")
                check(ws?.splitTabID != nil && ws?.splitTabID == controller.secondaryModel?.activeTab?.id, "The right pane shows the dragged folder")
                print("focused \(controller.focusedPane), first responder \(String(describing: window.firstResponder))")
                check(controller.focusedPane == .secondary, "The right pane becomes the active pane")
            }),
            (0.5, {
                // 2. Already split: drag onto the left pane to replace its folder
                let used = Set([controller.primaryModel.activeTab?.id, controller.secondaryModel?.activeTab?.id].compactMap { $0 })
                guard let tab = controller.primaryModel.tabs.first(where: { !used.contains($0.id) }), let r = row(tab.id) else {
                    check(false, "Found a third folder"); return
                }
                let pane = controller.primaryContent.view
                drag(from: center(of: r), to: pane.convert(NSPoint(x: pane.bounds.midX, y: pane.bounds.midY), to: nil))
                print("replaced left with \(tab.title)")
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    check(controller.primaryModel.activeTab?.id == tab.id, "Dragging onto the left pane replaces its folder")
                    check(controller.secondaryModel != nil, "Still split after replacing the left pane")
                    // Sidebar: the two panes' folders are grouped together, left pane on top
                    if let p = controller.primaryModel.activeTab.flatMap({ row($0.id) }),
                       let q = controller.secondaryModel?.activeTab.flatMap({ row($0.id) }) {
                        let pf = p.convert(p.bounds, to: nil), qf = q.convert(q.bounds, to: nil)
                        print("group rows: \(pf) \(qf)")
                        check(pf.minY > qf.maxY && pf.minY - qf.maxY < 6, "The sidebar keeps the two split folders together (left pane first)")
                    } else {
                        check(false, "The sidebar keeps the two split folders together (left pane first)")
                    }
                }
            }),
            (1.5, {
                // 2b. Drag the gap between the panes to resize; double-click to reset to half
                let found = findSplitView(window.contentView)
                print("split view: \(String(describing: found.map { type(of: $0) })), subviews \(found?.subviews.count ?? -1), arranged \(found?.arrangedSubviews.count ?? -1)")
                guard let sv = found, sv.arrangedSubviews.count == 3 else { check(false, "Found the split view"); return }
                let gapX = sv.arrangedSubviews[1].frame.maxX + sv.dividerThickness / 2
                let before = sv.arrangedSubviews[1].frame.width
                let key = "splitRatio.\(ws.id.uuidString)"
                // Press 3pt right of the gap's center (the space between cards) to confirm the whole gap is grabbable
                let a = sv.convert(NSPoint(x: gapX + 3, y: sv.bounds.midY), to: nil)
                let b = NSPoint(x: a.x + 100, y: a.y)
                // NSSplitView runs its own event loop while dragging a divider: queue the drag and release first, then send the mouse-down
                for i in 1...10 {
                    let t = CGFloat(i) / 10
                    if let e = makeEvent(.leftMouseDragged, NSPoint(x: a.x + 100 * t, y: a.y)) { NSApp.postEvent(e, atStart: false) }
                }
                if let e = makeEvent(.leftMouseUp, b) { NSApp.postEvent(e, atStart: false) }
                send(.leftMouseDown, a)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    let after = sv.arrangedSubviews[1].frame.width
                    print("left pane width \(Int(before)) -> \(Int(after)), saved ratio \(UserDefaults.standard.double(forKey: key))")
                    check(after - before > 80, "Dragging the divider resizes the panes")
                    check(UserDefaults.standard.double(forKey: key) > 0.55, "The new ratio is remembered")
                    let gap = sv.arrangedSubviews[2].frame.minX - sv.arrangedSubviews[1].frame.maxX
                    let p = sv.convert(NSPoint(x: sv.arrangedSubviews[1].frame.maxX + gap / 2, y: sv.bounds.midY), to: nil)
                    if let up = makeEvent(.leftMouseUp, p) { NSApp.postEvent(up, atStart: false) }
                    send(.leftMouseDown, p, clicks: 1)
                    if let up = makeEvent(.leftMouseUp, p, clicks: 2) { NSApp.postEvent(up, atStart: false) }
                    send(.leftMouseDown, p, clicks: 2)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        let l = sv.arrangedSubviews[1].frame.width, r = sv.arrangedSubviews[2].frame.width
                        print("after double-click \(Int(l)) / \(Int(r))")
                        check(abs(l - r) < 4, "Double-clicking the divider resets it to half")
                    }
                }
            }),
            (1.5, {
                // 3. Close the split
                controller.chrome.closePane(.secondary)
            }),
            (1.0, {
                check(controller.secondaryModel == nil, "Close split")
                // 4. Click (no movement): selects that folder
                let active = controller.primaryModel.activeTab?.id
                guard let tab = controller.primaryModel.tabs.first(where: { $0.id != active }), let r = row(tab.id) else { return }
                let p = center(of: r)
                send(.leftMouseDown, p)
                send(.leftMouseUp, p)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    check(controller.primaryModel.activeTab?.id == tab.id, "Clicking selects a folder")
                }
            }),
            (1.0, {
                // 5. Drag onto another sidebar row: reorder (drag the first onto the lower half of the last)
                let tabs = controller.primaryModel.tabs
                guard let first = tabs.first, let last = tabs.last, let r1 = row(first.id), let r2 = row(last.id) else { return }
                let rect = r2.convert(r2.bounds, to: nil)
                drag(from: center(of: r1), to: NSPoint(x: rect.midX - 20, y: rect.minY + 3))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    check(controller.primaryModel.tabs.last?.id == first.id, "Drag to reorder (first moves to last)")
                }
            }),
            (1.0, {
                // 6. Right-click: the folder row's context menu is still provided by SwiftUI
                guard let r = SidebarRowHandle.rows(in: window).first else { return }
                let p = center(of: r)
                let e = NSEvent.mouseEvent(with: .rightMouseDown, location: p, modifierFlags: [], timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                var responder: NSResponder? = r
                var menu: NSMenu?
                while let current = responder, menu == nil {
                    if let v = current as? NSView { menu = v.menu(for: e) }
                    responder = current.nextResponder
                }
                check(menu != nil && (menu?.items.count ?? 0) > 0, "Context menu (\(menu?.items.count ?? 0) items)")
            }),
            (0.5, {
                restore()
                print(failures == 0 ? "DRAGTEST PASSED" : "DRAGTEST FAILED (\(failures))")
            }),
            (1.0, { Store.shared.saveNow(); exit(failures == 0 ? 0 : 1) }),
        ]
        var delay: TimeInterval = 0
        for (wait, action) in steps {
            delay += wait
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: action)
        }
        return true
    }
}
#endif
