import AppKit
import SwiftUI

/// Illustrates three desktops on a Mac, each with its own workspace
struct IntroDesk {
    let name: String
    let hex: String
    let symbol: String
    let folders: [String]
    /// Wallpaper color for this desktop
    let wallpaper: [Color]

    /// Wallpapers the illustrated desktops cycle through
    static let wallpapers: [[Color]] = [
        [Color(red: 0.16, green: 0.30, blue: 0.62), Color(red: 0.36, green: 0.22, blue: 0.58)],
        [Color(red: 0.62, green: 0.24, blue: 0.42), Color(red: 0.86, green: 0.50, blue: 0.36)],
        [Color(red: 0.12, green: 0.46, blue: 0.44), Color(red: 0.30, green: 0.58, blue: 0.30)],
        [Color(red: 0.78, green: 0.52, blue: 0.20), Color(red: 0.86, green: 0.30, blue: 0.30)],
        [Color(red: 0.28, green: 0.30, blue: 0.40), Color(red: 0.48, green: 0.42, blue: 0.62)],
    ]

    static var all: [IntroDesk] {
        [
            IntroDesk(name: L("Development"), hex: WorkspaceTheme.presets[1].hex,
                      symbol: "chevron.left.forwardslash.chevron.right", folders: ["Projects", "Downloads", "Notes"],
                      wallpaper: [Color(red: 0.16, green: 0.30, blue: 0.62), Color(red: 0.36, green: 0.22, blue: 0.58)]),
            IntroDesk(name: L("Design"), hex: WorkspaceTheme.presets[7].hex,
                      symbol: "paintbrush.fill", folders: ["Mockups", "Desktop", "Fonts"],
                      wallpaper: [Color(red: 0.62, green: 0.24, blue: 0.42), Color(red: 0.86, green: 0.50, blue: 0.36)]),
            IntroDesk(name: L("Personal"), hex: WorkspaceTheme.presets[2].hex,
                      symbol: "house.fill", folders: ["Documents", "Photos", "Taxes"],
                      wallpaper: [Color(red: 0.12, green: 0.46, blue: 0.44), Color(red: 0.30, green: 0.58, blue: 0.30)]),
        ]
    }
}

struct MenuBarMock: View {
    let width: CGFloat
    let height: CGFloat
    /// The Perspace icon in the menu bar lights up
    let highlight: Bool

    var body: some View {
        let h = height * 0.045
        let font = h * 0.52
        HStack(spacing: h * 0.7) {
            Image(systemName: "apple.logo")
            Text("Finder").fontWeight(.bold)
            Text(L("File"))
            Text(L("Edit"))
            Text(L("View"))
            Spacer()
            Image(nsImage: StatusMenuController.icon)
                .renderingMode(.template)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(height: font * 0.95)
                .padding(.horizontal, h * 0.25)
                .padding(.vertical, h * 0.08)
                .background(RoundedRectangle(cornerRadius: h * 0.2).fill(Color.white.opacity(highlight ? 0.28 : 0)))
            Image(systemName: "wifi")
            Image(systemName: "battery.75")
            Text("9:41")
        }
        .font(.system(size: font, weight: .medium))
        .foregroundStyle(.white.opacity(0.92))
        .padding(.horizontal, h * 0.6)
        .frame(width: width, height: h)
        .background(Color.black.opacity(0.28))
        .animation(.easeOut(duration: 0.3), value: highlight)
    }
}

struct DockMock: View {
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        let icon = height * 0.07
        let tints: [Color] = [
            Color(red: 0.25, green: 0.55, blue: 0.95), Color(red: 0.95, green: 0.95, blue: 0.97),
            Color(red: 0.98, green: 0.45, blue: 0.30), Color(red: 0.35, green: 0.78, blue: 0.45),
            Color(red: 0.62, green: 0.45, blue: 0.95), Color(red: 0.98, green: 0.75, blue: 0.25),
            Color(red: 0.30, green: 0.30, blue: 0.34),
        ]
        HStack(spacing: icon * 0.22) {
            ForEach(tints.indices, id: \.self) { i in
                RoundedRectangle(cornerRadius: icon * 0.24, style: .continuous)
                    .fill(LinearGradient(colors: [tints[i], tints[i].opacity(0.75)], startPoint: .top, endPoint: .bottom))
                    .frame(width: icon, height: icon)
            }
        }
        .padding(.horizontal, icon * 0.25)
        .padding(.vertical, icon * 0.2)
        .background(RoundedRectangle(cornerRadius: icon * 0.38, style: .continuous)
            .fill(Color.white.opacity(0.22))
            .overlay(RoundedRectangle(cornerRadius: icon * 0.38, style: .continuous)
                .strokeBorder(Color.white.opacity(0.25), lineWidth: 0.8)))
    }
}
