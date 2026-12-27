import AppKit
import SwiftUI

/// ⌘K: a search field over the workspace window that jumps to any folder tab of any workspace, switches workspaces,
/// runs menu commands, and finds files in this workspace's folders.
final class CommandPalette: NSObject, NSWindowDelegate {
    static let shared = CommandPalette()

    private var panel: PalettePanel?
    private weak var controller: WorkspaceWindowController?

    func toggle(for controller: WorkspaceWindowController) {
        if panel != nil { close(returnFocus: true) } else { show(for: controller) }
    }

    private func show(for controller: WorkspaceWindowController) {
        guard let window = controller.window else { return }
        let panel = Self.makePanel(for: controller) { [weak self] item, alternate in self?.perform(item, alternate: alternate) }
        panel.onClose = { [weak self] in self?.close(returnFocus: true) }
        panel.delegate = self
        // Over the upper part of the window, but always fully on screen
        let size = panel.frame.size
        var origin = NSPoint(x: window.frame.midX - size.width / 2, y: window.frame.maxY - 64 - size.height)
        if let visible = window.screen?.visibleFrame {
            origin.x = max(visible.minX, min(origin.x, visible.maxX - size.width))
            origin.y = max(visible.minY, min(origin.y, visible.maxY - size.height))
        }
        panel.setFrameOrigin(origin)
        self.controller = controller
        self.panel = panel
        // A child window stays with its parent (moving, switching desktops)
        window.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
    }

    static func makePanel(for controller: WorkspaceWindowController, query: String = "",
                          onPick: @escaping (PaletteItem, Bool) -> Void) -> PalettePanel {
        let model = CommandPaletteModel(controller: controller, onPick: onPick)
        model.query = query
        return PalettePanel(model: model, accent: controller.chrome.theme.color)
    }

    private func close(returnFocus: Bool) {
        guard let panel else { return }
        self.panel = nil // First: closing also resigns key, which lands here again
        let parent = panel.parent
        panel.model.stop()
        panel.delegate = nil
        parent?.removeChildWindow(panel)
        panel.close()
        if returnFocus { parent?.makeKey() }
    }

    /// Clicked elsewhere, or another window came up
    func windowDidResignKey(_ notification: Notification) {
        close(returnFocus: false)
    }

    // MARK: - Picking a row

    /// alternate (⌘Return): open a folder or file in a new tab here, or use a workspace on this desktop
    private func perform(_ item: PaletteItem, alternate: Bool) {
        guard let controller else { return }
        close(returnFocus: true)
        // After the key press or click is handled: some of these close this window or show a dialog
        DispatchQueue.main.async {
            switch item.action {
            case .folder(let workspaceID, let tabID, let path):
                if !alternate {
                    // It may have closed for going unused while the palette was open: then its path is opened below
                    if workspaceID == controller.model.workspaceID, controller.model.tabs.contains(where: { $0.id == tabID }) {
                        controller.chrome.selectTab(tabID, false)
                        controller.content.focusFileView()
                        return
                    }
                    if WindowCoordinator.shared.goTo(workspaceID, selecting: tabID) { return }
                }
                // Not through open: the tab may be browsing inside a package, which that shows as a file in its folder
                guard FileManager.default.fileExists(atPath: path) else { NSSound.beep(); return }
                controller.model.addTabs([URL(fileURLWithPath: path, isDirectory: true)])
                controller.content.focusFileView()
            case .workspace(let id):
                if alternate { WindowCoordinator.shared.useWorkspaceHere(id) } else { WindowCoordinator.shared.goTo(id) }
            case .command(let menuItem):
                controller.runFromPalette(menuItem)
            case .file(let url):
                Self.open(url, newTab: alternate, in: controller)
            }
        }
    }

    /// Goes to a folder, or to a file's folder with the file selected
    private static func open(_ url: URL, newTab: Bool, in controller: WorkspaceWindowController) {
        let model = controller.model
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        guard let values else { NSSound.beep(); return } // Gone since it was listed
        let isFolder = values.isDirectory == true && values.isPackage != true
        let folder = isFolder ? url : url.deletingLastPathComponent()
        if newTab || model.activeTab == nil { model.addTabs([folder]) } else { model.navigate(to: folder) }
        if !isFolder { model.reloadSelecting([url]) }
        controller.content.focusFileView()
    }
}

// MARK: - Model

final class CommandPaletteModel: ObservableObject {
    @Published private(set) var sections: [PaletteSection] = []
    @Published private(set) var selectedID: String?
    @Published private(set) var isSearchingFiles = false
    /// Changes when the selected row should be scrolled into view (moved with the keyboard, or new results)
    @Published private(set) var scrollToken = 0

    var query = "" {
        didSet { if query != oldValue { queryChanged() } }
    }

    private let folders: [PaletteItem]
    private let workspaces: [PaletteItem]
    private let commands: [PaletteItem]
    private var files: [PaletteItem] = []
    private let activeTab: UUID?
    private let roots: [String]
    /// Every folder searched, the ones inside another too: what's in them is listed even if the outer one would leave it out
    private let folderPaths: [String]
    private let showHidden: Bool
    /// This workspace's folders are already listed as such: not again among the files (lowercase: disks usually ignore case)
    private let openPaths: Set<String>
    private let fileSearch = PaletteFileSearch()
    private let onPick: (PaletteItem, Bool) -> Void
    private var lastMouse = NSEvent.mouseLocation

    init(controller: WorkspaceWindowController, onPick: @escaping (PaletteItem, Bool) -> Void) {
        let model = controller.model, coordinator = WindowCoordinator.shared, state = Store.shared.state
        self.onPick = onPick
        folders = PaletteSource.folders(in: state, current: model.workspaceID,
                                        view: { $0 == model.workspaceID ? model.viewID : coordinator.openView(of: $0) },
                                        isOpen: coordinator.isOpen)
        workspaces = PaletteSource.workspaces(in: state, current: model.workspaceID, location: coordinator.closedLocation)
        commands = NSApp.mainMenu.map { menu in
            PaletteSource.commands(in: menu, english: PaletteSource.englishTitles,
                                   renamed: [#selector(WorkspaceWindowController.sfResetFolder(_:)): "Back to Starting Folder"],
                                   accepts: controller.offersInPalette)
        } ?? []
        activeTab = model.activeTab?.id
        roots = model.workspace.map { PaletteSource.searchRoots(of: $0) } ?? []
        folderPaths = model.workspace.map { Array(PaletteSource.folderPaths(of: $0)) } ?? []
        showHidden = model.showHidden
        openPaths = Set(model.tabs.map { $0.currentPath.lowercased() })
        fileSearch.accepts = { [folderPaths, showHidden, openPaths] path in
            PaletteSource.isListed(path, roots: folderPaths, showHidden: showHidden) && !openPaths.contains(path.lowercased())
        }
        fileSearch.onResults = { [weak self] paths, finished in self?.show(paths, finished: finished) }
        refresh(selectFirst: true)
    }

    func stop() { fileSearch.stop() }

    private func queryChanged() {
        if PaletteFileSearch.isWorthSearching(query), !roots.isEmpty {
            isSearchingFiles = true
            fileSearch.search(query, in: roots)
        } else {
            fileSearch.stop()
            files = []
            isSearchingFiles = false
        }
        // Files already found that still match stay until the new results arrive
        refresh(selectFirst: true)
    }

    private func show(_ paths: [String], finished: Bool) {
        files = paths.map { PaletteSource.file(URL(fileURLWithPath: $0)) }
        if finished { isSearchingFiles = false }
        refresh(selectFirst: false)
    }

    private func refresh(selectFirst: Bool) {
        sections = PaletteSource.sections(query: query, folders: folders, workspaces: workspaces, commands: commands,
                                          files: files, activeTab: activeTab)
        let items = rows
        if selectFirst || !items.contains(where: { $0.id == selectedID }) {
            selectedID = items.first?.id
            scrollToken += 1
        }
    }

    var rows: [PaletteItem] { sections.flatMap(\.items) }
    var selected: PaletteItem? { rows.first { $0.id == selectedID } }
    var firstIsSelected: Bool { selectedID == sections.first?.items.first?.id }

    /// ↑↓, going around at the ends
    func move(_ offset: Int) {
        let items = rows
        guard !items.isEmpty else { return }
        let i = items.firstIndex { $0.id == selectedID } ?? 0
        selectedID = items[((i + offset) % items.count + items.count) % items.count].id
        scrollToken += 1
    }

    /// Only when the mouse itself moved: rows scrolling under a resting pointer mustn't take the selection from the keyboard
    func hover(_ id: String) {
        guard NSEvent.mouseLocation != lastMouse else { return }
        lastMouse = NSEvent.mouseLocation
        selectedID = id
    }

    func pick(_ item: PaletteItem? = nil, alternate: Bool = false) {
        guard let item = item ?? selected else { NSSound.beep(); return }
        onPick(item, alternate)
    }
}

extension WorkspaceWindowController {
    /// Runs a command listed by offersInPalette, on this window whatever has the keyboard focus
    func runFromPalette(_ item: NSMenuItem) {
        guard let action = item.action else { return }
        if action == #selector(NSSplitViewController.toggleSidebar(_:)) {
            // The split view controller handles it, and isn't in the responder chain unless something inside it has the focus
            chrome.toggleSidebar()
        } else {
            NSApp.sendAction(action, to: item.target ?? self, from: item)
        }
    }

    /// Whether the palette lists a main menu command: one that acts on this window or opens one of the app's, and is enabled now.
    /// Text editing, Hide and Quit stay out, and so do "Folder 1–9", since the palette lists the folders themselves.
    func offersInPalette(_ item: NSMenuItem) -> Bool {
        guard let action = item.action else { return false }
        switch action {
        case #selector(sfCommandPalette(_:)), #selector(sfSelectFolder(_:)): return false
        case #selector(NSSplitViewController.toggleSidebar(_:)): return true
        default:
            if item.target != nil { return true } // The app's own windows (settings, tour, shortcuts), and Close Window
            return responds(to: action) && validateMenuItem(item)
        }
    }
}

// MARK: - Panel

final class PalettePanel: NSPanel {
    static let size = NSSize(width: 580, height: 420)
    let model: CommandPaletteModel
    var onClose: () -> Void = {}

    init(model: CommandPaletteModel, accent: Color) {
        self.model = model
        super.init(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.titled, .fullSizeContentView],
                   backing: .buffered, defer: false)
        title = L("Command Palette")
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isReleasedWhenClosed = false
        animationBehavior = .utilityWindow
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { standardWindowButton(kind)?.isHidden = true }
        let host = NSHostingController(rootView: CommandPaletteView(model: model, accent: accent) { [weak self] in self?.onClose() })
        host.sizingOptions = []
        contentViewController = host
        setContentSize(Self.size)
    }

    override var canBecomeKey: Bool { true }
    override func performClose(_ sender: Any?) { onClose() }

    enum KeyCommand: Equatable { case close, pickAlternate, menu, text }

    /// What a key pressed with ⌘ or ⌃ does while the palette is open; nil: not one of those.
    /// The workspace window is still the main window, so the menu's shortcuts would act on it from behind the palette
    /// (⌘⌫ would trash the selected files instead of clearing the line): only editing and app-wide ones go to the menu.
    static func keyCommand(characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> KeyCommand? {
        let mods = modifiers.intersection([.command, .control, .option, .shift])
        guard mods.contains(.command) || mods.contains(.control) else { return nil }
        let key = characters.lowercased()
        if mods == .command {
            if keyCode == 36 || keyCode == 76 { return .pickAlternate }
            if key == "k" || key == "w" { return .close }
            if ["a", "c", "v", "x", "z", "h", "q", ","].contains(key) { return .menu }
        }
        if mods == [.command, .shift], key == "z" { return .menu }
        return .text
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              let command = Self.keyCommand(characters: event.charactersIgnoringModifiers ?? "", keyCode: event.keyCode,
                                            modifiers: event.modifierFlags) else { return super.performKeyEquivalent(with: event) }
        switch command {
        case .close: onClose()
        case .pickAlternate: model.pick(alternate: true)
        case .menu: return super.performKeyEquivalent(with: event)
        case .text: (firstResponder as? NSTextView)?.keyDown(with: event)
        }
        return true
    }
}

// MARK: - View

struct CommandPaletteView: View {
    @ObservedObject var model: CommandPaletteModel
    let accent: Color
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.secondary)
                PaletteField(model: model, onClose: onClose)
                if model.isSearchingFiles { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, 16)
            .frame(height: 52)
            Divider()
            results
            Divider()
            footer
        }
        .frame(width: PalettePanel.size.width, height: PalettePanel.size.height)
        .background(VisualEffectBackground(material: .popover))
        .ignoresSafeArea()
    }

    /// Section titles and rows in one flat list, so a lazy stack can scroll to a row it hasn't built yet
    private enum Line: Identifiable {
        case title(PaletteSection)
        case row(PaletteItem)

        var id: String {
            switch self {
            case .title(let section): return "section.\(section.id)"
            case .row(let item): return item.id
            }
        }
    }

    private var lines: [Line] { model.sections.flatMap { [.title($0)] + $0.items.map(Line.row) } }

    @ViewBuilder private var results: some View {
        if model.sections.isEmpty {
            Text(model.isSearchingFiles ? L("Searching…") : L("No items match “%@”", model.query))
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        Color.clear.frame(height: 6).id("top")
                        ForEach(lines) { line in
                            switch line {
                            case .title(let section):
                                Text(section.title)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 10)
                                    .padding(.top, 6)
                                    .padding(.bottom, 4)
                            case .row(let item):
                                PaletteRow(item: item, selected: item.id == model.selectedID, accent: accent,
                                           onHover: { model.hover(item.id) }) {
                                    model.pick(item, alternate: NSEvent.modifierFlags.contains(.command))
                                }
                            }
                        }
                        Color.clear.frame(height: 6)
                    }
                    .padding(.horizontal, 8)
                }
                .onChange(of: model.scrollToken) { _ in
                    // The first row brings its section title along
                    if model.firstIsSelected { proxy.scrollTo("top") } else if let id = model.selectedID { proxy.scrollTo(id) }
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            KeyHint(keys: "↑↓", text: L("Select"))
            switch model.selected?.action {
            case .command:
                KeyHint(keys: "⏎", text: L("Run"))
            case .workspace:
                KeyHint(keys: "⏎", text: L("Go"))
                KeyHint(keys: "⌘⏎", text: L("Use on This Desktop"))
            case .folder, .file:
                KeyHint(keys: "⏎", text: L("Go"))
                KeyHint(keys: "⌘⏎", text: L("Open in New Tab"))
            case nil:
                EmptyView()
            }
            Spacer(minLength: 0)
            Button(action: onClose) { KeyHint(keys: "esc", text: L("Close")) }.buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .frame(height: 38)
    }
}

private struct PaletteRow: View {
    let item: PaletteItem
    let selected: Bool
    let accent: Color
    let onHover: () -> Void
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                icon.frame(width: 20, height: 20)
                Text(item.title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .layoutPriority(1)
                if let subtitle = item.subtitle {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
                if let note = item.note {
                    Text(note)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .layoutPriority(1)
                }
                if let workspace = item.workspace {
                    HStack(spacing: 4) {
                        Image(systemName: workspace.theme.symbol).font(.system(size: 9))
                        Text(workspace.name).font(.system(size: 11, weight: .medium)).lineLimit(1)
                    }
                    .foregroundStyle(workspace.theme.color)
                    .padding(.horizontal, 7)
                    .frame(height: 20)
                    .background(Capsule().fill(workspace.theme.color.opacity(0.14)))
                    .layoutPriority(1)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(accent.opacity(selected ? 0.2 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { if $0 { onHover() } }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var icon: some View {
        switch item.icon {
        case .symbol(let name):
            Image(systemName: name).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
        case .file(let path):
            Image(nsImage: IconCache.icon(for: URL(fileURLWithPath: path))).resizable()
        case .workspace(let theme):
            Image(systemName: theme.symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(theme.color)
        }
    }
}

/// The search field. AppKit's, because ↑↓, Return and Esc must go to the input method first while it's composing
/// (choosing a Chinese or Japanese candidate) and only otherwise to the list; its delegate gets exactly those.
private struct PaletteField: NSViewRepresentable {
    let model: CommandPaletteModel
    let onClose: () -> Void

    final class Field: NSTextField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.window?.makeFirstResponder(self)
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        let model: CommandPaletteModel
        let onClose: () -> Void

        init(model: CommandPaletteModel, onClose: @escaping () -> Void) {
            self.model = model
            self.onClose = onClose
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            // Half-typed Zhuyin or kana isn't what's being looked for yet
            if (field.currentEditor() as? NSTextView)?.hasMarkedText() == true { return }
            model.query = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.insertBacktab(_:)): model.move(-1)
            case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)): model.move(1)
            case #selector(NSResponder.insertNewline(_:)): model.pick()
            case #selector(NSResponder.cancelOperation(_:)): onClose()
            default: return false
            }
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(model: model, onClose: onClose) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 18)
        field.placeholderString = L("Go to a folder or file, or run a command")
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.stringValue = model.query
        field.delegate = context.coordinator
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: Field, context: Context) {}
}
