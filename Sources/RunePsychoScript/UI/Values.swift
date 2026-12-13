// rune-psychoscript/src/ui/atoms.rs and ui/values.rs
import Rune

public func propNames() -> [String] { ScriptProp.allCases.map(\.rawValue) }

enum ScriptProp: String, CaseIterable {
    case key, w, h, minW, minH, maxW, maxH, grow, shrink, pad, px, py, pt, pr, pb, pl, m, mx, my, mt, mr
    case mb, ml, opacity, role, label, help, gap, align, justify, center, wrap, fill, hover, press
    case border, borderWidth, radius, clip, scrollY, scrollX, stickBottom, onPress, menuTrigger, color
    case size, weight, lineHeight, tracking, mono, tabular, noWrap, truncate, selectable, textAlign
    case count, estimatedRowHeight, version, renderRow, rowKey, rowVersions, onVisibleRows
    case scrollToIndex, onHover, onMiddlePress, onDrag, onLink, onScroll, hoverTransition, hoverGroup
    case hoverGroupColor, revealOnHover, corners, pin, shadow, selected, focusable, disabled, helpSide
    case helpOpen, fadeOut, dir, cursor, maxLines, matched, matchedCrop, pressScale, scale, rotate
    case origin, offset, outline, outlineWidth, raise, cols, aspect, enter, exit, layout, dragAxis
    case pressOffset, bounce, loop, gradient, angle, radial, cx, cy
}

private let cursors: [String: Cursor] = [
    "default": .default, "pointer": .pointer, "text": .text,
    "grab": .grab, "grabbing": .grabbing, "not-allowed": .notAllowed,
    "move": .move, "all-scroll": .allScroll, "col-resize": .resizeColumn,
    "row-resize": .resizeRow, "ew-resize": .resizeEw, "ns-resize": .resizeNs,
    "nwse-resize": .resizeNwse, "nesw-resize": .resizeNesw, "n-resize": .resizeN,
    "e-resize": .resizeE, "s-resize": .resizeS, "w-resize": .resizeW,
    "alias": .alias, "copy": .copy, "crosshair": .crosshair,
    "cell": .cell, "zoom-in": .zoomIn, "zoom-out": .zoomOut,
    "wait": .wait,
]

struct ScriptValue {
    let ctx: HostCtx
    let name: String
    let raw: Val
    init(_ ctx: HostCtx, _ name: String, _ raw: Val) {
        self.ctx = ctx
        self.name = name
        self.raw = raw
    }
    var kind: String { ctx.valueName(raw) }
    var actual: String { raw.asF64.map(scriptNumber) ?? kind }
    func expected(_ what: String) -> JsError { .runtime("\(name) must be \(what), got \(kind)") }
    func string() throws -> String {
        guard let s = ctx.asStr(raw) else { throw expected("a string") }
        return s
    }
    func flag() throws -> Bool {
        if raw.isNullish { return false }
        guard let b = raw.asBool else { throw expected("a boolean") }
        return b
    }
    func number(positive: Bool = false, nonNegative: Bool = false) throws -> Float {
        guard let n = raw.asF64 else { throw expected("a number") }
        guard n.isFinite, Float(n).isFinite, !positive || n > 0, !nonNegative || n >= 0 else {
            let sign = positive ? "positive " : nonNegative ? "non-negative " : ""
            throw JsError.runtime("\(name) must be a \(sign)finite number, got \(scriptNumber(n))")
        }
        return Float(n)
    }
    func integer(positive: Bool = false) throws -> Int {
        guard let n = raw.asU32, let i = Int(exactly: n), !positive || i > 0 else {
            throw JsError.runtime("\(name) must be a \(positive ? "positive" : "non-negative") integer, got \(actual)")
        }
        return i
    }
    func weight(_ weights: [Float]) throws -> Float {
        if let s = ctx.asStr(raw), let i = ["regular", "medium", "semibold", "bold"].firstIndex(of: s),
           weights.indices.contains(i) { return weights[i] }
        if let n = raw.asF64, Float(n).isFinite, n > 0 { return Float(n) }
        throw expected("regular, medium, semibold, bold, or a positive number")
    }
    func color(_ env: ScriptEnvironment) throws -> Color {
        guard let s = ctx.asStr(raw) else { throw expected("a color token or ui.hex(...)") }
        return try env.resolve(s)
    }
    func cursor() throws -> Cursor {
        let s = try string()
        guard let cursor = cursors[s] else { throw JsError.runtime("unknown cursor \(s)") }
        return cursor
    }
    func size<State>(_ e: El<State>, horizontal: Bool) throws -> El<State> {
        if raw.asF64 != nil { return try horizontal ? e.w(number()) : e.h(number()) }
        let value = ctx.asStr(raw)
        if value == "full" { return horizontal ? e.wFull() : e.hFull() }
        if let value, value.hasSuffix("%"), let n = Float(value.dropLast()), n.isFinite, n >= 0 {
            return horizontal ? e.wFrac(n / 100) : e.hFrac(n / 100)
        }
        let bad = value.map { String(reflecting: $0) } ?? kind
        throw JsError.runtime("\(name) must be a number, \"full\", or a percentage like \"40%\", got \(bad)")
    }
    func component(_ value: Val?, axis: String? = nil) throws -> Float? {
        guard let value, !value.isNullish else { return nil }
        guard let n = value.asF64, Float(n).isFinite else {
            let prefix = axis.map { "\(name).\($0) must be" } ?? "expected"
            throw JsError.runtime("\(prefix) a finite number, got \(value.asF64.map(scriptNumber) ?? ctx.typeName(value))")
        }
        return Float(n)
    }
    func pair(default initial: Float) throws -> Vec2 {
        guard ctx.isPlainObject(raw) else { throw expected("an object or array") }
        return try Vec2(component(ctx.objGetStr(raw, "x"), axis: "x") ?? initial,
                        component(ctx.objGetStr(raw, "y"), axis: "y") ?? initial)
    }
}
