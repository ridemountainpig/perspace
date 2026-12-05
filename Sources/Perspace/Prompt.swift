import AppKit
import SwiftUI

/// Simple dialogs. A menu bar app must activate itself first for a dialog to appear in front.
enum Prompt {
    /// New workspace: enter a name and pick a color. The color defaults to the first swatch not used by another workspace.
    static func newWorkspace(message: String) -> (name: String, colorHex: String)? {
        NSApp.activate(ignoringOtherApps: true)
        let (alert, field, choice) = makeNewWorkspaceAlert(message: message)
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : (name, choice.hex)
    }

    /// Split out so DebugSnapshot can capture it
    static func makeNewWorkspaceAlert(message: String) -> (NSAlert, NSTextField, ColorChoice) {
        let alert = NSAlert()
        alert.messageText = L("新增工作區")
        alert.informativeText = message
        alert.addButton(withTitle: L("建立"))
        alert.addButton(withTitle: L("取消"))
        let width: CGFloat = 300
        let choice = ColorChoice(hex: WorkspaceTheme.suggestedHex(for: Store.shared.state.workspaces))
        let field = NSTextField(frame: NSRect(x: 0, y: 38, width: width, height: 24))
        field.placeholderString = L("工作區名稱")
        let swatches = NSHostingView(rootView: ColorChoiceRow(choice: choice))
        swatches.sizingOptions = []
        swatches.frame = NSRect(x: 0, y: 0, width: width, height: 28)
        let box = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 62))
        box.addSubview(field)
        box.addSubview(swatches)
        alert.accessoryView = box
        alert.window.initialFirstResponder = field
        return (alert, field, choice)
    }

    static func text(_ title: String, message: String = "", initial: String = "", ok: String = L("確定")) -> String? {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: ok)
        alert.addButton(withTitle: L("取消"))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = initial
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    static func confirm(_ title: String, message: String = "", ok: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: ok)
        alert.addButton(withTitle: L("取消"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func info(_ title: String, message: String = "") {
        if SelfTest.isRunning {
            print("  [dialog] \(title) \(message)")
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }

    static func chooseFolders(multiple: Bool = true) -> [URL] {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = multiple
        panel.prompt = L("加入")
        return panel.runModal() == .OK ? panel.urls : []
    }

    /// Input sheet attached to a window (new folder, rename). With selectBaseName, only the part before the extension is selected.
    static func textSheet(on window: NSWindow, title: String, initial: String, ok: String,
                          selectBaseName: Bool = false, completion: @escaping (String) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.addButton(withTitle: ok)
        alert.addButton(withTitle: L("取消"))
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
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = L("加入資料夾")
        alert.informativeText = L("輸入資料夾路徑，按 Tab 可以自動補完。資料夾不存在時可以直接建立。")
        alert.addButton(withTitle: L("加入"))
        alert.addButton(withTitle: L("取消"))
        alert.addButton(withTitle: L("瀏覽…"))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        field.stringValue = initial
        field.placeholderString = "~/Development/my-project"
        let completer = PathCompleter()
        field.delegate = completer
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        DispatchQueue.main.async { field.currentEditor()?.selectedRange = NSRange(location: (initial as NSString).length, length: 0) }

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            let raw = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { return nil }
            let path = (raw as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) {
                guard isDir.boolValue else {
                    info(L("「%@」不是資料夾", raw))
                    return nil
                }
                return url
            }
            guard confirm(L("「%@」不存在", (url.path as NSString).abbreviatingWithTildeInPath), message: L("要建立這個資料夾嗎？"), ok: L("建立")) else { return nil }
            do {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                return url
            } catch {
                info(L("無法建立資料夾"), message: error.localizedDescription)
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

/// The color chosen in the new workspace dialog
final class ColorChoice: ObservableObject {
    @Published var hex: String
    init(hex: String) { self.hex = hex }
}

/// Row of swatches in the new workspace dialog (custom colors can be set later under 「外觀」 ("Appearance") in the manager window)
struct ColorChoiceRow: View {
    @ObservedObject var choice: ColorChoice

    var body: some View {
        HStack(spacing: 4) {
            ForEach(WorkspaceTheme.presets, id: \.hex) { preset in
                ColorSwatch(hex: preset.hex, selected: choice.hex.caseInsensitiveCompare(preset.hex) == .orderedSame) {
                    choice.hex = preset.hex
                }
                .help(WorkspaceTheme.displayName(ofPreset: preset.name))
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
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
