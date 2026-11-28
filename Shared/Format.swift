import Foundation

/// Markdown edits behind the Format menu. Ranges are UTF-16 offsets, like NSTextView.
enum Format {
    enum Line: String, CaseIterable {
        case title = "Title", heading = "Heading", subheading = "Subheading", body = "Body"
        case bullet = "Bulleted List", numbered = "Numbered List", checklist = "Checklist", quote = "Block Quote"

        func marker(_ n: Int) -> String {
            switch self {
            case .title: "# "
            case .heading: "## "
            case .subheading: "### "
            case .body: ""
            case .bullet: "- "
            case .numbered: "\(n). "
            case .checklist: "- [ ] "
            case .quote: "> "
            }
        }
    }

    private static let lineMark = try! NSRegularExpression(
        pattern: #"^([ \t]*)(#{1,6} |> |[-*+] \[[ xX]\] |\d+[.)] \[[ xX]\] |[-*+] |\d+[.)] )?"#)
    private static let boxMark = try! NSRegularExpression(pattern: #"^[ \t>]*(?:[-*+]|\d+[.)])[ \t]+\[[ xX]\](?=[ \t])"#)
    private static let fence = try! NSRegularExpression(pattern: #"^ {0,3}(```|~~~)"#)

    /// Sets the style of every line the selection touches. Picking the style a line already has turns it back to body.
    static func line(_ text: String, _ sel: NSRange, _ style: Line) -> (String, NSRange) {
        let s = text as NSString
        let block = s.lineRange(for: sel)
        var lines = split(s, block)
        if lines.isEmpty { lines = [(NSRange(location: block.location, length: 0), "")] }

        let first = current(s, lines[0].range)
        let target = first.style == style ? .body : style
        var out = ""
        var shift = 0
        for (i, line) in lines.enumerated() {
            let (indent, old, _) = current(s, line.range)
            let marker = target.marker(i + 1)
            if i == 0 { shift = (marker as NSString).length - old.length }
            let rest = NSRange(location: line.range.location + indent + old.length, length: line.range.length - indent - old.length)
            out += s.substring(with: NSRange(location: line.range.location, length: indent)) + marker + s.substring(with: rest) + line.end
        }
        let new = s.replacingCharacters(in: block, with: out)
        if sel.length == 0 {
            let start = lines[0].range.location + first.indent + (target.marker(1) as NSString).length
            return (new, NSRange(location: max(start, sel.location + shift), length: 0))
        }
        let end = (out as NSString).length - ((lines.last?.end ?? "") as NSString).length
        return (new, NSRange(location: block.location, length: end))
    }

    /// Wraps the selection in a mark like ** or _, or takes it off if it's already there.
    static func wrap(_ text: String, _ sel: NSRange, _ mark: String) -> (String, NSRange) {
        let s = text as NSString, m = (mark as NSString).length
        let inner = s.substring(with: sel)
        if inner.count >= 2 * mark.count, inner.hasPrefix(mark), inner.hasSuffix(mark) {
            let bare = String(inner.dropFirst(mark.count).dropLast(mark.count))
            return (s.replacingCharacters(in: sel, with: bare), NSRange(location: sel.location, length: (bare as NSString).length))
        }
        let before = NSRange(location: sel.location - m, length: m), after = NSRange(location: NSMaxRange(sel), length: m)
        if before.location >= 0, NSMaxRange(after) <= s.length, s.substring(with: before) == mark, s.substring(with: after) == mark {
            let t = s.replacingCharacters(in: after, with: "") as NSString
            return (t.replacingCharacters(in: before, with: ""), NSRange(location: before.location, length: sel.length))
        }
        return (s.replacingCharacters(in: sel, with: mark + inner + mark), NSRange(location: sel.location + m, length: sel.length))
    }

    /// A link around the selection, with the address selected so it can be typed over.
    static func link(_ text: String, _ sel: NSRange) -> (String, NSRange) {
        let s = text as NSString
        let label = sel.length > 0 ? s.substring(with: sel) : "link"
        let new = s.replacingCharacters(in: sel, with: "[\(label)](https://)")
        return (new, NSRange(location: sel.location + (label as NSString).length + 3, length: 8))
    }

    /// Puts a snippet at the cursor. A block like a table starts on its own line.
    static func insert(_ text: String, _ sel: NSRange, _ snippet: String, block: Bool = false, cursor: Int? = nil) -> (String, NSRange) {
        let s = text as NSString
        let lead = block && sel.location > 0 && s.character(at: sel.location - 1) != 10 ? "\n" : ""
        let piece = lead + snippet
        let at = sel.location + (lead as NSString).length + (cursor ?? (snippet as NSString).length)
        return (s.replacingCharacters(in: sel, with: piece), NSRange(location: at, length: 0))
    }

    static let table = "|  |  |\n| --- | --- |\n|  |  |\n"

    /// Ticks or unticks every checklist line the selection touches.
    static func check(_ text: String, _ sel: NSRange) -> String {
        let s = text as NSString
        let lines = split(s, s.lineRange(for: sel))
        let boxes = lines.compactMap { box(s, $0.range) }
        let tick = boxes.contains { s.character(at: $0) == 32 }
        return boxes.reduce(text) { flip($0, at: $1, to: tick) }
    }

    /// Where each checkbox's mark sits, in the order a preview shows them. Fenced code is skipped.
    static func boxes(_ text: String) -> [Int] {
        let s = text as NSString
        var inFence = false
        return split(s, NSRange(location: 0, length: s.length)).compactMap { line in
            if fence.firstMatch(in: text, range: line.range) != nil { inFence.toggle(); return nil }
            return inFence ? nil : box(s, line.range)
        }
    }

    /// Ticks or unticks the nth checkbox, counted like the preview counts them.
    static func toggle(_ text: String, box n: Int) -> String {
        let all = boxes(text)
        guard all.indices.contains(n) else { return text }
        return flip(text, at: all[n], to: (text as NSString).character(at: all[n]) == 32)
    }

    private static func flip(_ text: String, at i: Int, to ticked: Bool) -> String {
        (text as NSString).replacingCharacters(in: NSRange(location: i, length: 1), with: ticked ? "x" : " ")
    }

    private static func box(_ s: NSString, _ line: NSRange) -> Int? {
        boxMark.firstMatch(in: s as String, range: line).map { NSMaxRange($0.range) - 2 }
    }

    private static func current(_ s: NSString, _ line: NSRange) -> (indent: Int, marker: NSString, style: Line) {
        guard let m = lineMark.firstMatch(in: s as String, range: line) else { return (0, "", .body) }
        let indent = m.range(at: 1).length
        let marker = m.range(at: 2).location == NSNotFound ? "" : s.substring(with: m.range(at: 2))
        let style: Line = switch marker {
        case "# ": .title
        case "## ": .heading
        case "### ": .subheading
        case "> ": .quote
        case "": .body
        case _ where marker.contains("["): .checklist
        case _ where marker.first?.isNumber == true: .numbered
        case _ where marker.hasPrefix("#"): .body
        default: .bullet
        }
        return (indent, marker as NSString, style)
    }

    /// Each line in the range, without and with its line break.
    private static func split(_ s: NSString, _ range: NSRange) -> [(range: NSRange, end: String)] {
        var out: [(NSRange, String)] = []
        s.enumerateSubstrings(in: range, options: [.byLines, .substringNotRequired]) { _, r, enclosing, _ in
            out.append((r, s.substring(with: NSRange(location: NSMaxRange(r), length: NSMaxRange(enclosing) - NSMaxRange(r)))))
        }
        return out
    }

    // MARK: Typing, like Notion

    /// Enter in a list starts the next item. Enter on an empty item ends the list.
    static func newline(_ text: String, _ sel: NSRange) -> (String, NSRange)? {
        guard sel.length == 0, let line = Markdown.line(at: sel.location, in: text), sel.location >= NSMaxRange(line.marker) else { return nil }
        let s = text as NSString
        let mk = s.substring(with: line.marker)
        let next: String
        switch line.block {
        case .bullet, .quote: next = mk
        case .todo: next = mk.replacingOccurrences(of: #"\[[xX]\]"#, with: "[ ]", options: .regularExpression)
        case .numbered(let n): next = "\(n + 1)" + mk.drop { $0.isNumber }
        default: return nil
        }
        if s.substring(with: line.content).allSatisfy(\.isWhitespace) {
            return (s.replacingCharacters(in: line.range, with: ""), NSRange(location: line.range.location, length: 0))
        }
        let piece = "\n" + s.substring(with: NSRange(location: line.range.location, length: line.indent)) + next
        return (s.replacingCharacters(in: sel, with: piece), NSRange(location: sel.location + (piece as NSString).length, length: 0))
    }

    /// Backspace right after a list, quote or heading mark turns the line back into text.
    static func backspace(_ text: String, _ sel: NSRange) -> (String, NSRange)? {
        guard sel.length == 0, let line = Markdown.line(at: sel.location, in: text),
              line.marker.length > 0, sel.location == NSMaxRange(line.marker) else { return nil }
        return ((text as NSString).replacingCharacters(in: line.marker, with: ""), NSRange(location: line.marker.location, length: 0))
    }

    /// Tab nests a list item, Shift-Tab brings it back out.
    static func indent(_ text: String, _ sel: NSRange, out: Bool) -> (String, NSRange)? {
        guard let line = Markdown.line(at: sel.location, in: text) else { return nil }
        switch line.block { case .bullet, .numbered, .todo: break; default: return nil }
        let s = text as NSString
        // Four spaces nest under both "- " and "1. ".
        let cut = out ? (line.indent > 0 && s.character(at: line.range.location) == 9 ? 1 : min(line.indent, 4)) : 0
        guard !out || cut > 0 else { return nil }
        let piece = out ? "" : "    "
        let new = s.replacingCharacters(in: NSRange(location: line.range.location, length: cut), with: piece)
        let shift = (piece as NSString).length - cut
        return (new, NSRange(location: max(line.range.location, sel.location + shift), length: sel.length))
    }

    /// Typing "[]" then a space makes a to-do.
    static func shortcut(_ text: String, _ at: NSRange) -> (String, NSRange)? {
        let s = text as NSString
        guard at.length == 0 else { return nil }
        let start = s.lineRange(for: NSRange(location: at.location, length: 0)).location
        let before = NSRange(location: start, length: at.location - start)
        let typed = s.substring(with: before)
        guard typed.trimmingCharacters(in: .whitespaces) == "[]" else { return nil }
        let piece = typed.prefix { $0 == " " || $0 == "\t" } + "- [ ] "
        return (s.replacingCharacters(in: before, with: String(piece)), NSRange(location: start + piece.utf16.count, length: 0))
    }

    /// The smallest replacement that turns old into new, so an edit stays one small undo step.
    static func diff(_ old: String, _ new: String) -> (range: NSRange, with: String) {
        let a = old as NSString, b = new as NSString
        let most = min(a.length, b.length)
        var p = 0
        while p < most, a.character(at: p) == b.character(at: p) { p += 1 }
        var q = 0
        while q < most - p, a.character(at: a.length - 1 - q) == b.character(at: b.length - 1 - q) { q += 1 }
        // Never split an emoji's surrogate pair.
        if p > 0, p < b.length, UTF16.isTrailSurrogate(b.character(at: p)) { p -= 1 }
        if q > 0, UTF16.isTrailSurrogate(b.character(at: b.length - q)) { q -= 1 }
        return (NSRange(location: p, length: a.length - p - q), b.substring(with: NSRange(location: p, length: b.length - p - q)))
    }
}
