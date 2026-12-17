import AppKit
import Sparkle

/// Auto-update through Sparkle 2. The appcast is the `appcast.xml` asset of the latest GitHub release (SUFeedURL in
/// Info.plist), and every update must carry an EdDSA signature that matches SUPublicEDKey.
///
/// Perspace is a menu bar app (LSUIElement), so scheduled checks use Sparkle's gentle reminders: when an update turns up
/// while the user is busy elsewhere, no window jumps in front of them; the status menu shows an "Install version x…"
/// item instead, and Sparkle shows its window when they pick it (or check by hand).
final class AppUpdater: NSObject, ObservableObject {
    static let shared = AppUpdater()

    private var controller: SPUStandardUpdaterController?

    /// Version found by a scheduled check that hasn't been shown to the user yet
    @Published private(set) var pendingVersion: String?

    /// Only a packaged .app with a feed and a real public key can update itself;
    /// `swift run`, the test runner and builds without a key leave the updater off.
    static var isAvailable: Bool {
        let info = Bundle.main.infoDictionary ?? [:]
        guard Bundle.main.bundleURL.pathExtension == "app",
              let feed = info["SUFeedURL"] as? String, !feed.isEmpty,
              let key = info["SUPublicEDKey"] as? String, !key.isEmpty, !key.hasPrefix("REPLACE")
        else { return false }
        return true
    }

    /// Call once at launch
    func start() {
        guard controller == nil, Self.isAvailable else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: self)
    }

    var isRunning: Bool { controller != nil }

    var canCheckForUpdates: Bool { controller?.updater.canCheckForUpdates ?? false }

    /// "Check for Updates…": always shows Sparkle's window, including "you're up to date"
    func checkForUpdates() {
        guard let controller else { return }
        // Accessory app: bring it forward first, or Sparkle's window opens behind the frontmost app
        NSApp.activate(ignoringOtherApps: true)
        controller.checkForUpdates(nil)
    }

    var automaticallyChecksForUpdates: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set { controller?.updater.automaticallyChecksForUpdates = newValue }
    }

    var automaticallyDownloadsUpdates: Bool {
        get { controller?.updater.automaticallyDownloadsUpdates ?? false }
        set { controller?.updater.automaticallyDownloadsUpdates = newValue }
    }

    var lastCheckDate: Date? { controller?.updater.lastUpdateCheckDate }
}

// MARK: - Gentle reminders for a menu bar app

extension AppUpdater: SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    /// Let Sparkle show a scheduled update itself only right after launch (immediate focus);
    /// otherwise keep it in the status menu until the user asks for it
    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        immediateFocus
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        if !handleShowingUpdate && !state.userInitiated {
            pendingVersion = update.displayVersionString
        }
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        pendingVersion = nil
    }

    func standardUserDriverWillFinishUpdateSession() {
        pendingVersion = nil
    }
}
