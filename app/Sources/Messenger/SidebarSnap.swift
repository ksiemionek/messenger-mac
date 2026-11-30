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
