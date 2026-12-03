import Foundation
import Rune
import RuneMotion

/// `ui.*` props that ride on `El`'s motion and paint builders: `gradient` (with `angle`, `radial`,
/// `cx`, `cy`), `loop`, `bounce` and a `hoverTransition` in seconds
/// (`crates/rune-luau/src/ui/effects.rs`, upstream 89c85b2aa).
internal enum LuauEffects {
    /// The most stops `El.linearGradient` and `El.radialGradient` take.
    static let maxStops = 16

    /// The longest `hoverTransition` in seconds: past it a hover would never visibly land.
    static let maxHoverSeconds: Double = 60.0

    /// A gradient's shape, as its props give it.
    enum Geometry: Sendable, Equatable {
        /// `angle` in degrees, CSS's convention.
        case linear(angle: Float)
        /// Centre in normalized node coordinates, radius in points.
        case radial(center: (Float, Float), radius: Float)

        static func == (lhs: Geometry, rhs: Geometry) -> Bool {
            switch (lhs, rhs) {
            case let (.linear(a), .linear(b)):
                return a == b
            case let (.radial(c1, r1), .radial(c2, r2)):
                return c1.0 == c2.0 && c1.1 == c2.1 && r1 == r2
            default:
                return false
            }
        }
    }

    /// `gradient` and the props that shape it, applied once the whole table is read.
    struct Gradient: Sendable, Equatable {
        var colors: [Color] = []
        /// `angle`, in degrees (CSS: `0` bottom-to-top, `90` left-to-right, `180` top-to-bottom).
        var angle: Float?
        /// `radial`, the radius in points: a radial gradient instead of a linear one.
        var radial: Float?
        var cx: Float?
        var cy: Float?

        mutating func setAngle(_ deg: Float) { angle = deg }
        mutating func setRadial(_ radius: Float) { radial = radius }
        mutating func setCx(_ x: Float) { cx = x }
        mutating func setCy(_ y: Float) { cy = y }

        /// Reads `gradient = { "#a", "#b", ... }`: 2 to 16 colours, spread evenly.
        mutating func readColors(_ table: LuauTable, env: UIRenderEnv) throws {
            let len = table.rawLength
            guard (2...LuauEffects.maxStops).contains(len) else {
                throw LuauRuntimeError(value: .string("gradient takes 2 to \(LuauEffects.maxStops) colours, got \(len)"))
            }
            var out: [Color] = []
            out.reserveCapacity(len)
            for i in 1...len {
                switch LuauUIBridge.readPropValue(table.rawGet(.number(Double(i)))) {
                case .str(let s):
                    out.append(try env.resolveColor(s))
                case let other:
                    throw LuauRuntimeError(value: .string("gradient[\(i)] must be a color token or ui.hex(...), got \(other.typeName)"))
                }
            }
            colors = out
        }

        /// What `apply` paints: radial when `radial` is set (centred on `cx`, `cy`, `0.5` each by
        /// default), else linear at `angle` degrees (`180`, top to bottom, by default). `nil`
        /// without colours, so `angle`, `radial`, `cx` and `cy` alone paint nothing.
        var geometry: Geometry? {
            guard !colors.isEmpty else { return nil }
            if let radius = radial {
                return .radial(center: (cx ?? 0.5, cy ?? 0.5), radius: radius)
            }
            return .linear(angle: angle ?? 180.0)
        }

        /// Paints the gradient over `el`'s fill, its colours spread evenly from the first stop to
        /// the last.
        func apply<State>(_ el: El<State>) -> El<State> {
            guard let geometry else { return el }
            LuauEffects.recorder?.record(geometry, colors)
            let last = Float(colors.count - 1)
            let stops = colors.enumerated().map { i, c in GradientStop(c, at: Float(i) / last) }
            switch geometry {
            case let .radial(center, radius):
                return el.radialGradient(center: Vec2(center.0, center.1), radius: .pixels(radius), stops: stops)
            case let .linear(angle):
                return el.linearGradient(angle: angle * .pi / 180.0, stops: stops)
            }
        }
    }

    /// Every gradient `Gradient.apply` painted while a recorder is bound, for tests: Rune has no
    /// public read of an element's gradient (upstream's `#[cfg(test)] APPLIED`).
    final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [(Geometry, [Color])] = []

        init() {}

        func record(_ geometry: Geometry, _ colors: [Color]) {
            lock.lock()
            defer { lock.unlock() }
            entries.append((geometry, colors))
        }

        var applied: [(Geometry, [Color])] {
            lock.lock()
            defer { lock.unlock() }
            return entries
        }
    }

    @TaskLocal static var recorder: Recorder?

    /// Rust `{:?}` for a `&str`: quoted with quotes and backslashes escaped.
    private static func debugQuoted(_ s: String) -> String {
        var out = "\""
        for ch in s {
            switch ch {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            case "\r": out += "\\r"
            default: out.append(ch)
            }
        }
        return out + "\""
    }

    /// Rust `Display` for an `f64`.
    static func formatDouble(_ n: Double) -> String {
        if n.isNaN { return "NaN" }
        if n.isInfinite { return n > 0 ? "inf" : "-inf" }
        return LuauValue.formatNumber(n)
    }

    /// Rust's `f64::from_str`: decimal digits, an optional sign and exponent, or `inf`/`infinity`/`nan`.
    private static func parseF64(_ raw: String) -> Double? {
        let lower = raw.lowercased()
        let body = lower.hasPrefix("+") || lower.hasPrefix("-") ? String(lower.dropFirst()) : lower
        let negative = lower.hasPrefix("-")
        switch body {
        case "inf", "infinity": return negative ? -.infinity : .infinity
        case "nan": return .nan
        default: break
        }
        guard !body.isEmpty,
              body.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == "." || $0 == "e" || $0 == "+" || $0 == "-") }),
              body.first != "e"
        else { return nil }
        return Double(lower)
    }

    /// `loop = "spin:<s>" | "slide:<s>:<dx>:<dy>" | "blink:<s>:<low>"`: a turn every `s` seconds;
    /// a sweep to `(dx, dy)` fractions of the node's own size; or opacity dipping to `low` and back.
    static func parseLoop(_ s: String) throws -> LoopSpec {
        let quoted = debugQuoted(s)
        var parts = s.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        let kind = parts.isEmpty ? "" : parts.removeFirst()
        var nums: [Double] = []
        for p in parts {
            guard let n = parseF64(p.trimmingCharacters(in: .whitespaces)) else {
                throw LuauRuntimeError(value: .string("loop \(quoted): \(debugQuoted(p)) is not a number"))
            }
            nums.append(n)
        }
        func period() throws -> Double {
            if let p = nums.first, p.isFinite, p > 0.0 { return p }
            throw LuauRuntimeError(value: .string("loop \(quoted): the period must be positive seconds"))
        }
        func finite(_ n: Double) throws -> Float {
            if n.isFinite { return Float(n) }
            throw LuauRuntimeError(value: .string("loop \(quoted): \(formatDouble(n)) is not finite"))
        }
        switch (kind, nums.count) {
        case ("spin", 1):
            return .rotation(period: try period())
        case ("slide", 3):
            let p = try period()
            return .slide(period: p, from: Vec2(0.0, 0.0), to: Vec2(try finite(nums[1]), try finite(nums[2])))
        case ("blink", 2):
            let low = nums[1]
            guard low >= 0.0 && low <= 1.0 else {
                throw LuauRuntimeError(value: .string("loop \(quoted): low must be between 0 and 1"))
            }
            return .opacity(period: try period(), delay: 0.0, low: Float(low), high: 1.0)
        default:
            throw LuauRuntimeError(value: .string("loop must be \"spin:<s>\", \"slide:<s>:<dx>:<dy>\" or \"blink:<s>:<low>\", got \(quoted)"))
        }
    }

    /// `bounce`: `true` springs `scale` changes on SwiftUI's `.bouncy`; a number in `[0, 1)` is the
    /// bounce of a 0.5 s spring; `false` leaves the default curve.
    static func bounce(_ v: LuauUIBridge.PropValue) throws -> Spring? {
        switch v {
        case .bool(true):
            return .bouncy
        case .bool(false), .nil:
            return nil
        case .num(let n) where n >= 0.0 && n < 1.0:
            return Spring(duration: 0.5, bounce: Float(n))
        case .num(let n):
            throw LuauRuntimeError(value: .string("bounce must be at least 0 and below 1, got \(formatDouble(n))"))
        case let other:
            throw LuauRuntimeError(value: .string("bounce must be a boolean or number, got \(other.typeName)"))
        }
    }

    /// `hoverTransition = <seconds>`: hover enters and leaves on a CSS `ease` tween that long, up
    /// to a minute; `0` is instant.
    static func hoverSeconds(_ n: Double) throws -> Anim<Float> {
        if n == 0.0 { return .instant }
        if n.isFinite && n > 0.0 && n <= maxHoverSeconds {
            return .tween(duration: Float(n), easing: .ease)
        }
        throw LuauRuntimeError(value: .string("hoverTransition must be between 0 and \(formatDouble(maxHoverSeconds)) seconds, got \(formatDouble(n))"))
    }
}
