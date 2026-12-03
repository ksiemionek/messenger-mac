import SwiftUI
import AppKit

extension View {
    /// Swaps the scroll view's system scroll bar for a thin one centred in the content's trailing margin
    /// (`lane` points wide), so it never covers the content and doesn't grow a track when hovered.
    /// Apply to the scroll view's content.
    func thinScrollBar(lane: CGFloat) -> some View {
        background(ThinScrollerInstaller(lane: lane))
    }
}

private struct ThinScrollerInstaller: NSViewRepresentable {
    let lane: CGFloat

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {
        view.lane = lane
        view.install()
    }

    final class Probe: NSView {
        var lane: CGFloat = 18
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // the scroll view is wired up only after this pass
            DispatchQueue.main.async { [weak self] in self?.install() }
        }
        func install() {
            guard let scroll = enclosingScrollView else { return }
            if let thin = scroll.verticalScroller as? ThinScroller {
                if thin.lane != lane { thin.lane = lane; scroll.tile() }
                return
            }
            let thin = ThinScroller()
            thin.lane = lane
            // a new scroller starts in the legacy style, which takes its width off the content
            thin.scrollerStyle = .overlay
            scroll.verticalScroller = thin
            scroll.scrollerStyle = .overlay
            scroll.tile()
            thin.watch(scroll)
        }
    }
}

/// A scroller whose knob is a layer of its own, centred in the lane: the system draws the knob into a
/// small layer at its usual spot, which would clip a knob drawn anywhere else. It fades itself too, since
/// the system's overlay fade belongs to that knob. Shows while scrolling or with the pointer over it.
final class ThinScroller: NSScroller {
    var lane: CGFloat = 18
    private let knob = CALayer()
    private var hovering = false { didSet { if hovering != oldValue { placeKnob() } } }
    private var hideWork: DispatchWorkItem?
    private var observer: NSObjectProtocol?

    override class var isCompatibleWithOverlayScrollers: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        setAlpha(0)
    }

    /// Only this class shows and hides itself: AppKit also flashes an overlay scroller whenever the
    /// content changes size (a clicked message unfolding, say), which brought the bar up for no reason.
    private var ownAlpha = false
    override var alphaValue: CGFloat {
        get { super.alphaValue }
        set { if ownAlpha { super.alphaValue = newValue } }
    }
    private func setAlpha(_ a: CGFloat, duration: TimeInterval = 0) {
        ownAlpha = true
        defer { ownAlpha = false }
        if duration > 0 {
            NSAnimationContext.runAnimationGroup { $0.duration = duration; animator().alphaValue = a }
        } else {
            alphaValue = a
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor) }
    }

    /// until when a scroll counts as the user's own (the wheel or trackpad, momentum included)
    private var userScrollUntil = Date.distantPast
    private var wheelMonitor: Any?

    func watch(_ scroll: NSScrollView) {
        let clip = scroll.contentView
        clip.postsBoundsChangedNotifications = true
        observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scrolled() }
        }
        // Shows only for the user's own scrolling: the list jumping to a message just sent (or to a search
        // hit) is the app's doing, and a bar flashing up and sliding along with it looked out of place.
        wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self, weak scroll] e in
            if let self, let scroll, e.window === scroll.window,
               scroll.bounds.contains(scroll.convert(e.locationInWindow, from: nil)) {
                self.userScrollUntil = Date().addingTimeInterval(0.3)
            }
            return e
        }
    }

    private var tracking = false

    private func scrolled() {
        if tracking || hovering || Date() < userScrollUntil { reveal() } else { placeKnob() }
    }

    // the scroll view tiles its scroller narrower and a few points in from the edge; span the whole lane
    override func setFrameOrigin(_ p: NSPoint) {
        super.setFrameOrigin(NSPoint(x: superview.map { $0.bounds.maxX - lane } ?? p.x, y: p.y))
    }
    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(NSSize(width: lane, height: s.height))
        keepOverlay()
        placeKnob()
    }

    // The scroll view keeps falling back to the legacy style, which takes the scroller's width off the
    // content (the list rows would end short of the search field); an overlay scroller floats above it.
    override var scrollerStyle: NSScroller.Style {
        get { .overlay }
        set { super.scrollerStyle = .overlay }
    }
    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        keepOverlay()
    }
    private func keepOverlay() {
        guard let scroll = superview as? NSScrollView, scroll.scrollerStyle != .overlay else { return }
        DispatchQueue.main.async { scroll.scrollerStyle = .overlay }
    }

    override var doubleValue: Double { didSet { placeKnob() } }
    override var knobProportion: CGFloat { didSet { placeKnob() } }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); placeKnob() }

    private func placeKnob() {
        guard let host = layer else { return }
        if knob.superlayer !== host { host.addSublayer(knob) }
        let r = rect(for: .knob)
        let w: CGFloat = hovering ? 6 : 4
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        knob.isHidden = r.height <= 0 || knobProportion >= 1
        knob.frame = NSRect(x: bounds.midX - w / 2, y: r.minY + 3, width: w, height: max(r.height - 6, w))
        knob.cornerRadius = w / 2
        effectiveAppearance.performAsCurrentDrawingAppearance {
            knob.backgroundColor = NSColor.labelColor.withAlphaComponent(hovering ? 0.5 : 0.32).cgColor
        }
        CATransaction.commit()
    }

    private func reveal() {
        placeKnob()
        hideWork?.cancel()
        if alphaValue < 1 {
            setAlpha(1, duration: 0.12)
        }
        guard !hovering else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.hovering else { return }
            self.setAlpha(0, duration: 0.3)
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        // only when there's something to scroll
        guard knobProportion < 1, isEnabled else { return }
        hovering = true
        reveal()
    }
    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hovering = false
        reveal()
    }

    // An overlay scroller takes clicks only while the system thinks it's showing (a moment after a wheel
    // scroll); this one shows and hides itself, so until the list had been wheel-scrolled – e.g. right
    // after opening, at the top – presses went through to the list. The lane is ours whenever there's
    // something to scroll.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard knobProportion < 1, isEnabled, !isHidden else { return super.hitTest(point) }
        return frame.contains(point) ? self : super.hitTest(point)
    }

    // The system hit-tests its own knob, a narrow strip at the lane's edge, while the knob shows in the
    // middle of the lane: move a press onto the system's strip at the same height, so anywhere across the
    // lane grabs the knob (or pages, above or below it) and the system's own tracking scrolls the list.
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let k = rect(for: .knob)
        guard k.width > 0, let moved = NSEvent.mouseEvent(
            with: event.type, location: convert(NSPoint(x: k.midX, y: p.y), to: nil), modifierFlags: event.modifierFlags,
            timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
            eventNumber: event.eventNumber, clickCount: event.clickCount, pressure: event.pressure)
        else { return super.mouseDown(with: event) }
        // dragging the knob shows it the whole way (the system's tracking loop returns on release)
        tracking = true
        defer { tracking = false; reveal() }
        super.mouseDown(with: moved)
    }

    // the system's knob and track stay undrawn; the knob layer above stands in for them
    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}
    override func drawKnob() { placeKnob() }
}
