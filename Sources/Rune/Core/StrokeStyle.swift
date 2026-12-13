/// Joins for SVG and canvas-style paths. Miter tips beyond the limit become bevels.
public enum LineJoin: Sendable, Hashable {
    case miter, round, bevel
}

public struct StrokeStyle: Sendable, Hashable {
    public static let defaultMiterLimit: Float = 4
    public static let maxMiterLimit: Float = 1024
    public static let maxDashEntries = 64
    public static let maxDashValue: Float = 1_048_576
    public static let maxDashSegments = 2048
    public static let maxSpan: Float = 262_144
    public static let maxWidth: Float = 65_536
    public static let maxCoordinate: Float = 16_777_216

    public private(set) var cap: LineCap
    public private(set) var join: LineJoin
    public private(set) var miterLimit: Float
    public private(set) var dashArray: [Float]
    public private(set) var dashOffset: Float
    public var isDashed: Bool { !dashArray.isEmpty }

    public init(cap: LineCap = .round, join: LineJoin = .round, miterLimit: Float = 4,
                dashArray: [Float] = [], dashOffset: Float = 0) {
        self.cap = cap
        self.join = join
        self.miterLimit = Self.limit(miterLimit)
        self.dashArray = Self.normalized(dashArray)
        self.dashOffset = Self.offset(dashOffset)
    }

    public static func new() -> Self { Self() }

    private static func limit(_ value: Float) -> Float {
        value.isFinite ? max(1, min(maxMiterLimit, value)) : defaultMiterLimit
    }

    private static func offset(_ value: Float) -> Float {
        value.isFinite ? max(-maxDashValue, min(maxDashValue, value)) : 0
    }

    private static func normalized(_ values: [Float]) -> [Float] {
        guard !values.isEmpty, values.count <= maxDashEntries else { return [] }
        let odd = !values.count.isMultiple(of: 2)
        guard !odd || 2 * values.count <= maxDashEntries else { return [] }
        var out: [Float] = []
        out.reserveCapacity(values.count * (odd ? 2 : 1))
        for value in values {
            guard value.isFinite, value >= 0 else { return [] }
            out.append(min(value, maxDashValue))
        }
        if odd { out += out }
        guard stride(from: 1, to: out.count, by: 2).contains(where: { out[$0] > 0 }) else { return [] }
        return out
    }

    public func withCap(_ cap: LineCap) -> Self {
        var copy = self
        copy.cap = cap
        return copy
    }

    public func withJoin(_ join: LineJoin) -> Self {
        var copy = self
        copy.join = join
        return copy
    }

    public func withMiterLimit(_ limit: Float) -> Self {
        var copy = self
        copy.miterLimit = Self.limit(limit)
        return copy
    }

    public func withDashArray(_ values: [Float]) -> Self {
        var copy = self
        copy.dashArray = Self.normalized(values)
        return copy
    }

    public func withDashOffset(_ offset: Float) -> Self {
        var copy = self
        copy.dashOffset = Self.offset(offset)
        return copy
    }

    /// Keep a trimmed path's dash boundaries anchored to the original geometry.
    func advanced(by distance: Float) -> Self {
        guard isDashed, distance.isFinite else { return self }
        let period = dashArray.reduce(0.0) { $0 + Double($1) }
        guard period > 0, period.isFinite else { return self }
        var copy = self
        let phase = (Double(dashOffset) + Double(distance)).truncatingRemainder(dividingBy: period)
        copy.dashOffset = Float(phase < 0 ? phase + period : phase)
        return copy
    }

    /// Resolve dash distances in the same coordinate system as the stroke width.
    public func scaled(_ factor: Float) -> Self {
        guard isDashed, !(abs(factor - 1) <= Float.ulpOfOne) else { return self }
        var copy = self
        copy.dashArray = []
        copy.dashOffset = 0
        guard factor.isFinite && factor > 0 else { return copy }
        let values = dashArray.map { $0 * factor }, offset = dashOffset * factor
        guard values.allSatisfy(\.isFinite), values.contains(where: { $0 > 0 }), offset.isFinite else { return copy }
        copy.dashArray = values
        copy.dashOffset = offset
        return copy
    }
}

public extension Shape {
    func strokeStyled(_ points: [Vec2], closed: Bool = false, width: Float, style: StrokeStyle, color: Color) -> Shape {
        guard points.count >= 2, width > 0, width.isFinite else { return self }
        return appendingOp(.strokeStyled(points: points, closed: closed, width: width, style: style, color: color))
    }

    func strokeStyled(_ points: [[Float]], closed: Bool = false, width: Float, style: StrokeStyle, color: Color) -> Shape {
        strokeStyled(points.compactMap { $0.count < 2 ? nil : Vec2($0[0], $0[1]) },
                     closed: closed, width: width, style: style, color: color)
    }

    func strokePathStyled(_ path: Path, width: Float, style: StrokeStyle, color: Color) -> Shape {
        path.subpaths.reduce(self) {
            $0.strokeStyled($1.points, closed: $1.closed, width: width, style: style, color: color)
        }
    }

    func strokeSvgStyled(_ data: String, width: Float, style: StrokeStyle, color: Color) -> Shape {
        strokePathStyled(.fromSvg(data), width: width, style: style, color: color)
    }

    func fillCrisp(_ points: [Vec2], color: Color) -> Shape {
        guard points.count >= 3 else { return self }
        return fillPathCrisp(Path().polygon(points), color: color)
    }

    func fillCrisp(_ points: [[Float]], color: Color) -> Shape {
        fillCrisp(points.compactMap { $0.count < 2 ? nil : Vec2($0[0], $0[1]) }, color: color)
    }

    func fillPathCrisp(_ path: Path, color: Color) -> Shape {
        fillPathCrispWith(path, rule: .nonZero, color: color)
    }

    func fillPathCrispWith(_ path: Path, rule: FillRule, color: Color) -> Shape {
        fillAreaCrisp(Area(path, rule: rule), color: color)
    }

    func fillAreaCrisp(_ area: Area, color: Color) -> Shape { fillArea(area.crisp(), color: color) }

    func fillSvgCrisp(_ data: String, color: Color) -> Shape {
        fillPathCrisp(.fromSvg(data), color: color)
    }

    func fillSvgCrispWith(_ data: String, rule: FillRule, color: Color) -> Shape {
        fillPathCrispWith(.fromSvg(data), rule: rule, color: color)
    }
}
