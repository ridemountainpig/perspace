import AppKit

/// Menu bar icon and dropdown menu. Rebuilt every time it opens so the state is always current.
final class StatusMenuController: NSObject, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()

    override init() {
        super.init()
        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: "folder", accessibilityDescription: "Perspace")
            image?.isTemplate = true
            button.image = image
            button.toolTip = "Perspace"
        }
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
    }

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
        manage.keyEquivalent = " "
        manage.keyEquivalentModifierMask = [.option, .shift]
        manage.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil)
        menu.addItem(manage)
        menu.addItem(.separator())

        // All workspaces
        menu.addItem(disabled(L("所有工作區")))
        if store.state.workspaces.isEmpty {
            menu.addItem(disabled(L("還沒有工作區")))
        }
        for ws in store.state.workspaces {
            let item = NSMenuItem(title: ws.name, action: nil, keyEquivalent: "")
            let status: String
            if let binding = store.binding(for: ws.id) {
                let label = SpaceReader.label(for: binding.key, in: snapshot)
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
            sub.addItem(action(L("前往"), #selector(goTo(_:)), ws.id))
            sub.addItem(action(L("在目前桌面使用"), #selector(useHere(_:)), ws.id))
            if store.binding(for: ws.id) != nil {
                sub.addItem(action(L("解除桌面綁定"), #selector(unbindWorkspace(_:)), ws.id))
            }
            sub.addItem(.separator())
            sub.addItem(action(L("編輯…"), #selector(edit(_:)), ws.id))
            item.submenu = sub
            menu.addItem(item)
        }
        menu.addItem(.separator())

        // Actions
        let show = action(L("顯示這個桌面的工作區"), #selector(showHere), nil)
        show.keyEquivalent = " "
        show.keyEquivalentModifierMask = [.option]
        show.image = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
        menu.addItem(show)
        let add = action(L("新增工作區…"), #selector(newWorkspace), nil)
        add.image = NSImage(systemSymbolName: "plus.rectangle.on.rectangle", accessibilityDescription: nil)
        menu.addItem(add)
        menu.addItem(.separator())
        menu.addItem(action(L("重新觀看歡迎導覽"), #selector(replayOnboarding), nil))
        menu.addItem(action(L("結束 Perspace"), #selector(quit), nil))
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

    @objc private func newWorkspace() {
        guard let input = Prompt.newWorkspace(message: L("會在目前的桌面使用，並帶入預設資料夾。")) else { return }
        let ws = Store.shared.addWorkspace(named: input.name, colorHex: input.colorHex)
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

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
