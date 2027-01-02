import AppKit
import Combine
import Quartz
import SwiftUI

/// The file area on the right: a rounded card with navigation and the path at the top, a list (NSTableView) or icons (NSCollectionView) in the middle,
/// and a status capsule floating at the bottom.
final class FileContentViewController: NSViewController {
    let model: BrowserModel
    let chrome: ChromeState
    let dragCache = DragCache()
    /// Items currently shown in the preview panel (updated when it starts controlling and when the selection changes)
    private var previewURLs: [URL] = []
    private var levelBeforePreview: NSWindow.Level?
    private let cardView = CardView()
    /// Width available to the status bar (the file area width); when narrow, the status bar uses a shorter wording
    private let pillSpace = PillSpace()
    private weak var pill: NSView?
    private var pillCenter: NSLayoutConstraint?
    /// Preview column on the right (can be turned off in Settings; collapses automatically when the file area is too narrow)
    private lazy var previewHost = NSHostingView(rootView: PreviewPanelContainer(model: model))
    private lazy var previewWidth = previewHost.widthAnchor.constraint(equalToConstant: 0)
    /// Where previewWidth is heading (its constant is mid-way while it animates)
    private var previewTargetWidth: CGFloat = -1
    private var previewObserver: NSObjectProtocol?
    private var cardFrameObserver: NSObjectProtocol?
    private var tableFrameObserver: NSObjectProtocol?
    private let dropOverlay = DropZoneOverlay()
    private var leadingInset: NSLayoutConstraint?
    private var trailingInset: NSLayoutConstraint?

    private var rows: [FileItem] = [] {
        didSet { rowIndex = Dictionary(rows.enumerated().map { ($1.url, $0) }, uniquingKeysWith: { a, _ in a }) }
    }
    /// URL → row index, so syncing the selection doesn't scan the whole list every time
    private var rowIndex: [URL: Int] = [:]
    private var shownDisplayVersion = -1
    private var shownSizesVersion = -1
    private var shownTagsVersion = -1
    private let tableView = FileTableView()
    private let tableScroll = NSScrollView()
    private let collectionView = FileCollectionView()
    private let gridScroll = NSScrollView()
    private let emptyLabel = PassthroughLabel(labelWithString: "")
    private var placeholderHost: NSHostingView<ContentPlaceholder>?
    private let contextMenu = NSMenu()
    private var cancellable: AnyCancellable?
    private var refreshScheduled = false
    private var applyingSelection = false
    private var shownPreviewSelection: Set<URL> = []
    private var applyingSort = false
    private var shownMode: BrowserViewMode?
    private var shownPath: String?
    private var shownIconSize: Double = 0
    private var menuTargetIndex = -1
    /// Picker for the "Share" submenu in the context menu; must be retained while the menu is open
    private var sharePicker: NSSharingServicePicker?

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.doesRelativeDateFormatting = true
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    private static let sizeFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowsNonnumericFormatting = false
        return f
    }()

    static func formatSize(_ size: Int64) -> String { sizeFormatter.string(fromByteCount: size) }

    deinit {
        if let previewObserver { NotificationCenter.default.removeObserver(previewObserver) }
        if let cardFrameObserver { NotificationCenter.default.removeObserver(cardFrameObserver) }
        if let tableFrameObserver { NotificationCenter.default.removeObserver(tableFrameObserver) }
    }

    init(model: BrowserModel, chrome: ChromeState) {
        self.model = model
        self.chrome = chrome
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    var activeView: NSView { model.viewMode == .list ? tableView : collectionView }

    // MARK: - Building the view

    /// Distance between the card and the window edge
    private static let cardInset: CGFloat = 8
    /// The status capsule floats over the list, so leave some space at the bottom so the last row isn't covered
    private static let pillClearance: CGFloat = 40

    override func loadView() {
        let root = NSView()
        view = root

        setUpTable()
        setUpGrid()

        emptyLabel.textColor = .tertiaryLabelColor
        emptyLabel.font = .systemFont(ofSize: 13)
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true

        let shadow = CardShadowView()
        let card = cardView
        let header = NSHostingView(rootView: ContentHeader(model: model, chrome: chrome))
        header.sizingOptions = []
        let pill = NSHostingView(rootView: StatusPill(model: model, space: pillSpace))
        let preview = previewHost
        preview.sizingOptions = []
        pill.sizingOptions = [.intrinsicContentSize]
        let pillCenter = pill.centerXAnchor.constraint(equalTo: tableScroll.centerXAnchor)
        self.pill = pill
        self.pillCenter = pillCenter

        shadow.translatesAutoresizingMaskIntoConstraints = false
        card.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(shadow)
        shadow.addSubview(card)
        for v in [tableScroll, gridScroll, emptyLabel, preview, header, pill] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(v)
        }
        let inset = Self.cardInset
        let leading = shadow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: inset)
        let trailing = shadow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -inset)
        leadingInset = leading
        trailingInset = trailing
        NSLayoutConstraint.activate([
            // Ignore the safe area: the card extends to the top edge of the window, and the title bar is transparent
            shadow.topAnchor.constraint(equalTo: root.topAnchor, constant: inset),
            leading,
            trailing,
            shadow.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -inset),
            card.topAnchor.constraint(equalTo: shadow.topAnchor),
            card.leadingAnchor.constraint(equalTo: shadow.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: shadow.trailingAnchor),
            card.bottomAnchor.constraint(equalTo: shadow.bottomAnchor),
            header.topAnchor.constraint(equalTo: card.topAnchor),
            header.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: ContentHeader.height),
            // The status bar is centered within the file area (excluding the preview column)
            pillCenter,
            pill.widthAnchor.constraint(lessThanOrEqualTo: tableScroll.widthAnchor),
            preview.topAnchor.constraint(equalTo: header.bottomAnchor),
            preview.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            preview.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            previewWidth,
            pill.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            emptyLabel.centerXAnchor.constraint(equalTo: tableScroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: tableScroll.centerYAnchor),
        ])
        for scroll in [tableScroll, gridScroll] {
            scroll.automaticallyAdjustsContentInsets = false
            scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: Self.pillClearance, right: 0)
            NSLayoutConstraint.activate([
                scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
                scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor),
                scroll.trailingAnchor.constraint(equalTo: preview.leadingAnchor),
                scroll.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            ])
        }

        dropOverlay.isHidden = true
        root.addSubview(dropOverlay)

        contextMenu.delegate = self
        contextMenu.autoenablesItems = false
        tableView.menu = contextMenu
        collectionView.menu = contextMenu

        cancellable = model.objectWillChange.sink { [weak self] _ in self?.scheduleRefresh() }
        previewObserver = NotificationCenter.default.addObserver(
            forName: .previewPanelPreferenceChanged, object: nil, queue: .main) { [weak self] _ in
            self?.updatePreviewVisibility()
            self?.view.needsLayout = true
        }
        // viewDidLayout doesn't always run when the pane is resized from outside (e.g. closing a split widens this pane),
        // so also refit the columns and the preview column whenever the card's size changes
        cardView.postsFrameChangedNotifications = true
        cardFrameObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: cardView, queue: .main) { [weak self] _ in
            self?.updatePreviewVisibility()
            // The table's own frame follows in the same layout pass; fit once it has settled
            DispatchQueue.main.async { self?.fitNameColumn() }
        }
        // The preview column sliding in or out changes only the width of the files
        tableScroll.postsFrameChangedNotifications = true
        tableFrameObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: tableScroll, queue: .main) { [weak self] _ in
            DispatchQueue.main.async { self?.updatePillSpace() }
        }
        refresh()
    }

    // MARK: - Split view

    /// In a split view, the inset on the side between the two cards is smaller, so the gap isn't wider than the window edge
    func setCardInsets(leading: CGFloat, trailing: CGFloat) {
        _ = view
        leadingInset?.constant = leading
        trailingInset?.constant = -trailing
    }

    static var cardInsetValue: CGFloat { cardInset }

    /// Inset on the side between the two panes
    static let splitGapInset: CGFloat = 3

    override func viewDidLayout() {
        super.viewDidLayout()
        updatePreviewVisibility()
        fitNameColumn()
        updatePillSpace()
    }

    /// The capsule is centered, so what the shelf's pile takes on the right is missing on the left too.
    /// The open list takes more: the capsule moves to the middle of what's left, or away when that's too little.
    private func updatePillSpace() {
        let beside = tableScroll.frame.width - shelfListClearance
        let width = shelfListClearance > 0 ? beside : tableScroll.frame.width - 2 * shelfClearance
        pill?.isHidden = shelfListClearance > 0 && beside < 120
        if abs(pillSpace.width - width) >= 1 { pillSpace.width = width }
    }

    /// The files, without the header's and the preview column's width
    var fileArea: NSView {
        _ = view
        return tableScroll
    }

    /// Width the shelf's open list covers; 0 when it's closed
    var shelfListClearance: CGFloat = 0 {
        didSet {
            guard shelfListClearance != oldValue else { return }
            pillCenter?.constant = -shelfListClearance / 2
            updatePillSpace()
        }
    }

    /// Width the shelf's pile covers in the bottom right corner; 0 when it isn't here
    var shelfClearance: CGFloat = 0 {
        didSet {
            guard shelfClearance != oldValue else { return }
            // The last files can be scrolled clear of it
            let bottom = shelfClearance > 0 ? ShelfLayout.pile.height + ShelfLayout.margin : Self.pillClearance
            for scroll in [tableScroll, gridScroll] { scroll.contentInsets.bottom = bottom }
            updatePillSpace()
        }
    }

    /// Column widths are shared by all windows and stored in settings; in narrower places (one pane of a split view, with the preview column open)
    /// keeping the big window's name column width would push other columns off screen. Let the name column fill the remaining width, keeping the user's widths for the others.
    /// When even that isn't enough (a narrow split pane), columns are hidden in this order until the name column fits, and come back once there's room.
    private func fitNameColumn() {
        guard let name = tableView.tableColumns.first(where: { $0.identifier.rawValue == SortKey.name.rawValue }) else { return }
        // The inset table style pads both sides of the columns; measure it from where the leftmost column starts
        let padding = tableView.tableColumns.indices
            .filter { !tableView.tableColumns[$0].isHidden }
            .map { tableView.rect(ofColumn: $0).minX }.min() ?? 0
        let available = tableScroll.contentView.bounds.width - 2 * max(0, padding)
        guard available > 0 else { return }
        let dropOrder: [SortKey] = [.kind, .size, .modified]
        let optional = dropOrder.compactMap { key in tableView.tableColumns.first { $0.identifier.rawValue == key.rawValue } }
        // Start with every column shown and drop the least important until the name column gets at least its minimum width
        var shown = optional
        func nameWidth(_ shown: [NSTableColumn]) -> CGFloat {
            let others = shown.reduce(0) { $0 + $1.width }
            let spacing = tableView.intercellSpacing.width * CGFloat(shown.count + 1)
            return floor(available - others - spacing)
        }
        while nameWidth(shown) < Self.comfortableNameWidth, !shown.isEmpty { shown.removeFirst() }
        for column in optional {
            let hide = !shown.contains { $0 === column }
            if column.isHidden != hide { column.isHidden = hide }
        }
        let target = max(name.minWidth, nameWidth(shown))
        if abs(name.width - target) >= 1 { name.width = target }
    }

    /// Below this the name column starts hiding other columns (names would otherwise be cut to a few characters)
    private static let comfortableNameWidth: CGFloat = 150

    private var pendingPreviewUpdate: DispatchWorkItem?

    /// After a click, the preview column waits out the double-click interval and any held mouse button: sliding in right away
    /// reflows the files, so the second click of a double-click (or a drag, or a rubber-band selection) would land on another item
    private func schedulePreviewVisibility() {
        pendingPreviewUpdate?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if NSEvent.pressedMouseButtons != 0 { self.schedulePreviewVisibility() } else { self.updatePreviewVisibility() }
        }
        pendingPreviewUpdate = work
        DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: work)
    }

    /// The preview column slides in only while something is selected: with nothing selected it just said "select an item"
    /// and took a quarter of the window from the files.
    private func updatePreviewVisibility() {
        let visible = PreviewPanelPreference.isEnabled && cardView.bounds.width >= PreviewPanelPreference.minimumCardWidth
            && !model.selection.isEmpty
        let width = visible ? PreviewPanelPreference.width : 0
        guard previewTargetWidth != width else { return }
        let firstTime = previewTargetWidth < 0
        previewTargetWidth = width
        let animate = !firstTime && view.window?.isVisible == true && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if visible {
            previewHost.isHidden = false
            previewHost.rootView = PreviewPanelContainer(model: model)
        }
        let finish = { [weak self] in
            guard let self, self.previewTargetWidth == 0 else { return }
            self.previewHost.isHidden = true
            // While hidden, don't let the preview keep recomputing on every selection or size update (expensive with 20,000 files selected)
            self.previewHost.rootView = PreviewPanelContainer(model: nil)
        }
        guard animate else {
            previewWidth.constant = width
            if !visible { finish() }
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            context.allowsImplicitAnimation = true
            previewWidth.animator().constant = width
            view.layoutSubtreeIfNeeded()
        }, completionHandler: { if !visible { finish() } })
    }

    func setTransparency(_ value: Double) {
        _ = view
        cardView.transparency = CGFloat(value)
    }

    func setPaneFocused(_ focused: Bool, color: NSColor) {
        cardView.focusColor = focused ? color : nil
    }

    /// While dragging a sidebar folder, marks on the card where it will go when dropped; nil hides it
    func showDropZone(_ zone: PaneDropZone?) {
        guard let zone else {
            dropOverlay.isHidden = true
            return
        }
        let inset = Self.cardInset
        var card = view.bounds.insetBy(dx: 0, dy: inset)
        card.origin.x = leadingInset?.constant ?? inset
        card.size.width = view.bounds.width - card.origin.x + (trailingInset?.constant ?? -inset)
        var frame = card
        switch zone {
        case .splitLeading: frame.size.width = card.width / 2
        case .splitTrailing: frame.size.width = card.width / 2; frame.origin.x = card.midX
        case .replace: break
        }
        dropOverlay.title = zone.title
        dropOverlay.color = chrome.theme.nsColor
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = dropOverlay.isHidden ? 0 : 0.15
            ctx.allowsImplicitAnimation = true
            dropOverlay.frame = frame.insetBy(dx: 6, dy: 6)
        }
        dropOverlay.isHidden = false
    }

    // MARK: - In-place renaming (Return, same as Finder)

    private var renaming: (url: URL, field: NSTextField, original: String, inList: Bool)?
    /// The icon view cell being renamed. Kept directly: after scrolling mid-rename, looking it up by position may not find the same cell,
    /// and that cell would stay stuck in editing mode and later be used to show another file
    private weak var renamingGridItem: FileGridItem?
    private var renameCancelled = false
    private var refreshDeferred = false

    func beginInlineRename(_ url: URL? = nil) {
        guard renaming == nil, let url = url ?? targetURLs().first,
              let index = rows.firstIndex(where: { $0.url == url }) else { return }
        var field: NSTextField?
        if model.viewMode == .list {
            tableView.scrollRowToVisible(index)
            let column = tableView.column(withIdentifier: NSUserInterfaceItemIdentifier(SortKey.name.rawValue))
            if column >= 0, let cell = tableView.view(atColumn: column, row: index, makeIfNecessary: true) as? NSTableCellView,
               let f = cell.textField {
                f.isEditable = true
                f.isSelectable = true
                f.drawsBackground = true
                f.backgroundColor = .textBackgroundColor
                f.textColor = .labelColor
                field = f
            }
        } else {
            let indexPath = IndexPath(item: index, section: 0)
            collectionView.scrollToItems(at: [indexPath], scrollPosition: .nearestHorizontalEdge)
            collectionView.layoutSubtreeIfNeeded()
            let item = collectionView.item(at: indexPath) as? FileGridItem
            renamingGridItem = item
            // Before this cell is reused to show another file after scrolling mid-rename: cancel the rename first,
            // or pressing Return would read another file's name, and write the name into another file's cell
            item?.onReuseWhileEditing = { [weak self] in self?.cancelInlineRename() }
            field = item?.setEditing(true)
        }
        guard let field, let window = view.window else { renameSelection([url]); return }
        renaming = (url, field, field.stringValue, model.viewMode == .list)
        renameCancelled = false
        field.delegate = self
        window.makeFirstResponder(field)
        // Like Finder, only select the part before the file extension
        if let editor = field.currentEditor() {
            let name = field.stringValue as NSString
            let ext = name.pathExtension
            let isFolder = rows[index].isDirectory
            let length = (ext.isEmpty || isFolder) ? name.length : name.length - ext.count - 1
            editor.selectedRange = NSRange(location: 0, length: max(0, length))
        }
    }

    private func cancelInlineRename() {
        guard renaming != nil else { return }
        renameCancelled = true
        finishInlineRename()
    }

    private func finishInlineRename() {
        guard let (url, field, original, inList) = renaming else { return }
        renaming = nil
        let newName = field.stringValue
        field.delegate = nil
        // By the mode the rename started in, not the current one: switching view mode mid-rename ends editing,
        // and the table's name field must still be put back (otherwise it stays editable with a white background)
        if inList {
            field.isEditable = false
            field.isSelectable = false
            field.drawsBackground = false
        } else {
            renamingGridItem?.onReuseWhileEditing = nil
            _ = renamingGridItem?.setEditing(false)
            renamingGridItem = nil
        }
        // If the rename didn't happen (cancelled, name taken, contains "/"…), restore the original name so an unapplied name doesn't linger;
        // on success keep the new name until the refresh (so it doesn't flash back to the old name)
        let renamed = !renameCancelled && newName != original && model.rename(url, to: newName)
        if !renamed { field.stringValue = original }
        if refreshDeferred {
            refreshDeferred = false
            refresh()
        }
        focusFileView()
    }

    private func setUpTable() {
        // No zebra stripes; the selected row uses an inset rounded background
        tableView.style = .inset
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.backgroundColor = .clear
        tableView.allowsMultipleSelection = true
        tableView.allowsEmptySelection = true
        tableView.allowsColumnReordering = true
        tableView.allowsColumnResizing = true
        tableView.rowSizeStyle = .custom
        tableView.rowHeight = 28
        tableView.intercellSpacing = NSSize(width: 10, height: 0)
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.gridStyleMask = []
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(tableDoubleClicked(_:))
        tableView.registerForDraggedTypes([.fileURL])
        tableView.setDraggingSourceOperationMask(.every, forLocal: false)
        tableView.setDraggingSourceOperationMask([.move, .copy], forLocal: true)
        tableView.draggingDestinationFeedbackStyle = .regular

        func column(_ key: SortKey, width: CGFloat, min: CGFloat) -> NSTableColumn {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(key.rawValue))
            c.title = key.title
            c.width = width
            c.minWidth = min
            c.sortDescriptorPrototype = NSSortDescriptor(key: key.rawValue, ascending: key != .modified && key != .size)
            if key == .size { c.headerCell.alignment = .right }
            return c
        }
        tableView.addTableColumn(column(.name, width: 300, min: 140))
        tableView.addTableColumn(column(.modified, width: 150, min: 100))
        tableView.addTableColumn(column(.size, width: 90, min: 60))
        tableView.addTableColumn(column(.kind, width: 130, min: 70))
        // The default column widths changed, so use a new name to avoid reusing widths saved by older versions
        tableView.autosaveName = "Perspace.fileTable.v2"
        tableView.autosaveTableColumns = true

        // Type-to-select is handled by handleKey itself (consistent between list and icon views, and so it works with Space for Quick Look)
        tableView.allowsTypeSelect = false
        tableView.onKey = { [weak self] in self?.handleKey($0) ?? false }
        tableView.onMenu = { [weak self] in self?.menuTargetIndex = $0 }

        tableScroll.documentView = tableView
        tableScroll.verticalScroller = SlimScroller()
        tableScroll.hasVerticalScroller = true
        tableScroll.autohidesScrollers = true
        tableScroll.borderType = .noBorder
        tableScroll.drawsBackground = false
    }

    private func setUpGrid() {
        let layout = NSCollectionViewFlowLayout()
        layout.sectionInset = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        layout.minimumInteritemSpacing = 6
        layout.minimumLineSpacing = 10
        collectionView.collectionViewLayout = layout
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = true
        collectionView.allowsEmptySelection = true
        collectionView.backgroundColors = [.clear]
        collectionView.register(FileGridItem.self, forItemWithIdentifier: FileGridItem.id)
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.registerForDraggedTypes([.fileURL])
        collectionView.setDraggingSourceOperationMask(.every, forLocal: false)
        collectionView.setDraggingSourceOperationMask([.move, .copy], forLocal: true)
        collectionView.onKey = { [weak self] in self?.handleKey($0) ?? false }
        collectionView.onDoubleClick = { [weak self] index in
            guard let self, self.rows.indices.contains(index) else { return }
            self.model.open([self.rows[index].url])
        }
        collectionView.onMenu = { [weak self] in self?.menuTargetIndex = $0 }

        gridScroll.documentView = collectionView
        gridScroll.verticalScroller = SlimScroller()
        gridScroll.hasVerticalScroller = true
        gridScroll.autohidesScrollers = true
        gridScroll.borderType = .noBorder
        gridScroll.drawsBackground = false
    }

    // MARK: - Syncing with the model

    private func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.refreshScheduled = false
            self?.refresh()
        }
    }

    private var shownSelectionVersion = -1

    /// Rows whose contents changed while the list itself stayed the same items in the same order; nil if items were added, removed or reordered
    static func changedRows(from old: [FileItem], to new: [FileItem]) -> IndexSet? {
        guard old.count == new.count else { return nil }
        var changed = IndexSet()
        for i in old.indices {
            guard old[i].url == new[i].url else { return nil }
            if old[i] != new[i] { changed.insert(i) }
        }
        return changed
    }

    private func refresh() {
        // A selection made with the keyboard shows the preview right away; one made with the mouse waits (see schedulePreviewVisibility)
        if NSApp.currentEvent?.type == .keyDown { updatePreviewVisibility() } else { schedulePreviewVisibility() }
        // Don't reload the list while renaming, or the field being edited would be replaced
        if renaming != nil {
            refreshDeferred = true
            return
        }
        updatePlaceholder()

        let mode = model.viewMode
        let modeChanged = mode != shownMode
        if modeChanged {
            shownMode = mode
            tableScroll.isHidden = mode != .list
            gridScroll.isHidden = mode != .icons
        }

        // Decide by "which folder the displayed items were read from", not the tab's path:
        // the tab's path changes immediately, before the new folder finishes loading, so scroll position and selection would be applied to the old list
        let pathChanged = model.displayedPath != shownPath
        shownPath = model.displayedPath
        // Decide by version number, instead of comparing the whole list item by item every time (e.g. on every selection click)
        let rowsChanged = model.displayVersion != shownDisplayVersion
        // Same items in the same order, only some contents changed (a file being written): redraw just those rows
        var changedRows: IndexSet?
        if rowsChanged {
            shownDisplayVersion = model.displayVersion
            if !pathChanged { changedRows = Self.changedRows(from: rows, to: model.displayItems) }
            rows = model.displayItems
        }
        let partial = changedRows.map { !modeChanged && $0.count <= 200 } ?? false
        let sizesChanged = model.sizesVersion != shownSizesVersion
        shownSizesVersion = model.sizesVersion

        let tagsChanged = model.tagsVersion != shownTagsVersion
        shownTagsVersion = model.tagsVersion

        let iconSizeChanged = model.iconSize != shownIconSize
        shownIconSize = model.iconSize

        if mode == .list {
            if partial, let changedRows {
                tableView.reloadData(forRowIndexes: changedRows, columnIndexes: IndexSet(integersIn: 0..<tableView.numberOfColumns))
            } else if rowsChanged || modeChanged {
                // When a reload reduces the row count, the table drops out-of-range selections itself and notifies; that isn't a user change, so don't write it back
                applyingSelection = true
                tableView.reloadData()
                applyingSelection = false
            } else if sizesChanged {
                // Only redraw the size column of visible rows
                let col = tableView.column(withIdentifier: NSUserInterfaceItemIdentifier(SortKey.size.rawValue))
                let visible = tableView.rows(in: tableView.visibleRect)
                if col >= 0, visible.length > 0 {
                    tableView.reloadData(forRowIndexes: IndexSet(integersIn: visible.location..<NSMaxRange(visible)),
                                         columnIndexes: [col])
                }
            }
            if tagsChanged && (partial || !(rowsChanged || modeChanged)) { updateVisibleTags() }
            syncSortIndicator()
        } else {
            if partial, let changedRows {
                collectionView.reloadItems(at: Set(changedRows.map { IndexPath(item: $0, section: 0) }))
            } else if rowsChanged || modeChanged {
                updateGridLayout()
                applyingSelection = true
                collectionView.reloadData()
                applyingSelection = false
            } else {
                if iconSizeChanged {
                    // Dragging the size slider comes through here on every tick: only adjust layout and visible cells, don't reload everything
                    updateGridLayout()
                    collectionView.collectionViewLayout?.invalidateLayout()
                    let size = CGFloat(model.iconSize)
                    for indexPath in collectionView.indexPathsForVisibleItems() where rows.indices.contains(indexPath.item) {
                        let item = rows[indexPath.item]
                        (collectionView.item(at: indexPath) as? FileGridItem)?.configure(item, iconSize: size, tags: model.tags(of: item))
                    }
                }
                if tagsChanged && !iconSizeChanged { updateVisibleTags() }
            }
        }

        // Re-sync the selection only when it (or what it indexes into) changed. This method also runs for every folder-size batch,
        // tag batch and icon-slider tick; with 20,000 items selected, rebuilding and comparing the whole index set each time is wasted work.
        let selectionChanged = model.selectionVersion != shownSelectionVersion
        shownSelectionVersion = model.selectionVersion
        if selectionChanged || rowsChanged || modeChanged || pathChanged {
            applySelectionFromModel(scroll: pathChanged || modeChanged)
        }
        if pathChanged { scrollToTopUnlessSelected() }

        let kindColumn = tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(SortKey.kind.rawValue))
        let kindTitle = model.isDeepSearch ? L("Locations") : SortKey.kind.title
        if kindColumn?.title != kindTitle { kindColumn?.title = kindTitle }
        if model.isDeepSearch {
            emptyLabel.stringValue = model.isSearching ? L("Searching…")
                : L("No results for “%2$@” in “%1$@” and its subfolders", model.currentTitle, model.filter)
        } else {
            emptyLabel.stringValue = model.accessDenied
                ? L("You don't have permission to read this folder. You can allow Perspace access in System Settings › Privacy & Security.")
                : (model.filter.isEmpty ? L("This folder is empty") : L("No items match “%@”", model.filter))
        }
        emptyLabel.isHidden = !rows.isEmpty || !model.hasLoaded || model.missingPath != nil || model.tabs.isEmpty

        // Only reload the preview window when the items or selection actually changed (otherwise every size or tag update flickers and restarts videos)
        // Only the pane that controls the preview panel may reload it: in a split view, changes in the other pane must not restart a video playing here
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible,
           panel.dataSource === self, rowsChanged || model.selection != shownPreviewSelection {
            previewURLs = targetURLs()
            panel.reloadData()
        }
        shownPreviewSelection = model.selection
    }

    /// After tags finish loading in the background, update only the dots in visible cells instead of reloading the whole list
    private func updateVisibleTags() {
        if model.viewMode == .list {
            let col = tableView.column(withIdentifier: NSUserInterfaceItemIdentifier(SortKey.name.rawValue))
            let visible = tableView.rows(in: tableView.visibleRect)
            guard col >= 0, visible.length > 0 else { return }
            for row in visible.location..<NSMaxRange(visible) where rows.indices.contains(row) {
                (tableView.view(atColumn: col, row: row, makeIfNecessary: false) as? FileNameCell)?.tagDots.tags = model.tags(of: rows[row])
            }
        } else {
            for indexPath in collectionView.indexPathsForVisibleItems() where rows.indices.contains(indexPath.item) {
                (collectionView.item(at: indexPath) as? FileGridItem)?.setTags(model.tags(of: rows[indexPath.item]))
            }
        }
    }

    private func updatePlaceholder() {
        let state: ContentPlaceholder.Kind?
        if model.tabs.isEmpty {
            state = .noFolders
        } else if let missing = model.missingPath {
            state = .missing(missing)
        } else if let slow = model.slowLoadPath {
            state = .loading(slow)
        } else {
            state = nil
        }
        // While a slow folder loads, the previous folder's files would look like its contents
        let loading = model.slowLoadPath != nil && model.missingPath == nil
        tableScroll.alphaValue = loading ? 0 : 1
        gridScroll.alphaValue = loading ? 0 : 1
        if let state {
            let view = ContentPlaceholder(kind: state, model: model)
            if let host = placeholderHost {
                host.rootView = view
            } else {
                let host = NSHostingView(rootView: view)
                host.translatesAutoresizingMaskIntoConstraints = false
                self.view.addSubview(host)
                NSLayoutConstraint.activate([
                    host.topAnchor.constraint(equalTo: tableScroll.topAnchor),
                    host.bottomAnchor.constraint(equalTo: tableScroll.bottomAnchor),
                    host.leadingAnchor.constraint(equalTo: tableScroll.leadingAnchor),
                    host.trailingAnchor.constraint(equalTo: tableScroll.trailingAnchor),
                ])
                placeholderHost = host
            }
            placeholderHost?.isHidden = false
        } else {
            placeholderHost?.isHidden = true
        }
    }

    private func updateGridLayout() {
        guard let layout = collectionView.collectionViewLayout as? NSCollectionViewFlowLayout else { return }
        let size = CGFloat(model.iconSize)
        layout.itemSize = NSSize(width: max(size + 36, 92), height: size + 52)
    }

    private func syncSortIndicator() {
        let wanted = [NSSortDescriptor(key: model.sortKey.rawValue, ascending: model.sortAscending)]
        guard tableView.sortDescriptors.first?.key != wanted[0].key
                || tableView.sortDescriptors.first?.ascending != wanted[0].ascending else { return }
        applyingSort = true
        tableView.sortDescriptors = wanted
        applyingSort = false
    }

    private func indexes(of urls: Set<URL>) -> IndexSet {
        // In order: an index set built from rows in the Set's arbitrary order keeps splitting and merging its ranges
        // (noticeable with 20,000 selected); in order, each row just extends the last range
        IndexSet(urls.compactMap { rowIndex[$0] }.sorted())
    }

    private func applySelectionFromModel(scroll: Bool) {
        let wanted = indexes(of: model.selection)
        applyingSelection = true
        defer { applyingSelection = false }
        if model.viewMode == .list {
            if tableView.selectedRowIndexes != wanted {
                tableView.selectRowIndexes(wanted, byExtendingSelection: false)
            }
            if scroll, let first = wanted.first { tableView.scrollRowToVisible(first) }
        } else {
            let paths = Set(wanted.map { IndexPath(item: $0, section: 0) })
            if collectionView.selectionIndexPaths != paths {
                collectionView.selectionIndexPaths = paths
            }
            if scroll, !paths.isEmpty { collectionView.scrollToItems(at: paths, scrollPosition: .nearestHorizontalEdge) }
        }
    }

    private func scrollToTopUnlessSelected() {
        guard model.selection.isEmpty else { return }
        if model.viewMode == .list {
            if !rows.isEmpty { tableView.scrollRowToVisible(0) }
        } else {
            gridScroll.contentView.scroll(to: .zero)
            gridScroll.reflectScrolledClipView(gridScroll.contentView)
        }
    }

    // MARK: - Selection and actions

    /// Items to act on: the right-clicked item (if it isn't in the selection), otherwise the whole selection.
    func targetURLs(forMenu: Bool = false) -> [URL] {
        if forMenu {
            if menuTargetIndex < 0 { return [] }
            if rows.indices.contains(menuTargetIndex) {
                let clicked = rows[menuTargetIndex].url
                if !model.selection.contains(clicked) { return [clicked] }
            }
        }
        return indexes(of: model.selection).map { rows[$0].url }
    }

    @objc private func tableDoubleClicked(_ sender: Any?) {
        let row = tableView.clickedRow
        guard rows.indices.contains(row) else { return }
        model.open([rows[row].url])
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        // Caps Lock is one of the device-independent flags; with it on, Space and Return would stop matching
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
        if handleTypeSelect(event, flags: flags) { return true }
        switch event.keyCode {
        case 36, 76: // Return: rename (same as Finder)
            guard flags.subtracting([.numericPad, .function]).isEmpty else { return false }
            if model.selection.count == 1 { beginInlineRename() }
            return true
        case 49 where flags.isEmpty: // Space
            toggleQuickLook()
            return true
        case 125 where flags.subtracting(.numericPad).subtracting(.function) == .command: // ⌘↓
            openSelection()
            return true
        case 126 where flags.subtracting(.numericPad).subtracting(.function) == .command: // ⌘↑
            model.goUp()
            return true
        case 51 where flags.contains(.command): // ⌘⌫
            trashSelection()
            return true
        default:
            return false
        }
    }

    // MARK: - Type-to-select

    /// Like Finder: typing the start of a file name selects that item; after a 1-second pause it starts over.
    /// While typing (within 1 second), Space counts as part of the name and doesn't open Quick Look.
    private func handleTypeSelect(_ event: NSEvent, flags: NSEvent.ModifierFlags) -> Bool {
        guard flags.subtracting([.shift, .capsLock, .numericPad, .function]).isEmpty,
              let chars = event.characters, !chars.isEmpty else { return false }
        let now = event.timestamp
        let typing = !typeSelectBuffer.isEmpty && now - typeSelectLastTime < 1
        if !typing { typeSelectBuffer = "" }
        // Only accept printable characters; arrows, Return, Tab, Esc, and Delete go to the normal handling
        let printable = chars.unicodeScalars.allSatisfy { scalar in
            !CharacterSet.controlCharacters.contains(scalar) && !(0xF700...0xF8FF).contains(scalar.value)
        }
        guard printable else { return false }
        if chars == " " && !typing { return false } // A lone Space: Quick Look
        typeSelectBuffer += chars
        typeSelectLastTime = now
        selectFirstItem(matching: typeSelectBuffer)
        return true
    }

    private var typeSelectBuffer = ""
    private var typeSelectLastTime: TimeInterval = 0

    /// Selects the first item whose name starts with prefix; if none, selects the closest item sorted after it (same as Finder)
    private func selectFirstItem(matching prefix: String) {
        guard !rows.isEmpty else { return }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        let index = rows.firstIndex { $0.name.range(of: prefix, options: options.union(.anchored)) != nil }
            ?? rows.indices.filter { rows[$0].name.compare(prefix, options: options.union(.numeric)) == .orderedDescending }
                .min { rows[$0].name.localizedStandardCompare(rows[$1].name) == .orderedAscending }
        guard let index else { return }
        model.selection = [rows[index].url]
        applySelectionFromModel(scroll: true)
    }

    func focusFileView() {
        view.window?.makeFirstResponder(activeView)
    }

    func openSelection() {
        let urls = targetURLs()
        if !urls.isEmpty { model.open(urls) }
    }

    func trashSelection() {
        let urls = targetURLs()
        if !urls.isEmpty { model.trash(urls) }
    }

    func copySelection() {
        let urls = targetURLs()
        if !urls.isEmpty { model.copyFiles(urls) }
    }

    /// ⌘V copies here; ⌥⌘V moves here (same as Finder).
    /// If the clipboard holds a path as text instead of copied files, ⌘V goes there (a file: its folder, with the file selected).
    func pasteFiles(move: Bool = false) {
        let urls = BrowserModel.fileURLs(on: .general)
        if !urls.isEmpty {
            guard let dir = model.currentURL else { return }
            model.transfer(urls, into: dir, copy: !move)
        } else if !move, let text = PathInput.pastedPathText() {
            if !model.goTo(path: text) { NSSound.beep() }
        }
    }

    /// Turns the path bar into a text field (⇧⌘G, ⌘L, or a click on the current folder in the path bar)
    func beginPathEditing() {
        model.isEditingPath = true
    }

    func showInfo() {
        let urls = targetURLs()
        FinderBridge.showInfo(urls.isEmpty ? [model.currentURL].compactMap { $0 } : urls)
    }

    func duplicateSelection() {
        guard let dir = model.currentURL else { return }
        let urls = targetURLs()
        if !urls.isEmpty { model.transfer(urls, into: dir, copy: true) }
    }

    func revealSelection() {
        let urls = targetURLs()
        if !urls.isEmpty { model.reveal(urls) }
    }

    func copySelectionPaths() {
        let urls = targetURLs()
        model.copyPaths(urls.isEmpty ? [model.currentURL].compactMap { $0 } : urls)
    }

    /// Adds the selected folders (or the current folder if nothing is selected) to the workspace
    func addSelectionAsTabs() {
        let dirs = rows.filter { model.selection.contains($0.url) && $0.isDirectory }.map(\.url)
        addAsTabs(dirs.isEmpty ? [model.currentURL].compactMap { $0 } : dirs)
    }

    /// Little Perspace has no tabs of its own: there they open in this desktop's workspace
    private func addAsTabs(_ urls: [URL]) {
        if let little = chrome.little { little.addToWorkspace(urls) } else { model.addTabs(urls) }
    }

    /// Opens the AirDrop window directly (⇧⌘R)
    func airDropSelection() {
        Sharing.airDrop(targetURLs())
    }

    /// System share sheet, anchored below the share button in the top-right of the file area
    func shareSelection(from anchor: NSView? = nil) {
        let urls = targetURLs()
        Sharing.showPicker(for: urls.isEmpty ? [model.currentURL].compactMap { $0 } : urls, relativeTo: anchor ?? activeView)
    }

    func addSelectionToShelf() {
        let urls = targetURLs()
        if !urls.isEmpty { Shelf.shared.add(urls) }
    }

    func compressSelection() {
        let urls = targetURLs()
        if !urls.isEmpty { model.compress(urls) }
    }

    func extractSelection() {
        for url in targetURLs() where FileOperationCenter.isArchive(url) { model.extract(url) }
    }

    /// When searching subfolders: go to the item's containing folder and select it
    func showEnclosingFolder(_ url: URL) {
        let file = url.standardizedFileURL
        model.navigate(to: url.deletingLastPathComponent()) { [weak self] in
            guard let self else { return }
            self.model.selection = Set(self.model.items.filter { $0.url.standardizedFileURL == file }.map(\.url))
        }
    }

    var canPaste: Bool {
        model.currentURL != nil && !BrowserModel.fileURLs(on: .general).isEmpty
    }

    /// Like Finder: immediately creates 「未命名資料夾」 ("untitled folder") and starts renaming
    func newFolder() {
        guard model.currentURL != nil else { return }
        model.createFolder(named: L("untitled folder")) { [weak self] url in
            DispatchQueue.main.async { self?.beginInlineRename(url) }
        }
    }

    /// Dialog-based rename (fallback when in-place editing isn't available)
    func renameSelection(_ urls: [URL]? = nil) {
        guard let window = view.window, let url = (urls ?? targetURLs()).first else { return }
        Prompt.textSheet(on: window, title: L("Rename"), initial: url.lastPathComponent, ok: L("Rename"),
                         selectBaseName: true) { [weak self] name in
            self?.model.rename(url, to: name)
            self?.focusFileView()
        }
    }

    // MARK: - Quick Look

    func toggleQuickLook() {
        let panel = QLPreviewPanel.shared()!
        if QLPreviewPanel.sharedPreviewPanelExists() && panel.isVisible {
            panel.orderOut(nil)
        } else if !targetURLs().isEmpty {
            if chrome.little == nil {
                panel.makeKeyAndOrderFront(nil)
            } else {
                // Little Perspace has the keyboard while another app is active, which the preview panel can't have: keys would go
                // to that app. So the window keeps the keyboard; Space, Esc and the arrow keys work from there.
                panel.orderFrontRegardless()
                view.window?.makeKey()
                panel.updateController() // Otherwise only looked up when the panel becomes key
            }
        }
    }

    /// Closes the preview if it's showing this file area's files; returns whether it was
    @discardableResult
    func closeQuickLook() -> Bool {
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible,
              panel.currentController as? NSViewController === self else { return false }
        panel.orderOut(nil)
        return true
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        previewURLs = targetURLs()
        panel.dataSource = self
        panel.delegate = self
        // Little Perspace floats: keep the preview above it
        if let level = view.window?.level, panel.level < level {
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

// MARK: - List data source

extension FileContentViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let column = tableColumn, rows.indices.contains(row) else { return nil }
        let item = rows[row]
        let key = SortKey(rawValue: column.identifier.rawValue) ?? .name
        if key == .name {
            let cell = tableView.makeView(withIdentifier: FileNameCell.id, owner: nil) as? FileNameCell ?? FileNameCell()
            cell.textField?.stringValue = item.name
            let url = item.url
            cell.representedURL = url
            cell.imageView?.image = IconCache.icon(for: item) { [weak cell] image in
                guard let cell, cell.representedURL == url else { return }
                cell.imageView?.image = image
            }
            cell.alphaValue = item.isHidden ? 0.55 : 1
            cell.tagDots.tags = model.tags(of: item)
            cell.toolTip = item.location.map { $0.isEmpty ? item.name : "\($0)/\(item.name)" } ?? item.name
            return cell
        }
        let cell = tableView.makeView(withIdentifier: FileTextCell.id, owner: nil) as? FileTextCell ?? FileTextCell()
        let field = cell.textField
        field?.alignment = .left
        field?.font = .systemFont(ofSize: 12)
        switch key {
        case .modified:
            field?.stringValue = item.modified.map { Self.dateFormatter.string(from: $0) } ?? "—"
        case .size:
            field?.alignment = .right
            field?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            if let size = model.size(of: item) {
                // An empty folder reads better as a dash than "0 bytes"
                field?.stringValue = size == 0 && item.needsComputedSize ? "—" : Self.formatSize(size)
            } else {
                // Folder sizes aren't computed for search-in-subfolders results (could be thousands of folders, too expensive)
                field?.stringValue = item.needsComputedSize && item.location == nil && !model.isSizeUnavailable(item)
                    ? L("Calculating…") : "—"
            }
        case .kind:
            if let location = item.location {
                // When searching subfolders, this column shows the containing folder
                field?.stringValue = location.isEmpty ? L("(This Folder)") : location
                field?.lineBreakMode = .byTruncatingHead
            } else {
                field?.stringValue = item.isDirectory ? L("Folder") : item.kind
                field?.lineBreakMode = .byTruncatingTail
            }
        case .name:
            break
        }
        cell.alphaValue = item.isHidden ? 0.55 : 1
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !applyingSelection else { return }
        model.selection = Set(tableView.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].url : nil })
        // The table already shows this selection: the refresh that follows needn't map it back to rows and compare
        shownSelectionVersion = model.selectionVersion
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard !applyingSort, let first = tableView.sortDescriptors.first, let key = first.key,
              let sortKey = SortKey(rawValue: key) else { return }
        model.setSort(key: sortKey, ascending: first.ascending)
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        (view.window as? LittlePerspacePanel)?.dragEnded(at: screenPoint)
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        rows.indices.contains(row) ? rows[row].url as NSURL : nil
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        if dropOperation == .on, rows.indices.contains(row), rows[row].isDirectory {
            return dragOperation(info, into: rows[row].url)
        }
        tableView.setDropRow(-1, dropOperation: .on)
        return dragOperation(info, into: model.currentURL)
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        let target = (row >= 0 && rows.indices.contains(row) && rows[row].isDirectory) ? rows[row].url : model.currentURL
        return performDrop(info, into: target)
    }
}

// MARK: - Icon data source

extension FileContentViewController: NSCollectionViewDataSource, NSCollectionViewDelegate {
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { rows.count }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: FileGridItem.id, for: indexPath)
        if let grid = item as? FileGridItem, rows.indices.contains(indexPath.item) {
            grid.configure(rows[indexPath.item], iconSize: CGFloat(model.iconSize), tags: model.tags(of: rows[indexPath.item]))
        }
        return item
    }

    private func syncSelectionFromGrid() {
        guard !applyingSelection else { return }
        model.selection = Set(collectionView.selectionIndexPaths.compactMap {
            rows.indices.contains($0.item) ? rows[$0.item].url : nil
        })
        // The grid already shows this selection (see tableViewSelectionDidChange)
        shownSelectionVersion = model.selectionVersion
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        syncSelectionFromGrid()
    }

    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        syncSelectionFromGrid()
    }

    func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool {
        true
    }

    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, dragOperation operation: NSDragOperation) {
        (view.window as? LittlePerspacePanel)?.dragEnded(at: screenPoint)
    }

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        rows.indices.contains(indexPath.item) ? rows[indexPath.item].url as NSURL : nil
    }

    func collectionView(_ collectionView: NSCollectionView, validateDrop draggingInfo: NSDraggingInfo,
                        proposedIndexPath proposedDropIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                        dropOperation proposedDropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        let index = proposedDropIndexPath.pointee.item
        if proposedDropOperation.pointee == .on, rows.indices.contains(index), rows[index].isDirectory {
            return dragOperation(draggingInfo, into: rows[index].url)
        }
        return dragOperation(draggingInfo, into: model.currentURL)
    }

    func collectionView(_ collectionView: NSCollectionView, acceptDrop draggingInfo: NSDraggingInfo,
                        indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        let index = indexPath.item
        let target = (dropOperation == .on && rows.indices.contains(index) && rows[index].isDirectory)
            ? rows[index].url : model.currentURL
        return performDrop(draggingInfo, into: target)
    }
}

// MARK: - Drag and drop

extension FileContentViewController {
    private func dragOperation(_ info: NSDraggingInfo, into target: URL?) -> NSDragOperation {
        guard let target else { return [] }
        // Asked on every mouse move during a drag: read the pasteboard only once per drag, and check same-volume only once per target
        let cache = dragCache
        if cache.sequence != info.draggingSequenceNumber {
            cache.sequence = info.draggingSequenceNumber
            cache.urls = BrowserModel.fileURLs(on: info.draggingPasteboard)
            cache.paths = cache.urls.map { $0.standardizedFileURL.path }
            cache.parents = cache.urls.map { $0.deletingLastPathComponent().standardizedFileURL.path }
            cache.sameVolume = [:]
        }
        let urls = cache.urls
        guard !urls.isEmpty else { return [] }
        chrome.fileDragOver()
        let targetPath = target.standardizedFileURL.path
        for path in cache.paths {
            // Can't drop into itself or its own subfolders
            if targetPath == path || targetPath.hasPrefix(path + "/") { return [] }
        }
        let wantsCopy = NSEvent.modifierFlags.contains(.option)
        let allAlreadyThere = cache.parents.allSatisfy { $0 == targetPath }
        if allAlreadyThere && !wantsCopy { return [] }
        let mask = info.draggingSourceOperationMask
        let sameVolume: Bool
        if let known = cache.sameVolume[targetPath] {
            sameVolume = known
        } else {
            // Items in the same parent folder are always on the same volume, so check once per parent folder
            sameVolume = Set(cache.parents).allSatisfy {
                BrowserModel.isSameVolume(URL(fileURLWithPath: $0, isDirectory: true), target)
            }
            cache.sameVolume[targetPath] = sameVolume
        }
        if wantsCopy || !sameVolume {
            return mask.contains(.copy) ? .copy : []
        }
        return mask.contains(.move) ? .move : (mask.contains(.copy) ? .copy : [])
    }

    private func performDrop(_ info: NSDraggingInfo, into target: URL?) -> Bool {
        let op = dragOperation(info, into: target)
        guard let target, !op.isEmpty else { return false }
        let dropped = BrowserModel.fileURLs(on: info.draggingPasteboard)
        // The shelf can hold a folder and something inside it: moving the folder takes that along
        let urls = op == .copy ? dropped : Shelf.outermost(dropped)
        // Wait for the drop animation to finish before moving files, so an error message doesn't freeze the drag
        DispatchQueue.main.async { [weak self] in
            self?.model.transfer(urls, into: target, copy: op == .copy)
        }
        return true
    }
}

// MARK: - Context menu

extension FileContentViewController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let urls = targetURLs(forMenu: true)
        if urls.isEmpty {
            menu.addItem(item(L("New Folder"), #selector(menuNewFolder), symbol: "folder.badge.plus"))
            let paste = item(L("Paste Item"), #selector(menuPaste), symbol: "doc.on.clipboard")
            paste.isEnabled = canPaste
            menu.addItem(paste)
            // Existence isn't checked here (a slow volume would hold up the menu); going there beeps if it's gone
            if model.activeTab != nil, let text = PathInput.pastedPathText(), let path = PathInput.parse(text) {
                // The plain last component, not the localized display name: looking that up can block on a slow volume too
                let name = (path as NSString).lastPathComponent
                let title = L("Go to “%@”", name.isEmpty ? "/" : name)
                let go = NSMenuItem(title: title, action: #selector(menuGoToPastedPath), keyEquivalent: "")
                go.target = self
                go.representedObject = text
                go.image = NSImage(systemSymbolName: "arrow.right.circle", accessibilityDescription: nil)
                go.toolTip = (path as NSString).abbreviatingWithTildeInPath
                menu.addItem(go)
            }
            menu.addItem(.separator())
            if let current = model.currentURL {
                menu.addItem(item(L("Copy Path"), #selector(menuCopyPath), symbol: "link", [current]))
            }
            menu.addItem(item(L("Open in Finder"), #selector(menuOpenInFinder), symbol: "macwindow"))
            menu.addItem(item(L("Open in Terminal"), #selector(menuOpenInTerminal), symbol: "terminal"))
            menu.addItem(.separator())
            let view = NSMenuItem(title: L("View"), action: nil, keyEquivalent: "")
            let viewMenu = NSMenu()
            let icons = item(L("Icons"), #selector(menuIconMode), symbol: "square.grid.2x2")
            icons.state = model.viewMode == .icons ? .on : .off
            let list = item(L("List"), #selector(menuListMode), symbol: "list.bullet")
            list.state = model.viewMode == .list ? .on : .off
            viewMenu.addItem(icons)
            viewMenu.addItem(list)
            view.submenu = viewMenu
            menu.addItem(view)
            menu.addItem(sortMenuItem())
            let hidden = item(L("Show Hidden Files"), #selector(menuToggleHidden), symbol: nil)
            hidden.state = model.showHidden ? .on : .off
            menu.addItem(hidden)
            return
        }

        let single = urls.count == 1
        let firstItem = urls.first.flatMap { rowIndex[$0] }.map { rows[$0] }
        menu.addItem(item(L("Open [action]"), #selector(menuOpen), symbol: nil, urls))
        menu.addItem(OpenWith.menuItem(for: urls, directories: Set(urls.filter { rowIndex[$0].map { rows[$0].isDirectory } ?? false })))
        if single, let firstItem, firstItem.isDirectory {
            menu.addItem(item(L("Add as Workspace Folder"), #selector(menuAddAsTab), symbol: "plus.rectangle.on.folder", urls))
            if let path = urls.first?.standardizedFileURL.path, !Store.shared.isFavorite(path) {
                menu.addItem(item(L("Add to Favorite Folders"), #selector(menuAddFavorite), symbol: "star", urls))
            }
            menu.addItem(item(L("Open in Terminal"), #selector(menuOpenInTerminal), symbol: "terminal", urls))
        }
        menu.addItem(.separator())
        // AirDrop goes at the top level: one click lists nearby devices
        if Sharing.canAirDrop(urls) {
            // Only check that the service exists; checking whether each of hundreds of items can be sent is slow (about 0.1 s for 500)
            let airDrop = item(L("AirDrop…"), #selector(menuAirDrop), symbol: nil, urls)
            airDrop.image = Sharing.airDropIcon()
            menu.addItem(airDrop)
        }
        menu.addItem(Sharing.shareMenuItem(for: urls, keeping: &sharePicker))
        menu.addItem(.separator())
        menu.addItem(item(L("Quick Look"), #selector(menuQuickLook), symbol: "eye", urls))
        if single, firstItem?.location != nil {
            menu.addItem(item(L("Show in Enclosing Folder"), #selector(menuShowEnclosing), symbol: "folder", urls))
        }
        menu.addItem(item(L("Show in Finder"), #selector(menuReveal), symbol: "magnifyingglass", urls))
        menu.addItem(.separator())
        if single {
            menu.addItem(item(L("Rename"), #selector(menuRename), symbol: "pencil", urls))
            menu.addItem(item(L("Get Info"), #selector(menuInfo), symbol: "info.circle", urls))
        }
        menu.addItem(item(single ? L("Copy") : L("Copy %ld Items", urls.count), #selector(menuCopy), symbol: "doc.on.doc", urls))
        menu.addItem(item(L("Copy Path"), #selector(menuCopyPath), symbol: "link", urls))
        menu.addItem(item(L("Add to Shelf"), #selector(menuAddToShelf), symbol: "tray.and.arrow.down", urls))
        let compressTitle = single ? L("Compress “%@”", urls[0].lastPathComponent) : L("Compress %ld Items", urls.count)
        menu.addItem(item(compressTitle, #selector(menuCompress), symbol: "archivebox", urls))
        if urls.allSatisfy(FileOperationCenter.isArchive) {
            menu.addItem(item(L("Decompress"), #selector(menuExtract), symbol: "archivebox.fill", urls))
        }
        menu.addItem(.separator())
        // Tags: a row of colors, with tags that every item has checked
        let common = BrowserModel.commonTags(of: urls, known: model.fileTags,
                                             ready: model.tagsReady && !model.isDeepSearch)
        let tagItem = NSMenuItem()
        tagItem.view = TagMenuView(active: common) { [weak self] tag in self?.model.toggleTag(tag, on: urls) }
        menu.addItem(item(L("Tags"), #selector(menuNoop), symbol: "tag", []).disabledHeader())
        menu.addItem(tagItem)
        menu.addItem(.separator())
        menu.addItem(item(L("Move to Trash"), #selector(menuTrash), symbol: "trash", urls))
    }

    func sortMenuItem() -> NSMenuItem {
        let sort = NSMenuItem(title: L("Sort By"), action: nil, keyEquivalent: "")
        let sortMenu = NSMenu()
        for key in SortKey.allCases {
            let i = NSMenuItem(title: key.title, action: #selector(menuSort(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = key.rawValue
            i.state = model.sortKey == key ? .on : .off
            sortMenu.addItem(i)
        }
        sortMenu.addItem(.separator())
        let asc = NSMenuItem(title: L("Ascending"), action: #selector(menuSortAscending(_:)), keyEquivalent: "")
        asc.target = self
        asc.representedObject = true
        asc.state = model.sortAscending ? .on : .off
        let desc = NSMenuItem(title: L("Descending"), action: #selector(menuSortAscending(_:)), keyEquivalent: "")
        desc.target = self
        desc.representedObject = false
        desc.state = model.sortAscending ? .off : .on
        sortMenu.addItem(asc)
        sortMenu.addItem(desc)
        sortMenu.addItem(.separator())
        let folders = NSMenuItem(title: L("Folders First"), action: #selector(menuToggleFoldersFirst(_:)), keyEquivalent: "")
        folders.target = self
        folders.state = model.foldersFirst ? .on : .off
        sortMenu.addItem(folders)
        sort.submenu = sortMenu
        return sort
    }

    /// title is an L() key (looking up an already translated string just returns it unchanged)
    private func item(_ title: String, _ action: Selector, symbol: String?, _ urls: [URL] = []) -> NSMenuItem {
        let i = NSMenuItem(title: L(title), action: action, keyEquivalent: "")
        i.target = self
        i.representedObject = urls
        if let symbol { i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        return i
    }

    private func urls(_ sender: Any?) -> [URL] {
        (sender as? NSMenuItem)?.representedObject as? [URL] ?? []
    }

    @objc private func menuOpen(_ sender: Any?) { model.open(urls(sender)) }
    @objc private func menuAddAsTab(_ sender: Any?) { addAsTabs(urls(sender)) }
    @objc private func menuAddFavorite(_ sender: Any?) { Store.shared.addFavorites(urls(sender)) }
    @objc private func menuReveal(_ sender: Any?) { model.reveal(urls(sender)) }
    @objc private func menuInfo(_ sender: Any?) { FinderBridge.showInfo(urls(sender)) }
    @objc private func menuCopy(_ sender: Any?) { model.copyFiles(urls(sender)) }
    @objc private func menuCopyPath(_ sender: Any?) { model.copyPaths(urls(sender)) }
    @objc private func menuAddToShelf(_ sender: Any?) { Shelf.shared.add(urls(sender)) }
    @objc private func menuTrash(_ sender: Any?) { model.trash(urls(sender)) }
    @objc private func menuRename(_ sender: Any?) {
        let targets = urls(sender)
        if let first = targets.first, !model.selection.contains(first) { model.selection = [first] }
        DispatchQueue.main.async { self.beginInlineRename(targets.first) }
    }
    @objc private func menuNewFolder(_ sender: Any?) { newFolder() }
    @objc private func menuAirDrop(_ sender: Any?) { Sharing.airDrop(urls(sender)) }
    @objc private func menuCompress(_ sender: Any?) { model.compress(urls(sender)) }
    @objc private func menuExtract(_ sender: Any?) { urls(sender).forEach(model.extract) }
    @objc private func menuShowEnclosing(_ sender: Any?) { if let url = urls(sender).first { showEnclosingFolder(url) } }
    @objc private func menuNoop(_ sender: Any?) {}
    @objc private func menuPaste(_ sender: Any?) { pasteFiles() }
    @objc private func menuGoToPastedPath(_ sender: Any?) {
        if let text = (sender as? NSMenuItem)?.representedObject as? String, !model.goTo(path: text) { NSSound.beep() }
    }
    @objc private func menuOpenInFinder(_ sender: Any?) { model.openCurrentInFinder() }
    @objc private func menuOpenInTerminal(_ sender: Any?) { model.openInTerminal(urls(sender).first) }
    @objc private func menuIconMode(_ sender: Any?) { model.viewMode = .icons }
    @objc private func menuListMode(_ sender: Any?) { model.viewMode = .list }
    @objc private func menuToggleHidden(_ sender: Any?) { model.showHidden.toggle() }

    @objc private func menuQuickLook(_ sender: Any?) {
        let targets = Set(urls(sender))
        if !targets.isSubset(of: model.selection) { model.selection = targets }
        DispatchQueue.main.async { self.toggleQuickLook() }
    }

    @objc func menuSort(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let key = SortKey(rawValue: raw) { model.sortKey = key }
    }

    @objc func menuSortAscending(_ sender: NSMenuItem) {
        if let asc = sender.representedObject as? Bool { model.sortAscending = asc }
    }

    @objc func menuToggleFoldersFirst(_ sender: NSMenuItem) { model.foldersFirst.toggle() }
}

// MARK: - Quick Look data source

extension FileContentViewController: QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    // The preview panel asks for every item; use the remembered list instead of re-walking the selection each time (slow with large selections)
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        previewURLs.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        previewURLs.indices.contains(index) ? previewURLs[index] as NSURL : nil
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        // While the preview is open, arrow keys switch files, same as Finder
        if event.type == .keyDown, [123, 124, 125, 126].contains(event.keyCode) {
            activeView.keyDown(with: event)
            return true
        }
        return false
    }
}

// MARK: - SwiftUI parts

/// Explanation shown when there's no folder, or the folder is gone
struct ContentPlaceholder: View {
    enum Kind {
        case noFolders
        case missing(String)
        case loading(String)
    }

    let kind: Kind
    let model: BrowserModel

    var body: some View {
        VStack(spacing: 12) {
            switch kind {
            case .noFolders:
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(.secondary)
                Text(L("This workspace has no folders yet")).font(.title3.weight(.semibold))
                Text(L("Drag folders from Finder to the sidebar on the left, or click the button below to choose one."))
                    .foregroundStyle(.secondary)
                AddFolderMenu(existing: [], onAdd: { model.addTabs($0) }) {
                    Text(L("Add Folder…"))
                }
                .menuStyle(.button)
                .controlSize(.large)
            case .missing(let path):
                Image(systemName: "questionmark.folder")
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(.secondary)
                Text(L("Couldn't find this folder")).font(.title3.weight(.semibold))
                Text(path).foregroundStyle(.secondary).textSelection(.enabled)
                HStack {
                    if let tab = model.activeTab, tab.pinned {
                        // A pinned favorite is the same in every workspace: it can only be unpinned
                        Button(L("Remove from Favorite Folders")) { Store.shared.removeFavorite(tab.rootPath) }
                    } else {
                        Button(L("Choose Again…")) { model.relinkActiveTab() }
                        Button(L("Remove from Workspace")) { if let id = model.activeTab?.id { model.closeTab(id) } }
                    }
                }
            case .loading(let path):
                ProgressView().controlSize(.regular)
                Text(L("Loading “%@”…", (path as NSString).lastPathComponent)).font(.title3.weight(.semibold))
                Text(L("This location is slow to respond (a network volume, for example). Other windows aren't affected.")).foregroundStyle(.secondary)
                if model.canGoBack {
                    Button(L("Go Back")) { model.goBack() }
                }
            }
        }
        .multilineTextAlignment(.center)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The bar at the top of the card: back/forward, clickable path, view mode, more actions.
struct ContentHeader: View {
    static let height: CGFloat = 44

    @ObservedObject var model: BrowserModel
    @ObservedObject var chrome: ChromeState

    var body: some View {
        HStack(spacing: 2) {
            if let little = chrome.little {
                ChromeIconButton(symbol: "xmark", help: L("Close (Esc)"), size: 11, action: little.close)
                LittleFolderMenu(model: model, goToFolder: little.goToFolder)
            } else if chrome.sidebarCollapsed && model.pane == .primary {
                // When the sidebar is collapsed, the traffic lights fall into this bar at the card's top-left; leave room for them
                WindowDragArea().frame(width: 70)
                ChromeIconButton(symbol: "sidebar.left", help: L("Show Sidebar (⌃⌘S)")) { chrome.toggleSidebar() }
            }
            ChromeIconButton(symbol: "chevron.left", help: L("Back (⌘[)"), enabled: model.canGoBack) { model.goBack() }
            ChromeIconButton(symbol: "chevron.right", help: L("Forward (⌘])"), enabled: model.canGoForward) { model.goForward() }
            if model.isEditingPath {
                PathField(model: model) { chrome.focusFiles() }
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity)
            } else {
                Breadcrumb(model: model)
                    .padding(.leading, 4)
                    .layoutPriority(1)
            }
            if let notice = model.copiedNotice {
                CopiedNotice(text: notice)
                    .padding(.leading, 6)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
            if !model.isEditingPath {
                WindowDragArea().frame(minWidth: 12, maxWidth: .infinity)
            }
            if !model.filter.isEmpty {
                FilterChip(text: model.filter) { model.filter = "" }
            }
            // AirDrop only applies to a selection; a greyed-out AirDrop glyph read as a broken image, so it appears only when usable
            if !model.selection.isEmpty {
                AirDropButton(enabled: true) { chrome.airDrop() }
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
            ShareButton(enabled: model.currentURL != nil) { chrome.share($0) }
            ViewModeToggle(mode: $model.viewMode) { chrome.focusFiles() }
                .padding(.horizontal, 4)
            if let little = chrome.little {
                ChromeIconButton(symbol: "plus.rectangle.on.folder", help: L("Open in This Desktop's Workspace (⌃⌘T)")) {
                    if let url = model.currentURL { little.addToWorkspace([url]) }
                }
            }
            ChromeIconButton(symbol: "ellipsis", help: L("More Actions"), size: 14) { chrome.showActionMenu() }
            if model.workspace?.splitTabID != nil {
                ChromeIconButton(symbol: "xmark", help: L("Close This Pane (⇧⌘W)"), size: 11) { chrome.closePane(model.pane) }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: Self.height)
        .animation(.easeOut(duration: 0.18), value: model.copiedNotice)
        // Part of this bar sits under the transparent title bar; don't let the safe area push it down
        .ignoresSafeArea()
    }
}

/// Clickable path. Shown in full if it fits; otherwise the leading folders collapse into a "…" menu (like Finder),
/// keeping as many of the innermost folders as fit. As a last resort the current folder's name is truncated.
struct Breadcrumb: View {
    @ObservedObject var model: BrowserModel

    var body: some View {
        let parts = model.pathComponents
        ViewThatFits(in: .horizontal) {
            crumbs(parts, keep: parts.count)
            crumbs(parts, keep: 3)
            crumbs(parts, keep: 2)
            crumbs(parts, keep: 1)
            crumbs(parts, keep: 1, truncateLast: true)
        }
    }

    /// Shows the last `keep` components; any before them go into the "…" menu
    private func crumbs(_ parts: [URL], keep: Int, truncateLast: Bool = false) -> some View {
        let hidden = Array(parts.prefix(max(0, parts.count - keep)))
        let shown = Array(parts.enumerated().suffix(min(keep, parts.count)))
        return HStack(spacing: 1) {
            if !hidden.isEmpty {
                Menu {
                    ForEach(Array(hidden.enumerated().reversed()), id: \.offset) { _, url in
                        Button(FolderPicker.displayName(url.path)) { model.navigate(to: url) }
                    }
                } label: {
                    Text("…").font(.system(size: 13)).foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .padding(.horizontal, 3)
                .help(hidden.last?.path ?? "")
            }
            ForEach(shown, id: \.offset) { index, url in
                if index > 0 {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                let isLast = index == parts.count - 1
                // Clicking the current folder turns the bar into a text field to type or paste a path
                Crumb(title: FolderPicker.displayName(url.path), isLast: isLast,
                      help: isLast ? url.path + "\n" + L("Click to type a path (⌘L)") : url.path,
                      truncates: truncateLast && isLast) {
                    if isLast { model.isEditingPath = true } else { model.navigate(to: url) }
                }
                .contextMenu {
                    Button(L("Copy Path")) { model.copyPaths([url]) }
                    if isLast {
                        Button(L("Edit Path")) { model.isEditingPath = true }
                    }
                }
            }
        }
    }
}

struct Crumb: View {
    let title: String
    let isLast: Bool
    let help: String
    /// Allow the title to shrink with an ellipsis (only when nothing else fits)
    var truncates = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: isLast ? .semibold : .regular))
                .foregroundStyle(isLast ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .fixedSize(horizontal: !truncates, vertical: false)
                .padding(.horizontal, 5)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(hovering ? 0.08 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(help)
    }
}

/// Reminds the user a filter is active when the sidebar is collapsed or the search field is easy to miss
struct FilterChip: View {
    let text: String
    let onClear: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: 10, weight: .semibold))
            Text(text)
                .font(.system(size: 11))
                .lineLimit(1)
                .frame(maxWidth: 110)
                .fixedSize()
            Button(action: onClear) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .frame(width: 14, height: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("Clear Filter"))
        }
        .foregroundStyle(Color.accentColor)
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .frame(height: 22)
        .background(Capsule().fill(Color.accentColor.opacity(0.13)))
    }
}

struct ViewModeToggle: View {
    @Binding var mode: BrowserViewMode
    let onChange: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 1) {
            segment("square.grid.2x2", .icons, L("View as Icons (⌘1)"))
            segment("list.bullet", .list, L("View as List (⌘2)"))
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
    }

    private func segment(_ symbol: String, _ value: BrowserViewMode, _ help: String) -> some View {
        let selected = mode == value
        return Button {
            mode = value
            onChange()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(selected ? .primary : .secondary)
                .frame(width: 28, height: 22)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(scheme == .dark ? Color.white.opacity(0.2) : Color.white)
                            .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.12), radius: 1, y: 0.5)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// Status capsule floating at the bottom of the file area: item count, selection size, free space; icon mode adds a size slider.
/// Width of the card the status bar is in
final class PillSpace: ObservableObject {
    @Published var width: CGFloat = .infinity
}

struct StatusPill: View {
    @ObservedObject var model: BrowserModel
    @ObservedObject var space: PillSpace
    @ObservedObject private var operations = FileOperationCenter.shared

    /// Width taken by the slider section (divider + two small icons + an 80pt slider)
    private static let sliderWidth: CGFloat = 10 + 1 + 10 + 12 + 5 + 80 + 5 + 14
    /// Padding and margin around the capsule
    private static let chromeWidth: CGFloat = 24 + 20

    /// Picks text by available width: full → without free space → shortest; if it still doesn't fit, the slider is hidden too
    private var layout: (text: String, slider: Bool) {
        let wantsSlider = model.viewMode == .icons
        let candidates = [statusText(level: 0), statusText(level: 1), statusText(level: 2)]
        let font = NSFont.systemFont(ofSize: 11)
        func fits(_ text: String, slider: Bool) -> Bool {
            let w = ceil((text as NSString).size(withAttributes: [.font: font]).width)
            return w + Self.chromeWidth + (slider ? Self.sliderWidth : 0) <= space.width
        }
        if wantsSlider {
            for text in candidates where fits(text, slider: true) { return (text, true) }
        }
        for text in candidates where fits(text, slider: false) { return (text, false) }
        return (candidates[2], false)
    }

    var body: some View {
        if let job = operations.visibleJob {
            // A background job (copy, move, compress) is running: show it regardless of whether the status bar is on
            JobProgressView(job: job, more: operations.jobs.count - 1)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.12), radius: 5, y: 1)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
        } else if model.showStatusBar, !model.tabs.isEmpty, model.missingPath == nil {
            let layout = self.layout
            HStack(spacing: 10) {
                Text(layout.text)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                if layout.slider {
                    Divider().frame(height: 12)
                    HStack(spacing: 5) {
                        Image(systemName: "square.grid.3x3").font(.system(size: 9)).foregroundStyle(.secondary)
                        Slider(value: $model.iconSize, in: 32...160)
                            .controlSize(.mini)
                            .frame(width: 80)
                        Image(systemName: "square.grid.2x2").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 26)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.12), radius: 5, y: 1)
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 8)
        }
    }

    /// level 0: full; 1: without free space; 2: shortest (e.g. 「1/26」「26 個」 ("26 items"))
    private func statusText(level: Int) -> String {
        var parts: [String] = []
        let count = model.displayItems.count
        let selected = model.selectedItems
        if model.isDeepSearch {
            if model.isSearching { parts.append(L("Searching…")) }
            if model.deepSearchTruncated { parts.append(L("Showing only the first %ld. Type a more specific name.", BrowserModel.deepSearchLimit)) }
        }
        if level == 2 {
            if model.isDeepSearch && model.isSearching { return L("Searching…") }
            return selected.isEmpty ? L("%ld items", count) : "\(selected.count)/\(count)"
        }
        if selected.isEmpty {
            parts.append(model.isDeepSearch ? L("%ld items found", count) : L("%ld items", count))
        } else {
            var text = L("%ld of %ld selected", selected.count, count)
            if let total = model.selectedTotalSize {
                text += L(", [clause]") + FileContentViewController.formatSize(total)
            }
            parts.append(text)
        }
        if level == 0, let free = model.freeSpace {
            parts.append(L("%@ available", FileContentViewController.formatSize(free)))
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Text field for in-place renaming

extension FileContentViewController: NSTextFieldDelegate {
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard renaming?.field === control else { return false }
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)): // Esc: cancel
            renameCancelled = true
            view.window?.makeFirstResponder(activeView)
            return true
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)): // Return/Tab: finish
            view.window?.makeFirstResponder(activeView)
            return true
        default:
            return false
        }
    }

    /// While typing, grows the icon view's name field with its content (multi-line display of long file names)
    func controlTextDidChange(_ obj: Notification) {
        guard let renaming, renaming.field === (obj.object as? NSTextField), model.viewMode != .list,
              let item = renamingGridItem else { return }
        item.fitEditingText()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, renaming?.field === field else { return }
        finishInlineRename()
    }
}

extension NSMenuItem {
    /// Small gray section title (e.g. 「標籤」 ("Tags"))
    func disabledHeader() -> NSMenuItem {
        isEnabled = false
        action = nil
        return self
    }
}

/// Background job progress: title, progress bar, cancel
struct JobProgressView: View {
    @ObservedObject var job: FileJob
    let more: Int

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(more > 0 ? L("%@ (%ld more waiting)", job.title, more) : job.title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !job.detail.isEmpty {
                    Text(job.detail)
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: 320, alignment: .leading)
            Group {
                if let fraction = job.fraction {
                    ProgressView(value: fraction)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
            }
            .controlSize(.small)
            .frame(width: 110)
            if job.cancellable {
                Button { job.cancel() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(L("Cancel"))
            }
        }
    }
}

/// AirDrop button at the top of the file area: one click lists nearby devices
struct AirDropButton: View {
    let enabled: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Group {
                if let icon = Sharing.airDropIcon(size: 18) {
                    Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                } else {
                    Image(systemName: "dot.radiowaves.left.and.right")
                }
            }
            .saturation(enabled ? 1 : 0)
            .opacity(enabled ? 1 : 0.4)
            .frame(width: 28, height: 26)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.primary.opacity(hovering && enabled ? 0.08 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { hovering = $0 }
        .help(enabled ? L("Send selected items with AirDrop (⇧⌘R)") : L("Select items first, then click here to send them with AirDrop"))
    }
}

/// Share button: the system share sheet (Messages, Mail, Notes…). It must be anchored below the button, so an AppKit view is used as the anchor.
struct ShareButton: View {
    let enabled: Bool
    let action: (NSView) -> Void

    var body: some View {
        ShareAnchor(enabled: enabled, action: action)
            .frame(width: 28, height: 26)
            .help(L("Share selected items (or the current folder if nothing is selected)"))
    }
}

private struct ShareAnchor: NSViewRepresentable {
    let enabled: Bool
    let action: (NSView) -> Void

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: L("Share"))!,
                              target: context.coordinator, action: #selector(Coordinator.click(_:)))
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.contentTintColor = .labelColor
        button.symbolConfiguration = .init(pointSize: 13, weight: .regular)
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        button.isEnabled = enabled
        context.coordinator.action = action
    }

    func makeCoordinator() -> Coordinator { Coordinator(action: action) }

    final class Coordinator: NSObject {
        var action: (NSView) -> Void
        init(action: @escaping (NSView) -> Void) { self.action = action }
        @objc func click(_ sender: NSButton) { action(sender) }
    }
}

// MARK: - Split view: drop hint when dragging a sidebar folder

/// Result of dropping
enum PaneDropZone: Equatable {
    /// Not split yet: the dragged folder goes in the left pane, and the current one moves to the right
    case splitLeading
    /// Not split yet: the dragged folder goes in the right pane
    case splitTrailing
    /// Already split: replace this pane's folder
    case replace

    var title: String {
        switch self {
        case .splitLeading: return L("Split to the Left")
        case .splitTrailing: return L("Split to the Right")
        case .replace: return L("Open in This Pane")
        }
    }
}

/// Marks where the drop will land while dragging: a translucent rounded frame in the accent color with a caption
final class DropZoneOverlay: NSView {
    var color: NSColor = .controlAccentColor {
        didSet { needsDisplay = true }
    }
    var title = "" {
        didSet { label.stringValue = title }
    }
    private let label = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 2
        label.font = .systemFont(ofSize: 15, weight: .semibold)
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        // Nearly opaque so the file list underneath doesn't interfere with the text; a touch of the accent color shows it's a drop zone
        let base = NSColor.textBackgroundColor.blended(withFraction: 0.14, of: color) ?? .textBackgroundColor
        layer?.backgroundColor = base.withAlphaComponent(0.92).cgColor
        layer?.borderColor = color.withAlphaComponent(0.8).cgColor
        label.textColor = color.blended(withFraction: 0.35, of: .labelColor) ?? .labelColor
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}


/// Data reused throughout a single drag (see dragOperation)
final class DragCache {
    var sequence = -1
    var urls: [URL] = []
    var paths: [String] = []
    var parents: [String] = []
    var sameVolume: [String: Bool] = [:]
}
