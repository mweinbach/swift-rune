import RuneMotion

public struct CompositeShift: Sendable, Equatable {
    public var zSlot: Int
    public var surfaceSlot: Int
    public var inserted: Int

    public init(zSlot: Int, surfaceSlot: Int, inserted: Int) {
        self.zSlot = zSlot
        self.surfaceSlot = surfaceSlot
        self.inserted = inserted
    }
}

/// A sorted insertion map. Surface commands anchored at the same instance
/// index can still land on opposite sides of a retained span.
public struct CompositeShifts: Sendable, Equatable {
    public var entries: [CompositeShift]

    public init(entries: [CompositeShift] = []) {
        self.entries = entries
    }

    public mutating func clear() { entries.removeAll(keepingCapacity: true) }

    public func offsetFor(_ baseIndex: UInt32) -> UInt32 {
        surfaceOffsetFor(Int.max, baseBefore: baseIndex)
    }

    public func surfaceOffsetFor(_ surfaceIdx: Int, baseBefore: UInt32) -> UInt32 {
        var result = baseBefore
        for entry in entries {
            if entry.zSlot > Int(baseBefore) { break }
            if entry.zSlot < Int(baseBefore) || surfaceIdx >= entry.surfaceSlot {
                result = presentAdding(result, UInt32(clamping: entry.inserted))
            }
        }
        return result
    }

    public func baseIndexFor(_ compositedIndex: Int) -> Int? {
        guard compositedIndex >= 0 else { return nil }
        var index = compositedIndex
        for entry in entries {
            guard index >= entry.zSlot else { break }
            guard index - entry.zSlot >= entry.inserted else { return nil }
            index -= entry.inserted
        }
        return index
    }

    public func rangeIsContiguous(baseStart: Int, baseEnd: Int) -> Bool {
        !entries.contains { $0.inserted > 0 && $0.zSlot > baseStart && $0.zSlot < baseEnd }
    }

    public var fingerprint: UInt64 {
        var h = 0xcbf2_9ce4_8422_2325 ^ UInt64(entries.count)
        for entry in entries {
            for v in [entry.zSlot, entry.surfaceSlot, entry.inserted] {
                h = (h ^ UInt64(truncatingIfNeeded: v)) &* 0x0000_0100_0000_01b3
            }
        }
        return h
    }
}

private let clipMatchEpsilon: Float = 1e-2
private let openClipEdge: Float = 1e6

public func normalizeOuterClip(_ instances: inout [RenderInstance], outerClipPx: SIMD4<Float>) {
    for i in instances.indices where instances[i].primitiveKind != .layerEnd {
        var clip = instances[i].clip
        if clip.x <= outerClipPx.x + clipMatchEpsilon { clip.x = NO_CLIP.x }
        if clip.y <= outerClipPx.y + clipMatchEpsilon { clip.y = NO_CLIP.y }
        if clip.z >= outerClipPx.z - clipMatchEpsilon { clip.z = NO_CLIP.z }
        if clip.w >= outerClipPx.w - clipMatchEpsilon { clip.w = NO_CLIP.w }
        instances[i].clip = clip
    }
}

/// A child clip partly sharing a viewport edge cannot be separated safely.
/// Validate the entire capture first so a failed proof leaves all bytes intact.
@discardableResult
public func normalizeOuterClipChecked(_ instances: inout [RenderInstance], outerClipPx: SIMD4<Float>,
                                      outerClipWasOpen: Bool) -> ClipProvenance {
    if instances.contains(where: { $0.primitiveKind != .layerEnd && $0.fade != .zero }) {
        return .ambiguousOuterClip
    }
    if outerClipWasOpen { return .provenFixedRect }
    guard (0..<4).allSatisfy({ outerClipPx[$0].isFinite }) else { return .ambiguousOuterClip }
    for instance in instances where instance.primitiveKind != .layerEnd {
        var tighter = false, touches = false
        for i in 0..<4 where abs(instance.clip[i]) < openClipEdge {
            let edge = instance.clip[i], outer = outerClipPx[i]
            if abs(edge - outer) <= clipMatchEpsilon { touches = true }
            if i < 2 ? edge > outer + clipMatchEpsilon : edge < outer - clipMatchEpsilon { tighter = true }
        }
        if tighter && touches { return .ambiguousOuterClip }
    }
    normalizeOuterClip(&instances, outerClipPx: outerClipPx)
    return .provenFixedRect
}

public func intersectInstanceClip(_ inner: SIMD4<Float>, outerClipPx: SIMD4<Float>) -> SIMD4<Float> {
    var result = outerClipPx
    for i in 0..<4 where abs(inner[i]) < openClipEdge {
        result[i] = i < 2 ? max(result[i], inner[i]) : min(result[i], inner[i])
    }
    result.z = max(result.x, result.z)
    result.w = max(result.y, result.w)
    return result
}

func sampleTranslationPx(_ sample: LayerSample, baseScrollOffset: Vec2, dpiScale: Float) -> SIMD2<Float> {
    let s = presentScale(dpiScale)
    let dx = sample.snappedScrollOffset.x - baseScrollOffset.x
    let dy = sample.snappedScrollOffset.y - baseScrollOffset.y
    let px = SIMD2(sample.snappedTranslation.x - dx, sample.snappedTranslation.y - dy) * s
    return sample.hasActiveMotion ? px : px.rounded(.toNearestOrAwayFromZero)
}

public func sampleTranslationPx(_ sample: LayerSample, content: RetainedLayerContent,
                                dpiScale: Float) -> SIMD2<Float> {
    sampleTranslationPx(sample, baseScrollOffset: content.baseScrollOffset, dpiScale: dpiScale)
}

public func sampleOuterClipPx(_ sample: LayerSample, viewport: PresentRect, dpiScale: Float) -> SIMD4<Float>? {
    guard let visible = sample.visibleBounds else { return nil }
    let base = sample.populatedScroll == nil ? sample.clipRect : visible
    guard let clipped = base.intersect(viewport) else { return nil }
    let edges = clipped.edges * presentScale(dpiScale)
    return sample.hasActiveMotion ? edges : edges.rounded(.toNearestOrAwayFromZero)
}

/// Intersect a moving instance with the fixed viewport. If a cut would
/// move a rounded corner or a soft fade, leave the local clip intact and
/// return the requested intersection for composition under an outer layer.
@discardableResult
public func clipFadedInstanceToOuterRect(_ instance: inout RenderInstance,
                                         outerClipPx: SIMD4<Float>) -> SIMD4<Float>? {
    guard instance.primitiveKind != .layerEnd else { return nil }
    let original = instance.clip
    let cut = intersectInstanceClip(original, outerClipPx: outerClipPx)
    guard instance.fade != .zero else {
        instance.clip = cut
        return nil
    }
    if cut.z <= cut.x || cut.w <= cut.y {
        instance.clip = cut
        instance.fade = .zero
        return nil
    }
    guard cut != original else { return nil }
    // A local clip can extend outside the viewport even when its actual
    // primitive cannot cross the edge. A layer marker also owns descendants.
    if instance.primitiveKind != .layer, let quad = instance.quadBounds() {
        if quad.z <= outerClipPx.x || quad.x >= outerClipPx.z ||
           quad.w <= outerClipPx.y || quad.y >= outerClipPx.w {
            instance.clip = SIMD4(outerClipPx.x, outerClipPx.y, outerClipPx.x, outerClipPx.y)
            instance.fade = .zero
            return nil
        }
        if quad.x >= outerClipPx.x && quad.y >= outerClipPx.y &&
           quad.z <= outerClipPx.z && quad.w <= outerClipPx.w {
            return nil
        }
    }
    if instance.fade.w != 0 { return cut }
    let widths = unpackFade(instance.fade).width
    for edge in 0..<4 where cut[edge].bitPattern != original[edge].bitPattern && abs(widths[edge]) > 0 {
        return cut
    }
    instance.clip = cut
    return nil
}

/// Inner layers are clipped by their own local scope. Applying the fixed
/// viewport to every child would change its position within that scope.
func appendTranslatedContent(_ source: ArraySlice<RenderInstance>, shift: SIMD2<Float>,
                             clip: SIMD4<Float>, into out: inout [RenderInstance]) -> Bool {
    // Fallback composition keeps a fixed instance-to-surface index mapping.
    var noMarks: [UInt32]?
    return appendTranslatedContent(source, shift: shift, clip: clip, scopedBounds: nil,
                                   marks: nil, into: &out, outMarks: &noMarks)
}

@discardableResult
private func appendTranslatedContent(_ source: ArraySlice<RenderInstance>, shift: SIMD2<Float>,
                                     clip: SIMD4<Float>, scopedBounds: SIMD4<Float>?, marks: [UInt32]?,
                                     into out: inout [RenderInstance], outMarks: inout [UInt32]?) -> Bool {
    var depth = 0, needsOuter = false
    var runMark: UInt32?
    for (index, raw) in source.enumerated() {
        var instance = raw
        let kind = instance.primitiveKind
        let mark = marks.flatMap { $0.indices.contains(index) ? $0[index] : nil } ?? 0
        if shift != .zero && kind != .layerEnd { instance.translate(dx: shift.x, dy: shift.y) }
        if depth == 0 {
            let crosses = clipFadedInstanceToOuterRect(&instance, outerClipPx: clip) != nil
            if let bounds = scopedBounds {
                // Only a contiguous run crossing the fixed clip needs a wrapper.
                // Keep each nested layer and all of its children in the same run.
                if crosses && runMark == nil {
                    runMark = mark
                    out.append(.beginLayer(bounds: bounds, clip: clip))
                    outMarks?.append(mark)
                } else if !crosses, let previous = runMark {
                    out.append(.endLayer())
                    outMarks?.append(previous)
                    runMark = nil
                }
            } else if crosses {
                needsOuter = true
            }
        }
        if kind == .layer { depth += 1 }
        if kind == .layerEnd { depth = max(0, depth - 1) }
        out.append(instance)
        outMarks?.append(mark)
    }
    if let runMark {
        out.append(.endLayer())
        outMarks?.append(runMark)
    }
    return needsOuter
}

private func appendMarks(_ marks: [UInt32]?, in range: Range<Int>, to out: inout [UInt32]?) {
    guard out != nil else { return }
    let end = min(range.upperBound, marks?.count ?? 0)
    let start = min(end, range.lowerBound)
    if let marks { out?.append(contentsOf: marks[start..<end]) }
    let missing = range.count - (end - start)
    if missing > 0 { out?.append(contentsOf: repeatElement(0, count: missing)) }
}

/// Append a visible retained span. Isolated opacity wraps all its children,
/// and mark indices stay aligned across synthetic layer begin and end records.
@discardableResult
public func appendSampledLayerInstances(_ sample: LayerSample, content: RetainedLayerContent,
                                        viewport: PresentRect, dpiScale: Float, out: inout [RenderInstance],
                                        outMarks: inout [UInt32]?) -> Int {
    guard sample.isVisible, !content.instances.isEmpty,
          let clip = sampleOuterClipPx(sample, viewport: viewport, dpiScale: dpiScale) else { return 0 }
    let scale = presentScale(dpiScale), start = out.count
    let shift = sampleTranslationPx(sample, content: content, dpiScale: scale)
    let rootMark = content.marks?.first ?? 0
    out.reserveCapacity(start + content.instances.count + 2)
    let bounds = sample.screenBounds
    let px = SIMD4(bounds.x, bounds.y, bounds.w, bounds.h) * scale
    let box = sample.hasActiveMotion ? px : px.rounded(.toNearestOrAwayFromZero)
    if case let .isolatedGroup(groupOpacity) = sample.compositing {
        guard groupOpacity > 0 else { return 0 }
        out.append(.beginLayer(bounds: box, clip: clip, spec: LayerSpec(opacity: groupOpacity)))
        outMarks?.append(rootMark)
    }
    appendTranslatedContent(content.instances[...], shift: shift, clip: clip,
                            scopedBounds: sample.requiresIsolationTarget ? nil : box,
                            marks: content.marks, into: &out, outMarks: &outMarks)
    if sample.requiresIsolationTarget {
        out.append(.endLayer())
        outMarks?.append(rootMark)
    }
    return out.count - start
}

@discardableResult
public func appendSampledLayerInstances(_ sample: LayerSample, content: RetainedLayerContent,
                                        viewport: PresentRect, dpiScale: Float, out: inout [RenderInstance]) -> Int {
    var marks: [UInt32]?
    return appendSampledLayerInstances(sample, content: content, viewport: viewport, dpiScale: dpiScale,
                                       out: &out, outMarks: &marks)
}

private struct PresenterInsertion {
    let slot: Int
    let sample: Int
    let content: Int

    static func plan(frame: PresentedFrame, contents: [RetainedLayerContent], count: Int,
                     overlay: Bool) -> [Self] {
        var entries = [Self]()
        entries.reserveCapacity(contents.count)
        for (i, sample) in frame.layers.enumerated() where sample.isVisible {
            guard let j = contents.firstIndex(where: { $0.layerId == sample.id }) else { continue }
            let c = contents[j]
            if overlay ? c.overlayLocalRects.isEmpty : c.instances.isEmpty { continue }
            let slot = min(count, max(0, overlay ? c.overlaySlot : c.zSlot))
            entries.append(Self(slot: slot, sample: i, content: j))
        }
        entries.sort { ($0.slot, $0.sample) < ($1.slot, $1.sample) }
        return entries
    }
}

public func splicePresentedOverlayHits(_ baseOverlayHits: [SIMD4<Float>], frame: PresentedFrame,
                                       contents: [RetainedLayerContent], outOverlayHits: inout [SIMD4<Float>]) {
    outOverlayHits.removeAll(keepingCapacity: true)
    let plan = PresenterInsertion.plan(frame: frame, contents: contents, count: baseOverlayHits.count, overlay: true)
    var cursor = 0
    for entry in plan {
        outOverlayHits.append(contentsOf: baseOverlayHits[cursor..<entry.slot])
        cursor = entry.slot
        let sample = frame.layers[entry.sample]
        guard let clip = sample.visibleBounds?.intersect(frame.viewport) else { continue }
        let origin = Vec2(sample.screenBounds.x - sample.snappedScrollOffset.x,
                          sample.screenBounds.y - sample.snappedScrollOffset.y)
        for local in contents[entry.content].overlayLocalRects {
            if let rect = local.translated(origin).intersect(clip) { outOverlayHits.append(rect.edges) }
        }
    }
    outOverlayHits.append(contentsOf: baseOverlayHits[cursor...])
}

public func compositePresentedInstances(_ baseInstances: [RenderInstance], baseMarks: [UInt32]? = nil,
                                        frame: PresentedFrame, contents: [RetainedLayerContent],
                                        outInstances: inout [RenderInstance], outMarks: inout [UInt32]?,
                                        shifts: inout CompositeShifts) {
    var captures: [PresenterCaptureSpan]?
    compositePresentedInstancesWithCaptures(baseInstances, baseMarks: baseMarks, frame: frame, contents: contents,
                                            outInstances: &outInstances, outMarks: &outMarks,
                                            shifts: &shifts, splicedCaptures: &captures)
}

typealias PresenterCaptureSpan = (slot: Int, content: Int, surface: Int, inserted: Int)

func compositePresentedInstancesWithCaptures(
    _ baseInstances: [RenderInstance], baseMarks: [UInt32]?, frame: PresentedFrame,
    contents: [RetainedLayerContent], outInstances: inout [RenderInstance],
    outMarks: inout [UInt32]?, shifts: inout CompositeShifts, splicedCaptures: inout [PresenterCaptureSpan]?
) {
    outInstances.removeAll(keepingCapacity: true)
    outMarks?.removeAll(keepingCapacity: true)
    shifts.clear()
    splicedCaptures?.removeAll(keepingCapacity: true)
    if contents.isEmpty || frame.layers.isEmpty {
        outInstances.append(contentsOf: baseInstances)
        if let baseMarks { outMarks?.append(contentsOf: baseMarks) }
        return
    }
    let plan = PresenterInsertion.plan(frame: frame, contents: contents, count: baseInstances.count, overlay: false)
    var needed = baseInstances.count
    for entry in plan {
        needed += contents[entry.content].instances.count + (frame.layers[entry.sample].requiresIsolationTarget ? 2 : 0)
    }
    outInstances.reserveCapacity(needed)
    outMarks?.reserveCapacity(needed)
    var cursor = 0
    func appendBase(until slot: Int) {
        guard cursor < slot else { return }
        outInstances.append(contentsOf: baseInstances[cursor..<slot])
        if let baseMarks { appendMarks(baseMarks, in: cursor..<slot, to: &outMarks) }
        cursor = slot
    }
    for entry in plan {
        appendBase(until: entry.slot)
        let content = contents[entry.content]
        let inserted = appendSampledLayerInstances(frame.layers[entry.sample], content: content, viewport: frame.viewport,
                                                    dpiScale: frame.dpiScale, out: &outInstances, outMarks: &outMarks)
        guard inserted > 0 else { continue }
        splicedCaptures?.append((entry.slot, entry.content, content.surfaceSlot, inserted))
        if let last = shifts.entries.last, last.zSlot == entry.slot, last.surfaceSlot == content.surfaceSlot {
            shifts.entries[shifts.entries.count - 1].inserted += inserted
        } else {
            shifts.entries.append(CompositeShift(zSlot: entry.slot, surfaceSlot: content.surfaceSlot, inserted: inserted))
        }
    }
    appendBase(until: baseInstances.count)
}
