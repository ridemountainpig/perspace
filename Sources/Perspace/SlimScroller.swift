import AppKit

/// Vertical scroller for the file area.
/// Overlay style (trackpad, the default): exactly the system scroller.
/// Legacy style ("Show scroll bars: Always", or a mouse connected): the system draws a grey track with a divider line,
/// which reads as a heavy bar between the files and the preview pane. Here it is a narrower gutter with no track,
/// just a slim rounded thumb that widens and darkens while the pointer is over it or dragging it.
final class SlimScroller: NSScroller {
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    private var dragging = false
    private var trackingArea: NSTrackingArea?

    override class var isCompatibleWithOverlayScrollers: Bool { true }

    override class func scrollerWidth(for controlSize: NSControl.ControlSize, scrollerStyle: NSScroller.Style) -> CGFloat {
        scrollerStyle == .legacy ? 11 : super.scrollerWidth(for: controlSize, scrollerStyle: scrollerStyle)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard scrollerStyle == .legacy else { return super.draw(dirtyRect) }
        drawKnob()
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {
        if scrollerStyle != .legacy { super.drawKnobSlot(in: slotRect, highlight: flag) }
    }

    override func drawKnob() {
        guard scrollerStyle == .legacy else { return super.drawKnob() }
        let knob = rect(for: .knob)
        guard knob.height > 0, knobProportion < 1 else { return }
        let active = hovering || dragging
        let width: CGFloat = active ? 7 : 5
        let thumb = NSRect(x: bounds.midX - width / 2, y: knob.minY + 3, width: width, height: max(knob.height - 6, width * 2))
        NSColor.labelColor.withAlphaComponent(active ? 0.42 : 0.24).setFill()
        NSBezierPath(roundedRect: thumb, xRadius: width / 2, yRadius: width / 2).fill()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; super.mouseEntered(with: event) }
    override func mouseExited(with event: NSEvent) { hovering = false; super.mouseExited(with: event) }

    override func mouseDown(with event: NSEvent) {
        dragging = true
        needsDisplay = true
        super.mouseDown(with: event) // tracks the drag until mouse up
        dragging = false
        hovering = bounds.contains(convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil))
        needsDisplay = true
    }
}
