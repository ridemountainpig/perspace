// TEMPORARY: drives the real app window with key events to find out why Undo stops working after naming a new file. Removed before merge.
#if DEBUG
import AppKit

enum DebugUndoTrace {
    static func runIfRequested() -> Bool {
        guard let path = ProcessInfo.processInfo.environment["SF_UNDOTRACE"],
              ProcessInfo.processInfo.environment["SF_STATE_DIR"] != nil else { return false }
        setvbuf(stdout, nil, _IONBF, 0)
        SelfTest.isRunning = true
        Task { @MainActor in
            for (mode, commit) in [(BrowserViewMode.list, "return"), (.icons, "return"), (.list, "click")] {
                await run(root: URL(fileURLWithPath: path).appendingPathComponent("\(mode)-\(commit)"), mode: mode, commit: commit)
            }
            print("UT DONE")
            exit(0)
        }
        return true
    }

    @MainActor private static func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }

    @MainActor private static func run(root: URL, mode: BrowserViewMode, commit: String) async {
        print("UT ===== \(mode) commit by \(commit)")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? Data("x".utf8).write(to: root.appendingPathComponent("existing.txt"))
        let undo = FileOperationCenter.shared.undoManager
        undo.removeAllActions()
        let ws = Store.shared.addWorkspace(named: "T-\(mode)-\(commit)")
        let tab = FolderTab(path: root.path)
        Store.shared.updateWorkspace(ws.id) { $0.tabs = [tab]; $0.activeTabID = tab.id }
        let controller = WorkspaceWindowController(workspaceID: ws.id)
        let window = controller.window!
        window.setFrame(NSRect(x: 80, y: 80, width: 1000, height: 640), display: true)
        controller.model.viewMode = mode
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        await pause(1.5)
        controller.primaryContent.focusFileView()

        func key(_ chars: String, _ code: UInt16, _ mods: NSEvent.ModifierFlags = []) {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil, characters: chars,
                                            charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) {
                    NSApp.postEvent(e, atStart: false)
                }
            }
        }
        func log(_ what: String) {
            var item: NSMenuItem?
            for top in NSApp.mainMenu?.items ?? [] {
                if let i = top.submenu?.items.first(where: { $0.action == Selector(("undo:")) }) { top.submenu?.update(); item = i }
            }
            let target = NSApp.target(forAction: Selector(("undo:")), to: nil, from: item)
            let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path))?.sorted() ?? []
            print("UT [\(what)] key=\(window.isKeyWindow) active=\(NSApp.isActive) responder=\(window.firstResponder.map { String(describing: type(of: $0)) } ?? "nil")",
                  "shared=\(window.undoManager === undo) responderShared=\(window.firstResponder?.undoManager === undo) canUndo=\(undo.canUndo) level=\(undo.groupingLevel) name=\(undo.undoActionName)",
                  "item=\(item?.isEnabled ?? false) '\(item?.title ?? "-")' target=\(target.map { String(describing: type(of: $0)) } ?? "nil") files=\(names)")
        }

        log("start")
        key("n", 45, [.command, .option]); await pause(1.5)
        log("after opt-cmd-N")
        for (c, k) in [("m", UInt16(46)), ("e", 14), ("m", 46), ("o", 31)] { key(c, k); await pause(0.1) }
        await pause(0.3)
        log("typed")
        func editor(_ what: String) {
            let e = window.firstResponder as? NSTextView
            let m = e?.undoManager
            print("UT   {\(what)} text='\(e?.string ?? "-")' allowsUndo=\(e?.allowsUndo ?? false) editorManager=\(m.map { "\(ObjectIdentifier($0))" } ?? "nil") canUndo=\(m?.canUndo ?? false) level=\(m?.groupingLevel ?? -1)",
                  "windowManager=\(window.undoManager.map { "\(ObjectIdentifier($0))" } ?? "nil") canUndo=\(window.undoManager?.canUndo ?? false)",
                  "fieldManager=\(((e?.delegate as? NSResponder)?.undoManager).map { "\(ObjectIdentifier($0)) \($0.canUndo)" } ?? "nil")")
        }
        editor("typed")
        key("z", 6, .command); await pause(0.5); editor("cmd-Z while typing")
        key("z", 6, [.command, .shift]); await pause(0.5); editor("shift-cmd-Z while typing")
        if commit == "return" {
            key("\r", 36)
        } else {
            let view = controller.primaryContent.activeView
            let p = view.convert(NSPoint(x: view.visibleRect.midX, y: view.visibleRect.maxY - 60), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    NSApp.postEvent(e, atStart: false)
                }
            }
        }
        await pause(0.05); log("just committed")
        await pause(2); log("2 s later")
        key("z", 6, .command); await pause(1); log("after first cmd-Z")
        key("z", 6, .command); await pause(1); log("after second cmd-Z")
        window.close()
        await pause(0.3)
    }
}
#endif
