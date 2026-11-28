import AppKit
import SwiftUI

/// A Notion style page: markdown is styled as you type and its marks hide when the caret is on another line.
struct NoteEditor: NSViewRepresentable {
    let id: URL
    @Binding var text: String
    @Binding var selection: NSRange?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        // TextKit 1, because the checkbox and bullet drawing needs glyph rects.
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)

        let view = PageView(frame: .zero, textContainer: container)
        view.delegate = context.coordinator
        view.autoresizingMask = [.width]
        view.isVerticallyResizable = true
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        view.isRichText = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.insertionPointColor = .white
        view.selectedTextAttributes = [.backgroundColor: NSColor(white: 0.28, alpha: 1)]
        view.isContinuousSpellCheckingEnabled = true
        // Markdown needs straight quotes and plain dashes.
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.usesFindBar = true
        view.isIncrementalSearchingEnabled = true

        let scroll = NSScrollView()
        scroll.documentView = view
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? PageView else { return }
        let c = context.coordinator
        c.parent = self
        view.busy = true
        defer { view.busy = false }
        if c.id != id {
            c.id = id
            view.string = text
            c.undo.removeAllActions()
            view.setSelectedRange(view.clamp(selection ?? NSRange(location: (text as NSString).length, length: 0)))
            view.restyle()
            view.scrollRangeToVisible(view.selectedRange())
            // A new, empty note gets the caret. Browsing the sidebar with arrow keys shouldn't lose focus.
            if text.isEmpty { DispatchQueue.main.async { view.window?.makeFirstResponder(view) } }
        } else if view.string != text {
            view.apply(text, selection ?? view.selectedRange())
        } else if let s = selection, s != view.selectedRange() {
            view.setSelectedRange(view.clamp(s))
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NoteEditor
        var id: URL?
        /// One per editor, cleared when the note changes, so undo never reaches into another note.
        let undo = UndoManager()

        init(_ parent: NoteEditor) { self.parent = parent }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func textDidChange(_ n: Notification) {
            guard let view = n.object as? PageView else { return }
            view.restyle()
            if !view.busy { parent.text = view.string }
        }

        func textViewDidChangeSelection(_ n: Notification) {
            guard let view = n.object as? PageView else { return }
            if !view.busy { parent.selection = view.selectedRange() }
            view.caretMoved()
        }

        func textView(_ view: NSTextView, doCommandBy command: Selector) -> Bool {
            let t = view.string, r = view.selectedRange()
            let result: (String, NSRange)? = switch command {
            case #selector(NSResponder.insertNewline(_:)): Format.newline(t, r)
            case #selector(NSResponder.deleteBackward(_:)): Format.backspace(t, r)
            case #selector(NSResponder.insertTab(_:)): Format.indent(t, r, out: false)
            case #selector(NSResponder.insertBacktab(_:)): Format.indent(t, r, out: true)
            default: nil
            }
            guard let result, let page = view as? PageView else { return false }
            page.apply(result.0, result.1)
            return true
        }

        func textView(_ view: NSTextView, shouldChangeTextIn range: NSRange, replacementString s: String?) -> Bool {
            guard let page = view as? PageView, !page.busy else { return true }
            let text = view.string as NSString
            let afterSpace = range.location == 0 || CharacterSet.whitespacesAndNewlines.contains(
                UnicodeScalar(text.character(at: range.location - 1)) ?? "x")
            if s == "/", range.length == 0, afterSpace {
                DispatchQueue.main.async { page.slashMenu(at: range.location) }
            }
            return true
        }

        /// Web and mail links open in the browser. Attachments show in Finder, so a note can't launch anything.
        func textView(_ view: NSTextView, clickedOnLink link: Any, at index: Int) -> Bool {
            guard let url = link as? URL else { return true }
            if ["http", "https", "mailto"].contains(url.scheme ?? "") { NSWorkspace.shared.open(url) }
            else if url.isFileURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            return true
        }

        func textView(_ view: NSTextView, willChangeSelectionFromCharacterRange old: NSRange, toCharacterRange new: NSRange) -> NSRange {
            (view as? PageView)?.skipHidden(from: old, to: new) ?? new
        }
    }
}

final class PageView: NSTextView {
    /// True while the app changes the text itself, so the change isn't sent back or treated as typing.
    var busy = false
    private var lines: [Markdown.Line] = []
    private var caretLine: Int?

    private static let size: CGFloat = 16
    private static let ink = NSColor.white
    private static let dim = NSColor(white: 0.55, alpha: 1)
    private static let faint = NSColor(white: 0.2, alpha: 1)
    private static let hidden: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 0.01), .foregroundColor: NSColor.clear]

    private static func para(before: CGFloat = 0, after: CGFloat = 6) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineHeightMultiple = 1.25
        p.paragraphSpacingBefore = before
        p.paragraphSpacing = after
        return p
    }

    private static let base: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: size), .foregroundColor: ink, .paragraphStyle: para(),
    ]

    // MARK: Layout

    /// A centred column like a Notion page.
    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        let inset = NSSize(width: max(36, (size.width - 720) / 2), height: 36)
        if textContainerInset != inset { textContainerInset = inset }
    }

    func clamp(_ r: NSRange) -> NSRange {
        let n = (string as NSString).length, a = min(r.location, n)
        return NSRange(location: a, length: min(r.length, n - a))
    }

    // MARK: Editing

    /// Typing "[]" then a space makes a to-do, right away so fast typing can't overtake it.
    override func insertText(_ string: Any, replacementRange: NSRange) {
        let at = replacementRange.location == NSNotFound ? selectedRange() : replacementRange
        if !busy, string as? String == " ", let result = Format.shortcut(self.string, at) { return apply(result.0, result.1) }
        super.insertText(string, replacementRange: replacementRange)
    }

    /// Replaces the text with the smallest undoable change, then places the caret.
    func apply(_ new: String, _ sel: NSRange) {
        let (range, piece) = Format.diff(string, new)
        if range.length > 0 || !piece.isEmpty, shouldChangeText(in: range, replacementString: piece) {
            textStorage?.replaceCharacters(in: range, with: piece)
            didChangeText()
        }
        setSelectedRange(clamp(sel))
        scrollRangeToVisible(selectedRange())
    }

    private static let blocks: [(String, String, (String, NSRange) -> (String, NSRange))] = [
        ("Text", "textformat", { Format.line($0, $1, .body) }),
        ("Heading 1", "textformat.size.larger", { Format.line($0, $1, .title) }),
        ("Heading 2", "textformat.size", { Format.line($0, $1, .heading) }),
        ("Heading 3", "textformat.size.smaller", { Format.line($0, $1, .subheading) }),
        ("To-do List", "checkmark.square", { Format.line($0, $1, .checklist) }),
        ("Bulleted List", "list.bullet", { Format.line($0, $1, .bullet) }),
        ("Numbered List", "list.number", { Format.line($0, $1, .numbered) }),
        ("Quote", "text.quote", { Format.line($0, $1, .quote) }),
        ("Divider", "minus", { Format.insert($0, $1, "---\n", block: true) }),
        ("Code", "chevron.left.forwardslash.chevron.right", { Format.insert($0, $1, "```\n\n```\n", block: true, cursor: 4) }),
        ("Table", "tablecells", { Format.insert($0, $1, Format.table, block: true, cursor: 2) }),
    ]

    /// The "/" menu. Picking a block removes the "/" and turns the line into that block.
    func slashMenu(at location: Int) {
        let menu = NSMenu()
        for (i, block) in Self.blocks.enumerated() {
            let item = NSMenuItem(title: block.0, action: #selector(pickBlock(_:)), keyEquivalent: "")
            item.image = NSImage(systemSymbolName: block.1, accessibilityDescription: nil)
            item.tag = i
            item.representedObject = location
            item.target = self
            menu.addItem(item)
        }
        let rect = rect(for: NSRange(location: location, length: 1))
        menu.popUp(positioning: nil, at: NSPoint(x: rect.minX, y: rect.maxY + 4), in: self)
    }

    @objc private func pickBlock(_ item: NSMenuItem) {
        let s = string as NSString
        guard let at = item.representedObject as? Int, at < s.length, s.character(at: at) == 47 else { return }
        let without = s.replacingCharacters(in: NSRange(location: at, length: 1), with: "")
        let (new, sel) = Self.blocks[item.tag].2(without, NSRange(location: at, length: 0))
        apply(new, sel)
    }

    /// Clicking a to-do box ticks it.
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        for line in lines {
            guard case .todo = line.block, boxRect(line).insetBy(dx: -4, dy: -4).contains(point) else { continue }
            let mark = (string as NSString).substring(with: line.marker) as NSString
            let at = line.marker.location + mark.range(of: "[").location + 1
            let ticked = (string as NSString).character(at: at) == 32
            let old = selectedRange()
            apply((string as NSString).replacingCharacters(in: NSRange(location: at, length: 1), with: ticked ? "x" : " "), old)
            return
        }
        super.mouseDown(with: event)
    }

    /// Keeps the caret out of hidden bullet and checkbox marks.
    func skipHidden(from old: NSRange, to new: NSRange) -> NSRange {
        guard new.length == 0, let line = lines.first(where: {
            drawn($0.block) && $0.marker.location < new.location && new.location < NSMaxRange($0.marker)
        }) else { return new }
        return NSRange(location: new.location < old.location ? line.marker.location : NSMaxRange(line.marker), length: 0)
    }

    // MARK: Styling

    func caretMoved() {
        let now = lines.firstIndex { $0.range.location <= selectedRange().location && selectedRange().location <= NSMaxRange($0.range) }
        guard now != caretLine else { return }
        // After the selection change finishes, not in the middle of it.
        DispatchQueue.main.async { self.restyle() }
    }

    func restyle() {
        guard let ts = textStorage else { return }
        let text = string
        lines = Markdown.lines(text)
        let caret = selectedRange()
        caretLine = lines.firstIndex { $0.range.location <= caret.location && caret.location <= NSMaxRange($0.range) }

        ts.beginEditing()
        ts.setAttributes(Self.base, range: NSRange(location: 0, length: ts.length))
        for (i, line) in lines.enumerated() {
            let here = i == caretLine || NSIntersectionRange(line.range, caret).length > 0
            let whole = line.range
            switch line.block {
            case .title:
                ts.addAttributes([.font: NSFont.systemFont(ofSize: 34, weight: .bold), .paragraphStyle: Self.para(after: 14)], range: whole)
                mark(ts, line.marker, here)
            case .heading(let n):
                let size: CGFloat = n == 1 ? 28 : n == 2 ? 22 : 18
                ts.addAttributes([.font: NSFont.systemFont(ofSize: size, weight: .semibold), .paragraphStyle: Self.para(before: 14, after: 4)], range: whole)
                mark(ts, line.marker, here)
            case .bullet, .quote, .rule:
                ts.addAttribute(.foregroundColor, value: NSColor.clear, range: line.block == .rule ? whole : line.marker)
                // A little more room between the dot and the text.
                if line.block == .bullet { ts.addAttribute(.kern, value: 4, range: line.marker) }
            case .todo(let done):
                ts.addAttributes([.foregroundColor: NSColor.clear, .kern: -1.5], range: line.marker)
                if done { ts.addAttributes([.foregroundColor: Self.dim, .strikethroughStyle: NSUnderlineStyle.single.rawValue], range: line.content) }
            case .numbered:
                ts.addAttribute(.foregroundColor, value: Self.dim, range: line.marker)
            case .fence:
                ts.addAttributes([.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: Self.dim,
                                  .paragraphStyle: Self.para(after: 0)], range: whole)
                mark(ts, whole, here)
            case .code:
                ts.addAttributes([.font: NSFont.monospacedSystemFont(ofSize: 14, weight: .regular), .paragraphStyle: Self.para(after: 0)], range: whole)
            case .table:
                ts.addAttribute(.font, value: NSFont.monospacedSystemFont(ofSize: 14, weight: .regular), range: whole)
            case .body:
                break
            }
            guard line.block != .code, line.block != .fence else { continue }
            for span in Markdown.spans(text, in: line.content) { inline(ts, span, text, here) }
        }
        ts.endEditing()
        typingAttributes = Self.base
        needsDisplay = true
    }

    /// Marks show dimmed on the caret's line and hide everywhere else.
    private func mark(_ ts: NSTextStorage, _ r: NSRange, _ here: Bool) {
        guard r.length > 0 else { return }
        ts.addAttributes(here ? [.foregroundColor: Self.dim] : Self.hidden, range: r)
    }

    private func inline(_ ts: NSTextStorage, _ span: Markdown.Span, _ text: String, _ here: Bool) {
        let inner = NSRange(location: NSMaxRange(span.marks[0]), length: span.marks[1].location - NSMaxRange(span.marks[0]))
        switch span.kind {
        case .bold: trait(ts, .boldFontMask, inner)
        case .italic: trait(ts, .italicFontMask, inner)
        case .strike: ts.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: inner)
        case .code:
            ts.addAttributes([.font: NSFont.monospacedSystemFont(ofSize: Self.size - 2, weight: .regular),
                              .backgroundColor: Self.faint, .foregroundColor: NSColor(white: 0.85, alpha: 1)], range: inner)
        case .link:
            let target = (text as NSString).substring(with: span.marks[1]).dropFirst(2).dropLast()
            let url = URL(string: String(target)).flatMap { $0.scheme == nil ? URL(string: String(target), relativeTo: Notes.root) : $0 }
            ts.addAttributes([.underlineStyle: NSUnderlineStyle.single.rawValue, .cursor: NSCursor.pointingHand], range: inner)
            if let url { ts.addAttribute(.link, value: url, range: inner) }
        }
        for m in span.marks { mark(ts, m, here) }
    }

    private func trait(_ ts: NSTextStorage, _ t: NSFontTraitMask, _ r: NSRange) {
        ts.enumerateAttribute(.font, in: r) { value, sub, _ in
            guard let font = value as? NSFont else { return }
            ts.addAttribute(.font, value: NSFontManager.shared.convert(font, toHaveTrait: t), range: sub)
        }
    }

    // MARK: Drawing

    private func drawn(_ b: Markdown.Block) -> Bool {
        switch b { case .bullet, .todo, .quote, .rule, .code, .fence: true; default: false }
    }

    private func rect(for r: NSRange) -> NSRect {
        guard let lm = layoutManager, let tc = textContainer else { return .zero }
        let glyphs = lm.glyphRange(forCharacterRange: r, actualCharacterRange: nil)
        return lm.boundingRect(forGlyphRange: glyphs, in: tc).offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    /// Where the text of a mark's line sits, so dots and boxes line up with the words, not the line spacing.
    private func baseline(_ at: Int) -> (x: CGFloat, y: CGFloat) {
        guard let lm = layoutManager else { return (0, 0) }
        let g = lm.glyphIndexForCharacter(at: at)
        let frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
        let loc = lm.location(forGlyphAt: g)
        return (frag.minX + loc.x + textContainerOrigin.x, frag.minY + loc.y + textContainerOrigin.y)
    }

    private func boxRect(_ line: Markdown.Line) -> NSRect {
        let b = baseline(line.marker.location), cap = NSFont.systemFont(ofSize: Self.size).capHeight
        return NSRect(x: b.x + 1, y: b.y - cap / 2 - 7.5, width: 15, height: 15)
    }

    override func drawBackground(in dirty: NSRect) {
        super.drawBackground(in: dirty)
        if string.isEmpty {
            ("New note" as NSString).draw(at: textContainerOrigin, withAttributes: [
                .font: NSFont.systemFont(ofSize: 34, weight: .bold), .foregroundColor: NSColor(white: 0.3, alpha: 1)])
            return
        }
        for line in lines where drawn(line.block) {
            let r = rect(for: line.block == .quote || line.block == .code || line.block == .fence ? line.range : line.marker)
            guard r.intersects(dirty.insetBy(dx: 0, dy: -40)) else { continue }
            switch line.block {
            case .bullet:
                let b = baseline(line.marker.location), x = NSFont.systemFont(ofSize: Self.size).xHeight
                Self.ink.setFill()
                NSBezierPath(ovalIn: NSRect(x: b.x + 3, y: b.y - x / 2 - 2.5, width: 5, height: 5)).fill()
            case .todo(let done):
                let box = NSBezierPath(roundedRect: boxRect(line), xRadius: 3, yRadius: 3)
                if done {
                    Self.ink.setFill()
                    box.fill()
                    let b = boxRect(line), tick = NSBezierPath()
                    tick.move(to: NSPoint(x: b.minX + 3.5, y: b.midY))
                    tick.line(to: NSPoint(x: b.minX + 6.5, y: b.maxY - 4))
                    tick.line(to: NSPoint(x: b.maxX - 3, y: b.minY + 4))
                    tick.lineWidth = 2
                    NSColor.black.setStroke()
                    tick.stroke()
                } else {
                    Self.dim.setStroke()
                    box.lineWidth = 1.5
                    box.stroke()
                }
            case .quote:
                Self.ink.setFill()
                NSRect(x: r.minX, y: r.minY + 2, width: 3, height: r.height - 4).fill()
            case .code, .fence:
                // One grey block behind the code, edge to edge in the column.
                guard let lm = layoutManager else { break }
                let g = lm.glyphRange(forCharacterRange: line.range.length > 0 ? line.range : NSRange(location: line.range.location, length: 0), actualCharacterRange: nil)
                let frag = lm.lineFragmentRect(forGlyphAt: min(g.location, max(lm.numberOfGlyphs - 1, 0)), effectiveRange: nil)
                let last = lm.lineFragmentRect(forGlyphAt: max(g.location, NSMaxRange(g) - 1), effectiveRange: nil)
                Self.faint.withAlphaComponent(0.6).setFill()
                NSRect(x: textContainerOrigin.x - 12, y: frag.minY + textContainerOrigin.y,
                       width: bounds.width - 2 * textContainerOrigin.x + 24, height: last.maxY - frag.minY).fill()
            case .rule:
                NSColor(white: 0.25, alpha: 1).setFill()
                NSRect(x: textContainerOrigin.x, y: r.midY, width: bounds.width - 2 * textContainerOrigin.x, height: 1).fill()
            default: break
            }
        }
    }
}
