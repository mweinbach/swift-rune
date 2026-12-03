import Foundation
import RuneMotion

/// Typed refusal reason returned by `Runtime.loopStep` when a frame requires an ordinary paint
/// (`paint/cycle.rs::loop_step`, commits `45cbf2fb9`, `7940c8375`, `cbe95190f`, `09ca21f22`, `2162e1b0a`).
public struct LoopStepRefusal: Error, Sendable, Equatable, CustomStringConvertible {
    public let reason: String
    public init(_ reason: String) { self.reason = reason }
    public var description: String { reason }
}

/// Instance locations belong to exactly one ordinary paint. A later paint can reorder
/// the scene even when its application commit is unchanged.
struct CyclePaint {
    /// Browser display timestamps can straddle a nominal vsync by less than a
    /// millisecond. Only a previously recorded decorative frame may use this slack.
    static let displayTolerance = 0.0005

    struct Slot {
        let node: NodeId
        var element: Int
        let path: String
        var index: Int
        let rect: SIMD4<Float>
        let ink: SIMD4<Float>
        var scale: Float
        var opacityScale: Float
        var paintScale: Float
        let curve: Cycle
    }

    struct RotationSlot {
        let node: NodeId
        var element: Int
        let path: String
        var index: Int
        /// Resting `El.iconRotation` (radians) added to the rotation loop's sampled angle.
        let baseTurn: Float
        let rect: SIMD4<Float>
        var uv: SIMD4<Float>
    }

    struct IconSlot {
        let node: NodeId
        var index: Int
        let icon: SVGIcon
        let pixelSize: Int
        let drawnSize: Float?
        let origin: SIMD2<Float>
        let mirrored: Bool
        let aligned: Bool
        let rect: SIMD4<Float>
    }

    struct SlideSlot {
        let windowNode: NodeId
        let counterNode: NodeId
        var instances: Range<Int>
    }

    private(set) var serial: UInt64 = 0
    private(set) var generation: Int = 0
    private(set) var slots: [Slot] = []
    private(set) var rotations: [RotationSlot] = []
    private(set) var iconSlots: [IconSlot] = []
    private(set) var slides: [SlideSlot] = []
    private(set) var openSlideIndex: Int? = nil
    private(set) var mixed: Bool = false
    private(set) var missed: String? = nil
    private(set) var interval: Double?

    mutating func begin(generation: Int = 0) {
        serial &+= 1
        self.generation = generation
        slots.removeAll(keepingCapacity: true)
        rotations.removeAll(keepingCapacity: true)
        iconSlots.removeAll(keepingCapacity: true)
        slides.removeAll(keepingCapacity: true)
        openSlideIndex = nil
        mixed = false
        missed = nil
        interval = nil
    }

    mutating func otherDeadline() {
        mixed = true
    }

    mutating func noteMissed(_ why: String) {
        if missed == nil { missed = why }
    }

    mutating func record(
        node: NodeId,
        element: Int,
        path: String,
        index: Int,
        rect: SIMD4<Float>,
        ink: SIMD4<Float>,
        scale: Float = 1.0,
        opacityScale: Float = 1.0,
        curve: Cycle,
        interval: Double
    ) {
        slots.append(Slot(
            node: node,
            element: element,
            path: path,
            index: index,
            rect: rect,
            ink: ink,
            scale: scale,
            opacityScale: opacityScale,
            paintScale: scale,
            curve: curve
        ))
        self.interval = min(self.interval ?? interval, interval)
    }

    mutating func recordRotation(
        node: NodeId,
        element: Int,
        path: String,
        index: Int,
        baseTurn: Float,
        rect: SIMD4<Float>,
        uv: SIMD4<Float>
    ) {
        rotations.append(RotationSlot(
            node: node,
            element: element,
            path: path,
            index: index,
            baseTurn: baseTurn,
            rect: rect,
            uv: uv
        ))
    }

    mutating func recordIcon(
        node: NodeId,
        index: Int,
        icon: SVGIcon,
        pixelSize: Int,
        drawnSize: Float?,
        origin: SIMD2<Float>,
        mirrored: Bool,
        aligned: Bool,
        rect: SIMD4<Float>
    ) {
        iconSlots.append(IconSlot(
            node: node,
            index: index,
            icon: icon,
            pixelSize: pixelSize,
            drawnSize: drawnSize,
            origin: origin,
            mirrored: mirrored,
            aligned: aligned,
            rect: rect
        ))
    }

    mutating func recordSlide(windowNode: NodeId, counterNode: NodeId, instances: Range<Int>, open: Bool = false) {
        if open {
            openSlideIndex = slides.count
        }
        slides.append(SlideSlot(windowNode: windowNode, counterNode: counterNode, instances: instances))
    }

    mutating func closeOpenSlide(endIndex: Int) {
        if let idx = openSlideIndex, slides.indices.contains(idx) {
            slides[idx].instances = slides[idx].instances.lowerBound..<endIndex
            openSlideIndex = nil
        }
    }

    /// A scope opened at instance `start` with layer opacity `opacity` folded into its one
    /// primitive (`foldEndLayer`), removing the marker and shifting the primitive at `start + 1`
    /// down to `start` (and scaling cycle slot opacity by `opacity`) (`cbe95190f` + `09ca21f22`).
    mutating func layerFolded(start: Int, opacity: Float) {
        if let lastIdx = slots.indices.last, slots[lastIdx].index == start + 1 {
            slots[lastIdx].index = start
            slots[lastIdx].scale *= opacity
        }
        if let lastIdx = rotations.indices.last, rotations[lastIdx].index == start + 1 {
            rotations[lastIdx].index = start
        }
        if let lastIdx = iconSlots.indices.last, iconSlots[lastIdx].index == start + 1 {
            iconSlots[lastIdx].index = start
        }
        for k in slides.indices {
            var lo = slides[k].instances.lowerBound
            var hi = slides[k].instances.upperBound
            if lo > start { lo -= 1 }
            if openSlideIndex != k && hi > start { hi -= 1 }
            slides[k].instances = lo..<max(lo, hi)
        }
    }

    mutating func syncRotationUVs(from instances: [RenderInstance]) {
        for i in rotations.indices where instances.indices.contains(rotations[i].index) {
            rotations[i].uv = instances[rotations[i].index].uv
        }
    }

    mutating func restoreTreeOrder(_ treeIndex: [Int]) {
        for i in slots.indices where slots[i].element < treeIndex.count {
            slots[i].element = treeIndex[slots[i].element]
        }
        for i in rotations.indices where rotations[i].element < treeIndex.count {
            rotations[i].element = treeIndex[rotations[i].element]
        }
    }
}

extension El {
    var isPlainCycleDecoration: Bool {
        isA11yHidden && children.isEmpty && !hasAuthoredHandlers && !isHit && !focusable &&
            !autofocus && !focusGroup && a11yHelp == nil && opacity == 1 &&
            borderWidth == 0 && shadows.isEmpty && blur == 0 && backdropBlur == 0 &&
            !isolatedLayer && rotate == 0 && plainText == nil && richSpans == nil &&
            shapes.isEmpty && iconPayload == nil && pixelsPayload == nil && surfacePayload == nil &&
            imagePayload == nil && terminalGridPayload == nil && gradient == nil &&
            liveText == nil && liveBindings.isEmpty && hoverBg == nil && pressBg == nil &&
            pressColor == nil && pressScaleFactor == nil && focusFillColor == nil &&
            groupOpacity == nil && runtimeExtras.isEmpty
    }
}

extension Runtime {
    /// Returns the paint serial and ascending instance indices mutated by a loop-only step
    /// (`RuntimeCore::cycle_paint`).
    public func cyclePaintInfo() -> (paint: UInt64, indices: [UInt32]) {
        var out: [UInt32] = []
        out.reserveCapacity(cyclePaint.slots.count + cyclePaint.rotations.count + cyclePaint.iconSlots.count)
        for s in cyclePaint.slots { out.append(UInt32(s.index)) }
        for r in cyclePaint.rotations { out.append(UInt32(r.index)) }
        for ic in cyclePaint.iconSlots { out.append(UInt32(ic.index)) }
        out.sort()
        return (cyclePaint.serial, out)
    }

    /// Loop-only step (`RuntimeCore::loop_step`, commits `45cbf2fb9`, `7940c8375`, `cbe95190f`,
    /// `09ca21f22`, `2162e1b0a`): patches recorded opacity-cycle, rotation-icon, and animated-SVG
    /// icon instances in `frame` by advancing `dt` seconds without running view, layout, or paint.
    /// Returns the ascending deduplicated patched instance indices, or a typed `LoopStepRefusal`.
    public func loopStep(frame: inout RenderFrame, dt: Double, serial: UInt64? = nil, commit: Int? = nil) -> Result<[UInt32], LoopStepRefusal> {
        guard dt.isFinite, dt >= 0 else {
            return .failure(LoopStepRefusal("late"))
        }
        let targetNow = currentTime + dt
        if let serial, cyclePaint.serial != serial {
            return .failure(LoopStepRefusal("other motion or a commit"))
        }
        if let commit, viewCommitCount != commit {
            return .failure(LoopStepRefusal("other motion or a commit"))
        }
        guard cyclePaint.generation == viewCommitCount, !cyclePaint.mixed else {
            return .failure(LoopStepRefusal("other motion or a commit"))
        }
        guard liveVisible, !reducedMotion, cxSettings.viewTimeScale > 0, !isTracing, traceChannels == nil,
              rewindRecorder == nil, !RasterCheck.enabled else {
            return .failure(LoopStepRefusal("not live"))
        }
        // Any build-started motion track still running requires an ordinary paint (`2162e1b0a`).
        if scene.store.running {
            return .failure(LoopStepRefusal("motion: a track"))
        }
        if liveStore.isAnimating {
            return .failure(LoopStepRefusal("motion: a live value"))
        }
        let nonLoopSources = animSources & ~(AnimSource.loop | AnimSource.iconAnim)
        if nonLoopSources != 0 {
            let otherReasons: [(UInt32, String)] = [
                (AnimSource.tracks, "motion: a track"),
                (AnimSource.scroll, "motion: scroll"),
                (AnimSource.live, "motion: a live value"),
                (AnimSource.growth, "motion: growth"),
                (AnimSource.reveal, "motion: text reveal"),
                (AnimSource.virtualFill, "motion: a list filling"),
                (AnimSource.textFlight, "motion: text flight"),
                (AnimSource.scaleSettle, "motion: scale settle"),
                (AnimSource.video, "motion: video"),
                (AnimSource.textFill, "motion: text fill"),
                (AnimSource.shaderClock, "motion: a shader clock"),
            ]
            let why: String = otherReasons.first(where: { (nonLoopSources & $0.0) != 0 }).map { $0.1 } ?? "motion: unknown"
            return .failure(LoopStepRefusal(why))
        }
        let nonLoopResting = !(isAnimating && animSources == 0)
            && !isStale
            && !forceInitialSettle
            && pendingWindowFrame == nil
            && hoverDelays.isEmpty
            && !isTooltipWaiting
            && fieldSpelling.watch?.wakeAt == nil
            && kitHooks.pressRepeat.nextWakeDeadline(after: currentTime) == nil
            && !filesHeld
            && !hasPendingInput
            && !livePending
            && surfaces.isEmpty
            && !(wakeDeadlines.first.map { $0 <= currentTime } ?? false)
            && !hasOtherPaintDeadline
        if !nonLoopResting {
            return .failure(LoopStepRefusal("other motion or a commit"))
        }
        if let pollDue = pollWakeDeadline(), pollDue <= targetNow {
            return .failure(LoopStepRefusal("timer due"))
        }
        if timerWake.isAsked || polledChange || virtualFill.resuming(at: targetNow) {
            return .failure(LoopStepRefusal("a list filling"))
        }
        if let otherWake = nextWakeDeadline(after: currentTime, includePaint: true, includeLoops: false),
           otherWake <= targetNow {
            return .failure(LoopStepRefusal("other motion or a commit"))
        }

        let hasCycles = !cyclePaint.slots.isEmpty
        let hasRotations = !cyclePaint.rotations.isEmpty
        let hasIcons = !cyclePaint.iconSlots.isEmpty
        let hasLoops = !loopRuntime.tracks.isEmpty
        guard hasLoops || hasIcons else {
            return .failure(LoopStepRefusal("no loop"))
        }

        let recordedLoopCount = cyclePaint.slots.count + cyclePaint.rotations.count + 2 * cyclePaint.slides.count
        if recordedLoopCount != loopRuntime.tracks.count {
            return .failure(LoopStepRefusal(loopRefusalReason()))
        }

        // Verify recorded slots still match `frame.instances` (`slots_hold`).
        for slot in cyclePaint.slots {
            guard frame.instances.indices.contains(slot.index),
                  frame.instances[slot.index].rect == slot.rect,
                  frame.instances[slot.index].params.y == KIND_RECT,
                  reportedPath(at: slot.element) == slot.path else {
                return .failure(LoopStepRefusal("a slot moved"))
            }
        }
        for slot in cyclePaint.rotations {
            guard frame.instances.indices.contains(slot.index),
                  frame.instances[slot.index].rect == slot.rect,
                  frame.instances[slot.index].params.y == KIND_GLYPH,
                  frame.instances[slot.index].uv == slot.uv else {
                return .failure(LoopStepRefusal("a slot moved"))
            }
        }
        for slot in cyclePaint.iconSlots {
            guard frame.instances.indices.contains(slot.index),
                  frame.instances[slot.index].rect == slot.rect,
                  frame.instances[slot.index].params.y == KIND_GLYPH else {
                return .failure(LoopStepRefusal("a slot moved"))
            }
            guard textSystem.iconAnimSlotsReady(
                slot.icon,
                pixelSize: slot.pixelSize,
                drawnSize: slot.drawnSize,
                mirrored: slot.mirrored,
                scopeID: slot.node.rawValue
            ) else {
                return .failure(LoopStepRefusal("an animated icon needs an atlas slot"))
            }
        }

        let scaledNow = cxSettings.scaledTime(at: targetNow)
        let scaledDelta = scaledNow - lastScaledAnimNow

        // Pre-sample rotation tracks so a stopped rotation refuses before mutating `frame`.
        var sampledTurns: [Float] = []
        if hasRotations {
            sampledTurns.reserveCapacity(cyclePaint.rotations.count)
            for slot in cyclePaint.rotations {
                guard let track = loopRuntime.tracks[slot.node] else {
                    return .failure(LoopStepRefusal("a rotation stopped"))
                }
                let nodeTime = scene.store.nodeTime(slot.node) + scaledDelta * Double(scene.store.nodeTimeScale(slot.node))
                guard track.isActive(at: nodeTime) else {
                    return .failure(LoopStepRefusal("a rotation stopped"))
                }
                sampledTurns.append(slot.baseTurn + track.sampleAt(now: nodeTime, wall: targetNow, reduced: reducedMotion))
            }
        }

        currentTime = targetNow
        lastScaledAnimNow = scaledNow
        scene.setTime(scaledNow)
        var patched: [UInt32] = []
        patched.reserveCapacity(cyclePaint.slots.count + cyclePaint.rotations.count + cyclePaint.iconSlots.count)

        // 1. Sample opacity-cycle slots
        if hasCycles {
            for slot in cyclePaint.slots {
                let v = slot.curve.sample(at: targetNow)
                let a = slot.ink.w * v * slot.scale
                frame.instances[slot.index].fill = SIMD4(slot.ink.x * a, slot.ink.y * a, slot.ink.z * a, a)
                frame.instances[slot.index].params.w = v * slot.scale
                updateReportedOpacity(v * slot.opacityScale, at: slot.element)
                hitGeometryByPath[slot.path]?.opacity = v * slot.opacityScale
                kitHooks.unseenPresence.updateCycleOpacity(slot.node, opacity: v * slot.opacityScale)
                patched.append(UInt32(slot.index))
            }
            invalidateNativeMotionElements()
        }

        // 2. Sample rotation icon slots (`45cbf2fb9`)
        if hasRotations {
            for (slot, turn) in zip(cyclePaint.rotations, sampledTurns) {
                frame.instances[slot.index].params.x = turn
                patched.append(UInt32(slot.index))
            }
        }

        // 3. Sample animated SVG icon slots beside loops (`7940c8375`)
        var iconWakeWall: Double? = nil
        if hasIcons {
            var nextWakeScaled: Double? = nil
            var anyLive = false
            var anyChanged = false
            let pageW = Float(textSystem.glyphAtlas.pagePixelSize.x)
            let pageH = Float(textSystem.glyphAtlas.pagePixelSize.y)
            for slot in cyclePaint.iconSlots {
                let mountT = textSystem.iconAnimIsFinite(slot.icon)
                    ? iconMountTime(node: slot.node, icon: slot.icon, fallback: scaledNow)
                    : 0.0
                guard let anim = textSystem.animatedIconQuadInPlace(
                    slot.icon,
                    pixelSize: slot.pixelSize,
                    drawnSize: slot.drawnSize,
                    origin: slot.origin,
                    mirrored: slot.mirrored,
                    at: scaledNow,
                    mountTime: mountT,
                    scopeID: slot.node.rawValue
                ) else {
                    continue
                }
                switch anim.state {
                case .moving:
                    anyLive = true
                    let w = scaledNow + 1.0 / 30.0
                    nextWakeScaled = nextWakeScaled.map { min($0, w) } ?? w
                case .waitingUntil(let wakeAt):
                    anyLive = true
                    nextWakeScaled = nextWakeScaled.map { min($0, wakeAt) } ?? wakeAt
                case .finished:
                    break
                }
                var normUV = anim.entry.uv
                if !slot.aligned {
                    let pxF = Float(max(1, anim.entry.pixelSize.x))
                    let pyF = Float(max(1, anim.entry.pixelSize.y))
                    let du = (normUV.z - normUV.x) / pxF
                    let dv = (normUV.w - normUV.y) / pyF
                    normUV += SIMD4(-du, -dv, du, dv)
                }
                let u0 = normUV.x * pageW
                let v0 = normUV.y * pageH
                let uw = max(1.0, (normUV.z - normUV.x) * pageW)
                let vh = max(1.0, (normUV.w - normUV.y) * pageH)
                let scaled = !slot.aligned || abs(uw - slot.rect.z) > 0.5 || abs(vh - slot.rect.w) > 0.5
                let nextUV = SIMD4<Float>(u0, v0, scaled ? uw : 0, scaled ? vh : 0)
                let nextPage = Float(anim.entry.page)
                if anim.changed || frame.instances[slot.index].uv != nextUV || frame.instances[slot.index].params.z != nextPage {
                    frame.instances[slot.index].uv = nextUV
                    frame.instances[slot.index].params.z = nextPage
                    anyChanged = true
                    patched.append(UInt32(slot.index))
                }
            }
            animatedIconsShown = anyLive
            if let wakeAt = nextWakeScaled {
                iconWakeWall = targetNow + max(0.0, wakeAt - scaledNow) / Double(cxSettings.viewTimeScale)
            }
            if anyChanged {
                let glyphAtlas = textSystem.glyphAtlas.framePages()
                frame.glyphs = glyphAtlas.bases[0]
                frame.glyphPages = glyphAtlas.bases.count > 1 ? glyphAtlas.bases : []
                frame.glyphGeneration = glyphAtlas.generation
                frame.glyphPageRevisions = glyphAtlas.revisions
                frame.rawGlyphPageRevisions = glyphAtlas.rawRevisions
                frame.glyphPagePatches = glyphAtlas.patches
                frame.rawGlyphPagePatches = glyphAtlas.rawPatches
            }
        }

        // Rearm earliest loop wake across cycle interval and animated icons
        let cycleWakeWall = cyclePaint.interval.map { targetNow + $0 }
        activePaintedLoopWake = [cycleWakeWall, iconWakeWall].compactMap { $0 }.min()

        patched.sort()
        var unique: [UInt32] = []
        unique.reserveCapacity(patched.count)
        for idx in patched where unique.last != idx {
            unique.append(idx)
        }
        return .success(unique)
    }

    private func loopRefusalReason() -> String {
        if let missed = cyclePaint.missed { return missed }
        for (nid, _) in loopRuntime.tracks {
            if cyclePaint.slots.contains(where: { $0.node == nid })
                || cyclePaint.rotations.contains(where: { $0.node == nid })
                || cyclePaint.slides.contains(where: { $0.windowNode == nid || $0.counterNode == nid }) {
                continue
            }
            guard let i = nodeIndexById[nid], i < flatNodes.count else { continue }
            let n = flatNodes[i]
            switch n.el.loopingSpec?.kind {
            case .opacityCycle:
                if !n.el.isA11yHidden { return "a cycle screen readers see" }
                if !n.el.children.isEmpty { return "a cycle with children" }
                if n.el.hasAuthoredHandlers || n.el.focusable || n.el.isHit { return "a cycle that takes input" }
                return "a cycle paint didn't record"
            case .rotation, .rotationPaced:
                if !n.el.children.isEmpty { return "a rotation with children" }
                if n.el.hasAuthoredHandlers || n.el.focusable || n.el.isHit { return "a rotation that takes input" }
                if n.el.iconPayload == nil { return "a rotation without an icon" }
                return "a rotation in a layer"
            default:
                return "a loop that isn't a cycle, a rotation or a window"
            }
        }
        return "a loop it can't draw"
    }

    func paintCycleTick(frame: inout RenderFrame, serial: UInt64, commit: Int, at now: Double) -> Bool {
        let clear = clearColor.simd4(srgb: srgbBlend)
        guard frame.srgbBlend == srgbBlend,
              frame.clearColor == SIMD4(clear.x * clear.w, clear.y * clear.w, clear.z * clear.w, clear.w),
              let due = activePaintedLoopWake, due - now <= CyclePaint.displayTolerance, now.isFinite,
              !hasOtherPaintDeadline else {
            return false
        }
        let dt = max(0.0, now - currentTime)
        if case .success = loopStep(frame: &frame, dt: dt, serial: serial, commit: commit) {
            return true
        }
        return false
    }
}

/// Runtime hooks bridging `El.childExit`, `El.rideTrailing`, and `LoopClock` / `El.loopOpacity` /
/// `El.loopRotation` / `El.loopSlide` / `El.cycle` / `Stagger.cascade` into `Runtime`
/// (`Sources/Rune/El/ChildExit.swift`, `RideTrailing.swift`, `MotionLoopExtensions.swift`,
/// `Sources/Rune/Runtime/LoopClock.swift`).
internal extension Runtime {
    /// Called by both painters for the loop's visible home geometry, including a slide
    /// whose current pose has moved outside the clip.
    func schedulePaintedLoop(_ track: LoopTrack, id: NodeId) {
        let nodeTime = scene.store.nodeTime(id)
        let scale = Double(scene.store.nodeTimeScale(id)) * Double(cxSettings.viewTimeScale)
        func wake(after delay: Double) {
            let due = currentTime + delay
            activePaintedLoopWake = min(activePaintedLoopWake ?? due, due)
        }
        if track.isActive(at: nodeTime) {
            if let interval = track.frameInterval() {
                wake(after: interval)
            } else if scale > 0 {
                activePaintedLoopsAnimating = true
            }
        }
        if scale > 0, let start = track.pendingStart(at: nodeTime) {
            wake(after: max(0, start - nodeTime) / scale)
        }
    }

    /// Captures exiting direct-child `ChildExit` overrides before `flatNodes` is replaced by a commit.
    func collectChildExitOverrides(
        prevNodes: [FlatNode],
        newPass: MeasurePassResult,
        cut: Bool
    ) -> [(childId: NodeId, parentEl: El<State>)] {
        guard !cut else { return [] }
        var out: [(childId: NodeId, parentEl: El<State>)] = []
        for prevNode in prevNodes {
            guard newPass.indexById[prevNode.nodeId] == nil else { continue }
            guard let prevParentIdx = prevNode.parentIndex, prevParentIdx < prevNodes.count else { continue }
            let parentId = prevNodes[prevParentIdx].nodeId
            guard let liveParent = newPass.node(parentId),
                  !liveParent.el.hasInstantChanges,
                  liveParent.el.childExitTransition != nil else {
                continue
            }
            out.append((prevNode.nodeId, liveParent.el))
        }
        return out
    }

    /// Applies queued `ChildExit` transition overrides right before `scene.commit` removes omitted nodes.
    func applyChildExitHooks(
        _ overrides: [(childId: NodeId, parentEl: El<State>)],
        matchedStarts: [NodeId: MatchedFlightStart],
        to scene: inout Scene
    ) {
        guard !overrides.isEmpty else { return }
        let matchedRemoved = Set(matchedStarts.values.compactMap(\.fromId))
        for (childId, parentEl) in overrides where !matchedRemoved.contains(childId) {
            ChildExitHook.apply(parentEl: parentEl, childId: childId, to: &scene)
        }
    }

    /// Syncs `el.looping` specs after `scene.commit` using `LoopClock`'s per-node animation lead time.
    /// `cut` (`settleAll`) only finishes finite sequences; periodic loops preserve phase across commits and settles.
    func syncMotionLoops(specs: [(id: NodeId, spec: LoopSpec)], times: [NodeId: UInt32] = [:], at _: Double, cut: Bool) {
        loopRuntime.sync(
            specs: specs,
            times: times,
            startFor: { elSliceRenderState.loopCatchUp.loopStart(id: $0, scene: scene) },
            sceneContains: { scene.contains($0) },
            reducedMotion: reducedMotion,
            cut: cut
        )
    }

    /// Catches running periodic loop tracks up to wall-clock time when animation frames stall or sleep (`loop_clock.rs`).
    func syncMotionLoopClock(to appNow: Double, animNow: Double) {
        elSliceRenderState.loopCatchUp.catchLoopsUp(
            hostNow: appNow,
            animNow: animNow,
            timeScale: cxSettings.viewTimeScale,
            scene: scene,
            tracks: &loopRuntime.tracks
        )
    }

    /// Samples a node's active loop track (periodic/sequence tracks use `at`; `Cycle` uses unscaled
    /// wall-clock `wallNow` so it retains its cadence even when animation time is paused).
    func sampleLoopPresentation(id: NodeId, nodeSize: Vec2, at now: Double, wallNow: Double) -> LoopSampleResult? {
        loopRuntime.sample(id: id, nodeSize: nodeSize, at: now, wall: wallNow, reducedMotion: reducedMotion)
    }

    func sampleLoopPresentation(id: NodeId, nodeSize: Vec2, wallNow: Double) -> LoopSampleResult? {
        guard !loopRuntime.tracks.isEmpty else { return nil }
        return loopRuntime.sample(
            id: id,
            nodeSize: nodeSize,
            at: scene.store.nodeTime(id),
            wall: wallNow,
            reducedMotion: reducedMotion
        )
    }

    /// True when any non-sleeping loop needs frame advances (`isAnimating`).
    func hasActiveMotionLoops(at appNow: Double) -> Bool {
        _ = appNow
        if reducedMotion || !liveVisible {
            return false
        }
        return activePaintedLoopsAnimating
    }

    /// Earliest wall-clock deadline needed by any active painted `Cycle` frame interval OR delayed `LoopTrack`.
    func nextLoopWakeDeadline(after now: Double) -> Double? {
        if reducedMotion || !liveVisible {
            return nil
        }
        guard let wake = activePaintedLoopWake, wake > now else { return nil }
        return wake
    }
}
