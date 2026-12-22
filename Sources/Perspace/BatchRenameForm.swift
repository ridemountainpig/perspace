import AppKit
import SwiftUI

/// The sheet for renaming several items at once: a rule at the top, and every item's new name below as you type.
/// Return renames, Esc cancels.
struct BatchRenameForm: View {
    static let size = NSSize(width: 560, height: 480)

    final class Model: ObservableObject {
        let items: [BatchRenamePlan.Item]
        private let allowHidden: Bool
        private var taken: Set<String> = []
        /// Whether the folder has been listed, so the preview shows every name clash
        @Published private(set) var isChecked = false
        @Published var rule = BatchRenameRule() {
            didSet { if rule != oldValue { updatePlan() } }
        }
        @Published private(set) var plan: BatchRenamePlan
        var onDone: ([FileOperationCenter.Pair]) -> Void = { _ in }

        init(items: [BatchRenamePlan.Item], allowHidden: Bool) {
            self.items = items
            self.allowHidden = allowHidden
            plan = BatchRenamePlan(items, rule: BatchRenameRule(), taken: [], allowHidden: allowHidden)
            // The folder may be on a slow volume, so list it in the background. Renaming waits for it: until then
            // clashes with other items don't show
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let taken = BatchRenamePlan.takenNames(around: items)
                DispatchQueue.main.async {
                    self?.taken = taken
                    self?.isChecked = true
                    self?.updatePlan()
                }
            }
        }

        private func updatePlan() {
            plan = BatchRenamePlan(items, rule: rule, taken: taken, allowHidden: allowHidden)
        }
    }

    /// Shows the sheet on window; onDone gets the renames to do, or an empty list if cancelled
    static func present(_ items: [BatchRenamePlan.Item], allowHidden: Bool, on window: NSWindow,
                        onDone: @escaping ([FileOperationCenter.Pair]) -> Void) {
        let model = Model(items: items, allowHidden: allowHidden)
        let panel = makePanel(model)
        model.onDone = { [weak window, weak model] renames in
            model?.onDone = { _ in }
            window?.endSheet(panel)
            panel.orderOut(nil)
            onDone(renames)
        }
        window.beginSheet(panel)
    }

    /// Split out so DebugSnapshot can capture it
    static func makePanel(_ model: Model) -> NSPanel {
        let host = NSHostingController(rootView: BatchRenameForm(model: model))
        host.sizingOptions = []
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentViewController = host
        panel.setContentSize(size)
        panel.title = L("Rename %ld Items", model.items.count)
        return panel
    }

    private enum Field { case find, prefix, baseName }

    @ObservedObject var model: Model
    @FocusState private var focus: Field?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("Rename %ld Items", model.items.count)).font(.system(size: 15, weight: .semibold))
            Picker("", selection: $model.rule.mode) {
                Text(L("Replace Text")).tag(BatchRenameRule.Mode.replace)
                Text(L("Add Text")).tag(BatchRenameRule.Mode.add)
                Text(L("Number Items")).tag(BatchRenameRule.Mode.number)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            // Every mode takes the same height, so the preview doesn't jump when switching
            fields
                .textFieldStyle(.roundedBorder)
                .frame(height: 58, alignment: .top)

            preview

            HStack(spacing: 8) {
                status
                Spacer()
                Button(L("Cancel")) { model.onDone([]) }
                    .keyboardShortcut(.cancelAction)
                Button(L("Rename")) { model.onDone(model.plan.renames) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.plan.canRename || !model.isChecked)
            }
            .controlSize(.large)
        }
        .padding(20)
        .frame(width: Self.size.width, height: Self.size.height)
        .onAppear { focusFirstField() }
        .onChange(of: model.rule.mode) { _ in focusFirstField() }
    }

    private func focusFirstField() {
        let field: Field
        switch model.rule.mode {
        case .replace: field = .find
        case .add: field = .prefix
        case .number: field = .baseName
        }
        // The field only exists once the new mode has been drawn
        DispatchQueue.main.async { focus = field }
    }

    @ViewBuilder private var fields: some View {
        switch model.rule.mode {
        case .replace:
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    labeled(L("Find")) { TextField("", text: $model.rule.find).focused($focus, equals: .find) }
                    labeled(L("Replace with")) { TextField("", text: $model.rule.replacement) }
                }
                Toggle(L("Match case"), isOn: $model.rule.matchCase)
            }
        case .add:
            HStack(spacing: 12) {
                labeled(L("Before name")) { TextField("", text: $model.rule.prefix).focused($focus, equals: .prefix) }
                labeled(L("After name")) { TextField("", text: $model.rule.suffix) }
            }
        case .number:
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    labeled(L("Name")) {
                        TextField("", text: $model.rule.baseName, prompt: Text(L("Keep original name")))
                            .focused($focus, equals: .baseName)
                    }
                    labeled(L("Separator")) { TextField("", text: $model.rule.separator).frame(width: 44) }
                        .fixedSize()
                }
                HStack(spacing: 16) {
                    labeled(L("Start at")) {
                        TextField("", value: startNumber, format: .number.grouping(.never)).frame(width: 60)
                    }
                    .fixedSize()
                    Stepper(L("Digits: %ld", model.rule.digits), value: $model.rule.digits, in: 1...6)
                        .fixedSize()
                    Picker(L("Number goes"), selection: $model.rule.position) {
                        Text(L("After name")).tag(BatchRenameRule.Position.after)
                        Text(L("Before name")).tag(BatchRenameRule.Position.before)
                    }
                    .fixedSize()
                }
            }
        }
    }

    private var startNumber: Binding<Int> {
        Binding(get: { model.rule.start }, set: { model.rule.start = min(max($0, 0), 999_999_999) })
    }

    private func labeled<Content: View>(_ title: String, @ViewBuilder field: () -> Content) -> some View {
        HStack(spacing: 6) {
            Text(title).fixedSize()
            field().labelsHidden().accessibilityLabel(title)
        }
    }

    private var preview: some View {
        ScrollView {
            // Lazy: the selection can be thousands of items
            LazyVStack(spacing: 0) {
                ForEach(model.plan.entries.indices, id: \.self) { row(model.plan.entries[$0]) }
            }
            .padding(.vertical, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: .textBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(nsColor: .separatorColor)))
    }

    private func row(_ entry: BatchRenamePlan.Entry) -> some View {
        HStack(spacing: 8) {
            Text(entry.item.name)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "arrow.right").font(.system(size: 9)).foregroundStyle(.tertiary)
            HStack(spacing: 5) {
                Text(entry.newName)
                    .foregroundStyle(entry.problem != nil ? Color.red : entry.changed ? Color.primary : Color.secondary)
                if let problem = entry.problem {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .accessibilityLabel(Self.text(for: problem))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 12))
        .lineLimit(1)
        .truncationMode(.middle)
        .padding(.horizontal, 10)
        .frame(height: 22)
        .help(entry.problem.map(Self.text) ?? entry.newName)
    }

    @ViewBuilder private var status: some View {
        if let problem = model.plan.entries.lazy.compactMap(\.problem).first {
            Label(Self.text(for: problem), systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .font(.system(size: 11.5))
                .lineLimit(2)
        } else if !model.isChecked {
            ProgressView().controlSize(.small)
        } else {
            Text(L("%1$ld of %2$ld names will change", model.plan.changedCount, model.items.count))
                .foregroundStyle(.secondary)
                .font(.system(size: 11.5))
        }
    }

    private static func text(for problem: BatchRenamePlan.Problem) -> String {
        switch problem {
        case .empty: return L("Names can't be empty")
        case .slash: return L("Names can't contain “/”")
        case .hidden: return L("Names that begin with “.” become hidden files")
        case .duplicate: return L("Some items would get the same name")
        case .taken: return L("Another item already has this name")
        }
    }
}
