import AppKit
import ObjectiveC

/// Makes the chat list snap between two states while its divider is dragged: the full list
/// (at least `fullWidth` wide) or just avatars (`compactWidth`), with nothing in between.
/// SwiftUI's NavigationSplitView has no API for this, so its split view controller's
/// `splitView(_:constrainSplitPosition:ofSubviewAt:)` is overridden at runtime.
@MainActor enum SidebarSnap {
    /// the window buttons span 18–78 pt, so this leaves the same 18 pt on both sides of them
    static let compactWidth: CGFloat = 96
    static let fullWidth: CGFloat = 280
    private static var installed = false

    static func snap(_ position: CGFloat) -> CGFloat {
        if position < (compactWidth + fullWidth) / 2 { return compactWidth }
        return max(position, fullWidth)
    }

    /// Call once the window is up; retries for a moment until the split view exists.
    static func install(attempt: Int = 0) {
        guard !installed else { return }
        guard let splitView = NSApp.windows.lazy.compactMap({ $0.contentView.flatMap(findSplit) }).first,
              let controller = splitView.delegate as? NSSplitViewController else {
            if attempt < 20 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { install(attempt: attempt + 1) }
            }
            return
        }
        installed = true
        SidebarGlass.install(splitView)
        // whatever else moves the divider (SwiftUI restoring the width it noted mid-slide, quick drags
        // back and forth) must not leave the list stuck between the two widths
        NotificationCenter.default.addObserver(forName: NSSplitView.didResizeSubviewsNotification, object: splitView, queue: .main) { [weak splitView] _ in
            MainActor.assumeIsolated { if let splitView { settle(splitView) } }
        }
        let cls: AnyClass = object_getClass(controller)!
        let sel = #selector(NSSplitViewDelegate.splitView(_:constrainSplitPosition:ofSubviewAt:))
        typealias Fn = @convention(c) (AnyObject, Selector, NSSplitView, CGFloat, Int) -> CGFloat
        let original = class_getInstanceMethod(cls, sel)
        let originalImp = original.map { unsafeBitCast(method_getImplementation($0), to: Fn.self) }
        let block: @convention(block) (AnyObject, NSSplitView, CGFloat, Int) -> CGFloat = { this, sv, pos, index in
            let p = originalImp?(this, sel, sv, pos, index) ?? pos
            guard index == 0 else { return p }
            return MainActor.assumeIsolated {
                // our own steps of a slide pass straight through
                if stepping { return p }
                // never snap wider than the chat's minimum width allows; fall back to just avatars
                let limit = sv.bounds.width - sv.dividerThickness - ConversationView.minChatWidth
                let s = snap(p)
                return glide(sv, to: s <= limit ? s : compactWidth)
            }
        }
        let imp = imp_implementationWithBlock(block)
        if let original, let types = method_getTypeEncoding(original) {
            class_replaceMethod(cls, sel, imp, types)
        } else {
            class_replaceMethod(cls, sel, imp, "d@:@dq")
        }
    }

    // MARK: animated snap

    /// whether the last position handed out was the avatars-only one
    private static var lastCompact: Bool?
    private static var glideFrom: CGFloat = 0
    private static var glideTo: CGFloat = 0
    private static var glideStart: CFTimeInterval = 0
    private static var glideTimer: Timer?
    private static var stepping = false
    private static let glideDuration: CFTimeInterval = 0.26

    /// Instead of jumping when the drag crosses between the full list and avatars only, the divider
    /// slides there; while it does, the split view is held at the slide's current position.
    private static func glide(_ sv: NSSplitView, to target: CGFloat) -> CGFloat {
        let compact = target == compactWidth
        defer { lastCompact = compact }
        let current = sv.arrangedSubviews.first?.frame.width ?? target
        let last = lastCompact ?? (current <= compactWidth + 1)
        if last != compact {
            glideFrom = glideTimer == nil ? current : glidePosition()
            glideTo = target
            glideStart = CACurrentMediaTime()
            if glideTimer == nil {
                let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak sv] _ in
                    MainActor.assumeIsolated { step(sv) }
                }
                // keeps firing while the mouse is held down on the divider (event-tracking run loop mode)
                RunLoop.main.add(timer, forMode: .common)
                glideTimer = timer
            }
        }
        if glideTimer != nil {
            // the far end of the slide follows the mouse once it's past the full width
            if !compact { glideTo = target }
            return glidePosition()
        }
        return target
    }

    private static func glidePosition() -> CGFloat {
        let t = min(1, (CACurrentMediaTime() - glideStart) / glideDuration)
        let eased = 1 - pow(1 - t, 3)   // ease-out cubic
        return glideFrom + (glideTo - glideFrom) * eased
    }

    private static func step(_ sv: NSSplitView?) {
        guard let sv else { glideTimer?.invalidate(); glideTimer = nil; return }
        let done = CACurrentMediaTime() - glideStart >= glideDuration
        stepping = true
        sv.setPosition(done ? glideTo : glidePosition(), ofDividerAt: 0)
        stepping = false
        if done {
            glideTimer?.invalidate()
            glideTimer = nil
            settle(sv)
        }
    }

    /// A list left between the avatars-only and the full width — the mouse let go mid-slide and the
    /// split view (or SwiftUI) kept that position, so the avatars sat off-centre in a too-wide strip —
    /// is taken on to the nearer of the two, once nothing is moving it any more.
    private static func settle(_ sv: NSSplitView) {
        guard glideTimer == nil, !stepping, let w = sv.arrangedSubviews.first?.frame.width,
              w > compactWidth + 0.5, w < fullWidth - 0.5 else { return }
        // still being dragged: look again once the mouse is up
        if NSEvent.pressedMouseButtons != 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak sv] in if let sv { settle(sv) } }
            return
        }
        let limit = sv.bounds.width - sv.dividerThickness - ConversationView.minChatWidth
        let s = snap(w)
        let target = s <= limit ? s : compactWidth
        lastCompact = target == compactWidth
        stepping = true
        sv.setPosition(target, ofDividerAt: 0)
        stepping = false
    }

    private static func findSplit(_ view: NSView) -> NSSplitView? {
        if let sv = view as? NSSplitView, sv.delegate is NSSplitViewController { return sv }
        for sub in view.subviews { if let found = findSplit(sub) { return found } }
        return nil
    }
}

/// The chat list as a classic vibrant sidebar (like the Claude app's): the desktop shows through,
/// blurred and darkened. The system's Liquid Glass sidebar can't do that: it samples only the window,
/// so over a behind-window blur it turns flat grey. Its content is moved out above the blur and the
/// glass hidden.
@MainActor enum SidebarGlass {
    private static let blurTag = 0x5EB1A
    private static let dimTag = 0x5EB1B

    static func install(_ splitView: NSSplitView) {
        apply(splitView)
        // SwiftUI may rebuild the sidebar when the window changes; put the look back
        for name in [NSWindow.didResizeNotification, NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification] {
            NotificationCenter.default.addObserver(forName: name, object: splitView.window, queue: .main) { [weak splitView] _ in
                MainActor.assumeIsolated { if let splitView { apply(splitView) } }
            }
        }
    }

    static func apply(_ splitView: NSSplitView) {
        guard #available(macOS 26, *), let sidebar = splitView.arrangedSubviews.first,
              let glass = find(sidebar), let wrap = glass.superview else { return }
        if wrap.viewWithTag(blurTag) == nil {
            let blur = TaggedEffectView()
            blur.tagValue = blurTag
            blur.material = .sidebar
            blur.blendingMode = .behindWindow
            blur.state = .active
            blur.frame = wrap.bounds
            blur.autoresizingMask = [.width, .height]
            wrap.addSubview(blur, positioned: .below, relativeTo: glass)
            let dim = DimView(frame: wrap.bounds)
            dim.tagValue = dimTag
            dim.autoresizingMask = [.width, .height]
            wrap.addSubview(dim, positioned: .above, relativeTo: blur)
        }
        // the list itself: out of the glass's content holder, on top of the blur
        if let holder = glass.subviews.first(where: { String(describing: type(of: $0)).contains("ContentHolder") }) {
            for view in holder.subviews {
                let frame = holder.convert(view.frame, to: wrap)
                view.removeFromSuperview()
                view.translatesAutoresizingMaskIntoConstraints = true
                view.frame = frame
                view.autoresizingMask = [.width, .height]
                wrap.addSubview(view, positioned: .above, relativeTo: glass)
            }
        }
        glass.isHidden = true
    }

    @available(macOS 26, *)
    private static func find(_ view: NSView) -> NSGlassEffectView? {
        if let g = view as? NSGlassEffectView { return g }
        for sub in view.subviews { if let g = find(sub) { return g } }
        return nil
    }
}

private final class TaggedEffectView: NSVisualEffectView {
    var tagValue = 0
    override var tag: Int { tagValue }
}

/// Darkens the blur a little in dark mode, like the Claude app's sidebar.
private final class DimView: NSView {
    var tagValue = 0
    override var tag: Int { tagValue }
    override var wantsUpdateLayer: Bool { true }
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func updateLayer() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.backgroundColor = NSColor(white: 0, alpha: dark ? 0.3 : 0).cgColor
    }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}
