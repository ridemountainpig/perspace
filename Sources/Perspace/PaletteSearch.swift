import AppKit
import Foundation

/// Text prepared for matching: folded once (case, accents, full/half width), so each keystroke only compares characters
struct PaletteText {
    private let chars: [Character]
    /// Whether a word starts at each character ("my-App2" starts words at m, A)
    private let starts: [Bool]

    init(_ text: String) {
        var chars: [Character] = [], starts: [Bool] = []
        var previous: Character?
        for c in text {
            chars.append(Self.fold(c))
            let hump = c.isUppercase && !(previous?.isUppercase ?? false)
            let afterBreak = previous.map { !$0.isLetter && !$0.isNumber } ?? true
            starts.append((c.isLetter || c.isNumber) && (afterBreak || hump || Self.isIdeographic(c)))
            previous = c
        }
        self.chars = chars
        self.starts = starts
    }

    private static func fold(_ c: Character) -> Character {
        String(c).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).first ?? c
    }

    /// Chinese and Japanese have no spaces between words: any character can start one
    private static func isIdeographic(_ c: Character) -> Bool {
        (c.unicodeScalars.first?.value ?? 0) >= 0x2E80
    }

    static func query(_ text: String) -> [Character] { text.map(fold) }

    /// How well the query matches, 0...100; nil when it doesn't. From best to worst: the whole text, its beginning,
    /// the beginning of a word, anywhere inside, and word beginnings ("nf" or "newfo" for "New Folder").
    func score(_ query: [Character]) -> Double? {
        guard !query.isEmpty, query.count <= chars.count else { return nil }
        var best: Double?
        for i in 0...(chars.count - query.count) where chars[i] == query[0] && chars[i..<(i + query.count)].elementsEqual(query) {
            if i == 0 { return query.count == chars.count ? 100 : 90 }
            best = max(best ?? 0, starts[i] ? 75 : 55)
        }
        if let best { return best }
        return query.count > 1 && matchesWordStarts(query) ? 45 : nil
    }

    /// Every typed character continues the previous match or starts a later word
    private func matchesWordStarts(_ query: [Character]) -> Bool {
        var ends = Set(chars.indices.filter { starts[$0] && chars[$0] == query[0] })
        for c in query.dropFirst() {
            guard let first = ends.min() else { return false }
            ends = Set(chars.indices.filter { chars[$0] == c && $0 > first && (ends.contains($0 - 1) || starts[$0]) })
        }
        return !ends.isEmpty
    }
}

/// One row of the command palette
struct PaletteItem: Identifiable {
    enum Icon {
        case symbol(String)
        case file(String)
        case workspace(WorkspaceTheme)
    }

    enum Action {
        /// A folder tab of a workspace, and where it is now
        case folder(workspaceID: UUID, tabID: UUID, path: String)
        case workspace(UUID)
        case command(NSMenuItem)
        case file(URL)
    }

    let id: String
    let title: String
    var subtitle: String?
    let icon: Icon
    /// The workspace the folder belongs to, when it isn't this window's
    var workspace: (name: String, theme: WorkspaceTheme)?
    /// Right-hand note: a command's shortcut, or what Return does when it isn't the obvious thing
    var note: String?
    let action: Action
    /// What the query is matched against, with how much a match there counts (1 for the title)
    let fields: [(text: PaletteText, weight: Double)]

    /// nil unless every typed word matches some field
    func score(_ query: String) -> Double? {
        let words = query.split(whereSeparator: \.isWhitespace).map { PaletteText.query(String($0)) }
        guard !words.isEmpty else { return nil }
        func best(_ q: [Character]) -> Double? { fields.compactMap { f in f.text.score(q).map { $0 * f.weight } }.max() }
        var total = 0.0
        for word in words {
            guard let s = best(word) else { return nil }
            total += s
        }
        let whole = best(PaletteText.query(query.trimmingCharacters(in: .whitespaces))) ?? 0
        // Between equal matches the shorter name is the closer one
        return max(total / Double(words.count), whole) - Double(min(title.count, 50)) * 0.05
    }
}

struct PaletteSection: Identifiable {
    enum Kind: Int { case folders, workspaces, commands, files }
    let kind: Kind
    var items: [PaletteItem]
    var id: Int { kind.rawValue }

    var title: String {
        switch kind {
        case .folders: return L("Folders")
        case .workspaces: return L("Workspaces")
        case .commands: return L("Commands")
        case .files: return L("Files in This Workspace")
        }
    }
}

/// What the palette lists, and in which order
enum PaletteSource {
    /// Folders listed before anything is typed (the most recently used ones)
    static let recentLimit = 8
    static let fileLimit = 30

    // MARK: Folders and workspaces

    /// The folder tabs of every workspace, most recently used first. Favorites are in every workspace, so only this one's are listed.
    /// view: the view an open window browses a workspace with; isOpen: whether Return can go to its window.
    static func folders(in state: AppState, current: UUID, view: (UUID) -> UUID?, isOpen: (UUID) -> Bool) -> [PaletteItem] {
        var found: [(item: PaletteItem, used: Date)] = []
        for (index, base) in state.workspaces.enumerated() {
            guard let ws = state.workspace(base.id, view: view(base.id)) else { continue }
            let here = ws.id == current
            for tab in ws.tabs where here || !tab.pinned {
                let namePath = tab.anchored ? tab.rootPath : tab.currentPath
                let title = tab.customName ?? FolderPicker.displayName(namePath)
                let path = (tab.currentPath as NSString).abbreviatingWithTildeInPath
                let symbol = tab.pinned ? FolderSymbol.symbol(for: tab.rootPath, custom: state.favoriteSymbols) : tab.symbol
                var fields: [(text: PaletteText, weight: Double)] = [(PaletteText(title), 1.0), (PaletteText(tab.title), 0.95), (PaletteText(path), 0.5)]
                if !here { fields.append((PaletteText(ws.name), 0.6)) }
                found.append((PaletteItem(
                    id: "folder.\(ws.id).\(tab.id)", title: title, subtitle: path,
                    icon: symbol.map { .symbol($0) } ?? .file(namePath),
                    workspace: here ? nil : (name: ws.name, theme: WorkspaceTheme.of(ws, index: index)),
                    note: here || isOpen(ws.id) ? nil : L("Opens in a new tab here"),
                    action: .folder(workspaceID: ws.id, tabID: tab.id, path: tab.currentPath),
                    fields: fields), tab.lastUsed ?? .distantPast))
            }
        }
        return found.enumerated()
            .sorted { ($1.element.used, $0.offset) < ($0.element.used, $1.offset) }
            .map(\.element.item)
    }

    /// The other workspaces
    static func workspaces(in state: AppState, current: UUID, location: (UUID) -> String?) -> [PaletteItem] {
        state.workspaces.enumerated().filter { $1.id != current }.map { index, ws in
            PaletteItem(id: "workspace.\(ws.id)", title: ws.name, subtitle: nil,
                        icon: .workspace(WorkspaceTheme.of(ws, index: index)), note: location(ws.id),
                        action: .workspace(ws.id), fields: [(PaletteText(ws.name), 1)])
        }
    }

    // MARK: Commands

    /// The main menu's commands that can be used now, so the palette always offers what the menus do, with their shortcuts.
    /// accepts decides whether a command is listed; it may also update its title (as validateMenuItem does).
    /// renamed: English names of commands whose title is filled in when validated, so it isn't in the english table.
    static func commands(in menu: NSMenu, english: [String: String] = [:], renamed: [Selector: String] = [:], accepts: (NSMenuItem) -> Bool) -> [PaletteItem] {
        var seen = Set<Selector>()
        var result: [PaletteItem] = []
        for top in menu.items {
            for item in top.submenu?.items ?? [] {
                guard let action = item.action, !item.hasSubmenu, !item.isHidden, !seen.contains(action), accepts(item) else { continue }
                seen.insert(action)
                var fields: [(text: PaletteText, weight: Double)] = [(PaletteText(item.title), 1.0)]
                // The English name works in every language, without switching the input method
                if let name = english[item.title] ?? renamed[action], name != item.title { fields.append((PaletteText(name), 0.95)) }
                result.append(PaletteItem(id: "command.\(NSStringFromSelector(action))", title: item.title,
                                          subtitle: top.submenu?.title, icon: .symbol("command"), note: shortcut(of: item),
                                          action: .command(item), fields: fields))
            }
        }
        return result
    }

    /// Translated text → its English key, for the language in use
    static let englishTitles: [String: String] = {
        guard let url = Bundle.main.url(forResource: "Localizable", withExtension: "strings"),
              let table = NSDictionary(contentsOf: url) as? [String: String] else { return [:] }
        return Dictionary(table.map { key, text in
            (text, key.replacingOccurrences(of: " \\[[a-z ]+\\]$", with: "", options: .regularExpression))
        }, uniquingKeysWith: min)
    }()

    static func shortcut(of item: NSMenuItem) -> String? {
        guard !item.keyEquivalent.isEmpty else { return nil }
        let mods = item.keyEquivalentModifierMask
        var text = ""
        if mods.contains(.control) { text += "⌃" }
        if mods.contains(.option) { text += "⌥" }
        if mods.contains(.shift) { text += "⇧" }
        if mods.contains(.command) { text += "⌘" }
        switch item.keyEquivalent {
        case "\u{F700}": text += "↑"
        case "\u{F701}": text += "↓"
        case "\u{F702}": text += "←"
        case "\u{F703}": text += "→"
        case "\t": text += "⇥"
        case "\u{8}": text += "⌫"
        default: text += item.keyEquivalent.uppercased()
        }
        return text
    }

    // MARK: Files

    /// Where files are searched: the workspace's folders, without the ones inside another. The home folder is a favorite by default,
    /// and searching it would search everything, so a favorite home (or root) only counts when there's nothing else.
    static func searchRoots(of workspace: Workspace, home: String = NSHomeDirectory()) -> [String] {
        let paths = folderPaths(of: workspace, home: home)
        return paths.filter { p in !paths.contains { $0 != p && isInside(p, $0) } }.sorted()
    }

    /// The same folders, with the ones inside another
    static func folderPaths(of workspace: Workspace, home: String = NSHomeDirectory()) -> Set<String> {
        let narrow = workspace.tabs.filter { !$0.pinned || !isInside(home, $0.rootPath) }
        // A favorite that was browsed elsewhere still only counts for where it's pinned
        return Set((narrow.isEmpty ? workspace.tabs : narrow).flatMap { $0.pinned ? [$0.rootPath] : [$0.rootPath, $0.currentPath] })
    }

    static func isInside(_ path: String, _ folder: String) -> Bool {
        path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    /// Leaves out what the file list wouldn't show either: hidden files and anything in a hidden folder, and the user's Library
    static func isListed(_ path: String, roots: [String], home: String = NSHomeDirectory(), showHidden: Bool) -> Bool {
        let root = roots.filter { isInside(path, $0) }.max { $0.count < $1.count } ?? ""
        let library = home + "/Library"
        if isInside(path, library), !isInside(root, library) { return false }
        return showHidden || !path.dropFirst(root.count).split(separator: "/").contains { $0.hasPrefix(".") }
    }

    static func file(_ url: URL) -> PaletteItem {
        let name = FolderPicker.displayName(url.path)
        return PaletteItem(id: "file.\(url.path)", title: name,
                           subtitle: (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath,
                           icon: .file(url.path), action: .file(url),
                           // The display name may hide the extension
                           fields: [(PaletteText(url.lastPathComponent), 1), (PaletteText(name), 1)])
    }

    // MARK: Results

    /// Before typing: recent folders, workspaces, then every command. While typing: the matches, the section with the best one first.
    /// Files stay last: they arrive a moment later and mustn't push down what's about to be picked.
    static func sections(query: String, folders: [PaletteItem], workspaces: [PaletteItem], commands: [PaletteItem],
                         files: [PaletteItem], activeTab: UUID? = nil) -> [PaletteSection] {
        if query.allSatisfy(\.isWhitespace) {
            let recent = folders.filter { item in
                if case .folder(_, let tabID, _) = item.action { return tabID != activeTab }
                return true
            }
            return [PaletteSection(kind: .folders, items: Array(recent.prefix(recentLimit))),
                    PaletteSection(kind: .workspaces, items: workspaces),
                    PaletteSection(kind: .commands, items: commands)].filter { !$0.items.isEmpty }
        }
        func matches(_ kind: PaletteSection.Kind, _ items: [PaletteItem], limit: Int = .max) -> (section: PaletteSection, best: Double)? {
            let scored = items.enumerated().compactMap { i, item in item.score(query).map { (item: item, score: $0, order: i) } }
                .sorted { ($1.score, $0.order) < ($0.score, $1.order) }
            guard let first = scored.first else { return nil }
            return (PaletteSection(kind: kind, items: scored.prefix(limit).map(\.item)), first.score)
        }
        let instant = [matches(.folders, folders), matches(.workspaces, workspaces), matches(.commands, commands)].compactMap { $0 }
        let ordered = instant.enumerated().sorted { ($1.element.best, $0.offset) < ($0.element.best, $1.offset) }.map(\.element.section)
        return ordered + [matches(.files, files, limit: fileLimit)?.section].compactMap { $0 }
    }
}

/// Spotlight search by file name in a set of folders. Runs only while there's something typed, and stops as soon as it has the results.
final class PaletteFileSearch {
    /// Called on the main thread with the paths found so far, and whether that's all of them
    var onResults: ([String], Bool) -> Void = { _, _ in }
    /// Whether a found path may be listed: the others don't count toward the limit
    var accepts: (String) -> Bool = { _ in true }
    /// Enough to rank by name; Spotlight returns the most recently used files first
    static let limit = 300
    /// Results looked at to find that many: reading each one's path takes time on the main thread
    static let scanLimit = 5000

    private var query: NSMetadataQuery?
    private var observers: [NSObjectProtocol] = []
    private var pending: DispatchWorkItem?

    deinit { stop() }

    /// Spotlight refuses to start a query with quotes in the name; backslashes are kept out too, being its escape character
    static let unsupported = CharacterSet(charactersIn: "\"'\\")

    /// One letter matches nearly everything; one Chinese or Japanese character is already a word
    static func isWorthSearching(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces.union(unsupported))
        return trimmed.count > 1 || trimmed.unicodeScalars.contains { $0.value >= 0x2E80 }
    }

    /// Waits a moment, so it isn't started again on every keystroke
    func search(_ text: String, in roots: [String]) {
        stop()
        let work = DispatchWorkItem { [weak self] in _ = self?.start(text, in: roots) }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    func stop() {
        pending?.cancel()
        pending = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        query?.stop()
        query = nil
    }

    /// Returns whether Spotlight took the query
    @discardableResult
    func start(_ text: String, in roots: [String]) -> Bool {
        let q = NSMetadataQuery()
        q.searchScopes = roots.map { URL(fileURLWithPath: $0, isDirectory: true) }
        q.predicate = Self.predicate(for: text)
        q.sortDescriptors = [NSSortDescriptor(key: NSMetadataItemLastUsedDateKey, ascending: false)]
        q.notificationBatchingInterval = 0.3
        for name in [NSNotification.Name.NSMetadataQueryGatheringProgress, .NSMetadataQueryDidFinishGathering] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: q, queue: .main) { [weak self] note in
                self?.collect(finished: note.name == .NSMetadataQueryDidFinishGathering)
            })
        }
        query = q
        if q.start() { return true }
        stop()
        onResults([], true)
        return false
    }

    /// LIKE pattern for names containing the text, with anything in place of its quotes and backslashes; nil when nothing else is left
    static func namePattern(for text: String) -> String? {
        let parts = text.components(separatedBy: unsupported).filter { !$0.allSatisfy(\.isWhitespace) }.map {
            $0.replacingOccurrences(of: "*", with: "\\*").replacingOccurrences(of: "?", with: "\\?")
        }
        return parts.isEmpty ? nil : "*\(parts.joined(separator: "*"))*"
    }

    /// The name contains every typed word. Quotes and backslashes match anything here: the palette then lists only the names
    /// that really have them.
    static func predicate(for text: String) -> NSPredicate {
        let words = text.split(whereSeparator: \.isWhitespace).compactMap { word -> NSPredicate? in
            namePattern(for: String(word)).map { NSPredicate(format: "%K LIKE[cd] %@", NSMetadataItemFSNameKey, $0) }
        }
        // Spotlight doesn't take a compound predicate with a single part
        return words.count == 1 ? words[0] : NSCompoundPredicate(andPredicateWithSubpredicates: words)
    }

    /// The first `limit` accepted paths; stops reading once it has them
    static func firstAccepted<S: Sequence>(_ paths: S, limit: Int = limit, accepts: (String) -> Bool) -> [String] where S.Element == String {
        var found: [String] = []
        for path in paths where accepts(path) {
            found.append(path)
            if found.count == limit { break }
        }
        return found
    }

    private func collect(finished: Bool) {
        guard let q = query else { return }
        q.disableUpdates()
        let paths = Self.firstAccepted((0..<min(q.resultCount, Self.scanLimit)).lazy.compactMap {
            (q.result(at: $0) as? NSMetadataItem)?.value(forAttribute: NSMetadataItemPathKey) as? String
        }, accepts: accepts)
        q.enableUpdates()
        if finished { stop() }
        onResults(paths, finished)
    }
}
