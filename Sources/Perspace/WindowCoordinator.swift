import AppKit
import SwiftUI

/// Manages "one workspace window per desktop".
///
/// Key idea: windows are never moved. macOS places a new window on the current desktop,
/// so we wait until the user first switches to a desktop and only then create the workspace window bound to it (lazy restore).
final class WindowCoordinator: NSObject, NSWindowDelegate, ObservableObject {
    static let shared = WindowCoordinator()

    private(set) var windows: [UUID: NSWindow] = [:] {
        didSet {
            let ids = Set(windows.keys)
            if ids != openIDs { openIDs = ids }
        }
    }
    /// Workspaces that currently have an open window (drives the "open" green dot in the manager window)
    @Published private(set) var openIDs: Set<UUID> = []
    private var controllers: [UUID: WorkspaceWindowController] = [:]
    private var picker: NSPanel?
    /// Desktops where the user closed the window or skipped the picker during this run (keyed by Space ID, cleared on restart)
    private var dismissedSpaceIDs: Set<UInt64> = []
    private var pendingSpaceCheck: DispatchWorkItem?
    private var closingProgrammatically = false
    /// Welcome tour in progress: don't auto-open workspaces or the picker; the tour handles the hotkey
    var isPaused = false {
        didSet { if oldValue && !isPaused { scheduleSpaceCheck(after: 0.1) } }
    }
    /// Called when ⌥Space is pressed while paused (the tour uses it to practice the hotkey)
    var onHotKeyWhilePaused: (() -> Void)?

    func start() {
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(activeSpaceDidChange),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(screenParametersDidChange),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        // On launch (including auto-launch at login), handle the current desktop first.
        scheduleSpaceCheck(after: 0.6)
    }

    @objc private func activeSpaceDidChange() {
        // The short delay only coalesces rapid switches (e.g. repeated ⌃→); too long and the workspace window shows up late
        scheduleSpaceCheck(after: 0.12)
    }

    private var snapshotRetries = 0

    private func scheduleSpaceCheck(after delay: TimeInterval) {
        pendingSpaceCheck?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.handleActiveSpace() }
        pendingSpaceCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: - Queries

    func workspaceIDsOnActiveSpace(_ snapshot: SpaceSnapshot? = SpaceReader.snapshot()) -> [UUID] {
        windows.compactMap { id, window in
            Self.isOnCurrentSpace(window, snapshot) && !window.isMiniaturized ? id : nil
        }
    }

    /// Whether the window is on the *current* desktop.
    /// With "Displays have separate Spaces" on, isOnActiveSpace is true for the visible desktop on every display,
    /// so we also check that the window is on the display that owns the current desktop; otherwise another display's
    /// workspace would be treated as this one's (stealing its binding, or getting closed when a workspace is picked here).
    static func isOnCurrentSpace(_ window: NSWindow, _ snapshot: SpaceSnapshot?) -> Bool {
        guard window.isOnActiveSpace else { return false }
        guard let snapshot, snapshot.displayCount > 1 else { return true }
        let display = snapshot.current.key.displayUUID
        guard display != "Main", let screen = window.screen, let uuid = SpaceReader.displayUUID(of: screen) else { return true }
        return uuid.caseInsensitiveCompare(display) == .orderedSame
    }

    func isOpen(_ workspaceID: UUID) -> Bool { windows[workspaceID] != nil }

    // MARK: - Lazy restore

    private func handleActiveSpace() {
        guard !isPaused else { return }
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        guard let snapshot = SpaceReader.snapshot() else {
            // Right after launch at login, WindowServer may not be ready yet: retry a few times, or the desktop active at login won't auto-open its workspace.
            // Only if it never becomes readable do we treat the desktop as unidentifiable and rely on the menu bar / hotkey from then on.
            if snapshotRetries < 5 {
                snapshotRetries += 1
                scheduleSpaceCheck(after: 1)
            }
            return
        }
        snapshotRetries = 0
        refreshSpaceLabels(snapshot)
        let space = snapshot.current
        guard !space.isFullscreen else { return }

        let here = workspaceIDsOnActiveSpace(snapshot)
        adoptKeyWindow(from: here)
        if here.count == 1, let wid = here.first {
            // The user may have dragged the window to another desktop in Mission Control: update the binding to follow it.
            if Store.shared.resolveWorkspace(for: space, in: snapshot) != wid {
                Store.shared.bind(wid, to: space, in: snapshot)
                refreshTitles()
            }
            return
        }
        if !here.isEmpty { return }

        // None of our windows is on this desktop.
        closePickerIfOnOtherSpace(snapshot)
        if picker != nil { return } // the picker is already showing on this desktop
        if dismissedSpaceIDs.contains(space.id) { return }

        if let wid = Store.shared.resolveWorkspace(for: space, in: snapshot) {
            // If the window already exists (e.g. minimized to the Dock, full screen, or just dragged to another desktop in Mission Control), don't create another.
            // Don't close and reopen it here: that would destroy a full-screen window and pull back a window the user just dragged away.
            if windows[wid] == nil { openWindow(for: wid, on: space, activate: false) }
            return
        }
        guard Store.shared.state.askOnUnboundDesktop, !Store.shared.isIgnored(space, in: snapshot) else { return }
        showPicker(for: space, snapshot: snapshot)
    }

    /// When switching back to a desktop, the app's main window may still be on the previous desktop. Then ⌘W, or clicking a window here
    /// (the click that activates the app), gets routed to that window, macOS jumps to its desktop, and the window here never closes.
    /// So make this desktop's workspace window the main window; it's only makeKey and doesn't steal focus from other apps.
    private func adoptKeyWindow(from here: [UUID]) {
        if let key = NSApp.keyWindow, key.isVisible, key.isOnActiveSpace { return }
        guard let window = frontmost(of: here) else { return }
        window.makeKey()
    }

    /// The topmost of these workspace windows
    private func frontmost(of ids: [UUID]) -> NSWindow? {
        let candidates = ids.compactMap { windows[$0] }
        let order = NSApp.orderedWindows
        return candidates.min { (order.firstIndex(of: $0) ?? .max) < (order.firstIndex(of: $1) ?? .max) }
    }

    /// ⌘W: close the window on the current desktop. If the main window is on another desktop, close this desktop's topmost
    /// workspace window instead, so macOS doesn't jump to the other desktop to close the window there.
    func closeFrontWindowOnActiveSpace() {
        if let key = NSApp.keyWindow, key.isVisible, key.isOnActiveSpace {
            key.performClose(nil)
        } else if let window = frontmost(of: workspaceIDsOnActiveSpace()) {
            window.performClose(nil)
        }
    }

    // MARK: - Showing manually (menu bar, hotkey)

    /// Hotkey: hide the current desktop's workspace if it's in front, otherwise bring it up (creating it or showing the picker if there is none).
    func toggleForActiveSpace() {
        if isPaused { onHotKeyWhilePaused?(); return }
        if NSApp.isHidden {
            // The last hotkey press hid the whole app: unhide it first so the window is visible.
            NSApp.unhide(nil)
        }
        if let wid = workspaceIDsOnActiveSpace().first, let window = windows[wid] {
            // Close whenever the workspace window is the frontmost window on screen, without needing focus first;
            // otherwise, right after clicking another app or the desktop, it would take two presses to close.
            if Self.isFrontmostOnScreen(window) {
                NSApp.hide(nil)
            } else {
                focus(window)
            }
            return
        }
        showForActiveSpace()
    }

    /// Whether this window is the frontmost normal window on screen (no Screen Recording permission needed; only reads window numbers and layers)
    private static func isFrontmostOnScreen(_ window: NSWindow) -> Bool {
        guard window.isVisible, !window.isMiniaturized else { return false }
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else {
            return NSApp.isActive && window.isKeyWindow
        }
        let frontmost = list.first { info in
            let layer = info[kCGWindowLayer as String] as? Int ?? -1
            let alpha = info[kCGWindowAlpha as String] as? Double ?? 1
            let bounds = info[kCGWindowBounds as String] as? [String: Double] ?? [:]
            // Only normal window layer; skip the menu bar, Dock, and transparent or tiny floating elements
            return layer == 0 && alpha > 0.05 && (bounds["Width"] ?? 0) > 80 && (bounds["Height"] ?? 0) > 80
        }
        guard let number = frontmost?[kCGWindowNumber as String] as? Int else { return false }
        return number == window.windowNumber
    }

    func showForActiveSpace() {
        if let wid = workspaceIDsOnActiveSpace().first, let window = windows[wid] {
            focus(window)
            return
        }
        guard let snapshot = SpaceReader.snapshot() else {
            showPicker(for: nil, snapshot: nil)
            return
        }
        let space = snapshot.current
        dismissedSpaceIDs.remove(space.id)
        if let wid = Store.shared.resolveWorkspace(for: space, in: snapshot) {
            openHere(wid, space: space)
        } else {
            showPicker(for: space, snapshot: snapshot)
        }
    }

    /// "Show workspace picker" hotkey: open the desktop picker on the current desktop (even if bound, skipped, or set to "no workspace"); press again to close.
    func togglePickerForActiveSpace() {
        guard !isPaused else { return }
        let snapshot = SpaceReader.snapshot()
        if let picker, Self.isOnCurrentSpace(picker, snapshot) {
            closePicker()
            return
        }
        if NSApp.isHidden { NSApp.unhide(nil) }
        if let space = snapshot?.current, space.isFullscreen { return }
        if let id = snapshot?.current.id { dismissedSpaceIDs.remove(id) }
        showPicker(for: snapshot?.current, snapshot: snapshot)
        picker?.makeKey()
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Use the given workspace on the current desktop (and bind it to this desktop).
    func useWorkspaceHere(_ wid: UUID) {
        closePicker()
        if let snapshot = SpaceReader.snapshot(), !snapshot.current.isFullscreen {
            Store.shared.bind(wid, to: snapshot.current, in: snapshot)
            dismissedSpaceIDs.remove(snapshot.current.id)
            // Any other workspace window already on this desktop: close it to make way for the new one.
            for other in workspaceIDsOnActiveSpace(snapshot) where other != wid { closeWindow(other) }
            openHere(wid, space: snapshot.current)
        } else {
            openHere(wid, space: nil)
        }
        refreshTitles()
    }

    /// Go to a workspace's window (macOS switches to the desktop it's on).
    func goTo(_ wid: UUID) {
        if let window = windows[wid] {
            if window.isMiniaturized { window.deminiaturize(nil) }
            focus(window)
            return
        }
        let name = Store.shared.workspace(wid)?.name ?? ""
        if let binding = Store.shared.binding(for: wid) {
            let label = SpaceReader.label(for: binding.key, in: SpaceReader.snapshot())
            Prompt.info(L("「%@」綁定在%@", name, label), message: L("切換到那個桌面，工作區就會自動開啟。"))
        } else if Prompt.confirm(L("「%@」還沒有綁定桌面", name), message: L("要在目前的桌面使用它嗎？"), ok: L("在這裡使用")) {
            useWorkspaceHere(wid)
        }
    }

    // MARK: - Windows

    private func openHere(_ wid: UUID, space: SpaceInfo?) {
        if let existing = windows[wid] {
            if Self.isOnCurrentSpace(existing, SpaceReader.snapshot()) && !existing.isMiniaturized {
                focus(existing)
                return
            }
            // The window is on another desktop: close it and reopen it here; all content state lives in Store, so nothing is lost.
            closeWindow(wid)
        }
        openWindow(for: wid, on: space, activate: true)
    }

    private func openWindow(for wid: UUID, on space: SpaceInfo?, activate: Bool) {
        guard Store.shared.workspace(wid) != nil else { return }
        let controller = WorkspaceWindowController(workspaceID: wid)
        guard let window = controller.window else { return }
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.delegate = self
        // Keep the default managed behavior: the window belongs to the desktop that created it.
        window.collectionBehavior = [.managed, .participatesInCycle]
        place(window, workspaceID: wid, space: space)

        windows[wid] = window
        controllers[wid] = controller

        if activate {
            if NSApp.isHidden { NSApp.unhide(nil) }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            controller.content.focusFileView()
        } else {
            // Don't steal focus when auto-restoring.
            window.orderFrontRegardless()
        }
    }

    private func place(_ window: NSWindow, workspaceID: UUID, space: SpaceInfo?) {
        let screen = space.flatMap { SpaceReader.screen(forDisplayUUID: $0.key.displayUUID) }
            ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }
        if let saved = UserDefaults.standard.string(forKey: frameKey(workspaceID)) {
            let frame = NSRectFromString(saved)
            if frame.width > 100, frame.height > 100, visible.intersects(frame) {
                window.setFrame(frame, display: false)
                return
            }
            window.setContentSize(frame.size.width > 100 ? frame.size : NSSize(width: 920, height: 580))
        }
        let size = window.frame.size
        window.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2))
    }

    private func focus(_ window: NSWindow) {
        if NSApp.isHidden { NSApp.unhide(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func closeWindow(_ wid: UUID) {
        guard let window = windows[wid] else { return }
        closingProgrammatically = true
        window.close()
        closingProgrammatically = false
        windows[wid] = nil
        controllers[wid] = nil
    }

    func refreshTitles() {
        let snapshot = SpaceReader.snapshot()
        for wid in Array(windows.keys) {
            if Store.shared.workspace(wid) != nil {
                controllers[wid]?.refreshSubtitle(in: snapshot)
            } else {
                closeWindow(wid)
            }
        }
    }

    /// "Display · desktop N" can change when desktops are rearranged (Mission Control) or displays are connected/disconnected,
    /// but neither has a dedicated notification: on every desktop switch or display change, compare against the current snapshot and refresh only if it changed.
    private func refreshSpaceLabels(_ snapshot: SpaceSnapshot?) {
        for controller in controllers.values { controller.refreshSpaceLabel(in: snapshot) }
    }

    @objc private func screenParametersDidChange() {
        // After connecting a display, the desktop list takes a moment to update
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.refreshSpaceLabels(SpaceReader.snapshot())
        }
    }

    private func frameKey(_ wid: UUID) -> String { "frame.\(wid.uuidString)" }

    private func workspaceID(of window: NSWindow) -> UUID? {
        windows.first { $0.value === window }?.key
    }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === picker {
            picker = nil
            if !closingProgrammatically, let id = SpaceReader.snapshot()?.current.id { dismissedSpaceIDs.insert(id) }
            return
        }
        guard let wid = workspaceID(of: window) else { return }
        // The full-screen size isn't the window size the user wants; don't save it
        if !window.styleMask.contains(.fullScreen) {
            UserDefaults.standard.set(NSStringFromRect(window.frame), forKey: frameKey(wid))
        }
        if !closingProgrammatically {
            // Closed by the user: don't auto-reopen on this desktop during this run; ⌥Space brings it back.
            if let snap = SpaceReader.snapshot(), Self.isOnCurrentSpace(window, snap) { dismissedSpaceIDs.insert(snap.current.id) }
            windows[wid] = nil
            controllers[wid] = nil
        }
    }

    func windowDidMove(_ notification: Notification) { saveFrame(notification) }
    func windowDidResize(_ notification: Notification) {
        // Called on every frame of a live resize; save once the mouse is released (windowDidEndLiveResize)
        guard (notification.object as? NSWindow)?.inLiveResize != true else { return }
        saveFrame(notification)
    }
    func windowDidEndLiveResize(_ notification: Notification) { saveFrame(notification) }

    private func saveFrame(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, let wid = workspaceID(of: window),
              !window.styleMask.contains(.fullScreen) else { return }
        UserDefaults.standard.set(NSStringFromRect(window.frame), forKey: frameKey(wid))
    }

    // MARK: - Desktop picker

    private func showPicker(for space: SpaceInfo?, snapshot: SpaceSnapshot?) {
        closePicker()
        let store = Store.shared
        let options: [SpacePickerView.Option] = store.state.workspaces
            .map { ws -> (SpacePickerView.Option, Bool) in
                let folders = ws.tabs.isEmpty ? L("沒有資料夾") : ws.tabs.map(\.title).joined(separator: L("、"))
                if let b = store.binding(for: ws.id) {
                    let label = SpaceReader.label(for: b.key, in: snapshot)
                    return (.init(id: ws.id, name: ws.name, folders: folders, note: L("目前在%@，選了會移到這裡", label)), true)
                }
                return (.init(id: ws.id, name: ws.name, folders: folders, note: nil), false)
            }
            .sorted { !$0.1 && $1.1 }
            .map(\.0)

        let canRemember = space != nil
        let label = space.map { SpaceReader.label(for: $0.key, in: snapshot) } ?? ""
        let view = SpacePickerView(
            spaceLabel: label,
            options: options,
            canRemember: canRemember,
            onPick: { [weak self] wid in self?.useWorkspaceHere(wid) },
            onNew: { [weak self] in
                guard let input = Prompt.newWorkspace(message: L("預設會帶入預設資料夾，之後可以再加。")) else { return }
                let ws = Store.shared.addWorkspace(named: input.name, colorHex: input.colorHex)
                self?.useWorkspaceHere(ws.id)
            },
            onIgnore: { [weak self] in
                if let space {
                    // "No workspace" can also be chosen when the picker was opened via hotkey on a bound desktop: then also remove the binding and close the workspace here,
                    // otherwise the binding is checked before "no workspace" and the workspace would reopen on its own next time
                    let bound = snapshot.flatMap { Store.shared.resolveWorkspace(for: space, in: $0, refresh: false) }
                    Store.shared.ignore(space, in: snapshot)
                    if let bound, let self, self.workspaceIDsOnActiveSpace().contains(bound) { self.closeWindow(bound) }
                }
                self?.closePicker()
            },
            onSnooze: { [weak self] in
                // Don't auto-show the picker on this desktop during this run; the hotkey (or ⌥Space) can bring it back.
                if let space { self?.dismissedSpaceIDs.insert(space.id) }
                self?.closePicker()
            },
            reopenShortcut: PickerShortcut.shared.combo?.display,
            onManage: {
                ManagerWindowController.shared.show()
            }
        )

        let panel = SpacePickerPanel.make(view)
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.managed]
        panel.delegate = self
        let screen = space.flatMap { SpaceReader.screen(forDisplayUUID: $0.key.displayUUID) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            let size = panel.frame.size
            panel.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2 + 80))
        }
        picker = panel
        panel.orderFrontRegardless()
    }

    private func closePicker() {
        guard let picker else { return }
        closingProgrammatically = true
        picker.close()
        closingProgrammatically = false
        self.picker = nil
    }

    /// Close the desktop picker when moving to another desktop. With multiple displays and "Displays have separate Spaces", a picker on another display also has isOnActiveSpace true,
    /// so use isOnCurrentSpace; otherwise that picker never closes and the new desktop on this display never gets the picker.
    private func closePickerIfOnOtherSpace(_ snapshot: SpaceSnapshot) {
        if let picker, !Self.isOnCurrentSpace(picker, snapshot) { closePicker() }
    }
}
