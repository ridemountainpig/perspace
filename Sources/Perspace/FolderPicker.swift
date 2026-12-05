import AppKit
import SwiftUI

/// The 「加入資料夾」 ("Add Folder") menu: favorite folders first, then 「其他資料夾…」 ("Other Folder…") last.
/// SwiftUI buttons use AddFolderMenu; the shortcut (⌘T) uses FolderPicker.popUp.
enum FolderPicker {
    /// How 「其他資料夾…」 ("Other Folder…") works: type a path, or open a file picker (switchable in Settings)
    enum OtherMode: String, CaseIterable {
        case panel, path
        var title: String { self == .panel ? L("開啟選擇視窗") : L("輸入路徑") }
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

    /// Pop up the menu at a position in the window; when view is nil, point is in screen coordinates (e.g. the mouse location)
    static func popUp(in view: NSView?, at point: NSPoint, existing: Set<String>, onAdd: @escaping ([URL]) -> Void) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let target = MenuTarget(onAdd: onAdd)
        let favorites = Store.shared.state.favoriteFolders
        if !favorites.isEmpty {
            let header = NSMenuItem(title: L("常用資料夾"), action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            for (i, path) in favorites.enumerated() {
                let added = existing.contains(path)
                let item = NSMenuItem(title: displayName(path), action: #selector(MenuTarget.pick(_:)), keyEquivalent: i < 9 ? "\(i + 1)" : "")
                item.keyEquivalentModifierMask = []
                item.target = target
                item.representedObject = path
                let icon = IconCache.icon(for: URL(fileURLWithPath: path)).copy() as! NSImage
                icon.size = NSSize(width: 16, height: 16)
                item.image = icon
                item.toolTip = (path as NSString).abbreviatingWithTildeInPath
                item.state = added ? .on : .off
                item.isEnabled = !added && exists(path)
                menu.addItem(item)
            }
            menu.addItem(.separator())
        }
        let other = NSMenuItem(title: otherMode == .path ? L("輸入路徑…") : L("其他資料夾…"),
                               action: #selector(MenuTarget.other(_:)), keyEquivalent: "o")
        other.keyEquivalentModifierMask = []
        other.target = target
        menu.addItem(other)
        let manage = NSMenuItem(title: L("管理常用資料夾…"), action: #selector(MenuTarget.manage(_:)), keyEquivalent: "")
        manage.target = target
        menu.addItem(manage)
        objc_setAssociatedObject(menu, &MenuTarget.key, target, .OBJC_ASSOCIATION_RETAIN)
        menu.popUp(positioning: nil, at: point, in: view)
    }

    private final class MenuTarget: NSObject {
        static var key = 0
        let onAdd: ([URL]) -> Void
        init(onAdd: @escaping ([URL]) -> Void) { self.onAdd = onAdd }

        @objc func pick(_ sender: NSMenuItem) {
            if let path = sender.representedObject as? String { onAdd([URL(fileURLWithPath: path, isDirectory: true)]) }
        }

        @objc func other(_ sender: Any?) {
            let urls = FolderPicker.chooseOther()
            if !urls.isEmpty { onAdd(urls) }
        }

        @objc func manage(_ sender: Any?) { ManagerWindowController.shared.showSettings() }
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
                Section(L("常用資料夾")) {
                    ForEach(store.state.favoriteFolders, id: \.self) { path in
                        let added = existing.contains(path)
                        Button {
                            onAdd([URL(fileURLWithPath: path, isDirectory: true)])
                        } label: {
                            if added {
                                Label(L("%@（已加入）", FolderPicker.displayName(path)), systemImage: "checkmark")
                            } else {
                                Label(FolderPicker.displayName(path), systemImage: "folder")
                            }
                        }
                        .disabled(added || !places.folderExists(path))
                    }
                }
                Divider()
            }
            Button(FolderPicker.otherMode == .path ? L("輸入路徑…") : L("其他資料夾…")) {
                let urls = FolderPicker.chooseOther()
                if !urls.isEmpty { onAdd(urls) }
            }
            Button(L("管理常用資料夾…")) { ManagerWindowController.shared.showSettings() }
        } label: {
            label()
        }
        .menuIndicator(.hidden)
        .fixedSize()
    }
}
