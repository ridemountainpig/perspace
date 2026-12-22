import AppKit
import QuickLookThumbnailing
import UniformTypeIdentifiers

// MARK: - Icon and thumbnail caches

enum IconCache {
    private static let icons: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 3000
        return c
    }()
    /// Thumbnails use a lot of memory (about 400 KB each at 160pt @2x); without a limit NSCache only evicts under system memory pressure.
    /// Cost is the pixel byte count, capped at about 96 MB.
    private static let thumbnails: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.totalCostLimit = 96 * 1024 * 1024
        return c
    }()
    /// In-flight thumbnail requests; cancelled when a cell scrolls off screen and is reused, so fast scrolling doesn't queue up unneeded work
    /// Several cells may wait on the same thumbnail (e.g. both panes of a split view showing the same folder): call them all back, and only truly cancel when the last one cancels
    private static var pending: [String: (request: QLThumbnailGenerator.Request, waiters: [(token: Int, completion: (NSImage) -> Void)])] = [:]
    private static var nextToken = 0
    /// Files Quick Look couldn't generate a thumbnail for (at the same modification date): don't request again every time they scroll into view
    private static var failedThumbnails = Set<String>()

    static func icon(for url: URL) -> NSImage {
        let key = url.path as NSString
        if let cached = icons.object(forKey: key) { return cached }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        icons.setObject(image, forKey: key)
        return image
    }

    private static let typeIcons = NSCache<NSString, NSImage>()

    /// For list and grid views: folder and package icons require disk reads (they may have custom icons), which stall scrolling on network volumes, so they're read in the background.
    /// Returns the cached icon if present; otherwise returns a generic folder (or package type) icon first and calls update on the main thread once loaded.
    /// Cache key is path plus modification date: changing the custom icon (which changes the modification date) triggers a reload.
    static func icon(for item: FileItem, update: @escaping (NSImage) -> Void) -> NSImage {
        guard item.isDirectory || item.isPackage else { return icon(for: item) }
        let key = "\(item.url.path)|\(item.modified?.timeIntervalSinceReferenceDate ?? 0)" as NSString
        if let cached = icons.object(forKey: key) { return cached }
        let placeholder = placeholderIcon(for: item)
        if iconWaiters[key] != nil {
            iconWaiters[key]?.append(update)
            return placeholder
        }
        iconWaiters[key] = [update]
        let path = item.url.path
        iconQueue.addOperation {
            let image = NSWorkspace.shared.icon(forFile: path)
            DispatchQueue.main.async {
                icons.setObject(image, forKey: key)
                iconWaiters.removeValue(forKey: key)?.forEach { $0(image) }
            }
        }
        return placeholder
    }

    private static func placeholderIcon(for item: FileItem) -> NSImage {
        let type: UTType = item.isPackage ? (UTType(filenameExtension: item.url.pathExtension) ?? .package) : .folder
        let key = "placeholder:" + type.identifier as NSString
        if let cached = typeIcons.object(forKey: key) { return cached }
        let image = NSWorkspace.shared.icon(for: type)
        typeIcons.setObject(image, forKey: key)
        return image
    }

    /// Main thread only
    private static var iconWaiters: [NSString: [(NSImage) -> Void]] = [:]
    private static let iconQueue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 4
        q.qualityOfService = .userInitiated
        return q
    }()

    /// Regular files use the file-type icon (shared per type, no per-file reads);
    /// only folders and packages such as apps are read individually, since they may have custom icons.
    static func icon(for item: FileItem) -> NSImage {
        if item.isDirectory || item.isPackage { return icon(for: item.url) }
        let ext = item.url.pathExtension.lowercased()
        let key = "ext:" + ext as NSString
        if let cached = typeIcons.object(forKey: key) { return cached }
        let type = UTType(filenameExtension: ext) ?? .data
        let image = NSWorkspace.shared.icon(for: type)
        typeIcons.setObject(image, forKey: key)
        return image
    }

    static func cachedThumbnail(for item: FileItem, size: CGFloat) -> NSImage? {
        thumbnails.object(forKey: thumbnailKey(item.url, size, item.modified) as NSString)
    }

    /// Generates thumbnails for images, PDFs, videos, etc.; calls back on the main thread when done. Files without a thumbnail never call back.
    /// The returned token cancels only this caller's wait; returns nil when it's already known that no thumbnail can be generated.
    @discardableResult
    static func requestThumbnail(for item: FileItem, size: CGFloat, scale: CGFloat, completion: @escaping (NSImage) -> Void) -> Int? {
        let key = thumbnailKey(item.url, size, item.modified)
        if failedThumbnails.contains(key) { return nil }
        nextToken &+= 1
        let token = nextToken
        if pending[key] != nil {
            pending[key]?.waiters.append((token, completion))
            return token
        }
        // Generate at a bucketed size: cached thumbnails are never smaller than what's displayed, so they don't look blurry when scaled up
        let bucket = bucketSize(size)
        let request = QLThumbnailGenerator.Request(
            fileAt: item.url, size: CGSize(width: bucket, height: bucket), scale: scale, representationTypes: .thumbnail)
        pending[key] = (request, [(token, completion)])
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { rep, error in
            DispatchQueue.main.async {
                guard let entry = pending[key], entry.request === request else { return }
                pending[key] = nil
                guard let rep else {
                    // Cancellation doesn't count as failure; try again next time
                    if let error = error as NSError?, !(error.domain == NSCocoaErrorDomain && error.code == NSUserCancelledError) {
                        failedThumbnails.insert(key)
                    }
                    return
                }
                let image = rep.nsImage
                let cg = rep.cgImage
                thumbnails.setObject(image, forKey: key as NSString, cost: cg.bytesPerRow * cg.height)
                entry.waiters.forEach { $0.completion(image) }
            }
        }
        return token
    }

    static func cancelThumbnail(for item: FileItem, size: CGFloat, token: Int?) {
        guard let token else { return }
        let key = thumbnailKey(item.url, size, item.modified)
        guard var entry = pending[key] else { return }
        entry.waiters.removeAll { $0.token == token }
        if entry.waiters.isEmpty {
            pending[key] = nil
            QLThumbnailGenerator.shared.cancel(entry.request)
        } else {
            pending[key] = entry
        }
    }

    private static func bucketSize(_ size: CGFloat) -> CGFloat {
        // Cache in steps of 32, so dragging the size slider doesn't recompute every cell
        CGFloat(Int((size / 32).rounded(.up)) * 32)
    }

    /// Includes the modification time: a changed file gets a new thumbnail instead of showing the old one forever
    private static func thumbnailKey(_ url: URL, _ size: CGFloat, _ modified: Date?) -> String {
        "\(url.path)#\(Int(bucketSize(size)))#\(modified?.timeIntervalSinceReferenceDate ?? 0)"
    }

    static func hasThumbnail(_ item: FileItem) -> Bool {
        !item.isDirectory && !item.isPackage
    }
}

// MARK: - List

/// Handles common Finder keys: Return/⌘↓ to open, Space to preview, ⌘⌫ to move to Trash.
final class FileTableView: NSTableView {
    var onKey: ((NSEvent) -> Bool)?
    var onMenu: ((Int) -> Void)?
    /// Asked before each mouse down with the row under it (-1: none); false ignores the click
    var shouldHandleMouseDown: ((NSEvent, Int) -> Bool)?

    override func keyDown(with event: NSEvent) {
        if onKey?(event) == true { return }
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        if let shouldHandleMouseDown,
           !shouldHandleMouseDown(event, row(at: convert(event.locationInWindow, from: nil))) { return }
        super.mouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        onMenu?(row)
        return super.menu(for: event)
    }
}

class FileNameCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("nameCell")
    let tagDots = TagDotsView()
    /// The item currently displayed. When a background-loaded icon arrives, this cell may already have been reused for another file
    var representedURL: URL?

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.id
        let icon = NSImageView()
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        let label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byTruncatingMiddle
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tagDots.translatesAutoresizingMaskIntoConstraints = false
        tagDots.isHidden = true
        tagDots.setContentHuggingPriority(.required, for: .horizontal)
        tagDots.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(icon)
        addSubview(label)
        addSubview(tagDots)
        imageView = icon
        textField = label
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            icon.heightAnchor.constraint(equalToConstant: 18),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            // Tag dots follow right after the name; when the name is truncated, the dots remain visible
            tagDots.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 5),
            tagDots.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -2),
            tagDots.centerYAnchor.constraint(equalTo: centerYAnchor),
            tagDots.heightAnchor.constraint(equalToConstant: 12),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(_ item: FileItem, tags: [String]) {
        textField?.stringValue = item.name
        let url = item.url
        representedURL = url
        imageView?.image = IconCache.icon(for: item) { [weak self] image in
            guard let self, self.representedURL == url else { return }
            self.imageView?.image = image
        }
        alphaValue = item.isHidden ? 0.55 : 1
        tagDots.tags = tags
        toolTip = item.location.map { $0.isEmpty ? item.name : "\($0)/\(item.name)" } ?? item.name
    }
}

final class FileTextCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("textCell")

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.id
        let label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byTruncatingTail
        label.textColor = .secondaryLabelColor
        label.font = .systemFont(ofSize: 12)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(label)
        textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Icons

final class FileCollectionView: NSCollectionView {
    var onKey: ((NSEvent) -> Bool)?

    // Selection color should follow focus (after clicking the other pane of a split view or switching apps, this one shouldn't stay bright blue)
    // At the moment focus changes, window.firstResponder hasn't updated yet, so check after this run loop pass
    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        DispatchQueue.main.async { [weak self] in self?.refreshVisibleAppearance() }
        return result
    }

    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        DispatchQueue.main.async { [weak self] in self?.refreshVisibleAppearance() }
        return result
    }

    private var keyObservers: [NSObjectProtocol] = []

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        keyObservers.forEach(NotificationCenter.default.removeObserver)
        keyObservers = []
        guard let window else { return }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            keyObservers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                self?.refreshVisibleAppearance()
            })
        }
    }

    deinit { keyObservers.forEach(NotificationCenter.default.removeObserver) }

    func refreshVisibleAppearance() {
        for item in visibleItems() { (item as? FileGridItem)?.refreshAppearance() }
    }
    var onDoubleClick: ((Int) -> Void)?
    var onMenu: ((Int) -> Void)?

    override func keyDown(with event: NSEvent) {
        if onKey?(event) == true { return }
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        if event.clickCount == 2 {
            let point = convert(event.locationInWindow, from: nil)
            if let indexPath = indexPathForItem(at: point) { onDoubleClick?(indexPath.item) }
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        onMenu?(indexPathForItem(at: point)?.item ?? -1)
        return super.menu(for: event)
    }
}

/// A cell in the icon view: a large icon (or thumbnail) plus up to two lines of name, with Finder-style selection.
final class FileGridItem: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("FileGridItem")

    private let iconBox = NSView()
    private let iconView = NSImageView()
    private let label = NSTextField(wrappingLabelWithString: "")
    private let labelBackground = NSView()
    private let tagDots = TagDotsView()
    private var iconSizeConstraints: [NSLayoutConstraint] = []
    private var currentIconSize: CGFloat = 0
    private(set) var representedURL: URL?
    private var representedItem: FileItem?
    /// The thumbnail being waited on (cancelling only cancels this one)
    private var thumbnailToken: Int?

    override func loadView() {
        view = NSView()
        iconBox.wantsLayer = true
        iconBox.layer?.cornerRadius = 6
        iconBox.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        labelBackground.wantsLayer = true
        labelBackground.layer?.cornerRadius = 4
        labelBackground.translatesAutoresizingMaskIntoConstraints = false
        label.alignment = .center
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byWordWrapping
        label.cell?.truncatesLastVisibleLine = true
        label.font = .systemFont(ofSize: 12)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.isSelectable = false

        view.addSubview(iconBox)
        iconBox.addSubview(iconView)
        view.addSubview(labelBackground)
        view.addSubview(label)
        tagDots.translatesAutoresizingMaskIntoConstraints = false
        tagDots.isHidden = true
        view.addSubview(tagDots)
        imageView = iconView
        textField = label

        NSLayoutConstraint.activate([
            iconBox.topAnchor.constraint(equalTo: view.topAnchor, constant: 2),
            iconBox.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            iconView.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor),
            label.topAnchor.constraint(equalTo: iconBox.bottomAnchor, constant: 4),
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -6),
            labelBackground.leadingAnchor.constraint(equalTo: label.leadingAnchor, constant: -4),
            labelBackground.trailingAnchor.constraint(equalTo: label.trailingAnchor, constant: 4),
            labelBackground.topAnchor.constraint(equalTo: label.topAnchor, constant: -1),
            labelBackground.bottomAnchor.constraint(equalTo: label.bottomAnchor, constant: 1),
            // Tag dots go in the bottom-right corner of the icon
            tagDots.trailingAnchor.constraint(equalTo: iconBox.trailingAnchor, constant: -2),
            tagDots.bottomAnchor.constraint(equalTo: iconBox.bottomAnchor, constant: -2),
            tagDots.heightAnchor.constraint(equalToConstant: 12),
        ])
        setIconSize(64)
    }

    func setIconSize(_ size: CGFloat) {
        // Called every time a cell is reused while scrolling; if the size hasn't changed, don't rebuild constraints, avoiding a full relayout of the cell
        guard size != currentIconSize else { return }
        currentIconSize = size
        NSLayoutConstraint.deactivate(iconSizeConstraints)
        iconSizeConstraints = [
            iconBox.widthAnchor.constraint(equalToConstant: size + 12),
            iconBox.heightAnchor.constraint(equalToConstant: size + 12),
            iconView.widthAnchor.constraint(equalToConstant: size),
            iconView.heightAnchor.constraint(equalToConstant: size),
        ]
        NSLayoutConstraint.activate(iconSizeConstraints)
        label.preferredMaxLayoutWidth = max(size + 30, 84)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        if isEditingName {
            onReuseWhileEditing?() // Let the view end renaming first (this cell still shows the original file at this point)
            onReuseWhileEditing = nil
            _ = setEditing(false) // Safety net: a reused cell is never in editing state
        }
        if let item = representedItem { IconCache.cancelThumbnail(for: item, size: currentIconSize, token: thumbnailToken) }
        thumbnailToken = nil
        representedURL = nil
        representedItem = nil
    }

    func setTags(_ tags: [String]) { tagDots.tags = tags }

    func configure(_ item: FileItem, iconSize: CGFloat, tags: [String]) {
        // Same item, same size, thumbnail still generating: reuse that wait instead of queueing another (otherwise the earlier one could never be cancelled)
        let stillWaiting = thumbnailToken != nil && representedItem == item && iconSize == currentIconSize
        if let old = representedItem, !stillWaiting {
            IconCache.cancelThumbnail(for: old, size: currentIconSize, token: thumbnailToken)
            thumbnailToken = nil
        }
        representedURL = item.url
        representedItem = item
        setIconSize(iconSize)
        label.stringValue = item.name
        label.toolTip = item.location.map { $0.isEmpty ? item.name : "\($0)/\(item.name)" } ?? item.name
        tagDots.tags = tags
        view.alphaValue = item.isHidden ? 0.55 : 1
        if IconCache.hasThumbnail(item), let thumb = IconCache.cachedThumbnail(for: item, size: iconSize) {
            iconView.image = thumb
        } else if !stillWaiting {
            let url = item.url
            iconView.image = IconCache.icon(for: item) { [weak self] image in
                // If the thumbnail already arrived, don't overwrite it with the icon
                guard let self, self.representedURL == url, self.thumbnailToken == nil || !IconCache.hasThumbnail(item) else { return }
                self.iconView.image = image
            }
            if IconCache.hasThumbnail(item) {
                let url = item.url
                let scale = view.window?.backingScaleFactor ?? 2
                thumbnailToken = IconCache.requestThumbnail(for: item, size: iconSize, scale: scale) { [weak self] image in
                    guard let self, self.representedURL == url else { return }
                    self.thumbnailToken = nil
                    self.iconView.image = image
                }
            }
        }
        updateAppearance()
    }

    override var isSelected: Bool {
        didSet { updateAppearance() }
    }

    override var highlightState: NSCollectionViewItem.HighlightState {
        didSet { updateAppearance() }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        updateAppearance()
    }

    private func updateAppearance() {
        let selected = isSelected || highlightState == .forSelection
        let focused = view.window?.isKeyWindow == true && (collectionView.map { view.window?.firstResponder === $0 } ?? false)
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            iconBox.layer?.backgroundColor = selected ? NSColor.quaternaryLabelColor.cgColor : NSColor.clear.cgColor
            labelBackground.layer?.backgroundColor = selected
                ? (focused ? NSColor.selectedContentBackgroundColor : NSColor.unemphasizedSelectedContentBackgroundColor).cgColor
                : NSColor.clear.cgColor
        }
        label.textColor = selected && focused ? .alternateSelectedControlTextColor : .labelColor
    }

    func refreshAppearance() { updateAppearance() }

    /// Enters/leaves in-place renaming: the name field becomes an editable text field with a white background
    private(set) var isEditingName = false
    /// This cell is about to be reused while renaming is in progress
    var onReuseWhileEditing: (() -> Void)?

    func setEditing(_ editing: Bool) -> NSTextField {
        isEditingName = editing
        label.isEditable = editing
        label.isSelectable = editing
        label.drawsBackground = editing
        label.backgroundColor = .textBackgroundColor
        label.isBordered = false
        label.focusRingType = .exterior
        label.textColor = .labelColor
        // While editing, the name can wrap to 6 lines and the field grows with its content, so long file names are fully visible
        label.maximumNumberOfLines = editing ? 6 : 2
        label.cell?.truncatesLastVisibleLine = !editing
        labelBackground.isHidden = editing
        // The cell being edited sits above the next row, so the taller field isn't covered
        view.wantsLayer = true
        view.clipsToBounds = false
        view.layer?.masksToBounds = false
        view.layer?.zPosition = editing ? 10 : 0
        NSLayoutConstraint.deactivate(editingConstraints)
        editingConstraints = []
        if editing {
            let width = label.preferredMaxLayoutWidth
            editingConstraints = [
                label.widthAnchor.constraint(equalToConstant: width),
                label.heightAnchor.constraint(equalToConstant: editingHeight(for: label.stringValue, width: width)),
            ]
            NSLayoutConstraint.activate(editingConstraints)
        } else {
            updateAppearance()
        }
        return label
    }

    private var editingConstraints: [NSLayoutConstraint] = []

    /// Called while typing: adjusts the field height to the current text
    func fitEditingText() {
        guard editingConstraints.count == 2 else { return }
        let text = (label.currentEditor() as? NSTextView)?.string ?? label.stringValue
        let height = editingHeight(for: text, width: editingConstraints[0].constant)
        guard height != editingConstraints[1].constant else { return }
        editingConstraints[1].constant = height
        view.layoutSubtreeIfNeeded()
    }

    /// Height needed after wrapping (up to 6 lines)
    private func editingHeight(for text: String, width: CGFloat) -> CGFloat {
        let font = label.font ?? .systemFont(ofSize: 12)
        let lineHeight = ceil(font.ascender - font.descender + font.leading)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        let rect = ((text.isEmpty ? " " : text) as NSString).boundingRect(
            with: NSSize(width: width - 4, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font, .paragraphStyle: style])
        let lines = min(6, max(1, Int((ceil(rect.height) / lineHeight).rounded())))
        return CGFloat(lines) * lineHeight + 4
    }
}

/// Text that doesn't intercept mouse events or drag and drop (shown centered in an empty folder)
final class PassthroughLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
