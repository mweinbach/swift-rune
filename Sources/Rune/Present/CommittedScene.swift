import RuneMotion
import RunePerf

private func bumpPresenterCounter(_ value: inout UInt64) -> UInt64 {
    let current = value
    value = max(1, value &+ 1)
    return current
}

struct PatchSceneResult {
    var fallbacks: [FallbackRejection] = []
    var scrollReports: [ScrollReport] = []
    var scrollClamps: UInt64 = 0
    var coalescedUpdates: UInt64 = 0

    mutating func pushScroll(_ report: ScrollReport?, clamped: Bool) {
        if clamped { scrollClamps = presentAdding(scrollClamps) }
        if let report { scrollReports.append(report) }
    }
}

struct PresenterSampleOutcome {
    var frame: PresentedFrame
    var scrollReports: [ScrollReport]
    var scrollClamps: UInt64
}

private extension PresenterLayer {
    mutating func apply(_ property: PropertyUpdate, now: Double, result: inout PatchSceneResult,
                        nextEpoch: inout UInt64) {
        let size = localBounds.size
        func report(moved: Bool, edges: ClampedEdges, velocity: Vec2 = .zero) {
            let message = (moved || edges.isAny) ? scroll?.makeReport(id, velocity: velocity) : nil
            result.pushScroll(message, clamped: edges.isAny)
        }
        switch property {
        case let .setTranslation(_, target, spring):
            translation.retarget(now, target: target, spring: spring)
        case let .setOpacity(_, target, spring, isolated):
            if let isolated { forceIsolated = isolated }
            opacity.retarget(now, target: target, spring: spring)
        case let .setClip(_, clip):
            clipRect = clip
        case let .setPopulatedRange(_, range):
            if let (moved, edges) = scroll?.setPopulated(range, viewport: size) {
                report(moved: moved, edges: edges)
            }
        case let .setPinnedForComposition(_, pinned):
            if pinned && !pinnedForComposition {
                pinnedTranslation = translation.sample(now).position
                pinnedScroll = scroll?.peekOffset(now, viewport: size) ?? .zero
            }
            pinnedForComposition = pinned
        case let .scrollDelta(_, delta):
            if !pinnedForComposition, let (moved, edges) = scroll?.applyDelta(delta, now: now, viewport: size) {
                report(moved: moved, edges: edges)
            }
        case let .scrollImpulse(_, velocity, decay):
            if !pinnedForComposition,
               let state = scroll?.startMomentum(velocity, decay: decay, now: now, viewport: size) {
                report(moved: state.moved, edges: state.edges, velocity: state.velocity)
            }
        case .stopScrollMomentum:
            if let state = scroll?.stopMomentum(now, viewport: size) {
                report(moved: state.moved, edges: state.clampedEdges)
            }
        case let .scrollCommit(_, correction):
            guard !pinnedForComposition,
                  let state = scroll?.applyCorrection(correction, now: now, viewport: size, nextEpoch: {
                      bumpPresenterCounter(&nextEpoch)
                  }), state.accepted else { return }
            let message = state.emitReport ? scroll?.makeReport(id, velocity: state.velocity) : nil
            result.pushScroll(message, clamped: state.clampedEdges.isAny)
        }
    }

    mutating func sample(_ time: Double, snap: SnapPolicy, scale: Float, refill: Float,
                         output: inout PresenterSampleOutcome) -> LayerSample {
        let (alpha, fading) = opacity.sampleAndSettle(time)
        let mode = CompositingMode.forOpacity(alpha, forceIsolated: forceIsolated)
        let (position, velocity, moving) = pinnedForComposition
            ? (pinnedTranslation, Vec2.zero, false) : translation.sampleAndSettle(time)
        let size = localBounds.size
        var state = PresenterScrollSample()
        if let range = scroll?.populated {
            if pinnedForComposition {
                state.offset = pinnedScroll
            } else if let s = scroll?.sample(time, viewport: size) {
                state = s
                let clamped = s.clampedEdges.isAny
                if clamped { output.scrollClamps = presentAdding(output.scrollClamps) }
                if s.moved || clamped, let report = scroll?.makeReport(id, velocity: s.velocity) {
                    output.scrollReports.append(report)
                }
                if let hint = range.prefetchHint(layer: id, offset: s.offset, velocity: s.velocity,
                                                 viewport: size, refillHorizonS: refill) {
                    output.frame.prefetchHints.append(hint)
                }
            }
        }
        let active = fading || moving || state.stillMoving
        let snapped = snap.snapTranslation(position, dpiScale: scale, moving: moving)
        let offset = snap.snapTranslation(state.offset, dpiScale: scale, moving: state.stillMoving)
        let screen = localBounds.translated(snapped)
        return LayerSample(id: id, contentId: contentId, localBounds: localBounds, clipRect: clipRect,
                           screenBounds: screen, visibleBounds: screen.intersect(clipRect),
                           populatedScroll: scroll?.populated, translation: position, snappedTranslation: snapped,
                           translationVelocity: velocity, scrollOffset: state.offset, snappedScrollOffset: offset,
                           scrollVelocity: state.velocity, compositing: mode, opacity: alpha, generation: generation,
                           clampedEdges: state.clampedEdges, hasActiveMotion: active,
                           pinnedForComposition: pinnedForComposition)
    }
}

/// The committed property tree and its live target registry. All structural
/// changes pin replacement resources before releasing the old layer references.
public struct CommittedScene: Sendable {
    private static let gauge = MemoryGauge.heap("rune.present.scene")
    private var lease = MemoryLease.empty(gauge: Self.gauge)
    public private(set) var sceneGen: SceneGeneration = 0
    public private(set) var surfaceGen: SurfaceGeneration = 0
    public private(set) var deviceGen: DeviceGeneration = 0
    public private(set) var viewport: PresentRect
    public private(set) var dpiScale: Float
    public private(set) var targets = TargetRegistry()
    private(set) var targetsGen: UInt64 = 0

    private var snapPolicy: SnapPolicy
    private var prefetchRefillS: Float
    private var nextScrollEpoch: UInt64 = 1
    private var nextContentRev: UInt64 = 1
    private var layers: [PresenterLayer] = []
    private var index: [RetainedLayerId: Int] = [:]
    private var previous: [RetainedLayerId: PresenterLayerVisual] = [:]
    private var scratch: [RetainedLayerId: PresenterLayerVisual] = [:]
    private var fullDamagePending = true

    public init(viewport: PresentRect, dpiScale: Float, snapPolicy: SnapPolicy = .wholeDevicePixelWhenSettled,
                prefetchRefillS: Float = 0.05) {
        self.viewport = viewport
        self.dpiScale = presentScale(dpiScale)
        self.snapPolicy = snapPolicy
        self.prefetchRefillS = prefetchRefillS.isFinite ? max(0, prefetchRefillS) : 0
    }

    public var layerCount: Int { layers.count }
    public func hasActiveMotion(_ nowS: Double) -> Bool { layers.contains { $0.isMoving(nowS) } }

    @discardableResult
    public mutating func installSnapshot(_ snapshot: SceneSnapshot, nowS: Double, fences: inout FenceTracker,
                                         released: inout [ResourceFence]) -> [FallbackRejection] {
        installSnapshotWithReports(snapshot, nowS: nowS, fences: &fences, released: &released).fallbacks
    }

    mutating func installSnapshotWithReports(_ snapshot: SceneSnapshot, nowS: Double,
                                             fences: inout FenceTracker, released: inout [ResourceFence])
        -> PatchSceneResult {
        var result = PatchSceneResult()
        var seen: [RetainedLayerId: Int] = [:]
        for (i, desc) in snapshot.layers.enumerated() {
            if let reason = desc.traits.firstUnsupported {
                seen.removeValue(forKey: desc.id)
                result.fallbacks.append(FallbackRejection(layer: desc.id, reason: reason))
            } else {
                seen[desc.id] = i
            }
        }
        var next: [PresenterLayer] = []
        next.reserveCapacity(seen.count)
        var nextIndex: [RetainedLayerId: Int] = [:]
        var nextTargets = TargetRegistry()
        for (i, desc) in snapshot.layers.enumerated() where seen[desc.id] == i {
            let old = index[desc.id].map { layers[$0] }
            let rev = bumpPresenterCounter(&nextContentRev)
            let (layer, report, clamped) = PresenterLayer.snapshot(desc, old: old, now: nowS, contentRev: rev) {
                bumpPresenterCounter(&nextScrollEpoch)
            }
            result.pushScroll(report, clamped: clamped)
            fences.pinMany(layer.resourceFences)
            nextTargets.registerLayer(layer.id, generation: layer.generation, hitRegions: layer.hitRegions)
            nextIndex[layer.id] = next.count
            next.append(layer)
        }
        for old in layers { fences.unpinMany(old.resourceFences, released: &released) }
        layers = next
        index = nextIndex
        targets = nextTargets
        targetsGen &+= 1
        previous.removeAll(keepingCapacity: true)
        scratch.removeAll(keepingCapacity: true)
        sceneGen = snapshot.sceneGen
        surfaceGen = snapshot.surfaceGen
        deviceGen = snapshot.deviceGen
        viewport = snapshot.viewport
        dpiScale = presentScale(snapshot.dpiScale)
        fullDamagePending = true
        updateGauge()
        return result
    }

    mutating func applyPatch(_ input: ScenePatch, nowS: Double, fences: inout FenceTracker,
                             released: inout [ResourceFence]) -> PatchSceneResult {
        var patch = input
        patch.coalesceInPlace()
        var result = PatchSceneResult(coalescedUpdates: patch.coalescedCount)
        sceneGen = patch.sceneGen
        for operation in patch.ops {
            switch operation {
            case let .structural(op):
                applyStructural(op, fences: &fences, released: &released, result: &result)
            case let .property(property):
                if let i = index[property.layerId] {
                    layers[i].apply(property, now: nowS, result: &result, nextEpoch: &nextScrollEpoch)
                }
            }
        }
        updateGauge()
        return result
    }

    private mutating func applyStructural(_ op: StructuralOp, fences: inout FenceTracker,
                                          released: inout [ResourceFence], result: inout PatchSceneResult) {
        switch op {
        case let .insert(desc, at):
            if let reason = desc.traits.firstUnsupported {
                remove(desc.id, fences: &fences, released: &released)
                result.fallbacks.append(FallbackRejection(layer: desc.id, reason: reason))
                return
            }
            let rev = bumpPresenterCounter(&nextContentRev)
            let layer = PresenterLayer(desc, contentRev: rev) { bumpPresenterCounter(&nextScrollEpoch) }
            fences.pinMany(layer.resourceFences)
            remove(layer.id, fences: &fences, released: &released)
            targets.registerLayer(layer.id, generation: layer.generation, hitRegions: layer.hitRegions)
            targetsGen &+= 1
            layers.insert(layer, at: min(layers.count, max(0, at ?? layers.count)))
            rebuildIndices()
        case let .remove(id):
            remove(id, fences: &fences, released: &released)
        case let .reorder(id, newIndex):
            guard let i = index[id] else { return }
            let destination = min(layers.count - 1, max(0, newIndex))
            if i != destination {
                let removed = layers.remove(at: i)
                layers.insert(removed, at: destination)
                rebuildIndices()
            }
        case let .replaceHitRegions(id, generation, regions):
            guard let i = index[id] else { return }
            targets.unregisterLayer(id, generation: layers[i].generation, hitRegions: layers[i].hitRegions)
            layers[i].generation = generation
            layers[i].hitRegions = regions
            targets.registerLayer(id, generation: generation, hitRegions: regions)
            targetsGen &+= 1
        case let .updateResourceFences(id, replacement):
            guard let i = index[id] else { return }
            let next = dedupFences(replacement)
            fences.pinMany(next)
            fences.unpinMany(layers[i].resourceFences, released: &released)
            layers[i].resourceFences = next
            layers[i].contentRev = bumpPresenterCounter(&nextContentRev)
        case let .markContentDirty(id, content):
            guard let i = index[id] else { return }
            layers[i].contentRev = bumpPresenterCounter(&nextContentRev)
            if let content { layers[i].contentId = content }
        case let .updateBounds(id, bounds, clip):
            guard let i = index[id] else { return }
            let (report, clamped) = layers[i].updateBounds(bounds, clip: clip)
            result.pushScroll(report, clamped: clamped)
        case let .setViewport(next, scale):
            let sanitized = presentScale(scale)
            if viewport != next || abs(dpiScale - sanitized) > 1e-6 {
                viewport = next
                dpiScale = sanitized
                fullDamagePending = true
            }
        }
    }

    private mutating func remove(_ id: RetainedLayerId, fences: inout FenceTracker,
                                 released: inout [ResourceFence]) {
        guard let i = index[id] else { return }
        let removed = layers.remove(at: i)
        targets.unregisterLayer(id, generation: removed.generation, hitRegions: removed.hitRegions)
        targetsGen &+= 1
        fences.unpinMany(removed.resourceFences, released: &released)
        rebuildIndices()
    }

    private mutating func rebuildIndices() {
        index.removeAll(keepingCapacity: true)
        for (i, layer) in layers.enumerated() { index[layer.id] = i }
    }

    mutating func sampleFrame(_ id: FrameId, sampleTimeS: Double, targetPresentS: Double) -> PresenterSampleOutcome {
        let timing = PresenterFrameTiming(sampleTimeS: sampleTimeS, targetPresentS: targetPresentS)
        let frame = PresentedFrame(frameId: id, sceneGen: sceneGen, surfaceGen: surfaceGen, deviceGen: deviceGen,
                                   dpiScale: dpiScale, viewport: viewport, timing: timing)
        var output = PresenterSampleOutcome(frame: frame, scrollReports: [], scrollClamps: 0)
        output.frame.layers.reserveCapacity(layers.count)
        output.frame.resourceFences.reserveCapacity(layers.reduce(0) { $0 + $1.resourceFences.count })
        if fullDamagePending && !viewport.isEmpty {
            output.frame.damage.append(DamageRect(rect: viewport, reason: .fullReset))
        }
        for i in layers.indices {
            let sample = layers[i].sample(sampleTimeS, snap: snapPolicy, scale: dpiScale,
                                          refill: prefetchRefillS, output: &output)
            let visual = PresenterLayerVisual(
                order: UInt32(clamping: i), generation: sample.generation, contentRev: layers[i].contentRev,
                screenBounds: sample.screenBounds, visibleBounds: sample.visibleBounds,
                scrollOffset: sample.snappedScrollOffset, opacity: sample.opacity, compositing: sample.compositing
            )
            if !fullDamagePending {
                visual.pushDamage(previous: previous[sample.id], viewport: viewport, damage: &output.frame.damage)
            }
            scratch[sample.id] = visual
            output.frame.layers.append(sample)
            output.frame.resourceFences.append(contentsOf: layers[i].resourceFences)
            if sample.hasActiveMotion { output.frame.hasActiveMotion = true }
        }
        if !fullDamagePending {
            for (id, prior) in previous where scratch[id] == nil && prior.opacity > 0 {
                if let rect = prior.visibleBounds?.intersect(viewport) {
                    output.frame.damage.append(DamageRect(rect: rect, reason: .layerRemoved))
                }
            }
        }
        fullDamagePending = false
        swap(&previous, &scratch)
        scratch.removeAll(keepingCapacity: true)
        output.frame.hitOrder = presenterHitOrder(layers, samples: output.frame.layers, viewport: viewport)
        output.frame.resourceFences = dedupFences(output.frame.resourceFences)
        updateGauge()
        return output
    }

    public func snapshotAt(nextSeq: UInt64, nowS: Double) -> SceneSnapshot {
        SceneSnapshot(sceneGen: sceneGen, surfaceGen: surfaceGen, deviceGen: deviceGen, nextSeq: nextSeq,
                      viewport: viewport, dpiScale: dpiScale, layers: layers.map { $0.description(at: nowS) })
    }

    public mutating func clear(fences: inout FenceTracker, released: inout [ResourceFence]) {
        for layer in layers { fences.unpinMany(layer.resourceFences, released: &released) }
        layers.removeAll(keepingCapacity: layers.capacity <= 64)
        index.removeAll(keepingCapacity: index.capacity <= 64)
        targets.clear()
        targetsGen &+= 1
        fullDamagePending = true
        previous.removeAll(keepingCapacity: previous.capacity <= 64)
        scratch.removeAll(keepingCapacity: scratch.capacity <= 64)
        updateGauge()
    }

    mutating func setSurfaceGen(_ generation: SurfaceGeneration) {
        surfaceGen = generation
        fullDamagePending = true
    }

    mutating func setDeviceGen(_ generation: DeviceGeneration) {
        deviceGen = generation
        fullDamagePending = true
    }

    public var approxHeapBytes: Int {
        let table = layers.capacity * MemoryLayout<PresenterLayer>.stride
        let lookup = index.capacity * (MemoryLayout<RetainedLayerId>.stride + MemoryLayout<Int>.stride)
        let visual = (previous.capacity + scratch.capacity)
            * (MemoryLayout<RetainedLayerId>.stride + MemoryLayout<PresenterLayerVisual>.stride)
        return table + lookup + visual + targets.approxHeapBytes + layers.reduce(0) { $0 + $1.approxHeapBytes }
    }

    private mutating func updateGauge() {
        if !isKnownUniquelyReferenced(&lease) { lease = .empty(gauge: Self.gauge) }
        lease.set(Int64(approxHeapBytes))
    }
}
