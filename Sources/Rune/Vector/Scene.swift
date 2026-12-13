import RuneMotion

public enum VectorFit: Sendable, Hashable {
    case stretch, contain, cover, none

    public func transform(_ viewBox: Vec2, _ viewport: Vec2) -> Affine2? {
        let x = viewBox.x, y = viewBox.y, w = viewport.x, h = viewport.y
        guard x.isFinite, y.isFinite, w.isFinite, h.isFinite, x > 0, y > 0, w > 0, h > 0 else { return nil }
        let transform: Affine2
        switch self {
        case .stretch: transform = .scale(w / x, h / y)
        case .contain, .cover:
            let scale = self == .contain ? min(w / x, h / y) : max(w / x, h / y)
            transform = Affine2.translate((w - x * scale) * 0.5, (h - y * scale) * 0.5).concat(.uniformScale(scale))
        case .none: transform = .identity
        }
        return transform.isFinite ? transform : nil
    }
}

public struct VectorClip: Sendable, Equatable {
    public var path: Track<Path>
    public var rule: FillRule = .nonZero
    public init(_ path: Track<Path>) { self.path = path }
    public init(_ path: Path) { self.init(Track(path)) }
    public consuming func rule(_ value: FillRule) -> Self { rule = value; return self }
}

public struct VectorMatte: Sendable, Equatable {
    public var mode: VectorMatteMode
    public var path: Track<Path>
    public var rule: FillRule = .nonZero
    public init(_ mode: VectorMatteMode, _ path: Track<Path>) { self.mode = mode; self.path = path }
    public init(_ mode: VectorMatteMode, _ path: Path) { self.init(mode, Track(path)) }
    public consuming func rule(_ value: FillRule) -> Self { rule = value; return self }
}

public struct VectorGroup: Sendable, Equatable {
    public var name: String?
    public var transform = Track(VectorTransform2D.identity)
    public var opacity = Track<Float>(1)
    public var visible = true
    public var timeRange: Vec2?
    public var clip: VectorClip?
    public var matte: VectorMatte?
    public var children: [VectorNode] = []

    public init() {}
    public consuming func name(_ value: String) -> Self { name = value; return self }
    public consuming func transform(_ value: VectorTransform2D) -> Self { transform(Track(value)) }
    public consuming func transform(_ value: Track<VectorTransform2D>) -> Self { transform = value; return self }
    public consuming func opacity(_ value: Float) -> Self { opacity(Track(value)) }
    public consuming func opacity(_ value: Track<Float>) -> Self { opacity = value; return self }
    public consuming func visible(_ value: Bool) -> Self { visible = value; return self }
    public consuming func timeRange(_ start: Float, _ end: Float) -> Self {
        if start.isFinite && end.isFinite { timeRange = Vec2(max(0, start), max(0, end)) }
        return self
    }
    public consuming func clip(_ value: VectorClip) -> Self { clip = value; return self }
    public consuming func matte(_ value: VectorMatte) -> Self { matte = value; return self }
    public consuming func shape(_ value: VectorShape) -> Self { node(.shape(value)) }
    public consuming func group(_ value: VectorGroup) -> Self { node(.group(value)) }
    public consuming func node(_ value: VectorNode) -> Self { children.append(value); return self }
    public mutating func push(_ value: VectorNode) { children.append(value) }

    private func active(_ t: Double, holdEnd: Bool) -> Bool {
        guard let range = timeRange else { return true }
        guard range.x.isFinite, range.y.isFinite, range.y > range.x else { return false }
        let s = max(0, Double(range.x)), e = max(0, Double(range.y))
        guard t + vectorTimeEpsilon(s) >= s else { return false }
        return holdEnd ? t <= e + vectorTimeEpsilon(e) : t + vectorTimeEpsilon(e) < e
    }

    fileprivate func duration(_ depth: Int) -> Float {
        guard visible, depth < VectorScene.maxGroupDepth else { return 0 }
        var d = max(transform.duration, opacity.duration, clip?.path.duration ?? 0, matte?.path.duration ?? 0)
        if let range = timeRange, range.x.isFinite, range.y.isFinite, range.y > range.x { d = max(d, range.y) }
        for child in children { d = max(d, child.duration(depth + 1)) }
        return d
    }

    fileprivate func isConstant(_ depth: Int) -> Bool {
        guard visible, depth < VectorScene.maxGroupDepth else { return true }
        return timeRange == nil && transform.isConstant && opacity.isConstant &&
            clip?.path.isConstant != false && matte?.path.isConstant != false &&
            children.allSatisfy { $0.isConstant(depth + 1) }
    }

    fileprivate func activityAt(_ t: Double, _ forward: Bool, _ depth: Int) -> TrackActivity {
        guard visible, !children.isEmpty, depth < VectorScene.maxGroupDepth else { return .static }
        var activity = TrackActivity.static
        if let range = timeRange {
            guard range.x.isFinite, range.y.isFinite, range.y > range.x else { return .static }
            let s = max(0, Double(range.x)), e = max(0, Double(range.y))
            if forward {
                if t + vectorTimeEpsilon(s) < s { return .holdUntil(s) }
                if t + vectorTimeEpsilon(e) >= e { return .static }
                activity = .holdUntil(e)
            } else {
                if t > e + vectorTimeEpsilon(e) { return .holdUntil(e) }
                if t <= s + vectorTimeEpsilon(s) { return .static }
                activity = .holdUntil(s)
            }
        }
        activity = activity
            .merge(transform.activityAt(t, forward: forward), forward: forward)
            .merge(opacity.activityAt(t, forward: forward), forward: forward)
            .merge(clip?.path.activityAt(t, forward: forward) ?? .static, forward: forward)
            .merge(matte?.path.activityAt(t, forward: forward) ?? .static, forward: forward)
        for child in children {
            if activity == .changing { break }
            activity = activity.merge(child.activityAt(t, forward, depth + 1), forward: forward)
        }
        return activity
    }

    fileprivate func evaluate<S: VectorSink>(_ t: Double, _ holdEnd: Bool, _ parent: Affine2,
                                              _ parentOpacity: Float, _ depth: Int, _ sink: inout S) {
        guard visible, !children.isEmpty, depth < VectorScene.maxGroupDepth, active(t, holdEnd: holdEnd) else { return }
        let alpha = parentOpacity * vectorAlpha(opacity.sample(t))
        guard alpha > 1e-4 else { return }
        let world = parent.concat(transform.sample(t).toAffine())
        guard world.isFinite else { return }
        sink.beginGroup(world, alpha)
        if let clip { sink.pushClip(clip.path.sample(t), clip.rule, world) }
        if let matte { sink.pushMatte(matte.mode, matte.path.sample(t), matte.rule, world) }
        for child in children { child.evaluate(t, holdEnd, world, alpha, depth + 1, &sink) }
        if matte != nil { sink.popMatte() }
        if clip != nil { sink.popClip() }
        sink.endGroup()
    }
}

public indirect enum VectorNode: Sendable, Equatable {
    case shape(VectorShape)
    case group(VectorGroup)

    fileprivate func count(_ depth: Int) -> Int {
        guard case .group(let group) = self, depth < VectorScene.maxGroupDepth else { return 1 }
        return group.children.reduce(1) { $0 + $1.count(depth + 1) }
    }
    fileprivate func duration(_ depth: Int) -> Float {
        switch self {
        case .shape(let shape): shape.duration
        case .group(let group): group.duration(depth)
        }
    }
    fileprivate func isConstant(_ depth: Int) -> Bool {
        switch self {
        case .shape(let shape): shape.isConstant
        case .group(let group): group.isConstant(depth)
        }
    }
    fileprivate func activityAt(_ t: Double, _ forward: Bool, _ depth: Int) -> TrackActivity {
        switch self {
        case .shape(let shape): shape.activityAt(t, forward: forward)
        case .group(let group): group.activityAt(t, forward, depth)
        }
    }
    fileprivate func evaluate<S: VectorSink>(_ t: Double, _ holdEnd: Bool, _ parent: Affine2,
                                              _ alpha: Float, _ depth: Int, _ sink: inout S) {
        switch self {
        case .shape(let shape): shape.evaluate(t, parent, alpha, &sink)
        case .group(let group): group.evaluate(t, holdEnd, parent, alpha, depth, &sink)
        }
    }
}

/// Retained scene in local points. Times are in seconds. Explicit durations
/// extend the timeline without truncating longer authored tracks.
public struct VectorScene: Sendable, Equatable {
    public typealias Transform2D = VectorTransform2D
    public static let maxGroupDepth = 64
    public let viewBox: Vec2
    public var nodes: [VectorNode] = []
    public private(set) var isIndefinite = false
    private var explicitDuration: Float?

    public init(_ width: Float, _ height: Float) {
        viewBox = Vec2(width.isFinite ? max(0, width) : 0, height.isFinite ? max(0, height) : 0)
    }

    public consuming func durationSecs(_ value: Float) -> Self {
        explicitDuration = value.isFinite && value >= 0 ? value : nil
        return self
    }
    public consuming func indefinite(_ value: Bool = true) -> Self { isIndefinite = value; return self }
    public consuming func shape(_ value: VectorShape) -> Self { node(.shape(value)) }
    public consuming func group(_ value: VectorGroup) -> Self { node(.group(value)) }
    public consuming func node(_ value: VectorNode) -> Self { nodes.append(value); return self }

    public var nodeCount: Int { nodes.reduce(0) { $0 + $1.count(0) } }
    public var isEmpty: Bool { nodes.isEmpty }
    public var duration: Float { nodes.reduce(explicitDuration ?? 0) { max($0, $1.duration(0)) } }
    public var isStatic: Bool { nodes.allSatisfy { $0.isConstant(0) } }
    public func activityAt(_ seconds: Double, forward: Bool = true) -> TrackActivity {
        var result = TrackActivity.static
        for node in nodes {
            result = result.merge(node.activityAt(seconds, forward, 0), forward: forward)
            if result == .changing { break }
        }
        return result
    }

    func normalizeTime(_ seconds: Double, holdEnd: Bool) -> Double {
        let t = seconds.isFinite ? max(0, seconds) : 0
        let end = Double(duration)
        if end <= 0 { return 0 }
        if holdEnd { return min(end, t) }
        if isIndefinite && t >= end { return t.truncatingRemainder(dividingBy: end) }
        return t
    }

    public func evaluate<S: VectorSink>(_ seconds: Double, sink: inout S) {
        evaluateWith(seconds, holdEnd: false, rootTransform: .identity, sink: &sink)
    }

    public func evaluateWith<S: VectorSink>(_ seconds: Double, holdEnd: Bool,
                                            rootTransform: Affine2, sink: inout S) {
        guard rootTransform.isFinite else { return }
        let t = normalizeTime(seconds, holdEnd: holdEnd)
        sink.beginScene(viewBox)
        for node in nodes { node.evaluate(t, holdEnd, rootTransform, 1, 0, &sink) }
        sink.endScene()
    }

    public func sampleShape(_ seconds: Double) -> Shape {
        var shape = Shape.withCapacity(nodes.count)
        sampleInto(seconds, &shape)
        return shape
    }
    public func sampleInto(_ seconds: Double, _ out: inout Shape) {
        sampleIntoAt(seconds, holdEnd: false, &out)
    }
    public func sampleIntoAt(_ seconds: Double, holdEnd: Bool, _ out: inout Shape) {
        out.clear()
        var sink = ShapeSink(out)
        out = Shape()
        evaluateWith(seconds, holdEnd: holdEnd, rootTransform: .identity, sink: &sink)
        out = sink.shape
    }
    public func sampleShapeIn(_ viewport: Vec2, _ seconds: Double, fit: VectorFit = .stretch) -> Shape {
        var shape = Shape.withCapacity(nodes.count)
        sampleIntoIn(viewport, seconds, holdEnd: false, fit: fit, &shape)
        return shape
    }
    public func sampleIntoIn(_ viewport: Vec2, _ seconds: Double, holdEnd: Bool, fit: VectorFit, _ out: inout Shape) {
        out.clear()
        guard let root = fit.transform(viewBox, viewport) else { return }
        var sink = ShapeSink.withoutViewBox(out)
        out = Shape()
        evaluateWith(seconds, holdEnd: holdEnd, rootTransform: root, sink: &sink)
        out = sink.shape
    }
    public func sampleProgress(_ progress: Float) -> Shape {
        var shape = Shape.withCapacity(nodes.count)
        sampleProgressInto(progress, &shape)
        return shape
    }
    public func sampleProgressInto(_ progress: Float, _ out: inout Shape) {
        let p = progress.isNaN ? 0 : min(1, max(0, progress))
        let end = Double(duration)
        sampleIntoAt(Double(p) * end, holdEnd: p >= 1 && end > 0, &out)
    }
}
