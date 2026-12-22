import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum ManagerSelection: Hashable {
    case workspace(UUID)
    case settings
    case shortcuts
}

final class ManagerState: ObservableObject {
    @Published var selection: ManagerSelection?
    /// Focus the name field automatically after adding a workspace
    @Published var focusNameFor: UUID?
}

/// Window that manages all workspaces and settings. Opened by clicking the app in Finder/Spotlight, from the menu bar, or with ⌘,.
final class ManagerWindowController: NSWindowController, NSWindowDelegate {
    static let shared = ManagerWindowController()
    let state = ManagerState()
    private var positioned = false

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = L("Manage Workspaces")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        // When summoned, move it to the current desktop instead of jumping to the desktop it was last on
        window.collectionBehavior = [.moveToActiveSpace]
        // An empty unified toolbar gives a taller title bar; the page title is drawn in it (see ManagerDetail)
        window.toolbar = NSToolbar(identifier: "Perspace.manager")
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .none
        window.minSize = NSSize(width: 680, height: 420)
        super.init(window: window)

        let split = NSSplitViewController()
        let sidebar = NSHostingController(rootView: ManagerSidebar(state: state, store: Store.shared))
        let detail = NSHostingController(rootView: ManagerDetail(state: state, store: Store.shared))
        if #available(macOS 13.0, *) {
            sidebar.sizingOptions = []
            detail.sizingOptions = []
        }
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 200
        sidebarItem.maximumThickness = 300
        sidebarItem.canCollapse = false
        let detailItem = NSSplitViewItem(viewController: detail)
        detailItem.minimumThickness = 420
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(detailItem)
        window.contentViewController = split
        window.setContentSize(NSSize(width: 820, height: 560))
        window.setFrameAutosaveName("Perspace.manager")
        window.delegate = self
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(activeSpaceDidChange),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    }

    /// The manager window belongs to the desktop it was opened on: when the user switches to another desktop, close it
    /// rather than leave it behind (it comes back on the current desktop with ⇧⌥Space or the menu bar).
    /// A window the user carried along (dragged across desktops) is on the new desktop and stays open.
    @objc private func activeSpaceDidChange() {
        // isOnActiveSpace settles a moment after the notification
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let window = self?.window, window.isVisible, !window.isMiniaturized else { return }
            if !WindowCoordinator.isOnCurrentSpace(window, SpaceReader.snapshot()) { window.close() }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(selecting workspaceID: UUID? = nil) {
        if let workspaceID {
            state.selection = .workspace(workspaceID)
        } else if state.selection == nil || !isValid(state.selection) {
            state.selection = Store.shared.state.workspaces.first.map { .workspace($0.id) } ?? .settings
        }
        guard let window else { return }
        if !positioned {
            positioned = true
            if !window.setFrameUsingName("Perspace.manager") { window.center() }
        }
        // Show the app in the Dock while the manager window is open, for easy switching; back to menu-bar-only once it's closed.
        NSApp.setActivationPolicy(.regular)
        // Bring the window to this desktop first: activating while no window of ours is here would switch to another desktop
        window.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        DispatchQueue.main.async {
            guard !(self.window?.isVisible ?? false), !DockPreference.alwaysShow else { return }
            NSApp.setActivationPolicy(.accessory)
            // Hand focus back to a workspace window (if any) so there's always some app in front
            if NSApp.isActive, let next = NSApp.windows.first(where: { $0.isVisible && $0.isOnActiveSpace && $0.canBecomeMain }) {
                next.makeKeyAndOrderFront(nil)
            }
        }
    }

    func showSettings() {
        state.selection = .settings
        show()
    }

    private func isValid(_ selection: ManagerSelection?) -> Bool {
        switch selection {
        case .workspace(let id): return Store.shared.workspace(id) != nil
        case .settings, .shortcuts: return true
        case nil: return false
        }
    }
}

// MARK: - Sidebar

struct ManagerSidebar: View {
    @ObservedObject var state: ManagerState
    @ObservedObject var store: Store

    var body: some View {
        List(selection: $state.selection) {
            Section(L("Workspace")) {
                ForEach(store.state.workspaces) { ws in
                    ManagerWorkspaceRow(workspace: ws)
                        .tag(ManagerSelection.workspace(ws.id))
                        .contextMenu {
                            Button(L("Use on Current Desktop")) { WindowCoordinator.shared.useWorkspaceHere(ws.id) }
                            if store.binding(for: ws.id) != nil {
                                Button(store.bindings(for: ws.id).count > 1 ? L("Unassign All") : L("Unassign")) {
                                    store.unbind(ws.id)
                                    WindowCoordinator.shared.refreshTitles()
                                }
                            }
                            Divider()
                            Button(L("Delete This Workspace…"), role: .destructive) { state.deleteWorkspace(ws.id, store: store) }
                        }
                }
                .onMove { store.moveWorkspaces(from: $0, to: $1) }
                if store.state.workspaces.isEmpty {
                    EmptyWorkspacesCard(action: addWorkspace)
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                        .nonSelectable()
                }
            }
            Section(L("App")) {
                SidebarAppRow(title: L("General Settings"), systemImage: "gearshape.fill")
                    .tag(ManagerSelection.settings)
                SidebarAppRow(title: L("Keyboard Shortcuts"), systemImage: "command")
                    .tag(ManagerSelection.shortcuts)
            }
        }
        .listStyle(.sidebar)
        // ⌫ on a selected workspace asks to delete it, like Finder's sidebar
        .onDeleteCommand {
            if case .workspace(let id) = state.selection { state.deleteWorkspace(id, store: store) }
        }
        // Don't scale with "System Settings › Sidebar icon size"; stay at the standard 13pt
        .modifier(MediumSidebarRows())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // With no workspaces the empty-state card above is the add button; don't show a second one
            if !store.state.workspaces.isEmpty {
                HStack {
                    Button(action: addWorkspace) {
                        Label(L("New Workspace"), systemImage: "plus")
                            .font(.system(size: 12.5))
                    }
                    .buttonStyle(.borderless)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
        }
    }

    private func addWorkspace() {
        let ws = store.addWorkspace(named: store.uniqueName(L("New Workspace [default name]")))
        state.selection = .workspace(ws.id)
        state.focusNameFor = ws.id
    }
}

/// An App item in the sidebar: grey icon tile + title, lined up with the workspace badges above
private struct SidebarAppRow: View {
    let title: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 8) {
            SettingsIconTile(systemImage: systemImage)
            Text(title).font(.system(size: 13, weight: .medium))
        }
        .padding(.vertical, 2)
    }
}

/// Sidebar placeholder when there are no workspaces: a dashed card that is itself the "Add workspace" button
private struct EmptyWorkspacesCard: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.accentColor.opacity(hovering ? 0.2 : 0.12)))
                VStack(spacing: 2) {
                    Text(L("No Workspaces Yet"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(L("New Workspace"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(hovering ? 0.06 : 0.03)))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.secondary.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

private struct MediumSidebarRows: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 14.0, *) {
            content.environment(\.sidebarRowSize, .medium)
        } else {
            content
        }
    }
}

private extension View {
    @ViewBuilder
    func nonSelectable() -> some View {
        if #available(macOS 14.0, *) { self.selectionDisabled(true) } else { self }
    }
}

struct ManagerWorkspaceRow: View {
    let workspace: Workspace
    /// The green dot must update when windows open/close (can't rely on incidental redraws from Store changes)
    @ObservedObject private var coordinator = WindowCoordinator.shared
    /// The desktop label and the fallback color come from bindings and workspace order, not from `workspace` itself:
    /// without observing the store, unbinding or reordering leaves this row showing the old label or color
    @ObservedObject private var store = Store.shared

    var body: some View {
        let open = coordinator.openIDs.contains(workspace.id)
        let theme = WorkspaceTheme.of(id: workspace.id)
        HStack(spacing: 8) {
            WorkspaceBadge(theme: theme, size: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(workspace.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Text(bindingText)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if open {
                Circle()
                    .fill(Color.green)
                    .frame(width: 6, height: 6)
                    .help(L("Window is open"))
            }
        }
        .padding(.vertical, 2)
    }

    /// One line in a narrow list: several desktops are counted instead of listed
    private var bindingText: String {
        let count = store.bindings(for: workspace.id).count
        return count > 1 ? L("On %d desktops", count) : store.bindingLabels(for: workspace.id) ?? L("Not Assigned to a Desktop")
    }
}

// MARK: - Detail content

struct ManagerDetail: View {
    @ObservedObject var state: ManagerState
    @ObservedObject var store: Store

    var body: some View {
        Group {
            switch state.selection {
            case .workspace(let id) where store.workspace(id) != nil:
                WorkspaceDetail(workspaceID: id, state: state, store: store)
                    .id(id)
            case .settings:
                SettingsDetail(store: store)
            case .shortcuts:
                ShortcutsDetail()
            default:
                VStack(spacing: 10) {
                    Image(systemName: "rectangle.stack")
                        .font(.system(size: 40, weight: .light))
                        .foregroundStyle(.secondary)
                    Text(L("Select a workspace on the left, or add one")).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topLeading) {
            Text(title)
                .font(.system(size: 15, weight: .bold))
                .lineLimit(1)
                .padding(.leading, 20)
                .padding(.trailing, 20)
                .frame(height: ManagerDetail.titleBarHeight)
                .offset(y: -ManagerDetail.titleBarHeight)
        }
    }

    /// Height of the unified title bar the page title sits in
    static let titleBarHeight: CGFloat = 52

    private var title: String {
        switch state.selection {
        case .workspace: return L("Workspace") // the page itself shows the name big; don't repeat it
        case .settings: return L("General Settings")
        case .shortcuts: return L("Keyboard Shortcuts")
        case nil: return ""
        }
    }
}

struct WorkspaceDetail: View {
    @ObservedObject private var coordinator = WindowCoordinator.shared
    let workspaceID: UUID
    @ObservedObject var state: ManagerState
    @ObservedObject var store: Store
    @FocusState private var nameFocused: Bool
    @State private var draftName = ""
    @State private var draggingTab: UUID?

    private var workspace: Workspace? { store.workspace(workspaceID) }

    var body: some View {
        SettingsPage {
            SettingsCard {
                HStack(spacing: 14) {
                    WorkspaceBadge(theme: theme, size: 48)
                    VStack(alignment: .leading, spacing: 3) {
                        TextField("", text: $draftName, prompt: Text(L("Workspace Name")))
                            .labelsHidden()
                            .textFieldStyle(.plain)
                            .font(.system(size: 20, weight: .semibold))
                            .focused($nameFocused)
                            .onSubmit { commitName() }
                        if isDuplicateName {
                            Text(L("A workspace with this name already exists. A different name will be easier to tell apart."))
                                .font(.caption)
                                .foregroundStyle(.orange)
                        } else {
                            Text(bindingShortText)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 8)
                    let open = coordinator.openIDs.contains(workspaceID)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(open ? Color.green : Color.secondary.opacity(0.35))
                            .frame(width: 7, height: 7)
                        Text(open ? L("Open [status]") : L("Not Open"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(16)
            }

            SettingsSection(title: L("Style"), note: L("The color tints this workspace's window border, so you can recognize it at a glance when switching desktops. Raise the transparency to see the desktop through the window.")) {
                SettingsRow(title: L("Color")) {
                    HStack(spacing: 5) {
                        ForEach(WorkspaceTheme.presets, id: \.hex) { preset in
                            ColorSwatch(hex: preset.hex, selected: theme.hex.caseInsensitiveCompare(preset.hex) == .orderedSame) {
                                store.updateWorkspace(workspaceID) { $0.colorHex = preset.hex }
                            }
                            .help(WorkspaceTheme.displayName(ofPreset: preset.name))
                        }
                        // Any color other than the swatches: open the system color picker (a round button, like the swatches)
                        CustomColorButton(hex: customHex,
                                          isCustom: !WorkspaceTheme.presets.contains { $0.hex.caseInsensitiveCompare(theme.hex) == .orderedSame })
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text(L("Icons")).font(.system(size: 13))
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 30), spacing: 6)], alignment: .leading, spacing: 6) {
                        ForEach(WorkspaceTheme.symbols, id: \.self) { name in
                            SymbolSwatch(name: name, selected: theme.symbol == name, tint: theme.color) {
                                store.updateWorkspace(workspaceID) { $0.symbol = name }
                            }
                        }
                    }
                }
                .settingsRowPadding()
                SettingsRow(title: L("Intensity")) {
                    HStack(spacing: 8) {
                        Image(systemName: "circle.lefthalf.filled").font(.caption).foregroundStyle(.secondary)
                        Slider(value: strength, in: 0...1)
                            .controlSize(.small)
                            .frame(width: 180)
                        Image(systemName: "circle.fill").font(.caption).foregroundStyle(theme.color)
                    }
                }
                SettingsRow(title: L("Transparency")) {
                    HStack(spacing: 8) {
                        Image(systemName: "square.fill").font(.caption).foregroundStyle(.secondary)
                        Slider(value: transparency, in: 0...1)
                            .controlSize(.small)
                            .frame(width: 180)
                        Image(systemName: "square.dashed").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            SettingsSection(title: L("Desktop")) {
                SettingsRow(title: L("Assigned To"), subtitle: bindingText) {
                    HStack(spacing: 6) {
                        if store.binding(for: workspaceID) != nil {
                            Button(store.bindings(for: workspaceID).count > 1 ? L("Unassign All") : L("Unassign")) {
                                store.unbind(workspaceID)
                                WindowCoordinator.shared.refreshTitles()
                            }
                        }
                        Button(L("Use on Current Desktop")) { WindowCoordinator.shared.useWorkspaceHere(workspaceID) }
                    }
                    .buttonStyle(.settings)
                }
            }

            // Only this workspace's own folders: the favorites pinned above them are the same everywhere and edited under General Settings
            SettingsSection(title: L("Folders"), note: L("Favorite folders are pinned at the top of every workspace and set in General Settings. These are this workspace's own folders: drag to reorder, or drag folders here from Finder.")) {
                if let tabs = workspace?.ownTabs, !tabs.isEmpty {
                    ForEach(tabs) { tab in
                        FolderRow(path: tab.currentPath) {
                            store.updateWorkspace(workspaceID) { $0.removeTab(tab.id) }
                        }
                        .settingsRowPadding()
                        .contentShape(Rectangle())
                        .opacity(draggingTab == tab.id ? 0.4 : 1)
                        .onDrag {
                            draggingTab = tab.id
                            return NSItemProvider(object: tab.rootPath as NSString)
                        }
                        .onDrop(of: [.text, .fileURL], delegate: ReorderDropDelegate(
                            target: tab.id, dragging: $draggingTab, move: moveTab, onExternal: dropFolders))
                    }
                } else {
                    SettingsRow(title: L("No Folders Yet")).foregroundStyle(.secondary)
                }
                HStack {
                    AddFolderMenu(existing: Set(workspace?.tabs.map(\.rootPath) ?? []), onAdd: addFolders) {
                        Label(L("Add Folder…"), systemImage: "plus")
                    }
                    // A Menu ignores ButtonStyle: draw the same grey pill as the other buttons around a borderless menu
                    .menuStyle(.borderlessButton)
                    .font(.system(size: 12.5, weight: .medium))
                    .fixedSize()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.07)))
                    Spacer()
                }
                .settingsRowPadding()
            }

            HStack(alignment: .center, spacing: 12) {
                Text(L("Only the workspace settings are deleted. No files are affected."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(L("Delete This Workspace…"), action: deleteWorkspace)
                    .buttonStyle(SettingsButtonStyle(destructive: true))
            }
            .padding(.horizontal, 16)
        }
        .onDrop(of: [UTType.fileURL], isTargeted: nil) { providers in
            dropFolders(providers)
            return true
        }
        .onAppear {
            draftName = workspace?.name ?? ""
            if state.focusNameFor == workspaceID {
                state.focusNameFor = nil
                DispatchQueue.main.async { nameFocused = true }
            }
        }
        .onChange(of: nameFocused) { focused in
            if !focused { commitName() }
        }
        // Save as the user types, so the sidebar and the workspace window title follow along without pressing Return.
        // A blank field is left alone while typing (the old name stays saved); leaving the field puts the old name back.
        .onChange(of: draftName) { _ in
            if nameFocused { commitName(live: true) }
        }
        // Renamed somewhere else (e.g. the welcome tour) while this pane is showing: follow it, or the stale draft
        // would be written back over the new name the next time this pane commits (on blur or when it disappears)
        .onChange(of: workspace?.name) { name in
            if let name, !nameFocused, name != draftName { draftName = name }
        }
        .onDisappear { commitName() }
    }

    private var theme: WorkspaceTheme { WorkspaceTheme.of(id: workspaceID) }

    private var customHex: Binding<String> {
        Binding(
            get: { theme.hex },
            set: { hex in
                guard hex.caseInsensitiveCompare(theme.hex) != .orderedSame else { return }
                store.updateWorkspace(workspaceID) { $0.colorHex = hex }
            })
    }

    private var strength: Binding<Double> {
        Binding(
            get: { theme.strength },
            set: { value in store.updateWorkspace(workspaceID) { $0.tintStrength = value } })
    }

    private var transparency: Binding<Double> {
        Binding(
            get: { theme.transparency },
            set: { value in store.updateWorkspace(workspaceID) { $0.transparency = value } })
    }

    private var isDuplicateName: Bool {
        let name = draftName.trimmingCharacters(in: .whitespaces)
        return store.state.workspaces.contains { $0.id != workspaceID && $0.name == name }
    }

    /// Under the name in the header: just the desktop, or "Not bound"
    private var bindingShortText: String {
        let count = store.bindings(for: workspaceID).count
        return count > 1 ? L("On %d desktops", count) : store.bindingLabels(for: workspaceID) ?? L("Not Assigned to a Desktop")
    }

    private var bindingText: String {
        store.bindingLabels(for: workspaceID) ?? L("Not assigned (switch to the desktop you want, then click “Use on Current Desktop”)")
    }

    private func commitName(live: Bool = false) {
        let name = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let ws = workspace, ws.name != name else {
            if !live, name.isEmpty { draftName = workspace?.name ?? "" }
            return
        }
        store.updateWorkspace(workspaceID) { $0.name = name }
        WindowCoordinator.shared.refreshTitles()
    }

    private func addFolders(_ urls: [URL]) {
        let dirs = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        guard !dirs.isEmpty else { return }
        store.updateWorkspace(workspaceID) { ws in
            for url in dirs {
                let path = url.standardizedFileURL.path
                // A folder dragged in or chosen via 「其他…」 ("Other…") that's already added: don't add it twice
                guard !ws.ownTabs.contains(where: { $0.rootPath == path }) else { continue }
                let tab = FolderTab(path: path)
                ws.tabs.append(tab)
                if ws.activeTabID == nil { ws.activeTabID = tab.id }
            }
        }
    }

    private func dropFolders(_ providers: [NSItemProvider]) {
        for provider in providers {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                DispatchQueue.main.async { addFolders([url]) }
            }
        }
    }

    private func moveTab(_ from: UUID, _ to: UUID) {
        store.updateWorkspace(workspaceID) { ws in
            guard let f = ws.tabs.firstIndex(where: { $0.id == from }),
                  let t = ws.tabs.firstIndex(where: { $0.id == to }) else { return }
            let (source, destination) = [FolderTab].reorderOffsets(from: f, to: t)
            ws.tabs.move(fromOffsets: source, toOffset: destination)
            ws.keepPinnedFirst()
        }
    }

    private func deleteWorkspace() { state.deleteWorkspace(workspaceID, store: store) }
}

extension ManagerState {
    /// Asks, then deletes the workspace (settings only, never files) and selects its neighbour
    func deleteWorkspace(_ id: UUID, store: Store) {
        guard let ws = store.workspace(id),
              Prompt.confirm(L("Delete “%@”?", ws.name), message: L("Only the workspace settings are deleted. No files are affected."), ok: L("Delete")) else { return }
        let index = store.state.workspaces.firstIndex { $0.id == id } ?? 0
        WindowCoordinator.shared.closeWindow(id)
        store.deleteWorkspace(id)
        let remaining = store.state.workspaces
        if remaining.isEmpty {
            selection = .settings
        } else {
            selection = .workspace(remaining[min(index, remaining.count - 1)].id)
        }
    }
}

/// Workspace badge: a rounded square in the accent color with the icon
struct WorkspaceBadge: View {
    let theme: WorkspaceTheme
    let size: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(theme.color)
            .frame(width: size, height: size)
            .overlay(
                Image(systemName: theme.symbol)
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(.white))
    }
}

struct ColorSwatch: View {
    let hex: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(Color(nsColor: NSColor(hex: hex) ?? .systemGray))
                .frame(width: 18, height: 18)
                .padding(3)
                .overlay(Circle().strokeBorder(Color.primary.opacity(selected ? 0.75 : 0), lineWidth: 1.5))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }
}

struct SymbolSwatch: View {
    let name: String
    let selected: Bool
    let tint: Color
    /// nil: share the row's width with the other swatches, so a row lines up with the fields above and below it
    var width: CGFloat? = 30
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(selected ? AnyShapeStyle(Color.white) : AnyShapeStyle(.secondary))
                .frame(width: width, height: 28)
                .frame(maxWidth: width == nil ? .infinity : nil)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(selected ? tint : Color.primary.opacity(hovering ? 0.1 : 0.05)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// A folder row: icon, name, path, remove button
struct FolderRow: View {
    let path: String
    let onRemove: () -> Void
    @ObservedObject private var places = PlacesMonitor.shared

    var body: some View {
        let exists = places.folderExists(path)
        HStack(spacing: 10) {
            Image(nsImage: IconCache.icon(for: URL(fileURLWithPath: path)))
                .resizable()
                .frame(width: 22, height: 22)
                .opacity(exists ? 1 : 0.4)
            VStack(alignment: .leading, spacing: 1) {
                Text(FolderPicker.displayName(path)).lineLimit(1)
                Text(exists ? abbreviated : L("Not found: %@", abbreviated))
                    .font(.caption)
                    .foregroundStyle(exists ? Color.secondary : Color.orange)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Button(action: onRemove) {
                Image(systemName: "minus.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help(L("Remove (doesn't delete the folder itself)"))
        }
    }

    private var abbreviated: String { (path as NSString).abbreviatingWithTildeInPath }
}

struct SettingsDetail: View {
    @ObservedObject var store: Store
    @State private var loginEnabled = LoginItem.isEnabled
    @State private var introSoundOn = IntroSound.isEnabled
    @State private var dockAlways = DockPreference.alwaysShow
    @State private var previewPanel = PreviewPanelPreference.isEnabled
    @State private var otherMode = FolderPicker.otherMode
    @State private var language = AppLanguage.current
    @State private var needsRelaunch = false
    @State private var draggingFavorite: String?
    /// Language setting at this launch; switching back to it doesn't need a restart
    private static let launchLanguage = AppLanguage.current

    static func autoCloseTitle(_ hours: Int) -> String {
        switch hours {
        case 0: return L("Never")
        case ..<24: return L("After %ld hours", hours)
        case 24: return L("After 1 day")
        default: return L("After %ld days", hours / 24)
        }
    }

    var body: some View {
        SettingsPage {
            // No title on the first cards: the page title already says "General Settings"
            WelcomeTourCard()

            SettingsSection(note: L("When “Always Show in Dock” is off, the app appears in the Dock only while this window is open.")) {
                SettingsToggleRow(title: L("Ask which workspace to use when switching to a new desktop"), isOn: Binding(
                    get: { store.state.askOnUnboundDesktop },
                    set: { value in store.update { $0.askOnUnboundDesktop = value } }))
                SettingsToggleRow(title: L("Open the Workspace When Switching to Its Desktop"),
                                  subtitle: L("When off, press %@ to bring it up when you need it.", GlobalShortcut.toggle.display), isOn: Binding(
                    get: { store.state.autoOpenWorkspaces },
                    set: { value in store.update { $0.autoOpenWorkspaces = value } }))
                SettingsRow(title: L("Open at Login"),
                            subtitle: LoginItem.needsApproval ? L("Go to System Settings › General › Login Items and allow Perspace to open at login.") : nil) {
                    Toggle(L("Open at Login"), isOn: Binding(
                        get: { loginEnabled },
                        set: { _ in
                            LoginItem.toggle()
                            loginEnabled = LoginItem.isEnabled
                        }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                SettingsToggleRow(title: L("Always Show in Dock"), isOn: Binding(
                    get: { dockAlways },
                    set: { value in
                        DockPreference.alwaysShow = value
                        dockAlways = value
                    }))
                SettingsRow(title: L("Language"), subtitle: needsRelaunch ? L("The new language takes effect after Perspace restarts.") : nil) {
                    HStack(spacing: 8) {
                        if needsRelaunch {
                            Button(L("Restart Now")) { AppLanguage.relaunch() }
                                .buttonStyle(.settings)
                        }
                        SettingsMenuPicker(title: L("Language"), selection: Binding(
                            get: { language },
                            set: { value in
                                language = value
                                // Read before set(): the static is initialized lazily, and reading it afterwards would capture the new language
                                let launch = Self.launchLanguage
                                if AppLanguage.set(value) { needsRelaunch = value != launch }
                            }), options: AppLanguage.allCases.map { ($0, $0.title) })
                    }
                }
            }

            SettingsSection(title: L("File Browsing")) {
                SettingsToggleRow(title: L("Show preview pane beside files"),
                                  subtitle: L("Shows a large thumbnail and details for the selected file. Hidden automatically when the file area is narrow (for example in split view)."),
                                  isOn: Binding(
                                    get: { previewPanel },
                                    set: { value in
                                        PreviewPanelPreference.isEnabled = value
                                        previewPanel = value
                                    }))
                SettingsRow(title: L("When Adding “Other Folder”")) {
                    SettingsChips(selection: Binding(
                        get: { otherMode },
                        set: { FolderPicker.otherMode = $0; otherMode = $0 }),
                        options: FolderPicker.OtherMode.allCases.map { ($0, $0.title) })
                }
                SettingsRow(title: L("Close Unused Folders Automatically"),
                            subtitle: L("Favorites, folders pinned in the workspace, and folders on screen are never closed. Bring a closed folder back with ⇧⌘T or Workspace › Recently Closed Folders.")) {
                    SettingsMenuPicker(title: L("Close Unused Folders Automatically"), selection: Binding(
                        get: { store.state.autoCloseHours ?? 0 },
                        set: { store.setAutoCloseHours($0) }),
                        options: AppState.autoCloseChoices.map { ($0, Self.autoCloseTitle($0)) })
                }
            }

            FileDialogSettingsSection()

            SettingsSection(title: L("Favorite Folders"), note: L("Pinned at the top of the sidebar in every workspace. Each workspace remembers where you browsed to; click it again in the sidebar to go back to where it starts. Click an icon to change it; drag to reorder.")) {
                ForEach(store.state.favoriteFolders, id: \.self) { path in
                    FavoriteRow(path: path, onRemove: { store.removeFavorite(path) })
                        .settingsRowPadding()
                        .contentShape(Rectangle())
                        .opacity(draggingFavorite == path ? 0.4 : 1)
                        .onDrag {
                            draggingFavorite = path
                            return NSItemProvider(object: path as NSString)
                        }
                        .onDrop(of: [.text, .fileURL], delegate: ReorderDropDelegate(
                            target: path, dragging: $draggingFavorite, move: moveFavorite, onExternal: dropFavorites))
                }
                HStack {
                    Button {
                        store.addFavorites(FolderPicker.chooseOther())
                    } label: {
                        Label(L("Add Favorite Folder…"), systemImage: "plus")
                    }
                    .buttonStyle(.settings)
                    Spacer()
                }
                .settingsRowPadding()
            }

            SettingsSection(title: L("Desktop")) {
                SettingsRow(title: L("Desktops You Won't Be Asked About")) {
                    HStack(spacing: 10) {
                        Text(L("%ld", store.state.ignoredSpaces.count)).foregroundStyle(.secondary)
                        Button(L("Reset")) { store.update { $0.ignoredSpaces = [] } }
                            .buttonStyle(.settings)
                            .disabled(store.state.ignoredSpaces.isEmpty)
                    }
                }
            }

            if AppUpdater.shared.isRunning {
                UpdateSettingsSection()
            }

            SettingsSection(title: L("Intro Animation"), note: L("Press Esc or click to skip the intro animation. When you replay the tour, this desktop's existing workspace is edited instead of creating a duplicate.")) {
                SettingsToggleRow(title: L("Intro Animation Sound"), isOn: Binding(
                    get: { introSoundOn },
                    set: { IntroSound.isEnabled = $0; introSoundOn = $0 }))
            }

            SettingsSection(title: L("Advanced"), note: L("Previewing another language only affects that one playback and doesn't change the app's language.")) {
                SettingsRow(title: L("Intro Animation")) {
                    Button(L("Play")) { IntroController.shared.play() }.buttonStyle(.settings)
                }
                SettingsRow(title: L("Full First-Launch Flow")) {
                    Button(L("Play")) {
                        IntroController.shared.play(handoff: { OnboardingController.shared.show(startHidden: true) })
                    }
                    .buttonStyle(.settings)
                }
                SettingsRow(title: L("Preview Intro in Another Language")) {
                    Menu(L("Play")) {
                        ForEach(AppLanguage.allCases.filter { $0 != .system }) { language in
                            Button(language.title) { IntroController.shared.play(language: language) }
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
                SettingsRow(title: L("Current Location")) {
                    Text(currentSpaceText).foregroundStyle(.secondary)
                }
                SettingsRow(title: L("Settings File")) {
                    Button(L("Show in Finder")) {
                        store.saveNow()
                        NSWorkspace.shared.activateFileViewerSelecting([store.fileURL])
                    }
                    .buttonStyle(.settings)
                }
                SettingsRow(title: L("Version")) {
                    Text(appVersion).foregroundStyle(.secondary).textSelection(.enabled)
                }
                SettingsRow(title: L("Quit App")) {
                    Button(L("Quit Perspace")) { NSApp.terminate(nil) }
                        .buttonStyle(SettingsButtonStyle(destructive: true))
                }
            }
        }
        .onAppear { loginEnabled = LoginItem.isEnabled }
    }

    private func moveFavorite(_ from: String, _ to: String) {
        let folders = store.state.favoriteFolders
        guard let f = folders.firstIndex(of: from), let t = folders.firstIndex(of: to) else { return }
        let (source, destination) = [String].reorderOffsets(from: f, to: t)
        store.moveFavorites(from: source, to: destination)
    }

    /// Folders dropped from Finder onto the list become favorites
    private func dropFavorites(_ providers: [NSItemProvider]) {
        for provider in providers {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url, (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return }
                DispatchQueue.main.async { store.addFavorites([url]) }
            }
        }
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        guard let short = info?["CFBundleShortVersionString"] as? String else { return "—" }
        let build = info?["CFBundleVersion"] as? String
        return build.map { $0 == short ? short : "\(short) (\($0))" } ?? short
    }

    private var currentSpaceText: String {
        guard let snapshot = SpaceReader.snapshotForLabels() else { return L("Unrecognized Desktop") }
        if snapshot.current.isFullscreen { return L("Full-Screen App") }
        return SpaceReader.label(for: snapshot.current.key, in: snapshot)
    }
}

/// Software Update: Sparkle's own preferences (stored by Sparkle in user defaults) plus a manual check
/// The folder list beside other apps' Open and Save dialogs, and the permission it needs
private struct FileDialogSettingsSection: View {
    @ObservedObject private var strip = FileDialogStrip.shared

    var body: some View {
        SettingsSection(title: L("Other Apps"), note: L("Needs the Accessibility permission, which macOS uses for apps that work with other apps' windows. Perspace only looks for Open and Save dialogs and opens the folder you click. It never presses Open or Save.")) {
            SettingsToggleRow(title: L("Show Workspace Folders Beside Open and Save Dialogs"),
                              subtitle: L("In any app, click a folder of this desktop's workspace to go there."),
                              isOn: Binding(get: { strip.isEnabled }, set: { strip.setEnabled($0) }))
            if strip.isEnabled, !strip.isTrusted {
                SettingsRow(title: L("Permission Needed"),
                            subtitle: L("Turn on Perspace in System Settings › Privacy & Security › Accessibility.")) {
                    Button(L("Open System Settings")) { FileDialogStrip.openAccessibilitySettings() }
                        .buttonStyle(.settings)
                }
            }
        }
    }
}

private struct UpdateSettingsSection: View {
    @State private var autoCheck = AppUpdater.shared.automaticallyChecksForUpdates
    @State private var autoDownload = AppUpdater.shared.automaticallyDownloadsUpdates

    var body: some View {
        SettingsSection(title: L("Software Update"), note: L("Perspace checks GitHub for a new version once a day. Every update is signature-checked, and Perspace relaunches itself after installing it.")) {
            SettingsToggleRow(title: L("Automatically Check for Updates"), isOn: Binding(
                get: { autoCheck },
                set: { value in
                    AppUpdater.shared.automaticallyChecksForUpdates = value
                    autoCheck = value
                }))
            SettingsToggleRow(title: L("Automatically Download and Install Updates"), isOn: Binding(
                get: { autoDownload },
                set: { value in
                    AppUpdater.shared.automaticallyDownloadsUpdates = value
                    autoDownload = value
                }))
                .disabled(!autoCheck)
            SettingsRow(title: L("Check for Updates")) {
                Button(L("Check Now")) { AppUpdater.shared.checkForUpdates() }
                    .buttonStyle(.settings)
            }
        }
        .onAppear {
            autoCheck = AppUpdater.shared.automaticallyChecksForUpdates
            autoDownload = AppUpdater.shared.automaticallyDownloadsUpdates
        }
    }
}

/// Top of General Settings: a banner that opens the welcome tour
private struct WelcomeTourCard: View {
    var body: some View {
        SettingsCard {
            HStack(spacing: 14) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(LinearGradient(colors: [Color(white: 0.2), Color(white: 0.05)], startPoint: .top, endPoint: .bottom))
                    .frame(width: 84, height: 54)
                    .overlay(
                        Image(nsImage: NSApp.applicationIconImage)
                            .resizable()
                            .frame(width: 38, height: 38))
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("Welcome Tour")).font(.system(size: 14, weight: .medium))
                    Text(L("A quick tour of Perspace's main features."))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Button(L("Open [action]")) { OnboardingController.shared.show() }
                    .buttonStyle(.settings)
            }
            // Same side insets as the settings rows below, so the button lines up with their switches
            .padding(.vertical, 12)
            .padding(.horizontal, 16)
        }
    }
}

/// Caption under a form section: wraps fully (never truncated with "…") and stays left-aligned on every line
struct SectionNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A fixed (not editable) shortcut: plain text, so only the recordable one looks like a button
struct ShortcutText: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(.body, design: .rounded).weight(.medium))
            .foregroundStyle(.secondary)
    }
}

struct KeyCap: View {
    let text: String
    var font: Font? = nil
    init(_ text: String, font: Font? = nil) { self.text = text; self.font = font }

    var body: some View {
        Text(text)
            .font(font ?? .system(.body, design: .rounded).weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.secondary.opacity(0.15)))
    }
}

/// Whether to always show in the Dock. When off, it shows only while the manager window is open.
enum DockPreference {
    private static let key = "showInDock"

    static var alwaysShow: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set {
            UserDefaults.standard.set(newValue, forKey: key)
            apply()
        }
    }

    static func apply() {
        let managerVisible = ManagerWindowController.shared.window?.isVisible ?? false
        NSApp.setActivationPolicy(alwaysShow || managerVisible ? .regular : .accessory)
    }
}

/// Overview of all hotkeys
struct ShortcutsDetail: View {
    private var groups: [(String, [(String, String)])] { [
        (L("Switch workspace folders"), [
            ("⌃ ⇥　／　⇧ ⌘ ]", L("Next folder")),
            ("⌃ ⇧ ⇥　／　⇧ ⌘ [", L("Previous folder")),
            ("⌥ ⌘ 1 … 9", L("Jump to folders 1–9")),
            ("⌥ ⌘ ↑", L("Return to the folder's starting point")),
            ("⌘ T", L("New folder tab (starts at Downloads)")),
            ("⌃ ⌘ T", L("Add selected folder (or current folder) to the workspace")),
            ("⇧ ⌘ T", L("Reopen the last closed folder")),
        ]),
        (L("Browsing (same as Finder)"), [
            ("⌘ [　／　⌘ ]", L("Back/Forward")),
            ("⌘ ↑", L("Enclosing Folder")),
            ("⌘ ↓　／　⌘ O", L("Open Selection")),
            ("⇧ ⌘ G", L("Go to folder (accepts paths starting with ~/)")),
            ("⇧ ⌘ O / D / H", L("Documents/Desktop/Home")),
            ("⇧ ⌘ A / U", L("Applications/Utilities")),
            ("⌥ ⌘ L", L("Downloads")),
            ("⌘ F", L("Search this folder (Esc to clear, Return to jump to results)")),
        ]),
        (L("File (same as Finder)"), [
            ("Return", L("Rename (Esc to cancel)")),
            (L("Space") + "　／　⌘ Y", L("Quick Look")),
            ("⌘ I", L("Get Info")),
            ("⇧ ⌘ N", L("New folder (name it right away)")),
            ("⌘ D", L("Duplicate")),
            ("⌘ C　／　⌘ V", L("Copy/Paste")),
            ("⌘ Z　／　⇧ ⌘ Z", L("Undo/redo file actions (copy, move, Move to Trash, rename…)")),
            ("⇧ ⌘ R", L("Send selected items with AirDrop")),
            ("⌥ ⌘ V", L("Move Item Here")),
            ("⌥ ⌘ C", L("Copy Pathname")),
            ("⌘ ⌫", L("Move to Trash")),
            ("⌘ R", L("Show in Finder")),
        ]),
        (L("View (same as Finder)"), [
            ("⌘ 1　／　⌘ 2", L("Icons/List")),
            ("⌘ +　／　⌘ −", L("Bigger/smaller icons")),
            ("⌘ /", L("Show/hide status bar")),
            ("⌃ ⌘ S", L("Show/Hide Sidebar")),
            ("⇧ ⌘ .", L("Show Hidden Files")),
            ("⌘ ?", L("This shortcut list")),
        ]),
    ] }

    var body: some View {
        SettingsPage {
            // Work from any app; click a shortcut button and press a new combination to change it
            SettingsSection(title: L("Anywhere"), note: L("Click a shortcut to record a new combination. If one clashes with another app, just pick a different one.")) {
                SettingsRow(title: L("Show/hide the current desktop's workspace")) { ShortcutRecorder(shortcut: .toggle).buttonStyle(.settings) }
                SettingsRow(title: L("Open this manager window")) { ShortcutRecorder(shortcut: .manager).buttonStyle(.settings) }
                SettingsRow(title: L("Show “Which workspace for this desktop?”")) { ShortcutRecorder(shortcut: .picker).buttonStyle(.settings) }
            }
            ForEach(groups, id: \.0) { group in
                SettingsSection(title: group.0) {
                    ForEach(group.1, id: \.0) { key, desc in
                        SettingsRow(title: desc) { ShortcutText(key) }
                    }
                }
            }
        }
    }
}

/// A favorite-folder row: icon, name, path, remove
struct FavoriteRow: View {
    let path: String
    let onRemove: () -> Void
    @ObservedObject private var places = PlacesMonitor.shared
    @ObservedObject private var store = Store.shared
    @State private var picking = false

    var body: some View {
        let exists = places.folderExists(path)
        HStack(spacing: 10) {
            iconButton
                .opacity(exists ? 1 : 0.4)
            VStack(alignment: .leading, spacing: 1) {
                Text(FolderPicker.displayName(path)).lineLimit(1)
                Text(exists ? (path as NSString).abbreviatingWithTildeInPath : L("Not found: %@", (path as NSString).abbreviatingWithTildeInPath))
                    .font(.caption)
                    .foregroundStyle(exists ? Color.secondary : Color.orange)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Button(action: onRemove) {
                Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help(L("Removes it from every workspace's sidebar (the folder itself isn't deleted)"))
        }
    }

    /// The icon the sidebar tile shows; click to pick another
    private var iconButton: some View {
        let custom = store.state.favoriteSymbols[path]
        let symbol = FolderSymbol.symbol(for: path, custom: store.state.favoriteSymbols)
        return Button { picking = true } label: {
            Group {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.secondary)
                } else {
                    Image(nsImage: IconCache.icon(for: URL(fileURLWithPath: path)))
                        .resizable()
                        .frame(width: 22, height: 22)
                }
            }
            .frame(width: 30, height: 28)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(picking ? 0.1 : 0.05)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L("Change the icon shown in the sidebar"))
        .popover(isPresented: $picking, arrowEdge: .bottom) {
            FolderSymbolGrid(selected: symbol, canReset: custom != nil) { name in
                store.setFavoriteSymbol(name, for: path)
                picking = false
            }
        }
    }
}

/// Icon choices for a folder (a favorite in settings, or a workspace's folder in the sidebar); picking nil means the default icon
struct FolderSymbolGrid: View {
    let selected: String?
    let canReset: Bool
    var tint: Color = .accentColor
    let onPick: (String?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 4), count: 6), spacing: 4) {
                ForEach(FolderSymbol.choices, id: \.self) { name in
                    SymbolSwatch(name: name, selected: name == selected, tint: tint) { onPick(name) }
                }
            }
            Button(L("Use Default Icon")) { onPick(nil) }
                .disabled(!canReset)
        }
        .padding(12)
    }
}
