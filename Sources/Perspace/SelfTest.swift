import AppKit

// The self-test exists only in debug builds (swift build / swift run): it really copies, moves, and trashes files, so it must not ship in release builds.
// Release builds (scripts/make-app.sh uses -c release) keep only isRunning, so checks elsewhere still compile.
#if DEBUG

/// For development: when SF_SELFTEST=<folder> is set, actually run file operations in that folder (copy, move, name conflicts,
/// undo/redo, trash, rename, compress, extract, tags, Spotlight search), print the results, and quit.
/// Doesn't read or write workspace settings. With SF_SELFTEST_VOLUME=<folder on another disk>, also tests cross-volume copy progress and cancellation.
/// All test items are named with an "sftest-" prefix, including those moved to the Trash.
enum SelfTest {
    static func runIfRequested() -> Bool {
        guard let dir = ProcessInfo.processInfo.environment["SF_SELFTEST"] else { return false }
        isRunning = true
        setvbuf(stdout, nil, _IONBF, 0)
        let volume = ProcessInfo.processInfo.environment["SF_SELFTEST_VOLUME"]
        Task { @MainActor in
            let ok = await run(root: URL(fileURLWithPath: dir), volume: volume.map { URL(fileURLWithPath: $0) })
            print(ok ? "SELFTEST PASSED" : "SELFTEST FAILED")
            fflush(stdout)
            exit(ok ? 0 : 1)
        }
        return true
    }

    private static var failures = 0
    static var isRunning = false

    @MainActor
    private static func check(_ name: String, _ condition: Bool) {
        print(condition ? "  ✓ \(name)" : "  ✗ \(name)")
        if !condition { failures += 1 }
    }

    private static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private static func size(_ url: URL) -> Int {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? -1
    }

    /// Wait for background work to finish (some undo/redo is asynchronous)
    @MainActor
    private static func settle() async {
        for _ in 0..<200 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            if FileOperationCenter.shared.jobs.isEmpty { break }
        }
        try? await Task.sleep(nanoseconds: 100_000_000)
    }

    @MainActor
    private static func transfer(_ urls: [URL], into dir: URL, copy: Bool) async -> [URL] {
        await withCheckedContinuation { cont in
            var resumed = false
            FileOperationCenter.shared.transfer(urls, into: dir, copy: copy) { done in
                // Let the run loop go idle once so the undo manager groups this action as its own step (real usage naturally has gaps between actions)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    if !resumed { resumed = true; cont.resume(returning: done) }
                }
            }
        }
    }

    @MainActor
    private static func run(root: URL, volume: URL?) async -> Bool {
        let fm = FileManager.default
        let center = FileOperationCenter.shared
        let undo = center.undoManager
        let base = root.appendingPathComponent("sftest-\(UUID().uuidString.prefix(8))")
        let src = base.appendingPathComponent("src")
        let dst = base.appendingPathComponent("dst")
        try? fm.createDirectory(at: src.appendingPathComponent("sftest-sub"), withIntermediateDirectories: true)
        try? fm.createDirectory(at: dst, withIntermediateDirectories: true)
        let big = src.appendingPathComponent("sftest-big.bin")
        fm.createFile(atPath: big.path, contents: Data(count: 20_000_000))
        fm.createFile(atPath: src.appendingPathComponent("sftest-sub/a.txt").path, contents: Data("hello".utf8))
        print("Test folder: \(base.path)")

        print("Copy")
        var done = await transfer([big, src.appendingPathComponent("sftest-sub")], into: dst, copy: true)
        check("Copy two items", done.count == 2 && size(dst.appendingPathComponent("sftest-big.bin")) == 20_000_000
              && exists(dst.appendingPathComponent("sftest-sub/a.txt")))
        check("Source is still there", exists(big))
        check("Can undo, named “\(undo.undoActionName)”", undo.canUndo)
        undo.undo(); await settle()
        check("Undo copy: the copies are gone", !exists(dst.appendingPathComponent("sftest-big.bin")) && !exists(dst.appendingPathComponent("sftest-sub")))
        check("Can redo", undo.canRedo)
        undo.redo(); await settle()
        check("Redo copy", exists(dst.appendingPathComponent("sftest-big.bin")) && exists(dst.appendingPathComponent("sftest-sub/a.txt")))

        print("Duplicate (same folder)")
        done = await transfer([dst.appendingPathComponent("sftest-big.bin")], into: dst, copy: true)
        check("Auto-renamed to “sftest-big 2.bin”", done.first?.lastPathComponent == "sftest-big 2.bin")

        print("Name conflicts")
        center.conflictResolver = { _ in (.keepBoth, false) }
        done = await transfer([big], into: dst, copy: true)
        check("Keep both → sftest-big 3.bin", done.first?.lastPathComponent == "sftest-big 3.bin")
        center.conflictResolver = { _ in (.skip, false) }
        done = await transfer([big], into: dst, copy: true)
        check("Skip → nothing happens", done.isEmpty)
        // Replace: first put a same-named file of a different size at the destination
        let marker = dst.appendingPathComponent("sftest-big.bin")
        try? fm.removeItem(at: marker)
        fm.createFile(atPath: marker.path, contents: Data(count: 10))
        center.conflictResolver = { _ in (.replace, false) }
        done = await transfer([big], into: dst, copy: true)
        check("Replace → destination is the new file", size(marker) == 20_000_000)
        undo.undo(); await settle()
        check("Undo replace → original file put back from the Trash (size \(size(marker)), \((try? fm.contentsOfDirectory(atPath: dst.path)) ?? []))", size(marker) == 10)
        center.conflictResolver = nil

        print("Move (same volume)")
        let movedDir = base.appendingPathComponent("moved")
        try? fm.createDirectory(at: movedDir, withIntermediateDirectories: true)
        done = await transfer([dst.appendingPathComponent("sftest-sub")], into: movedDir, copy: false)
        check("Move", exists(movedDir.appendingPathComponent("sftest-sub/a.txt")) && !exists(dst.appendingPathComponent("sftest-sub")))
        undo.undo(); await settle()
        check("Undo move → back where it was", exists(dst.appendingPathComponent("sftest-sub/a.txt")) && !exists(movedDir.appendingPathComponent("sftest-sub")))
        undo.redo(); await settle()
        check("Redo move", exists(movedDir.appendingPathComponent("sftest-sub/a.txt")))
        done = await transfer([movedDir], into: movedDir.appendingPathComponent("sftest-sub"), copy: false)
        check("Can't move a folder into itself", done.isEmpty && exists(movedDir))

        print("Move to Trash")
        let dup = dst.appendingPathComponent("sftest-big 2.bin")
        await withCheckedContinuation { cont in center.trash([dup]) { cont.resume() } }
        await settle()
        check("Move to Trash", !exists(dup))
        undo.undo(); await settle()
        check("Undo → put back from the Trash", exists(dup))

        print("Rename")
        let renamed = dst.appendingPathComponent("sftest-renamed.bin")
        _ = try? center.rename(dup, to: renamed)
        await settle()
        check("Rename", exists(renamed) && !exists(dup))
        undo.undo(); await settle()
        check("Undo rename", exists(dup) && !exists(renamed))
        undo.redo(); await settle()
        check("Redo rename", exists(renamed))

        print("Consecutive redo (background actions don't clear later redos)")
        let ra = dst.appendingPathComponent("sftest-redo-a.txt")
        let rb = dst.appendingPathComponent("sftest-redo-b.txt")
        let rc = dst.appendingPathComponent("sftest-redo-c.txt")
        let rdir = dst.appendingPathComponent("sftest-redo-dir")
        FileManager.default.createFile(atPath: ra.path, contents: Data("a".utf8))
        FileManager.default.createFile(atPath: rb.path, contents: Data("b".utf8))
        try? FileManager.default.createDirectory(at: rdir, withIntermediateDirectories: false)
        await withCheckedContinuation { cont in center.trash([ra]) { cont.resume() } }
        await settle()
        _ = try? center.rename(rb, to: rc)
        await settle()
        undo.undo(); await settle()
        undo.undo(); await settle()
        check("Both steps undone", exists(ra) && exists(rb) && !exists(rc))
        undo.redo(); await settle()
        check("Redo move to Trash", !exists(ra))
        check("Rename redo is still available", undo.canRedo)
        undo.redo(); await settle()
        check("Then redo rename", exists(rc) && !exists(rb))
        undo.undo(); await settle()
        undo.undo(); await settle()
        check("Undo two steps again", exists(ra) && exists(rb))
        // Same for copy (which runs in the background)
        _ = await transfer([ra], into: rdir, copy: true)
        _ = try? center.rename(rb, to: rc)
        await settle()
        undo.undo(); await settle()
        undo.undo(); await settle()
        check("Undo copy and rename", !exists(rdir.appendingPathComponent(ra.lastPathComponent)) && exists(rb))
        undo.redo(); await settle()
        check("Redo copy", exists(rdir.appendingPathComponent(ra.lastPathComponent)))
        check("Other redos remain after redoing the copy", undo.canRedo)
        undo.redo(); await settle()
        check("Then redo rename (after the copy)", exists(rc))
        undo.undo(); await settle()
        undo.undo(); await settle()
        check("Undo copy again", !exists(rdir.appendingPathComponent(ra.lastPathComponent)) && exists(rb))
        undo.removeAllActions()

        print("New folder")
        let newFolder = dst.appendingPathComponent("sftest-new")
        try? center.createFolder(newFolder)
        await settle()
        check("New folder", exists(newFolder))
        undo.undo(); await settle()
        check("Undo new folder", !exists(newFolder))

        print("New file")
        let newFile = dst.appendingPathComponent("sftest-new.txt"), namedFile = dst.appendingPathComponent("sftest-named.md")
        try? center.createFile(newFile)
        _ = try? center.rename(newFile, to: namedFile)
        try? Data("typed later".utf8).write(to: namedFile)
        undo.undo(); await settle()
        undo.undo(); await settle()
        check("Undo new file", !exists(newFile) && !exists(namedFile))
        undo.redo(); await settle()
        undo.redo(); await settle()
        check("Redo brings back the same file with its content", (try? String(contentsOf: namedFile, encoding: .utf8)) == "typed later")
        try? fm.removeItem(at: namedFile)
        undo.removeAllActions()

        print("Compress and extract")
        let one: [URL] = await withCheckedContinuation { cont in center.compress([movedDir.appendingPathComponent("sftest-sub")]) { cont.resume(returning: $0) } }
        check("Compress one item → sftest-sub.zip", one.first?.lastPathComponent == "sftest-sub.zip" && size(one[0]) > 0)
        let many: [URL] = await withCheckedContinuation { cont in center.compress([renamed, marker]) { cont.resume(returning: $0) } }
        check("Compress several items → \(L("Archive")).zip", many.first?.lastPathComponent == L("Archive") + ".zip" && size(many[0]) > 0)
        try? fm.removeItem(at: movedDir.appendingPathComponent("sftest-sub"))
        let extracted: [URL] = await withCheckedContinuation { cont in center.extract(one[0]) { cont.resume(returning: $0) } }
        check("Extract a single item → sftest-sub directly", extracted.first?.lastPathComponent == "sftest-sub"
              && exists(movedDir.appendingPathComponent("sftest-sub/a.txt")))
        let extractedMany: [URL] = await withCheckedContinuation { cont in center.extract(many[0]) { cont.resume(returning: $0) } }
        await settle()
        check("Extract several items → into a “\(L("Archive"))” folder", extractedMany.first.map { exists($0.appendingPathComponent("sftest-renamed.bin")) } ?? false)
        undo.undo(); await settle()
        check("Undo extract", !(extractedMany.first.map(exists) ?? true))

        // Single-file .gz/.bz2 (not a tar archive)
        let gzDir = movedDir.appendingPathComponent("sftest-gz")
        try? fm.createDirectory(at: gzDir, withIntermediateDirectories: true)
        let plain = gzDir.appendingPathComponent("log.txt")
        try? Data("hello gzip".utf8).write(to: plain)
        let gz = Process()
        gz.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        gz.arguments = [plain.path]
        try? gz.run(); gz.waitUntilExit()
        let gzExtracted: [URL] = await withCheckedContinuation { cont in
            center.extract(gzDir.appendingPathComponent("log.txt.gz")) { cont.resume(returning: $0) }
        }
        check("Extract a single-file .gz → log.txt",
              gzExtracted.first?.lastPathComponent == "log.txt" && (try? String(contentsOf: plain)) == "hello gzip")

        // Items from different folders (results from searching subfolders) compressed together; none may be left out
        let deepA = gzDir.appendingPathComponent("a/one.txt"), deepB = gzDir.appendingPathComponent("b/two.txt")
        try? fm.createDirectory(at: deepA.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.createDirectory(at: deepB.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data("1".utf8).write(to: deepA)
        try? Data("2".utf8).write(to: deepB)
        let mixed: [URL] = await withCheckedContinuation { cont in center.compress([deepA, deepB]) { cont.resume(returning: $0) } }
        var listing = ""
        if let zipURL = mixed.first {
            let unzip = Process(), pipe = Pipe()
            unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            unzip.arguments = ["-l", zipURL.path]
            unzip.standardOutput = pipe
            try? unzip.run(); unzip.waitUntilExit()
            listing = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        }
        check("Compress items from different folders → both included", listing.contains("one.txt") && listing.contains("two.txt"))
        undo.removeAllActions()

        print("Redo and undo repeatedly while background jobs are queued")
        // First create a large file; compressing it occupies the background queue for a while
        let busy = gzDir.appendingPathComponent("busy.bin")
        let dd = Process()
        dd.executableURL = URL(fileURLWithPath: "/bin/dd")
        dd.arguments = ["if=/dev/urandom", "of=\(busy.path)", "bs=1m", "count=150"]
        dd.standardError = FileHandle.nullDevice
        try? dd.run(); dd.waitUntilExit()
        let keep = gzDir.appendingPathComponent("keep")
        try? fm.createDirectory(at: keep, withIntermediateDirectories: true)
        let small = gzDir.appendingPathComponent("small.txt")
        try? Data("small".utf8).write(to: small)
        // 1. Undo while a copy's redo is still queued: the redo must not vanish from history
        _ = await transfer([small], into: keep, copy: true)
        let copied = keep.appendingPathComponent("small.txt")
        undo.undo(); await settle()
        check("Undo after copy", !exists(copied))
        center.compress([busy])                       // occupy the queue
        try? await Task.sleep(nanoseconds: 100_000_000)
        undo.redo()                                  // the redone copy is queued behind the compression
        try? await Task.sleep(nanoseconds: 20_000_000) // one round of event handling happens between two key presses
        check("(the large file is still compressing during redo)", !FileOperationCenter.shared.jobs.isEmpty)
        undo.undo()                                  // undo before it has started
        // Check before the large compression finishes: when it completes it registers as a new action, which by the rules clears the redo history
        check("That step's redo is still available", undo.canRedo)
        try? await Task.sleep(nanoseconds: 20_000_000)
        undo.redo()                                  // redo again (still queued behind the compression)
        await settle()
        check("A queued redo that was undone and redone produces the copy", exists(copied))
        undo.removeAllActions()
        try? fm.removeItem(at: gzDir.appendingPathComponent("busy.bin.zip"))
        // 2. Undo before a compression's redo has finished: the resulting zip must not be left behind
        let made: [URL] = await withCheckedContinuation { cont in center.compress([small]) { cont.resume(returning: $0) } }
        await settle()
        let smallZip = made.first ?? gzDir.appendingPathComponent("small.txt.zip")
        undo.undo(); await settle()
        check("Undo after compress", !exists(smallZip))
        center.compress([busy])                       // occupy the queue
        try? await Task.sleep(nanoseconds: 100_000_000)
        undo.redo()                                  // redo the compression, queued behind
        try? await Task.sleep(nanoseconds: 20_000_000)
        undo.undo()                                  // undo before it has finished
        check("Compress redo is still available", undo.canRedo)
        await settle()
        check("Undoing an unfinished redo leaves no zip behind", !exists(smallZip))
        undo.removeAllActions()
        try? fm.removeItem(at: busy)
        try? fm.removeItem(at: gzDir.appendingPathComponent("busy.bin.zip"))

        print("Tags")
        let red = FinderTags.cachedStandard.first?.name ?? "Red"
        center.toggleTag(red, on: [renamed, marker])
        await settle()
        check("Add the “\(red)” tag", FileOperationCenter.tags(of: renamed) == [red] && FileOperationCenter.tags(of: marker) == [red])
        center.toggleTag(red, on: [renamed])
        await settle()
        check("Toggle again removes it", FileOperationCenter.tags(of: renamed).isEmpty)
        undo.undo()
        check("Undo tags", FileOperationCenter.tags(of: renamed) == [red])

        print("Spotlight search in subfolders")
        let projectSources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let found = await spotlight("operations", in: projectSources.deletingLastPathComponent().deletingLastPathComponent())
        check("Finds FileOperations.swift in the project (\(found.count) results)", found.contains { $0.hasSuffix("/FileOperations.swift") })

        if let volume {
            print("Across volumes (\(volume.path))")
            let bigger = src.appendingPathComponent("sftest-huge.bin")
            fm.createFile(atPath: bigger.path, contents: Data(count: 300_000_000))
            var fractions: [Double] = []
            var watcher: Timer?
            watcher = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { _ in
                if let f = center.jobs.first?.fraction, fractions.last != f { fractions.append(f) }
            }
            done = await transfer([bigger], into: volume, copy: true)
            watcher?.invalidate()
            check("Copy 300 MB across volumes", size(volume.appendingPathComponent("sftest-huge.bin")) == 300_000_000)
            check("Progress reported (\(fractions.count) times, last \(fractions.last ?? -1))", fractions.count >= 2)
            undo.undo(); await settle()
            check("Undo cross-volume copy", !exists(volume.appendingPathComponent("sftest-huge.bin")))

            // Cancel: press cancel shortly after starting; no half-copied file should be left at the destination
            let cancelTarget = volume.appendingPathComponent("sftest-huge.bin")
            let cancelTask = Task { @MainActor in
                for _ in 0..<100 {
                    try? await Task.sleep(nanoseconds: 10_000_000)
                    if let job = center.jobs.first, (job.fraction ?? 0) > 0.05 { job.cancel(); return true }
                }
                return false
            }
            done = await transfer([bigger], into: volume, copy: true)
            let cancelled = await cancelTask.value
            check("Cancel copy (cancel hit: \(cancelled))", cancelled && done.isEmpty && !exists(cancelTarget))

            done = await transfer([bigger], into: volume, copy: false)
            check("Move across volumes", exists(volume.appendingPathComponent("sftest-huge.bin")) && !exists(bigger))
            undo.undo(); await settle()
            check("Undo cross-volume move", exists(bigger) && !exists(volume.appendingPathComponent("sftest-huge.bin")))

            PlacesMonitor.shared.refreshNow()
            let names = PlacesMonitor.shared.places.map(\.url.path)
            check("Places lists this volume (\(names))", names.contains { volume.path.hasPrefix($0) })
        }

        try? fm.removeItem(at: base)
        if let perfDir = ProcessInfo.processInfo.environment["SF_SELFTEST_PERF"] { perf(perfDir) }
        return failures == 0
    }

    /// Performance: how long each action used on the main thread takes
    @MainActor
    private static func perf(_ dir: String) {
        func time(_ name: String, budgetMs: Double, _ body: () -> Void) {
            let start = Date()
            body()
            let ms = Date().timeIntervalSince(start) * 1000
            check(String(format: "%@: %.1f ms (budget %.0f ms)", name, ms, budgetMs), ms <= budgetMs)
        }
        print("Performance (\(dir))")
        var items: [FileItem] = []
        time("List folder (in the background)", budgetMs: 400) { items = BrowserModel.listForTest(dir) }
        print("    \(items.count) items")
        let urls = Array(items.prefix(500).map(\.url))
        time("First load of the sharing framework (preloaded when idle after launch)", budgetMs: 100) { _ = Sharing.airDropIcon(size: 18) }
        time("Context menu: AirDrop availability (500 items)", budgetMs: 2) { _ = Sharing.canAirDrop(urls) }
        time("Context menu: AirDrop icon ×100 (toolbar button redraw)", budgetMs: 5) { for _ in 0..<100 { _ = Sharing.airDropIcon(size: 18) } }
        var holder: NSSharingServicePicker?
        time("Context menu: Share submenu", budgetMs: 10) { _ = Sharing.shareMenuItem(for: urls, keeping: &holder) }
        var openWith: NSMenuItem?
        time("Context menu: Open With (outer item only)", budgetMs: 2) { openWith = OpenWith.menuItem(for: urls) }
        if let sub = openWith?.submenu {
            time("Expand the Open With submenu (first time)", budgetMs: 150) { sub.delegate?.menuNeedsUpdate?(sub) }
            print("    \(sub.items.count) entries")
            let again = OpenWith.menuItem(for: urls)
            time("Expand the Open With submenu (second time, cached)", budgetMs: 30) { again.submenu.map { again.submenu?.delegate?.menuNeedsUpdate?($0) } }
        }
        let tagged = Array(items.prefix(1000).map(\.url))
        let fileTags = Dictionary(uniqueKeysWithValues: tagged.map { ($0, ["x"]) })
        time("Context menu: common tags of 1000 selected items", budgetMs: 5) {
            let sets = tagged.map { Set(fileTags[$0] ?? []) }
            _ = sets.dropFirst().reduce(sets.first ?? []) { $0.intersection($1) }
        }
        time("Read tags in the background (\(items.count) items)", budgetMs: 2000) {
            for item in items { _ = (try? item.url.resourceValues(forKeys: [.tagNamesKey]))?.tagNames }
        }
    }

    @MainActor
    private static func spotlight(_ text: String, in dir: URL) async -> [String] {
        await withCheckedContinuation { cont in
            let q = NSMetadataQuery()
            q.searchScopes = [dir]
            q.predicate = NSPredicate(format: "%K LIKE[cd] %@", NSMetadataItemFSNameKey, "*\(text)*")
            var token: NSObjectProtocol?
            token = NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: q, queue: .main) { _ in
                q.stop()
                let paths = (0..<q.resultCount).compactMap { (q.result(at: $0) as? NSMetadataItem)?.value(forAttribute: NSMetadataItemPathKey) as? String }
                if let token { NotificationCenter.default.removeObserver(token) }
                cont.resume(returning: paths)
            }
            q.start()
        }
    }
}
#else
enum SelfTest {
    static let isRunning = false
}
#endif
