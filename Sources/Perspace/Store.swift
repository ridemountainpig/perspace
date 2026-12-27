import Combine
import Foundation
import SwiftUI

/// Single source of truth for all workspaces, tabs, and desktop bindings. Main thread only.
final class Store: ObservableObject {
    static let shared = Store()

    @Published private(set) var state: AppState {
        didSet { workspaceCache.removeAll(keepingCapacity: true) }
    }
    /// Workspaces as each window sees them, worked out once per change of state. One redraw of a window asks dozens of times
    /// (the sidebar asks per row), and for a window browsing through a view each answer rebuilds every folder's place.
    private var workspaceCache: [WorkspaceCacheKey: Workspace] = [:]
    private struct WorkspaceCacheKey: Hashable {
        let id: UUID
        let view: UUID?
    }
    /// Views of the workspace windows open now (kept up to date by WindowCoordinator); they survive their desktop being unbound
    var openViewIDs: Set<UUID> = []
    let fileURL: URL
    private var pendingSave: DispatchWorkItem?

    private convenience init() {
        // For development: SF_STATE_DIR points to another folder, so trying out the tour and other flows doesn't touch the real settings
        let dir = ProcessInfo.processInfo.environment["SF_STATE_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Perspace", isDirectory: true)
        self.init(stateDirectory: dir)
    }

    /// Loads from state.json in a folder. The app uses shared; tests create their own Store with a temporary folder.
    init(stateDirectory dir: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("state.json")

        guard fm.fileExists(atPath: fileURL.path) else {
            state = AppState()
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        lossyDecodeSkipped = 0
        if let data = try? Data(contentsOf: fileURL), var decoded = try? decoder.decode(AppState.self, from: data) {
            // Settings from before favorites were pinned: give every workspace its pinned tabs (reusing its own tab at the same folder)
            decoded.syncPinnedTabs()
            state = decoded
            // Settings file written by a newer app version: fields this version doesn't know would be dropped on save, so keep a copy of the original too
            let fromNewerVersion = decoded.schemaVersion > AppState.currentSchemaVersion
            if lossyDecodeSkipped > 0 || fromNewerVersion {
                // Some broken entries were skipped: the next save would lose them, so keep a copy of the original first
                let kind = fromNewerVersion ? "newer-v\(decoded.schemaVersion)" : "partial"
                let backup = dir.appendingPathComponent("state.\(kind)-\(Int(Date().timeIntervalSince1970)).json")
                try? fm.copyItem(at: fileURL, to: backup)
                // If the backup fails, don't save for now: saving would lose those entries forever
                if !fm.fileExists(atPath: backup.path) { savingBlocked = true }
            }
        } else {
            // The file exists but can't be read (corrupt, no permission, transient read error): back it up, then start from scratch,
            // so the next save doesn't overwrite the user's data; after launch, tell the user where the backup is.
            let backup = dir.appendingPathComponent("state.corrupt-\(Int(Date().timeIntervalSince1970)).json")
            try? fm.copyItem(at: fileURL, to: backup)
            loadProblemBackup = fm.fileExists(atPath: backup.path) ? backup : nil
            loadFailed = true
            // Even the backup failed (usually the same permission or I/O problem): don't save during this run, never overwrite the original settings
            savingBlocked = loadProblemBackup == nil
            state = AppState()
        }
    }

    /// In memory only: nothing is read or ever written (Little Perspace)
    init(unsaved state: AppState) {
        self.state = state
        fileURL = URL(fileURLWithPath: "/dev/null")
        savingBlocked = true
    }

    /// The settings file couldn't be read at launch
    private(set) var loadFailed = false
    private(set) var loadProblemBackup: URL?
    /// The original settings couldn't be backed up: don't save during this run, to avoid overwriting them
    private(set) var savingBlocked = false

    /// Call once after launch: if the settings file couldn't be read, explain what happened and where the backup is
    func reportLoadProblemIfNeeded() {
        guard loadFailed else { return }
        loadFailed = false
        let message = loadProblemBackup.map { L("Your previous settings were backed up to:\n%@", $0.path) }
            ?? L("A backup couldn't be created. To avoid overwriting your previous settings, changes won't be saved this session.")
        Prompt.info(L("Couldn't read your previous workspace settings, so Perspace started fresh"), message: message)
    }

    // MARK: - Writing

    /// Changes settings and schedules a save. If nothing actually changed (e.g. body returned early), the UI isn't notified and nothing is written.
    func update(_ body: (inout AppState) -> Void) {
        var next = state
        body(&next)
        guard next != state else { return }
        state = next
        scheduleSave()
    }

    /// With a view, changes the workspace as that window sees it (see AppState.updateWorkspace)
    func updateWorkspace(_ id: UUID, view: UUID? = nil, _ body: (inout Workspace) -> Void) {
        update { $0.updateWorkspace(id, view: view, body) }
    }

    /// Posted (with the store as object) after folders in the settings were pointed at their new places
    static let foldersDidMove = Notification.Name("Perspace.foldersDidMove")

    /// Applies what FolderFollower found: moved folders are followed everywhere, and bookmarks are kept for the folders in use.
    /// Returns whether any folder was followed.
    @discardableResult
    func follow(_ scan: FolderFollower.Scan) -> Bool {
        update { s in
            s.followMoves(scan.moved)
            s.folderBookmarks.merge(scan.bookmarks) { $1 }
            let tracked = s.trackedFolderPaths
            s.folderBookmarks = s.folderBookmarks.filter { tracked.contains($0.key) }
        }
        guard !scan.moved.isEmpty else { return false }
        NotificationCenter.default.post(name: Self.foldersDidMove, object: self)
        return true
    }

    private func scheduleSave() {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveInBackground() }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// Writes happen here, in order. Encoding every workspace, folder, history and selection and replacing the file
    /// used to run on the main thread after every browse or selection.
    private let saveQueue = DispatchQueue(label: "Perspace.save", qos: .utility)

    /// The scheduled save: the main thread only takes a copy of the settings
    private func saveInBackground() {
        pendingSave?.cancel()
        pendingSave = nil
        guard !savingBlocked else { return }
        let snapshot = state, url = fileURL
        saveQueue.async { [weak self] in
            let error = Self.write(snapshot, to: url)
            DispatchQueue.main.async { self?.saveFinished(error) }
        }
    }

    /// Saves before returning (quitting, tests). Runs after any scheduled save still being written, so an older copy can't land on top of this one.
    func saveNow() {
        pendingSave?.cancel()
        pendingSave = nil
        guard !savingBlocked else { return }
        let snapshot = state, url = fileURL
        let error = saveQueue.sync { Self.write(snapshot, to: url) }
        saveFinished(error)
    }

    private static func write(_ state: AppState, to url: URL) -> Error? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        do {
            let data = try encoder.encode(state)
            try data.write(to: url, options: .atomic)
            return nil
        } catch {
            return error
        }
    }

    private func saveFinished(_ error: Error?) {
        guard let error else {
            saveFailureReported = false
            return
        }
        NSLog("Perspace: couldn't save settings: %@", error.localizedDescription)
        // Alert only once per streak of failures (saves happen every 0.5 s, so it can't alert every time); alert again only after a success followed by another failure.
        // Defer the dialog to the next run loop pass: saveNow may be called while the app is quitting, which shouldn't get stuck on a dialog.
        guard !saveFailureReported else { return }
        saveFailureReported = true
        let path = fileURL.path
        DispatchQueue.main.async {
            Prompt.info(L("Couldn't save workspace settings"),
                        message: L("Changes made now may be lost after reopening. Make sure the disk has free space and this location is writable:\n%@\n\n%@",
                                   path, error.localizedDescription))
        }
    }

    /// Already alerted about the save failure
    private var saveFailureReported = false

    // MARK: - Workspaces

    func workspace(_ id: UUID, view: UUID? = nil) -> Workspace? {
        let key = WorkspaceCacheKey(id: id, view: view)
        if let cached = workspaceCache[key] { return cached }
        guard let workspace = state.workspace(id, view: view) else { return nil }
        workspaceCache[key] = workspace
        return workspace
    }

    /// Appends a number when the name is taken, e.g. "DEV 2"
    func uniqueName(_ base: String, excluding id: UUID? = nil) -> String {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let names = Set(state.workspaces.filter { $0.id != id }.map(\.name))
        guard names.contains(trimmed) else { return trimmed }
        var n = 2
        while names.contains("\(trimmed) \(n)") { n += 1 }
        return "\(trimmed) \(n)"
    }

    func moveWorkspaces(from source: IndexSet, to destination: Int) {
        update { $0.workspaces.move(fromOffsets: source, toOffset: destination) }
    }

    @discardableResult
    func addWorkspace(named name: String, colorHex: String? = nil) -> Workspace {
        var ws = Workspace(name: uniqueName(name))
        // Store the color at creation time, so it doesn't change when other workspaces are deleted or reordered
        ws.colorHex = colorHex ?? WorkspaceTheme.suggestedHex(for: state.workspaces)
        // Starts with the favorite folders pinned at the top; folders of its own are added later (⌘T)
        ws.syncPinned(state.favoriteFolders)
        ws.activeTabID = ws.tabs.first?.id
        update { $0.workspaces.append(ws) }
        return ws
    }

    func deleteWorkspace(_ id: UUID) {
        update { s in
            s.workspaces.removeAll { $0.id == id }
            s.bindings.removeAll { $0.workspaceID == id }
            s.recentlyClosed.removeAll { $0.workspaceID == id }
            s.pruneViews(keeping: openViewIDs)
        }
    }

    // MARK: - Favorite folders

    func addFavorites(_ urls: [URL]) {
        let paths = urls.map { $0.standardizedFileURL.path }
        update { s in
            for p in paths where !s.favoriteFolders.contains(p) { s.favoriteFolders.append(p) }
            s.syncPinnedTabs()
        }
    }

    /// Unpins a favorite folder: it leaves the top of the sidebar in every workspace
    func removeFavorite(_ path: String) {
        update { s in
            s.favoriteFolders.removeAll { $0 == path }
            s.defaultFolders.removeAll { $0 == path }
            s.favoriteSymbols[path] = nil
            s.syncPinnedTabs()
        }
    }

    func isFavorite(_ path: String) -> Bool { state.favoriteFolders.contains(path) }

    /// A window closed: drop its view if no desktop uses it either
    func pruneUnusedViews() {
        update { $0.pruneViews(keeping: openViewIDs) }
    }

    /// Picks the icon a favorite folder shows in the sidebar; nil goes back to the standard one
    func setFavoriteSymbol(_ symbol: String?, for path: String) {
        update { $0.favoriteSymbols[path] = symbol }
    }

    /// Pins one of a workspace's own folders where it is now: it moves up into the favorites (with its browsing history)
    /// and appears at the top of every other workspace too
    func pinTab(_ tabID: UUID, in workspaceID: UUID, view: UUID? = nil) {
        update { s in
            // Already a favorite: syncPinned would keep the existing pinned tab and drop this one with its history
            guard let tab = s.workspace(workspaceID, view: view)?.tabs.first(where: { $0.id == tabID }),
                  !s.favoriteFolders.contains(tab.currentPath) else { return }
            let path = tab.currentPath
            // The icon picked for it in the sidebar becomes the favorite's icon (its custom name is dropped: a favorite is named after its folder)
            if let symbol = tab.symbol, s.favoriteSymbols[path] == nil { s.favoriteSymbols[path] = symbol }
            s.updateWorkspace(workspaceID, view: view) { ws in
                guard let t = ws.tabs.firstIndex(where: { $0.id == tabID }) else { return }
                ws.tabs[t].rootPath = path
                ws.tabs[t].pinned = true
            }
            if !s.favoriteFolders.contains(path) { s.favoriteFolders.append(path) }
            s.syncPinnedTabs()
        }
    }

    // MARK: - Closing unused folders

    /// Closes folders that haven't been used for the chosen time (see AppState.closeStaleTabs)
    func closeStaleTabs(now: Date = Date()) {
        update { $0.closeStaleTabs(now: now) }
    }

    /// Settings: how long a workspace's own folder may go unused before it closes (0: never). Applies right away.
    func setAutoCloseHours(_ hours: Int) {
        update { s in
            s.autoCloseHours = hours > 0 ? hours : nil
            s.closeStaleTabs()
        }
    }

    private var staleCheck: Timer?

    /// Checks now and then every hour while the app runs (it can stay open for weeks)
    func startClosingStaleTabs() {
        closeStaleTabs()
        staleCheck?.invalidate()
        let timer = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in self?.closeStaleTabs() }
        timer.tolerance = 300
        RunLoop.main.add(timer, forMode: .common)
        staleCheck = timer
    }

    /// Moves one of a workspace's own folders to another workspace (see AppState.moveTab)
    func moveTab(_ tabID: UUID, from sourceID: UUID, view: UUID? = nil, to targetID: UUID) {
        update { $0.moveTab(tabID, from: sourceID, view: view, to: targetID) }
    }

    /// Adds folders to a workspace as temporary ones, without showing them
    func addFolders(_ urls: [URL], to workspaceID: UUID) {
        updateWorkspace(workspaceID) { ws in
            for url in urls {
                var tab = FolderTab(path: url.standardizedFileURL.path)
                tab.lastUsed = FolderTab.stamp(Date())
                ws.tabs.append(tab)
            }
            ws.keepPinnedFirst()
        }
    }

    func moveFavorites(from source: IndexSet, to destination: Int) {
        update { s in
            s.favoriteFolders.move(fromOffsets: source, toOffset: destination)
            s.defaultFolders = s.favoriteFolders.filter { s.defaultFolders.contains($0) }
            s.syncPinnedTabs()
        }
    }

    // MARK: - Desktop bindings

    /// Whether the stored clue `stored` refers to the currently existing desktop `live`.
    static func matches(_ stored: SpaceKey, _ live: SpaceKey, liveUUIDs: Set<String>, allowIndexFallback: Bool) -> Bool {
        if !stored.spaceUUID.isEmpty, stored.spaceUUID == live.spaceUUID { return true }
        guard allowIndexFallback else { return false }
        // Fall back to "display + desktop index" only when the UUID doesn't match, and only if the stored UUID no longer exists, to avoid false matches.
        let storedUUIDGone = stored.spaceUUID.isEmpty || !liveUUIDs.contains(stored.spaceUUID)
        return storedUUIDGone && stored.displayUUID == live.displayUUID && stored.index == live.index
    }

    /// Match by "display + desktop index" only when the UUIDs of all desktops on that display have changed.
    /// If any stored UUID on the display still matches, UUIDs are stable; the one that doesn't match is a deleted desktop,
    /// and its binding (or "not needed") must not take over another desktop that shifted into the same position.
    private func indexFallbackAllowed(_ live: Set<String>, display: String) -> Bool {
        let stored = state.bindings.map(\.key) + state.ignoredSpaces
        return !stored.contains { $0.displayUUID == display && !$0.spaceUUID.isEmpty && live.contains($0.spaceUUID) }
    }

    /// When every desktop UUID on a display was regenerated, move *all* stored clues on that display to the new UUIDs in one step.
    /// Updating them one desktop at a time would make the first refreshed binding look like proof that "UUIDs are stable",
    /// and every other binding (and "not needed" desktop) on that display would then be treated as a deleted desktop.
    private func adoptRegeneratedUUIDs(in snapshot: SpaceSnapshot) {
        let live = snapshot.liveSpaceUUIDs
        let displays = Set(snapshot.spaces.map(\.key.displayUUID)).filter { indexFallbackAllowed(live, display: $0) }
        guard !displays.isEmpty else { return }
        func current(_ key: SpaceKey) -> SpaceKey? {
            guard displays.contains(key.displayUUID) else { return nil }
            return snapshot.spaces.first {
                !$0.isFullscreen && !$0.key.spaceUUID.isEmpty
                    && $0.key.displayUUID == key.displayUUID && $0.key.index == key.index
            }?.key
        }
        update { s in
            for i in s.bindings.indices { if let key = current(s.bindings[i].key) { s.bindings[i].key = key } }
            for i in s.ignoredSpaces.indices { if let key = current(s.ignoredSpaces[i]) { s.ignoredSpaces[i] = key } }
        }
    }

    /// Finds the workspace bound to this desktop. With refresh, also updates the binding's clues to the latest values;
    /// pass false for display-only uses (menu bar, tour): opening a menu shouldn't rewrite bindings.
    func resolveWorkspace(for space: SpaceInfo, in snapshot: SpaceSnapshot, refresh: Bool = true) -> UUID? {
        resolveBinding(for: space, in: snapshot, refresh: refresh)?.workspaceID
    }

    /// Like resolveWorkspace, plus which view that desktop's window uses
    func resolveBinding(for space: SpaceInfo, in snapshot: SpaceSnapshot, refresh: Bool = true) -> SpaceBinding? {
        if refresh { adoptRegeneratedUUIDs(in: snapshot) }
        let live = snapshot.liveSpaceUUIDs
        let fallback = indexFallbackAllowed(live, display: space.key.displayUUID)
        let byUUID = state.bindings.firstIndex { !$0.key.spaceUUID.isEmpty && $0.key.spaceUUID == space.key.spaceUUID }
        guard let i = byUUID ?? state.bindings.firstIndex(where: {
            Store.matches($0.key, space.key, liveUUIDs: live, allowIndexFallback: fallback)
        }) else {
            return nil
        }
        guard workspace(state.bindings[i].workspaceID) != nil else { return nil }
        if refresh, state.bindings[i].key != space.key {
            update { $0.bindings[i].key = space.key; $0.bindings[i].lastSeen = Date() }
        }
        return state.bindings[i]
    }

    /// The workspace's first desktop (a workspace can be bound to several)
    func binding(for workspaceID: UUID) -> SpaceBinding? {
        state.bindings.first { $0.workspaceID == workspaceID }
    }

    func bindings(for workspaceID: UUID) -> [SpaceBinding] {
        state.bindings.filter { $0.workspaceID == workspaceID }
    }

    /// Uses the workspace on this desktop too. A desktop has at most one workspace, but a workspace can be on several desktops:
    /// the first one browses the workspace itself, each further one gets its own view, starting where the workspace is now.
    /// `reusing`: the view of the workspace's window already on this desktop, so that window stays as it is.
    /// `ownStateInUse`: a window elsewhere already browses the workspace itself, so this desktop needs a view even if no desktop is bound to it.
    /// Returns the view this desktop's window uses (nil: the workspace itself).
    @discardableResult
    func bind(_ workspaceID: UUID, to space: SpaceInfo, in snapshot: SpaceSnapshot,
              reusing view: UUID? = nil, ownStateInUse: Bool = false) -> UUID? {
        // Before a fresh UUID is stored: otherwise it would switch off the index fallback for the other desktops on this display
        adoptRegeneratedUUIDs(in: snapshot)
        let live = snapshot.liveSpaceUUIDs
        let fallback = indexFallbackAllowed(live, display: space.key.displayUUID)
        func here(_ key: SpaceKey) -> Bool { Store.matches(key, space.key, liveUUIDs: live, allowIndexFallback: fallback) }
        if let existing = state.bindings.first(where: { $0.workspaceID == workspaceID && here($0.key) }) {
            return existing.viewID
        }
        var viewID: UUID?
        update { s in
            s.bindings.removeAll { here($0.key) }
            s.ignoredSpaces.removeAll { here($0) }
            if let view, s.views.contains(where: { $0.id == view && $0.workspaceID == workspaceID }) {
                viewID = view
                s.bindings.removeAll { $0.viewID == view }
            } else if ownStateInUse || s.bindings.contains(where: { $0.workspaceID == workspaceID && $0.viewID == nil }),
                      let ws = s.workspaces.first(where: { $0.id == workspaceID }) {
                let view = WorkspaceView(copying: ws)
                s.views.append(view)
                viewID = view.id
            }
            s.bindings.append(SpaceBinding(workspaceID: workspaceID, key: space.key, lastSeen: Date(), viewID: viewID))
            s.pruneViews(keeping: openViewIDs)
        }
        return viewID
    }

    /// A window was dragged to another desktop (Mission Control): its binding follows it, keeping its view
    func moveBinding(of workspaceID: UUID, view: UUID?, to space: SpaceInfo, in snapshot: SpaceSnapshot) {
        adoptRegeneratedUUIDs(in: snapshot)
        let live = snapshot.liveSpaceUUIDs
        let fallback = indexFallbackAllowed(live, display: space.key.displayUUID)
        func here(_ key: SpaceKey) -> Bool { Store.matches(key, space.key, liveUUIDs: live, allowIndexFallback: fallback) }
        update { s in
            s.bindings.removeAll { ($0.workspaceID == workspaceID && $0.viewID == view) || here($0.key) }
            s.ignoredSpaces.removeAll { here($0) }
            s.bindings.append(SpaceBinding(workspaceID: workspaceID, key: space.key, lastSeen: Date(), viewID: view))
            s.pruneViews(keeping: openViewIDs)
        }
    }

    /// Unbinds the workspace from every desktop
    func unbind(_ workspaceID: UUID) {
        update { s in
            s.bindings.removeAll { $0.workspaceID == workspaceID }
            s.pruneViews(keeping: openViewIDs)
        }
    }

    /// Unbinds the workspace from this one desktop only
    func unbind(_ workspaceID: UUID, from space: SpaceInfo, in snapshot: SpaceSnapshot) {
        let live = snapshot.liveSpaceUUIDs
        let fallback = indexFallbackAllowed(live, display: space.key.displayUUID)
        update { s in
            s.bindings.removeAll {
                $0.workspaceID == workspaceID && Store.matches($0.key, space.key, liveUUIDs: live, allowIndexFallback: fallback)
            }
            s.pruneViews(keeping: openViewIDs)
        }
    }

    func isIgnored(_ space: SpaceInfo, in snapshot: SpaceSnapshot) -> Bool {
        let live = snapshot.liveSpaceUUIDs
        let fallback = indexFallbackAllowed(live, display: space.key.displayUUID)
        return state.ignoredSpaces.contains { Store.matches($0, space.key, liveUUIDs: live, allowIndexFallback: fallback) }
    }

    /// This desktop doesn't need a workspace. Any workspace bound to it is unbound too:
    /// bindings are checked before "not needed" when matching, so if left in place the workspace would reopen there by itself next time.
    func ignore(_ space: SpaceInfo, in snapshot: SpaceSnapshot? = nil) {
        if let snapshot { adoptRegeneratedUUIDs(in: snapshot) }
        let live = snapshot?.liveSpaceUUIDs ?? []
        let fallback = snapshot != nil && indexFallbackAllowed(live, display: space.key.displayUUID)
        update { state in
            state.bindings.removeAll {
                $0.key == space.key || Store.matches($0.key, space.key, liveUUIDs: live, allowIndexFallback: fallback)
            }
            if !state.ignoredSpaces.contains(space.key) { state.ignoredSpaces.append(space.key) }
            state.pruneViews(keeping: openViewIDs)
        }
    }
}
