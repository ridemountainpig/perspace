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
                                Button(L("解除綁定")) {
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
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("還沒有工作區"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Button(action: addWorkspace) {
                            Label(L("新增工作區"), systemImage: "plus")
                                .font(.system(size: 12))
                        }
                        .controlSize(.small)
                    }
                    .padding(.vertical, 4)
                    .nonSelectable()
                }
            }
            Section(L("App")) {
                Label(L("一般設定"), systemImage: "gearshape")
                    .font(.system(size: 13))
                    .tag(ManagerSelection.settings)
                Label(L("鍵盤快捷鍵"), systemImage: "command")
                    .font(.system(size: 13))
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

    private func addWorkspace() {
        let ws = store.addWorkspace(named: store.uniqueName(L("新工作區")))
        state.selection = .workspace(ws.id)
        state.focusNameFor = ws.id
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

    private var bindingText: String {
        guard let binding = store.binding(for: workspace.id) else { return L("未綁定桌面") }
        return SpaceReader.label(for: binding.key, in: SpaceReader.snapshotForLabels())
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

    private var workspace: Workspace? { store.workspace(workspaceID) }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    WorkspaceBadge(theme: theme, size: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        TextField("", text: $draftName, prompt: Text(L("工作區名稱")))
                            .labelsHidden()
                            .textFieldStyle(.plain)
                            .font(.title2.weight(.semibold))
                            .focused($nameFocused)
                            .onSubmit { commitName() }
                        if isDuplicateName {
                            Text(L("已經有同名的工作區，建議換個名字比較好分辨。"))
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }
                .padding(.vertical, 6)
            }

            Section {
                LabeledContent(L("顏色")) {
                    HStack(spacing: 7) {
                        ForEach(WorkspaceTheme.presets, id: \.hex) { preset in
                            ColorSwatch(hex: preset.hex, selected: theme.hex.caseInsensitiveCompare(preset.hex) == .orderedSame) {
                                store.updateWorkspace(workspaceID) { $0.colorHex = preset.hex }
                            }
                            .help(WorkspaceTheme.displayName(ofPreset: preset.name))
                        }
                        // Any color other than the swatches: open the system color picker
                        ColorPicker("", selection: customColor, supportsOpacity: false)
                            .labelsHidden()
                            .help(L("自訂顏色"))
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(L("圖示"))
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 30), spacing: 6)], alignment: .leading, spacing: 6) {
                        ForEach(WorkspaceTheme.symbols, id: \.self) { name in
                            SymbolSwatch(name: name, selected: theme.symbol == name, tint: theme.color) {
                                store.updateWorkspace(workspaceID) { $0.symbol = name }
                            }
                        }
                    }
                }
            }

            Section {
                LabeledContent(L("濃度")) {
                    HStack(spacing: 8) {
                        Image(systemName: "circle.lefthalf.filled").font(.caption).foregroundStyle(.secondary)
                        Slider(value: strength, in: 0...1)
                            .frame(width: 180)
                        Image(systemName: "circle.fill").font(.caption).foregroundStyle(theme.color)
                    }
                }
                LabeledContent(L("透明度")) {
                    HStack(spacing: 8) {
                        Image(systemName: "square.fill").font(.caption).foregroundStyle(.secondary)
                        Slider(value: transparency, in: 0...1)
                            .frame(width: 180)
                        Image(systemName: "square.dashed").font(.caption).foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text(L("外觀"))
            } footer: {
                Text(L("顏色會染在這個工作區的視窗外框上，切到桌面時一眼就能認出來。透明度調高時，可以透過視窗看到後面的桌面。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section {
                LabeledContent(L("綁定在")) {
                    Text(bindingText).foregroundStyle(.secondary)
                }
                LabeledContent(L("視窗")) {
                    let open = coordinator.openIDs.contains(workspaceID)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(open ? Color.green : Color.secondary.opacity(0.35))
                            .frame(width: 7, height: 7)
                        Text(open ? L("已開啟") : L("尚未開啟"))
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text(L("桌面"))
            } footer: {
                HStack(spacing: 8) {
                    Spacer()
                    if store.binding(for: workspaceID) != nil {
                        Button(L("解除綁定")) {
                            store.unbind(workspaceID)
                            WindowCoordinator.shared.refreshTitles()
                        }
                    }
                    Button(L("在目前桌面使用")) { WindowCoordinator.shared.useWorkspaceHere(workspaceID) }
                }
            }

            Section {
                if let tabs = workspace?.tabs, !tabs.isEmpty {
                    ForEach(tabs) { tab in
                        FolderRow(path: tab.rootPath) {
                            store.updateWorkspace(workspaceID) { $0.removeTab(tab.id) }
                        }
                    }
                    .onMove { from, to in
                        store.updateWorkspace(workspaceID) { $0.tabs.move(fromOffsets: from, toOffset: to) }
                    }
                } else {
                    Text(L("還沒有資料夾")).foregroundStyle(.secondary)
                }
                AddFolderMenu(existing: Set(workspace?.tabs.map(\.rootPath) ?? []), onAdd: addFolders) {
                    Label(L("加入資料夾…"), systemImage: "plus")
                }
            } header: {
                Text(L("資料夾"))
            } footer: {
                Text(L("可以拖曳調整順序，也可以把資料夾從 Finder 拖到這個視窗。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
            } footer: {
                HStack(alignment: .center, spacing: 12) {
                    Text(L("只會刪除工作區設定，不會動到任何檔案。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(role: .destructive, action: deleteWorkspace) {
                        Text(L("刪除這個工作區…")).foregroundStyle(.red)
                    }
                }
                .padding(.top, 8)
            }
        }
        .formStyle(.grouped)
        .onDrop(of: [UTType.fileURL], isTargeted: nil) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    DispatchQueue.main.async { addFolders([url]) }
                }
            }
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

    private var customColor: Binding<Color> {
        Binding(
            get: { theme.color },
            set: { color in
                guard let hex = NSColor(color).hexString, hex != theme.hex else { return }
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

    private var bindingText: String {
        guard let binding = store.binding(for: workspaceID) else { return L("未綁定（切到想用的桌面後按「在目前桌面使用」）") }
        return SpaceReader.label(for: binding.key, in: SpaceReader.snapshotForLabels())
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
                guard !ws.tabs.contains(where: { $0.rootPath == path }) else { continue }
                let tab = FolderTab(path: path)
                ws.tabs.append(tab)
                if ws.activeTabID == nil { ws.activeTabID = tab.id }
            }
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
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(selected ? AnyShapeStyle(Color.white) : AnyShapeStyle(.secondary))
                .frame(width: 30, height: 28)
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
    /// Language setting at this launch; switching back to it doesn't need a restart
    private static let launchLanguage = AppLanguage.current

    var body: some View {
        Form {
            // No header: the page title already says "General Settings"
            Section {
                Toggle(L("切到新桌面時，詢問要用哪個工作區"), isOn: Binding(
                    get: { store.state.askOnUnboundDesktop },
                    set: { value in store.update { $0.askOnUnboundDesktop = value } }))
                Toggle(L("登入時自動啟動"), isOn: Binding(
                    get: { loginEnabled },
                    set: { _ in
                        LoginItem.toggle()
                        loginEnabled = LoginItem.isEnabled
                    }))
                if LoginItem.needsApproval {
                    Text(L("請到「系統設定 › 一般 › 登入項目」允許 Perspace 在登入時啟動。"))
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Toggle(L("一直在 Dock 顯示"), isOn: Binding(
                    get: { dockAlways },
                    set: { value in
                        DockPreference.alwaysShow = value
                        dockAlways = value
                    }))
                Picker(L("語言"), selection: Binding(
                    get: { language },
                    set: { value in
                        language = value
                        // Read before set(): the static is initialized lazily, and reading it afterwards would capture the new language
                        let launch = Self.launchLanguage
                        if AppLanguage.set(value) { needsRelaunch = value != launch }
                    })) {
                    ForEach(AppLanguage.allCases) { Text($0.title).tag($0) }
                }
                if needsRelaunch {
                    HStack {
                        Text(L("重新啟動 Perspace 後才會換成新的語言。"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(L("立即重新啟動")) { AppLanguage.relaunch() }
                    }
                }
            } footer: {
                SectionNote(L("關閉「一直在 Dock 顯示」時，App 只在這個視窗開著時出現在 Dock。"))
            }

            Section(L("檔案瀏覽")) {
                Toggle(L("在檔案區右側顯示預覽欄"), isOn: Binding(
                    get: { previewPanel },
                    set: { value in
                        PreviewPanelPreference.isEnabled = value
                        previewPanel = value
                    }))
                    .help(L("選取檔案時顯示大縮圖和資訊。檔案區太窄時（例如分割畫面）會自動收起來。"))
                Picker(L("加入「其他資料夾」時"), selection: Binding(
                    get: { otherMode },
                    set: { FolderPicker.otherMode = $0; otherMode = $0 })) {
                    ForEach(FolderPicker.OtherMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }

            Section {
                ForEach(store.state.favoriteFolders, id: \.self) { path in
                    FavoriteRow(path: path, isDefault: store.state.defaultFolders.contains(path),
                                setDefault: { store.setDefault(path, $0) },
                                onRemove: { store.removeFavorite(path) })
                }
                .onMove { store.moveFavorites(from: $0, to: $1) }
                Button {
                    store.addFavorites(FolderPicker.chooseOther())
                } label: {
                    Label(L("加入常用資料夾…"), systemImage: "plus")
                }
            } header: {
                Text(L("常用資料夾"))
            } footer: {
                SectionNote(L("在工作區按「＋」或 ⌘T 加入資料夾時，會先列出這些資料夾。勾選「新工作區帶入」的會在建立新工作區時自動加入。可以拖曳調整順序。"))
            }

            Section(L("桌面")) {
                LabeledContent(L("設為「不需要工作區」的桌面")) {
                    HStack {
                        Text(L("%ld 個", store.state.ignoredSpaces.count)).foregroundStyle(.secondary)
                        Button(L("重設")) { store.update { $0.ignoredSpaces = [] } }
                            .disabled(store.state.ignoredSpaces.isEmpty)
                    }
                }
            }

            Section {
                LabeledContent(L("歡迎導覽")) {
                    Button(L("開啟")) { OnboardingController.shared.show() }
                }
                Toggle(L("開場動畫音效"), isOn: Binding(
                    get: { introSoundOn },
                    set: { IntroSound.isEnabled = $0; introSoundOn = $0 }))
            } header: {
                Text(L("歡迎導覽"))
            } footer: {
                SectionNote(L("開場動畫播放時按 Esc 或點一下就能略過。重看導覽時，這個桌面已有的工作區會直接拿來編輯，不會重複建立。"))
            }

            Section {
                LabeledContent(L("開場動畫")) {
                    Button(L("播放")) { IntroController.shared.play() }
                }
                LabeledContent(L("第一次啟動的完整流程")) {
                    Button(L("播放")) {
                        IntroController.shared.play(handoff: { OnboardingController.shared.show(startHidden: true) })
                    }
                }
                LabeledContent(L("用其他語言預覽開場動畫")) {
                    HStack(spacing: 6) {
                        ForEach(AppLanguage.allCases.filter { $0 != .system }) { language in
                            Button(language.title) { IntroController.shared.play(language: language) }
                        }
                    }
                    .controlSize(.small)
                }
                LabeledContent(L("目前位置")) {
                    Text(currentSpaceText).foregroundStyle(.secondary)
                }
                LabeledContent(L("設定檔")) {
                    Button(L("在 Finder 中顯示")) {
                        store.saveNow()
                        NSWorkspace.shared.activateFileViewerSelecting([store.fileURL])
                    }
                }
                LabeledContent(L("版本")) {
                    Text(appVersion).foregroundStyle(.secondary).textSelection(.enabled)
                }
                LabeledContent(L("結束 App")) {
                    Button(L("結束 Perspace")) { NSApp.terminate(nil) }
                }
            } header: {
                Text(L("進階"))
            } footer: {
                SectionNote(L("用其他語言預覽只影響這一次播放，不會改變 App 的語言。"))
            }
        }
        .formStyle(.grouped)
        .onAppear { loginEnabled = LoginItem.isEnabled }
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

/// Built-in hotkeys; explains why when registration fails
struct BuiltInShortcutLabel: View {
    let keys: String
    let failed: Bool

    var body: some View {
        HStack(spacing: 6) {
            if failed {
                Text(L("無法使用，可能和其他 App 衝突")).font(.caption).foregroundStyle(.orange)
            }
            ShortcutText(keys)
        }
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
    /// This page must update after hotkeys are changed in Settings
    @ObservedObject private var pickerShortcut = PickerShortcut.shared
    private var groups: [(String, [(String, String)])] { [
        (L("切換工作區的資料夾"), [
            ("⌃ ⇥　／　⇧ ⌘ ]", L("下一個資料夾")),
            ("⌃ ⇧ ⇥　／　⇧ ⌘ [", L("上一個資料夾")),
            ("⌥ ⌘ 1 … 9", L("直接切到第 1～9 個資料夾")),
            ("⌥ ⌘ ↑", L("回到資料夾的起點")),
            ("⌘ T", L("加入資料夾（先列出常用資料夾）")),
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
        Form {
            // Work from any app; the picker one can be changed by clicking it and pressing a new combination
            Section {
                LabeledContent(L("叫出／隱藏目前桌面的工作區")) { BuiltInShortcutLabel(keys: "⌥ Space", failed: BuiltInShortcuts.toggleFailed) }
                LabeledContent(L("打開這個管理視窗")) { BuiltInShortcutLabel(keys: "⇧ ⌥ Space", failed: BuiltInShortcuts.managerFailed) }
                LabeledContent(L("叫出「這個桌面要用哪個工作區？」")) { ShortcutRecorder() }
            } header: {
                Text(L("任何地方"))
            } footer: {
                SectionNote(L("選擇工作區時按「暫不需要」後，可以用上面的快捷鍵再叫出選擇視窗；點快捷鍵按鈕即可錄製新的組合。"))
            }
            ForEach(groups, id: \.0) { group in
                Section(group.0) {
                    ForEach(group.1, id: \.0) { key, desc in
                        LabeledContent(desc) { ShortcutText(key) }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// A favorite-folder row: icon, name, path, "include in new workspaces", remove
struct FavoriteRow: View {
    let path: String
    let isDefault: Bool
    let setDefault: (Bool) -> Void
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
                Text(exists ? (path as NSString).abbreviatingWithTildeInPath : L("找不到：%@", (path as NSString).abbreviatingWithTildeInPath))
                    .font(.caption)
                    .foregroundStyle(exists ? Color.secondary : Color.orange)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Toggle(L("新工作區帶入"), isOn: Binding(get: { isDefault }, set: setDefault))
                .toggleStyle(.checkbox)
                .font(.caption)
                .foregroundStyle(.secondary)
            Button(action: onRemove) {
                Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help(L("從常用資料夾移除（不會刪除資料夾本身）"))
        }
    }
}
