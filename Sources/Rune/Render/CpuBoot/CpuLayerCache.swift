import Foundation

/// Device-pixel storage and work performed for retained CPU layers.
public struct CpuLayerCacheStats: Sendable, Equatable {
    public internal(set) var entries = 0
    public internal(set) var bytes: UInt64 = 0
    public internal(set) var hits: UInt64 = 0
    public internal(set) var misses: UInt64 = 0
    public internal(set) var rasterizedPrimitives: UInt64 = 0
    public internal(set) var evictions: UInt64 = 0
}

struct CpuLayerKey: Sendable, Hashable {
    let node: UInt64
    let signature: UInt64
}

struct CpuLayerRef: Sendable, Hashable {
    let key: CpuLayerKey
    let generation: UInt64
    let width: Int
    let height: Int
    var bytes: UInt64 { UInt64(width * height * 4) }
}

/// Workers see immutable snapshots during one render. Previous-frame bins hold
/// only references, so eviction releases the corresponding pixels immediately.
struct CpuLayerBitmap: Sendable {
    let pixels: [UInt8]
    let opaque: Bool

    @inline(__always)
    func texel(_ offset: Int) -> SIMD4<Float> {
        SIMD4(Float(pixels[offset + 2]), Float(pixels[offset + 1]), Float(pixels[offset]), Float(pixels[offset + 3]))
    }

    @inline(__always)
    func sampleBilinear(x: Float, row0: Int, row1: Int, fy: Float, maxX: Int) -> SIMD4<Float> {
        let base = floorf(max(-1, min(Float(maxX), x)))
        let fx = min(1, max(0, x - base))
        let a = max(0, Int(base)) * 4
        let b = min(maxX, Int(base) + 1) * 4
        let top = CpuBootShade.mix4(texel(row0 + a), texel(row0 + b), fx)
        let bottom = CpuBootShade.mix4(texel(row1 + a), texel(row1 + b), fx)
        return CpuBootShade.mix4(top, bottom, fy)
    }
}

/// Retain the full, unclipped cache scope. Translation, scale, opacity and
/// the parent clip are applied when the cached layer is composited.
final class CpuLayerCache {
    private struct Flags: Equatable {
        let srgb: Bool
        let smoothing: FontSmoothing?
        let fade: SIMD2<UInt32>
        let half: HalfRounding
        let subpixel: RenderSubpixelGeometry

        init(_ scene: CpuBootScene) {
            srgb = scene.srgbBlend
            smoothing = scene.smoothing
            fade = SIMD2(scene.fadeStops.x.bitPattern, scene.fadeStops.y.bitPattern)
            half = scene.half
            subpixel = scene.subpixelGeometry
        }
    }

    private struct Entry {
        let ref: CpuLayerRef
        let bitmap: CpuLayerBitmap
        let flags: Flags
        let glyphReset: Int?
        let imageHash: UInt64?
        var lastUsed: UInt64
    }

    private var entries: [CpuLayerKey: Entry] = [:]
    // The CPU painter retains a separate 64 MiB budget.
    private var budget: UInt64 = 64 * 1024 * 1024
    private var stamp: UInt64 = 0
    private var generation: UInt64 = 0
    private var needsPublish = false
    private weak var tracker: ResidentLayerTracker?
    private(set) var stats = CpuLayerCacheStats()

    deinit { tracker?.release(self) }

    func register(_ next: ResidentLayerTracker?) {
        if tracker !== next {
            tracker?.release(self)
            tracker = nil
            _ = giveBack(all: true)
            tracker = next
        }
        if next?.acquire(for: self, supportsNestedElision: false) == true { needsPublish = true }
        publish()
    }

    func contains(_ ref: CpuLayerRef) -> Bool { entries[ref.key]?.ref == ref }

    func snapshot(for bins: CpuBootBin.Bins) -> [CpuLayerRef: CpuLayerBitmap] {
        guard !entries.isEmpty else { return [:] }
        var result: [CpuLayerRef: CpuLayerBitmap] = [:]
        for layer in bins.layers {
            guard let ref = layer.cacheRef, let entry = entries[ref.key], entry.ref == ref else { continue }
            result[ref] = entry.bitmap
        }
        return result
    }

    func syncResident(into resident: inout [UInt64: UInt64]) {
        resident.removeAll(keepingCapacity: true)
        for (key, entry) in entries where entry.lastUsed != stamp { resident[key.node] = key.signature }
        for (key, entry) in entries where entry.lastUsed == stamp { resident[key.node] = key.signature }
    }

    private func publish() {
        guard needsPublish, let tracker else { return }
        var resident: [UInt64: UInt64] = [:]
        syncResident(into: &resident)
        tracker.publish(resident, from: self)
        needsPublish = false
    }

    private func evict(_ key: CpuLayerKey) {
        guard let entry = entries.removeValue(forKey: key) else { return }
        stats.bytes -= entry.ref.bytes
        stats.evictions &+= 1
        stats.entries = entries.count
        needsPublish = true
    }

    func trimUnused() {
        for key in entries.compactMap({ stamp &- $0.value.lastUsed >= 4 ? $0.key : nil }) { evict(key) }
        if entries.isEmpty { entries = [:] }
        publish()
    }

    func giveBack(all: Bool) -> Bool {
        let active = all && entries.values.contains { $0.lastUsed == stamp }
        for key in entries.compactMap({ all || $0.value.lastUsed != stamp ? $0.key : nil }) { evict(key) }
        if entries.isEmpty { entries = [:] }
        publish()
        return active
    }

    func setBudget(_ bytes: UInt64) {
        budget = bytes
        while stats.bytes > budget, let oldest = oldest(includeActive: true) { evict(oldest) }
        publish()
    }

    private func oldest(includeActive: Bool) -> CpuLayerKey? {
        entries.values.lazy.filter { includeActive || $0.lastUsed != self.stamp }
            .min { a, b in a.lastUsed == b.lastUsed ? a.ref.generation < b.ref.generation : a.lastUsed < b.lastUsed }?.ref.key
    }

    private func reserve(_ bytes: UInt64, for key: CpuLayerKey) -> Bool {
        guard bytes <= budget else { return false }
        let available = budget - bytes
        if stats.bytes > available {
            let active = entries.values.reduce(UInt64(0)) { $0 + ($1.lastUsed == stamp ? $1.ref.bytes : 0) }
            guard active <= available else { return false }
        }
        for old in entries.compactMap({ $0.key.node == key.node && $0.value.lastUsed != stamp ? $0.key : nil }) {
            evict(old)
        }
        while stats.bytes > available {
            guard let key = oldest(includeActive: false) else { return false }
            evict(key)
        }
        return true
    }

    private static func imageHash(_ inner: ArraySlice<RenderInstance>, atlas: inout CpuBootAtlasDamage) -> UInt64? {
        var hash: UInt64?
        for instance in inner where instance.params.y == KIND_IMAGE {
            let previous = hash ?? 0x9e37_79b9_7f4a_7c15
            hash = ((previous << 7 | previous >> 57) ^ atlas.sample(instance)) &* 0x517c_c1b7_2722_0a95
        }
        return hash
    }

    private static func needsGPU(_ layer: RenderInstance) -> Bool {
        if layer.params.z != 0 || layer.isAffineLayer || layer.isPerspectiveLayer { return true }
        switch layer.params.w {
        case layerShaderParam, layerMaskParam, layerMotionBlurParam, layerScrollFadeBlurParam, layerDropShadowParam: return true
        default: return false
        }
    }

    private static func cacheable(_ inner: ArraySlice<RenderInstance>, compositor: Bool) -> Bool {
        !inner.contains { i in
            switch i.params.y {
            case KIND_BACKDROP_BLUR: return true
            case KIND_LAYER: return needsGPU(i) || (i.border.y != 0 && CpuBootBin.quarterTurn(i) == nil)
            case KIND_EFFECT: return compositor
            default: return false
            }
        }
    }

    private static func valid(_ entry: Entry, scene: CpuBootScene, flags: Flags, begin: RenderInstance,
                              inner: ArraySlice<RenderInstance>, atlas: inout CpuBootAtlasDamage) -> Bool {
        // Elision means the producer has already committed to sampling this
        // exact resident bitmap. Only a full subtree can replace it.
        if inner.isEmpty { return true }
        guard entry.flags == flags, entry.glyphReset == nil || entry.glyphReset == scene.atlasResets,
              (0.25...4).contains(begin.rect.z / Float(entry.ref.width)),
              (0.25...4).contains(begin.rect.w / Float(entry.ref.height)) else { return false }
        if let expected = entry.imageHash, imageHash(inner, atlas: &atlas) != expected { return false }
        return true
    }

    /// Mark every visible hit first. A large miss at the head of the scene
    /// must never evict a later layer whose child stream has been elided.
    func plan(scene: CpuBootScene, layers: inout [CpuBootBin.PlannedLayer], wide: any CpuBootExec,
              atlas: inout CpuBootAtlasDamage) {
        if layers.isEmpty && entries.isEmpty { return }
        stamp &+= 1
        let flags = Flags(scene)
        defer { publish() }
        for pass in 0...1 {
            var skipUntil: UInt32 = 0
            for index in layers.indices {
                let layer = layers[index]
                guard layer.begin >= skipUntil, layer.show == .render, layer.begin < layer.end else { continue }
                if layer.turn != nil || layer.cacheRef != nil { skipUntil = layer.end; continue }
                let begin = scene.instances[Int(layer.begin)]
                guard begin.params.w == 1, !layer.additive, layer.blendMode.isNormal else { continue }
                let r = begin.rect
                guard r.x.isFinite, r.y.isFinite, r.z.isFinite, r.w.isFinite, r.z > 0, r.w > 0,
                      abs(r.x) <= 1e8, abs(r.y) <= 1e8, r.z <= 1e8, r.w <= 1e8 else { continue }
                let key = CpuLayerKey(node: unpackFloat4ToU64(begin.radii), signature: unpackFloat4ToU64(begin.uv))
                let inner = scene.instances[(Int(layer.begin) + 1)..<Int(layer.end)]
                if let entry = entries[key] {
                    if Self.valid(entry, scene: scene, flags: flags, begin: begin, inner: inner, atlas: &atlas) {
                        entries[key]?.lastUsed = stamp
                        layers[index].cacheRef = entry.ref
                        stats.hits &+= 1
                        skipUntil = layer.end
                        continue
                    }
                    if entry.lastUsed == stamp { continue }
                    evict(key)
                }
                guard pass == 1, !inner.isEmpty, scene.srgbBlend, begin.border.y == 0, !Self.needsGPU(begin),
                      Self.cacheable(inner, compositor: scene.compositor) else { continue }
                let x0 = floorf(r.x), y0 = floorf(r.y)
                let width = Int(ceilf(r.x + r.z) - x0), height = Int(ceilf(r.y + r.w) - y0)
                guard width > 0, height > 0,
                      width <= LayerPoolLimits.maxDimension, height <= LayerPoolLimits.maxDimension,
                      reserve(UInt64(width * height * 4), for: key) else { continue }

                let moved = inner.map { instance in
                    var copy = instance
                    copy.translate(dx: -x0, dy: -y0)
                    return copy
                }
                let part = scene.part(instances: moved, size: (width, height), indexOffset: layer.begin + 1)
                let bins = CpuBootBin.Bins.build(for: part)
                var target = CpuBootTarget(width: width, height: height)
                _ = CpuBootRaster.run(scene: part, bins: bins, target: &target, tiles: (0..<bins.tileCount).map(UInt32.init),
                                      exec: wide, wide: wide)
                let opaque = stride(from: 3, to: target.pixels.count, by: 4).allSatisfy { target.pixels[$0] == 255 }
                generation &+= 1
                let ref = CpuLayerRef(key: key, generation: generation, width: width, height: height)
                let bitmap = CpuLayerBitmap(pixels: target.pixels, opaque: opaque)
                let glyphReset = inner.contains { $0.params.y == KIND_GLYPH } ? scene.atlasResets : nil
                entries[key] = Entry(ref: ref, bitmap: bitmap, flags: flags, glyphReset: glyphReset,
                                     imageHash: Self.imageHash(inner, atlas: &atlas), lastUsed: stamp)
                stats.entries = entries.count
                stats.bytes += ref.bytes
                stats.misses &+= 1
                stats.rasterizedPrimitives &+= UInt64(inner.count)
                needsPublish = true
                layers[index].cacheRef = ref
                skipUntil = layer.end
            }
        }
    }
}
