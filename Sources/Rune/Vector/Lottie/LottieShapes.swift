// rune-core/src/vector/lottie/shapes.rs
import Foundation
import RuneMotion

private struct LottieTrim {
    var start, end, offset: Track<Float>
}

private enum LottieGeometry {
    case path(Track<Path>)
    case rect(Track<Vec2>, Track<Vec2>, Track<Float>)
    case ellipse(Track<Vec2>, Track<Vec2>)
    case polygon(Path, Track<Vec2>, Track<Float>)

    var copyCost: (vertices: Int, keys: Int) {
        switch self {
        case .path(let p): (p.lottieSum(\.lottieVertexCount), p.keyCount)
        case let .rect(c, s, r): (0, c.keyCount + s.keyCount + r.keyCount)
        case let .ellipse(c, r): (0, c.keyCount + r.keyCount)
        case let .polygon(p, c, r): (p.lottieVertexCount, c.keyCount + r.keyCount)
        }
    }
}

extension Track where Value: VectorLerp & Equatable {
    func lottieMap<T>(_ f: (Value) -> T) -> Track<T> {
        if isConstant { return Track<T>(f(sample(0))) }
        let result = keys.map { TrackKey<T>($0.time, f($0.value), easing: $0.easing) }
        return Track<T>.tryFromKeys(result) ?? Track<T>(f(sample(0)))
    }
}

extension LottieLowering {
    func uniqueTimes(_ times: [Float]) -> [Float] {
        var result: [Float] = []
        for t in times.sorted() {
            if result.count >= limits.maxKeyframes { break }
            if let last = result.last, abs(t - last) <= 1e-4 { continue }
            result.append(t)
        }
        return result
    }

    private func trim(_ item: LottieObject, _ time: LottieTimeMap) throws -> LottieTrim {
        let s = try scalar(item["s"], 0, 0.01, time), e = try scalar(item["e"], 100, 0.01, time)
        let offset = try scalar(item["o"], 0, 1 / 360, time)
        let a = s.sample(0), b = e.sample(0)
        if s.isConstant, e.isConstant {
            return LottieTrim(start: Track(min(a, b)), end: Track(max(a, b)), offset: offset)
        }
        if a <= b, !s.keys.contains(where: { $0.value > e.sample(Double($0.time)) }),
           !e.keys.contains(where: { s.sample(Double($0.time)) > $0.value }) {
            return LottieTrim(start: s, end: e, offset: offset)
        }
        let times = uniqueTimes(s.keys.map(\.time) + e.keys.map(\.time))
        try countKeys(max(0, times.count * 2 - s.keyCount - e.keyCount))
        var low: [TrackKey<Float>] = [], high: [TrackKey<Float>] = []
        for t in times {
            let x = s.sample(Double(t)), y = e.sample(Double(t))
            low.append(.init(t, min(x, y)))
            high.append(.init(t, max(x, y)))
        }
        return LottieTrim(start: Track.tryFromKeys(low) ?? s, end: Track.tryFromKeys(high) ?? e, offset: offset)
    }

    private func stroke(_ item: LottieObject, gradient isGradient: Bool,
                        trim: LottieTrim?, _ time: LottieTimeMap) throws -> VectorStroke {
        let paint: Track<Color>
        if isGradient {
            paint = try gradient(item, time).lottieMap { $0.sample(0.5) }
        } else {
            paint = try color(item["c"], .white, time)
        }
        let width = try scalar(item["w"], 1, 1, time)
        let opacity = try scalar(item["o"], 100, 0.01, time)
        let cap: LineCap = switch item["lc"]?.int { case 1: .butt; case 3: .square; default: .round }
        let join: LineJoin = switch item["lj"]?.int { case 1: .miter; case 3: .bevel; default: .round }
        var result = VectorStroke(paint, width).cap(cap).join(join)
            .miterLimit(item["ml"]?.float ?? StrokeStyle.defaultMiterLimit).opacity(opacity)
        if let dashes = item["d"]?.array {
            try walk(dashes.count)
            var offset: Track<Float>?
            for entry in dashes {
                guard let o = entry.object else { continue }
                switch o["n"]?.string {
                case "o": offset = try scalar(o["v"], 0, 1, time)
                case "d", "g":
                    let length = try scalar(o["v"], 0, 1, time).sample(0)
                    if result.dashArray.count < 256 { result.dashArray.append(max(0, length)) }
                default: break
                }
            }
            if !result.dashArray.isEmpty {
                try countKeys(result.dashArray.count / 16)
                if let offset { result.dashOffset = offset }
            }
        }
        if let trim {
            result.trimStart = trim.start
            result.trimEnd = trim.end
            result.trimOffset = trim.offset
        }
        return result
    }

    private func origin(_ center: Track<Vec2>, _ size: Track<Vec2>) -> Track<Vec2> {
        func point(_ c: Vec2, _ s: Vec2) -> Vec2 { Vec2(c.x - s.x * 0.5, c.y - s.y * 0.5) }
        if size.isConstant {
            let s = size.sample(0)
            return center.lottieMap { point($0, s) }
        }
        if center.isConstant {
            let c = center.sample(0)
            return size.lottieMap { point(c, $0) }
        }
        let times = uniqueTimes(center.keys.map(\.time) + size.keys.map(\.time))
        let keys = times.map { t in TrackKey(t, point(center.sample(Double(t)), size.sample(Double(t)))) }
        return Track.tryFromKeys(keys) ?? Track(point(center.sample(0), size.sample(0)))
    }

    private func makeShape(_ geometry: LottieGeometry, round: Track<Float>?) -> VectorShape {
        switch geometry {
        case .path(let p):
            return p.isConstant ? .path(p.sample(0)) : .morph(MorphPath(p))
        case let .rect(c, size, radius):
            let r = radius.isConstant && radius.sample(0) <= 0 ? round ?? radius : radius
            let radii = r.lottieMap { SIMD4<Float>(repeating: max(0, $0)) }
            return .animatedRect(origin(c, size), size, radii)
        case let .ellipse(c, r):
            return .ellipse(c, r)
        case let .polygon(path, center, rotate):
            func sample(_ t: Double) -> VectorTransform2D {
                .init(translate: center.sample(t), rotate: rotate.sample(t))
            }
            if center.isConstant, rotate.isConstant { return .path(path).transform(sample(0)) }
            let times = uniqueTimes(center.keys.map(\.time) + rotate.keys.map(\.time))
            let track = Track.tryFromKeys(times.map { TrackKey($0, sample(Double($0))) }) ?? Track(.identity)
            return .path(path).transform(track)
        }
    }

    func groupTransform(_ items: [LottieJSON], _ time: LottieTimeMap) throws -> (Track<VectorTransform2D>, Track<Float>) {
        try walk(items.count)
        return try transform(items.first { $0.object?["ty"]?.string == "tr" }, time)
    }

    func shapes(_ items: [LottieJSON], _ time: LottieTimeMap, depth: Int) throws -> [VectorNode] {
        try shapes(items, time, inherited: nil, depth: depth)
    }

    private func shapes(_ items: [LottieJSON], _ time: LottieTimeMap,
                        inherited: LottieTrim?, depth: Int) throws -> [VectorNode] {
        guard depth < VectorScene.maxGroupDepth else { return [] }
        try walk(items.count)
        var groupTrim = inherited
        var round: Track<Float>?
        var repeater: LottieObject?
        var geoms: [(index: Int, geometry: LottieGeometry, used: Bool)] = []
        for (i, value) in items.enumerated() {
            guard let o = value.object, !o.flag("hd") else { continue }
            let geometry: LottieGeometry
            switch o["ty"]?.string {
            case "tm": groupTrim = try trim(o, time); continue
            case "rd": round = try scalar(o["r"], 0, 1, time); continue
            case "rp": repeater = o; continue
            case "mm":
                warn(.mergePathsDegraded, "merge-paths boolean ops degrade to standard winding")
                continue
            case "sh":
                try countShapes()
                geometry = .path(try path(o["ks"], o["d"]?.int == 3, time))
            case "rc":
                try countShapes()
                geometry = try .rect(vec(o["p"], .zero, 1, time), vec(o["s"], .zero, 1, time), scalar(o["r"], 0, 1, time))
            case "el":
                try countShapes()
                geometry = try .ellipse(vec(o["p"], .zero, 1, time), vec(o["s"], .zero, 0.5, time))
            case "sr":
                try countShapes()
                let points = try scalar(o["pt"], 5, 1, time).sample(0).rounded()
                let outer = max(0, try scalar(o["or"], 20, 1, time).sample(0))
                let inner = max(0, try scalar(o["ir"], 10, 1, time).sample(0))
                let center = try vec(o["p"], .zero, 1, time), rotate = try scalar(o["r"], 0, .pi / 180, time)
                let n = Int(min(256, max(3, points)))
                let path = o["sy"]?.int ?? 1 == 1 ? starPath(.zero, outer, inner, n, -.pi / 2)
                    : regularPolygonPath(.zero, outer, n, -.pi / 2)
                try countVertices(path.lottieVertexCount)
                geometry = .polygon(path, center, rotate)
            default: continue
            }
            geoms.append((i, geometry, false))
        }

        // Lottie paints apply to preceding geometry. Visit back-to-front to preserve stacking.
        var nodes: [VectorNode] = []
        for i in items.indices.reversed() {
            guard let o = items[i].object, !o.flag("hd"), let type = o["ty"]?.string else { continue }
            var fill: VectorFill?, line: VectorStroke?
            var cost = LottieCost()
            switch type {
            case "gr":
                guard let sub = o["it"]?.array else { continue }
                let (xform, alpha) = try groupTransform(sub, time)
                let children = try shapes(sub, time, inherited: groupTrim, depth: depth + 1)
                if !children.isEmpty {
                    var g = VectorGroup().transform(xform).opacity(alpha)
                    g.name = o["nm"]?.string
                    g.children = children
                    nodes.append(.group(g))
                }
                continue
            case "fl", "gf":
                let paint: VectorPaint = type == "gf" ? .gradient(try gradient(o, time)) : .solid(try color(o["c"], .white, time))
                let opacity = try scalar(o["o"], 100, 0.01, time)
                let f = VectorFill(paint).rule(o["r"]?.int == 2 ? .evenOdd : .nonZero).opacity(opacity)
                cost.include(f)
                fill = f
            case "st", "gs":
                let s = try stroke(o, gradient: type == "gs", trim: groupTrim, time)
                cost.include(s)
                line = s
            default: continue
            }
            var used = false
            for j in geoms.indices.reversed() where geoms[j].index < i {
                try countShapes()
                if geoms[j].used {
                    let cost = geoms[j].geometry.copyCost
                    try countVertices(cost.vertices)
                    try countKeys(cost.keys)
                }
                if used { try countKeys(cost.keys) }
                geoms[j].used = true
                used = true
                var shape = makeShape(geoms[j].geometry, round: round)
                shape.fill = fill
                shape.stroke = line
                nodes.append(.shape(shape))
            }
        }
        if let repeater, !nodes.isEmpty { return try repeatShapes(nodes, repeater, time) }
        return nodes
    }

    private func repeatShapes(_ nodes: [VectorNode], _ rp: LottieObject, _ time: LottieTimeMap) throws -> [VectorNode] {
        let count = try scalar(rp["c"], 1, 1, time).sample(0).rounded()
        let offset = try scalar(rp["o"], 0, 1, time).sample(0)
        let copies = min(max(0, limits.maxRepeaterCopies), Int(exactly: max(0, count)) ?? Int.max)
        guard copies > 0 else { return [] }
        if copies > 1 {
            var cost = LottieCost()
            cost.include(nodes)
            let (added, overflow) = (copies - 1).multipliedReportingOverflow(by: cost.nodes)
            guard !overflow else { throw LottieError.shapeLimitExceeded(max: limits.maxShapes) }
            try countShapes(added)
            try countVertices(cost.vertices, copies: copies - 1)
            try countKeys(cost.keys, copies: copies - 1)
        }
        let tr = rp["tr"]?.object
        let step = try transform(rp["tr"], time).0.sample(0)
        let start = try scalar(tr?["so"], 100, 0.01, time).sample(0)
        let end = try scalar(tr?["eo"], 100, 0.01, time).sample(0)
        func finite(_ v: Float) -> Float { v.isFinite ? v : 0 }
        func scale(_ base: Float, _ k: Float) -> Float {
            guard base.isFinite, k.isFinite else { return 1 }
            let sign: Float = base < 0 && k.rounded().truncatingRemainder(dividingBy: 2) != 0 ? -1 : 1
            return finite(sign * powf(abs(base), k))
        }
        return (0..<copies).map { i in
            let k = Float(i) + offset
            let frac = copies > 1 ? Float(i) / Float(copies - 1) : 0
            let opacity = start + (end - start) * frac
            let xform = VectorTransform2D(
                translate: Vec2(finite(step.translate.x * k), finite(step.translate.y * k)),
                scale: Vec2(scale(step.scale.x, k), scale(step.scale.y, k)),
                rotate: finite(step.rotate * k),
                skew: Vec2(finite(step.skew.x * k), finite(step.skew.y * k)), pivot: step.pivot)
            var group = VectorGroup().transform(xform).opacity(opacity.isFinite ? vectorAlpha(opacity) : 1)
            group.children = nodes
            return .group(group)
        }
    }
}
