// rune-psychoscript/src/ui/rich.rs
import Rune

/// Rune text ranges are UTF-8 byte offsets, including when a JS string was
/// originally indexed by UTF-16 code units.
struct ScriptRich {
    var content = ""
    var spans = [RichSpan]()
    var strikes = [(Range<Int>, Color?)]()
    var links = [TextLink]()

    init(_ ctx: HostCtx, _ items: Val, _ env: ScriptEnvironment) throws {
        guard let count = ctx.arrayLen(items) else {
            throw JsError.runtime("ui.rich needs a list of segments, got \(ctx.valueName(items))")
        }
        guard count <= 100_000 else {
            throw JsError.runtime("ui.rich: too many segments (\(count); max 100000)")
        }
        for i in 0..<count {
            let item = try ctx.tryArrayGet(items, i)
            if item.isNullish || item.asBool == false { continue }
            if ctx.isPlainObject(item) { try segment(ctx, item, i, env) }
            else if let s = ctx.stringOrNumber(item) { content.append(s) }
            else {
                throw JsError.runtime("ui.rich: segment \(i) must be a string, number or object, got \(ctx.valueName(item))")
            }
        }
    }

    private mutating func segment(_ ctx: HostCtx, _ item: Val, _ i: Int, _ env: ScriptEnvironment) throws {
        var text: String?, href: String?
        var span = RichSpan(0..<0)
        var bold = false
        var strike = false, strikeColor: Color?
        let prefix = "ui.rich: segment \(i)"
        try ctx.objForEach(item) { name, raw in
            let v = ScriptValue(ctx, "\(prefix) \(name)", raw)
            switch name {
            case "text":
                guard let s = ctx.stringOrNumber(raw) else { throw v.expected("a string") }
                text = s
            case "color": if !raw.isNullish { span.color = try v.color(env) }
            case "bold": bold = try v.flag()
            case "italic": if try v.flag() { span.italic = true }
            case "mono": if try v.flag() { span.monospace = true }
            case "weight": if !raw.isNullish { span.weight = try v.weight(env.weights) }
            case "size": if !raw.isNullish { span.size = try v.number(positive: true) }
            case "underline", "strike":
                guard !raw.isNullish && raw.asBool != false else { return }
                let color: Color?
                if raw.asBool == true { color = nil }
                else if let s = ctx.asStr(raw) { color = try env.resolve(s) }
                else { throw v.expected("a boolean or color") }
                if name == "underline" {
                    span.underline = true
                    span.underlineColor = color
                } else {
                    strike = true
                    strikeColor = color
                }
            case "href":
                if !raw.isNullish {
                    let url = try v.string()
                    guard !url.isEmpty else { throw JsError.runtime("\(prefix) href must be a non-empty string") }
                    href = url
                }
            default: try env.unknown(name, node: "rich")
            }
        }
        guard let text else { throw JsError.runtime("\(prefix) needs a text string") }
        guard !text.isEmpty else { return }
        let start = content.utf8.count
        content.append(text)
        let range = start..<content.utf8.count
        if bold && span.weight == nil { span.weight = env.weights.last }
        if span.color != nil || span.weight != nil || span.italic == true || span.monospace == true ||
            span.size != nil || span.underline == true {
            span.byteRange = range
            spans.append(span)
        }
        if strike { strikes.append((range, strikeColor)) }
        if let href { links.append(TextLink(range, id: href, href: href)) }
    }

    func apply<State>(_ element: El<State>, defaultColor: Color) -> El<State> {
        var e = element
        if !spans.isEmpty {
            e = e.spans(spans.map { old in
                var span = old
                if span.underline == true && span.underlineColor == nil {
                    span.underlineColor = span.color ?? defaultColor
                }
                return span
            })
        }
        if !strikes.isEmpty { e = e.strikes(strikes) }
        for link in links { e = e.link(link) }
        return e
    }
}
