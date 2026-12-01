import SwiftUI
import AppKit
import ObjectiveC

/// macOS 26+ "Liquid Glass" looks, with plain fallbacks for older systems.
extension View {
    /// a round glass button, like the toolbar buttons in system apps
    @ViewBuilder func glassIconButton() -> some View {
        if #available(macOS 26, *) {
            self.buttonStyle(.glass).buttonBorderShape(.circle)
        } else {
            self.buttonStyle(.borderless)
        }
    }

    @ViewBuilder func glassBackground<S: Shape>(in shape: S, tint: Color? = nil) -> some View {
        if #available(macOS 26, *) {
            self.glassEffect(tint.map { Glass.regular.tint($0) } ?? .regular, in: shape)
        } else {
            self.background(shape.fill(.regularMaterial))
        }
    }
}

/// Scroll bars always float over the content and fade out (like on a trackpad), even when the
/// system setting asks for always-visible scroll bars with a track behind them.
enum OverlayScrollers {
    static func install() {
        let sel = #selector(getter: NSScroller.preferredScrollerStyle)
        guard let method = class_getClassMethod(NSScroller.self, sel) else { return }
        let overlay: @convention(block) (AnyObject) -> Int = { _ in NSScroller.Style.overlay.rawValue }
        method_setImplementation(method, imp_implementationWithBlock(overlay))
    }
}

/// A bare icon button: no background, dimmed while hovered.
struct PlainIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverDim(pressed: configuration.isPressed) { configuration.label }
    }

    private struct HoverDim<Label: View>: View {
        let pressed: Bool
        @ViewBuilder let label: () -> Label
        @State private var hovered = false
        var body: some View {
            label()
                .opacity(hovered ? 0.75 : 1)
                // no extra dimming while pressed: that change, landing in the same update as an animated
                // layout change (the info panel), made the pressed icon jump instead of sliding with the rest
                .onHover { hovered = $0 }
                .animation(.easeOut(duration: 0.12), value: hovered)
        }
    }
}
