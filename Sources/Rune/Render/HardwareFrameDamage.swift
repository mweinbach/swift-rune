import Foundation

/// Shared submission policy for the renderer's retained color target. The
/// upload baseline owns the instance shadow and can evict it independently.
/// Only the small per-page receipts live here between submissions.
struct HardwareFrameDamage: Sendable {
    private struct Receipt: Sendable {
        var images: [UInt64]
        var glyphs: [UInt64]
        var textEmitKey: UInt64
        var outlines: UUID?
        var outlineGeneration: UInt64?
        var subpixel: RenderSubpixelGeometry
        var blend: Bool
    }

    private var receipt: Receipt?
    private var hazards: DamageHazards?
    private var pyramidEpoch: UInt64 = 0
    private var pyramidDirtyFrom = 0
    private var tracker = FrameDamage()
    private var cull = DamageCullScratch()

    private var memory = DamageMemory()
    var gaugeBytes: Int { memory.bytes }

    private mutating func syncGauge() {
        var total = tracker.storageBytes + cull.storageBytes + (hazards?.storageBytes ?? 0)
        if let receipt { total += DamageMemory.bytes(receipt.images) + DamageMemory.bytes(receipt.glyphs) }
        memory.set(total)
    }

    mutating func trimUnused() {
        tracker.trimUnused()
        cull.trimUnused()
        hazards?.trimUnused()
        syncGauge()
    }

    mutating func reset() {
        receipt = nil
        hazards = nil
        pyramidEpoch = 0
        pyramidDirtyFrom = 0
        tracker = FrameDamage()
        cull.clear()
        memory.set(0)
    }

    /// Reject skipped/missing publications. Each dirty slot has to be
    /// relative to the renderer's actual uploaded page revision.
    static func imageChanges(_ frame: RenderFrame, previous: [UInt64]) -> DirtyImages {
        let current = frame.imagePageRevisions
        if current == previous { return .none }
        guard previous.count <= current.count,
              case let .rects(dirty) = frame.imageDamage,
              frame.imagePagePatches.count == current.count else { return .whole }
        for page in previous.indices where previous[page] != current[page] {
            guard frame.imagePagePatches[page]?.fromRevision == previous[page],
                  dirty.contains(where: { $0.page == page }) else { return .whole }
        }
        // Appending a fully initialized page cannot change any old one.
        // Direct uploads use zero as the predecessor only after checking
        // the new texture size. Runtime snapshots carry the atlas itself.
        for page in previous.count..<current.count {
            guard let change = dirty.first(where: { $0.page == page }),
                  change.rect == change.slot, change.rect.x == 0, change.rect.y == 0,
                  change.rect.z > 0, change.rect.w > 0 else { return .whole }
            if frame.imagePagePatches[page]?.fromRevision == 0 { continue }
            // With a single page, the runtime uses the legacy images slot.
            let atlas: RGBA8Atlas
            if frame.imagePages.indices.contains(page) { atlas = frame.imagePages[page] }
            else if current.count == 1 && page == 0 { atlas = frame.images }
            else { return .whole }
            guard atlas.width == Int(change.rect.z), atlas.height == Int(change.rect.w) else { return .whole }
        }
        let changed = dirty.filter {
            current.indices.contains($0.page) &&
                ($0.page >= previous.count || current[$0.page] != previous[$0.page])
        }
        return changed.isEmpty ? .whole : .rects(changed)
    }

    struct Submission {
        var plan: FrameDamagePlan
        var verifiedImagePatches = false
        var verifiedGlyphPatches = false
        var syntheticPresent = false
        var replaySurfaces = false
        var runs: SharedDamageRuns?
        var replayEpoch: UInt64 = 0
    }

    /// Only a full draw can refresh a pyramid. A disjoint patch may stale
    /// the source prefix even if the physical textures remain untouched.
    mutating func finish(whole: Bool, pyramid: UInt64) {
        if whole {
            pyramidEpoch = pyramid
            pyramidDirtyFrom = pyramid == 0 ? 0 : .max
        } else if pyramid != pyramidEpoch {
            pyramidEpoch = 0
            pyramidDirtyFrom = 0
        }
    }

    /// Return nil for custom, untracked and out-of-place frames. In that case
    /// the backend keeps its ordinary fallback and cannot reuse a prior proof.
    mutating func plan(_ frame: RenderFrame, previous: [RenderInstance]?, flat: Bool,
                       skipPrefix: Int, swap: UInt64, spatial: Bool = false,
                       packing: BackdropBlurPacking? = nil, pyramid: UInt64 = 0,
                       unchangedEffects: Bool = false, allowScroll: Bool = false,
                       surfaceDamage: PreparedSurfaceDamage = .none,
                       surfaceSource: (any NativeSurfaceDamageSource)? = nil,
                       shaderStatus: ((UInt64) -> ShaderStatus)? = nil) -> Submission? {
        guard let stream = frame.instanceStream, flat || spatial, !FrameDamage.wholeFrames,
              frame.width > 0, frame.height > 0,
              frame.surfaces.isEmpty || surfaceSource != nil, !flat || (frame.elementShaders.isEmpty && frame.filters.isEmpty),
              supportsDamageClear(frame.clearColor),
              !frame.glyphPageRevisions.isEmpty,
              !frame.imagePageRevisions.isEmpty || frame.imageDamage.isNone else {
            reset()
            return nil
        }

        defer { syncGauge() }
        let oldHazards = hazards
        let currentHazards = flat ? nil : DamageHazards(frame: frame, packing: packing,
                                                        unchangedEffects: unchangedEffects,
                                                        verifiedSurfaces: surfaceSource != nil, shaderStatus: shaderStatus)
        if currentHazards?.blocked != nil || (!flat && !frame.elidedLayers.isEmpty) {
            reset()
            return nil
        }
        hazards = currentHazards
        if (oldHazards == nil) != flat { tracker.reset() }
        let prior = receipt
        let current = Receipt(images: frame.imagePageRevisions, glyphs: frame.glyphPageRevisions,
                              textEmitKey: stream.textEmitKey, outlines: frame.outlines?.storeID,
                              outlineGeneration: frame.outlines?.generation, subpixel: frame.subpixelGeometry,
                              blend: frame.srgbBlend)
        receipt = current
        // A primed empty atlas can append its first complete page. A missing
        // receipt provides no such proof, even for a complete page upload.
        let dirty = prior.map { Self.imageChanges(frame, previous: $0.images) } ?? .whole
        if prior?.blend != current.blend || prior?.subpixel != current.subpixel ||
            prior?.textEmitKey != current.textEmitKey || prior?.outlines != current.outlines ||
            prior?.outlineGeneration != current.outlineGeneration || dirty.isWhole {
            tracker.reset()
        }
        let glyphsChanged = prior?.glyphs != current.glyphs
        let pendingFills = glyphsChanged && (frame.maskFills != nil || frame.glyphPageFills.contains { $0 != nil })
        let atlas = FrameDamageGlyphAtlas(resets: stream.glyphResets, rasterized: frame.glyphRasterized,
                                         dirtyRows: glyphsChanged, pendingFills: pendingFills)
        if surfaceDamage.plan == .whole { tracker.reset() }
        let result = tracker.planWithImages(previous: previous, instances: frame.instances,
                                            size: (UInt32(clamping: frame.width), UInt32(clamping: frame.height)),
                                            clear: frame.clearColor, swap: swap, atlas: atlas,
                                            fadeStops: frame.fadeStops, dirtyImages: dirty.asRects,
                                            dirtySurfaces: surfaceDamage.plan.dirty, skipPrefix: skipPrefix,
                                            allowScroll: allowScroll)
        LiveFrameLog.current?.frame?.noteChange(tracker.seen)
        tracker.releaseInstanceCopy()
        if surfaceDamage.plan == .whole { return Submission(plan: .all("surface")) }
        var submission = Submission(plan: result.plan, verifiedImagePatches: !dirty.asRects.isEmpty)
        switch result.plan {
        case .all:
            break
        case let .part(_, present), let .scrollBlit(_, _, present):
            // The tracker validated appended slots and any overwritten glyphs
            // against the actual scissors. A reset or unproven fill is whole.
            submission.verifiedGlyphPatches = glyphsChanged
            submission.syntheticPresent = tracker.syntheticPresent
            let size = (UInt32(clamping: frame.width), UInt32(clamping: frame.height))
            let scissors: [SIMD4<Int32>]
            if case let .scrollBlit(_, draw, _) = result.plan {
                scissors = draw.map(DamageCull.edges)
            } else {
                scissors = present
            }
            // A culled run can omit the fence where a native texture was
            // inserted, or the texture may be the only ink in this region.
            // Preserve painter order under the same scissors in that case.
            guard surfaceDamage.covered(by: present) else { return Submission(plan: .all("surface")) }
            if surfaceDamage.hasDraws, let source = surfaceSource {
                if case .scrollBlit = result.plan, source.anyDrawOverlapsI32(present) {
                    return Submission(plan: .all("surface"))
                }
                submission.replaySurfaces = source.anyDrawOverlapsI32(scissors)
                if submission.replaySurfaces && currentHazards?.blurs.isEmpty == false {
                    return Submission(plan: .all("surface"))
                }
            }
            submission.runs = try? cull.cull(frame.instances, size: size, rects: scissors)
            if let currentHazards {
                func whole(_ reason: String) -> Submission { Submission(plan: .all(reason)) }
                if stream.patchBase != nil,
                   let why = currentHazards.checkSlots(stream.patched, current: frame.instances, previous: previous) {
                    return whole(why)
                }
                let end = (currentHazards.blurs.last?.at ?? -1) + 1
                var common = DamageHazards.commonPrefix(previous ?? [], frame.instances, through: end)
                if let image = result.firstDirtyImage { common = min(common, image) }
                if let fence = surfaceDamage.firstChangedBefore { common = min(common, fence) }
                if glyphsChanged || pendingFills { common = 0 }
                if pyramid == 0 || pyramidEpoch != pyramid { pyramidDirtyFrom = 0 }
                pyramidDirtyFrom = min(pyramidDirtyFrom, common)
                let allowLayerRedraw: Bool
                if case .scrollBlit = result.plan { allowLayerRedraw = false } else { allowLayerRedraw = true }
                if let reason = currentHazards.rejection(previous: oldHazards, rects: present,
                                                         firstChanged: common, cachedBefore: pyramidDirtyFrom,
                                                         allowLayerRedraw: allowLayerRedraw) {
                    return whole(reason)
                }
                guard let runs = submission.runs, !runs.layersReached || allowLayerRedraw else { return whole("layer") }
                // Cached blur replay may split a range at a backdrop marker.
                // Never split a complete layer into unbalanced pieces.
                if runs.layersReached && !currentHazards.blurs.isEmpty { return whole("layer") }
                let (separated, replay) = currentHazards.separatingBlurs(runs, rects: scissors)
                submission.runs = separated
                if replay { submission.replayEpoch = pyramidEpoch }
            }
        }
        return submission
    }
}
