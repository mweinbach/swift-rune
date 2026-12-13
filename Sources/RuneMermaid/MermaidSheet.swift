#if !os(WASI) || !RUNE_BROWSER_ASSETS
import Foundation
import Rune

/// Node and edge colours from `style`, `classDef`, `class`, `:::class` and `linkStyle`, and how
/// a user colour adapts to the diagram's theme (`sheet.rs`).

struct NodeStyle: Equatable, Sendable {
    var fill: Color?
    var stroke: Color?
    var color: Color?
    var width: Float?

    static let `default` = NodeStyle()

    func merge(_ over: NodeStyle) -> NodeStyle {
        NodeStyle(
            fill: over.fill ?? fill,
            stroke: over.stroke ?? stroke,
            color: over.color ?? color,
            width: over.width ?? width
        )
    }

    func resolve(against paint: MermaidTheme) -> (fill: Color, border: Color, text: Color) {
        let resolvedFill = fill.map { adaptFill(base: paint.nodeFill, color: $0, darkLift: 0.055, lightDrop: 0.035) } ?? paint.nodeFill
        let dark = paint.nodeFill.toOKLab()[0] < 0.5
        let resolvedBorder = (stroke ?? fill).map { adaptStroke(base: paint.nodeBorder, color: $0, dark: dark) } ?? paint.nodeBorder
        let resolvedText: Color
        if let c = color, abs(c.toOKLab()[0] - resolvedFill.toOKLab()[0]) > 0.35 {
            resolvedText = c
        } else {
            resolvedText = paint.text
        }
        return (resolvedFill, resolvedBorder, resolvedText)
    }
}

struct EdgeStyle: Equatable, Sendable {
    var stroke: Color?
    var width: Float?

    static let `default` = EdgeStyle()

    func merge(_ over: EdgeStyle) -> EdgeStyle {
        EdgeStyle(stroke: over.stroke ?? stroke, width: over.width ?? width)
    }
}

struct StyleSheet: Sendable {
    private var defs: [String: NodeStyle] = [:]
    private var classes: [String: [String]] = [:]
    private var inline: [String: NodeStyle] = [:]

    @discardableResult
    mutating func classDef(_ rest: String) -> Bool {
        let trimmed = rest.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let ws = trimmed.firstIndex(where: \.isWhitespace) else { return false }
        let names = trimmed[..<ws]
        let props = String(trimmed[ws...])
        let st = parseStyleProps(props)
        for name in names.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }).filter({ !$0.isEmpty }) {
            defs[name] = st
        }
        return true
    }

    @discardableResult
    mutating func assignClasses(_ rest: String) -> Bool {
        let trimmed = rest.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let ws = trimmed.firstIndex(where: \.isWhitespace) else { return false }
        let targets = trimmed[..<ws]
        let classesPart = trimmed[ws...]
        let clsList = classesPart.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        for id in targets.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }).filter({ !$0.isEmpty }) {
            for cls in clsList {
                addClass(id, cls)
            }
        }
        return true
    }

    @discardableResult
    mutating func style(_ rest: String) -> Bool {
        let trimmed = rest.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let ws = trimmed.firstIndex(where: \.isWhitespace) else { return false }
        let targets = trimmed[..<ws]
        let props = String(trimmed[ws...])
        let st = parseStyleProps(props)
        for id in targets.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }).filter({ !$0.isEmpty }) {
            addStyle(id, st)
        }
        return true
    }

    mutating func addClass(_ id: String, _ cls: String) {
        guard !id.isEmpty && !cls.isEmpty else { return }
        classes[id, default: []].append(cls)
    }

    mutating func addStyle(_ id: String, _ st: NodeStyle) {
        guard !id.isEmpty else { return }
        let cur = inline[id] ?? .default
        inline[id] = cur.merge(st)
    }

    mutating func stripInline(_ raw: String) -> String? {
        if let range = raw.range(of: ":::") {
            let id = raw[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            let cls = raw[range.upperBound...].trimmingCharacters(in: .whitespaces)
            if id.isEmpty || cls.isEmpty { return nil }
            addClass(id, cls)
            return id
        }
        return raw.trimmingCharacters(in: .whitespaces)
    }

    func get(_ id: String) -> NodeStyle {
        var st = NodeStyle.default
        if let clsList = classes[id] {
            for cls in clsList {
                if let cs = defs[cls] {
                    st = st.merge(cs)
                }
            }
        }
        if let inl = inline[id] {
            st = st.merge(inl)
        }
        return st
    }
}

func adaptFill(base: Color, color c: Color, darkLift: Float, lightDrop: Float) -> Color {
    let baseL = base.toOKLab()[0]
    let dark = baseL < 0.5
    let lab = c.toOKLab()
    let a = lab[1], b = lab[2]
    let chroma = hypotf(a, b)
    if chroma < 0.01 {
        return oklabMix(base, c, 0.2)
    }
    let scale = min(max(chroma * 0.9, 0.032), 0.075) / chroma
    let l = dark ? min(baseL + darkLift, 0.42) : max(baseL - lightDrop, 0.82)
    return Color.fromOKLab([l, a * scale, b * scale, base.a])
}

func adaptStroke(base: Color, color c: Color, dark: Bool) -> Color {
    let lab = c.toOKLab()
    let a = lab[1], b = lab[2]
    let chroma = hypotf(a, b)
    if chroma < 0.01 {
        return oklabMix(base, c, 0.35)
    }
    let scale = min(max(chroma * 1.1, 0.07), 0.13) / chroma
    return Color.fromOKLab([dark ? 0.58 : 0.60, a * scale, b * scale, 1.0])
}

func oklabMix(_ a: Color, _ b: Color, _ t: Float) -> Color {
    let la = a.toOKLab()
    let lb = b.toOKLab()
    return Color.fromOKLab([
        la[0] + (lb[0] - la[0]) * t,
        la[1] + (lb[1] - la[1]) * t,
        la[2] + (lb[2] - la[2]) * t,
        la[3],
    ])
}

func parseStyleProps(_ props: String) -> NodeStyle {
    var out = NodeStyle.default
    for part in props.split(whereSeparator: { $0 == "," || $0 == ";" }) {
        guard let colon = part.firstIndex(of: ":") else { continue }
        let k = part[..<colon].trimmingCharacters(in: .whitespaces)
        var v = part[part.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        if v.hasSuffix("!important") {
            v = String(v.dropLast("!important".count)).trimmingCharacters(in: .whitespaces)
        }
        switch k {
        case "fill": out.fill = parseColorSpec(v)
        case "stroke": out.stroke = parseColorSpec(v)
        case "color": out.color = parseColorSpec(v)
        case "stroke-width":
            if let w = parsePx(v) {
                out.width = min(max(w, 0.0), 5.0)
            }
        default: break
        }
    }
    return out
}

func parseEdgeStyleProps(_ props: String) -> EdgeStyle {
    var out = EdgeStyle.default
    for part in props.split(whereSeparator: { $0 == "," || $0 == ";" }) {
        guard let colon = part.firstIndex(of: ":") else { continue }
        let k = part[..<colon].trimmingCharacters(in: .whitespaces)
        var v = part[part.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        if v.hasSuffix("!important") {
            v = String(v.dropLast("!important".count)).trimmingCharacters(in: .whitespaces)
        }
        switch k {
        case "stroke": out.stroke = parseColorSpec(v)
        case "stroke-width":
            if let w = parsePx(v) {
                out.width = min(max(w, 0.75), 5.0)
            }
        default: break
        }
    }
    return out
}

/// A CSS length in px (`2px`, `2`).
func parsePx(_ v: String) -> Float? {
    var s = v
    if s.hasSuffix("px") {
        s = String(s.dropLast(2))
    }
    s = s.trimmingCharacters(in: .whitespaces)
    guard let w = Float(s), w.isFinite else { return nil }
    return w
}

func parseColorSpec(_ s: String) -> Color? {
    let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.utf8.count <= 9, let color = Color.hex(trimmed) { return color }
    if trimmed.last == ")" {
        let prefix: Int
        if mermaidPrefix(trimmed.utf8, "rgb(") { prefix = 4 }
        else if mermaidPrefix(trimmed.utf8, "rgba(") { prefix = 5 }
        else { return nil }
        var tail = trimmed.dropFirst(prefix).dropLast()
        func channel() -> Float? {
            while !tail.isEmpty {
                let end = tail.firstIndex(of: ",") ?? tail.endIndex
                let raw = tail[..<end]
                tail = tail[end...].dropFirst()
                if let number = Float(raw.trimmingCharacters(in: .whitespacesAndNewlines)) { return number }
            }
            return nil
        }
        func decode(_ value: Float) -> Float {
            RefShader.srgbToLinear(min(max(value / 255, 0), 1))
        }
        guard let r = channel(), let g = channel(), let b = channel() else { return nil }
        return Color(r: decode(r), g: decode(g), b: decode(b), a: min(max(channel() ?? 1, 0), 1))
    }
    guard let lower = mermaidLowerASCII(trimmed, limit: 16) else { return nil }
    let hex: String? = switch lower {
    case "red", "crimson", "salmon", "lightcoral", "pink": "#ef4444"
    case "green", "lightgreen", "palegreen", "emerald", "lime": "#22c55e"
    case "blue", "lightblue", "skyblue", "dodgerblue": "#3b82f6"
    case "yellow", "lightyellow", "gold", "amber", "orange": "#eab308"
    case "purple", "violet", "lavender", "magenta": "#a855f7"
    case "cyan", "aqua", "teal", "turquoise": "#06b6d4"
    case "gray", "grey", "lightgray", "lightgrey", "silver": "#9ca3af"
    default: nil
    }
    return hex.flatMap { Color.hex($0) }
}
#endif
