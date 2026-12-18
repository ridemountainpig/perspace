import ServiceManagement

/// Launch at login. Requires running as a .app (built by scripts/make-app.sh).
enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    /// Registered, but macOS is still waiting for the user to allow it in "System Settings › General › Login Items"
    static var needsApproval: Bool { SMAppService.mainApp.status == .requiresApproval }

    static func toggle() {
        do {
            let status = SMAppService.mainApp.status
            if status == .requiresApproval {
                // Registering again changes nothing: take the user straight to where they can allow it
                SMAppService.openSystemSettingsLoginItems()
            } else if status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
                if SMAppService.mainApp.status == .requiresApproval {
                    Prompt.info(L("Approval Needed in System Settings"),
                                message: L("Go to System Settings › General › Login Items and allow Perspace to open at login."))
                    SMAppService.openSystemSettingsLoginItems()
                }
            }
        } catch {
            Prompt.info(L("Couldn't Change Login Item Setting"), message: L("Make sure you're running Perspace.app from the Applications folder.") + "\n\n" + error.localizedDescription)
        }
    }
}
