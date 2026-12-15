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
        window.title = L("管理工作區")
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
            Section(L("工作區")) {
                ForEach(store.state.workspaces) { ws in
                    ManagerWorkspaceRow(workspace: ws)
                        .tag(ManagerSelection.workspace(ws.id))
                        .contextMenu {
                            Button(L("在目前桌面使用")) { WindowCoordinator.shared.useWorkspaceHere(ws.id) }
                            if store.binding(for: ws.id) != nil {
                                Button(store.bindings(for: ws.id).count > 1 ? L("解除所有桌面綁定") : L("解除桌面綁定")) {
                                    store.unbind(ws.id)
                                    WindowCoordinator.shared.refreshTitles()
                                }
                            }
                            Divider()
                            Button(L("刪除這個工作區…"), role: .destructive) { state.deleteWorkspace(ws.id, store: store) }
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
                SidebarAppRow(title: L("一般設定"), systemImage: "gearshape.fill")
                    .tag(ManagerSelection.settings)
                SidebarAppRow(title: L("鍵盤快捷鍵"), systemImage: "command")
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
                        Label(L("新增工作區"), systemImage: "plus")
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
        let ws = store.addWorkspace(named: store.uniqueName(L("新工作區")))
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
                    Text(L("還沒有工作區"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(L("新增工作區"))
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
                    .help(L("視窗已開啟"))
            }
        }
        .padding(.vertical, 2)
    }

    /// One line in a narrow list: several desktops are counted instead of listed
    private var bindingText: String {
        let count = store.bindings(for: workspace.id).count
        return count > 1 ? L("用在 %d 個桌面", count) : store.bindingLabels(for: workspace.id) ?? L("未綁定桌面")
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
                    Text(L("選擇左邊的工作區，或新增一個")).foregroundStyle(.secondary)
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
        case .workspace: return L("工作區") // the page itself shows the name big; don't repeat it
        case .settings: return L("一般設定")
        case .shortcuts: return L("鍵盤快捷鍵")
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
                        TextField("", text: $draftName, prompt: Text(L("工作區名稱")))
                            .labelsHidden()
                            .textFieldStyle(.plain)
                            .font(.system(size: 20, weight: .semibold))
                            .focused($nameFocused)
                            .onSubmit { commitName() }
                        if isDuplicateName {
                            Text(L("已經有同名的工作區，建議換個名字比較好分辨。"))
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
                        Text(open ? L("已開啟") : L("尚未開啟"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(16)
            }

            SettingsSection(title: L("外觀"), note: L("顏色會染在這個工作區的視窗外框上，切到桌面時一眼就能認出來。透明度調高時，可以透過視窗看到後面的桌面。")) {
                SettingsRow(title: L("顏色")) {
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
                    Text(L("圖示")).font(.system(size: 13))
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 30), spacing: 6)], alignment: .leading, spacing: 6) {
                        ForEach(WorkspaceTheme.symbols, id: \.self) { name in
                            SymbolSwatch(name: name, selected: theme.symbol == name, tint: theme.color) {
                                store.updateWorkspace(workspaceID) { $0.symbol = name }
                            }
                        }
                    }
                }
                .settingsRowPadding()
                SettingsRow(title: L("濃度")) {
                    HStack(spacing: 8) {
                        Image(systemName: "circle.lefthalf.filled").font(.caption).foregroundStyle(.secondary)
                        Slider(value: strength, in: 0...1)
                            .controlSize(.small)
                            .frame(width: 180)
                        Image(systemName: "circle.fill").font(.caption).foregroundStyle(theme.color)
                    }
                }
                SettingsRow(title: L("透明度")) {
                    HStack(spacing: 8) {
                        Image(systemName: "square.fill").font(.caption).foregroundStyle(.secondary)
                        Slider(value: transparency, in: 0...1)
                            .controlSize(.small)
                            .frame(width: 180)
                        Image(systemName: "square.dashed").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            SettingsSection(title: L("桌面")) {
                SettingsRow(title: L("使用的桌面"), subtitle: bindingText) {
                    HStack(spacing: 6) {
                        if store.binding(for: workspaceID) != nil {
                            Button(store.bindings(for: workspaceID).count > 1 ? L("解除所有桌面綁定") : L("解除桌面綁定")) {
                                store.unbind(workspaceID)
                                WindowCoordinator.shared.refreshTitles()
                            }
                        }
                        Button(L("在目前桌面使用")) { WindowCoordinator.shared.useWorkspaceHere(workspaceID) }
                    }
                    .buttonStyle(.settings)
                }
            }

            // Only this workspace's own folders: the favorites pinned above them are the same everywhere and edited under General Settings
            SettingsSection(title: L("資料夾"), note: L("常用資料夾會固定在每個工作區最上面，在「一般設定」裡調整。這裡是這個工作區自己的資料夾：可以拖曳調整順序，也可以把資料夾從 Finder 拖到這個視窗。")) {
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
                    SettingsRow(title: L("還沒有資料夾")).foregroundStyle(.secondary)
                }
                HStack {
                    AddFolderMenu(existing: Set(workspace?.tabs.map(\.rootPath) ?? []), onAdd: addFolders) {
                        Label(L("加入資料夾…"), systemImage: "plus")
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
                Text(L("只會刪除工作區設定，不會動到任何檔案。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(L("刪除這個工作區…"), action: deleteWorkspace)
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
        return count > 1 ? L("用在 %d 個桌面", count) : store.bindingLabels(for: workspaceID) ?? L("未綁定桌面")
    }

    private var bindingText: String {
        store.bindingLabels(for: workspaceID) ?? L("未綁定（切到想用的桌面後按「在目前桌面使用」）")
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
              Prompt.confirm(L("刪除「%@」？", ws.name), message: L("只會刪除工作區設定，不會動到任何檔案。"), ok: L("刪除")) else { return }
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
                Text(exists ? abbreviated : L("找不到：%@", abbreviated))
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
            .help(L("移除（不會刪除資料夾本身）"))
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

    var body: some View {
        SettingsPage {
            // No title on the first cards: the page title already says "General Settings"
            WelcomeTourCard()

            SettingsSection(note: L("關閉「一直在 Dock 顯示」時，App 只在這個視窗開著時出現在 Dock。")) {
                SettingsToggleRow(title: L("切到新桌面時，詢問要用哪個工作區"), isOn: Binding(
                    get: { store.state.askOnUnboundDesktop },
                    set: { value in store.update { $0.askOnUnboundDesktop = value } }))
                SettingsToggleRow(title: L("切到已設定的桌面時，自動打開工作區"),
                                  subtitle: L("關閉時，要用的時候按 %@ 再叫出來。", GlobalShortcut.toggle.display), isOn: Binding(
                    get: { store.state.autoOpenWorkspaces },
                    set: { value in store.update { $0.autoOpenWorkspaces = value } }))
                SettingsRow(title: L("登入時自動啟動"),
                            subtitle: LoginItem.needsApproval ? L("請到「系統設定 › 一般 › 登入項目」允許 Perspace 在登入時啟動。") : nil) {
                    Toggle(L("登入時自動啟動"), isOn: Binding(
                        get: { loginEnabled },
                        set: { _ in
                            LoginItem.toggle()
                            loginEnabled = LoginItem.isEnabled
                        }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                SettingsToggleRow(title: L("一直在 Dock 顯示"), isOn: Binding(
                    get: { dockAlways },
                    set: { value in
                        DockPreference.alwaysShow = value
                        dockAlways = value
                    }))
                SettingsRow(title: L("語言"), subtitle: needsRelaunch ? L("重新啟動 Perspace 後才會換成新的語言。") : nil) {
                    HStack(spacing: 8) {
                        if needsRelaunch {
                            Button(L("立即重新啟動")) { AppLanguage.relaunch() }
                                .buttonStyle(.settings)
                        }
                        SettingsMenuPicker(title: L("語言"), selection: Binding(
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

            SettingsSection(title: L("檔案瀏覽")) {
                SettingsToggleRow(title: L("在檔案區右側顯示預覽欄"),
                                  subtitle: L("選取檔案時顯示大縮圖和資訊。檔案區太窄時（例如分割畫面）會自動收起來。"),
                                  isOn: Binding(
                                    get: { previewPanel },
                                    set: { value in
                                        PreviewPanelPreference.isEnabled = value
                                        previewPanel = value
                                    }))
                SettingsRow(title: L("加入「其他資料夾」時")) {
                    SettingsChips(selection: Binding(
                        get: { otherMode },
                        set: { FolderPicker.otherMode = $0; otherMode = $0 }),
                        options: FolderPicker.OtherMode.allCases.map { ($0, $0.title) })
                }
            }

            SettingsSection(title: L("常用資料夾"), note: L("固定在每個工作區側邊欄的最上面。每個工作區會各自記得瀏覽到哪裡，在側邊欄再點一次就回到起點。點圖示可以更換，拖曳可以調整順序。")) {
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
                        Label(L("加入常用資料夾…"), systemImage: "plus")
                    }
                    .buttonStyle(.settings)
                    Spacer()
                }
                .settingsRowPadding()
            }

            SettingsSection(title: L("桌面")) {
                SettingsRow(title: L("不再詢問的桌面")) {
                    HStack(spacing: 10) {
                        Text(L("%ld 個", store.state.ignoredSpaces.count)).foregroundStyle(.secondary)
                        Button(L("重設")) { store.update { $0.ignoredSpaces = [] } }
                            .buttonStyle(.settings)
                            .disabled(store.state.ignoredSpaces.isEmpty)
                    }
                }
            }

            if AppUpdater.shared.isRunning {
                UpdateSettingsSection()
            }

            SettingsSection(title: L("開場動畫"), note: L("開場動畫播放時按 Esc 或點一下就能略過。重看導覽時，這個桌面已有的工作區會直接拿來編輯，不會重複建立。")) {
                SettingsToggleRow(title: L("開場動畫音效"), isOn: Binding(
                    get: { introSoundOn },
                    set: { IntroSound.isEnabled = $0; introSoundOn = $0 }))
            }

            SettingsSection(title: L("進階"), note: L("用其他語言預覽只影響這一次播放，不會改變 App 的語言。")) {
                SettingsRow(title: L("開場動畫")) {
                    Button(L("播放")) { IntroController.shared.play() }.buttonStyle(.settings)
                }
                SettingsRow(title: L("第一次啟動的完整流程")) {
                    Button(L("播放")) {
                        IntroController.shared.play(handoff: { OnboardingController.shared.show(startHidden: true) })
                    }
                    .buttonStyle(.settings)
                }
                SettingsRow(title: L("用其他語言預覽開場動畫")) {
                    Menu(L("播放")) {
                        ForEach(AppLanguage.allCases.filter { $0 != .system }) { language in
                            Button(language.title) { IntroController.shared.play(language: language) }
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
                SettingsRow(title: L("目前位置")) {
                    Text(currentSpaceText).foregroundStyle(.secondary)
                }
                SettingsRow(title: L("設定檔")) {
                    Button(L("在 Finder 中顯示")) {
                        store.saveNow()
                        NSWorkspace.shared.activateFileViewerSelecting([store.fileURL])
                    }
                    .buttonStyle(.settings)
                }
                SettingsRow(title: L("版本")) {
                    Text(appVersion).foregroundStyle(.secondary).textSelection(.enabled)
                }
                SettingsRow(title: L("結束 App")) {
                    Button(L("結束 Perspace")) { NSApp.terminate(nil) }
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
        guard let snapshot = SpaceReader.snapshotForLabels() else { return L("無法辨識桌面") }
        if snapshot.current.isFullscreen { return L("全螢幕 App") }
        return SpaceReader.label(for: snapshot.current.key, in: snapshot)
    }
}

/// Software Update: Sparkle's own preferences (stored by Sparkle in user defaults) plus a manual check
private struct UpdateSettingsSection: View {
    @State private var autoCheck = AppUpdater.shared.automaticallyChecksForUpdates
    @State private var autoDownload = AppUpdater.shared.automaticallyDownloadsUpdates

    var body: some View {
        SettingsSection(title: L("軟體更新"), note: L("每天到 GitHub 檢查一次新版本。更新檔都經過簽章驗證，安裝後 Perspace 會自動重新啟動。")) {
            SettingsToggleRow(title: L("自動檢查更新"), isOn: Binding(
                get: { autoCheck },
                set: { value in
                    AppUpdater.shared.automaticallyChecksForUpdates = value
                    autoCheck = value
                }))
            SettingsToggleRow(title: L("自動下載並安裝更新"), isOn: Binding(
                get: { autoDownload },
                set: { value in
                    AppUpdater.shared.automaticallyDownloadsUpdates = value
                    autoDownload = value
                }))
                .disabled(!autoCheck)
            SettingsRow(title: L("檢查更新")) {
                Button(L("立即檢查")) { AppUpdater.shared.checkForUpdates() }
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
                    Text(L("歡迎導覽")).font(.system(size: 14, weight: .medium))
                    Text(L("重新看一次 Perspace 的主要功能。"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Button(L("開啟")) { OnboardingController.shared.show() }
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
        (L("切換工作區的資料夾"), [
            ("⌃ ⇥　／　⇧ ⌘ ]", L("下一個資料夾")),
            ("⌃ ⇧ ⇥　／　⇧ ⌘ [", L("上一個資料夾")),
            ("⌥ ⌘ 1 … 9", L("直接切到第 1～9 個資料夾")),
            ("⌥ ⌘ ↑", L("回到資料夾的起點")),
            ("⌘ T", L("新增資料夾分頁（從「下載項目」開始）")),
            ("⌃ ⌘ T", L("把所選資料夾（或目前資料夾）加入工作區")),
        ]),
        (L("瀏覽（和 Finder 相同）"), [
            ("⌘ [　／　⌘ ]", L("上一頁／下一頁")),
            ("⌘ ↑", L("上層資料夾")),
            ("⌘ ↓　／　⌘ O", L("打開所選項目")),
            ("⇧ ⌘ G", L("前往資料夾（可輸入 ~/ 開頭的路徑）")),
            ("⇧ ⌘ O / D / H", L("文件／桌面／個人專屬")),
            ("⇧ ⌘ A / U", L("應用程式／工具程式")),
            ("⌥ ⌘ L", L("下載項目")),
            ("⌘ F", L("搜尋這個資料夾（Esc 清除，Return 跳到結果）")),
        ]),
        (L("檔案（和 Finder 相同）"), [
            ("Return", L("重新命名（Esc 取消）")),
            (L("空白鍵") + "　／　⌘ Y", L("快速查看")),
            ("⌘ I", L("取得資訊")),
            ("⇧ ⌘ N", L("新增資料夾（建立後直接命名）")),
            ("⌘ D", L("製作複本")),
            ("⌘ C　／　⌘ V", L("拷貝／貼上")),
            ("⌘ Z　／　⇧ ⌘ Z", L("還原／重做檔案動作（拷貝、搬移、丟到垃圾桶、重新命名…）")),
            ("⇧ ⌘ R", L("用 AirDrop 傳送所選項目")),
            ("⌥ ⌘ V", L("將項目搬移到這裡")),
            ("⌥ ⌘ C", L("拷貝路徑名稱")),
            ("⌘ ⌫", L("丟到垃圾桶")),
            ("⌘ R", L("在 Finder 中顯示")),
        ]),
        (L("顯示（和 Finder 相同）"), [
            ("⌘ 1　／　⌘ 2", L("圖示／列表")),
            ("⌘ +　／　⌘ −", L("放大／縮小圖示")),
            ("⌘ /", L("顯示／隱藏狀態列")),
            ("⌃ ⌘ S", L("顯示／隱藏側邊欄")),
            ("⇧ ⌘ .", L("顯示隱藏檔案")),
            ("⌘ ?", L("這個快捷鍵一覽")),
        ]),
    ] }

    var body: some View {
        SettingsPage {
            // Work from any app; click a shortcut button and press a new combination to change it
            SettingsSection(title: L("任何地方"), note: L("點快捷鍵按鈕即可錄製新的組合。如果和其他 App 衝突，換一組就好。")) {
                SettingsRow(title: L("叫出／隱藏目前桌面的工作區")) { ShortcutRecorder(shortcut: .toggle).buttonStyle(.settings) }
                SettingsRow(title: L("打開這個管理視窗")) { ShortcutRecorder(shortcut: .manager).buttonStyle(.settings) }
                SettingsRow(title: L("叫出「這個桌面要用哪個工作區？」")) { ShortcutRecorder(shortcut: .picker).buttonStyle(.settings) }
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
                Text(exists ? (path as NSString).abbreviatingWithTildeInPath : L("找不到：%@", (path as NSString).abbreviatingWithTildeInPath))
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
            .help(L("從常用資料夾移除，每個工作區的側邊欄都會拿掉（不會刪除資料夾本身）"))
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
        .help(L("更換在側邊欄顯示的圖示"))
        .popover(isPresented: $picking, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 4), count: 6), spacing: 4) {
                    ForEach(FolderSymbol.choices, id: \.self) { name in
                        SymbolSwatch(name: name, selected: name == symbol, tint: .accentColor) {
                            store.setFavoriteSymbol(name, for: path)
                            picking = false
                        }
                    }
                }
                Button(L("使用預設圖示")) {
                    store.setFavoriteSymbol(nil, for: path)
                    picking = false
                }
                .disabled(custom == nil)
            }
            .padding(12)
        }
    }
}
