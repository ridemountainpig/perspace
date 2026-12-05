import Foundation

/// Computes the total size of folders (and packages such as .app) in the background, with caching.
///
/// Only sizes folders the user can see, and skips other apps' containers (~/Library/Containers, etc.)
/// so macOS doesn't prompt for permission to access other apps' data.
final class FolderSizer {
    static let shared = FolderSizer()

    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 2
        q.qualityOfService = .utility
        return q
    }()

    private struct Entry {
        let size: Int64
        let modified: Date?
        let computedAt: Date
    }

    /// Main thread only
    private var cache: [String: Entry] = [:]

    private static let skippedPaths: Set<String> = {
        let lib = NSHomeDirectory() + "/Library"
        return [lib + "/Containers", lib + "/Group Containers", lib + "/Mail", lib + "/Messages",
                lib + "/Safari", lib + "/Metadata/CoreSpotlight", "/System/Volumes"]
    }()

    private static let sizeKeys: [URLResourceKey] = [.isRegularFileKey, .totalFileSizeKey, .fileSizeKey, .isDirectoryKey]
    private static let sizeKeySet = Set(sizeKeys)

    func cachedSize(for url: URL, modified: Date?) -> Int64? {
        guard let entry = cache[url.path] else { return nil }
        // Recompute if the folder's own modification date changed, or the cache entry is older than 10 minutes
        guard entry.modified == modified, Date().timeIntervalSince(entry.computedAt) < Self.lifetime else { return nil }
        return entry.size
    }

    func invalidate(_ url: URL) {
        cache[url.path] = nil
    }

    /// Once the cache grows past a limit, also purge expired entries (so it doesn't keep growing after browsing many folders)
    private func store(_ entry: Entry, for path: String) {
        cache[path] = entry
        guard cache.count > Self.pruneThreshold else { return }
        let now = Date()
        cache = cache.filter { now.timeIntervalSince($0.value.computedAt) < Self.lifetime }
    }

    private static let lifetime: TimeInterval = 600
    private static let pruneThreshold = 5_000

    /// Starts the computation. The returned Operation can be cancelled (e.g. when switching to another folder).
    /// Always calls completion (on the main thread) when done, passing nil if the folder can't be read. Not called only when cancelled.
    @discardableResult
    func compute(_ url: URL, modified: Date?, completion: @escaping (Int64?) -> Void) -> Operation {
        let op = BlockOperation()
        op.addExecutionBlock { [unowned op] in
            let size = Self.totalSize(of: url, isCancelled: { op.isCancelled })
            guard !op.isCancelled else { return }
            DispatchQueue.main.async {
                if let size {
                    self.store(Entry(size: size, modified: modified, computedAt: Date()), for: url.path)
                }
                completion(size)
            }
        }
        queue.addOperation(op)
        return op
    }

    private static func totalSize(of url: URL, isCancelled: () -> Bool) -> Int64? {
        guard let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: sizeKeys, options: [], errorHandler: { _, _ in true }) else { return nil }
        var total: Int64 = 0
        var count = 0
        for case let child as URL in enumerator {
            count += 1
            if count % 500 == 0, isCancelled() { return 0 } // The caller checks for cancellation; this value is never used
            guard let v = try? child.resourceValues(forKeys: sizeKeySet) else { continue }
            if v.isRegularFile == true {
                total += Int64(v.totalFileSize ?? v.fileSize ?? 0)
            } else if v.isDirectory == true,
                      child.pathExtension == "photoslibrary" || skippedPaths.contains(child.path) {
                // Only folders need their path checked; no need to build a path string for every regular file
                enumerator.skipDescendants()
            }
        }
        return total
    }
}
