import AppKit
import Combine
import Foundation

struct FileItem: Identifiable, Hashable {
    let url: URL
    let name: String
    /// A folder you can navigate into (packages such as .app don't count)
    let isDirectory: Bool
    let isPackage: Bool
    let modified: Date?
    /// Size of a regular file; folder and package sizes are computed separately by FolderSizer
    let size: Int64?
    let kind: String
    let isHidden: Bool
    /// When searching subfolders: the containing folder (relative to the search root); nil in a normal listing
    var location: String?
    /// Rank after sorting by name (localizedStandardCompare), computed while reading the folder in the background.
    /// Sorting just compares integers, avoiding repeated expensive string comparisons on the main thread.
    let nameRank: Int
    var id: URL { url }

    /// Size must be computed separately (folders, packages)
    var needsComputedSize: Bool { isDirectory || isPackage }
}

enum BrowserViewMode: String {
    case icons, list
}

enum SortKey: String, CaseIterable {
    case name, modified, size, kind

    var title: String {
        switch self {
        case .name: return L("Name")
        case .modified: return L("Date Modified")
        case .size: return L("Size")
        case .kind: return L("Kind")
        }
    }
}

/// Scope of the search field
enum SearchScope: String {
    /// Filter the current level only
    case folder
    /// Use Spotlight to search the current folder and all subfolders
    case subfolders
}

/// State of one workspace window. Each window has its own model, so the same folder in different workspaces doesn't interfere.
final class BrowserModel: ObservableObject {
    /// Which pane of a split view: the left (primary) pane follows activeTabID, the right follows splitTabID
    enum Pane { case primary, secondary }

    let workspaceID: UUID
    /// Which view of the workspace this window browses with (see SpaceBinding.viewID); nil is the workspace itself
    let viewID: UUID?
    let pane: Pane
    /// The app always uses the shared store; tests pass their own so they never touch real settings
    let store: Store

    @Published private(set) var items: [FileItem] = []
    /// Items actually displayed, after filtering and sorting
    @Published private(set) var displayItems: [FileItem] = [] {
        didSet { displayVersion &+= 1 }
    }
    /// Incremented whenever displayItems changes; the view uses it to decide whether to reload instead of comparing the whole array
    private(set) var displayVersion = 0
    /// Incremented whenever folderSizes changes
    private(set) var sizesVersion = 0
    @Published private(set) var missingPath: String?
    /// A folder that is taking a while to list (e.g. on a slow network volume): the view says so instead of still showing the previous folder
    @Published private(set) var slowLoadPath: String?
    private var completedGeneration = 0
    @Published private(set) var folderSizes: [URL: Int64] = [:] {
        didSet { sizesVersion &+= 1 }
    }
    @Published private(set) var freeSpace: Int64?
    /// Finder tags. Reading tags means reading extended attributes file by file (about 0.5 s for 20,000 files), so the list is shown first and tags are filled in from the background.
    @Published private(set) var fileTags: [URL: [String]] = [:] {
        didSet { tagsVersion &+= 1 }
    }
    /// Incremented whenever fileTags changes
    private(set) var tagsVersion = 0
    private var tagGeneration = 0
    /// Files whose tags the user changed while the background tag read was running
    private var tagsEditedDuringPass = Set<URL>()
    /// Tags for search-in-subfolders results use a separate generation, so they don't invalidate a whole-folder pass that's still running
    private var deepTagGeneration = 0
    /// Lets the background pass tell whether it's stale (if so it stops early instead of reading all 20,000 files)
    private let liveTagGeneration = AtomicCounter()
    private var tagPassPending = false
    private var tagObserver: NSObjectProtocol?
    @Published var filter = "" {
        didSet { if filter != oldValue { applyFilter() } }
    }
    @Published var searchScope: SearchScope = SearchScope(rawValue: UserDefaults.standard.string(forKey: "searchScope") ?? "") ?? .folder {
        didSet {
            defaults.set(searchScope.rawValue, forKey: "searchScope")
            if searchScope != oldValue { applyFilter() }
        }
    }
    /// Spotlight is still gathering results
    @Published private(set) var isSearching = false
    /// The path bar is a text field (clicked the current folder, ⇧⌘G or ⌘L)
    @Published var isEditingPath = false
    /// Shown briefly in the path bar after copying a path ("Path Copied")
    @Published private(set) var copiedNotice: String?
    private var copiedNoticeReset: DispatchWorkItem?
    @Published var selection: Set<URL> = [] {
        didSet {
            selectionVersion &+= 1
            if !restoringSelection && selection != oldValue { persistSelection() }
        }
    }
    /// Incremented whenever selection changes. Caches use it instead of comparing the whole Set each time (slow with 20,000 selected)
    private(set) var selectionVersion = 0
    @Published var viewMode: BrowserViewMode {
        didSet { defaults.set(viewMode.rawValue, forKey: prefKey("viewMode")); if viewMode == .list { requestSizes() } }
    }
    @Published var iconSize: Double {
        didSet {
            // Changes on every tick while dragging the slider; write to preferences once it stops
            pendingIconSizeSave?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.defaults.set(self.iconSize, forKey: self.prefKey("iconSize"))
            }
            pendingIconSizeSave = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
        }
    }
    private var pendingIconSizeSave: DispatchWorkItem?
    @Published var sortKey: SortKey {
        didSet { defaults.set(sortKey.rawValue, forKey: prefKey("sortKey")); if !settingSort { rebuildDisplay() } }
    }
    @Published var sortAscending: Bool {
        didSet { defaults.set(sortAscending, forKey: prefKey("sortAscending")); if !settingSort { rebuildDisplay() } }
    }
    private var settingSort = false

    /// Changes the sort column and direction together and sorts once (setting the two properties separately sorts twice,
    /// which is noticeable with 20,000 items when clicking a column whose default direction differs)
    func setSort(key: SortKey, ascending: Bool) {
        guard key != sortKey || ascending != sortAscending else { return }
        settingSort = true
        if sortKey != key { sortKey = key }
        if sortAscending != ascending { sortAscending = ascending }
        settingSort = false
        rebuildDisplay()
    }
    /// Folders first (shared by all windows, like Finder). Changing it notifies other windows to re-sort.
    @Published var foldersFirst: Bool {
        didSet {
            guard foldersFirst != oldValue else { return }
            defaults.set(foldersFirst, forKey: "foldersFirst")
            rebuildDisplay()
            NotificationCenter.default.post(name: .sharedBrowserPrefsChanged, object: self)
        }
    }
    /// Status capsule (⌘/), shared by all windows. The path is now always shown at the top of the file area.
    @Published var showStatusBar: Bool = UserDefaults.standard.object(forKey: "showStatusBar") as? Bool ?? true {
        didSet {
            guard showStatusBar != oldValue else { return }
            defaults.set(showStatusBar, forKey: "showStatusBar")
            NotificationCenter.default.post(name: .sharedBrowserPrefsChanged, object: self)
        }
    }
    @Published var showHidden: Bool {
        didSet {
            guard showHidden != oldValue else { return }
            defaults.set(showHidden, forKey: "showHidden")
            reload()
            NotificationCenter.default.post(name: .sharedBrowserPrefsChanged, object: self)
        }
    }

    private let defaults = UserDefaults.standard
    private var storeSubscription: AnyCancellable?
    private var watcher: DirectoryWatcher?
    private var loadedPath: String?
    private var restoringSelection = false
    /// The size computation running or queued for each folder, so a newer one for the same folder can cancel it
    private var sizeOperations: [URL: Operation] = [:]
    private var pendingSizes: [URL: Int64] = [:]
    private var sizeFlushScheduled = false
    /// Items sorted by the current sort order, before filtering. Type-to-filter only has to filter this, without re-sorting.
    private var sortedItems: [FileItem] = []
    private var query: NSMetadataQuery?
    private var queryText = ""
    private var queryObservers: [NSObjectProtocol] = []
    private var pendingQuery: DispatchWorkItem?
    /// Spotlight results (attributes loaded, unsorted)
    private var deepItems: [FileItem] = []
    private var deepGeneration = 0
    private var sharedPrefsObserver: NSObjectProtocol?
    private var foldersMovedObserver: NSObjectProtocol?
    /// Which tab was loaded last (used after a split view change to decide whether to reload)
    private var loadedTabID: UUID?

    init(workspaceID: UUID, viewID: UUID? = nil, pane: Pane = .primary, store: Store = .shared) {
        self.workspaceID = workspaceID
        self.viewID = viewID
        self.pane = pane
        self.store = store
        let d = UserDefaults.standard
        // The right pane has its own view mode and sort order; until set, it inherits the left pane's
        func saved(_ name: String) -> Any? {
            let primaryKey = "\(name).\(workspaceID.uuidString)"
            if pane == .secondary, let value = d.object(forKey: "\(name).split.\(workspaceID.uuidString)") { return value }
            return d.object(forKey: primaryKey)
        }
        viewMode = BrowserViewMode(rawValue: saved("viewMode") as? String ?? "") ?? .list
        let savedIcon = saved("iconSize") as? Double ?? 0
        iconSize = savedIcon >= 32 ? savedIcon : 64
        sortKey = SortKey(rawValue: saved("sortKey") as? String ?? "") ?? .name
        sortAscending = saved("sortAscending") as? Bool ?? true
        showHidden = d.bool(forKey: "showHidden")
        foldersFirst = d.object(forKey: "foldersFirst") as? Bool ?? true
        // Only forward changes relevant to this window (this workspace itself, and workspace order, which affects the accent color).
        // Other workspaces saving selection state and the like shouldn't redraw this whole window.
        storeSubscription = store.$state
            .map { state in StoreSlice(workspace: state.workspace(workspaceID, view: viewID),
                                       order: state.workspaces.map(\.id)) }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in self?.objectWillChange.send() }
        // After adding or undoing tags, reread only those files
        tagObserver = NotificationCenter.default.addObserver(forName: FileOperationCenter.tagsDidChange, object: nil, queue: .main) { [weak self] note in
            guard let self, let urls = note.object as? [URL] else { return }
            self.rereadTags(of: urls)
        }
        // Another window or the other pane changed a shared setting: follow it (didSet re-sorts/reloads; no notification is sent again if the value is the same)
        sharedPrefsObserver = NotificationCenter.default.addObserver(forName: .sharedBrowserPrefsChanged, object: nil, queue: .main) { [weak self] note in
            guard let self, let source = note.object as? BrowserModel, source !== self else { return }
            self.foldersFirst = source.foldersFirst
            self.showHidden = source.showHidden
            self.showStatusBar = source.showStatusBar
        }
        // The folder shown was renamed or moved and its tab now points at the new place: show it from there
        foldersMovedObserver = NotificationCenter.default.addObserver(forName: Store.foldersDidMove, object: store, queue: .main) { [weak self] _ in
            guard let self, let path = self.activeTab?.currentPath, path != self.loadedPath else { return }
            self.reload()
        }
        reload()
    }

    deinit {
        if let tagObserver { NotificationCenter.default.removeObserver(tagObserver) }
        if let sharedPrefsObserver { NotificationCenter.default.removeObserver(sharedPrefsObserver) }
        if let foldersMovedObserver { NotificationCenter.default.removeObserver(foldersMovedObserver) }
        // Closing a split pane or the window: stop background folder sizing, searches, and deferred refreshes too
        sizeOperations.values.forEach { $0.cancel() }
        pendingWatchReload?.cancel()
        if let pendingIconSizeSave {
            pendingIconSizeSave.cancel()
            defaults.set(iconSize, forKey: prefKey("iconSize")) // Write out a size that hasn't been saved yet on close
        }
        pendingQuery?.cancel()
        queryObservers.forEach(NotificationCenter.default.removeObserver)
        query?.stop()
    }

    func tags(of item: FileItem) -> [String] { fileTags[item.url] ?? [] }

    /// Whether tags for the current folder have finished loading (after that, items missing from fileTags simply have no tags, no need to hit the disk)
    var tagsReady: Bool { !tagPassPending }

    private static let tagQueue = DispatchQueue(label: "Perspace.tags", qos: .utility)

    /// Reads tags in the background. With changedFrom, only reads new or modified items (no full reread when folder contents change);
    /// with merge, keeps existing results (used for search-in-subfolders results). Diffing old and new lists also happens in the background, so the main thread doesn't wait with 20,000 items.
    private func loadTags(_ list: [FileItem], changedFrom old: [FileItem]? = nil, merge: Bool = false) {
        let incremental = !merge && old != nil && !tagPassPending
        let deepURLs = deepItems.map(\.url)
        let generation: Int
        let live = liveTagGeneration
        if merge {
            deepTagGeneration += 1
            generation = deepTagGeneration
        } else {
            tagGeneration += 1
            generation = tagGeneration
            live.set(generation)
            tagPassPending = true
            tagsEditedDuringPass = []
        }
        Self.tagQueue.async { [weak self] in
            var targets = list
            var present: Set<URL>?
            if incremental, let old {
                let oldSet = Set(old)
                targets = list.filter { !oldSet.contains($0) }
                var urls = Set(list.map(\.url))
                urls.formUnion(deepURLs)
                present = urls
            }
            var found: [URL: [String]] = [:]
            for (i, item) in targets.enumerated() {
                if !merge, i % 256 == 0, live.get() != generation { return }
                let tags = FileOperationCenter.tags(of: item.url)
                if !tags.isEmpty { found[item.url] = tags }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                if merge {
                    guard generation == self.deepTagGeneration else { return }
                } else {
                    guard generation == self.tagGeneration else { return }
                    self.tagPassPending = false
                }
                // Start from the current results (tags added meanwhile aren't overwritten), then swap in what this pass read
                var next: [URL: [String]]
                if let present {
                    next = self.fileTags.filter { present.contains($0.key) }
                } else if merge {
                    next = self.fileTags
                } else {
                    // Full folder reread: keep the tags of search-in-subfolders results
                    let deep = Set(self.deepItems.map(\.url))
                    next = deep.isEmpty ? [:] : self.fileTags.filter { deep.contains($0.key) }
                }
                let edited = self.tagsEditedDuringPass
                for item in targets where !edited.contains(item.url) { next[item.url] = found[item.url] }
                for url in edited { next[url] = self.fileTags[url] } // Keep just-edited tags even on a full reread
                if !merge { self.tagsEditedDuringPass = [] }
                if next != self.fileTags { self.fileTags = next }
            }
        }
    }

    /// Tags were changed on these files (possibly from another window): reread the ones this pane shows.
    /// Every open pane gets the notification, so files it doesn't list are skipped, and a large batch (tagging thousands of
    /// selected files) is read in the background: reading extended attributes file by file on the main thread froze every pane in turn.
    /// inBackground: always there, however few (changes made by other apps, where nobody is waiting for the result).
    private func rereadTags(of urls: [URL], inBackground: Bool = false) {
        var shown = Set(items.map(\.url))
        shown.formUnion(deepItems.map(\.url))
        let mine = urls.filter { shown.contains($0) }
        guard !mine.isEmpty else { return }
        // The background pass may have read them before the tags changed, so applying it must not overwrite these
        tagsEditedDuringPass.formUnion(mine)
        guard inBackground || mine.count > Self.tagRereadInlineLimit else {
            applyReadTags(mine.map { ($0, FileOperationCenter.tags(of: $0)) })
            return
        }
        let path = loadedPath
        Self.tagQueue.async { [weak self] in
            let read = mine.map { ($0, FileOperationCenter.tags(of: $0)) }
            DispatchQueue.main.async {
                // Another folder by now: these files are no longer listed here
                guard let self, self.loadedPath == path else { return }
                self.tagsEditedDuringPass.formUnion(mine)
                self.applyReadTags(read)
            }
        }
    }

    /// Up to this many files are reread right away on the main thread (instant); more go to the background
    static let tagRereadInlineLimit = 200

    private func applyReadTags(_ read: [(URL, [String])]) {
        var next = fileTags
        for (url, tags) in read { next[url] = tags.isEmpty ? nil : tags }
        if next != fileTags { fileTags = next }
    }

    private func prefKey(_ name: String) -> String {
        pane == .primary ? "\(name).\(workspaceID.uuidString)" : "\(name).split.\(workspaceID.uuidString)"
    }

    /// Which workspace field holds this pane's tab
    private var tabKey: WritableKeyPath<Workspace, UUID?> { pane == .primary ? \.activeTabID : \.splitTabID }

    /// This pane's current tab id (the left pane uses the first tab if none is set)
    private static func tabID(in ws: Workspace, pane: Pane) -> UUID? {
        switch pane {
        case .primary: return ws.activeTabID.flatMap { id in ws.tabs.contains { $0.id == id } ? id : nil } ?? ws.tabs.first?.id
        case .secondary: return ws.splitTabID.flatMap { id in ws.tabs.contains { $0.id == id } ? id : nil }
        }
    }

    /// Tab shown in the other pane (nil when not split)
    var otherPaneTabID: UUID? {
        guard let ws = workspace, ws.splitTabID != nil else { return nil }
        return Self.tabID(in: ws, pane: pane == .primary ? .secondary : .primary)
    }

    /// The tab was replaced outside this pane (e.g. by dragging into a split, or closing the other pane): reload
    func reloadIfTabChanged() {
        if activeTab?.id != loadedTabID { filter = ""; reload() }
    }

    private struct StoreSlice: Equatable {
        let workspace: Workspace?
        let order: [UUID]
    }

    // MARK: - Reading

    var workspace: Workspace? { store.workspace(workspaceID, view: viewID) }
    var tabs: [FolderTab] { workspace?.tabs ?? [] }

    var activeTab: FolderTab? {
        guard let ws = workspace, let id = Self.tabID(in: ws, pane: pane) else { return nil }
        return ws.tabs.first { $0.id == id }
    }

    var currentURL: URL? {
        activeTab.map { URL(fileURLWithPath: $0.currentPath, isDirectory: true) }
    }

    /// Display name of the current folder (e.g. 「下載項目」 ("Downloads"))
    var currentTitle: String {
        guard let path = activeTab?.currentPath else { return workspace?.name ?? "Perspace" }
        return FolderPicker.displayName(path)
    }

    /// The current folder has been read (don't show 「這個資料夾是空的」 ("This folder is empty") before the first read completes)
    var hasLoaded: Bool { loadedPath != nil }
    /// No permission to read the current folder (the view shows an explanation instead of 「這個資料夾是空的」 ("This folder is empty"))
    @Published private(set) var accessDenied = false
    /// Folder the displayed items were read from (still the old one after changing folders, until the new contents finish loading)
    var displayedPath: String? { loadedPath }

    var canGoBack: Bool { !(activeTab?.backStack.isEmpty ?? true) }
    var canGoForward: Bool { !(activeTab?.forwardStack.isEmpty ?? true) }
    var canGoUp: Bool { (activeTab?.currentPath ?? "/") != "/" }

    /// For the path bar: every level from the home folder (or root)
    var pathComponents: [URL] {
        guard let url = currentURL?.standardizedFileURL else { return [] }
        let home = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL
        var result: [URL] = []
        var cursor = url
        while true {
            result.insert(cursor, at: 0)
            if cursor.path == home.path || cursor.path == "/" { break }
            cursor = cursor.deletingLastPathComponent()
        }
        return result
    }

    func size(of item: FileItem) -> Int64? {
        item.needsComputedSize ? folderSizes[item.url] : item.size
    }

    /// Folder size couldn't be computed (as opposed to still computing)
    func isSizeUnavailable(_ item: FileItem) -> Bool {
        sizeUnavailable.contains(item.url)
    }

    /// Searching subfolders (the search field has text and the scope is 「包含子資料夾」 ("Include subfolders"))
    var isDeepSearch: Bool {
        searchScope == .subfolders && !filter.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// The status bar and preview read this several times per redraw; scanning everything each time with 20,000 items is wasteful, so the last result is remembered
    private var selectedCache: (version: Int, selection: Int, items: [FileItem])?

    var selectedItems: [FileItem] {
        guard !selection.isEmpty else { return [] }
        if let c = selectedCache, c.version == displayVersion, c.selection == selectionVersion { return c.items }
        let result = displayItems.filter { selection.contains($0.url) }
        selectedCache = (displayVersion, selectionVersion, result)
        return result
    }

    private var selectedSizeCache: (version: Int, selection: Int, sizes: Int, total: Int64?)?

    /// Total size of selected items; nil if any size is still unknown (a folder still being sized).
    /// The status bar uses it several times per redraw, so like selectedItems the last result is remembered.
    var selectedTotalSize: Int64? {
        if let c = selectedSizeCache, c.version == displayVersion, c.selection == selectionVersion, c.sizes == sizesVersion {
            return c.total
        }
        let total = Self.totalSize(selectedItems) { size(of: $0) }
        selectedSizeCache = (displayVersion, selectionVersion, sizesVersion, total)
        return total
    }

    /// Sum only when every size is known, otherwise nil (an incomplete total would be misleading)
    static func totalSize(_ items: [FileItem], size: (FileItem) -> Int64?) -> Int64? {
        guard !items.isEmpty else { return nil }
        var total: Int64 = 0
        for item in items {
            guard let s = size(item) else { return nil }
            total += s
        }
        return total
    }

    // MARK: - Loading

    /// Reloads the current folder. Reading happens in the background and the view updates when done; completion is called after the result is applied.
    /// The pane is going away (the right pane of a split closed): the folder it showed was in use until now
    func markShownFolderUsed() {
        if let loadedTabID { markUsedSoon(loadedTabID) }
    }

    /// Records a folder as used, on the next pass: this can run while Store is publishing a change
    private func markUsedSoon(_ id: UUID) {
        let workspaceID = self.workspaceID
        DispatchQueue.main.async { [store] in store.updateWorkspace(workspaceID) { $0.markUsed(id) } }
    }

    func reload(then completion: (() -> Void)? = nil) {
        let departing = loadedTabID
        loadedTabID = activeTab?.id
        // The folder this pane leaves (another folder selected, opened, reopened, a split changed…) was in use until now,
        // however long it was looked at without browsing
        if let departing, departing != loadedTabID { markUsedSoon(departing) }
        // When superseded by a newer load, completion is deferred until that one is applied (e.g. select and rename a newly created folder)
        if let completion { pendingCompletions.append(completion) }
        guard let tab = activeTab else {
            supersedeLoads() // Results still loading for the old folder must not come back and overwrite the blank view
            items = []
            displayItems = []
            missingPath = nil
            watcher = nil
            loadedPath = nil
            runPendingCompletions()
            return
        }
        // Whether the folder exists and whether to fall back to the root are decided in the background: one check on an unresponsive network volume can block for seconds, which must not freeze the UI
        let tabID = tab.id
        let requestedPath = tab.currentPath
        let rootPath = tab.rootPath
        loadGeneration += 1
        let generation = loadGeneration
        let showHidden = self.showHidden
        let loadedSnapshot = loadedPath
        let itemsSnapshot = items
        let bookmarks = store.state.folderBookmarks
        let live = liveLoadGeneration
        live.set(generation)
        if requestedPath != loadedPath {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self, generation == self.loadGeneration, self.completedGeneration != generation else { return }
                self.slowLoadPath = requestedPath
            }
        }
        Self.listingQueue.async { [weak self] in
            // When switching rapidly through several large folders, a later load has already superseded this one: no need to actually read (the newer one calls completion)
            guard live.get() == generation else { return }
            var path = requestedPath
            var fellBackToRoot = false
            if !Self.isDirectory(path) {
                // Renamed or moved, rather than gone: follow it before giving up on it (or on the subfolder we were in)
                let scan = FolderFollower.scan([requestedPath, rootPath], bookmarks: bookmarks)
                if !scan.moved.isEmpty {
                    DispatchQueue.main.async {
                        guard let self, generation == self.loadGeneration else { return }
                        self.store.follow(scan)
                        // Normally foldersDidMove has already reloaded this pane
                        if generation == self.loadGeneration { self.reload() }
                    }
                    return
                }
                if Self.isDirectory(rootPath) {
                    path = rootPath
                    fellBackToRoot = true
                } else {
                    DispatchQueue.main.async {
                        guard let self, generation == self.loadGeneration else { return }
                        self.completedGeneration = generation
                        if self.slowLoadPath != nil { self.slowLoadPath = nil }
                        self.items = []
                        self.displayItems = []
                        self.missingPath = rootPath
                        self.watcher = nil
                        self.loadedPath = nil
                        self.runPendingCompletions()
                    }
                    return
                }
            }
            // When refreshing the same folder, diff old and new contents in the background; if nothing changed, the view isn't updated
            let previous = loadedSnapshot == path ? itemsSnapshot : nil
            let (listed, denied) = Self.listDirectory(path, showHidden: showHidden)
            let unchanged = previous.map { $0 == listed } ?? false
            // Query free space only when changing folders; this query is slow on some volumes, so keep it off the main thread
            let free = previous == nil
                ? (try? URL(fileURLWithPath: path, isDirectory: true)
                    .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
                : nil
            DispatchQueue.main.async {
                guard let self, generation == self.loadGeneration else { return }
                if fellBackToRoot, self.activeTab?.id == tabID, self.activeTab?.currentPath == requestedPath {
                    // The subfolder we were in is gone: fall back to this tab's root folder
                    self.mutateActiveTab { $0.currentPath = path; $0.backStack = []; $0.forwardStack = []; $0.selection = [] }
                }
                self.completedGeneration = generation
                if self.slowLoadPath != nil { self.slowLoadPath = nil }
                if self.missingPath != nil { self.missingPath = nil }
                if self.accessDenied != denied { self.accessDenied = denied }
                let rereadTags = self.allTagsMayHaveChanged
                self.allTagsMayHaveChanged = false
                if unchanged && self.loadedPath == path {
                    if rereadTags { self.loadTags(listed) }
                    self.ensureWatcher(path) // If an empty folder was deleted and recreated, the contents are unchanged but the watcher is no longer valid
                    self.requestSizes()
                } else {
                    self.apply(listed, path: path, freeSpace: free, rereadTags: rereadTags)
                }
                self.runPendingCompletions()
            }
        }
    }

    private var pendingCompletions: [() -> Void] = []

    private func runPendingCompletions() {
        let list = pendingCompletions
        pendingCompletions = []
        list.forEach { $0() }
    }

    /// Concurrent: a folder on a slow or unresponsive network volume can take seconds to list, and must not hold up every other
    /// window and pane (or this one, once you've moved on). Results of a load that was superseded are dropped by generation.
    private static let listingQueue = DispatchQueue(label: "Perspace.listing", qos: .userInitiated, attributes: .concurrent)
    private var loadGeneration = 0
    private let liveLoadGeneration = AtomicCounter()

    /// The window isn't on screen (on another desktop, minimized, hidden, or completely covered). Nothing it showed would be seen,
    /// so it stops watching its folder: the FSEvents stream covers the whole subtree (every write under the home folder wakes it),
    /// and each change it reported reread the folder, its tags and its subfolders' sizes. Shown again, it reads the folder once.
    private(set) var isSuspended = false

    func setSuspended(_ suspended: Bool) {
        guard suspended != isSuspended else { return }
        isSuspended = suspended
        if suspended {
            watcher = nil
            pendingWatchReload?.cancel()
            pendingWatchReload = nil
            firstPendingWatchEvent = nil
            pendingModifiedNames = []
            pendingFullReload = false
        } else {
            // Whatever changed meanwhile: one listing, compared in the background (the view only updates if something differs),
            // which also reopens the watcher and sizes folders that changed. Tags aren't part of the listing, so they're read again too
            allTagsMayHaveChanged = true
            reload()
        }
    }

    /// Invalidates all loads still in progress
    private func supersedeLoads() {
        loadGeneration += 1
        liveLoadGeneration.set(loadGeneration)
    }
    private var pendingWatchReload: DispatchWorkItem?
    private var firstPendingWatchEvent: Date?
    /// Items written to since the last refresh (by name): when nothing was added, removed or renamed, rereading just these is enough
    private var pendingModifiedNames = Set<String>()
    /// Something was added, removed or renamed (or events were lost): the whole folder must be read again
    private var pendingFullReload = false
    /// Tags may have changed without being noticed: the next load reads them all again, even if the listing is the same
    private var allTagsMayHaveChanged = false
    private var pendingSelectionSave: DispatchWorkItem?

    /// The "Kind" (localizedTypeDescription) requires a LaunchServices query per file, which is slow;
    /// it isn't read here, and is cached by file extension instead.
    private static let resourceKeys: [URLResourceKey] = [
        .isDirectoryKey, .isPackageKey, .contentModificationDateKey,
        .totalFileSizeKey, .fileSizeKey, .isHiddenKey, .isSymbolicLinkKey,
    ]
    private static let resourceKeySet = Set(resourceKeys)

    /// File extension → kind name. Loads run concurrently, so it's behind a lock.
    private static var kindCache: [String: String] = [:]
    private static let kindCacheLock = NSLock()

    private static func kind(of url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        if !ext.isEmpty {
            kindCacheLock.lock()
            let cached = kindCache[ext]
            kindCacheLock.unlock()
            if let cached { return cached }
        }
        let kind = (try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey]))?.localizedTypeDescription ?? ""
        // Files without an extension (e.g. executables, plain text) each have different kinds, so don't cache
        if !ext.isEmpty {
            kindCacheLock.lock()
            kindCache[ext] = kind
            kindCacheLock.unlock()
        }
        return kind
    }

    /// Runs in the background: lists the folder contents and reads the needed attributes
    /// denied: no permission to read (regular permissions, or macOS privacy restrictions, e.g. access to "Documents" was denied)
    private static func listDirectory(_ path: String, showHidden: Bool) -> (items: [FileItem], denied: Bool) {
        let dirURL = URL(fileURLWithPath: path, isDirectory: true)
        let options: FileManager.DirectoryEnumerationOptions = showHidden ? [] : [.skipsHiddenFiles]
        do {
            let urls = try FileManager.default.contentsOfDirectory(
                at: dirURL, includingPropertiesForKeys: resourceKeys, options: options)
            return (makeItems(urls), false)
        } catch {
            let ns = error as NSError
            let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError
            let denied = (ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoPermissionError)
                || [EACCES, EPERM].contains(Int32(truncatingIfNeeded: (underlying?.domain == NSPOSIXErrorDomain ? underlying?.code : nil) ?? 0))
            return ([], denied)
        }
    }

    /// For self-tests: lists a folder (through the same code path as a real load)
    #if DEBUG
    static func listForTest(_ path: String) -> [FileItem] { listDirectory(path, showHidden: false).items }
    #endif

    /// Runs in the background: reads the attributes needed for each item
    private static func makeItems(_ urls: [URL], locationRoot: String? = nil) -> [FileItem] {
        // Sort by name once first; every sort order afterwards compares ranks
        let names = urls.map { $0.lastPathComponent as NSString }
        let order = names.indices.sorted { names[$0].localizedStandardCompare(names[$1] as String) == .orderedAscending }
        var ranks = [Int](repeating: 0, count: urls.count)
        for (rank, index) in order.enumerated() { ranks[index] = rank }
        return urls.enumerated().map { index, url in
            let v = try? url.resourceValues(forKeys: resourceKeySet)
            var isPackage = v?.isPackage ?? false
            var isDirectory = v?.isDirectory ?? false
            // A symlink to a folder opens like the folder (as in Finder); resource values describe the link itself
            if v?.isSymbolicLink == true,
               let target = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]) {
                isDirectory = target.isDirectory ?? false
                isPackage = target.isPackage ?? false
            }
            let isDir = isDirectory && !isPackage
            let size = (isDir || isPackage) ? nil : (v?.totalFileSize ?? v?.fileSize).map(Int64.init)
            // Plain folders always show the kind 「檔案夾」 ("Folder"), no lookup needed
            var location: String?
            if let root = locationRoot {
                let parent = url.deletingLastPathComponent().path
                let prefix = root.hasSuffix("/") ? root : root + "/"
                location = parent == root ? "" : (parent.hasPrefix(prefix) ? String(parent.dropFirst(prefix.count)) : parent)
            }
            return FileItem(url: url, name: names[index] as String, isDirectory: isDir, isPackage: isPackage,
                            modified: v?.contentModificationDate, size: size,
                            kind: isDir ? "" : kind(of: url), isHidden: v?.isHidden ?? false,
                            location: location,
                            nameRank: ranks[index])
        }
    }

    /// Coalesces folder content changes (e.g. a file being downloaded and written continuously) into one refresh
    /// If changes never stop (large copies, decompressing into the folder), it still updates at least once per second so the view doesn't look frozen.
    private func scheduleWatchReload(full: Bool, modified names: Set<String> = []) {
        // An event already on its way when the watcher was closed
        guard !isSuspended else { return }
        if full { pendingFullReload = true }
        pendingModifiedNames.formUnion(names)
        let now = Date()
        if pendingWatchReload != nil, let first = firstPendingWatchEvent, now.timeIntervalSince(first) > 1 {
            return // Already waited long enough; let the scheduled refresh run as planned
        }
        pendingWatchReload?.cancel()
        if firstPendingWatchEvent == nil { firstPendingWatchEvent = now }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingWatchReload = nil
            self.firstPendingWatchEvent = nil
            let names = self.pendingModifiedNames
            let full = self.pendingFullReload
            self.pendingModifiedNames = []
            self.pendingFullReload = false
            // Tags changed in another app (Finder) arrive as a change to the file too, but leave its size and date alone,
            // so comparing the items wouldn't notice them
            if names.count > 200 {
                self.allTagsMayHaveChanged = true
            } else if !names.isEmpty {
                self.rereadTags(of: self.items.filter { names.contains($0.name) }.map(\.url), inBackground: true)
            }
            if full || names.count > 200 { self.reload() } else { self.refreshItems(named: names) }
        }
        pendingWatchReload = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func apply(_ listed: [FileItem], path: String, freeSpace free: Int64?, rereadTags: Bool = false) {
        guard let tab = activeTab else { return }
        let previous = loadedPath == path ? items : nil
        items = listed
        loadTags(listed, changedFrom: rereadTags ? nil : previous)
        if loadedPath != path {
            loadedPath = path
            watcher = nil
            sizeOperations.values.forEach { $0.cancel() }
            sizeOperations = [:]
            sizesInFlight = [:]
            sizeUnavailable = []
            // Also drop sizes for the previous folder that came back but haven't been merged into the view yet
            pendingSizes = [:]
            folderSizes = [:]
            freeSpace = free
            rebuildDisplay()
            let names = Set(tab.selection)
            restoringSelection = true
            selection = Set(items.filter { names.contains($0.name) }.map(\.url))
            restoringSelection = false
        } else {
            // A subfolder's modification date changed (something was added or removed inside): invalidate its old size, and requestSizes recomputes it
            if let previous, !folderSizes.isEmpty {
                let oldDates = Dictionary(previous.map { ($0.url, $0.modified) }, uniquingKeysWith: { a, _ in a })
                for item in listed where item.needsComputedSize && folderSizes[item.url] != nil {
                    if let old = oldDates[item.url], old != item.modified { folderSizes.removeValue(forKey: item.url) }
                }
            }
            if let previous, !sizeUnavailable.isEmpty {
                // An unreadable folder's contents changed (e.g. permissions changed): try again
                let oldDates = Dictionary(previous.map { ($0.url, $0.modified) }, uniquingKeysWith: { a, _ in a })
                for item in listed where sizeUnavailable.contains(item.url) && oldDates[item.url] != item.modified {
                    sizeUnavailable.remove(item.url)
                }
            }
            rebuildDisplay()
            // After refreshing, drop selections that no longer exist
            let valid = Set(items.map(\.url)).union(isDeepSearch ? Set(deepItems.map(\.url)) : [])
            let kept = selection.intersection(valid)
            if kept != selection {
                restoringSelection = true
                selection = kept
                restoringSelection = false
            }
        }
        ensureWatcher(path)
        requestSizes()
    }

    /// When a folder is deleted and recreated (e.g. rm -rf build && mkdir build), the old watcher is no longer valid and must be reopened
    private func ensureWatcher(_ path: String) {
        guard watcher == nil, !isSuspended else { return }
        watcher = DirectoryWatcher(path: path, onChange: { [weak self] invalidated in
            if invalidated { self?.watcher = nil }
            self?.scheduleWatchReload(full: true)
        }, onModified: { [weak self] names in
            self?.scheduleWatchReload(full: false, modified: names)
        })
    }

    /// Rereads only these items (e.g. a file being downloaded into a folder of 20,000): their size and date change,
    /// everything else stays as it is, instead of listing and comparing the whole folder about once a second
    private func refreshItems(named names: Set<String>) {
        guard let path = loadedPath, !names.isEmpty else { return }
        let targets = items.filter { names.contains($0.name) }
        // A name not in the list yet: it was just created, so read the whole folder
        guard targets.count == names.count else { reload(); return }
        let generation = loadGeneration
        Self.listingQueue.async { [weak self] in
            let fresh = Self.makeItems(targets.map { item in
                var url = item.url
                url.removeAllCachedResourceValues() // Otherwise it may still answer with the size and date from the listing
                return url
            })
            let updated = zip(targets, fresh).map { old, new in
                FileItem(url: old.url, name: old.name, isDirectory: new.isDirectory, isPackage: new.isPackage,
                         modified: new.modified, size: new.size, kind: new.kind, isHidden: new.isHidden,
                         location: old.location, nameRank: old.nameRank)
            }
            DispatchQueue.main.async {
                guard let self, generation == self.loadGeneration, self.loadedPath == path else { return }
                let replacements = Dictionary(updated.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
                let next = self.items.map { replacements[$0.url] ?? $0 }
                guard next != self.items else { return }
                self.apply(next, path: path, freeSpace: self.freeSpace)
            }
        }
    }

    /// Re-sort and then re-filter (when items, sort order, or folder sizes change)
    private func rebuildDisplay() {
        sortedItems = Self.sorted(items, by: sortKey, ascending: sortAscending, foldersFirst: foldersFirst, sizes: folderSizes)
        applyFilter()
    }

    /// Re-filter only: sortedItems is already sorted, and filtering keeps the order
    private func applyFilter() {
        let q = filter.trimmingCharacters(in: .whitespaces)
        if isDeepSearch {
            scheduleDeepSearch(q)
            setDisplayItems(Self.sorted(deepItems, by: sortKey, ascending: sortAscending, foldersFirst: foldersFirst, sizes: folderSizes))
            return
        }
        stopDeepSearch()
        let next = q.isEmpty ? sortedItems : sortedItems.filter { $0.name.localizedCaseInsensitiveContains(q) }
        setDisplayItems(next)
    }

    /// Don't replace if identical to what's displayed: replacing bumps displayVersion and the table fully reloads.
    /// When sorting by size, folder sizes arrive in batches every 0.25 s; usually the order doesn't change and only the size column needs redrawing.
    private func setDisplayItems(_ next: [FileItem]) {
        guard next != displayItems else { return }
        displayItems = next
    }

    // MARK: - Search subfolders (Spotlight)

    /// Wait a moment while typing instead of re-querying on every keystroke
    private func scheduleDeepSearch(_ text: String) {
        guard text != queryText || query == nil else { return }
        pendingQuery?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.startDeepSearch(text) }
        pendingQuery = work
        isSearching = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func startDeepSearch(_ text: String) {
        stopDeepSearch(keepResults: true)
        // Don't apply results the previous query is still processing in the background
        deepGeneration += 1
        guard let root = currentURL else { isSearching = false; return } // Otherwise the status bar keeps showing 「搜尋中…」 ("Searching…")
        // Nothing but quotes: there's no name to ask Spotlight for
        guard let predicate = Self.deepSearchPredicate(for: text) else { endDeepSearchWithoutResults(); return }
        queryText = text
        let q = NSMetadataQuery()
        q.searchScopes = [root]
        q.predicate = predicate
        q.notificationBatchingInterval = 0.3
        let center = NotificationCenter.default
        for name in [NSNotification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate,
                     .NSMetadataQueryGatheringProgress] {
            queryObservers.append(center.addObserver(forName: name, object: q, queue: .main) { [weak self] note in
                self?.collectResults(finished: note.name != .NSMetadataQueryGatheringProgress)
            })
        }
        query = q
        isSearching = true
        if !q.start() { endDeepSearchWithoutResults() } // Otherwise the status bar would say "Searching…" forever
    }

    private func endDeepSearchWithoutResults() {
        stopDeepSearch()
        setDisplayItems([])
    }

    /// The name contains the typed text (case-insensitive, width-insensitive); nil when there's nothing to search for.
    /// Spotlight refuses quotes and backslashes, so they match anything here; collectResults keeps only the names that really have them.
    static func deepSearchPredicate(for text: String) -> NSPredicate? {
        PaletteFileSearch.namePattern(for: text).map { NSPredicate(format: "%K LIKE[cd] %@", NSMetadataItemFSNameKey, $0) }
    }

    /// Whether a found name has the typed text, quotes and backslashes included
    static func deepSearchMatches(_ name: String, _ text: String) -> Bool {
        name.range(of: text, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil
    }

    private func stopDeepSearch(keepResults: Bool = false) {
        pendingQuery?.cancel()
        pendingQuery = nil
        queryObservers.forEach(NotificationCenter.default.removeObserver)
        queryObservers = []
        query?.stop()
        query = nil
        queryText = ""
        if !keepResults {
            deepGeneration += 1
            deepItems = []
            isSearching = false
        }
    }

    /// Show at most this many results; beyond that, ask the user to type a more specific name
    static let deepSearchLimit = 1000

    private func collectResults(finished: Bool) {
        guard let q = query, let root = currentURL?.path else { return }
        q.disableUpdates()
        let count = min(q.resultCount, Self.deepSearchLimit)
        var urls: [URL] = []
        urls.reserveCapacity(count)
        for i in 0..<count {
            if let item = q.result(at: i) as? NSMetadataItem,
               let path = item.value(forAttribute: NSMetadataItemPathKey) as? String {
                urls.append(URL(fileURLWithPath: path))
            }
        }
        q.enableUpdates()
        if queryText.rangeOfCharacter(from: PaletteFileSearch.unsupported) != nil {
            urls = urls.filter { Self.deepSearchMatches($0.lastPathComponent, queryText) }
        }
        let showHidden = self.showHidden
        if !showHidden {
            urls = urls.filter { !$0.path.dropFirst(root.count).split(separator: "/").contains { $0.hasPrefix(".") } }
        }
        deepGeneration += 1
        let generation = deepGeneration
        Self.listingQueue.async { [weak self] in
            let items = Self.makeItems(urls, locationRoot: root)
            DispatchQueue.main.async {
                guard let self, generation == self.deepGeneration, self.isDeepSearch else { return }
                self.deepItems = items
                if finished {
                    self.isSearching = false
                    self.loadTags(items, merge: true)
                }
                self.setDisplayItems(Self.sorted(items, by: self.sortKey, ascending: self.sortAscending, foldersFirst: self.foldersFirst, sizes: self.folderSizes))
            }
        }
    }

    /// Whether the results were truncated
    var deepSearchTruncated: Bool { (query?.resultCount ?? 0) > Self.deepSearchLimit }

    static func sorted(_ items: [FileItem], by key: SortKey, ascending asc: Bool, foldersFirst: Bool, sizes: [URL: Int64]) -> [FileItem] {
        // There are few distinct kinds: rank the distinct kinds first, then comparisons only compare integers
        var kindRanks: [String: Int] = [:]
        // Folders display the kind 「檔案夾」 ("Folder"), so sorting must use the same word, or folders end up in odd positions
        let folderKind = L("Folder")
        func kindOf(_ item: FileItem) -> String { item.location ?? (item.isDirectory ? folderKind : item.kind) }
        if key == .kind {
            let kinds = Set(items.map(kindOf)).map { $0 as NSString }
                .sorted { $0.localizedStandardCompare($1 as String) == .orderedAscending }
            for (i, k) in kinds.enumerated() { kindRanks[k as String] = i }
        }
        func compare<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
            a == b ? .orderedSame : (a < b ? .orderedAscending : .orderedDescending)
        }
        return items.sorted { a, b in
            // Folders first: regardless of sort column and direction, folders come first (same as Finder)
            if foldersFirst && a.isDirectory != b.isDirectory { return a.isDirectory }
            let order: ComparisonResult
            switch key {
            case .name:
                order = compare(a.nameRank, b.nameRank)
            case .modified:
                order = compare(a.modified ?? .distantPast, b.modified ?? .distantPast)
            case .size:
                let sa = (a.needsComputedSize ? sizes[a.url] : a.size) ?? -1
                let sb = (b.needsComputedSize ? sizes[b.url] : b.size) ?? -1
                order = compare(sa, sb)
            case .kind:
                order = compare(kindRanks[kindOf(a)] ?? 0, kindRanks[kindOf(b)] ?? 0)
            }
            if order == .orderedSame { return a.nameRank < b.nameRank }
            return asc ? order == .orderedAscending : order == .orderedDescending
        }
    }

    /// Folder sizes are only needed in list mode: use the cache first and compute missing ones in the background.
    /// While folder contents keep changing (e.g. a download), it refreshes every 0.3 s; folders already being sized aren't queued again,
    /// and cache hits are merged into one update, so the view isn't redrawn once per folder.
    private func requestSizes() {
        // A window that isn't on screen starts no new sizing; it catches up when it's shown again (see setSuspended)
        guard viewMode == .list, !isSuspended else { return }
        sizeOperations = sizeOperations.filter { !$0.value.isFinished && !$0.value.isCancelled }
        var cachedHits: [URL: Int64] = [:]
        for item in items where item.needsComputedSize && folderSizes[item.url] == nil && !sizeUnavailable.contains(item.url)
            && sizesInFlight[item.url] != .some(item.modified) {
            if let cached = FolderSizer.shared.cachedSize(for: item.url, modified: item.modified) {
                cachedHits[item.url] = cached
                continue
            }
            let url = item.url
            let path = loadedPath
            let modified = item.modified
            // Remember which modification date this was computed for: if the contents change midway, it's queued again with the new date.
            // The walk for the old date is cancelled: its result would be discarded anyway, and a folder that keeps changing
            // (an archive being extracted into it, a package install) would otherwise pile up one full walk of the tree per refresh
            sizeOperations[url]?.cancel()
            sizesInFlight[url] = modified
            let op = FolderSizer.shared.compute(url, modified: modified) { [weak self] size in
                guard let self, self.loadedPath == path, self.sizesInFlight[url] == .some(modified) else { return }
                self.sizesInFlight.removeValue(forKey: url)
                if let size {
                    self.pendingSizes[url] = size
                    self.scheduleSizeFlush()
                } else {
                    // Unreadable (no permission, etc.): show 「—」 rather than staying on 「計算中…」 ("Calculating…") forever
                    self.sizeUnavailable.insert(url)
                    self.sizesVersion &+= 1
                    self.objectWillChange.send()
                }
            }
            sizeOperations[url] = op
        }
        if !cachedHits.isEmpty {
            folderSizes.merge(cachedHits) { $1 }
            if sortKey == .size { rebuildDisplay() }
        }
    }

    /// Folders currently being sized, with their modification date when sizing started
    private var sizesInFlight: [URL: Date?] = [:]
    /// Folders whose size couldn't be read
    private var sizeUnavailable: Set<URL> = []

    /// Size results arrive one at a time; they're merged before updating the view to avoid frequent table redraws.
    private func scheduleSizeFlush() {
        guard !sizeFlushScheduled else { return }
        sizeFlushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.sizeFlushScheduled = false
            self.folderSizes.merge(self.pendingSizes) { $1 }
            self.pendingSizes = [:]
            if self.sortKey == .size { self.rebuildDisplay() }
        }
    }

    private static func isDirectory(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    private func mutateActiveTab(_ body: (inout FolderTab) -> Void) {
        let pane = self.pane
        store.updateWorkspace(workspaceID, view: viewID) { ws in
            let tid = Self.tabID(in: ws, pane: pane)
            guard let i = ws.tabs.firstIndex(where: { $0.id == tid }) else { return }
            body(&ws.tabs[i])
            ws.markUsed(tid)
        }
    }

    /// Selection is written to settings a little later, so every click doesn't trigger a refresh of every view
    private func persistSelection() {
        pendingSelectionSave?.cancel()
        // Capture the folder tab and names at selection time, so a later write can't land in the wrong place even if the folder changed
        guard let tabID = loadedTabID, let folder = loadedPath else { return }
        // The names are worked out when the save actually runs, not on every selection change: with 20,000 files selected that takes
        // tens of milliseconds, and shift-extending or rubber-banding changes the selection many times a second. The Set is a cheap copy.
        let selected = selection
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let names = Self.selectionNames(selected, in: folder)
            self.store.updateWorkspace(self.workspaceID, view: self.viewID) { ws in
                guard let i = ws.tabs.firstIndex(where: { $0.id == tabID }), ws.tabs[i].currentPath == folder,
                      Set(ws.tabs[i].selection) != Set(names) else { return }
                ws.tabs[i].selection = names
            }
        }
        pendingSelectionSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    /// Names to remember for restoring the selection: only items directly in `folder` (search-in-subfolders results live elsewhere), sorted.
    /// With 20,000 files selected, don't write 20,000 names into state.json (re-encoded on every save); only the first `limit` are kept.
    static func selectionNames(_ selection: Set<URL>, in folder: String, limit: Int = 500) -> [String] {
        selection.filter { $0.deletingLastPathComponent().standardizedFileURL.path == folder }
            .map(\.lastPathComponent).sorted().prefix(limit).map { $0 }
    }

    /// Before changing folders, save any pending selection immediately (so it's still there when coming back with ⌘[)
    func flushSelectionSave() {
        pendingSelectionSave?.perform()
        pendingSelectionSave?.cancel()
        pendingSelectionSave = nil
    }

    // MARK: - Navigation

    func navigate(to url: URL, then completion: (() -> Void)? = nil) {
        flushSelectionSave()
        let path = url.standardizedFileURL.path
        mutateActiveTab { t in
            guard t.currentPath != path else { return }
            t.backStack.append(t.currentPath)
            if t.backStack.count > 50 { t.backStack.removeFirst() }
            t.forwardStack = []
            t.currentPath = path
            t.selection = []
        }
        filter = ""
        reload(then: completion)
    }

    /// What to select on returning to a folder: like Finder, the folder inside it that we were just in (or in a subfolder of).
    /// The names selected in the folder being left mustn't carry over: a file with the same name would be selected here.
    static func selection(in folder: String, comingFrom left: String) -> [String] {
        let prefix = folder.hasSuffix("/") ? folder : folder + "/"
        guard left.hasPrefix(prefix), let child = left.dropFirst(prefix.count).split(separator: "/").first else { return [] }
        return [String(child)]
    }

    func goBack() {
        flushSelectionSave()
        mutateActiveTab { t in
            guard let previous = t.backStack.popLast() else { return }
            t.forwardStack.append(t.currentPath)
            t.selection = Self.selection(in: previous, comingFrom: t.currentPath)
            t.currentPath = previous
        }
        filter = ""
        reload()
    }

    func goForward() {
        flushSelectionSave()
        mutateActiveTab { t in
            guard let next = t.forwardStack.popLast() else { return }
            t.backStack.append(t.currentPath)
            t.selection = Self.selection(in: next, comingFrom: t.currentPath)
            t.currentPath = next
        }
        filter = ""
        reload()
    }

    func goUp() {
        guard canGoUp, let url = currentURL else { return }
        let child = url.lastPathComponent
        navigate(to: url.deletingLastPathComponent()) { [weak self] in
            // Like Finder: going up a level selects the folder we were just in
            guard let self, let item = self.items.first(where: { $0.name == child }) else { return }
            self.selection = [item.url]
        }
    }

    // MARK: - Tabs (folders in the workspace)

    func selectTab(_ id: UUID) {
        guard id != activeTab?.id, id != otherPaneTabID else { return }
        flushSelectionSave()
        let key = tabKey
        store.updateWorkspace(workspaceID, view: viewID) { ws in
            // The folder being left was in use until now, however long it was looked at without browsing
            ws.markUsed(ws[keyPath: key])
            ws[keyPath: key] = id
            ws.markUsed(id)
        }
        filter = ""
        reload()
    }

    /// Switches to the previous/next folder (wrapping around)
    func selectAdjacentTab(_ offset: Int) {
        // Skip the folder shown in the other pane
        let other = otherPaneTabID
        let all = tabs.filter { $0.id != other }
        guard all.count > 1, let current = activeTab, let i = all.firstIndex(where: { $0.id == current.id }) else { return }
        let j = ((i + offset) % all.count + all.count) % all.count
        selectTab(all[j].id)
    }

    /// Switches to the nth folder (1-based)
    func selectTab(at number: Int) {
        let all = tabs
        guard all.indices.contains(number - 1) else { return }
        selectTab(all[number - 1].id)
    }

    /// 「前往資料夾」 ("Go to Folder"), the editable path bar, and pasting a path: accepts ~/, file:// URLs, quoted and
    /// shell-escaped paths (see PathInput); if it points to a file, opens its containing folder and selects it
    func goTo(path raw: String) -> Bool {
        var isDir: ObjCBool = false
        guard activeTab != nil, let path = PathInput.existingPath(in: raw),
              FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { return false }
        let url = URL(fileURLWithPath: path)
        if isDir.boolValue {
            navigate(to: url)
        } else {
            let file = url.standardizedFileURL
            navigate(to: url.deletingLastPathComponent()) { [weak self] in
                self?.selection = Set(self?.items.filter { $0.url.standardizedFileURL == file }.map(\.url) ?? [])
            }
        }
        return true
    }

    /// Takes the tab back to its root folder
    func resetTab(_ id: UUID) {
        guard id != otherPaneTabID else { return }
        flushSelectionSave()
        let key = tabKey
        store.updateWorkspace(workspaceID, view: viewID) { ws in
            ws[keyPath: key] = id
            ws.markUsed(id)
            guard let i = ws.tabs.firstIndex(where: { $0.id == id }) else { return }
            let t = ws.tabs[i]
            guard t.currentPath != t.rootPath else { return }
            ws.tabs[i].backStack.append(t.currentPath)
            ws.tabs[i].forwardStack = []
            ws.tabs[i].currentPath = t.rootPath
            ws.tabs[i].selection = []
        }
        filter = ""
        reload()
    }

    func addTabs(_ urls: [URL], at index: Int? = nil) {
        let dirs = urls.filter { Self.isDirectory($0.path) }
        guard !dirs.isEmpty else { return }
        let key = tabKey
        store.updateWorkspace(workspaceID, view: viewID) { ws in
            // New folders are temporary: below the favorites and the folders pinned in the workspace
            let pinnedCount = ws.tabs.prefix { $0.pinned || $0.kept }.count
            var insertAt = max(pinnedCount, min(index ?? ws.tabs.count, ws.tabs.count))
            for url in dirs {
                var tab = FolderTab(path: url.standardizedFileURL.path)
                tab.lastUsed = FolderTab.stamp(Date())
                ws.tabs.insert(tab, at: insertAt)
                insertAt += 1
                ws[keyPath: key] = tab.id
            }
            ws.keepPinnedFirst() // Below the groups, among the folders in no group
        }
        filter = ""
        reload()
    }

    func chooseFoldersToAdd() {
        addTabs(FolderPicker.chooseOther())
    }

    /// Where a new folder (⌘T, 「＋」) starts
    static var newTabURL: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    }

    /// ⌘T: a new folder of this workspace's own, opened right away at Downloads (like a browser's new tab), to browse from there
    func newTab() {
        addTabs([Self.newTabURL])
    }

    /// Pinned favorites can't be removed from just one workspace (they'd come straight back); unpin them instead
    func closeTab(_ id: UUID) {
        guard tabs.first(where: { $0.id == id })?.pinned != true else { return }
        flushSelectionSave() // A selection made just before closing goes with the folder
        let workspaceID = self.workspaceID, viewID = self.viewID
        store.update { $0.closeTab(id, in: workspaceID, view: viewID) }
        reloadIfTabChanged()
    }

    /// Pins one of the workspace's own folders in this workspace (see FolderTab.kept), or makes it temporary again
    func setKept(_ id: UUID, _ kept: Bool) {
        guard tabs.first(where: { $0.id == id })?.pinned == false else { return }
        flushSelectionSave()
        store.updateWorkspace(workspaceID, view: viewID) { ws in
            ws.setKept(id, kept)
            ws.markUsed(id)
        }
    }

    /// Names a folder in the sidebar; nil or empty goes back to the folder's own name
    func renameTab(_ id: UUID, to name: String?) {
        store.updateWorkspace(workspaceID, view: viewID) { $0.setCustomName(id, name) }
    }

    /// Picks a folder's sidebar icon; nil goes back to the folder's own icon
    func setTabSymbol(_ id: UUID, _ symbol: String?) {
        store.updateWorkspace(workspaceID, view: viewID) { $0.setSymbol(id, symbol) }
    }

    // MARK: Groups of temporary folders

    /// A new group at the end of the groups, with these folders in it; returns its id
    @discardableResult
    func addGroup(named name: String, with tabIDs: [UUID] = []) -> UUID? {
        var id: UUID?
        store.updateWorkspace(workspaceID, view: viewID) { id = $0.addGroup(named: name, with: tabIDs) }
        return id
    }

    /// Puts a folder in a group, or takes it out of its group with nil
    func setGroup(_ tabID: UUID, _ groupID: UUID?) {
        store.updateWorkspace(workspaceID, view: viewID) { $0.setGroup(tabID, groupID) }
    }

    func renameGroup(_ id: UUID, to name: String) {
        store.updateWorkspace(workspaceID, view: viewID) { $0.renameGroup(id, to: name) }
    }

    func setGroupCollapsed(_ id: UUID, _ collapsed: Bool) {
        store.updateWorkspace(workspaceID, view: viewID) { $0.setGroupCollapsed(id, collapsed) }
    }

    func ungroup(_ id: UUID) {
        store.updateWorkspace(workspaceID, view: viewID) { $0.ungroup(id) }
    }

    func moveGroup(_ id: UUID, toIndex index: Int) {
        store.updateWorkspace(workspaceID, view: viewID) { $0.moveGroup(id, toIndex: index) }
    }

    /// Closes every folder in a group (the group stays; ⇧⌘T brings them back into it), bottom first so they reopen in order
    func closeFolders(inGroup id: UUID) {
        flushSelectionSave()
        let workspaceID = self.workspaceID, viewID = self.viewID
        store.update { s in
            for tab in (s.workspace(workspaceID)?.tabs(in: id) ?? []).reversed() {
                s.closeTab(tab.id, in: workspaceID, view: viewID)
            }
        }
        reloadIfTabChanged()
    }

    /// Arc's "Clear": closes every temporary folder of the workspace (⇧⌘T brings them back)
    func closeTemporaryTabs() {
        flushSelectionSave()
        let workspaceID = self.workspaceID, viewID = self.viewID
        store.update { $0.closeTemporaryTabs(in: workspaceID, view: viewID) }
        reloadIfTabChanged()
    }

    /// This workspace's recently closed folders, newest first
    var recentlyClosed: [ClosedFolder] {
        store.state.recentlyClosed.filter { $0.workspaceID == workspaceID }
    }

    /// ⇧⌘T: brings back a closed folder (the most recent one, or the one picked from 「最近關閉的資料夾」) and shows it
    func reopenClosedTab(_ id: UUID? = nil) {
        flushSelectionSave()
        let workspaceID = self.workspaceID, viewID = self.viewID, key = tabKey
        store.update { $0.reopenClosedFolder(id, in: workspaceID, view: viewID, select: key) }
        filter = ""
        reload()
    }

    /// Moves one of this workspace's own folders to another workspace; pinned favorites stay, since every workspace has them
    func moveTab(_ id: UUID, toWorkspace target: UUID) {
        guard tabs.first(where: { $0.id == id })?.pinned == false else { return }
        flushSelectionSave()
        store.moveTab(id, from: workspaceID, view: viewID, to: target)
        reloadIfTabChanged()
    }

    func moveTabs(from source: IndexSet, to destination: Int) {
        store.updateWorkspace(workspaceID, view: viewID) {
            $0.tabs.move(fromOffsets: source, toOffset: destination)
            $0.keepPinnedFirst()
        }
    }

    /// Moves a tab before index (index is the position before the move; equal to the count means move to the end)
    func moveTab(_ id: UUID, toIndex index: Int) {
        guard let from = tabs.firstIndex(where: { $0.id == id }) else { return }
        moveTabs(from: IndexSet(integer: from), to: index)
    }

    /// Reorders by the given id order (unlisted tabs keep their relative order and go at the end). The temporary folders in
    /// regroup are put in the given group (nil: none) first, so a folder dragged between another group's folders joins it there.
    func setTabOrder(_ ids: [UUID], regroup: [UUID] = [], into group: UUID? = nil) {
        store.updateWorkspace(workspaceID, view: viewID) { ws in
            let exists = group.map { id in ws.groups.contains { $0.id == id } } ?? true
            for i in ws.tabs.indices where exists && regroup.contains(ws.tabs[i].id) && !ws.tabs[i].pinned && !ws.tabs[i].kept {
                ws.tabs[i].groupID = group
            }
            let rank = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
            let ordered = ws.tabs.enumerated().sorted {
                (rank[$0.element.id] ?? ids.count + $0.offset, $0.offset) < (rank[$1.element.id] ?? ids.count + $1.offset, $1.offset)
            }
            ws.tabs = ordered.map(\.element)
            ws.keepPinnedFirst()
        }
    }

    /// What the sidebar lists below the favorites, in this order: the folders pinned in the workspace, each group with its
    /// folders, then the folders in no group. Each entry is a slot of sidebarSlots (a split's two folders share one; a split
    /// pairing a favorite with an own folder lists only the own one). A slot goes where its first own folder belongs.
    struct SidebarSections {
        var kept: [[FolderTab]] = []
        var groups: [GroupSection] = []
        var loose: [[FolderTab]] = []
        struct GroupSection {
            var group: TabGroup
            var slots: [[FolderTab]]
        }
        /// Every slot, in the order shown (a collapsed group's slots included)
        var all: [[FolderTab]] { kept + groups.flatMap { $0.slots } + loose }
    }

    static func sidebarSections(_ tabs: [FolderTab], groups: [TabGroup], primary: UUID?, secondary: UUID?) -> SidebarSections {
        var result = SidebarSections()
        result.groups = groups.map { SidebarSections.GroupSection(group: $0, slots: []) }
        let index = Dictionary(uniqueKeysWithValues: groups.enumerated().map { ($1.id, $0) })
        for slot in sidebarSlots(tabs, primary: primary, secondary: secondary) {
            let own = slot.filter { !$0.pinned }
            guard let first = own.first else { continue }
            if own.contains(where: \.kept) {
                result.kept.append(own)
            } else if let g = first.groupID.flatMap({ index[$0] }) {
                result.groups[g].slots.append(own)
            } else {
                result.loose.append(own)
            }
        }
        return result
    }

    /// Sidebar display groups: the two folders in a split view are grouped together (left pane on top) at the earlier of their two positions; all others are their own groups.
    /// Display only; doesn't change the order stored in the workspace.
    static func sidebarSlots(_ tabs: [FolderTab], primary: UUID?, secondary: UUID?) -> [[FolderTab]] {
        guard let primary, let secondary, primary != secondary,
              let p = tabs.first(where: { $0.id == primary }),
              let q = tabs.first(where: { $0.id == secondary }) else { return tabs.map { [$0] } }
        var slots: [[FolderTab]] = []
        for tab in tabs {
            if tab.id == primary || tab.id == secondary {
                if !slots.contains(where: { $0.count == 2 }) { slots.append([p, q]) }
            } else {
                slots.append([tab])
            }
        }
        return slots
    }

    func relinkActiveTab() {
        guard let url = Prompt.chooseFolders(multiple: false).first else { return }
        mutateActiveTab { t in
            t.rootPath = url.standardizedFileURL.path
            t.currentPath = t.rootPath
            t.backStack = []
            t.forwardStack = []
            t.selection = []
        }
        reload()
    }

    func handleDrop(_ providers: [NSItemProvider], at index: Int? = nil) -> Bool {
        var accepted = false
        for provider in providers where provider.canLoadObject(ofClass: URL.self) {
            accepted = true
            _ = provider.loadObject(ofClass: URL.self) { [weak self] url, _ in
                guard let url else { return }
                DispatchQueue.main.async { self?.addTabs([url], at: index) }
            }
        }
        return accepted
    }

    // MARK: - File actions

    func open(_ urls: [URL]) {
        if urls.count == 1, let url = urls.first,
           let item = displayItems.first(where: { $0.url == url }) ?? items.first(where: { $0.url == url }), item.isDirectory {
            navigate(to: url)
            return
        }
        for url in urls { NSWorkspace.shared.open(url) }
    }

    func reveal(_ urls: [URL]) {
        FinderBridge.revealHere(urls)
    }

    func openCurrentInFinder() {
        if let url = currentURL { FinderBridge.openFolderHere(url) }
    }

    func openTabInFinder(_ tab: FolderTab) {
        FinderBridge.openFolderHere(URL(fileURLWithPath: tab.currentPath, isDirectory: true))
    }

    func openInTerminal(_ url: URL? = nil) {
        guard let dir = url ?? currentURL,
              let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
        NSWorkspace.shared.open([dir], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
    }

    func copyPaths(_ urls: [URL]) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(urls.map(\.path).sorted().joined(separator: "\n"), forType: .string)
        showCopiedNotice(urls.count == 1 ? L("Path Copied") : L("%ld Paths Copied", urls.count))
    }

    private func showCopiedNotice(_ text: String) {
        copiedNoticeReset?.cancel()
        copiedNotice = text
        let work = DispatchWorkItem { [weak self] in
            self?.copiedNotice = nil
        }
        copiedNoticeReset = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }

    func copyFiles(_ urls: [URL]) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(urls as [NSURL])
    }

    static func fileURLs(on pasteboard: NSPasteboard) -> [URL] {
        (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    func trash(_ urls: [URL]) {
        FileOperationCenter.shared.trash(urls) { [weak self] in self?.reload() }
    }

    /// Creates a folder, selects it once loaded, and calls completion (used to start renaming next)
    func createFolder(named name: String, then completion: ((URL) -> Void)? = nil) {
        guard let dir = currentURL else { return }
        let target = Self.uniqueDestination(for: name, in: dir)
        do {
            try FileOperationCenter.shared.createFolder(target)
            // A filter that hides the new folder would leave it invisible and skip the rename that follows: clear it
            let q = filter.trimmingCharacters(in: .whitespaces)
            if !q.isEmpty, isDeepSearch || !target.lastPathComponent.localizedCaseInsensitiveContains(q) { filter = "" }
            reload { [weak self] in
                guard let self, let url = self.items.first(where: { $0.name == target.lastPathComponent })?.url else { return }
                self.selection = [url]
                completion?(url)
            }
        } catch {
            Prompt.info(L("Couldn't Create Folder"), message: error.localizedDescription)
        }
    }

    /// Returns whether the name was actually changed
    @discardableResult
    func rename(_ url: URL, to newName: String) -> Bool {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != url.lastPathComponent else { return false }
        guard !name.contains("/"), !name.hasPrefix(".") || showHidden else {
            Prompt.info(name.contains("/") ? L("Names can't contain “/”") : L("Names that begin with “.” become hidden files"),
                        message: name.contains("/") ? "" : L("To create a hidden file, turn on “Show Hidden Files” (⇧⌘.) first."))
            return false
        }
        let target = url.deletingLastPathComponent().appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: target.path),
           target.path.lowercased() != url.path.lowercased() {
            Prompt.info(L("An item named “%@” already exists", name), message: L("Please choose a different name."))
            return false
        }
        do {
            try FileOperationCenter.shared.rename(url, to: target)
            reload { [weak self] in
                guard let self else { return }
                // Compare paths: a folder's URL from the listing ends in "/", the target built above doesn't
                self.selection = Set(self.displayItems.filter { $0.url.standardizedFileURL.path == target.standardizedFileURL.path }.map(\.url))
            }
            return true
        } catch {
            Prompt.info(L("Couldn't Rename"), message: error.localizedDescription)
            return false
        }
    }

    /// Drag and drop or paste: moves by default on the same volume, copies by default across volumes (same as Finder).
    /// Runs in the background, then selects the items placed in the current folder.
    func transfer(_ urls: [URL], into dir: URL, copy: Bool) {
        FileOperationCenter.shared.transfer(urls, into: dir, copy: copy) { [weak self] done in
            self?.reloadSelecting(done)
        }
    }

    /// Reloads and selects those items located in the current folder
    func reloadSelecting(_ urls: [URL]) {
        reload { [weak self] in
            guard let self, let current = self.currentURL?.standardizedFileURL else { return }
            let wanted = Set(urls.filter { $0.deletingLastPathComponent().standardizedFileURL == current }.map(\.lastPathComponent))
            guard !wanted.isEmpty else { return }
            self.selection = Set(self.items.filter { wanted.contains($0.name) }.map(\.url))
        }
    }

    func compress(_ urls: [URL]) {
        FileOperationCenter.shared.compress(urls) { [weak self] in self?.reloadSelecting($0) }
    }

    func extract(_ url: URL) {
        FileOperationCenter.shared.extract(url) { [weak self] in self?.reloadSelecting($0) }
    }

    /// Tags to check in the context menu: those every selected item has.
    /// Only reads from disk when fileTags hasn't finished loading (folder just opened, deep search), and:
    /// - stops as soon as the intersection becomes empty (the most common case: an untagged file ends it after the first read)
    /// - reads at most maxDiskReads items; beyond that nothing is checked, so selecting thousands of files doesn't freeze the menu on the main thread
    static func commonTags(of urls: [URL], known: [URL: [String]], ready: Bool, maxDiskReads: Int = 200,
                           read: (URL) -> [String] = FileOperationCenter.tags(of:)) -> Set<String> {
        var common: Set<String>?
        var reads = 0
        for url in urls {
            let tags: [String]
            if let cached = known[url] {
                tags = cached
            } else if ready {
                tags = [] // Fully loaded but not in fileTags: no tags
            } else {
                guard reads < maxDiskReads else { return [] }
                reads += 1
                tags = read(url)
            }
            let set = Set(tags.map(FinderTags.canonicalName))
            let next = common.map { $0.intersection(set) } ?? set
            if next.isEmpty { return [] }
            common = next
        }
        return common ?? []
    }

    func toggleTag(_ tag: String, on urls: [URL]) {
        // The view is updated via the tagsDidChange notification, rereading only these files
        FileOperationCenter.shared.toggleTag(tag, on: urls)
    }

    static func isSameVolume(_ a: URL, _ b: URL) -> Bool {
        let va = try? a.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
        let vb = try? b.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
        guard let va, let vb else { return true }
        return va.isEqual(vb)
    }

    /// On name conflicts, renames to 「名稱 2」「名稱 3」 ("Name 2", "Name 3")…
    static func uniqueDestination(for name: String, in dir: URL) -> URL {
        FileOperationCenter.uniqueDestination(for: name, in: dir)
    }
}

extension Notification.Name {
    /// Folders first, show hidden files, status bar: shared by all windows and both panes of a split view
    static let sharedBrowserPrefsChanged = Notification.Name("Perspace.sharedBrowserPrefsChanged")
}

/// An integer read and written across threads (background jobs use it to check whether they're stale)
final class AtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func set(_ v: Int) { lock.lock(); value = v; lock.unlock() }
    func get() -> Int { lock.lock(); defer { lock.unlock() }; return value }
}
