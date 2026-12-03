import Foundation
import Rune

/// `ui.rich(items, props?)`: inline rich text built on `El.spans`, `El.strikes` and `El.link`
/// (`crates/rune-luau/src/ui/rich.rs`, upstream 89c85b2aa).
internal struct LuauRich {
    /// A styled range, mirroring upstream `rune::Span` (`underline` is a colour there).
    struct Span: Sendable, Equatable {
        var start: Int
        var end: Int
        var color: Color?
        var weight: Float?
        var italic: Bool = false
        var mono: Bool = false
        var size: Float?
        var underline: Color?

        init(start: Int, end: Int) {
            self.start = start
            self.end = end
        }

        /// The Swift core `RichSpan` this lowers to.
        // TODO(api: `RichSpan.underlineColor: Color?`, upstream 89c85b2aa `rune::Span::underline:
        // Option<Color>`): Swift's `RichSpan.underline` is a flag, so an underline draws in the
        // run's text colour rather than the colour the segment names.
        var richSpan: RichSpan {
            var s = RichSpan(start..<end)
            s.color = color
            s.weight = weight
            if italic { s.italic = true }
            if mono { s.monospace = true }
            s.size = size
            if underline != nil { s.underline = true }
            return s
        }
    }

    /// A styled range waiting for the node's final text colour (for `underline = true`).
    struct PendingSpan: Sendable {
        var span: Span
        var defaultUnderline: Bool
    }

    /// What one `ui.rich` node applied, for tests: Rune has no public read of a text element's
    /// spans, strikes or links (upstream's `#[cfg(test)] AppliedRich`).
    struct Applied: Sendable, Equatable {
        var content: String
        var spans: [Span]
        var strikes: [Strike]
        var links: [LinkRange]
    }

    struct Strike: Sendable, Equatable {
        var start: Int
        var end: Int
        var color: Color?
    }

    struct LinkRange: Sendable, Equatable {
        var start: Int
        var end: Int
        var href: String
    }

    final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [Applied] = []

        init() {}

        func record(_ a: Applied) {
            lock.lock()
            defer { lock.unlock() }
            entries.append(a)
        }

        var applied: [Applied] {
            lock.lock()
            defer { lock.unlock() }
            return entries
        }
    }

    @TaskLocal static var recorder: Recorder?

    var content: String
    var spans: [PendingSpan]
    var strikes: [Strike]
    var links: [LinkRange]

    /// Reads the segment array `items` into the node's text and a `LuauRich` payload.
    static func readSegments(_ items: LuauTable, env: UIRenderEnv) throws -> LuauRich {
        var rich = LuauRich(content: "", spans: [], strikes: [], links: [])
        let len = segmentCount(items)
        guard len > 0 else { return rich }
        for i in 1...len {
            let item = items.rawGet(.number(Double(i)))
            switch item {
            case .nil, .bool(false):
                continue
            case .table(let seg):
                try rich.readSegment(seg, index: i, env: env)
            default:
                switch LuauUIBridge.readPropValue(item) {
                case .str(let s):
                    rich.content += s
                case .num(let n):
                    rich.content += LuauValue.formatNumber(n)
                case let other:
                    throw LuauRuntimeError(value: .string("ui.rich: segment \(i) must be a string, number or table, got \(other.typeName)"))
                }
            }
        }
        return rich
    }

    /// Luau's `lua_objlen` on a constructor table: its array part is sized to the constructor, so
    /// `{ "a", false, nil, "b" }` has length 4 and its `nil` is a skipped hole. This VM moves the
    /// items after a hole to the hash part, so count to the largest positive integer key instead.
    private static func segmentCount(_ t: LuauTable) -> Int {
        var n = t.rawLength
        for key in t.hashOrder {
            guard case .number(let bits) = key else { continue }
            let d = Double(bitPattern: bits)
            if d.isFinite, d >= 1.0, d.rounded(.towardZero) == d, d <= Double(Int32.max), Int(d) > n, !(t.hash[key]?.isNil ?? true) {
                n = Int(d)
            }
        }
        return n
    }

    private mutating func readSegment(_ seg: LuauTable, index i: Int, env: UIRenderEnv) throws {
        var text: String?
        var color: Color?
        var bold = false
        var weight: Float?
        var italic = false
        var mono = false
        var size: Float?
        var underline: Color?
        var defaultUnderline = false
        var strike: Color?? = nil
        var href: String?

        func flag(_ name: String, _ v: LuauUIBridge.PropValue) throws -> Bool? {
            switch v {
            case .bool(let b): return b
            case .nil: return nil
            case let other:
                throw LuauRuntimeError(value: .string("ui.rich: segment \(i) \(name) must be a boolean, got \(other.typeName)"))
            }
        }

        // Upstream walks every raw key with `lua_rawiter`: the array part's keys are numbers.
        var entries: [(String?, LuauValue)] = seg.array.compactMap { $0.isNil ? nil : (nil, $0) }
        for key in seg.hashOrder {
            guard let v = seg.hash[key], !v.isNil else { continue }
            if case .string(let k) = key {
                entries.append((k, v))
            } else {
                entries.append((nil, v))
            }
        }
        for (key, raw) in entries {
            let v = LuauUIBridge.readPropValue(raw)
            switch key {
            case "text":
                switch v {
                case .str(let s): text = s
                case .num(let n): text = LuauValue.formatNumber(n)
                case let other:
                    throw LuauRuntimeError(value: .string("ui.rich: segment \(i) text must be a string, got \(other.typeName)"))
                }
            case "color":
                switch v {
                case .nil: break
                case .str(let s): color = try env.resolveColor(s)
                case let other:
                    throw LuauRuntimeError(value: .string("ui.rich: segment \(i) color must be a color token or ui.hex(...), got \(other.typeName)"))
                }
            case "bold":
                if let b = try flag("bold", v) { bold = b }
            case "weight":
                if v != .nil {
                    do {
                        weight = try LuauUIValues.weight(env.weights, v)
                    } catch let err as LuauRuntimeError {
                        throw LuauRuntimeError(value: .string("ui.rich: segment \(i) \(err.value.displayString)"))
                    }
                }
            case "italic":
                if let b = try flag("italic", v) { italic = b }
            case "mono":
                if let b = try flag("mono", v) { mono = b }
            case "size":
                if v != .nil {
                    do {
                        size = try LuauUIValues.positive("size", v)
                    } catch let err as LuauRuntimeError {
                        throw LuauRuntimeError(value: .string("ui.rich: segment \(i) \(err.value.displayString)"))
                    }
                }
            case "underline":
                switch v {
                case .bool(true):
                    defaultUnderline = true
                    underline = nil
                case .bool(false), .nil:
                    break
                case .str(let s):
                    underline = try env.resolveColor(s)
                    defaultUnderline = false
                case let other:
                    throw LuauRuntimeError(value: .string("ui.rich: segment \(i) underline must be a boolean or color, got \(other.typeName)"))
                }
            case "strike":
                switch v {
                case .bool(true):
                    strike = .some(nil)
                case .bool(false), .nil:
                    break
                case .str(let s):
                    strike = .some(try env.resolveColor(s))
                case let other:
                    throw LuauRuntimeError(value: .string("ui.rich: segment \(i) strike must be a boolean or color, got \(other.typeName)"))
                }
            case "href":
                switch v {
                case .nil: break
                case .str(let s) where !s.isEmpty: href = s
                case .str:
                    throw LuauRuntimeError(value: .string("ui.rich: segment \(i) href must be a non-empty string"))
                case let other:
                    throw LuauRuntimeError(value: .string("ui.rich: segment \(i) href must be a string, got \(other.typeName)"))
                }
            case let unknown:
                try LuauUIBridge.unknownProp(env: env, node: "rich", name: unknown ?? "(non-string key)")
            }
        }

        guard let segText = text else {
            throw LuauRuntimeError(value: .string("ui.rich: segment \(i) needs a text string"))
        }
        let start = content.utf8.count
        content += segText
        let end = content.utf8.count
        guard start < end else { return }
        let finalWeight = weight ?? (bold ? env.weights[3] : nil)
        if color != nil || finalWeight != nil || italic || mono || size != nil || underline != nil || defaultUnderline {
            var span = Span(start: start, end: end)
            span.color = color
            span.weight = finalWeight
            span.italic = italic
            span.mono = mono
            span.size = size
            span.underline = underline
            spans.append(PendingSpan(span: span, defaultUnderline: defaultUnderline))
        }
        if let strikeColor = strike {
            strikes.append(Strike(start: start, end: end, color: strikeColor))
        }
        if let url = href {
            links.append(LinkRange(start: start, end: end, href: url))
        }
    }

    /// Applies the decoded spans, strikes and links onto `el`, using `defaultColor` for any
    /// segment with `underline = true` and no segment `color`.
    func apply<State>(_ el: El<State>, defaultColor: Color) -> El<State> {
        let resolved: [Span] = spans.map { p in
            var span = p.span
            if p.defaultUnderline {
                span.underline = span.color ?? defaultColor
            }
            return span
        }
        LuauRich.recorder?.record(Applied(content: content, spans: resolved, strikes: strikes, links: links))
        var el = el
        if !resolved.isEmpty {
            el = el.spans(resolved.map(\.richSpan))
        }
        if !strikes.isEmpty {
            el = el.strikes(strikes.map { ($0.start..<$0.end, $0.color) })
        }
        for link in links {
            el = el.link(TextLink(link.start..<link.end, id: link.href).href(link.href))
        }
        return el
    }
}
