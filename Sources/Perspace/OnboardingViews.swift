import AppKit
import Combine
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Onboarding screens: five steps, with progress dots and "繼續" (Continue) at the bottom. The background glow follows the workspace color.
struct OnboardingView: View {
    static let size = NSSize(width: 920, height: 800)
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
        case .welcome: WelcomeStep(tint: Brand.pink)
        case .concept: ConceptStep(model: model)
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
                    Button(L("略過導覽"), action: onSkip)
                        .help(L("之後可以從選單列重新觀看"))
                        .padding(.leading, -8)
                } else {
                    Button {
                        withAnimation(animation) { model.back() }
                    } label: {
                        Label(L("上一步"), systemImage: "chevron.left")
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
                        Text(model.isLastStep ? L("開始使用") : L("繼續"))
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
        .help(L("切換後 Perspace 會重新開啟，並回到這個導覽"))
    }
}

// MARK: - Step 1: Welcome

private struct WelcomeStep: View {
    let tint: Color
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            ZStack {
                Circle()
                    .fill(tint)
                    .frame(width: 130, height: 130)
                    .blur(radius: 46)
                    .opacity(appeared ? 0.55 : 0)
                Image(nsImage: OnboardingArt.appIcon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 112, height: 112)
                    .shadow(color: .black.opacity(0.18), radius: 12, y: 6)
                    .scaleEffect(appeared || reduceMotion ? 1 : 0.8)
                    .opacity(appeared ? 1 : 0)
            }
            .padding(.bottom, 20)

            Text(L("每個桌面，一個工作區。"))
                .font(.system(size: 32, weight: .bold, design: .rounded))
                .padding(.bottom, 10)
            Text(L("你用好幾個桌面把工作分開，但 Finder 不會跟著分開。Perspace 讓每個桌面都有自己的一組資料夾，切到哪個桌面，那份工作就在那裡等你。"))
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(2)
                .frame(maxWidth: 560)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 30)

            FeatureGrid(items: [
                FeatureItem(symbol: "rectangle.stack.fill", hex: WorkspaceTheme.presets[0].hex,
                            title: L("不會再被拉到別的桌面"),
                            problem: L("在 Finder 打開資料夾，常常跳到另一個桌面的舊視窗。"),
                            fix: L("每個桌面有自己的視窗，一直留在你現在的桌面。")),
                FeatureItem(symbol: "arrow.clockwise", hex: WorkspaceTheme.presets[1].hex,
                            title: L("重開機不用重新整理"),
                            problem: L("重開機後，每個桌面都要重新打開 Finder、一個個排好。"),
                            fix: L("切到哪個桌面，分頁和停留的位置就自動回來。")),
                FeatureItem(symbol: "square.on.square.fill", hex: WorkspaceTheme.presets[2].hex,
                            title: L("同一個資料夾，各開各的"),
                            problem: L("同一個資料夾在 Finder 只有一個視窗，兩個桌面互相搶。"),
                            fix: L("兩個桌面都開 Downloads，也是各自獨立的分頁。")),
            ])
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared || reduceMotion ? 0 : 12)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, OnboardingView.margin)
        .onAppear {
            withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.7, dampingFraction: 0.78).delay(0.08)) {
                appeared = true
            }
        }
    }
}

/// Content of one "Finder's problem → Perspace's approach" card
private struct FeatureItem {
    let symbol: String
    let hex: String
    let title: String
    let problem: String
    let fix: String
}

/// The three cards are laid out as a table: icon, title, Finder, and Perspace each take a row,
/// so no matter which card has longer text, each section starts at the same height across all three cards.
private struct FeatureGrid: View {
    let items: [FeatureItem]
    private let spacing: CGFloat = 12
    private let inset: CGFloat = 16

    var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: spacing, verticalSpacing: 12) {
            GridRow {
                ForEach(items.indices, id: \.self) { i in
                    WorkspaceBadge(theme: WorkspaceTheme(hex: items[i].hex, strength: 0.5, symbol: items[i].symbol), size: 30)
                        .cell(inset)
                }
            }
            GridRow {
                ForEach(items.indices, id: \.self) { i in
                    Text(items[i].title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                        .cell(inset)
                }
            }
            GridRow {
                ForEach(items.indices, id: \.self) { i in
                    line(icon: "xmark.circle.fill", color: .secondary, label: "Finder", text: items[i].problem)
                        .cell(inset)
                }
            }
            GridRow {
                ForEach(items.indices, id: \.self) { i in
                    line(icon: "checkmark.circle.fill", color: Brand.pink, label: "Perspace", text: items[i].fix)
                        .cell(inset)
                }
            }
        }
        .padding(.vertical, inset)
        // Card backgrounds: three rounded cards as wide as the columns
        .background(
            HStack(spacing: spacing) {
                ForEach(items.indices, id: \.self) { _ in
                    Color.clear
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .glassCard()
                }
            }
        )
    }

    private func line(icon: String, color: Color, label: String, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 11.5))
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(color)
                Text(text)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineSpacing(1.5)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private extension View {
    /// One cell of the table: columns share the width equally, with the card's padding on both sides
    func cell(_ inset: CGFloat) -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, inset)
    }
}

// MARK: - Step 2: Concept demo

private struct ConceptStep: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        VStack(spacing: 0) {
            StepHeader(eyebrow: L("運作方式"),
                       title: L("切換桌面，工作區就跟著換"),
                       subtitle: L("不用開一堆 Finder，也不用搬視窗。每個桌面記得自己的資料夾。"),
                       centered: true)
                .padding(.bottom, 24)
            ConceptDemo(display: model.snapshot?.current.key.displayUUID)
            // The notice is only needed when desktops can't be identified; the desktop count is listed on the next page
            if model.snapshot == nil {
                Label(L("目前無法辨識桌面，會改用手動模式：按 ⌥ Space 叫出工作區。"),
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.system(size: 12))
                    .padding(.top, 18)
            }
        }
        // Slightly below dead center, which balances better with the space above
        .padding(.top, 24)
        .frame(maxHeight: .infinity, alignment: .center)
    }
}

/// A mini Mission Control: thumbnails of three desktops on top (real wallpaper, each with its own workspace), the current desktop below.
/// Every so often it switches to the next desktop, sliding the whole picture sideways and changing the workspace with it.
private struct ConceptDemo: View {
    /// UUID of the current screen: both the thumbnails and the large view use this Mac's real wallpaper
    let display: String?

    private let desks = IntroDesk.all
    private let screen = CGSize(width: 600, height: 375)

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
                        MiniDesktop(wallpaper: desks[i].wallpaper, display: display,
                                    workspace: (desks[i].name, desks[i].hex, desks[i].symbol),
                                    folders: desks[i].folders, ring: selected ? color : nil, width: 146)
                            .scaleEffect(selected ? 1.04 : 1)
                            .opacity(selected ? 1 : 0.75)
                        Text(L("桌面 %ld", i + 1))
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
                    wallpaper(for: desk)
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

    /// This Mac's real wallpaper; falls back to this illustrated desktop's own gradient when it can't be read
    @ViewBuilder
    private func wallpaper(for desk: IntroDesk) -> some View {
        if let display, let image = DesktopWallpaper.image(forDisplayUUID: display) {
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

    private var tint: Color { Color(nsColor: NSColor(hex: model.colorHex) ?? .systemPurple) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 22) {
                // Left: grouped cards like System Settings, labels on the left and content on the right
                VStack(spacing: 0) {
                    SettingRow(title: L("名稱")) {
                        VStack(alignment: .leading, spacing: 9) {
                            TextField(L("例如：工作"), text: $model.name)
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
                    SettingRow(title: L("顏色")) {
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
                    }
                    RowDivider()
                    SettingRow(title: L("圖示")) {
                        HStack(spacing: 3) {
                            ForEach(symbolChoices, id: \.self) { name in
                                IconChoice(name: name, selected: model.symbol == name, tint: tint) { model.symbol = name }
                            }
                        }
                    }
                    RowDivider()
                    SettingRow(title: L("資料夾")) {
                        folderList
                    }
                }
                .padding(.vertical, 4)
                .frame(width: 430)
                .glassCard(cornerRadius: 16)

                // Right: preview, like a small desktop
                ZStack(alignment: .bottom) {
                    DeskWallpaper()
                    MiniWorkspaceWindow(name: model.name, hex: model.colorHex, symbol: model.symbol,
                                        folders: model.folders.map(FolderPicker.displayName))
                        .frame(width: 232, height: 196)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.bottom, 26)
                    Label(model.selected.label.isEmpty ? L("預覽") : model.selected.label, systemImage: "menubar.dock.rectangle")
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

    /// Folders laid out as tiles (four per row): selected folders, frequent-folder suggestions filling out the row, then "加入" (Add) last
    private var folderList: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)
        let used = model.folders.count + 1
        let ghostCount = min(2, (4 - used % 4) % 4)
        let ghosts = Array(model.folderSuggestions.prefix(ghostCount))
        let rows = Int(ceil(Double(used + ghosts.count) / 4))
        let tiles = model.folders.map(FolderTileKind.folder) + ghosts.map(FolderTileKind.suggestion) + [.add]
        return ScrollView {
            LazyVGrid(columns: columns, spacing: 8) {
                // Selected and suggested tiles use different ids, so a folder only switches to the right look when it goes from suggested to selected
                ForEach(tiles, id: \.id) { tile in
                    switch tile {
                    case .folder(let path):
                        FolderTile(path: path, tint: tint) { model.removeFolder(path) }
                            .transition(.scale(scale: 0.85).combined(with: .opacity))
                    case .suggestion(let path):
                        SuggestedFolderTile(path: path) { model.addFolders([URL(fileURLWithPath: path)]) }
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
    case folder(String)
    case suggestion(String)
    case add

    var id: String {
        switch self {
        case .folder(let path): return "folder:" + path
        case .suggestion(let path): return "suggestion:" + path
        case .add: return "add"
        }
    }
}

private struct FolderTile: View {
    let path: String
    let tint: Color
    let onRemove: () -> Void
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 6) {
            Image(nsImage: IconCache.icon(for: URL(fileURLWithPath: path)))
                .resizable()
                .interpolation(.high)
                .frame(width: 30, height: 30)
            Text(path == NSHomeDirectory() ? L("個人專屬") : FolderPicker.displayName(path))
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
            if hovering {
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.white, Color.secondary)
                }
                .buttonStyle(.plain)
                .padding(4)
                .help(L("移除（不會刪除資料夾本身）"))
                .transition(.opacity)
            }
        }
        .help((path as NSString).abbreviatingWithTildeInPath)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
    }
}

/// A frequently used folder not yet added: a faint dashed tile; click to add it
private struct SuggestedFolderTile: View {
    let path: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(nsImage: IconCache.icon(for: URL(fileURLWithPath: path)))
                    .resizable()
                    .frame(width: 30, height: 30)
                    .opacity(hovering ? 0.9 : 0.45)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.white, Color.accentColor)
                            .offset(x: 4, y: 3)
                    }
                Text(path == NSHomeDirectory() ? L("個人專屬") : FolderPicker.displayName(path))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity)
            .frame(height: 70)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.primary.opacity(hovering ? 0.06 : 0.02)))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L("加入 %@", (path as NSString).abbreviatingWithTildeInPath))
        .onHover { hovering = $0 }
    }
}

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
                Text(highlighted ? L("放開以加入") : L("加入資料夾"))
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
        .help(L("可以直接把資料夾從 Finder 拖進來"))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .animation(.easeOut(duration: 0.15), value: highlighted)
    }
}

private struct SuggestionChip: View {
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
private struct CustomColorButton: View {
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
        .help(L("自訂顏色"))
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
            StepHeader(eyebrow: L("設定你的桌面"),
                       title: L("替每個桌面安排工作區"),
                       subtitle: model.snapshot == nil
                           ? L("目前無法辨識桌面，按 ⌥ Space 就能叫出這個工作區。")
                           : L("先設定你現在所在的桌面。點上面其他桌面，也可以現在一起設定；沒設定的桌面，切過去時再問。"))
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
    private let thumbWidth: CGFloat = 112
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
            HStack(alignment: .top, spacing: 30) {
                ForEach(Array(groups.enumerated()), id: \.element.id) { g, group in
                    VStack(alignment: .leading, spacing: 8) {
                        if groups.count > 1 { DisplayHeader(name: group.name) }
                        HStack(alignment: .top, spacing: 14) {
                            ForEach(group.plans) { plan in
                                StripItem(model: model, plan: plan, display: group.id,
                                          wallpaper: IntroDesk.wallpapers[g % IntroDesk.wallpapers.count], width: thumbWidth)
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
    let width: CGFloat
    @State private var hovering = false

    var body: some View {
        let selected = plan.id == model.selectedID
        let color = Color(nsColor: NSColor(hex: plan.draft.colorHex) ?? .systemGray)
        Button { model.select(plan.id) } label: {
            VStack(alignment: .leading, spacing: 5) {
                MiniDesktop(wallpaper: wallpaper, display: display,
                            workspace: plan.hasWorkspace ? (plan.draft.name, plan.draft.colorHex, plan.draft.symbol) : nil,
                            folders: plan.draft.folders.isEmpty ? MiniDesktop.sampleFolders
                                : plan.draft.folders.map(FolderPicker.displayName),
                            ring: selected ? Brand.pink : nil, hovering: hovering, width: width, showsCreateHint: false)
                Text(L("桌面 %ld", plan.index))
                    .font(.system(size: 11, weight: selected ? .semibold : .medium))
                    .lineLimit(1)
                    .padding(.top, 2)
                Group {
                    if plan.isCurrent {
                        Label(L("你在這裡"), systemImage: "location.fill")
                            .foregroundStyle(Brand.pink)
                    } else if plan.hasWorkspace {
                        HStack(spacing: 4) {
                            Circle().fill(color).frame(width: 7, height: 7)
                            Text(plan.draft.name).lineLimit(1)
                        }
                        .foregroundStyle(.secondary)
                    } else {
                        Text(L("切過去時再問")).foregroundStyle(.tertiary)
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
        .help(L("按一下設定這個桌面"))
    }
}

/// How the selected desktop is set up: ask when switching to it / create a new workspace / use an existing one
private struct ModeBar: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        let plan = model.selected
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(plan.label.isEmpty ? L("這個桌面") : plan.label)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                if plan.isCurrent {
                    Text(L("你現在所在的桌面")).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 12)
            // Hide the picker when there's only one option (the current desktop, with no existing workspaces to pick)
            if !plan.isCurrent || !model.availableWorkspaces.isEmpty {
            HStack(spacing: 2) {
                if !plan.isCurrent {
                    ModeButton(title: L("切過去時再問"), symbol: "clock", selected: plan.mode == .later) {
                        model.setMode(.later)
                    }
                }
                ModeButton(title: L("建立新的工作區"), symbol: "plus", selected: plan.mode == .create) {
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
        return ModeButton(title: current.map { L("使用「%@」", $0.name) } ?? L("使用現有的"),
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
            Text(L("這個桌面先不設定"))
                .font(.system(size: 16, weight: .semibold))
            Text(L("切到這個桌面時，Perspace 會問你要用哪個工作區。也可以現在就替它建立一個。"))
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
                    Text(L("建立新的工作區"))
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

/// This Mac's real wallpaper and screen aspect ratio, so the desktop thumbnails in onboarding look like the user's own screen
enum DesktopWallpaper {
    private static var cache: [String: NSImage?] = [:]

    static func image(forDisplayUUID uuid: String) -> NSImage? {
        let uuid = String(uuid.split(separator: "#").first ?? Substring(uuid)) // Fake screen used in tests
        if let cached = cache[uuid] { return cached }
        var image: NSImage?
        if let screen = SpaceReader.screen(forDisplayUUID: uuid),
           let url = NSWorkspace.shared.desktopImageURL(for: screen),
           let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 560,
            ]
            if let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }
        }
        cache[uuid] = .some(image)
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

    let wallpaper: [Color]
    /// The screen's UUID; used to get the real wallpaper and aspect ratio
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
                    Text(L("建立工作區")).font(.system(size: 11, weight: .semibold)).lineLimit(1)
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
        if let display, let image = DesktopWallpaper.image(forDisplayUUID: display) {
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

    private var tint: Color { Brand.pink }

    var body: some View {
        VStack(spacing: 0) {
            StepHeader(eyebrow: L("最後一步"),
                       title: L("記住一個快捷鍵就夠了"),
                       subtitle: L("在任何桌面按 ⌥ Space，叫出或收起這個桌面的工作區。"),
                       centered: true)
                .padding(.bottom, 24)

            HStack(spacing: 10) {
                BigKey(text: "⌥", caption: "option", width: 70, lit: model.hotKeyTried, tint: tint)
                BigKey(text: "", caption: "space", width: 200, lit: model.hotKeyTried, tint: tint)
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

            Text(model.hotKeyTried ? L("就是這樣！之後在任何桌面都能這樣叫出工作區。")
                 : (BuiltInShortcuts.toggleFailed ? L("⌥ Space 已被其他 App 使用，可以從選單列的圖示叫出工作區。") : L("現在按一下試試看")))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(model.hotKeyTried ? Color.green : (BuiltInShortcuts.toggleFailed ? Color.orange : Color.secondary))
                .padding(.top, 14)
                .padding(.bottom, 24)
                .animation(.easeOut(duration: 0.2), value: model.hotKeyTried)

            VStack(alignment: .leading, spacing: 0) {
                ShortcutLine(keys: "⇧ ⌥ Space", text: L("管理工作區與設定"))
                Divider().padding(.vertical, 8)
                if let picker = PickerShortcut.shared.combo?.display {
                    ShortcutLine(keys: picker, text: L("選擇這個桌面要用的工作區"))
                    Divider().padding(.vertical, 8)
                }
                HStack(spacing: 14) {
                    IconCap(symbol: "menubar.rectangle")
                        .frame(width: ShortcutLine.slot, alignment: .leading)
                    Text(L("選單列的資料夾圖示：所有工作區都在這裡"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                Divider().padding(.vertical, 8)
                HStack(spacing: 14) {
                    IconCap(symbol: "power")
                        .frame(width: ShortcutLine.slot, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("登入時自動啟動")).font(.system(size: 12.5, weight: .medium))
                        if !model.canUseLoginItem {
                            Text(L("要先把 Perspace 放到「應用程式」資料夾，這個選項才會生效。"))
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
                HStack(spacing: 14) {
                    IconCap(symbol: "questionmark.square.dashed")
                        .frame(width: ShortcutLine.slot, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("切到還沒設定的桌面時，詢問要用哪個工作區")).font(.system(size: 12.5, weight: .medium))
                        Text(L("關掉的話，那些桌面就保持空白，按 ⌥ Space 時再選。"))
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

/// An icon tile with the same look as KeyCap, so the shortcuts and icons in the left column read as one set
private struct IconCap: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .medium))
            .frame(width: 30, height: 22)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.secondary.opacity(0.15)))
    }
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
    static var button: [Color] { [amber, pink] }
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
