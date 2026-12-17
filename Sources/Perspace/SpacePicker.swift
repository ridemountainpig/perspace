import AppKit
import SwiftUI

/// When a new desktop appears for the first time, ask which workspace to use.
/// Same style as the workspace windows: a titleless frosted-glass floating panel, with each workspace in its own accent color.
struct SpacePickerView: View {
    struct Option: Identifiable {
        let id: UUID
        let name: String
        /// This workspace's folder names, to tell apart workspaces with the same or similar names
        let folders: String
        /// Which other desktops already use it (choosing it here keeps it there too)
        let note: String?
    }

    let spaceLabel: String
    let options: [Option]
    let canRemember: Bool
    let onPick: (UUID) -> Void
    let onNew: () -> Void
    let onIgnore: () -> Void
    /// Not now: stop auto-asking during this run; the hotkey brings it back
    let onSnooze: () -> Void
    /// Hotkey that opens this panel (shown as a hint at the bottom); nil if none is set
    let reopenShortcut: String?
    let onManage: () -> Void
    /// Row picked by Return; ↑↓ and the mouse move it
    @State private var highlighted = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(canRemember ? L("%@ · Your choice will be remembered", spaceLabel) : L("The desktop can't be identified right now, so this choice won't be remembered"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(L("Which workspace for this desktop?"))
                    .font(.system(size: 16, weight: .semibold))
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 12)

            if options.isEmpty {
                Text(L("No workspaces yet. Add one first."))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 10)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 5) {
                            ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                                SpacePickerRow(option: option, theme: WorkspaceTheme.of(id: option.id),
                                               number: index < 9 ? index + 1 : nil, highlighted: index == highlighted,
                                               onHover: { highlighted = index }) { onPick(option.id) }
                                    .id(index)
                            }
                        }
                        // Room for the bottom fade, so the last row can scroll clear of it
                        .padding(.bottom, scrolls ? 14 : 0)
                    }
                    // No scroll bar ("always show" would draw one over the number keys); the fade says there's more
                    .scrollIndicators(.never)
                    .mask(VStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .black.opacity(scrolls ? 0 : 1)], startPoint: .top, endPoint: .bottom)
                            .frame(height: 22)
                    })
                    // ↑↓ keep the highlighted row in view
                    .onChange(of: highlighted) { index in
                        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(index) }
                    }
                }
                .frame(maxHeight: 290)
                .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 2) {
                Button(action: onNew) { Label(L("New Workspace"), systemImage: "plus") }
                    .keyboardShortcut(options.isEmpty ? .defaultAction : .init("n"))
                Button(action: onManage) { Label(L("Manage"), systemImage: "slider.horizontal.3") }
                Spacer(minLength: 8)
                if canRemember {
                    Button(L("Don't Ask Again"), action: onIgnore)
                        .help(L("Remember for this desktop and don't ask again (can be reset in General Settings)"))
                }
            }
            .buttonStyle(PickerTextButtonStyle())
            .padding(.top, 10)

            // Keyboard hints along the bottom edge, like a launcher's action bar
            Divider().padding(.horizontal, -14).padding(.top, 10)
            HStack(spacing: 14) {
                if !options.isEmpty {
                    KeyHint(keys: "↑↓", text: L("Select"))
                    KeyHint(keys: "⏎", text: L("Use"))
                    KeyHint(keys: "⌘N", text: L("New"))
                }
                Spacer(minLength: 0)
                Button(action: onSnooze) { KeyHint(keys: "esc", text: L("Skip for Now")) }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .help(snoozeHelp)
            }
            .padding(.horizontal, 6)
            .padding(.top, 10)
            .background {
                // Invisible buttons carry the arrow and Return shortcuts
                if !options.isEmpty {
                    ZStack {
                        Button("") { highlighted = max(0, highlighted - 1) }.keyboardShortcut(.upArrow, modifiers: [])
                        Button("") { highlighted = min(options.count - 1, highlighted + 1) }.keyboardShortcut(.downArrow, modifiers: [])
                        Button("") { onPick(options[min(highlighted, options.count - 1)].id) }.keyboardShortcut(.defaultAction)
                    }
                    .buttonStyle(.plain)
                    .opacity(0)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
                }
            }
        }
        .padding(14)
        .frame(width: 400)
        .background(VisualEffectBackground(material: .popover))
        .ignoresSafeArea()
    }

    /// More rows than fit in the list (each is about 68 pt tall with the gap)
    private var scrolls: Bool { CGFloat(options.count) * 68 > 290 }

    private var snoozeHelp: String {
        L("“Skip for Now” just hides this window. Press %@ to bring it back.", reopenShortcut ?? GlobalShortcut.toggle.display)
    }
}

/// A workspace option: accent-color badge, name, folders; tinted with its own color on hover. Number keys 1–9 select directly.
struct SpacePickerRow: View {
    let option: SpacePickerView.Option
    let theme: WorkspaceTheme
    let number: Int?
    var highlighted = false
    var onHover: () -> Void = {}
    let action: () -> Void

    var body: some View {
        let button = Button(action: action) {
            HStack(spacing: 11) {
                WorkspaceBadge(theme: theme, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text(option.folders)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let note = option.note {
                        Label(note, systemImage: "rectangle.on.rectangle")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if let number {
                    Text("\(number)")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Color.primary.opacity(0.07)))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(highlighted ? theme.color.opacity(0.18) : Color.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(theme.color.opacity(highlighted ? 0.45 : 0), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { if $0 { onHover() } }
        .animation(.easeOut(duration: 0.12), value: highlighted)

        if let number {
            button.keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: [])
        } else {
            button
        }
    }
}

/// A key and what it does, for the hint bar at the bottom of the picker
struct KeyHint: View {
    let keys: String
    let text: String

    var body: some View {
        HStack(spacing: 5) {
            Text(keys)
                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                .padding(.horizontal, 5)
                .frame(minWidth: 20, minHeight: 18)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.primary.opacity(0.08)))
            Text(text).font(.system(size: 11))
        }
        .foregroundStyle(.secondary)
    }
}

/// Quiet text button at the bottom of the panel
struct PickerTextButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverBody(configuration: configuration)
    }

    private struct HoverBody: View {
        let configuration: Configuration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.14 : (hovering ? 0.08 : 0))))
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
    }
}

struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .popover

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
    }
}

enum SpacePickerPanel {
    /// Floating panel without titlebar or traffic lights; drag empty space to move it, Esc or 「先略過」 ("Skip for now") closes it.
    static func make(_ view: SpacePickerView) -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 240),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.title = "Perspace"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(kind)?.isHidden = true
        }
        // Content extends under the transparent titlebar. Auto-sizing counts the titlebar height twice and leaves a gap at the bottom,
        // so turn auto-sizing off and use the content's own size.
        let host = NSHostingController(rootView: view)
        host.sizingOptions = []
        panel.contentViewController = host
        panel.setContentSize(host.sizeThatFits(in: NSSize(width: 400, height: 2000)))
        return panel
    }
}
