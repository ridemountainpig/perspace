import AppKit
import Foundation

/// All UI text goes through L(). Keys are the English text (English is the development language); translations live in Resources/Localization/<language>.lproj/Localizable.strings.
/// When no translation is found, the English key is shown as is.
/// When the same English text needs different translations, the key gets a context suffix, e.g. L("Open [status]"), and en.lproj maps it back to "Open".
///
/// With arguments, String(format:) is used: %@ for strings, %ld for integers, e.g. L("%ld selected", count).
/// Without arguments no formatting is done, so a "%" in the string is fine.
func L(_ key: String) -> String {
    (LanguagePreview.bundle ?? Bundle.main).localizedString(forKey: key, value: key, table: nil)
}

/// For development: temporarily display another language (the 「用其他語言預覽開場動畫」 ("Preview intro in another language") setting) without changing the user's language setting or restarting.
enum LanguagePreview {
    /// nil means use the normal language
    static var bundle: Bundle?

    /// Translation bundle for a language; English is the development language, so missing keys show the key itself (English)
    static func bundle(for language: AppLanguage) -> Bundle? {
        guard language != .system,
              let path = Bundle.main.path(forResource: language.rawValue, ofType: "lproj") else { return nil }
        return Bundle(path: path)
    }
}

func L(_ key: String, _ args: CVarArg...) -> String {
    String(format: L(key), locale: Locale.current, arguments: args)
}

/// The app's UI language. "Follow system" uses macOS's preferred languages; picking a specific language applies only to this app and takes effect after restart.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system = ""
    case traditionalChinese = "zh-Hant"
    case english = "en"
    case simplifiedChinese = "zh-Hans"
    case japanese = "ja"

    var id: String { rawValue }

    /// Each language is shown in its own script, so people who can't read the current language can still find theirs
    var title: String {
        switch self {
        case .system: return L("System")
        case .traditionalChinese: return "繁體中文"
        case .english: return "English"
        case .simplifiedChinese: return "简体中文"
        case .japanese: return "日本語"
        }
    }

    private static let key = "AppleLanguages"

    /// The configured language (not necessarily the one actually displayed)
    static var current: AppLanguage {
        guard UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[key] != nil,
              let first = (UserDefaults.standard.array(forKey: key) as? [String])?.first else { return .system }
        return allCases.first { $0 != .system && first.hasPrefix($0.rawValue) } ?? .system
    }

    /// Save the setting; returns whether it changed (restart needed)
    @discardableResult
    static func set(_ language: AppLanguage) -> Bool {
        guard language != current else { return false }
        if language == .system {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set([language.rawValue], forKey: key)
        }
        return true
    }

    /// Whether to relaunch on quit (language change). Cleared if the quit is cancelled, so a later normal quit doesn't unexpectedly relaunch.
    static var relaunchPending = false

    /// Restart the app so the language takes effect. The relaunch is actually scheduled once quitting is certain (applicationWillTerminate),
    /// because the user can choose not to quit while file operations are still running.
    static func relaunch() {
        relaunchPending = true
        NSApp.terminate(nil)
    }

    static func launchRelaunchHelperIfPending() {
        guard relaunchPending else { return }
        relaunchPending = false
        let path = Bundle.main.bundlePath
        guard path.hasSuffix(".app") else { return }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Launch only after the current process exits, so two instances never run at once
        task.arguments = ["-c", "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done; open \"$0\"", path]
        try? task.run()
    }
}
