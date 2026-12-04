import AppKit
import SwiftUI

extension View {
    /// No scroll bar on the scroll view this sits in, whatever the system's "show scroll bars" setting says:
    /// lists scroll by wheel and trackpad. SwiftUI turns the system bar back on (taking its width off the
    /// content), so the bar is swapped for one that draws nothing, floats over the content, takes no clicks.
    func noScrollBar() -> some View {
        background(NoScrollBarInstaller())
    }
}

private struct NoScrollBarInstaller: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.install() }

    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // the scroll view is wired up only after this pass
            DispatchQueue.main.async { [weak self] in self?.install() }
        }
        func install() {
            guard let scroll = enclosingScrollView else { return }
            if !(scroll.verticalScroller is InvisibleScroller) {
                let s = InvisibleScroller()
                s.scrollerStyle = .overlay
                scroll.verticalScroller = s
            }
            if !(scroll.horizontalScroller is InvisibleScroller) {
                let s = InvisibleScroller()
                s.scrollerStyle = .overlay
                scroll.horizontalScroller = s
            }
            if scroll.scrollerStyle != .overlay { scroll.scrollerStyle = .overlay }
            scroll.tile()
        }
    }
}

final class InvisibleScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }
    override init(frame: NSRect) { super.init(frame: frame); alphaValue = 0 }
    required init?(coder: NSCoder) { fatalError() }

    override var alphaValue: CGFloat { get { 0 } set { super.alphaValue = 0 } }
    override func draw(_ dirtyRect: NSRect) {}
    override func drawKnob() {}
    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(NSSize(width: 0, height: 0)) }

    // The scroll view keeps falling back to the legacy style when "always show scroll bars" is on, which
    // takes the bar's width off the content; an overlay one floats above it.
    override var scrollerStyle: NSScroller.Style {
        get { .overlay }
        set { super.scrollerStyle = .overlay }
    }
    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        keepOverlay()
    }
    override func setFrameOrigin(_ p: NSPoint) { super.setFrameOrigin(p); keepOverlay() }
    private func keepOverlay() {
        guard let scroll = superview as? NSScrollView, scroll.scrollerStyle != .overlay else { return }
        DispatchQueue.main.async { scroll.scrollerStyle = .overlay }
    }
}
