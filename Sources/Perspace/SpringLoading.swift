import AppKit

/// Spring-loaded folders, as in Finder: while files are being dragged, resting on a subfolder opens it and resting on a sidebar
/// folder switches to it. Dropping stays there; ending the drag anywhere else puts every pane back where it was.
/// One per window. It costs nothing while no files are being dragged.
final class SpringLoader {
    enum Target: Equatable {
        case folder(BrowserModel.Pane, String)
        case tab(UUID)
    }

    /// How long to rest on a folder before it opens; nil when spring-loading is turned off in System Settings
    private let delay: () -> TimeInterval?
    private let isMouseDown: () -> Bool
    /// How long after the mouse button is released to wait for the drop before going back
    private let dropGrace: TimeInterval

    private var target: Target?
    private var pending: DispatchWorkItem?
    private var lastPoint = NSPoint.zero
    /// Where the last folder sprang open. The cursor has to move from there before the next one can: whatever the new folder
    /// happens to show under a resting cursor must not open by itself.
    private var springPoint: NSPoint?
    /// Panes that sprang open during this drag
    private var sprung: [BrowserModel] = []
    private var dragWatch: Timer?
    private var releasedAt: Date?

    init(delay: @escaping () -> TimeInterval? = SpringLoader.systemDelay,
         isMouseDown: @escaping () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 },
         dropGrace: TimeInterval = 0.5) {
        self.delay = delay
        self.isMouseDown = isMouseDown
        self.dropGrace = dropGrace
    }

    deinit { dragWatch?.invalidate() }

    /// Follows the system's spring-loading setting (Accessibility › Pointer Control), or one second if it was never set
    static func systemDelay() -> TimeInterval? {
        let defaults = UserDefaults.standard
        if let enabled = defaults.object(forKey: "com.apple.springing.enabled") as? NSNumber, !enabled.boolValue { return nil }
        guard let delay = defaults.object(forKey: "com.apple.springing.delay") as? NSNumber else { return 1 }
        return max(0.2, delay.doubleValue)
    }

    /// Called on every drag update with what the cursor is over (nil: nothing that opens). point: window coordinates.
    func hover(_ new: Target?, at point: NSPoint, open: @escaping () -> Void = {}) {
        if releasedAt != nil, isMouseDown() { finish() } // A new drag, right after one that ended elsewhere
        lastPoint = point
        if let from = springPoint {
            guard hypot(point.x - from.x, point.y - from.y) > 6 else { return }
            springPoint = nil
        }
        guard new != target else { return }
        stopHovering()
        guard let new, let delay = delay() else { return }
        target = new
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pending = nil
            guard self.isMouseDown() else { return }
            self.springPoint = self.lastPoint
            self.watchForDragEnd()
            open()
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// The drag left the view it was over
    func stopHovering() {
        pending?.cancel()
        pending = nil
        target = nil
    }

    func open(_ url: URL, in model: BrowserModel) {
        remember(model)
        model.springOpen(url)
    }

    func select(_ tabID: UUID, in model: BrowserModel) {
        remember(model)
        model.springSelect(tabID)
    }

    /// Files were dropped in this pane: it stays where it is now, any other pane goes back
    func dropped(in model: BrowserModel) {
        if sprung.contains(where: { $0 === model }) {
            sprung.removeAll { $0 === model }
            model.keepSpring()
        }
        finish()
    }

    private func remember(_ model: BrowserModel) {
        if !sprung.contains(where: { $0 === model }) { sprung.append(model) }
    }

    /// A drag that ends outside the file area (another app, the sidebar, Esc) isn't reported to the views it passed through,
    /// so once something sprang open, watch for the mouse button to be released
    private func watchForDragEnd() {
        guard dragWatch == nil else { return }
        releasedAt = nil
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self else { return }
            if let releasedAt = self.releasedAt {
                if Date().timeIntervalSince(releasedAt) >= self.dropGrace { self.finish() }
            } else if !self.isMouseDown() {
                self.releasedAt = Date()
            }
        }
        dragWatch = timer
        RunLoop.main.add(timer, forMode: .common) // Dragging runs the event-tracking mode
    }

    private func finish() {
        stopHovering()
        springPoint = nil
        dragWatch?.invalidate()
        dragWatch = nil
        releasedAt = nil
        let back = sprung
        sprung = []
        back.forEach { $0.revertSpring() }
    }
}
