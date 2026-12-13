// crates/rune/src/runtime/paint/cycle{,/layers}.rs
import RuneMotion

extension Cycle {
    /// A zero stop or an invalid curve may change the shape of the paint
    /// stream. A retained range must stay on one side of each cull threshold.
    var paintBounds: ClosedRange<Float>? {
        guard !stops.isEmpty, period.isFinite, period > 0, phase.isFinite else { return nil }
        var lo = Float.infinity, hi: Float = 0, last = -Float.infinity
        for (at, value) in stops {
            guard at.isFinite, at >= last, value > 0.001, value <= 1 else { return nil }
            last = at
            lo = min(lo, value)
            hi = max(hi, value)
        }
        return lo...hi
    }
}

extension El {
    /// Isolate a group even when the current stop happens to be fully
    /// opaque. This keeps the marker stable across the peak of a cycle.
    var cycleNeedsIsolation: Bool {
        guard isA11yHidden, case let .opacityCycle(curve)? = loopingSpec?.kind,
              let bounds = curve.paintBounds else { return false }
        return bounds.lowerBound < 1
    }
}

/// An isolated layer is patched at its marker only. A layer folded into
/// disjoint commands or a leaf with several commands retains unscaled ink from
/// the completed paint to avoid accumulating error on repeated steps.
final class CyclePatch {
    let value: Float
    let stops: ClosedRange<Float>
    let isolated: Bool
    let iconStart: Int
    /// Relative indices survive folding an outer layer. Only the box ring
    /// carries paint opacity in params.w, even when other fills also emit rects.
    private let ring: Range<Int>
    var length: Int
    var disjointFold = false
    var reason: String?
    var keyed = false
    var reports: [OpacitySlot.Report] = []
    private var marker: (rect: SIMD4<Float>, alpha: Float)?
    private var saved: [RenderInstance] = []

    init(value: Float, stops: ClosedRange<Float>, isolated: Bool, length: Int, icons: Int, ring: Range<Int>) {
        self.value = value
        self.stops = stops
        self.isolated = isolated
        self.length = length
        iconStart = icons
        self.ring = ring
    }

    var updates: Int { marker == nil ? saved.count : 1 }

    func capture(_ instances: [RenderInstance], at start: Int) -> Bool {
        guard length >= 0, start >= 0, start + length <= instances.count else { return false }
        let end = start + length
        if isolated && length > 1 && !disjointFold {
            let layer = instances[start]
            guard layer.params.y == KIND_LAYER, instances[end - 1].params.y == KIND_LAYER_END,
                  layer.params.z == 0, layer.params.w == 0, layer.border.y == 0 else { return false }
            for i in (start + 1)..<(end - 1) {
                let item = instances[i]
                switch item.primitiveKind {
                case nil, .effect, .backdropBlur: return false
                case .layer:
                    guard item.params.w == 0, item.params.z == 0, item.border.y == 0 else { return false }
                default: break
                }
            }
            let scale = layer.fill.w / value
            guard scale.isFinite, scale > 0 else { return false }
            marker = (layer.rect, scale)
            return true
        }
        saved.reserveCapacity(length)
        for i in start..<end {
            var item = instances[i]
            guard let kind = item.primitiveKind, kind != .layer, kind != .layerEnd,
                  kind != .effect, kind != .backdropBlur else { return false }
            let fields = kind.opacityFields
            if fields.fill { item.fill /= value }
            if fields.border { item.border /= value }
            if fields.uv { item.uv /= value }
            if fields.paramsW && (isolated || ring.contains(i - start)) { item.params.w /= value }
            guard item.params.w.isFinite else { return false }
            for k in 0..<4 where !item.fill[k].isFinite || !item.border[k].isFinite || !item.uv[k].isFinite {
                return false
            }
            saved.append(item)
        }
        return true
    }

    func holds(_ instances: [RenderInstance], at start: Int) -> Bool {
        guard reason == nil, start >= 0, start + length <= instances.count else { return false }
        if let marker {
            return instances[start].rect == marker.rect && instances[start].params.y == KIND_LAYER &&
                instances[start + length - 1].params.y == KIND_LAYER_END
        }
        for i in saved.indices {
            let item = instances[start + i]
            if item.rect != saved[i].rect || item.params.y != saved[i].params.y { return false }
        }
        return length == saved.count
    }

    func apply(_ value: Float, at start: Int, in instances: inout [RenderInstance]) {
        if let marker {
            instances[start].fill.w = (value * marker.alpha).clamped(to: 0...1)
            return
        }
        for i in saved.indices {
            let base = saved[i], j = start + i
            guard let fields = base.primitiveKind?.opacityFields else { continue }
            if fields.fill { instances[j].fill = base.fill * value }
            if fields.border { instances[j].border = base.border * value }
            if fields.uv { instances[j].uv = base.uv * value }
            if fields.paramsW && (isolated || ring.contains(i)) { instances[j].params.w = base.params.w * value }
        }
    }
}

extension Runtime {
    /// Return a diagnostic for the first condition that would require
    /// rebuilding geometry or dispatching input during this animation.
    private func cycleObstacle(root: Int, end: Int) -> String? {
        for i in root..<end {
            let node = flatNodes[i], el = node.el
            if (i != root && el.loopingSpec != nil) || el.dotCycleSpec != nil {
                return "a cycle with a nested loop"
            }
            if el.isRaised || el.anchor != nil || el.flightId != nil || el.portalMeta != nil {
                return "a cycle with a lifted child"
            }
            if el.hasAuthoredHandlers || el.isHit || el.focusable || el.autofocus || el.focusGroup ||
                el.hasEditLens || el.isImeCursor || el.isHoverGroup || Self.hoverHitPredicate(node) ||
                el.a11yHelp != nil || el.isHelpWhenTruncated || el.attachedCursor != nil ||
                node.isSticky || !el.layout.scrollAxes.isEmpty || el.isSelectable || hasActiveTextLinks(el) {
                return "a cycle that takes input"
            }
            if el.runtimeExtra(RenderExtrasKey.cacheEnabled) as? Bool == true ||
                el.runtimeExtra(RenderExtrasKey.effectSpec) != nil || el.attachedSystemMaterial != nil ||
                el.elementShader != nil || el._cold?.nativeView != nil || el._cold?.webImageUrl != nil ||
                el.surfacePayload != nil ||
                el.backdropBlur > 0 || el.motionBlur != nil || el.mask != nil || el.hasAlphaCast || el.blendMode != .normal ||
                el.blur != 0 || el.rotate != 0 || el.hasPerspectiveTransform || el.hasLayerAffine ||
                el.liveText != nil || !el.liveBindings.isEmpty || el.groupOpacity != nil ||
                scene.store.isAnimating(node.nodeId, Props.OPACITY) {
                return "a cycle in a layer"
            }
        }
        return nil
    }

    func recordCycleRange(node: borrowing FlatNode, element: Int, curve: Cycle, value: Float,
                          opacity: Float, paint: Float, layer: Bool, leaf: Bool,
                          start: Int, end: Int, ring: Range<Int>, icons: Int, fill: Color, border: Color?) {
        let el = node.el
        guard flatNodes.indices.contains(node.index), el.isA11yHidden, layer || leaf,
              el.elLayerOpacity == 1, el.elPaintAlpha == 1, value.isFinite, value > 0,
              let stops = curve.paintBounds, paint / value * stops.lowerBound > 0.001,
              opacity / value * stops.lowerBound > 0.001,
              loopRuntime.tracks[node.nodeId]?.isActive(at: scene.store.nodeTime(node.nodeId)) == true
        else { return }
        if let why = cycleObstacle(root: node.index, end: retainedSubtreeEnd(node.index)) {
            cyclePaint.noteMissed(why)
            return
        }
        guard cyclePaint.iconSlots.count == icons else {
            cyclePaint.noteMissed("a cycle with a nested loop")
            return
        }
        if !layer {
            guard el.elOutline == nil, el.shadows.isEmpty, el.shapes.isEmpty, el._cold?.shapeBuilder == nil,
                  el.terminalGridPayload == nil, el.advanceInRun == nil else { return }
            func stable(_ alpha: Float) -> Bool {
                let base = alpha * (paint / value)
                return base * stops.lowerBound > 0.000501 || base * stops.upperBound < 0.000499
            }
            guard stable(fill.a), el.borderWidth == 0 || stable((border ?? el.borderColor).a) else { return }
        }
        let patch = CyclePatch(value: value, stops: stops, isolated: layer,
                               length: layer ? -1 : end - start, icons: icons,
                               ring: (ring.lowerBound - start)..<(ring.upperBound - start))
        cyclePaint.record(node: node.nodeId, element: element, path: node.path, index: start,
                          rect: .zero, ink: .zero, opacityScale: opacity / value,
                          curve: curve, interval: curve.frameInterval(), patch: patch)
    }

    /// Finalize only after folding, lifted paint ordering and atlas remaps.
    func finishCycleRanges(_ instances: [RenderInstance], elements: [PaintedElement]) {
        for slot in cyclePaint.slots {
            guard let patch = slot.patch else { continue }
            guard patch.capture(instances, at: slot.index), elements.indices.contains(slot.element),
                  !elements[slot.element].exiting else {
                patch.reason = "a cycle in a layer"
                continue
            }
            var i = slot.element
            while i < elements.count {
                let item = elements[i]
                if i != slot.element && (item.parentIndex ?? -1) < slot.element { break }
                guard flatNodes.indices.contains(item.slot), !item.exiting else {
                    patch.reason = "a cycle in a layer"
                    break
                }
                let node = flatNodes[item.slot]
                let scale = item.opacity / patch.value
                let shown = item.opacity > 0.001
                guard scale.isFinite,
                      shown ? scale * patch.stops.lowerBound > 0.001 : scale * patch.stops.upperBound <= 0.001
                else {
                    patch.reason = "a cycle that shows or hides a child"
                    break
                }
                patch.keyed = patch.keyed || node.el.keyId != nil || node.el.traceNameValue != nil
                patch.reports.append(.init(element: i, id: node.nodeId, path: node.path, scale: scale, shown: shown))
                i += 1
            }
        }
    }

    func applyCycleReports(_ patch: CyclePatch, at value: Float) {
        for report in patch.reports {
            let opacity = value * report.scale
            updateReportedOpacity(opacity, at: report.element)
            hitGeometryByPath[report.path]?.opacity = opacity
            kitHooks.unseenPresence.updateCycleOpacity(report.id, opacity: opacity)
        }
    }
}
