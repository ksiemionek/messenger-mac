import AppKit
import SwiftUI

/// A message's words. Dragging over them selects (⌘C copies), a click on a link opens it, and any other
/// click goes to `onClick`, so the row can still show the time or react to a double click.
/// SwiftUI's own selectable text can't do this next to the row's gestures and its context menu.
struct SelectableText: NSViewRepresentable {
    let text: String
    let size: CGFloat
    let italic: Bool
    let color: Color
    let linkColor: Color
    /// called with the number of clicks
    let onClick: (Int) -> Void
    let onOpenLink: () -> Void

    func makeNSView(context: Context) -> MessageTextView { MessageTextView.make() }

    func updateNSView(_ view: MessageTextView, context: Context) {
        view.onClick = onClick
        view.onOpenLink = onOpenLink
        view.show(text, size: size, italic: italic, color: NSColor(color), linkColor: NSColor(linkColor))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MessageTextView, context: Context) -> CGSize? {
        nsView.fittingSize(width: proposal.width ?? .greatestFiniteMagnitude)
    }
}

final class MessageTextView: NSTextView {
    var onClick: ((Int) -> Void)?
    var onOpenLink: (() -> Void)?
    private struct Shown: Equatable { var text: String; var size: CGFloat; var italic: Bool; var color: NSColor; var linkColor: NSColor }
    private var shown: Shown?
    private var measured: [CGFloat: CGSize] = [:]
    private var pressedAt: NSPoint?
    private var pressedIndex = 0
    private var selecting = false
    /// what had the keyboard before a selection took it, normally the composer
    private weak var previousResponder: NSResponder?
    private var previousCaret = NSRange(location: 0, length: 0)

    /// the selected part of `text`, if some of it is selected in the front window
    static func selection(in text: String) -> String? {
        guard let v = NSApp.keyWindow?.firstResponder as? MessageTextView, v.string == text, v.selectedRange().length > 0 else { return nil }
        return (v.string as NSString).substring(with: v.selectedRange())
    }

    static func make() -> MessageTextView {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: CGSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        let v = MessageTextView(frame: .zero, textContainer: container)
        v.ownedStorage = storage
        v.isEditable = false
        v.isSelectable = true
        v.isRichText = true
        v.drawsBackground = false
        v.textContainerInset = .zero
        v.isVerticallyResizable = false
        v.isHorizontallyResizable = false
        v.focusRingType = .none
        return v
    }
    /// a text view built from its parts doesn't keep the storage alive by itself
    private var ownedStorage: NSTextStorage?

    func show(_ text: String, size: CGFloat, italic: Bool, color: NSColor, linkColor: NSColor) {
        let next = Shown(text: text, size: size, italic: italic, color: color, linkColor: linkColor)
        guard next != shown else { return }
        let relayout = shown?.text != text || shown?.size != size || shown?.italic != italic
        shown = next
        var font = NSFont.systemFont(ofSize: size)
        if italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        let line = NSMutableParagraphStyle()
        // emoji would make their line taller than the others
        let height = ceil(font.ascender - font.descender + font.leading)
        line.minimumLineHeight = height
        line.maximumLineHeight = height
        let out = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: line, .baselineOffset: 1])
        for (range, url) in Linkifier.links(text) { out.addAttribute(.link, value: url, range: range) }
        linkTextAttributes = [.foregroundColor: linkColor, .underlineStyle: NSUnderlineStyle.single.rawValue]
        selectedTextAttributes = [.backgroundColor: color.withAlphaComponent(0.3)]
        let selection = selectedRange()
        textStorage?.setAttributedString(out)
        if relayout {
            measured = [:]
            setSelectedRange(NSRange(location: 0, length: 0))
        } else {
            setSelectedRange(selection)
        }
    }

    func fittingSize(width: CGFloat) -> CGSize {
        let width = max(width.isFinite ? width : 100_000, 1)
        if let s = measured[width] { return s }
        // measured on its own, so the layout on screen isn't disturbed
        let storage = NSTextStorage(attributedString: attributedString())
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container)
        let s = CGSize(width: min(ceil(used.width), width), height: ceil(used.height))
        measured[width] = s
        return s
    }

    // MARK: mouse

    // the keyboard stays with the composer until something is really selected
    override var acceptsFirstResponder: Bool { selecting }
    // like the rest of the chat, which takes the click that also brings the window forward
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        pressedAt = p
        if selectedRange().length > 0 { endSelection() }
        pressedIndex = characterIndexForInsertion(at: p)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let from = pressedAt else { return }
        let p = convert(event.locationInWindow, from: nil)
        if !selecting {
            guard hypot(p.x - from.x, p.y - from.y) > 3 else { return }
            selecting = true
            rememberResponder()
            window?.makeFirstResponder(self)
        }
        let i = characterIndexForInsertion(at: p)
        let raw = NSRange(location: min(i, pressedIndex), length: abs(i - pressedIndex))
        // whole characters: never half an emoji
        setSelectedRange(raw.length > 0 ? (string as NSString).rangeOfComposedCharacterSequences(for: raw) : raw)
        autoscroll(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        guard pressedAt != nil else { return }
        pressedAt = nil
        if selecting {
            if selectedRange().length == 0 { endSelection() }
            return
        }
        if event.clickCount == 1, let url = link(at: convert(event.locationInWindow, from: nil)) {
            onOpenLink?()
            NSWorkspace.shared.open(url)
            return
        }
        onClick?(event.clickCount)
    }

    /// the row's own menu (reply, react, copy…), not the text system's
    override func menu(for event: NSEvent) -> NSMenu? { nil }
    override func rightMouseDown(with event: NSEvent) { nextResponder?.rightMouseDown(with: event) }

    // the ordinary arrow over the words instead of the text cursor, and the hand over a link
    override func resetCursorRects() {}
    override func cursorUpdate(with event: NSEvent) { updateCursor(event) }
    override func mouseEntered(with event: NSEvent) { updateCursor(event) }
    override func mouseMoved(with event: NSEvent) { updateCursor(event) }

    private func updateCursor(_ event: NSEvent) {
        let overLink = link(at: convert(event.locationInWindow, from: nil)) != nil
        (overLink ? NSCursor.pointingHand : NSCursor.arrow).set()
    }

    private func link(at p: NSPoint) -> URL? {
        guard let layoutManager, let textContainer, let textStorage, textStorage.length > 0 else { return nil }
        let glyph = layoutManager.glyphIndex(for: p, in: textContainer)
        // the nearest character is given even for a click past the end of a line
        guard layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer).contains(p) else { return nil }
        return textStorage.attribute(.link, at: layoutManager.characterIndexForGlyph(at: glyph), effectiveRange: nil) as? URL
    }

    // MARK: keyboard

    /// typing with some text selected goes on in the composer
    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control])
        let window = window
        guard mods.isEmpty, selecting else { super.keyDown(with: event); return }
        endSelection()
        if event.keyCode != 53, window?.firstResponder !== self { window?.firstResponder?.keyDown(with: event) }
    }

    private func rememberResponder() {
        let current = window?.firstResponder
        guard current !== self else { return }
        if let other = current as? MessageTextView {
            // straight from a selection in another message
            previousResponder = other.previousResponder
            previousCaret = other.previousCaret
        } else if let editor = current as? NSTextView {
            // a text field types through a shared editor; the field itself is what can be focused again
            previousResponder = editor.isFieldEditor ? editor.delegate as? NSResponder : editor
            previousCaret = editor.selectedRange()
        } else {
            previousResponder = current
        }
    }

    private func endSelection() {
        setSelectedRange(NSRange(location: 0, length: 0))
        guard selecting else { return }
        if let window, window.firstResponder === self {
            window.makeFirstResponder(previousResponder)
            // focusing a field selects all of it, and the next letter would replace what was being written
            if let editor = window.firstResponder as? NSTextView, editor !== self, NSMaxRange(previousCaret) <= (editor.string as NSString).length {
                editor.setSelectedRange(previousCaret)
            }
        }
        selecting = false
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok {
            setSelectedRange(NSRange(location: 0, length: 0))
            selecting = false
        }
        return ok
    }
}
