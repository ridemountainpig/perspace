import AppKit

/// Menu bar icon and dropdown menu. Rebuilt every time it opens so the state is always current.
final class StatusMenuController: NSObject, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()

    override init() {
        super.init()
        if let button = statusItem.button {
            button.image = Self.icon
            button.toolTip = "Perspace"
        }
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
    }

    /// The app icon reduced to a template glyph (three desktop tabs over a window with a sidebar),
    /// so it can be told apart from the generic folder symbols other menu bar apps use
    static let icon: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 16), flipped: false) { _ in
            NSColor.black.setFill()
            NSColor.black.setStroke()
            for x in [2.0, 7.0, 12.0] {
                NSBezierPath(roundedRect: NSRect(x: x, y: 12.2, width: 4, height: 2.6), xRadius: 1.1, yRadius: 1.1).fill()
            }
            let window = NSBezierPath(roundedRect: NSRect(x: 1.65, y: 1.65, width: 14.7, height: 8.9), xRadius: 2.4, yRadius: 2.4)
            window.lineWidth = 1.3
            window.stroke()
            NSBezierPath(roundedRect: NSRect(x: 3.6, y: 3.6, width: 3.2, height: 5), xRadius: 0.9, yRadius: 0.9).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Perspace"
        return image
    }()

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let store = Store.shared
        let coordinator = WindowCoordinator.shared
        let snapshot = SpaceReader.snapshot()
        let currentWID = snapshot.flatMap { snap in
            snap.current.isFullscreen ? nil : store.resolveWorkspace(for: snap.current, in: snap, refresh: false)
        }

        // Current desktop
        let header = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        let headerName = currentWID.flatMap { store.workspace($0)?.name } ?? L("這個桌面沒有工作區")
        header.attributedTitle = NSAttributedString(string: headerName, attributes: [.font: NSFont.boldSystemFont(ofSize: 13)])
        header.isEnabled = false
        menu.addItem(header)
        let where_: String
        if let snapshot {
            where_ = snapshot.current.isFullscreen ? L("目前在全螢幕 App") : L("目前在 %@", SpaceReader.label(for: snapshot.current.key, in: snapshot))
        } else {
            where_ = L("無法辨識目前桌面（請手動選擇）")
        }
        menu.addItem(disabled(where_))
        let manage = action(L("管理工作區與設定…"), #selector(manage), nil)
        Self.showShortcut(GlobalShortcut.manager, on: manage)
        manage.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil)
        menu.addItem(manage)
        menu.addItem(.separator())

        // All workspaces
        menu.addItem(disabled(L("所有工作區")))
        if store.state.workspaces.isEmpty {
            menu.addItem(disabled(L("還沒有工作區")))
        }
        for (index, ws) in store.state.workspaces.enumerated() {
            let item = NSMenuItem(title: ws.name, action: nil, keyEquivalent: "")
            let theme = WorkspaceTheme.of(ws, index: index)
            item.image = NSImage(systemSymbolName: theme.symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [theme.nsColor]))
            let status: String
            let bound = store.bindings(for: ws.id)
            if !bound.isEmpty {
                let label = bound.map { SpaceReader.label(for: $0.key, in: snapshot) }.joined(separator: L("、"))
                status = coordinator.isOpen(ws.id) ? label : L("%@ · 尚未開啟", label)
            } else {
                status = coordinator.isOpen(ws.id) ? L("未綁定 · 已開啟") : L("未綁定")
            }
            let title = NSMutableAttributedString(string: ws.name + "    ")
            title.append(NSAttributedString(string: status, attributes: [
                .foregroundColor: NSColor.secondaryLabelColor,
                .font: NSFont.menuFont(ofSize: 11),
            ]))
            item.attributedTitle = title
            item.state = ws.id == currentWID ? .on : .off

            let sub = NSMenu()
            sub.autoenablesItems = false
            sub.addItem(action(L("前往所在桌面"), #selector(goTo(_:)), ws.id))
            sub.addItem(action(L("在目前桌面使用"), #selector(useHere(_:)), ws.id))
            let boundCount = store.bindings(for: ws.id).count
            if boundCount > 0 {
                sub.addItem(action(boundCount > 1 ? L("解除所有桌面綁定") : L("解除桌面綁定"), #selector(unbindWorkspace(_:)), ws.id))
            }
            sub.addItem(.separator())
            sub.addItem(action(L("編輯…"), #selector(edit(_:)), ws.id))
            item.submenu = sub
            menu.addItem(item)
        }
        menu.addItem(.separator())

        // Actions
        let show = action(L("顯示這個桌面的工作區"), #selector(showHere), nil)
        Self.showShortcut(GlobalShortcut.toggle, on: show)
        show.image = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
        menu.addItem(show)
        let pick = action(L("選擇這個桌面的工作區…"), #selector(pickHere), nil)
        Self.showShortcut(GlobalShortcut.picker, on: pick)
        pick.image = NSImage(systemSymbolName: "rectangle.stack", accessibilityDescription: nil)
        menu.addItem(pick)
        let add = action(L("新增工作區…"), #selector(newWorkspace), nil)
        add.image = NSImage(systemSymbolName: "plus.rectangle.on.rectangle", accessibilityDescription: nil)
        menu.addItem(add)
        menu.addItem(.separator())
        let updater = AppUpdater.shared
        if let version = updater.pendingVersion {
            let install = action(L("安裝新版本 %@…", version), #selector(checkForUpdates), nil)
            install.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: nil)
            menu.addItem(install)
        }
        menu.addItem(action(L("歡迎導覽…"), #selector(replayOnboarding), nil))
        if updater.isRunning {
            let check = action(L("檢查更新…"), #selector(checkForUpdates), nil)
            check.isEnabled = updater.canCheckForUpdates
            menu.addItem(check)
        }
        let quit = action(L("結束 Perspace"), #selector(quit), nil)
        quit.keyEquivalent = "q"
        menu.addItem(quit)
    }

    /// Show a global hotkey next to a menu item (display only; the hotkey itself works everywhere)
    private static func showShortcut(_ shortcut: GlobalShortcut, on item: NSMenuItem) {
        guard let equivalent = shortcut.menuKeyEquivalent else { return }
        item.keyEquivalent = equivalent.key
        item.keyEquivalentModifierMask = equivalent.modifiers
    }

    // MARK: - Building menu items

    private func disabled(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func action(_ title: String, _ selector: Selector, _ workspaceID: UUID?) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        item.isEnabled = true
        item.representedObject = workspaceID
        return item
    }

    private func workspaceID(_ sender: Any?) -> UUID? {
        (sender as? NSMenuItem)?.representedObject as? UUID
    }

    // MARK: - Actions

    @objc private func goTo(_ sender: Any?) {
        guard let wid = workspaceID(sender) else { return }
        WindowCoordinator.shared.goTo(wid)
    }

    @objc private func useHere(_ sender: Any?) {
        guard let wid = workspaceID(sender) else { return }
        WindowCoordinator.shared.useWorkspaceHere(wid)
    }

    @objc private func unbindWorkspace(_ sender: Any?) {
        guard let wid = workspaceID(sender) else { return }
        Store.shared.unbind(wid)
        WindowCoordinator.shared.refreshTitles()
    }

    @objc private func showHere() {
        WindowCoordinator.shared.showForActiveSpace()
    }

    @objc private func pickHere() {
        WindowCoordinator.shared.togglePickerForActiveSpace()
    }

    @objc private func newWorkspace() {
        guard let input = Prompt.newWorkspace(message: L("會在目前的桌面使用，常用資料夾會固定在最上面。")) else { return }
        let ws = Store.shared.addWorkspace(named: input.name, colorHex: input.colorHex)
        Store.shared.updateWorkspace(ws.id) { $0.symbol = input.symbol }
        WindowCoordinator.shared.useWorkspaceHere(ws.id)
    }

    @objc private func edit(_ sender: Any?) {
        guard let wid = workspaceID(sender) else { return }
        ManagerWindowController.shared.show(selecting: wid)
    }

    @objc private func manage() {
        ManagerWindowController.shared.show()
    }

    @objc private func replayOnboarding() {
        OnboardingController.shared.show()
    }

    @objc private func checkForUpdates() {
        AppUpdater.shared.checkForUpdates()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
