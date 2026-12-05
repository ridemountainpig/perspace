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
        /// Note shown when already bound to another desktop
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

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(canRemember ? L("%@ · 選了之後會記住", spaceLabel) : L("目前無法辨識桌面，這次選擇不會被記住"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(L("這個桌面要用哪個工作區？"))
                    .font(.system(size: 16, weight: .semibold))
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 12)

            if options.isEmpty {
                Text(L("還沒有工作區，先新增一個。"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 10)
            } else {
                ScrollView {
                    VStack(spacing: 5) {
                        ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                            SpacePickerRow(option: option, theme: WorkspaceTheme.of(id: option.id),
                                           number: index < 9 ? index + 1 : nil) { onPick(option.id) }
                        }
                    }
                }
                .frame(maxHeight: 260)
                .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 2) {
                Button(action: onNew) { Label(L("新增工作區"), systemImage: "plus") }
                    .keyboardShortcut(options.isEmpty ? .defaultAction : .init("n"))
                Button(action: onManage) { Label(L("管理"), systemImage: "slider.horizontal.3") }
                Spacer(minLength: 8)
                Button(L("暫不需要"), action: onSnooze)
                    .keyboardShortcut(.cancelAction)
                    .help(snoozeHelp)
                if canRemember {
                    Button(L("這個桌面不需要"), action: onIgnore)
                        .help(L("記住這個桌面，之後都不再詢問（可在設定裡重設）"))
                }
            }
            .buttonStyle(PickerTextButtonStyle())
            .padding(.top, 10)

            Text(snoozeHelp)
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 8)
                .padding(.top, 6)
        }
        .padding(14)
        .frame(width: 400)
        .background(VisualEffectBackground(material: .popover))
        .ignoresSafeArea()
    }

    private var snoozeHelp: String {
        L("「暫不需要」只是先收起來，按 %@ 可以再叫出這個視窗", reopenShortcut ?? "⌥ Space")
    }
}

/// A workspace option: accent-color badge, name, folders; tinted with its own color on hover. Number keys 1–9 select directly.
struct SpacePickerRow: View {
    let option: SpacePickerView.Option
    let theme: WorkspaceTheme
    let number: Int?
    let action: () -> Void
    @State private var hovering = false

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
                        Text(note)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.orange)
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
                .fill(hovering ? theme.color.opacity(0.18) : Color.primary.opacity(0.05)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)

        if let number {
            button.keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: [])
        } else {
            button
        }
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
    /// Floating panel without titlebar or traffic lights; drag empty space to move it, Esc or 「暫不需要」 ("Not now") closes it.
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
