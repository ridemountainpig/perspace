import AppKit
import ApplicationServices
import SwiftUI

/// Lists this desktop's workspace folders beside any app's Open or Save dialog; clicking one takes the dialog there.
///
/// Off by default, because it needs the Accessibility permission. While on, it does nothing until the app in front reports
/// a new window or sheet, and only checks a dialog's position (5 times a second) while one is on screen.
final class FileDialogStrip: ObservableObject {
    static let shared = FileDialogStrip()

    private static let enabledKey = "fileDialogStrip"

    @Published private(set) var isEnabled = UserDefaults.standard.bool(forKey: enabledKey)
    /// Whether macOS lets us see and control other apps' dialogs
    @Published private(set) var isTrusted = AXIsProcessTrusted()
    /// The dialog the list is beside
    @Published private(set) var dialog: FileDialog?

    private let queue = DispatchQueue(label: "Perspace.fileDialogs", qos: .userInitiated)
    private var watchedPID: pid_t?
    private var observer: AXObserver?
    /// Changes whenever another app is watched, so late answers about the previous one are dropped
    private var generation = 0
    private var ticker: Timer?
    private var tickInFlight = false
    /// Checks in a row that didn't find the dialog: one can fail while a dialog is busy
    private var misses = 0
    private var trustTimer: Timer?
    private var observing = false
    private var panel: FileDialogStripPanel?
    private let model = FileDialogStripModel()

    private init() {
        model.onPick = { [weak self] path in self?.jump(to: path) }
    }

    // MARK: Turning it on

    /// Called at app launch
    func start() {
        guard isEnabled else { return }
        refresh()
    }

    func setEnabled(_ on: Bool) {
        guard on != isEnabled else { return }
        isEnabled = on
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        // Shows the system prompt that leads to the right page of System Settings (only the first time)
        if on { _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary) }
        refresh()
    }

    #if DEBUG
    /// Runs it without saving the setting (see DebugDialogTest)
    func startForTest() {
        isEnabled = true
        refresh()
    }

    var statusForTest: FileDialogStripModel.Status { model.status }
    var panelForTest: NSPanel? { panel }
    #endif

    static func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }

    private func refresh() {
        updateTrust()
        if isEnabled { observeApps() }
        if isEnabled, isTrusted {
            AXNode.limitWaiting()
            watch(NSWorkspace.shared.frontmostApplication)
        } else {
            stopWatching()
        }
        waitForTrustIfNeeded()
    }

    private func updateTrust() {
        let trusted = AXIsProcessTrusted()
        if trusted != isTrusted { isTrusted = trusted }
    }

    /// macOS doesn't tell apps when the permission is given: look every 2 seconds, for the 5 minutes after it was asked for.
    /// (After that it's noticed at the next switch between apps.)
    private func waitForTrustIfNeeded() {
        trustTimer?.invalidate()
        trustTimer = nil
        guard isEnabled, !isTrusted else { return }
        let end = Date().addingTimeInterval(300)
        trustTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
            if AXIsProcessTrusted() { self?.refresh() } else if Date() > end { timer.invalidate() }
        }
    }

    // MARK: Watching the app in front

    private func observeApps() {
        guard !observing else { return }
        observing = true
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(appActivated(_:)), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        center.addObserver(self, selector: #selector(spaceChanged), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    }

    @objc private func appActivated(_ note: Notification) {
        guard isEnabled else { return }
        updateTrust()
        guard isTrusted else { stopWatching(); return }
        trustTimer?.invalidate()
        watch(note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
    }

    @objc private func spaceChanged() {
        guard watchedPID != nil else { return }
        check()
    }

    private func watch(_ app: NSRunningApplication?) {
        // Our own dialogs already start in the right folder
        guard let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { stopWatching(); return }
        let pid = app.processIdentifier
        if pid == watchedPID, observer != nil { check(); return }
        stopWatching()
        watchedPID = pid
        attach(to: pid, attempt: 0)
        check()
    }

    private func stopWatching() {
        generation += 1
        if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode) }
        observer = nil
        watchedPID = nil
        hide()
    }

    /// Asks the app to report new windows and sheets. An app that is still launching can't answer yet, so it's tried a few times.
    private func attach(to pid: pid_t, attempt: Int) {
        let generation = generation
        queue.async { [weak self] in
            let made = Self.makeObserver(pid)
            DispatchQueue.main.async {
                guard let self, generation == self.generation else { return }
                if let made {
                    self.observer = made
                    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(made), .defaultMode)
                    self.check()
                } else if attempt < 4 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5 * Double(attempt + 1)) { [weak self] in
                        guard let self, generation == self.generation else { return }
                        self.attach(to: pid, attempt: attempt + 1)
                    }
                }
            }
        }
    }

    private static func makeObserver(_ pid: pid_t) -> AXObserver? {
        var observer: AXObserver?
        // The callback comes on the main thread, where the observer's source is scheduled
        guard AXObserverCreate(pid, { _, _, _, _ in FileDialogStrip.shared.check() }, &observer) == .success, let observer else { return nil }
        let app = AXUIElementCreateApplication(pid)
        var added = false
        for name in [kAXFocusedWindowChangedNotification, kAXWindowCreatedNotification, kAXSheetCreatedNotification] {
            if AXObserverAddNotification(observer, app, name as CFString, nil) == .success { added = true }
        }
        return added ? observer : nil
    }

    /// Looks for a dialog now, and twice more: a dialog that was just created may not have its identifier or size yet
    private func check() {
        let generation = generation
        for delay in [0, 0.15, 0.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, generation == self.generation else { return }
                self.look()
            }
        }
    }

    private func look(then done: (() -> Void)? = nil) {
        guard let pid = watchedPID else { done?(); return }
        let generation = generation
        queue.async { [weak self] in
            let found = FileDialog.focused(in: pid)
            DispatchQueue.main.async {
                done?()
                guard let self, generation == self.generation else { return }
                self.found(found)
            }
        }
    }

    private func found(_ found: FileDialog?) {
        guard let found else {
            misses += 1
            if misses >= 2 { hide() }
            return
        }
        misses = 0
        guard found != dialog else { return }
        let isNew = found.node != dialog?.node
        dialog = found
        show(beside: found, isNew: isNew)
    }

    // MARK: The list

    private func show(beside dialog: FileDialog, isNew: Bool) {
        if isNew { model.load() }
        let panel = self.panel ?? FileDialogStripPanel(model: model)
        self.panel = panel
        place(panel, beside: dialog)
        if isNew { panel.orderFrontRegardless() }
        guard ticker == nil else { return }
        let ticker = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            guard let self, !self.tickInFlight else { return }
            self.tickInFlight = true
            self.look { [weak self] in self?.tickInFlight = false }
        }
        // Also while the list's own menu is open
        RunLoop.main.add(ticker, forMode: .common)
        self.ticker = ticker
    }

    private func place(_ panel: NSPanel, beside dialog: FileDialog) {
        guard let primary = NSScreen.screens.first else { return }
        let frame = FileDialogStripLayout.flipped(dialog.frame, primaryHeight: primary.frame.height)
        let screen = NSScreen.screens.max { a, b in
            FileDialogStripLayout.overlap(a.frame, frame) < FileDialogStripLayout.overlap(b.frame, frame)
        } ?? primary
        panel.setFrame(FileDialogStripLayout.frame(beside: frame, rows: model.entries.count, in: screen.visibleFrame), display: true)
    }

    private func hide() {
        ticker?.invalidate()
        ticker = nil
        misses = 0
        if dialog != nil { dialog = nil }
        panel?.orderOut(nil)
    }

    /// Another workspace was picked in the list: it may have a different number of folders
    func resize() {
        if let panel, let dialog { place(panel, beside: dialog) }
    }

    // MARK: Going to a folder

    func jump(to path: String, completion: ((FileDialogJump.Outcome) -> Void)? = nil) {
        guard let dialog, !model.isJumping else { return }
        guard let gKey = KeyCombo.keyCode(for: "G") else { model.status = .failed(path); return }
        model.status = .jumping(path)
        let generation = generation
        queue.async { [weak self] in
            // The folder may be gone or on a disk that's no longer connected: Go to Folder would only beep
            let outcome = FolderPicker.exists(path)
                ? FileDialogJump.run(to: path, with: AXFileDialogDriver(dialog: dialog, gKey: CGKeyCode(gKey))) : .unavailable
            if outcome != .arrived { NSLog("Perspace: a file dialog didn't go to the chosen folder (\(outcome))") }
            DispatchQueue.main.async {
                completion?(outcome)
                guard let self else { return }
                // Beside another dialog by now: this result isn't about it
                let same = generation == self.generation && self.dialog?.node == dialog.node
                self.model.status = !same ? .idle : outcome == .arrived ? .arrived(path) : .failed(path)
            }
        }
    }
}

// MARK: - Contents

struct FileDialogFolder: Equatable, Identifiable {
    var name: String
    var path: String
    var symbol: String?
    /// The folder the workspace is showing right now
    var isCurrent = false
    var id: String { path }

    /// The workspace's own folders first, then the favorites, each folder once. A folder that is named after where it starts is
    /// listed at its start; the others are listed where they are now. The folder open in the workspace is always
    /// listed, on top, since that's the likeliest one to want.
    static func list(for workspace: Workspace?, favorites: [String], favoriteSymbols: [String: String] = [:]) -> [FileDialogFolder] {
        var result: [FileDialogFolder] = []
        func add(_ folder: FileDialogFolder) {
            if !result.contains(where: { $0.path == folder.path }) { result.append(folder) }
        }
        func home(of tab: FolderTab) -> FileDialogFolder {
            FileDialogFolder(name: tab.title, path: tab.anchored ? tab.rootPath : tab.currentPath,
                             symbol: tab.pinned ? FolderSymbol.symbol(for: tab.rootPath, custom: favoriteSymbols) : tab.symbol)
        }
        if let active = workspace?.tabs.first(where: { $0.id == workspace?.activeTabID }) {
            var folder = home(of: active)
            if folder.path != active.currentPath {
                let name = (active.currentPath as NSString).lastPathComponent
                folder = FileDialogFolder(name: name, path: active.currentPath)
            }
            folder.isCurrent = true
            add(folder)
        }
        workspace?.ownTabs.forEach { add(home(of: $0)) }
        for path in favorites {
            add(FileDialogFolder(name: (path as NSString).lastPathComponent, path: path,
                                 symbol: FolderSymbol.symbol(for: path, custom: favoriteSymbols)))
        }
        return result
    }
}

final class FileDialogStripModel: ObservableObject {
    enum Status: Equatable {
        case idle, jumping(String), arrived(String), failed(String)
    }

    @Published private(set) var workspaceID: UUID?
    @Published private(set) var entries: [FileDialogFolder] = []
    @Published var status = Status.idle
    var onPick: (String) -> Void = { _ in }

    var isJumping: Bool { if case .jumping = status { return true } else { return false } }

    /// This desktop's workspace. A full-screen app or a desktop without one shows the favorites, and a workspace can be picked in the list.
    func load() {
        let store = Store.shared
        let snapshot = SpaceReader.snapshot()
        let binding = snapshot.flatMap { snap in
            snap.current.isFullscreen ? nil : store.resolveBinding(for: snap.current, in: snap, refresh: false)
        }
        load(binding?.workspaceID, view: binding?.viewID)
    }

    func load(_ id: UUID?, view: UUID? = nil) {
        let state = Store.shared.state
        workspaceID = id
        entries = FileDialogFolder.list(for: id.flatMap { state.workspace($0, view: view) },
                                        favorites: state.favoriteFolders, favoriteSymbols: state.favoriteSymbols)
        status = .idle
    }
}

// MARK: - Layout

enum FileDialogStripLayout {
    static let width: CGFloat = 220
    static let headerHeight: CGFloat = 38
    static let rowHeight: CGFloat = 28
    static let padding: CGFloat = 8
    static let maxHeight: CGFloat = 460
    private static let gap: CGFloat = 10

    /// From coordinates measured down from the top left of the primary display (Accessibility) to AppKit's, measured up from its bottom left
    static func flipped(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    static func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let i = a.intersection(b)
        return i.isNull ? 0 : i.width * i.height
    }

    /// Right of the dialog with the tops lined up; left of it when there's no room; over the edge of the screen's right side when
    /// the dialog fills the screen. Always fully on screen.
    static func frame(beside dialog: CGRect, rows: Int, in visible: CGRect) -> CGRect {
        let height = min(headerHeight + CGFloat(max(1, rows)) * rowHeight + padding, maxHeight, visible.height)
        var x = dialog.maxX + gap
        if x + width > visible.maxX {
            let left = dialog.minX - gap - width
            x = left >= visible.minX ? left : visible.maxX - width
        }
        x = max(x, visible.minX)
        let y = min(max(dialog.maxY - height, visible.minY), visible.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

// MARK: - Views

/// Never takes the keyboard: the dialog has to keep it, both for the user and for Go to Folder
final class FileDialogStripPanel: NSPanel {
    init(model: FileDialogStripModel) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: FileDialogStripLayout.width, height: 200),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        // Above dialogs (modalPanel), below menus
        level = NSWindow.Level(rawValue: NSWindow.Level.modalPanel.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        // We're never the active app here, and ⌘H on Perspace isn't about this
        hidesOnDeactivate = false
        canHide = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        animationBehavior = .none
        contentView = FirstClickHostingView(rootView: FileDialogStripView(model: model))
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The window never has the keyboard, so every click is a "first" click, which SwiftUI would otherwise ignore
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct FileDialogStripView: View {
    @ObservedObject var model: FileDialogStripModel
    @ObservedObject private var store = Store.shared

    var body: some View {
        VStack(spacing: 0) {
            header.frame(height: FileDialogStripLayout.headerHeight)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(model.entries) { FolderRow(folder: $0, model: model) }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, FileDialogStripLayout.padding)
            }
        }
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
    }

    @ViewBuilder private var header: some View {
        if case .failed = model.status {
            Label(L("Couldn't go to that folder"), systemImage: "exclamationmark.triangle")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            let workspace = model.workspaceID.flatMap { store.workspace($0) }
            let theme = model.workspaceID.map { WorkspaceTheme.of(id: $0) }
            Menu {
                ForEach(store.state.workspaces) { ws in
                    Button(ws.name) {
                        model.load(ws.id)
                        FileDialogStrip.shared.resize()
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: theme?.symbol ?? "star.fill").foregroundStyle(theme?.color ?? .secondary)
                    Text(workspace?.name ?? L("Favorite Folders")).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                }
            }
            .menuStyle(.borderlessButton)
            .disabled(store.state.workspaces.isEmpty || model.isJumping)
            .padding(.horizontal, 12)
        }
    }

    private struct FolderRow: View {
        let folder: FileDialogFolder
        @ObservedObject var model: FileDialogStripModel
        @ObservedObject private var places = PlacesMonitor.shared
        @State private var hovering = false

        var body: some View {
            let exists = places.folderExists(folder.path)
            Button { model.onPick(folder.path) } label: {
                HStack(spacing: 7) {
                    icon.frame(width: 18, height: 18)
                    Text(folder.name).font(.system(size: 12.5, weight: folder.isCurrent ? .medium : .regular))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    if model.status == .jumping(folder.path) {
                        ProgressView().controlSize(.mini)
                    } else if model.status == .arrived(folder.path) {
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 6)
                .frame(height: FileDialogStripLayout.rowHeight)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(hovering ? 0.09 : 0)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!exists || model.isJumping)
            .opacity(exists ? 1 : 0.4)
            .onHover { hovering = $0 }
            .help((folder.path as NSString).abbreviatingWithTildeInPath)
        }

        @ViewBuilder private var icon: some View {
            if let symbol = folder.symbol {
                Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(.secondary)
            } else {
                Image(nsImage: IconCache.icon(for: URL(fileURLWithPath: folder.path))).resizable()
            }
        }
    }
}
