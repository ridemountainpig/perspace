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
    /// The list is beside the pile: above it, a low window has no room for the files
    @Published fileprivate(set) var isBeside = false
    /// Fills the count and the main button; white text is readable on it
    @Published var tint: NSColor = .controlAccentColor

    init(shape: Shape) { self.shape = shape }
}

/// The shelf in the corner of a window's file area: a pile of what's on it, to drag out in one go. A click opens the list above the pile.
/// It's there only while the shelf holds something, or while files are being dragged over the file area, so there's somewhere to drop the first ones.
final class ShelfView: NSView {
    /// The pane that "Move Here" goes to
    var target: () -> BrowserModel? = { nil }
    /// Gives the keyboard back to the files when the shelf has nothing left to select
    var returnFocus: () -> Void = {}
    /// Little Perspace keeps the keyboard while previewing (see FileContentViewController.toggleQuickLook)
    var keepsKeyboard = false
    /// The space for the pile and the list
    var room = CGSize(width: CGFloat.infinity, height: .infinity) {
        didSet { if room != oldValue { updateSide(items: shelf.items.count) } }
    }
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
        setSize(ShelfLayout.size(state.shape, beside: false, items: shelf.items.count))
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

    /// Clicks beside the pile and the list go to the files behind
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard ShelfLayout.parts(state.shape, beside: state.isBeside, in: bounds).contains(where: { $0.contains(local) }) else { return nil }
        return super.hitTest(point)
    }

    // MARK: - Pile and list

    func setOpen(_ open: Bool) {
        guard holdsItems, open != isOpen else { return }
        if !open, window?.firstResponder === self { returnFocus() }
        update(open ? .open : .pile, items: shelf.items.count)
        if open { shelf.check() } // A file that was overwritten in place gets a new thumbnail
    }

    private func updateSide(items: Int) {
        let beside = ShelfLayout.fitsBetterBeside(items: items, in: room)
        guard beside != state.isBeside else { return }
        state.isBeside = beside
        if isOpen, settling == nil { setSize(ShelfLayout.size(.open, beside: beside, items: items)) }
    }

    private func update(_ shape: ShelfViewState.Shape, items: Int) {
        updateSide(items: items)
        let changed = shape != state.shape
        settling?.cancel()
        let settle: () -> Void = { [weak self] in
            guard let self else { return }
            self.settling = nil
            self.setSize(ShelfLayout.size(shape, beside: self.state.isBeside, items: items))
            self.isHidden = !self.isWanted
        }
        if shape != .hidden { isHidden = false }
        if window?.isVisible == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let size = ShelfLayout.size(shape, beside: state.isBeside, items: items)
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

/// Sizes of the parts, shared by the view (which has to know where clicks belong) and its SwiftUI content
enum ShelfLayout {
    /// Room for the shadows
    static let margin: CGFloat = 12
    static let pile = CGSize(width: 92, height: 84)
    static let drop = CGSize(width: 150, height: 100)
    static let listWidth: CGFloat = 292
    static let gap: CGFloat = 8
    static let rowHeight: CGFloat = 40
    static let visibleRows = 8
    /// Everything in the list but the rows: padding, title and buttons
    static let listChrome: CGFloat = 10 + 26 + 10 + 32 + 10

    /// The list goes beside the pile when that shows more of it and there's enough width
    static func fitsBetterBeside(items: Int, in room: CGSize) -> Bool {
        let above = room.height - 2 * margin - pile.height - gap - listChrome
        return above < CGFloat(min(items, 3)) * rowHeight && room.width >= size(.open, beside: true, items: items).width
    }

    static func size(_ shape: ShelfViewState.Shape, beside: Bool, items: Int) -> CGSize {
        switch shape {
        case .hidden: return .zero
        case .drop: return CGSize(width: drop.width + 2 * margin, height: drop.height + 2 * margin)
        case .pile: return CGSize(width: pile.width + 2 * margin, height: pile.height + 2 * margin)
        case .open:
            let list = listChrome + CGFloat(min(items, visibleRows)) * rowHeight
            return beside
                ? CGSize(width: listWidth + gap + pile.width + 2 * margin, height: max(list, pile.height) + 2 * margin)
                : CGSize(width: listWidth + 2 * margin, height: list + gap + pile.height + 2 * margin)
        }
    }

    /// Where the parts are in the view: always in its bottom right corner (y points up)
    static func parts(_ shape: ShelfViewState.Shape, beside: Bool, in bounds: CGRect) -> [CGRect] {
        func corner(_ size: CGSize) -> CGRect {
            CGRect(x: bounds.maxX - margin - size.width, y: bounds.minY + margin, width: size.width, height: size.height)
        }
        switch shape {
        case .hidden: return []
        case .drop: return [corner(drop)]
        case .pile: return [corner(pile)]
        case .open:
            let bottom = bounds.minY + margin + (beside ? 0 : pile.height + gap)
            let right = bounds.maxX - margin - (beside ? pile.width + gap : 0)
            return [corner(pile), CGRect(x: right - listWidth, y: bottom, width: listWidth,
                                         height: max(0, bounds.maxY - margin - bottom))]
        }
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

    var body: some View {
        let layout = state.isBeside ? AnyLayout(HStackLayout(alignment: .bottom, spacing: ShelfLayout.gap))
                                    : AnyLayout(VStackLayout(alignment: .trailing, spacing: ShelfLayout.gap))
        layout {
            if state.shape == .open {
                list.transition(.scale(scale: 0.9, anchor: .bottomTrailing).combined(with: .opacity))
            }
            switch state.shape {
            case .hidden: EmptyView()
            case .drop: dropZone.transition(.scale(scale: 0.9, anchor: .bottomTrailing).combined(with: .opacity))
            case .pile, .open:
                ShelfPile(shelf: shelf, state: state, actions: actions)
                    .transition(.scale(scale: 0.8, anchor: .bottomTrailing).combined(with: .opacity))
            }
        }
        .padding(ShelfLayout.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
    }

    private var tint: Color { Color(nsColor: state.tint) }

    private var dropZone: some View {
        VStack(spacing: 7) {
            Image(systemName: "tray.and.arrow.down").font(.system(size: 24, weight: .regular))
            Text(L("Add to Shelf")).font(.system(size: 12, weight: .semibold))
        }
        .foregroundStyle(state.isTargeted ? tint : Color.secondary)
        .frame(width: ShelfLayout.drop.width, height: ShelfLayout.drop.height)
        .shelfSurface(radius: 18, highlight: state.isTargeted ? tint : nil)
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
                .frame(maxHeight: CGFloat(min(shelf.items.count, ShelfLayout.visibleRows)) * ShelfLayout.rowHeight)
                // The arrow keys can select an item that's scrolled out of view
                .onChange(of: state.selected) { selected in
                    if let selected { withAnimation { scroller.scrollTo(selected) } }
                }
            }
            HStack(spacing: 8) {
                button(L("Move Here"), symbol: "folder", filled: true,
                       help: L("Moves these items to the current folder and takes them off the shelf")) { actions.transfer(false) }
                button(L("Copy"), symbol: "doc.on.doc", filled: false,
                       help: L("Copies these items to the current folder. They stay on the shelf.")) { actions.transfer(true) }
            }
            .padding(.top, 10)
        }
        .padding(10)
        .frame(width: ShelfLayout.listWidth)
        .shelfSurface(radius: 16)
    }

    private var header: some View {
        HStack(spacing: 8) {
            if let notice = shelf.notice {
                Text(notice).font(.system(size: 11)).foregroundStyle(.orange).lineLimit(2).minimumScaleFactor(0.8).help(notice)
            } else {
                Text(L("Shelf")).font(.system(size: 13, weight: .bold))
            }
            Spacer(minLength: 8)
            Button(L("Clear Shelf"), action: actions.clear)
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize()
                .help(L("Takes everything off the shelf. The files aren't deleted."))
        }
        .padding(.horizontal, 8)
        .frame(height: 26, alignment: .top)
    }

    private func button(_ title: String, symbol: String, filled: Bool, help: String, action: @escaping () -> Void) -> some View {
        let enabled = !shelf.available.isEmpty
        return Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(filled ? Color.white : Color.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(filled ? tint : Color.primary.opacity(0.08)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.4)
        .disabled(!enabled)
        .help(help)
    }
}

/// The last few items on top of each other, with the number of all of them. Dragging it takes everything along.
private struct ShelfPile: View {
    @ObservedObject var shelf: Shelf
    @ObservedObject var state: ShelfViewState
    let actions: ShelfContent.Actions
    @State private var hovering = false

    private static let size: CGFloat = 54
    /// From the top item down
    private static let poses: [(angle: Double, x: CGFloat, y: CGFloat)] = [(-3, 0, 1), (10, 12, -1), (-13, -13, 1)]

    var body: some View {
        let items = shelf.items.filter { !shelf.isMissing($0) }
        let shown = Array((items.isEmpty ? shelf.items : items).suffix(3))
        ZStack {
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                let pose = Self.poses[shown.count - 1 - index]
                ShelfThumbnail(image: shelf.image(for: item), isThumbnail: shelf.thumbnails[item.path] != nil, size: Self.size, framed: true)
                    .shadow(color: .black.opacity(0.22), radius: 2.5, y: 1.5)
                    .rotationEffect(.degrees(shown.count == 1 ? 0 : pose.angle))
                    .offset(x: shown.count == 1 ? 0 : pose.x, y: pose.y + 3)
                    .transition(.scale(scale: 1.3).combined(with: .opacity))
            }
        }
        .saturation(items.isEmpty ? 0 : 1)
        .opacity(items.isEmpty ? 0.45 : 1)
        .frame(width: ShelfLayout.pile.width, height: ShelfLayout.pile.height)
        .background {
            if state.shape == .open || state.isTargeted || hovering {
                Color.clear.shelfSurface(radius: 18, highlight: state.isTargeted ? Color(nsColor: state.tint) : nil)
            }
        }
        .overlay(alignment: .topTrailing) {
            Text("\(shelf.items.count)")
                .font(.system(size: 12, weight: .bold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .frame(minWidth: 22, minHeight: 22)
                .background(Capsule().fill(Color(nsColor: state.tint)))
                .overlay(Capsule().inset(by: -1).stroke(Color(nsColor: .textBackgroundColor), lineWidth: 2))
                .padding(.top, 10)
                .padding(.trailing, 6)
        }
        .overlay(ShelfDragHandle(
            items: { [shelf] in shelf.available.map { (url: $0, icon: shelf.icons[$0.path]) } },
            onClick: actions.toggle,
            menu: actions.pileMenu,
            toolTip: L("Click to see what's on the shelf. Drag to take everything out."),
            label: L("Shelf") + ", " + L("%ld items", shelf.items.count)))
        .onHover { hovering = $0 }
        .animation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.75),
                   value: shelf.items.map(\.path))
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
                ShelfThumbnail(image: image, isThumbnail: isThumbnail, size: 28, framed: false)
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
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(selected ? tint.opacity(0.25) : hovering ? Color.primary.opacity(0.06) : Color.clear))
        .onHover { hovering = $0 }
    }

    private var shortPath: String { (item.path as NSString).abbreviatingWithTildeInPath }
}

private struct ShelfThumbnail: View {
    let image: NSImage?
    /// A picture of the contents, which gets its corners rounded; icons have their own shape
    let isThumbnail: Bool
    let size: CGFloat
    /// A white edge, so pictures on top of each other stay apart
    let framed: Bool

    var body: some View {
        Group {
            if let image, isThumbnail {
                let shape = RoundedRectangle(cornerRadius: size / 14, style: .continuous)
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                    .clipShape(shape)
                    .padding(framed ? 2 : 0)
                    .background { if framed { shape.fill(.white) } }
                    .overlay(shape.strokeBorder(Color.black.opacity(0.2), lineWidth: 0.5))
            } else if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "doc").font(.system(size: size * 0.6)).foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
    }
}

private extension View {
    /// A floating card. Opaque, and only the card casts the shadow: through a see-through one, the shadow of everything on it would turn it gray.
    func shelfSurface(radius: CGFloat, highlight: Color? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(shape.fill(highlight?.opacity(0.14) ?? Color.primary.opacity(0.03)))
            .background(shape.fill(Color(nsColor: .textBackgroundColor)).shadow(color: .black.opacity(0.2), radius: 7, y: 3))
            .overlay(shape.strokeBorder(highlight ?? Color.primary.opacity(0.1), lineWidth: highlight == nil ? 0.5 : 2))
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
