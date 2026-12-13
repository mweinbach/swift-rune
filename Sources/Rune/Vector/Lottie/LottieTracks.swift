// rune-core/src/vector/lottie/anim.rs
import Foundation
import RuneMotion

struct LottieTimeMap {
    let compIp: Double
    let frameRate: Double
    var offset = 0.0
    var stretch = 1.0

    func seconds(_ frame: Double) -> Double { (offset + frame * stretch - compIp) / frameRate }
    func child(_ start: Double, _ speed: Double) -> Self {
        var child = self
        child.offset += start * stretch
        if speed.isFinite && abs(speed) > 1e-6 { child.stretch *= speed }
        return child
    }
}

/// A composition, including all expanded precomps, shares one set of work counters.
final class LottieLowering {
    let limits: LottieLimits
    private let maxWalkSteps: Int
    private var walkSteps = 0
    private(set) var layersSeen = 0
    private(set) var shapesSeen = 0
    private(set) var keysSeen = 0
    private(set) var verticesSeen = 0
    private(set) var warnings: [LottieWarning] = []

    init(_ limits: LottieLimits) {
        self.limits = limits
        maxWalkSteps = min(Int.max / 16, max(256, limits.maxLayers, limits.maxShapes)) * 16
    }

    func countLayers(_ n: Int) throws {
        guard limits.maxLayers >= layersSeen, n <= limits.maxLayers - layersSeen else {
            throw LottieError.layerLimitExceeded(max: limits.maxLayers)
        }
        layersSeen += n
    }
    func walk(_ n: Int) throws {
        guard n <= maxWalkSteps - walkSteps else { throw LottieError.shapeLimitExceeded(max: limits.maxShapes) }
        walkSteps += n
    }
    func countShapes(_ n: Int = 1) throws {
        guard limits.maxShapes >= shapesSeen, n <= limits.maxShapes - shapesSeen else {
            throw LottieError.shapeLimitExceeded(max: limits.maxShapes)
        }
        shapesSeen += n
    }
    func countKeys(_ n: Int, copies: Int = 1) throws {
        let (added, overflow) = n.multipliedReportingOverflow(by: copies)
        guard !overflow, limits.maxTotalKeyframes >= keysSeen, added <= limits.maxTotalKeyframes - keysSeen else {
            throw LottieError.keyframeLimitExceeded(max: limits.maxTotalKeyframes)
        }
        keysSeen += added
    }
    func checkTrack(_ n: Int) throws {
        guard n <= limits.maxKeyframes else { throw LottieError.keyframeLimitExceeded(max: limits.maxKeyframes) }
        try countKeys(n)
    }
    func countVertices(_ n: Int, copies: Int = 1) throws {
        let (added, overflow) = n.multipliedReportingOverflow(by: copies)
        guard !overflow, limits.maxTotalVertices >= verticesSeen, added <= limits.maxTotalVertices - verticesSeen else {
            throw LottieError.vertexLimitExceeded(max: limits.maxTotalVertices)
        }
        verticesSeen += added
    }
    func warn(_ kind: LottieWarningKind, _ detail: String) {
        if let i = warnings.firstIndex(where: { $0.kind == kind }) {
            warnings[i].count += 1
        } else {
            warnings.append(LottieWarning(kind: kind, count: 1, detail: detail))
        }
    }
    func checkExpression(_ obj: LottieObject) {
        if obj.trimmed("x") != nil { warn(.expressionIgnored, "property expressions are ignored") }
    }
}

extension Path {
    var lottieVertexCount: Int { subpaths.reduce(0) { $0 + $1.points.count } }
}

extension Track {
    func lottieSum(_ f: (Value) -> Int) -> Int {
        if let value = asConstant { return f(value) }
        return keys.reduce(0) { $0 + f($1.value) }
    }
}

extension LottieJSON {
    var scalar: Float? { float ?? array?.first?.float }
}

extension Dictionary where Key == String, Value == LottieJSON {
    var isAnimated: Bool { flag("a") || self["k"]?.array?.first?.object?["t"] != nil }

    var easing: TrackEasing {
        if flag("h") { return .hold }
        guard let o = self["o"]?.object, let i = self["i"]?.object,
              let x1 = o["x"]?.scalar, let y1 = o["y"]?.scalar,
              let x2 = i["x"]?.scalar, let y2 = i["y"]?.scalar else { return .linear }
        let ox = vectorAlpha(x1), ix = vectorAlpha(x2)
        if abs(ox - y1) <= 1e-4 && abs(ix - y2) <= 1e-4 { return .linear }
        return .curve(.cubicBezier(CubicBezier(ox, y1, ix, y2)))
    }
}

private struct LottieKey<T: VectorLerp> {
    let time: Double
    let value: T
    let easing: TrackEasing

    init(_ time: Double, _ value: T, _ easing: TrackEasing = .linear) {
        self.time = time
        self.value = value
        self.easing = easing
    }

    static func build(_ input: [Self], fallback: T) -> Track<T> {
        guard input.count > 1 else { return Track(input.first?.value ?? fallback) }
        let sorted = input.sorted { $0.time < $1.time }
        var keys: [TrackKey<T>] = []
        for (i, key) in sorted.enumerated() where key.time >= -1e-6 {
            // A segment straddling the in-point needs an interpolated sample at t=0.
            if keys.isEmpty, i > 0, key.time > 1e-6 {
                let prev = sorted[i - 1], span = key.time - prev.time
                if prev.time < -1e-6, span > 1e-6 {
                    let u = min(1, max(0, -prev.time / span))
                    keys.append(TrackKey(0, prev.value.lerp(key.value, prev.easing.eval(u, span)), easing: prev.easing))
                }
            }
            keys.append(TrackKey(Float(max(key.time, 0)), key.value, easing: key.easing))
        }
        if keys.isEmpty { return Track(sorted.last?.value ?? fallback) }
        return Track.tryFromKeys(keys) ?? Track(fallback)
    }
}

extension LottieLowering {
    private func track<T: VectorLerp>(_ value: LottieJSON?, _ fallback: T, _ time: LottieTimeMap,
                                      decode: (LottieJSON) throws -> T?) throws -> Track<T> {
        guard let value else { return Track(fallback) }
        guard let prop = value.object else { return Track(try decode(value) ?? fallback) }
        checkExpression(prop)
        guard let k = prop["k"] else { return Track(fallback) }
        guard prop.isAnimated else { return Track(try decode(k) ?? fallback) }
        guard let frames = k.array else { return Track(fallback) }
        try checkTrack(frames.count)
        var keys: [LottieKey<T>] = []
        for (i, item) in frames.enumerated() {
            guard let kf = item.object, let frame = kf["t"]?.double else { continue }
            let previous = frames.element(i - 1)?.object?["e"]
            let start = try kf["s"].flatMap(decode) ?? previous.flatMap(decode) ?? fallback
            keys.append(LottieKey(time.seconds(frame), start, kf.easing))
        }
        return LottieKey.build(keys, fallback: fallback)
    }

    func scalar(_ property: LottieJSON?, _ fallback: Float, _ scale: Float, _ time: LottieTimeMap) throws -> Track<Float> {
        try track(property, fallback * scale, time) { $0.scalar.map { $0 * scale } }
    }

    func color(_ property: LottieJSON?, _ fallback: Color, _ time: LottieTimeMap) throws -> Track<Color> {
        try track(property, fallback, time) { $0.color }
    }

    func path(_ property: LottieJSON?, _ reverse: Bool, _ time: LottieTimeMap) throws -> Track<Path> {
        guard property?.object != nil else { return Track(Path()) }
        return try track(property, Path(), time) { try bezier($0, reverse: reverse) }
    }

    func vec(_ property: LottieJSON?, _ fallback: Vec2, _ scale: Float, _ time: LottieTimeMap) throws -> Track<Vec2> {
        func scaled(_ v: Vec2) -> Vec2 { Vec2(v.x * scale, v.y * scale) }
        guard let prop = property?.object else { return Track(scaled(property?.vec ?? fallback)) }
        checkExpression(prop)
        if prop.flag("s"), prop["x"] != nil || prop["y"] != nil {
            let x = try scalar(prop["x"], fallback.x, scale, time)
            let y = try scalar(prop["y"], fallback.y, scale, time)
            return try combine(x, y)
        }
        guard let k = prop["k"] else { return Track(scaled(fallback)) }
        guard prop.isAnimated else { return Track(scaled(k.vec ?? fallback)) }
        guard let frames = k.array else { return Track(scaled(fallback)) }
        try checkTrack(frames.count)
        var keys: [(LottieKey<Vec2>, Vec2, Vec2)] = []
        for (i, item) in frames.enumerated() {
            guard let kf = item.object, let frame = kf["t"]?.double else { continue }
            let start = kf["s"]?.vec ?? frames.element(i - 1)?.object?["e"]?.vec ?? fallback
            keys.append((LottieKey(time.seconds(frame), scaled(start), kf.easing),
                         scaled(kf["to"]?.vec ?? .zero), scaled(kf["ti"]?.vec ?? .zero)))
        }
        var raw: [LottieKey<Vec2>] = []
        let subdivisions = 12
        for (i, entry) in keys.enumerated() {
            let (key, to, ti) = entry
            if i + 1 < keys.count, key.easing != .hold,
               max(abs(to.x), abs(to.y), abs(ti.x), abs(ti.y)) > 1e-4,
               raw.count + subdivisions < limits.maxKeyframes {
                let next = keys[i + 1].0, span = next.time - key.time
                if span > 1e-6 {
                    try countKeys(subdivisions - 1)
                    raw.append(LottieKey(key.time, key.value))
                    for step in 1..<subdivisions {
                        let fraction = Double(step) / Double(subdivisions)
                        let u = vectorAlpha(key.easing.eval(fraction, span)), v = 1 - u
                        func cubic(_ a: Float, _ b: Float, _ outgoing: Float, _ incoming: Float) -> Float {
                            let left = v * v * v * a + 3 * v * v * u * (a + outgoing)
                            return left + 3 * v * u * u * (b + incoming) + u * u * u * b
                        }
                        let p = Vec2(cubic(key.value.x, next.value.x, to.x, ti.x),
                                     cubic(key.value.y, next.value.y, to.y, ti.y))
                        raw.append(LottieKey(key.time + fraction * span, p))
                    }
                    continue
                }
            }
            raw.append(key)
        }
        return LottieKey.build(raw, fallback: scaled(fallback))
    }

    private func bezier(_ value: LottieJSON, reverse: Bool) throws -> Path {
        guard let obj = value.object ?? value.array?.first?.object, let raw = obj["v"]?.array else { return Path() }
        guard raw.count <= limits.maxVertices else { throw LottieError.vertexLimitExceeded(max: limits.maxVertices) }
        guard !raw.isEmpty else { return Path() }
        try countVertices(raw.count)
        let inputs = obj["i"]?.array ?? [], outputs = obj["o"]?.array ?? []
        var verts = raw.compactMap(\.vec)
        guard verts.count == raw.count else { return Path() }
        var incoming = raw.indices.map { inputs.element($0)?.vec ?? .zero }
        var outgoing = raw.indices.map { outputs.element($0)?.vec ?? .zero }
        if reverse, verts.count > 1 {
            verts.reverse()
            incoming.reverse()
            outgoing.reverse()
            swap(&incoming, &outgoing)
        }
        let closed = obj.flag("c")
        let segments = closed && verts.count > 1 ? verts.count : verts.count - 1
        var points = [verts[0]]
        for j in 0..<segments {
            let next = (j + 1) % verts.count
            let a = verts[j], b = verts[next], o = outgoing[j], i = incoming[next]
            if max(abs(o.x), abs(o.y), abs(i.x), abs(i.y)) <= 1e-6 {
                points.append(b)
            } else {
                let p = Path().moveTo(a).cubicTo(Vec2(a.x + o.x, a.y + o.y), Vec2(b.x + i.x, b.y + i.y), b)
                let extra = p.subpaths[0].points.dropFirst()
                try countVertices(max(0, extra.count - 1))
                points.append(contentsOf: extra)
            }
        }
        return Path(subpaths: [.init(points: points, closed: closed)])
    }
}
