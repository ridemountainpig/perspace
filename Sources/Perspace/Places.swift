import AppKit
import Combine

/// The sidebar's "Locations": iCloud Drive, external drives, USB sticks, network volumes. Updates automatically on mount/unmount.
final class PlacesMonitor: ObservableObject {
    static let shared = PlacesMonitor()

    struct Place: Identifiable, Equatable {
        let url: URL
        let name: String
        let symbol: String
        let ejectable: Bool
        var id: String { url.path }
    }

    @Published private(set) var places: [Place] = []
    /// Folders that no longer exist (or whose volume isn't connected). Redraws use this constantly (sidebar favorites, the folder list in Settings),
    /// so it's checked in the background and kept here, instead of calling fileExists one by one on the main thread (an unresponsive network volume would freeze the UI).
    @Published private(set) var missingPaths: Set<String> = []
    /// Paths asked about before: rechecked together on mount/unmount or when the app becomes active
    private var watchedPaths: Set<String> = []
    private var observers: [NSObjectProtocol] = []
    private var favoritesSubscription: AnyCancellable?

    private init() {
        refresh()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.refresh()
                self?.recheckFolders()
            })
        }
        // Recheck when the app becomes active (folders may have been deleted or renamed in Finder meanwhile)
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            self?.recheckFolders()
        })
        favoritesSubscription = Store.shared.$state.map(\.favoriteFolders).removeDuplicates()
            .sink { [weak self] paths in
                guard let self else { return }
                self.watchedPaths.formUnion(paths)
                self.check(paths)
            }
    }

    /// For the UI: whether a folder exists. Paths not checked yet are assumed to exist and updated once the background check finishes.
    func folderExists(_ path: String) -> Bool {
        if !watchedPaths.contains(path) {
            watchedPaths.insert(path)
            DispatchQueue.main.async { [weak self] in self?.check([path]) } // Don't mutate @Published in the middle of a view update
        }
        return !missingPaths.contains(path)
    }

    private let foldersQueue = DispatchQueue(label: "Perspace.folderExistence", qos: .utility)

    func recheckFolders() { check(Array(watchedPaths)) }

    private func check(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        foldersQueue.async { [weak self] in
            let results = paths.map { ($0, FolderPicker.exists($0)) }
            DispatchQueue.main.async {
                guard let self else { return }
                var next = self.missingPaths
                for (path, exists) in results {
                    if exists { next.remove(path) } else { next.insert(path) }
                }
                if next != self.missingPaths { self.missingPaths = next }
            }
        }
    }

    static var iCloudDrive: URL {
        URL(fileURLWithPath: NSHomeDirectory() + "/Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
    }

    private let queue = DispatchQueue(label: "Perspace.places", qos: .utility)

    /// Volume info is read in the background: an unresponsive network volume can block for seconds, which must not freeze the sidebar
    func refresh() {
        queue.async { [weak self] in
            let result = Self.scan()
            DispatchQueue.main.async {
                guard let self, result != self.places else { return }
                self.places = result
            }
        }
    }

    /// Synchronous version (for self-tests)
    func refreshNow() {
        let result = Self.scan()
        if result != places { places = result }
    }

    private static func scan() -> [Place] {
        var result: [Place] = []
        let icloud = iCloudDrive
        if FolderPicker.exists(icloud.path) {
            result.append(Place(url: icloud, name: FolderPicker.displayName(icloud.path), symbol: "icloud", ejectable: false))
        }
        let keys: [URLResourceKey] = [.volumeLocalizedNameKey, .volumeIsEjectableKey, .volumeIsRemovableKey,
                                      .volumeIsInternalKey, .volumeIsRootFileSystemKey, .volumeIsBrowsableKey, .volumeIsLocalKey]
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        for url in volumes {
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if v.volumeIsRootFileSystem == true || v.volumeIsBrowsable == false { continue }
            // Don't list system-internal volumes (e.g. /System/Volumes/…)
            if !url.path.hasPrefix("/Volumes/") { continue }
            let local = v.volumeIsLocal ?? true
            let symbol: String
            if !local {
                symbol = "network"
            } else if v.volumeIsInternal == true && v.volumeIsRemovable != true {
                symbol = "internaldrive"
            } else {
                symbol = "externaldrive"
            }
            let ejectable = !local || v.volumeIsEjectable == true || v.volumeIsRemovable == true || v.volumeIsInternal != true
            result.append(Place(url: url, name: v.volumeLocalizedName ?? url.lastPathComponent, symbol: symbol, ejectable: ejectable))
        }
        return result
    }

    /// Ejects a volume (runs in the background; may need to wait for writes to finish)
    func eject(_ place: Place) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: place.url)
            } catch {
                DispatchQueue.main.async {
                    // Include the reason the system gave: it isn't always a file in use (could be permissions or a network issue)
                    Prompt.info(L("Couldn't Eject “%@”", place.name),
                                message: L("An app may be using files on this disk. Close those files and try again.")
                                    + "\n\n" + error.localizedDescription)
                }
            }
        }
    }
}
