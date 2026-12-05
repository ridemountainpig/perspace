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
                    Prompt.info(L("需要在系統設定中允許"),
                                message: L("請到「系統設定 › 一般 › 登入項目」允許 Perspace 在登入時啟動。"))
                    SMAppService.openSystemSettingsLoginItems()
                }
            }
        } catch {
            Prompt.info(L("無法變更登入啟動設定"), message: L("請確認是用 Perspace.app 執行，並放在「應用程式」資料夾。") + "\n\n" + error.localizedDescription)
        }
    }
}
