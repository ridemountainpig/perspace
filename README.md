<p align="center">
  <img src="docs/banner.png" alt="Perspace — every desktop, its own workspace." width="100%">
</p>

<p align="center">
  <b>English</b> · <a href="README.zh-TW.md">繁體中文</a> · <a href="README.ja.md">日本語</a>
</p>

<p align="center">
  <a href="https://github.com/ridemountainpig/perspace/releases"><img src="https://img.shields.io/badge/Download-Releases-F08A3C?style=for-the-badge&labelColor=1c1c1e&logoColor=white&logo=github" alt="Download"></a>
  <a href="https://perspace.app"><img src="https://img.shields.io/badge/Website-perspace.app-E8679A?style=for-the-badge&labelColor=1c1c1e&logoColor=white&logo=safari" alt="Website"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B-E8796F?style=for-the-badge&labelColor=1c1c1e&logoColor=white&logo=apple" alt="macOS 13+">
  <img src="https://img.shields.io/badge/Swift-5.9%2B-F05138?style=for-the-badge&labelColor=1c1c1e&logoColor=white&logo=swift" alt="Swift 5.9+">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--3.0-E86AA6?style=for-the-badge&labelColor=1c1c1e&logo=data%3Aimage%2Fsvg%2Bxml%3Bbase64%2CPHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHdpZHRoPSIxNiIgaGVpZ2h0PSIxNiIgdmlld0JveD0iMCAwIDE2IDE2Ij48cGF0aCBmaWxsPSJ3aGl0ZSIgZD0iTTguNzUuNzVWMmguOTg1Yy4zMDQgMCAuNjAzLjA4Ljg2Ny4yMzFsMS4yOS43MzZjLjAzOC4wMjIuMDguMDMzLjEyNC4wMzNoMi4yMzRhLjc1Ljc1IDAgMCAxIDAgMS41aC0uNDI3bDIuMTExIDQuNjkyYS43NS43NSAwIDAgMS0uMTU0LjgzOGwtLjUzLS41My41MjkuNTMxLS4wMDEuMDAyLS4wMDIuMDAyLS4wMDYuMDA2LS4wMDYuMDA1LS4wMS4wMS0uMDQ1LjA0Yy0uMjEuMTc2LS40NDEuMzI3LS42ODYuNDVDMTQuNTU2IDEwLjc4IDEzLjg4IDExIDEzIDExYTQuNDk4IDQuNDk4IDAgMCAxLTIuMDIzLS40NTQgMy41NDQgMy41NDQgMCAwIDEtLjY4Ni0uNDVsLS4wNDUtLjA0LS4wMTYtLjAxNS0uMDA2LS4wMDYtLjAwNC0uMDA0di0uMDAxYS43NS43NSAwIDAgMS0uMTU0LS44MzhMMTIuMTc4IDQuNWgtLjE2MmMtLjMwNSAwLS42MDQtLjA3OS0uODY4LS4yMzFsLTEuMjktLjczNmEuMjQ1LjI0NSAwIDAgMC0uMTI0LS4wMzNIOC43NVYxM2gyLjVhLjc1Ljc1IDAgMCAxIDAgMS41aC02LjVhLjc1Ljc1IDAgMCAxIDAtMS41aDIuNVYzLjVoLS45ODRhLjI0NS4yNDUgMCAwIDAtLjEyNC4wMzNsLTEuMjg5LjczN2MtLjI2NS4xNS0uNTY0LjIzLS44NjkuMjNoLS4xNjJsMi4xMTIgNC42OTJhLjc1Ljc1IDAgMCAxLS4xNTQuODM4bC0uNTMtLjUzLjUyOS41MzEtLjAwMS4wMDItLjAwMi4wMDItLjAwNi4wMDYtLjAxNi4wMTUtLjA0NS4wNGMtLjIxLjE3Ni0uNDQxLjMyNy0uNjg2LjQ1QzQuNTU2IDEwLjc4IDMuODggMTEgMyAxMWE0LjQ5OCA0LjQ5OCAwIDAgMS0yLjAyMy0uNDU0IDMuNTQ0IDMuNTQ0IDAgMCAxLS42ODYtLjQ1bC0uMDQ1LS4wNC0uMDE2LS4wMTUtLjAwNi0uMDA2LS4wMDQtLjAwNHYtLjAwMWEuNzUuNzUgMCAwIDEtLjE1NC0uODM4TDIuMTc4IDQuNUgxLjc1YS43NS43NSAwIDAgMSAwLTEuNWgyLjIzNGEuMjQ5LjI0OSAwIDAgMCAuMTI1LS4wMzNsMS4yODgtLjczN2MuMjY1LS4xNS41NjQtLjIzLjg2OS0uMjNoLjk4NFYuNzVhLjc1Ljc1IDAgMCAxIDEuNSAwWm0yLjk0NSA4LjQ3N2MuMjg1LjEzNS43MTguMjczIDEuMzA1LjI3M3MxLjAyLS4xMzggMS4zMDUtLjI3M0wxMyA2LjMyN1ptLTEwIDBjLjI4NS4xMzUuNzE4LjI3MyAxLjMwNS4yNzNzMS4wMi0uMTM4IDEuMzA1LS4yNzNMMyA2LjMyN1oiLz48L3N2Zz4%3D" alt="GPL-3.0 License"></a>
</p>

**Perspace** gives every macOS desktop (Space) its own folder workspace. Instead of juggling Finder windows that jump between desktops, each desktop gets one window with the folders that piece of work needs — and it comes back exactly where it was after a restart.

https://github.com/user-attachments/assets/c02ce86e-7182-4502-aed6-fc7a951901ac

## Why

If you split your work across desktops (one for a project, one for design, one for writing), Finder fights you: opening Downloads on one desktop can yank you to another, and after a reboot every window has to be rearranged by hand. Perspace treats each desktop as a workspace and keeps its folders there.

## Features

- **A workspace for each desktop.** One workspace can also span several desktops. Each workspace window holds the folders you need as tabs, with a sidebar, list and icon views, split view, and Quick Look. Move a folder tab to another workspace from its right-click menu or by dragging it onto that workspace.
- **Remembered across restarts.** Bring up a desktop's workspace and its tabs and scroll positions are as you left them. Nothing to reassign. (Turn on “Open the Workspace When Switching to Its Desktop” in Settings to have it open by itself.)
- **Folders never jump desktops.** The same folder can be open in two workspaces as two independent tabs.
- **Command palette.** Press <kbd>⌘</kbd> <kbd>K</kbd> and type a few letters to jump to any folder in any workspace, find a file in this one, or run menu commands.
- **Tidies up after itself.** Optionally close folders you haven't used for 12 hours up to 30 days (favorites and folders on screen are never closed). Any closed folder comes back where it was with <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>T</kbd> or **Workspace › Recently Closed Folders**.
- **Follows folders that move.** Rename a folder or move it elsewhere on the same disk, in Finder or anywhere else, and every workspace, favorite and history entry points at its new place.
- **Real file management.** Background copy/move with progress and cancel, conflict handling (keep both / replace / skip), undo and redo for every file action, compress and extract, Finder tags, AirDrop and Share, Open With, Spotlight search in subfolders, external drives and iCloud Drive.
- **Little Perspace.** Press <kbd>⌃</kbd> <kbd>⇧</kbd> <kbd>Space</kbd> in any app for a small floating window to check a folder, preview or drag out a file, and close it with <kbd>Esc</kbd>. It belongs to no workspace; <kbd>⌃</kbd> <kbd>⌘</kbd> <kbd>T</kbd> opens the folder in this desktop's workspace if you want to keep it.
- **Shelf.** Collect files from any folder or workspace with <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>S</kbd> or by dragging them to the corner of the window. They wait there as a pile: drag it to take everything out, or click it to see the files and move them here together. Little Perspace shows the same shelf. Files stay where they are until you move them.
- **Menu bar overview.** See every workspace, which desktop it is bound to, and whether it is open.
- **Localized** in English, Traditional Chinese, Simplified Chinese, and Japanese.

## Requirements

- A Mac with Apple silicon (release builds are arm64 only)
- macOS 13 Ventura or later
- To build: Xcode 15+ or the Command Line Tools (Swift 5.9+)

## Installation

### Download

Grab the latest `Perspace-x.y.z.dmg` from [Releases](https://github.com/ridemountainpig/perspace/releases), open it, and drag `Perspace.app` into `Applications`.

From then on Perspace updates itself: it checks GitHub once a day, and **Check for Updates…** in the menu bar checks right away.

> [!NOTE]
> Release builds are signed with a Developer ID and notarized by Apple, so macOS opens them without any Gatekeeper warning.

### Build from source

```bash
git clone https://github.com/ridemountainpig/perspace.git
cd perspace
./scripts/make-app.sh
cp -R build/Perspace.app /Applications/
open /Applications/Perspace.app
```

For a quick try without packaging, run `swift run` (quit with Ctrl-C). **Open at Login** only works when running `/Applications/Perspace.app`.

## Getting started

1. After launch, the Perspace icon appears in the menu bar.
2. On any desktop, choose **New Workspace…** from the menu bar and give it a name (for example, *Development*). It is bound to the current desktop and starts with your favorite folders pinned at the top of the sidebar; they are shared by every workspace, and each workspace remembers where you browsed to in them.
3. Press <kbd>⌘</kbd> <kbd>T</kbd> (or **+** in the sidebar) to open a new folder tab at Downloads and browse from there, or drag folders from Finder onto the sidebar. Right-click a folder and choose **Add to Favorite Folders** to pin it in every workspace.
4. When you switch to another desktop, Perspace asks which workspace it should use. Pick one, create one, or choose **Don't Ask Again**. A workspace can be on several desktops at once (say, one on each display): they share its folders, and each window keeps its own place.
5. Turn on **Open at Login** in the last step of the welcome tour, or later under **Manage Workspaces & Settings…** › **General Settings**.

From then on, every desktop's workspace appears as soon as you visit it — even after a restart.

## Keyboard shortcuts

The first four work from any app and can be changed under **Keyboard Shortcuts** in the manager window, e.g. if <kbd>⌥</kbd> <kbd>Space</kbd> is already used by a launcher.

| Action | Shortcut |
| --- | --- |
| Show or hide this desktop's workspace | <kbd>⌥</kbd> <kbd>Space</kbd> |
| Choose a workspace for this desktop | <kbd>⌃</kbd> <kbd>⌥</kbd> <kbd>Space</kbd> |
| Edit workspaces and settings | <kbd>⇧</kbd> <kbd>⌥</kbd> <kbd>Space</kbd> |
| Open or close Little Perspace | <kbd>⌃</kbd> <kbd>⇧</kbd> <kbd>Space</kbd> |
| Back / Forward / Enclosing folder | <kbd>⌘</kbd> <kbd>[</kbd> · <kbd>⌘</kbd> <kbd>]</kbd> · <kbd>⌘</kbd> <kbd>↑</kbd> |
| New folder tab / reopen closed folder | <kbd>⌘</kbd> <kbd>T</kbd> · <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>T</kbd> |
| Next / previous folder in the workspace | <kbd>⌃</kbd> <kbd>Tab</kbd> · <kbd>⌃</kbd> <kbd>⇧</kbd> <kbd>Tab</kbd> |
| Jump to folder 1–9 | <kbd>⌘</kbd> <kbd>⌥</kbd> <kbd>1</kbd>…<kbd>9</kbd> |
| Command palette: go to any folder, workspace or file, or run a command | <kbd>⌘</kbd> <kbd>K</kbd> |
| Search this folder (and its subfolders) | <kbd>⌘</kbd> <kbd>F</kbd> |
| Toggle sidebar | <kbd>⌃</kbd> <kbd>⌘</kbd> <kbd>S</kbd> |
| Undo / Redo file actions | <kbd>⌘</kbd> <kbd>Z</kbd> · <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>Z</kbd> |
| Add the selection to the shelf | <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>S</kbd> |
| AirDrop the selection | <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>R</kbd> |

Closing a workspace with the red button keeps it closed on that desktop until the next restart; bring it back with <kbd>⌥</kbd> <kbd>Space</kbd>.

## Permissions

- **Automation (Finder)** — the first time you choose **Open in Finder**, macOS asks whether Perspace may control Finder. Allowing it lets Perspace open the Finder window on the *current* desktop. If you decline, it falls back to a normal open, which may switch desktops.
- **Files and Folders** — macOS asks the first time Perspace reads Downloads, Documents, or Desktop.

## How it works

- Desktops are identified with read-only SkyLight functions (`SLSGetActiveSpace`, `SLSCopyManagedDisplaySpaces`), the same ones yabai and Hammerspoon use. **SIP does not need to be disabled.** If a macOS update breaks them, Perspace does not crash; it falls back to manual mode, where you pick workspaces from the menu bar or with <kbd>⌥</kbd> <kbd>Space</kbd>.
- Perspace never moves windows (recent macOS doesn't allow it). It *creates* the window on the desktop you are on.
- Bindings are matched by the desktop's UUID, falling back to "display + desktop position" when the UUIDs change. After deleting a desktop in Mission Control, its workspace may be taken over by the next desktop in the same position; rebind it from the menu bar.
- Workspaces, tabs, and bindings are stored in `~/Library/Application Support/Perspace/state.json`. Delete it to reset everything.

### Limitations

- Full-screen app Spaces never get a workspace.
- Because it uses private APIs, Perspace can't be distributed through the Mac App Store.

## Development

```bash
swift build          # debug build
swift test           # unit tests (settings decoding, desktop binding, folder sizes, …)
python3 scripts/check-strings.py   # find missing or mismatched translations
```

Debug builds also include an end-to-end file-operation test that copies, moves, trashes, undoes and redoes real files in a folder you choose:

```bash
SF_SELFTEST=/path/to/scratch/folder .build/debug/Perspace
```

| Path | What's there |
| --- | --- |
| `Sources/Perspace/SpaceReader.swift` | Reads the current desktop and all desktops (read-only; returns `nil` on failure) |
| `Sources/Perspace/WindowCoordinator.swift` | Lazy restore, one window per desktop, the desktop picker, hotkey behavior |
| `Sources/Perspace/Store.swift`, `Models.swift` | Workspaces, tabs, and desktop bindings persisted to `state.json` |
| `Sources/Perspace/BrowserModel.swift`, `FileContentViewController.swift` | The workspace window: tabs, file list, navigation |
| `Sources/Perspace/LittlePerspace.swift` | The small floating window for a quick look at a folder |
| `Sources/Perspace/Shelf.swift`, `ShelfView.swift` | The shelf: files collected to move or drag out together, and the pile and list that show it |
| `Sources/Perspace/FileOperations.swift` | Background copy/move, conflicts, undo/redo, compression, tags |
| `Sources/Perspace/Localization.swift` | `L()` and the UI language setting; translations live in `Resources/Localization/*.lproj` |
| `scripts/make-app.sh` | Builds and packages `build/Perspace.app` |
| `scripts/package-release.sh` | Builds a release zip (optionally signed and notarized) |
| `scripts/release.sh` | Cuts a release: signed, notarized DMG plus the Sparkle `appcast.xml`, as a draft GitHub release |
| `Sources/Perspace/Updater.swift` | Auto-update through Sparkle 2 |

UI strings are written in English and used as localization keys (`L("…")`); Traditional Chinese, Simplified Chinese, and Japanese translations live in `Resources/Localization`. See [CONTRIBUTING.md](CONTRIBUTING.md) for details.

## Contributing

Bug reports, translations, and pull requests are welcome. Please read [CONTRIBUTING.md](CONTRIBUTING.md) first.

## License

Copyright © 2026 ridemountainpig.

Perspace is free software: you can redistribute it and/or modify it under the terms of the [GNU General Public License v3.0](LICENSE) or (at your option) any later version. It is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; see the license for details.
