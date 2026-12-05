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

    init(path: String) {
        rootPath = path
        currentPath = path
    }

    var title: String {
        let name = (rootPath as NSString).lastPathComponent
        return name.isEmpty ? rootPath : name
    }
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
    /// Favorite folders: listed first when adding a folder to a workspace. defaultFolders is the subset "automatically added to new workspaces".
    var favoriteFolders: [String] = [
        NSHomeDirectory() + "/Downloads",
        NSHomeDirectory() + "/Documents",
        NSHomeDirectory() + "/Desktop",
        NSHomeDirectory(),
    ]
    /// Version of the welcome tour the user has finished. nil means never seen (fresh install).
    var onboardingVersion: Int?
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
        var favorites = c.lenient([String].self, forKey: .favoriteFolders) ?? d.favoriteFolders
        // Older default folders are always in the favorites too
        for path in defaultFolders where !favorites.contains(path) { favorites.insert(path, at: 0) }
        favoriteFolders = favorites
        // People who were already using the app before the tour shipped (they have workspaces) don't need to see it
        onboardingVersion = c.lenient(Int.self, forKey: .onboardingVersion) ?? (workspaces.isEmpty ? nil : 1)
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
    }
}

extension Workspace {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id) // Bindings are matched by id; a workspace without an id is unusable
        name = c.lenient(String.self, forKey: .name) ?? L("工作區")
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
    }
}

extension SpaceBinding {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        workspaceID = try c.decode(UUID.self, forKey: .workspaceID)
        key = try c.decode(SpaceKey.self, forKey: .key)
        lastSeen = c.lenient(Date.self, forKey: .lastSeen) ?? Date()
    }
}
