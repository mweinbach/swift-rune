import Foundation
import Rune

/// Geometry for plain rectangles in Mermaid flowcharts. Padding is per side.
/// Node spacing separates peers and rank spacing separates successive levels.
public struct FlowchartGeometry: Sendable, Hashable {
    public private(set) var rectMinSize = Vec2(60, 36)
    public private(set) var rectPadding = Vec2(14, 8)
    public private(set) var rectRadius: Float = 3
    public private(set) var nodeSpacing: Float = 36
    public private(set) var rankSpacing: Float = 44

    public init() {}
    public static let `default` = Self()

    private static func metric(_ value: Float, limit: Float) -> Float {
        value.isFinite && value > 0 ? min(value, limit) : 0
    }

    public func rectMinSize(_ size: Vec2) -> Self {
        var copy = self
        copy.rectMinSize = Vec2(Self.metric(size.x, limit: 4096), Self.metric(size.y, limit: 4096))
        return copy
    }

    public func rectPadding(_ padding: Vec2) -> Self {
        var copy = self
        copy.rectPadding = Vec2(Self.metric(padding.x, limit: 1024), Self.metric(padding.y, limit: 1024))
        return copy
    }

    public func rectRadius(_ radius: Float) -> Self {
        var copy = self
        copy.rectRadius = Self.metric(radius, limit: 2048)
        return copy
    }

    public func nodeSpacing(_ points: Float) -> Self {
        var copy = self
        copy.nodeSpacing = Self.metric(points, limit: 2048)
        return copy
    }

    public func rankSpacing(_ points: Float) -> Self {
        var copy = self
        copy.rankSpacing = Self.metric(points, limit: 2048)
        return copy
    }
}

/// Colors and typography used to draw a Mermaid diagram (`rune_mermaid::DiagramStyle`).
public struct MermaidTheme: Hashable, Sendable {
    public var text: Color
    public var muted: Color
    public var surface: Color
    public var surfaceBorder: Color
    public var nodeFill: Color
    public var nodeBorder: Color
    public var line: Color
    public var clusterFill: Color
    public var noteFill: Color
    public var noteBorder: Color
    public var font: TextStyle
    public var maxWidth: Float
    /// Minimum scale factor when shrinking a wide diagram to `maxWidth`.
    public internal(set) var minScale: Float
    /// Maximum parsed items (400 by default, clamped to `1...1_500`).
    public internal(set) var maxItems: Int
    public private(set) var analyticFills = false
    public private(set) var pathBudget = PathBudget.default
    public private(set) var flowchart = FlowchartGeometry.default

    public func flowchartGeometry(_ geometry: FlowchartGeometry) -> Self {
        var copy = self
        copy.flowchart = geometry
        return copy
    }

    public init(
        text: Color,
        muted: Color,
        surface: Color,
        surfaceBorder: Color,
        nodeFill: Color,
        nodeBorder: Color,
        line: Color,
        clusterFill: Color,
        noteFill: Color,
        noteBorder: Color,
        font: TextStyle = TextStyle(size: 13.0, weight: 400.0).lh(18.0),
        maxWidth: Float = 680.0,
        minScale: Float = 0.75,
        maxItems: Int = 400
    ) {
        self.text = text
        self.muted = muted
        self.surface = surface
        self.surfaceBorder = surfaceBorder
        self.nodeFill = nodeFill
        self.nodeBorder = nodeBorder
        self.line = line
        self.clusterFill = clusterFill
        self.noteFill = noteFill
        self.noteBorder = noteBorder
        self.font = font
        self.maxWidth = maxWidth
        self.minScale = min(max(minScale, 0.0), 1.0)
        self.maxItems = min(max(maxItems, 1), MermaidLimits.maxItemsCeiling)
    }

    /// Neutral light or dark colors derived from Rune's core tokens.
    public static func neutral(dark: Bool) -> MermaidTheme {
        let t = Tok.theme(dark: dark)
        return MermaidTheme(
            text: t.text,
            muted: t.textSecondary,
            surface: t.bg,
            surfaceBorder: t.separator,
            nodeFill: t.card,
            nodeBorder: t.text.alpha(dark ? 0.16 : 0.18),
            line: t.text.alpha(0.5),
            clusterFill: t.text.alpha(dark ? 0.035 : 0.03),
            noteFill: oklcha(dark ? 0.3 : 0.95, 0.04, 80.0, 1.0),
            noteBorder: oklch(dark ? 0.4 : 0.85, 0.08, 80.0),
            font: TextStyle(size: 13.0, weight: 400.0).lh(18.0),
            maxWidth: 680.0,
            minScale: 0.75,
            maxItems: MermaidLimits.maxItems
        )
    }

    /// The least a diagram wider than `maxWidth` shrinks to (0.75 by default).
    /// `0.0` always fits the whole diagram in.
    public func minScale(_ k: Float) -> MermaidTheme {
        var copy = self
        copy.minScale = min(max(k, 0.0), 1.0)
        return copy
    }

    /// Maximum parsed items (such as nodes, edges and subgraphs) before rendering returns
    /// `nil` / `MermaidError.itemLimitExceeded` (400 by default, clamped to `1...1_500`).
    /// Diagram directives cannot raise this cap.
    public func maxItems(_ limit: Int) -> MermaidTheme {
        var copy = self
        copy.maxItems = min(max(limit, 1), MermaidLimits.maxItemsCeiling)
        return copy
    }

    /// Preserve Bézier curves for supported node fills. Defaults to sampled fills.
    /// Oversized or unsupported paths still render with triangulated geometry.
    public func analyticFills(_ enabled: Bool) -> MermaidTheme {
        var copy = self
        copy.analyticFills = enabled
        return copy
    }

    /// Limit curve complexity and projected area when analytic fills are enabled.
    public func pathBudget(_ budget: PathBudget) -> MermaidTheme {
        var copy = self
        copy.pathBudget = budget
        return copy
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(text)
        hasher.combine(muted)
        hasher.combine(surface)
        hasher.combine(surfaceBorder)
        hasher.combine(nodeFill)
        hasher.combine(nodeBorder)
        hasher.combine(line)
        hasher.combine(clusterFill)
        hasher.combine(noteFill)
        hasher.combine(noteBorder)
        hasher.combine(font)
        let bits: UInt32 = maxWidth == 0.0 ? 0 : (maxWidth.isNaN ? Float.nan.bitPattern : maxWidth.bitPattern)
        hasher.combine(bits)
        hasher.combine(minScale.bitPattern)
        hasher.combine(maxItems)
        hasher.combine(analyticFills)
        hasher.combine(pathBudget)
        hasher.combine(flowchart)
    }
}

/// Alias matching upstream `DiagramStyle`.
public typealias DiagramStyle = MermaidTheme

/// What hovering a flowchart, state, or class diagram node lights up.
public enum MermaidHover: Hashable, Sendable {
    /// Nothing.
    case off
    /// The edges in and out of it, with their labels.
    case edges
    /// Its edges, its outline, and the outlines of the nodes they reach.
    case neighbours
}

/// Alias matching upstream `Hover`.
public typealias Hover = MermaidHover

/// A diagram's title and drawing without its card, for a viewer that frames and scales it itself.
public struct MermaidDrawing<State> {
    public var el: El<State>
    public var size: Vec2
    public var surface: Color
    public var surfaceBorder: Color
    let shared: MermaidScenes.Shared?
    let style: MermaidTheme?

    public init(el: El<State>, size: Vec2, surface: Color, surfaceBorder: Color) {
        self.el = el
        self.size = size
        self.surface = surface
        self.surfaceBorder = surfaceBorder
        self.shared = nil
        self.style = nil
    }

    init(el: El<State>, size: Vec2, shared: MermaidScenes.Shared, style: MermaidTheme) {
        self.el = el
        self.size = size
        self.surface = style.surface
        self.surfaceBorder = style.surfaceBorder
        self.shared = shared
        self.style = style
    }

    /// Serializes this already-laid-out diagram (including its fitted scale, title, paths, and
    /// measured `<text>` labels) as a static, self-contained framed-card SVG document.
    public func toSvg() -> String {
        guard let shared, let style else { return "" }
        return shared.svg(style, framed: true)
    }

    /// Like `toSvg()`, without the surrounding surface card frame or card padding.
    public func toSvgBare() -> String {
        guard let shared, let style else { return "" }
        return shared.svg(style, framed: false)
    }
}

/// Alias matching upstream `Drawing`.
public typealias Drawing<State> = MermaidDrawing<State>

// MARK: - Shared Limits & Label Cleaning

enum MermaidLimits {
    /// Default item cap: diagrams bigger than this are left as source unless a caller opts in via `maxItems(_:)`.
    static let maxItems = 400
    /// Hard upper bound for `DiagramStyle.maxItems(_:)` so synchronous UI-thread layout stays bounded.
    static let maxItemsCeiling = 1_500
    /// How deep subgraphs, composite states, frames, and other blocks may nest.
    static let maxDepth = 8
}

#if !os(WASI) || !RUNE_BROWSER_ASSETS
/// Strips one pair of surrounding `"..."` quotes (unescaping `\"`), then runs `clean`.
func cleanQuoted(_ s: String) -> String {
    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    if t.count >= 2, t.hasPrefix("\""), t.hasSuffix("\"") {
        let inner = String(t.dropFirst().dropLast())
        return clean(inner.replacingOccurrences(of: "\\\"", with: "\""))
    }
    return clean(t)
}

/// The first word of a statement, split at whitespace or `:` (`subgraph` in
/// `subgraph one[One]`).
func keyword(_ s: String) -> Substring {
    if let idx = s.firstIndex(where: { $0.isWhitespace || $0 == ":" }) {
        return s[..<idx]
    }
    return s[...]
}

/// A `title` statement's text, cleaned; `nil` when it says nothing.
func parseTitleRest(_ s: String) -> String? {
    let t = cleanQuoted(String(s.dropFirst("title".count)).trimmingCharacters(in: .whitespaces))
    return t.isEmpty ? nil : t
}

/// The grammar's keywords are ASCII. Never case-fold the identifier or label
/// following a keyword, even when it is long or contains non-ASCII text.
func mermaidPrefix<Bytes: Collection>(_ bytes: Bytes, _ lowercase: String) -> Bool where Bytes.Element == UInt8 {
    bytes.starts(with: lowercase.utf8) { byte, expected in
        (byte >= 65 && byte <= 90 ? byte + 32 : byte) == expected
    }
}

func mermaidLowerASCII(_ text: String, limit: Int) -> String? {
    guard text.utf8.count <= limit else { return nil }
    var uppercase = false
    for byte in text.utf8 {
        guard byte < 128 else { return nil }
        if byte >= 65 && byte <= 90 { uppercase = true }
    }
    return uppercase ? text.lowercased() : text
}

/// Mermaid label markup to plain text, including HTML breaks, escaped
/// newlines, entity codes and markdown-string backticks.
func clean(_ s: String) -> String {
    let text = s.trimmingCharacters(in: .whitespacesAndNewlines)
    var bytes = text.utf8[...]
    if bytes.count >= 2, bytes.first == UInt8(ascii: "`"), bytes.last == UInt8(ascii: "`") {
        let inner = bytes.dropFirst().dropLast()
        if !inner.contains(UInt8(ascii: "`")) { bytes = inner }
    }
    var plain: [UInt8] = []
    plain.reserveCapacity(bytes.count)
    while let i = bytes.firstIndex(where: {
        $0 == UInt8(ascii: "<") || $0 == UInt8(ascii: "#") ||
        $0 == UInt8(ascii: "&") || $0 == UInt8(ascii: "\\")
    }) {
        plain.append(contentsOf: bytes[..<i])
        bytes = bytes[i...]
        let (value, count): (UInt8, Int)
        if mermaidPrefix(bytes, "<br>") {
            (value, count) = (UInt8(ascii: "\n"), 4)
        } else if mermaidPrefix(bytes, "<br/>") {
            (value, count) = (UInt8(ascii: "\n"), 5)
        } else if mermaidPrefix(bytes, "<br />") {
            (value, count) = (UInt8(ascii: "\n"), 6)
        } else if bytes.starts(with: "\\n".utf8) {
            (value, count) = (UInt8(ascii: "\n"), 2)
        } else if bytes.starts(with: "#quot;".utf8) || bytes.starts(with: "&quot;".utf8) {
            (value, count) = (UInt8(ascii: "\""), 6)
        } else if bytes.starts(with: "#59;".utf8) {
            (value, count) = (UInt8(ascii: ";"), 4)
        } else if bytes.starts(with: "#35;".utf8) {
            (value, count) = (UInt8(ascii: "#"), 4)
        } else if bytes.starts(with: "&amp;".utf8) {
            (value, count) = (UInt8(ascii: "&"), 5)
        } else if bytes.starts(with: "&lt;".utf8) {
            (value, count) = (UInt8(ascii: "<"), 4)
        } else if bytes.starts(with: "&gt;".utf8) {
            (value, count) = (UInt8(ascii: ">"), 4)
        } else if bytes.starts(with: "&apos;".utf8) || bytes.starts(with: "#apos;".utf8) {
            (value, count) = (UInt8(ascii: "'"), 6)
        } else {
            (value, count) = (bytes[i], 1)
        }
        plain.append(value)
        bytes = bytes.dropFirst(count)
    }
    plain.append(contentsOf: bytes)

    // Rust lines() omits the single empty line after the last newline.
    var result = ""
    result.reserveCapacity(plain.count)
    var start = 0
    while start < plain.count {
        let end = plain[start...].firstIndex(of: UInt8(ascii: "\n")) ?? plain.count
        if start > 0 { result.append("\n") }
        result += String(decoding: plain[start..<end], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        start = end + 1
    }
    return result
}

// MARK: - Lexing & Statement Splitting

/// What follows keyword `w` and a space (or end of string), trimmed.
func word(_ l: String, _ w: String) -> String? {
    guard l.hasPrefix(w) else { return nil }
    let rest = l.dropFirst(w.count)
    guard rest.isEmpty || rest.first?.isWhitespace == true else { return nil }
    return rest.trimmingCharacters(in: .whitespaces)
}

/// Splits a line at `;` outside quotes and brackets (and never at an HTML entity's `;`).
func statements(_ line: String) -> [String] {
    var out: [String] = []
    var start = line.startIndex
    var quoted = false
    var escaped = false
    var brackets = 0

    var idx = line.startIndex
    while idx < line.endIndex {
        let c = line[idx]
        if escaped {
            escaped = false
        } else if quoted {
            if c == "\\" { escaped = true }
            else if c == "\"" { quoted = false }
        } else {
            switch c {
            case "\"":
                quoted = true
            case "[", "(", "{":
                brackets += 1
            case "]", ")", "}":
                brackets = max(0, brackets - 1)
            case ";" where brackets == 0:
                out.append(String(line[start..<idx]))
                start = line.index(after: idx)
            default:
                break
            }
        }
        idx = line.index(after: idx)
    }
    out.append(String(line[start...]))
    return out
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty && !$0.hasPrefix("%%") }
}

/// Character cursor over one statement (`Cur` in upstream).
struct StringScanner {
    let s: String
    var i: String.Index

    init(_ s: String) {
        self.s = s
        self.i = s.startIndex
    }

    var rest: Substring { s[i...] }
    var done: Bool { i >= s.endIndex }

    func peek() -> Character? {
        done ? nil : s[i]
    }

    func peek2() -> Character? {
        guard !done else { return nil }
        let next = s.index(after: i)
        return next < s.endIndex ? s[next] : nil
    }

    mutating func bump() {
        if !done {
            i = s.index(after: i)
        }
    }

    mutating func eat(_ token: String) -> Bool {
        if rest.hasPrefix(token) {
            i = s.index(i, offsetBy: token.count)
            return true
        }
        return false
    }

    mutating func skipWS() {
        while let c = peek(), c.isWhitespace {
            bump()
        }
    }
}
#endif
