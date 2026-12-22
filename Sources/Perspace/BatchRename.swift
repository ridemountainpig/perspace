import Foundation

/// How the selected items are renamed. Works on the name without its extension, so a file never changes type by accident.
struct BatchRenameRule: Equatable {
    enum Mode: CaseIterable { case replace, add, number }
    enum Position { case before, after }

    var mode: Mode = .replace

    var find = ""
    var replacement = ""
    var matchCase = false

    var prefix = ""
    var suffix = ""

    /// Empty keeps each item's own name
    var baseName = ""
    var separator = "-"
    var start = 1
    var digits = 1
    var position: Position = .after

    /// The new name before the extension; index is the item's place in the batch
    func newBase(for base: String, index: Int) -> String {
        switch mode {
        case .replace:
            guard !find.isEmpty else { return base }
            return base.replacingOccurrences(of: find, with: replacement, options: matchCase ? [] : .caseInsensitive)
        case .add:
            return prefix + base + suffix
        case .number:
            let digitsOnly = String(start + index)
            let number = String(repeating: "0", count: max(0, digits - digitsOnly.count)) + digitsOnly
            let name = baseName.isEmpty ? base : baseName
            return position == .after ? name + separator + number : number + separator + name
        }
    }
}

/// The names a rule gives a batch of items, and what stands in the way. Only computes; nothing on disk is read or changed.
struct BatchRenamePlan {
    struct Item {
        let url: URL
        let name: String
        let base: String
        /// With its dot; empty for folders and names without an extension
        let ext: String
        /// Computed once: a plan is recomputed on every keystroke, possibly for thousands of items
        let directory: String

        init(url: URL, isDirectory: Bool) {
            self.url = url
            name = url.lastPathComponent
            directory = url.deletingLastPathComponent().standardizedFileURL.path
            // A dot in a folder's name isn't an extension ("v1.2"); packages such as .app do have one
            (base, ext) = isDirectory ? (name, "") : Self.split(name)
        }

        static func split(_ name: String) -> (base: String, ext: String) {
            let ext = (name as NSString).pathExtension
            guard !ext.isEmpty else { return (name, "") }
            let base = (name as NSString).deletingPathExtension
            // "archive.tar.gz" is one extension
            if base.lowercased().hasSuffix(".tar"), base.count > 4 {
                return (String(base.dropLast(4)), String(base.suffix(4)) + "." + ext)
            }
            return (base, "." + ext)
        }
    }

    enum Problem {
        case empty, slash, hidden
        /// Another item in the batch gets the same name
        case duplicate
        /// Something outside the batch already has the name
        case taken
    }

    struct Entry {
        let item: Item
        let newName: String
        var problem: Problem?
        var changed: Bool { newName != item.name }
    }

    let entries: [Entry]
    let changedCount: Int
    let problemCount: Int

    var canRename: Bool { changedCount > 0 && problemCount == 0 }

    var renames: [FileOperationCenter.Pair] {
        entries.filter(\.changed).map {
            .init(source: $0.item.url,
                  destination: URL(fileURLWithPath: $0.item.directory, isDirectory: true)
                      .appendingPathComponent($0.newName, isDirectory: false))
        }
    }

    /// taken: keys (see key) of the names in the items' folders that aren't in the batch themselves
    init(_ items: [Item], rule: BatchRenameRule, taken: Set<String>, allowHidden: Bool) {
        var uses: [String: Int] = [:]
        var keys: [String] = []
        var entries: [Entry] = []
        keys.reserveCapacity(items.count)
        entries.reserveCapacity(items.count)
        for (index, item) in items.enumerated() {
            let base = rule.newBase(for: item.base, index: index)
            let name = base == item.base ? item.name : (base + item.ext).trimmingCharacters(in: .whitespacesAndNewlines)
            var problem: Problem?
            if name != item.name {
                if base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name == "." || name == ".." {
                    problem = .empty
                } else if name.contains("/") {
                    problem = .slash
                } else if name.hasPrefix("."), !item.name.hasPrefix("."), !allowHidden {
                    problem = .hidden
                }
            }
            let key = Self.key(name, in: item.directory)
            uses[key, default: 0] += 1
            keys.append(key)
            entries.append(Entry(item: item, newName: name, problem: problem))
        }
        for i in entries.indices where entries[i].problem == nil && entries[i].changed {
            if uses[keys[i], default: 0] > 1 {
                entries[i].problem = .duplicate
            } else if taken.contains(keys[i]) {
                entries[i].problem = .taken
            }
        }
        self.entries = entries
        changedCount = entries.reduce(0) { $0 + ($1.changed ? 1 : 0) }
        problemCount = entries.reduce(0) { $0 + ($1.problem == nil ? 0 : 1) }
    }

    /// Where the items are once all are renamed. An item inside a folder that is renamed too (search results) moves with it.
    static func finalPaths(of renames: [FileOperationCenter.Pair]) -> Set<String> {
        let newNames = Dictionary(renames.map { ($0.source.standardizedFileURL.path, $0.destination.lastPathComponent) },
                                  uniquingKeysWith: { a, _ in a })
        var resolved = ["/": "/"]
        func resolve(_ path: String) -> String {
            if let known = resolved[path] { return known }
            let parent = resolve((path as NSString).deletingLastPathComponent)
            let result = (parent as NSString).appendingPathComponent(newNames[path] ?? (path as NSString).lastPathComponent)
            resolved[path] = result
            return result
        }
        return Set(newNames.keys.map(resolve))
    }

    /// Names that differ only in case, or in how an accent is encoded, are the same name on a Mac's usual volumes
    static func key(_ name: String, in directory: String) -> String {
        directory + "/" + name.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// Lists the items' folders for init's taken. Safe to run in the background.
    static func takenNames(around items: [Item]) -> Set<String> {
        var taken = Set<String>()
        for directory in Set(items.map(\.directory)) {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? [] {
                taken.insert(key(name, in: directory))
            }
        }
        for item in items { taken.remove(key(item.name, in: item.directory)) }
        return taken
    }
}
