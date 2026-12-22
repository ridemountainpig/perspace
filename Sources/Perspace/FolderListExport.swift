import AppKit
import UniformTypeIdentifiers

/// Exports a workspace's folder list as a Markdown file, for a backup or to share. Only the list: no files are read or copied.
enum FolderListExport {
    // MARK: Markdown

    /// The folders in the sidebar's sections and order: favorites, folders pinned in the workspace, then temporary ones
    /// (each group with its folders under it, then those in no group). Sections without folders are left out.
    /// `displayName` gives a folder's name from its path (tests pass their own, so they don't depend on the disk).
    static func markdown(for workspace: Workspace,
                         displayName: (String) -> String = FolderPicker.displayName) -> String {
        func line(_ tab: FolderTab) -> String {
            // Same name and place as the sidebar row: a pinned folder is the one it starts at, a temporary one is where it is now
            let path = tab.anchored ? tab.rootPath : tab.currentPath
            // With ~ the list also makes sense on another Mac, and sharing it doesn't give away the user name
            return "- **\(escaped(tab.customName ?? displayName(path)))** — \(code((path as NSString).abbreviatingWithTildeInPath))"
        }

        var temporary: [String] = []
        for group in workspace.groups {
            temporary.append("- \(escaped(group.name))")
            temporary += workspace.tabs(in: group.id).map { "  " + line($0) }
        }
        temporary += workspace.temporaryTabs.filter { $0.groupID == nil }.map(line)

        var blocks = ["# \(escaped(workspace.name))"]
        for (title, lines) in [
            (L("Favorite Folders"), workspace.tabs.filter(\.pinned).map(line)),
            (L("Pinned in This Workspace"), workspace.keptTabs.map(line)),
            (L("Temporary Folders"), temporary),
        ] where !lines.isEmpty {
            blocks.append("## \(title)")
            blocks.append(lines.joined(separator: "\n"))
        }
        return blocks.joined(separator: "\n\n") + "\n"
    }

    /// Names are shown as typed: characters Markdown would treat as formatting are escaped
    static func escaped(_ text: String) -> String {
        var result = ""
        for character in singleLine(text) {
            if "\\`*_[]<>#&~|".contains(character) { result.append("\\") }
            result.append(character)
        }
        return result
    }

    /// Code formatting for a path; one that contains backticks needs a longer fence than its longest run of them
    static func code(_ path: String) -> String {
        let text = singleLine(path)
        guard text.contains("`") else { return "`\(text)`" }
        let longest = text.split { $0 != "`" }.map(\.count).max() ?? 0
        let fence = String(repeating: "`", count: longest + 1)
        return "\(fence) \(text) \(fence)"
    }

    /// File names may contain line breaks, which would break the list
    private static func singleLine(_ text: String) -> String {
        text.components(separatedBy: .newlines).joined(separator: " ")
    }

    /// Suggested file name: the workspace's name, without the characters a file name can't have
    static func fileName(for workspace: Workspace) -> String {
        let name = singleLine(workspace.name).components(separatedBy: CharacterSet(charactersIn: "/:")).joined(separator: "-")
        return name + ".md"
    }

    // MARK: Saving

    /// Asks where to save the list, in a sheet on the front window. `view`: which window's place in each folder to use (see WorkspaceView).
    static func run(_ workspaceID: UUID, view: UUID? = nil, store: Store = .shared) {
        guard let workspace = store.workspace(workspaceID, view: view) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = fileName(for: workspace)
        if let type = UTType(filenameExtension: "md") { panel.allowedContentTypes = [type] }
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false

        func save() {
            guard let url = panel.url else { return }
            do {
                try Data(markdown(for: workspace).utf8).write(to: url, options: .atomic)
            } catch {
                Prompt.info(L("Couldn't Export Folder List"), message: error.localizedDescription)
            }
        }
        if let window = NSApp.keyWindow, window.attachedSheet == nil {
            panel.beginSheetModal(for: window) { response in
                guard response == .OK else { return }
                // After the sheet is gone, so an error dialog doesn't come up on top of it
                DispatchQueue.main.async(execute: save)
            }
        } else if Prompt.runModal(panel) == .OK {
            save()
        }
    }
}
