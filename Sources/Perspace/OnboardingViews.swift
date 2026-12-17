import AppKit
import Combine
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Onboarding screens: three steps, with progress dots and "繼續" (Continue) at the bottom. The background glow follows the workspace color.
struct OnboardingView: View {
    static let size = NSSize(width: 920, height: 760)
    /// Shared left/right margins for every page: content, the language menu at top right, and the bottom buttons all align to this line
    static let margin: CGFloat = 40

    @ObservedObject var model: OnboardingModel
    let onFinish: () -> Void
    let onSkip: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var tint: Color { Color(nsColor: NSColor(hex: model.colorHex) ?? .systemPurple) }

    var body: some View {
        ZStack {
            VisualEffectBackground(material: .underWindowBackground)
            // Onboarding itself uses the app icon's colors (amber and pink); workspace colors are used only where workspaces are involved
            OnboardingGlow(colors: Brand.glow)
            VStack(spacing: 0) {
                ZStack {
                    stepView
                        .id(model.step)
                        .transition(transition)
                }
                // Full size before the overlay, so the language menu sits at the window's right margin (lined up with 「繼續」),
                // not at the edge of whatever width the page's content happens to have
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .topTrailing) {
                    if model.step == .welcome {
                        LanguageMenu()
                            .padding(.top, 18)
                            .padding(.trailing, Self.margin)
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                bottomBar
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .ignoresSafeArea()
    }

    @ViewBuilder private var stepView: some View {
        switch model.step {
        case .welcome: WelcomeStep(model: model)
        case .setup: SetupStep(model: model)
        case .shortcuts: ShortcutsStep(model: model)
        }
    }

    private var transition: AnyTransition {
        if reduceMotion { return .opacity }
        let distance: CGFloat = 40
        return .asymmetric(
            insertion: .offset(x: model.forward ? distance : -distance).combined(with: .opacity),
            removal: .offset(x: model.forward ? -distance : distance).combined(with: .opacity))
    }

    private var animation: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.45, dampingFraction: 0.88)
    }

    private var bottomBar: some View {
        ZStack {
            HStack(spacing: 6) {
                ForEach(OnboardingModel.Step.allCases, id: \.self) { step in
                    Capsule()
                        .fill(step == model.step ? Brand.pink : Color.primary.opacity(step.rawValue < model.step.rawValue ? 0.35 : 0.15))
                        .frame(width: step == model.step ? 20 : 6, height: 6)
                }
            }
            .animation(animation, value: model.step)
            .animation(.easeInOut(duration: 0.4), value: model.colorHex)

            HStack {
                if model.step == .welcome {
                    Button(L("Skip Tour"), action: onSkip)
                        .help(L("You can watch it again from the menu bar"))
                        .padding(.leading, -8)
                } else {
                    Button {
                        withAnimation(animation) { model.back() }
                    } label: {
                        Label(L("Back [onboarding step]"), systemImage: "chevron.left")
                    }
                    .keyboardShortcut("[", modifiers: .command)
                    .padding(.leading, -8)
                }
                Spacer()
                Button {
                    var finished = false
                    withAnimation(animation) { finished = model.advance() }
                    if finished { onFinish() }
                } label: {
                    HStack(spacing: 6) {
                        Text(model.isLastStep ? L("Get Started") : L("Continue"))
                        Image(systemName: model.isLastStep ? "checkmark" : "arrow.right")
                            .font(.system(size: 11, weight: .bold))
                    }
                }
                .buttonStyle(OnboardingPrimaryButtonStyle(colors: Brand.button))
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canContinue)
            }
            .buttonStyle(PickerTextButtonStyle())
        }
        .padding(.horizontal, Self.margin)
        .padding(.top, 10)
        .padding(.bottom, 22)
    }
}

// MARK: - Language

/// Language menu at the top right of the welcome page. Picking another language relaunches the app and returns straight to onboarding.
private struct LanguageMenu: View {
    @State private var hovering = false
    private let current = AppLanguage.current

    /// The language actually shown (when following the system, whichever translation the app picked)
    private var displayed: AppLanguage {
        if current != .system { return current }
        let code = Bundle.main.preferredLocalizations.first ?? "zh-Hant"
        return AppLanguage.allCases.first { $0 != .system && code.hasPrefix($0.rawValue) } ?? .traditionalChinese
    }

    var body: some View {
        Menu {
            ForEach(AppLanguage.allCases) { language in
                Button {
                    Onboarding.switchLanguage(to: language)
                } label: {
                    if language == current {
                        Label(language.title, systemImage: "checkmark")
                    } else {
                        Text(language.title)
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "globe")
                Text(displayed.title)
            }
            .font(.system(size: 12, weight: .medium))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(Capsule().fill(Color.primary.opacity(hovering ? 0.12 : 0.06)))
        .onHover { hovering = $0 }
        .help(L("Perspace will reopen in the new language and return to this tour"))
    }
}

// MARK: - Step 1: Welcome

/// The first page shows what Perspace does instead of describing it: a one-line promise, then the desktop-switching demo,
/// with the three things it fixes as short captions underneath.
private struct WelcomeStep: View {
    @ObservedObject var model: OnboardingModel
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            Image(nsImage: OnboardingArt.appIcon)
                .resizable()
                .interpolation(.high)
                .frame(width: 64, height: 64)
                .shadow(color: .black.opacity(0.16), radius: 8, y: 4)
                .scaleEffect(appeared || reduceMotion ? 1 : 0.8)
                .opacity(appeared ? 1 : 0)
                .padding(.bottom, 14)

            Text(L("One workspace for every desktop."))
                .font(.system(size: 30, weight: .bold, design: .rounded))
                .padding(.bottom, 8)
            Text(L("No pile of Finder windows, no moving windows around. Each desktop remembers its own folders."))
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 560)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 26)

            ConceptDemo(display: model.snapshot?.current.key.displayUUID, screen: CGSize(width: 520, height: 325), thumbWidth: 124)
                .opacity(appeared ? 1 : 0)
                .offset(y: appeared || reduceMotion ? 0 : 12)

            // The notice is only needed when desktops can't be identified
            if model.snapshot == nil {
                Label(L("Desktops can't be detected right now, so manual mode is used: press %@ to bring up a workspace.", GlobalShortcut.toggle.display),
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.system(size: 12))
                    .padding(.top, 18)
            } else {
                HStack(spacing: 22) {
                    benefit("rectangle.stack.fill", L("No more jumping to another desktop"))
                    benefit("arrow.clockwise", L("Nothing to redo after a restart"))
                    benefit("square.on.square.fill", L("Open the same folder on every desktop"))
                }
                .padding(.top, 24)
                .opacity(appeared ? 1 : 0)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, OnboardingView.margin)
        .onAppear {
            withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.7, dampingFraction: 0.78).delay(0.08)) {
                appeared = true
            }
        }
    }

    private func benefit(_ symbol: String, _ text: String) -> some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: symbol).foregroundStyle(Brand.pink)
        }
        .font(.system(size: 12.5, weight: .medium))
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}

/// A mini Mission Control: thumbnails of three desktops on top (real wallpaper, each with its own workspace), the current desktop below.
/// Every so often it switches to the next desktop, sliding the whole picture sideways and changing the workspace with it.
private struct ConceptDemo: View {
    /// UUID of the current screen: both the thumbnails and the large view use this Mac's real wallpaper
    let display: String?
    var screen = CGSize(width: 600, height: 375)
    var thumbWidth: CGFloat = 146

    private let desks = IntroDesk.all

    @State private var index = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let timer = Timer.publish(every: 2.6, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 18) {
            // The row of desktops along the top of Mission Control
            HStack(alignment: .top, spacing: 20) {
                ForEach(desks.indices, id: \.self) { i in
                    let selected = i == index
                    let color = Color(nsColor: NSColor(hex: desks[i].hex) ?? .systemBlue)
                    VStack(spacing: 6) {
                        MiniDesktop(wallpaper: desks[i].wallpaper, variant: i, display: display,
                                    workspace: (desks[i].name, desks[i].hex, desks[i].symbol),
                                    folders: desks[i].folders, ring: selected ? color : nil, width: thumbWidth)
                            .scaleEffect(selected ? 1.04 : 1)
                            .opacity(selected ? 1 : 0.75)
                        Text(L("Desktop %ld", i + 1))
                            .font(.system(size: 11, weight: selected ? .semibold : .regular))
                            .foregroundStyle(selected ? Color.primary : Color.secondary)
                    }
                }
            }
            .animation(reduceMotion ? .easeInOut(duration: 0.3) : .spring(response: 0.45, dampingFraction: 0.8), value: index)

            // The illustrated Mac screen: the whole picture slides sideways when switching desktops
            ZStack(alignment: .top) {
                let desk = desks[index]
                ZStack {
                    wallpaper(for: desk, variant: index)
                    MiniWorkspaceWindow(name: desk.name, hex: desk.hex, symbol: desk.symbol, folders: desk.folders,
                                        scale: screen.width * 0.62 / 330)
                        .frame(width: screen.width * 0.62, height: screen.width * 0.62 * 210 / 330)
                        .offset(y: -screen.height * 0.03)
                    DockMock(width: screen.width, height: screen.height)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, screen.height * 0.03)
                }
                .id(index)
                .transition(reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .trailing),
                                                                  removal: .move(edge: .leading)))
                MenuBarMock(width: screen.width, height: screen.height, highlight: true)
            }
            .frame(width: screen.width, height: screen.height)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.14)))
            .shadow(color: .black.opacity(0.18), radius: 20, y: 10)
        }
        .onReceive(timer) { _ in
            withAnimation(reduceMotion ? .easeInOut(duration: 0.3) : .spring(response: 0.6, dampingFraction: 0.9)) {
                index = (index + 1) % desks.count
            }
        }
    }

    /// The illustrated wallpaper for this desktop; falls back to its own gradient when the file is missing
    @ViewBuilder
    private func wallpaper(for desk: IntroDesk, variant: Int) -> some View {
        if let image = DesktopWallpaper.image(variant: variant) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fill)
                .frame(width: screen.width, height: screen.height)
                .clipped()
        } else {
            ZStack {
                LinearGradient(colors: desk.wallpaper, startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(colors: [Color.white.opacity(0.18), .clear], center: .topLeading,
                               startRadius: 0, endRadius: screen.width * 0.8)
            }
        }
    }
}

/// Illustrative wallpaper: a soft two-color gradient with a bit of light
private struct DeskWallpaper: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.55, green: 0.72, blue: 0.86), Color(red: 0.62, green: 0.56, blue: 0.86)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [Color.white.opacity(0.35), .clear], center: .topLeading, startRadius: 0, endRadius: 320)
        }
        .opacity(0.75)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct DeskThumbnail: View {
    let hex: String
    let selected: Bool
    var size = CGSize(width: 108, height: 64)
    /// Explicit wallpaper color; nil uses the default soft wallpaper
    var wallpaper: [Color]? = nil

    var body: some View {
        let color = Color(nsColor: NSColor(hex: hex) ?? .systemGray)
        ZStack {
            if let wallpaper {
                LinearGradient(colors: wallpaper, startPoint: .topLeading, endPoint: .bottomTrailing)
            } else {
                DeskWallpaper()
            }
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(color)
                .frame(width: size.width * 0.52, height: size.height * 0.5)
                .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(selected ? color : Color.primary.opacity(0.12), lineWidth: selected ? 2.5 : 1))
        .scaleEffect(selected ? 1.06 : 1)
        .shadow(color: selected ? color.opacity(0.35) : .clear, radius: 8, y: 3)
    }
}

/// Illustrative workspace window: the sidebar has the workspace badge and folders, files on the right. Shared by steps 2 and 3.
struct MiniWorkspaceWindow: View {
    let name: String
    let hex: String
    let symbol: String
    /// Folder names to display
    let folders: [String]
    /// Scale factor for all dimensions (used when the intro animation enlarges it to full screen; text and lines scale too, so nothing blurs)
    var scale: CGFloat = 1

    var body: some View {
        let u = scale
        let theme = WorkspaceTheme(hex: hex, strength: WorkspaceTheme.defaultStrength, symbol: symbol)
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4 * u) {
                HStack(spacing: 4 * u) {
                    Circle().fill(Color(red: 1, green: 0.37, blue: 0.34)).frame(width: 7 * u, height: 7 * u)
                    Circle().fill(Color(red: 1, green: 0.74, blue: 0.18)).frame(width: 7 * u, height: 7 * u)
                    Circle().fill(Color(red: 0.16, green: 0.79, blue: 0.25)).frame(width: 7 * u, height: 7 * u)
                }
                .padding(.bottom, 8 * u)
                HStack(spacing: 6 * u) {
                    RoundedRectangle(cornerRadius: 18 * u * 0.28, style: .continuous)
                        .fill(theme.color)
                        .frame(width: 18 * u, height: 18 * u)
                        .overlay(Image(systemName: symbol)
                            .font(.system(size: 18 * u * 0.46, weight: .semibold))
                            .foregroundStyle(.white))
                    Text(name.isEmpty ? " " : name)
                        .font(.system(size: 11 * u, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75) // Longer names (e.g. "Development") shrink a little before being cut off
                }
                .padding(.bottom, 6 * u)
                ForEach(Array(folders.prefix(5).enumerated()), id: \.offset) { i, folder in
                    HStack(spacing: 5 * u) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 9 * u))
                            .foregroundStyle(theme.color)
                        Text(folder)
                            .font(.system(size: 10 * u))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 6 * u)
                    .padding(.vertical, 3 * u)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 5 * u, style: .continuous)
                        .fill(i == 0 ? theme.color.opacity(0.24) : .clear))
                }
                Spacer(minLength: 0)
            }
            .padding(10 * u)
            .frame(width: 110 * u, alignment: .leading)

            RoundedRectangle(cornerRadius: 8 * u, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor).opacity(0.92))
                .overlay(alignment: .top) {
                    // Files: a row of three
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8 * u), count: 3), spacing: 10 * u) {
                        ForEach(0..<9, id: \.self) { i in
                            VStack(spacing: 4 * u) {
                                RoundedRectangle(cornerRadius: 3 * u)
                                    .fill(i % 4 == 0 ? theme.color.opacity(0.55) : Color.primary.opacity(0.09))
                                    .frame(width: 22 * u, height: 26 * u)
                                RoundedRectangle(cornerRadius: 2 * u).fill(Color.primary.opacity(0.08)).frame(width: 26 * u, height: 4 * u)
                            }
                        }
                    }
                    .padding(10 * u)
                }
                .clipShape(RoundedRectangle(cornerRadius: 8 * u, style: .continuous))
                .padding(6 * u)
        }
        .background(theme.color.opacity(0.20))
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 11 * u, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11 * u, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.12), lineWidth: max(0.5, u)))
        .shadow(color: .black.opacity(0.20), radius: 16 * u, y: 8 * u)
        .animation(.easeInOut(duration: 0.35), value: hex)
    }
}

// MARK: - Workspace editor (bottom half of step 3)

/// Edits the workspace of the currently selected desktop: name, color, icon, folders, with a preview on the right
private struct WorkspaceEditor: View {
    @ObservedObject var model: OnboardingModel
    /// Whether suggested folders exist is checked in the background; redraw once the check finishes
    @ObservedObject private var places = PlacesMonitor.shared
    @State private var dropTargeted = false
    @State private var customizing = false

    private var tint: Color { Color(nsColor: NSColor(hex: model.colorHex) ?? .systemPurple) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 22) {
                // Left: grouped cards like System Settings, labels on the left and content on the right
                VStack(spacing: 0) {
                    SettingRow(title: L("Name")) {
                        VStack(alignment: .leading, spacing: 9) {
                            TextField(L("e.g. Work"), text: $model.name)
                                .textFieldStyle(.plain)
                                .font(.system(size: 14, weight: .semibold))
                                .padding(.horizontal, 10)
                                .frame(height: 30)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color(nsColor: .textBackgroundColor).opacity(0.9)))
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(tint.opacity(0.5), lineWidth: 1))
                            FlowLayout(spacing: 5) {
                                ForEach(OnboardingModel.suggestions, id: \.name) { s in
                                    SuggestionChip(suggestion: s, selected: model.name == s.name, tint: tint) {
                                        model.apply(s)
                                    }
                                }
                            }
                        }
                    }
                    RowDivider()
                    // Color and icon start from sensible picks (a color no other workspace uses, the suggestion's icon),
                    // so they stay folded away until asked for
                    SettingRow(title: L("Style")) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 10) {
                                WorkspaceBadge(theme: WorkspaceTheme(hex: model.colorHex, strength: 0.5, symbol: model.symbol), size: 28)
                                Button {
                                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { customizing.toggle() }
                                } label: {
                                    HStack(spacing: 4) {
                                        Text(L("Customize color and icon"))
                                        Image(systemName: "chevron.down")
                                            .font(.system(size: 9, weight: .bold))
                                            .rotationEffect(.degrees(customizing ? 180 : 0))
                                    }
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                            if customizing {
                                HStack(spacing: 2) {
                                    ForEach(WorkspaceTheme.presets, id: \.hex) { preset in
                                        BigColorSwatch(hex: preset.hex,
                                                       selected: model.colorHex.caseInsensitiveCompare(preset.hex) == .orderedSame) {
                                            model.colorHex = preset.hex
                                        }
                                        .help(WorkspaceTheme.displayName(ofPreset: preset.name))
                                    }
                                    CustomColorButton(hex: $model.colorHex, isCustom: !isPreset)
                                }
                                HStack(spacing: 3) {
                                    ForEach(symbolChoices, id: \.self) { name in
                                        IconChoice(name: name, selected: model.symbol == name, tint: tint) { model.symbol = name }
                                    }
                                }
                            }
                        }
                    }
                    RowDivider()
                    SettingRow(title: L("Folders")) {
                        folderList
                    }
                }
                .padding(.vertical, 4)
                .frame(width: 480)
                .glassCard(cornerRadius: 16)

                // Right: preview, like a small desktop
                ZStack(alignment: .bottom) {
                    if let image = DesktopWallpaper.image(variant: model.selected.wallpaperVariant) {
                        WallpaperFill(image: image)
                    } else {
                        DeskWallpaper()
                    }
                    MiniWorkspaceWindow(name: model.name, hex: model.colorHex, symbol: model.symbol,
                                        folders: (model.pinnedFolders + model.folders).map(FolderPicker.displayName))
                        .frame(width: 232, height: 196)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.bottom, 26)
                    Label(model.selected.label.isEmpty ? L("Preview") : model.selected.label, systemImage: "menubar.dock.rectangle")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .frame(height: 22)
                        .background(Capsule().fill(Color.black.opacity(0.28)))
                        .padding(.bottom, 12)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.10)))
                .shadow(color: .black.opacity(0.10), radius: 18, y: 8)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var isPreset: Bool {
        WorkspaceTheme.presets.contains { $0.hex.caseInsensitiveCompare(model.colorHex) == .orderedSame }
    }

    /// Common icons; if the current choice isn't among them, it goes in the last slot
    private var symbolChoices: [String] {
        var list = Array(WorkspaceTheme.symbols.prefix(4))
        for s in OnboardingModel.suggestions.map(\.symbol) where !list.contains(s) { list.append(s) }
        if !list.contains(model.symbol) { list[list.count - 1] = model.symbol }
        return list
    }

    /// Folders laid out as tiles (four per row): the favorite folders pinned in every workspace (fixed), this workspace's own, then "加入" (Add) last
    private var folderList: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)
        // The same folder can be listed twice (two tabs there): number repeats so each tile keeps its own identity
        var seen: [String: Int] = [:]
        let own = model.folders.map { path -> FolderTileKind in
            seen[path, default: 0] += 1
            return .folder(path, occurrence: seen[path]!)
        }
        let tiles = model.pinnedFolders.map(FolderTileKind.pinned) + own + [.add]
        let rows = Int(ceil(Double(tiles.count) / 4))
        return ScrollView {
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(tiles, id: \.id) { tile in
                    switch tile {
                    case .pinned(let path):
                        FolderTile(path: path, tint: tint, onRemove: nil)
                    case .folder(let path, _):
                        FolderTile(path: path, tint: tint) { model.removeFolder(path) }
                            .transition(.scale(scale: 0.85).combined(with: .opacity))
                    case .add:
                        AddFolderTile(highlighted: dropTargeted, tint: tint) {
                            model.addFolders(Prompt.chooseFolders())
                        }
                    }
                }
            }
            .padding(2)
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: model.folders)
        }
        // Up to two rows show at once; more scroll
        .frame(height: rows > 1 ? 156 : 76)
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    DispatchQueue.main.async { model.addFolders([url]) }
                }
            }
            return true
        }
    }
}

/// One row in a grouped card: a fixed-width label on the left, content on the right
private struct SettingRow<Content: View>: View {
    static var labelWidth: CGFloat { 56 }
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            // Vertically center the label with the first line of controls in each row (about 28 pt tall)
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                // Wide enough for the longest label (Japanese アイコン); shrink rather than truncate if a translation is longer
                .minimumScaleFactor(0.8)
                .frame(width: SettingRow<EmptyView>.labelWidth, height: 28, alignment: .leading)
            content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }
}

private struct RowDivider: View {
    /// Lines up with the content column: row padding + label + spacing
    var body: some View { Divider().padding(.leading, 16 + SettingRow<EmptyView>.labelWidth + 12) }
}

private struct IconChoice: View {
    let name: String
    let selected: Bool
    let tint: Color
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(selected ? Color.white : Color.primary.opacity(0.7))
                .frame(width: 32, height: 28)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? tint : Color.primary.opacity(hovering ? 0.10 : 0.0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: selected)
    }
}

private enum FolderTileKind {
    case pinned(String)
    case folder(String, occurrence: Int)
    case add

    var id: String {
        switch self {
        case .pinned(let path): return "pinned:" + path
        case .folder(let path, let occurrence): return "folder:\(occurrence):" + path
        case .add: return "add"
        }
    }
}

private struct FolderTile: View {
    let path: String
    let tint: Color
    /// nil for a pinned favorite: it's in every workspace and edited in Settings, so it can't be removed here
    let onRemove: (() -> Void)?
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 6) {
            Image(nsImage: IconCache.icon(for: URL(fileURLWithPath: path)))
                .resizable()
                .interpolation(.high)
                .frame(width: 30, height: 30)
            Text(path == NSHomeDirectory() ? L("Home") : FolderPicker.displayName(path))
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity)
        .frame(height: 70)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous)
            .fill(Color(nsColor: .textBackgroundColor).opacity(hovering ? 0.95 : 0.7)))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous)
            .strokeBorder(hovering ? tint.opacity(0.6) : Color.primary.opacity(0.08)))
        .overlay(alignment: .topTrailing) {
            if onRemove == nil {
                Image(systemName: "pin.fill")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(45))
                    .padding(6)
            } else if hovering, let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.white, Color.secondary)
                }
                .buttonStyle(.plain)
                .padding(4)
                .help(L("Remove (doesn't delete the folder itself)"))
                .transition(.opacity)
            }
        }
        .help(onRemove == nil ? L("%@\nFavorite folder: pinned in every workspace; change it in Settings", (path as NSString).abbreviatingWithTildeInPath)
                              : (path as NSString).abbreviatingWithTildeInPath)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
    }
}

/// A frequently used folder not yet added: a faint dashed tile; click to add it
private struct AddFolderTile: View {
    let highlighted: Bool
    let tint: Color
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: highlighted ? "tray.and.arrow.down.fill" : "plus")
                    .font(.system(size: 16, weight: .medium))
                    .frame(height: 28)
                Text(highlighted ? L("Drop to Add") : L("Add Folder"))
                    .font(.system(size: 11))
                    .lineLimit(1)
            }
            .foregroundStyle(highlighted || hovering ? tint : Color.secondary)
            .frame(maxWidth: .infinity)
            .frame(height: 70)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(highlighted ? tint.opacity(0.12) : Color.primary.opacity(hovering ? 0.06 : 0.02)))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(highlighted || hovering ? tint.opacity(0.8) : Color.primary.opacity(0.18),
                              style: StrokeStyle(lineWidth: highlighted ? 1.5 : 1, dash: [4, 3])))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L("You can drag folders in from Finder"))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .animation(.easeOut(duration: 0.15), value: highlighted)
    }
}

struct SuggestionChip: View {
    let suggestion: OnboardingModel.Suggestion
    let selected: Bool
    let tint: Color
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: suggestion.symbol).font(.system(size: 10.5, weight: .semibold))
                Text(suggestion.name)
            }
            .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
            .foregroundStyle(selected ? Color.white : Color.primary.opacity(0.8))
            .padding(.horizontal, 10)
            .frame(height: 25)
            .background(Capsule().fill(selected ? tint : Color.primary.opacity(hovering ? 0.12 : 0.06)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: selected)
    }
}

/// A bit larger than the manager window's swatches; when selected, a gap and then a ring of the color around it
private struct BigColorSwatch: View {
    let hex: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        let color = Color(nsColor: NSColor(hex: hex) ?? .systemGray)
        Button(action: action) {
            Circle()
                .fill(color)
                .frame(width: 20, height: 20)
                .padding(3)
                .overlay(Circle().strokeBorder(color, lineWidth: selected ? 2 : 0))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.15), value: selected)
    }
}

/// Rainbow dot: opens the system color panel to pick any color
struct CustomColorButton: View {
    @Binding var hex: String
    let isCustom: Bool
    @StateObject private var bridge = ColorPanelBridge()

    var body: some View {
        Button {
            bridge.open(initial: NSColor(hex: hex) ?? .systemPurple) { hex = $0 }
        } label: {
            ZStack {
                Circle()
                    .fill(AngularGradient(colors: [.red, .orange, .yellow, .green, .cyan, .blue, .purple, .pink, .red],
                                          center: .center))
                    .frame(width: 20, height: 20)
                if isCustom {
                    Circle()
                        .fill(Color(nsColor: NSColor(hex: hex) ?? .systemGray))
                        .frame(width: 12, height: 12)
                        .overlay(Circle().strokeBorder(Color.white, lineWidth: 1.5))
                }
            }
            .padding(3)
            .overlay(Circle().strokeBorder(Color.primary.opacity(isCustom ? 0.6 : 0), lineWidth: 2))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(L("Custom Color"))
    }
}

final class ColorPanelBridge: NSObject, ObservableObject {
    private var onChange: ((String) -> Void)?
    /// Which one the color panel is currently connected to
    private static var activeID: ObjectIdentifier?

    deinit {
        // When leaving this step (or ending onboarding), disconnect and close the shared color panel so it doesn't point at a freed object
        guard Self.activeID == ObjectIdentifier(self) else { return }
        Self.activeID = nil
        let panel = NSColorPanel.shared
        panel.setTarget(nil)
        panel.setAction(nil)
        panel.orderOut(nil)
    }

    func open(initial: NSColor, onChange: @escaping (String) -> Void) {
        self.onChange = onChange
        Self.activeID = ObjectIdentifier(self)
        let panel = NSColorPanel.shared
        panel.showsAlpha = false
        panel.color = initial
        panel.setTarget(self)
        panel.setAction(#selector(changed(_:)))
        panel.orderFront(nil)
    }

    @objc private func changed(_ sender: NSColorPanel) {
        if let hex = sender.color.hexString { onChange?(hex) }
    }
}

// MARK: - Step 3: Set up your desktops

/// All desktops on top (grouped by screen); click one to set it up below: ask when switching to it, create a new workspace, or use an existing one.
private struct SetupStep: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            StepHeader(eyebrow: L("Set up your desktops"),
                       title: L("Give each desktop a workspace"),
                       subtitle: model.snapshot == nil
                           ? L("Desktops can't be detected right now. Press %@ to bring up this workspace.", GlobalShortcut.toggle.display)
                           : L("Start with the desktop you're on. Click other desktops above to set them up too; any you skip will ask when you switch to them."))
            if model.plans.count > 1 {
                DesktopStrip(model: model)
            }
            ModeBar(model: model)
            Group {
                if model.selected.hasWorkspace {
                    WorkspaceEditor(model: model)
                } else {
                    LaterPlaceholder(model: model)
                }
            }
            .id("\(model.selectedID)-\(model.selected.hasWorkspace)")
            .transition(.opacity)
        }
        .animation(.easeInOut(duration: 0.2), value: model.selectedID)
        .animation(.easeInOut(duration: 0.2), value: model.selected.hasWorkspace)
        .padding(.horizontal, OnboardingView.margin)
        .padding(.top, 26)
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// Thumbnails of all desktops, grouped by screen in a single row (scrolls horizontally when there are too many)
private struct DesktopStrip: View {
    @ObservedObject var model: OnboardingModel
    private let thumbWidth: CGFloat = 104
    private let inset: CGFloat = 14

    private struct Group: Identifiable {
        let id: String
        let name: String
        var plans: [OnboardingModel.DesktopPlan]
    }

    private var groups: [Group] {
        var result: [Group] = []
        for plan in model.plans {
            guard let space = plan.space else { continue }
            let uuid = space.key.displayUUID
            if let i = result.firstIndex(where: { $0.id == uuid }) {
                result[i].plans.append(plan)
            } else {
                result.append(Group(id: uuid, name: SpaceReader.displayName(for: uuid, ordinal: space.displayOrdinal),
                                    plans: [plan]))
            }
        }
        return result
    }

    var body: some View {
        let groups = self.groups
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 22) {
                ForEach(Array(groups.enumerated()), id: \.element.id) { g, group in
                    if g > 0 {
                        // Each screen numbers its desktops from 1, so a divider keeps two "桌面 1" (Desktop 1) from reading as the same desktop
                        Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 1).padding(.vertical, 4)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        if groups.count > 1 { DisplayHeader(name: group.name) }
                        HStack(alignment: .top, spacing: 14) {
                            ForEach(group.plans) { plan in
                                StripItem(model: model, plan: plan, display: group.id,
                                          wallpaper: IntroDesk.wallpapers[g % IntroDesk.wallpapers.count],
                                          variant: plan.wallpaperVariant, width: thumbWidth)
                            }
                        }
                    }
                }
            }
            // Leave room around the edges for the selection outline's glow so the scroll view's edges don't clip it
            .padding(inset)
        }
        .padding(-inset)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// One desktop in the desktop row: thumbnail, "桌面 N" (Desktop N), and its current plan
private struct StripItem: View {
    @ObservedObject var model: OnboardingModel
    let plan: OnboardingModel.DesktopPlan
    let display: String
    let wallpaper: [Color]
    let variant: Int
    let width: CGFloat
    @State private var hovering = false

    var body: some View {
        let selected = plan.id == model.selectedID
        let color = Color(nsColor: NSColor(hex: plan.draft.colorHex) ?? .systemGray)
        Button { model.select(plan.id) } label: {
            VStack(alignment: .leading, spacing: 5) {
                MiniDesktop(wallpaper: wallpaper, variant: variant, display: display,
                            workspace: plan.hasWorkspace ? (plan.draft.name, plan.draft.colorHex, plan.draft.symbol) : nil,
                            folders: plan.draft.folders.isEmpty ? MiniDesktop.sampleFolders
                                : plan.draft.folders.map(FolderPicker.displayName),
                            ring: selected ? Brand.pink : nil, hovering: hovering, width: width, showsCreateHint: false)
                Text(L("Desktop %ld", plan.index))
                    .font(.system(size: 11, weight: selected ? .semibold : .medium))
                    .lineLimit(1)
                    .padding(.top, 2)
                Group {
                    if plan.isCurrent {
                        Label(L("You are here"), systemImage: "location.fill")
                            .foregroundStyle(Brand.pink)
                    } else if plan.hasWorkspace {
                        HStack(spacing: 4) {
                            Circle().fill(color).frame(width: 7, height: 7)
                            Text(plan.draft.name).lineLimit(1)
                        }
                        .foregroundStyle(.secondary)
                    } else {
                        Text(L("Ask Later")).foregroundStyle(.tertiary)
                    }
                }
                .font(.system(size: 10.5, weight: .medium))
                .frame(height: 14, alignment: .leading)
            }
            .frame(width: width, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(L("Click to set up this desktop"))
    }
}

/// How the selected desktop is set up: ask when switching to it / create a new workspace / use an existing one
private struct ModeBar: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        let plan = model.selected
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(plan.label.isEmpty ? L("This desktop") : plan.label)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                if plan.isCurrent {
                    Text(L("The desktop you're on now")).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 12)
            // Hide the picker when there's only one option (the current desktop, with no existing workspaces to pick)
            if !plan.isCurrent || !model.availableWorkspaces.isEmpty {
            HStack(spacing: 2) {
                if !plan.isCurrent {
                    ModeButton(title: L("Ask Later"), symbol: "clock", selected: plan.mode == .later) {
                        model.setMode(.later)
                    }
                }
                ModeButton(title: L("New Workspace [create option]"), symbol: "plus", selected: plan.mode == .create) {
                    model.setMode(.create)
                }
                if !model.availableWorkspaces.isEmpty {
                    existingMenu(plan)
                }
            }
            .padding(3)
            .background(Capsule().fill(Color.primary.opacity(0.06)))
            }
        }
        .frame(minHeight: 32)
    }

    private func existingMenu(_ plan: OnboardingModel.DesktopPlan) -> some View {
        var current: Workspace?
        if case .existing(let id) = plan.mode { current = Store.shared.workspace(id) }
        // Not using SwiftUI's Menu: on macOS the borderlessButton style drops the custom padding, capsule background, and chevron,
        // so it doesn't line up with the neighboring buttons. Use the same button style instead and pop up the menu manually on press.
        return ModeButton(title: current.map { L("Use “%@”", $0.name) } ?? L("Use Existing"),
                          symbol: "square.stack", selected: current != nil, showsChevron: true) {
            let menu = NSMenu()
            for ws in model.availableWorkspaces {
                let item = ClosureMenuItem(ws.name) { [model] in model.setMode(.existing(ws.id)) }
                item.state = ws.id == current?.id ? .on : .off
                menu.addItem(item)
            }
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
    }
}

private struct ModeButton: View {
    let title: String
    let symbol: String
    let selected: Bool
    var showsChevron = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold))
                Text(title).lineLimit(1)
                if showsChevron {
                    Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .bold))
                }
            }
            .font(.system(size: 12, weight: selected ? .semibold : .medium))
            .foregroundStyle(selected ? Color.primary : Color.secondary)
            .padding(.horizontal, 12)
            .frame(height: 26)
            .background(Capsule()
                .fill(selected ? Color(nsColor: .controlBackgroundColor) : Color.primary.opacity(hovering ? 0.06 : 0))
                .shadow(color: .black.opacity(selected ? 0.12 : 0), radius: 2, y: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: selected)
    }
}

/// A desktop set to "切過去時再問" (Ask when switching here): an explanation plus a button to create one
private struct LaterPlaceholder: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "rectangle.dashed")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.secondary)
            Text(L("Leave this desktop for now"))
                .font(.system(size: 16, weight: .semibold))
            Text(L("When you switch to this desktop, Perspace will ask which workspace to use. You can also create one now."))
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                model.setMode(.create)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus").font(.system(size: 11, weight: .bold))
                    Text(L("New Workspace [create option]"))
                }
            }
            .buttonStyle(OnboardingPrimaryButtonStyle(colors: Brand.button))
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 300)
        .glassCard(cornerRadius: 16)
    }
}

/// The illustrated desktops' wallpapers (Resources/Wallpapers, rendered by scripts/make-wallpapers.mjs): the website footer's
/// soft aurora with the Perspace wordmark, each in its own colors. Used instead of the user's own wallpaper, whose file can sit in
/// a protected folder (Desktop, Documents, iCloud Drive…) where reading it would interrupt the intro with a permission prompt.
/// Also gives the screen's aspect ratio, so the thumbnails are shaped like the user's screen.
enum DesktopWallpaper {
    static let count = 4
    private static var thumbnails: [Int: NSImage?] = [:]

    /// Packaged builds read from the app's Resources/Wallpapers; running directly (swift run, Xcode) reads the project's files
    static func url(_ variant: Int) -> URL? {
        let name = "wallpaper-\(variant % count + 1)"
        if let url = Bundle.main.url(forResource: name, withExtension: "jpg", subdirectory: "Wallpapers") { return url }
        #if DEBUG
        // Debug only, so release binaries don't embed the build machine's source path
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let local = project.appendingPathComponent("Resources/Wallpapers/\(name).jpg")
        if FileManager.default.fileExists(atPath: local.path) { return local }
        #endif
        return nil
    }

    /// A small copy for thumbnails and the onboarding illustrations
    static func image(variant: Int) -> NSImage? {
        let key = variant % count
        if let cached = thumbnails[key] { return cached }
        var image: NSImage?
        if let url = url(key), let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1200,
            ]
            if let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }
        }
        thumbnails[key] = .some(image)
        return image
    }

    /// Screen aspect ratio; portrait or odd sizes are clamped to a reasonable range so thumbnails don't get too tall
    static func aspect(forDisplayUUID uuid: String) -> CGFloat {
        let uuid = String(uuid.split(separator: "#").first ?? Substring(uuid)) // Fake screen used in tests
        guard let frame = SpaceReader.screen(forDisplayUUID: uuid)?.frame, frame.height > 0 else { return 16 / 10 }
        return min(2.4, max(1.3, frame.width / frame.height))
    }
}

/// Header for a screen group
private struct DisplayHeader: View {
    let name: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "display").font(.system(size: 11, weight: .medium))
            Text(name).font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
        }
        .foregroundStyle(.secondary)
    }
}

/// A scaled-down desktop that looks as much as possible like a Mission Control thumbnail: real wallpaper, menu bar, Dock;
/// shows its window in the middle when it has a workspace, or a "建立工作區" (Create Workspace) button when it doesn't
private struct MiniDesktop: View {
    /// Content is designed at this width, then scaled proportionally
    static let designWidth: CGFloat = 172
    static let sampleFolders = ["Desktop", "Documents", "Downloads"]
    private static let corner: CGFloat = 7

    /// Fallback gradient when the illustrated wallpaper is missing
    let wallpaper: [Color]
    /// Which illustrated wallpaper (DesktopWallpaper) this desktop shows
    var variant = 0
    /// The screen's UUID; used for the aspect ratio
    var display: String? = nil
    /// Name, color, icon; nil means this desktop has no workspace yet
    let workspace: (name: String, hex: String, symbol: String)?
    var folders: [String] = MiniDesktop.sampleFolders
    var ring: Color? = nil
    var hovering = false
    /// Display width
    var width: CGFloat = MiniDesktop.designWidth
    /// Whether to show "建立工作區" (Create Workspace) in the middle when there's no workspace
    var showsCreateHint = true

    static func height(display: String?, width: CGFloat) -> CGFloat {
        width / (display.map(DesktopWallpaper.aspect) ?? 16 / 10)
    }

    private var designHeight: CGFloat { Self.height(display: display, width: Self.designWidth) }

    var body: some View {
        let scale = width / Self.designWidth
        content
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: width, height: designHeight * scale, alignment: .topLeading)
            .shadow(color: .black.opacity(0.22), radius: 6, y: 3)
            // The selection outline is drawn inside the thumbnail's edge: it never overflows the card and isn't clipped at the far left of the scroll view
            .overlay(
                RoundedRectangle(cornerRadius: Self.corner * scale, style: .continuous)
                    .strokeBorder(ring ?? .clear, lineWidth: 3)
            )
            .shadow(color: (ring ?? .clear).opacity(0.35), radius: 8, y: 2)
    }

    private var content: some View {
        let w = Self.designWidth
        let h = designHeight
        return ZStack {
            wallpaperView(width: w, height: h)
            Color.black.opacity(workspace == nil ? (hovering ? 0.30 : 0.14) : 0)
            VStack(spacing: 0) {
                MenuBarMock(width: w, height: 120, highlight: false)
                Spacer(minLength: 0)
                DockMock(width: w, height: h)
                    .padding(.bottom, 3)
            }
            if let ws = workspace {
                MiniWorkspaceWindow(name: ws.name, hex: ws.hex, symbol: ws.symbol, folders: folders)
                    .frame(width: 330, height: 210)
                    .scaleEffect(w * 0.6 / 330)
                    .frame(width: w, height: h)
                    .offset(y: -1)
                    .transition(.scale(scale: 0.7).combined(with: .opacity))
            } else if showsCreateHint {
                HStack(spacing: 4) {
                    Image(systemName: "plus").font(.system(size: 10, weight: .bold))
                    Text(L("New Workspace [create button]")).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.black.opacity(hovering ? 0.55 : 0.35)))
                .overlay(Capsule().strokeBorder(Color.white.opacity(hovering ? 0.65 : 0.35), lineWidth: 0.8))
                .scaleEffect(hovering ? 1.06 : 1)
                .transition(.opacity)
            }
        }
        .frame(width: w, height: h)
        .clipShape(RoundedRectangle(cornerRadius: Self.corner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
            .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8))
        .animation(.easeOut(duration: 0.15), value: hovering)
    }

    @ViewBuilder
    private func wallpaperView(width: CGFloat, height: CGFloat) -> some View {
        if let image = DesktopWallpaper.image(variant: variant) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fill)
                .frame(width: width, height: height)
                .clipped()
        } else {
            ZStack {
                LinearGradient(colors: wallpaper, startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(colors: [Color.white.opacity(0.18), .clear], center: .topLeading,
                               startRadius: 0, endRadius: width)
            }
        }
    }
}

// MARK: - Step 4: Shortcut and settings

private struct ShortcutsStep: View {
    @ObservedObject var model: OnboardingModel
    @ObservedObject private var toggle = GlobalShortcut.toggle
    @ObservedObject private var manager = GlobalShortcut.manager
    @ObservedObject private var picker = GlobalShortcut.picker

    private var tint: Color { Brand.pink }

    var body: some View {
        VStack(spacing: 0) {
            StepHeader(eyebrow: L("Last step"),
                       title: L("Just remember one shortcut"),
                       subtitle: L("On any desktop, press %@ to show or hide that desktop's workspace.", toggle.display),
                       centered: true)
                .padding(.bottom, 24)

            HStack(spacing: 10) {
                ForEach(Array(toggle.keycaps.enumerated()), id: \.offset) { _, cap in
                    BigKey(text: cap.face, caption: cap.caption, width: cap.caption == "space" ? 200 : 70,
                           lit: model.hotKeyTried, tint: tint)
                }
            }
            .overlay(alignment: .topTrailing) {
                if model.hotKeyTried {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 26))
                        .foregroundStyle(.white, .green)
                        .background(Circle().fill(.white).padding(3))
                        .offset(x: 12, y: -12)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .scaleEffect(model.hotKeyTried ? 1.03 : 1)
            .animation(.spring(response: 0.35, dampingFraction: 0.6), value: model.hotKeyTried)

            Text(model.hotKeyTried ? L("That's it! Do this on any desktop to bring up its workspace.")
                 : (toggle.registrationFailed ? L("%@ is taken by another app. Pick a combination that works for you.", toggle.display) : L("Try pressing it now")))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(model.hotKeyTried ? Color.green : (toggle.registrationFailed ? Color.orange : Color.secondary))
                .padding(.top, 14)
                .animation(.easeOut(duration: 0.2), value: model.hotKeyTried)

            // Changing it right here matters most when it clashes with another app that also uses it
            HStack(spacing: 6) {
                Text(toggle.registrationFailed ? L("Click to record a new one:") : L("Prefer a different shortcut?"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
                ShortcutRecorder(shortcut: toggle)
                    .controlSize(.small)
            }
            .padding(.top, 8)
            .padding(.bottom, 22)

            VStack(alignment: .leading, spacing: 0) {
                if manager.combo != nil {
                    ShortcutLine(keys: manager.display, text: L("Manage workspaces and settings"))
                    Divider().padding(.vertical, 8)
                }
                if picker.combo != nil {
                    ShortcutLine(keys: picker.display, text: L("Choose the workspace for this desktop"))
                    Divider().padding(.vertical, 8)
                }
                HStack(spacing: 14) {
                    Image(nsImage: StatusMenuController.icon)
                        .renderingMode(.template)
                        .frame(width: 30, height: 22)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Color.secondary.opacity(0.15)))
                        .frame(width: ShortcutLine.slot, alignment: .leading)
                    Text(L("The Perspace icon in the menu bar: all your workspaces live there"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .frame(width: 520)
            .glassCard()
            .padding(.bottom, 12)

            // Preferences get their own card: they're switches, not things to memorize
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Open at Login")).font(.system(size: 12.5, weight: .medium))
                        if !model.canUseLoginItem {
                            Text(L("Move Perspace to the Applications folder first for this option to work."))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    Spacer(minLength: 12)
                    Toggle("", isOn: Binding(get: { model.loginEnabled }, set: { _ in model.toggleLoginItem() }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .tint(tint)
                        .disabled(!model.canUseLoginItem)
                }
                Divider().padding(.vertical, 8)
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Ask which workspace to use on desktops that aren't set up")).font(.system(size: 12.5, weight: .medium))
                        Text(L("If off, those desktops stay empty until you press %@.", toggle.display))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 12)
                    Toggle("", isOn: $model.askOnUnbound)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .tint(tint)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .frame(width: 520)
            .glassCard()
        }
        .padding(.bottom, 10)
        .frame(maxHeight: .infinity, alignment: .center)
    }
}

private struct BigKey: View {
    let text: String
    let caption: String
    let width: CGFloat
    let lit: Bool
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(text)
                .font(.system(size: 22, weight: .regular, design: .rounded))
            Spacer(minLength: 0)
            Text(caption)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(width: width, height: 64, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
                .shadow(color: .black.opacity(0.22), radius: 0, y: 2.5)
                .shadow(color: lit ? tint.opacity(0.5) : .black.opacity(0.06), radius: lit ? 14 : 6, y: 3))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(lit ? tint : Color.primary.opacity(0.14), lineWidth: lit ? 1.5 : 1))
    }
}

private struct ShortcutLine: View {
    let keys: String
    let text: String

    var body: some View {
        HStack(spacing: 14) {
            KeyCap(keys, font: .system(size: 12, weight: .medium, design: .rounded))
                .frame(width: Self.slot, alignment: .leading)
            Text(text)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
    }

    /// Left column width: shortcuts and icons are all left-aligned in this column
    static let slot: CGFloat = 104
}

// MARK: - Shared components

enum OnboardingArt {
    /// The app icon. When running directly (swift run) there's no .app bundle, so read the source image from the project
    static let appIcon: NSImage = {
        if Bundle.main.bundlePath.hasSuffix(".app") { return NSApp.applicationIconImage }
        let candidates = [
            FileManager.default.currentDirectoryPath + "/Resources/icon-1024.png",
            URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
                .appendingPathComponent("../../Resources/icon-1024.png").path,
        ]
        for path in candidates {
            if let image = NSImage(contentsOfFile: path) { return image }
        }
        return NSApp.applicationIconImage
    }()
}

private struct StepHeader: View {
    let eyebrow: String
    let title: String
    let subtitle: String
    var centered = false

    var body: some View {
        VStack(alignment: centered ? .center : .leading, spacing: 6) {
            Text(eyebrow)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            Text(title)
                .font(.system(size: 26, weight: .bold, design: .rounded))
            Text(subtitle)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .lineSpacing(2)
                .multilineTextAlignment(centered ? .center : .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: centered ? 540 : .infinity, alignment: centered ? .center : .leading)
    }
}

private extension View {
    /// Translucent card background
    func glassCard(cornerRadius: CGFloat = 14) -> some View {
        background(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color(nsColor: .textBackgroundColor).opacity(0.45)))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08)))
    }
}

/// The app icon's colors: amber and pink
enum Brand {
    static let amber = Color(red: 0.95, green: 0.69, blue: 0.33)
    static let pink = Color(red: 0.92, green: 0.47, blue: 0.57)
    static let peach = Color(red: 1.0, green: 0.80, blue: 0.62)
    static var glow: [Color] { [amber, pink, peach] }
    /// Deeper than the glow colors: white button text on the light amber didn't have enough contrast
    static var button: [Color] { [Color(red: 0.88, green: 0.52, blue: 0.20), Color(red: 0.84, green: 0.33, blue: 0.47)] }
}

/// Colorful background glow: the first color at top left, the second at bottom right, the third at top right
struct OnboardingGlow: View {
    let colors: [Color]
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let strength = scheme == .dark ? 0.9 : 0.75
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            ZStack {
                Circle()
                    .fill(colors[0])
                    .frame(width: w * 0.8, height: w * 0.8)
                    .position(x: w * 0.08, y: -h * 0.05)
                    .blur(radius: 130)
                    .opacity(0.50 * strength)
                Circle()
                    .fill(colors[1 % colors.count])
                    .frame(width: w * 0.6, height: w * 0.6)
                    .position(x: w * 1.0, y: h * 1.05)
                    .blur(radius: 130)
                    .opacity(0.42 * strength)
                Circle()
                    .fill(colors[2 % colors.count])
                    .frame(width: w * 0.35, height: w * 0.35)
                    .position(x: w * 0.85, y: h * 0.08)
                    .blur(radius: 110)
                    .opacity(0.25 * strength)
            }
        }
        .allowsHitTesting(false)
    }
}

struct OnboardingPrimaryButtonStyle: ButtonStyle {
    /// One color is a solid fill; two or more make a left-to-right gradient
    let colors: [Color]

    func makeBody(configuration: Configuration) -> some View {
        StyledBody(configuration: configuration, colors: colors)
    }

    private struct StyledBody: View {
        let configuration: Configuration
        let colors: [Color]
        private var tint: Color { colors.last ?? .accentColor }
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 20)
                .frame(height: 34)
                .background(
                    Capsule()
                        .fill(LinearGradient(colors: colors.count > 1 ? colors : [tint, tint], startPoint: .leading, endPoint: .trailing))
                        .overlay(Capsule().fill(LinearGradient(colors: [.white.opacity(hovering ? 0.22 : 0.15), .clear],
                                                               startPoint: .top, endPoint: .bottom)))
                        .shadow(color: tint.opacity(isEnabled ? 0.45 : 0), radius: 10, y: 4))
                .opacity(isEnabled ? (configuration.isPressed ? 0.85 : 1) : 0.4)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
                .animation(.easeOut(duration: 0.12), value: hovering)
                .contentShape(Capsule())
                .onHover { hovering = $0 }
        }
    }
}

/// A horizontal layout that wraps (used for the name-suggestion chips)
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, maxWidth: proposal.width ?? .infinity)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews, maxWidth: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, maxWidth: CGFloat) -> [Row] {
        var rows: [Row] = [Row()]
        for (i, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            let isEmpty = rows[rows.count - 1].indices.isEmpty
            if !isEmpty && rows[rows.count - 1].width + spacing + size.width > maxWidth {
                rows.append(Row())
            }
            let added = rows[rows.count - 1].indices.isEmpty ? size.width : size.width + spacing
            rows[rows.count - 1].indices.append(i)
            rows[rows.count - 1].width += added
            rows[rows.count - 1].height = max(rows[rows.count - 1].height, size.height)
        }
        return rows
    }
}

/// Fills a panel with a wallpaper. A panel narrower than the wallpaper (a small window) would crop its sides, cutting the
/// "Perspace" wordmark down to a few huge letters; there the wallpaper fits the width at the bottom instead, over a blurred copy of itself.
struct WallpaperFill: View {
    let image: NSImage

    var body: some View {
        GeometryReader { geo in
            let imageAspect = image.size.width / max(image.size.height, 1)
            let panelAspect = geo.size.width / max(geo.size.height, 1)
            ZStack(alignment: .bottom) {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .blur(radius: panelAspect < imageAspect ? 28 : 0)
                    .clipped()
                if panelAspect < imageAspect {
                    Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                        .frame(width: geo.size.width)
                        // Fades in from the blurred fill, so there's no visible top edge
                        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.4)],
                                             startPoint: .top, endPoint: .bottom))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}
