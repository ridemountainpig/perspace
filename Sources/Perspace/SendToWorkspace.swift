import AppKit

/// Sends files to a folder of another workspace: 「搬到其他工作區」 ("Move to Another Workspace") in the file context menu.
/// The menu doesn't depend on where it's shown from, so a toolbar button or anything else can pop up the same one.
enum SendToWorkspace {
    struct Folder: Equatable {
        /// As the sidebar names it; a name used twice in the workspace also gets its enclosing folder's name
        let title: String
        let path: String
        /// Icon picked for it in the sidebar (SF Symbol name)
        let symbol: String?
        /// False when the files can't go there: the folder is missing, they're all in it already, or it's one of them
        let isAvailable: Bool
        var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
    }

    struct Destination: Equatable {
        let workspaceID: UUID
        let name: String
        let folders: [Folder]
    }

    /// The other workspaces and their own folders, in sidebar order. Favorite folders are left out: every workspace has them,
    /// this one included. A folder pinned in its workspace stands for the folder it was pinned at and a temporary one for
    /// where it is now, the same as their names in the sidebar.
    static func destinations(for urls: [URL], from workspaceID: UUID, in state: AppState,
                             exists: (String) -> Bool = { PlacesMonitor.shared.folderExists($0) }) -> [Destination] {
        state.workspaces.filter { $0.id != workspaceID }.map { ws -> Destination in
            var seen = Set<String>()
            let entries = ws.ownTabs
                .map { tab in (tab: tab, path: tab.kept ? tab.rootPath : tab.currentPath) }
                .filter { seen.insert($0.path).inserted }
            let uses = Dictionary(entries.map { ($0.tab.title, 1) }, uniquingKeysWith: +)
            return Destination(workspaceID: ws.id, name: ws.name, folders: entries.map { tab, path -> Folder in
                var title = tab.title
                if uses[title, default: 0] > 1 {
                    title += " — " + ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
                }
                return Folder(title: title, path: path, symbol: tab.symbol,
                              isAvailable: exists(path) && !sendable(urls, to: path).isEmpty)
            })
        }
    }

    /// The files that can go to a folder: not those already in it (copying would duplicate them there), nor a folder into itself
    static func sendable(_ urls: [URL], to path: String) -> [URL] {
        let target = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
        return urls.filter { url in
            let source = url.standardizedFileURL
            return source.deletingLastPathComponent().path != target
                && target != source.path && !target.hasPrefix(source.path + "/")
        }
    }

    /// One submenu per workspace, listing its folders. Picking one moves the files there; with ⌥ held the items turn into copying.
    /// Returns nil when there's no other workspace. send gets the files that can go there, the folder, and whether to copy.
    static func menu(for urls: [URL], from workspaceID: UUID, in state: AppState = Store.shared.state,
                     send: @escaping (_ urls: [URL], _ folder: URL, _ copy: Bool) -> Void) -> NSMenu? {
        let found = destinations(for: urls, from: workspaceID, in: state)
        guard !urls.isEmpty, !found.isEmpty else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for destination in found {
            let item = NSMenuItem(title: destination.name, action: nil, keyEquivalent: "")
            if let index = state.workspaces.firstIndex(where: { $0.id == destination.workspaceID }) {
                item.image = WorkspaceTheme.of(state.workspaces[index], index: index).menuIcon
            }
            item.submenu = FolderMenu(destination.folders) { folder, copy in
                send(sendable(urls, to: folder.path), folder.url, copy)
            }
            menu.addItem(item)
        }
        return menu
    }

    /// The folder files were last sent to, offered first next time
    static var lastFolder: String? {
        get { UserDefaults.standard.string(forKey: "lastSendFolder") }
        set { UserDefaults.standard.set(newValue, forKey: "lastSendFolder") }
    }

    /// The menu of the quick action button: the last folder used, the other workspaces, and any other folder.
    static func quickMenu(for urls: [URL], from workspaceID: UUID, in state: AppState = Store.shared.state, recent: String?,
                          exists: (String) -> Bool = { PlacesMonitor.shared.folderExists($0) },
                          send: @escaping (_ urls: [URL], _ folder: URL, _ copy: Bool) -> Void,
                          chooseFolder: @escaping (_ copy: Bool) -> Void) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for destination in destinations(for: urls, from: workspaceID, in: state, exists: exists) {
            guard let folder = destination.folders.first(where: { $0.path == recent && $0.isAvailable }) else { continue }
            let place = "\(destination.name) › \(folder.title)"
            for copy in [false, true] {
                let item = ClosureMenuItem(copy ? L("Copy to “%@”", place) : L("Move to “%@”", place)) {
                    send(sendable(urls, to: folder.path), folder.url, copy)
                }
                item.image = NSImage(systemSymbolName: "clock", accessibilityDescription: nil)
                makeAlternate(item, copy: copy)
                menu.addItem(item)
            }
            menu.addItem(.separator())
            break
        }
        if let workspaces = Self.menu(for: urls, from: workspaceID, in: state, send: send) {
            let items = workspaces.items
            workspaces.removeAllItems()
            items.forEach(menu.addItem)
            menu.addItem(.separator())
        }
        for copy in [false, true] {
            let item = ClosureMenuItem(copy ? L("Copy to Other Folder…") : L("Move to Other Folder…")) { chooseFolder(copy) }
            makeAlternate(item, copy: copy)
            menu.addItem(item)
        }
        return menu
    }

    /// The copy item takes the place of the move item before it while ⌥ is held
    private static func makeAlternate(_ item: NSMenuItem, copy: Bool) {
        item.keyEquivalentModifierMask = copy ? .option : []
        item.isAlternate = copy
    }

    /// A workspace's folders. Filled in when it opens, so a right-click doesn't wait for every workspace's folder icons.
    private final class FolderMenu: NSMenu, NSMenuDelegate {
        private let folders: [Folder]
        private let pick: (Folder, Bool) -> Void
        private var built = false

        init(_ folders: [Folder], pick: @escaping (Folder, Bool) -> Void) {
            self.folders = folders
            self.pick = pick
            super.init(title: "")
            autoenablesItems = false
            delegate = self
            // A placeholder until it opens, so the submenu shows its arrow
            addNote(L("Loading…"))
        }
        required init(coder: NSCoder) { fatalError() }

        func menuNeedsUpdate(_ menu: NSMenu) {
            guard !built else { return }
            built = true
            removeAllItems()
            guard !folders.isEmpty else {
                addNote(L("No Folders Besides Favorites"))
                return
            }
            for folder in folders {
                let icon = Self.icon(for: folder)
                add(L("Move to “%@”", folder.title), folder, icon, copy: false)
                add(L("Copy to “%@”", folder.title), folder, icon, copy: true)
            }
            addItem(.separator())
            addNote(L("Hold ⌥ to Copy Instead"))
        }

        private func add(_ title: String, _ folder: Folder, _ icon: NSImage?, copy: Bool) {
            let item = ClosureMenuItem(title) { [pick] in pick(folder, copy) }
            item.image = icon
            item.toolTip = (folder.path as NSString).abbreviatingWithTildeInPath
            item.isEnabled = folder.isAvailable
            SendToWorkspace.makeAlternate(item, copy: copy)
            addItem(item)
        }

        private func addNote(_ title: String) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            addItem(item)
        }

        private static func icon(for folder: Folder) -> NSImage? {
            if let symbol = folder.symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) { return image }
            // A copy: the cached icon is shared, and resizing it would shrink it everywhere
            let icon = IconCache.icon(for: folder.url).copy() as? NSImage
            icon?.size = NSSize(width: 16, height: 16)
            return icon
        }
    }
}
