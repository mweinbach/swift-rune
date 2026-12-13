import RuneMotion

/// One live presenter layer. Motion targets and pinned display poses are kept
/// separately so releasing the pin resumes the analytically sampled target.
struct PresenterLayer: Sendable {
    var id: RetainedLayerId
    var contentId: UInt64?
    var generation: TargetGeneration
    var contentRev: UInt64
    var localBounds: PresentRect
    var clipRect: PresentRect
    var translation: PresenterVectorTrack
    var opacity: PresenterOpacityTrack
    var forceIsolated: Bool
    var pinnedForComposition: Bool
    var pinnedTranslation: Vec2
    var pinnedScroll: Vec2
    var scroll: PresenterScrollTrack?
    var hitRegions: [HitRegion]
    var resourceFences: [ResourceFence]

    init(_ desc: RetainedLayerDesc, contentRev: UInt64, allocEpoch: () -> UInt64) {
        id = desc.id
        contentId = desc.contentId
        generation = desc.generation
        self.contentRev = contentRev
        localBounds = desc.localBounds
        clipRect = desc.clipRect
        translation = PresenterVectorTrack(desc.translation)
        opacity = PresenterOpacityTrack(desc.opacity)
        forceIsolated = desc.forceIsolated
        pinnedForComposition = desc.pinnedForComposition
        pinnedTranslation = desc.translation
        scroll = desc.scroll.map { PresenterScrollTrack($0, viewport: desc.localBounds.size, epoch: allocEpoch()) }
        pinnedScroll = scroll?.offset ?? .zero
        hitRegions = desc.hitRegions
        resourceFences = dedupFences(desc.resourceFences)
    }

    mutating func updateBounds(_ bounds: PresentRect, clip: PresentRect) -> (report: ScrollReport?, clamped: Bool) {
        localBounds = bounds
        clipRect = clip
        guard let range = scroll?.populated,
              let (moved, edges) = scroll?.setPopulated(range, viewport: bounds.size) else { return (nil, false) }
        let report = moved || edges.isAny ? scroll?.makeReport(id, velocity: .zero) : nil
        return (report, edges.isAny)
    }

    static func snapshot(_ desc: RetainedLayerDesc, old: Self?, now: Double, contentRev: UInt64,
                         allocEpoch: () -> UInt64) -> (layer: Self, report: ScrollReport?, clamped: Bool) {
        guard let old, old.generation == desc.generation else {
            var fresh = Self(desc, contentRev: contentRev, allocEpoch: allocEpoch)
            let report = fresh.scroll?.makeReport(fresh.id, velocity: .zero)
            return (fresh, report, false)
        }
        let viewport = desc.localBounds.size
        let carry = old.scroll != nil && desc.scroll?.resetOnSnapshot == false
        var layer = Self(desc, contentRev: contentRev, allocEpoch: { carry ? 0 : allocEpoch() })
        func matchesTranslation(_ value: Vec2) -> Bool {
            abs(value.x - desc.translation.x) <= 0.05 && abs(value.y - desc.translation.y) <= 0.05
        }
        if old.translation.isMoving(now),
           matchesTranslation(old.translation.target) || matchesTranslation(old.translation.sample(now).position) {
            layer.translation = old.translation
        }
        if old.opacity.isMoving(now),
           abs(old.opacity.target - desc.opacity) <= 0.001 || abs(old.opacity.peek(now) - desc.opacity) <= 0.001 {
            layer.opacity = old.opacity
        }

        let report: ScrollReport?
        var clamped = false
        if carry, var track = old.scroll, let config = desc.scroll {
            track.decay = config.decay
            let (moved, edges) = track.setPopulated(config.populated, viewport: viewport)
            clamped = edges.isAny
            report = moved || clamped ? track.makeReport(layer.id, velocity: .zero) : nil
            layer.scroll = track
        } else {
            report = layer.scroll?.makeReport(layer.id, velocity: .zero)
        }
        if desc.pinnedForComposition && old.pinnedForComposition {
            layer.pinnedTranslation = old.pinnedTranslation
            layer.pinnedScroll = old.pinnedScroll
        } else {
            layer.pinnedTranslation = layer.translation.sample(now).position
            layer.pinnedScroll = layer.scroll?.peekOffset(now, viewport: viewport) ?? .zero
        }
        return (layer, report, clamped)
    }

    func isMoving(_ now: Double) -> Bool {
        opacity.isMoving(now) || (!pinnedForComposition && (translation.isMoving(now) || scroll?.isMoving(now) == true))
    }

    func description(at now: Double) -> RetainedLayerDesc {
        var desc = RetainedLayerDesc(id: id, generation: generation, localBounds: localBounds, clipRect: clipRect)
        desc.contentId = contentId
        desc.translation = pinnedForComposition ? pinnedTranslation : translation.sample(now).position
        desc.opacity = opacity.peek(now)
        desc.forceIsolated = forceIsolated
        desc.pinnedForComposition = pinnedForComposition
        if let scroll {
            let offset = pinnedForComposition ? pinnedScroll : scroll.peekOffset(now, viewport: localBounds.size)
            desc.scroll = ScrollConfig(populated: scroll.populated, initialOffset: offset, decay: scroll.decay)
        }
        desc.hitRegions = hitRegions
        desc.resourceFences = resourceFences
        return desc
    }

    var approxHeapBytes: Int {
        hitRegions.capacity * MemoryLayout<HitRegion>.stride + resourceFences.count * MemoryLayout<ResourceFence>.stride
    }
}

struct PresenterLayerVisual: Sendable {
    var order: UInt32
    var generation: TargetGeneration
    var contentRev: UInt64
    var screenBounds: PresentRect
    var visibleBounds: PresentRect?
    var scrollOffset: Vec2
    var opacity: Float
    var compositing: CompositingMode

    func pushDamage(previous: Self?, viewport: PresentRect, damage: inout [DamageRect]) {
        let after = opacity > 0 ? visibleBounds?.intersect(viewport) : nil
        guard let previous else {
            if let after { damage.append(DamageRect(rect: after, reason: .layerInserted)) }
            return
        }
        let reason: DamageReason
        if previous.screenBounds != screenBounds || previous.visibleBounds != visibleBounds {
            reason = .layerMoved
        } else if previous.scrollOffset != scrollOffset {
            reason = .layerScrolled
        } else if abs(previous.opacity - opacity) > 1e-5 || previous.compositing != compositing {
            reason = .layerOpacityChanged
        } else if previous.contentRev != contentRev || previous.generation != generation {
            reason = .layerContentChanged
        } else if previous.order != order {
            reason = .layerReordered
        } else {
            return
        }
        let before = previous.opacity > 0 ? previous.visibleBounds?.intersect(viewport) : nil
        if let before { damage.append(DamageRect(rect: before, reason: reason)) }
        if let after, after != before { damage.append(DamageRect(rect: after, reason: reason)) }
    }
}

func presenterHitOrder(_ layers: [PresenterLayer], samples: [LayerSample], viewport: PresentRect) -> [HitEntry] {
    var order: [HitEntry] = []
    order.reserveCapacity(layers.reduce(0) { $0 + $1.hitRegions.count })
    for index in layers.indices.reversed() {
        let layer = layers[index], sample = samples[index]
        guard let clip = sample.visibleBounds?.intersect(viewport) else { continue }
        let origin = Vec2(sample.screenBounds.x - sample.snappedScrollOffset.x,
                          sample.screenBounds.y - sample.snappedScrollOffset.y)
        for local in layer.hitRegions.indices.reversed() {
            let region = layer.hitRegions[local]
            guard region.pointerEvents, sample.opacity > 0 || region.hitTestInvisible else { continue }
            let screen = region.localRect.translated(origin)
            guard let clipped = screen.intersect(clip) else { continue }
            order.append(HitEntry(target: region.target, layer: layer.id, clippedRect: clipped,
                                  localOrigin: screen.origin, targetGeneration: region.generation,
                                  layerGeneration: layer.generation, localIdx: UInt32(clamping: local),
                                  hitTestInvisible: region.hitTestInvisible))
        }
    }
    return order
}
