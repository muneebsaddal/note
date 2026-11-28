import Foundation

/// Reads markdown line by line for the live editor. Ranges are UTF-16 offsets, like NSTextView.
enum Markdown {
    enum Block: Equatable { case body, title, heading(Int), bullet, numbered(Int), todo(Bool), quote, fence, code, rule, table }

    struct Line: Equatable {
        /// Without the line break.
        let range: NSRange
        let indent: Int
        /// "# ", "- ", "- [ ] ", "1. " or "> " after the indent. Empty when there is none.
        let marker: NSRange
        let block: Block
        var content: NSRange { NSRange(location: NSMaxRange(marker), length: NSMaxRange(range) - NSMaxRange(marker)) }
    }

    enum Mark { case bold, italic, strike, code, link }

    struct Span: Equatable {
        let kind: Mark
        let range: NSRange
        /// The ** or [ ](url) parts around the content.
        let marks: [NSRange]
    }

    private static let lead = try! NSRegularExpression(
        pattern: #"^([ \t]*)(#{1,6} |> |[-*+] \[[ xX]\] |\d+[.)] \[[ xX]\] |[-*+] |\d+[.)] )?"#)
    private static let rule = try! NSRegularExpression(pattern: #"^ {0,3}([-*_])( *\1){2,} *$"#)
    private static let inlines: [(Mark, NSRegularExpression)] = ([
        (.code, #"(`)([^`\n]+)(`)"#),
        (.bold, #"(\*\*)(\S(?:.*?\S)?)(\*\*)"#),
        (.strike, #"(~~)(\S(?:.*?\S)?)(~~)"#),
        (.italic, #"(?<![\w_])(_)([^_\s](?:[^_\n]*?[^_\s])?)(_)(?![\w_])"#),
        (.italic, #"(?<![*\w])(\*)([^*\s](?:[^*\n]*?[^*\s])?)(\*)(?![*\w])"#),
        (.link, #"(!?\[)([^\]\n]*)(\]\([^)\n]*\))"#),
    ] as [(Mark, String)]).map { ($0.0, try! NSRegularExpression(pattern: $0.1)) }

    /// The first line with text is the title, unless it's a list or quote.
    static func lines(_ text: String) -> [Line] {
        let s = text as NSString
        var out: [Line] = []
        var inFence = false, titled = false
        s.enumerateSubstrings(in: NSRange(location: 0, length: s.length), options: [.byLines, .substringNotRequired]) { _, r, _, _ in
            let trimmed = s.substring(with: r).trimmingCharacters(in: .whitespaces)
            let empty = NSRange(location: r.location, length: 0)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence.toggle()
                titled = true
                return out.append(Line(range: r, indent: 0, marker: empty, block: .fence))
            }
            if inFence { return out.append(Line(range: r, indent: 0, marker: empty, block: .code)) }

            let m = lead.firstMatch(in: text, range: r)
            let indent = m?.range(at: 1).length ?? 0
            let found = m.map { $0.range(at: 2) }.flatMap { $0.location == NSNotFound ? nil : $0 }
            let marker = found ?? NSRange(location: r.location + indent, length: 0)
            let mk = s.substring(with: marker)
            var block: Block = switch mk {
            case "": rule.firstMatch(in: text, range: r) != nil ? .rule : trimmed.hasPrefix("|") ? .table : .body
            case "> ": .quote
            case _ where mk.hasPrefix("#"): .heading(mk.count - 1)
            case _ where mk.contains("["): .todo(!mk.contains("[ ]"))
            case _ where mk.first?.isNumber == true: .numbered(Int(mk.prefix { $0.isNumber }) ?? 1)
            default: .bullet
            }
            if !titled, !trimmed.isEmpty {
                titled = true
                if block == .body || block == .heading(1) { block = .title }
            }
            out.append(Line(range: r, indent: indent, marker: marker, block: block))
        }
        return out
    }

    static func line(at location: Int, in text: String) -> Line? {
        lines(text).first { $0.range.location <= location && location <= NSMaxRange($0.range) }
    }

    /// Bold, italic, strikethrough, code and links in part of the text.
    static func spans(_ text: String, in range: NSRange) -> [Span] {
        inlines.flatMap { kind, re in
            re.matches(in: text, range: range).map {
                Span(kind: kind, range: $0.range, marks: [$0.range(at: 1), $0.range(at: 3)])
            }
        }
    }
}
