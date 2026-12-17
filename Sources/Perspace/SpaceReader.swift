import AppKit
import ColorSync
import Foundation

/// Information about one desktop (Space).
struct SpaceInfo {
    let id: UInt64
    let key: SpaceKey
    let isFullscreen: Bool
    /// Display number (1-based)
    let displayOrdinal: Int
}

struct SpaceSnapshot {
    let current: SpaceInfo
    let spaces: [SpaceInfo]
    let displayCount: Int

    var liveSpaceUUIDs: Set<String> {
        Set(spaces.map(\.key.spaceUUID).filter { !$0.isEmpty })
    }

    func info(matching key: SpaceKey) -> SpaceInfo? {
        if !key.spaceUUID.isEmpty, let s = spaces.first(where: { $0.key.spaceUUID == key.spaceUUID }) {
            return s
        }
        return spaces.first { !$0.isFullscreen && $0.key.displayUUID == key.displayUUID && $0.key.index == key.index }
    }

    func displayOrdinal(for displayUUID: String) -> Int? {
        spaces.first { $0.key.displayUUID == displayUUID }?.displayOrdinal
    }
}

/// Reads macOS Spaces information, read-only.
///
/// Uses private SkyLight / CoreGraphics functions (also used by tools like yabai and Hammerspoon),
/// read-only, no need to disable SIP. Loaded dynamically via dlsym; returns nil when a symbol isn't found,
/// so the app falls back to manual selection instead of crashing.
enum SpaceReader {
    private typealias MainConnectionFn = @convention(c) () -> Int32
    private typealias ActiveSpaceFn = @convention(c) (Int32) -> UInt64
    private typealias CopyDisplaySpacesFn = @convention(c) (Int32) -> Unmanaged<CFArray>?

    private static let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static let defaultHandle = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT

    private static func symbol<T>(_ names: [String], as type: T.Type) -> T? {
        for name in names {
            for handle in [skyLight, defaultHandle] {
                guard let handle, let p = dlsym(handle, name) else { continue }
                return unsafeBitCast(p, to: type)
            }
        }
        return nil
    }

    private static let mainConnection = symbol(["SLSMainConnectionID", "CGSMainConnectionID", "_CGSDefaultConnection"], as: MainConnectionFn.self)
    private static let activeSpace = symbol(["SLSGetActiveSpace", "CGSGetActiveSpace"], as: ActiveSpaceFn.self)
    private static let copyDisplaySpaces = symbol(["SLSCopyManagedDisplaySpaces", "CGSCopyManagedDisplaySpaces"], as: CopyDisplaySpacesFn.self)

    static var isAvailable: Bool {
        mainConnection != nil && activeSpace != nil && copyDisplaySpaces != nil
    }

    private static var labelSnapshot: (value: SpaceSnapshot?, at: CFAbsoluteTime)?

    /// Only for *displaying* desktop names (e.g. each row in the manager window): each read takes ~1ms and redraws call it several times in a row,
    /// so the same result is reused within 1 second. Use snapshot() to determine the current desktop. Main thread only.
    static func snapshotForLabels() -> SpaceSnapshot? {
        let now = CFAbsoluteTimeGetCurrent()
        if let cached = labelSnapshot, now - cached.at < 1 { return cached.value }
        let value = snapshot()
        labelSnapshot = (value, now)
        return value
    }

    static func snapshot() -> SpaceSnapshot? {
        guard let connectionFn = mainConnection, let activeFn = activeSpace, let copyFn = copyDisplaySpaces else { return nil }
        let cid = connectionFn()
        let active = activeFn(cid)
        guard active != 0,
              let raw = copyFn(cid)?.takeRetainedValue(),
              let displays = raw as? [[String: Any]] else { return nil }

        var all: [SpaceInfo] = []
        var current: SpaceInfo?
        for (displayIdx, display) in displays.enumerated() {
            let displayUUID = display["Display Identifier"] as? String ?? "Main"
            let spaces = display["Spaces"] as? [[String: Any]] ?? []
            var desktopIndex = 0
            for s in spaces {
                let sid = (s["ManagedSpaceID"] as? NSNumber)?.uint64Value
                    ?? (s["id64"] as? NSNumber)?.uint64Value ?? 0
                let type = (s["type"] as? NSNumber)?.intValue ?? 0
                let uuid = s["uuid"] as? String ?? ""
                let isFullscreen = type != 0
                if !isFullscreen { desktopIndex += 1 }
                let info = SpaceInfo(
                    id: sid,
                    key: SpaceKey(spaceUUID: uuid, displayUUID: displayUUID, index: isFullscreen ? 0 : desktopIndex),
                    isFullscreen: isFullscreen,
                    displayOrdinal: displayIdx + 1
                )
                all.append(info)
                if sid == active { current = info }
            }
        }
        guard let current else { return nil }
        return SpaceSnapshot(current: current, spaces: all, displayCount: displays.count)
    }

    /// Find the NSScreen matching a display in the Spaces info, so new windows open on the right screen.
    static func screen(forDisplayUUID uuid: String) -> NSScreen? {
        if uuid == "Main" { return NSScreen.screens.first }
        return NSScreen.screens.first { displayUUID(of: $0)?.caseInsensitiveCompare(uuid) == .orderedSame }
    }

    /// The display's identifier in the Spaces info (same kind as SpaceKey.displayUUID)
    static func displayUUID(of screen: NSScreen) -> String? {
        guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let unmanaged = CGDisplayCreateUUIDFromDisplayID(num.uint32Value) else { return nil }
        return CFUUIDCreateString(nil, unmanaged.takeRetainedValue()) as String
    }

    static func label(for key: SpaceKey, in snapshot: SpaceSnapshot?) -> String {
        var index = key.index
        var ordinal = 1
        if let snapshot {
            if let live = snapshot.info(matching: key) {
                index = live.key.index
                ordinal = live.displayOrdinal
            } else if let o = snapshot.displayOrdinal(for: key.displayUUID) {
                ordinal = o
            }
            if snapshot.displayCount > 1 { return L("%@ · Desktop %ld", displayName(for: key.displayUUID, ordinal: ordinal), index) }
        }
        return L("Desktop %ld", index)
    }

    /// The display's real name (e.g. "LG HDR 4K"), easier to recognize than 「螢幕 1」 ("Display 1"). Falls back to the number if not found.
    static func displayName(for displayUUID: String, ordinal: Int) -> String {
        guard let screen = screen(forDisplayUUID: displayUUID) else { return L("Display %ld", ordinal) }
        var name = screen.localizedName
        // Tools like SwitchResX prefix the name, e.g. "SwitchResX4 - LG HDR 4K"
        if let range = name.range(of: " - ") { name = String(name[range.upperBound...]) }
        if name.isEmpty { return L("Display %ld", ordinal) }
        // Append a number when two displays are the same model
        let same = NSScreen.screens.filter { $0.localizedName == screen.localizedName }.count
        return same > 1 ? L("%@ (%ld)", name, ordinal) : name
    }
}
