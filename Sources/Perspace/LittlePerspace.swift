import AppKit
import Combine
import SwiftUI

/// Little Perspace: a small floating window for a quick look at a folder, called up from any app with a global hotkey
/// (like Little Arc). It belongs to no workspace: what it browses is never saved in one, and closing it frees everything.
/// The file area is the workspace window's own, so files preview, drag, rename and undo the same way.
final class LittlePerspaceController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    /// The open window, if any
    private(set) static var current: LittlePerspaceController?

    let model: BrowserModel
    let content: FileContentViewController
    private let chrome: ChromeState
    private weak var shelfView: ShelfView?
    private var titleSubscription: AnyCancellable?
    /// The app was in the background when the window opened: closing it gives the keyboard back to the app that had it
    private let appWasActive = NSApp.isActive

    // MARK: - Opening and closing

    /// Hotkey: opens the window, brings it to this desktop when it's elsewhere or behind, or closes it when it has the keyboard
    static func toggle() {
        guard !WindowCoordinator.shared.isPaused else { return } // Welcome tour in progress
        if let current, let window = current.window, window.isKeyWindow, window.isOnActiveSpace,
           (window as? LittlePerspacePanel)?.lostKeyboard != true {
            window.performClose(nil)
        } else {
            show()
        }
    }

    static func show() {
        guard !WindowCoordinator.shared.isPaused else { return }
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        let snapshot = SpaceReader.snapshot()
        let controller = current ?? LittlePerspaceController(startingAt: startFolder)
        guard let window = controller.window else { return }
        if current == nil || !WindowCoordinator.isOnCurrentSpace(window, snapshot) {
            let screen = snapshot.flatMap { SpaceReader.screen(forDisplayUUID: $0.current.key.displayUUID) } ?? NSScreen.main
            if let visible = screen?.visibleFrame { window.setFrame(centeredFrame(size: window.frame.size, in: visible), display: false) }
        }
        current = controller
        // A non-activating panel takes the keyboard without activating the app, which would raise the workspace windows too
        window.orderFrontRegardless()
        window.makeKey()
        (window as? LittlePerspacePanel)?.reclaimKeyboard()
        controller.content.focusFileView()
    }

    /// Centered, a little above the middle, and never larger than the screen
    static func centeredFrame(size: NSSize, in visible: NSRect) -> NSRect {
        let size = NSSize(width: min(size.width, visible.width), height: min(size.height, visible.height))
        let y = min(visible.midY - size.height / 2 + 60, visible.maxY - size.height)
        return NSRect(x: visible.midX - size.width / 2, y: y, width: size.width, height: size.height)
    }

    // MARK: - What it browses

    /// A fixed id: the view mode and sort order are remembered under it
    static let workspaceID = UUID(uuidString: "11771E00-0000-4000-8000-000000000001")!
    private static let folderKey = "littlePerspace.folder"
    private static let sizeKey = "littlePerspace.size"

    /// The folder it was closed at; Downloads the first time
    private static var startFolder: String {
        UserDefaults.standard.string(forKey: folderKey) ?? BrowserModel.newTabURL.path
    }

    /// A workspace of its own, in memory only. Its root is the home folder, which is where the model goes
    /// when the folder is gone (e.g. on an ejected disk).
    static func makeModel(startingAt path: String) -> BrowserModel {
        var tab = FolderTab(path: NSHomeDirectory())
        tab.currentPath = path
        var workspace = Workspace(name: "Little Perspace")
        workspace.id = workspaceID
        workspace.tabs = [tab]
        workspace.activeTabID = tab.id
        var state = AppState()
        state.workspaces = [workspace]
        return BrowserModel(workspaceID: workspaceID, store: Store(unsaved: state))
    }

    // MARK: - Window

    init(startingAt path: String) {
        model = Self.makeModel(startingAt: path)
        // Neutral, unlike any workspace's window
        let theme = WorkspaceTheme(hex: "#8A8F98", strength: WorkspaceTheme.defaultStrength, symbol: WorkspaceTheme.defaultSymbol)
        chrome = ChromeState(theme: theme)
        content = FileContentViewController(model: model, chrome: chrome)
        let window = LittlePerspacePanel(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 440),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered, defer: false)
        super.init(window: window)

        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        // The header has its own close button; minimizing or zooming a quick look makes no sense
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(kind)?.isHidden = true
        }
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isFloatingPanel = true // Stays above the app you drag files to
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.delegate = self

        chrome.little = LittlePerspaceActions(
            close: { [weak self] in self?.window?.performClose(nil) },
            goToFolder: { [weak self] in self?.content.beginPathEditing() },
            addToWorkspace: { [weak self] in self?.addToWorkspaceHere($0) })
        chrome.showActionMenu = { [weak self] in self?.showActionMenu() }
        chrome.focusFiles = { [weak self] in self?.content.focusFileView() }
        chrome.airDrop = { [weak self] in self?.content.airDropSelection() }
        chrome.share = { [weak self] in self?.content.shareSelection(from: $0) }

        let split = NSSplitViewController()
        split.addSplitViewItem(NSSplitViewItem(viewController: content))
        let frame = WorkspaceFrameViewController(split: split)
        window.contentViewController = frame
        frame.tintView.color = theme.frameTint
        frame.shelfView.tint = NSColor(name: nil) { _ in NSColor.controlAccentColor.readableBehindWhite }
        frame.shelfView.keepsKeyboard = true
        frame.shelfView.target = { [weak self] in self?.model }
        frame.shelfView.returnFocus = { [weak self] in self?.content.focusFileView() }
        frame.shelfPane = { [weak self] in self?.content }
        shelfView = frame.shelfView
        chrome.fileDragOver = { [weak self] in self?.shelfView?.fileDragOver() }
        window.minSize = NSSize(width: 480, height: 280)
        let saved = UserDefaults.standard.string(forKey: Self.sizeKey).map(NSSizeFromString) ?? .zero
        window.setContentSize(saved.width >= 480 && saved.height >= 280 ? saved : NSSize(width: 680, height: 440))

        // The title is for Mission Control and accessibility tools. objectWillChange comes before the change, hence the next pass
        titleSubscription = model.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.updateTitle() }
        updateTitle()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateTitle() {
        let title = "Little Perspace — \(model.currentTitle)"
        if window?.title != title { window?.title = title }
    }

    func windowWillClose(_ notification: Notification) {
        guard let window, Self.current === self else { return }
        let defaults = UserDefaults.standard
        defaults.set(NSStringFromSize(window.contentRect(forFrameRect: window.frame).size), forKey: Self.sizeKey)
        if let path = model.currentURL?.path { defaults.set(path, forKey: Self.folderKey) }
        closeQuickLook()
        if !appWasActive, window.isKeyWindow, NSApp.isActive { NSApp.deactivate() }
        Self.current = nil
        DispatchQueue.main.async { withExtendedLifetime(self) {} } // Freed once the click or key that closed it is handled
    }

    /// Returns whether the list was open
    func closeShelfList() -> Bool {
        guard let shelfView, shelfView.isOpen else { return false }
        shelfView.setOpen(false)
        return true
    }

    /// Closes the preview of a file in the folder or on the shelf; returns whether there was one
    @discardableResult
    func closeQuickLook() -> Bool {
        content.closeQuickLook() || shelfView?.closeQuickLook() == true
    }

    // MARK: - Keeping a folder

    /// Opens the folders in the workspace of this desktop and closes this window; with no workspace here, asks which one to add them to
    private func addToWorkspaceHere(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if WindowCoordinator.shared.openInWorkspaceHere(urls) {
            window?.performClose(nil)
        } else if Store.shared.state.workspaces.isEmpty {
            ManagerWindowController.shared.show()
        } else {
            workspaceMenu(for: urls).popUp(positioning: nil, at: NSPoint(x: content.view.bounds.maxX - 200, y: content.view.bounds.maxY - 52), in: content.view)
        }
    }

    private func workspaceMenu(for urls: [URL]) -> NSMenu {
        let menu = NSMenu()
        for (index, ws) in Store.shared.state.workspaces.enumerated() {
            let item = NSMenuItem(title: ws.name, action: #selector(addToWorkspace(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = AddTarget(workspaceID: ws.id, urls: urls)
            item.image = WorkspaceTheme.of(ws, index: index).menuIcon
            menu.addItem(item)
        }
        return menu
    }

    private final class AddTarget {
        let workspaceID: UUID
        let urls: [URL]
        init(workspaceID: UUID, urls: [URL]) { self.workspaceID = workspaceID; self.urls = urls }
    }

    @objc private func addToWorkspace(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? AddTarget else { return }
        Store.shared.addFolders(target.urls, to: target.workspaceID)
    }

    // MARK: - Action menu (the … button)

    private func showActionMenu() {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, _ symbol: String?) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
            menu.addItem(item)
        }
        add(L("New Folder"), #selector(sfNewFolder(_:)), "folder.badge.plus")
        add(L("Go to Folder…"), #selector(sfGoToFolder(_:)), "arrow.turn.down.right")
        if !Store.shared.state.workspaces.isEmpty, let url = model.currentURL {
            let item = NSMenuItem(title: L("Add to Workspace"), action: nil, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: "plus.rectangle.on.folder", accessibilityDescription: nil)
            item.submenu = workspaceMenu(for: [url])
            menu.addItem(item)
        }
        menu.addItem(.separator())
        add(L("Open in Finder"), #selector(sfOpenInFinder(_:)), "macwindow")
        add(L("Open in Terminal"), #selector(sfOpenInTerminal(_:)), "terminal")
        menu.addItem(.separator())
        menu.addItem(content.sortMenuItem())
        add(L("Show Hidden Files"), #selector(sfToggleHidden(_:)), nil)
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    // MARK: - Main menu actions
    // Same selectors as WorkspaceWindowController, so the main menu's shortcuts work here too.
    // The ones left out (folder tabs, sidebar, split view) are disabled while this window is in front.

    @objc func sfGoBack(_ sender: Any?) { model.goBack() }
    @objc func sfGoForward(_ sender: Any?) { model.goForward() }
    @objc func sfGoUp(_ sender: Any?) { model.goUp() }
    @objc func sfGoToFolder(_ sender: Any?) { content.beginPathEditing() }
    @objc func sfGoHome(_ sender: Any?) { model.navigate(to: URL(fileURLWithPath: NSHomeDirectory())) }
    @objc func sfGoApplications(_ sender: Any?) { model.navigate(to: URL(fileURLWithPath: "/Applications")) }
    @objc func sfGoUtilities(_ sender: Any?) { model.navigate(to: URL(fileURLWithPath: "/Applications/Utilities")) }
    @objc func sfGoDownloads(_ sender: Any?) { goStandard(.downloadsDirectory) }
    @objc func sfGoDocuments(_ sender: Any?) { goStandard(.documentDirectory) }
    @objc func sfGoDesktop(_ sender: Any?) { goStandard(.desktopDirectory) }
    /// ⌥⌘1…9: the favorite folders
    @objc func sfSelectFolder(_ sender: NSMenuItem) {
        let favorites = Store.shared.state.favoriteFolders
        if favorites.indices.contains(sender.tag - 1) { model.navigate(to: URL(fileURLWithPath: favorites[sender.tag - 1])) }
    }
    @objc func sfAddAsFolder(_ sender: Any?) { content.addSelectionAsTabs() }

    @objc func sfOpenSelection(_ sender: Any?) { content.openSelection() }
    @objc func sfNewFolder(_ sender: Any?) { content.newFolder() }
    @objc func sfRename(_ sender: Any?) { content.beginInlineRename() }
    @objc func sfDuplicate(_ sender: Any?) { content.duplicateSelection() }
    @objc func sfTrash(_ sender: Any?) {
        if !(window?.firstResponder is ShelfView) { content.trashSelection() }
    }
    @objc func sfGetInfo(_ sender: Any?) { content.showInfo() }
    @objc func sfQuickLook(_ sender: Any?) { content.toggleQuickLook() }
    @objc func sfAddToShelf(_ sender: Any?) { content.addSelectionToShelf() }
    @objc func sfAirDrop(_ sender: Any?) { content.airDropSelection() }
    @objc func sfShare(_ sender: Any?) { content.shareSelection() }
    @objc func sfCompress(_ sender: Any?) { content.compressSelection() }
    @objc func sfExtract(_ sender: Any?) { content.extractSelection() }
    @objc func sfReveal(_ sender: Any?) { content.revealSelection() }
    @objc func sfOpenInFinder(_ sender: Any?) { model.openCurrentInFinder() }
    @objc func sfOpenInTerminal(_ sender: Any?) { model.openInTerminal() }
    @objc func sfCopyPath(_ sender: Any?) { content.copySelectionPaths() }
    @objc func sfCopyFolderPath(_ sender: Any?) {
        if let url = model.currentURL { model.copyPaths([url]) }
    }
    @objc func sfPasteMove(_ sender: Any?) { content.pasteFiles(move: true) }
    @objc(copy:) func sfCopy(_ sender: Any?) { content.copySelection() }
    @objc(paste:) func sfPaste(_ sender: Any?) { content.pasteFiles() }

    @objc func sfIconMode(_ sender: Any?) { model.viewMode = .icons; content.focusFileView() }
    @objc func sfListMode(_ sender: Any?) { model.viewMode = .list; content.focusFileView() }
    @objc func sfBiggerIcons(_ sender: Any?) { model.iconSize = min(160, model.iconSize + 16) }
    @objc func sfSmallerIcons(_ sender: Any?) { model.iconSize = max(32, model.iconSize - 16) }
    @objc func sfToggleHidden(_ sender: Any?) { model.showHidden.toggle() }
    @objc func sfToggleStatusBar(_ sender: Any?) { model.showStatusBar.toggle() }

    private func goStandard(_ dir: FileManager.SearchPathDirectory) {
        if let url = FileManager.default.urls(for: dir, in: .userDomainMask).first { model.navigate(to: url) }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        // While renaming or typing a path, these keys belong to the text field (see WorkspaceWindowController)
        if window?.firstResponder is NSText {
            switch item.action {
            case #selector(sfTrash(_:)), #selector(sfGoUp(_:)), #selector(sfOpenSelection(_:)): return false
            default: break
            }
        }
        // The shelf has the keyboard: files selected behind it (by a copy that just finished, say) aren't what ⌘⌫ is meant for
        if item.action == #selector(sfTrash(_:)), window?.firstResponder is ShelfView { return false }
        let hasSelection = !model.selection.isEmpty
        switch item.action {
        case #selector(sfGoBack(_:)): return model.canGoBack
        case #selector(sfGoForward(_:)): return model.canGoForward
        case #selector(sfGoUp(_:)): return model.canGoUp
        case #selector(sfOpenSelection(_:)), #selector(sfTrash(_:)), #selector(sfQuickLook(_:)), #selector(sfCopy(_:)),
             #selector(sfDuplicate(_:)), #selector(sfReveal(_:)), #selector(sfCompress(_:)), #selector(sfAddToShelf(_:)):
            return hasSelection
        case #selector(sfRename(_:)): return model.selection.count == 1
        case #selector(sfAirDrop(_:)): return hasSelection && Sharing.airDropService != nil
        case #selector(sfExtract(_:)):
            let urls = content.targetURLs()
            return !urls.isEmpty && urls.allSatisfy(FileOperationCenter.isArchive)
        case #selector(sfPasteMove(_:)): return content.canPaste
        // ⌘V also goes to a path copied as text
        case #selector(sfPaste(_:)): return content.canPaste || PathInput.pastedPathText() != nil
        case #selector(sfIconMode(_:)):
            item.state = model.viewMode == .icons ? .on : .off
            return true
        case #selector(sfListMode(_:)):
            item.state = model.viewMode == .list ? .on : .off
            return true
        case #selector(sfBiggerIcons(_:)): return model.viewMode == .icons && model.iconSize < 160
        case #selector(sfSmallerIcons(_:)): return model.viewMode == .icons && model.iconSize > 32
        case #selector(sfToggleHidden(_:)):
            item.state = model.showHidden ? .on : .off
            return true
        case #selector(sfToggleStatusBar(_:)):
            item.title = model.showStatusBar ? L("Hide Status Bar") : L("Show Status Bar")
            return true
        case #selector(sfSelectFolder(_:)):
            let favorites = Store.shared.state.favoriteFolders
            item.isHidden = !favorites.indices.contains(item.tag - 1)
            guard !item.isHidden else { return false }
            let path = favorites[item.tag - 1]
            item.title = FolderPicker.displayName(path)
            item.state = path == model.currentURL?.path ? .on : .off
            return true
        default:
            return true
        }
    }
}

/// What the file area's header does differently in the Little Perspace window
struct LittlePerspaceActions {
    var close: () -> Void
    var goToFolder: () -> Void
    /// Opens these folders as tabs of this desktop's workspace
    var addToWorkspace: ([URL]) -> Void
}

final class LittlePerspacePanel: NSPanel {
    private let textUndoManager = UndoManager()

    override var canBecomeKey: Bool { true }
    /// Otherwise menu actions this window doesn't have would go to the workspace window behind it
    override var canBecomeMain: Bool { true }

    /// Shared with the workspace windows (see WorkspaceWindow)
    override var undoManager: UndoManager? {
        firstResponder is NSText ? textUndoManager : FileOperationCenter.shared.undoManager
    }

    // MARK: Keyboard after a drag

    /// Dragging a file out of this window gives the keyboard back to the app in front, but AppKit isn't told:
    /// the window still counts as key, so neither makeKey nor a click would bring the keyboard back.
    private(set) var lostKeyboard = false

    /// Call when a drag that started in this window ends. Dropped in this window, it goes on working here;
    /// dropped elsewhere, the keyboard stays with the other app until this window is clicked.
    func dragEnded(at screenPoint: NSPoint) {
        guard isKeyWindow, NSWorkspace.shared.frontmostApplication != NSRunningApplication.current else { return }
        lostKeyboard = true
        guard frame.contains(screenPoint) else { return }
        DispatchQueue.main.async { [weak self] in self?.reclaimKeyboard() }
    }

    /// makeKey does nothing on a window that counts as key, so another panel takes the keyboard for a moment
    func reclaimKeyboard() {
        guard lostKeyboard else { return }
        lostKeyboard = false
        guard isVisible, isKeyWindow else { return }
        let other = LittlePerspacePanel(contentRect: NSRect(x: frame.midX, y: frame.midY, width: 1, height: 1),
                                        styleMask: [.nonactivatingPanel], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        other.alphaValue = 0
        other.orderFrontRegardless()
        other.makeKey()
        makeKey()
        other.orderOut(nil)
    }

    /// The standard close button is hidden, so close directly instead of clicking it
    override func performClose(_ sender: Any?) { close() }

    /// Esc closes the window, except while renaming, typing a path or with a dialog open. Handled here because the file list keeps Esc to itself.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown || event.type == .rightMouseDown { reclaimKeyboard() }
        if event.type == .keyDown, event.keyCode == 53, attachedSheet == nil, !(firstResponder is NSText),
           event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            // The preview first, then the shelf's list, then the window
            let controller = windowController as? LittlePerspaceController
            if controller?.closeQuickLook() != true, controller?.closeShelfList() != true { performClose(nil) }
            return
        }
        super.sendEvent(event)
    }

    /// ⌘L edits the path, as in the workspace windows (see WorkspaceWindow)
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "l",
           let controller = windowController as? LittlePerspaceController {
            controller.sfGoToFolder(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Folders to go to from Little Perspace: the favorites, then each workspace's own folders where they are now
struct LittleFolderMenu: View {
    let model: BrowserModel
    let goToFolder: () -> Void
    @ObservedObject private var store = Store.shared
    @State private var hovering = false

    var body: some View {
        Menu {
            Section(L("Favorite Folders")) {
                ForEach(store.state.favoriteFolders, id: \.self) { path in
                    Button { go(path) } label: {
                        Label(FolderPicker.displayName(path),
                              systemImage: FolderSymbol.symbol(for: path, custom: store.state.favoriteSymbols) ?? "folder")
                    }
                }
            }
            let workspaces = store.state.workspaces.filter { !$0.ownTabs.isEmpty }
            if !workspaces.isEmpty {
                Section(L("All Workspaces")) {
                    ForEach(workspaces) { ws in
                        Menu(ws.name) {
                            ForEach(ws.ownTabs) { tab in
                                Button(tab.title) { go(tab.currentPath) }
                            }
                        }
                    }
                }
            }
            Divider()
            Button(L("Go to Folder…"), action: goToFolder)
        } label: {
            Image(systemName: "folder")
                .font(.system(size: 13, weight: .medium))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(width: 28, height: 26)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(hovering ? 0.09 : 0)))
        .onHover { hovering = $0 }
        .help(L("Go to Another Folder"))
    }

    private func go(_ path: String) { model.navigate(to: URL(fileURLWithPath: path, isDirectory: true)) }
}
