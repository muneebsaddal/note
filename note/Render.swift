import Foundation
import JavaScriptCore

/// Turns markdown into a full page. marked runs here, so the page itself can stay JavaScript free.
final class Renderer {
    private let context = JSContext()!

    init(marked: String) { context.evaluateScript(marked) }

    private static let input = try! NSRegularExpression(pattern: #"<input (checked="" )?disabled="" type="checkbox">"#)

    /// With clickable boxes, each checkbox becomes a link to box:N, N counted like Format.boxes.
    func page(markdown: String, base: URL?, clickable: Bool = false) -> String {
        let parsed = context.objectForKeyedSubscript("marked")?.invokeMethod("parse", withArguments: [markdown])
        var body = parsed?.isString == true ? parsed!.toString()! : "<pre>\(escape(markdown))</pre>"
        let found = Self.input.matches(in: body, range: NSRange(body.startIndex..., in: body))
        // Only when the counts agree, so a click can never tick the wrong line.
        if clickable, found.count == Format.boxes(markdown).count {
            for (i, m) in found.enumerated().reversed() {
                let on = m.range(at: 1).location != NSNotFound
                body = (body as NSString).replacingCharacters(in: m.range, with: "<a class=\"box\(on ? " on" : "")\" href=\"box:\(i)\"></a>")
            }
        }
        let baseTag = base.map { "<base href=\"\($0.absoluteString)\">" } ?? ""
        return """
        <!DOCTYPE html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src file: https: data:; style-src 'unsafe-inline'">
        \(baseTag)<style>\(Self.css)</style></head><body><main>\(body)</main></body></html>
        """
    }

    private func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
    }

    private static let css = """
    :root { color-scheme: dark; --ink: #fff; --paper: #000; --line: #333; --soft: #161616; --dim: #8a8a8a; }
    html, body { background: var(--paper); color: var(--ink); margin: 0; }
    body { font: 16px/1.6 -apple-system, sans-serif; padding: 16px 32px 48px; -webkit-font-smoothing: antialiased; }
    main { max-width: 720px; margin: 0 auto; overflow-wrap: anywhere; }
    h1, h2, h3, h4, h5, h6 { line-height: 1.25; margin: 1.6em 0 .5em; }
    h1 { font-size: 2em; } h2 { font-size: 1.5em; } h3 { font-size: 1.2em; }
    main > :first-child { margin-top: 0; }
    a { color: inherit; }
    img { max-width: 100%; }
    li:has(> input, > .box, > p > .box) { list-style: none; margin-left: -1.4em; }
    .box { display: inline-block; width: .95em; height: .95em; border: 1.5px solid var(--dim); border-radius: 50%; vertical-align: -.15em; margin-right: .45em; text-decoration: none; }
    .box.on { background: var(--ink); border-color: var(--ink); box-shadow: inset 0 0 0 2px var(--paper); }
    li:has(> .box.on, > p > .box.on) { color: var(--dim); }
    hr { border: 0; border-top: 1px solid var(--line); margin: 2em 0; }
    blockquote { margin: 1em 0; padding-left: 1em; border-left: 3px solid var(--line); color: var(--dim); }
    code { font: .9em ui-monospace, Menlo, monospace; background: var(--soft); padding: .15em .3em; border-radius: 4px; }
    pre { background: var(--soft); padding: 12px 14px; border-radius: 8px; overflow-x: auto; }
    pre code { background: none; padding: 0; overflow-wrap: normal; }
    table { border-collapse: collapse; display: block; overflow-x: auto; }
    th, td { border: 1px solid var(--line); padding: 6px 12px; text-align: left; }
    """
}
