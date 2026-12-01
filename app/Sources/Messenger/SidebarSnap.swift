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
        let cls: AnyClass = object_getClass(controller)!
        let sel = #selector(NSSplitViewDelegate.splitView(_:constrainSplitPosition:ofSubviewAt:))
        typealias Fn = @convention(c) (AnyObject, Selector, NSSplitView, CGFloat, Int) -> CGFloat
        let original = class_getInstanceMethod(cls, sel)
        let originalImp = original.map { unsafeBitCast(method_getImplementation($0), to: Fn.self) }
        let block: @convention(block) (AnyObject, NSSplitView, CGFloat, Int) -> CGFloat = { this, sv, pos, index in
            let p = originalImp?(this, sel, sv, pos, index) ?? pos
            guard index == 0 else { return p }
            return MainActor.assumeIsolated {
                // never snap wider than the chat's minimum width allows; fall back to just avatars
                let limit = sv.bounds.width - sv.dividerThickness - ConversationView.minChatWidth
                let s = snap(p)
                return s <= limit ? s : compactWidth
            }
        }
        let imp = imp_implementationWithBlock(block)
        if let original, let types = method_getTypeEncoding(original) {
            class_replaceMethod(cls, sel, imp, types)
        } else {
            class_replaceMethod(cls, sel, imp, "d@:@dq")
        }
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
