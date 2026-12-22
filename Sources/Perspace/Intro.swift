import AppKit
import Combine
import CoreImage
import os
import SwiftUI

/// Intro animation logs: `log show --predicate 'subsystem == "app.perspace.Perspace" AND category == "intro"'`
private let introLog = Logger(subsystem: "app.perspace.Perspace", category: "intro")

/// Full-screen intro animation v3 shown on first launch (~12 seconds).
/// A single continuous shot, staged on the illustrated wallpapers (DesktopWallpaper):
/// 1 clear the desktop → 2 zoom out to Mission Control → 3 each desktop drops in its own workspace → 4 push into one desktop, then switch to the next
/// → workspaces come back automatically after a reboot → ⌥ Space shows or hides them
/// → 5 the workspace window turns into the app icon → 6 the onboarding window grows out of the icon (hand-off). Each scene has one caption line below.
/// Every frame is a function of time, driven by a single timeline; skipping fast-forwards time to scene 6, so the picture stays continuous.
final class IntroController {
    static let shared = IntroController()

    /// Start time of each scene (seconds)
    enum T {
        static let zoomOut = 0.6
        static let drops = 2.0
        /// Interval between workspaces dropping in one after another
        static let dropGap = 0.4
        static let pushIn = 4.2
        static let swipe = 5.4
        /// Feature 1: restores automatically after a reboot (windows close, screen goes dark with a progress bar, wallpaper wakes up, workspaces drop back in)
        static let reboot = 6.4
        /// Feature 2: ⌥ Space shows or hides
        static let hotkey = 9.4
        static let morph = 10.9
        static let handoff = 12.9
        static let showWindow = 13.7
        static let end = 14.1
    }

    final class Model: ObservableObject {
        let start = Date()
        let reduceMotion: Bool
        /// Number of illustrated desktops (3 or 4), which one is current, and the number the labels start from
        let deskCount: Int
        let currentDesk: Int
        let labelStart: Int
        let wallpaper: NSImage?
        let blurred: NSImage?
        /// Each illustrated desktop's wallpaper (the current one is `wallpaper`)
        let deskWallpapers: [NSImage?]
        /// Where the onboarding window sits in the main screen's overlay at hand-off (origin at top left)
        @Published var handoffRect: CGRect?
        /// Skip: the real time and animation time when it was pressed, and the fast-forward rate
        private(set) var skip: (real: Double, eff: Double, rate: Double)?

        init(reduceMotion: Bool, deskCount: Int, currentDesk: Int, labelStart: Int, deskWallpapers: [NSImage?], blurred: NSImage?) {
            self.reduceMotion = reduceMotion
            self.deskCount = deskCount
            self.currentDesk = currentDesk
            self.labelStart = labelStart
            self.deskWallpapers = deskWallpapers
            self.wallpaper = deskWallpapers[safe: currentDesk] ?? nil
            self.blurred = blurred
        }

        /// Animation time ignoring skip. Under Reduce Motion, the "push in and switch" segment is skipped.
        private func base(_ t: Double) -> Double {
            guard reduceMotion, t >= T.pushIn else { return t }
            return t + (T.reboot - T.pushIn)
        }

        /// Current animation time
        func time(at date: Date = Date()) -> Double {
            let t = date.timeIntervalSince(start)
            guard let skip else { return base(t) }
            let reachHandoff = skip.real + (T.handoff - skip.eff) / skip.rate
            if t < reachHandoff { return skip.eff + (t - skip.real) * skip.rate }
            return T.handoff + (t - reachHandoff)
        }

        /// Skip: fast-forward to scene 6 in 0.55 seconds
        func requestSkip() {
            guard skip == nil else { return }
            introLog.notice("Skipped")
            let now = Date().timeIntervalSince(start)
            let eff = base(now)
            guard eff < T.handoff - 0.05 else { return }
            skip = (now, eff, max(1, (T.handoff - eff) / 0.55))
        }
    }

    private var panels: [NSPanel] = []
    private var model: Model?
    private var loading = false
    private var ticker: Timer?
    private var keyMonitor: Any?
    private var handoff: (() -> NSWindow?)?
    private var completion: (() -> Void)?
    private var handedOff = false
    private var windowShown = false
    private var tourWindow: NSWindow?
    /// Accompanying sound; nil when turned off in Settings or in snapshot mode
    private var sound: IntroSound?

    var isPlaying: Bool { model != nil || loading }
    /// When this playback started; used to detect that the previous playback didn't finish properly
    private var startedAt: Date?

    /// handoff: called when scene 6 starts; returns the window to hand off to (set to opacity 0, then faded in by the animation). Returning nil just fades out.
    /// completion: called once the overlay is fully dismissed.
    /// language: play in the given language (for previews; restored afterwards); nil uses the app's normal language
    func play(language: AppLanguage? = nil, handoff: (() -> NSWindow?)? = nil, completion: (() -> Void)? = nil) {
        if isPlaying {
            // The previous playback got stuck (e.g. the screen or desktop changed midway and the timeline never finished): clear it and start over rather than silently ignoring it
            if let startedAt, Date().timeIntervalSince(startedAt) > T.end + 8 {
                introLog.error("Previous playback never finished (started \(Date().timeIntervalSince(startedAt), format: .fixed(precision: 1)) s ago); resetting and playing again")
                forceReset()
            } else {
                introLog.notice("Already playing; ignoring this request")
                return
            }
        }
        introLog.notice("Starting playback, language: \(language?.rawValue ?? "default", privacy: .public), handoff: \(handoff != nil)")
        startedAt = Date()
        loading = true
        LanguagePreview.bundle = language.flatMap(LanguagePreview.bundle(for:))
        self.handoff = handoff
        self.completion = completion
        handedOff = false
        windowShown = false
        tourWindow = nil

        let main = NSScreen.main ?? NSScreen.screens.first
        let screens = NSScreen.screens
        let (count, current, labelStart) = Self.desktopLayout()
        // The illustrated wallpapers rather than the user's own: reading theirs can trigger a folder-access prompt mid-animation.
        // Desktop N shows wallpaper N, like the onboarding thumbnails; other screens continue the sequence.
        let mainIndex = screens.firstIndex { $0 == main } ?? 0
        let mainSize = (main ?? screens.first).map { ($0.frame.size, $0.backingScaleFactor) } ?? (CGSize(width: 1440, height: 900), 2)
        let deskTargets = (0..<count).map { (url: DesktopWallpaper.url(labelStart + $0), size: mainSize.0, scale: mainSize.1) }
        let screenTargets = screens.enumerated().map { i, screen in
            (url: DesktopWallpaper.url(labelStart + current + (i == mainIndex ? 0 : count + i)), size: screen.frame.size,
             scale: screen.backingScaleFactor)
        }
        // Crop to each screen's shape and precompute the blurred version (done in the background; decoding large images takes a moment)
        DispatchQueue.global(qos: .userInitiated).async {
            let desks = deskTargets.map { Self.wallpaper(url: $0.url, size: $0.size, scale: $0.scale) }
            let images = screenTargets.enumerated().map { i, target -> (NSImage?, NSImage?) in
                let image = i == mainIndex ? desks[safe: current] ?? nil : Self.wallpaper(url: target.url, size: target.size, scale: target.scale)
                return (image, image.flatMap(Self.blurredCopy))
            }
            DispatchQueue.main.async {
                guard self.loading else { return } // Cleared while loading
                self.loading = false
                introLog.notice("Assets loaded: \(screens.count) screens, \(desks.compactMap { $0 }.count) wallpapers")
                let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                let model = Model(reduceMotion: reduceMotion, deskCount: count, currentDesk: current, labelStart: labelStart,
                                  deskWallpapers: desks, blurred: images[safe: mainIndex]?.1)
                self.model = model
                self.present(model: model, screens: screens, images: images, main: main)
            }
        }
    }

    private func present(model: Model, screens: [NSScreen], images: [(NSImage?, NSImage?)], main: NSScreen?) {
        if NSApp.isHidden { NSApp.unhide(nil) }
        let env = ProcessInfo.processInfo.environment
        let silentSnapshot = env["SF_INTRO_SNAPSHOT"] != nil && env["SF_INTRO_SOUND"] == nil
        sound = IntroSound.isEnabled && !silentSnapshot ? IntroSound(deskCount: model.deskCount) : nil
        for (i, screen) in screens.enumerated() {
            let panel = IntroPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.setFrame(screen.frame, display: false)
            let root: AnyView
            if screen == main {
                root = AnyView(IntroStage(model: model, onSkip: { [weak model] in model?.requestSkip() }))
            } else {
                root = AnyView(SecondaryStage(model: model, wallpaper: images[safe: i]?.0, blurred: images[safe: i]?.1))
            }
            let host = NSHostingView(rootView: root)
            host.frame = NSRect(origin: .zero, size: screen.frame.size)
            panel.contentView = host
            panel.orderFrontRegardless()
            panels.append(panel)
        }
        mainPanel?.makeKey()
        NSApp.activate(ignoringOtherApps: true)

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let model = self.model, model.time() < T.handoff else { return event }
            // Esc, Return, and Space skip; other keys are swallowed during the animation
            if [53, 36, 76, 49].contains(event.keyCode) { model.requestSkip() }
            return nil
        }

        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private var mainPanel: NSPanel? {
        let main = NSScreen.main ?? NSScreen.screens.first
        return panels.first { $0.screen == main } ?? panels.first
    }

    /// Driven by animation time: triggers the hand-off, shows the onboarding window, and finishes
    private func tick() {
        guard let model else { return }
        let t = model.time()
        // The background music follows the same timeline; on skip it fades out and plays the ending
        sound?.update(time: t, skipping: model.skip != nil)
        if t >= T.handoff, !handedOff {
            handedOff = true
            if let window = handoff?() {
                // Must be recorded: the onboarding window is handed over transparent, and finish relies on this to restore it, or onboarding stays invisible
                tourWindow = window
                window.alphaValue = 0
                if let panel = mainPanel {
                    let screen = panel.frame
                    let f = window.frame
                    model.handoffRect = CGRect(x: f.minX - screen.minX, y: screen.maxY - f.maxY, width: f.width, height: f.height)
                }
            }
            handoff = nil
        }
        if t >= T.showWindow, !windowShown {
            windowShown = true
            if let window = tourWindow {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.25
                    window.animator().alphaValue = 1
                }
            }
        }
        if t >= T.end { finish() }
    }

    /// Clean up the overlay and state immediately without waiting for the timeline to finish
    private func forceReset() {
        loading = false
        // Reset before the first-launch intro animation handed off: still bring up onboarding, otherwise it never appears
        // and auto-opening workspaces stays paused
        if let pending = handoff, !handedOff {
            handedOff = true
            tourWindow = pending()
        }
        handoff = nil
        finish()
    }

    private func finish() {
        introLog.notice("Playback finished")
        sound?.finish()
        sound = nil
        startedAt = nil
        ticker?.invalidate()
        ticker = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        tourWindow?.alphaValue = 1
        tourWindow = nil
        for panel in panels { panel.orderOut(nil); panel.close() }
        panels.removeAll()
        model = nil
        LanguagePreview.bundle = nil
        let done = completion
        completion = nil
        done?()
    }

    // MARK: Assets

    /// Desktops on the main screen: count (3 or 4), which one is current, and the number labels start from
    private static func desktopLayout() -> (Int, Int, Int) {
        guard let snapshot = SpaceReader.snapshot() else { return (3, 0, 0) }
        let display = snapshot.current.key.displayUUID
        let spaces = snapshot.spaces.filter { $0.key.displayUUID == display && !$0.isFullscreen }
            .sorted { $0.key.index < $1.key.index }
        let index = spaces.firstIndex { $0.id == snapshot.current.id } ?? 0
        let count = min(4, max(3, spaces.count))
        let start = spaces.count > 4 ? min(max(0, index - 1), spaces.count - 4) : 0
        return (count, min(index - start, count - 1), start)
    }

    /// An illustrated wallpaper cropped to the screen's shape ("Fill screen"), at most as many pixels as the source has
    /// (upscaling soft gradients gains nothing, and four 5K copies would cost a lot of memory). Returns nil when missing; a gradient is used instead.
    private static func wallpaper(url: URL?, size: CGSize, scale: CGFloat) -> NSImage? {
        guard let url, let image = NSImage(contentsOf: url), image.size.width > 0 else { return nil }
        let pixels = image.representations.first.map { CGFloat($0.pixelsWide) } ?? image.size.width
        let fit = min(scale, max(1, pixels) / max(1, size.width))
        let target = NSSize(width: (size.width * fit).rounded(), height: (size.height * fit).rounded())
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(target.width), pixelsHigh: Int(target.height),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return image }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        // "Fill screen" like the system does: scale proportionally, then crop the excess
        let ratio = max(target.width / image.size.width, target.height / image.size.height)
        let drawn = NSSize(width: image.size.width * ratio, height: image.size.height * ratio)
        image.draw(in: NSRect(x: (target.width - drawn.width) / 2, y: (target.height - drawn.height) / 2,
                              width: drawn.width, height: drawn.height))
        NSGraphicsContext.restoreGraphicsState()
        let result = NSImage(size: size)
        result.addRepresentation(rep)
        return result
    }

    /// Blurred, slightly darkened background (the Mission Control backdrop), computed once before starting
    private static func blurredCopy(_ image: NSImage) -> NSImage? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let small = CIImage(cgImage: cg).transformed(by: CGAffineTransform(scaleX: 0.25, y: 0.25))
        let blurred = small.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 18])
            .applyingFilter("CIColorControls", parameters: [kCIInputBrightnessKey: -0.1, kCIInputSaturationKey: 1.1])
            .cropped(to: small.extent)
        guard let out = CIContext().createCGImage(blurred, from: small.extent) else { return nil }
        return NSImage(cgImage: out, size: image.size)
    }

    // MARK: Development snapshots

    /// SF_INTRO_SNAPSHOT=<folder>: play the intro animation once, capture the main screen's overlay at a few points in time, then quit
    static func runSnapshotIfRequested() -> Bool {
        guard let dir = ProcessInfo.processInfo.environment["SF_INTRO_SNAPSHOT"] else { return false }
        let out = URL(fileURLWithPath: dir)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        // With SF_INTRO_HANDOFF=1, also test the hand-off to the onboarding window (use with SF_STATE_DIR)
        let handoff: (() -> NSWindow?)? = ProcessInfo.processInfo.environment["SF_INTRO_HANDOFF"] == nil ? nil
            : { OnboardingController.shared.show(startHidden: true) }
        // SF_INTRO_LANG=en / zh-Hans / ja / zh-Hant: play in the given language
        let language = ProcessInfo.processInfo.environment["SF_INTRO_LANG"].flatMap(AppLanguage.init(rawValue:))
        // SF_INTRO_FROM_SETTINGS=1: open the Settings window first and play from there (reproduces pressing "播放" (Play) in Settings)
        if ProcessInfo.processInfo.environment["SF_INTRO_FROM_SETTINGS"] != nil {
            ManagerWindowController.shared.state.selection = .settings
            ManagerWindowController.shared.show()
        }
        shared.play(language: language, handoff: handoff, completion: { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { NSApp.terminate(nil) } })
        // Assets load in the background; once the overlay appears, capture by animation time
        // SF_INTRO_TIMES=6.5,6.9,…: capture only the given points in time
        let times: [Double] = ProcessInfo.processInfo.environment["SF_INTRO_TIMES"]?
            .split(separator: ",").compactMap { Double($0) }
            ?? [0.4, 1.6, 2.8, 3.6, 4.8, 5.9, 7.0, 7.8, 8.8, 9.8, 10.3, 10.7, 11.6, 12.6, 13.6]
        var index = 0
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { timer in
            guard index < times.count else { timer.invalidate(); return }
            guard let model = shared.model, model.time() >= times[index], let panel = shared.mainPanel else { return }
            DebugSnapshot.capture(panel, to: out.appendingPathComponent(String(format: "intro-%.2f.png", times[index])))
            index += 1
        }
        RunLoop.main.add(timer, forMode: .common)
        return true
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// Borderless panels can't become the main window by default; override so we receive Esc
private final class IntroPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private typealias T = IntroController.T

// MARK: - Timing curves

private enum Curve {
    static func clamp(_ x: Double) -> Double { min(1, max(0, x)) }
    /// Progress 0...1 of t within [start, start + duration]
    static func progress(_ t: Double, _ start: Double, _ duration: Double) -> Double {
        clamp((t - start) / duration)
    }
    static func easeInOut(_ x: Double) -> Double {
        let x = clamp(x)
        return x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
    }
    static func easeOut(_ x: Double) -> Double { 1 - pow(1 - clamp(x), 3) }
    /// Step response of a spring: goes from 0 to 1 after elapsed seconds (may slightly overshoot 1). response is the period; damping < 1 bounces back.
    static func spring(_ elapsed: Double, response: Double, damping: Double) -> Double {
        guard elapsed > 0 else { return 0 }
        let omega = 2 * .pi / response
        if damping >= 1 {
            return 1 - exp(-omega * elapsed) * (1 + omega * elapsed)
        }
        let decay = damping * omega
        let wd = omega * sqrt(1 - damping * damping)
        return 1 - exp(-decay * elapsed) * (cos(wd * elapsed) + decay / wd * sin(wd * elapsed))
    }
    static func lerp(_ a: CGFloat, _ b: CGFloat, _ p: Double) -> CGFloat { a + (b - a) * CGFloat(p) }
    static func lerp(_ a: CGRect, _ b: CGRect, _ p: Double) -> CGRect {
        CGRect(x: lerp(a.minX, b.minX, p), y: lerp(a.minY, b.minY, p),
               width: lerp(a.width, b.width, p), height: lerp(a.height, b.height, p))
    }
}

// MARK: - Main screen stage

/// The 4th illustrated desktop (when the user has 4 or more desktops)
private var extraDesk: IntroDesk {
    IntroDesk(name: L("Study"), hex: WorkspaceTheme.presets[4].hex, symbol: "graduationcap.fill",
              folders: ["Courses", "Papers", "Notes"], wallpaper: IntroDesk.wallpapers[3])
}

private struct IntroStage: View {
    @ObservedObject var model: IntroController.Model
    let onSkip: () -> Void

    private var desks: [IntroDesk] { Array((IntroDesk.all + [extraDesk]).prefix(model.deskCount)) }
    /// The system's current appearance (the whole stage is always dark, but the hand-off card must match the onboarding window)
    private let systemScheme: ColorScheme =
        NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light

    var body: some View {
        GeometryReader { geo in
            TimelineView(.animation) { context in
                let t = model.time(at: context.date)
                let scene = Scene(size: geo.size, deskCount: model.deskCount, current: model.currentDesk,
                                  reduceMotion: model.reduceMotion)
                frame(t: t, scene: scene)
            }
        }
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .contentShape(Rectangle())
        .onTapGesture { onSkip() }
    }

    @ViewBuilder
    private func frame(t: Double, scene: Scene) -> some View {
        let size = scene.size
        let fadeIn = Curve.easeOut(Curve.progress(t, 0, T.zoomOut))
        let fadeAway = 1 - Curve.easeInOut(Curve.progress(t, T.handoff + 0.3, 0.75))
        // Stays underneath once zoomed out: it also fills the gap between two desktops while switching, so the real screen behind never shows through
        let mcBackdrop = Curve.easeInOut(Curve.progress(t, T.zoomOut, 0.5))
        let morphDim = Curve.easeInOut(Curve.progress(t, T.morph, 1.1))
        let camera = scene.camera(t)

        ZStack(alignment: .topLeading) {
            // Base: the blurred wallpaper (visible in Mission Control)
            ZStack {
                wallpaperView(blurred: true)
                Color.black.opacity(0.25)
            }
            .frame(width: size.width, height: size.height)
            .position(x: size.width / 2, y: size.height / 2)
            .opacity(mcBackdrop * fadeAway)

            // World: a row of desktops
            ZStack(alignment: .topLeading) {
                ForEach(0..<scene.deskCount, id: \.self) { i in
                    deskPlane(i, t: t, scene: scene, camera: camera)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .opacity(scene.worldOpacity(t) * fadeAway)

            // "桌面 N" (Desktop N) labels above Mission Control
            ForEach(0..<scene.deskCount, id: \.self) { i in
                let rect = scene.planeRect(i, camera)
                Text(L("Desktop %ld", model.labelStart + i + 1))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .shadow(color: .black.opacity(0.4), radius: 4)
                    .fixedSize()
                    .position(x: rect.midX, y: rect.minY - 18)
                    .opacity(Curve.progress(t, T.drops - 0.6, 0.45) * (1 - Curve.progress(t, T.pushIn, 0.3)))
            }

            // Scene 5: the blurred, darkened wallpaper covers everything
            ZStack {
                wallpaperView(blurred: true)
                Color.black.opacity(0.45)
            }
            .frame(width: size.width, height: size.height)
            .position(x: size.width / 2, y: size.height / 2)
            .opacity(morphDim * fadeAway)

            // Feature 1: reboot. The screen goes dark with a spinner in the middle
            rebootLayer(t: t, size: size)
                .frame(width: size.width, height: size.height)
                .position(x: size.width / 2, y: size.height / 2)
            if t > scene.redropStart, t < T.hotkey + 0.4 {
                restoredBadge(t: t, scene: scene)
            }

            // Feature 2: the ⌥ Space keycaps
            hotkeyCaps(t: t)
                .position(x: size.width / 2, y: size.height * 0.775)

            // One caption line per scene
            caption(t: t)
                .position(x: size.width / 2, y: size.height * 0.885)

            // Scenes 5 and 6: window → icon → onboarding window
            morphLayer(t: t, scene: scene)

            skipHint(t: t)
                .position(x: size.width - 90, y: size.height - 52)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .opacity(fadeIn)
    }

    // MARK: Desktops

    @ViewBuilder
    private func wallpaperView(blurred: Bool, desk: Int? = nil) -> some View {
        let sharp = desk.flatMap { model.deskWallpapers[safe: $0] ?? nil } ?? model.wallpaper
        if let image = blurred ? (model.blurred ?? model.wallpaper) : sharp {
            Image(nsImage: image).resizable().interpolation(.medium)
        } else {
            LinearGradient(colors: IntroDesk.wallpapers[0], startPoint: .topLeading, endPoint: .bottomTrailing)
                .blur(radius: blurred ? 30 : 0)
        }
    }

    @ViewBuilder
    private func deskPlane(_ i: Int, t: Double, scene: Scene, camera: Camera) -> some View {
        let rect = scene.planeRect(i, camera)
        let radius = scene.cornerRadius(camera)
        let desk = desks[i]
        let color = Color(nsColor: NSColor(hex: desk.hex) ?? .systemBlue)
        let drop = scene.dropProgress(i, t)
        let dropStart = scene.effectiveDropStart(i, t)
        let ripple = Curve.progress(t, dropStart + 0.08, 0.8)
        let toggle = i == scene.swipeTarget ? scene.hotkeyVisibility(t) * scene.shutdownVisibility(t) : 1
        let rippling = ripple > 0 && ripple < 1 && !model.reduceMotion
        let w = scene.windowRect(in: rect)

        ZStack(alignment: .topLeading) {
            wallpaperView(blurred: false, desk: i)
                .frame(width: rect.width, height: rect.height)
            // Dropped-in workspace windows (after scene 5 starts, the window on the switched-to desktop is drawn by morphLayer)
            if drop > 0, !(t >= T.morph && i == scene.swipeTarget) {
                IntroWindowView(desk: desk, width: w.width)
                    .frame(width: w.width, height: w.height)
                    .scaleEffect((model.reduceMotion ? 1 : 0.84 + 0.16 * drop) * (model.reduceMotion ? 1 : 0.94 + 0.06 * toggle))
                    .offset(y: model.reduceMotion ? 0 : -(1 - min(1, drop)) * rect.height * 0.08)
                    .opacity(Curve.progress(t, dropStart, 0.18) * toggle)
                    .position(x: w.midX - rect.minX, y: w.midY - rect.minY)
            }
        }
        .frame(width: rect.width, height: rect.height, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        // On drop, the card's edge glows in the same color, spreading out once like a ripple
        .overlay(
            RoundedRectangle(cornerRadius: radius + 6 * ripple, style: .continuous)
                .strokeBorder(color, lineWidth: 3 * (1 - ripple) + 0.5)
                .padding(-14 * ripple)
                .opacity(rippling ? (1 - ripple) * 0.9 : 0)
        )
        .shadow(color: color.opacity(rippling ? 0.55 * (1 - ripple) : 0), radius: 24)
        .shadow(color: .black.opacity(0.35 * scene.mcAmount(camera)), radius: 18, y: 8)
        .position(x: rect.midX, y: rect.midY)
    }

    // MARK: Captions

    /// The caption for each scene: (start, end, text). Only one line shows at a time.
    private var captions: [(Double, Double, String)] {
        [
            (T.zoomOut + 0.7, T.drops + 0.15, L("Your Mac has several desktops")),
            (T.drops + 0.35, T.pushIn + 0.05, L("Every desktop gets its own set of folders")),
            (T.pushIn + 0.4, T.reboot + 0.05, L("Switch desktops, and your work is right there.")),
            (T.reboot + 0.3, T.hotkey + 0.05, L("Even after a restart, bring it up and it's all as you left it")),
            (T.hotkey + 0.25, T.morph + 0.1, L("Press %@ on any desktop to show or hide it", GlobalShortcut.toggle.display)),
        ]
    }

    private func caption(t: Double) -> some View {
        ZStack {
            ForEach(captions.indices, id: \.self) { i in
                let (start, end, text) = captions[i]
                let on = Curve.easeOut(Curve.progress(t, start, 0.45)) * (1 - Curve.easeInOut(Curve.progress(t, end - 0.3, 0.3)))
                if on > 0 {
                    Text(text)
                        .font(.system(size: 26, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                        .fixedSize()
                        .padding(.horizontal, 22)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Color.black.opacity(0.28)))
                        .shadow(color: .black.opacity(0.35), radius: 16, y: 4)
                        .blur(radius: model.reduceMotion ? 0 : 6 * (1 - on))
                        .offset(y: model.reduceMotion ? 0 : 8 * (1 - on))
                        .opacity(on)
                }
            }
        }
    }

    // MARK: Feature demos

    /// Reboot, the Mac way: windows close first → black screen with a thin progress bar → wallpaper goes from blurred to sharp → workspaces come back on their own
    private func rebootLayer(t: Double, size: CGSize) -> some View {
        let r = T.reboot
        let dark = Curve.easeInOut(Curve.progress(t, r + 0.3, 0.35)) * (1 - Curve.easeInOut(Curve.progress(t, r + 1.45, 0.3)))
        let bar = Curve.easeInOut(Curve.progress(t, r + 0.7, 0.65))
        let bootOn = Curve.progress(t, r + 0.55, 0.2) * (1 - Curve.progress(t, r + 1.4, 0.15))
        // As the black screen lifts, the blurred wallpaper is underneath, then it slowly sharpens
        let blur = Curve.progress(t, r + 0.8, 0.01) * (1 - Curve.easeInOut(Curve.progress(t, r + 1.65, 0.45)))
        return ZStack {
            wallpaperView(blurred: true)
                .scaleEffect(model.reduceMotion ? 1 : 1 + 0.03 * blur)
                .opacity(blur)
            Color.black.opacity(dark)
            // Boot screen: just a thin progress bar, like a Mac
            VStack(spacing: 18) {
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.2))
                    Capsule().fill(Color.white.opacity(0.9)).frame(width: max(5, 180 * bar))
                }
                .frame(width: 180, height: 5)
                Text(L("Restarting…"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.5))
            }
            .offset(y: 40)
            .opacity(bootOn)
        }
        .clipped()
        .allowsHitTesting(false)
    }

    /// After the workspaces come back, "已自動還原" (Restored automatically) pops up at the top right of the window
    private func restoredBadge(t: Double, scene: Scene) -> some View {
        let start = scene.redropStart + 0.35
        let on = Curve.progress(t, start, 0.01) * (1 - Curve.easeInOut(Curve.progress(t, T.hotkey - 0.05, 0.3)))
        let pop = model.reduceMotion ? 1 : Curve.spring(t - start, response: 0.4, damping: 0.6)
        let w = scene.windowRect(in: scene.planeRect(scene.swipeTarget, scene.camera(t)))
        return HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 20, weight: .semibold))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, Color(red: 0.2, green: 0.74, blue: 0.4))
            Text(L("Restored automatically"))
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .foregroundStyle(Color(white: 0.15))
        }
        .padding(.leading, 9)
        .padding(.trailing, 14)
        .padding(.vertical, 7)
        .background(Capsule().fill(.white))
        .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
        .fixedSize()
        .scaleEffect(max(0, pop), anchor: .bottomTrailing)
        .opacity(t < start ? 0 : on)
        // Right edge lined up with the window's right edge, whatever the badge's width in each language
        .frame(width: w.width, alignment: .trailing)
        .position(x: w.midX, y: w.minY - 24)
    }

    private func hotkeyCaps(t: Double) -> some View {
        let on = Curve.easeOut(Curve.progress(t, T.hotkey, 0.35)) * (1 - Curve.progress(t, T.morph, 0.3))
        // Pressed twice: hide, then show
        func press(_ at: Double) -> Double {
            let p = Curve.progress(t, at, 0.22)
            return p > 0 && p < 1 ? sin(p * .pi) : 0
        }
        let pressed = max(press(T.hotkey + 0.4), press(T.hotkey + 0.95))
        return HStack(spacing: 12) {
            IntroKeyCap(symbol: "⌥", caption: "option", width: 84, pressed: pressed)
            IntroKeyCap(symbol: "", caption: "space", width: 240, pressed: pressed)
        }
        .opacity(on)
        .scaleEffect(model.reduceMotion ? 1 : 0.94 + 0.06 * on)
    }

    // MARK: Window → icon → onboarding window

    @ViewBuilder
    private func morphLayer(t: Double, scene: Scene) -> some View {
        if t >= T.morph {
            let size = scene.size
            let desk = desks[scene.swipeTarget]
            let deskColor = Color(nsColor: NSColor(hex: desk.hex) ?? .systemBlue)
            let iconSide: CGFloat = min(160, size.height * 0.16)
            let iconRect = CGRect(x: size.width / 2 - iconSide / 2, y: size.height * 0.42 - iconSide / 2,
                                  width: iconSide, height: iconSide)
            let windowRect = scene.windowRect(in: scene.planeRect(scene.swipeTarget, scene.fullCamera(scene.swipeTarget)))
            let m = model.reduceMotion ? 1 : Curve.spring(t - T.morph, response: 1.4, damping: 0.88)
            let morphRect = Curve.lerp(windowRect, iconRect, m)
            let morphRadius = Curve.lerp(windowRect.width * 0.022, iconSide * 0.225, min(1, m))
            let contentFade = 1 - Curve.progress(t, T.morph + 0.1, 0.6)
            let iconOn = Curve.progress(t, T.morph + 0.6, 0.65)
            // Scene 6: the onboarding window grows out of the icon
            let target = model.handoffRect
            let grow = target == nil ? 0
                : (model.reduceMotion ? Curve.progress(t, T.handoff, 0.3)
                   : Curve.spring(t - T.handoff - 0.05, response: 0.85, damping: 0.9))
            let cardRect = Curve.lerp(iconRect, target ?? iconRect, grow)
            let cardRadius = Curve.lerp(iconSide * 0.225, 12, min(1, grow))
            let cardOpacity = target == nil ? 0 : (1 - Curve.progress(t, T.showWindow + 0.05, 0.3))
            let iconAway = target == nil
                ? 1 - Curve.progress(t, T.handoff + 0.25, 0.6)
                : 1 - Curve.progress(t, T.handoff + 0.02, 0.2)
            let wordmark = Curve.easeOut(Curve.progress(t, T.morph + 0.9, 0.8)) * iconAway
            let iconFrame = grow > 0 ? cardRect : morphRect

            ZStack(alignment: .topLeading) {
                // Shrinking window: the frame gradually becomes the icon's rounded square while the content fades out
                if iconOn < 1 {
                    ZStack {
                        RoundedRectangle(cornerRadius: morphRadius, style: .continuous)
                            .fill(Color(nsColor: .windowBackgroundColor))
                        RoundedRectangle(cornerRadius: morphRadius, style: .continuous)
                            .fill(deskColor.opacity(0.35 * (1 - contentFade)))
                        IntroWindowView(desk: desk, width: max(1, morphRect.width))
                            .frame(width: max(1, morphRect.width), height: max(1, morphRect.width * 210 / 330))
                            .opacity(contentFade)
                    }
                    .frame(width: max(1, morphRect.width), height: max(1, morphRect.height))
                    .clipShape(RoundedRectangle(cornerRadius: morphRadius, style: .continuous))
                    .environment(\.colorScheme, systemScheme)
                    .shadow(color: .black.opacity(0.4), radius: 24, y: 10)
                    .position(x: morphRect.midX, y: morphRect.midY)
                    .opacity((1 - iconOn) * iconAway)
                }

                // Onboarding window card: grows from the icon to the onboarding window's position
                if grow > 0 {
                    // Same look as the onboarding window: follows system light/dark, with a hint of the workspace color glowing at the top left
                    RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                        .fill(Color(nsColor: .windowBackgroundColor))
                        .overlay(
                            RadialGradient(colors: [deskColor.opacity(0.35), .clear], center: .topLeading,
                                           startRadius: 0, endRadius: max(1, cardRect.width) * 0.9)
                                .clipShape(RoundedRectangle(cornerRadius: cardRadius, style: .continuous)))
                        .overlay(RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08)))
                        .environment(\.colorScheme, systemScheme)
                        .frame(width: max(1, cardRect.width), height: max(1, cardRect.height))
                        .shadow(color: .black.opacity(0.35), radius: 30, y: 14)
                        .position(x: cardRect.midX, y: cardRect.midY)
                        .opacity(cardOpacity)
                }

                // App icon
                Image(nsImage: OnboardingArt.appIcon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: iconSide * 1.12, height: iconSide * 1.12)
                    .scaleEffect(min(iconFrame.width, iconFrame.height) / iconSide)
                    .shadow(color: .black.opacity(0.45), radius: 26, y: 12)
                    .position(x: iconFrame.midX, y: iconFrame.midY)
                    .opacity(iconOn * iconAway)

                // Wordmark
                VStack(spacing: 8) {
                    Text("Perspace")
                        .font(.system(size: 54, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(L("One workspace for every desktop."))
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.white.opacity(0.72))
                }
                .fixedSize()
                .blur(radius: model.reduceMotion ? 0 : 10 * (1 - wordmark))
                .position(x: size.width / 2, y: iconRect.maxY + 74 + (model.reduceMotion ? 0 : 10 * (1 - wordmark)))
                .opacity(wordmark)
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        }
    }

    // MARK: Skip

    private func skipHint(t: Double) -> some View {
        Button(action: onSkip) {
            HStack(spacing: 8) {
                Text(L("Skip"))
                Text("esc")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.white.opacity(0.4)))
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 14)
            .frame(height: 32)
            .background(Capsule().fill(Color.black.opacity(0.4)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .opacity(Curve.progress(t, 0.7, 0.4) * (1 - Curve.progress(t, T.handoff - 0.2, 0.2)))
    }
}

// MARK: - Camera

/// In world coordinates, each desktop is a plane the size of the screen, laid out in a horizontal row (with a small gap between).
/// Camera = zoom factor + which world point maps to which screen point.
private struct Camera {
    var zoom: CGFloat
    var focus: CGPoint
    var anchor: CGPoint
}

private struct Scene {
    let size: CGSize
    let deskCount: Int
    let current: Int
    let reduceMotion: Bool

    private var gap: CGFloat { size.width * 0.08 }
    /// Zoom in Mission Control: the row of desktops takes 82% of the screen width, at most 30%
    var mcZoom: CGFloat {
        let n = CGFloat(deskCount)
        return min(0.30, size.width * 0.82 / (n * size.width + (n - 1) * gap))
    }
    /// The desktop switched to in scene 4: the one to the right of the current desktop, or the left if there is none
    var swipeTarget: Int { current + 1 < deskCount ? current + 1 : max(0, current - 1) }

    func planeOrigin(_ i: Int) -> CGFloat { CGFloat(i) * (size.width + gap) }

    func fullCamera(_ i: Int) -> Camera {
        Camera(zoom: 1, focus: CGPoint(x: planeOrigin(i) + size.width / 2, y: size.height / 2),
               anchor: CGPoint(x: size.width / 2, y: size.height / 2))
    }

    var mcCamera: Camera {
        let rowWidth = CGFloat(deskCount) * size.width + CGFloat(deskCount - 1) * gap
        return Camera(zoom: mcZoom, focus: CGPoint(x: rowWidth / 2, y: size.height / 2),
                      anchor: CGPoint(x: size.width / 2, y: size.height * 0.46))
    }

    private func mix(_ a: Camera, _ b: Camera, _ p: Double) -> Camera {
        // Interpolate zoom logarithmically so zooming out feels uniform
        let z = CGFloat(exp(Double(Curve.lerp(log(a.zoom), log(b.zoom), p))))
        return Camera(zoom: z,
                      focus: CGPoint(x: Curve.lerp(a.focus.x, b.focus.x, p), y: Curve.lerp(a.focus.y, b.focus.y, p)),
                      anchor: CGPoint(x: Curve.lerp(a.anchor.x, b.anchor.x, p), y: Curve.lerp(a.anchor.y, b.anchor.y, p)))
    }

    func camera(_ t: Double) -> Camera {
        let full = fullCamera(current)
        if reduceMotion {
            // Reduce Motion: don't move the camera; change scenes with crossfades (see worldOpacity)
            if t < T.zoomOut + 0.25 { return full }
            // The cut to full screen is hidden in the darkening of the "reboot"
            if t < T.reboot + 0.85 { return mcCamera }
            return fullCamera(swipeTarget)
        }
        if t < T.zoomOut { return full }
        if t < T.drops {
            return mix(full, mcCamera, Curve.spring(t - T.zoomOut, response: 1.25, damping: 0.95))
        }
        if t < T.pushIn { return mcCamera }
        if t < T.swipe {
            return mix(mcCamera, full, Curve.easeInOut(Curve.progress(t, T.pushIn, 0.85)))
        }
        // Switch to the next desktop: slide horizontally like macOS switching desktops
        return mix(full, fullCamera(swipeTarget), Curve.spring(t - T.swipe, response: 0.8, damping: 1))
    }

    /// Under Reduce Motion, fade the whole world out and in instead of moving the camera
    func worldOpacity(_ t: Double) -> Double {
        guard reduceMotion else { return 1 }
        let cut = T.zoomOut + 0.25
        return 1 - min(Curve.progress(t, cut - 0.2, 0.2), 1 - Curve.progress(t, cut, 0.2))
    }

    func planeRect(_ i: Int, _ c: Camera) -> CGRect {
        CGRect(x: (planeOrigin(i) - c.focus.x) * c.zoom + c.anchor.x,
               y: (0 - c.focus.y) * c.zoom + c.anchor.y,
               width: size.width * c.zoom, height: size.height * c.zoom)
    }

    /// 0 = full screen, 1 = Mission Control
    func mcAmount(_ c: Camera) -> Double {
        Curve.clamp(Double((1 - c.zoom) / (1 - mcZoom)))
    }

    func cornerRadius(_ c: Camera) -> CGFloat { CGFloat(mcAmount(c)) * 12 }

    /// Position of the workspace window within a desktop (same 330:210 ratio as the illustrated window)
    func windowRect(in plane: CGRect) -> CGRect {
        // Size based on the shorter side so portrait and landscape screens look about the same
        let w = min(plane.width * 0.66, plane.height * 0.44 * 330 / 210)
        let h = w * 210 / 330
        return CGRect(x: plane.midX - w / 2, y: plane.minY + plane.height * 0.45 - h / 2, width: w, height: h)
    }

    func dropStart(_ i: Int) -> Double { T.drops + 0.05 + Double(i) * T.dropGap }

    /// When the workspace on the switched-to desktop drops in again after the reboot
    var redropStart: Double { T.reboot + 2.1 }

    /// The time this desktop's workspace window starts dropping in (it drops in once more after the reboot)
    func effectiveDropStart(_ i: Int, _ t: Double) -> Double {
        if i == swipeTarget, t >= T.reboot + 0.7 { return redropStart }
        return dropStart(i)
    }

    func dropProgress(_ i: Int, _ t: Double) -> Double {
        let start = effectiveDropStart(i, t)
        if reduceMotion { return Curve.progress(t, start, 0.3) }
        return Curve.spring(t - start, response: 0.6, damping: 0.7)
    }

    /// Windows close before the reboot: 1 = shown, 0 = closed (dropProgress takes over when they drop in again after the reboot)
    func shutdownVisibility(_ t: Double) -> Double {
        guard t < T.reboot + 0.7 else { return 1 }
        return 1 - Curve.easeInOut(Curve.progress(t, T.reboot, 0.4))
    }

    /// Window hides and reappears on ⌥ Space: 0 = hidden, 1 = shown
    func hotkeyVisibility(_ t: Double) -> Double {
        let hide = Curve.easeInOut(Curve.progress(t, T.hotkey + 0.45, 0.22))
        let show = reduceMotion ? Curve.progress(t, T.hotkey + 1.0, 0.22)
            : min(1, Curve.spring(t - (T.hotkey + 1.0), response: 0.45, damping: 0.75))
        return 1 - hide + hide * show
    }
}

// MARK: - Other screens

/// Other screens: their own wallpaper fades in, then becomes blurred and darkened, and finally everything fades out together
private struct SecondaryStage: View {
    @ObservedObject var model: IntroController.Model
    let wallpaper: NSImage?
    let blurred: NSImage?

    var body: some View {
        GeometryReader { geo in
            TimelineView(.animation) { context in
                let t = model.time(at: context.date)
                let blurAmount = Curve.easeInOut(Curve.progress(t, T.zoomOut, 0.8))
                ZStack {
                    image(wallpaper)
                    image(blurred ?? wallpaper).opacity(blurAmount)
                    Color.black.opacity(0.35 * blurAmount)
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .opacity(Curve.easeOut(Curve.progress(t, 0, T.zoomOut))
                         * (1 - Curve.easeInOut(Curve.progress(t, T.handoff + 0.3, 0.75))))
            }
        }
        .ignoresSafeArea()
    }

    @ViewBuilder
    private func image(_ image: NSImage?) -> some View {
        if let image {
            Image(nsImage: image).resizable()
        } else {
            LinearGradient(colors: IntroDesk.wallpapers[4], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}

// MARK: - Workspace window (same as the illustration in onboarding, scaled proportionally with width)

private struct IntroWindowView: View {
    let desk: IntroDesk
    let width: CGFloat

    /// Follows system light/dark, just like the real windows the user sees
    private let scheme: ColorScheme =
        NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light

    var body: some View {
        MiniWorkspaceWindow(name: desk.name, hex: desk.hex, symbol: desk.symbol, folders: desk.folders,
                            scale: width / 330)
            .frame(width: width, height: width * 210 / 330)
            .environment(\.colorScheme, scheme)
    }
}

/// Keycap in the intro animation: sinks a little and lights up when pressed
private struct IntroKeyCap: View {
    let symbol: String
    let caption: String
    let width: CGFloat
    let pressed: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(symbol).font(.system(size: 26, weight: .regular, design: .rounded))
            Spacer(minLength: 0)
            Text(caption).font(.system(size: 13, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.65))
        }
        .foregroundStyle(.white)
        .padding(12)
        .frame(width: width, height: 76, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white.opacity(0.14 + 0.16 * pressed))
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.black.opacity(0.35)))
                .shadow(color: .black.opacity(0.4), radius: CGFloat(1 - pressed) * 3, y: CGFloat(1 - pressed) * 4))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.3 + 0.4 * pressed), lineWidth: 1))
        .offset(y: CGFloat(pressed) * 3)
    }
}
