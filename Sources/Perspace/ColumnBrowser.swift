import AppKit

/// Which folders the column view lists, left to right (paths only, no disk access)
enum ColumnPath {
    static func isInside(_ path: String, _ folder: String) -> Bool {
        path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    /// The leftmost column's folder. It stays put while browsing below it, moves up when going above it,
    /// and otherwise starts over at the tab's own folder (or at the current one, if that is somewhere else).
    static func base(previous: String?, root: String, current: String) -> String {
        if let previous {
            if isInside(current, previous) { return previous }
            if isInside(previous, current) { return current }
        }
        return isInside(current, root) ? root : current
    }

    /// Every folder from base down to current
    static func chain(from base: String, to current: String) -> [String] {
        guard current != base, isInside(current, base) else { return [current] }
        var path = base
        var result = [base]
        for part in current.dropFirst(base.count).split(separator: "/") {
            path += path.hasSuffix("/") ? String(part) : "/\(part)"
            result.append(path)
        }
        return result
    }
}

/// The column view: one column per folder from the leftmost folder down to the current one, plus the selected folder's contents.
///
/// The model's current folder is the *active* column: its rows, selection, filter and every file action work exactly as in the list
/// and icon views. The other columns only list their folder; clicking in one makes it the current folder.
/// Only the columns on screen are read and watched.
final class ColumnBrowser: NSObject {
    let scrollView = NSScrollView()
    private let document = ColumnDocumentView()
    private let model: BrowserModel
    weak var host: FileContentViewController?

    private(set) var columns: [FileColumn] = []
    private(set) var activeIndex = 0
    private var base: String?
    private var baseTabID: UUID?
    private var settings: Settings
    private var observers: [NSObjectProtocol] = []
    private var shownClipWidth: CGFloat = 0
    /// Where the last single click landed. A click can add a column and scroll the others along, so the second click of
    /// a double-click may be over another item; that one is ignored instead of opening something else.
    private var lastClick: (path: String, url: URL?)?

    /// Settings the inactive columns are listed with (the active one is sorted by the model)
    struct Settings: Equatable {
        var sortKey: SortKey
        var ascending: Bool
        var foldersFirst: Bool
        var showHidden: Bool

        init(_ model: BrowserModel) {
            sortKey = model.sortKey
            ascending = model.sortAscending
            foldersFirst = model.foldersFirst
            showHidden = model.showHidden
        }

        func sorted(_ items: [FileItem]) -> [FileItem] {
            BrowserModel.sorted(items, by: sortKey, ascending: ascending, foldersFirst: foldersFirst, sizes: [:])
        }
    }

    init(model: BrowserModel) {
        self.model = model
        settings = Settings(model)
        super.init()
        scrollView.documentView = document
        scrollView.hasHorizontalScroller = true
        scrollView.hasVerticalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        // The document is never narrower than what's on screen (see layoutColumns); bouncing would keep stretching it
        scrollView.horizontalScrollElasticity = .none
        scrollView.verticalScrollElasticity = .none
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.automaticallyAdjustsContentInsets = false
        let clip = scrollView.contentView
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: clip, queue: nil) { [weak self] _ in
                self?.clipChanged()
            })
        }
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    private var activeColumn: FileColumn? { columns.indices.contains(activeIndex) ? columns[activeIndex] : nil }
    var activeTable: NSTableView? { activeColumn?.table }
    /// What takes the keyboard; the empty document stands in until the first column exists
    var focusView: NSView { activeTable ?? document }

    // MARK: - Syncing with the model

    /// Another view took over: stop reading and watching. The leftmost folder is remembered for when columns come back.
    func clear() {
        columns.forEach { $0.close() }
        columns = []
        activeIndex = 0
    }

    /// rows is what the active column shows (the model's items after sorting and filtering)
    func update(rows: [FileItem], rowsChanged: Bool) {
        guard let current = model.displayedPath else {
            clear()
            return
        }
        // Right after switching tabs the old folder is still displayed until the new one is read: keep the columns as they are until then
        if let tab = model.activeTab, tab.currentPath == current {
            base = ColumnPath.base(previous: tab.id == baseTabID ? base : nil, root: tab.rootPath, current: current)
            baseTabID = tab.id
        }
        let leftmost = base.flatMap { ColumnPath.isInside(current, $0) ? $0 : nil } ?? current
        var chain = ColumnPath.chain(from: leftmost, to: current)
        let active = chain.count - 1
        if let child = model.selectedFolder { chain.append(child.standardizedFileURL.path) }

        let newSettings = Settings(model)
        let oldSettings = settings
        settings = newSettings
        if newSettings != oldSettings {
            for column in columns where !column.isActive {
                if newSettings.showHidden != oldSettings.showHidden { column.markStale() }
                column.resort(newSettings)
            }
        }

        let previousChain = columns.map(\.path)
        setColumns(chain)
        let activeChanged = columns[active].isActive == false
        for (i, column) in columns.enumerated() where i != active && column.isActive { column.deactivate(settings) }
        activeIndex = active
        columns[active].activate()
        if rowsChanged || activeChanged { columns[active].show(items: model.items, rows: rows, denied: model.accessDenied) }
        columns[active].syncTags(from: model)
        for (i, column) in columns.enumerated() where i != active {
            column.openName = i < active ? (chain[i + 1] as NSString).lastPathComponent : nil
        }

        layoutColumns()
        if chain != previousChain || activeChanged { reveal() }
        updateListing()
        restoreFocus()
    }

    /// Shows these folders, keeping the columns that already show one of them (with their rows and scroll position)
    private func setColumns(_ chain: [String]) {
        guard chain != columns.map(\.path) else { return }
        let kept = Dictionary(columns.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        var spare = columns.filter { !chain.contains($0.path) }
        columns = chain.map { path in
            if let column = kept[path] { return column }
            let column = spare.popLast() ?? makeColumn()
            column.open(path)
            return column
        }
        spare.forEach { $0.close() }
    }

    private func makeColumn() -> FileColumn {
        let column = FileColumn(browser: self)
        column.table.menu = host?.contextMenu
        document.addSubview(column.view)
        return column
    }

    /// The text shown in the active column when it has no rows
    func setActiveMessage(_ text: String?) { activeColumn?.setMessage(text) }

    func applySelection(_ rows: IndexSet, scroll: Bool) { activeColumn?.select(rows, scroll: scroll) }

    // MARK: - Layout

    static let minimumWidth: CGFloat = 140
    static let maximumWidth: CGFloat = 480
    private static let widthKey = "columnWidth"
    /// Shared by every column and window
    private var columnWidth: CGFloat = {
        let saved = UserDefaults.standard.double(forKey: ColumnBrowser.widthKey)
        return saved > 0 ? min(ColumnBrowser.maximumWidth, max(ColumnBrowser.minimumWidth, saved)) : 220
    }()

    private var layingOut = false

    private func layoutColumns() {
        guard !layingOut else { return }
        layingOut = true
        defer { layingOut = false }
        let clip = scrollView.contentView.bounds
        // Never cut off what is on screen: when a column closes, the others stay under the pointer instead of sliding right
        let width = max(columnWidth * CGFloat(columns.count), clip.maxX)
        let size = NSSize(width: width, height: clip.height)
        if document.frame.size != size { document.setFrameSize(size) }
        for (i, column) in columns.enumerated() {
            let frame = NSRect(x: columnWidth * CGFloat(i), y: 0, width: columnWidth, height: clip.height)
            column.setFrame(frame)
        }
    }

    private func clipChanged() {
        guard !layingOut, !columns.isEmpty else { return }
        layoutColumns()
        let width = scrollView.contentView.bounds.width
        // The preview column slid in or the window got narrower: keep the current column in view
        if width < shownClipWidth || shownClipWidth == 0 { reveal() }
        shownClipWidth = width
        updateListing()
    }

    /// Scrolls to the last column, or to the active one if both don't fit
    private func reveal() {
        shownClipWidth = scrollView.contentView.bounds.width
        for index in [columns.count - 1, activeIndex] where columns.indices.contains(index) {
            document.scrollToVisible(columns[index].view.frame)
        }
    }

    /// Reads and watches the inactive columns that are on screen, and stops for the ones that aren't
    private func updateListing() {
        let visible = scrollView.contentView.bounds
        // Holding an arrow key down passes over many folders: only read the one it stops at
        let repeating = NSApp.currentEvent.map { $0.type == .keyDown && $0.isARepeat } ?? false
        for column in columns where !column.isActive {
            column.setListing(visible.width > 0 && column.view.frame.intersects(visible), settings, delay: repeating ? 0.15 : 0)
        }
    }

    func resize(_ column: FileColumn, from startWidth: CGFloat, by distance: CGFloat, finished: Bool) {
        // Every column gets the same width, so the nth divider moves n times as far as the width changes
        let position = CGFloat((columns.firstIndex { $0 === column } ?? 0) + 1)
        columnWidth = min(Self.maximumWidth, max(Self.minimumWidth, (startWidth + distance / position).rounded()))
        layoutColumns()
        updateListing()
        if finished { UserDefaults.standard.set(Double(columnWidth), forKey: Self.widthKey) }
    }

    var currentWidth: CGFloat { columnWidth }

    // MARK: - Moving between columns

    /// Makes a column's folder the current one, with these items selected. The column already lists its contents,
    /// so this takes effect at once: a key pressed right after the click acts on what was clicked.
    private func go(to column: FileColumn, selecting urls: Set<URL>) {
        // Another folder is still loading (a tab was just switched): these columns are about to be replaced
        guard let tab = model.activeTab, tab.currentPath == model.displayedPath else { return }
        if column.isLoaded {
            model.show(column.url, listed: column.items, denied: column.isDenied, selecting: urls)
        } else {
            model.navigate(to: column.url)
        }
        host?.refresh()
        host?.focusFileView()
    }

    /// Goes into the selected folder
    func enterSelectedFolder(selectFirst: Bool) {
        guard model.selectedFolder != nil, columns.indices.contains(activeIndex + 1) else { return }
        let child = columns[activeIndex + 1]
        if child.isLoaded {
            go(to: child, selecting: selectFirst ? Set(child.rows.prefix(1).map(\.url)) : [])
        } else {
            model.navigate(to: child.url) { [weak model] in
                guard selectFirst, let model, model.selection.isEmpty, let first = model.displayItems.first else { return }
                model.selection = [first.url]
            }
        }
    }

    /// Goes back to the column on the left, with the folder we were in selected
    private func leaveFolder() {
        guard activeIndex > 0 else { return }
        let parent = columns[activeIndex - 1]
        if parent.isLoaded, let item = parent.rows.first(where: { $0.name == parent.openName }) {
            go(to: parent, selecting: [item.url])
        } else {
            model.goUp()
        }
    }

    /// Columns come and go: keep the keyboard in the active one. Not during a click, which moves the focus itself.
    private func restoreFocus() {
        guard let window = scrollView.window, let table = activeTable, NSEvent.pressedMouseButtons == 0,
              let focused = window.firstResponder as? NSView, focused !== table, !(focused is NSText),
              focused.isDescendant(of: scrollView) else { return }
        window.makeFirstResponder(table)
    }

    // MARK: - Events from the columns

    func handleKey(_ event: NSEvent, in column: FileColumn) -> Bool {
        guard column.isActive else {
            // Never act on the selection of a column that isn't the one with the keyboard
            restoreFocus()
            return true
        }
        let plain = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        switch event.keyCode {
        case 123 where plain:
            leaveFolder()
            return true
        case 124 where plain:
            enterSelectedFolder(selectFirst: true)
            return true
        default:
            return host?.handleKey(event) ?? false
        }
    }

    /// Whether the table should handle this mouse down
    func acceptsMouseDown(_ event: NSEvent, row: Int, in column: FileColumn) -> Bool {
        let url = column.rows.indices.contains(row) ? column.rows[row].url : nil
        if event.clickCount > 1, let lastClick, lastClick != (column.path, url) { return false }
        lastClick = (column.path, url)
        return true
    }

    func selectionChanged(in column: FileColumn) {
        let urls = column.selectedURLs
        if column.isActive { model.selection = urls } else { go(to: column, selecting: urls) }
    }

    /// A click that didn't change the selection (on the open folder, or on empty space) still makes the column the current one
    func clicked(_ column: FileColumn) {
        if !column.isActive { go(to: column, selecting: column.selectedURLs) }
    }

    func doubleClicked(_ column: FileColumn, row: Int) {
        guard column.isActive, column.rows.indices.contains(row) else { return }
        let item = column.rows[row]
        if item.isDirectory { enterSelectedFolder(selectFirst: false) } else { model.open([item.url]) }
    }

    /// Before the context menu opens: its actions work on the current folder, so the right-clicked column becomes the current one
    func willShowMenu(for column: FileColumn, row: Int) {
        let url = column.rows.indices.contains(row) ? column.rows[row].url : nil
        if !column.isActive { go(to: column, selecting: url.map { [$0] } ?? []) }
        host?.setMenuTarget(url)
    }
}

/// Holds the columns side by side
final class ColumnDocumentView: NSView {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
}

// MARK: - One column

final class FileColumn: NSObject {
    let view = NSView()
    let table = FileTableView()
    private let scroll = ColumnScrollView()
    private let divider = ColumnDivider()
    private let message = PassthroughLabel(wrappingLabelWithString: "")
    private let spinner = NSProgressIndicator()
    private weak var browser: ColumnBrowser?

    private(set) var path = ""
    /// The folder's contents as read, unsorted
    private(set) var items: [FileItem] = []
    /// What the table shows
    private(set) var rows: [FileItem] = []
    private(set) var isLoaded = false
    private(set) var isDenied = false
    /// Shows the model's current folder, which reads and watches it itself
    private(set) var isActive = false
    private var tags: [URL: [String]] = [:]
    private var tagsVersion = -1

    /// The folder open in the next column, highlighted here
    var openName: String? {
        didSet {
            guard !isActive else { return }
            selectOpenFolder(scroll: openName != oldValue)
        }
    }

    private var listing = false
    private var stale = true
    private var settings: ColumnBrowser.Settings?
    private var watcher: DirectoryWatcher?
    private var pendingReload: DispatchWorkItem?
    private var generation = 0
    private let liveGeneration = AtomicCounter()
    private var applyingSelection = false

    private static let queue = DispatchQueue(label: "Perspace.columns", qos: .userInitiated, attributes: .concurrent)
    private static let tagQueue = DispatchQueue(label: "Perspace.columnTags", qos: .utility)

    var url: URL { URL(fileURLWithPath: path, isDirectory: true) }

    var selectedURLs: Set<URL> {
        Set(table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].url : nil })
    }

    init(browser: ColumnBrowser) {
        self.browser = browser
        super.init()
        setUpTable()
        setUpView()
    }

    private func setUpTable() {
        table.style = .inset
        table.headerView = nil
        table.backgroundColor = .clear
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.allowsTypeSelect = false
        table.rowSizeStyle = .custom
        table.rowHeight = 26
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(SortKey.name.rawValue))
        column.minWidth = 40
        table.addTableColumn(column)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(tableClicked(_:))
        table.doubleAction = #selector(tableDoubleClicked(_:))
        table.registerForDraggedTypes([.fileURL])
        table.setDraggingSourceOperationMask(.every, forLocal: false)
        table.setDraggingSourceOperationMask([.move, .copy], forLocal: true)
        table.onKey = { [weak self] event in
            guard let self else { return false }
            return self.browser?.handleKey(event, in: self) ?? false
        }
        table.onMenu = { [weak self] row in
            guard let self else { return }
            self.browser?.willShowMenu(for: self, row: row)
        }
        table.shouldHandleMouseDown = { [weak self] event, row in
            guard let self else { return true }
            return self.browser?.acceptsMouseDown(event, row: row, in: self) ?? true
        }
    }

    private func setUpView() {
        scroll.documentView = table
        scroll.verticalScroller = SlimScroller()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: FileContentViewController.pillClearance, right: 0)

        message.textColor = .tertiaryLabelColor
        message.font = .systemFont(ofSize: 12)
        message.alignment = .center
        message.isSelectable = false
        message.isHidden = true
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        divider.onDrag = { [weak self] start, distance, finished in
            guard let self else { return }
            self.browser?.resize(self, from: start, by: distance, finished: finished)
        }
        divider.currentWidth = { [weak self] in self?.browser?.currentWidth ?? 0 }

        for v in [scroll, message, spinner, divider] as [NSView] { view.addSubview(v) }
        for v in [message, spinner] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            message.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            message.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -28),
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
    }

    func setFrame(_ frame: NSRect) {
        guard view.frame != frame else { return }
        view.frame = frame
        let listWidth = max(0, frame.width - ColumnDivider.width)
        scroll.frame = NSRect(x: 0, y: 0, width: listWidth, height: frame.height)
        divider.frame = NSRect(x: listWidth, y: 0, width: ColumnDivider.width, height: frame.height)
        table.sizeLastColumnToFit()
    }

    // MARK: Which folder it shows

    /// Starts over with another folder; it is read once the column is on screen
    func open(_ newPath: String) {
        stop()
        isActive = false
        path = newPath
        items = []
        isLoaded = false
        isDenied = false
        stale = true
        tags = [:]
        tagsVersion = -1
        openName = nil
        setMessage(nil)
        setRows([])
        table.scroll(.zero)
    }

    func close() {
        stop()
        view.removeFromSuperview()
    }

    private func stop() {
        listing = false
        cancelLoad()
        watcher = nil
        pendingReload?.cancel()
        pendingReload = nil
    }

    private func cancelLoad() {
        generation += 1
        liveGeneration.set(generation)
        spinner.stopAnimation(nil)
    }

    // MARK: The current folder's column

    func activate() {
        guard !isActive else { return }
        stop()
        isActive = true
        isLoaded = true
        tagsVersion = -1
    }

    func show(items: [FileItem], rows: [FileItem], denied: Bool) {
        self.items = items
        isDenied = denied
        setRows(rows)
    }

    /// No longer the current folder: what it shows is up to date, except that a filter no longer applies
    func deactivate(_ settings: ColumnBrowser.Settings) {
        guard isActive else { return }
        isActive = false
        stale = tagsVersion < 0 // Left before its tags were read: list it again to get them
        resort(settings)
        showEmptyMessage()
    }

    func syncTags(from model: BrowserModel) {
        // Until the model has read this folder's tags, keep the ones the column already had
        guard model.tagsReady, tagsVersion != model.tagsVersion else { return }
        tagsVersion = model.tagsVersion
        setTags(model.fileTags)
    }

    // MARK: Listing a folder that isn't the current one

    func markStale() { stale = true; listing = false }

    func resort(_ settings: ColumnBrowser.Settings) {
        self.settings = settings
        guard isLoaded else { return }
        setRows(settings.sorted(items))
        selectOpenFolder(scroll: false)
    }

    /// on: the column is on screen, so read the folder and watch it for changes
    func setListing(_ on: Bool, _ settings: ColumnBrowser.Settings, delay: TimeInterval) {
        guard !isActive else { return }
        self.settings = settings
        guard on else {
            if listing { stop() }
            stale = true
            return
        }
        guard !listing else { return }
        listing = true
        if stale { load(after: delay) } else { watch() }
    }

    private func load(after delay: TimeInterval = 0) {
        guard let settings else { return }
        cancelLoad()
        let generation = self.generation
        let live = liveGeneration
        let path = self.path
        let showHidden = settings.showHidden
        if !isLoaded {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay + 0.4) { [weak self] in
                guard let self, self.generation == generation, !self.isLoaded else { return }
                self.spinner.startAnimation(nil)
            }
        }
        Self.queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard live.get() == generation else { return }
            let (listed, denied) = BrowserModel.listDirectory(path, showHidden: showHidden)
            DispatchQueue.main.async {
                guard let self, self.generation == generation else { return }
                self.loaded(listed, denied: denied)
            }
        }
    }

    private func loaded(_ listed: [FileItem], denied: Bool) {
        spinner.stopAnimation(nil)
        let first = !isLoaded
        items = listed
        isDenied = denied
        isLoaded = true
        stale = false
        if let settings { setRows(settings.sorted(listed)) }
        selectOpenFolder(scroll: first)
        showEmptyMessage()
        watch()
        loadTags()
    }

    private func watch() {
        guard watcher == nil else { return }
        // Only names are shown, so items being added, removed or renamed is all that matters here
        watcher = DirectoryWatcher(path: path, contents: false, onChange: { [weak self] invalidated in
            guard let self else { return }
            if invalidated { self.watcher = nil }
            guard self.pendingReload == nil else { return }
            let work = DispatchWorkItem { [weak self] in
                self?.pendingReload = nil
                self?.load()
            }
            self.pendingReload = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        })
    }

    private func loadTags() {
        let generation = self.generation
        let live = liveGeneration
        let urls = items.map(\.url)
        Self.tagQueue.async { [weak self] in
            var found: [URL: [String]] = [:]
            for (i, url) in urls.enumerated() {
                if i % 256 == 0, live.get() != generation { return }
                if let tags = (try? url.resourceValues(forKeys: [.tagNamesKey]))?.tagNames, !tags.isEmpty { found[url] = tags }
            }
            DispatchQueue.main.async {
                guard let self, self.generation == generation else { return }
                self.setTags(found)
            }
        }
    }

    // MARK: Table contents

    private func setRows(_ next: [FileItem]) {
        let changed = FileContentViewController.changedRows(from: rows, to: next)
        rows = next
        if let changed, changed.count <= 200 {
            if !changed.isEmpty { table.reloadData(forRowIndexes: changed, columnIndexes: [0]) }
            return
        }
        // A reload can drop selected rows; that isn't the user changing the selection
        applyingSelection = true
        table.reloadData()
        applyingSelection = false
    }

    func select(_ wanted: IndexSet, scroll: Bool) {
        if table.selectedRowIndexes != wanted {
            applyingSelection = true
            table.selectRowIndexes(wanted, byExtendingSelection: false)
            applyingSelection = false
        }
        if scroll, let first = wanted.first { table.scrollRowToVisible(first) }
    }

    private func selectOpenFolder(scroll: Bool) {
        guard !isActive, isLoaded else { return }
        let index = openName.flatMap { name in rows.firstIndex { $0.name == name } }
        select(index.map { IndexSet(integer: $0) } ?? [], scroll: scroll)
    }

    private func setTags(_ next: [URL: [String]]) {
        guard next != tags else { return }
        tags = next
        let visible = table.rows(in: table.visibleRect)
        guard visible.length > 0 else { return }
        for row in visible.location..<NSMaxRange(visible) where rows.indices.contains(row) {
            (table.view(atColumn: 0, row: row, makeIfNecessary: false) as? FileNameCell)?.tagDots.tags = tags[rows[row].url] ?? []
        }
    }

    func setMessage(_ text: String?) {
        message.stringValue = text ?? ""
        message.isHidden = text == nil
    }

    private func showEmptyMessage() {
        guard isLoaded, rows.isEmpty else { return setMessage(nil) }
        setMessage(isDenied
            ? L("You don't have permission to read this folder. You can allow Perspace access in System Settings › Privacy & Security.")
            : L("This folder is empty"))
    }

    @objc private func tableClicked(_ sender: Any?) { browser?.clicked(self) }
    @objc private func tableDoubleClicked(_ sender: Any?) { browser?.doubleClicked(self, row: table.clickedRow) }
}

extension FileColumn: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let cell = tableView.makeView(withIdentifier: ColumnNameCell.columnID, owner: nil) as? ColumnNameCell ?? ColumnNameCell()
        cell.configure(rows[row], tags: tags[rows[row].url] ?? [])
        cell.chevron.isHidden = !rows[row].isDirectory
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if !applyingSelection { browser?.selectionChanged(in: self) }
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        rows.indices.contains(row) ? rows[row].url as NSURL : nil
    }

    private func dropTarget(_ row: Int) -> URL {
        rows.indices.contains(row) && rows[row].isDirectory ? rows[row].url : url
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        let target = dropOperation == .on ? dropTarget(row) : url
        if target == url { tableView.setDropRow(-1, dropOperation: .on) }
        return browser?.host?.dragOperation(info, into: target) ?? []
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        browser?.host?.performDrop(info, into: dropTarget(row)) ?? false
    }
}

// MARK: - Column parts

/// A name with its icon, and an arrow at the right edge for folders
final class ColumnNameCell: FileNameCell {
    static let columnID = NSUserInterfaceItemIdentifier("columnNameCell")
    let chevron = NSImageView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.columnID
        chevron.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
        chevron.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
        chevron.contentTintColor = .tertiaryLabelColor
        chevron.translatesAutoresizingMaskIntoConstraints = false
        addSubview(chevron)
        NSLayoutConstraint.activate([
            chevron.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            chevron.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevron.widthAnchor.constraint(equalToConstant: 8),
            tagDots.trailingAnchor.constraint(lessThanOrEqualTo: chevron.leadingAnchor, constant: -4),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { chevron.contentTintColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : .tertiaryLabelColor }
    }
}

/// Scrolls its own list up and down, and leaves sideways scrolling to the row of columns around it
final class ColumnScrollView: NSScrollView {
    private var sideways = false

    override func scrollWheel(with event: NSEvent) {
        // Decide once per gesture, so a slightly diagonal swipe doesn't switch direction halfway (momentum follows its gesture)
        let starts = event.phase.contains(.mayBegin) || event.phase.contains(.began)
        if starts || (event.phase.isEmpty && event.momentumPhase.isEmpty) {
            sideways = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        }
        if sideways { nextResponder?.scrollWheel(with: event) } else { super.scrollWheel(with: event) }
    }
}

/// The line between two columns; drag it to change the columns' width
final class ColumnDivider: NSView {
    static let width: CGFloat = 5
    /// Width when the drag started, distance so far, whether the drag ended
    var onDrag: ((CGFloat, CGFloat, Bool) -> Void)?
    var currentWidth: () -> CGFloat = { 0 }
    private var start: (x: CGFloat, width: CGFloat)?

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.maxX - 1, y: bounds.minY, width: 1, height: bounds.height).fill()
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }

    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) { start = (event.locationInWindow.x, currentWidth()) }

    override func mouseDragged(with event: NSEvent) {
        if let start { onDrag?(start.width, event.locationInWindow.x - start.x, false) }
    }

    override func mouseUp(with event: NSEvent) {
        if let start { onDrag?(start.width, event.locationInWindow.x - start.x, true) }
        start = nil
    }
}
