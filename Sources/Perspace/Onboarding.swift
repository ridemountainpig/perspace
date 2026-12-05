import AppKit
import SwiftUI

/// Onboarding: shown on first launch, walks the user through creating their first workspace. Can be replayed later from the menu bar or "輔助說明" (Help).
enum Onboarding {
    /// Bump this when the onboarding content changes substantially; people who saw the old version will see it again
    static let currentVersion = 1

    private static var env: [String: String] { ProcessInfo.processInfo.environment }
    /// For development: SF_ONBOARDING=1 runs onboarding on every launch
    static var forced: Bool { env["SF_ONBOARDING"] == "1" }
    /// For development: SF_ONBOARDING_SNAPSHOT=<folder> steps through every page taking screenshots, then quits (use with SF_STATE_DIR)
    static var snapshotDir: String? { env["SF_ONBOARDING_SNAPSHOT"] }

    static var shouldShowOnLaunch: Bool {
        forced || snapshotDir != nil || resumeAfterRelaunch
            || (Store.shared.state.onboardingVersion ?? 0) < currentVersion
    }

    private static let resumeKey = "onboarding.resumeAfterRelaunch"

    /// Relaunched after switching language during onboarding: go straight back to onboarding this launch, without replaying the intro animation
    static var resumeAfterRelaunch: Bool {
        get { UserDefaults.standard.bool(forKey: resumeKey) }
        set { UserDefaults.standard.set(newValue, forKey: resumeKey) }
    }

    /// A different language was picked in onboarding: remember to return to onboarding, then relaunch the app so the new language takes effect
    static func switchLanguage(to language: AppLanguage) {
        guard AppLanguage.set(language) else { return }
        resumeAfterRelaunch = true
        OnboardingController.shared.prepareForRelaunch()
        AppLanguage.relaunch()
    }
}

// MARK: - Data

final class OnboardingModel: ObservableObject {
    enum Step: Int, CaseIterable {
        case welcome, concept, setup, shortcuts
    }

    struct Suggestion {
        let name: String
        let symbol: String
    }

    static var suggestions: [Suggestion] {
        [
            Suggestion(name: L("工作"), symbol: "briefcase.fill"),
            Suggestion(name: L("學習"), symbol: "graduationcap.fill"),
            Suggestion(name: L("個人"), symbol: "house.fill"),
            Suggestion(name: L("開發"), symbol: "chevron.left.forwardslash.chevron.right"),
            Suggestion(name: L("設計"), symbol: "paintbrush.fill"),
        ]
    }

    /// How a desktop should be set up
    enum Mode: Equatable {
        /// Ask again when switching to it
        case later
        /// Create a new workspace
        case create
        /// Use an existing workspace
        case existing(UUID)
    }

    /// Draft of a new workspace: name, color, icon, folders
    struct Draft: Equatable {
        var name: String
        var colorHex: String
        var symbol: String
        var folders: [String]
    }

    /// The plan for one desktop. Every desktop has the same settings, and the editor always edits the currently selected desktop.
    struct DesktopPlan: Identifiable {
        /// The desktop's ID; when desktops can't be identified there is only one, with ID 0
        let id: UInt64
        let space: SpaceInfo?
        let label: String
        /// Which desktop this is (for displaying "桌面 N" / "Desktop N")
        let index: Int
        let isCurrent: Bool
        /// The workspace bound to this desktop when onboarding started
        let boundID: UUID?
        var mode: Mode
        /// Content being edited (a draft when creating, or the workspace's current state when using an existing one)
        var draft: Draft
        /// The new-workspace draft from before switching to "use existing"; restored when switching back
        var savedDraft: Draft
        /// The workspace onboarding created for it; reused when paging back and forth, deleted when the plan changes to something else
        var createdID: UUID?

        var hasWorkspace: Bool { mode != .later }
    }

    @Published var step: Step = .welcome
    /// Page-change direction, used to decide which side the transition slides in from
    @Published var forward = true

    @Published var plans: [DesktopPlan]
    /// The desktop currently being edited
    @Published var selectedID: UInt64
    @Published var askOnUnbound: Bool

    @Published var hotKeyTried = false
    @Published var loginEnabled = LoginItem.isEnabled

    let snapshot: SpaceSnapshot?
    /// Where workspaces and bindings are saved (injectable so tests don't touch the real settings)
    let store: Store
    /// Name of the current desktop, e.g. "桌面 1" (Desktop 1)
    let currentLabel: String
    /// The workspace last used on the current desktop (opened here when onboarding ends)
    private(set) var workspaceID: UUID?

    init(store: Store = .shared, snapshot: SpaceSnapshot? = SpaceReader.snapshot()) {
        self.store = store
        self.snapshot = snapshot
        currentLabel = snapshot.map { SpaceReader.label(for: $0.current.key, in: $0) } ?? ""
        askOnUnbound = store.state.askOnUnboundDesktop

        let presets = WorkspaceTheme.presets.map(\.hex)
        let firstHex = WorkspaceTheme.suggestedHex(for: store.state.workspaces)
        let start = presets.firstIndex { $0.caseInsensitiveCompare(firstHex) == .orderedSame } ?? 0
        let defaultFolders = store.state.defaultFolders.filter(FolderPicker.exists)

        func newDraft(_ n: Int) -> Draft {
            let s = Self.suggestions[n % Self.suggestions.count]
            return Draft(name: s.name, colorHex: presets[(start + n) % presets.count], symbol: s.symbol, folders: defaultFolders)
        }

        var result: [DesktopPlan] = []
        if let snapshot {
            // The current desktop gets the first suggestion; the other desktops take the following ones in order
            var n = 1
            for space in snapshot.spaces where !space.isFullscreen {
                let isCurrent = space.id == snapshot.current.id
                let bound = store.resolveWorkspace(for: space, in: snapshot, refresh: false)
                let fresh = newDraft(isCurrent ? 0 : n)
                if !isCurrent { n += 1 }
                let mode: Mode = bound.map { .existing($0) } ?? (isCurrent ? .create : .later)
                result.append(DesktopPlan(
                    id: space.id, space: space, label: SpaceReader.label(for: space.key, in: snapshot),
                    index: space.key.index, isCurrent: isCurrent, boundID: bound, mode: mode,
                    draft: bound.flatMap { Self.draft(of: $0, in: store) } ?? fresh, savedDraft: fresh, createdID: nil))
            }
        }
        if !result.contains(where: \.isCurrent) {
            // Desktops can't be identified (or we're inside a full-screen app): set up just one workspace, not bound to a desktop
            let fresh = newDraft(0)
            result.insert(DesktopPlan(id: 0, space: nil, label: currentLabel, index: 1, isCurrent: true, boundID: nil,
                                      mode: .create, draft: fresh, savedDraft: fresh, createdID: nil), at: 0)
        }
        plans = result
        selectedID = result.first(where: \.isCurrent)?.id ?? 0
    }

    /// The existing workspace's current state
    private static func draft(of id: UUID, in store: Store) -> Draft? {
        guard let index = store.state.workspaces.firstIndex(where: { $0.id == id }) else { return nil }
        let ws = store.state.workspaces[index]
        let theme = WorkspaceTheme.of(ws, index: index)
        return Draft(name: ws.name, colorHex: theme.hex, symbol: theme.symbol, folders: ws.tabs.map(\.rootPath))
    }

    // MARK: Selected desktop

    var selectedIndex: Int { plans.firstIndex { $0.id == selectedID } ?? 0 }
    var selected: DesktopPlan { plans[selectedIndex] }

    func select(_ id: UInt64) {
        guard plans.contains(where: { $0.id == id }) else { return }
        selectedID = id
    }

    /// Fields used by the editor: all of them belong to the currently selected desktop
    var name: String {
        get { selected.draft.name }
        set { plans[selectedIndex].draft.name = newValue }
    }
    var colorHex: String {
        get { selected.draft.colorHex }
        set { plans[selectedIndex].draft.colorHex = newValue }
    }
    var symbol: String {
        get { selected.draft.symbol }
        set { plans[selectedIndex].draft.symbol = newValue }
    }
    var folders: [String] {
        get { selected.draft.folders }
        set { plans[selectedIndex].draft.folders = newValue }
    }

    /// Workspaces available for "use existing": ones that already exist and aren't taken by another desktop
    var availableWorkspaces: [Workspace] {
        let taken = Set(plans.filter { $0.id != selectedID }.compactMap { plan -> UUID? in
            if case .existing(let id) = plan.mode { return id }
            return nil
        })
        let created = Set(plans.compactMap(\.createdID))
        return store.state.workspaces.filter { !taken.contains($0.id) && !created.contains($0.id) }
    }

    /// Change the plan for the selected desktop
    func setMode(_ mode: Mode) {
        var plan = selected
        guard plan.mode != mode, !(plan.isCurrent && mode == .later) else { return }
        // Stash the draft when leaving "create new" and restore it when coming back
        if plan.mode == .create { plan.savedDraft = plan.draft }
        switch mode {
        case .later: break
        case .create: plan.draft = plan.savedDraft
        case .existing(let id): if let d = Self.draft(of: id, in: store) { plan.draft = d }
        }
        plan.mode = mode
        plans[selectedIndex] = plan
    }

    // MARK: Paging

    var isLastStep: Bool { step == Step.allCases.last }

    /// Every desktop with a workspace needs a name, and the current desktop must have a workspace
    var canContinue: Bool {
        guard step == .setup else { return true }
        return plans.allSatisfy { plan in
            (plan.isCurrent ? plan.hasWorkspace : true)
                && (!plan.hasWorkspace || !plan.draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    /// Go to the next step, saving this step's settings on the way out. Returns true when onboarding is finished.
    @discardableResult
    func advance() -> Bool {
        guard canContinue else { return false }
        switch step {
        case .setup: commitPlans()
        case .shortcuts:
            let ask = askOnUnbound
            store.update { $0.askOnUnboundDesktop = ask }
            return true
        default: break
        }
        forward = true
        if let next = Step(rawValue: step.rawValue + 1) { step = next }
        return false
    }

    func back() {
        guard let previous = Step(rawValue: step.rawValue - 1) else { return }
        forward = false
        step = previous
    }

    // MARK: Editing

    func apply(_ suggestion: Suggestion) {
        name = suggestion.name
        symbol = suggestion.symbol
    }

    func addFolders(_ urls: [URL]) {
        var list = folders
        for url in urls {
            let path = url.standardizedFileURL.path
            if FolderPicker.exists(path), !list.contains(path) { list.append(path) }
        }
        folders = list
    }

    func removeFolder(_ path: String) {
        folders.removeAll { $0 == path }
    }

    /// Frequently used folders not yet added, offered as one-click suggestions
    var folderSuggestions: [String] {
        store.state.favoriteFolders.filter { !folders.contains($0) && PlacesMonitor.shared.folderExists($0) }
    }

    // MARK: Saving

    /// Create, update, or delete workspaces according to each desktop's plan, and bind them to desktops. Safe to run repeatedly while paging back and forth.
    private func commitPlans() {
        for i in plans.indices {
            var plan = plans[i]
            let d = plan.draft
            let trimmed = d.name.trimmingCharacters(in: .whitespacesAndNewlines)
            var target: UUID?
            switch plan.mode {
            case .later:
                if let id = plan.createdID { store.deleteWorkspace(id); plan.createdID = nil }
                // The workspace originally bound to this desktop was switched to "ask later": unbind it (the workspace itself is kept)
                if let bound = plan.boundID, let space = plan.space, let snapshot,
                   store.resolveWorkspace(for: space, in: snapshot, refresh: false) == bound {
                    store.unbind(bound)
                }
            case .create:
                if let id = plan.createdID, store.workspace(id) != nil {
                    target = id
                } else {
                    let ws = store.addWorkspace(named: trimmed, colorHex: d.colorHex)
                    plan.createdID = ws.id
                    target = ws.id
                }
            case .existing(let id):
                if let created = plan.createdID { store.deleteWorkspace(created); plan.createdID = nil }
                target = store.workspace(id) != nil ? id : nil
            }
            if let target {
                let unique = store.uniqueName(trimmed, excluding: target)
                store.updateWorkspace(target) { ws in
                    ws.name = unique
                    ws.colorHex = d.colorHex
                    ws.symbol = d.symbol
                    Self.setTabs(d.folders, on: &ws)
                }
                if let space = plan.space, let snapshot { store.bind(target, to: space, in: snapshot) }
            }
            if plan.isCurrent { workspaceID = target }
            plans[i] = plan
        }
    }

    /// Reorder tabs to match the chosen folders; existing tabs keep their browsing state
    private static func setTabs(_ paths: [String], on ws: inout Workspace) {
        let old = ws.tabs
        ws.tabs = paths.map { path in old.first { $0.rootPath == path } ?? FolderTab(path: path) }
        let ids = Set(ws.tabs.map(\.id))
        if ws.activeTabID.map({ !ids.contains($0) }) ?? true { ws.activeTabID = ws.tabs.first?.id }
        if let split = ws.splitTabID, !ids.contains(split) || split == ws.activeTabID { ws.splitTabID = nil }
    }

    // MARK: Last step: shortcut

    /// ⌥ Space pressed during onboarding
    func hotKeyPressed() {
        guard step == .shortcuts, !hotKeyTried else { return }
        hotKeyTried = true
        NSSound(named: "Glass")?.play()
    }

    var canUseLoginItem: Bool { Bundle.main.bundlePath.hasPrefix("/Applications/") }

    func toggleLoginItem() {
        LoginItem.toggle()
        loginEnabled = LoginItem.isEnabled
    }
}

// MARK: - Window

final class OnboardingController: NSObject, NSWindowDelegate {
    static let shared = OnboardingController()

    private var window: NSWindow?
    private var model: OnboardingModel?
    private var finishing = false

    var isShowing: Bool { window != nil }

    /// Call before relaunching: closing the window then shouldn't count as finishing onboarding
    func prepareForRelaunch() {
        finishing = true
    }

    /// startHidden: used for the intro animation hand-off; the window is placed at opacity 0 and the animation fades it in
    @discardableResult
    func show(startHidden: Bool = false) -> NSWindow? {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return window
        }
        let model = OnboardingModel()
        self.model = model
        finishing = false

        let coordinator = WindowCoordinator.shared
        coordinator.isPaused = true
        coordinator.onHotKeyWhilePaused = { [weak self, weak model] in
            model?.hotKeyPressed()
            self?.window?.orderFrontRegardless()
        }

        let view = OnboardingView(
            model: model,
            onFinish: { [weak self] in self?.finish(openWorkspace: true) },
            onSkip: { [weak self] in self?.finish(openWorkspace: true) })

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: OnboardingView.size.width, height: OnboardingView.size.height),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = L("歡迎使用 Perspace")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(kind)?.isHidden = true
        }
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.managed, .participatesInCycle]
        let host = NSHostingController(rootView: view)
        host.sizingOptions = []
        window.contentViewController = host
        window.setContentSize(OnboardingView.size)
        window.center()
        window.delegate = self
        self.window = window

        if NSApp.isHidden { NSApp.unhide(nil) }
        if startHidden { window.alphaValue = 0 }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        if let dir = Onboarding.snapshotDir { runSnapshots(into: URL(fileURLWithPath: dir), model: model, window: window) }
        return window
    }

    /// End onboarding (finished, skipped, or window closed): remember it was seen, resume auto-opening workspaces, and open the newly created workspace on this desktop
    private func finish(openWorkspace: Bool) {
        guard !finishing else { return }
        finishing = true
        let wid = model?.workspaceID
        Store.shared.update { $0.onboardingVersion = Onboarding.currentVersion }
        window?.close()
        window = nil
        model = nil

        let coordinator = WindowCoordinator.shared
        coordinator.onHotKeyWhilePaused = nil
        coordinator.isPaused = false
        if openWorkspace, let wid, Store.shared.workspace(wid) != nil {
            coordinator.useWorkspaceHere(wid)
        }
    }

    func windowWillClose(_ notification: Notification) {
        // ⌘W or otherwise closing the window counts as skipping
        if !finishing { DispatchQueue.main.async { self.finish(openWorkspace: true) } }
    }

    // MARK: Development screenshots

    private func runSnapshots(into out: URL, model: OnboardingModel, window: NSWindow) {
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        if ProcessInfo.processInfo.environment["SF_DARK"] != nil { NSApp.appearance = NSAppearance(named: .darkAqua) }
        func shoot(_ name: String) { DebugSnapshot.capture(window, to: out.appendingPathComponent(name)) }
        let steps: [(TimeInterval, () -> Void)] = [
            (1.5, { shoot("1-welcome.png") }),
            (1.0, { model.advance() }),
            (1.2, { shoot("2-concept.png") }),
            (2.4, { shoot("2-concept-b.png") }),
            (1.0, { model.advance() }),
            (1.2, { shoot("3-setup.png") }),
            (0.2, {
                model.apply(OnboardingModel.suggestions[3])
                model.colorHex = WorkspaceTheme.presets[2].hex
                model.addFolders([URL(fileURLWithPath: NSHomeDirectory() + "/Desktop")])
            }),
            (1.2, { shoot("3-setup-edited.png") }),
            // Select another desktop and create a workspace for it
            (0.2, { if let other = model.plans.first(where: { !$0.isCurrent }) { model.select(other.id); model.setMode(.create) } }),
            (1.2, { shoot("3-setup-other.png") }),
            (0.2, { if let other = model.plans.last(where: { !$0.isCurrent && $0.id != model.selectedID }) { model.select(other.id) } }),
            (1.2, { shoot("3-setup-later.png") }),
            (1.0, { model.advance() }),
            (1.2, { shoot("4-shortcuts.png") }),
            (0.2, { model.hotKeyPressed() }),
            (1.0, { shoot("4-shortcuts-tried.png") }),
            (1.0, { if model.advance() { self.finish(openWorkspace: false) } }),
            (1.0, { Store.shared.saveNow(); NSApp.terminate(nil) }),
        ]
        var delay: TimeInterval = 0
        for (wait, action) in steps {
            delay += wait
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: action)
        }
    }
}
