import RuneMotion

/// The public triangulator returns an array of indices per face. The paint
/// cache keeps three indices inline so its capacity covers the entire mesh.
struct StrokeTriangle: Equatable {
    let a: Int
    let b: Int
    let c: Int
    let aaMask: UInt8

    @inline(__always)
    init(_ face: ShapeTriangulate.Triangle) {
        a = face.indices[0]
        b = face.indices[1]
        c = face.indices[2]
        aaMask = face.aaMask
    }
}

typealias PaintStrokeMesh = (vertices: [Vec2], triangles: [StrokeTriangle])

/// Per-runtime LRU in local device pixels. Position, rotation and ink are
/// applied at emission so scrolling, spinning and recoloring can reuse a mesh.
final class StrokeMeshCache {
    static let byteLimit = 1 << 20
    static let entryByteLimit = byteLimit / 2
    static let entryLimit = 16
    static let vertexLimit = 16_384
    static let triangleLimit = 24_576

    fileprivate struct Key: Equatable {
        let hash: Int
        let closed: Bool
        let width: UInt32
        let cap: LineCap
        let join: LineJoin
        let miter: UInt32
        let offset: UInt32

        init(_ points: [Vec2], _ closed: Bool, _ width: Float, _ style: StrokeStyle) {
            var h = Hasher()
            points.withUnsafeBytes { h.combine(bytes: $0) }
            style.dashArray.withUnsafeBytes { h.combine(bytes: $0) }
            hash = h.finalize()
            self.closed = closed
            self.width = width.bitPattern
            cap = style.cap
            join = style.join
            miter = style.miterLimit.bitPattern
            offset = style.dashOffset.bitPattern
        }
    }

    struct Entry {
        fileprivate var key: Key?
        var lastFrame: UInt64 = 0
        var points: [Vec2] = []
        var dash: [Float] = []
        var vertices: [Vec2] = []
        var triangles: [StrokeTriangle] = []
        var mesh: PaintStrokeMesh { (vertices, triangles) }

        var heapBytes: Int {
            var storage = VisualFootprint()
            storage.buffer(points)
            storage.buffer(dash)
            storage.buffer(vertices)
            storage.buffer(triangles)
            return storage.bytes
        }

        fileprivate func matches(_ key: Key, _ points: [Vec2], _ style: StrokeStyle) -> Bool {
            self.key == key &&
            dash.elementsEqual(style.dashArray) { $0.bitPattern == $1.bitPattern } &&
            self.points.elementsEqual(points) {
                $0.x.bitPattern == $1.x.bitPattern && $0.y.bitPattern == $1.y.bitPattern
            }
        }

        /// Keep a slot when the new payload is a similar size. A much
        /// smaller stroke should not pin a previous large mesh's capacity.
        private static func copy<T>(_ source: [T], into target: inout [T], floor: Int) {
            if target.capacity < source.count || target.capacity > 2 * max(source.count, floor) {
                target = source.withUnsafeBufferPointer { Array($0) }
            } else {
                target.removeAll(keepingCapacity: true)
                target.append(contentsOf: source)
            }
        }

        mutating func assign(points: [Vec2], dash: [Float], mesh: PaintStrokeMesh) {
            Self.copy(points, into: &self.points, floor: 64)
            Self.copy(dash, into: &self.dash, floor: 8)
            Self.copy(mesh.vertices, into: &vertices, floor: 128)
            Self.copy(mesh.triangles, into: &triangles, floor: 128)
            if heapBytes > StrokeMeshCache.entryByteLimit {
                // Even a slot less than twice the requested length can
                // exceed the budget. Copy the live elements exactly once.
                self.points = points.withUnsafeBufferPointer { Array($0) }
                self.dash = dash.withUnsafeBufferPointer { Array($0) }
                vertices = mesh.vertices.withUnsafeBufferPointer { Array($0) }
                triangles = mesh.triangles.withUnsafeBufferPointer { Array($0) }
            }
        }
    }

    private var entries: [Entry] = []
    private var local: [Vec2] = []
    private var expansion: [ShapeTriangulate.Triangle] = []
    private var generation: UInt64 = 0
    private var inFrame = false
    private var frameHits = 0
    private var frameMisses = 0
    private(set) var vertexCount = 0
    private(set) var triangleCount = 0
    private(set) var heapBytes = 0
    private(set) var hits = 0

    var count: Int { entries.count }
    var maxEntryBytes: Int { entries.lazy.map(\.heapBytes).max() ?? 0 }
    var scratchBytes: Int {
        local.capacity * MemoryLayout<Vec2>.stride + expansion.capacity * MemoryLayout<ShapeTriangulate.Triangle>.stride
    }

    func beginFrame() {
        generation &+= 1
        inFrame = true
        frameHits = 0
        frameMisses = 0
    }

    func endFrame() {
        guard inFrame else { return }
        inFrame = false
        if frameHits == 0 && frameMisses > Self.entryLimit {
            // A pan that replaces every local path has no useful LRU tail.
            clearEntries()
        } else {
            evictStale(age: 16)
        }
    }

    private func evictStale(age: UInt64) {
        // Hits move to the back. The entire stale set is a prefix.
        while let oldest = entries.first, generation &- oldest.lastFrame >= age {
            _ = evictOldest()
        }
        if entries.isEmpty { entries = [] }
    }

    private func evictOldest() -> Entry {
        let entry = entries.removeFirst()
        vertexCount -= entry.vertices.count
        triangleCount -= entry.triangles.count
        heapBytes -= entry.heapBytes
        return entry
    }

    func expandTransformed(
        _ points: [Vec2], scale k: SIMD2<Float>, quantize: Bool, closed: Bool, width: Float, style: StrokeStyle
    ) -> PaintStrokeMesh {
        local.reserveCapacity(points.count)
        defer { local.removeAll(keepingCapacity: local.capacity <= 4_096) }
        for p in points {
            let x = p.x * k.x, y = p.y * k.y
            local.append(quantize ? Vec2(PixelSnap.quantizePx(x), PixelSnap.quantizePx(y)) : Vec2(x, y))
        }
        return expand(local, closed: closed, width: width, style: style)
    }

    func expand(_ points: [Vec2], closed: Bool, width: Float, style: StrokeStyle) -> PaintStrokeMesh {
        let key = points.count <= 4_096 ? Key(points, closed, width, style) : nil
        if let key {
            if let index = entries.lastIndex(where: { $0.matches(key, points, style) }) {
                hits &+= 1
                frameHits &+= 1
                entries[index].lastFrame = generation
                if index != entries.count - 1 {
                    let hit = entries.remove(at: index)
                    entries.append(hit)
                }
                return entries[entries.count - 1].mesh
            }
            frameMisses &+= 1
        }
        var vertices: [Vec2] = []
        expandStrokeInto(points, closed: closed, width: width, style: style,
                         vertices: &vertices, triangles: &expansion)
        let mesh: PaintStrokeMesh = (vertices, expansion.map(StrokeTriangle.init))
        expansion.removeAll(keepingCapacity: expansion.capacity <= Self.triangleLimit)
        if let key { insert(key, points, style.dashArray, mesh) }
        return mesh
    }

    private func insert(_ key: Key, _ points: [Vec2], _ dash: [Float], _ mesh: PaintStrokeMesh) {
        if inFrame && frameHits == 0 && frameMisses >= 2 * Self.entryLimit { return }
        let verts = mesh.vertices.count, tris = mesh.triangles.count
        guard verts <= 8_192, tris > 0, tris <= 16_384 else { return }
        let minimum = (points.count + verts) * MemoryLayout<Vec2>.stride
            + dash.count * MemoryLayout<Float>.stride + tris * MemoryLayout<StrokeTriangle>.stride
        guard minimum <= Self.entryByteLimit else { return }
        var entry = Entry()
        var recycled = false
        while !entries.isEmpty && (count >= Self.entryLimit || vertexCount + verts > Self.vertexLimit ||
                                   triangleCount + tris > Self.triangleLimit || heapBytes + minimum > Self.byteLimit) {
            let old = evictOldest()
            if !recycled { entry = old; recycled = true }
        }
        entry.key = key
        entry.lastFrame = generation
        entry.assign(points: points, dash: dash, mesh: mesh)
        let bytes = entry.heapBytes
        guard bytes <= Self.entryByteLimit else { return }
        while !entries.isEmpty && heapBytes + bytes > Self.byteLimit { _ = evictOldest() }
        entries.append(entry)
        vertexCount += verts
        triangleCount += tris
        heapBytes += bytes
    }

    private func clearEntries() {
        entries = []
        vertexCount = 0
        triangleCount = 0
        heapBytes = 0
        frameHits = 0
        frameMisses = 0
        inFrame = false
    }

    func trimUnused() {
        evictStale(age: 4)
        if local.capacity > 1_024 { local = [] }
        if expansion.capacity > 6_144 { expansion = [] }
        trimStrokeScratch()
        ShapeGradientScratch.clearScratch()
        ShapeSolidPaint.clearScratch()
    }

    func clear() {
        clearEntries()
        hits = 0
        local = []
        expansion = []
        clearStrokeScratch()
        ShapeGradientScratch.clearScratch()
        ShapeSolidPaint.clearScratch()
    }
}
