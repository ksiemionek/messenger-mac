import SwiftUI
import AppKit

extension View {
    /// Like `.popover`, but in a borderless window with no system chrome, so the content draws its own
    /// shape (the reaction bar is a rounded glass pill). Shown above the view, or below if there's no room;
    /// closes on a click elsewhere or Esc.
    func floatingPanel<Content: View>(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Content) -> some View {
        background(FloatingPanelAnchor(isPresented: isPresented, content: content))
    }
}

private struct FloatingPanelAnchor<Content: View>: NSViewRepresentable {
    @Binding var isPresented: Bool
    let content: () -> Content

    func makeCoordinator() -> FloatingPanelController { FloatingPanelController() }
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let controller = context.coordinator
        controller.onClose = { isPresented = false }
        if isPresented {
            controller.show(from: view, content: AnyView(content()))
        } else {
            controller.close()
        }
    }

    static func dismantleNSView(_ view: NSView, coordinator: FloatingPanelController) {
        coordinator.close()
    }
}

@MainActor final class FloatingPanelController {
    var onClose: () -> Void = {}
    private var panel: NSPanel?
    private var host: SizingHostingView?
    private weak var anchor: NSView?
    private var monitors: [Any] = []
    private var resignObserver: NSObjectProtocol?
    private let gap: CGFloat = 6

    func show(from anchor: NSView, content: AnyView) {
        if let host {
            host.rootView = content
            return
        }
        guard let parent = anchor.window else { return }
        self.anchor = anchor
        let host = SizingHostingView(rootView: content)
        host.onResize = { [weak self] in self?.place() }
        let panel = KeyablePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.contentView = host
        // follow the app's Appearance setting (set on the window), not the system's
        panel.appearance = parent.effectiveAppearance
        self.host = host
        self.panel = panel
        place()
        // fades in while the content does its own entrance (the reaction bar's emoji pop in)
        panel.alphaValue = 0
        parent.addChildWindow(panel, ordered: .above)
        panel.makeKey()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            panel.animator().alphaValue = 1
        }

        // a click anywhere else closes it; a click on the anchor (the button that opened it) is left
        // to the button, which toggles it closed itself
        let click = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self, let panel = self.panel, event.window !== panel else { return event }
            if let anchor = self.anchor, event.window === anchor.window,
               anchor.bounds.contains(anchor.convert(event.locationInWindow, from: nil)) {
                return event
            }
            self.dismiss()
            return event
        }
        let esc = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event }   // Esc
            self?.dismiss()
            return nil
        }
        monitors = [click, esc].compactMap { $0 }
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: parent, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // focus moved to another app (not to our own panel)
                if NSApp.keyWindow == nil || (NSApp.keyWindow !== self?.panel && NSApp.keyWindow !== parent) { self?.dismiss() }
            }
        }
    }

    func close() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        if let panel {
            // a quick fade out; the panel is detached first so a new one can open straight away
            panel.parent?.removeChildWindow(panel)
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.1
                panel.animator().alphaValue = 0
            }, completionHandler: { panel.orderOut(nil) })
        }
        panel = nil
        host = nil
    }

    private func dismiss() {
        close()
        onClose()
    }

    /// Above the anchor, centred on it, growing upwards; flipped below when there's no room, and kept on screen.
    private func place() {
        guard let panel, let host, let anchor, let window = anchor.window else { return }
        let size = host.fittingSize
        let a = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? .infinite
        var origin = NSPoint(x: a.midX - size.width / 2, y: a.maxY + gap)
        if origin.y + size.height > screen.maxY { origin.y = a.minY - gap - size.height }
        origin.x = min(max(origin.x, screen.minX + 8), screen.maxX - size.width - 8)
        origin.y = max(origin.y, screen.minY + 8)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.invalidateShadow()
    }
}

private final class KeyablePanel: NSPanel {
    // so the emoji search field can take typing
    override var canBecomeKey: Bool { true }
}

/// Hosting view that reports when its SwiftUI content wants a different size.
private final class SizingHostingView: NSHostingView<AnyView> {
    var onResize: () -> Void = {}
    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        DispatchQueue.main.async { [weak self] in self?.onResize() }
    }
}
