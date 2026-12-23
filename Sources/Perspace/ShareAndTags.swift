import AppKit
import UniformTypeIdentifiers

// MARK: - AirDrop and sharing

enum Sharing {
    /// Creating one takes about 5 ms, and the AirDrop button at the top redraws on every file click, so share a single instance
    static let airDropService: NSSharingService? = NSSharingService(named: .sendViaAirDrop)

    private static var iconCache: [CGFloat: NSImage] = [:]

    /// The AirDrop icon (the system's blue circle icon), falling back to the generic share symbol
    static func airDropIcon(size: CGFloat = 16) -> NSImage? {
        if let cached = iconCache[size] { return cached }
        guard let image = airDropService?.image.copy() as? NSImage else {
            return NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: "AirDrop")
        }
        image.size = NSSize(width: size, height: size)
        iconCache[size] = image
        return image
    }

    /// Only checks that AirDrop is available. Items are always files or folders, which can all be sent;
    /// asking canPerform for each one is slow (about 0.1 s for 500), and the menu checks every time it opens.
    static func canAirDrop(_ urls: [URL]) -> Bool {
        !urls.isEmpty && airDropService != nil
    }

    /// Opens the AirDrop window directly, listing nearby devices (without going through the share menu)
    static func airDrop(_ urls: [URL]) {
        guard canAirDrop(urls), let service = airDropService, service.canPerform(withItems: urls) else {
            NSSound.beep()
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        service.perform(withItems: urls)
    }

    /// The system "Share" submenu (AirDrop, Messages, Mail, Notes…). The picker must be retained for the menu to work.
    static func shareMenuItem(for urls: [URL], keeping holder: inout NSSharingServicePicker?) -> NSMenuItem {
        let picker = NSSharingServicePicker(items: urls)
        holder = picker
        let item = picker.standardShareMenuItem
        item.title = L("Share")
        item.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
        return item
    }

    /// Shows the system share sheet next to the given view
    static func showPicker(for urls: [URL], relativeTo view: NSView, rect: NSRect? = nil) {
        guard !urls.isEmpty else { NSSound.beep(); return }
        let picker = NSSharingServicePicker(items: urls)
        picker.show(relativeTo: rect ?? view.bounds, of: view, preferredEdge: .minY)
    }
}

// MARK: - Open With

enum OpenWith {
    final class Target: NSObject {
        let app: URL?
        let urls: [URL]
        init(app: URL?, urls: [URL]) {
            self.app = app
            self.urls = urls
        }
    }

    private final class Handler: NSObject {
        static let shared = Handler()

        @objc func open(_ sender: NSMenuItem) {
            guard let target = sender.representedObject as? Target else { return }
            if let app = target.app {
                launch(target.urls, with: app)
            } else {
                chooseApp(for: target.urls)
            }
        }

        func launch(_ urls: [URL], with app: URL) {
            NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                if let error {
                    DispatchQueue.main.async { Prompt.info(L("Couldn't Open"), message: error.localizedDescription) }
                }
            }
        }

        func chooseApp(for urls: [URL]) {
            let message = urls.count == 1
                ? L("Choose an app to open “%@”", urls[0].lastPathComponent)
                : L("Choose an app to open %ld items", urls.count)
            guard let app = OpenWith.chooseApp(message: message, prompt: L("Open")) else { return }
            launch(urls, with: app)
        }
    }

    static func open(_ urls: [URL], with app: URL) { Handler.shared.launch(urls, with: app) }

    static func chooseApp(message: String, prompt: String? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false
        if let prompt { panel.prompt = prompt }
        panel.message = message
        return Prompt.runModal(panel) == .OK ? panel.url : nil
    }

    static func name(of app: URL) -> String { info(app).name }
    static func icon(of app: URL) -> NSImage { info(app).icon }

    /// App names and icons: about 3–4 ms each, and the menu often lists twenty or thirty, so they're cached
    private static var appInfo: [String: (name: String, icon: NSImage)] = [:]

    private static func info(_ app: URL) -> (name: String, icon: NSImage) {
        if let cached = appInfo[app.path] { return cached }
        var name = FileManager.default.displayName(atPath: app.path)
        if name.hasSuffix(".app") { name = String(name.dropLast(4)) }
        let icon = NSWorkspace.shared.icon(forFile: app.path)
        icon.size = NSSize(width: 16, height: 16)
        appInfo[app.path] = (name, icon)
        return (name, icon)
    }

    /// Looks up apps only when the submenu opens (querying LaunchServices plus reading app icons takes nearly 0.1 s,
    /// so don't make every right-click wait for it)
    private final class Builder: NSObject, NSMenuDelegate {
        let urls: [URL]
        let directories: Set<URL>
        private var built = false

        init(urls: [URL], directories: Set<URL>) {
            self.urls = urls
            self.directories = directories
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            guard !built else { return }
            built = true
            menu.removeAllItems()
            build(into: menu)
        }

        private func build(into menu: NSMenu) {
            guard let first = urls.first else { return }
            // Look up each type only once: even 500 selected JPEGs only ask LaunchServices once
            var representatives: [String: URL] = [:]
            for url in urls {
                let key = directories.contains(url) ? "/dir" : url.pathExtension.lowercased()
                if representatives[key] == nil { representatives[key] = url }
            }
            let reps = Array(representatives.values)
            let defaultApp = NSWorkspace.shared.urlForApplication(toOpen: first)
            var apps = NSWorkspace.shared.urlsForApplications(toOpen: reps[0])
            if reps.count > 1 {
                // With mixed types, only list apps that can open every one of them
                let others = reps.dropFirst().map { Set(NSWorkspace.shared.urlsForApplications(toOpen: $0).map(\.standardizedFileURL)) }
                apps = apps.filter { app in others.allSatisfy { $0.contains(app.standardizedFileURL) } }
            }
            func add(_ app: URL, title: String) {
                let item = NSMenuItem(title: title, action: #selector(Handler.open(_:)), keyEquivalent: "")
                item.target = Handler.shared
                item.image = OpenWith.info(app).icon
                item.representedObject = Target(app: app, urls: urls)
                menu.addItem(item)
            }
            if let defaultApp {
                add(defaultApp, title: L("%@ (default)", OpenWith.info(defaultApp).name))
                menu.addItem(.separator())
            }
            // List an app only once even if several copies are installed
            var seen = Set<String>()
            if let defaultApp { seen.insert(OpenWith.info(defaultApp).name) }
            let rest = apps.prefix(40).map { ($0, OpenWith.info($0).name) }
                .filter { seen.insert($0.1).inserted }
                .sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
            for (app, name) in rest.prefix(30) { add(app, title: name) }
            if !rest.isEmpty { menu.addItem(.separator()) }
            let other = NSMenuItem(title: L("Other…"), action: #selector(Handler.open(_:)), keyEquivalent: "")
            other.target = Handler.shared
            other.representedObject = Target(app: nil, urls: urls)
            menu.addItem(other)
        }
    }

    /// The 「打開方式」 ("Open With") submenu: default app, other apps that can open the items, and 「其他…」 ("Other…"). Built only when the submenu expands.
    static func menuItem(for urls: [URL], directories: Set<URL> = []) -> NSMenuItem {
        let parent = NSMenuItem(title: L("Open With"), action: nil, keyEquivalent: "")
        parent.image = NSImage(systemSymbolName: "arrow.up.forward.app", accessibilityDescription: nil)
        let menu = NSMenu()
        // Add a placeholder item first so the submenu shows its arrow
        menu.addItem(NSMenuItem(title: L("Loading…"), action: nil, keyEquivalent: ""))
        let builder = Builder(urls: urls, directories: directories)
        menu.delegate = builder
        // delegate is weak; keep it alive via representedObject
        parent.representedObject = builder
        parent.submenu = menu
        return parent
    }

    /// The same list as a menu of its own
    static func menu(for urls: [URL], directories: Set<URL> = []) -> NSMenu {
        let menu = OwningMenu()
        let builder = Builder(urls: urls, directories: directories)
        menu.delegate = builder
        menu.owned = builder
        return menu
    }

    /// Keeps its (weak) delegate alive
    private final class OwningMenu: NSMenu {
        var owned: AnyObject?
    }
}

// MARK: - Tags

extension FinderTags {
    private static var cached: [Tag]?

    /// Standard tags, cached (every list row looks them up)
    static var cachedStandard: [Tag] {
        if let cached { return cached }
        let tags = standard
        cached = tags
        return tags
    }

    private static var colorCache: [String: NSColor] = [:]

    static func displayColor(for name: String) -> NSColor {
        if let cached = colorCache[name] { return cached }
        let color = color(for: name) ?? .systemGray
        colorCache[name] = color
        return color
    }
}

/// Tag dots next to the name (overlapping when there are several, like Finder)
final class TagDotsView: NSView {
    var tags: [String] = [] {
        didSet {
            guard tags != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
            isHidden = tags.isEmpty
        }
    }

    private static let diameter: CGFloat = 10
    private static let step: CGFloat = 6

    override var intrinsicContentSize: NSSize {
        let count = CGFloat(min(tags.count, 3))
        return NSSize(width: count == 0 ? 0 : Self.diameter + (count - 1) * Self.step, height: Self.diameter)
    }

    override func draw(_ dirtyRect: NSRect) {
        let shown = Array(tags.prefix(3))
        let y = (bounds.height - Self.diameter) / 2
        for (i, tag) in shown.enumerated().reversed() {
            let rect = NSRect(x: CGFloat(i) * Self.step, y: y, width: Self.diameter, height: Self.diameter)
            let path = NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5))
            FinderTags.displayColor(for: tag).setFill()
            path.fill()
            // Leave a thin ring against the background so overlapping dots stay distinguishable
            NSColor.controlBackgroundColor.setStroke()
            path.lineWidth = 1
            path.stroke()
        }
    }
}

/// A row of tag colors in the context menu; click to add or remove
final class TagMenuView: NSView {
    private let tags = FinderTags.cachedStandard
    private let active: Set<String>
    private let onToggle: (String) -> Void
    private var hovered: Int?
    private static let diameter: CGFloat = 14
    private static let spacing: CGFloat = 7
    private static let leading: CGFloat = 22

    init(active: Set<String>, onToggle: @escaping (String) -> Void) {
        self.active = active
        self.onToggle = onToggle
        let width = Self.leading + CGFloat(tags.count) * (Self.diameter + Self.spacing) + 14
        super.init(frame: NSRect(x: 0, y: 0, width: max(width, 220), height: 26))
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
        setAccessibilityRole(.group)
        setAccessibilityLabel(L("Tags"))
    }

    required init?(coder: NSCoder) { fatalError() }

    private func rect(_ i: Int) -> NSRect {
        NSRect(x: Self.leading + CGFloat(i) * (Self.diameter + Self.spacing),
               y: (bounds.height - Self.diameter) / 2, width: Self.diameter, height: Self.diameter)
    }

    private func index(at point: NSPoint) -> Int? {
        tags.indices.first { rect($0).insetBy(dx: -3, dy: -4).contains(point) }
    }

    override func draw(_ dirtyRect: NSRect) {
        for (i, tag) in tags.enumerated() {
            let r = rect(i)
            let isHovered = hovered == i
            let circle = NSBezierPath(ovalIn: isHovered ? r.insetBy(dx: -2, dy: -2) : r)
            tag.color.setFill()
            circle.fill()
            if active.contains(tag.name) {
                // Existing tag: checkmark in the middle; turns into an X on hover (clicking removes it)
                let symbol = NSImage(systemSymbolName: isHovered ? "xmark" : "checkmark", accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 8, weight: .bold))
                if let symbol {
                    let tinted = NSImage(size: symbol.size, flipped: false) { rect in
                        symbol.draw(in: rect)
                        NSColor.white.set()
                        rect.fill(using: .sourceAtop)
                        return true
                    }
                    tinted.draw(in: NSRect(x: r.midX - symbol.size.width / 2, y: r.midY - symbol.size.height / 2,
                                           width: symbol.size.width, height: symbol.size.height))
                }
            }
        }
        if let hovered, tags.indices.contains(hovered) {
            let text = tags[hovered].name as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.menuFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]
            let x = rect(tags.count - 1).maxX + 10
            if x + text.size(withAttributes: attrs).width < bounds.width {
                text.draw(at: NSPoint(x: x, y: (bounds.height - 14) / 2), withAttributes: attrs)
            }
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let i = index(at: convert(event.locationInWindow, from: nil))
        if i != hovered {
            hovered = i
            toolTip = i.map { tags[$0].name }
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        hovered = nil
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let i = index(at: convert(event.locationInWindow, from: nil)) else { return }
        let name = tags[i].name
        enclosingMenuItem?.menu?.cancelTracking()
        DispatchQueue.main.async { [onToggle] in onToggle(name) }
    }
}
