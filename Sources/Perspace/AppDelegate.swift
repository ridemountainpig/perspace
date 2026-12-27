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
        // Settings couldn't be read: the workspaces to carry the old setting over to aren't known, so keep it for a later launch.
        // (Checked first: reporting the problem clears loadFailed)
        if !Store.shared.loadFailed {
            BrowserModel.migrateSharedShowHidden(to: Store.shared.state.workspaces.map(\.id) + [LittlePerspaceController.workspaceID])
        }
        Store.shared.reportLoadProblemIfNeeded()
        Store.shared.startClosingStaleTabs()
        FolderFollower.shared.start()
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
        // ⌥Space (workspace), ⇧⌥Space (manager), ⌃⌥Space (picker), ⌃⇧Space (Little Perspace); all configurable in Settings
        GlobalShortcut.registerAll()
        DockPreference.apply()
        // Sparkle: checks GitHub Releases once a day (only in a packaged, signed build; see Updater.swift)
        AppUpdater.shared.start()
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
        alert.messageText = L("File operations are still in progress")
        alert.informativeText = L("Quitting now may leave partially copied files.")
        alert.addButton(withTitle: L("Quit When Done"))
        alert.addButton(withTitle: L("Cancel and Quit"))
        alert.addButton(withTitle: L("Don't Quit"))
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
            let empty = NSMenuItem(title: L("No Recently Closed Folders"), action: nil, keyEquivalent: "")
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
            add(m, L("Manage Workspaces & Settings…"), #selector(showManager(_:)), ",", target: self)
            m.addItem(.separator())
            add(m, L("Hide Perspace"), #selector(NSApplication.hide(_:)), "h")
            m.addItem(.separator())
            add(m, L("Quit Perspace"), #selector(NSApplication.terminate(_:)), "q")
        }
        // Shortcuts match Finder's wherever possible
        menu(L("File")) { m in
            add(m, L("New Folder"), #selector(W.sfNewFolder(_:)), "n", [.command, .shift])
            m.addItem(.separator())
            add(m, L("Open"), #selector(W.sfOpenSelection(_:)), "o")
            add(m, L("Get Info"), #selector(W.sfGetInfo(_:)), "i")
            add(m, L("Rename"), #selector(W.sfRename(_:)))          // Return (pressed in the list)
            add(m, L("Duplicate"), #selector(W.sfDuplicate(_:)), "d")
            add(m, L("Quick Look"), #selector(W.sfQuickLook(_:)), "y")
            m.addItem(.separator())
            add(m, L("Send with AirDrop…"), #selector(W.sfAirDrop(_:)), "r", [.command, .shift])
            add(m, L("Share…"), #selector(W.sfShare(_:)))
            add(m, L("Compress"), #selector(W.sfCompress(_:)))
            add(m, L("Decompress"), #selector(W.sfExtract(_:)))
            m.addItem(.separator())
            add(m, L("Show in Finder"), #selector(W.sfReveal(_:)), "r")
            add(m, L("Open This Folder in Finder"), #selector(W.sfOpenInFinder(_:)))
            add(m, L("Open in Terminal"), #selector(W.sfOpenInTerminal(_:)))
            m.addItem(.separator())
            add(m, L("Move to Trash"), #selector(W.sfTrash(_:)), "\u{8}")
            m.addItem(.separator())
            add(m, L("Close Window"), #selector(closeWindow(_:)), "w", target: self)
        }
        menu(L("Edit")) { m in
            add(m, L("Undo"), Selector(("undo:")), "z")
            add(m, L("Redo"), Selector(("redo:")), "z", [.command, .shift])
            m.addItem(.separator())
            add(m, L("Cut"), #selector(NSText.cut(_:)), "x")
            add(m, L("Copy"), #selector(NSText.copy(_:)), "c")
            add(m, L("Paste"), #selector(NSText.paste(_:)), "v")
            add(m, L("Move Item Here"), #selector(W.sfPasteMove(_:)), "v", [.command, .option])
            add(m, L("Copy Pathname"), #selector(W.sfCopyPath(_:)), "c", [.command, .option])
            add(m, L("Copy Current Folder Path"), #selector(W.sfCopyFolderPath(_:)), "c", [.command, .shift])
            add(m, L("Select All"), #selector(NSText.selectAll(_:)), "a")
            m.addItem(.separator())
            add(m, L("Search"), #selector(W.sfFind(_:)), "f")
        }
        menu(L("View")) { m in
            add(m, L("Icons"), #selector(W.sfIconMode(_:)), "1")
            add(m, L("List"), #selector(W.sfListMode(_:)), "2")
            m.addItem(.separator())
            add(m, L("Bigger Icons"), #selector(W.sfBiggerIcons(_:)), "+")
            add(m, L("Smaller Icons"), #selector(W.sfSmallerIcons(_:)), "-")
            m.addItem(.separator())
            add(m, L("Hide Status Bar"), #selector(W.sfToggleStatusBar(_:)), "/")
            add(m, L("Show/Hide Sidebar"), #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control])
            m.addItem(.separator())
            // ⌃⇥ belongs to "next folder"
            add(m, L("Switch to Other Pane"), #selector(W.sfOtherPane(_:)), "\u{F703}", [.command, .option])
            add(m, L("Close This Pane"), #selector(W.sfCloseSplitPane(_:)), "w", [.command, .shift])
            m.addItem(.separator())
            add(m, L("Show Hidden Files"), #selector(W.sfToggleHidden(_:)), ".", [.command, .shift])
        }
        menu(L("Go")) { m in
            add(m, L("Command Palette…"), #selector(W.sfCommandPalette(_:)), "k")
            m.addItem(.separator())
            add(m, L("Back"), #selector(W.sfGoBack(_:)), "[")
            add(m, L("Forward"), #selector(W.sfGoForward(_:)), "]")
            add(m, L("Enclosing Folder"), #selector(W.sfGoUp(_:)), "\u{F700}")
            add(m, L("Open Selection"), #selector(W.sfOpenSelection(_:)), "\u{F701}")
            m.addItem(.separator())
            add(m, L("Documents"), #selector(W.sfGoDocuments(_:)), "o", [.command, .shift])
            add(m, L("Desktop"), #selector(W.sfGoDesktop(_:)), "d", [.command, .shift])
            add(m, L("Downloads"), #selector(W.sfGoDownloads(_:)), "l", [.command, .option])
            add(m, L("Home"), #selector(W.sfGoHome(_:)), "h", [.command, .shift])
            add(m, L("Applications"), #selector(W.sfGoApplications(_:)), "a", [.command, .shift])
            add(m, L("Utilities"), #selector(W.sfGoUtilities(_:)), "u", [.command, .shift])
            m.addItem(.separator())
            add(m, L("Go to Folder…"), #selector(W.sfGoToFolder(_:)), "g", [.command, .shift])
        }
        menu(L("Workspace")) { m in
            add(m, L("Show Next Folder"), #selector(W.sfNextFolder(_:)), "\t", .control)
            add(m, L("Show Previous Folder"), #selector(W.sfPreviousFolder(_:)), "\t", [.control, .shift])
            add(m, L("Show Next Folder"), #selector(W.sfNextFolder(_:)), "}", .command)
            m.items.last?.isHidden = true
            add(m, L("Show Previous Folder"), #selector(W.sfPreviousFolder(_:)), "{", .command)
            m.items.last?.isHidden = true
            m.addItem(.separator())
            for n in 1...9 {
                add(m, L("Folder %ld", n), #selector(W.sfSelectFolder(_:)), "\(n)", [.command, .option])
                m.items.last?.tag = n
            }
            m.addItem(.separator())
            add(m, L("Back to Starting Folder"), #selector(W.sfResetFolder(_:)), "\u{F700}", [.command, .option])
            add(m, L("New Folder Tab"), #selector(W.sfAddFolderTab(_:)), "t")
            add(m, L("Add Selected Folder to Workspace"), #selector(W.sfAddAsFolder(_:)), "t", [.command, .control])
            add(m, L("Reopen Closed Folder"), #selector(W.sfReopenClosedFolder(_:)), "t", [.command, .shift])
            let recent = NSMenuItem(title: L("Recently Closed Folders"), action: nil, keyEquivalent: "")
            recent.submenu = NSMenu(title: L("Recently Closed Folders"))
            recent.submenu?.delegate = self
            m.addItem(recent)
            m.addItem(.separator())
            // No key shown: the global hotkey can be changed or turned off (⌘, in the Perspace menu always works)
            add(m, L("Manage Workspaces & Settings…"), #selector(showManager(_:)), "", [], target: self)
        }
        menu(L("Window")) { m in
            add(m, L("Minimize"), #selector(NSWindow.performMiniaturize(_:)), "m")
        }
        menu(L("Help")) { m in
            add(m, L("Welcome Tour…"), #selector(showOnboarding(_:)), target: self)
            add(m, L("Keyboard Shortcuts"), #selector(showShortcuts(_:)), "?", target: self)
        }

        NSApp.mainMenu = main
    }
}
