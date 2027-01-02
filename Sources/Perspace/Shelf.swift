import AppKit
import Combine
import Foundation
import QuickLookThumbnailing

/// A file or folder kept on the shelf. Only where it is gets remembered: nothing is copied, and taking it off the shelf never touches the file.
struct ShelfItem: Codable, Equatable, Identifiable {
    var path: String
    /// Finds the item again after it's renamed or moved on its volume (made in the background once it's on the shelf)
    var bookmark: FolderBookmark?

    var id: String { path }
    var url: URL { URL(fileURLWithPath: path) }
    var name: String { (path as NSString).lastPathComponent }
    var parent: String { (path as NSString).deletingLastPathComponent }
}

extension AppState {
    static let shelfLimit = 100

    /// Adds the paths not on the shelf yet, at the end, as long as there's room. Returns how many didn't fit.
    mutating func addToShelf(_ paths: [String]) -> Int {
        var known = Set(shelf.map(\.path))
        var rejected = 0
        for path in paths where known.insert(path).inserted {
            if shelf.count < Self.shelfLimit { shelf.append(ShelfItem(path: path)) } else { rejected += 1 }
        }
        return rejected
    }

    /// Points shelf items at their new places (old path → new path) and keeps their new bookmarks (by the path after the moves).
    /// An item that ends up where another one already is leaves the shelf: each file is there once.
    mutating func followShelf(_ moved: [String: String], bookmarks: [String: FolderBookmark]) {
        var seen = Set<String>()
        shelf = shelf.compactMap { item in
            var item = item
            item.path = moved[item.path] ?? item.path
            if let bookmark = bookmarks[item.path] { item.bookmark = bookmark }
            return seen.insert(item.path).inserted ? item : nil
        }
    }
}

/// The shelf: files collected from anywhere, to drag out or move together later. One for the whole app, shown in the corner of every
/// workspace window and of Little Perspace (see ShelfView), and saved with the settings. Main thread only, apart from the scan.
final class Shelf: ObservableObject {
    static let shared = Shelf(store: .shared)

    @Published private(set) var items: [ShelfItem]
    /// Paths of items that aren't there now: deleted, in the Trash, or on a disk that isn't connected
    @Published private(set) var missing: Set<String> = []
    @Published private(set) var icons: [String: NSImage] = [:]
    /// Pictures of the contents, for files that have one (images, PDFs…)
    @Published private(set) var thumbnails: [String: NSImage] = [:]
    /// Names of the folders the items are in, as Finder shows them
    @Published private(set) var folderNames: [String: String] = [:]
    /// Shown briefly in the list when not everything fit
    @Published private(set) var notice: String?

    private let store: Store
    private var subscriptions: Set<AnyCancellable> = []
    private var noticeReset: DispatchWorkItem?
    private var pendingCheck: DispatchWorkItem?
    private var checking = false
    private var checkAgain = false
    /// Goes up with every change, so a scan of an earlier shelf isn't applied to this one
    private var revision = 0
    /// The folders the items are in: anything added, removed or renamed there may be one of them
    private var watchers: [String: DispatchSourceFileSystemObject] = [:]

    /// What each thumbnail was made from (or asked for): a changed file gets a new one
    private var thumbnailDates: [String: Date] = [:]
    private var pendingThumbnails: Set<String> = []

    private static let scanQueue = DispatchQueue(label: "Perspace.shelf", qos: .utility)

    init(store: Store) {
        self.store = store
        items = store.state.shelf
        store.$state.map(\.shelf).removeDuplicates().dropFirst()
            .sink { [weak self] next in
                guard let self else { return }
                let pathsChanged = self.items.map(\.path) != next.map(\.path)
                self.items = next
                self.revision += 1
                // $state is published before the store has the new value
                if pathsChanged { DispatchQueue.main.async { [weak self] in self?.check() } }
            }
            .store(in: &subscriptions)
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            workspaceCenter.publisher(for: name).sink { [weak self] _ in self?.scheduleCheck() }.store(in: &subscriptions)
        }
        // Little Perspace gets the keyboard without the app becoming active, so windows are what counts
        NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)
            .sink { [weak self] _ in self?.scheduleCheck() }
            .store(in: &subscriptions)
        check()
    }

    deinit { watchers.values.forEach { $0.cancel() } }

    // MARK: - Contents

    /// The items that can be used now, in order
    var available: [URL] { items.filter { !missing.contains($0.path) }.map(\.url) }

    func isMissing(_ item: ShelfItem) -> Bool { missing.contains(item.path) }

    func image(for item: ShelfItem) -> NSImage? { thumbnails[item.path] ?? icons[item.path] }

    func contains(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return items.contains { $0.path == path }
    }

    func add(_ urls: [URL]) {
        let paths = urls.map { $0.standardizedFileURL.path }
        var rejected = 0
        store.update { rejected = $0.addToShelf(paths) }
        guard rejected > 0 else { return }
        NSSound.beep()
        show(notice: L("The shelf is full (up to %ld items). Not added: %ld", AppState.shelfLimit, rejected))
    }

    func remove(_ paths: Set<String>) {
        store.update { $0.shelf.removeAll { paths.contains($0.path) } }
    }

    func clear() {
        store.update { $0.shelf = [] }
    }

    private func show(notice text: String) {
        noticeReset?.cancel()
        notice = text
        let work = DispatchWorkItem { [weak self] in self?.notice = nil }
        noticeReset = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    }

    // MARK: - Moving and copying everything

    /// Moves or copies every available item into the folder the model shows. What was moved leaves the shelf;
    /// items that were skipped, failed or were cancelled stay on it, and so does everything after a copy.
    func transferAll(into model: BrowserModel, copy: Bool, completion: (() -> Void)? = nil) {
        // Moving a folder takes what's inside along, so such an item can't be moved by itself any more
        let all = available
        let urls = copy ? all : Self.outermost(all)
        guard let dir = model.currentURL?.standardizedFileURL, model.missingPath == nil, !urls.isEmpty else {
            NSSound.beep()
            return
        }
        FileOperationCenter.shared.transferPairs(urls, into: dir, copy: copy) { [weak self, weak model] done in
            if !copy {
                var finished = Self.taken(along: done.map { ($0.source.path, $0.destination.path) }, of: all.map(\.path))
                // Already in this folder: nothing to move, and it's where it was wanted
                finished.formUnion(urls.map(\.path).filter { ($0 as NSString).deletingLastPathComponent == dir.path })
                self?.remove(finished)
            }
            model?.reloadSelecting(done.map(\.destination))
            completion?()
        }
    }

    /// The items that went along with these moves: the moved ones and what's inside a moved folder.
    /// By both paths, as a long job's first items may already have been followed to their new place.
    static func taken(along moves: [(from: String, to: String)], of paths: [String]) -> Set<String> {
        var result = Set<String>()
        for path in paths {
            for move in moves where path == move.from || path.hasPrefix(move.from + "/") {
                result.formUnion([path, move.to + path.dropFirst(move.from.count)])
            }
        }
        return result
    }

    /// Without the items that are inside another one of them
    static func outermost(_ urls: [URL]) -> [URL] {
        let paths = Set(urls.map(\.path))
        return urls.filter { url in
            var parent = (url.path as NSString).deletingLastPathComponent
            while parent != "/", !parent.isEmpty {
                if paths.contains(parent) { return false }
                parent = (parent as NSString).deletingLastPathComponent
            }
            return true
        }
    }

    // MARK: - Checking where the items are

    private func scheduleCheck() {
        guard pendingCheck == nil, !items.isEmpty else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.pendingCheck = nil
            self?.check()
        }
        pendingCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    /// Looks in the background (a disk may be slow to answer) for items that are gone, back, renamed or moved
    func check() {
        guard !checking else { checkAgain = true; return }
        let current = store.state.shelf
        guard !current.isEmpty else {
            if !missing.isEmpty { missing = [] }
            if !icons.isEmpty { icons = [:] }
            if !thumbnails.isEmpty { thumbnails = [:] }
            if !folderNames.isEmpty { folderNames = [:] }
            thumbnailDates = [:]
            pendingThumbnails = []
            watch([])
            return
        }
        checking = true
        let knownIcons = Set(icons.keys)
        let scanned = revision
        Self.scanQueue.async { [weak self] in
            let scan = Self.scan(current, knownIcons: knownIcons)
            DispatchQueue.main.async {
                guard let self else { return }
                self.checking = false
                let outdated = self.revision != scanned
                if !outdated { self.apply(scan) }
                if outdated || self.checkAgain {
                    self.checkAgain = false
                    self.check()
                }
            }
        }
    }

    struct Scan {
        /// Old path → new path
        var moved: [String: String] = [:]
        /// New bookmarks, by the path after the moves
        var bookmarks: [String: FolderBookmark] = [:]
        var missing: Set<String> = []
        var icons: [String: NSImage] = [:]
        /// Modification dates of the files (not folders, which have no picture of their contents)
        var modified: [String: Date] = [:]
        var folders: Set<String> = []
        var folderNames: [String: String] = [:]
    }

    /// Runs in the background
    static func scan(_ items: [ShelfItem], knownIcons: Set<String> = []) -> Scan {
        var result = Scan()
        func nameFolder(of path: String) {
            let parent = (path as NSString).deletingLastPathComponent
            if result.folderNames[parent] == nil { result.folderNames[parent] = FolderPicker.displayName(parent) }
        }
        for item in items {
            var path = item.path
            // Whatever is at its path is the item, even when the original still exists elsewhere: many apps save by
            // renaming the old file aside and writing a new one, and following the bookmark would lead to the backup
            if !FileManager.default.fileExists(atPath: path) {
                guard let found = item.bookmark?.locate(foldersOnly: false), found != path else {
                    result.missing.insert(path)
                    nameFolder(of: path)
                    continue
                }
                result.moved[path] = found
                path = found
            }
            if path != item.path || item.bookmark?.matches(path) != true, let bookmark = FolderBookmark(path: path) {
                result.bookmarks[path] = bookmark
            }
            nameFolder(of: path)
            let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
            if values?.isDirectory == true {
                result.folders.insert(path)
            } else {
                result.modified[path] = values?.contentModificationDate ?? .distantPast
            }
            if !knownIcons.contains(path) { result.icons[path] = NSWorkspace.shared.icon(forFile: path) }
        }
        return result
    }

    func apply(_ scan: Scan) {
        if missing != scan.missing { missing = scan.missing }
        store.update { $0.followShelf(scan.moved, bookmarks: scan.bookmarks) }
        // An item that's missing keeps the icon it had
        let paths = Set(items.map(\.path))
        let nextIcons = icons.merging(scan.icons) { $1 }.filter { paths.contains($0.key) }
        if !scan.icons.isEmpty || nextIcons.count != icons.count { icons = nextIcons }
        if folderNames != scan.folderNames { folderNames = scan.folderNames }
        for (old, new) in scan.moved {
            if let image = thumbnails.removeValue(forKey: old) { thumbnails[new] = image }
            // One that's still being made is for the old path: ask again
            let date = thumbnailDates.removeValue(forKey: old)
            if pendingThumbnails.remove(old) == nil { thumbnailDates[new] = date }
        }
        if thumbnails.keys.contains(where: { !paths.contains($0) }) { thumbnails = thumbnails.filter { paths.contains($0.key) } }
        thumbnailDates = thumbnailDates.filter { paths.contains($0.key) }
        pendingThumbnails.formIntersection(paths)
        // A folder took the place of a file: it has the file's picture and icon
        for path in scan.folders where thumbnailDates.removeValue(forKey: path) != nil {
            pendingThumbnails.remove(path)
            if thumbnails[path] != nil { thumbnails[path] = nil }
            icons[path] = NSWorkspace.shared.icon(forFile: path)
        }
        for (path, date) in scan.modified where paths.contains(path) && thumbnailDates[path] != date { loadThumbnail(path, date: date) }
        watch(Set(items.map(\.parent)))
    }

    private func loadThumbnail(_ path: String, date: Date) {
        thumbnailDates[path] = date
        pendingThumbnails.insert(path)
        let request = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: path), size: CGSize(width: 96, height: 96),
                                                   scale: NSScreen.screens.map(\.backingScaleFactor).max() ?? 2, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] thumbnail, _ in
            let image = thumbnail?.nsImage // Without one, the icon is shown
            DispatchQueue.main.async {
                guard let self, self.thumbnailDates[path] == date else { return }
                self.pendingThumbnails.remove(path)
                if image != nil || self.thumbnails[path] != nil { self.thumbnails[path] = image }
            }
        }
    }

    private func watch(_ folders: Set<String>) {
        for path in Array(watchers.keys) where !folders.contains(path) { watchers.removeValue(forKey: path)?.cancel() }
        let wanted = folders.subtracting(watchers.keys)
        guard !wanted.isEmpty else { return }
        Self.scanQueue.async { [weak self] in
            // O_EVTONLY doesn't keep a disk from being ejected
            let opened = wanted.compactMap { path -> (path: String, fd: Int32)? in
                let fd = open(path, O_EVTONLY)
                return fd >= 0 ? (path, fd) : nil
            }
            guard !opened.isEmpty else { return }
            DispatchQueue.main.async {
                for (path, fd) in opened {
                    guard let self, self.watchers[path] == nil, self.items.contains(where: { $0.parent == path }) else {
                        close(fd)
                        continue
                    }
                    self.startWatching(path, fd: fd)
                }
                // Something may have changed between looking and watching
                self?.scheduleCheck()
            }
        }
    }

    private func startWatching(_ path: String, fd: Int32) {
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete, .revoke], queue: .main)
        source.setEventHandler { [weak self, weak source] in
            guard let self, let source else { return }
            // The folder itself went away: watched again when it's back
            if !source.data.isDisjoint(with: [.rename, .delete, .revoke]) { self.watchers.removeValue(forKey: path)?.cancel() }
            self.scheduleCheck()
        }
        source.setCancelHandler { close(fd) }
        watchers[path] = source
        source.resume()
    }
}
