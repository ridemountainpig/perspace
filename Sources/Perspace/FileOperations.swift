import AppKit
import Combine
import Foundation
import SwiftUI

/// A file job running in the background (copy, move, compress…). The status capsule shows its progress, and it can be cancelled.
final class FileJob: ObservableObject, Identifiable {
    let id = UUID()
    let title: String
    /// 0...1; nil means the total isn't known yet (e.g. still calculating sizes)
    @Published fileprivate(set) var fraction: Double?
    @Published var detail = ""
    /// Jobs that finish quickly aren't shown, so the capsule doesn't flicker
    @Published fileprivate(set) var isVisible = false
    let cancellable: Bool

    private let lock = NSLock()
    private var _cancelled = false
    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return _cancelled
    }

    fileprivate init(title: String, cancellable: Bool = true) {
        self.title = title
        self.cancellable = cancellable
    }

    func cancel() {
        lock.lock(); _cancelled = true; lock.unlock()
        detail = L("Canceling…")
    }
}

/// Entry point for all file operations: copy, move (with name-conflict handling), move to Trash, rename, create folder, compress.
/// Every action is registered with the shared undo manager, so ⌘Z/⇧⌘Z can undo and redo.
final class FileOperationCenter: ObservableObject {
    static let shared = FileOperationCenter()

    /// Shared by all workspace windows (like Finder, undo targets "the last file action" regardless of window)
    /// No automatic grouping by event: file actions are often registered only when background work finishes, so each one is wrapped as its own step;
    /// otherwise consecutive actions get merged and one ⌘Z undoes several. (Text input uses the window's own undo manager; see WorkspaceWindow.)
    let undoManager: UndoManager = {
        let m = UndoManager()
        m.levelsOfUndo = 50
        m.groupsByEvent = false
        return m
    }()

    @Published private(set) var jobs: [FileJob] = []
    /// Run serially: copying several batches to the same disk at once is only slower
    private let queue = DispatchQueue(label: "Perspace.fileOperations", qos: .userInitiated)

    struct Pair {
        let source: URL
        let destination: URL
    }

    struct Restored {
        let original: URL
        let trashed: URL
    }

    /// For self-tests: replaces the name-conflict dialog
    var conflictResolver: ((String) -> (ConflictChoice, Bool))?

    private init() {}

    // MARK: - Copy and move

    /// Entry point for drag and drop, paste, and duplicate. Asks first on name conflicts; copying within the same folder (duplicate) renames directly.
    /// completion is called on the main thread with the destinations actually completed (used for selection).
    func transfer(_ urls: [URL], into dir: URL, copy: Bool, completion: (([URL]) -> Void)? = nil) {
        let dir = dir.standardizedFileURL
        var pairs: [Pair] = []
        var replacing: [URL] = []
        var planned = Set<String>()
        var failures: [String] = []
        var applyToAll: ConflictChoice?
        let conflicts = urls.filter { url in
            let src = url.standardizedFileURL
            return src.deletingLastPathComponent().path != dir.path
                && FileManager.default.fileExists(atPath: dir.appendingPathComponent(src.lastPathComponent).path)
        }.count
        var conflictsLeft = conflicts

        plan: for url in urls {
            let src = url.standardizedFileURL
            let sameDir = src.deletingLastPathComponent().path == dir.path
            if sameDir && !copy { continue }
            if dir.path == src.path || dir.path.hasPrefix(src.path + "/") {
                failures.append(L("“%@”: can't be moved into itself", src.lastPathComponent))
                continue
            }
            var dst = dir.appendingPathComponent(src.lastPathComponent)
            if sameDir {
                dst = Self.uniqueDestination(for: src.lastPathComponent, in: dir, avoiding: planned)
            } else if FileManager.default.fileExists(atPath: dst.path) || planned.contains(dst.path) {
                let choice: ConflictChoice
                if planned.contains(dst.path) {
                    // Two sources with the same name: always keep both for the later one
                    choice = .keepBoth
                } else if let applyToAll {
                    choice = applyToAll
                } else {
                    let (picked, all) = conflictResolver?(src.lastPathComponent)
                        ?? Self.askConflict(name: src.lastPathComponent, copy: copy, remaining: conflictsLeft)
                    choice = picked
                    if all { applyToAll = picked }
                }
                conflictsLeft -= 1
                switch choice {
                case .replace:
                    if src.path.hasPrefix(dst.path + "/") {
                        failures.append(L("“%@”: can't be replaced because it contains an item being moved", src.lastPathComponent))
                        continue plan
                    }
                    replacing.append(dst)
                case .keepBoth:
                    dst = Self.uniqueDestination(for: src.lastPathComponent, in: dir, avoiding: planned)
                case .skip:
                    continue plan
                case .stop:
                    completion?([])
                    return
                }
            }
            planned.insert(dst.path)
            pairs.append(Pair(source: src, destination: dst))
        }
        if !failures.isEmpty {
            Prompt.info(copy ? L("Some items couldn't be copied") : L("Some items couldn't be moved"), message: failures.joined(separator: "\n"))
        }
        guard !pairs.isEmpty else { completion?([]); return }
        run(pairs, copy: copy, replacing: replacing, actionName: copy ? L("Copy") : L("Move"), completion: completion)
    }

    /// Runs a batch of "source → explicit destination". Destinations must not exist (those in replacing are moved to Trash first).
    @discardableResult
    private func run(_ pairs: [Pair], copy: Bool, replacing: [URL], actionName: String,
                     registerUndo: Bool = true, box: OutcomeBox? = nil, restoreAfter: [Restored] = [],
                     completion: (([URL]) -> Void)? = nil) -> FileJob {
        let destDir = pairs.first?.destination.deletingLastPathComponent()
        let dirName = destDir.map { FolderPicker.displayName($0.path) } ?? ""
        let title: String
        if pairs.count == 1 {
            title = copy ? L("Copying “%@” to “%@”", pairs[0].source.lastPathComponent, dirName)
                         : L("Moving “%@” to “%@”", pairs[0].source.lastPathComponent, dirName)
        } else {
            title = copy ? L("Copying %ld items to “%@”", pairs.count, dirName)
                         : L("Moving %ld items to “%@”", pairs.count, dirName)
        }
        let job = FileJob(title: title)
        job.detail = L("Preparing…")
        start(job)
        let replaceSet = Set(replacing.map(\.path))
        queue.async { [weak self] in
            var outcome = Outcome()
            // Job abandoned by an undo while still queued: finish immediately without doing anything
            if box?.markStarted() != false {
                outcome = Self.execute(pairs, copy: copy, replacing: replaceSet, job: job)
                // When undoing a move, replaced items must be put back in the same background step:
                // we can't wait for the main thread, or a queued redo might run first and not find the items it should replace
                if !restoreAfter.isEmpty {
                    let (back, failures) = Self.putBackItems(restoreAfter)
                    outcome.putBack = back
                    outcome.failures += failures
                }
            }
            box?.set(outcome) // Hand over the result from the background: an undo that's still waiting doesn't have to wait for the main thread
            DispatchQueue.main.async {
                guard let self else { return }
                self.finish(job)
                for pair in outcome.done {
                    FolderSizer.shared.invalidate(pair.destination.deletingLastPathComponent())
                    FolderSizer.shared.invalidate(pair.source.deletingLastPathComponent())
                }
                outcome.putBack.forEach { FolderSizer.shared.invalidate($0.original.deletingLastPathComponent()) }
                if registerUndo, !outcome.done.isEmpty || !outcome.restored.isEmpty {
                    self.registerTransferUndo(done: outcome.done, restored: outcome.restored, copy: copy, actionName: actionName)
                }
                if !outcome.failures.isEmpty {
                    Prompt.info(copy ? L("Some items couldn't be copied") : L("Some items couldn't be moved"),
                                message: outcome.failures.joined(separator: "\n"))
                }
                completion?(outcome.done.map(\.destination))
            }
        }
        return job
    }

    fileprivate struct Outcome {
        var done: [Pair] = []
        /// Items in restoreAfter that were actually put back
        var putBack: [Restored] = []
        var restored: [Restored] = []
        var failures: [String] = []
    }

    /// Runs in the background
    private static func execute(_ pairs: [Pair], copy: Bool, replacing: Set<String>, job: FileJob) -> Outcome {
        var outcome = Outcome()
        let fm = FileManager.default
        // A move on the same volume is just a rename and instant; anything else really copies data, so compute the total first to show progress
        let needsData = pairs.map { copy || !BrowserModel.isSameVolume($0.source, $0.destination.deletingLastPathComponent()) }
        let sizes = pairs.indices.map { needsData[$0] ? totalSize(of: pairs[$0].source, job: job) : 0 }
        let total = max(sizes.reduce(0, +), 1)
        var base: Int64 = 0
        let progress = ProgressReporter(job: job, total: total)
        progress.report(0, force: true)

        for (i, pair) in pairs.enumerated() {
            if job.isCancelled { break }
            let src = pair.source
            var dst = pair.destination
            var trashedOriginal: Restored?
            if replacing.contains(dst.path), fm.fileExists(atPath: dst.path) {
                var trashed: NSURL?
                do {
                    try fm.trashItem(at: dst, resultingItemURL: &trashed)
                    if let trashed = trashed as URL? { trashedOriginal = Restored(original: dst, trashed: trashed) }
                } catch {
                    outcome.failures.append(L("%@: %@", dst.lastPathComponent, error.localizedDescription))
                    continue
                }
            } else if fm.fileExists(atPath: dst.path) {
                // The destination got taken after planning (e.g. a queued job just placed an item with the same name): use a new name, never overwrite
                dst = uniqueDestination(for: dst.lastPathComponent, in: dst.deletingLastPathComponent())
            }
            /// If the copy fails or is cancelled, put back the original item that was just moved to Trash.
            /// If it can't be put back, trashedOriginal is kept; the caller records it in restored, so ⌘Z can still restore it, and it's listed in the error message.
            func putBackOriginal() {
                guard let t = trashedOriginal, !fm.fileExists(atPath: t.original.path) else { return }
                do {
                    try fm.moveItem(at: t.trashed, to: t.original)
                    trashedOriginal = nil
                } catch {
                    outcome.failures.append(L("“%@” is still in the Trash. You can restore it with ⌘Z: %@",
                                              t.original.lastPathComponent, error.localizedDescription))
                }
            }
            do {
                if needsData[i] {
                    try copyWithProgress(src, to: dst, job: job) { bytes in
                        progress.report(base + min(bytes, sizes[i]))
                    }
                    if !copy {
                        // Cancelled (e.g. ⌘Z) after the data was copied but before the source is deleted: drop the copy instead,
                        // so nothing has moved, rather than starting a long delete that can't stop halfway without leaving the item in two places
                        if job.isCancelled {
                            try? fm.removeItem(at: dst)
                            throw CocoaError(.userCancelled)
                        }
                        try fm.removeItem(at: src)
                    }
                } else {
                    try fm.moveItem(at: src, to: dst)
                }
                outcome.done.append(Pair(source: src, destination: dst))
                if let t = trashedOriginal { outcome.restored.append(t) }
            } catch let error as CocoaError where error.code == .userCancelled {
                putBackOriginal()
                if let t = trashedOriginal { outcome.restored.append(t) }
                break
            } catch {
                // If nothing is at the destination (copy failed, partial copy deleted), put the original item back;
                // if a complete copy is already there (only deleting the source failed), the original stays in the Trash and can be restored with ⌘Z
                putBackOriginal()
                if let t = trashedOriginal { outcome.restored.append(t) }
                outcome.failures.append(L("%@: %@", src.lastPathComponent, error.localizedDescription))
            }
            base += sizes[i]
            progress.report(base)
        }
        return outcome
    }

    /// Total size of all files in a folder (same unit as the copied-bytes count copyfile reports)
    private static func totalSize(of url: URL, job: FileJob) -> Int64 {
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey]
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]) else { return 0 }
        if values.isSymbolicLink == true || values.isDirectory != true { return Int64(values.fileSize ?? 0) }
        var sum: Int64 = 0
        let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true })
        while let child = e?.nextObject() as? URL {
            if job.isCancelled { break }
            if let v = try? child.resourceValues(forKeys: Set(keys)), v.isRegularFile == true { sum += Int64(v.fileSize ?? 0) }
        }
        return sum
    }

    /// State used by the copyfile callback
    private final class CopyContext {
        let job: FileJob
        let onBytes: (Int64) -> Void
        var finishedFiles: Int64 = 0
        var currentFile: Int64 = 0
        init(job: FileJob, onBytes: @escaping (Int64) -> Void) {
            self.job = job
            self.onBytes = onBytes
        }
    }

    /// Copies with copyfile (on APFS this clones the file, taking almost no time or space) and reports the bytes copied.
    /// Deletes the partial copy on cancellation or failure.
    private static func copyWithProgress(_ src: URL, to dst: URL, job: FileJob, onBytes: @escaping (Int64) -> Void) throws {
        let ctx = CopyContext(job: job, onBytes: onBytes)
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }
        let callback: copyfile_callback_t = { what, stage, state, src, _, raw in
            guard let raw else { return COPYFILE_CONTINUE }
            let c = Unmanaged<CopyContext>.fromOpaque(raw).takeUnretainedValue()
            if c.job.isCancelled { return COPYFILE_QUIT }
            if stage == COPYFILE_ERR { return COPYFILE_QUIT }
            if what == COPYFILE_RECURSE_FILE && stage == COPYFILE_START {
                c.currentFile = 0
            } else if what == COPYFILE_RECURSE_FILE && stage == COPYFILE_FINISH {
                var st = stat()
                if let src, lstat(src, &st) == 0 { c.finishedFiles += Int64(st.st_size) }
                c.currentFile = 0
                c.onBytes(c.finishedFiles)
            } else if what == COPYFILE_COPY_DATA && stage == COPYFILE_PROGRESS {
                var copied: off_t = 0
                copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
                c.currentFile = Int64(copied)
                c.onBytes(c.finishedFiles + c.currentFile)
            }
            return COPYFILE_CONTINUE
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
        let unmanaged = Unmanaged.passRetained(ctx)
        defer { unmanaged.release() }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), unmanaged.toOpaque())
        let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_NOFOLLOW_SRC | COPYFILE_EXCL | COPYFILE_CLONE)
        let result = copyfile(src.path, dst.path, state, flags)
        if result != 0 {
            let code = errno
            // EEXIST means something was already at the destination; it wasn't created by this copy, so it must never be deleted
            if code != EEXIST { try? FileManager.default.removeItem(at: dst) }
            if job.isCancelled || code == ECANCELED { throw CocoaError(.userCancelled) }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
    }

    /// Progress updates the UI at most every 0.1 s
    private final class ProgressReporter {
        let job: FileJob
        let total: Int64
        private var last = Date.distantPast
        private static let formatter: ByteCountFormatter = {
            let f = ByteCountFormatter()
            f.countStyle = .file
            return f
        }()

        init(job: FileJob, total: Int64) {
            self.job = job
            self.total = total
        }

        func report(_ bytes: Int64, force: Bool = false) {
            let now = Date()
            guard force || now.timeIntervalSince(last) > 0.1 else { return }
            last = now
            let fraction = min(1, Double(bytes) / Double(total))
            let detail = total > 1
                ? L("%1$@ of %2$@", Self.formatter.string(fromByteCount: bytes), Self.formatter.string(fromByteCount: total))
                : ""
            DispatchQueue.main.async { [job] in
                job.fraction = fraction
                if !job.isCancelled { job.detail = detail }
            }
        }
    }

    // MARK: - Job list

    private func start(_ job: FileJob) {
        jobs.append(job)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self, weak job] in
            guard let self, let job, self.jobs.contains(where: { $0 === job }) else { return }
            job.isVisible = true
            self.objectWillChange.send()
        }
    }

    private func finish(_ job: FileJob) {
        jobs.removeAll { $0 === job }
    }

    /// The job shown in the status capsule
    var visibleJob: FileJob? { jobs.first { $0.isVisible } }

    // MARK: - Name conflicts

    enum ConflictChoice { case replace, keepBoth, skip, stop }

    private static func askConflict(name: String, copy: Bool, remaining: Int) -> (ConflictChoice, Bool) {
        let alert = NSAlert()
        alert.messageText = L("An item named “%@” already exists in this location", name)
        alert.informativeText = copy
            ? L("Do you want to replace it with the one you're copying? The existing item will be moved to the Trash, and you can undo with ⌘Z.")
            : L("Do you want to replace it with the one you're moving? The existing item will be moved to the Trash, and you can undo with ⌘Z.")
        alert.addButton(withTitle: L("Keep Both"))
        alert.addButton(withTitle: L("Replace"))
        alert.addButton(withTitle: L("Skip"))
        let stop = alert.addButton(withTitle: L("Stop"))
        stop.keyEquivalent = "\u{1b}"
        if remaining > 1 {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = L("Apply to %ld other items with the same name", remaining - 1)
        }
        let response = Prompt.runModal(alert)
        let all = alert.suppressionButton?.state == .on
        switch response {
        case .alertFirstButtonReturn: return (.keepBoth, all)
        case .alertSecondButtonReturn: return (.replace, all)
        case .alertThirdButtonReturn: return (.skip, all)
        default: return (.stop, false)
        }
    }

    /// On name conflicts, renames to 「名稱 2」「名稱 3」 ("Name 2", "Name 3")…; avoiding holds paths already reserved by this batch
    static func uniqueDestination(for name: String, in dir: URL, avoiding planned: Set<String> = []) -> URL {
        let fm = FileManager.default
        var candidate = dir.appendingPathComponent(name)
        func taken(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) || planned.contains(url.path) }
        guard taken(candidate) else { return candidate }
        let ext = (name as NSString).pathExtension
        let base = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        var n = 2
        repeat {
            let next = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            candidate = dir.appendingPathComponent(next)
            n += 1
        } while taken(candidate)
        return candidate
    }

    // MARK: - Move to Trash, rename, create folder

    func trash(_ urls: [URL], completion: (() -> Void)? = nil) {
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.recycle(urls) { [weak self] newURLs, error in
            DispatchQueue.main.async {
                guard let self else { return }
                let restored = newURLs.map { Restored(original: $0.key.standardizedFileURL, trashed: $0.value) }
                if !restored.isEmpty {
                    restored.forEach { FolderSizer.shared.invalidate($0.original.deletingLastPathComponent()) }
                    self.registerTrashUndo(restored)
                }
                if let error { Prompt.info(L("Couldn't Move to Trash"), message: error.localizedDescription) }
                completion?()
            }
        }
    }

    /// Completes synchronously; returns the new location on success
    @discardableResult
    func rename(_ url: URL, to target: URL) throws -> URL {
        try FileManager.default.moveItem(at: url, to: target)
        FolderSizer.shared.invalidate(url)
        registerRenameUndo(from: url, to: target)
        return target
    }

    func createFolder(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        registerUndo(L("New Folder")) { center in
            center.trashSilently([url])
            center.registerUndo(L("New Folder")) { c in
                try? c.createFolder(url)
            }
        }
    }

    // MARK: - Undo

    private func registerUndo(_ name: String, _ handler: @escaping (FileOperationCenter) -> Void) {
        undoManager.beginUndoGrouping()
        undoManager.registerUndo(withTarget: self, handler: handler)
        undoManager.setActionName(name)
        undoManager.endUndoGrouping()
    }

    /// Undoing a copy: the copies are moved to Trash (same as Finder), and replaced items are put back from the Trash.
    /// Undoing a move: items are moved back, and replaced items are put back.
    private func registerTransferUndo(done: [Pair], restored: [Restored], copy: Bool, actionName: String) {
        registerUndo(actionName) { center in
            center.performTransferUndo(done: done, restored: restored, copy: copy, actionName: actionName)
        }
    }

    /// Called during undo: reverts one copy/move and (synchronously) registers the redo
    private func performTransferUndo(done: [Pair], restored: [Restored], copy: Bool, actionName: String) {
        guard !done.isEmpty || !restored.isEmpty else { return }
        if copy {
            trashSilently(done.map(\.destination))
            let back = putBack(restored)
            registerRedoTransfer(copy: true, actionName: actionName) { _ in .run(done, back) }
        } else {
            // When moving back, a new item with the same name may already be there, so 「名稱 2」 ("Name 2") is used instead; the redo must follow where items actually went,
            // not the original paths (that would move unrelated new items away)
            let back = done.map { Pair(source: $0.destination, destination: $0.source) }
            let backBox = OutcomeBox()
            backBox.job = run(back, copy: false, replacing: [], actionName: actionName, registerUndo: false,
                              box: backBox, restoreAfter: restored)
            registerRedoTransfer(copy: false, actionName: actionName) { c in
                let (o, abandoned) = c.waitForOutcome(backBox)
                // The move-back job was abandoned by this redo while still queued: the files never moved and are still in their moved state
                if abandoned { return .unchanged(done: done, restored: restored) }
                return .run(o.done.map { Pair(source: $0.destination, destination: $0.source) }, o.putBack)
            }
        }
    }

    /// Redoes a copy/move. The job runs in the background, but the undo step must be registered "now":
    /// registering after the job finishes would be outside the redo, and UndoManager would treat it as a new action and clear all later redos.
    /// So an undo is registered first, and its contents are known only once the job hands over its result; pressing ⌘Z before it finishes cancels it first, then undoes what was completed.
    /// plan is called at redo time and returns the "source → destination" pairs to redo and the items to replace again
    private enum RedoPlan {
        /// The "source → destination" pairs to redo and the items to replace again
        case run([Pair], [Restored])
        /// The previous step (the undo) never actually ran, so the files are still in their done state: just re-register the same undo
        case unchanged(done: [Pair], restored: [Restored])
    }

    private func registerRedoTransfer(copy: Bool, actionName: String,
                                      plan: @escaping (FileOperationCenter) -> RedoPlan) {
        registerUndo(actionName) { center in
            switch plan(center) {
            case let .unchanged(done, restored):
                center.registerUndo(actionName) { c in
                    c.performTransferUndo(done: done, restored: restored, copy: copy, actionName: actionName)
                }
            case let .run(done, restored):
                guard !done.isEmpty else { return }
                let box = OutcomeBox()
                center.registerUndo(actionName) { c in
                    let (outcome, abandoned) = c.waitForOutcome(box)
                    if abandoned {
                        // The redo job was abandoned by this undo while still queued: files didn't move and are still in their undone state.
                        // Re-register the same redo so this step doesn't vanish from the history
                        c.registerRedoTransfer(copy: copy, actionName: actionName) { _ in .run(done, restored) }
                    } else {
                        c.performTransferUndo(done: outcome.done, restored: outcome.restored, copy: copy, actionName: actionName)
                    }
                }
                box.job = center.run(done, copy: copy, replacing: restored.map(\.original), actionName: actionName,
                                     registerUndo: false, box: box)
            }
        }
    }

    /// Gets the background job's result. If not finished: a job still queued is simply abandoned (no need to wait for other large jobs ahead), with abandoned set to true;
    /// a running job is cancelled and waited for (it stops quickly after cancellation).
    private func waitForOutcome(_ box: OutcomeBox) -> (outcome: Outcome, abandoned: Bool) {
        if let outcome = box.get() { return (outcome, false) }
        box.job?.cancel()
        if box.abandonIfQueued() { return (Outcome(), true) }
        // A cancelled job usually stops within moments; if it doesn't (a big file mid-copy, a slow volume),
        // say so instead of leaving the window frozen
        if !box.wait(timeout: 0.3) { Self.waitShowingProgress(box) }
        return (box.get() ?? Outcome(), false)
    }

    /// Undo has to finish before it returns (its own undo is registered as part of it), so this waits, but in a small modal panel:
    /// windows keep drawing, and nothing else (another ⌘Z, a new drop) can start meanwhile
    private static func waitShowingProgress(_ box: OutcomeBox) {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 280, height: 64),
                            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.contentView = NSHostingView(rootView: HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(L("Stopping and undoing…"))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea())
        panel.center()
        let session = NSApp.beginModalSession(for: panel)
        while !box.wait(timeout: 0.05) { _ = NSApp.runModalSession(session) }
        NSApp.endModalSession(session)
        panel.orderOut(nil)
    }

    private func registerTrashUndo(_ restored: [Restored]) {
        registerUndo(L("Move to Trash")) { center in
            // Only redo the items that were actually put back; for those that weren't (an item with the same name was there), something else is at that location and must not be trashed
            let back = center.putBack(restored)
            // Move to Trash synchronously during redo (it's just a move into the Trash, so it's fast), so the undo step can be registered within the redo without clearing other redos
            center.registerUndo(L("Move to Trash")) { c in
                let again = c.trashNow(back.map(\.original))
                if !again.isEmpty { c.registerTrashUndo(again) }
            }
        }
    }

    private func registerRenameUndo(from old: URL, to new: URL) {
        registerUndo(L("Rename")) { center in
            center.silently(L("Couldn't Undo Rename")) { try FileManager.default.moveItem(at: new, to: old) }
            center.registerUndo(L("Rename")) { c in
                c.silently(L("Couldn't Rename")) { try c.rename(old, to: new) }
            }
        }
    }

    /// Registers a "completed action": undo runs undo, redo runs redo (both re-register themselves)
    func registerReversible(_ name: String, undo: @escaping () -> Void, redo: @escaping () -> Void) {
        registerUndo(name) { center in
            undo()
            center.registerReversible(name, undo: redo, redo: undo)
        }
    }

    /// Used during undo: moves to Trash directly, without registering an undo
    /// Moves to Trash synchronously and returns where it went (for undo)
    private func trashNow(_ urls: [URL]) -> [Restored] {
        var restored: [Restored] = []
        var failures: [String] = []
        for url in urls where FileManager.default.fileExists(atPath: url.path) {
            var trashed: NSURL?
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: &trashed)
                if let trashed = trashed as URL? { restored.append(Restored(original: url, trashed: trashed)) }
                FolderSizer.shared.invalidate(url.deletingLastPathComponent())
            } catch {
                failures.append(L("%@: %@", url.lastPathComponent, error.localizedDescription))
            }
        }
        if !failures.isEmpty { Prompt.info(L("Couldn't Move to Trash"), message: failures.joined(separator: "\n")) }
        return restored
    }

    /// Undoing compress/decompress: only trashes the item this app actually produced
    private func trashProduced(_ made: Produced) {
        // Redo hasn't finished yet: note it and trash the result when it finishes (otherwise the produced item would linger while the UI shows the undone state)
        if made.running > 0 {
            made.undoRequested = true
            return
        }
        guard let url = made.url else { return }
        made.url = nil
        trashSilently([url])
    }

    func trashSilently(_ urls: [URL]) {
        var failures: [String] = []
        for url in urls where FileManager.default.fileExists(atPath: url.path) {
            do { try FileManager.default.trashItem(at: url, resultingItemURL: nil) } catch {
                failures.append(L("%@: %@", url.lastPathComponent, error.localizedDescription))
            }
        }
        if !failures.isEmpty { Prompt.info(L("Couldn't Undo"), message: failures.joined(separator: "\n")) }
    }

    /// Puts items back from the Trash and returns those actually restored
    @discardableResult
    private func putBack(_ restored: [Restored]) -> [Restored] {
        let (back, failures) = Self.putBackItems(restored)
        back.forEach { FolderSizer.shared.invalidate($0.original.deletingLastPathComponent()) }
        if !failures.isEmpty { Prompt.info(L("Some items couldn't be put back"), message: failures.joined(separator: "\n")) }
        return back
    }

    /// Safe to run in the background
    private static func putBackItems(_ restored: [Restored]) -> (back: [Restored], failures: [String]) {
        var back: [Restored] = []
        var failures: [String] = []
        for item in restored {
            if FileManager.default.fileExists(atPath: item.original.path) {
                failures.append(L("“%@”: an item with the same name already exists in the original location", item.original.lastPathComponent))
                continue
            }
            do {
                try FileManager.default.moveItem(at: item.trashed, to: item.original)
                // Don't update the folder size cache here: this function runs in the background, and the cache may only be touched on the main thread
                back.append(item)
            } catch {
                failures.append(L("%@: %@", item.original.lastPathComponent, error.localizedDescription))
            }
        }
        return (back, failures)
    }

    private func silently(_ title: String, _ body: () throws -> Void) {
        do { try body() } catch { Prompt.info(title, message: error.localizedDescription) }
    }

    // MARK: - Batch rename

    /// Renames several items, each within its own folder, as one undo step. All or nothing: if one can't be renamed,
    /// those already done go back to their old names. Renames are instant, so this completes synchronously.
    func rename(_ pairs: [Pair]) throws {
        // Deepest folders first: with a folder and something inside it both selected (search results),
        // renaming the folder first would change the other item's path
        let groups = Dictionary(grouping: pairs) { $0.source.deletingLastPathComponent().standardizedFileURL.path }
            .sorted { $0.key.components(separatedBy: "/").count > $1.key.components(separatedBy: "/").count }
            .map(\.value)
        var moves: [Pair] = []
        do {
            for group in groups { try Self.renameGroup(group, moves: &moves) }
        } catch {
            putBackNames(moves)
            throw error
        }
        moves.forEach { FolderSizer.shared.invalidate($0.source) }
        registerBatchRenameUndo(groups)
    }

    /// groups: the renames done, in order, one group per folder. Undoing does the reverse; that is itself a batch rename, so redo works the same way.
    private func registerBatchRenameUndo(_ groups: [[Pair]]) {
        guard !groups.isEmpty else { return }
        registerUndo(L("Rename")) { center in
            let reverse = groups.reversed().map { $0.map { Pair(source: $0.destination, destination: $0.source) } }
            center.registerBatchRenameUndo(center.renameWherePossible(reverse))
        }
    }

    /// For undo and redo: items that are gone, or whose name has been taken since, are left as they are and reported,
    /// so one of them doesn't block the rest. Returns the renames done.
    private func renameWherePossible(_ groups: [[Pair]]) -> [[Pair]] {
        var done: [[Pair]] = []
        var failures: [String] = []
        // Folders that didn't get their name: paths through them may now lead into an unrelated folder
        var blockedFolders: [(path: String, reason: String)] = []
        for group in groups {
            let folder = group[0].source.deletingLastPathComponent().standardizedFileURL.path
            var skipped: [(pair: Pair, reason: String)] = []
            var left: [Pair] = []
            if let blocked = blockedFolders.first(where: { folder == $0.path || folder.hasPrefix($0.path + "/") }) {
                skipped = group.map { ($0, blocked.reason) }
            } else {
                (left, skipped) = Self.splitPossible(group)
            }
            if !left.isEmpty {
                var moves: [Pair] = []
                do {
                    try Self.renameGroup(left, moves: &moves)
                    moves.forEach { FolderSizer.shared.invalidate($0.source) }
                    done.append(left)
                } catch {
                    putBackNames(moves)
                    skipped += left.map { ($0, error.localizedDescription) }
                }
            }
            for (pair, reason) in skipped {
                failures.append(L("%@: %@", pair.source.lastPathComponent, reason))
                blockedFolders.append((pair.destination.standardizedFileURL.path, reason))
            }
        }
        if !failures.isEmpty { Prompt.info(L("Couldn't Rename"), message: failures.joined(separator: "\n")) }
        return done
    }

    /// Splits one folder's renames into those that can be done and those that can't, with why
    private static func splitPossible(_ pairs: [Pair]) -> (left: [Pair], skipped: [(pair: Pair, reason: String)]) {
        let leaving = Set(pairs.map { nameKey($0.source) })
        let wanting = Dictionary(pairs.indices.map { (nameKey(pairs[$0].destination), $0) }, uniquingKeysWith: { a, _ in a })
        var reasons: [Int: String] = [:]
        // Items that stay and keep their name, which another item may be waiting for
        var staying: [Int] = []
        for (i, pair) in pairs.enumerated() {
            if !itemExists(pair.source) {
                reasons[i] = L("“%@” doesn't exist", pair.source.lastPathComponent)
            } else if !leaving.contains(nameKey(pair.destination)), itemExists(pair.destination) {
                reasons[i] = L("An item named “%@” already exists", pair.destination.lastPathComponent)
                staying.append(i)
            }
        }
        while let i = staying.popLast() {
            guard let waiting = wanting[nameKey(pairs[i].source)], reasons[waiting] == nil else { continue }
            reasons[waiting] = L("An item named “%@” already exists", pairs[waiting].destination.lastPathComponent)
            staying.append(waiting)
        }
        return (pairs.indices.filter { reasons[$0] == nil }.map { pairs[$0] },
                pairs.indices.compactMap { i in reasons[i].map { (pairs[i], $0) } })
    }

    /// Renames items of one folder. Appends every move made to moves, also when it throws, so the caller can take them back.
    private static func renameGroup(_ pairs: [Pair], moves: inout [Pair]) throws {
        func move(_ source: URL, _ destination: URL) throws {
            try FileManager.default.moveItem(at: source, to: destination)
            moves.append(Pair(source: source, destination: destination))
        }
        // When one item gets the name another still has (1→2, 2→3, or two swapping), the other steps aside under a temporary name first
        let wanted = Dictionary(pairs.map { (nameKey($0.destination), $0.source.path) }, uniquingKeysWith: { a, _ in a })
        var ready: [Pair] = []
        for pair in pairs {
            if let wantedBy = wanted[nameKey(pair.source)], wantedBy != pair.source.path {
                let aside = pair.source.deletingLastPathComponent().appendingPathComponent(".Perspace-rename-\(UUID().uuidString)")
                try move(pair.source, aside)
                ready.append(Pair(source: aside, destination: pair.destination))
            } else {
                ready.append(pair)
            }
        }
        for pair in ready { try move(pair.source, pair.destination) }
    }

    private func putBackNames(_ moves: [Pair]) {
        var failures: [String] = []
        for move in moves.reversed() {
            do { try FileManager.default.moveItem(at: move.destination, to: move.source) } catch {
                failures.append(L("%@: %@", move.destination.lastPathComponent, error.localizedDescription))
            }
        }
        if !failures.isEmpty { Prompt.info(L("Some items couldn't be put back"), message: failures.joined(separator: "\n")) }
    }

    private static func nameKey(_ url: URL) -> String { BatchRenamePlan.key(url.lastPathComponent, in: "") }

    /// Also true for a symbolic link whose target is gone (fileExists follows the link)
    private static func itemExists(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    // MARK: - Compress and decompress

    /// One item: compress to 「名稱.zip」 ("Name.zip"); multiple: compress to 「封存.zip」 ("Archive.zip") (same as Finder)
    func compress(_ urls: [URL], completion: (([URL]) -> Void)? = nil) {
        guard let first = urls.first else { return }
        // Items may come from different folders (search-in-subfolders results): run zip in their common parent folder
        // with a relative path for each item; otherwise zip can't find files in other folders and silently leaves them out
        let dir = urls.dropFirst().reduce(first.deletingLastPathComponent().standardizedFileURL) { common, url in
            let a = common.pathComponents, b = url.deletingLastPathComponent().standardizedFileURL.pathComponents
            let shared = zip(a, b).prefix { $0 == $1 }.count
            return URL(fileURLWithPath: NSString.path(withComponents: Array(a.prefix(max(shared, 1)))), isDirectory: true)
        }
        let dirPrefix = dir.path.hasSuffix("/") ? dir.path : dir.path + "/"
        func relative(_ url: URL) -> String {
            let path = url.standardizedFileURL.path
            return path.hasPrefix(dirPrefix) ? String(path.dropFirst(dirPrefix.count)) : url.lastPathComponent
        }
        let single = urls.count == 1
        let baseName = single ? urls[0].lastPathComponent : L("Archive")
        let target = Self.uniqueDestination(for: baseName + ".zip", in: dir)
        let title = single ? L("Compressing “%@”", urls[0].lastPathComponent) : L("Compressing %ld items", urls.count)
        let args: [String]
        let tool: String
        if single {
            tool = "/usr/bin/ditto"
            args = ["-c", "-k", "--sequesterRsrc", "--keepParent", urls[0].path, target.path]
        } else {
            tool = "/usr/bin/zip"
            // Prefix with "./" so files whose names start with - aren't treated as options by zip
            args = ["-r", "-y", "-q", target.path] + urls.map { "./" + relative($0) } + ["-x", "*.DS_Store"]
        }
        runTool(tool, args, in: dir, title: title, output: target, actionName: L("Compress"), completion: completion)
    }

    static let archiveExtensions: Set<String> = ["zip", "tar", "tgz", "gz", "bz2", "xz", "tbz", "txz"]

    static func isArchive(_ url: URL) -> Bool {
        archiveExtensions.contains(url.pathExtension.lowercased())
    }

    /// Decompresses into the same folder. If the archive contains a single item, it's extracted directly; otherwise into a folder with the same name.
    func extract(_ archive: URL, registerUndo: Bool = true, produced: Produced? = nil,
                 completion: (([URL]) -> Void)? = nil) {
        let dir = archive.deletingLastPathComponent()
        let fm = FileManager.default
        let staging = dir.appendingPathComponent(".Perspace-extract-\(UUID().uuidString)")
        let name = archive.lastPathComponent
        let lower = name.lowercased()
        let tool: String
        let args: [String]
        // Single-file compression (log.txt.gz, data.bz2, x.xz), not a tar archive: tar can't handle it (it fails trying it as mtree),
        // so use the system gzip, which also understands bz2 and xz. Copy it to a temporary folder first and decompress there.
        let tarball = lower.hasSuffix(".tar") || lower.contains(".tar.")
            || [".tgz", ".tbz", ".tbz2", ".txz"].contains { lower.hasSuffix($0) }
        let singleFileCopy: URL?
        if lower.hasSuffix(".zip") {
            tool = "/usr/bin/ditto"
            args = ["-x", "-k", archive.path, staging.path]
            singleFileCopy = nil
        } else if !tarball {
            let copy = staging.appendingPathComponent(name)
            tool = "/usr/bin/gzip"
            args = ["-d", copy.path]
            singleFileCopy = copy
        } else {
            tool = "/usr/bin/tar"
            args = ["-xf", archive.path, "-C", staging.path]
            singleFileCopy = nil
        }
        do { try fm.createDirectory(at: staging, withIntermediateDirectories: false) } catch {
            Prompt.info(L("Couldn't Decompress"), message: error.localizedDescription)
            return
        }
        produced?.begin()
        let job = FileJob(title: L("Decompressing “%@”", name))
        start(job)
        queue.async { [weak self] in
            var result: URL?
            var failure: String?
            var status: Int32
            if let singleFileCopy {
                do {
                    try fm.copyItem(at: archive, to: singleFileCopy)
                    status = Self.runProcess(tool, args, in: staging, job: job)
                } catch {
                    status = -1
                }
            } else {
                status = Self.runProcess(tool, args, in: dir, job: job)
            }
            if job.isCancelled {
                failure = nil
            } else if status != 0 {
                failure = L("Decompression failed (code %ld)", Int(status))
            } else {
                let items = ((try? fm.contentsOfDirectory(atPath: staging.path)) ?? []).filter { $0 != "__MACOSX" && $0 != ".DS_Store" }
                do {
                    if items.count == 1 {
                        let target = Self.uniqueDestination(for: items[0], in: dir)
                        try fm.moveItem(at: staging.appendingPathComponent(items[0]), to: target)
                        result = target
                    } else {
                        var base = name
                        for ext in [".tar.gz", ".tar.bz2", ".tar.xz", ".tgz", ".tbz", ".txz", ".zip", ".tar", ".gz", ".bz2", ".xz"]
                        where base.lowercased().hasSuffix(ext) {
                            base = String(base.dropLast(ext.count))
                            break
                        }
                        let target = Self.uniqueDestination(for: base, in: dir)
                        try? fm.removeItem(at: staging.appendingPathComponent("__MACOSX"))
                        try fm.moveItem(at: staging, to: target)
                        result = target
                    }
                } catch {
                    failure = error.localizedDescription
                }
            }
            try? fm.removeItem(at: staging)
            DispatchQueue.main.async {
                guard let self else { return }
                self.finish(job)
                if let failure { Prompt.info(L("Couldn't decompress “%@”", name), message: failure) }
                // During redo, registerReversible has already registered synchronously, so don't register again here;
                // just record where this decompression actually went (a redo may end up as 「名稱 2」 ("Name 2")) so undo trashes the right thing
                if let produced, let leftover = produced.end(with: result) { self.trashSilently([leftover]) }
                if let result, registerUndo {
                    let made = Produced(result)
                    self.registerReversible(L("Decompress"), undo: { [weak self] in self?.trashProduced(made) },
                                            redo: { [weak self] in self?.extract(archive, registerUndo: false, produced: made) })
                }
                completion?(result.map { [$0] } ?? [])
            }
        }
    }

    private func runTool(_ tool: String, _ args: [String], in dir: URL, title: String, output: URL,
                         actionName: String, registerUndo: Bool = true, produced: Produced? = nil,
                         completion: (([URL]) -> Void)?) {
        produced?.begin()
        let job = FileJob(title: title)
        start(job)
        queue.async { [weak self] in
            // Check only once on the queue: a queued compression may have just produced a zip with the same name. zip "updates" an existing file
            // and may even delete it on failure, so if anything is already at the destination, give up and never touch it.
            if FileManager.default.fileExists(atPath: output.path) {
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.finish(job)
                    _ = produced?.end(with: nil) // That file wasn't produced by this job, so undo must not trash it
                    Prompt.info(L("Couldn't Compress"), message: L("An item named “%@” already exists.", output.lastPathComponent))
                    completion?([])
                }
                return
            }
            let status = Self.runProcess(tool, args, in: dir, job: job)
            DispatchQueue.main.async {
                guard let self else { return }
                self.finish(job)
                if job.isCancelled || status != 0 {
                    try? FileManager.default.removeItem(at: output)
                    _ = produced?.end(with: nil)
                    if !job.isCancelled { Prompt.info(L("Couldn't Compress"), message: L("Compression failed (code %ld)", Int(status))) }
                    completion?([])
                    return
                }
                if let produced, let leftover = produced.end(with: output) { self.trashSilently([leftover]) }
                if registerUndo {
                    let made = Produced(output)
                    self.registerReversible(actionName, undo: { [weak self] in self?.trashProduced(made) },
                                            redo: { [weak self] in
                                                self?.runTool(tool, args, in: dir, title: title, output: output,
                                                              actionName: actionName, registerUndo: false, produced: made,
                                                              completion: nil)
                                            })
                }
                completion?([output])
            }
        }
    }

    /// Runs an external tool in the background; terminates it on cancellation
    private static func runProcess(_ tool: String, _ args: [String], in dir: URL, job: FileJob) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = args
        process.currentDirectoryURL = dir
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return -1 }
        DispatchQueue.main.async { job.fraction = nil }
        while process.isRunning {
            if job.isCancelled { process.terminate() }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return process.terminationStatus
    }

    // MARK: - Tags

    /// Toggles a tag: remove it if every item has it, otherwise add it to all
    func toggleTag(_ tag: String, on urls: [URL]) {
        let same = FinderTags.equivalentNames(of: tag)
        Self.writeTags(count: urls.count, {
            let before = urls.map { ($0, Self.tags(of: $0)) }
            let allHave = before.allSatisfy { $0.1.contains(where: same.contains) }
            for (url, tags) in before {
                var next = tags.filter { !same.contains($0) }
                if !allHave { next.append(tag) }
                Self.setTags(next, on: url)
            }
            return (before, urls.map { ($0, Self.tags(of: $0)) })
        }) { [weak self] before, after in
            NotificationCenter.default.post(name: Self.tagsDidChange, object: urls)
            self?.registerReversible(L("Tags"),
                undo: { Self.writeTags(count: urls.count, { before.forEach { Self.setTags($0.1, on: $0.0) }; return ([], []) }) { _, _ in
                    NotificationCenter.default.post(name: Self.tagsDidChange, object: urls) } },
                redo: { Self.writeTags(count: urls.count, { after.forEach { Self.setTags($0.1, on: $0.0) }; return ([], []) }) { _, _ in
                    NotificationCenter.default.post(name: Self.tagsDidChange, object: urls) } })
        }
    }

    private typealias TagState = [(URL, [String])]
    /// Tags are written one file at a time (extended attributes): instant for a few files, but seconds for 20,000.
    /// Large selections are written in the background, in order, so the window doesn't freeze.
    private static let tagQueue = DispatchQueue(label: "Perspace.tags", qos: .userInitiated)

    private static func writeTags(count: Int, _ work: @escaping () -> (TagState, TagState),
                                  then done: @escaping (TagState, TagState) -> Void) {
        guard count > 200 else {
            let (before, after) = work()
            done(before, after)
            return
        }
        tagQueue.async {
            let (before, after) = work()
            DispatchQueue.main.async { done(before, after) }
        }
    }

    /// object is the [URL] whose tags changed
    static let tagsDidChange = Notification.Name("Perspace.tagsDidChange")

    static func tags(of url: URL) -> [String] {
        (try? url.resourceValues(forKeys: [.tagNamesKey]))?.tagNames ?? []
    }

    static func setTags(_ tags: [String], on url: URL) {
        try? (url as NSURL).setResourceValue(tags, forKey: .tagNamesKey)
    }
}

/// Finder's seven standard tags. Finder stores tags under their name in the system language (e.g. 「紅色」 ("Red")),
/// so tags are added using the system-language name, not this app's current UI language; names in any language are recognized when reading.
enum FinderTags {
    struct Tag {
        let name: String
        let color: NSColor
    }

    /// Tag numbers for red, orange, yellow, green, blue, purple, gray (Finder's menu order)
    private static let labelNumbers = [6, 7, 5, 2, 4, 3, 1]

    private static let names: [String: [String]] = [
        "en": ["Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Gray"],
        "zh-Hant": ["紅色", "橙色", "黃色", "綠色", "藍色", "紫色", "灰色"],
        "zh-Hans": ["红色", "橙色", "黄色", "绿色", "蓝色", "紫色", "灰色"],
        "ja": ["レッド", "オレンジ", "イエロー", "グリーン", "ブルー", "パープル", "グレイ"],
    ]

    /// The system's (not this app's) first preferred language
    private static var systemLanguage: String {
        let global = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)
        let first = (global?["AppleLanguages"] as? [String])?.first ?? Locale.preferredLanguages.first ?? "en"
        if first.hasPrefix("zh-Hant") || first.hasPrefix("zh-TW") || first.hasPrefix("zh-HK") || first.hasPrefix("zh-MO") { return "zh-Hant" }
        if first.hasPrefix("zh") { return "zh-Hans" }
        if first.hasPrefix("ja") { return "ja" }
        if first.hasPrefix("en") { return "en" }
        return ""
    }

    static var standard: [Tag] {
        let colors = NSWorkspace.shared.fileLabelColors
        let systemNames = names[systemLanguage]
        let fallback = NSWorkspace.shared.fileLabels
        return labelNumbers.enumerated().compactMap { order, number in
            guard colors.indices.contains(number) else { return nil }
            let name = systemNames?[order] ?? (fallback.indices.contains(number) ? fallback[number] : names["en"]![order])
            return Tag(name: name, color: colors[number])
        }
    }

    /// Names of the same standard color tag in each language (e.g. Red, 紅色, 红色, レッド); a custom tag is only itself.
    /// A "Red" added on an English system must still be treated as 「紅色」 ("Red") after switching to a Chinese system.
    static func equivalentNames(of name: String) -> Set<String> {
        for list in names.values {
            if let order = list.firstIndex(of: name) {
                var all = Set(names.values.map { $0[order] })
                let number = labelNumbers[order]
                if NSWorkspace.shared.fileLabels.indices.contains(number) { all.insert(NSWorkspace.shared.fileLabels[number]) }
                return all
            }
        }
        if let number = NSWorkspace.shared.fileLabels.firstIndex(of: name), number > 0,
           let order = labelNumbers.firstIndex(of: number) {
            return Set(names.values.map { $0[order] }).union([name])
        }
        return [name]
    }

    /// Converts to the standard name in the current system language (the context menu uses this to see which colors are applied)
    static func canonicalName(_ name: String) -> String {
        let equivalents = equivalentNames(of: name)
        guard equivalents.count > 1 else { return name }
        return cachedStandard.first { equivalents.contains($0.name) }?.name ?? name
    }

    /// Standard tag name in any language → color; returns nil for custom tags without a color
    static func color(for name: String) -> NSColor? {
        let colors = NSWorkspace.shared.fileLabelColors
        for list in names.values {
            if let order = list.firstIndex(of: name), colors.indices.contains(labelNumbers[order]) {
                return colors[labelNumbers[order]]
            }
        }
        if let i = NSWorkspace.shared.fileLabels.firstIndex(of: name), colors.indices.contains(i), i > 0 { return colors[i] }
        return nil
    }
}

/// Copy/move result handed over by a background job (across threads)
private final class OutcomeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: FileOperationCenter.Outcome?
    private var started = false
    private var abandoned = false
    private let finished = DispatchSemaphore(value: 0)
    /// Read and written on the main thread only
    var job: FileJob?

    /// Called when background execution starts; returns false if already abandoned
    func markStarted() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if abandoned { return false }
        started = true
        return true
    }

    /// Abandons it before it starts; returns false if it has already started
    func abandonIfQueued() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if started { return false }
        abandoned = true
        return true
    }

    func set(_ outcome: FileOperationCenter.Outcome) {
        lock.lock(); value = outcome; lock.unlock()
        finished.signal()
    }

    func get() -> FileOperationCenter.Outcome? { lock.lock(); defer { lock.unlock() }; return value }

    /// Waits until set is called, or until the timeout; returns whether it was set
    func wait(timeout: TimeInterval) -> Bool {
        guard finished.wait(timeout: .now() + timeout) == .success else { return false }
        finished.signal() // Stays "finished", so later waits never block
        return true
    }
}

/// Items actually produced by compress/decompress (updated on redo). Main thread only.
final class Produced {
    var url: URL?
    /// Number of redo jobs still running
    private(set) var running = 0
    /// Undo was pressed before the job finished: trash the produced items as soon as it finishes
    var undoRequested = false
    init(_ url: URL?) { self.url = url }

    func begin() {
        running += 1
        undoRequested = false
    }

    /// Called when the job ends; returns items to trash immediately (undo was pressed while the job was running)
    func end(with result: URL?) -> URL? {
        running = max(0, running - 1)
        if undoRequested {
            undoRequested = false
            url = nil
            return result
        }
        url = result
        return nil
    }
}
