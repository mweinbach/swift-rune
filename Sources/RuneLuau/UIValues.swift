import Foundation
import Rune

/// Value readers, size/role parsers, and range validators for `ui.*` props (`crates/rune-luau/src/ui/values.rs`).
internal enum LuauUIValues {
    /// A size prop: points, the parent's whole side, or a percentage fraction of the parent's side.
    enum Size: Sendable, Equatable {
        case points(Float)
        case full
        case frac(Float)
    }

    /// Formats a `Double` for error messages matching Rust's `Display` for `f64` (`NaN`, `inf`, `-inf`, or clean decimal).
    private static func formatDouble(_ n: Double) -> String {
        if n.isNaN { return "NaN" }
        if n.isInfinite { return n > 0 ? "inf" : "-inf" }
        return LuauValue.formatNumber(n)
    }

    /// Parses `w` / `h`: points, `"full"`, or a non-negative CSS percentage string like `"40%"`.
    static func parseSize(_ prop: String, _ v: LuauUIBridge.PropValue) throws -> Size {
        switch v {
        case .num(let n):
            return .points(Float(n))
        case .str("full"):
            return .full
        case .str(let s):
            if s.hasSuffix("%") {
                let pct = String(s.dropLast())
                if !pct.isEmpty,
                   !pct.contains(where: { $0.isWhitespace }),
                   let n = Float(pct),
                   n.isFinite,
                   n >= 0.0 {
                    return .frac(n / 100.0)
                }
            }
            throw LuauRuntimeError(
                value: .string("\(prop) must be a number, \"full\", or a percentage like \"40%\", got \"\(s)\"")
            )
        case let other:
            throw LuauRuntimeError(
                value: .string("\(prop) must be a number, \"full\", or a percentage like \"40%\", got \(other.typeName)")
            )
        }
    }

    /// Finite `Float` prop value.
    static func finite(_ prop: String, _ v: LuauUIBridge.PropValue) throws -> Float {
        switch v {
        case .num(let n) where n.isFinite:
            return Float(n)
        case .num(let n):
            throw LuauRuntimeError(value: .string("\(prop) must be a finite number, got \(formatDouble(n))"))
        case let other:
            throw LuauRuntimeError(value: .string("\(prop) must be a number, got \(other.typeName)"))
        }
    }

    /// Non-negative finite `Float` prop value.
    static func nonNeg(_ prop: String, _ v: LuauUIBridge.PropValue) throws -> Float {
        switch v {
        case .num(let n) where n.isFinite && n >= 0.0:
            return Float(n)
        case .num(let n):
            throw LuauRuntimeError(value: .string("\(prop) must be a non-negative finite number, got \(formatDouble(n))"))
        case let other:
            throw LuauRuntimeError(value: .string("\(prop) must be a number, got \(other.typeName)"))
        }
    }

    /// Positive finite `Float` prop value.
    static func positive(_ prop: String, _ v: LuauUIBridge.PropValue) throws -> Float {
        switch v {
        case .num(let n) where n.isFinite && n > 0.0:
            return Float(n)
        case .num(let n):
            throw LuauRuntimeError(value: .string("\(prop) must be a positive finite number, got \(formatDouble(n))"))
        case let other:
            throw LuauRuntimeError(value: .string("\(prop) must be a number, got \(other.typeName)"))
        }
    }

    /// Non-negative whole-number `Int` prop value (such as `maxLines`).
    static func nonNegInt(_ prop: String, _ v: LuauUIBridge.PropValue) throws -> Int {
        switch v {
        case .num(let n) where n.isFinite && n >= 0.0 && n.truncatingRemainder(dividingBy: 1.0) == 0.0 && n <= Double(UInt32.max):
            return Int(n)
        case .num(let n):
            throw LuauRuntimeError(value: .string("\(prop) must be a non-negative integer, got \(formatDouble(n))"))
        case let other:
            throw LuauRuntimeError(value: .string("\(prop) must be a non-negative integer, got \(other.typeName)"))
        }
    }

    /// Positive whole-number `Int` prop value (such as `cols`).
    static func posInt(_ prop: String, _ v: LuauUIBridge.PropValue) throws -> Int {
        switch v {
        case .num(let n) where n.isFinite && n >= 1.0 && n.truncatingRemainder(dividingBy: 1.0) == 0.0 && n <= Double(UInt32.max):
            return Int(n)
        case .num(let n):
            throw LuauRuntimeError(value: .string("\(prop) must be a positive integer, got \(formatDouble(n))"))
        case let other:
            throw LuauRuntimeError(value: .string("\(prop) must be a positive integer, got \(other.typeName)"))
        }
    }

    /// Reads an `{ x, y }` table, falling back to `defaultValue` for omitted (`nil`) axes and
    /// throwing a prop error when a present axis is not a finite number.
    static func xyPair(_ table: LuauTable, prop: String, defaultValue: (Float, Float)) throws -> (Float, Float) {
        func readAxis(_ axis: String, fallback: Float) throws -> Float {
            let raw = table.rawGet(axis)
            switch raw {
            case .nil:
                return fallback
            case .number(let n):
                if n.isFinite {
                    return Float(n)
                }
                throw LuauRuntimeError(value: .string("\(prop).\(axis) must be a finite number, got \(formatDouble(n))"))
            default:
                throw LuauRuntimeError(value: .string("\(prop).\(axis) must be a finite number, got \(raw.typeName)"))
            }
        }
        let x = try readAxis("x", fallback: defaultValue.0)
        let y = try readAxis("y", fallback: defaultValue.1)
        return (x, y)
    }

    /// Parses a `weight` prop (`"regular"`, `"medium"`, `"semibold"`, `"bold"`, or a positive
    /// number) against the script's four theme weights (`values.rs::weight`, upstream 89c85b2aa).
    static func weight(_ weights: [Float], _ v: LuauUIBridge.PropValue) throws -> Float {
        switch v {
        case .str("regular"): return weights[0]
        case .str("medium"): return weights[1]
        case .str("semibold"): return weights[2]
        case .str("bold"): return weights[3]
        case .num(let n) where n.isFinite && n > 0.0: return Float(n)
        case let other:
            throw LuauRuntimeError(value: .string("weight must be regular, medium, semibold, bold or a positive number, got \(other.typeName)"))
        }
    }

    /// Parses `textAlign` (`"start"`, `"center"`, `"end"`) (`values.rs::text_align`).
    static func textAlign(_ v: LuauUIBridge.PropValue) throws -> TextAlign {
        switch v {
        case .str("start"): return .leading
        case .str("center"): return .center
        case .str("end"): return .trailing
        case let other:
            throw LuauRuntimeError(value: .string("textAlign must be start, center or end, got \(other.typeName)"))
        }
    }

    /// Parses `helpSide` (`"top"`, `"left"`, `"right"`); anything else keeps the default side
    /// (`values.rs::help_side`).
    static func helpSide(_ v: LuauUIBridge.PropValue) -> Side? {
        switch v {
        case .str("top"): return .top
        case .str("left"): return .left
        case .str("right"): return .right
        default: return nil
        }
    }

    /// Maps an HTML `dir` value to `Rune.Direction` (`values.rs::dir`).
    static func dir(_ s: String) -> Direction? {
        switch s {
        case "ltr": return .ltr
        case "rtl": return .rtl
        case "auto": return .auto
        default: return nil
        }
    }

    /// Applies `align` (`"start"`, `"center"`, `"end"`, `"stretch"`) (`values.rs::apply_align`).
    static func applyAlign<State>(_ el: El<State>, _ v: LuauUIBridge.PropValue) throws -> El<State> {
        switch v {
        case .str("start"): return el.itemsStart()
        case .str("center"): return el.itemsCenter()
        case .str("end"): return el.itemsEnd()
        case .str("stretch"): return el.itemsStretch()
        case let other:
            throw LuauRuntimeError(value: .string("align must be start, center, end or stretch, got \(other.typeName)"))
        }
    }

    /// Applies `justify` (`"start"`, `"center"`, `"end"`, `"between"`) (`values.rs::apply_justify`).
    static func applyJustify<State>(_ el: El<State>, _ v: LuauUIBridge.PropValue) throws -> El<State> {
        switch v {
        case .str("start"): return el.justifyStart()
        case .str("center"): return el.justifyCenter()
        case .str("end"): return el.justifyEnd()
        case .str("between"): return el.justifyBetween()
        case let other:
            throw LuauRuntimeError(value: .string("justify must be start, center, end or between, got \(other.typeName)"))
        }
    }

    /// Maps a WAI-ARIA role name to the canonical static role string `El.role(_:)` expects.
    static func role(_ s: String) -> String? {
        switch s {
        case "none", "group", "region", "button", "link", "switch", "checkbox", "radio",
             "tab", "tablist", "list", "listitem", "heading", "img", "status", "timer",
             "alert", "slider", "spinbutton", "textbox", "progressbar", "dialog",
             "combobox", "tooltip":
            return s
        default:
            return nil
        }
    }

    /// Maps a CSS `cursor` keyword to `Rune.Cursor`.
    static func cursor(_ s: String) -> Cursor? {
        switch s {
        case "default": return .default
        case "pointer": return .pointer
        case "text": return .text
        case "grab": return .grab
        case "grabbing": return .grabbing
        case "not-allowed": return .notAllowed
        case "move": return .move
        case "all-scroll": return .allScroll
        case "col-resize": return .resizeColumn
        case "row-resize": return .resizeRow
        case "ew-resize": return .resizeEw
        case "ns-resize": return .resizeNs
        case "nwse-resize": return .resizeNwse
        case "nesw-resize": return .resizeNesw
        case "n-resize": return .resizeN
        case "e-resize": return .resizeE
        case "s-resize": return .resizeS
        case "w-resize": return .resizeW
        case "alias": return .alias
        case "copy": return .copy
        case "crosshair": return .crosshair
        case "cell": return .cell
        case "zoom-in": return .zoomIn
        case "zoom-out": return .zoomOut
        case "wait": return .wait
        default: return nil
        }
    }
}
