// crates/rune/src/runtime/paint/slide.rs and slide/marquee.rs
import RuneMotion

extension Runtime {
    /// A sideways clipping window with exactly one counter-sliding child
    /// glides over still contents. Its offset must not snap as a marquee.
    func counterSlide(of index: Int) -> Int? {
        #if os(WASI)
        return nil
        #else
        let counter = index + 1
        guard index >= 0, counter < flatNodes.count,
              flatNodes[counter].parentIndex == index else { return nil }
        let window = flatNodes[index], child = flatNodes[counter]
        guard window.el.clipFade != nil, window.el.children.count == 1,
              sidewaysSlide(window.el.loopingSpec), sidewaysSlide(child.el.loopingSpec),
              loopRuntime.tracks[window.nodeId]?.held(reducedMotion) == false,
              loopRuntime.tracks[child.nodeId]?.held(reducedMotion) == false else { return nil }
        return counter
        #endif
    }

    /// A strip behind a stationary horizontal clip moves on the device
    /// grid. An animated parent can change that grid independently.
    func marqueeSnaps(_ node: borrowing FlatNode) -> Bool {
        #if os(WASI)
        return false
        #else
        // A retained exit snapshot still carries its original flat indices.
        // Resolve marquee ancestry only in the tree that owns this slot.
        guard sidewaysSlide(node.el.loopingSpec), flatNodes.indices.contains(node.index),
              flatNodes[node.index].nodeId == node.nodeId,
              loopRuntime.tracks[node.nodeId]?.held(reducedMotion) == false,
              counterSlide(of: node.index) == nil else { return false }
        var parent = node.parentIndex
        while let p = parent {
            let el = flatNodes[p].el
            if el.loopingSpec != nil { return false }
            if el.clipFade != nil && el.childClipAxes != .y { return true }
            parent = flatNodes[p].parentIndex
        }
        return false
        #endif
    }
}

/// Reference geometry for the moving clip of a counter-sliding pair.
/// Start from the painted placement every time so fractional translations
/// cannot accumulate rounding errors across frames.
struct SlideAnchor {
    let rect: MotionRect
    let offset: Vec2
    let scale: Float
    let width: Float
    let y: SIMD2<Float>

    func pose(at value: Vec2) -> SIMD4<Float> {
        let dx = value.x - offset.x
        let left = rect.left + dx
        var right = rect.right + dx
        if abs(right - left - width) * scale < 1.0 / 32 { right = left + width }
        return SIMD4(Snap.grid(left, scale: scale) * scale, y.x,
                     Snap.grid(right, scale: scale) * scale, y.y)
    }

    func matches(_ previous: SlideAnchor, exact: SIMD4<Float>) -> Bool {
        guard width == previous.width, scale == previous.scale, y == previous.y else { return false }
        let expected = previous.pose(at: offset)
        return abs(expected.x - exact.x) <= 1.0 / 64 + 1e-4 && abs(expected.z - exact.z) <= 1.0 / 64 + 1e-4
    }
}

struct SlidePose {
    let shift: Float
    let clip: SIMD4<Float>
    let fade: SIMD4<UInt32>
}

final class SlidePatch {
    struct Counter {
        let anchor: SlideAnchor
        let snapDisabled: Bool
        let net: Vec2
        let fade: SIMD4<Float>
        let origin: SIMD4<Float>
        let own: SIMD4<Float>
        let axes: ClipAxes
    }

    struct Report {
        let element: Int
        let index: Int
        let path: String
        let hit: HitGeometry
        let edges: SIMD4<Float>
        let visible: Bool
    }

    let root: Int
    let end: Int
    let scale: Float
    let painted: Vec2
    let outer: SIMD4<Float>
    let viewport: SIMD4<Float>
    let counter: Counter?
    var reports: [Report] = []
    var drawn: [SIMD4<Float>] = []
    var glyphs: [(edges: SIMD4<Float>, drawn: Bool)] = []
    var commands: [RenderInstance] = []
    var applied: SlidePose
    var valid = false

    init(root: Int, end: Int, scale: Float, painted: Vec2, outer: SIMD4<Float>,
         viewport: SIMD4<Float>, counter: Counter?, clip: SIMD4<Float>, fade: SIMD4<UInt32>) {
        self.root = root
        self.end = end
        self.scale = scale
        self.painted = painted
        self.outer = outer
        self.viewport = viewport
        self.counter = counter
        applied = SlidePose(shift: 0, clip: clip, fade: fade)
    }

    func shows(_ edges: SIMD4<Float>, in clip: SIMD4<Float>, dx: Float = 0, margin: Float = 2) -> Bool {
        clip.z > clip.x && clip.w > clip.y &&
            edges.z + dx >= max(clip.x, viewport.x) - margin &&
            edges.x + dx <= min(clip.z, viewport.z) + margin &&
            edges.w >= max(clip.y, viewport.y) - 2 &&
            edges.y <= min(clip.w, viewport.w) + 2
    }

    /// The atlas may omit any glyph beyond the clip. A newly visible glyph,
    /// or a glyph crossing a half-pixel rounding boundary at zero, needs paint.
    func pose(at value: Vec2) throws(LoopStepRefusal) -> SlidePose {
        let changed = LoopStepRefusal("a slide shows or hides something")
        guard value.x.isFinite, value.y == painted.y else { throw LoopStepRefusal("a slide up or down") }
        let pose: SlidePose
        if let counter {
            let r = counter.anchor.pose(at: value)
            guard shows(r, in: outer) else { throw changed }
            let clip = intersectClipRects(outer, counter.axes.edges(r, within: outer))
            var fade = counter.fade, origin = counter.origin
            inheritFade(width: &fade, origin: &origin, clip: clip, rect: r, own: counter.own)
            for report in reports where report.index != root {
                if shows(report.edges, in: clip) != report.visible { throw changed }
            }
            pose = SlidePose(shift: 0, clip: clip, fade: packFade(width: fade, origin: origin, clip: clip))
        } else {
            let dx = PixelSnap.roundHalfUp(value.x * scale) - PixelSnap.roundHalfUp(painted.x * scale)
            let exact = (value.x - painted.x) * scale
            guard dx.isFinite, abs(dx) < 16_384, exact.isFinite else { throw LoopStepRefusal("a marquee out of range") }
            for report in reports where dx != 0 || exact != 0 {
                let rect = report.edges
                if shows(rect, in: outer, dx: dx) != report.visible ||
                    shows(rect, in: outer, dx: exact) != report.visible ||
                    shows(rect, in: outer, dx: exact, margin: report.visible ? 1 : 3) != report.visible {
                    throw changed
                }
            }
            // Backgrounds are culled against snapped edges. These can straddle
            // the cull margin when the unsnapped extent is already outside.
            for rect in drawn where shows(rect, in: outer, dx: dx) != shows(rect, in: outer) {
                throw changed
            }
            pose = SlidePose(shift: dx, clip: outer, fade: applied.fade)
        }
        for (edges, drew) in glyphs {
            let lo = edges.x + pose.shift, hi = edges.z + pose.shift
            let outside = hi < pose.clip.x || lo > pose.clip.z || edges.w < pose.clip.y || edges.y > pose.clip.w
            if outside == drew { throw changed }
            if drew, pose.shift != 0, !(lo > 8 && edges.x > 8 || hi < -8 && edges.z < -8) {
                throw LoopStepRefusal("a marquee crossed origin")
            }
        }
        return pose
    }

    func moved(_ original: RenderInstance, to pose: SlidePose) -> RenderInstance {
        var result = original
        if counter == nil {
            result.rect.x += pose.shift
        } else {
            result.clip = pose.clip
            result.fade = pose.fade
        }
        return result
    }

    func holds(_ instances: [RenderInstance], range: Range<Int>) -> Bool {
        guard valid, range.count == commands.count, range.upperBound <= instances.count else { return false }
        for i in commands.indices where moved(commands[i], to: applied) != instances[range.lowerBound + i] {
            return false
        }
        return true
    }
}

struct SlideStep {
    let index: Int
    let offset: Vec2
    let counter: Vec2?
    let pose: SlidePose
}

extension Runtime {
    /// Validate the subtree before opening a range. Paint may later remove
    /// a surrounding layer marker, so defer checking its bytes until close.
    func beginSlide(at index: Int, counter: Int?, anchor: SlideAnchor?, snapDisabled: Bool,
                    outer: SIMD4<Float>, fade: SIMD4<Float>, origin: SIMD4<Float>,
                    own: SIMD4<Float>, clip: SIMD4<Float>, packed: SIMD4<UInt32>,
                    scale: Float, start: Int) {
        guard cyclePaint.openSlideIndex == nil, layoutObservers.drawn.isEmpty,
              layoutObservers.drawnRect.isEmpty, layoutObservers.visible.isEmpty, !hasActiveRetainedLayers,
              let track = loopRuntime.tracks[flatNodes[index].nodeId] else { return }
        let root = flatNodes[index]
        let end = retainedSubtreeEnd(index)
        let scope = index..<end
        let offset = scene.get(root.nodeId, Props.OFFSET) ?? .zero
        let marquee = counter == nil
        guard track.isActive(at: scene.store.nodeTime(root.nodeId)),
              outer.z > outer.x, outer.w > outer.y, offset.x.isFinite,
              let presented = scene.presented(root.nodeId), !marquee || presented.opacity == 1 else { return }
        for i in scope {
            let n = flatNodes[i], el = n.el
            guard !el.hasAuthoredHandlers, !el.focusable, !el.isHit, !el.isImeCursor, !el.hasEditLens,
                  !el.isWindowDrag, !el.noWindowDrag, !el.isHoverGroup, !Self.hoverHitPredicate(n),
                  !n.isSticky, el.a11yHelp == nil, !el.isHelpWhenTruncated, el.attachedCursor == nil else {
                cyclePaint.noteMissed(marquee ? "a marquee over input" : "a slide over input")
                return
            }
            // The strip translates whole pixels. A counter slide instead
            // moves a clip over stationary content and can opt out of snap.
            guard el.isPixelSnapEnabled || (!marquee && snapDisabled), el.pixelSnapOffsetEnabled, el.elLayerOpacity == 1, !el.isolatedLayer, el.groupOpacity == nil,
                  el.runtimeExtra(RenderExtrasKey.cacheEnabled) as? Bool != true,
                  el.runtimeExtra(RenderExtrasKey.effectSpec) == nil, el.attachedSystemMaterial == nil,
                  el.elementShader == nil, el._cold?.nativeView == nil, el.surfacePayload == nil,
                  el.terminalGridPayload == nil, el.pixelsPayload == nil, el.imagePayload == nil, el.iconPayload == nil,
                  el.shadows.isEmpty, el.shapes.isEmpty, el._cold?.shapeBuilder == nil, el.elOutline == nil, !el.isScreenBox,
                  el.backdropBlur == 0, el.motionBlur == nil, el.mask == nil, el._cold?.cutoutCircles == nil,
                  el.clipCorners == nil, el.clipRadius == nil, !el.clipFadeOnlyWhileMoving, !el.motionSnapsEnabled,
                  el.paintContainMode == nil, el._cold?.isHairline != true, el._cold?.clipInScrollEnabled != true,
                  el._cold?.affine == nil, el.slant == 0, !el.hasPerspectiveTransform else {
                cyclePaint.noteMissed(marquee ? "a marquee over unsupported layer or surface" : "a slide in a layer")
                return
            }
            guard el.anchor == nil, !el.isRaised, !el.isModal, el.portalMeta == nil, el.flightId == nil,
                  el.virtualEstimate == nil, (marquee && i != index) || !n.isHidden, el.layout.scrollAxes.isEmpty, n.elided == nil,
                  (i == index && !marquee) || (el.clipFade == nil && !el.layout.clipOverflow),
                  i == index || i == counter || el.loopingSpec == nil,
                  el.liveBindings.isEmpty, !el.isHelpOpen, el.dotCycleSpec == nil, el.growthReveal == nil,
                  !scene.store.isAnimating(n.nodeId, Props.OPACITY) else {
                cyclePaint.noteMissed(marquee ? "a marquee over clips or nested motion" : "a slide over clips or motion")
                return
            }
            guard !el.isSelectable, !el.isSecure, el.textLinks.isEmpty, !el.isByLine,
                  el.liveText == nil, el.textStyle.wrap != .ellipsis, !el.isTruncateFadeEnabled,
                  el.textHighlights == nil, el.pillChips.isEmpty, el.spanRingsSpec.isEmpty, el.elStrikes.isEmpty,
                  el.advanceInRun == nil, el.textGradientSpec == nil, !el.hasGlyphEffects, !el.hasTextPath,
                  el._cold?.lineFills == nil, el._cold?.spanBoxes == nil, el._cold?.inlineBoxes == nil,
                  el._cold?.textDecorations.isEmpty != false, el.richSpans?.contains(where: {
                      $0.background != nil || $0.underline || $0.strikethrough || $0.overline
                  }) != true else {
                cyclePaint.noteMissed(marquee ? "a marquee over dynamic or clipped text" : "a slide over clips or motion")
                return
            }
            guard el.scale == Vec2(1, 1), el.rotate == 0, el.blur == 0, el.offset == .zero,
                  let p = scene.presented(n.nodeId), p.blur == 0, p.mask.isNone, p.rotate == 0, p.rotateY == 0, p.rotateX == 0,
                  abs(p.scale.x - 1) < 1e-5, abs(p.scale.y - 1) < 1e-5 else {
                cyclePaint.noteMissed(marquee ? "a marquee over nested transforms" : "a slide over clips or motion")
                return
            }
        }
        // Check both the anchor and an optional independent clipping boundary.
        for n in flatNodes {
            guard let a = n.el.anchor else { continue }
            for j in scope {
                if let key = flatNodes[j].key, key == a.key || key == a.boundaryKey {
                    cyclePaint.noteMissed("a marquee holds an anchor")
                    return
                }
            }
        }
        let paired: SlidePatch.Counter?
        if let counter, let anchor {
            let other = flatNodes[counter].nodeId
            let back = scene.get(other, Props.OFFSET) ?? .zero
            paired = .init(anchor: anchor, snapDisabled: snapDisabled, net: Vec2(offset.x + back.x, offset.y + back.y),
                           fade: fade, origin: origin, own: own, axes: root.el.childClipAxes)
            if let dt = loopRuntime.tracks[other]?.frameInterval() { cyclePaint.recordInterval(dt) }
        } else {
            guard marquee else { return }
            paired = nil
        }
        let vp = SIMD4<Float>(0, 0, viewport.x * scale, viewport.y * scale)
        let patch = SlidePatch(root: index, end: end, scale: scale, painted: offset,
                               outer: outer, viewport: vp, counter: paired, clip: clip, fade: packed)
        if let interval = track.frameInterval() { cyclePaint.recordInterval(interval) }
        cyclePaint.recordSlide(windowNode: root.nodeId, counterNode: counter.map { flatNodes[$0].nodeId },
                               start: start, patch: patch)
    }

    func finishSlides(_ instances: [RenderInstance], elements: [PaintedElement]) {
        for slot in cyclePaint.slides {
            let patch = slot.patch, range = slot.instances
            guard !range.isEmpty, range.upperBound <= instances.count else { continue }
            let root = patch.root
            var complete = true
            let span = root..<patch.end
            for (i, item) in elements.enumerated() where span.contains(item.slot) {
                let node = flatNodes[item.slot]
                if node.isHidden { continue }
                let rect = patch.counter?.snapDisabled == true
                    ? scene.exactRect(node.nodeId) : scene.presented(node.nodeId)?.rect
                guard !item.exiting, item.scale == 1, item.blur == 0,
                      let hit = hitGeometryByPath[node.path], hit.turn == nil,
                      hit.rect == item.rect, rect == hit.rect else {
                    complete = false
                    break
                }
                let r = hit.rect
                let edges = SIMD4(r.left, r.top, r.right, r.bottom) * patch.scale
                guard max(abs(edges.x), abs(edges.z)) < 16_384 else { complete = false; break }
                patch.reports.append(.init(element: i, index: item.slot, path: node.path, hit: hit,
                    edges: edges, visible: patch.shows(edges, in: patch.applied.clip)))
            }
            // Hidden children have no geometry to move or record on the tape.
            guard complete, patch.reports.count == span.count(where: { !flatNodes[$0].isHidden }),
                  patch.reports.first?.index == root,
                  let here = try? patch.pose(at: patch.painted), here.clip == patch.applied.clip else { continue }
            var glyphs = 0
            for q in instances[range] {
                let k = q.params.y
                if k == KIND_GLYPH { glyphs += 1 }
                guard k == KIND_RECT || k == KIND_GLYPH || k == KIND_GRADIENT || k == KIND_RADIAL || k == KIND_DASHED,
                      q.clip == here.clip, q.fade == here.fade,
                      k != KIND_GLYPH || q.radii.w <= 0 else {
                    complete = false
                    break
                }
            }
            guard complete, glyphs == patch.glyphs.count(where: { $0.drawn }) else { continue }
            patch.commands = Array(instances[range])
            patch.valid = true
        }
    }
}

extension Runtime {
    func planSlideSteps(in frame: borrowing RenderFrame, delta: Double) throws(LoopStepRefusal) -> [SlideStep] {
        guard !cyclePaint.slides.isEmpty else { return [] }
        guard !hasActiveRetainedLayers, !pixelSnapGlides.isEasing else {
            throw LoopStepRefusal("a slide in a layer")
        }
        func offset(_ index: Int) throws(LoopStepRefusal) -> Vec2 {
            let node = flatNodes[index], id = node.nodeId
            let time = scene.store.nodeTime(id) + delta * Double(scene.store.nodeTimeScale(id))
            guard let track = loopRuntime.tracks[id], track.isActive(at: time),
                  !track.held(reducedMotion), let fraction = track.offset(at: time, reduced: reducedMotion) else {
                throw LoopStepRefusal("a slide stopped")
            }
            guard track.dwellRemaining(at: time) == nil else { throw LoopStepRefusal("a slide dwelling") }
            let size = node.targetRect.size
            let x = node.mirroredInRtl ? -fraction.x : fraction.x
            return Vec2(x * size.x, fraction.y * size.y)
        }
        var steps: [SlideStep] = []
        steps.reserveCapacity(cyclePaint.slides.count)
        for (i, slot) in cyclePaint.slides.enumerated() {
            let patch = slot.patch
            guard patch.scale == max(0.5, pixelScale), patch.end <= flatNodes.count,
                  flatNodes[patch.root].nodeId == slot.windowNode,
                  patch.holds(frame.instances, range: slot.instances) else {
                throw LoopStepRefusal("a slide drew otherwise")
            }
            let value = try offset(patch.root)
            var other: Vec2?
            if let counter = patch.counter {
                let back = try offset(patch.root + 1)
                guard abs(value.x + back.x - counter.net.x) <= 0.001, value.y + back.y == counter.net.y else {
                    throw LoopStepRefusal("a slide's content moves")
                }
                if let rewind = rewindRecorder, !rewind.isPaused,
                   abs(value.x + back.x - counter.net.x) > 0.00001,
                   ((patch.root + 1)..<patch.end).contains(where: rewindTagged) {
                    throw LoopStepRefusal("rewind: slide")
                }
                other = back
            }
            steps.append(.init(index: i, offset: value, counter: other, pose: try patch.pose(at: value)))
        }
        return steps
    }

    func advanceSlideSteps(_ steps: [SlideStep]) {
        for step in steps {
            let slot = cyclePaint.slides[step.index]
            scene.set(slot.windowNode, Props.OFFSET, step.offset)
            if let id = slot.counterNode, let offset = step.counter { scene.set(id, Props.OFFSET, offset) }
        }
    }

    func applySlideSteps(_ steps: [SlideStep], frame: inout RenderFrame,
                         patched: inout [UInt32], predicting: Bool = false) {
        guard !steps.isEmpty else { return }
        for step in steps {
            let slot = cyclePaint.slides[step.index]
            let patch = slot.patch
            if patch.counter != nil || step.pose.shift != patch.applied.shift {
                for i in patch.commands.indices {
                    let j = slot.instances.lowerBound + i
                    frame.instances[j] = patch.moved(patch.commands[i], to: step.pose)
                    if !predicting { patched.append(UInt32(j)) }
                }
            }
            if predicting { continue }
            patch.applied = step.pose
            var childClip: MotionRect?
            for item in patch.reports {
                let i = item.element, node = flatNodes[item.index]
                let id = node.nodeId
                let sampled = patch.counter?.snapDisabled == true ? scene.exactRect(id) : scene.presented(id)?.rect
                guard let rect = sampled else { continue }
                var hit = item.hit
                hit.rect = rect
                if let c = patch.counter, item.index == patch.root {
                    childClip = c.axes.intersect(hit.parentScreenClip, rect)
                } else if let childClip {
                    hit.clipRect = childClip
                    hit.parentScreenClip = childClip
                }
                let visible = intersectRects(rect, hit.parentScreenClip ?? hit.clipRect)
                hitGeometryByPath[item.path] = hit
                presentedRectByPath[item.path] = rect
                drawnRectByPath[item.path] = rect
                let phase = loopRuntime.tracks[id]?.phase(at: scene.store.nodeTime(id))
                if let phase { nativeInspection?.rawPoseByPath[item.path]?.loopPhase = phase }
                func update(_ info: inout ElementInfo) {
                    info.geometry = .boxes(rect: rect, target: node.targetRect, visible: visible)
                    if info.baseline != nil { info.baseline = presentedBaseline(node, info: info) }
                    if let phase { info.loopPhase = phase }
                }
                if nativeElementReports != nil {
                    nativeElementReports?.painted[i].rect = rect
                    nativeElementReports?.painted[i].visible = visible
                    if let capture = nativeElementReports?.captured[i] { update(&capture.info) }
                } else {
                    update(&lastElements[i])
                }
            }
        }
        if !predicting { invalidateNativeMotionElements() }
    }
}

extension PixelSnap.NodeRigid {
    /// Offsets are sampled before the scene rounds positions to 1/64 px.
    /// Applying their snap delta to a rounded point can change the glyph
    /// phase when a strip advances by a whole number of device pixels.
    func offsetEdges(shifted: MotionRect, presented: MotionRect?, exact: @autoclosure () -> MotionRect?) -> SIMD4<Float>? {
        guard offDRest != .zero, let presented, let exact = exact() else { return nil }
        let dx = shifted.left - presented.left, dy = shifted.top - presented.top
        let right = shifted.width == presented.width ? exact.right + dx : shifted.right
        let bottom = shifted.height == presented.height ? exact.bottom + dy : shifted.bottom
        return SIMD4(exact.left + dx, exact.top + dy, right, bottom)
    }
}


extension Runtime {
    /// Changed scene records are safe only inside the strip whose position
    /// and geometry reports are both updated by applySlideSteps.
    func ownsSlideNode(_ id: NodeId) -> Bool {
        for slide in cyclePaint.slides {
            let patch = slide.patch
            guard patch.root >= 0, patch.root < patch.end, patch.end <= flatNodes.count else { return false }
            for i in patch.root..<patch.end where flatNodes[i].nodeId == id { return true }
        }
        return false
    }
}
