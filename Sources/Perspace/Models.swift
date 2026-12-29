import Foundation

/// A folder tab. The same real folder can appear in multiple workspaces, but each tab's state is independent.
struct FolderTab: Codable, Identifiable, Equatable {
    var id = UUID()
    var rootPath: String
    var currentPath: String
    var backStack: [String] = []
    var forwardStack: [String] = []
    /// File names selected in the current folder (restored after switching tabs or relaunching the app)
    var selection: [String] = []
    /// One of the favorite folders, pinned to the top of the sidebar in every workspace (like a browser's pinned tab):
    /// its name stays the folder it was pinned at, and it can always go back there. Kept in sync by Workspace.syncPinned.
    var pinned = false
    /// Pinned in this workspace only (like Arc's pinned tabs, as opposed to its Today tabs): listed above the workspace's
    /// other folders, never closed for going unused, and named after the folder it starts at, with a way back there.
    /// The workspace's other folders are temporary, like a browser's ordinary tabs. Unused (false) for pinned favorites.
    var kept = false
    /// A name the user gave it in the sidebar (nil: named after its folder). Not for pinned favorites.
    var customName: String?
    /// An icon the user picked for it in the sidebar (SF Symbol name; nil: the folder's own icon). Not for pinned favorites,
    /// whose icon is AppState.favoriteSymbols.
    var symbol: String?
    /// Last time the folder was selected or browsed in (for closing folders that haven't been used in a while).
    /// nil: not recorded yet, e.g. settings from before this was kept; it then counts as used at the next check.
    var lastUsed: Date?
    /// The group it's listed in, among the workspace's temporary folders (see Workspace.groups). nil: not in a group.
    /// Only for temporary folders; kept when the folder closes, so ⇧⌘T puts it back in its group.
    var groupID: UUID?

    init(path: String, pinned: Bool = false) {
        rootPath = path
        currentPath = path
        self.pinned = pinned
    }

    /// Name in the sidebar and menus: a pinned folder (favorite or pinned in the workspace) keeps the name it was pinned at;
    /// a temporary folder is named after wherever it is now, like a browser tab
    var title: String { customName ?? folderTitle }
    /// The name it would have without a custom one
    var folderTitle: String { anchored ? rootTitle : Self.name(of: currentPath) }
    /// Named after the folder it starts at, which it can always go back to: pinned favorites and folders pinned in a workspace
    var anchored: Bool { pinned || kept }
    var rootTitle: String { Self.name(of: rootPath) }

    /// Whole seconds: settings are saved with ISO 8601 dates, so a stored date reads back the same
    static func stamp(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }

    private static func name(of path: String) -> String {
        let name = (path as NSString).lastPathComponent
        return name.isEmpty ? path : name
    }
}

/// A group of temporary folders in the sidebar (like a folder of tabs in Arc). Its folders are listed under it, in the order
/// they have in the workspace; groups come first among the temporary folders, in this order, then the folders in no group.
struct TabGroup: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var collapsed = false
}

struct Workspace: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var tabs: [FolderTab] = []
    var activeTabID: UUID?
    /// Folder shown in the right pane of a split view. nil means no split; never equal to activeTabID.
    var splitTabID: UUID?
    /// Accent color (#RRGGBB, any custom color). nil means not chosen yet; a default is assigned by workspace order.
    var colorHex: String?
    /// Intensity of the window frame tint, 0...1. nil uses the default.
    var tintStrength: Double?
    /// Icon (SF Symbol name). nil uses the default icon.
    var symbol: String?
    /// Window background transparency, 0...1 (0 is the original opaque look). nil means 0.
    var transparency: Double?
    /// Groups of temporary folders, in sidebar order. A group stays (even empty) until it's ungrouped.
    var groups: [TabGroup] = []

    /// The workspace's own folders, below the pinned favorites
    var ownTabs: [FolderTab] { tabs.filter { !$0.pinned } }

    /// Makes the pinned tabs match the favorite folders, in their order and ahead of the workspace's own folders.
    /// A pinned tab keeps its browsing state; a new favorite reuses one of this workspace's own tabs at that folder if there is one
    /// (so it isn't listed twice), otherwise a fresh tab is added. Tabs of folders no longer in the favorites are removed.
    mutating func syncPinned(_ favorites: [String]) {
        var rest = tabs
        var pinnedTabs: [FolderTab] = []
        for path in favorites {
            if let i = rest.firstIndex(where: { $0.pinned && $0.rootPath == path })
                ?? rest.firstIndex(where: { !$0.pinned && $0.rootPath == path }) {
                var tab = rest.remove(at: i)
                tab.pinned = true
                tab.kept = false
                tab.groupID = nil
                // A favorite looks the same in every workspace: its icon is AppState.favoriteSymbols
                tab.customName = nil
                tab.symbol = nil
                pinnedTabs.append(tab)
            } else {
                pinnedTabs.append(FolderTab(path: path, pinned: true))
            }
        }
        let synced = pinnedTabs + rest.filter { !$0.pinned }
        guard synced != tabs else { return }
        tabs = synced
        fixActiveTabs()
    }

    /// Keeps "activeTabID always exists and splitTabID differs from it" after tabs were removed:
    /// if the left pane's folder is gone, the right pane's moves to the left and the split ends
    mutating func fixActiveTabs() {
        let ids = Set(tabs.map(\.id))
        if let split = splitTabID, !ids.contains(split) || split == activeTabID { splitTabID = nil }
        if activeTabID.map({ !ids.contains($0) }) ?? true {
            activeTabID = splitTabID ?? tabs.first?.id
            splitTabID = nil
        }
    }

    /// Names a folder in the sidebar (like renaming a pinned tab in Arc); nil, empty, or its folder's own name goes back to that
    mutating func setCustomName(_ id: UUID, _ name: String?) {
        guard let i = tabs.firstIndex(where: { $0.id == id }), !tabs[i].pinned else { return }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        tabs[i].customName = trimmed.isEmpty || trimmed == tabs[i].folderTitle ? nil : trimmed
    }

    /// Picks a folder's sidebar icon (SF Symbol name); nil goes back to the folder's own icon
    mutating func setSymbol(_ id: UUID, _ symbol: String?) {
        guard let i = tabs.firstIndex(where: { $0.id == id }), !tabs[i].pinned else { return }
        tabs[i].symbol = symbol
    }

    /// The folders pinned in this workspace (below the favorites)
    var keptTabs: [FolderTab] { tabs.filter { !$0.pinned && $0.kept } }
    /// The workspace's temporary folders (below the ones pinned in it)
    var temporaryTabs: [FolderTab] { tabs.filter { !$0.pinned && !$0.kept } }

    /// Keeps the sections in order after a reorder: pinned favorites, then folders pinned in this workspace, then temporary ones
    /// (each group's, in group order, then those in no group), without changing the order inside each section.
    /// Also takes folders out of groups they can't be in: a pinned one, or a group that's gone.
    mutating func keepPinnedFirst() {
        let groupIDs = Set(groups.map(\.id))
        for i in tabs.indices {
            if let g = tabs[i].groupID, tabs[i].pinned || tabs[i].kept || !groupIDs.contains(g) { tabs[i].groupID = nil }
        }
        let rank = Dictionary(uniqueKeysWithValues: groups.enumerated().map { ($1.id, $0) })
        let loose = groups.count
        let key: (FolderTab) -> Int = { t in t.groupID.flatMap { rank[$0] } ?? loose }
        let temporary = temporaryTabs.enumerated()
            .sorted { (key($0.element), $0.offset) < (key($1.element), $1.offset) }
            .map(\.element)
        let ordered = tabs.filter(\.pinned) + keptTabs + temporary
        if ordered != tabs { tabs = ordered }
    }

    // MARK: Groups

    /// Adds a group at the end of the groups, with these temporary folders in it. Returns its id.
    @discardableResult
    mutating func addGroup(named name: String, with tabIDs: [UUID] = []) -> UUID {
        let group = TabGroup(name: Self.groupName(name))
        groups.append(group)
        for id in tabIDs { setGroup(id, group.id) }
        keepPinnedFirst()
        return group.id
    }

    /// Where the folders in no group start (right after the last grouped one)
    private var looseStart: Int {
        (tabs.lastIndex { $0.groupID != nil }).map { $0 + 1 } ?? tabs.firstIndex { !$0.pinned && !$0.kept } ?? tabs.count
    }

    /// Puts a temporary folder in a group (at its end, opening the group), or takes it out with nil (to the top of the folders in no group)
    mutating func setGroup(_ tabID: UUID, _ groupID: UUID?) {
        guard let i = tabs.firstIndex(where: { $0.id == tabID }), !tabs[i].pinned, !tabs[i].kept, tabs[i].groupID != groupID
        else { return }
        if let groupID, !groups.contains(where: { $0.id == groupID }) { return }
        var tab = tabs.remove(at: i)
        tab.groupID = groupID
        if groupID == nil { tabs.insert(tab, at: looseStart) } else { tabs.append(tab) }
        if let g = groups.firstIndex(where: { $0.id == groupID }) { groups[g].collapsed = false }
        keepPinnedFirst()
    }

    mutating func renameGroup(_ id: UUID, to name: String) {
        guard let g = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[g].name = Self.groupName(name)
    }

    mutating func setGroupCollapsed(_ id: UUID, _ collapsed: Bool) {
        guard let g = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[g].collapsed = collapsed
    }

    /// Removes a group; its folders stay, at the top of the folders in no group
    mutating func ungroup(_ id: UUID) {
        guard groups.contains(where: { $0.id == id }) else { return }
        groups.removeAll { $0.id == id }
        let members = tabs.filter { $0.groupID == id }.map { t -> FolderTab in var t = t; t.groupID = nil; return t }
        tabs.removeAll { $0.groupID == id }
        tabs.insert(contentsOf: members, at: looseStart)
        keepPinnedFirst()
    }

    /// Moves a group before the group at index (index is the position before the move; the count means the end)
    mutating func moveGroup(_ id: UUID, toIndex index: Int) {
        guard let from = groups.firstIndex(where: { $0.id == id }) else { return }
        groups.move(fromOffsets: IndexSet(integer: from), toOffset: max(0, min(index, groups.count)))
        keepPinnedFirst()
    }

    func tabs(in groupID: UUID) -> [FolderTab] { tabs.filter { $0.groupID == groupID } }

    private static func groupName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? L("New Group") : trimmed
    }

    /// Pins one of the workspace's own folders in it, or makes it temporary again. A pinned one starts from the folder it is
    /// in now (its history stays), at the end of the pinned section; one made temporary goes to the top of the temporary ones.
    mutating func setKept(_ id: UUID, _ kept: Bool) {
        guard let i = tabs.firstIndex(where: { $0.id == id }), !tabs[i].pinned, tabs[i].kept != kept else { return }
        var tab = tabs.remove(at: i)
        tab.kept = kept
        if kept { tab.rootPath = tab.currentPath; tab.groupID = nil }
        let sectionStart = tabs.prefix { $0.pinned }.count
        let keptEnd = sectionStart + tabs.dropFirst(sectionStart).prefix { $0.kept }.count
        // Pinned: end of the pinned ones. Made temporary: top of the folders in no group (below the groups)
        tabs.insert(tab, at: kept ? keptEnd : max(keptEnd, looseStart))
        keepPinnedFirst()
    }

    /// Records that a folder was just used. Skipped when it was already recorded in the last minute,
    /// so browsing around doesn't rewrite the date on every click.
    mutating func markUsed(_ id: UUID?, at now: Date = Date()) {
        guard let id, let i = tabs.firstIndex(where: { $0.id == id }) else { return }
        if let last = tabs[i].lastUsed, now.timeIntervalSince(last) < 60, now >= last { return }
        tabs[i].lastUsed = FolderTab.stamp(now)
    }

    /// Removes a folder tab while keeping the invariant "activeTabID always exists and splitTabID differs from it"
    mutating func removeTab(_ id: UUID) {
        tabs.removeAll { $0.id == id }
        if splitTabID == id { splitTabID = nil }
        if activeTabID == id || !tabs.contains(where: { $0.id == activeTabID }) {
            // The left pane's folder was removed: move the right pane's folder to the left and end the split
            activeTabID = splitTabID ?? tabs.first?.id
            splitTabID = nil
        }
    }
}

/// A folder taken out of a workspace (by hand or because it went unused), kept so it can be reopened (⇧⌘T)
struct ClosedFolder: Codable, Equatable, Identifiable {
    /// The folder as the workspace itself had it
    var tab: FolderTab
    var workspaceID: UUID
    var closedAt: Date
    /// Where each further desktop's window had browsed to in it, so each gets its own place back on reopening
    var viewPositions: [ViewPlace] = []
    var id: UUID { tab.id }

    struct ViewPlace: Codable, Equatable {
        var viewID: UUID
        var position: TabPosition
    }

    init(tab: FolderTab, workspaceID: UUID, closedAt: Date, viewPositions: [ViewPlace] = []) {
        self.tab = tab
        self.workspaceID = workspaceID
        self.closedAt = closedAt
        self.viewPositions = viewPositions
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tab = try c.decode(FolderTab.self, forKey: .tab)
        workspaceID = try c.decode(UUID.self, forKey: .workspaceID)
        closedAt = c.lenient(Date.self, forKey: .closedAt) ?? Date()
        viewPositions = c.lenient(LossyArray<ViewPlace>.self, forKey: .viewPositions)?.elements ?? []
    }
}

/// Clues used to identify a macOS desktop (Space).
/// spaceUUID is expected to survive reboots; if it's empty or doesn't match, fall back to "display + desktop index".
struct SpaceKey: Codable, Hashable {
    var spaceUUID: String
    var displayUUID: String
    var index: Int
}

struct SpaceBinding: Codable, Equatable {
    var workspaceID: UUID
    var key: SpaceKey
    var lastSeen: Date
    /// The WorkspaceView this desktop's window browses with; nil browses the workspace itself.
    /// A workspace can be open on several desktops: the first one uses the workspace, each further one its own view.
    var viewID: UUID? = nil
}

/// Where one window of a workspace is browsing, for a workspace open on more than one desktop.
/// The folder list and everything else about the workspace is shared; each further desktop's window keeps its own
/// selected folders (left and right pane) and the place it has browsed to in each folder.
struct WorkspaceView: Codable, Equatable, Identifiable {
    var id = UUID()
    var workspaceID: UUID
    var activeTabID: UUID?
    var splitTabID: UUID?
    var positions: [TabPosition] = []

    /// Starts where the workspace is now
    init(copying workspace: Workspace) {
        workspaceID = workspace.id
        take(from: workspace)
    }

    /// The workspace as this window sees it. A folder added from another desktop's window starts at its own folder here.
    func apply(to workspace: inout Workspace) {
        let byTab = Dictionary(positions.map { ($0.tabID, $0) }, uniquingKeysWith: { first, _ in first })
        for i in workspace.tabs.indices {
            let p = byTab[workspace.tabs[i].id] ?? TabPosition(tabID: workspace.tabs[i].id, currentPath: workspace.tabs[i].rootPath)
            workspace.tabs[i].currentPath = p.currentPath
            workspace.tabs[i].backStack = p.backStack
            workspace.tabs[i].forwardStack = p.forwardStack
            workspace.tabs[i].selection = p.selection
        }
        workspace.activeTabID = activeTabID
        workspace.splitTabID = splitTabID
        workspace.fixActiveTabs()
    }

    mutating func take(from workspace: Workspace) {
        activeTabID = workspace.activeTabID
        splitTabID = workspace.splitTabID
        positions = workspace.tabs.map {
            TabPosition(tabID: $0.id, currentPath: $0.currentPath, backStack: $0.backStack,
                        forwardStack: $0.forwardStack, selection: $0.selection)
        }
    }
}

/// One folder tab's browsing state inside a WorkspaceView
struct TabPosition: Codable, Equatable {
    var tabID: UUID
    var currentPath: String
    var backStack: [String] = []
    var forwardStack: [String] = []
    var selection: [String] = []
}

struct AppState: Codable, Equatable {
    /// Settings file format version written by this version of the app
    static let currentSchemaVersion = 1
    var schemaVersion = AppState.currentSchemaVersion
    var workspaces: [Workspace] = []
    var bindings: [SpaceBinding] = []
    var ignoredSpaces: [SpaceKey] = []
    var defaultFolders: [String] = [
        NSHomeDirectory() + "/Downloads",
        NSHomeDirectory() + "/Documents",
    ]
    var askOnUnboundDesktop = true
    /// Switching to a desktop that has a workspace opens its window by itself. Off: it waits until the user calls it up (⌥Space, menu bar)
    var autoOpenWorkspaces = false
    /// Favorite folders: pinned to the top of the sidebar in every workspace (see Workspace.syncPinned).
    /// defaultFolders is from before favorites were pinned everywhere ("added to new workspaces"); now only merged into the favorites when reading old settings.
    var favoriteFolders: [String] = [
        NSHomeDirectory() + "/Downloads",
        NSHomeDirectory() + "/Documents",
        NSHomeDirectory() + "/Desktop",
        NSHomeDirectory(),
    ]
    /// Icons the user picked for favorite folders (path → SF Symbol name); a folder without one uses its standard symbol or its own icon
    var favoriteSymbols: [String: String] = [:]
    /// Version of the welcome tour the user has finished. nil means never seen (fresh install).
    var onboardingVersion: Int?
    /// Browsing state of the windows on a workspace's further desktops (see SpaceBinding.viewID)
    var views: [WorkspaceView] = []
    /// A workspace's own folders not used for this many hours are closed. nil: never (the default)
    var autoCloseHours: Int?
    /// Folders closed recently, newest first, so they can be reopened
    var recentlyClosed: [ClosedFolder] = []
    /// How to find the folders above again after they're renamed or moved (by path; see FolderFollower)
    var folderBookmarks: [String: FolderBookmark] = [:]
    /// Files kept on the shelf, shared by every workspace (see Shelf)
    var shelf: [ShelfItem] = []

    static let recentlyClosedLimit = 30
    /// Choices offered in Settings, in hours; 0 means never
    static let autoCloseChoices = [0, 12, 24, 24 * 7, 24 * 30]
}

extension AppState {
    mutating func syncPinnedTabs() {
        for i in workspaces.indices { workspaces[i].syncPinned(favoriteFolders) }
    }

    /// The workspace as the window using this view sees it; with no view (or one that's gone), the workspace itself
    func workspace(_ id: UUID, view viewID: UUID? = nil) -> Workspace? {
        guard var ws = workspaces.first(where: { $0.id == id }) else { return nil }
        if let viewID, let view = views.first(where: { $0.id == viewID && $0.workspaceID == id }) { view.apply(to: &ws) }
        return ws
    }

    /// Changes a workspace from one window. Through a view, where that window is browsing goes to the view;
    /// everything else (folders added, removed, reordered, renamed…) goes to the workspace, so every desktop's window sees it,
    /// and folders that were already there keep the other windows' places.
    mutating func updateWorkspace(_ id: UUID, view viewID: UUID? = nil, _ body: (inout Workspace) -> Void) {
        guard let w = workspaces.firstIndex(where: { $0.id == id }) else { return }
        guard let viewID, let v = views.firstIndex(where: { $0.id == viewID && $0.workspaceID == id }) else {
            body(&workspaces[w])
            return
        }
        var seen = workspaces[w]
        views[v].apply(to: &seen)
        body(&seen)
        views[v].take(from: seen)

        let before = workspaces[w]
        let previous = Dictionary(before.tabs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var shared = seen
        shared.tabs = seen.tabs.map { tab in
            guard let old = previous[tab.id] else { return tab }
            var t = tab
            t.currentPath = old.currentPath
            t.backStack = old.backStack
            t.forwardStack = old.forwardStack
            t.selection = old.selection
            return t
        }
        shared.activeTabID = before.activeTabID
        shared.splitTabID = before.splitTabID
        shared.fixActiveTabs()
        workspaces[w] = shared
    }

    // MARK: Closing and reopening folders

    /// Takes one of a workspace's own folders out and keeps it for reopening, with the place every window had in it
    /// (pinned favorites aren't closed this way). The workspace's other windows store where they are now,
    /// so they don't jump back to the folder should it be reopened later.
    @discardableResult
    mutating func closeTab(_ tabID: UUID, in workspaceID: UUID, view viewID: UUID? = nil, at now: Date = Date(),
                           keeping limit: Int = AppState.recentlyClosedLimit) -> Bool {
        guard let tab = workspaces.first(where: { $0.id == workspaceID })?.tabs.first(where: { $0.id == tabID }),
              !tab.pinned else { return false }
        let places = views.filter { $0.workspaceID == workspaceID }.compactMap { v in
            v.positions.first { $0.tabID == tabID }.map { ClosedFolder.ViewPlace(viewID: v.id, position: $0) }
        }
        updateWorkspace(workspaceID, view: viewID) { $0.removeTab(tabID) }
        settleViews(of: workspaceID)
        recordClosed(tab, from: workspaceID, places: places, at: now, keeping: limit)
        return true
    }

    /// Arc's "Clear": closes all of a workspace's temporary folders, keeping each for reopening. They're closed from the bottom up,
    /// so ⇧⌘T brings them back top first, in their order. Returns how many were closed.
    @discardableResult
    mutating func closeTemporaryTabs(in workspaceID: UUID, view viewID: UUID? = nil, at now: Date = Date()) -> Int {
        guard let ws = workspaces.first(where: { $0.id == workspaceID }) else { return 0 }
        var closed = 0
        // However many there are, every folder of one Clear stays reopenable (the usual limit applies again at the next close)
        let limit = max(Self.recentlyClosedLimit, ws.temporaryTabs.count)
        for tab in ws.temporaryTabs.reversed() where closeTab(tab.id, in: workspaceID, view: viewID, at: now, keeping: limit) { closed += 1 }
        return closed
    }

    /// Keeps a closed folder for reopening, newest first, up to recentlyClosedLimit
    mutating func recordClosed(_ tab: FolderTab, from workspaceID: UUID, places: [ClosedFolder.ViewPlace] = [], at now: Date = Date(),
                               keeping limit: Int = AppState.recentlyClosedLimit) {
        guard !tab.pinned else { return }
        recentlyClosed.removeAll { $0.id == tab.id }
        recentlyClosed.insert(ClosedFolder(tab: tab, workspaceID: workspaceID, closedAt: FolderTab.stamp(now), viewPositions: places), at: 0)
        if recentlyClosed.count > limit { recentlyClosed.removeLast(recentlyClosed.count - limit) }
    }

    /// Stores each of a workspace's further windows as it now sees the workspace, dropping folders that left it
    mutating func settleViews(of workspaceID: UUID) {
        guard let ws = workspaces.first(where: { $0.id == workspaceID }) else { return }
        for v in views.indices where views[v].workspaceID == workspaceID {
            var seen = ws
            views[v].apply(to: &seen)
            views[v].take(from: seen)
        }
    }

    /// Brings back a closed folder of this workspace (the one with this id, or the most recently closed one) and shows it
    /// in the given window's pane. It comes back where it was, in every window that had it, counted as used now.
    /// Returns the folder's id, or nil when there was nothing to reopen.
    @discardableResult
    mutating func reopenClosedFolder(_ id: UUID? = nil, in workspaceID: UUID, view viewID: UUID? = nil,
                                     select key: WritableKeyPath<Workspace, UUID?> = \.activeTabID, at now: Date = Date()) -> UUID? {
        guard let w = workspaces.firstIndex(where: { $0.id == workspaceID }),
              let i = recentlyClosed.firstIndex(where: { $0.workspaceID == workspaceID && (id == nil || $0.id == id) }) else { return nil }
        let closed = recentlyClosed.remove(at: i)
        var tab = closed.tab
        // Already open again some other way (shouldn't happen): reopen it as a separate folder
        if workspaces.contains(where: { $0.tabs.contains { $0.id == tab.id } }) { tab.id = UUID() }
        tab.lastUsed = FolderTab.stamp(now)
        let places = Dictionary(closed.viewPositions.map { ($0.viewID, $0.position) }, uniquingKeysWith: { first, _ in first })
        // The window reopening it sees its own place; the workspace keeps the shared one
        var shown = tab
        if let viewID, let p = places[viewID] {
            shown.currentPath = p.currentPath
            shown.backStack = p.backStack
            shown.forwardStack = p.forwardStack
            shown.selection = p.selection
        }
        let tabID = tab.id
        updateWorkspace(workspaceID, view: viewID) { ws in
            ws.tabs.append(shown)
            ws.keepPinnedFirst() // A folder that was pinned in the workspace goes back among the pinned ones
            ws[keyPath: key] = tabID
        }
        if viewID != nil, let t = workspaces[w].tabs.firstIndex(where: { $0.id == tabID }) {
            workspaces[w].tabs[t] = tab
        }
        // Every other window that had it gets its place back
        for v in views.indices where views[v].workspaceID == workspaceID && views[v].id != viewID {
            guard var p = places[views[v].id] else { continue }
            p.tabID = tabID
            views[v].positions.removeAll { $0.tabID == tabID }
            views[v].positions.append(p)
        }
        return tabID
    }

    /// Closes a workspace's temporary folders that haven't been used for autoCloseHours, keeping them for reopening.
    /// Never closes pinned favorites, folders pinned in the workspace, or a folder shown in a window (either pane, on any desktop); those count as used now.
    /// A folder with no recorded use also counts as used now, so turning this on never closes everything at once.
    /// Also forgets closed folders of deleted workspaces. Returns how many folders were closed.
    @discardableResult
    mutating func closeStaleTabs(now: Date = Date()) -> Int {
        let workspaceIDs = Set(workspaces.map(\.id))
        recentlyClosed.removeAll { !workspaceIDs.contains($0.workspaceID) }
        guard let hours = autoCloseHours, hours > 0 else { return 0 }
        let cutoff = now.addingTimeInterval(-Double(hours) * 3600)
        let stamp = FolderTab.stamp(now)
        var closed = 0
        for w in workspaces.indices {
            let id = workspaces[w].id
            var showing = Set([workspaces[w].activeTabID, workspaces[w].splitTabID].compactMap { $0 })
            for v in views where v.workspaceID == id {
                showing.formUnion([v.activeTabID, v.splitTabID].compactMap { $0 })
            }
            var stale: [FolderTab] = []
            for i in workspaces[w].tabs.indices where !workspaces[w].tabs[i].pinned && !workspaces[w].tabs[i].kept {
                let tab = workspaces[w].tabs[i]
                if showing.contains(tab.id) || tab.lastUsed == nil {
                    if tab.lastUsed != stamp { workspaces[w].tabs[i].lastUsed = stamp }
                } else if let used = tab.lastUsed, used < cutoff {
                    stale.append(tab)
                }
            }
            for tab in stale {
                if closeTab(tab.id, in: id, at: now) { closed += 1 }
            }
        }
        return closed
    }

    /// Moves one of a workspace's own folders to another workspace, like moving a browser tab to another space.
    /// The folder keeps the place the moving window browsed to, with its history and selection, and goes to the end of
    /// the target's own folders. Pinned favorites are in every workspace already, so they don't move. Returns whether it moved.
    @discardableResult
    mutating func moveTab(_ tabID: UUID, from sourceID: UUID, view viewID: UUID? = nil, to targetID: UUID) -> Bool {
        guard sourceID != targetID,
              let t = workspaces.firstIndex(where: { $0.id == targetID }),
              let tab = workspace(sourceID, view: viewID)?.tabs.first(where: { $0.id == tabID }),
              !tab.pinned else { return false }
        updateWorkspace(sourceID, view: viewID) { $0.removeTab(tabID) }
        // The source's other windows forget the folder: their place in it, and showing it in either pane
        // (stored, so they don't jump back to it should it return later)
        if let source = workspaces.first(where: { $0.id == sourceID }) {
            for v in views.indices where views[v].workspaceID == sourceID {
                var seen = source
                views[v].apply(to: &seen)
                views[v].take(from: seen)
            }
        }
        workspaces[t].tabs.append(tab)
        workspaces[t].keepPinnedFirst() // A folder pinned in its workspace stays pinned, at the end of the target's pinned ones
        workspaces[t].fixActiveTabs()
        // The target's further windows start where the folder was too, rather than back at its own folder
        for v in views.indices where views[v].workspaceID == targetID {
            views[v].positions.append(TabPosition(tabID: tab.id, currentPath: tab.currentPath, backStack: tab.backStack,
                                                  forwardStack: tab.forwardStack, selection: tab.selection))
        }
        return true
    }

    /// Drops views no desktop uses any more (their desktop was unbound, or their workspace deleted).
    /// Views of windows still open are kept: the window would otherwise fall back to the workspace's own place and mirror another desktop's window.
    mutating func pruneViews(keeping open: Set<UUID> = []) {
        let used = Set(bindings.compactMap(\.viewID)).union(open)
        let workspaceIDs = Set(workspaces.map(\.id))
        views.removeAll { !used.contains($0.id) || !workspaceIDs.contains($0.workspaceID) }
    }
}

extension AppState {
    /// Lenient decoding: old settings files stay readable after fields are added.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppState()
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? d.schemaVersion
        // A broken entry only skips that entry, instead of making the whole file unreadable and every workspace disappear
        workspaces = c.lenient(LossyArray<Workspace>.self, forKey: .workspaces)?.elements ?? []
        bindings = c.lenient(LossyArray<SpaceBinding>.self, forKey: .bindings)?.elements ?? []
        ignoredSpaces = c.lenient(LossyArray<SpaceKey>.self, forKey: .ignoredSpaces)?.elements ?? []
        defaultFolders = c.lenient([String].self, forKey: .defaultFolders) ?? d.defaultFolders
        askOnUnboundDesktop = c.lenient(Bool.self, forKey: .askOnUnboundDesktop) ?? true
        autoOpenWorkspaces = c.lenient(Bool.self, forKey: .autoOpenWorkspaces) ?? false
        var favorites = c.lenient([String].self, forKey: .favoriteFolders) ?? d.favoriteFolders
        // Older default folders are always in the favorites too
        for path in defaultFolders where !favorites.contains(path) { favorites.insert(path, at: 0) }
        favoriteFolders = favorites
        favoriteSymbols = c.lenient([String: String].self, forKey: .favoriteSymbols) ?? [:]
        // People who were already using the app before the tour shipped (they have workspaces) don't need to see it
        onboardingVersion = c.lenient(Int.self, forKey: .onboardingVersion) ?? (workspaces.isEmpty ? nil : 1)
        views = c.lenient(LossyArray<WorkspaceView>.self, forKey: .views)?.elements ?? []
        autoCloseHours = c.lenient(Int.self, forKey: .autoCloseHours)
        recentlyClosed = c.lenient(LossyArray<ClosedFolder>.self, forKey: .recentlyClosed)?.elements ?? []
        folderBookmarks = (c.lenient([String: Lossy<FolderBookmark>].self, forKey: .folderBookmarks) ?? [:]).compactMapValues(\.value)
        shelf = c.lenient(LossyArray<ShelfItem>.self, forKey: .shelf)?.elements ?? []
        pruneViews()
    }
}

/// Number of broken entries skipped during decoding (Store uses it to decide whether to back up the original file first). Only used on the main thread while loading settings.
var lossyDecodeSkipped = 0

extension KeyedDecodingContainer {
    /// Leniently decodes one field: returns nil if the field is missing; also returns nil if it's present but unreadable (wrong type, etc.),
    /// and records a "skip" so Store backs up the original before saving, rather than silently overwriting it with defaults.
    func lenient<T: Decodable>(_ type: T.Type, forKey key: Key) -> T? {
        do {
            return try decodeIfPresent(type, forKey: key)
        } catch {
            lossyDecodeSkipped += 1
            return nil
        }
    }
}

/// One value that may be broken: it's skipped (nil) without affecting the values around it
struct Lossy<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
        if value == nil { lossyDecodeSkipped += 1 }
    }
}

/// Array decoded element by element: broken elements are skipped
struct LossyArray<Element: Decodable>: Decodable {
    var elements: [Element]

    /// Accepts anything (without reading the content); used to skip one element
    private struct Skip: Decodable { init(from decoder: Decoder) throws {} }

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        var result: [Element] = []
        while !c.isAtEnd {
            if let value = try? c.decode(Element.self) {
                result.append(value)
            } else {
                lossyDecodeSkipped += 1
                // Skip this element and continue; if even skipping fails, stop to avoid an infinite loop
                if (try? c.decode(Skip.self)) == nil { break }
            }
        }
        elements = result
    }
}

// Lenient decoding: old settings files stay readable after fields are added or removed; an entry only counts as broken when a truly required field is missing.
extension FolderTab {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let current = try c.decodeIfPresent(String.self, forKey: .currentPath)
        guard let root = try c.decodeIfPresent(String.self, forKey: .rootPath) ?? current else {
            throw DecodingError.keyNotFound(CodingKeys.rootPath, .init(codingPath: c.codingPath, debugDescription: "rootPath"))
        }
        id = c.lenient(UUID.self, forKey: .id) ?? UUID()
        rootPath = root
        currentPath = current ?? root
        backStack = c.lenient([String].self, forKey: .backStack) ?? []
        forwardStack = c.lenient([String].self, forKey: .forwardStack) ?? []
        selection = c.lenient([String].self, forKey: .selection) ?? []
        pinned = c.lenient(Bool.self, forKey: .pinned) ?? false
        kept = c.lenient(Bool.self, forKey: .kept) ?? false
        customName = c.lenient(String.self, forKey: .customName)
        symbol = c.lenient(String.self, forKey: .symbol)
        lastUsed = c.lenient(Date.self, forKey: .lastUsed)
        groupID = c.lenient(UUID.self, forKey: .groupID)
    }
}

extension Workspace {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id) // Bindings are matched by id; a workspace without an id is unusable
        name = c.lenient(String.self, forKey: .name) ?? L("Workspace")
        tabs = c.lenient(LossyArray<FolderTab>.self, forKey: .tabs)?.elements ?? []
        let tabIDs = Set(tabs.map(\.id))
        let active = c.lenient(UUID.self, forKey: .activeTabID)
        activeTabID = active.flatMap { tabIDs.contains($0) ? $0 : nil } ?? tabs.first?.id
        let split = c.lenient(UUID.self, forKey: .splitTabID)
        splitTabID = split.flatMap { tabIDs.contains($0) && $0 != activeTabID ? $0 : nil }
        colorHex = c.lenient(String.self, forKey: .colorHex)
        tintStrength = c.lenient(Double.self, forKey: .tintStrength)
        symbol = c.lenient(String.self, forKey: .symbol)
        transparency = c.lenient(Double.self, forKey: .transparency)
        groups = c.lenient(LossyArray<TabGroup>.self, forKey: .groups)?.elements ?? []
        keepPinnedFirst() // Folders in a group that's gone (or a damaged file): out of it, in order
    }
}

extension TabGroup {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = c.lenient(String.self, forKey: .name) ?? L("New Group")
        collapsed = c.lenient(Bool.self, forKey: .collapsed) ?? false
    }
}

extension SpaceBinding {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        workspaceID = try c.decode(UUID.self, forKey: .workspaceID)
        key = try c.decode(SpaceKey.self, forKey: .key)
        lastSeen = c.lenient(Date.self, forKey: .lastSeen) ?? Date()
        viewID = c.lenient(UUID.self, forKey: .viewID)
    }
}
