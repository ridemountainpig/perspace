import AppKit
import Combine
import Quartz
import SwiftUI

final class ShelfBarState: ObservableObject {
    /// Path of the item that was clicked; Space previews it
    @Published var selected: String?
}

/// The strip at the bottom of a window that shows the shelf. It's there only while the shelf holds something, or while files are
/// being dragged over the window's file area, so there's somewhere to drop the first ones.
final class ShelfBarView: NSView {
    static let height: CGFloat = 70

    /// The pane that "Move All Here" goes to
    var target: () -> BrowserModel? = { nil }
    /// Gives the keyboard back to the files when the shelf has nothing left to select
    var returnFocus: () -> Void = {}
    /// Little Perspace keeps the keyboard while previewing (see FileContentViewController.toggleQuickLook)
    var keepsKeyboard = false
    var onWantedChange: () -> Void = {}
    private(set) var isWanted: Bool

    private let shelf: Shelf
    private let state = ShelfBarState()
    private let card = CardView()
    private var subscriptions: Set<AnyCancellable> = []
    private var dragWatch: Timer?
    private var dragSequence: Int?
    private var dragOperation: NSDragOperation = []
    private var previewURLs: [URL] = []
    private var levelBeforePreview: NSWindow.Level?

    init(shelf: Shelf = .shared) {
        self.shelf = shelf
        isWanted = !shelf.items.isEmpty
        super.init(frame: .zero)
        let shadow = CardShadowView()
        let host = NSHostingView(rootView: ShelfStrip(shelf: shelf, state: state, actions: ShelfStrip.Actions(
            select: { [weak self] in self?.select($0) },
            menu: { [weak self] in self?.menu(for: $0) },
            remove: { [weak self] in self?.remove($0) },
            clear: { [weak self] in self?.shelf.clear() },
            transfer: { [weak self] copy in
                guard let self, let model = self.target() else { return }
                self.shelf.transferAll(into: model, copy: copy)
            })))
        host.sizingOptions = []
        for (view, parent) in [(shadow, self), (card, shadow), (host, card)] as [(NSView, NSView)] {
            view.translatesAutoresizingMaskIntoConstraints = false
            parent.addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: parent.topAnchor),
                view.bottomAnchor.constraint(equalTo: parent.bottomAnchor),
                view.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
            ])
        }
        registerForDraggedTypes([.fileURL])
        shelf.$items.dropFirst().sink { [weak self] in self?.itemsChanged($0) }.store(in: &subscriptions)
        shelf.$missing.dropFirst().sink { [weak self] _ in self?.refreshPreviewSoon() }.store(in: &subscriptions)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { dragWatch?.invalidate() }

    var transparency: CGFloat {
        get { card.transparency }
        set { card.transparency = newValue }
    }

    private func itemsChanged(_ items: [ShelfItem]) {
        if let selected = state.selected, !items.contains(where: { $0.path == selected }) {
            // Still the old items here. A renamed item keeps its place; after a removal, the next one takes it.
            let i = shelf.items.firstIndex { $0.path == selected }
            state.selected = i.flatMap { items.isEmpty ? nil : items[min($0, items.count - 1)].path }
        }
        if items.isEmpty, window?.firstResponder === self { returnFocus() }
        updateWanted(hasItems: !items.isEmpty)
        refreshPreviewSoon()
    }

    private func updateWanted(hasItems: Bool) {
        let wanted = hasItems || dragWatch != nil
        guard wanted != isWanted else { return }
        isWanted = wanted
        onWantedChange()
    }

    // MARK: - Dropping files on the shelf

    /// Files are being dragged over the window's file area: an empty shelf shows itself until the mouse button is released.
    /// (Whoever started the drag, no event says that it ended somewhere else, so the button is what's watched.)
    func fileDragOver() {
        guard dragWatch == nil, shelf.items.isEmpty else { return }
        var released = 0
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            // Twice in a row, so a drop on the shelf arrives before the strip goes away
            released = NSEvent.pressedMouseButtons & 1 == 0 ? released + 1 : 0
            guard released > 1 else { return }
            timer.invalidate()
            self.dragWatch = nil
            self.updateWanted(hasItems: !self.shelf.items.isEmpty)
        }
        RunLoop.main.add(timer, forMode: .common) // Also while this app is the one dragging
        dragWatch = timer
        updateWanted(hasItems: false)
    }

    /// The file stays where it is, so never a move; nothing when all of it is on the shelf already
    private func operation(for info: NSDraggingInfo) -> NSDragOperation {
        if dragSequence != info.draggingSequenceNumber {
            dragSequence = info.draggingSequenceNumber
            let isNew = BrowserModel.fileURLs(on: info.draggingPasteboard).contains { !shelf.contains($0) }
            let mask = info.draggingSourceOperationMask
            dragOperation = isNew ? [NSDragOperation.copy, .link, .generic].first { mask.contains($0) } ?? [] : []
        }
        return dragOperation
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = self.operation(for: sender)
        card.focusColor = operation.isEmpty ? nil : .controlAccentColor
        return operation
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { operation(for: sender) }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        card.focusColor = nil
        dragSequence = nil // The modifier keys, and with them the allowed operations, may have changed when it comes back
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        card.focusColor = nil
        dragSequence = nil
        let urls = BrowserModel.fileURLs(on: sender.draggingPasteboard)
        guard !urls.isEmpty else { return false }
        shelf.add(urls)
        return true
    }

    // MARK: - Selecting an item

    override var acceptsFirstResponder: Bool { !shelf.items.isEmpty }

    override func becomeFirstResponder() -> Bool {
        if state.selected == nil { state.selected = shelf.items.first?.path }
        updatePreviewController()
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        state.selected = nil
        updatePreviewController()
        return super.resignFirstResponder()
    }

    private func select(_ path: String) {
        state.selected = path
        window?.makeFirstResponder(self)
        // Only one selection in the window: otherwise ⌘⌫ would trash the files selected in the list while the shelf looks active
        if let model = target(), !model.selection.isEmpty { model.selection = [] }
        reloadPreview()
    }

    private func moveSelection(_ offset: Int) {
        let items = shelf.items
        guard let i = items.firstIndex(where: { $0.path == state.selected }), items.indices.contains(i + offset) else { return }
        state.selected = items[i + offset].path
        reloadPreview()
    }

    private func remove(_ path: String) {
        let items = shelf.items
        if state.selected == path, let i = items.firstIndex(where: { $0.path == path }) {
            // The neighbor is selected, so several can be removed in a row
            state.selected = items.indices.contains(i + 1) ? items[i + 1].path : (i > 0 ? items[i - 1].path : nil)
        }
        shelf.remove([path])
        reloadPreview()
    }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty, let selected = state.selected else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 49: toggleQuickLook() // Space
        case 123: moveSelection(-1)
        case 124: moveSelection(1)
        case 51, 117: remove(selected) // Delete: off the shelf only
        default: super.keyDown(with: event)
        }
    }

    private func menu(for path: String) -> NSMenu? {
        guard let item = shelf.items.first(where: { $0.path == path }) else { return nil }
        select(path)
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ symbol: String, enabled: Bool = true, _ action: @escaping () -> Void) {
            let entry = ClosureMenuItem(title, handler: action)
            entry.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            entry.isEnabled = enabled
            menu.addItem(entry)
        }
        let there = !shelf.isMissing(item)
        add(L("Quick Look"), "eye", enabled: there) { [weak self] in self?.toggleQuickLook() }
        add(L("Show in Finder"), "magnifyingglass", enabled: there) { FinderBridge.revealHere([item.url]) }
        menu.addItem(.separator())
        add(L("Remove from Shelf"), "xmark") { [weak self] in self?.remove(path) }
        return menu
    }

    // MARK: - Quick Look

    private var previewURL: URL? {
        shelf.items.first { $0.path == state.selected && !shelf.isMissing($0) }?.url
    }

    private var visiblePanel: QLPreviewPanel? {
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible else { return nil }
        return panel
    }

    private func toggleQuickLook() {
        if let panel = visiblePanel {
            panel.orderOut(nil)
            return
        }
        guard previewURL != nil, let panel = QLPreviewPanel.shared() else { NSSound.beep(); return }
        if keepsKeyboard {
            panel.orderFrontRegardless()
            window?.makeKey()
            panel.updateController()
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    /// Closes the preview if it's showing a shelf item from this window; returns whether it was
    @discardableResult
    func closeQuickLook() -> Bool {
        guard let panel = visiblePanel, panel.currentController as? NSView === self else { return false }
        panel.orderOut(nil)
        return true
    }

    /// An open preview follows the keyboard between the files and the shelf
    private func updatePreviewController() {
        guard visiblePanel != nil else { return }
        // The window's first responder changes only after this
        DispatchQueue.main.async { [weak self] in self?.visiblePanel?.updateController() }
    }

    private func reloadPreview() {
        guard let panel = visiblePanel, panel.dataSource === self else { return }
        previewURLs = [previewURL].compactMap { $0 }
        panel.reloadData()
    }

    /// The previewed item may have been renamed, removed or deleted. Published values arrive before the shelf has them, hence the next pass.
    private func refreshPreviewSoon() {
        guard visiblePanel != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.visiblePanel, panel.dataSource === self,
                  self.previewURLs != [self.previewURL].compactMap({ $0 }) else { return }
            if self.previewURL == nil { self.closeQuickLook() } else { self.reloadPreview() }
        }
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        previewURLs = [previewURL].compactMap { $0 }
        panel.dataSource = self
        panel.delegate = self
        if let level = window?.level, panel.level < level {
            levelBeforePreview = panel.level
            panel.level = level
        }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
        if let level = levelBeforePreview {
            panel.level = level
            levelBeforePreview = nil
        }
        previewURLs = []
    }
}

extension ShelfBarView: QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewURLs.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        previewURLs.indices.contains(index) ? previewURLs[index] as NSURL : nil
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown, [123, 124].contains(event.keyCode) else { return false }
        keyDown(with: event)
        return true
    }
}

// MARK: - What the strip shows

struct ShelfStrip: View {
    struct Actions {
        var select: (String) -> Void
        var menu: (String) -> NSMenu?
        var remove: (String) -> Void
        var clear: () -> Void
        /// true copies, false moves
        var transfer: (Bool) -> Void
    }

    @ObservedObject var shelf: Shelf
    @ObservedObject var state: ShelfBarState
    let actions: Actions

    var body: some View {
        if shelf.items.isEmpty {
            Label(L("Drop files here to keep them on the shelf"), systemImage: "tray.and.arrow.down")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 6) {
                header
                HStack(spacing: 8) {
                    ScrollViewReader { scroller in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(shelf.items) { item in
                                    ShelfChip(item: item, icon: shelf.icons[item.path], missing: shelf.isMissing(item),
                                              selected: state.selected == item.path, actions: actions)
                                }
                            }
                        }
                        // ← and → can select an item that's scrolled out of view
                        .onChange(of: state.selected) { selected in
                            if let selected { withAnimation { scroller.scrollTo(selected) } }
                        }
                    }
                    if available.count > 1 { dragAll }
                }
                .frame(height: 28)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var available: [URL] { shelf.available }

    private var header: some View {
        HStack(spacing: 12) {
            if let notice = shelf.notice {
                Text(notice).foregroundStyle(.orange).lineLimit(1).truncationMode(.middle)
            } else {
                HStack(spacing: 4) {
                    Text(L("Shelf")).fontWeight(.semibold)
                    Text("· " + L("%ld items", shelf.items.count)).foregroundStyle(.secondary)
                }
                .lineLimit(1)
            }
            Spacer(minLength: 8)
            Group {
                button(L("Move All Here"), help: L("Moves these items to the current folder and takes them off the shelf"),
                       enabled: !available.isEmpty) { actions.transfer(false) }
                button(L("Copy All Here"), help: L("Copies these items to the current folder. They stay on the shelf."),
                       enabled: !available.isEmpty) { actions.transfer(true) }
                button(L("Clear Shelf"), help: L("Takes everything off the shelf. The files aren't deleted."), action: actions.clear)
            }
            .fixedSize()
        }
        .font(.system(size: 11))
        .frame(height: 16)
    }

    private func button(_ title: String, help: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .foregroundStyle(enabled ? Color.accentColor : Color.secondary)
            .disabled(!enabled)
            .help(help)
    }

    private var dragAll: some View {
        HStack(spacing: 5) {
            Image(systemName: "square.stack.3d.up")
            Text(L("Drag Out All %ld", available.count))
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(Color.accentColor)
        .fixedSize()
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .strokeBorder(Color.accentColor.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        .overlay(ShelfDragHandle(items: { [shelf] in shelf.available.map { (url: $0, icon: shelf.icons[$0.path]) } }))
    }
}

/// One item: icon, name and a ✕. Everything but the ✕ can be dragged.
private struct ShelfChip: View {
    let item: ShelfItem
    let icon: NSImage?
    let missing: Bool
    let selected: Bool
    let actions: ShelfStrip.Actions

    var body: some View {
        HStack(spacing: 2) {
            HStack(spacing: 5) {
                Group {
                    if let icon {
                        Image(nsImage: icon).resizable().saturation(missing ? 0 : 1)
                    } else {
                        Image(systemName: "doc").foregroundStyle(.secondary)
                    }
                }
                .frame(width: 16, height: 16)
                Text(item.name)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 140)
                    .fixedSize()
            }
            .opacity(missing ? 0.4 : 1)
            .padding(.leading, 8)
            .frame(height: 28)
            .overlay(ShelfDragHandle(
                items: { missing ? [] : [(url: item.url, icon: icon)] },
                onClick: { actions.select(item.path) },
                menu: { actions.menu(item.path) },
                toolTip: missing ? L("Not found: %@", shortPath) : shortPath))
            Button { actions.remove(item.path) } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("Remove from Shelf"))
            .accessibilityLabel(L("Remove from Shelf"))
        }
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(selected ? Color.accentColor.opacity(0.25) : Color.primary.opacity(0.06)))
    }

    private var shortPath: String { (item.path as NSString).abbreviatingWithTildeInPath }
}

/// Lies over a chip to drag its file out. SwiftUI's own onDrag can only drag one item at a time.
private struct ShelfDragHandle: NSViewRepresentable {
    let items: () -> [(url: URL, icon: NSImage?)]
    var onClick: () -> Void = {}
    var menu: () -> NSMenu? = { nil }
    var toolTip: String?

    func makeNSView(context: Context) -> ShelfDragHandleView { ShelfDragHandleView() }

    func updateNSView(_ view: ShelfDragHandleView, context: Context) {
        view.items = items
        view.onClick = onClick
        view.makeMenu = menu
        view.toolTip = toolTip
    }
}

private final class ShelfDragHandleView: NSView, NSDraggingSource {
    var items: () -> [(url: URL, icon: NSImage?)] = { [] }
    var onClick: () -> Void = {}
    var makeMenu: () -> NSMenu? = { nil }
    private var pressedAt: NSPoint?

    /// Files can be dragged out of a window that's behind without bringing it forward first
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        // ⌃-click = right-click
        if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
        pressedAt = event.locationInWindow
    }

    /// Not on mouse down: dragging an item out shouldn't change what's selected
    override func mouseUp(with event: NSEvent) {
        guard pressedAt != nil else { return }
        pressedAt = nil
        onClick()
    }

    override func rightMouseDown(with event: NSEvent) {
        if let menu = makeMenu() { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = pressedAt,
              hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 3 else { return }
        pressedAt = nil
        let point = convert(event.locationInWindow, from: nil)
        let dragged = items().map { item -> NSDraggingItem in
            let dragging = NSDraggingItem(pasteboardWriter: item.url as NSURL)
            dragging.setDraggingFrame(NSRect(x: point.x - 16, y: point.y - 16, width: 32, height: 32),
                                      contents: item.icon ?? NSWorkspace.shared.icon(for: .data))
            return dragging
        }
        guard !dragged.isEmpty else { return }
        let session = beginDraggingSession(with: dragged, event: event, source: self)
        if dragged.count > 1 { session.draggingFormation = .pile }
    }

    /// The same as dragging the file from the list. A file that Finder moves stays on the shelf, at its new place.
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? [.move, .copy] : [.copy, .move, .link, .generic]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        (window as? LittlePerspacePanel)?.dragEnded(at: screenPoint)
    }
}
