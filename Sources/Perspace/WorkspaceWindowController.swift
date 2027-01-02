import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// State shared by the window chrome (sidebar and the file area's top bar)
final class ChromeState: ObservableObject {
    @Published var sidebarCollapsed = false
    @Published var theme: WorkspaceTheme
    /// The bound desktop, e.g. 「LG HDR 4K · 桌面 3」 ("LG HDR 4K · Desktop 3")
    @Published var spaceLabel = ""
    /// Each increment focuses the sidebar search field (⌘F)
    @Published var searchFocusToken = 0

    /// The currently active pane (the left pane when there's no split). Sidebar search and folder selection act on it.
    @Published var focusedModel: BrowserModel?
    /// The workspace button a sidebar folder is being dragged over: dropping moves the folder to that workspace
    @Published var tabDropWorkspaceID: UUID?
    /// The group title a sidebar folder is being dragged over: dropping puts the folder in that group
    @Published var tabDropGroupID: UUID?
    /// A sidebar folder is being dragged over the switcher's "…": the workspaces it hides are listed above it as drop targets
    @Published var tabDragOverflowOpen = false
    /// The list's tallest size: the window above the switcher (set when the list opens)
    var tabDragOverflowMaxHeight: CGFloat = .infinity
    /// The dragged folder is over the list's scroll arrow: -1 up, 1 down, 0 neither
    @Published var tabDragOverflowScroll = 0
    /// The sidebar folder whose icon picker is open (from its menu's 「更換圖示…」 ("Change Icon…"))
    @Published var iconPickerTabID: UUID?

    var toggleSidebar: () -> Void = {}
    /// Open a folder tab in split view: when leading is true, put it in the left pane
    var openSplit: (UUID, Bool) -> Void = { _, _ in }
    /// Close one pane of the split view
    var closePane: (BrowserModel.Pane) -> Void = { _ in }
    var focusPane: (BrowserModel.Pane) -> Void = { _ in }
    /// Select a folder from the sidebar or ⌘1…⌘9 (switches to the other pane if it's already open there)
    var selectTab: (UUID, Bool) -> Void = { _, _ in }
    /// Move a folder to another workspace (folder id, workspace id)
    var moveTab: (UUID, UUID) -> Void = { _, _ in }
    /// Close every temporary folder of the workspace (the divider's 「清除」 ("Clear"))
    var clearTemporaryTabs: () -> Void = {}
    /// Save both panes' pending selections (before closing folders that may be on screen)
    var flushSelections: () -> Void = {}
    var showActionMenu: () -> Void = {}
    var focusFiles: () -> Void = {}
    var airDrop: () -> Void = {}
    var share: (NSView) -> Void = { _ in }
    /// Files are being dragged over a file area: called on every move
    var fileDragOver: () -> Void = {}
    /// Set only in the Little Perspace window, which has no sidebar and belongs to no workspace
    var little: LittlePerspaceActions?

    init(theme: WorkspaceTheme) {
        self.theme = theme
    }
}

/// One workspace window: the whole window is a frame in the workspace's accent color, the sidebar is on the left, and the file area on the right is an inset rounded card.
/// No native toolbar; navigation, path, and view options all live in the card's top bar.
final class WorkspaceWindowController: NSWindowController, NSMenuItemValidation {
    /// Left pane (the only pane when there's no split)
    let primaryModel: BrowserModel
    let primaryContent: FileContentViewController
    /// Right pane of the split view
    private(set) var secondaryModel: BrowserModel?
    private(set) var secondaryContent: FileContentViewController?
    private(set) var focusedPane: BrowserModel.Pane = .primary
    let chrome: ChromeState
    /// The currently active pane; menus and shortcuts act on it
    var model: BrowserModel { focusedPane == .secondary ? secondaryModel ?? primaryModel : primaryModel }
    var content: FileContentViewController { focusedPane == .secondary ? secondaryContent ?? primaryContent : primaryContent }
    private var secondaryCancellable: AnyCancellable?
    private var splitSubscription: AnyCancellable?
    private var mouseMonitor: Any?
    private var responderObservation: NSKeyValueObservation?
    /// Which pane to switch to once the split opens (deferred until layout is done)
    private var pendingFocus: BrowserModel.Pane?
    /// Minimum width of each pane in split view
    private static let paneMinWidth: CGFloat = 300
    private let split = WorkspaceSplitController()
    private let frameController: WorkspaceFrameViewController
    private var cancellable: AnyCancellable?
    private var chromeScheduled = false
    private var appliedTint: WorkspaceTheme?
    private var windowObservers: [NSObjectProtocol] = []

    /// Vertical center of the top bar (traffic lights, sidebar button, back button, path), measured from the window's top edge
    static let topRowCenter: CGFloat = 30
    /// Left edge of the first traffic light
    static let trafficLightLeading: CGFloat = 20

    init(workspaceID: UUID, viewID: UUID? = nil) {
        primaryModel = BrowserModel(workspaceID: workspaceID, viewID: viewID)
        chrome = ChromeState(theme: WorkspaceTheme.of(id: workspaceID))
        primaryContent = FileContentViewController(model: primaryModel, chrome: chrome)
        frameController = WorkspaceFrameViewController(split: split)
        let window = WorkspaceWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 580),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        super.init(window: window)

        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        // With higher background transparency, the desktop behind must show through
        window.isOpaque = false
        window.backgroundColor = .clear

        let sidebar = NSHostingController(rootView: WorkspaceSidebar(model: primaryModel, chrome: chrome))
        sidebar.sizingOptions = []
        // Use a plain split item rather than the system sidebar style: the background comes from the window frame's tint layer
        let sidebarItem = NSSplitViewItem(viewController: sidebar)
        sidebarItem.minimumThickness = 184
        sidebarItem.maximumThickness = 320
        sidebarItem.canCollapse = true
        sidebarItem.holdingPriority = NSLayoutConstraint.Priority(260)
        let contentItem = NSSplitViewItem(viewController: primaryContent)
        contentItem.minimumThickness = 380
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(contentItem)
        split.splitView.autosaveName = "Perspace.split.\(workspaceID.uuidString)"
        split.onPaneDividerDragged = { [weak self] in self?.paneDividerMoved() }
        split.onPaneDividerDoubleClicked = { [weak self] in
            self?.splitRatio = 0.5
            self?.applySplitRatio()
        }
        split.onCollapseChange = { [weak self] collapsed in
            DispatchQueue.main.async {
                guard let self, self.chrome.sidebarCollapsed != collapsed else { return }
                self.chrome.sidebarCollapsed = collapsed
            }
        }

        window.contentViewController = frameController
        window.setContentSize(NSSize(width: 920, height: 580))
        window.minSize = NSSize(width: 600, height: 340)

        chrome.toggleSidebar = { [weak self] in self?.split.toggleSidebar(nil) }
        chrome.showActionMenu = { [weak self] in self?.showActionMenu() }
        chrome.focusFiles = { [weak self] in self?.content.focusFileView() }
        chrome.airDrop = { [weak self] in self?.content.airDropSelection() }
        chrome.share = { [weak self] in self?.content.shareSelection(from: $0) }
        let shelfView = frameController.shelfView
        shelfView.target = { [weak self] in self?.model }
        shelfView.returnFocus = { [weak self] in self?.content.focusFileView() }
        chrome.fileDragOver = { [weak shelfView] in shelfView?.fileDragOver() }
        frameController.shelfPane = { [weak self] in self.map { $0.secondaryContent ?? $0.primaryContent } }

        cancellable = primaryModel.objectWillChange.sink { [weak self] _ in self?.scheduleChrome() }
        refreshSubtitle()
        window.initialFirstResponder = content.activeView

        // By default the traffic lights sit at the window's top-left corner, over the card's rounded corner; move them down and right onto the top bar's row.
        // The system puts them back on resize and when leaving full screen, so re-layout at all those points.
        frameController.onLayout = { [weak self] in self?.layoutTrafficLights() }
        let center = NotificationCenter.default
        for name in [NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification,
                     NSWindow.didExitFullScreenNotification, NSWindow.didBecomeKeyNotification,
                     NSWindow.didChangeScreenNotification] {
            if name == NSWindow.didEndLiveResizeNotification {
                windowObservers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    self?.applySplitRatio()
                })
            }
            windowObservers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                self?.layoutTrafficLights()
            })
        }
        // On another desktop, minimized, hidden or completely covered: the panes stop watching their folders until the window shows again
        windowObservers.append(center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
            self?.occlusionChanged()
        })
        layoutTrafficLights()
        setUpPanes(window: window, workspaceID: workspaceID)
    }

    private var pendingSuspend: DispatchWorkItem?

    /// Showing again resumes right away. Going out of sight waits a moment first, so flicking past a desktop or a window
    /// passing in front doesn't close the watchers only to reopen them and read the folder again.
    private func occlusionChanged() {
        guard let window else { return }
        pendingSuspend?.cancel()
        pendingSuspend = nil
        if window.occlusionState.contains(.visible) {
            setPanesSuspended(false)
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, let window = self.window, !window.occlusionState.contains(.visible) else { return }
            self.setPanesSuspended(true)
        }
        pendingSuspend = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    private func setPanesSuspended(_ suspended: Bool) {
        primaryModel.setSuspended(suspended)
        secondaryModel?.setSuspended(suspended)
    }

    deinit {
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        pendingSuspend?.cancel()
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
    }

    // MARK: - Split view

    private struct SplitIDs: Equatable {
        let active: UUID?
        let split: UUID?
        let tabs: [UUID]
    }

    private func setUpPanes(window: NSWindow, workspaceID: UUID) {
        chrome.focusedModel = primaryModel
        chrome.openSplit = { [weak self] id, leading in self?.openSplit(tabID: id, leading: leading) }
        chrome.closePane = { [weak self] in self?.closePane($0) }
        chrome.focusPane = { [weak self] in self?.focus($0, makeFirstResponder: true) }
        chrome.selectTab = { [weak self] id, reset in self?.selectTabFromUI(id, resetIfActive: reset) }
        chrome.moveTab = { [weak self] id, workspaceID in self?.moveTab(id, toWorkspace: workspaceID) }
        chrome.flushSelections = { [weak self] in
            self?.primaryModel.flushSelectionSave()
            self?.secondaryModel?.flushSelectionSave()
        }
        chrome.clearTemporaryTabs = { [weak self] in
            // The right pane's folder may be closed too: save a selection it hasn't saved yet first
            self?.secondaryModel?.flushSelectionSave()
            self?.primaryModel.closeTemporaryTabs()
        }

        // Store's $state fires before the value changes, so read the new value on the next run loop pass
        splitSubscription = Store.shared.$state
            .map { [viewID = primaryModel.viewID] state in state.workspace(workspaceID, view: viewID)
                .map { SplitIDs(active: $0.activeTabID, split: $0.splitTabID, tabs: $0.tabs.map(\.id)) } }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncSplit() }
        syncSplit()

        // Clicking a pane makes it active. Handle this before the event is dispatched so top-bar buttons act on the clicked pane.
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            self?.focusPane(at: event)
            return event
        }
        // Also switch when focus moves to the other pane via keyboard (e.g. Tab)
        responderObservation = window.observe(\.firstResponder, options: [.new]) { [weak self] window, _ in
            DispatchQueue.main.async {
                guard let self, let view = window.firstResponder as? NSView else { return }
                if let c = self.secondaryContent, view.isDescendant(of: c.view) {
                    self.focus(.secondary, makeFirstResponder: false)
                } else if view.isDescendant(of: self.primaryContent.view) {
                    self.focus(.primary, makeFirstResponder: false)
                }
            }
        }
    }

    /// Create or tear down the right pane according to splitTabID in Store, and have each pane load its own folder
    private func syncSplit() {
        guard let ws = primaryModel.workspace else { return }
        let primaryID = primaryModel.activeTab?.id
        var wanted = ws.splitTabID
        if let id = wanted, id == primaryID || !ws.tabs.contains(where: { $0.id == id }) {
            // Invalid split (same as the left pane, or folder already removed): clear it
            wanted = nil
            let wid = primaryModel.workspaceID, view = primaryModel.viewID
            DispatchQueue.main.async {
                Store.shared.updateWorkspace(wid, view: view) { ws in
                    if let s = ws.splitTabID, s == ws.activeTabID || !ws.tabs.contains(where: { $0.id == s }) { ws.splitTabID = nil }
                }
            }
        }
        if wanted != nil, secondaryModel == nil {
            openSecondaryPane()
        } else if wanted == nil, secondaryModel != nil {
            closeSecondaryPane()
        }
        primaryModel.reloadIfTabChanged()
        secondaryModel?.reloadIfTabChanged()
        if let pane = pendingFocus {
            pendingFocus = nil
            focus(pane, makeFirstResponder: false, force: true)
            // The new pane can only become first responder after layout is done
            DispatchQueue.main.async { [weak self] in self?.focus(pane, makeFirstResponder: true, force: true) }
        } else {
            updatePaneHighlights()
        }
        updateChrome()
    }

    private func openSecondaryPane() {
        let m = BrowserModel(workspaceID: primaryModel.workspaceID, viewID: primaryModel.viewID, pane: .secondary)
        let c = FileContentViewController(model: m, chrome: chrome)
        m.setSuspended(primaryModel.isSuspended)
        secondaryModel = m
        secondaryContent = c
        secondaryCancellable = m.objectWillChange.sink { [weak self] _ in self?.scheduleChrome() }
        split.splitViewItems[1].minimumThickness = Self.paneMinWidth
        let item = NSSplitViewItem(viewController: c)
        item.minimumThickness = Self.paneMinWidth
        split.addSplitViewItem(item)
        primaryContent.setCardInsets(leading: FileContentViewController.cardInsetValue, trailing: FileContentViewController.splitGapInset)
        c.setCardInsets(leading: FileContentViewController.splitGapInset, trailing: FileContentViewController.cardInsetValue)
        c.setTransparency(chrome.theme.transparency)
        frameController.dockShelf()
        widenForSplitIfNeeded()
        DispatchQueue.main.async { [weak self] in self?.applySplitRatio() }
    }

    private func closeSecondaryPane() {
        let hadFocus = secondaryContent.map { c in (window?.firstResponder as? NSView)?.isDescendant(of: c.view) ?? false } ?? false
        if let c = secondaryContent, let item = split.splitViewItem(for: c) { split.removeSplitViewItem(item) }
        secondaryModel?.markShownFolderUsed() // It never reloads again, so it wouldn't record leaving its folder
        secondaryModel = nil
        secondaryContent = nil
        secondaryCancellable = nil
        split.splitViewItems[1].minimumThickness = 380
        primaryContent.setCardInsets(leading: FileContentViewController.cardInsetValue, trailing: FileContentViewController.cardInsetValue)
        frameController.dockShelf()
        focusedPane = .primary
        chrome.focusedModel = primaryModel
        if hadFocus { window?.makeFirstResponder(primaryContent.activeView) }
    }

    /// Fraction of the total width taken by the left pane (stored per workspace; drag the middle divider to adjust, double-click to reset to half)
    private var splitRatioKey: String { "splitRatio.\(primaryModel.workspaceID.uuidString)" }
    private var splitRatio: CGFloat {
        get {
            let saved = UserDefaults.standard.double(forKey: splitRatioKey)
            return saved > 0.1 && saved < 0.9 ? saved : 0.5
        }
        set { UserDefaults.standard.set(Double(newValue), forKey: splitRatioKey) }
    }
    private var applyingRatio = false

    /// Position the divider between the panes according to the remembered fraction
    private func applySplitRatio() {
        guard split.splitViewItems.count == 3 else { return }
        let sv = split.splitView
        sv.layoutSubtreeIfNeeded()
        let start = split.splitViewItems[0].isCollapsed ? 0 : sv.arrangedSubviews[0].frame.maxX + sv.dividerThickness
        let available = sv.bounds.width - start - sv.dividerThickness
        applyingRatio = true
        sv.setPosition(start + available * splitRatio, ofDividerAt: 1)
        applyingRatio = false
    }

    /// The user dragged the divider between the panes: remember the new fraction
    private func paneDividerMoved() {
        // Layout changes while opening a split also post this notification; only record while the user is actually dragging this divider
        guard !applyingRatio, split.splitViewItems.count == 3,
              (split.splitView as? ClearDividerSplitView)?.trackingDivider == 1 else { return }
        let left = split.splitView.arrangedSubviews[1].frame.width
        let right = split.splitView.arrangedSubviews[2].frame.width
        guard left + right > 0 else { return }
        splitRatio = left / (left + right)
    }

    /// If the window is too narrow for two panes, widen it to the right (or to the left if there's no room)
    private func widenForSplitIfNeeded() {
        guard let window, let visible = window.screen?.visibleFrame else { return }
        let sidebarWidth = split.splitViewItems[0].isCollapsed ? 0 : split.splitView.arrangedSubviews[0].frame.width
        let needed = sidebarWidth + Self.paneMinWidth * 2 + 120
        var frame = window.frame
        guard frame.width < needed else { return }
        frame.size.width = min(needed, visible.width)
        if frame.maxX > visible.maxX { frame.origin.x = max(visible.minX, visible.maxX - frame.width) }
        window.setFrame(frame, display: true, animate: true)
    }

    private func openSplit(tabID: UUID, leading: Bool) {
        guard let current = primaryModel.activeTab?.id, current != tabID else { return }
        let wid = primaryModel.workspaceID
        let splitOpen = secondaryModel != nil
        Store.shared.updateWorkspace(wid, view: primaryModel.viewID) { ws in
            if splitOpen {
                // Already split: replace that pane's folder
                if leading { ws.activeTabID = tabID } else { ws.splitTabID = tabID }
            } else if leading {
                ws.splitTabID = current
                ws.activeTabID = tabID
            } else {
                ws.splitTabID = tabID
            }
        }
        pendingFocus = leading ? .primary : .secondary
    }

    private func closePane(_ pane: BrowserModel.Pane) {
        Store.shared.updateWorkspace(primaryModel.workspaceID, view: primaryModel.viewID) { ws in
            guard let s = ws.splitTabID else { return }
            if pane == .primary { ws.activeTabID = s }
            ws.splitTabID = nil
        }
        pendingFocus = .primary
    }

    private func focus(_ pane: BrowserModel.Pane, makeFirstResponder: Bool, force: Bool = false) {
        let target: BrowserModel.Pane = secondaryModel == nil ? .primary : pane
        if target != focusedPane || force {
            focusedPane = target
            if chrome.focusedModel !== model { chrome.focusedModel = model }
            updatePaneHighlights()
            updateChrome()
        }
        if makeFirstResponder { window?.makeFirstResponder(content.activeView) }
    }

    private func focusPane(at event: NSEvent) {
        guard event.window === window, secondaryContent != nil else { return }
        let point = event.locationInWindow
        // The shelf lies over the second pane but acts on the active one
        if frameController.shelfView.covers(point) { return }
        func contains(_ c: FileContentViewController) -> Bool {
            c.view.bounds.contains(c.view.convert(point, from: nil))
        }
        if let c = secondaryContent, contains(c) {
            focus(.secondary, makeFirstResponder: false)
        } else if contains(primaryContent) {
            focus(.primary, makeFirstResponder: false)
        }
    }

    /// In split view, the active pane's card gets an accent-colored outline
    private func updatePaneHighlights() {
        let splitOpen = secondaryContent != nil
        let color = chrome.theme.nsColor
        primaryContent.setPaneFocused(splitOpen && focusedPane == .primary, color: color)
        secondaryContent?.setPaneFocused(focusedPane == .secondary, color: color)
    }

    private func selectTabFromUI(_ id: UUID, resetIfActive: Bool) {
        let m = model
        if id == m.otherPaneTabID {
            focus(m.pane == .primary ? .secondary : .primary, makeFirstResponder: true)
        } else if id == m.activeTab?.id {
            if resetIfActive, let tab = m.activeTab, tab.currentPath != tab.rootPath { m.resetTab(id) }
        } else {
            m.selectTab(id)
        }
    }

    // MARK: Dragging sidebar folders (SidebarRowHandle tracks the mouse; this decides what happens on release)

    private enum TabDragTarget: Equatable {
        case pane(BrowserModel.Pane, PaneDropZone)
        /// Reorder in the sidebar (and join the group of the row it's dropped next to)
        case reorder(ReorderTarget)
        /// Onto a group's title row: put the folder in that group
        case group(UUID)
        /// Onto another workspace's button at the bottom of the sidebar: move the folder there
        case workspace(UUID)
    }
    private var tabDragTarget: TabDragTarget?
    private lazy var insertionLine: NSView = {
        let v = PassthroughView()
        v.wantsLayer = true
        v.layer?.cornerRadius = 1
        return v
    }()

    /// point: window coordinates
    func tabDragMoved(_ id: UUID, at point: NSPoint) {
        var target: TabDragTarget?
        var panes: [(FileContentViewController, BrowserModel.Pane)] = [(primaryContent, .primary)]
        if let c = secondaryContent { panes.append((c, .secondary)) }
        for (c, pane) in panes {
            let local = c.view.convert(point, from: nil)
            if c.view.bounds.contains(local), c.view.bounds.width > 0,
               let zone = dropZone(for: pane, tabID: id, fraction: local.x / c.view.bounds.width) {
                target = .pane(pane, zone)
            }
        }
        let movable = primaryModel.tabs.first(where: { $0.id == id })?.pinned == false
        let overOverflow = movable && WorkspaceDropAnchorView.overflowContains(point, in: window)
        if chrome.tabDragOverflowOpen != overOverflow {
            // Room above the switcher row (40pt) and below the title bar area
            if overOverflow, let height = window?.contentView?.bounds.height { chrome.tabDragOverflowMaxHeight = height - 40 - 52 }
            chrome.tabDragOverflowOpen = overOverflow
        }
        let scroll = overOverflow ? WorkspaceDropAnchorView.scrollStep(at: point, in: window) : 0
        if chrome.tabDragOverflowScroll != scroll { chrome.tabDragOverflowScroll = scroll }
        if target == nil, let workspaceID = workspaceDropTarget(for: id, at: point) { target = .workspace(workspaceID) }
        if target == nil, !overOverflow, let group = groupDropTarget(for: id, at: point) { target = .group(group) }
        // The overflow list covers the bottom of the folder list: don't reorder the rows underneath it
        if target == nil, !overOverflow, let reorder = reorderTarget(for: id, at: point) { target = .reorder(reorder) }
        guard target != tabDragTarget else { return }
        tabDragTarget = target
        if case .workspace(let workspaceID) = target { chrome.tabDropWorkspaceID = workspaceID } else { chrome.tabDropWorkspaceID = nil }
        if case .group(let group) = target { chrome.tabDropGroupID = group } else { chrome.tabDropGroupID = nil }
        for (c, pane) in panes {
            if case .pane(pane, let zone) = target { c.showDropZone(zone) } else { c.showDropZone(nil) }
        }
        if case .reorder(let reorder) = target { showInsertionLine(at: reorder) } else { insertionLine.removeFromSuperview() }
    }

    func tabDragEnded(_ id: UUID, at point: NSPoint) {
        tabDragMoved(id, at: point)
        let target = tabDragTarget
        tabDragCancelled()
        switch target {
        case .pane(let pane, let zone): performDrop(on: pane, tabID: id, zone: zone)
        case .reorder(let reorder): moveSlot(containing: id, to: reorder)
        case .group(let group): primaryModel.setGroup(id, group)
        case .workspace(let workspaceID): moveTab(id, toWorkspace: workspaceID)
        case nil: break
        }
    }

    func tabDragCancelled() {
        tabDragTarget = nil
        chrome.tabDropWorkspaceID = nil
        chrome.tabDropGroupID = nil
        chrome.tabDragOverflowOpen = false
        chrome.tabDragOverflowScroll = 0
        primaryContent.showDropZone(nil)
        secondaryContent?.showDropZone(nil)
        insertionLine.removeFromSuperview()
    }

    /// The folder may be open in the right pane, whose selection waits to be saved by that pane's model: save it first
    private func moveTab(_ id: UUID, toWorkspace workspaceID: UUID) {
        secondaryModel?.flushSelectionSave()
        primaryModel.moveTab(id, toWorkspace: workspaceID)
    }

    /// Cursor over another workspace's button at the bottom of the sidebar, dragging one of this workspace's own folders
    private func workspaceDropTarget(for id: UUID, at point: NSPoint) -> UUID? {
        guard primaryModel.tabs.first(where: { $0.id == id })?.pinned == false else { return nil }
        return WorkspaceDropAnchorView.anchors(in: window).first {
            $0.workspaceID != primaryModel.workspaceID && $0.convert($0.bounds, to: nil).contains(point)
        }?.workspaceID
    }

    /// The sidebar's folder rows as shown (see BrowserModel.sidebarSections): each slot with the group it's listed in
    /// (nil: none) and whether it's among the folders pinned in the workspace
    private struct SidebarLayout {
        var slots: [[FolderTab]] = []
        var group: [UUID?] = []
        var kept: [Bool] = []
    }

    private var sidebarLayout: SidebarLayout {
        let sections = BrowserModel.sidebarSections(primaryModel.tabs, groups: primaryModel.workspace?.groups ?? [],
                                                    primary: primaryModel.activeTab?.id,
                                                    secondary: primaryModel.workspace?.splitTabID)
        var layout = SidebarLayout()
        func add(_ slot: [FolderTab], _ group: UUID?, _ kept: Bool) {
            layout.slots.append(slot)
            layout.group.append(group)
            layout.kept.append(kept)
        }
        sections.kept.forEach { add($0, nil, true) }
        for g in sections.groups { g.slots.forEach { add($0, g.group.id, false) } }
        sections.loose.forEach { add($0, nil, false) }
        return layout
    }

    /// Dropping a dragged folder next to a sidebar row: before or after the row (slot) it's over. A temporary folder joins
    /// that row's group (or leaves its group, next to a folder in none); a pinned one stays among the pinned ones.
    private struct ReorderTarget: Equatable {
        var slot: Int
        var after: Bool
        var group: UUID?
        var index: Int { after ? slot + 1 : slot }
    }

    /// Cursor over a sidebar folder row (or a split's card): upper half drops before it, lower half after.
    /// nil when nothing would change, or the drop would cross between pinned and temporary folders
    /// (pinning is done from the menu, so the line never shows where the folder can't go).
    private func reorderTarget(for id: UUID, at point: NSPoint) -> ReorderTarget? {
        let layout = sidebarLayout
        guard let from = layout.slots.firstIndex(where: { $0.contains { $0.id == id } }) else { return nil }
        for (k, frame) in slotFrames(layout.slots).enumerated() {
            guard let frame, frame.contains(point) else { continue }
            guard k != from, layout.kept[k] == layout.kept[from] else { return nil }
            let target = ReorderTarget(slot: k, after: point.y < frame.midY, group: layout.group[k]) // window coordinates: y points up
            if target.group == layout.group[from], target.index == from || target.index == from + 1 { return nil }
            return target
        }
        return nil
    }

    /// Cursor over a group's title row, dragging a temporary folder that isn't in that group yet
    private func groupDropTarget(for id: UUID, at point: NSPoint) -> UUID? {
        guard let tab = primaryModel.tabs.first(where: { $0.id == id }), !tab.pinned, !tab.kept else { return nil }
        return GroupHeaderAnchorView.anchors(in: window).first {
            $0.groupID != tab.groupID && $0.convert($0.bounds, to: nil).contains(point)
        }?.groupID
    }

    /// Each group's frame in window coordinates (nil if not visible)
    private func slotFrames(_ slots: [[FolderTab]]) -> [NSRect?] {
        let rows = SidebarRowHandle.rows(in: window)
        return slots.map { slot in
            let rects = slot.compactMap { tab in rows.first { $0.tabID == tab.id }.map { $0.convert($0.bounds, to: nil) } }
            return rects.dropFirst().reduce(rects.first) { $0?.union($1) }
        }
    }

    private func moveSlot(containing id: UUID, to target: ReorderTarget) {
        var slots = sidebarLayout.slots
        guard let from = slots.firstIndex(where: { $0.contains { $0.id == id } }) else { return }
        let moving = slots[from].filter { !$0.kept }.map(\.id)
        slots.move(fromOffsets: IndexSet(integer: from), toOffset: target.index)
        primaryModel.setTabOrder(slots.flatMap { $0.map(\.id) }, regroup: moving, into: target.group)
    }

    private func showInsertionLine(at target: ReorderTarget) {
        guard let root = window?.contentView else { return }
        let frames = slotFrames(sidebarLayout.slots)
        guard frames.indices.contains(target.slot), let anchor = frames[target.slot] else {
            insertionLine.removeFromSuperview() // That row isn't on screen: don't leave the line at its previous position
            return
        }
        let rect = root.convert(anchor, from: nil)
        let y = target.after ? rect.minY : rect.maxY
        insertionLine.layer?.backgroundColor = chrome.theme.nsColor.cgColor
        insertionLine.frame = NSRect(x: rect.minX + 4, y: y - 1, width: rect.width - 8, height: 2)
        if insertionLine.superview !== root { root.addSubview(insertionLine) }
    }

    func dropZone(for pane: BrowserModel.Pane, tabID: UUID, fraction: CGFloat) -> PaneDropZone? {
        guard primaryModel.tabs.contains(where: { $0.id == tabID }) else { return nil }
        guard let secondaryModel else {
            guard tabID != primaryModel.activeTab?.id else { return nil }
            return fraction < 0.5 ? .splitLeading : .splitTrailing
        }
        let target = pane == .primary ? primaryModel : secondaryModel
        guard tabID != target.activeTab?.id, tabID != target.otherPaneTabID else { return nil }
        return .replace
    }

    func performDrop(on pane: BrowserModel.Pane, tabID: UUID, zone: PaneDropZone) {
        switch zone {
        case .splitLeading: openSplit(tabID: tabID, leading: true)
        case .splitTrailing: openSplit(tabID: tabID, leading: false)
        case .replace: openSplit(tabID: tabID, leading: pane == .primary)
        }
    }

    private func layoutTrafficLights() {
        guard let window, !window.styleMask.contains(.fullScreen),
              let close = window.standardWindowButton(.closeButton),
              let mini = window.standardWindowButton(.miniaturizeButton),
              let zoom = window.standardWindowButton(.zoomButton),
              let container = close.superview?.superview else { return }
        // Make the titlebar container taller so the buttons, vertically centered inside it, land on the top bar's center line
        let height = Self.topRowCenter * 2
        var rect = container.frame
        let wanted = NSRect(x: rect.minX, y: window.frame.height - height, width: rect.width, height: height)
        if rect != wanted {
            rect = wanted
            container.frame = rect
        }
        let spacing = mini.frame.minX - close.frame.minX
        guard spacing > 0 else { return }
        let y = ((height - close.frame.height) / 2).rounded()
        var x = Self.trafficLightLeading
        for button in [close, mini, zoom] {
            let origin = NSPoint(x: x, y: y)
            if button.frame.origin != origin { button.setFrameOrigin(origin) }
            x += spacing
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Title and chrome state

    private func scheduleChrome() {
        guard !chromeScheduled else { return }
        chromeScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.chromeScheduled = false
            self?.updateChrome()
        }
    }

    func updateChrome() {
        guard let window else { return }
        // The titlebar is hidden; this title is for Mission Control, the Window menu, and accessibility tools
        let name = model.workspace?.name ?? "Perspace"
        let title = model.activeTab == nil ? name : "\(name) — \(model.currentTitle)"
        if window.title != title { window.title = title }
        let theme = WorkspaceTheme.of(id: model.workspaceID)
        if chrome.theme != theme { chrome.theme = theme; updatePaneHighlights() }
        // frameTint is a new dynamic color object every time; don't reset it when the appearance hasn't changed, to avoid redrawing the whole window background
        if appliedTint != theme {
            appliedTint = theme
            frameController.tintView.color = theme.frameTint
            frameController.shelfView.tint = theme.fill
            applyTransparency(theme.transparency)
        }
    }

    private func applyTransparency(_ value: Double) {
        frameController.setTransparency(value)
        primaryContent.setTransparency(value)
        secondaryContent?.setTransparency(value)
    }

    /// Update the sidebar's "bound to which desktop" label.
    /// When updating several windows at once, the caller passes the same snapshot so each window doesn't read it again.
    func refreshSubtitle(in snapshot: SpaceSnapshot? = SpaceReader.snapshot()) {
        refreshSpaceLabel(in: snapshot)
        updateChrome()
    }

    /// Only update when the label actually changed (called on desktop switches and display connects; usually a no-op)
    @discardableResult
    func refreshSpaceLabel(in snapshot: SpaceSnapshot?) -> Bool {
        let label: String
        if let binding = Store.shared.bindings(for: model.workspaceID).first(where: { $0.viewID == model.viewID }) {
            label = SpaceReader.label(for: binding.key, in: snapshot)
        } else {
            // Short form: this sits next to the workspace name in a narrow sidebar
            label = L("Not Assigned")
        }
        guard chrome.spaceLabel != label else { return false }
        chrome.spaceLabel = label
        return true
    }

    // MARK: - Action menu (the … button at the top right of the file area)

    private func showActionMenu() {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, _ symbol: String?) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
            menu.addItem(item)
        }
        add(L("New Folder"), #selector(sfNewFolder(_:)), "folder.badge.plus")
        add(L("Add Other Folder to Workspace…"), #selector(sfAddFolderTab(_:)), "plus.rectangle.on.folder")
        add(L("Go to Folder…"), #selector(sfGoToFolder(_:)), "arrow.turn.down.right")
        menu.addItem(.separator())
        add(L("Open in Finder"), #selector(sfOpenInFinder(_:)), "macwindow")
        add(L("Open in Terminal"), #selector(sfOpenInTerminal(_:)), "terminal")
        menu.addItem(.separator())
        menu.addItem(content.sortMenuItem())
        let hidden = NSMenuItem(title: L("Show Hidden Files"), action: #selector(sfToggleHidden(_:)), keyEquivalent: "")
        hidden.target = self
        menu.addItem(hidden)
        let status = NSMenuItem(title: L("Show Status Bar"), action: #selector(sfToggleStatusBar(_:)), keyEquivalent: "")
        status.target = self
        menu.addItem(status)
        menu.addItem(.separator())
        add(L("Manage Workspaces…"), #selector(sfManage(_:)), "slider.horizontal.3")
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    // MARK: - Main menu actions (delivered here via the responder chain)
    // All names have an sf prefix to avoid colliding with existing AppKit selectors.

    @objc func sfGoBack(_ sender: Any?) { model.goBack() }
    @objc func sfGoForward(_ sender: Any?) { model.goForward() }
    @objc func sfGoUp(_ sender: Any?) { model.goUp() }
    @objc func sfOpenSelection(_ sender: Any?) { content.openSelection() }
    @objc func sfNewFolder(_ sender: Any?) { content.newFolder() }
    @objc func sfRename(_ sender: Any?) { content.beginInlineRename() }
    @objc func sfGetInfo(_ sender: Any?) { content.showInfo() }
    @objc func sfPasteMove(_ sender: Any?) { content.pasteFiles(move: true) }
    @objc func sfToggleStatusBar(_ sender: Any?) { model.showStatusBar.toggle() }
    @objc func sfCloseSplitPane(_ sender: Any?) { closePane(focusedPane) }
    @objc func sfOtherPane(_ sender: Any?) { focus(focusedPane == .primary ? .secondary : .primary, makeFirstResponder: true) }
    @objc func sfGoUtilities(_ sender: Any?) { model.navigate(to: URL(fileURLWithPath: "/Applications/Utilities")) }
    @objc func sfTrash(_ sender: Any?) {
        if window?.shelfHasKeyboard != true { content.trashSelection() }
    }
    @objc func sfQuickLook(_ sender: Any?) { content.toggleQuickLook() }
    @objc func sfAddToShelf(_ sender: Any?) { content.addSelectionToShelf() }
    @objc func sfAirDrop(_ sender: Any?) { content.airDropSelection() }
    @objc func sfShare(_ sender: Any?) { content.shareSelection() }
    @objc func sfCompress(_ sender: Any?) { content.compressSelection() }
    @objc func sfExtract(_ sender: Any?) { content.extractSelection() }
    /// ⌘T: a new folder of this workspace's own, opened right away at Downloads (no menu to pick from first)
    @objc func sfAddFolderTab(_ sender: Any?) {
        (chrome.focusedModel ?? model).newTab()
    }
    /// ⇧⌘T, or a folder picked from 「最近關閉的資料夾」
    @objc func sfReopenClosedFolder(_ sender: Any?) {
        let id = (sender as? NSMenuItem)?.representedObject as? UUID
        (chrome.focusedModel ?? model).reopenClosedTab(id)
    }
    @objc func sfOpenInFinder(_ sender: Any?) { model.openCurrentInFinder() }
    @objc func sfOpenInTerminal(_ sender: Any?) { model.openInTerminal() }
    @objc func sfIconMode(_ sender: Any?) { model.viewMode = .icons; content.focusFileView() }
    @objc func sfListMode(_ sender: Any?) { model.viewMode = .list; content.focusFileView() }
    @objc func sfToggleHidden(_ sender: Any?) { model.showHidden.toggle() }
    @objc func sfManage(_ sender: Any?) { ManagerWindowController.shared.show(selecting: model.workspaceID) }
    @objc func sfGoHome(_ sender: Any?) { model.navigate(to: URL(fileURLWithPath: NSHomeDirectory())) }
    @objc func sfGoDownloads(_ sender: Any?) { goStandard(.downloadsDirectory) }
    @objc func sfGoDocuments(_ sender: Any?) { goStandard(.documentDirectory) }
    @objc func sfGoDesktop(_ sender: Any?) { goStandard(.desktopDirectory) }
    @objc func sfGoApplications(_ sender: Any?) { model.navigate(to: URL(fileURLWithPath: "/Applications")) }

    /// ⌘F: focus the sidebar search field (expanding the sidebar first if collapsed)
    @objc func sfFind(_ sender: Any?) {
        let wasCollapsed = chrome.sidebarCollapsed
        if wasCollapsed { split.toggleSidebar(nil) }
        DispatchQueue.main.asyncAfter(deadline: .now() + (wasCollapsed ? 0.3 : 0)) { [weak self] in
            self?.chrome.searchFocusToken += 1
        }
    }

    @objc(copy:) func sfCopy(_ sender: Any?) { content.copySelection() }
    @objc(paste:) func sfPaste(_ sender: Any?) { content.pasteFiles() }

    /// ⌘K
    @objc func sfCommandPalette(_ sender: Any?) { CommandPalette.shared.toggle(for: self) }

    // Workspace folders
    @objc func sfNextFolder(_ sender: Any?) { model.selectAdjacentTab(1) }
    @objc func sfPreviousFolder(_ sender: Any?) { model.selectAdjacentTab(-1) }
    @objc func sfSelectFolder(_ sender: NSMenuItem) {
        let tabs = model.tabs
        if tabs.indices.contains(sender.tag - 1) { selectTabFromUI(tabs[sender.tag - 1].id, resetIfActive: false) }
    }
    @objc func sfResetFolder(_ sender: Any?) { if let id = model.activeTab?.id { model.resetTab(id) } }
    @objc func sfAddAsFolder(_ sender: Any?) { content.addSelectionAsTabs() }

    // Files
    @objc func sfDuplicate(_ sender: Any?) { content.duplicateSelection() }
    @objc func sfReveal(_ sender: Any?) { content.revealSelection() }
    @objc func sfCopyPath(_ sender: Any?) { content.copySelectionPaths() }
    @objc func sfGoToFolder(_ sender: Any?) { content.beginPathEditing() }
    /// ⇧⌘C: the current folder's path, whatever is selected (like Arc's Copy URL)
    @objc func sfCopyFolderPath(_ sender: Any?) {
        if let url = model.currentURL { model.copyPaths([url]) }
    }
    @objc func sfBiggerIcons(_ sender: Any?) { model.iconSize = min(160, model.iconSize + 16) }
    @objc func sfSmallerIcons(_ sender: Any?) { model.iconSize = max(32, model.iconSize - 16) }
    @objc func sfShortcuts(_ sender: Any?) {
        ManagerWindowController.shared.state.selection = .shortcuts
        ManagerWindowController.shared.show()
    }

    private func goStandard(_ dir: FileManager.SearchPathDirectory) {
        if let url = FileManager.default.urls(for: dir, in: .userDomainMask).first { model.navigate(to: url) }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        // While typing (renaming, search field), ⌘⌫, ⌘↑ and ⌘↓ must go to the text field (delete to line start, move the cursor),
        // not be intercepted by the menu to trash the file being renamed or jump to another folder. Once disabled, the keys reach the text field as usual.
        if window?.firstResponder is NSText {
            switch item.action {
            case #selector(sfTrash(_:)), #selector(sfGoUp(_:)), #selector(sfOpenSelection(_:)), #selector(sfResetFolder(_:)):
                return false
            default: break
            }
        }
        // The shelf has the keyboard: files selected behind it (by a copy that just finished, say) aren't what ⌘⌫ is meant for
        if item.action == #selector(sfTrash(_:)), window?.shelfHasKeyboard == true { return false }
        let hasSelection = !model.selection.isEmpty
        let hasFolder = model.currentURL != nil && model.missingPath == nil
        switch item.action {
        case #selector(sfGoBack(_:)): return model.canGoBack
        case #selector(sfGoForward(_:)): return model.canGoForward
        case #selector(sfGoUp(_:)): return model.canGoUp && hasFolder
        case #selector(sfOpenSelection(_:)), #selector(sfTrash(_:)), #selector(sfQuickLook(_:)), #selector(sfCopy(_:)),
             #selector(sfAddToShelf(_:)):
            return hasSelection
        case #selector(sfRename(_:)): return model.selection.count == 1
        case #selector(sfAirDrop(_:)): return hasSelection && Sharing.airDropService != nil
        case #selector(sfShare(_:)): return hasFolder
        case #selector(sfCompress(_:)): return hasSelection
        case #selector(sfExtract(_:)):
            let urls = content.targetURLs()
            return !urls.isEmpty && urls.allSatisfy(FileOperationCenter.isArchive)
        case #selector(sfPasteMove(_:)): return content.canPaste
        // ⌘V also goes to a path copied as text
        // (only whether the text looks like a path: checking that it exists could stall on a slow volume)
        case #selector(sfPaste(_:)): return content.canPaste || (model.activeTab != nil && PathInput.pastedPathText() != nil)
        case #selector(sfGetInfo(_:)): return hasFolder
        case #selector(sfToggleStatusBar(_:)):
            item.title = model.showStatusBar ? L("Hide Status Bar") : L("Show Status Bar")
            return true
        case #selector(sfGoUtilities(_:)): return !model.tabs.isEmpty
        case #selector(sfNewFolder(_:)), #selector(sfOpenInFinder(_:)), #selector(sfOpenInTerminal(_:)): return hasFolder
        case #selector(sfIconMode(_:)):
            item.state = model.viewMode == .icons ? .on : .off
            return true
        case #selector(sfListMode(_:)):
            item.state = model.viewMode == .list ? .on : .off
            return true
        case #selector(sfToggleHidden(_:)):
            item.state = model.showHidden ? .on : .off
            return true
        case #selector(sfReopenClosedFolder(_:)):
            return item.representedObject != nil || !model.recentlyClosed.isEmpty
        case #selector(sfNextFolder(_:)), #selector(sfPreviousFolder(_:)):
            return model.tabs.count > (secondaryModel == nil ? 1 : 2)
        case #selector(sfCloseSplitPane(_:)), #selector(sfOtherPane(_:)):
            return secondaryModel != nil
        case #selector(sfSelectFolder(_:)):
            let tabs = model.tabs
            // Only show folders that actually exist
            item.isHidden = !tabs.indices.contains(item.tag - 1)
            guard !item.isHidden else { return false }
            let tab = tabs[item.tag - 1]
            item.title = tab.title
            item.state = tab.id == model.activeTab?.id ? .on : .off
            return true
        case #selector(sfResetFolder(_:)):
            guard let tab = model.activeTab else { return false }
            item.title = L("Back to “%@”", tab.title)
            return tab.currentPath != tab.rootPath
        case #selector(sfAddAsFolder(_:)), #selector(sfCopyPath(_:)), #selector(sfCopyFolderPath(_:)):
            return hasFolder
        // Typing a path also gets out of a folder that has gone missing
        case #selector(sfGoToFolder(_:)): return model.activeTab != nil
        case #selector(sfDuplicate(_:)), #selector(sfReveal(_:)):
            return hasSelection && hasFolder
        case #selector(sfBiggerIcons(_:)): return model.viewMode == .icons && model.iconSize < 160
        case #selector(sfSmallerIcons(_:)): return model.viewMode == .icons && model.iconSize > 32
        case #selector(sfGoHome(_:)), #selector(sfGoDownloads(_:)), #selector(sfGoDocuments(_:)),
             #selector(sfGoDesktop(_:)), #selector(sfGoApplications(_:)):
            return !model.tabs.isEmpty
        default:
            return true
        }
    }
}

// MARK: - Window skeleton

/// All workspace windows share one undo manager; ⌘Z undoes "the last file operation" (same as Finder).
/// While editing text (inline rename, search field), the window's own undo manager is used instead, so typing undo doesn't mix with file operations.
final class WorkspaceWindow: NSWindow {
    private let textUndoManager = UndoManager()

    override var undoManager: UndoManager? {
        firstResponder is NSText ? textUndoManager : FileOperationCenter.shared.undoManager
    }

    /// ⌃Tab / ⌃⇧Tab switch folders. Handled here by key code instead of relying on the menu's key equivalent:
    /// with Shift held, Tab arrives as a backtab character that never matches a "\t" menu item, and AppKit's
    /// key-view-loop handling can take ⌃Tab before the menu sees it.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.type == .keyDown, event.keyCode == 48, mods.contains(.control), mods.isDisjoint(with: [.command, .option]),
           let controller = windowController as? WorkspaceWindowController {
            if mods.contains(.shift) { controller.sfPreviousFolder(nil) } else { controller.sfNextFolder(nil) }
            return true
        }
        // ⌘L edits the path, as in a browser's address bar. Handled here rather than by a hidden menu item:
        // hidden menu items don't take part in key equivalent matching.
        if event.type == .keyDown, mods.intersection([.command, .option, .control, .shift]) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "l",
           let controller = windowController as? WorkspaceWindowController, controller.model.activeTab != nil {
            controller.sfGoToFolder(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Bottom layer: frosted glass + the workspace accent color, with the split view on top and the shelf floating in its corner
final class WorkspaceFrameViewController: NSViewController {
    let split: NSSplitViewController
    let tintView = TintView()
    let shelfView = ShelfView()
    /// The pane the shelf is in the corner of
    var shelfPane: () -> FileContentViewController? = { nil }
    private weak var dockedPane: FileContentViewController?
    private var shelfTrailing: NSLayoutConstraint?
    private let effect = NSVisualEffectView()

    /// 0: the original frosted glass; higher values thin the glass so the desktop behind shows through more (the accent tint stays)
    func setTransparency(_ value: Double) {
        _ = view
        effect.alphaValue = CGFloat(1 - 0.85 * value)
    }
    var onLayout: (() -> Void)?

    override func viewDidLayout() {
        super.viewDidLayout()
        dockShelf()
        onLayout?()
    }

    init(split: NSSplitViewController) {
        self.split = split
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        // Glass, tint, and content are three sibling layers: adjusting the glass's opacity doesn't fade the content
        let root = NSView()
        view = root
        effect.material = .underWindowBackground
        effect.blendingMode = .behindWindow
        // Keep the color even when the window isn't frontmost, so you can tell the workspace at a glance
        effect.state = .active
        effect.frame = root.bounds
        effect.autoresizingMask = [.width, .height]
        root.addSubview(effect)

        tintView.frame = root.bounds
        tintView.autoresizingMask = [.width, .height]
        root.addSubview(tintView)

        addChild(split)
        split.view.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(split.view)
        shelfView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(shelfView)
        let inset = FileContentViewController.cardInsetValue
        // Until there's a pane to go by (see dockShelf)
        let edge = shelfView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -inset)
        edge.priority = .defaultLow
        NSLayoutConstraint.activate([
            split.view.topAnchor.constraint(equalTo: root.topAnchor),
            split.view.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            split.view.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            split.view.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            shelfView.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -inset - 2),
            shelfView.topAnchor.constraint(greaterThanOrEqualTo: root.topAnchor, constant: inset + ContentHeader.height),
            edge,
        ])
        shelfView.onShapeChange = { [weak self] in self?.updateShelfClearance() }
    }

    /// Puts the shelf in the corner of the pane's files, beside the preview column
    func dockShelf() {
        guard let pane = shelfPane(), pane !== dockedPane || shelfTrailing?.isActive != true,
              pane.fileArea.isDescendant(of: view) else { return }
        shelfTrailing?.isActive = false
        dockedPane?.shelfClearance = 0
        dockedPane?.shelfListClearance = 0
        let trailing = shelfView.trailingAnchor.constraint(equalTo: pane.fileArea.trailingAnchor, constant: -2)
        trailing.isActive = true
        shelfTrailing = trailing
        dockedPane = pane
        updateShelfClearance()
    }

    private func updateShelfClearance() {
        dockedPane?.shelfClearance = shelfView.holdsItems ? ShelfLayout.pile.width + ShelfLayout.margin : 0
        dockedPane?.shelfListClearance = shelfView.isOpen ? ShelfLayout.listWidth + ShelfLayout.margin : 0
    }
}

/// Dividers are invisible but can still be dragged to resize the sidebar
final class ClearDividerSplitView: NSSplitView {
    var onDoubleClickDivider: ((Int) -> Void)?
    /// The divider the user is dragging (during a drag, super.mouseDown runs until release)
    private(set) var trackingDivider: Int?

    override var dividerColor: NSColor { .clear }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let index = dividerIndex(at: convert(event.locationInWindow, from: nil)) {
            onDoubleClickDivider?(index)
            return
        }
        trackingDivider = dividerIndex(at: convert(event.locationInWindow, from: nil))
        defer { trackingDivider = nil }
        super.mouseDown(with: event)
    }

    /// Which divider's draggable area this point falls in (including the gap between the panes)
    func dividerIndex(at point: NSPoint) -> Int? {
        let views = arrangedSubviews
        guard views.count > 1 else { return nil }
        for i in 0..<(views.count - 1) {
            let x = views[i].frame.maxX
            let slop: CGFloat = i == 0 ? 3 : WorkspaceSplitController.paneDividerSlop
            if point.x >= x - slop && point.x <= x + dividerThickness + slop { return i }
        }
        return nil
    }
}

final class WorkspaceSplitController: NSSplitViewController {
    var onCollapseChange: ((Bool) -> Void)?
    /// The user dragged the divider between the panes
    var onPaneDividerDragged: (() -> Void)?
    var onPaneDividerDoubleClicked: (() -> Void)?
    /// Between the panes: this much on each side of the divider is draggable (covering the gap between the two cards)
    static let paneDividerSlop: CGFloat = 5

    override init(nibName nibNameOrNil: NSNib.Name?, bundle nibBundleOrNil: Bundle?) {
        super.init(nibName: nibNameOrNil, bundle: nibBundleOrNil)
        let splitView = ClearDividerSplitView()
        splitView.onDoubleClickDivider = { [weak self] index in
            if index == 1 { self?.onPaneDividerDoubleClicked?() }
        }
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        self.splitView = splitView
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Show/hide the sidebar (⌃⌘S). The sidebar here is a plain split item, so we handle it ourselves.
    override func toggleSidebar(_ sender: Any?) {
        guard let item = splitViewItems.first else { return }
        item.animator().isCollapsed = !item.isCollapsed
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(toggleSidebar(_:)) { return true }
        return super.validateUserInterfaceItem(item)
    }

    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        onCollapseChange?(splitViewItems.first?.isCollapsed ?? false)
        // Only record the fraction when dragging the divider (window resizes don't count)
        if splitViewItems.count == 3, (notification.userInfo?["NSSplitViewDividerIndex"] as? Int) == 1 {
            onPaneDividerDragged?()
        }
    }

    /// The divider between the panes is only 1pt: expand the draggable area to the whole gap
    override func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect,
                            forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int) -> NSRect {
        let rect = super.splitView(splitView, effectiveRect: proposedEffectiveRect, forDrawnRect: drawnRect, ofDividerAt: dividerIndex)
        return dividerIndex == 1 ? rect.insetBy(dx: -Self.paneDividerSlop, dy: 0) : rect
    }
}

// MARK: - Sidebar

/// Background for "selected/hovered" items in the sidebar. The selected item looks like a small raised card.
struct SidebarChip: View {
    let active: Bool
    let hovering: Bool
    var radius: CGFloat = 8
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if active {
            shape
                .fill(scheme == .dark ? Color.white.opacity(0.16) : Color.white.opacity(0.82))
                .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.08), radius: 1.5, y: 0.5)
        } else {
            shape.fill(Color.primary.opacity(hovering ? 0.07 : 0))
        }
    }
}

/// The parts of Store the sidebar actually uses: favorite folders, each workspace's name and appearance, and this workspace's folder tabs.
/// Observing the whole Store would rebuild every desktop's sidebar whenever any window selects a file (saving selection) or navigates back/forward.
final class SidebarStoreObserver: ObservableObject {
    struct Key: Equatable {
        struct Meta: Equatable {
            var id: UUID, name: String, colorHex: String?, tintStrength: Double?, symbol: String?, transparency: Double?
        }
        struct Tab: Equatable {
            var id: UUID, rootPath: String, currentPath: String, pinned: Bool, kept: Bool, customName: String?, symbol: String?
            var groupID: UUID?
        }
        var groups: [TabGroup]
        var favorites: [String]
        var favoriteSymbols: [String: String]
        var workspaces: [Meta]
        var activeTabID: UUID?
        var splitTabID: UUID?
        var tabs: [Tab]

        init(_ state: AppState, workspaceID: UUID, viewID: UUID?) {
            favorites = state.favoriteFolders
            favoriteSymbols = state.favoriteSymbols
            workspaces = state.workspaces.map {
                Meta(id: $0.id, name: $0.name, colorHex: $0.colorHex, tintStrength: $0.tintStrength,
                     symbol: $0.symbol, transparency: $0.transparency)
            }
            let ws = state.workspace(workspaceID, view: viewID)
            activeTabID = ws?.activeTabID
            splitTabID = ws?.splitTabID
            tabs = ws?.tabs.map { Tab(id: $0.id, rootPath: $0.rootPath, currentPath: $0.currentPath, pinned: $0.pinned, kept: $0.kept,
                                   customName: $0.customName, symbol: $0.symbol, groupID: $0.groupID) } ?? []
            groups = ws?.groups ?? []
        }
    }

    private var subscription: AnyCancellable?

    init(workspaceID: UUID, viewID: UUID? = nil, store: Store = .shared) {
        // $state fires before the value changes, same timing as @ObservedObject's objectWillChange: SwiftUI reads the new value on the next render
        subscription = store.$state
            .map { Key($0, workspaceID: workspaceID, viewID: viewID) }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in self?.objectWillChange.send() }
    }
}

struct WorkspaceSidebar: View {
    /// Whether path is root or inside it (/Volumes/Data2 is not inside /Volumes/Data)
    static func isInside(_ path: String?, _ root: String) -> Bool {
        guard let path else { return false }
        return path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    /// Doesn't observe model: the sidebar's folders and workspace names come from Store (observed below);
    /// observing the whole model would rebuild the sidebar on every file selection, folder size, or tag update.
    /// The search field needs to follow model, so it (SidebarSearchSection) observes it itself.
    let model: BrowserModel
    @ObservedObject var chrome: ChromeState
    /// Rebuild only when the part of Store the sidebar uses changes (see SidebarStoreObserver)
    @StateObject private var storeChanges: SidebarStoreObserver
    private var store: Store { .shared }

    init(model: BrowserModel, chrome: ChromeState) {
        self.model = model
        self.chrome = chrome
        _storeChanges = StateObject(wrappedValue: SidebarStoreObserver(workspaceID: model.workspaceID, viewID: model.viewID))
    }
    @ObservedObject private var places = PlacesMonitor.shared
    /// Shown on a workspace button for a few seconds after clicking a workspace that opens on another desktop
    @State private var switcherNotice: SwitcherNotice?

    struct SwitcherNotice: Equatable {
        let id = UUID()
        let workspaceID: UUID
        let text: String
    }

    /// The currently active pane (may be the right pane in split view). Search, favorites, and locations act on it.
    private var focused: BrowserModel { chrome.focusedModel ?? model }

    /// Clicking a location: go there in the current folder tab (⌘[ comes back); if there are no folders yet, add it directly
    private func openPlace(_ place: PlacesMonitor.Place) {
        if focused.tabs.isEmpty {
            focused.addTabs([place.url])
        } else {
            focused.navigate(to: place.url)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // The top row matches the file area's top bar in height and alignment: traffic lights on the left, sidebar button on the right; empty space drags the window
            HStack(spacing: 0) {
                WindowDragArea()
                ChromeIconButton(symbol: "sidebar.left", help: L("Hide Sidebar (⌃⌘S)")) { chrome.toggleSidebar() }
            }
            .frame(height: ContentHeader.height)
            .padding(.top, 8)

            SidebarSearchSection(model: focused, chrome: chrome)

            // The favorite folders: one compact row of tiles, fixed above the scrolling list (Arc's Favorites)
            let pinnedTabs = model.tabs.filter(\.pinned)
            if !pinnedTabs.isEmpty {
                PinnedFolderTiles(tabs: pinnedTabs, symbols: store.state.favoriteSymbols, activeID: focused.activeTab?.id, otherPaneID: focused.otherPaneTabID,
                                  onSelect: { chrome.selectTab($0.id, true) },
                                  menu: { tab in folderMenu(tab, isActive: tab.id == focused.activeTab?.id,
                                                            splitOpen: model.workspace?.splitTabID != nil) })
                    .padding(.top, 10)
            } else {
                Color.clear.frame(height: 4)
            }

            folderList

            GeometryReader { proxy in
                workspaceSwitcher(width: proxy.size.width)
            }
            .frame(height: 40)
        }
        .padding(.leading, 8)
        .background(WindowDragArea())
        .ignoresSafeArea()
    }

    /// Which workspaces (by index) get a button in a switcher row `width` wide, and which go into the "…" menu.
    /// Each button is 28pt plus 2pt spacing; the gear takes 28pt plus the spacing before it, the "…" menu 22pt plus spacing.
    static func switcherSlots(count: Int, current: Int?, width: CGFloat) -> (shown: [Int], hidden: [Int]) {
        let all = Array(0..<count)
        guard count > max(1, Int((width - 30) / 30)) else { return (all, []) }
        var shown = Array(all.prefix(max(1, Int((width - 30 - 24) / 30))))
        if let current, !shown.contains(current) { shown[shown.count - 1] = current }
        return (shown, all.filter { !shown.contains($0) })
    }

    /// Workspace switcher at the bottom: a button per workspace while they fit, the rest in a "…" menu.
    /// Buttons keep their size; the current workspace always gets one, taking the last slot if it's further down the list.
    private func workspaceSwitcher(width: CGFloat) -> some View {
        let all = store.state.workspaces
        let split = Self.switcherSlots(count: all.count, current: all.firstIndex { $0.id == model.workspaceID }, width: width)
        let shown = split.shown.map { (offset: $0, element: all[$0]) }
        let hidden = split.hidden.map { (offset: $0, element: all[$0]) }
        return HStack(spacing: 2) {
            ForEach(shown, id: \.element.id) { index, ws in
                WorkspaceSwitchButton(
                    workspaceID: ws.id,
                    name: ws.name,
                    theme: WorkspaceTheme.of(ws, index: index),
                    isCurrent: ws.id == model.workspaceID,
                    isDropTarget: chrome.tabDropWorkspaceID == ws.id,
                    notice: switcherNotice?.workspaceID == ws.id ? switcherNotice?.text : nil,
                    location: { WindowCoordinator.shared.closedLocation(of: ws.id) },
                    help: { switcherHelp(ws) },
                    useHere: ws.id == model.workspaceID ? nil : { useWorkspaceHere(ws) }) { switchWorkspace(ws) }
            }
            if !hidden.isEmpty {
                // The same kind of menu as "Move to Workspace": each workspace with its own icon in its color.
                // Its items can't be right-clicked like the buttons, so "Use on This Desktop" is a submenu below them.
                ChromeIconButton(symbol: "ellipsis", help: L("More Workspaces"), width: 22) {
                    let items = hidden.map { (ws: $0.element, icon: WorkspaceTheme.of($0.element, index: $0.offset).menuIcon) }
                    SidebarMenuEntry.menu(items.map { item in .item(item.ws.name, image: item.icon) { switchWorkspace(item.ws) } } + [
                        .separator,
                        .submenu(L("Use on This Desktop"), items.map { item in
                            .item(item.ws.name, image: item.icon) { useWorkspaceHere(item.ws) }
                        }),
                    ]).popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
                }
                .background(WorkspaceOverflowAnchor())
                // A notice about a workspace picked from the menu points at "…"
                .anchorPreference(key: WorkspaceSwitchHint.Key.self, value: .bounds) { bounds in
                    switcherNotice.flatMap { notice in
                        hidden.contains { $0.element.id == notice.workspaceID } ? WorkspaceSwitchHint(text: notice.text, anchor: bounds) : nil
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if chrome.tabDragOverflowOpen {
                        WorkspaceOverflowDropList(workspaces: hidden.map { (WorkspaceTheme.of($1, index: $0), $1) },
                                                  dropTargetID: chrome.tabDropWorkspaceID,
                                                  maxHeight: chrome.tabDragOverflowMaxHeight,
                                                  scroll: chrome.tabDragOverflowScroll)
                            .frame(width: min(200, width - 30))
                            // Its bottom (a transparent strip that keeps the list open) overlaps the top of "…"
                            .alignmentGuide(.bottom) { $0.height + 22 }
                            .alignmentGuide(.trailing) { $0[.trailing] - 2 }
                    }
                }
            }
            Spacer(minLength: 0)
            ChromeIconButton(symbol: "gearshape", help: GlobalShortcut.manager.combo.map { L("Edit workspaces and settings (%@)", $0.display) } ?? L("Manage workspaces and settings [toolbar]")) {
                ManagerWindowController.shared.show(selecting: model.workspaceID)
            }
        }
        .frame(width: width, height: 40)
        .overlayPreferenceValue(WorkspaceSwitchHint.Key.self) { WorkspaceSwitchHint.Overlay(hint: $0).padding(.trailing, 6) }
    }

    private func switcherHelp(_ ws: Workspace) -> String {
        if ws.id == model.workspaceID { return L("%@ (current workspace)", ws.name) }
        if let location = WindowCoordinator.shared.closedLocation(of: ws.id) { return L("“%@” is on %@", ws.name, location) }
        return L("Go to “%@”", ws.name)
    }

    /// Async: it closes this window, whose menu is still handling the click
    private func useWorkspaceHere(_ ws: Workspace) {
        DispatchQueue.main.async { WindowCoordinator.shared.useWorkspaceHere(ws.id) }
    }

    /// A workspace waiting on another desktop can't be brought here: say where it opens in place of a dialog
    private func switchWorkspace(_ ws: Workspace) {
        guard ws.id != model.workspaceID else { return }
        guard let location = WindowCoordinator.shared.closedLocation(of: ws.id) else {
            WindowCoordinator.shared.goTo(ws.id)
            return
        }
        let notice = SwitcherNotice(workspaceID: ws.id, text: L("Opens when you switch to %@", location))
        withAnimation(.easeOut(duration: 0.12)) { switcherNotice = notice }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            if switcherNotice == notice { withAnimation(.easeOut(duration: 0.2)) { switcherNotice = nil } }
        }
    }

    /// One folder, or the two folders of a split sharing a card
    private func slotRow(_ slot: [FolderTab]) -> some View {
        Group {
            if slot.count == 2 {
                // The two folders in a split share one card: left pane on top, right pane below, with the active pane brighter
                VStack(spacing: 2) {
                    ForEach(slot) { tab in folderRow(tab, grouped: true) }
                }
                .padding(3)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.07)))
                .help(L("Split view: top is the left pane, bottom is the right pane"))
            } else {
                folderRow(slot[0], grouped: false)
            }
        }
        .listRowInsets(EdgeInsets(top: 1, leading: 0, bottom: 1, trailing: 0))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }

    private var workspaceHeader: some View {
        HStack(spacing: 5) {
            Image(systemName: chrome.theme.symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(model.workspace?.name ?? L("Workspace"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .layoutPriority(1)
            if !chrome.spaceLabel.isEmpty {
                // "Display · Desktop N": when it doesn't fit, drop the display and keep "Desktop N" whole
                // (cutting from the front left half a display name, e.g. "…DR 4K · Desktop 2")
                let desktopOnly = chrome.spaceLabel.components(separatedBy: " · ").last ?? chrome.spaceLabel
                ViewThatFits(in: .horizontal) {
                    Text(chrome.spaceLabel)
                    Text(desktopOnly)
                    Text(desktopOnly).truncationMode(.tail)
                }
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.top, 12)
        .padding(.bottom, 3)
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }

    /// Top: the favorite folders, pinned in every workspace. Below: this workspace's own folders.
    private var folderList: some View {
        List {
            // Pinned folders are the tiles above the list; a split that pairs one with an own folder shows only the own one here.
            // Like Arc: the folders pinned in this workspace, a divider with "Clear", then the temporary ones: the groups
            // with their folders, then the folders in no group.
            let sections = BrowserModel.sidebarSections(model.tabs, groups: model.workspace?.groups ?? [],
                                                        primary: model.activeTab?.id, secondary: model.workspace?.splitTabID)
            let temporarySlots = sections.loose
            workspaceHeader
            ForEach(sections.kept, id: \.first!.id) { slotRow($0) }
            if !sections.all.isEmpty || !sections.groups.isEmpty {
                SidebarSectionDivider(canClear: model.workspace?.temporaryTabs.isEmpty == false,
                                      onClear: { chrome.clearTemporaryTabs() },
                                      onNewGroup: { newGroup() })
                    .listRowInsets(EdgeInsets(top: 1, leading: 0, bottom: 1, trailing: 0))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
            ForEach(sections.groups, id: \.group.id) { entry in
                groupRow(entry.group, count: entry.slots.reduce(0) { $0 + $1.count })
                // A collapsed group still shows a folder that's on screen, like Arc
                let shown = entry.group.collapsed
                    ? entry.slots.filter { $0.contains { $0.id == model.activeTab?.id || $0.id == model.workspace?.splitTabID } }
                    : entry.slots
                ForEach(shown, id: \.first!.id) { slotRow($0).padding(.leading, 14) }
                if !entry.group.collapsed && entry.slots.isEmpty {
                    Text(L("Drag folders here"))
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 36)
                        .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                        .listRowInsets(EdgeInsets(top: 1, leading: 0, bottom: 1, trailing: 0))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
            }
            ForEach(temporarySlots, id: \.first!.id) { slotRow($0) }
            .onInsert(of: [UTType.fileURL]) { index, providers in
                // A split group is shown at the earlier of its two tabs, which isn't necessarily the left pane's ([0])
                let at = index < temporarySlots.count
                    ? temporarySlots[index].compactMap { tab in model.tabs.firstIndex { $0.id == tab.id } }.min() : nil
                _ = model.handleDrop(providers, at: at ?? model.tabs.count)
            }

            SidebarAddRow { focused.newTab() }
            .listRowInsets(EdgeInsets(top: 1, leading: 0, bottom: 1, trailing: 0))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)

            if !places.places.isEmpty {
                Text(L("Locations"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.top, 12)
                    .padding(.bottom, 3)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                ForEach(places.places) { place in
                    SidebarPlaceRow(place: place, isCurrent: Self.isInside(focused.activeTab?.currentPath, place.url.path),
                                    onSelect: { openPlace(place) }, onEject: { places.eject(place) },
                                    menu: {
                                        var items: [SidebarMenuEntry] = [
                                            .item(L("Add as Workspace Folder")) { focused.addTabs([place.url]) },
                                            .item(L("Open in Finder")) { FinderBridge.openFolderHere(place.url) },
                                        ]
                                        if place.ejectable {
                                            items += [.separator, .item(L("Eject “%@”", place.name)) { places.eject(place) }]
                                        }
                                        return items
                                    })
                        .listRowInsets(EdgeInsets(top: 1, leading: 0, bottom: 1, trailing: 0))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 10)
        // The system list insets 8pt on each side; push back out so each row aligns with the search field and favorites above
        .padding(.horizontal, -8)
        .onDrop(of: [UTType.fileURL], isTargeted: nil) { providers in
            focused.handleDrop(providers)
        }
    }

    /// A group's title row: click to open or close it, drag a folder onto it to put the folder in, right-click for its menu
    private func groupRow(_ group: TabGroup, count: Int) -> some View {
        SidebarGroupRow(group: group, count: count, isDropTarget: chrome.tabDropGroupID == group.id,
                        onToggle: { model.setGroupCollapsed(group.id, !group.collapsed) },
                        menu: { groupMenu(group, count: count) })
            .listRowInsets(EdgeInsets(top: 1, leading: 0, bottom: 1, trailing: 0))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }

    private func groupMenu(_ group: TabGroup, count: Int) -> [SidebarMenuEntry] {
        var items: [SidebarMenuEntry] = [
            .item(group.collapsed ? L("Expand Group") : L("Collapse Group")) { model.setGroupCollapsed(group.id, !group.collapsed) },
            .item(L("Rename Group…")) {
                askGroupName(title: L("Rename Group"), initial: group.name, ok: L("Rename")) { model.renameGroup(group.id, to: $0) }
            },
        ]
        let groups = model.workspace?.groups ?? []
        if let i = groups.firstIndex(where: { $0.id == group.id }), groups.count > 1 {
            if i > 0 { items.append(.item(L("Move Group Up")) { model.moveGroup(group.id, toIndex: i - 1) }) }
            if i < groups.count - 1 { items.append(.item(L("Move Group Down")) { model.moveGroup(group.id, toIndex: i + 2) }) }
        }
        items.append(.separator)
        if count > 0 {
            items.append(.item(L("Close Folders in Group")) {
                chrome.flushSelections()
                model.closeFolders(inGroup: group.id)
            })
        }
        items.append(.item(L("Ungroup")) { model.ungroup(group.id) })
        return items
    }

    /// Asks for a group's name, then makes a group (with this folder in it, if one is given)
    private func newGroup(with tabID: UUID? = nil) {
        let model = self.model
        askGroupName(title: L("New Group"), initial: L("New Group"), ok: L("Create")) { name in
            _ = model.addGroup(named: name, with: tabID.map { [$0] } ?? [])
        }
    }

    private func askGroupName(title: String, initial: String, ok: String, completion: @escaping (String) -> Void) {
        guard let window = NSApp.keyWindow else {
            if let name = Prompt.text(title, initial: initial, ok: ok) { completion(name) }
            return
        }
        Prompt.textSheet(on: window, title: title, initial: initial, ok: ok, completion: completion)
    }

    private func folderRow(_ tab: FolderTab, grouped: Bool) -> some View {
        let focused = self.focused
        let splitOpen = model.workspace?.splitTabID != nil
        let isActive = tab.id == focused.activeTab?.id
        return SidebarFolderRow(
            tab: tab, isActive: isActive, grouped: grouped,
            // Clicking the pinned folder you're already in returns to where it was pinned (like a pinned browser tab);
            // a temporary folder just stays where it is. If it's in the other pane, switch to that pane.
            onSelect: { chrome.selectTab(tab.id, tab.anchored) },
            onReturn: {
                // Select it (switching panes if it's in the other one), then go back to its starting point
                chrome.selectTab(tab.id, true)
                if !isActive { (chrome.focusedModel ?? model).resetTab(tab.id) }
            },
            onClose: { model.closeTab(tab.id) },
            menu: { folderMenu(tab, isActive: isActive, splitOpen: splitOpen) },
            pickingIcon: Binding(get: { chrome.iconPickerTabID == tab.id },
                                 set: { if !$0, chrome.iconPickerTabID == tab.id { chrome.iconPickerTabID = nil } }),
            onPickIcon: { model.setTabSymbol(tab.id, $0); chrome.iconPickerTabID = nil })
    }

    /// Context menu for folder rows. Shown from the row's own NSView (not SwiftUI's contextMenu),
    /// so the system list doesn't draw a rectangular outline around the whole row.
    private func folderMenu(_ tab: FolderTab, isActive: Bool, splitOpen: Bool) -> [SidebarMenuEntry] {
        let focused = self.focused
        var items: [SidebarMenuEntry] = []
        if tab.anchored, tab.currentPath != tab.rootPath {
            // Same as the row's ↩: select it first (switching panes if it's in the other one), then go back to its starting point
            items += [.item(L("Back to “%@”", tab.rootTitle)) {
                chrome.selectTab(tab.id, true)
                if !isActive { (chrome.focusedModel ?? model).resetTab(tab.id) }
            }, .separator]
        }
        if !splitOpen, tab.id != model.activeTab?.id {
            items += [.item(L("Open in Split on the Right")) { chrome.openSplit(tab.id, false) }, .separator]
        } else if splitOpen {
            items += [.item(L("Close Split View")) { chrome.closePane(.secondary) }, .separator]
        }
        items += [
            .item(L("Open in Finder")) { model.openTabInFinder(tab) },
            .item(L("Open in Terminal")) { model.openInTerminal(URL(fileURLWithPath: tab.currentPath, isDirectory: true)) },
            .item(L("Copy Path")) { model.copyPaths([URL(fileURLWithPath: tab.currentPath)]) },
            .separator,
        ]
        if tab.pinned {
            // A pinned folder is the same in every workspace: unpinning is the only way to take it out
            items.append(.item(L("Remove from Favorite Folders")) { store.removeFavorite(tab.rootPath) })
        } else {
            let workspaceID = model.workspaceID, viewID = model.viewID
            // Like renaming a tab in Arc: many folders are called src or assets, and the sidebar can't tell them apart
            items.append(.item(L("Rename Tab…")) { renameTab(tab) })
            items.append(.item(L("Change Icon…")) { chrome.iconPickerTabID = tab.id })
            if tab.customName != nil || tab.symbol != nil {
                items.append(.item(L("Use Folder Name and Icon")) {
                    model.renameTab(tab.id, to: nil)
                    model.setTabSymbol(tab.id, nil)
                })
            }
            items.append(.separator)
            // Groups are for the temporary folders (the pinned ones are few, and stay where they are)
            if !tab.kept {
                let groups = model.workspace?.groups ?? []
                var choices: [SidebarMenuEntry] = groups.filter { $0.id != tab.groupID }.map { g in
                    .item(g.name) { model.setGroup(tab.id, g.id) }
                }
                if !choices.isEmpty { choices.append(.separator) }
                choices.append(.item(L("New Group…")) { newGroup(with: tab.id) })
                items.append(.submenu(L("Add to Group"), choices))
                if tab.groupID != nil {
                    items.append(.item(L("Remove from Group")) { model.setGroup(tab.id, nil) })
                }
            }
            // Like Arc's pinned tabs: stays in this workspace (never closed for going unused) and keeps its name
            if tab.kept {
                items.append(.item(L("Unpin from This Workspace")) { model.setKept(tab.id, false) })
            } else {
                items.append(.item(L("Pin in This Workspace")) { model.setKept(tab.id, true) })
            }
            // Already one of the favorites (e.g. a new ⌘T tab still at Downloads): nothing to pin
            if !store.isFavorite(tab.currentPath) {
                items.append(.item(L("Pin to Favorite Folders")) { store.pinTab(tab.id, in: workspaceID, view: viewID) })
            }
            // Like moving a browser tab to another space: it leaves this workspace and joins that one, where it is now
            let others = store.state.workspaces.filter { $0.id != workspaceID }
            if !others.isEmpty {
                items.append(.submenu(L("Move to Workspace"), others.map { ws in
                    .item(ws.name, image: WorkspaceTheme.of(id: ws.id).menuIcon) { chrome.moveTab(tab.id, ws.id) }
                }))
            }
            items.append(.item(L("Remove from Workspace")) { model.closeTab(tab.id) })
        }
        return items
    }
}

extension WorkspaceSidebar {
    /// Asks for a new sidebar name in a sheet on this window; the folder itself isn't renamed
    fileprivate func renameTab(_ tab: FolderTab) {
        let model = self.model
        let rename: (String) -> Void = { model.renameTab(tab.id, to: $0) }
        guard let window = NSApp.keyWindow else {
            if let name = Prompt.text(L("Rename Tab"), message: L("Only the name in the sidebar changes; the folder keeps its name."),
                                      initial: tab.title, ok: L("Rename")) { rename(name) }
            return
        }
        Prompt.textSheet(on: window, title: L("Rename Tab"), initial: tab.title, ok: L("Rename"), completion: rename)
    }
}

/// Search field and scope picker at the top of the sidebar, acting on the active pane
struct SidebarSearchSection: View {
    @ObservedObject var model: BrowserModel
    @ObservedObject var chrome: ChromeState

    var body: some View {
        SidebarSearchField(
            text: $model.filter,
            scope: $model.searchScope,
            isSearching: model.isSearching,
            focusToken: chrome.searchFocusToken,
            onSubmit: {
                if model.selection.isEmpty, let first = model.displayItems.first { model.selection = [first.url] }
                chrome.focusFiles()
            },
            onCancel: { chrome.focusFiles() })
            .padding(.top, 2)
            .padding(.bottom, 8)
    }
}

/// Search field at the top of the sidebar: filters the current folder. Esc clears, Return jumps to the first result.
struct SidebarSearchField: View {
    @Binding var text: String
    @Binding var scope: SearchScope
    let isSearching: Bool
    let focusToken: Int
    let onSubmit: () -> Void
    let onCancel: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField(L("Search this folder"), text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($focused)
                    .onSubmit(onSubmit)
                    .onExitCommand {
                        text = ""
                        focused = false
                        onCancel()
                    }
                if text.isEmpty {
                    Text("⌘F")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                } else {
                    Button { text = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help(L("Clear"))
                }
            }
            .frame(height: 30)
            // When there's text, the search scope sits in the same card (instead of the system segmented control)
            if !text.isEmpty {
                HStack(spacing: 2) {
                    scopeTab(L("This Folder"), .folder)
                    scopeTab(L("Subfolders"), .subfolders)
                    if isSearching && scope == .subfolders {
                        ProgressView().controlSize(.mini).padding(.leading, 2)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, -5)
                .padding(.bottom, 4)
                .help(L("“Subfolders” uses Spotlight. Locations not indexed by Spotlight (such as some network drives) won't be found."))
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 9)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(Color.primary.opacity(focused ? 0.11 : 0.06)))
        .animation(.easeOut(duration: 0.12), value: focused)
        .animation(.easeOut(duration: 0.15), value: text.isEmpty)
        .onChange(of: focusToken) { _ in focused = true }
    }

    private func scopeTab(_ title: String, _ value: SearchScope) -> some View {
        Button { scope = value } label: {
            Text(title)
                .font(.system(size: 11, weight: scope == value ? .medium : .regular))
                .foregroundStyle(scope == value ? .primary : .secondary)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(SidebarChip(active: scope == value, hovering: false, radius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The favorite folders as a grid of icon tiles (five to a row): standard folders get recognizable symbols, others their own icon.
/// Hovering shows the name at once; the folder you're in is highlighted, and a dot means it has wandered into a subfolder
/// (click it again, or use 「回到」 in its menu, to go back to where it starts).
struct PinnedFolderTiles: View {
    let tabs: [FolderTab]
    let symbols: [String: String]
    let activeID: UUID?
    let otherPaneID: UUID?
    let onSelect: (FolderTab) -> Void
    let menu: (FolderTab) -> [SidebarMenuEntry]

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(L("Favorite Folders"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
            let columns = min(5, max(4, tabs.count))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns), spacing: 6) {
                ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                    // Names on the outer columns grow inward so the sidebar's edge doesn't cut them off
                    let column = index % columns
                    PinnedFolderTile(tab: tab, isActive: tab.id == activeID, inOtherPane: tab.id == otherPaneID,
                                     labelAlignment: column == 0 ? .topLeading : column == columns - 1 ? .topTrailing : .top,
                                     symbols: symbols,
                                     onSelect: { onSelect(tab) }, menu: { menu(tab) })
                }
            }
        }
    }
}

struct PinnedFolderTile: View {
    let tab: FolderTab
    let isActive: Bool
    let inOtherPane: Bool
    /// Which edge of the tile the hover name lines up with
    var labelAlignment: Alignment = .top
    /// Icons the user picked for favorite folders
    var symbols: [String: String] = [:]
    let onSelect: () -> Void
    let menu: () -> [SidebarMenuEntry]
    @ObservedObject private var places = PlacesMonitor.shared
    @State private var hovering = false
    @State private var menuOpen = false

    private var wandered: Bool { tab.currentPath != tab.rootPath }
    private var name: String { FolderPicker.displayName(tab.rootPath) }

    var body: some View {
        icon
            .opacity(places.folderExists(tab.rootPath) ? 1 : 0.4)
            .frame(maxWidth: .infinity)
            .frame(height: 34)
            .background {
                if isActive {
                    SidebarChip(active: true, hovering: false, radius: 9)
                } else {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.primary.opacity(hovering || menuOpen ? 0.12 : 0.06))
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.primary.opacity(inOtherPane ? 0.25 : 0), lineWidth: 1))
            .overlay(alignment: .bottom) {
                if wandered {
                    Circle().fill(Color.secondary).frame(width: 4, height: 4).padding(.bottom, 3)
                }
            }
            // Click (again to go back to where it starts) and right-click; no dragging, so tiles don't count as rows when reordering the list
            .overlay(SidebarRowDragArea(tab: nil, onClick: onSelect, menu: menu, onMenuOpen: { menuOpen = $0 }))
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
            // Shown right away (the system tooltip takes about a second), above the tile: the list below would cover it
            .overlay(alignment: labelAlignment) {
                if hovering && !menuOpen {
                    Text(wandered ? name + "  " + subpath : name)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background(Capsule().fill(.regularMaterial))
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1)))
                        .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
                        .offset(y: -26)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
            .zIndex(hovering ? 1 : 0)
            .accessibilityLabel(name)
    }

    @ViewBuilder
    private var icon: some View {
        if let symbol = FolderSymbol.symbol(for: tab.rootPath, custom: symbols) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(isActive ? Color.primary : Color.secondary)
        } else {
            Image(nsImage: IconCache.icon(for: URL(fileURLWithPath: tab.rootPath)))
                .resizable()
                .frame(width: 20, height: 20)
        }
    }

    /// e.g. "› src › components"
    private var subpath: String {
        let root = tab.rootPath.hasSuffix("/") ? tab.rootPath : tab.rootPath + "/"
        guard tab.currentPath.hasPrefix(root) else { return "› " + (tab.currentPath as NSString).lastPathComponent }
        return "› " + tab.currentPath.dropFirst(root.count).split(separator: "/").joined(separator: " › ")
    }
}

struct SidebarFolderRow: View {
    let tab: FolderTab
    let isActive: Bool
    /// Inside the split group card (smaller corner radius so it doesn't crowd the outline)
    var grouped = false
    let onSelect: () -> Void
    /// Back to the folder's starting point (like a pinned tab returning to its pinned page)
    var onReturn: () -> Void = {}
    let onClose: () -> Void
    var menu: () -> [SidebarMenuEntry] = { [] }
    /// Its icon picker is open (chosen from its menu)
    var pickingIcon: Binding<Bool> = .constant(false)
    var onPickIcon: (String?) -> Void = { _ in }
    @State private var hovering = false
    /// Context menu open: highlight this row with the same rounded background as hover
    @State private var menuOpen = false

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if let symbol = tab.symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                } else {
                    Image(nsImage: IconCache.icon(for: URL(fileURLWithPath: namePath)))
                        .resizable()
                }
            }
            .frame(width: 18, height: 18)
            .popover(isPresented: pickingIcon, arrowEdge: .trailing) {
                FolderSymbolGrid(selected: tab.symbol, canReset: tab.symbol != nil, onPick: onPickIcon)
            }
            VStack(alignment: .leading, spacing: 0) {
                // Same display name as the path at the top of the file area (e.g. 「下載項目」, "Downloads"), unless it was renamed
                Text(tab.customName ?? FolderPicker.displayName(namePath))
                    .font(.system(size: 13, weight: isActive ? .medium : .regular))
                    .lineLimit(1)
                if wandered {
                    Text(subpath)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
            Spacer(minLength: 0)
            // Wandered into a subfolder: a way back to where this folder starts, visible without hovering so it's discoverable.
            // Clicking the selected row again does the same.
            if wandered {
                returnButton
            }
            if hovering && !tab.anchored {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("Remove from Workspace (doesn't delete the folder itself)"))
            }
        }
        .padding(.horizontal, grouped ? 5 : 8)
        .frame(minHeight: grouped ? 30 : 32)
        .background(SidebarChip(active: isActive, hovering: hovering || menuOpen, radius: grouped ? 7 : 8))
        // Click to select; drag to reorder, or drag onto the file area to split; right-click for the menu. The right side is reserved for the "×" shown on hover.
        .overlay(SidebarRowDragArea(tab: tab, trailingInset: (hovering && !tab.anchored ? 28 : 0) + (wandered ? 24 : 0), onClick: onSelect,
                                    menu: menu, onMenuOpen: { menuOpen = $0 }))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(tab.currentPath)
    }

    /// A pinned folder (favorite or pinned in the workspace) is named after where it was pinned and shows how far it has
    /// wandered from there; a temporary folder is simply named after where it is now, like a browser tab.
    /// A pinned one has no "×" either: it's taken out from its menu, so a stray click doesn't lose it.
    private var namePath: String { tab.anchored ? tab.rootPath : tab.currentPath }
    private var wandered: Bool { tab.anchored && tab.currentPath != tab.rootPath }

    private var returnButton: some View {
        Button(action: onReturn) {
            Image(systemName: "arrow.uturn.backward")
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 18)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.07)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L("Back to “%@”", FolderPicker.displayName(tab.rootPath)))
    }

    /// e.g. "› src › components"
    private var subpath: String {
        let root = tab.rootPath.hasSuffix("/") ? tab.rootPath : tab.rootPath + "/"
        if tab.currentPath.hasPrefix(root) {
            return "› " + tab.currentPath.dropFirst(root.count).split(separator: "/").joined(separator: " › ")
        }
        let home = NSHomeDirectory()
        return tab.currentPath.hasPrefix(home) ? "~" + tab.currentPath.dropFirst(home.count) : tab.currentPath
    }
}

/// Between the folders pinned in the workspace and the temporary ones, like Arc's divider above Today:
/// a hairline, and "Clear" to close every temporary folder (⇧⌘T brings them back)
struct SidebarSectionDivider: View {
    let canClear: Bool
    let onClear: () -> Void
    var onNewGroup: () -> Void = {}
    @State private var hovering = false
    @State private var hoveringNewGroup = false

    var body: some View {
        HStack(spacing: 6) {
            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(height: 1)
            Button(action: onNewGroup) {
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(hoveringNewGroup ? .primary : .secondary)
                    .frame(width: 22, height: 18)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.primary.opacity(hoveringNewGroup ? 0.08 : 0)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hoveringNewGroup = $0 }
            .help(L("New group for temporary folders"))
            if canClear {
                Button(action: onClear) {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 8.5, weight: .bold))
                        Text(L("Clear"))
                            .font(.system(size: 11))
                    }
                    .foregroundStyle(hovering ? .primary : .secondary)
                    .padding(.horizontal, 6)
                    .frame(height: 18)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.primary.opacity(hovering ? 0.08 : 0)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .help(L("Close the folders that aren't pinned in this workspace (⇧⌘T reopens them)"))
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 22)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .animation(.easeOut(duration: 0.12), value: hoveringNewGroup)
    }
}

/// A group's title row among the temporary folders: a disclosure arrow, the group's name and how many folders it has
struct SidebarGroupRow: View {
    let group: TabGroup
    let count: Int
    /// A folder is being dragged over it: dropping puts it in the group
    let isDropTarget: Bool
    let onToggle: () -> Void
    var menu: () -> [SidebarMenuEntry] = { [] }
    @State private var hovering = false
    @State private var menuOpen = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.tertiary)
                .rotationEffect(.degrees(group.collapsed ? 0 : 90))
                .frame(width: 12)
            Image(systemName: group.collapsed ? "folder" : "folder.fill")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            Text(group.name)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
            Spacer(minLength: 0)
            if group.collapsed && count > 0 {
                Text("\(count)")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 8)
        .frame(minHeight: 30)
        .background(SidebarChip(active: isDropTarget, hovering: hovering || menuOpen))
        .background(GroupHeaderAnchor(groupID: group.id))
        .overlay(SidebarRowDragArea(tab: nil, onClick: onToggle, menu: menu, onMenuOpen: { menuOpen = $0 }))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .animation(.easeOut(duration: 0.15), value: group.collapsed)
        .help(group.name)
    }
}

/// Marks a group's title row, so a folder dragged by hand (SidebarRowHandle) can be dropped onto it
struct GroupHeaderAnchor: NSViewRepresentable {
    let groupID: UUID
    func makeNSView(context: Context) -> GroupHeaderAnchorView { GroupHeaderAnchorView() }
    func updateNSView(_ view: GroupHeaderAnchorView, context: Context) { view.groupID = groupID }
}

final class GroupHeaderAnchorView: NSView {
    var groupID: UUID?
    private static let all = NSHashTable<GroupHeaderAnchorView>.weakObjects()

    override init(frame: NSRect) {
        super.init(frame: frame)
        Self.all.add(self)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Only a marker: clicks go to the row
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    static func anchors(in window: NSWindow?) -> [GroupHeaderAnchorView] {
        all.allObjects.filter { $0.window === window && window != nil && $0.groupID != nil && !$0.isHiddenOrHasHiddenAncestor }
    }
}

/// Last row of the workspace's folders: opens a new one at Downloads right away, like ⌘T
struct SidebarAddRow: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "plus")
                .font(.system(size: 12, weight: .medium))
                .frame(width: 18, height: 18)
            Text(L("New Folder Tab"))
                .font(.system(size: 13))
            Spacer(minLength: 0)
            if hovering {
                Text("⌘T")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .frame(minHeight: 32)
        .background(SidebarChip(active: false, hovering: hovering))
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(L("Opens a new folder tab at Downloads to browse from; you can also drag folders in from Finder"))
    }
}

/// Workspace switcher at the bottom of the sidebar: one icon per workspace, the current one highlighted
/// One workspace in the bottom-left switcher. Each is drawn in its own color, and a workspace still on the default folder icon
/// shows its initial instead, so several of them don't look identical. Hovering shows the name right away
/// (the system tooltip takes about a second to appear).
struct WorkspaceSwitchButton: View {
    let workspaceID: UUID
    let name: String
    let theme: WorkspaceTheme
    let isCurrent: Bool
    /// A sidebar folder is being dragged over this button: releasing moves it to this workspace
    var isDropTarget = false
    /// Shown in place of the name for a few seconds after a click (see WorkspaceSidebar.switchWorkspace)
    var notice: String?
    /// The desktop it opens on when it isn't open yet (nil otherwise). Worked out when shown:
    /// whether the workspace is open changes without rebuilding the sidebar
    let location: () -> String?
    /// The full description, for VoiceOver
    let help: () -> String
    /// Right-click "Use on This Desktop"; nil for the current workspace
    var useHere: (() -> Void)?
    let action: () -> Void
    @State private var hovering = false

    private var usesDefaultIcon: Bool { theme.symbol == WorkspaceTheme.symbols[0] }

    var body: some View {
        Button(action: action) {
            Group {
                if usesDefaultIcon, let initial = name.trimmingCharacters(in: .whitespaces).first {
                    Text(String(initial).uppercased())
                        .font(.system(size: 12.5, weight: .bold, design: .rounded))
                } else {
                    Image(systemName: theme.symbol)
                        .font(.system(size: 12, weight: .semibold))
                }
            }
            .foregroundStyle(theme.color.opacity(isCurrent || hovering || isDropTarget ? 1 : 0.7))
            .frame(width: 28, height: 26)
            .background(SidebarChip(active: isCurrent || isDropTarget, hovering: hovering, radius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(theme.color, lineWidth: 1.5)
                .opacity(isDropTarget ? 1 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Lets a folder dragged from the sidebar find this button (the drag is tracked by hand, not system drag-and-drop)
        .background(WorkspaceDropAnchor(workspaceID: workspaceID))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .animation(.easeOut(duration: 0.12), value: isDropTarget)
        // The name itself is drawn by the switcher row (WorkspaceSwitchHint), which keeps it inside the sidebar
        .anchorPreference(key: WorkspaceSwitchHint.Key.self, value: .bounds) { bounds in
            if isDropTarget { return WorkspaceSwitchHint(text: L("Move to “%@”", name), anchor: bounds) }
            if let notice { return WorkspaceSwitchHint(text: notice, anchor: bounds) }
            return hovering ? WorkspaceSwitchHint(text: name, detail: location(), anchor: bounds) : nil
        }
        .modifier(UseHereMenu(action: useHere))
        .accessibilityLabel(help())
    }

    /// The current workspace has nothing to offer, so it gets no context menu at all rather than an empty one
    private struct UseHereMenu: ViewModifier {
        let action: (() -> Void)?

        func body(content: Content) -> some View {
            if let action {
                content.contextMenu { Button(L("Use on This Desktop"), action: action) }
            } else {
                content
            }
        }
    }
}

/// The name of the hovered workspace button, drawn over the whole switcher row instead of on the button:
/// it starts at the button's left edge but slides left when it would run past the sidebar's right edge
/// (where the file area covers it), and truncates if it's wider than the sidebar.
struct WorkspaceSwitchHint {
    let text: String
    /// Dimmed after the text, like the desktop next to the workspace name at the top of the sidebar
    var detail: String?
    let anchor: Anchor<CGRect>

    struct Key: PreferenceKey {
        static var defaultValue: WorkspaceSwitchHint?
        static func reduce(value: inout WorkspaceSwitchHint?, nextValue: () -> WorkspaceSwitchHint?) {
            value = value ?? nextValue()
        }
    }

    struct Overlay: View {
        let hint: WorkspaceSwitchHint?

        var body: some View {
            GeometryReader { proxy in
                if let hint {
                    // The spacer is at most the button's x, and the label takes its width first: the label sits at the button
                    // unless that would push it past the row's end
                    HStack(spacing: 0) {
                        Spacer(minLength: 0).frame(maxWidth: max(0, proxy[hint.anchor].minX))
                        (Text(hint.text) + Text(hint.detail.map { "  " + $0 } ?? "").foregroundColor(.secondary))
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .padding(.horizontal, 8)
                            .frame(height: 22)
                            .background(Capsule().fill(.regularMaterial))
                            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1)))
                            .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
                            .layoutPriority(1)
                        Spacer(minLength: 0)
                    }
                    .frame(width: proxy.size.width, alignment: .leading)
                    .offset(y: -21)
                    .transition(.opacity)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

/// Below the search field: search only this level, or include subfolders (Spotlight)
struct SidebarPlaceRow: View {
    let place: PlacesMonitor.Place
    let isCurrent: Bool
    let onSelect: () -> Void
    let onEject: () -> Void
    var menu: () -> [SidebarMenuEntry] = { [] }
    @State private var hovering = false
    @State private var menuOpen = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: place.symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
            Text(place.name)
                .font(.system(size: 13, weight: isCurrent ? .medium : .regular))
                .lineLimit(1)
            Spacer(minLength: 0)
            if place.ejectable {
                Button(action: onEject) {
                    Image(systemName: "eject.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(hovering ? 1 : 0.55)
                .help(L("Eject “%@”", place.name))
            }
        }
        .padding(.horizontal, 8)
        .frame(minHeight: 28)
        .background(SidebarChip(active: false, hovering: hovering || isCurrent || menuOpen))
        // Click and context menu are handled by the same transparent layer (the right side is reserved for the "Eject" button)
        .overlay(SidebarRowDragArea(tab: nil, trailingInset: place.ejectable ? 28 : 0, onClick: onSelect,
                                    menu: menu, onMenuOpen: { menuOpen = $0 }))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(place.url.path)
    }
}

// MARK: - Dragging sidebar folders

/// Transparent layer over a sidebar folder row that tracks the mouse itself.
/// No movement means a click; movement means a drag, and WorkspaceWindowController decides whether it splits the view or reorders.
/// It bypasses system drag-and-drop and the pasteboard, so dragging onto Finder won't move the real folder.
struct SidebarRowDragArea: NSViewRepresentable {
    /// nil: handles only click and right-click, no dragging (e.g. 「位置」 ("Locations") rows)
    let tab: FolderTab?
    var trailingInset: CGFloat = 0
    let onClick: () -> Void
    var menu: () -> [SidebarMenuEntry] = { [] }
    var onMenuOpen: (Bool) -> Void = { _ in }

    func makeNSView(context: Context) -> SidebarRowHandle { SidebarRowHandle() }

    func updateNSView(_ view: SidebarRowHandle, context: Context) {
        view.tabID = tab?.id
        view.title = tab.map { $0.customName ?? FolderPicker.displayName($0.anchored ? $0.rootPath : $0.currentPath) } ?? ""
        view.iconPath = tab?.rootPath ?? ""
        view.trailingInset = trailingInset
        view.onClick = onClick
        view.makeMenu = menu
        view.onMenuOpen = onMenuOpen
    }
}

enum SidebarMenuEntry {
    case item(String, image: NSImage? = nil, () -> Void)
    case submenu(String, [SidebarMenuEntry])
    case separator

    static func menu(_ entries: [SidebarMenuEntry]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for entry in entries {
            switch entry {
            case .item(let title, let image, let action):
                let item = ClosureMenuItem(title, handler: action)
                item.image = image
                menu.addItem(item)
            case .submenu(let title, let children):
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.submenu = Self.menu(children)
                menu.addItem(item)
            case .separator: menu.addItem(.separator())
            }
        }
        return menu
    }
}

/// Shown above the switcher's "…" while a sidebar folder is dragged onto it: the workspaces that didn't fit as buttons,
/// each a drop target like the buttons (dropping moves the folder there).
/// When they don't all fit the window, it shows as many as fit between two arrows, and scrolls while the folder is held
/// over an arrow (the mouse button is down, so a scroll view's wheel scrolling can't help).
struct WorkspaceOverflowDropList: View {
    let workspaces: [(theme: WorkspaceTheme, workspace: Workspace)]
    let dropTargetID: UUID?
    let maxHeight: CGFloat
    /// -1 or 1 while the folder is over the up or down arrow
    let scroll: Int
    @State private var start = 0

    static let rowHeight: CGFloat = 26
    static let arrowHeight: CGFloat = 18
    /// Row spacing 1pt, padding 4pt on each side
    static func height(rows: Int, arrows: Bool) -> CGFloat {
        let items = rows + (arrows ? 2 : 0)
        return CGFloat(rows) * rowHeight + (arrows ? 2 * arrowHeight : 0) + CGFloat(max(0, items - 1)) + 8
    }

    /// How many rows are shown at once
    static func capacity(count: Int, maxHeight: CGFloat) -> Int {
        guard height(rows: count, arrows: false) > maxHeight else { return count }
        var rows = count - 1
        while rows > 1, height(rows: rows, arrows: true) > maxHeight { rows -= 1 }
        return max(1, rows)
    }

    var body: some View {
        let capacity = Self.capacity(count: workspaces.count, maxHeight: maxHeight)
        let first = min(start, workspaces.count - capacity)
        let scrolls = capacity < workspaces.count
        VStack(alignment: .leading, spacing: 1) {
            if scrolls { arrow("chevron.up", step: -1, enabled: first > 0) }
            ForEach(workspaces[first ..< first + capacity], id: \.workspace.id) { theme, ws in
                HStack(spacing: 7) {
                    Image(systemName: theme.symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.color)
                        .frame(width: 16)
                    Text(ws.name)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 7)
                .frame(height: Self.rowHeight)
                .background(SidebarChip(active: dropTargetID == ws.id, hovering: false, radius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(theme.color, lineWidth: 1.5)
                    .opacity(dropTargetID == ws.id ? 1 : 0))
                .background(WorkspaceDropAnchor(workspaceID: ws.id))
            }
            if scrolls { arrow("chevron.down", step: 1, enabled: first + capacity < workspaces.count) }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
        .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
        .padding(.bottom, 6)
        .background(WorkspaceOverflowAnchor())
        .transition(.opacity)
        .animation(.easeOut(duration: 0.1), value: dropTargetID)
        // One row at a time while the folder stays over an arrow
        .task(id: scroll) {
            while scroll != 0 {
                start = min(max(0, min(start, workspaces.count - capacity) + scroll), workspaces.count - capacity)
                do { try await Task.sleep(nanoseconds: 120_000_000) } catch { break }
            }
        }
    }

    private func arrow(_ symbol: String, step: Int, enabled: Bool) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.secondary)
            .opacity(enabled ? 1 : 0.3)
            .frame(maxWidth: .infinity)
            .frame(height: Self.arrowHeight)
            .background(SidebarChip(active: false, hovering: enabled && scroll == step, radius: 6))
            .background(WorkspaceScrollAnchor(step: step))
    }
}

/// Marks a scroll arrow of the overflow drop list
struct WorkspaceScrollAnchor: NSViewRepresentable {
    let step: Int
    func makeNSView(context: Context) -> WorkspaceDropAnchorView { WorkspaceDropAnchorView() }
    func updateNSView(_ view: WorkspaceDropAnchorView, context: Context) { view.scrollStep = step }
}

/// Marks the switcher's "…" and the list above it: while a dragged folder is over either, the list stays open
struct WorkspaceOverflowAnchor: NSViewRepresentable {
    func makeNSView(context: Context) -> WorkspaceDropAnchorView {
        let view = WorkspaceDropAnchorView()
        view.isOverflow = true
        return view
    }
    func updateNSView(_ view: WorkspaceDropAnchorView, context: Context) {}
}

/// Marks a workspace button at the bottom of the sidebar, so a folder dragged from the sidebar can tell which one it's over
struct WorkspaceDropAnchor: NSViewRepresentable {
    let workspaceID: UUID
    func makeNSView(context: Context) -> WorkspaceDropAnchorView { WorkspaceDropAnchorView() }
    func updateNSView(_ view: WorkspaceDropAnchorView, context: Context) { view.workspaceID = workspaceID }
}

final class WorkspaceDropAnchorView: NSView {
    var workspaceID: UUID?
    /// Marks the switcher's "…" or its drop list instead of a workspace (see WorkspaceOverflowAnchor)
    var isOverflow = false
    /// Marks a scroll arrow of the drop list instead (see WorkspaceScrollAnchor)
    var scrollStep = 0
    private static let all = NSHashTable<WorkspaceDropAnchorView>.weakObjects()

    override init(frame: NSRect) {
        super.init(frame: frame)
        Self.all.add(self)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Only a marker: clicks go to the button
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// All workspace buttons in this window
    static func anchors(in window: NSWindow?) -> [WorkspaceDropAnchorView] {
        all.allObjects.filter { $0.window === window && window != nil && $0.workspaceID != nil && !$0.isHiddenOrHasHiddenAncestor }
    }

    /// The drop list's scroll arrow under point (window coordinates): -1 up, 1 down, 0 none
    static func scrollStep(at point: NSPoint, in window: NSWindow?) -> Int {
        all.allObjects.first {
            $0.scrollStep != 0 && $0.window === window && window != nil && !$0.isHiddenOrHasHiddenAncestor
                && $0.convert($0.bounds, to: nil).contains(point)
        }?.scrollStep ?? 0
    }

    /// Whether point (window coordinates) is over the switcher's "…" or the list of workspaces above it
    static func overflowContains(_ point: NSPoint, in window: NSWindow?) -> Bool {
        all.allObjects.contains {
            $0.isOverflow && $0.window === window && window != nil && !$0.isHiddenOrHasHiddenAncestor
                && $0.convert($0.bounds, to: nil).contains(point)
        }
    }
}

/// Menu item whose action is a closure
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(_ title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func run() { handler() }
}

final class SidebarRowHandle: NSView {
    var tabID: UUID?
    var title = ""
    var iconPath = ""
    var trailingInset: CGFloat = 0
    var onClick: () -> Void = {}
    var makeMenu: () -> [SidebarMenuEntry] = { [] }
    var onMenuOpen: (Bool) -> Void = { _ in }

    private var downPoint: NSPoint?
    private var ghost: NSImageView?
    private var dragging = false
    private static let all = NSHashTable<SidebarRowHandle>.weakObjects()

    override init(frame: NSRect) {
        super.init(frame: frame)
        Self.all.add(self)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// All folder rows in this window
    static func rows(in window: NSWindow?) -> [SidebarRowHandle] {
        all.allObjects.filter { $0.window === window && window != nil && !$0.isHiddenOrHasHiddenAncestor }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        // The "×" button on the right must let SwiftUI receive the click
        let local = convert(point, from: superview)
        return local.x > bounds.width - trailingInset ? nil : hit
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        // ⌃-click = right-click
        if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
        downPoint = event.locationInWindow
        dragging = false
    }

    // The row shows its own context menu instead of the system list (which draws a rectangular outline around the whole row)
    override func rightMouseDown(with event: NSEvent) {
        guard let menu = menu(for: event) else { return }
        onMenuOpen(true)
        NSMenu.popUpContextMenu(menu, with: event, for: self)
        onMenuOpen(false)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let entries = makeMenu()
        guard !entries.isEmpty else { return nil }
        return SidebarMenuEntry.menu(entries)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = downPoint, let id = tabID else { return }
        let p = event.locationInWindow
        if !dragging {
            guard hypot(p.x - start.x, p.y - start.y) > 4 else { return }
            dragging = true
            showGhost()
            watchForEscape()
        }
        moveGhost(to: p)
        controller?.tabDragMoved(id, at: p)
    }

    override func mouseUp(with event: NSEvent) {
        defer { downPoint = nil; dragging = false; removeGhost(); stopWatchingForEscape() }
        guard downPoint != nil else { return }
        if dragging, let id = tabID {
            controller?.tabDragEnded(id, at: event.locationInWindow)
        } else {
            onClick()
        }
    }

    private var escapeMonitor: Any?

    /// Esc cancels the drag. This view is never first responder, so keyDown wouldn't reach it: watch the app's key events while dragging.
    private func watchForEscape() {
        guard escapeMonitor == nil else { return }
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.dragging, event.keyCode == 53 else { return event }
            self.cancelDrag()
            return nil
        }
    }

    private func stopWatchingForEscape() {
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
    }

    private func cancelDrag() {
        dragging = false
        downPoint = nil
        removeGhost()
        stopWatchingForEscape()
        controller?.tabDragCancelled()
    }

    deinit { stopWatchingForEscape() }

    private var controller: WorkspaceWindowController? { window?.windowController as? WorkspaceWindowController }

    // Small card that follows the cursor: folder icon and name

    private func showGhost() {
        guard let root = window?.contentView else { return }
        let image = Self.ghostImage(title: title, icon: IconCache.icon(for: URL(fileURLWithPath: iconPath)))
        let view = NSImageView(image: image)
        view.frame.size = image.size
        view.alphaValue = 0.9
        view.wantsLayer = true
        view.layer?.shadowOpacity = 0.25
        view.layer?.shadowRadius = 6
        view.layer?.shadowOffset = CGSize(width: 0, height: -2)
        root.addSubview(view)
        ghost = view
    }

    private func moveGhost(to point: NSPoint) {
        guard let ghost, let root = ghost.superview else { return }
        let p = root.convert(point, from: nil)
        ghost.setFrameOrigin(NSPoint(x: p.x - 16, y: p.y - ghost.frame.height / 2))
    }

    private func removeGhost() {
        ghost?.removeFromSuperview()
        ghost = nil
    }

    private static func ghostImage(title: String, icon: NSImage) -> NSImage {
        let font = NSFont.systemFont(ofSize: 13, weight: .medium)
        let text = title as NSString
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
        let textSize = text.size(withAttributes: attrs)
        let size = NSSize(width: min(260, ceil(textSize.width) + 46), height: 32)
        return NSImage(size: size, flipped: false) { rect in
            let shape = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
            NSColor.windowBackgroundColor.setFill()
            shape.fill()
            NSColor.separatorColor.setStroke()
            shape.stroke()
            icon.draw(in: NSRect(x: 9, y: (rect.height - 18) / 2, width: 18, height: 18))
            text.draw(with: NSRect(x: 34, y: (rect.height - textSize.height) / 2, width: rect.width - 42, height: textSize.height),
                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
            return true
        }
    }
}

/// Decorative view that doesn't receive mouse events
final class PassthroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
