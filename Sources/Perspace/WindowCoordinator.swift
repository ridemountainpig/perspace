import AppKit
import Quartz
import SwiftUI

/// Manages "one workspace window per desktop". A workspace can be open on several desktops: one window per desktop,
/// each browsing with its own view (see SpaceBinding.viewID).
///
/// Key idea: windows are never moved. macOS places a new window on the current desktop,
/// so we wait until the user first switches to a desktop and only then create the workspace window bound to it (lazy restore).
extension Store {
    /// Every desktop the workspace is on, e.g. "LG HDR 4K · 桌面 2、PHL 221V8 · 桌面 1"; nil if none
    func bindingLabels(for workspaceID: UUID) -> String? {
        let bound = bindings(for: workspaceID)
        guard !bound.isEmpty else { return nil }
        let snapshot = SpaceReader.snapshotForLabels()
        return bound.map { SpaceReader.label(for: $0.key, in: snapshot) }.joined(separator: L(", "))
    }
}

final class WindowCoordinator: NSObject, NSWindowDelegate, ObservableObject {
    static let shared = WindowCoordinator()

    /// One workspace window: the workspace, and the view it browses with (nil: the workspace itself)
    struct Slot: Hashable {
        var workspaceID: UUID
        var viewID: UUID?
    }

    private(set) var windows: [Slot: NSWindow] = [:] {
        didSet {
            let ids = Set(windows.keys.map(\.workspaceID))
            if ids != openIDs { openIDs = ids }
            let views = Set(windows.keys.compactMap(\.viewID))
            if views != Store.shared.openViewIDs {
                Store.shared.openViewIDs = views
                // Deferred: windows also changes inside Store updates (refreshTitles), which mustn't start another update
                DispatchQueue.main.async { Store.shared.pruneUnusedViews() }
            }
        }
    }
    /// Workspaces that currently have an open window (drives the "open" green dot in the manager window)
    @Published private(set) var openIDs: Set<UUID> = []
    private var controllers: [Slot: WorkspaceWindowController] = [:]
    /// Windows put away with the hotkey. Only that one window goes away, not the whole app: with workspaces on two displays,
    /// hiding the app would hide both, and bringing it back would bring back both.
    private var hiddenSlots: Set<Slot> = []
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

    func slotsOnActiveSpace(_ snapshot: SpaceSnapshot? = SpaceReader.snapshot()) -> [Slot] {
        windows.compactMap { slot, window in
            window.isVisible && Self.isOnCurrentSpace(window, snapshot) && !window.isMiniaturized ? slot : nil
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

    func isOpen(_ workspaceID: UUID) -> Bool { openIDs.contains(workspaceID) }

    /// Where a workspace assigned to another desktop waits to open (e.g. "LG HDR 4K · Desktop 2"): goTo can't take you there
    /// while its window doesn't exist yet. nil when it's open or not assigned.
    func closedLocation(of workspaceID: UUID) -> String? {
        guard !isOpen(workspaceID), let binding = Store.shared.binding(for: workspaceID) else { return nil }
        return SpaceReader.label(for: binding.key, in: SpaceReader.snapshotForLabels())
    }

    private func slot(for binding: SpaceBinding) -> Slot { Slot(workspaceID: binding.workspaceID, viewID: binding.viewID) }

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
        closeQuickLookIfOnOtherSpace(snapshot)
        let space = snapshot.current
        guard !space.isFullscreen else { return }

        // A picker left open on the desktop we came from would otherwise stay behind there (also when this desktop already has a workspace)
        closePickerIfOnOtherSpace(snapshot)
        // Back on a desktop whose window was put away with the hotkey: show it again, like unhiding the app used to
        // (only when workspaces open by themselves; otherwise it stays away until called up)
        if Store.shared.state.autoOpenWorkspaces,
           let binding = Store.shared.resolveBinding(for: space, in: snapshot, refresh: false),
           case let slot = slot(for: binding), hiddenSlots.contains(slot), let window = windows[slot] {
            hiddenSlots.remove(slot)
            window.orderFrontRegardless()
        }
        let here = slotsOnActiveSpace(snapshot)
        adoptKeyWindow(from: here)
        if here.count == 1, let slot = here.first {
            // The user may have dragged the window to another desktop in Mission Control: update the binding to follow it.
            // Only a window that still has a binding follows; one the user unbound stays unbound while its window is open.
            let store = Store.shared
            if store.bindings(for: slot.workspaceID).contains(where: { $0.viewID == slot.viewID }),
               store.resolveBinding(for: space, in: snapshot).map(self.slot(for:)) != slot {
                store.moveBinding(of: slot.workspaceID, view: slot.viewID, to: space, in: snapshot)
                refreshTitles()
            }
            return
        }
        if !here.isEmpty { return }

        // None of our windows is on this desktop.
        if picker != nil { return } // the picker is already showing on this desktop
        if dismissedSpaceIDs.contains(space.id) { return }

        if let binding = Store.shared.resolveBinding(for: space, in: snapshot) {
            // If the window already exists (e.g. minimized to the Dock, full screen, or just dragged to another desktop in Mission Control), don't create another.
            // Don't close and reopen it here: that would destroy a full-screen window and pull back a window the user just dragged away.
            // Unless workspaces open by themselves, a bound desktop stays empty until the user calls its workspace up
            let slot = slot(for: binding)
            if windows[slot] == nil, Store.shared.state.autoOpenWorkspaces { openWindow(for: slot, on: space, activate: false) }
            return
        }
        guard Store.shared.state.askOnUnboundDesktop, !Store.shared.isIgnored(space, in: snapshot) else { return }
        showPicker(for: space, snapshot: snapshot)
    }

    /// The Quick Look panel shows on every desktop, so the preview of a file from another desktop's workspace would follow the user around.
    /// Close it when the workspace window it previews for isn't on this desktop (Space brings it back there).
    private func closeQuickLookIfOnOtherSpace(_ snapshot: SpaceSnapshot) {
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible else { return }
        let owner = (panel.currentController as? NSViewController)?.view.window
        if owner.map({ !Self.isOnCurrentSpace($0, snapshot) }) ?? true { panel.orderOut(nil) }
    }

    /// When switching back to a desktop, the app's main window may still be on the previous desktop. Then ⌘W, or clicking a window here
    /// (the click that activates the app), gets routed to that window, macOS jumps to its desktop, and the window here never closes.
    /// So make this desktop's workspace window the main window; it's only makeKey and doesn't steal focus from other apps.
    private func adoptKeyWindow(from here: [Slot]) {
        if let key = NSApp.keyWindow, key.isVisible, key.isOnActiveSpace { return }
        guard let window = frontmost(of: here) else { return }
        window.makeKey()
    }

    /// The topmost of these workspace windows
    private func frontmost(of slots: [Slot]) -> NSWindow? {
        let candidates = slots.compactMap { windows[$0] }
        let order = NSApp.orderedWindows
        return candidates.min { (order.firstIndex(of: $0) ?? .max) < (order.firstIndex(of: $1) ?? .max) }
    }

    /// ⌘W: close the window on the current desktop. If the main window is on another desktop, close this desktop's topmost
    /// workspace window instead, so macOS doesn't jump to the other desktop to close the window there.
    func closeFrontWindowOnActiveSpace() {
        if let key = NSApp.keyWindow, key.isVisible, key.isOnActiveSpace {
            key.performClose(nil)
        } else if let window = frontmost(of: slotsOnActiveSpace()) {
            window.performClose(nil)
        }
    }

    // MARK: - Showing manually (menu bar, hotkey)

    /// Hotkey: hide the current desktop's workspace if it's in front, otherwise bring it up (creating it or showing the picker if there is none).
    func toggleForActiveSpace() {
        if isPaused { onHotKeyWhilePaused?(); return }
        if NSApp.isHidden {
            // The app was hidden (⌘H): unhide it first so the window is visible.
            NSApp.unhide(nil)
        }
        if let slot = slotsOnActiveSpace().first, let window = windows[slot] {
            // Close whenever the workspace window is the frontmost window on screen, without needing focus first;
            // otherwise, right after clicking another app or the desktop, it would take two presses to close.
            if Self.isFrontmostOnScreen(window) {
                // Put away only this display's window, and hand the keyboard back to the app underneath
                hiddenSlots.insert(slot)
                window.orderOut(nil)
                if NSApp.isActive { NSApp.deactivate() }
            } else {
                focus(window)
            }
            return
        }
        showForActiveSpace()
    }

    /// Whether this window is the frontmost normal window on its display (no Screen Recording permission needed; only reads window numbers, layers and bounds).
    /// Windows on other displays are skipped: the app last clicked on a second display would otherwise count as "in front" and the first press wouldn't hide.
    private static func isFrontmostOnScreen(_ window: NSWindow) -> Bool {
        guard window.isVisible, !window.isMiniaturized else { return false }
        // CG window bounds are top-left based, measured from the top of the primary display
        let display = (window.screen ?? NSScreen.main).map { screen -> CGRect in
            let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
            return CGRect(x: screen.frame.minX, y: primaryHeight - screen.frame.maxY,
                          width: screen.frame.width, height: screen.frame.height)
        }
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else {
            return NSApp.isActive && window.isKeyWindow
        }
        let frontmost = list.first { info in
            let layer = info[kCGWindowLayer as String] as? Int ?? -1
            let alpha = info[kCGWindowAlpha as String] as? Double ?? 1
            let bounds = info[kCGWindowBounds as String] as? [String: Double] ?? [:]
            let width = bounds["Width"] ?? 0, height = bounds["Height"] ?? 0
            let center = CGPoint(x: (bounds["X"] ?? 0) + width / 2, y: (bounds["Y"] ?? 0) + height / 2)
            // Only normal window layer on this display; skip the menu bar, Dock, and transparent or tiny floating elements
            return layer == 0 && alpha > 0.05 && width > 80 && height > 80 && (display?.contains(center) ?? true)
        }
        guard let number = frontmost?[kCGWindowNumber as String] as? Int else { return false }
        return number == window.windowNumber
    }

    func showForActiveSpace() {
        if let slot = slotsOnActiveSpace().first, let window = windows[slot] {
            focus(window)
            return
        }
        guard let snapshot = SpaceReader.snapshot() else {
            showPicker(for: nil, snapshot: nil)
            return
        }
        let space = snapshot.current
        dismissedSpaceIDs.remove(space.id)
        if let binding = Store.shared.resolveBinding(for: space, in: snapshot) {
            openHere(slot(for: binding), space: space)
        } else {
            showPicker(for: space, snapshot: snapshot)
        }
    }

    /// Shows the current desktop's workspace and opens these folders in it (from Little Perspace). Returns false when there is none here.
    func openInWorkspaceHere(_ urls: [URL]) -> Bool {
        let snapshot = SpaceReader.snapshot()
        let space = snapshot.flatMap { $0.current.isFullscreen ? nil : $0.current }
        var target = slotsOnActiveSpace(snapshot).first
        if target == nil, let snapshot, let space {
            target = Store.shared.resolveBinding(for: space, in: snapshot).map(slot(for:))
        }
        guard let target else { return false }
        openHere(target, space: space)
        guard let controller = controllers[target] else { return false }
        controller.model.addTabs(urls)
        return true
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
        // A non-activating panel takes the keyboard without activating the app, which would raise the other display's workspace too
        picker?.makeKey()
    }

    /// Use the given workspace on the current desktop (and bind it to this desktop). If it's already open on other desktops,
    /// it stays there too: this desktop gets its own window of it.
    func useWorkspaceHere(_ wid: UUID) {
        closePicker()
        if let snapshot = SpaceReader.snapshot(), !snapshot.current.isFullscreen {
            // A window of this workspace already here keeps its view; a window elsewhere browsing the workspace itself keeps that
            let here = slotsOnActiveSpace(snapshot).first { $0.workspaceID == wid }
            let ownStateElsewhere = windows.keys.contains { $0.workspaceID == wid && $0.viewID == nil && $0 != here }
            let view = Store.shared.bind(wid, to: snapshot.current, in: snapshot,
                                         reusing: here?.viewID, ownStateInUse: ownStateElsewhere)
            let slot = Slot(workspaceID: wid, viewID: view)
            dismissedSpaceIDs.remove(snapshot.current.id)
            // Any other workspace window already on this desktop: close it to make way for the new one.
            for other in slotsOnActiveSpace(snapshot) where other != slot { closeWindow(other) }
            openHere(slot, space: snapshot.current)
        } else {
            // Desktop unknown: open the workspace's own window, or bring back any window it already has
            openHere(windows.keys.first { $0.workspaceID == wid } ?? Slot(workspaceID: wid), space: nil)
        }
        refreshTitles()
    }

    /// The workspace's window to go to: the one on this desktop, else any
    private func openSlot(of wid: UUID) -> Slot? {
        let open = windows.filter { $0.key.workspaceID == wid }
        guard open.count > 1 else { return open.first?.key }
        let snapshot = SpaceReader.snapshot()
        return (open.first { Self.isOnCurrentSpace($0.value, snapshot) } ?? open.first)?.key
    }

    /// The view that window browses with (nil: the workspace itself, or not open)
    func openView(of wid: UUID) -> UUID? { openSlot(of: wid)?.viewID }

    /// Goes to a workspace's window and shows one of its folders there. Returns false when it has no window, or the folder is gone.
    func goTo(_ wid: UUID, selecting tabID: UUID) -> Bool {
        guard let slot = openSlot(of: wid), let controller = controllers[slot],
              controller.model.tabs.contains(where: { $0.id == tabID }) else { return false }
        controller.chrome.selectTab(tabID, false)
        goTo(wid)
        return true
    }

    /// Go to a workspace's window (macOS switches to the desktop it's on). Open on several desktops: the one on this desktop, else the first.
    func goTo(_ wid: UUID) {
        if let window = openSlot(of: wid).flatMap({ windows[$0] }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            focus(window)
            return
        }
        let name = Store.shared.workspace(wid)?.name ?? ""
        if let binding = Store.shared.binding(for: wid) {
            let label = SpaceReader.label(for: binding.key, in: SpaceReader.snapshot())
            Prompt.info(L("“%@” is assigned to %@", name, label), message: L("Switch to that desktop and the workspace opens automatically."))
        } else if Prompt.confirm(L("“%@” isn't assigned to a desktop yet", name), message: L("Do you want to use it on the current desktop?"), ok: L("Use Here")) {
            useWorkspaceHere(wid)
        }
    }

    // MARK: - Windows

    private func openHere(_ slot: Slot, space: SpaceInfo?) {
        if let existing = windows[slot] {
            // Put away with the hotkey: it comes back on the current desktop
            if hiddenSlots.contains(slot) || (Self.isOnCurrentSpace(existing, SpaceReader.snapshot()) && !existing.isMiniaturized) {
                focus(existing)
                return
            }
            // The window is on another desktop: close it and reopen it here; all content state lives in Store, so nothing is lost.
            closeWindow(slot)
        }
        openWindow(for: slot, on: space, activate: true)
    }

    private func openWindow(for slot: Slot, on space: SpaceInfo?, activate: Bool) {
        let wid = slot.workspaceID
        guard Store.shared.workspace(wid) != nil else { return }
        let controller = WorkspaceWindowController(workspaceID: wid, viewID: slot.viewID)
        guard let window = controller.window else { return }
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.delegate = self
        // Keep the default managed behavior: the window belongs to the desktop that created it.
        window.collectionBehavior = [.managed, .participatesInCycle]
        place(window, slot: slot, space: space)

        windows[slot] = window
        controllers[slot] = controller

        if activate {
            Self.bringForward(window)
            controller.content.focusFileView()
        } else {
            // Don't steal focus when auto-restoring.
            window.orderFrontRegardless()
        }
    }

    private func place(_ window: NSWindow, slot: Slot, space: SpaceInfo?) {
        let screen = space.flatMap { SpaceReader.screen(forDisplayUUID: $0.key.displayUUID) }
            ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }
        // A further desktop's window starts at the size of the workspace's own window
        let defaults = UserDefaults.standard
        // Prefer the frame the window last had on this display
        let onDisplay = screen.flatMap(SpaceReader.displayUUID(of:)).flatMap { display in
            defaults.string(forKey: frameKey(slot, display: display))
                ?? defaults.string(forKey: frameKey(Slot(workspaceID: slot.workspaceID), display: display))
        }
        if let saved = onDisplay ?? defaults.string(forKey: frameKey(slot)) ?? defaults.string(forKey: frameKey(Slot(workspaceID: slot.workspaceID))) {
            let frame = NSRectFromString(saved)
            if frame.width > 100, frame.height > 100 {
                window.setFrame(Self.fitted(frame, in: visible), display: false)
                return
            }
            window.setContentSize(NSSize(width: 920, height: 580))
        }
        let size = window.frame.size
        let centered = NSRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2, width: size.width, height: size.height)
        window.setFrame(Self.fitted(centered, in: visible), display: false)
    }

    /// Fits a saved window frame on a display: never larger than the display's visible area, and moved just enough to lie
    /// inside it (a smaller screen would otherwise leave part of the window past its edge). A frame that doesn't touch
    /// the display at all (the display moved in the arrangement) keeps its size, centered on the display.
    static func fitted(_ frame: NSRect, in visible: NSRect) -> NSRect {
        let size = NSSize(width: min(frame.width, visible.width), height: min(frame.height, visible.height))
        guard visible.intersects(frame) else {
            return NSRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2, width: size.width, height: size.height)
        }
        let x = min(max(frame.minX, visible.minX), visible.maxX - size.width)
        let y = min(max(frame.minY, visible.minY), visible.maxY - size.height)
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }

    private func focus(_ window: NSWindow) {
        if let slot = slot(of: window) { hiddenSlots.remove(slot) }
        Self.bringForward(window)
    }

    /// Brings up just this window. Activating the app the usual way raises all its windows, so the workspace on the other display
    /// would jump in front of whatever is there too.
    private static func bringForward(_ window: NSWindow) {
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        window.makeKeyAndOrderFront(nil)
        NSRunningApplication.current.activate(options: [.activateIgnoringOtherApps])
        // Newer macOS may ignore "ignoring other apps" here; if that left the app inactive, activate the usual way
        DispatchQueue.main.async {
            if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        }
    }

    /// Closes the workspace's windows on every desktop
    func closeWindow(_ wid: UUID) {
        for slot in windows.keys where slot.workspaceID == wid { closeWindow(slot) }
    }

    private func closeWindow(_ slot: Slot) {
        guard let window = windows[slot] else { return }
        closingProgrammatically = true
        window.close()
        closingProgrammatically = false
        windows[slot] = nil
        controllers[slot] = nil
        hiddenSlots.remove(slot)
    }

    func refreshTitles() {
        let snapshot = SpaceReader.snapshot()
        for slot in Array(windows.keys) {
            // Put away with the hotkey but no desktop uses it any more: nothing would ever show it again (its content is all in Store)
            if hiddenSlots.contains(slot), !Store.shared.bindings(for: slot.workspaceID).contains(where: { $0.viewID == slot.viewID }) {
                closeWindow(slot)
            } else if Store.shared.workspace(slot.workspaceID) != nil {
                controllers[slot]?.refreshSubtitle(in: snapshot)
            } else {
                closeWindow(slot)
            }
        }
    }

    /// "Display · desktop N" can change when desktops are rearranged (Mission Control) or displays are connected/disconnected,
    /// but neither has a dedicated notification: on every desktop switch or display change, compare against the current snapshot and refresh only if it changed.
    private func refreshSpaceLabels(_ snapshot: SpaceSnapshot?) {
        for controller in controllers.values { controller.refreshSpaceLabel(in: snapshot) }
    }

    @objc private func screenParametersDidChange() {
        noteScreenChange()
        // After connecting a display, the desktop list takes a moment to update
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            self.refreshSpaceLabels(SpaceReader.snapshot())
            // Desktops of an unplugged display move to another one, and come back when it is plugged in again, often without
            // a desktop switch: check the current desktop again, so its workspace opens (or its binding follows) as on a switch
            self.scheduleSpaceCheck(after: 0)
            self.restoreFramesForCurrentScreens()
        }
        // macOS may still be moving windows back onto a display that was just plugged in: put them in place once more after that
        DispatchQueue.main.asyncAfter(deadline: .now() + (Self.screenSettleTime - 0.5)) { [weak self] in
            self?.restoreFramesForCurrentScreens()
        }
    }

    // MARK: - Window frames

    private func frameKey(_ slot: Slot) -> String { "frame.\((slot.viewID ?? slot.workspaceID).uuidString)" }
    /// The frame the user last gave the window on this display. Kept per display, so the size squeezed onto the laptop screen
    /// after unplugging a monitor doesn't replace the size it had on the monitor.
    private func frameKey(_ slot: Slot, display: String) -> String { "\(frameKey(slot)).\(display.uppercased())" }

    /// The displays connected now, and when that last changed
    private var screenSignature = WindowCoordinator.currentScreenSignature()
    private var lastScreenChange: CFAbsoluteTime = 0
    /// How long after a display change a moved or resized window is taken as macOS rearranging it, not the user
    private static let screenSettleTime: CFAbsoluteTime = 3

    private static func currentScreenSignature() -> [String] {
        NSScreen.screens.map { screen in
            (SpaceReader.displayUUID(of: screen) ?? "?") + "@" + NSStringFromRect(screen.frame)
        }
    }

    /// Notes a change in the connected displays. macOS may move windows before didChangeScreenParameters arrives,
    /// so saveFrame also checks the displays itself.
    private func noteScreenChange() {
        let signature = Self.currentScreenSignature()
        if signature != screenSignature {
            screenSignature = signature
            lastScreenChange = CFAbsoluteTimeGetCurrent()
        }
    }

    private var screensSettling: Bool {
        noteScreenChange()
        return CFAbsoluteTimeGetCurrent() - lastScreenChange < Self.screenSettleTime
    }

    private func saveFrame(of window: NSWindow) {
        guard let slot = slot(of: window), !window.styleMask.contains(.fullScreen), !screensSettling else { return }
        let frame = NSStringFromRect(window.frame)
        let defaults = UserDefaults.standard
        defaults.set(frame, forKey: frameKey(slot))
        if let display = window.screen.flatMap(SpaceReader.displayUUID(of:)) {
            defaults.set(frame, forKey: frameKey(slot, display: display))
        }
    }

    /// After displays change, put each window back at the frame the user gave it on the display it is on now (if any),
    /// instead of the size macOS squeezed it to while its display was unplugged
    private func restoreFramesForCurrentScreens() {
        let defaults = UserDefaults.standard
        for (slot, window) in windows where !window.styleMask.contains(.fullScreen) && !window.isMiniaturized {
            guard let screen = window.screen, let display = SpaceReader.displayUUID(of: screen),
                  let saved = defaults.string(forKey: frameKey(slot, display: display)) else { continue }
            let savedFrame = NSRectFromString(saved)
            guard savedFrame.width > 100, savedFrame.height > 100 else { continue }
            let frame = Self.fitted(savedFrame, in: screen.visibleFrame)
            guard frame != window.frame else { continue }
            window.setFrame(frame, display: true)
        }
    }

    private func slot(of window: NSWindow) -> Slot? {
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
        guard let slot = slot(of: window) else { return }
        // The full-screen size isn't the window size the user wants; don't save it
        saveFrame(of: window)
        if !closingProgrammatically {
            // Closed by the user: don't auto-reopen on this desktop during this run; ⌥Space brings it back.
            if let snap = SpaceReader.snapshot(), Self.isOnCurrentSpace(window, snap) { dismissedSpaceIDs.insert(snap.current.id) }
            windows[slot] = nil
            controllers[slot] = nil
            hiddenSlots.remove(slot)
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
        guard let window = notification.object as? NSWindow else { return }
        saveFrame(of: window)
    }

    // MARK: - Desktop picker

    private func showPicker(for space: SpaceInfo?, snapshot: SpaceSnapshot?) {
        closePicker()
        let store = Store.shared
        let options: [SpacePickerView.Option] = store.state.workspaces
            .map { ws -> SpacePickerView.Option in
                // Its own folders tell workspaces apart; the pinned favorites are the same in all of them
                let folders = ws.ownTabs.isEmpty ? L("Favorite folders only") : ws.ownTabs.map(\.title).joined(separator: L(", "))
                let elsewhere = store.bindings(for: ws.id).map { SpaceReader.label(for: $0.key, in: snapshot) }
                // Several desktops don't fit on one line: count them instead
                let note = elsewhere.count > 1 ? L("Also open on %d desktops", elsewhere.count) : elsewhere.first.map { L("Also open on %@", $0) }
                return .init(id: ws.id, name: ws.name, folders: folders, note: note)
            }

        let canRemember = space != nil
        let label = space.map { SpaceReader.label(for: $0.key, in: snapshot) } ?? ""
        let view = SpacePickerView(
            spaceLabel: label,
            options: options,
            canRemember: canRemember,
            onPick: { [weak self] wid in self?.useWorkspaceHere(wid) },
            onNew: { [weak self] in
                // After the button's click/⌘N is handled, not inside it; the picker steps aside while the form is up
                DispatchQueue.main.async {
                    let picker = self?.picker
                    picker?.orderOut(nil)
                    guard let input = Prompt.newWorkspace(message: L("Your favorite folders are pinned at the top. You can add this workspace's own folders later.")) else {
                        // Cancelled: back to the picker
                        if let picker, self?.picker === picker { picker.orderFrontRegardless(); picker.makeKey() }
                        return
                    }
                    let ws = Store.shared.addWorkspace(named: input.name, colorHex: input.colorHex)
                    Store.shared.updateWorkspace(ws.id) { $0.symbol = input.symbol }
                    self?.useWorkspaceHere(ws.id)
                }
            },
            onIgnore: { [weak self] in
                if let space {
                    // "No workspace" can also be chosen when the picker was opened via hotkey on a bound desktop: then also remove the binding and close the workspace here,
                    // otherwise the binding is checked before "no workspace" and the workspace would reopen on its own next time
                    let bound = snapshot.flatMap { Store.shared.resolveBinding(for: space, in: $0, refresh: false) }
                    Store.shared.ignore(space, in: snapshot)
                    if let bound, let self, case let slot = self.slot(for: bound), self.slotsOnActiveSpace().contains(slot) {
                        self.closeWindow(slot)
                    }
                }
                self?.closePicker()
            },
            onSnooze: { [weak self] in
                // Don't auto-show the picker on this desktop during this run; the picker hotkey (or the main one) can bring it back.
                if let space { self?.dismissedSpaceIDs.insert(space.id) }
                self?.closePicker()
            },
            reopenShortcut: GlobalShortcut.picker.combo?.display ?? GlobalShortcut.toggle.combo?.display,
            onManage: { [weak self] in
                // Close the picker first so it doesn't float over the manager window; treat it like "Not now" so it doesn't pop up again on its own.
                if let space { self?.dismissedSpaceIDs.insert(space.id) }
                self?.closePicker()
                ManagerWindowController.shared.show()
            }
        )

        let panel = SpacePickerPanel.make(view)
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.managed]
        panel.delegate = self
        let screen = space.flatMap { SpaceReader.screen(forDisplayUUID: $0.key.displayUUID) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            let size = panel.frame.size
            panel.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2 + 80))
        }
        picker = panel
        // Take the keyboard so ↑↓, Return, 1–9 and Esc work right away. It's a non-activating panel, so the app behind stays active
        // and gets the keyboard back when the picker closes.
        panel.orderFrontRegardless()
        panel.makeKey()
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
