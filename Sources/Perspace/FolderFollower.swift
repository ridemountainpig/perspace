import AppKit
import Combine
import CoreServices
import Foundation

/// What Perspace remembers about a folder (or a file on the shelf) besides its path, so it can be found again after being renamed or moved elsewhere.
struct FolderBookmark: Codable, Equatable {
    /// A regular (not security-scoped) bookmark: macOS finds the folder by its identity on the volume, not only by its path
    var data: Data
    /// Inode and creation date (seconds since 1970) of the folder the bookmark was made for. They tell when another folder has
    /// taken its path (deleted and recreated), and guard against volumes that hand out the same file number again.
    var fileNumber: UInt64
    var created: Double

    /// Reads the disk; call in the background. nil when the folder can't be read or its volume doesn't support bookmarks.
    init?(path: String) {
        guard let identity = Self.identity(of: path),
              let data = try? URL(fileURLWithPath: path)
                .bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) else { return nil }
        self.data = data
        fileNumber = identity.fileNumber
        created = identity.created
    }

    /// Whether the folder at this path now is the one the bookmark was made for
    func matches(_ path: String) -> Bool {
        guard let identity = Self.identity(of: path) else { return false }
        return identity.fileNumber == fileNumber && isSameDate(identity.created)
    }

    /// Where the folder is now; nil when it's gone, in the Trash, or on a volume that isn't connected
    func locate(foldersOnly: Bool = true) -> String? {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [.withoutUI, .withoutMounting],
                                 relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        let path = url.standardizedFileURL.path
        guard foldersOnly ? FolderPicker.exists(path) : FileManager.default.fileExists(atPath: path), !Self.isInTrash(path),
              let identity = Self.identity(of: path), isSameDate(identity.created) else { return nil }
        return path
    }

    private func isSameDate(_ other: Double) -> Bool { abs(other - created) < 1 }

    private static func identity(of path: String) -> (fileNumber: UInt64, created: Double)? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let number = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value else { return nil }
        return (number, (attributes[.creationDate] as? Date)?.timeIntervalSince1970 ?? 0)
    }

    /// ~/.Trash, iCloud Drive's .Trash, and /Volumes/…/.Trashes. A folder thrown away counts as gone, not as moved.
    static func isInTrash(_ path: String) -> Bool {
        path.split(separator: "/").contains { $0 == ".Trash" || $0 == ".Trashes" }
    }
}

/// Folders found to have been renamed or moved (old path → new path)
struct FolderMoves: Equatable {
    var moves: [String: String]

    var isEmpty: Bool { moves.isEmpty }

    /// Where a path is after the moves: the folder itself, or anything inside it. The deepest moved folder decides,
    /// and each path is mapped once, so one folder taking over another's old name doesn't mix the two up.
    func map(_ path: String) -> String {
        guard !moves.isEmpty else { return path }
        var ancestor = path
        while !ancestor.isEmpty, ancestor != "/" {
            if let target = moves[ancestor] { return target + path.dropFirst(ancestor.count) }
            let parent = (ancestor as NSString).deletingLastPathComponent
            if parent == ancestor { break }
            ancestor = parent
        }
        return path
    }
}

extension AppState {
    /// Folders to find again if they move: where every tab starts and where it is now (in every window), and the favorites.
    var openFolderPaths: Set<String> {
        var paths = Set(favoriteFolders)
        for ws in workspaces {
            for tab in ws.tabs { paths.insert(tab.rootPath); paths.insert(tab.currentPath) }
        }
        for view in views { paths.formUnion(view.positions.map(\.currentPath)) }
        return paths.filter(Self.canMove)
    }

    /// The same, plus the folders that can be reopened
    var trackedFolderPaths: Set<String> {
        var paths = Set<String>()
        for closed in recentlyClosed {
            paths.insert(closed.tab.rootPath)
            paths.insert(closed.tab.currentPath)
            paths.formUnion(closed.viewPositions.map(\.position.currentPath))
        }
        return paths.filter(Self.canMove).union(openFolderPaths)
    }

    /// macOS doesn't let the home folder and its standard folders be renamed or moved, so there's nothing to follow
    private static func canMove(_ path: String) -> Bool { !fixedFolders.contains(path) }
    private static let fixedFolders: Set<String> = {
        let home = NSHomeDirectory()
        return Set(["/", home] + ["Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures", "Public"].map { home + "/" + $0 })
    }()

    /// Points everything at the folders' new places: tabs with their history in every window, favorites and their icons, closed folders.
    mutating func followMoves(_ moved: FolderMoves) {
        guard !moved.isEmpty else { return }
        func follow(_ tab: inout FolderTab) {
            tab.rootPath = moved.map(tab.rootPath)
            tab.currentPath = moved.map(tab.currentPath)
            tab.backStack = tab.backStack.map(moved.map)
            tab.forwardStack = tab.forwardStack.map(moved.map)
        }
        func follow(_ position: inout TabPosition) {
            position.currentPath = moved.map(position.currentPath)
            position.backStack = position.backStack.map(moved.map)
            position.forwardStack = position.forwardStack.map(moved.map)
        }
        func follow(_ paths: [String]) -> [String] {
            var seen = Set<String>()
            return paths.map(moved.map).filter { seen.insert($0).inserted }
        }
        for w in workspaces.indices {
            for t in workspaces[w].tabs.indices { follow(&workspaces[w].tabs[t]) }
        }
        for v in views.indices {
            for p in views[v].positions.indices { follow(&views[v].positions[p]) }
        }
        for c in recentlyClosed.indices {
            follow(&recentlyClosed[c].tab)
            for p in recentlyClosed[c].viewPositions.indices { follow(&recentlyClosed[c].viewPositions[p].position) }
        }
        favoriteFolders = follow(favoriteFolders)
        defaultFolders = follow(defaultFolders)
        favoriteSymbols = Dictionary(favoriteSymbols.map { (moved.map($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
        folderBookmarks = Dictionary(folderBookmarks.map { (moved.map($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
        syncPinnedTabs()
    }
}

/// Follows the folders in workspaces when they're renamed or moved outside Perspace (in Finder, Terminal…).
/// A folder only counts as moved when nothing is at its old path any more, so one that's swapped for a new folder of the same
/// name (a build output, a replaced copy) stays where it is. A move to another volume is a copy, which can't be followed.
///
/// Checked at launch, when Perspace becomes active, when volumes come and go, and right away while it runs (FSEvents).
/// Main thread only, apart from the scan itself.
final class FolderFollower {
    static let shared = FolderFollower(store: .shared)

    private let store: Store
    private var subscriptions: Set<AnyCancellable> = []
    private var stream: FSEventStreamRef?
    private var watched: Set<String> = []
    private var pendingCheck: DispatchWorkItem?
    private var checking = false
    private var checkAgain = false

    private static let scanQueue = DispatchQueue(label: "Perspace.followFolders", qos: .utility)
    private static let streamQueue = DispatchQueue(label: "Perspace.followFolders.events", qos: .utility)

    init(store: Store) { self.store = store }

    deinit { stopStream() }

    func start() {
        guard subscriptions.isEmpty else { return }
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.check() }
            .store(in: &subscriptions)
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didRenameVolumeNotification] {
            workspaceCenter.publisher(for: name)
                .sink { [weak self] _ in self?.scheduleCheck() }
                .store(in: &subscriptions)
        }
        // Browsing changes the paths all the time: wait for a pause, then remember the new folders and watch them
        store.$state
            .debounce(for: .seconds(0.5), scheduler: DispatchQueue.main)
            .map { [$0.trackedFolderPaths, $0.openFolderPaths] } // Reopening a closed folder changes only the second
            .removeDuplicates()
            .sink { [weak self] _ in
                guard let self else { return }
                self.watch(self.store.state.openFolderPaths)
                self.check()
            }
            .store(in: &subscriptions)
        watch(store.state.openFolderPaths)
        check()
    }

    // MARK: Checking

    private func scheduleCheck() {
        pendingCheck?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.check() }
        pendingCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    /// Looks for moved folders in the background and follows them
    func check() {
        guard !checking else { checkAgain = true; return }
        let paths = store.state.trackedFolderPaths
        let bookmarks = store.state.folderBookmarks
        checking = true
        Self.scanQueue.async { [weak self] in
            let result = Self.scan(paths, bookmarks: bookmarks)
            DispatchQueue.main.async {
                guard let self else { return }
                self.checking = false
                if self.store.follow(result), self.store === Store.shared { PlacesMonitor.shared.recheckFolders() }
                if self.checkAgain {
                    self.checkAgain = false
                    self.check()
                }
            }
        }
    }

    struct Scan {
        var moved = FolderMoves(moves: [:])
        /// New or renewed bookmarks, by the folder's path after the moves
        var bookmarks: [String: FolderBookmark] = [:]
    }

    /// Runs in the background: finds which folders moved, and makes bookmarks for those without a current one
    static func scan(_ paths: Set<String>, bookmarks: [String: FolderBookmark]) -> Scan {
        var result = Scan()
        for path in paths {
            let place: String
            if FolderPicker.exists(path) {
                place = respelled(path) ?? path
                if place == path, let bookmark = bookmarks[path], bookmark.matches(path) { continue }
            } else if let found = bookmarks[path]?.locate(), found != path {
                place = found
            } else {
                continue
            }
            if place != path { result.moved.moves[path] = place }
            if let bookmark = FolderBookmark(path: place) { result.bookmarks[place] = bookmark }
        }
        return result
    }

    /// Only upper/lower case changed ("docs" → "Docs"), in the folder's name or a folder's above it: the old path still works
    /// on most volumes, but the name shown would be the old one. nil when it's spelled as on disk.
    private static func respelled(_ path: String) -> String? {
        var actual = ""
        var walked = ""
        for part in path.split(separator: "/").map(String.init) {
            walked += "/" + part
            let name = (try? URL(fileURLWithPath: walked, isDirectory: true).resourceValues(forKeys: [.nameKey]))?.name
            actual += "/" + (name.flatMap { $0.caseInsensitiveCompare(part) == .orderedSame ? $0 : nil } ?? part)
        }
        return actual.isEmpty || actual == path ? nil : actual
    }

    // MARK: Watching

    /// One FSEvents stream over all the folders. WatchRoot reports when a folder, or any folder above it, is renamed or moved;
    /// events about their contents are ignored (DirectoryWatcher handles the folder on screen).
    private func watch(_ paths: Set<String>) {
        guard paths != watched || stream == nil else { return }
        stopStream()
        watched = paths
        guard !paths.isEmpty else { return }
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passRetained(WeakFollower(self)).toOpaque(),
            retain: nil,
            release: { info in
                guard let info else { return }
                Unmanaged<WeakFollower>.fromOpaque(info).release()
            },
            copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, _, flags, _ in
            guard let info else { return }
            let rootChanged = FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged)
            guard (0..<count).contains(where: { flags[$0] & rootChanged != 0 }) else { return }
            let box = Unmanaged<WeakFollower>.fromOpaque(info).takeUnretainedValue()
            DispatchQueue.main.async { box.follower?.scheduleCheck() }
        }
        guard let created = FSEventStreamCreate(nil, callback, &context, Array(paths) as CFArray,
                                                FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5,
                                                FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot)) else { return }
        FSEventStreamSetDispatchQueue(created, Self.streamQueue)
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            return
        }
        stream = created
    }

    private func stopStream() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    /// Lets the FSEvents callback (a C function) reach the follower without keeping it alive
    private final class WeakFollower {
        weak var follower: FolderFollower?
        init(_ follower: FolderFollower) { self.follower = follower }
    }
}
