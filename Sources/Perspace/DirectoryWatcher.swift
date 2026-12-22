import CoreServices
import Foundation

/// Watches a folder and calls onChange when its contents change (items added, deleted, or renamed, or an existing item's contents written).
/// The argument is true when the folder itself was deleted or renamed, or its volume was ejected/unplugged (revoke); the watcher is no longer valid.
/// With onModified, writes to existing items are reported there instead, by name, so only those items need rereading.
/// With contents: false, writes to existing items aren't watched at all (enough when only names are shown).
///
/// Two sources, because neither covers everything:
/// - a vnode source on the folder: instant for added/removed/renamed entries, and the only one that reports the folder itself going away;
/// - an FSEvents stream: the vnode source says nothing when an *existing* file grows or is rewritten in place
///   (a `cp` in Terminal, a log being appended), so sizes and dates in the list would stay stale.
final class DirectoryWatcher {
    private let source: DispatchSourceFileSystemObject
    private var stream: FSEventStreamRef?
    /// Boxed so the FSEvents callback (a C function) can reach the handler without retaining the watcher
    private let context: StreamContext

    private final class StreamContext {
        /// The folder as FSEvents reports it (symlinks resolved, e.g. /private/tmp instead of /tmp), with a trailing slash
        let prefix: String
        let onChange: (Bool) -> Void
        let onModified: ((Set<String>) -> Void)?
        init(prefix: String, onChange: @escaping (Bool) -> Void, onModified: ((Set<String>) -> Void)?) {
            self.prefix = prefix
            self.onChange = onChange
            self.onModified = onModified
        }
    }

    /// FSEvents watches the whole subtree (a tab on the home folder sees every write in ~/Library), so its events are sorted out here, off the main thread
    private static let streamQueue = DispatchQueue(label: "Perspace.DirectoryWatcher", qos: .utility)

    init?(path: String, contents: Bool = true, onChange: @escaping (Bool) -> Void, onModified: ((Set<String>) -> Void)? = nil) {
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete, .revoke], queue: .main)
        source.setEventHandler { [source] in
            onChange(!source.data.isDisjoint(with: [.rename, .delete, .revoke]))
        }
        source.setCancelHandler { close(fd) }
        source.resume()

        // realpath, not URL.resolvingSymlinksInPath: that one strips "/private", but FSEvents reports /private/tmp, /private/var/…
        let real = realpath(path, nil).map { pointer -> String in
            defer { free(pointer) }
            return String(cString: pointer)
        } ?? path
        context = StreamContext(prefix: real.hasSuffix("/") ? real : real + "/", onChange: onChange, onModified: onModified)
        if contents { startStream(path: real) }
    }

    deinit {
        source.cancel()
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }

    /// Whether an FSEvents event means "an item directly inside the folder had its contents or attributes changed".
    /// FSEvents watches the whole subtree, so events deeper down are ignored: only the listed level is shown, and reloading
    /// for every write somewhere below (e.g. the home folder's Library) would never stop.
    static func isDirectChildModification(path: String, flags: FSEventStreamEventFlags, folderPrefix: String) -> Bool {
        if needsRescan(flags) { return true }
        let modified = kFSEventStreamEventFlagItemModified | kFSEventStreamEventFlagItemInodeMetaMod
            | kFSEventStreamEventFlagItemChangeOwner | kFSEventStreamEventFlagItemXattrMod
        guard flags & FSEventStreamEventFlags(modified) != 0, path.hasPrefix(folderPrefix) else { return false }
        let rest = path.dropFirst(folderPrefix.count)
        return !rest.isEmpty && !rest.contains("/")
    }

    /// The kernel dropped events or asks for a rescan: we don't know what changed, so refresh everything
    static func needsRescan(_ flags: FSEventStreamEventFlags) -> Bool {
        let rescan = kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped
        return flags & FSEventStreamEventFlags(rescan) != 0
    }

    private func startStream(path: String) {
        // The stream retains the context, so a callback still running on streamQueue while the watcher goes away has it
        var info = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(context).toOpaque(),
            retain: { info in
                guard let info else { return nil }
                _ = Unmanaged<StreamContext>.fromOpaque(info).retain()
                return info
            },
            release: { info in
                guard let info else { return }
                Unmanaged<StreamContext>.fromOpaque(info).release()
            },
            copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info, let paths = unsafeBitCast(paths, to: NSArray.self) as? [String] else { return }
            let context = Unmanaged<StreamContext>.fromOpaque(info).takeUnretainedValue()
            var names = Set<String>()
            var rescan = false
            for i in 0..<min(count, paths.count)
            where DirectoryWatcher.isDirectChildModification(path: paths[i], flags: flags[i], folderPrefix: context.prefix) {
                if DirectoryWatcher.needsRescan(flags[i]) || context.onModified == nil {
                    rescan = true
                    break
                }
                names.insert(String(paths[i].dropFirst(context.prefix.count)))
            }
            guard rescan || !names.isEmpty else { return }
            DispatchQueue.main.async {
                if rescan { context.onChange(false) } else { context.onModified?(names) }
            }
        }
        let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer
        // The latency coalesces a file that is written continuously into about one event per second
        guard let stream = FSEventStreamCreate(nil, callback, &info, [path] as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.0,
                                               FSEventStreamCreateFlags(flags)) else { return }
        FSEventStreamSetDispatchQueue(stream, Self.streamQueue)
        if FSEventStreamStart(stream) {
            self.stream = stream
        } else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}
