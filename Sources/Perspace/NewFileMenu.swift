import AppKit

/// The 「新增檔案」 ("New File") submenu, shared by the File menu, the context menu and the … button
enum NewFileMenu {
    static let defaultExtension = "txt"

    /// create gets the extension as the item's representedObject; createNamed asks for a full name.
    /// A nil target sends the actions through the responder chain (main menu)
    static func item(target: AnyObject?, create: Selector, createNamed: Selector, showsShortcut: Bool = false) -> NSMenuItem {
        let menu = NSMenu(title: L("New File"))
        for (title, ext) in [(L("Text File (.txt)"), defaultExtension), (L("Markdown (.md)"), "md"), (L("JSON (.json)"), "json")] {
            let item = NSMenuItem(title: title, action: create, keyEquivalent: "")
            item.target = target
            item.representedObject = ext
            if showsShortcut, ext == defaultExtension {
                item.keyEquivalent = "n"
                item.keyEquivalentModifierMask = [.command, .option]
            }
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let named = NSMenuItem(title: L("Custom Name…"), action: createNamed, keyEquivalent: "")
        named.target = target
        menu.addItem(named)

        let parent = NSMenuItem(title: L("New File"), action: nil, keyEquivalent: "")
        parent.submenu = menu
        return parent
    }

    static func fileExtension(from sender: Any?) -> String {
        (sender as? NSMenuItem)?.representedObject as? String ?? defaultExtension
    }
}
