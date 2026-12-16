import AppKit
import Carbon
import Combine

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusMenu: StatusMenuController?
    private var jobsWait: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMainMenu()
        if DebugSnapshot.runIfRequested() { return }
        #if DEBUG
        if DebugDragTest.runIfRequested() { return }
        if SelfTest.runIfRequested() { return }
        #endif
        if IntroController.runSnapshotIfRequested() { return }
        statusMenu = StatusMenuController()
        Store.shared.reportLoadProblemIfNeeded()
        Store.shared.startClosingStaleTabs()
        // First run: show the welcome tour first, pausing auto-opening workspaces and the picker meanwhile
        let showOnboarding = Onboarding.shouldShowOnLaunch
        WindowCoordinator.shared.isPaused = showOnboarding
        WindowCoordinator.shared.start()
        if showOnboarding {
            DispatchQueue.main.async {
                // In screenshot mode go straight to the tour; normally play the intro animation first, with the tour window revealed through the hole as it melts
                if Onboarding.snapshotDir != nil || Onboarding.resumeAfterRelaunch {
                    Onboarding.resumeAfterRelaunch = false
                    OnboardingController.shared.show()
                } else {
                    IntroController.shared.play(handoff: { OnboardingController.shared.show(startHidden: true) })
                }
            }
        }
        // ⌥Space (workspace), ⇧⌥Space (manager), ⌃⌥Space (picker); all configurable in Settings
        GlobalShortcut.registerAll()
        DockPreference.apply()
        // The first use of sharing loads the system Share framework (~30 ms); do it when idle after launch so the first right-click doesn't stutter
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { _ = Sharing.airDropIcon(size: 18) }
        if !SpaceReader.isAvailable {
            NSLog("Perspace: couldn't read Spaces information, switching to manual mode")
        }
    }

    /// If copies, moves, compression… are still running in the background, ask first: quitting outright leaves half-copied files,
    /// and originals that were "Replace"d stay in the Trash with no undo record.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let center = FileOperationCenter.shared
        guard !center.jobs.isEmpty, !SelfTest.isRunning else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = L("還有檔案動作正在進行")
        alert.informativeText = L("現在結束可能會留下拷貝到一半的檔案。")
        alert.addButton(withTitle: L("完成後再結束"))
        alert.addButton(withTitle: L("取消動作並結束"))
        alert.addButton(withTitle: L("不要結束"))
        switch Prompt.runModal(alert) {
        case .alertFirstButtonReturn:
            break
        case .alertSecondButtonReturn:
            center.jobs.forEach { $0.cancel() }
        default:
            AppLanguage.relaunchPending = false
            // Was quitting to switch language during the tour: stay in the tour instead of leaving it stuck in "finishing"
            if Onboarding.resumeAfterRelaunch {
                Onboarding.resumeAfterRelaunch = false
                OnboardingController.shared.cancelRelaunch()
            }
            return .terminateCancel
        }
        // Wait for background work to wrap up (cancelling deletes half-copied files and puts replaced items back) before actually quitting
        jobsWait = center.$jobs.receive(on: DispatchQueue.main).sink { [weak self] jobs in
            guard jobs.isEmpty else { return }
            self?.jobsWait = nil
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        Store.shared.saveNow()
        AppLanguage.launchRelaunchHelperIfPending()
    }

    /// Clicking the app again in Finder, Launchpad, or Spotlight opens the manager window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        ManagerWindowController.shared.show()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    @objc func closeWindow(_ sender: Any?) {
        WindowCoordinator.shared.closeFrontWindowOnActiveSpace()
    }

    @objc func showManager(_ sender: Any?) {
        ManagerWindowController.shared.show()
    }

    @objc func showOnboarding(_ sender: Any?) {
        OnboardingController.shared.show()
    }

    @objc func showShortcuts(_ sender: Any?) {
        ManagerWindowController.shared.state.selection = .shortcuts
        ManagerWindowController.shared.show()
    }

    /// Fills 「最近關閉的資料夾」 with the front workspace window's closed folders when it opens
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let controller = (NSApp.keyWindow ?? NSApp.mainWindow)?.windowController as? WorkspaceWindowController
        let closed = controller?.model.recentlyClosed ?? []
        guard !closed.isEmpty else {
            let empty = NSMenuItem(title: L("沒有最近關閉的資料夾"), action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
            return
        }
        for folder in closed.prefix(15) {
            let item = NSMenuItem(title: FolderPicker.displayName(folder.tab.currentPath),
                                  action: #selector(WorkspaceWindowController.sfReopenClosedFolder(_:)), keyEquivalent: "")
            item.representedObject = folder.id
            // A copy: the cached icon is shared, and resizing it would shrink it everywhere
            let icon = IconCache.icon(for: URL(fileURLWithPath: folder.tab.currentPath)).copy() as? NSImage
            icon?.size = NSSize(width: 16, height: 16)
            item.image = icon
            item.toolTip = (folder.tab.currentPath as NSString).abbreviatingWithTildeInPath
            menu.addItem(item)
        }
    }

    /// A menu bar app has no fixed main menu, but workspace windows need one for keyboard shortcuts when frontmost.
    private func setupMainMenu() {
        let main = NSMenu()
        typealias W = WorkspaceWindowController

        func menu(_ title: String, _ build: (NSMenu) -> Void) {
            let item = NSMenuItem()
            let submenu = NSMenu(title: title)
            build(submenu)
            item.submenu = submenu
            main.addItem(item)
        }
        func add(_ m: NSMenu, _ title: String, _ action: Selector?, _ key: String = "",
                 _ mods: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = mods
            item.target = target
            m.addItem(item)
        }

        menu("Perspace") { m in
            add(m, L("管理工作區與設定…"), #selector(showManager(_:)), ",", target: self)
            m.addItem(.separator())
            add(m, L("隱藏 Perspace"), #selector(NSApplication.hide(_:)), "h")
            m.addItem(.separator())
            add(m, L("結束 Perspace"), #selector(NSApplication.terminate(_:)), "q")
        }
        // Shortcuts match Finder's wherever possible
        menu(L("檔案")) { m in
            add(m, L("新增資料夾"), #selector(W.sfNewFolder(_:)), "n", [.command, .shift])
            m.addItem(.separator())
            add(m, L("打開"), #selector(W.sfOpenSelection(_:)), "o")
            add(m, L("取得資訊"), #selector(W.sfGetInfo(_:)), "i")
            add(m, L("重新命名"), #selector(W.sfRename(_:)))          // Return (pressed in the list)
            add(m, L("製作複本"), #selector(W.sfDuplicate(_:)), "d")
            add(m, L("快速查看"), #selector(W.sfQuickLook(_:)), "y")
            m.addItem(.separator())
            add(m, L("用 AirDrop 傳送…"), #selector(W.sfAirDrop(_:)), "r", [.command, .shift])
            add(m, L("分享…"), #selector(W.sfShare(_:)))
            add(m, L("壓縮"), #selector(W.sfCompress(_:)))
            add(m, L("解壓縮"), #selector(W.sfExtract(_:)))
            m.addItem(.separator())
            add(m, L("在 Finder 中顯示"), #selector(W.sfReveal(_:)), "r")
            add(m, L("在 Finder 中開啟這個資料夾"), #selector(W.sfOpenInFinder(_:)))
            add(m, L("在終端機中開啟"), #selector(W.sfOpenInTerminal(_:)))
            m.addItem(.separator())
            add(m, L("丟到垃圾桶"), #selector(W.sfTrash(_:)), "\u{8}")
            m.addItem(.separator())
            add(m, L("關閉視窗"), #selector(closeWindow(_:)), "w", target: self)
        }
        menu(L("編輯")) { m in
            add(m, L("還原"), Selector(("undo:")), "z")
            add(m, L("重做"), Selector(("redo:")), "z", [.command, .shift])
            m.addItem(.separator())
            add(m, L("剪下"), #selector(NSText.cut(_:)), "x")
            add(m, L("拷貝"), #selector(NSText.copy(_:)), "c")
            add(m, L("貼上"), #selector(NSText.paste(_:)), "v")
            add(m, L("將項目搬移到這裡"), #selector(W.sfPasteMove(_:)), "v", [.command, .option])
            add(m, L("拷貝路徑名稱"), #selector(W.sfCopyPath(_:)), "c", [.command, .option])
            add(m, L("全選"), #selector(NSText.selectAll(_:)), "a")
            m.addItem(.separator())
            add(m, L("搜尋"), #selector(W.sfFind(_:)), "f")
        }
        menu(L("顯示方式")) { m in
            add(m, L("圖示"), #selector(W.sfIconMode(_:)), "1")
            add(m, L("列表"), #selector(W.sfListMode(_:)), "2")
            m.addItem(.separator())
            add(m, L("放大圖示"), #selector(W.sfBiggerIcons(_:)), "+")
            add(m, L("縮小圖示"), #selector(W.sfSmallerIcons(_:)), "-")
            m.addItem(.separator())
            add(m, L("隱藏狀態列"), #selector(W.sfToggleStatusBar(_:)), "/")
            add(m, L("顯示／隱藏側邊欄"), #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control])
            m.addItem(.separator())
            // ⌃⇥ belongs to "next folder"
            add(m, L("切換到另一欄"), #selector(W.sfOtherPane(_:)), "\u{F703}", [.command, .option])
            add(m, L("關閉這一欄"), #selector(W.sfCloseSplitPane(_:)), "w", [.command, .shift])
            m.addItem(.separator())
            add(m, L("顯示隱藏檔案"), #selector(W.sfToggleHidden(_:)), ".", [.command, .shift])
        }
        menu(L("前往")) { m in
            add(m, L("上一頁"), #selector(W.sfGoBack(_:)), "[")
            add(m, L("下一頁"), #selector(W.sfGoForward(_:)), "]")
            add(m, L("上層資料夾"), #selector(W.sfGoUp(_:)), "\u{F700}")
            add(m, L("打開所選項目"), #selector(W.sfOpenSelection(_:)), "\u{F701}")
            m.addItem(.separator())
            add(m, L("文件"), #selector(W.sfGoDocuments(_:)), "o", [.command, .shift])
            add(m, L("桌面"), #selector(W.sfGoDesktop(_:)), "d", [.command, .shift])
            add(m, L("下載項目"), #selector(W.sfGoDownloads(_:)), "l", [.command, .option])
            add(m, L("個人專屬"), #selector(W.sfGoHome(_:)), "h", [.command, .shift])
            add(m, L("應用程式"), #selector(W.sfGoApplications(_:)), "a", [.command, .shift])
            add(m, L("工具程式"), #selector(W.sfGoUtilities(_:)), "u", [.command, .shift])
            m.addItem(.separator())
            add(m, L("前往資料夾…"), #selector(W.sfGoToFolder(_:)), "g", [.command, .shift])
        }
        menu(L("工作區")) { m in
            add(m, L("顯示下一個資料夾"), #selector(W.sfNextFolder(_:)), "\t", .control)
            add(m, L("顯示上一個資料夾"), #selector(W.sfPreviousFolder(_:)), "\t", [.control, .shift])
            add(m, L("顯示下一個資料夾"), #selector(W.sfNextFolder(_:)), "}", .command)
            m.items.last?.isHidden = true
            add(m, L("顯示上一個資料夾"), #selector(W.sfPreviousFolder(_:)), "{", .command)
            m.items.last?.isHidden = true
            m.addItem(.separator())
            for n in 1...9 {
                add(m, L("資料夾 %ld", n), #selector(W.sfSelectFolder(_:)), "\(n)", [.command, .option])
                m.items.last?.tag = n
            }
            m.addItem(.separator())
            add(m, L("回到資料夾起點"), #selector(W.sfResetFolder(_:)), "\u{F700}", [.command, .option])
            add(m, L("新增資料夾分頁"), #selector(W.sfAddFolderTab(_:)), "t")
            add(m, L("把所選資料夾加入工作區"), #selector(W.sfAddAsFolder(_:)), "t", [.command, .control])
            add(m, L("重新打開關閉的資料夾"), #selector(W.sfReopenClosedFolder(_:)), "t", [.command, .shift])
            let recent = NSMenuItem(title: L("最近關閉的資料夾"), action: nil, keyEquivalent: "")
            recent.submenu = NSMenu(title: L("最近關閉的資料夾"))
            recent.submenu?.delegate = self
            m.addItem(recent)
            m.addItem(.separator())
            // No key shown: the global hotkey can be changed or turned off (⌘, in the Perspace menu always works)
            add(m, L("管理工作區與設定…"), #selector(showManager(_:)), "", [], target: self)
        }
        menu(L("視窗")) { m in
            add(m, L("縮到 Dock"), #selector(NSWindow.performMiniaturize(_:)), "m")
        }
        menu(L("輔助說明")) { m in
            add(m, L("歡迎導覽…"), #selector(showOnboarding(_:)), target: self)
            add(m, L("鍵盤快捷鍵"), #selector(showShortcuts(_:)), "?", target: self)
        }

        NSApp.mainMenu = main
    }
}
