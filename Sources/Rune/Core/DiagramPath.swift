import Foundation
import RuneMotion

/// Diagram paths retain their authored Bézier commands while paint and
/// placement vary. A VectorPath can supply its commands directly.
public typealias PathCommand = VectorPath.Command

extension VectorPath.Command {
    func forEachPoint(_ visit: (Vec2) -> Void) {
        switch self {
        case .moveTo(let p), .lineTo(let p): visit(p)
        case .quadTo(let c, let p): visit(c); visit(p)
        case .cubicTo(let a, let b, let p): visit(a); visit(b); visit(p)
        case .close: break
        }
    }

    public var isFinite: Bool {
        var finite = true
        forEachPoint { finite = finite && $0.x.isFinite && $0.y.isFinite }
        return finite
    }

    private func mappingPoints(_ map: (Vec2) -> Vec2) -> Self {
        switch self {
        case .moveTo(let p): return .moveTo(map(p))
        case .lineTo(let p): return .lineTo(map(p))
        case .quadTo(let c, let p): return .quadTo(control: map(c), to: map(p))
        case .cubicTo(let a, let b, let p): return .cubicTo(c1: map(a), c2: map(b), to: map(p))
        case .close: return .close
        }
    }

    public func translate(_ delta: Vec2) -> Self {
        mappingPoints { Vec2($0.x + delta.x, $0.y + delta.y) }
    }

    public func rotate(pivot: Vec2, sin: Float, cos: Float) -> Self {
        mappingPoints { p in
            let x = p.x - pivot.x, y = p.y - pivot.y
            return Vec2(pivot.x + (cos * x - sin * y), pivot.y + (sin * x + cos * y))
        }
    }
}

public enum DiagramPaintKind: Sendable, Hashable {
    case solid, gradient, pattern
}

public enum DiagramPathTransform: Sendable, Hashable {
    case uniform2D(scale: Float)
    case nonUniform(scaleX: Float, scaleY: Float)
    case rotated, projective

    public static func fromScaleAndTurn(_ k: Vec2, rotated: Bool) -> Self {
        if rotated { return .rotated }
        guard k.x.isFinite, k.y.isFinite, k.x > 0, k.y > 0,
              abs(k.x - k.y) <= 0.0001 * max(k.x, k.y, 1) else {
            return .nonUniform(scaleX: k.x, scaleY: k.y)
        }
        return .uniform2D(scale: (k.x + k.y) * 0.5)
    }

    public var uniformScale: Float? {
        guard case .uniform2D(let k) = self, k.isFinite, k > 0 else { return nil }
        return k
    }
}

/// Limits for analytic path compilation and allocation. Failed admissions
/// draw through the existing compound triangulator.
public struct PathBudget: Sendable, Hashable {
    public var maxCurvesPerBand: Int
    public var maxTotalCurves: Int
    public var maxProjectedAreaPx: Float
    public var maxRecordTexels: Int
    public var minStoreHeadroomTexels: Int

    public static let maxRecordOffsetTexels = Int(UInt16.max)
    public static let `default` = Self()

    public init(
        maxCurvesPerBand: Int = 24,
        maxTotalCurves: Int = 256,
        maxProjectedAreaPx: Float = 512 * 512,
        maxRecordTexels: Int = 4_096,
        minStoreHeadroomTexels: Int = 65_536
    ) {
        self.maxCurvesPerBand = maxCurvesPerBand
        self.maxTotalCurves = maxTotalCurves
        self.maxProjectedAreaPx = maxProjectedAreaPx
        self.maxRecordTexels = maxRecordTexels
        self.minStoreHeadroomTexels = minStoreHeadroomTexels
    }

    public var effectiveMaxRecordTexels: Int { min(Self.maxRecordOffsetTexels, max(0, maxRecordTexels)) }

    public func withMaxCurvesPerBand(_ n: Int) -> Self {
        var copy = self
        copy.maxCurvesPerBand = n
        return copy
    }

    public func withMaxTotalCurves(_ n: Int) -> Self {
        var copy = self
        copy.maxTotalCurves = n
        return copy
    }

    public func withMaxProjectedAreaPx(_ n: Float) -> Self {
        var copy = self
        copy.maxProjectedAreaPx = n
        return copy
    }

    public func withMaxRecordTexels(_ n: Int) -> Self {
        var copy = self
        copy.maxRecordTexels = n
        return copy
    }

    public func withMinStoreHeadroomTexels(_ n: Int) -> Self {
        var copy = self
        copy.minStoreHeadroomTexels = n
        return copy
    }
}

public enum PathFallbackReason: Error, Sendable, Hashable, CaseIterable {
    case emptyPath, nonFiniteGeometry, unsupportedFillRule, openContour
    case strokedPath, unsupportedPaint, unsupportedClipOrMask, aliasedFillRequested
    case nonUniformOrProjectiveTransform, selfIntersecting
    case totalCurveBudgetExceeded, bandCurveBudgetExceeded, projectedAreaBudgetExceeded
    case recordOffsetOverflow, outlineStoreCapacity, outlinesUnavailable
}

public enum PathBackendChoice: Sendable, Hashable {
    case analyticFill
    case fallbackTriangulated(PathFallbackReason)

    public var isAnalytic: Bool { self == .analyticFill }
    public var fallbackReason: PathFallbackReason? {
        if case .fallbackTriangulated(let reason) = self { return reason }
        return nil
    }
}

/// The geometry key excludes paint, element origin and device scale.
public struct DiagramPathKey: Sendable, Hashable {
    public let fillRule: FillRule
    public let contourHash: UInt64
    public let toleranceBits: UInt32

    public init(fillRule: FillRule, contourHash: UInt64, toleranceBits: UInt32) {
        self.fillRule = fillRule
        self.contourHash = contourHash
        self.toleranceBits = toleranceBits
    }
}

private func diagramBits(_ value: Float) -> UInt32 {
    if value == 0 { return 0 }
    return value.isNaN ? Float.nan.bitPattern : value.bitPattern
}

private final class DiagramGeometry: Sendable {
    let commands: [PathCommand]
    let contourHash: UInt64
    let bounds: MotionRect?
    let finite: Bool

    init(_ commands: [PathCommand]) {
        // Hash canonical coordinates once while bounding the control polygon.
        var hash: UInt64 = 0
        func mix(_ value: UInt64) { hash = (hash &+ value) &* 0xf135_7aea_2e62_a9c5 }
        mix(UInt64(commands.count))
        var box: MotionRect?
        var valid = true
        for command in commands {
            switch command {
            case .moveTo: mix(0)
            case .lineTo: mix(1)
            case .quadTo: mix(2)
            case .cubicTo: mix(3)
            case .close: mix(4)
            }
            command.forEachPoint { p in
                mix(UInt64(diagramBits(p.x)))
                mix(UInt64(diagramBits(p.y)))
                guard p.x.isFinite, p.y.isFinite else { valid = false; return }
                if let b = box {
                    box = MotionRect(left: min(b.left, p.x), top: min(b.top, p.y),
                                     right: max(b.right, p.x), bottom: max(b.bottom, p.y))
                } else {
                    box = MotionRect(left: p.x, top: p.y, right: p.x, bottom: p.y)
                }
            }
        }
        self.commands = commands
        self.contourHash = (hash << 26) | (hash >> 38)
        self.bounds = valid ? box : nil
        self.finite = valid
    }
}

/// A reusable vector path for solid diagram fills. Changing paint metadata
/// retains its geometry and cached control bounds.
public struct DiagramPathSpec: Sendable, Equatable {
    public static let defaultTolerance: Float = 0.02
    private static let kappa: Float = 0.552_284_8

    private var geometry: DiagramGeometry
    public private(set) var fillRule: FillRule = .nonZero
    public private(set) var tolerance: Float = DiagramPathSpec.defaultTolerance
    public private(set) var stroked = false
    public private(set) var paintKind: DiagramPaintKind = .solid
    public private(set) var hasClipOrMask = false
    public private(set) var antiAlias = true

    public var commands: [PathCommand] { geometry.commands }
    public var bounds: MotionRect? { geometry.bounds }
    public var isFinite: Bool { geometry.finite }
    public var heapBytes: Int {
        MemoryLayout<[PathCommand]>.stride + MemoryLayout<MotionRect?>.stride + MemoryLayout<UInt64>.stride
            + MemoryLayout<Bool>.stride + commands.capacity * MemoryLayout<PathCommand>.stride
    }

    public init(_ commands: [PathCommand]) { geometry = DiagramGeometry(commands) }
    public init(_ path: VectorPath) { self.init(path.commands) }

    public func key() -> DiagramPathKey {
        DiagramPathKey(fillRule: fillRule, contourHash: geometry.contourHash, toleranceBits: diagramBits(tolerance))
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.key() == rhs.key() && lhs.stroked == rhs.stroked && lhs.paintKind == rhs.paintKind
            && lhs.hasClipOrMask == rhs.hasClipOrMask && lhs.antiAlias == rhs.antiAlias
            && (lhs.geometry === rhs.geometry || lhs.commands == rhs.commands)
    }

    public static func polygon(_ points: [Vec2]) -> Self {
        guard let first = points.first else { return Self([]) }
        var commands = [PathCommand]()
        commands.reserveCapacity(points.count + 1)
        commands.append(.moveTo(first))
        for point in points.dropFirst() { commands.append(.lineTo(point)) }
        commands.append(.close)
        return Self(commands)
    }

    public static func roundedRect(_ rect: [Float], radius: Float) -> Self {
        guard rect.count >= 4 else { return Self([]) }
        let x = rect[0], y = rect[1], w = rect[2], h = rect[3]
        guard x.isFinite, y.isFinite, w.isFinite, h.isFinite, radius.isFinite else {
            return Self([.moveTo(Vec2(.nan, .nan))])
        }
        guard w > 0, h > 0 else { return Self([]) }
        let r = min(max(radius, 0), w * 0.5, h * 0.5)
        let x1 = x + w, y1 = y + h
        if r < 0.001 { return polygon([Vec2(x, y), Vec2(x1, y), Vec2(x1, y1), Vec2(x, y1)]) }
        let k = r * kappa
        let horizontal = w - 2 * r > 0.0001, vertical = h - 2 * r > 0.0001
        var c: [PathCommand] = [.moveTo(Vec2(x + r, y))]
        if horizontal { c.append(.lineTo(Vec2(x1 - r, y))) }
        c.append(.cubicTo(c1: Vec2(x1 - r + k, y), c2: Vec2(x1, y + r - k), to: Vec2(x1, y + r)))
        if vertical { c.append(.lineTo(Vec2(x1, y1 - r))) }
        c.append(.cubicTo(c1: Vec2(x1, y1 - r + k), c2: Vec2(x1 - r + k, y1), to: Vec2(x1 - r, y1)))
        if horizontal { c.append(.lineTo(Vec2(x + r, y1))) }
        c.append(.cubicTo(c1: Vec2(x + r - k, y1), c2: Vec2(x, y1 - r + k), to: Vec2(x, y1 - r)))
        if vertical { c.append(.lineTo(Vec2(x, y + r))) }
        c.append(.cubicTo(c1: Vec2(x, y + r - k), c2: Vec2(x + r - k, y), to: Vec2(x + r, y)))
        c.append(.close)
        return Self(c)
    }

    public static func ellipse(center: Vec2, rx: Float, ry: Float) -> Self {
        let x = center.x, y = center.y
        guard x.isFinite, y.isFinite, rx.isFinite, ry.isFinite else {
            return Self([.moveTo(Vec2(.nan, .nan))])
        }
        guard rx > 0, ry > 0 else { return Self([]) }
        let kx = rx * kappa, ky = ry * kappa
        return Self([
            .moveTo(Vec2(x, y - ry)),
            .cubicTo(c1: Vec2(x + kx, y - ry), c2: Vec2(x + rx, y - ky), to: Vec2(x + rx, y)),
            .cubicTo(c1: Vec2(x + rx, y + ky), c2: Vec2(x + kx, y + ry), to: Vec2(x, y + ry)),
            .cubicTo(c1: Vec2(x - kx, y + ry), c2: Vec2(x - rx, y + ky), to: Vec2(x - rx, y)),
            .cubicTo(c1: Vec2(x - rx, y - ky), c2: Vec2(x - kx, y - ry), to: Vec2(x, y - ry)),
            .close,
        ])
    }

    private func setting<T>(_ property: WritableKeyPath<Self, T>, _ value: T) -> Self {
        var copy = self
        copy[keyPath: property] = value
        return copy
    }

    public func withFillRule(_ rule: FillRule) -> Self { setting(\.fillRule, rule) }
    public func withTolerance(_ tolerance: Float) -> Self { setting(\.tolerance, tolerance) }
    public func withStroked(_ enabled: Bool) -> Self { setting(\.stroked, enabled) }
    public func withPaintKind(_ kind: DiagramPaintKind) -> Self { setting(\.paintKind, kind) }
    public func withClipOrMask(_ enabled: Bool) -> Self { setting(\.hasClipOrMask, enabled) }
    public func withAntiAlias(_ enabled: Bool) -> Self { setting(\.antiAlias, enabled) }

    public func translated(_ delta: Vec2) -> Self {
        guard delta != .zero else { return self }
        return setting(\.geometry, DiagramGeometry(commands.map { $0.translate(delta) }))
    }

    public func rotated(_ radians: Float, pivot: Vec2) -> Self {
        guard radians.isFinite, abs(radians) > 0.000001, pivot.x.isFinite, pivot.y.isFinite else { return self }
        let s = sinf(radians), c = cosf(radians)
        return setting(\.geometry, DiagramGeometry(commands.map { $0.rotate(pivot: pivot, sin: s, cos: c) }))
    }
}

extension DiagramPathSpec {
    public var contourHash: UInt64 { geometry.contourHash }
    public var isStroked: Bool { stroked }

    /// Projected quad including the one-pixel antialias fringe on each edge.
    public static func projectedQuadAreaPx(_ bounds: MotionRect, scale: Float) -> Float {
        let w = Double(bounds.width) * Double(scale) + 2
        let h = Double(bounds.height) * Double(scale) + 2
        return Float(w * h)
    }

    /// Check features and path grammar before allocating any outline records.
    /// The compiler applies the area budget to the tight quadratic bounds.
    public func classifyPreflight(
        transform: DiagramPathTransform, budget: PathBudget = .default
    ) -> Result<Float, PathFallbackReason> {
        guard !stroked else { return .failure(.strokedPath) }
        guard paintKind == .solid else { return .failure(.unsupportedPaint) }
        guard !hasClipOrMask else { return .failure(.unsupportedClipOrMask) }
        guard antiAlias else { return .failure(.aliasedFillRequested) }
        guard fillRule == .nonZero else { return .failure(.unsupportedFillRule) }
        guard let scale = transform.uniformScale else { return .failure(.nonUniformOrProjectiveTransform) }
        guard isFinite, tolerance.isFinite, tolerance > 0 else { return .failure(.nonFiniteGeometry) }
        var open = false, drawn = false, hasSegments = false
        for command in commands {
            switch command {
            case .moveTo:
                if open && drawn { return .failure(.openContour) }
                open = true
                drawn = false
            case .lineTo, .quadTo, .cubicTo:
                guard open else { return .failure(.openContour) }
                drawn = true
                hasSegments = true
            case .close:
                open = false
                drawn = false
            }
        }
        guard !open || !drawn else { return .failure(.openContour) }
        guard hasSegments, let bounds, bounds.width > 0, bounds.height > 0 else { return .failure(.emptyPath) }
        guard budget.maxProjectedAreaPx.isFinite, budget.maxProjectedAreaPx > 0,
              Self.projectedQuadAreaPx(bounds, scale: scale).isFinite else {
            return .failure(.projectedAreaBudgetExceeded)
        }
        return .success(scale)
    }

    /// The fallback uses Path's subdivision rule. Each output contour closes
    /// implicitly and drops the redundant final point of an explicit closure.
    public func flattenContours() -> [[Vec2]] {
        var contours: [[Vec2]] = []
        var contour: [Vec2] = []
        var current = Vec2.zero
        func flush() {
            if contour.count >= 3 { contours.append(contour) }
            contour = []
        }
        for command in commands where command.isFinite {
            switch command {
            case .moveTo(let p):
                flush()
                contour.append(p)
                current = p
            case .lineTo(let p):
                if contour.isEmpty { contour.append(current) }
                contour.append(p)
                current = p
            case .quadTo(let c, let p):
                if contour.isEmpty { contour.append(current) }
                let n = Path.segments(Path.dist(current, c) + Path.dist(c, p))
                for i in 1...n {
                    let t = Float(i) / Float(n), u = 1 - t
                    let b0 = u * u, b1 = 2 * u * t, b2 = t * t
                    contour.append(Vec2(b0 * current.x + b1 * c.x + b2 * p.x,
                                        b0 * current.y + b1 * c.y + b2 * p.y))
                }
                current = p
            case .cubicTo(let c1, let c2, let p):
                if contour.isEmpty { contour.append(current) }
                let n = Path.segments(Path.dist(current, c1) + Path.dist(c1, c2) + Path.dist(c2, p))
                for i in 1...n {
                    let t = Float(i) / Float(n), u = 1 - t
                    let b0 = u * u * u, b1 = 3 * u * u * t, b2 = 3 * u * t * t, b3 = t * t * t
                    contour.append(Vec2(b0 * current.x + b1 * c1.x + b2 * c2.x + b3 * p.x,
                                        b0 * current.y + b1 * c1.y + b2 * c2.y + b3 * p.y))
                }
                current = p
            case .close:
                if let first = contour.first {
                    current = first
                    if contour.count > 1, contour.last == first { contour.removeLast() }
                }
                flush()
            }
        }
        flush()
        return contours
    }

    /// Append SVG path data atomically. A malformed first command, a
    /// non-finite coordinate, or an overflowing translation leaves out intact.
    public func writeSVGPathData(_ out: inout String, offset: Vec2 = .zero) {
        guard isFinite, offset.x.isFinite, offset.y.isFinite, case .moveTo? = commands.first else { return }
        if offset != .zero, commands.contains(where: { !$0.translate(offset).isFinite }) { return }
        func number(_ value: Float) -> String {
            var s = String(format: "%.3f", value)
            while s.last == "0" { s.removeLast() }
            if s.last == "." { s.removeLast() }
            return s == "-0" ? "0" : s
        }
        func point(_ p: Vec2) -> String {
            number(p.x + offset.x) + "," + number(p.y + offset.y)
        }
        for command in commands {
            switch command {
            case .moveTo(let p): out += "M" + point(p)
            case .lineTo(let p): out += "L" + point(p)
            case .quadTo(let c, let p): out += "Q" + point(c) + " " + point(p)
            case .cubicTo(let a, let b, let p): out += "C" + point(a) + " " + point(b) + " " + point(p)
            case .close: out += "Z"
            }
        }
    }
}
