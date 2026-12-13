#if !RuneKitCoreOnly || RuneKitMediaViewer
import Foundation
import Rune

public typealias AnnotationID = UInt64

public enum AnnotationTool: Sendable, Equatable { case navigate, pen, eraser, line, arrow, rect, ellipse }
public enum EraseMode: Sendable, Equatable { case segment, wholeStroke }

public enum AnnotationKind: Sendable, Equatable {
    case freehand([NormPoint])
    case line(start: NormPoint, end: NormPoint)
    case arrow(start: NormPoint, end: NormPoint)
    case rect(min: NormPoint, max: NormPoint)
    case ellipse(center: NormPoint, radius: Vec2)

    func contour(ellipseSegments: Int = 48) -> [Vec2] {
        switch self {
        case .freehand(let points): return points.map(\.xy)
        case .line(let start, let end), .arrow(let start, let end): return [start.xy, end.xy]
        case .rect(let lo, let hi):
            return [lo.xy, Vec2(hi.x, lo.y), hi.xy, Vec2(lo.x, hi.y), lo.xy]
        case .ellipse(let center, let radius):
            let count = max(8, ellipseSegments)
            return (0...count).map { i in
                let angle = (Float(i) / Float(count)) * (2 * Float.pi)
                return Vec2(center.x + abs(radius.x) * cosf(angle), center.y + abs(radius.y) * sinf(angle))
            }
        }
    }
}

public struct AnnotationStroke: Sendable, Equatable {
    public let id: UInt64
    public let frame: Int64
    public private(set) var slot: MediaSlot
    public var kind: AnnotationKind
    public let color: Color
    public let strokeWidth: Float
    public private(set) var opacity: Float
    public private(set) var holdFrames: UInt32

    public init(
        id: UInt64, frame: Int64, kind: AnnotationKind, color: Color, strokeWidth: Float = 0.005,
        slot: MediaSlot = .shared, opacity: Float = 1, holdFrames: UInt32 = 0
    ) {
        self.id = id
        self.frame = max(0, frame)
        self.kind = kind
        self.color = color
        self.strokeWidth = strokeWidth.isFinite ? max(0.0005, strokeWidth) : 0.005
        self.slot = slot
        self.opacity = opacity.isFinite ? min(1, max(0, opacity)) : 1
        self.holdFrames = holdFrames
    }

    public func slot(_ slot: MediaSlot) -> Self {
        var copy = self
        copy.slot = slot
        return copy
    }

    public func opacity(_ opacity: Float) -> Self {
        guard opacity.isFinite else { return self }
        var copy = self
        copy.opacity = min(1, max(0, opacity))
        return copy
    }

    public func holdFrames(_ frames: UInt32) -> Self {
        var copy = self
        copy.holdFrames = frames
        return copy
    }
}

public struct GhostConfig: Sendable, Equatable {
    public var enabled: Bool
    public var framesBefore: UInt32
    public var framesAfter: UInt32
    public var holdFrames: UInt32
    public var maxOpacity: Float
    public var minOpacity: Float
    public var tintBefore: Color?
    public var tintAfter: Color?

    public init(
        enabled: Bool = false, framesBefore: UInt32 = 2, framesAfter: UInt32 = 2, holdFrames: UInt32 = 0,
        maxOpacity: Float = 0.55, minOpacity: Float = 0.15, tintBefore: Color? = nil, tintAfter: Color? = nil
    ) {
        self.enabled = enabled
        self.framesBefore = framesBefore
        self.framesAfter = framesAfter
        self.holdFrames = holdFrames
        self.maxOpacity = maxOpacity
        self.minOpacity = minOpacity
        self.tintBefore = tintBefore
        self.tintAfter = tintAfter
    }

    public func withRange(before: UInt32, after: UInt32) -> Self {
        var copy = self
        copy.framesBefore = before
        copy.framesAfter = after
        return copy
    }

    public func withOpacityRange(maxOpacity: Float, minOpacity: Float) -> Self {
        let high = maxOpacity.isFinite ? min(1, max(0, maxOpacity)) : DEFAULT_GHOST_MAX_OPACITY
        let low = minOpacity.isFinite ? min(1, max(0, minOpacity)) : DEFAULT_GHOST_MIN_OPACITY
        var copy = self
        copy.maxOpacity = max(high, low)
        copy.minOpacity = min(high, low)
        return copy
    }

    public func withTints(before: Color?, after: Color?) -> Self {
        var copy = self
        copy.tintBefore = before
        copy.tintAfter = after
        return copy
    }

    public func withHoldFrames(_ frames: UInt32) -> Self {
        var copy = self
        copy.holdFrames = frames
        return copy
    }

    public static func symmetric(_ range: UInt32) -> Self {
        Self(enabled: range > 0, framesBefore: range, framesAfter: range)
    }
}

public enum GhostKind: Equatable, Sendable {
    case active, held(age: UInt32), before(distance: UInt32), after(distance: UInt32)

    var rank: (Int, Int64) {
        switch self {
        case .before(let d): (0, -Int64(d))
        case .after(let d): (1, -Int64(d))
        case .held(let age): (2, -Int64(age))
        case .active: (3, 0)
        }
    }
}

public struct GhostVisibility: Equatable, Sendable {
    public let kind: GhostKind
    public let opacityScale: Float
    public let tint: Color?
}

public func evaluateGhostVisibility(
    _ frame: Int64, hold: UInt32 = 0, currentFrame: Int64, config: GhostConfig
) -> GhostVisibility? {
    let end = frame.timelineAdding(Int64(max(hold, config.holdFrames)))
    if currentFrame >= frame && currentFrame <= end {
        let kind: GhostKind = frame == currentFrame ? .active : .held(age: UInt32(currentFrame - frame))
        return GhostVisibility(kind: kind, opacityScale: 1, tint: nil)
    }
    guard config.enabled else { return nil }
    let past = currentFrame > end
    let limit = past ? config.framesBefore : config.framesAfter
    let (age, overflow) = past ? currentFrame.subtractingReportingOverflow(end) : frame.subtractingReportingOverflow(currentFrame)
    guard !overflow && age <= Int64(limit) else { return nil }
    let hi = min(1, max(0, config.maxOpacity))
    let lo = min(hi, max(0, config.minOpacity))
    let t: Float = limit > 1 ? Float(age - 1) / Float(limit - 1) : 0
    return GhostVisibility(
        kind: past ? .before(distance: UInt32(age)) : .after(distance: UInt32(age)),
        opacityScale: hi + (lo - hi) * t, tint: past ? config.tintBefore : config.tintAfter
    )
}

public func visibleAnnotationsForFrame(
    _ strokes: [AnnotationStroke], currentFrame: Int64, config: GhostConfig
) -> [(AnnotationStroke, GhostVisibility)] {
    var visible: [(AnnotationStroke, GhostVisibility)] = []
    for stroke in strokes {
        if let v = evaluateGhostVisibility(stroke.frame, hold: stroke.holdFrames, currentFrame: currentFrame, config: config) {
            visible.append((stroke, v))
        }
    }
    visible.sort { $0.1.kind.rank < $1.1.kind.rank }
    return visible
}

public func slotMatches(_ slot: MediaSlot, _ target: MediaSlot) -> Bool {
    slot == .shared || target == .shared || slot == target
}

public func aspectDistance(_ a: Vec2, _ b: Vec2, aspect: AspectRatio) -> Float {
    hypotf((a.x - b.x) * aspect.ratio, a.y - b.y)
}

public func distanceToSegmentAspect(_ point: Vec2, _ a: Vec2, _ b: Vec2, aspect: AspectRatio) -> Float {
    let dx = (b.x - a.x) * aspect.ratio, dy = b.y - a.y
    let px = (point.x - a.x) * aspect.ratio, py = point.y - a.y
    let length2 = dx * dx + dy * dy
    guard length2 > 1e-12 else { return hypotf(px, py) }
    let t = min(1, max(0, (px * dx + py * dy) / length2))
    return hypotf(px - dx * t, py - dy * t)
}

/// Erase only strokes on the authored frame. Distances are in units of media height
/// so the eraser remains circular at every aspect ratio.
@discardableResult
public func eraseAnnotationsAlongSegment(
    _ strokes: inout [AnnotationStroke], frame: Int64, slot: MediaSlot, from a: Vec2, to b: Vec2,
    radius: Float, aspect: AspectRatio, mode: EraseMode, nextID: inout UInt64
) -> Bool {
    func cross(_ p: Vec2, _ q: Vec2, _ r: Vec2) -> Float {
        (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x)
    }
    func touches(_ x: Vec2, _ y: Vec2, _ threshold: Float) -> Bool {
        if cross(a, b, x) * cross(a, b, y) < 0 && cross(x, y, a) * cross(x, y, b) < 0 { return true }
        return distanceToSegmentAspect(x, a, b, aspect: aspect) <= threshold
            || distanceToSegmentAspect(y, a, b, aspect: aspect) <= threshold
            || distanceToSegmentAspect(a, x, y, aspect: aspect) <= threshold
            || distanceToSegmentAspect(b, x, y, aspect: aspect) <= threshold
    }

    guard strokes.contains(where: { $0.frame == frame && slotMatches($0.slot, slot) }) else { return false }
    let effectiveRadius = radius.isFinite ? max(0.001, radius) : DEFAULT_ERASER_RADIUS
    var kept: [AnnotationStroke] = []
    kept.reserveCapacity(strokes.count)
    var changed = false
    for stroke in strokes {
        guard stroke.frame == frame, slotMatches(stroke.slot, slot) else { kept.append(stroke); continue }
        let threshold = effectiveRadius + stroke.strokeWidth / 2
        let points = stroke.kind.contour(ellipseSegments: 24)
        let hit = points.count == 1 ? distanceToSegmentAspect(points[0], a, b, aspect: aspect) <= threshold
            : zip(points, points.dropFirst()).contains { touches($0, $1, threshold) }
        guard hit else { kept.append(stroke); continue }
        changed = true
        guard mode == .segment, case .freehand(let samples) = stroke.kind else { continue }
        var run: [NormPoint] = []
        var first = true
        func flush() {
            defer { run.removeAll() }
            guard run.count >= 2 else { return }
            let id = first ? stroke.id : nextID
            if !first && nextID < .max { nextID += 1 }
            first = false
            kept.append(AnnotationStroke(id: id, frame: frame, kind: .freehand(run), color: stroke.color,
                strokeWidth: stroke.strokeWidth, slot: stroke.slot, opacity: stroke.opacity, holdFrames: stroke.holdFrames))
        }
        for p in samples {
            if let last = run.last, touches(last.xy, p.xy, threshold) { flush() }
            if distanceToSegmentAspect(p.xy, a, b, aspect: aspect) > threshold { run.append(p) }
        }
        flush()
    }
    if changed { strokes = kept }
    return changed
}
#endif
