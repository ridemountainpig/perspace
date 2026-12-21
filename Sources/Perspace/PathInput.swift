import AppKit
import SwiftUI

/// Turns a path typed or pasted by the user into an absolute path.
/// Accepts what other apps put on the clipboard: `~/…`, `file://` URLs, paths wrapped in quotes,
/// and shell-escaped paths (`/Users/me/My\ Folder`).
enum PathInput {
    private static let quotePairs: [(Character, Character)] = [
        ("\"", "\""), ("'", "'"), ("“", "”"), ("‘", "’"), ("`", "`"), ("「", "」"),
    ]

    /// The absolute, standardized paths the text could name, most literal first, or none if it doesn't look like a path.
    /// A text with backslashes yields both the literal path and its shell-unescaped form (`My\ Folder` → `My Folder`),
    /// since a backslash is also a legal character in a macOS file name.
    /// Doesn't touch the file system (except to expand `~user`).
    static func candidates(_ raw: String) -> [String] {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // A paragraph of text is not a path, even if its first line is one
        guard !s.isEmpty, !s.contains(where: \.isNewline) else { return [] }
        if s.count >= 2, let first = s.first, let last = s.last,
           quotePairs.contains(where: { $0.0 == first && $0.1 == last }) {
            // Whitespace inside the quotes is part of the name
            s = String(s.dropFirst().dropLast())
        }
        var forms: [String]
        if s.lowercased().hasPrefix("file://") {
            // Only this Mac: file://server/share is another machine's /share
            func isLocal(_ host: String?) -> Bool { host.map { $0.isEmpty || $0.lowercased() == "localhost" } ?? true }
            if let url = URL(string: s), url.isFileURL {
                guard isLocal(url.host) else { return [] }
                forms = [url.path]
            } else {
                // Not a valid URL (e.g. contains raw spaces): drop the scheme and host by hand
                var rest = String(s.dropFirst("file://".count))
                guard let slash = rest.firstIndex(of: "/"), isLocal(String(rest[..<slash])) else { return [] }
                rest = String(rest[slash...])
                forms = [rest.removingPercentEncoding ?? rest]
            }
        } else {
            forms = [s]
            if s.contains("\\") { forms.append(unescapeShell(s)) }
        }
        var result: [String] = []
        for var form in forms {
            if form.hasPrefix("~") { form = (form as NSString).expandingTildeInPath }
            guard form.hasPrefix("/") else { continue }
            let path = URL(fileURLWithPath: form).standardizedFileURL.path
            if !result.contains(path) { result.append(path) }
        }
        return result
    }

    /// The most likely path the text names (a shell-escaped text is read as escaped), without checking that it exists
    static func parse(_ raw: String) -> String? {
        candidates(raw).last
    }

    /// `My\ Folder` → `My Folder` (a backslash keeps the next character as is)
    static func unescapeShell(_ s: String) -> String {
        var result = ""
        var escaping = false
        for c in s {
            if escaping {
                result.append(c)
                escaping = false
            } else if c == "\\" {
                escaping = true
            } else {
                result.append(c)
            }
        }
        if escaping { result.append("\\") }
        return result
    }

    /// The path in the text, if it names something that exists (the literal reading wins over the shell-unescaped one)
    static func existingPath(in raw: String) -> String? {
        candidates(raw).first { FileManager.default.fileExists(atPath: $0) }
    }

    /// Text on the general pasteboard (not copied files) that looks like a path. Doesn't check that it exists:
    /// this is used to validate menus, which mustn't wait on a slow or unresponsive volume.
    /// Copied files take precedence: those are pasted as files.
    static func pastedPathText(_ pasteboard: NSPasteboard = .general) -> String? {
        guard BrowserModel.fileURLs(on: pasteboard).isEmpty,
              let text = pasteboard.string(forType: .string), text.count < 4096,
              !candidates(text).isEmpty else { return nil }
        return text
    }

    /// Tab completion: completes the last component to the only matching folder, or to the common prefix of several.
    /// Returns nil when there's nothing to add (no match, or several matches that share nothing more).
    static func complete(_ typed: String, fileManager: FileManager = .default) -> String? {
        // Same syntax as Return accepts (quotes, file://, escaping); the trailing slash says whether to list the folder itself
        guard let parsed = parse(typed) else { return nil }
        let unquoted = typed.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”‘’`「」"))
        let endsWithSlash = unquoted.hasSuffix("/")
        let expanded = endsWithSlash && parsed != "/" ? parsed + "/" : parsed
        let dir = endsWithSlash ? expanded : (expanded as NSString).deletingLastPathComponent
        let partial = endsWithSlash ? "" : (expanded as NSString).lastPathComponent
        let names = ((try? fileManager.contentsOfDirectory(atPath: dir)) ?? [])
            .filter { !$0.hasPrefix(".") || partial.hasPrefix(".") }
            .filter { $0.lowercased().hasPrefix(partial.lowercased()) }
            .filter { var d: ObjCBool = false; return fileManager.fileExists(atPath: (dir as NSString).appendingPathComponent($0), isDirectory: &d) && d.boolValue }
            .sorted()
        guard let first = names.first else { return nil }
        var completion = first
        if names.count > 1 {
            completion = names.dropFirst().reduce(first) { commonPrefix($0, $1) }
            if completion.count <= partial.count { return nil }
        }
        var result = ((dir as NSString).appendingPathComponent(completion) as NSString).abbreviatingWithTildeInPath
        if names.count == 1 { result += "/" }
        return result
    }

    /// Case-insensitive common prefix (keeps the first string's casing)
    static func commonPrefix(_ a: String, _ b: String) -> String {
        var count = 0
        for (x, y) in zip(a.lowercased(), b.lowercased()) {
            guard x == y else { break }
            count += 1
        }
        return String(a.prefix(count))
    }
}

/// Tab completion for a path text field
final class PathCompleter: NSObject, NSTextFieldDelegate {
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertTab(_:)), let field = control as? NSTextField else { return false }
        Self.complete(field, textView)
        return true
    }

    static func complete(_ field: NSTextField, _ textView: NSTextView) {
        guard let result = PathInput.complete(field.stringValue) else { NSSound.beep(); return }
        field.stringValue = result
        textView.selectedRange = NSRange(location: (result as NSString).length, length: 0)
    }
}

/// The path bar in edit mode: type or paste a path, Tab to autocomplete, Return to go, Esc to cancel.
/// A file path opens its folder with the file selected.
struct PathField: NSViewRepresentable {
    @ObservedObject var model: BrowserModel
    /// Called after Return or Esc, to put the keyboard focus back on the files
    let onDone: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.font = .systemFont(ofSize: 13)
        field.bezelStyle = .roundedBezel
        field.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.placeholderString = "~/Documents"
        field.setAccessibilityLabel(L("Path"))
        var text = ((model.currentURL?.path ?? NSHomeDirectory()) as NSString).abbreviatingWithTildeInPath
        if !text.hasSuffix("/") { text += "/" }
        field.stringValue = text
        field.delegate = context.coordinator
        DispatchQueue.main.async {
            guard field.window?.makeFirstResponder(field) == true else { return }
            // Everything selected: typing or pasting replaces the path, → then Tab continues from the end
            field.currentEditor()?.selectAll(nil)
        }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: PathField
        private var finished = false

        init(_ parent: PathField) { self.parent = parent }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard let field = control as? NSTextField else { return false }
            switch selector {
            case #selector(NSResponder.insertTab(_:)):
                PathCompleter.complete(field, textView)
                return true
            case #selector(NSResponder.insertNewline(_:)):
                if parent.model.goTo(path: field.stringValue) {
                    finish(refocus: true)
                } else {
                    field.textColor = .systemRed
                    NSSound.beep()
                }
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                finish(refocus: true)
                return true
            default:
                return false
            }
        }

        func controlTextDidChange(_ obj: Notification) {
            (obj.object as? NSTextField)?.textColor = .labelColor
        }

        /// Clicked somewhere else: leave edit mode without going anywhere
        func controlTextDidEndEditing(_ obj: Notification) {
            // May arrive while SwiftUI is removing the field; don't publish changes in the middle of a view update
            DispatchQueue.main.async { [weak self] in self?.finish(refocus: false) }
        }

        private func finish(refocus: Bool) {
            guard !finished else { return }
            finished = true
            parent.model.isEditingPath = false
            if refocus { parent.onDone() }
        }
    }
}

/// Briefly confirms that a path was copied (like Arc's "Copied URL")
struct CopiedNotice: View {
    let text: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "checkmark")
                .font(.system(size: 9, weight: .bold))
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .fixedSize()
        }
        .foregroundStyle(Color.accentColor)
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(Capsule().fill(Color.accentColor.opacity(0.13)))
        .accessibilityElement(children: .combine)
    }
}
