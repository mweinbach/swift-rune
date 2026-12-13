import Foundation

/// Geometry of a prepared surface draw. Do not keep the surface, its imported
/// texture or any producer lease alive after the renderer releases that picture.
internal struct TrackedSurfaceDraw {
    private struct Geometry: Equatable {
        let draw: SurfaceStamp
        let upright: SIMD2<UInt32>
        let crop: CropRect
        let orient: Orient
        let mirrored: Bool
        let format: SurfacePixelFormat
        let color: SurfaceColorInfo
        let peak: UInt32?
        let punch: Bool
    }

    let key: UInt
    let beforeInstance: UInt32
    let revision, frameId: UInt64
    let screenBounds: SIMD4<UInt32>?
    var enclosingScope: UInt64 = 0
    var inPlainScope = true
    private let geometry: Geometry
    private let rect, clip, imageRect: SIMD4<Float>
    private let coded: SIMD2<UInt32>
    private let exact: Bool
    private let delta: ByteFrameDelta?

    var punch: Bool { geometry.punch }

    init(_ draw: SurfaceDraw, frame: NativeSurfaceVideoFrame, revision: UInt64, mirrored: Bool,
         punch: Bool, viewport: (UInt32, UInt32)) {
        key = draw.surface.key
        beforeInstance = draw.beforeInstance
        self.revision = revision
        frameId = frame.id
        let upright = frame.displaySize
        coded = SIMD2(frame.size.0, frame.size.1)
        geometry = Geometry(draw: draw.stamp(revision: 0), upright: SIMD2(upright.0, upright.1),
                            crop: frame.crop, orient: frame.orient, mirrored: mirrored,
                            format: frame.format, color: frame.color,
                            peak: frame.hdrPeakNits?.bitPattern, punch: punch)
        rect = draw.rect
        clip = draw.clip
        (imageRect, exact) = draw.imageGeometry(frame: frame)
        delta = frame.byteDelta
        screenBounds = Self.bounds(rect.x, rect.y, rect.x + rect.z, rect.y + rect.w,
                                   clip: clip, viewport: viewport)
    }

    func samePlacement(as other: Self) -> Bool {
        enclosingScope == other.enclosingScope && inPlainScope == other.inPlainScope && geometry == other.geometry
    }

    /// Input corners are clipped in screen space, then inflated by one pixel
    /// for antialiased edges. Damage rectangles and clip use exclusive far edges.
    static func bounds(_ x: Float, _ y: Float, _ right: Float, _ bottom: Float, clip: SIMD4<Float>,
                       viewport: (UInt32, UInt32)) -> SIMD4<UInt32>? {
        guard x.isFinite, y.isFinite, right.isFinite, bottom.isFinite, x < right, y < bottom,
              clip.x.isFinite, clip.y.isFinite, clip.z.isFinite, clip.w.isFinite,
              viewport.0 > 0, viewport.1 > 0 else { return nil }
        let x0 = max(0, (max(x, clip.x) - 1).rounded(.down))
        let y0 = max(0, (max(y, clip.y) - 1).rounded(.down))
        let x1 = min(Float(viewport.0), (min(right, clip.z) + 1).rounded(.up))
        let y1 = min(Float(viewport.1), (min(bottom, clip.w) + 1).rounded(.up))
        guard x1 > x0, y1 > y0 else { return nil }
        return SIMD4(UInt32(clamping: UInt64(x0)), UInt32(clamping: UInt64(y0)),
                     UInt32(clamping: UInt64(x1)), UInt32(clamping: UInt64(y1)))
    }

    func appendDamage(since previous: Self, to rects: inout [SIMD4<UInt32>], viewport: (UInt32, UInt32)) {
        guard geometry.orient == .up, !geometry.mirrored,
              geometry.crop == .full((coded.x, coded.y)), previous.frameId != frameId,
              let delta, delta.predecessorFrameId == previous.frameId, let dirty = delta.dirtyRects else {
            if let screenBounds { rects.append(screenBounds) }
            return
        }
        for subrect in dirty {
            if let mapped = map(subrect, viewport: viewport) { rects.append(mapped) }
        }
    }

    private func map(_ subrect: SIMD4<UInt32>, viewport: (UInt32, UInt32)) -> SIMD4<UInt32>? {
        let chroma = geometry.format.isBiplanar
        guard let r = ByteFrameDelta.clamp(subrect, width: coded.x, height: coded.y, biplanar: chroma),
              imageRect.z > 0, imageRect.w > 0, imageRect.z.isFinite, imageRect.w.isFinite else { return nil }
        let x0, y0, x1, y1: Float
        if exact {
            // The one-to-one path uses integer texture loads.
            x0 = imageRect.x + Float(r.x)
            y0 = imageRect.y + Float(r.y)
            x1 = imageRect.x + Float(r.x + r.z)
            y1 = imageRect.y + Float(r.y + r.w)
        } else {
            // Half a source texel covers linear filtering (one luma texel for
            // chroma). Include another half-screen-pixel for minification taps.
            let pad: Float = chroma && geometry.draw.filter == .linear ? 1 : 0.5
            let sx = imageRect.z / Float(coded.x), sy = imageRect.w / Float(coded.y)
            x0 = imageRect.x + (Float(r.x) - pad) * sx - 0.5
            y0 = imageRect.y + (Float(r.y) - pad) * sy - 0.5
            x1 = imageRect.x + (Float(r.x + r.z) + pad) * sx + 0.5
            y1 = imageRect.y + (Float(r.y + r.w) + pad) * sy + 0.5
        }
        return Self.bounds(max(x0, rect.x), max(y0, rect.y), min(x1, rect.x + rect.z), min(y1, rect.y + rect.w),
                           clip: clip, viewport: viewport)
    }
}

/// Compare only against the most recent submitted picture. A canceled prepare,
/// failed acquire or several coalesced producer wakes cannot advance this baseline.
internal final class NativeSurfaceDamageTracker {
    private struct Mode: Equatable {
        let srgb: Bool
        let headroom: UInt32
        let viewport: SIMD2<UInt32>
    }

    private var committed: [TrackedSurfaceDraw] = []
    private var latest: [TrackedSurfaceDraw] = []
    private var committedMode: Mode?
    private var mode: Mode?
    private var submitted = false
    private let commitLock = NSLock()

    private(set) var activeRects: [SIMD4<UInt32>] = []
    private(set) var removedRects: [SIMD4<UInt32>] = []
    private(set) var changedBefores: [UInt32] = []
    private(set) var forceWhole = false

    func markCommitted() { commitLock.withLock { submitted = true } }

    var isEmpty: Bool { latest.isEmpty }
    var beforeInstances: [UInt32] { latest.map(\.beforeInstance) }
    var unchanged: Bool { changedBefores.isEmpty && !forceWhole }

    func anyDrawOverlaps(_ rects: [SIMD4<Int32>]) -> Bool {
        guard !rects.isEmpty else { return false }
        for draw in latest {
            guard let b = draw.screenBounds else { continue }
            if rects.contains(where: {
                Int32(clamping: b.x) < $0.z && $0.x < Int32(clamping: b.z) &&
                Int32(clamping: b.y) < $0.w && $0.y < Int32(clamping: b.w)
            }) { return true }
        }
        return false
    }

    @discardableResult
    func update(_ draws: [TrackedSurfaceDraw], srgb: Bool, headroom: Float, viewport: (UInt32, UInt32)) -> Bool {
        if commitLock.withLock({ let commit = submitted; submitted = false; return commit }) {
            committed = latest
            committedMode = mode
        }
        latest = draws
        mode = Mode(srgb: srgb, headroom: headroom.bitPattern, viewport: SIMD2(viewport.0, viewport.1))
        return recompute()
    }

    @discardableResult
    func syncScopes(_ scopes: [(UInt64, Bool)]) -> Bool {
        var changed = false
        for i in 0..<min(scopes.count, latest.count) {
            let (sig, plain) = scopes[i]
            if latest[i].enclosingScope != sig || latest[i].inPlainScope != plain {
                latest[i].enclosingScope = sig
                latest[i].inPlainScope = plain
                changed = true
            }
        }
        return changed ? recompute() : unchanged
    }

    private func recompute() -> Bool {
        guard let mode else { return true }
        activeRects.removeAll(keepingCapacity: true)
        removedRects.removeAll(keepingCapacity: true)
        changedBefores.removeAll(keepingCapacity: true)
        let viewport = (mode.viewport.x, mode.viewport.y)
        let changedMode = committedMode.map { $0 != mode } == true && (!latest.isEmpty || !committed.isEmpty)
        var nonPlainScope = false
        if changedMode {
            for draw in committed { changedBefores.append(draw.beforeInstance) }
            for draw in latest { changedBefores.append(draw.beforeInstance) }
        }

        var matched = [Bool](repeating: false, count: committed.count)
        for (i, draw) in latest.enumerated() {
            let sameIndex = committed.indices.contains(i) && !matched[i] && committed[i].key == draw.key
            guard let j = sameIndex ? i : committed.indices.first(where: {
                !matched[$0] && committed[$0].key == draw.key
            }) else {
                nonPlainScope = nonPlainScope || !draw.inPlainScope
                changedBefores.append(draw.beforeInstance)
                if let b = draw.screenBounds { activeRects.append(b) }
                continue
            }
            matched[j] = true
            let prior = committed[j]
            let moved = i != j || !draw.samePlacement(as: prior)
            guard moved || draw.revision != prior.revision else { continue }
            nonPlainScope = nonPlainScope || !draw.inPlainScope || !prior.inPlainScope
            changedBefores.append(prior.beforeInstance)
            changedBefores.append(draw.beforeInstance)
            if moved {
                if let b = prior.screenBounds { removedRects.append(b) }
                if let b = draw.screenBounds { activeRects.append(b) }
            } else {
                draw.appendDamage(since: prior, to: &activeRects, viewport: viewport)
            }
        }
        for i in committed.indices where !matched[i] {
            let removed = committed[i]
            nonPlainScope = nonPlainScope || !removed.inPlainScope
            changedBefores.append(removed.beforeInstance)
            if let b = removed.screenBounds { removedRects.append(b) }
        }
        forceWhole = changedMode || nonPlainScope || latest.contains(where: \.punch) || committed.contains(where: \.punch)
        if changedBefores.count > 1 {
            changedBefores.sort()
            var write = 1
            for read in 1..<changedBefores.count where changedBefores[read] != changedBefores[write - 1] {
                changedBefores[write] = changedBefores[read]
                write += 1
            }
            changedBefores.removeLast(changedBefores.count - write)
        }
        return !changedMode && !nonPlainScope && changedBefores.isEmpty
    }
}

#if canImport(CRuneGL)
extension PortableGLSurfaces {
    var blocksInPlace: Bool { surfaceDamage.forceWhole }
    var activeDamageRects: [SIMD4<UInt32>] { surfaceDamage.activeRects }
    var removedDamageRects: [SIMD4<UInt32>] { surfaceDamage.removedRects }
    var changedBeforeInstances: [UInt32] { surfaceDamage.changedBefores }
    func anyDrawOverlapsI32(_ rects: [SIMD4<Int32>]) -> Bool { surfaceDamage.anyDrawOverlaps(rects) }
    @discardableResult func syncEnclosingScopes(_ scopes: [(UInt64, Bool)]) -> Bool { surfaceDamage.syncScopes(scopes) }
    func markFrameCommitted() { surfaceDamage.markCommitted() }
}
#endif

#if canImport(Metal) || canImport(CRuneGL)
public extension SurfaceRenderer {
    var len: Int { count }
    var blocksInPlace: Bool { surfaceDamage.forceWhole || (isEmpty && hasPendingSubmit) }
    var activeDamageRects: [SIMD4<UInt32>] { surfaceDamage.activeRects }
    var removedDamageRects: [SIMD4<UInt32>] { surfaceDamage.removedRects }
    var changedBeforeInstances: [UInt32] { surfaceDamage.changedBefores }
    func anyDrawOverlapsI32(_ rects: [SIMD4<Int32>]) -> Bool { surfaceDamage.anyDrawOverlaps(rects) }
    @discardableResult func syncEnclosingScopes(_ scopes: [(UInt64, Bool)]) -> Bool { surfaceDamage.syncScopes(scopes) }
    func markFrameCommitted() { surfaceDamage.markCommitted() }
}
#endif
