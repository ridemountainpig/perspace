import AppKit
import SwiftUI

/// The 「加入資料夾」 ("Add Folder") menu (AddFolderMenu, in the manager window): favorite folders first, then 「其他資料夾…」 ("Other Folder…") last.
/// The sidebar and ⌘T don't use it: they open a new folder at Downloads right away.
enum FolderPicker {
    /// How 「其他資料夾…」 ("Other Folder…") works: type a path, or open a file picker (switchable in Settings)
    enum OtherMode: String, CaseIterable {
        case panel, path
        var title: String { self == .panel ? L("Show Open Dialog") : L("Enter Path") }
    }

    static var otherMode: OtherMode {
        get { OtherMode(rawValue: UserDefaults.standard.string(forKey: "addFolderMode") ?? "") ?? .panel }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "addFolderMode") }
    }

    /// Choose another folder according to the setting
    static func chooseOther() -> [URL] {
        switch otherMode {
        case .panel: return Prompt.chooseFolders()
        case .path: return Prompt.folderPath().map { [$0] } ?? []
        }
    }

    /// FileManager.displayName takes ~1ms per call (it looks up Finder's localized name),
    /// and the sidebar, path bar, and window title use it on every redraw, so it's cached. NSCache is safe to use from any thread.
    private static let displayNames: NSCache<NSString, NSString> = {
        let c = NSCache<NSString, NSString>()
        c.countLimit = 2000
        return c
    }()

    static func displayName(_ path: String) -> String {
        let key = path as NSString
        if let cached = displayNames.object(forKey: key) { return cached as String }
        let name = FileManager.default.displayName(atPath: path)
        displayNames.setObject(name as NSString, forKey: key)
        return name
    }

    static func exists(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }
}

/// SwiftUI "Add Folder" menu button
struct AddFolderMenu<LabelView: View>: View {
    @ObservedObject private var store = Store.shared
    @ObservedObject private var places = PlacesMonitor.shared
    let existing: Set<String>
    let onAdd: ([URL]) -> Void
    let label: () -> LabelView

    init(existing: Set<String>, onAdd: @escaping ([URL]) -> Void, @ViewBuilder label: @escaping () -> LabelView) {
        self.existing = existing
        self.onAdd = onAdd
        self.label = label
    }

    var body: some View {
        Menu {
            if !store.state.favoriteFolders.isEmpty {
                Section(L("Favorite Folders")) {
                    ForEach(store.state.favoriteFolders, id: \.self) { path in
                        let added = existing.contains(path)
                        Button {
                            onAdd([URL(fileURLWithPath: path, isDirectory: true)])
                        } label: {
                            if added {
                                Label(L("%@ (Added)", FolderPicker.displayName(path)), systemImage: "checkmark")
                            } else {
                                Label(FolderPicker.displayName(path), systemImage: "folder")
                            }
                        }
                        .disabled(added || !places.folderExists(path))
                    }
                }
                Divider()
            }
            Button(FolderPicker.otherMode == .path ? L("Enter Path…") : L("Other Folder…")) {
                let urls = FolderPicker.chooseOther()
                if !urls.isEmpty { onAdd(urls) }
            }
            Button(L("Manage Favorite Folders…")) { ManagerWindowController.shared.showSettings() }
        } label: {
            label()
        }
        .menuIndicator(.hidden)
        .fixedSize()
    }
}
