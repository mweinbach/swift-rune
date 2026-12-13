// rune-core/src/vector/lottie/shapes.rs
import RuneMotion

/// Track expansion counts and the cache's estimate of resident storage are computed
/// together. Count shared Swift array buffers for every logical copy, as in Rust.
struct LottieCost {
    var nodes = 0
    var vertices = 0
    var keys = 0
    private(set) var bytes = 0

    mutating func addBytes(_ n: Int) { bytes += min(Int.max - bytes, n) }

    private mutating func include<T>(_ track: Track<T>) {
        keys += track.keyCount
        addBytes(track.keyCount * MemoryLayout<TrackKey<T>>.stride)
    }
    private mutating func includePath(_ track: Track<Path>) {
        include(track)
        vertices += track.lottieSum(\.lottieVertexCount)
    }
    mutating func include(_ fill: VectorFill) {
        include(fill.opacity)
        switch fill.paint {
        case .solid(let track): include(track)
        case .gradient(let track):
            include(track)
            keys += track.lottieSum { LottieLowering.stopUnits($0.stops.count) }
            addBytes(track.lottieSum { $0.stops.count * MemoryLayout<GradientStop>.stride })
        }
    }
    mutating func include(_ stroke: VectorStroke) {
        include(stroke.color)
        include(stroke.width)
        include(stroke.dashOffset)
        include(stroke.trimStart)
        include(stroke.trimEnd)
        include(stroke.trimOffset)
        include(stroke.opacity)
        keys += stroke.dashArray.count / 16
        addBytes(stroke.dashArray.count * MemoryLayout<Float>.stride)
    }

    mutating func include(_ children: [VectorNode], depth: Int = 0) {
        nodes += children.count
        addBytes(children.count * MemoryLayout<VectorNode>.stride)
        guard depth < VectorScene.maxGroupDepth else { return }
        for node in children {
            switch node {
            case .group(let g):
                addBytes(MemoryLayout<VectorGroup>.stride)
                addBytes(g.name?.utf8.count ?? 0)
                include(g.transform)
                include(g.opacity)
                if let clip = g.clip { includePath(clip.path) }
                if let matte = g.matte { includePath(matte.path) }
                include(g.children, depth: depth + 1)
            case .shape(let s):
                addBytes(MemoryLayout<VectorShape>.stride)
                addBytes(s.name?.utf8.count ?? 0)
                include(s.transform)
                include(s.opacity)
                switch s.geometry {
                case .path(let p): vertices += p.lottieVertexCount
                case .morph(let m):
                    vertices += m.vertexCount
                    keys += m.keyCount
                    addBytes(m.keyCount * MemoryLayout<TrackKey<Path>>.stride)
                case let .rect(origin, size, radii):
                    include(origin)
                    include(size)
                    include(radii)
                case let .ellipse(center, radius):
                    include(center)
                    include(radius)
                case .area: break
                }
                if let fill = s.fill { include(fill) }
                if let stroke = s.stroke { include(stroke) }
            }
        }
        if depth == 0 { addBytes(vertices * 16) }
    }
}
