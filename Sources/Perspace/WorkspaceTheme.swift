import AppKit
import SwiftUI

/// A workspace's appearance: accent color, tint strength, icon.
/// The color can be any #RRGGBB; workspaces that never set one take preset swatches in order, so adjacent workspaces always look different.
struct WorkspaceTheme: Equatable {
    var hex: String
    var strength: Double
    var symbol: String
    /// Background transparency 0...1: higher shows more of the desktop through the frosted glass
    var transparency: Double = 0

    static let defaultStrength = 0.5
    static let defaultSymbol = "folder.fill"

    static let presets: [(name: String, hex: String)] = [
        ("Lavender", "#8E7CF0"), ("Ocean", "#3B8FE8"), ("Mint", "#2FB89A"), ("Grass", "#6DB33F"),
        ("Sunflower", "#E8B020"), ("Citrus", "#F08A3C"), ("Coral", "#EC5F67"), ("Sakura", "#E86AA6"),
        ("Graphite", "#8A8F98"),
    ]

    /// Swatch names are only shown in the UI (tooltip when hovering a swatch), so they're translated at display time
    static func displayName(ofPreset name: String) -> String {
        switch name {
        case "Lavender": return L("Lavender")
        case "Ocean": return L("Ocean")
        case "Mint": return L("Mint")
        case "Grass": return L("Grass")
        case "Sunflower": return L("Sunflower")
        case "Citrus": return L("Citrus")
        case "Coral": return L("Coral")
        case "Sakura": return L("Sakura")
        case "Graphite": return L("Graphite")
        default: return name
        }
    }

    static let symbols: [String] = [
        "folder.fill", "chevron.left.forwardslash.chevron.right", "terminal.fill", "hammer.fill",
        "paintbrush.fill", "photo.fill", "camera.fill", "film.fill",
        "music.note", "book.fill", "doc.text.fill", "briefcase.fill",
        "graduationcap.fill", "bubble.left.fill", "cart.fill", "gamecontroller.fill",
        "airplane", "house.fill", "heart.fill", "star.fill",
        "bolt.fill", "leaf.fill", "moon.fill", "globe.asia.australia.fill",
    ]

    static func of(_ workspace: Workspace, index: Int) -> WorkspaceTheme {
        let fallback = presets[((index % presets.count) + presets.count) % presets.count].hex
        let hex = workspace.colorHex.flatMap { NSColor(hex: $0) != nil ? $0 : nil } ?? fallback
        return WorkspaceTheme(
            hex: hex,
            strength: min(1, max(0, workspace.tintStrength ?? defaultStrength)),
            symbol: workspace.symbol ?? defaultSymbol,
            transparency: min(1, max(0, workspace.transparency ?? 0)))
    }

    /// Suggested color for a new workspace: the first swatch not used by another workspace; once all are used, cycle by count
    static func suggestedHex(for workspaces: [Workspace]) -> String {
        let used = Set(workspaces.enumerated().map { of($1, index: $0).hex.uppercased() })
        return presets.first { !used.contains($0.hex.uppercased()) }?.hex
            ?? presets[workspaces.count % presets.count].hex
    }

    static func of(id: UUID) -> WorkspaceTheme {
        let all = Store.shared.state.workspaces
        guard let index = all.firstIndex(where: { $0.id == id }) else {
            return WorkspaceTheme(hex: presets[0].hex, strength: defaultStrength, symbol: defaultSymbol)
        }
        return of(all[index], index: index)
    }

    var nsColor: NSColor { NSColor(hex: hex) ?? .systemGray }
    var color: Color { Color(nsColor: nsColor) }

    /// The workspace's icon in its color, for menu items that list workspaces (as on the buttons at the bottom of the sidebar)
    var menuIcon: NSImage? {
        NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [nsColor]))
    }

    /// The color to put white text on
    var fill: NSColor { nsColor.readableBehindWhite }

    /// Tint layer over the window's frosted-glass background (strength tuned separately for light and dark mode)
    var frameTint: NSColor {
        let base = nsColor
        let s = strength
        return NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return base.withAlphaComponent(dark ? 0.10 + 0.40 * s : 0.08 + 0.44 * s)
        }
    }
}

extension NSColor {
    /// Accepts "#RRGGBB" or "RRGGBB"
    convenience init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        // UInt32(_:radix:) also accepts a leading sign ("+12345"), which isn't a color
        guard text.count == 6, text.allSatisfy(\.isHexDigit), let value = UInt32(text, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
                  green: CGFloat((value >> 8) & 0xFF) / 255,
                  blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    var hexString: String? {
        guard let c = usingColorSpace(.sRGB) else { return nil }
        let r = Int((c.redComponent * 255).rounded())
        let g = Int((c.greenComponent * 255).rounded())
        let b = Int((c.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", min(255, max(0, r)), min(255, max(0, g)), min(255, max(0, b)))
    }
}

/// The window's bottom tint layer
final class TintView: NSView {
    var color: NSColor = .clear {
        didSet { if color != oldValue { needsDisplay = true } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = color.cgColor }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The file area's rounded card (outer layer draws the shadow, inner layer does the rounded clipping and background)
final class CardShadowView: NSView {
    static let radius: CGFloat = 10

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.16)
        shadow.shadowBlurRadius = 5
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        self.shadow = shadow
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: Self.radius, cornerHeight: Self.radius, transform: nil)
    }
}

final class CardView: NSView {
    /// The active pane in split view: the outline uses the accent color
    var focusColor: NSColor? {
        didSet { if focusColor != oldValue { needsDisplay = true } }
    }
    /// The workspace's background transparency: the card background fades with it, letting the frosted glass show through
    var transparency: CGFloat = 0 {
        didSet { if transparency != oldValue { needsDisplay = true } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = CardShadowView.radius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        // At maximum transparency keep 40% of the background so text stays readable
        layer?.backgroundColor = NSColor.textBackgroundColor.withAlphaComponent(1 - 0.6 * transparency).cgColor
        if let focusColor {
            layer?.borderWidth = 2
            layer?.borderColor = focusColor.withAlphaComponent(0.85).cgColor
        } else {
            layer?.borderWidth = 0.5
            layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.25).cgColor
        }
    }
}

/// Empty area that drags the window (placed at the top of windows without a toolbar)
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            if event.clickCount == 2 {
                // Follows "System Settings › Desktop & Dock › Double-click a window's title bar to"
                switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
                case "Minimize": window.performMiniaturize(nil)
                case "None": break
                default: window.performZoom(nil)
                }
                return
            }
            window.performDrag(with: event)
        }
    }

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}
}

/// Small icon button on the window chrome, with a faint background on hover
struct ChromeIconButton: View {
    let symbol: String
    var help: String = ""
    var enabled = true
    var size: CGFloat = 13
    var width: CGFloat = 28
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(enabled ? .secondary : .quaternary)
                .frame(width: width, height: 26)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(hovering && enabled ? 0.09 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(help)
    }
}

/// Icons of favorite folders in the sidebar tiles
enum FolderSymbol {
    /// The user's pick, else a standard folder's instantly recognizable symbol; nil means the folder's own icon
    static func symbol(for path: String, custom: [String: String]) -> String? {
        custom[path] ?? standard(for: path)
    }

    static func standard(for path: String) -> String? {
        let home = NSHomeDirectory()
        switch path {
        case home: return "house"
        case home + "/Downloads": return "arrow.down.circle"
        case home + "/Documents": return "doc"
        case home + "/Desktop": return "menubar.dock.rectangle"
        case home + "/Pictures": return "photo"
        case home + "/Movies": return "film"
        case home + "/Music": return "music.note"
        case home + "/Library/Mobile Documents/com~apple~CloudDocs": return "icloud"
        case "/Applications": return "square.grid.2x2"
        default: return nil
        }
    }

    /// Choices in settings: outlines, to match the standard ones
    static let choices: [String] = [
        "folder", "doc", "doc.text", "tray", "archivebox", "shippingbox",
        "chevron.left.forwardslash.chevron.right", "terminal", "hammer", "cube", "server.rack", "externaldrive",
        "paintbrush", "photo", "camera", "film", "music.note", "book",
        "briefcase", "graduationcap", "building.2", "person", "cart", "gamecontroller",
        "airplane", "globe", "icloud", "star", "heart", "bolt",
        "leaf", "flag", "bookmark", "tag", "lightbulb", "sparkles",
    ]
}

extension NSColor {
    /// Darkened as far as it takes to read white text on it (4.5 : 1)
    var readableBehindWhite: NSColor {
        guard var c = usingColorSpace(.sRGB) else { return self }
        func linear(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        while 0.2126 * linear(c.redComponent) + 0.7152 * linear(c.greenComponent) + 0.0722 * linear(c.blueComponent) > 1.05 / 4.5 - 0.05,
              let darker = c.blended(withFraction: 0.05, of: .black)?.usingColorSpace(.sRGB) { c = darker }
        return c
    }
}
