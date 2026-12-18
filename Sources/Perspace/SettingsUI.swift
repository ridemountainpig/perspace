import AppKit
import SwiftUI
import UniformTypeIdentifiers

// Building blocks for the manager window: a plain page of soft rounded cards, each holding rows split by
// hairlines, with the section title above the card and the note below it. Replaces the system grouped Form look.

/// Scrolling page that holds the sections; the content keeps a readable width on wide windows
struct SettingsPage<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) { content }
                .padding(.horizontal, 24)
                .padding(.top, 10)
                .padding(.bottom, 28)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
        }
        .background(SettingsColors.page.ignoresSafeArea())
    }
}

enum SettingsColors {
    /// Content area: plain white (dark: near black), so the cards read as slightly raised panels
    static let page = Color(nsColor: .textBackgroundColor)
    static let card = Color.primary.opacity(0.04)
    static let cardStroke = Color.primary.opacity(0.05)
    static let hairline = Color.primary.opacity(0.08)
}

/// A titled card. Title and note are optional; the rows inside get hairlines between them automatically.
struct SettingsSection<Content: View>: View {
    var title: String? = nil
    var note: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.leading, 16)
            }
            SettingsCard { content }
            if let note {
                SectionNote(note).padding(.horizontal, 16)
            }
        }
    }
}

struct SettingsCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            _VariadicView.Tree(HairlineDivided()) { content }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(SettingsColors.card))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(SettingsColors.cardStroke))
    }
}

/// Puts a hairline between each pair of rows (rows from ForEach and if count individually)
private struct HairlineDivided: _VariadicView_MultiViewRoot {
    func body(children: _VariadicView.Children) -> some View {
        let last = children.last?.id
        ForEach(children) { child in
            child
            if child.id != last {
                Rectangle()
                    .fill(SettingsColors.hairline)
                    .frame(height: 1)
                    .padding(.horizontal, 16)
            }
        }
    }
}

/// Title (and optional description) on the left, control on the right
struct SettingsRow<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13))
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            trailing
        }
        .settingsRowPadding()
    }
}

extension SettingsRow where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil) {
        self.init(title: title, subtitle: subtitle) { EmptyView() }
    }
}

struct SettingsToggleRow: View {
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        SettingsRow(title: title, subtitle: subtitle) {
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }
}

extension View {
    func settingsRowPadding() -> some View {
        padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(minHeight: 46)
    }
}

/// Soft grey pill button
struct SettingsButtonStyle: ButtonStyle {
    var destructive = false

    func makeBody(configuration: Configuration) -> some View {
        Pill(configuration: configuration, destructive: destructive)
    }

    private struct Pill: View {
        let configuration: Configuration
        let destructive: Bool
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(destructive ? Color.red : Color.primary)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(configuration.isPressed ? 0.16 : hovering ? 0.11 : 0.07)))
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .opacity(isEnabled ? 1 : 0.45)
                .onHover { hovering = $0 && isEnabled }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
    }
}

extension ButtonStyle where Self == SettingsButtonStyle {
    static var settings: SettingsButtonStyle { SettingsButtonStyle() }
}

/// A borderless dropdown showing the current choice
struct SettingsMenuPicker<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(value: Value, label: String)]

    var body: some View {
        Menu {
            Picker(title, selection: $selection) {
                ForEach(options, id: \.value) { Text($0.label).tag($0.value) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Text(options.first { $0.value == selection }?.label ?? "")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }
}

/// Side-by-side choices where the selected one sits on a grey chip
struct SettingsChips<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(value: Value, label: String)]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options, id: \.value) { option in
                let selected = option.value == selection
                Button { selection = option.value } label: {
                    Text(option.label)
                        .font(.system(size: 12.5, weight: selected ? .medium : .regular))
                        .foregroundStyle(selected ? Color.primary : Color.secondary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.primary.opacity(selected ? 0.09 : 0)))
                        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .animation(.easeOut(duration: 0.15), value: selection)
    }
}

/// Small rounded tile with a white symbol, used for the App items in the sidebar
struct SettingsIconTile: View {
    let systemImage: String
    var color: Color = Color(white: 0.42)
    var size: CGFloat = 20

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(LinearGradient(colors: [color.opacity(0.85), color], startPoint: .top, endPoint: .bottom))
            .frame(width: size, height: size)
            .overlay(
                Image(systemName: systemImage)
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(.white))
    }
}

// MARK: - Drag to reorder

/// Drag-to-reorder for rows inside a card (Form/List gave this for free with onMove).
/// Folders dragged in from Finder are handed to `onExternal` instead, so dropping onto a row still adds them.
struct ReorderDropDelegate<ID: Equatable>: DropDelegate {
    let target: ID
    @Binding var dragging: ID?
    /// Move the dragged row to the target row's place
    let move: (_ from: ID, _ to: ID) -> Void
    var onExternal: (([NSItemProvider]) -> Void)? = nil

    private func isExternal(_ info: DropInfo) -> Bool { info.hasItemsConforming(to: [.fileURL]) }

    func validateDrop(info: DropInfo) -> Bool {
        isExternal(info) ? onExternal != nil : dragging != nil
    }

    func dropEntered(info: DropInfo) {
        guard !isExternal(info), let dragging, dragging != target else { return }
        withAnimation(.easeOut(duration: 0.15)) { move(dragging, target) }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: isExternal(info) ? .copy : .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        if isExternal(info) {
            onExternal?(info.itemProviders(for: [.fileURL]))
        }
        dragging = nil
        return true
    }
}

extension Array {
    /// Offsets for `move(fromOffsets:toOffset:)` that put the element at `from` where the element at `to` is now
    static func reorderOffsets(from: Int, to: Int) -> (IndexSet, Int) {
        (IndexSet(integer: from), to > from ? to + 1 : to)
    }
}
