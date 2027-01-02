import AppKit
import Combine
import Quartz
import SwiftUI

final class ShelfViewState: ObservableObject {
    enum Shape { case hidden, drop, pile, open }

    @Published fileprivate(set) var shape: Shape
    /// Path of the item that was clicked in the list; Space previews it
    @Published var selected: String?
    /// Files are being dragged over it and would be added
    @Published var isTargeted = false
    /// Fills the count and the main button; white text is readable on it
    @Published var tint: NSColor = .controlAccentColor

    init(shape: Shape) { self.shape = shape }
}

/// The shelf in the corner of a window's file area: a pile of what's on it, to drag out in one go. A click turns it into the list.
/// It's there only while the shelf holds something, or while files are being dragged over the file area, so there's somewhere to drop the first ones.
final class ShelfView: NSView {
    /// The pane that "Move Here" goes to
    var target: () -> BrowserModel? = { nil }
    /// Gives the keyboard back to the files when the shelf has nothing left to select
    var returnFocus: () -> Void = {}
    /// Little Perspace keeps the keyboard while previewing (see FileContentViewController.toggleQuickLook)
    var keepsKeyboard = false
    /// It appeared, went away, or got its first item
    var onShapeChange: () -> Void = {}

    var isWanted: Bool { state.shape != .hidden }
    var isOpen: Bool { state.shape == .open }
    var holdsItems: Bool { state.shape == .pile || state.shape == .open }
    var tint: NSColor {
        get { state.tint }
        set { if state.tint != newValue { state.tint = newValue } }
    }

    private let shelf: Shelf
    private let state: ShelfViewState
    private var subscriptions: Set<AnyCancellable> = []
    private lazy var width = widthAnchor.constraint(equalToConstant: 0)
    private lazy var height = heightAnchor.constraint(equalToConstant: 0)
    private var settling: DispatchWorkItem?
    private var openedAt: TimeInterval = 0
    private var dragWatch: Timer?
    private var dragSequence: Int?
    private var dragOperation: NSDragOperation = []
    private var previewURLs: [URL] = []
    private var levelBeforePreview: NSWindow.Level?

    init(shelf: Shelf = .shared) {
        self.shelf = shelf
        state = ShelfViewState(shape: shelf.items.isEmpty ? .hidden : .pile)
        super.init(frame: .zero)
        let host = NSHostingView(rootView: ShelfContent(shelf: shelf, state: state, actions: ShelfContent.Actions(
            toggle: { [weak self] in
                guard let self else { return }
                self.setOpen(!self.isOpen)
            },
            pileMenu: { [weak self] in self?.pileMenu() },
            select: { [weak self] in self?.select($0) },
            menu: { [weak self] in self?.menu(for: $0) },
            remove: { [weak self] in self?.remove($0) },
            clear: { [weak self] in self?.shelf.clear() },
            transfer: { [weak self] in self?.transferAll(copy: $0) })))
        host.sizingOptions = []
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        addSubview(host)
        // In a low window the list gets shorter. Below the priority at which a constraint would resize the window instead.
        height.priority = NSLayoutConstraint.Priority(480)
        NSLayoutConstraint.activate([width, height])
        isHidden = !isWanted
        setSize(ShelfLayout.size(state.shape, items: shelf.items.count))
        registerForDraggedTypes([.fileURL])
        shelf.$items.dropFirst().sink { [weak self] in self?.itemsChanged($0) }.store(in: &subscriptions)
        shelf.$missing.dropFirst().sink { [weak self] _ in self?.refreshPreviewSoon() }.store(in: &subscriptions)
        shelf.$notice.dropFirst().sink { [weak self] notice in
            // The list is where the notice is shown
            if let self, notice != nil, self.window?.isKeyWindow == true { self.setOpen(true) }
        }.store(in: &subscriptions)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { dragWatch?.invalidate() }

    /// Whether a click at this point of the window is for the shelf
    func covers(_ point: NSPoint) -> Bool {
        !isHidden && ShelfLayout.cardFrame(state.shape, items: shelf.items.count, in: bounds).contains(convert(point, from: nil))
    }

    /// Clicks beside the card go to the files behind
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard ShelfLayout.cardFrame(state.shape, items: shelf.items.count, in: bounds).contains(local) else { return nil }
        // The list opens under the pointer: the second click of a double-click mustn't press one of its buttons
        if isOpen, ProcessInfo.processInfo.systemUptime - openedAt < NSEvent.doubleClickInterval { return self }
        return super.hitTest(point)
    }

    // MARK: - Pile and list

    func setOpen(_ open: Bool) {
        guard holdsItems, open != isOpen else { return }
        if !open, window?.firstResponder === self { returnFocus() }
        if open { openedAt = ProcessInfo.processInfo.systemUptime }
        update(open ? .open : .pile, items: shelf.items.count)
        if open { shelf.check() } // A file that was overwritten in place gets a new thumbnail
    }

    private func update(_ shape: ShelfViewState.Shape, items: Int) {
        let changed = shape != state.shape
        settling?.cancel()
        let settle: () -> Void = { [weak self] in
            guard let self else { return }
            self.settling = nil
            self.setSize(ShelfLayout.size(shape, items: items))
            self.isHidden = !self.isWanted
        }
        if shape != .hidden { isHidden = false }
        if window?.isVisible == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let size = ShelfLayout.size(shape, items: items)
            // Room for both while one turns into the other
            setSize(NSSize(width: max(size.width, width.constant), height: max(size.height, height.constant)))
            let work = DispatchWorkItem(block: settle)
            settling = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
            if changed { withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) { state.shape = shape } }
        } else {
            if changed { state.shape = shape }
            settle()
        }
        if changed { onShapeChange() }
    }

    private func setSize(_ size: NSSize) {
        width.constant = size.width
        height.constant = size.height
    }

    private func transferAll(copy: Bool) {
        guard let model = target() else { return }
        shelf.transferAll(into: model, copy: copy)
    }

    private func itemsChanged(_ items: [ShelfItem]) {
        if let selected = state.selected, !items.contains(where: { $0.path == selected }) {
            // Still the old items here. A renamed item keeps its place; after a removal, the next one takes it.
            let i = shelf.items.firstIndex { $0.path == selected }
            state.selected = i.flatMap { items.isEmpty ? nil : items[min($0, items.count - 1)].path }
        }
        if items.isEmpty, window?.firstResponder === self { returnFocus() }
        updateShape(items: items.count)
        refreshPreviewSoon()
    }

    private func updateShape(items: Int) {
        if items == 0 {
            update(dragWatch == nil ? .hidden : .drop, items: 0)
        } else {
            update(isOpen ? .open : .pile, items: items)
        }
    }

    // MARK: - Dropping files on the shelf

    /// Files are being dragged over the window's file area: an empty shelf shows itself until the mouse button is released.
    /// (Whoever started the drag, no event says that it ended somewhere else, so the button is what's watched.)
    func fileDragOver() {
        guard dragWatch == nil, shelf.items.isEmpty else { return }
        var released = 0
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            // Twice in a row, so a drop on the shelf arrives before the place for it goes away
            released = NSEvent.pressedMouseButtons & 1 == 0 ? released + 1 : 0
            guard released > 1 else { return }
            timer.invalidate()
            self.dragWatch = nil
            self.updateShape(items: self.shelf.items.count)
        }
        RunLoop.main.add(timer, forMode: .common) // Also while this app is the one dragging
        dragWatch = timer
        updateShape(items: 0)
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
        state.isTargeted = !operation.isEmpty
        return operation
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { operation(for: sender) }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        state.isTargeted = false
        dragSequence = nil // The modifier keys, and with them the allowed operations, may have changed when it comes back
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        state.isTargeted = false
        dragSequence = nil
        let urls = BrowserModel.fileURLs(on: sender.draggingPasteboard)
        guard !urls.isEmpty else { return false }
        shelf.add(urls)
        return true
    }

    // MARK: - Selecting an item

    override var acceptsFirstResponder: Bool { isOpen }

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
        case 123, 126: moveSelection(-1)
        case 124, 125: moveSelection(1)
        case 53: setOpen(false) // Esc
        case 51, 117: remove(selected) // Delete: off the shelf only
        default: super.keyDown(with: event)
        }
    }

    private func makeMenu(_ build: (_ add: (String, String, Bool, @escaping () -> Void) -> Void, NSMenu) -> Void) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        build({ title, symbol, enabled, action in
            let entry = ClosureMenuItem(title, handler: action)
            entry.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            entry.isEnabled = enabled
            menu.addItem(entry)
        }, menu)
        return menu
    }

    private func menu(for path: String) -> NSMenu? {
        guard let item = shelf.items.first(where: { $0.path == path }) else { return nil }
        select(path)
        let there = !shelf.isMissing(item)
        return makeMenu { add, menu in
            add(L("Quick Look"), "eye", there) { [weak self] in self?.toggleQuickLook() }
            add(L("Show in Finder"), "magnifyingglass", there) { FinderBridge.revealHere([item.url]) }
            menu.addItem(.separator())
            add(L("Remove from Shelf"), "xmark", true) { [weak self] in self?.remove(path) }
        }
    }

    private func pileMenu() -> NSMenu? {
        let any = !shelf.available.isEmpty
        return makeMenu { add, menu in
            add(L("Move All Here"), "folder", any) { [weak self] in self?.transferAll(copy: false) }
            add(L("Copy All Here"), "doc.on.doc", any) { [weak self] in self?.transferAll(copy: true) }
            menu.addItem(.separator())
            add(L("Clear Shelf"), "xmark", true) { [weak self] in self?.shelf.clear() }
        }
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

extension ShelfView: QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewURLs.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        previewURLs.indices.contains(index) ? previewURLs[index] as NSURL : nil
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown, [123, 124, 125, 126].contains(event.keyCode) else { return false }
        keyDown(with: event)
        return true
    }
}

extension NSWindow {
    /// The shelf itself, or one of its buttons (with Keyboard navigation on, Tab gets there)
    var shelfHasKeyboard: Bool {
        var view = firstResponder as? NSView
        while let current = view {
            if current is ShelfView { return true }
            view = current.superview
        }
        return false
    }
}

// MARK: - What it shows

/// Sizes of the card in each shape, shared by the view (which has to know where clicks belong) and its SwiftUI content
enum ShelfLayout {
    /// Room for the shadow
    static let margin: CGFloat = 14
    static let pile = CGSize(width: 88, height: 78)
    static let drop = CGSize(width: 150, height: 100)
    static let listWidth: CGFloat = 300
    static let padding: CGFloat = 8
    static let headerHeight: CGFloat = 52
    static let rowHeight: CGFloat = 40
    static let buttonHeight: CGFloat = 34
    /// Everything in the list but the rows
    static let listChrome: CGFloat = padding + headerHeight + padding + buttonHeight + padding

    /// A long list ends in the middle of a row, so it can be seen to go on
    static func rowsHeight(_ items: Int) -> CGFloat { (items <= 7 ? CGFloat(items) : 6.5) * rowHeight }

    /// The card, without the margin
    static func card(_ shape: ShelfViewState.Shape, items: Int) -> CGSize {
        switch shape {
        case .hidden: return .zero
        case .drop: return drop
        case .pile: return pile
        case .open: return CGSize(width: listWidth, height: listChrome + rowsHeight(items))
        }
    }

    static func size(_ shape: ShelfViewState.Shape, items: Int) -> CGSize {
        let card = card(shape, items: items)
        return shape == .hidden ? .zero : CGSize(width: card.width + 2 * margin, height: card.height + 2 * margin)
    }

    /// Where the card is in the view: always in its bottom right corner (y points up)
    static func cardFrame(_ shape: ShelfViewState.Shape, items: Int, in bounds: CGRect) -> CGRect {
        let card = card(shape, items: items)
        // In a low window the list is shorter
        let height = min(card.height, max(0, bounds.height - 2 * margin))
        return CGRect(x: bounds.maxX - margin - card.width, y: bounds.minY + margin, width: card.width, height: height)
    }
}

struct ShelfContent: View {
    struct Actions {
        var toggle: () -> Void
        var pileMenu: () -> NSMenu?
        var select: (String) -> Void
        var menu: (String) -> NSMenu?
        var remove: (String) -> Void
        var clear: () -> Void
        /// true copies, false moves
        var transfer: (Bool) -> Void
    }

    @ObservedObject var shelf: Shelf
    @ObservedObject var state: ShelfViewState
    let actions: Actions

    /// One card that changes its size: the pile grows into the list and shrinks back
    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if state.shape != .hidden {
                let size = ShelfLayout.card(state.shape, items: shelf.items.count)
                ZStack(alignment: .bottomTrailing) {
                    switch state.shape {
                    case .hidden: EmptyView()
                    case .drop: dropZone.transition(.opacity)
                    case .pile: ShelfPile(shelf: shelf, state: state, actions: actions).transition(.opacity)
                    case .open: list.transition(.opacity)
                    }
                }
                .frame(width: size.width, alignment: .bottomTrailing)
                .frame(maxHeight: size.height, alignment: .bottomTrailing)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .shelfSurface(radius: 20, highlight: state.isTargeted ? tint : nil)
                .transition(.scale(scale: 0.85, anchor: .bottomTrailing).combined(with: .opacity))
            }
        }
        .padding(ShelfLayout.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
    }

    private var tint: Color { Color(nsColor: state.tint) }

    private var dropZone: some View {
        VStack(spacing: 6) {
            Image(systemName: "tray.and.arrow.down").font(.system(size: 22, weight: .regular))
            Text(L("Add to Shelf")).font(.system(size: 12, weight: .semibold))
        }
        .foregroundStyle(state.isTargeted ? tint : Color.secondary)
        .frame(width: ShelfLayout.drop.width, height: ShelfLayout.drop.height)
        .overlay {
            if !state.isTargeted {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.18), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .padding(6)
            }
        }
    }

    // MARK: The list

    private var list: some View {
        VStack(spacing: 0) {
            header
            ScrollViewReader { scroller in
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        ForEach(shelf.items) { item in
                            ShelfRow(item: item, image: shelf.image(for: item), isThumbnail: shelf.thumbnails[item.path] != nil,
                                     icon: shelf.icons[item.path], folder: shelf.folderNames[item.parent],
                                     missing: shelf.isMissing(item), selected: state.selected == item.path, tint: tint, actions: actions)
                        }
                    }
                }
                .scrollIndicators(.never) // A permanent scroll bar would take a good part of the width
                .frame(maxHeight: ShelfLayout.rowsHeight(shelf.items.count))
                // The arrow keys can select an item that's scrolled out of view
                .onChange(of: state.selected) { selected in
                    if let selected { withAnimation { scroller.scrollTo(selected) } }
                }
            }
            HStack(spacing: 8) {
                button(L("Move Here"), filled: true,
                       help: L("Moves these items to the current folder and takes them off the shelf")) { actions.transfer(false) }
                button(L("Copy"), filled: false,
                       help: L("Copies these items to the current folder. They stay on the shelf.")) { actions.transfer(true) }
            }
            .padding(.top, ShelfLayout.padding)
        }
        .padding(ShelfLayout.padding)
        .frame(width: ShelfLayout.listWidth)
    }

    private var header: some View {
        HStack(spacing: 10) {
            HStack(spacing: 12) {
                ShelfStack(shelf: shelf, size: 30)
                    .frame(width: 46)
                if let notice = shelf.notice {
                    Text(notice).font(.system(size: 11)).foregroundStyle(.orange).lineLimit(3).minimumScaleFactor(0.8)
                } else {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(L("Shelf")).font(.system(size: 13, weight: .semibold))
                        Text(L("%ld items", shelf.items.count)).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .frame(maxHeight: .infinity)
            .overlay(ShelfDragHandle(shelf: shelf, actions: actions))
            if shelf.notice == nil {
                Button(L("Clear Shelf"), action: actions.clear)
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .help(L("Takes everything off the shelf. The files aren't deleted."))
            }
            Button(action: actions.toggle) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.primary.opacity(0.07)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(L("Close"))
            .accessibilityLabel(L("Close"))
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 4)
        .frame(height: ShelfLayout.headerHeight)
    }

    private func button(_ title: String, filled: Bool, help: String, action: @escaping () -> Void) -> some View {
        let enabled = !shelf.available.isEmpty
        return Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(filled ? Color.white : Color.primary)
                .frame(maxWidth: .infinity)
                .frame(height: ShelfLayout.buttonHeight)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(filled ? tint : Color.primary.opacity(0.07)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.4)
        .disabled(!enabled)
        .help(help)
    }
}

/// The last few items on top of each other, all cut to the same square so that the stack is tidy whatever is in it
private struct ShelfStack: View {
    @ObservedObject var shelf: Shelf
    let size: CGFloat
    var spread = false

    /// From the top item down; x and y as a share of the size
    private static let poses: [(angle: Double, x: CGFloat, y: CGFloat)] = [(0, 0, -0.03), (10, 0.17, 0.03), (-10, -0.17, 0.03)]

    var body: some View {
        let items = shelf.items.filter { !shelf.isMissing($0) }
        let shown = Array((items.isEmpty ? shelf.items : items).suffix(3))
        ZStack {
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                let pose = Self.poses[shown.count - 1 - index]
                let wider: CGFloat = spread ? 1.4 : 1
                ShelfTile(image: shelf.image(for: item), isThumbnail: shelf.thumbnails[item.path] != nil, size: size)
                    .rotationEffect(.degrees(pose.angle * wider))
                    // Two are centered as a pair
                    .offset(x: (shown.count == 2 ? (index == 0 ? 0.2 : -0.1) * wider : pose.x * wider) * size, y: pose.y * size)
                    .transition(.scale(scale: 1.3).combined(with: .opacity))
            }
        }
        .frame(height: size)
        .saturation(items.isEmpty ? 0 : 1)
        .opacity(items.isEmpty ? 0.45 : 1)
        .animation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.75),
                   value: shelf.items.map(\.path))
    }
}

/// The shelf when it's closed: the stack with the number of all items. Dragging it takes everything along.
private struct ShelfPile: View {
    @ObservedObject var shelf: Shelf
    @ObservedObject var state: ShelfViewState
    let actions: ShelfContent.Actions
    @State private var hovering = false

    var body: some View {
        ShelfStack(shelf: shelf, size: 46, spread: hovering || state.isTargeted)
            .offset(y: 2)
            .frame(width: ShelfLayout.pile.width, height: ShelfLayout.pile.height)
            .overlay(alignment: .topTrailing) {
                Text("\(shelf.items.count)")
                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 20, minHeight: 20)
                    .background(Capsule().fill(Color(nsColor: state.tint)))
                    .overlay(Capsule().inset(by: -1).stroke(Color.shelfCard, lineWidth: 2))
                    .padding(.top, 7)
                    .padding(.trailing, 9)
            }
            .overlay(ShelfDragHandle(shelf: shelf, actions: actions))
            .onHover { hovering = $0 }
            .animation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.7),
                       value: hovering)
    }
}

/// A square in the stack: the picture fills it, an icon lies on it
private struct ShelfTile: View {
    let image: NSImage?
    let isThumbnail: Bool
    let size: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
        let edge = size > 40 ? 2.0 : 1.5
        ShelfThumbnail(image: image, isThumbnail: isThumbnail, size: size - 2 * edge, inset: size * 0.1, radius: size * 0.22 - edge)
            .padding(edge)
            .background(shape.fill(Color.shelfTile)
                .shadow(color: .black.opacity(0.16), radius: size * 0.08, y: size * 0.05))
            .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
    }
}

/// One item in the list: picture, name and the folder it's in, which makes way for a ✕ under the pointer. Everything but the ✕ can be dragged.
private struct ShelfRow: View {
    let item: ShelfItem
    let image: NSImage?
    let isThumbnail: Bool
    let icon: NSImage?
    let folder: String?
    let missing: Bool
    let selected: Bool
    let tint: Color
    let actions: ShelfContent.Actions
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 10) {
                ShelfThumbnail(image: image, isThumbnail: isThumbnail, size: 28, radius: 6.5)
                    .saturation(missing ? 0 : 1)
                Text(item.name).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if !hovering, let folder {
                    Text(folder).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: 90, alignment: .trailing)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .opacity(missing ? 0.4 : 1)
            .padding(.leading, 8)
            .padding(.trailing, hovering ? 0 : 8)
            .frame(height: ShelfLayout.rowHeight)
            .overlay(ShelfDragHandle(
                items: { missing ? [] : [(url: item.url, icon: icon)] },
                onClick: { actions.select(item.path) },
                menu: { actions.menu(item.path) },
                toolTip: missing ? L("Not found: %@", shortPath) : shortPath,
                label: item.name))
            if hovering {
                Button { actions.remove(item.path) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: ShelfLayout.rowHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("Remove from Shelf"))
                .accessibilityLabel(L("Remove from Shelf"))
            }
        }
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous)
            .fill(selected ? tint.opacity(0.25) : hovering ? Color.primary.opacity(0.06) : Color.clear))
        .onHover { hovering = $0 }
    }

    private var shortPath: String { (item.path as NSString).abbreviatingWithTildeInPath }
}

private struct ShelfThumbnail: View {
    let image: NSImage?
    /// A picture of the contents, which fills the square; icons have their own shape
    let isThumbnail: Bool
    let size: CGFloat
    /// Space around an icon
    var inset: CGFloat = 0
    let radius: CGFloat

    var body: some View {
        if let image, isThumbnail {
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            // From the top: that's where a page has its title
            Color.white
                .overlay(alignment: .top) { Image(nsImage: image).resizable().aspectRatio(contentMode: .fill) }
                .frame(width: size, height: size)
                .clipShape(shape)
                .overlay(shape.strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5))
        } else {
            Group {
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Image(systemName: "doc").font(.system(size: size * 0.5)).foregroundStyle(.secondary)
                }
            }
            .padding(inset)
            .frame(width: size, height: size)
        }
    }
}

private extension Color {
    static func dynamic(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light })
    }
    /// A little lighter than the files behind it in dark mode, where the shadow hardly shows
    static let shelfCard = dynamic(light: .white, dark: NSColor(white: 0.17, alpha: 1))
    static let shelfTile = dynamic(light: .white, dark: NSColor(white: 0.3, alpha: 1))
}

private extension View {
    /// A floating card. Opaque, and only the card casts the shadow: through a see-through one, the shadow of everything on it would turn it gray.
    func shelfSurface(radius: CGFloat, highlight: Color? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(shape.fill(highlight?.opacity(0.14) ?? .clear))
            .background(shape.fill(Color.shelfCard).shadow(color: .black.opacity(0.18), radius: 8, y: 3))
            .overlay(shape.strokeBorder(highlight ?? Color.primary.opacity(0.1), lineWidth: highlight == nil ? 0.5 : 2))
    }
}

private extension ShelfDragHandle {
    /// Everything on the shelf; a click opens or closes the list
    init(shelf: Shelf, actions: ShelfContent.Actions) {
        self.init(items: { shelf.available.map { (url: $0, icon: shelf.icons[$0.path]) } },
                  onClick: actions.toggle,
                  menu: actions.pileMenu,
                  toolTip: L("Click to see what's on the shelf. Drag to take everything out."),
                  label: L("Shelf") + ", " + L("%ld items", shelf.items.count))
    }
}

/// Lies over the pile or a row to drag the files out. SwiftUI's own onDrag can only drag one item at a time.
private struct ShelfDragHandle: NSViewRepresentable {
    let items: () -> [(url: URL, icon: NSImage?)]
    var onClick: () -> Void = {}
    var menu: () -> NSMenu? = { nil }
    var toolTip: String?
    var label: String?

    func makeNSView(context: Context) -> ShelfDragHandleView { ShelfDragHandleView() }

    func updateNSView(_ view: ShelfDragHandleView, context: Context) {
        view.items = items
        view.onClick = onClick
        view.makeMenu = menu
        view.toolTip = toolTip
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.button)
        view.setAccessibilityLabel(label)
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

    override func accessibilityPerformPress() -> Bool {
        onClick()
        return true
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
