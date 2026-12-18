import AppKit
import SwiftUI

/// Simple dialogs. A menu bar app must activate itself first for a dialog to appear in front (see runModal).
enum Prompt {
    /// Run an app-modal alert on the current desktop. Activating a menu bar app that has no window on this desktop makes macOS switch
    /// to a desktop that still has one of its windows (e.g. a workspace window used last), leaving the dialog behind on this one.
    /// Ordering the dialog front first isn't enough (modal panels don't count), so a transparent normal window is made key here
    /// while the app activates (the same order the manager window uses), and closed once the dialog is done.
    @discardableResult
    static func runModal(_ alert: NSAlert) -> NSApplication.ModalResponse {
        alert.layout()
        return runHere(alert.window) { alert.runModal() }
    }

    static func runModal(_ panel: NSSavePanel) -> NSApplication.ModalResponse {
        runHere(panel) { panel.runModal() }
    }

    private static func runHere(_ window: NSWindow, _ run: () -> NSApplication.ModalResponse) -> NSApplication.ModalResponse {
        window.collectionBehavior.insert(.moveToActiveSpace)
        window.center()
        window.orderFrontRegardless()
        let anchor = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1), styleMask: [.titled],
                              backing: .buffered, defer: false)
        anchor.alphaValue = 0
        anchor.ignoresMouseEvents = true
        anchor.isReleasedWhenClosed = false
        anchor.isExcludedFromWindowsMenu = true
        anchor.collectionBehavior = [.moveToActiveSpace, .ignoresCycle]
        anchor.setFrameOrigin(NSPoint(x: window.frame.midX, y: window.frame.midY))
        anchor.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        anchor.makeKeyAndOrderFront(nil)
        defer { anchor.close() }
        return run()
    }

    /// New workspace: name (with one-click suggestions), color and icon in one small window, the same choices onboarding offers.
    /// The color defaults to the first swatch not used by another workspace.
    static func newWorkspace(message: String) -> NewWorkspaceInput? {
        let form = NewWorkspaceForm.Model(message: message)
        let panel = makeNewWorkspacePanel(form)
        var result: NewWorkspaceInput?
        form.onDone = { input in
            result = input
            NSApp.stopModal()
        }
        // Opened from the desktop picker the app usually isn't active (the picker doesn't activate it), and macOS may refuse
        // to activate it now: a non-activating panel made key still gets the keyboard and clicks, so the form always works
        _ = runHere(panel) {
            panel.makeKeyAndOrderFront(nil)
            return NSApp.runModal(for: panel)
        }
        panel.orderOut(nil)
        return result
    }

    /// Split out so DebugSnapshot can capture it
    static func makeNewWorkspacePanel(_ form: NewWorkspaceForm.Model) -> NSPanel {
        let host = NSHostingController(rootView: NewWorkspaceForm(model: form))
        // Content runs under the transparent titlebar; auto-sizing would count the titlebar twice (see SpacePickerPanel)
        host.sizingOptions = []
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: NewWorkspaceForm.width, height: 300),
                            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.contentViewController = host
        panel.setContentSize(host.sizeThatFits(in: NSSize(width: NewWorkspaceForm.width, height: 2000)))
        panel.title = L("New Workspace")
        return panel
    }

    static func text(_ title: String, message: String = "", initial: String = "", ok: String = L("OK")) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: ok)
        alert.addButton(withTitle: L("Cancel"))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = initial
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard runModal(alert) == .alertFirstButtonReturn else { return nil }
        let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    static func confirm(_ title: String, message: String = "", ok: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: ok)
        alert.addButton(withTitle: L("Cancel"))
        return runModal(alert) == .alertFirstButtonReturn
    }

    static func info(_ title: String, message: String = "") {
        if SelfTest.isRunning {
            print("  [dialog] \(title) \(message)")
            return
        }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        runModal(alert)
    }

    static func chooseFolders(multiple: Bool = true) -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = multiple
        panel.prompt = L("Add")
        return runModal(panel) == .OK ? panel.urls : []
    }

    /// Input sheet attached to a window (new folder, rename). With selectBaseName, only the part before the extension is selected.
    static func textSheet(on window: NSWindow, title: String, initial: String, ok: String,
                          selectBaseName: Bool = false, completion: @escaping (String) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.addButton(withTitle: ok)
        alert.addButton(withTitle: L("Cancel"))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = initial
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { completion(value) }
        }
        DispatchQueue.main.async {
            guard let editor = field.currentEditor() else { return }
            let ext = (initial as NSString).pathExtension
            if selectBaseName, !ext.isEmpty {
                editor.selectedRange = NSRange(location: 0, length: (initial as NSString).length - ext.count - 1)
            } else {
                editor.selectAll(nil)
            }
        }
    }

    /// Enter a folder path (supports ~ and Tab completion). Asks whether to create the folder if it doesn't exist; 「瀏覽…」 ("Browse…") is also available.
    static func folderPath(initial: String = "~/") -> URL? {
        let alert = NSAlert()
        alert.messageText = L("Add Folder")
        alert.informativeText = L("Enter a folder path. Press Tab to autocomplete. If the folder doesn't exist, you can create it.")
        alert.addButton(withTitle: L("Add"))
        alert.addButton(withTitle: L("Cancel"))
        alert.addButton(withTitle: L("Browse…"))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        field.stringValue = initial
        field.placeholderString = "~/Development/my-project"
        let completer = PathCompleter()
        field.delegate = completer
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        DispatchQueue.main.async { field.currentEditor()?.selectedRange = NSRange(location: (initial as NSString).length, length: 0) }

        switch runModal(alert) {
        case .alertFirstButtonReturn:
            let raw = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { return nil }
            let path = (raw as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) {
                guard isDir.boolValue else {
                    info(L("“%@” is not a folder", raw))
                    return nil
                }
                return url
            }
            guard confirm(L("“%@” doesn't exist", (url.path as NSString).abbreviatingWithTildeInPath), message: L("Do you want to create this folder?"), ok: L("Create")) else { return nil }
            do {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                return url
            } catch {
                info(L("Couldn't Create Folder"), message: error.localizedDescription)
                return nil
            }
        case .alertThirdButtonReturn:
            return chooseFolders(multiple: false).first
        default:
            _ = completer
            return nil
        }
    }
}

struct NewWorkspaceInput {
    let name: String
    let colorHex: String
    let symbol: String
}

/// The new workspace window: a live badge, the name with suggestion chips, then color and icon. Return creates, Esc cancels.
struct NewWorkspaceForm: View {
    static let width: CGFloat = 440

    final class Model: ObservableObject {
        let message: String
        @Published var name = ""
        @Published var colorHex = WorkspaceTheme.suggestedHex(for: Store.shared.state.workspaces)
        @Published var symbol = WorkspaceTheme.symbols[0]
        var onDone: (NewWorkspaceInput?) -> Void = { _ in }

        init(message: String) { self.message = message }

        var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    @ObservedObject var model: Model
    @FocusState private var nameFocused: Bool

    private var tint: Color { Color(nsColor: NSColor(hex: model.colorHex) ?? .systemBlue) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                WorkspaceBadge(theme: WorkspaceTheme(hex: model.colorHex, strength: 0.5, symbol: model.symbol), size: 40)
                    .animation(.easeOut(duration: 0.15), value: model.colorHex)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("New Workspace")).font(.system(size: 15, weight: .semibold))
                    Text(model.message).font(.system(size: 11.5)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                TextField(L("Workspace Name"), text: $model.name)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14, weight: .semibold))
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(tint.opacity(nameFocused ? 0.7 : 0.3), lineWidth: 1))
                    .focused($nameFocused)
                FlowLayout(spacing: 5) {
                    ForEach(OnboardingModel.suggestions, id: \.name) { s in
                        SuggestionChip(suggestion: s, selected: model.name == s.name, tint: tint) {
                            model.name = s.name
                            model.symbol = s.symbol
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 4) {
                    ForEach(WorkspaceTheme.presets, id: \.hex) { preset in
                        ColorSwatch(hex: preset.hex, selected: model.colorHex.caseInsensitiveCompare(preset.hex) == .orderedSame) {
                            model.colorHex = preset.hex
                        }
                        .help(WorkspaceTheme.displayName(ofPreset: preset.name))
                    }
                }
                HStack(spacing: 4) {
                    ForEach(WorkspaceTheme.symbols.prefix(12), id: \.self) { name in
                        SymbolSwatch(name: name, selected: model.symbol == name, tint: tint, width: nil) { model.symbol = name }
                    }
                }
            }

            HStack {
                Spacer()
                Button(L("Cancel")) { model.onDone(nil) }
                    .keyboardShortcut(.cancelAction)
                Button(L("Create")) {
                    model.onDone(NewWorkspaceInput(name: model.trimmedName, colorHex: model.colorHex, symbol: model.symbol))
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.trimmedName.isEmpty)
            }
            .controlSize(.large)
        }
        .padding(20)
        .padding(.top, 8)
        .frame(width: Self.width)
        .background(VisualEffectBackground(material: .popover))
        .ignoresSafeArea()
        .onAppear { DispatchQueue.main.async { nameFocused = true } }
    }
}

/// Tab completion for the path field: completes to the unique folder name, or to the common prefix of multiple candidates
private final class PathCompleter: NSObject, NSTextFieldDelegate {
    /// Case-insensitive common prefix (keeps the first string's casing)
    static func commonPrefix(_ a: String, _ b: String) -> String {
        var result = ""
        for (x, y) in zip(a.lowercased(), b.lowercased()) {
            guard x == y else { break }
            result.append(x)
        }
        return String(a.prefix(result.count))
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertTab(_:)), let field = control as? NSTextField else { return false }
        let raw = field.stringValue
        let expanded = (raw as NSString).expandingTildeInPath
        let endsWithSlash = raw.hasSuffix("/")
        let dir = endsWithSlash ? expanded : (expanded as NSString).deletingLastPathComponent
        let partial = endsWithSlash ? "" : (expanded as NSString).lastPathComponent
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
            .filter { !$0.hasPrefix(".") || partial.hasPrefix(".") }
            .filter { $0.lowercased().hasPrefix(partial.lowercased()) }
            .filter { var d: ObjCBool = false; return FileManager.default.fileExists(atPath: (dir as NSString).appendingPathComponent($0), isDirectory: &d) && d.boolValue }
            .sorted()
        guard let first = names.first else { NSSound.beep(); return true }
        var completion = first
        if names.count > 1 {
            completion = names.dropFirst().reduce(first) { Self.commonPrefix($0, $1) }
            if completion.count <= partial.count { NSSound.beep(); return true }
        }
        var result = ((dir as NSString).appendingPathComponent(completion) as NSString).abbreviatingWithTildeInPath
        if names.count == 1 { result += "/" }
        field.stringValue = result
        textView.selectedRange = NSRange(location: (result as NSString).length, length: 0)
        return true
    }
}
