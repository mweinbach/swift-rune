import Foundation
#if os(Android)
import Android
#endif
import RuneRef

// MARK: - Linear text gradients (`rune_core::gradient`, upstream 3d3438bcd)
//
// Upstream re-exports this type as the root `rune::Gradient`; the shape-fill gradient is
// `rune::ShapeGradient` (44329e8d1). Swift already uses `Gradient` for `El.gradient` box fills, so
// the text gradient is `TextGradient` here.

/// Maximum number of stops a ``TextGradient`` retains (`rune_core::gradient::MAX_GRADIENT_STOPS`,
/// matching `El::linear_gradient`).
public let maxGradientStops: Int = 16

/// A multi-stop linear gradient (up to ``maxGradientStops`` stops in `0.0...1.0`) using CSS angle
/// conventions: `0` radians is bottom-to-top (`to top`, CSS `0deg`), `.pi / 2` is left-to-right
/// (`to right`, CSS `90deg`), and `.pi` is top-to-bottom (`to bottom`, CSS `180deg`).
///
/// Stops interpolate in premultiplied colour space (matching CSS Images Level 4 and Rune's box
/// gradients). Pass to ``El/textGradient(_:)`` to clip the gradient to a text element's glyphs.
///
/// Mirrors `rune_core::gradient::Gradient` (upstream `rune::Gradient`).
public struct TextGradient: Sendable, Hashable, CustomStringConvertible {
    /// One `(position, color)` stop (`(f32, Color)` upstream).
    public struct Stop: Sendable, Hashable {
        public var position: Float
        public var color: Color

        public init(_ position: Float, _ color: Color) {
            self.position = position
            self.color = color
        }

        public static func == (lhs: Stop, rhs: Stop) -> Bool {
            lhs.position == rhs.position && lhs.color == rhs.color
        }

        public func hash(into hasher: inout Hasher) {
            hasher.combine(TextGradient.hashBits(position))
            hasher.combine(color)
        }
    }

    /// Maximum retained stop count (`MAX_GRADIENT_STOPS`).
    public static let maxStops: Int = maxGradientStops

    public private(set) var angle: Float
    public private(set) var stops: [Stop]

    private init(angle: Float, stops: [Stop]) {
        self.angle = angle
        self.stops = stops
    }

    /// `-0.0` and `0.0` hash and compare the same (`norm_zero`).
    @inline(__always)
    static func normZero(_ v: Float) -> Float { v == 0 ? 0 : v }

    @inline(__always)
    static func hashBits(_ v: Float) -> UInt32 { normZero(v).bitPattern }

    /// A linear gradient at `angle` radians (CSS convention: `0` is bottom-to-top, `.pi / 2` is
    /// left-to-right, `.pi` is top-to-bottom) with up to ``maxGradientStops`` `(position, color)`
    /// stops in `0.0...1.0`.
    ///
    /// Non-finite stop positions are ignored, remaining positions are clamped to `0.0...1.0` and
    /// sorted ascending, and a single stop produces a flat gradient across `0.0...1.0`. A non-finite
    /// `angle` or empty stop list produces an empty gradient (``isEmpty``). (`Gradient::linear`)
    public static func linear(_ angle: Float, _ stops: [(Float, Color)]) -> TextGradient {
        guard angle.isFinite else { return TextGradient(angle: 0, stops: []) }
        var normalized: [Stop] = stops
            .filter { $0.0.isFinite }
            .map { Stop(normZero(min(max($0.0, 0), 1)), $0.1) }
        if normalized.isEmpty { return TextGradient(angle: 0, stops: []) }
        // Rust `sort_by(total_cmp)` is stable; keep authored order among equal positions.
        normalized = normalized.enumerated()
            .sorted { $0.element.position != $1.element.position ? $0.element.position < $1.element.position : $0.offset < $1.offset }
            .map(\.element)
        if normalized.count > maxGradientStops { normalized.removeLast(normalized.count - maxGradientStops) }
        if normalized.count == 1 {
            let c = normalized[0].color
            normalized = [Stop(0, c), Stop(1, c)]
        }
        return TextGradient(angle: normZero(angle), stops: normalized)
    }

    /// ``linear(_:_:)`` taking ``Stop`` values.
    public static func linear(_ angle: Float, stops: [Stop]) -> TextGradient {
        linear(angle, stops.map { ($0.position, $0.color) })
    }

    /// Shorthand for ``linear(_:_:)`` with `degrees` in CSS degrees (`0` = `to top`, `90` =
    /// `to right`, `180` = `to bottom`). (`Gradient::linear_deg`)
    public static func linearDeg(_ degrees: Float, _ stops: [(Float, Color)]) -> TextGradient {
        linear(degrees * .pi / 180, stops)
    }

    /// A two-stop vertical gradient from `top` at the top edge to `bottom` at the bottom edge (CSS
    /// `linear-gradient(180deg, top, bottom)`, matching `El.gradient`). (`Gradient::vertical`)
    public static func vertical(_ top: Color, _ bottom: Color) -> TextGradient {
        linear(.pi, [(0, top), (1, bottom)])
    }

    /// A two-stop horizontal gradient from `left` at the left edge to `right` at the right edge (CSS
    /// `linear-gradient(90deg, left, right)`). (`Gradient::horizontal`)
    public static func horizontal(_ left: Color, _ right: Color) -> TextGradient {
        linear(.pi / 2, [(0, left), (1, right)])
    }

    /// Whether this gradient has no drawable stops (`Gradient::is_empty`).
    @inline(__always)
    public var isEmpty: Bool { stops.isEmpty }

    /// Normalized, sorted `(position, color)` stops in `0.0...1.0` (`Gradient::stops`).
    public var stopPairs: [(Float, Color)] { stops.map { ($0.position, $0.color) } }

    /// Mirrors this gradient horizontally for right-to-left layout, negating its CSS angle
    /// (`Gradient::mirror_x`).
    public mutating func mirrorX() {
        angle = Self.normZero(-angle)
    }

    /// Evaluates the premultiplied colour at normalized position `t` in `0.0...1.0`, in
    /// sRGB-encoded space when `srgb` is `true` or linear light when `false` (`Gradient::sample`).
    public func sample(_ t: Float, srgb: Bool) -> SIMD4<Float> {
        guard let first = stops.first else { return .zero }
        @inline(__always) func premul(_ c: Color) -> SIMD4<Float> { srgb ? c.premulSRGB(1) : c.premul(1) }
        let t = min(max(t, 0), 1)
        if t <= first.position { return premul(first.color) }
        for i in 0..<(stops.count - 1) {
            let (t0, c0) = (stops[i].position, stops[i].color)
            let (t1, c1) = (stops[i + 1].position, stops[i + 1].color)
            if t <= t1 {
                if t1 <= t0 + 1e-6 { return premul(c1) }
                let u = min(max((t - t0) / (t1 - t0), 0), 1)
                let a = premul(c0), b = premul(c1)
                return a + (b - a) * u
            }
        }
        return premul(stops[stops.count - 1].color)
    }

    /// Evaluates the premultiplied colour at point `pos` inside `bounds` (`[x, y, w, h]`), using the
    /// CSS linear-gradient line length `|w * sin(angle)| + |h * cos(angle)|` (`Gradient::sample_box`).
    public func sampleBox(_ pos: SIMD2<Float>, bounds: SIMD4<Float>, srgb: Bool) -> SIMD4<Float> {
        if stops.isEmpty { return .zero }
        let (dx, dy) = (sin(angle), -cos(angle))
        let span = max(abs(dx) * bounds.z + abs(dy) * bounds.w, 1e-3)
        let cx = bounds.x + bounds.z * 0.5
        let cy = bounds.y + bounds.w * 0.5
        let t = 0.5 + ((pos.x - cx) * dx + (pos.y - cy) * dy) / span
        return sample(t, srgb: srgb)
    }

    public static func == (lhs: TextGradient, rhs: TextGradient) -> Bool {
        lhs.angle == rhs.angle && lhs.stops == rhs.stops
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(Self.hashBits(angle))
        hasher.combine(stops.count)
        for s in stops { hasher.combine(s) }
    }

    /// Stable 64-bit FNV-1a content hash (gradient glyph cache key, `grad_hash`).
    internal var stableHash: UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        @inline(__always) func mix(_ v: UInt32) {
            for shift in stride(from: 0, to: 32, by: 8) {
                h ^= UInt64((v >> UInt32(shift)) & 0xff)
                h &*= 0x0000_0100_0000_01b3
            }
        }
        mix(Self.hashBits(angle))
        mix(UInt32(stops.count))
        for s in stops {
            mix(Self.hashBits(s.position))
            mix(Self.hashBits(s.color.r)); mix(Self.hashBits(s.color.g))
            mix(Self.hashBits(s.color.b)); mix(Self.hashBits(s.color.a))
        }
        return h
    }

    public var description: String {
        "TextGradient(angle: \(angle), stops: \(stops.map { "(\($0.position), \($0.color))" }.joined(separator: ", ")))"
    }
}
