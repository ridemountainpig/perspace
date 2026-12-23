import AppKit
import SwiftUI

/// An action that can have a button at the top right of the file area while files are selected.
/// The user picks up to QuickAction.limit of them and their order in Settings.
enum QuickAction: String, Codable, CaseIterable, Identifiable {
    case airDrop, moveToWorkspace, compress, copyPath, openInTerminal, convertImages, openWith, combinePDF

    var id: String { rawValue }

    static let limit = 3
    static let standard: [QuickAction] = [.airDrop, .moveToWorkspace]

    /// Each action once, at most `limit`
    static func sanitized(_ actions: [QuickAction]) -> [QuickAction] {
        var seen = Set<QuickAction>()
        return Array(actions.filter { seen.insert($0).inserted }.prefix(limit))
    }

    var title: String {
        switch self {
        case .airDrop: return "AirDrop"
        case .moveToWorkspace: return L("Move to Another Workspace")
        case .compress: return L("Compress")
        case .copyPath: return L("Copy Path")
        case .openInTerminal: return L("Open in Terminal")
        case .convertImages: return L("Convert or Shrink Images")
        case .openWith: return L("Open With")
        case .combinePDF: return L("Combine into PDF")
        }
    }

    /// Whether clicking it opens a menu of choices
    var hasMenu: Bool { self == .moveToWorkspace || self == .convertImages || self == .openWith }

    /// Whether it can do anything with these files. Checks at most 500 of them, since the buttons redraw on every selection change.
    func applies(to selection: Set<URL>) -> Bool {
        switch self {
        case .convertImages:
            return selection.count > 500 || selection.contains(where: ImageTools.isImage)
        case .combinePDF:
            if selection.count == 1 { return selection.contains(where: ImageTools.isImage) }
            return !selection.isEmpty && selection.prefix(500).allSatisfy { ImageTools.isPDF($0) || ImageTools.isImage($0) }
        default:
            return !selection.isEmpty
        }
    }

    /// Its icon in the buttons, Settings and menus. app: the app chosen for .openWith
    func icon(app: URL? = nil, size: CGFloat = 16) -> NSImage? {
        switch self {
        case .airDrop: return Sharing.airDropIcon(size: size)
        case .moveToWorkspace: return Self.moveIcon
        case .compress: return Self.symbol("archivebox")
        case .copyPath: return Self.symbol("link")
        case .openInTerminal: return Self.symbol("terminal")
        case .convertImages: return Self.symbol("photo")
        case .openWith: return app.map(OpenWith.icon(of:)) ?? Self.symbol("arrow.up.forward.app")
        case .combinePDF: return Self.symbol("doc.richtext")
        }
    }

    private static func symbol(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
    }

    /// A folder with an arrow leaving it (SF Symbols has none), drawn on a 24 pt grid
    static let moveIcon: NSImage = {
        let image = NSImage(size: NSSize(width: 17, height: 17), flipped: true) { rect in
            let path = NSBezierPath()
            path.move(to: NSPoint(x: 21, y: 11))
            path.appendArc(from: NSPoint(x: 21, y: 6.7), to: NSPoint(x: 11, y: 6.7), radius: 1.9)
            path.line(to: NSPoint(x: 11, y: 6.7))
            path.line(to: NSPoint(x: 8.9, y: 4.6))
            path.appendArc(from: NSPoint(x: 3, y: 4.6), to: NSPoint(x: 3, y: 19.4), radius: 1.9)
            path.appendArc(from: NSPoint(x: 3, y: 19.4), to: NSPoint(x: 10.5, y: 19.4), radius: 1.9)
            path.line(to: NSPoint(x: 10.5, y: 19.4))
            path.move(to: NSPoint(x: 13.5, y: 16.7))
            path.line(to: NSPoint(x: 21.2, y: 16.7))
            path.move(to: NSPoint(x: 18, y: 13.5))
            path.line(to: NSPoint(x: 21.2, y: 16.7))
            path.line(to: NSPoint(x: 18, y: 19.9))
            path.transform(using: AffineTransform(scale: rect.width / 24))
            path.lineWidth = 1.2
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            NSColor.black.setStroke()
            path.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }()
}

/// What the buttons show, as chosen in Settings
struct QuickActionSetup: Equatable {
    var actions: [QuickAction]
    /// The app .openWith opens files with; nil asks each time
    var appPath: String?

    /// The chosen app, if it's still installed
    var app: URL? {
        guard let appPath, FileManager.default.fileExists(atPath: appPath) else { return nil }
        return URL(fileURLWithPath: appPath)
    }
}

extension AppState {
    var quickActionSetup: QuickActionSetup { QuickActionSetup(actions: quickActions, appPath: quickActionAppPath) }
}

// MARK: - Buttons

/// The quick action buttons in the top bar. When the bar is too narrow for them, one button lists them in a menu instead.
struct QuickActionButtons: View {
    let selection: Set<URL>
    let compact: Bool
    let perform: (QuickAction, NSView) -> Void
    let showAll: (NSView) -> Void
    @State private var setup = Store.shared.state.quickActionSetup

    var body: some View {
        HStack(spacing: 2) {
            if compact && setup.actions.count > 1 {
                QuickActionButton(icon: NSImage(systemSymbolName: "bolt", accessibilityDescription: nil), title: L("Quick Actions"),
                                  help: L("Quick Actions"), enabled: true, action: showAll)
            } else {
                let app = setup.actions.contains(.openWith) ? setup.app : nil
                ForEach(setup.actions) { action in
                    QuickActionButton(icon: action.icon(app: app, size: 18), title: action.title, help: help(action, app: app),
                                      enabled: action.applies(to: selection)) { perform(action, $0) }
                }
            }
        }
        // Not the whole Store: it changes with every selection
        .onReceive(Store.shared.$state.map(\.quickActionSetup).removeDuplicates()) { setup = $0 }
    }

    private func help(_ action: QuickAction, app: URL?) -> String {
        switch action {
        case .airDrop: return L("Send selected items with AirDrop (⇧⌘R)")
        case .convertImages where !action.applies(to: selection): return L("Select images to convert or shrink them")
        case .combinePDF where !action.applies(to: selection): return L("Select PDFs or images to combine them")
        case .openWith: return app.map { L("Open with %@", OpenWith.name(of: $0)) } ?? action.title
        default: return action.title
        }
    }

    /// Whether the top bar has room for this many buttons next to a readable folder name
    static func fit(_ count: Int, width: CGFloat, sidebarButton: Bool, closeButton: Bool, filter: Bool) -> Bool {
        // Padding, back and forward, folder name, drag area, share, view mode, more, and the spacing between them
        var needed: CGFloat = 16 + 56 + 94 + 12 + 28 + 69 + 28 + 18
        if sidebarButton { needed += 70 + 28 + 4 }
        if closeButton { needed += 30 }
        if filter { needed += 70 }
        return needed + CGFloat(count) * 30 <= width
    }
}

private struct QuickActionButton: View {
    let icon: NSImage?
    let title: String
    let help: String
    let enabled: Bool
    /// Gets the view a menu should open below
    let action: (NSView) -> Void
    @State private var hovering = false
    @State private var anchor = NSView()

    var body: some View {
        Button { action(anchor) } label: {
            Group {
                if let icon { Image(nsImage: icon) }
            }
            .foregroundStyle(.primary)
            .opacity(enabled ? 1 : 0.3)
            .frame(width: 28, height: 26)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.primary.opacity(hovering && enabled ? 0.08 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .background(MenuAnchor(view: anchor))
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(title)
    }
}

private struct MenuAnchor: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

// MARK: - Doing them

extension FileContentViewController {
    /// Runs a quick action on the selection; one with choices opens its menu below the button
    func perform(_ action: QuickAction, from anchor: NSView) {
        let urls = targetURLs()
        guard !urls.isEmpty else { return }
        if action == .openWith, let app = Store.shared.state.quickActionSetup.app {
            OpenWith.open(urls, with: app)
        } else if action.hasMenu {
            guard let menu = quickActionMenu(action, urls) else { NSSound.beep(); return }
            Self.show(menu, below: anchor)
        } else {
            run(action, urls)
        }
    }

    /// Every chosen action in one menu, for a top bar too narrow for the buttons
    func showQuickActions(from anchor: NSView) {
        let urls = targetURLs()
        guard !urls.isEmpty else { return }
        let setup = Store.shared.state.quickActionSetup
        let selection = Set(urls)
        let menu = NSMenu()
        menu.autoenablesItems = false
        for action in setup.actions {
            let app = action == .openWith ? setup.app : nil
            let title = app.map { L("Open with %@", OpenWith.name(of: $0)) } ?? action.title
            let item = ClosureMenuItem(title) { [weak self] in
                if let app { OpenWith.open(urls, with: app) } else { self?.run(action, urls) }
            }
            item.image = action.icon(app: app)
            item.isEnabled = action.applies(to: selection)
            if action.hasMenu, app == nil, item.isEnabled { item.submenu = quickActionMenu(action, urls) }
            menu.addItem(item)
        }
        Self.show(menu, below: anchor)
    }

    private static func show(_ menu: NSMenu, below anchor: NSView) {
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.isFlipped ? anchor.bounds.maxY + 4 : -4), in: anchor)
    }

    private func run(_ action: QuickAction, _ urls: [URL]) {
        switch action {
        case .airDrop: Sharing.airDrop(urls)
        case .compress: model.compress(urls)
        case .copyPath:
            model.copyPaths(urls)
            FileOperationCenter.shared.show(urls.count == 1 ? L("Path copied") : L("%ld paths copied", urls.count), in: model)
        case .openInTerminal: model.openInTerminal(terminalFolder(for: urls))
        case .combinePDF: model.combinePDF(urls)
        case .moveToWorkspace, .convertImages, .openWith: break // They have a menu
        }
    }

    /// The selected folder, or the folder the files are in. Never a file: Terminal would run it.
    private func terminalFolder(for urls: [URL]) -> URL? {
        if urls.count == 1, model.selectedItems.first(where: { $0.url == urls[0] })?.isDirectory == true { return urls[0] }
        return urls.first?.deletingLastPathComponent()
    }

    private func quickActionMenu(_ action: QuickAction, _ urls: [URL]) -> NSMenu? {
        switch action {
        case .moveToWorkspace: return moveMenu(for: urls)
        case .convertImages: return convertMenu(for: urls.filter(ImageTools.isImage))
        case .openWith:
            return OpenWith.menu(for: urls, directories: Set(model.selectedItems.filter(\.isDirectory).map(\.url)))
        default: return nil
        }
    }

    private func moveMenu(for urls: [URL]) -> NSMenu {
        SendToWorkspace.quickMenu(for: urls, from: model.workspaceID, recent: SendToWorkspace.lastFolder, send: { [weak self] urls, folder, copy in
            self?.model.send(urls, to: folder, copy: copy)
        }, chooseFolder: { [weak self] copy in
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.prompt = copy ? L("Copy") : L("Move")
            guard Prompt.runModal(panel) == .OK, let folder = panel.url else { return }
            self?.model.send(urls, to: folder, copy: copy)
        })
    }

    private func convertMenu(for urls: [URL]) -> NSMenu? {
        guard !urls.isEmpty else { return nil }
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(L("Convert to JPEG")) { [weak self] in self?.model.convertImages(urls, to: .jpeg) })
        menu.addItem(ClosureMenuItem(L("Convert to PNG")) { [weak self] in self?.model.convertImages(urls, to: .png) })
        menu.addItem(.separator())
        for side in [2048, 1280, 800] {
            // As text: a number would be grouped ("2,048")
            menu.addItem(ClosureMenuItem(L("Shrink to %@ px", String(side))) { [weak self] in self?.model.convertImages(urls, maxPixel: side) })
        }
        menu.addItem(.separator())
        let note = NSMenuItem(title: L("Makes new files and keeps the originals"), action: nil, keyEquivalent: "")
        note.isEnabled = false
        menu.addItem(note)
        return menu
    }
}

extension BrowserModel {
    /// Moves or copies files to a folder elsewhere, then says so with a way to undo it: they're gone from this window
    func send(_ urls: [URL], to folder: URL, copy: Bool) {
        FileOperationCenter.shared.transfer(urls, into: folder, copy: copy) { [weak self] done in
            guard let self else { return }
            self.reloadSelecting(done)
            guard !done.isEmpty else { return }
            SendToWorkspace.lastFolder = folder.standardizedFileURL.path
            let name = FolderPicker.displayName(folder.path)
            let text = done.count == 1
                ? (copy ? L("Copied “%@” to “%@”", done[0].lastPathComponent, name) : L("Moved “%@” to “%@”", done[0].lastPathComponent, name))
                : (copy ? L("Copied %ld items to “%@”", done.count, name) : L("Moved %ld items to “%@”", done.count, name))
            FileOperationCenter.shared.show(text, in: self, undoable: true)
        }
    }

    /// Makes converted (format) or smaller (maxPixel) copies next to the images
    func convertImages(_ urls: [URL], to format: ImageTools.Format? = nil, maxPixel: Int? = nil) {
        let title = urls.count == 1 ? L("Converting “%@”", urls[0].lastPathComponent) : L("Converting %ld images", urls.count)
        FileOperationCenter.shared.produce(title: title, actionName: L("Convert Images"), failureTitle: L("Some images couldn't be converted"),
                                           work: { isCancelled, progress in
            var made: [URL] = [], failures: [String] = []
            for (i, url) in urls.enumerated() {
                if isCancelled() { break }
                autoreleasepool {
                    do {
                        if let result = try ImageTools.convert(url, to: format, maxPixel: maxPixel) { made.append(result) }
                    } catch {
                        failures.append(error.localizedDescription)
                    }
                }
                progress(Double(i + 1) / Double(urls.count))
            }
            return (made, failures)
        }) { [weak self] made, finished in
            guard let self else { return }
            self.reloadSelecting(made)
            if finished, made.isEmpty { FileOperationCenter.shared.show(L("Already small enough"), in: self) }
        }
    }

    /// Combines PDFs and images, in the order they're listed, into one new PDF
    func combinePDF(_ urls: [URL]) {
        let name = L("Combined")
        FileOperationCenter.shared.produce(title: L("Combining %ld items into a PDF", urls.count), actionName: L("Combine into PDF"),
                                           failureTitle: L("Couldn't combine into a PDF"), work: { isCancelled, progress in
            do {
                return (try ImageTools.combine(urls, named: name, isCancelled: isCancelled, progress: progress).map { [$0] } ?? [], [])
            } catch {
                return ([], [error.localizedDescription])
            }
        }) { [weak self] made, _ in self?.reloadSelecting(made) }
    }
}

// MARK: - Settings

/// Settings: which quick actions have a button, and in which order
struct QuickActionSettings: View {
    @ObservedObject var store: Store
    @State private var dragging: QuickAction?

    private var chosen: [QuickAction] { store.state.quickActions }

    var body: some View {
        SettingsSection(title: L("Quick Action Buttons"),
                        note: L("Shown at the top right of the file area while files are selected, up to %ld. Drag to reorder.", QuickAction.limit)) {
            ForEach(chosen) { action in
                HStack(spacing: 10) {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.tertiary)
                    label(action)
                    Spacer()
                    if action == .openWith { appPicker }
                    Button { store.update { $0.quickActions.removeAll { $0 == action } } } label: {
                        Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help(L("Remove"))
                    .accessibilityLabel(L("Remove"))
                }
                .settingsRowPadding()
                .contentShape(Rectangle())
                .opacity(dragging == action ? 0.4 : 1)
                .onDrag {
                    dragging = action
                    return NSItemProvider(object: action.rawValue as NSString)
                }
                .onDrop(of: [.text], delegate: ReorderDropDelegate(target: action, dragging: $dragging, move: move))
            }
            if chosen.count < QuickAction.limit {
                Text(L("Room for %ld more", QuickAction.limit - chosen.count))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .settingsRowPadding()
            }
        }
        SettingsSection(title: L("More Quick Actions")) {
            ForEach(QuickAction.allCases.filter { !chosen.contains($0) }) { action in
                HStack(spacing: 10) {
                    label(action)
                    Spacer()
                    Button(L("Add")) { store.update { $0.quickActions = QuickAction.sanitized($0.quickActions + [action]) } }
                        .buttonStyle(.settings)
                        .disabled(chosen.count >= QuickAction.limit)
                }
                .settingsRowPadding()
            }
        }
    }

    private func label(_ action: QuickAction) -> some View {
        HStack(spacing: 10) {
            Group {
                if let icon = action.icon(size: 18) { Image(nsImage: icon) }
            }
            .frame(width: 20, height: 20)
            Text(action.title).font(.system(size: 13))
        }
    }

    /// Which app the button opens files with
    private var appPicker: some View {
        Menu(store.state.quickActionSetup.app.map(OpenWith.name(of:)) ?? L("Ask Each Time")) {
            Button(L("Ask Each Time")) { store.update { $0.quickActionAppPath = nil } }
            Button(L("Choose App…")) {
                guard let app = OpenWith.chooseApp(message: L("Choose the app the button opens files with")) else { return }
                store.update { $0.quickActionAppPath = app.path }
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private func move(_ from: QuickAction, _ to: QuickAction) {
        guard let f = chosen.firstIndex(of: from), let t = chosen.firstIndex(of: to) else { return }
        let (source, destination) = [QuickAction].reorderOffsets(from: f, to: t)
        store.update { $0.quickActions.move(fromOffsets: source, toOffset: destination) }
    }
}
