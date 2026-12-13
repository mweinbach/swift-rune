// crates/rune/src/runtime/paint/cycle/scroll.rs
import Foundation
import RuneMotion

/// Original paint coordinates remain immutable across a run. Deriving every
/// draw from these coordinates avoids cumulative rounding at fractional DPI.
struct ScrollSlot {
    struct Report {
        let index: Int
        let node: Int
        let path: String
        let hit: HitGeometry
        let clipOwner: NodeId?
        let interactive: Bool
        let blank: Bool
    }
    let id: NodeId
    let path: String
    let viewport: Int
    var element: Int
    let start: Int
    let scale: Float
    let offset: Vec2
    let clip: SIMD4<Float>
    let origin: SIMD2<Float>
    let rigidGliding: PixelSnap.RigidAxes
    var hasAtlasGlyph = false
    var glyphPhases: ScrollGlyphPhases?
    var hasOutlineGlyph = false
    let maxOffset: Vec2
    let rtl: Bool
    var end = 0
    var last = 0
    var applied: SIMD2<Float> = .zero
    var reports: [Report] = []
    var commands: [RenderInstance] = []

    /// Restore the original command before every move so successive ticks
    /// never accumulate translation error. A layer resets only the paint clip.
    func translated(_ original: RenderInstance, index: Int, by shift: SIMD2<Float>, depth: inout Int) -> RenderInstance {
        if original.params.y == KIND_GLYPH, shift != .zero,
           let mask = glyphPhases?.glyph(index, at: origin.y + shift.y) { return mask }
        var draw = original
        PaintReclip.translate(&draw, by: shift, outer: clip, depth: &depth)
        return draw
    }

    func holds(_ instances: [RenderInstance]) -> Bool {
        guard end <= instances.count else { return false }
        var depth = 0
        for i in commands.indices {
            if instances[start + i] != translated(commands[i], index: i, by: applied, depth: &depth) { return false }
        }
        return depth == 0
    }

    func safe(_ shift: SIMD2<Float>, motion: SIMD2<Float>) -> Bool {
        for axis in 0...1 where motion[axis] != 0 {
            // Match the paint cull margin in either direction. A partially
            // clipped draw may need new glyphs or a different layer extent.
            let lo = clip[axis] + 3
            let hi = clip[axis + 2] - 3
            var depth = 0
            for draw in commands {
                if draw.params.y == KIND_LAYER_END { depth -= 1; continue }
                let a = draw.rect[axis] + shift[axis]
                let b = a + draw.rect[axis + 2]
                guard a >= lo, b <= hi, draw.rect[axis] >= lo,
                      draw.rect[axis] + draw.rect[axis + 2] <= hi else { return false }
                for edge in [axis, axis + 2] where abs(draw.clip[edge]) < PaintReclip.open &&
                    (depth > 0 || draw.clip[edge] != clip[edge]) {
                    let next = draw.clip[edge] + shift[axis]
                    if next < lo || next > hi { return false }
                }
                if draw.params.y == KIND_LAYER { depth += 1 }
            }
            for report in reports where !report.blank {
                let box = report.hit.rect
                let a = (axis == 0 ? box.left : box.top) * scale
                let b = (axis == 0 ? box.right : box.bottom) * scale
                let delta = motion[axis] * scale
                if a >= lo && b <= hi {
                    if a + delta < lo || b + delta > hi { return false }
                } else if a > hi + 6 {
                    if a + delta <= hi + 6 { return false }
                } else if b < lo - 6 {
                    if b + delta >= lo - 6 { return false }
                } else { return false }
            }
        }
        return true
    }
}

struct ScrollStep {
    let index: Int
    let offset: Vec2
    let shift: SIMD2<Float>
    let nextRaw: SIMD2<Float>
}

extension Runtime {
    /// Open a span after the viewport's own ink and close before its footer.
    /// Marking the branch as needing a footer also covers a sole child.
    func beginScrollSlot(_ commands: NativePaintCommands, node: borrowing FlatNode,
                         element: Int, start: Int, snap: PixelSnap.Inherit,
                         clip: SIMD4<Float>, scale: Float) -> Bool {
        let el = node.el
        let path = node.path
        guard !el.layout.scrollAxes.isEmpty, node.enclosingScrollIndex == nil,
              scrollStore.isAnimating(NodeId.hash("scroll:" + path), Props.SCROLL) ||
                wheelCurvesY[path] != nil || wheelCurvesX[path] != nil ||
                (slice2State.touchScroll?.id == node.nodeId && slice2State.touchScroll?.coasting == true),
              !el.layout.stickBottom, el.virtualEstimate == nil, !el.hasAuthoredHandlers,
              !snap.off, snap.layer == 0, !snap.carriesRigidSnap, snap.rigidCorr == .zero, node.virtualWindowSnapOriginY == 0,
              node.activeClipFades.isEmpty, el.clipCorners == nil, el.clipRadius == nil,
              (el.clipFade ?? .zero) == .zero, el._cold?.cutoutCircles == nil,
              el.runtimeExtra(RenderExtrasKey.cacheEnabled) as? Bool != true,
              el.runtimeExtra(RenderExtrasKey.effectSpec) == nil, el.elementShader == nil,
              el.motionBlur == nil, el.mask == nil, !el.hasAlphaCast, el.backdropBlur == 0, el.blur == 0,
              !scene.store.isAnimating(node.nodeId, Props.OPACITY), el.liveBindings.isEmpty,
              el.scrollEdgeFadeWidth == 0, el.scrollFadeStyle.end == nil, node.ownScrollFade == nil,
              !node.isSticky, !el.isRaised, el.anchor == nil, !el.isolatedLayer,
              !layoutObservers.scrollReports.contains(node.index), !layoutObservers.bottomViewports.contains(node.index),
              wideScrollLayouts[path] == nil, !wasPinnedToBottom.contains(path),
              slice2State.scrollExtraYByPath[path, default: 0] == 0,
              slice2State.scrollSlacks[path]?.height ?? 0 == 0,
              let bounds = scrollMaxExtents[path], let offset = scrollOffsets[path],
              offset.y == node.scrollShift.y, (node.flow == .rtl ? -offset.x : offset.x) == node.scrollShift.x,
              clip.z > clip.x, clip.w > clip.y, clip.x >= 0, clip.y >= 0,
              clip.z <= (viewport.x * scale).rounded(.up), clip.w <= (viewport.y * scale).rounded(.up)
        else { return false }
        let rigid = snap.rigidPixels(scale: scale)
        let origin = snap.shiftPixels(rigid)
        commands.scrolls.append(ScrollSlot(
            id: node.nodeId, path: path, viewport: node.index, element: element, start: start,
            scale: scale, offset: offset, clip: clip, origin: origin, rigidGliding: snap.rigidGliding, maxOffset: bounds, rtl: node.flow == .rtl))
        return true
    }

    func finishScrollSlots(_ commands: NativePaintCommands, instances: [RenderInstance], elements: [PaintedElement]) {
        var anchors = Set<String>()
        for node in flatNodes {
            if let anchor = node.el.anchor {
                anchors.insert(anchor.key)
                if let boundary = anchor.boundaryKey { anchors.insert(boundary) }
            }
        }
        commands.scrolls = commands.scrolls.compactMap { draft in
            var slot = draft
            guard slot.end > slot.start, slot.end <= instances.count,
                  slot.last > slot.element + 1, slot.last <= elements.count else { return nil }
            if elements[slot.element].slot != slot.viewport {
                // An unrelated lifted anchor can restore to its tree position
                // ahead of the viewport without changing this draw range.
                guard let index = elements.firstIndex(where: { $0.slot == slot.viewport }) else { return nil }
                slot.last += index - slot.element
                slot.element = index
                guard slot.last <= elements.count else { return nil }
            }
            let roots = slot.element + 1 ..< slot.last
            let subtree = slot.viewport ..< retainedSubtreeEnd(slot.viewport)
            guard roots.count == subtree.count - 1 else { return nil }
            for list in [layoutObservers.drawn, layoutObservers.drawnRect, layoutObservers.visible,
                         layoutObservers.visibleRows, layoutObservers.windowDragNodes]
                where list.contains(where: subtree.contains) { return nil }
            if let key = flatNodes[slot.viewport].key, anchors.contains(key) { return nil }
            guard let view = hitGeometryByPath[slot.path]?.rect else { return nil }
            commands.takeScrollStorage(&slot)
            var published = false
            defer { if !published { commands.recycle(&slot) } }
            slot.reports.reserveCapacity(roots.count)
            for i in roots {
                let report = elements[i]
                guard subtree.contains(report.slot), !report.exiting else { return nil }
                let node = flatNodes[report.slot]
                let el = node.el
                guard node.enclosingScrollIndex == slot.viewport,
                      !node.isSticky, !el.isRaised, el.anchor == nil, el.layout.scrollAxes.isEmpty,
                      el.loopingSpec == nil, el.dotCycleSpec == nil, el.liveBindings.isEmpty,
                      el.liveText == nil, !el.hasEditLens, el._cold?.nativeView == nil,
                      el.surfacePayload == nil, el.pixelsPayload == nil, el.elementShader == nil,
                      el.runtimeExtra(RenderExtrasKey.cacheEnabled) as? Bool != true,
                      el.runtimeExtra(RenderExtrasKey.effectSpec) == nil, el._cold?.cutoutCircles == nil,
                      el.motionBlur == nil, el.mask == nil, !el.hasAlphaCast, el.backdropBlur == 0, el.terminalGridPayload == nil,
                      !el.isModal, !el.isDissolve, el.flightId == nil, el.portalMeta == nil, el.growthReveal == nil,
                      !el.noWindowDrag, !el.isWindowDrag, el.textLinks.isEmpty, el.attachedCursor == nil,
                      el.offset == .zero, node.growthContentShiftY == 0, !node.isHidden,
                      el.runtimeExtra("systemMaterial") == nil, el.virtualEstimate == nil,
                      (el.clipFade ?? .zero) == .zero, el.isPixelSnapEnabled, el.isSelectable == false,
                      el.rotate == 0, el.scale == Vec2(1, 1), report.scale == 1, report.blur == 0,
                      !scene.store.isAnimating(node.nodeId, Props.OPACITY),
                      let hit = hitGeometryByPath[node.path], hit.turn == nil,
                      let presented = scene.presented(node.nodeId), presented.rect == hit.rect,
                      hit.rect == report.rect else { return nil }
                if let key = node.key, anchors.contains(key) { return nil }
                let interactive = el.isHit || el.hasAuthoredHandlers || nodeTakesFocus(el) ||
                    el.opensHoverScope || Self.hoverHitPredicate(node)
                let blank = !interactive && el.background.a == 0 && el.borderWidth == 0 &&
                    el.shadows.isEmpty && el.plainText == nil && el.richSpans == nil && el.shapes.isEmpty && el._cold?.shapeBuilder == nil &&
                    el.gradient == nil && el.imagePayload == nil && el.iconPayload == nil &&
                    !el.layout.clipOverflow && el.clipCorners == nil && el.clipRadius == nil &&
                    el.clipFade == nil && el.borderSides == nil && report.opacity == 1
                var clipOwner: NodeId?
                if let clip = hit.parentScreenClip, clip != view {
                    // Follow the clipping ancestor's freshly gridded edges.
                    // A translated old rect loses low bits at fractional DPI.
                    var ancestor = node.parentIndex
                    while let i = ancestor, i != slot.viewport {
                        let parent = flatNodes[i]
                        if hitGeometryByPath[parent.path]?.rect == clip {
                            clipOwner = parent.nodeId
                            break
                        }
                        ancestor = parent.parentIndex
                    }
                    guard clipOwner != nil, hit.clipRect == clip else { return nil }
                }
                slot.reports.append(ScrollSlot.Report(index: i, node: report.slot, path: node.path,
                    hit: hit, clipOwner: clipOwner, interactive: interactive, blank: blank))
            }
            let range = slot.start..<slot.end
            guard !commands.opacity.contains(where: { range.overlaps($0.range) }) else { return nil }
            slot.commands.append(contentsOf: instances[range])
            var depth = 0
            for draw in slot.commands {
                switch draw.params.y {
                case KIND_RECT: break
                case KIND_GLYPH:
                    if draw.radii.w > 0 { slot.hasOutlineGlyph = true }
                    else { slot.hasAtlasGlyph = true }
                case KIND_LAYER:
                    guard PaintReclip.canTranslateLayer(draw) else { return nil }
                    depth += 1
                case KIND_LAYER_END:
                    guard depth > 0 else { return nil }
                    depth -= 1
                default: return nil
                }
            }
            guard depth == 0 else { return nil }
            if slot.hasAtlasGlyph, slot.commands.allSatisfy({ $0.params.y != KIND_LAYER }) {
                slot.glyphPhases = ScrollGlyphPhases(slot: slot,
                    previous: commands.scrollMasks.removeValue(forKey: slot.id), text: textSystem)
            }
            published = true
            return slot
        }
    }

    /// Sample copies of the wheel easing curves. Reaching a boundary,
    /// coasting to rest, and rubber-band rebound belong to ordinary paint.
    private func nextWheelOffset(path: String, dt: Double) -> SIMD2<Double>? {
        guard wheelGlides, scrollMaxExtents[path] != nil, scrollOffsets[path] != nil else { return nil }
        let scale = Double(inputScale())
        let value = preciseScrollOffset(path: path)
        let bounds = preciseScrollMax(path: path)
        let sticks = nodeByPath[path].map { flatNodes[$0].el.layout.stickBottom } ?? false
        func axis(_ curve: WheelEase?, _ index: Int) -> Double? {
            guard var curve else { return value[index] }
            let limit = bounds[index]
            let followsBottom = index == 1 && sticks && curve.toEnd
            let result = curve.sampledOffset(from: value[index], limit: limit, scale: scale,
                                             followsBottom: followsBottom, dt: dt, catchUp: false)
            guard !curve.isDone, result > 0, result < limit else { return nil }
            return result
        }
        guard let x = axis(wheelCurvesX[path], 0), let y = axis(wheelCurvesY[path], 1) else { return nil }
        return SIMD2(x, y)
    }

    private func nextCoastOffset(path: String, horizontal: Bool, dt: Float) -> SIMD2<Double>? {
        guard !trackpadStopsDead, dt > 0, scrollMaxExtents[path] != nil, scrollOffsets[path] != nil else { return nil }
        var value = preciseScrollOffset(path: path)
        let axis = horizontal ? 0 : 1
        let before = value[axis]
        let limit = preciseScrollMax(path: path)[axis]
        let speed = touchVelocity(path, horizontal: horizontal)
        guard speed.isFinite, !slice2State.touchCoastOrigin.stopped(speed),
              before >= 0, before <= limit else { return nil }
        let next = Slice2ScrollConstants.coast(before, velocity: speed, dt: dt)
        guard !slice2State.touchCoastOrigin.stopped(next.velocity), next.offset > 0, next.offset < limit,
              horizontal || limit - next.offset > 2 else { return nil }
        value[axis] = next.offset
        return value
    }

    func planScrollSteps(in frame: borrowing RenderFrame, wall: Double, at scaled: Double) throws(LoopStepRefusal) -> [ScrollStep] {
        let refused = LoopStepRefusal("motion: a scroll")
        guard animSources & AnimSource.scroll != 0 else { return [] }
        guard let commands = paintCommands, commands.serial == cyclePaint.serial,
              !commands.scrolls.isEmpty, !scrollRequiresCommit, scrollRequestsState.activeGlide == nil,
              scrollRequestsState.keeps.isEmpty, scrollNudges.isEmpty, slice2State.touchFinger == nil,
              !dragEdge.running, !hasActiveSelectableEdgeScroll, scrollSnaps.isEmpty,
              !pointerCaptured, pressedPath == nil, !selectionState.isDraggingSelection,
              slice2State.autoscroll.active == nil,
              !hasActiveRetainedLayers, !pixelSnapGlides.isEasing,
              rewindRecorder == nil || rewindRecorder?.isPaused == true else { throw refused }
        let intervals = scrollStepIntervals(wall: wall, scaled: scaled)
        var proposals: [(Int, SIMD2<Double>)] = []
        if isTouchScrollActive {
            guard let touch = slice2State.touchScroll, touch.coasting,
                  let i = commands.scrolls.firstIndex(where: { $0.id == touch.id }),
                  let offset = nextCoastOffset(path: commands.scrolls[i].path, horizontal: touch.horizontal,
                                               dt: intervals.touch) else { throw refused }
            proposals.append((i, offset))
        }
        if hasActiveWheelGlides {
            for path in Set(wheelCurvesY.keys).union(wheelCurvesX.keys) {
                guard let i = commands.scrolls.firstIndex(where: { $0.path == path }),
                      !proposals.contains(where: { $0.0 == i }),
                      let offset = nextWheelOffset(path: path, dt: intervals.wheel) else { throw refused }
                proposals.append((i, offset))
            }
        }
        var next = scrollStore
        if scrollStore.isAnimating { next.sample(at: scaled) }
        for (id, property) in scrollStore.active() {
            guard property == Props.SCROLL.id,
                  let index = commands.scrolls.firstIndex(where: { NodeId.hash("scroll:" + $0.path) == id }),
                  let value = next.get(id, Props.SCROLL),
                  let target = next.target(id, Props.SCROLL),
                  let velocity: Vec2 = next.velocity(id, Props.SCROLL),
                  next.isMoving(id, Props.SCROLL) else { throw refused }
            guard !proposals.contains(where: { $0.0 == index }),
                  scrollGlidingPaths.contains(commands.scrolls[index].path) else { throw refused }
            for (distance, v) in [(value.x - target.x, velocity.x), (value.y - target.y, velocity.y)] {
                if (abs(distance) > 1e-4 || abs(v) > 1e-4) && ScrollGlide.lands(d: distance, v: v) { throw refused }
            }
            proposals.append((index, scrollCommands.offset(value, path: commands.scrolls[index].path)))
        }
        var steps: [ScrollStep] = []
        for (index, projected) in proposals {
            let value = Vec2(Float(projected.x), Float(projected.y))
            let slot = commands.scrolls[index]
            let path = slot.path
            let limit: Float = slot.scale == 1 || slot.scale == 2 ? 65_536 : 8_192
            guard let bounds = scrollMaxExtents[path], bounds == slot.maxOffset,
                  max(max(value.x, value.y), max(slot.offset.x, slot.offset.y)) < limit,
                  value.x.isFinite, value.y.isFinite, value.x >= 0, value.x <= bounds.x,
                  value.y >= 0, value.y <= bounds.y,
                  flatNodes.indices.contains(slot.viewport), flatNodes[slot.viewport].nodeId == slot.id,
                  reportedPath(at: slot.element) == path,
                  slot.scale == max(0.5, pixelScale), slot.holds(frame.instances) else { throw refused }
            if pointerPosition != Vec2(-10000, -10000), slot.reports.contains(where: \.interactive) { throw refused }
            let phase = snapPhases[path] ?? .unseen
            let vertical = flatNodes[slot.viewport].el.layout.scrollAxes.contains(.vertical)
            if vertical && phase.needsSample(commitGen: layoutCommitGen, pinned: false, scale: slot.scale) {
                throw refused
            }
            let hold = slice2State.pixelHolds[path] ?? .unseen
            let y = projected.y
            let drawn = vertical ? hold.draw(exact64: y, offset64: y, pinned: false, scale: slot.scale).0 : y
            var snap = PixelSnap.Inherit()
            snap.scroll(0, by: slot.rtl ? value.x : -value.x)
            snap.inScroll = vertical
            snap.scrollWide(by: -drawn)
            if vertical { snap.combinePhase(phase.current) }
            let px = snap.rigidPixels(scale: slot.scale)
            let raw = SIMD2(PixelSnap.quantizePx(px.x), PixelSnap.quantizePx(px.y))
            let target = PixelSnap.rigidShiftPx(raw, correction: .zero, gliding: slot.rigidGliding)
            let shift = target - slot.origin
            let delta = shift - slot.applied
            let integral = delta.x == delta.x.rounded() && delta.y == delta.y.rounded()
            // Atlas phase changes and the transition between a resting mask and a
            // moving outline need a real text pass, not a translated stale glyph.
            if slot.hasAtlasGlyph && !integral &&
               slot.glyphPhases?.contains(target, text: textSystem) != true { throw refused }
            if slot.hasAtlasGlyph || slot.hasOutlineGlyph {
                let fractional = abs(target.x - target.x.rounded()) >= 1 / 256
                    || abs(target.y - target.y.rounded()) >= 1 / 256
                let outline = slot.rigidGliding.any && fractional && textSystem.drawsOutlineGlides
                    && textSystem.outlineRendererSupport != nil
                if slot.hasOutlineGlyph && !outline || slot.hasAtlasGlyph && outline { throw refused }
            }
            let x = slot.rtl ? value.x - slot.offset.x : slot.offset.x - value.x
            let motion = SIMD2(x, slot.offset.y - value.y)
            guard slot.safe(shift, motion: motion) else { throw refused }
            steps.append(ScrollStep(index: index, offset: value, shift: shift, nextRaw: raw))
        }
        guard !steps.isEmpty else { throw refused }
        return steps
    }

    /// The preflight proved a contiguous, untransformed branch with no
    /// sticky, dependent anchors, virtual windows or layout observers.
    /// Rebuild from local coordinates to match ordinary Float rounding.
    private func positionScrolledBranch(_ slot: borrowing ScrollSlot, offset: Vec2) {
        let root = slot.viewport
        let displacement = Vec2(slot.rtl ? -offset.x : offset.x, offset.y)
        guard flatNodes[root].scrollShift != displacement else { return }
        flatNodes[root].scrollShift = displacement
        var moves = [Vec2.zero]
        moves.reserveCapacity(1 + slot.reports.count)
        for i in (root + 1)...(root + slot.reports.count) {
            // Each descendant has a parent inside the validated range.
            let p = flatNodes[i].parentIndex!
            let parent = flatNodes[p]
            let local = flatNodes[i].localRect
            let origin = Vec2(parent.targetRect.x + local.x - parent.scrollShift.x,
                              parent.targetRect.y + local.y - parent.scrollShift.y)
            let world = moveScrollTarget(i, to: origin)
            moves.append(world)
            let el = parent.el
            let clips = el.layout.clipOverflow || el.clipRadius != nil || el.clipCorners != nil || el.clipFade != nil
            flatNodes[i].clipRect = clips ? el.childClipAxes.intersect(parent.clipRect, parent.targetRect) : parent.clipRect
            if !flatNodes[i].activeClipFades.isEmpty {
                var fades = parent.activeClipFades
                if let fade = el.clipFade {
                    fades.append(EdgeFadeSpec(rect: intersectRects(parent.clipRect, parent.targetRect),
                        widths: fade, strengths: .init(repeating: 1),
                        movementOwner: el.clipFadeOnlyWhileMoving ? parent.nodeId : nil))
                }
                flatNodes[i].activeClipFades = fades
            }
            translateScrolledNode(i, by: world, parentDelta: moves[p - root])
        }
    }

    func advanceScrollSteps(_ steps: [ScrollStep], at scaled: Double) {
        guard !steps.isEmpty, let commands = paintCommands else { return }
        // Only after validating every slot, drive the actual state machines.
        frameMovedScrollPaths.removeAll(keepingCapacity: true)
        // The ordinary paint path drains this set after publishing pose flags.
        // A patched scroll also consumes it, including its final moving tick.
        defer { frameMovedScrollPaths.removeAll(keepingCapacity: true) }
        let intervals = scrollStepIntervals(wall: currentTime, scaled: scaled)
        if isTouchScrollActive { _ = stepTouchScrollFrame(at: scaled, dt: intervals.touch, reposition: false) }
        scrollStore.sample(at: scaled)
        if hasActiveWheelGlides { _ = stepWheelGlides(dt: intervals.wheel, at: currentTime, reposition: false) }
        for step in steps {
            let path = commands.scrolls[step.index].path
            guard scrollGlidingPaths.contains(path), scrollOffsets[path] != step.offset else { continue }
            let byHand = scrollOffsetAims[path]?.movedByHand(from: scrollOffsets[path] ?? .zero, to: step.offset)
            scrollOffsets[path] = step.offset
            frameMovedScrollPaths.insert(path)
            if byHand == true {
                markScrollMovedByHand(path: path, source: .direct, trackHover: false)
            } else { noteScrollSource(.programmatic, path: path) }
        }
        directScrolledPaths.removeAll(keepingCapacity: true)
        for step in steps {
            let slot = commands.scrolls[step.index]
            // A wheel curve can run for a frame without crossing a pixel.
            // Scroll activity is reported only on the steps that moved.
            let path = slot.path
            let scrolling = scrollGlidingPaths.contains(path) || frameMovedScrollPaths.contains(path) ||
                slice2State.scrollModes[path]?.hand.scrolling == true
            if nativeInspection?.rawPoseByPath[path]?.ownScrolling != scrolling {
                nativeInspection?.rawPoseByPath[path]?.ownScrolling = scrolling
                nativeInspection?.hasInheritedFlags = true
                nativeInspection?.inheritedFlagsMaterialized = false
            }
            positionScrolledBranch(slot, offset: step.offset)
            var snap = PixelSnap.Inherit()
            inheritScroll(flatNodes[slot.viewport], extraY: 0, scale: slot.scale, snap: &snap, stepGlide: false)
            pixelSnapGlides.advanceRigidRaw(slot.id, raw: step.nextRaw)
            if slot.hasOutlineGlyph {
                for report in slot.reports where flatNodes[report.node].el.plainText != nil {
                    textSystem.keepOutlineMoving(flatNodes[report.node].nodeId.rawValue)
                }
            }
        }
        steppedScrollClock(at: scaled)
    }

    func applyScrollSteps(_ steps: [ScrollStep], frame: inout RenderFrame,
                          patched: inout [UInt32], predicting: Bool = false) {
        guard !steps.isEmpty, let commands = paintCommands else { return }
        if !predicting { nativeElementReports?.mounted = flatNodes }
        for step in steps {
            let slot = commands.scrolls[step.index]
            var depth = 0
            for i in slot.commands.indices {
                let draw = slot.translated(slot.commands[i], index: i, by: step.shift, depth: &depth)
                if draw.params.y == KIND_LAYER_END { continue }
                let j = slot.start + i
                frame.instances[j] = draw
                if !predicting { patched.append(UInt32(j)) }
            }
            if predicting { continue }
            commands.scrolls[step.index].applied = step.shift
            let raw = [step.offset.x, step.offset.y]
            if nativeElementReports != nil {
                nativeElementReports?.painted[slot.element].scrolled = step.offset
                nativeElementReports?.captured[slot.element]?.info.scrolled = raw
            } else {
                lastElements[slot.element].scrolled = raw
            }
            for report in slot.reports {
                let i = report.index
                let node = flatNodes[report.node]
                guard let rect = scene.presented(node.nodeId)?.rect else { continue }
                var hit = report.hit
                hit.rect = rect
                if let owner = report.clipOwner, let clip = scene.presented(owner)?.rect {
                    hit.clipRect = clip
                    hit.parentScreenClip = clip
                }
                let visible = intersectRects(rect, hit.parentScreenClip ?? hit.clipRect)
                hitGeometryByPath[report.path] = hit
                presentedRectByPath[report.path] = rect
                drawnRectByPath[report.path] = rect
                func update(_ info: inout ElementInfo) {
                    info.geometry = .boxes(rect: rect, target: node.targetRect, visible: visible)
                    if info.baseline != nil { info.baseline = presentedBaseline(node, info: info) }
                    info.scrolled = raw
                    info.carriedScrolled = raw
                }
                if nativeElementReports != nil {
                    nativeElementReports?.painted[i].rect = rect
                    nativeElementReports?.painted[i].visible = visible
                    nativeElementReports?.painted[i].scrolled = step.offset
                    nativeElementReports?.painted[i].carried = step.offset
                    if let capture = nativeElementReports?.captured[i] { update(&capture.info) }
                } else { update(&lastElements[i]) }
            }
        }
        if !predicting { invalidateNativeMotionElements() }
    }
}
