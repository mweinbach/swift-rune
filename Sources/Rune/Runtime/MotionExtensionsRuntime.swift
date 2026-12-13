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

    /// A display tick just before the wake may service it. Never consume
    /// a full intervening hardware tick or advance the same sample twice.
    static func due(_ deadline: Double?, since previous: Double, at wall: Double) -> Bool {
        guard let deadline else { return false }
        let slack = min(0.005, max(0, deadline - previous) * 0.25)
        return deadline - wall <= slack
    }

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
        var patch: CyclePatch?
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
        let inline: InlineIconPlayback?
        let pixelSize: Int
        let drawnSize: Float?
        let origin: SIMD2<Float>
        let mirrored: Bool
        let aligned: Bool
        let rect: SIMD4<Float>
    }

    struct SlideSlot {
        let windowNode: NodeId
        let counterNode: NodeId?
        var instances: Range<Int>
        let patch: SlidePatch
    }

    private(set) var serial: UInt64 = 0
    private(set) var generation: Int = 0
    private(set) var slots: [Slot] = []
    private(set) var rotations: [RotationSlot] = []
    private(set) var iconSlots: [IconSlot] = []
    private(set) var slides: [SlideSlot] = []
    var caretPulse: CaretPulseSlot?
    private(set) var openSlideIndex: Int? = nil
    private(set) var mixed: Bool = false
    private(set) var retainedConflict: Bool = false
    private(set) var missed: String? = nil
    private(set) var interval: Double?

    mutating func bumpPaint() { serial &+= 1 }

    mutating func begin(generation: Int = 0) {
        serial &+= 1
        self.generation = generation
        slots.removeAll(keepingCapacity: true)
        rotations.removeAll(keepingCapacity: true)
        iconSlots.removeAll(keepingCapacity: true)
        slides.removeAll(keepingCapacity: true)
        caretPulse = nil
        openSlideIndex = nil
        mixed = false
        retainedConflict = false
        missed = nil
        interval = nil
    }

    mutating func recordInterval(_ value: Double) {
        interval = min(interval ?? value, value)
    }

    mutating func shiftForDotInsertion(at index: Int, count: Int) {
        _ = caretPulse?.remap { $0 >= index ? $0 + count : $0 }
        for i in slots.indices where slots[i].index >= index { slots[i].index += count }
        for i in rotations.indices where rotations[i].index >= index { rotations[i].index += count }
        for i in iconSlots.indices where iconSlots[i].index >= index { iconSlots[i].index += count }
        for i in slides.indices {
            let range = slides[i].instances
            let lo = range.lowerBound >= index ? range.lowerBound + count : range.lowerBound
            let hi = range.upperBound > index ? range.upperBound + count : range.upperBound
            slides[i].instances = lo..<max(lo, hi)
        }
    }

    mutating func applyRetainedExtraction(_ extraction: RetainedExtraction, shifts: CompositeShifts) {
        func moved(_ i: Int) -> Int? {
            extraction.position(i).map { Int(clamping: shifts.offsetFor(UInt32(clamping: $0))) }
        }
        if caretPulse?.remap(moved) == false {
            caretPulse = nil
            markRetainedConflict()
            return
        }
        for i in slots.indices {
            guard let j = moved(slots[i].index) else { markRetainedConflict(); return }
            if let span = slots[i].patch?.length, span > 1,
               moved(slots[i].index + span - 1) != j + span - 1 {
                markRetainedConflict()
                return
            }
            slots[i].index = j
        }
        for i in rotations.indices {
            guard let j = moved(rotations[i].index) else { markRetainedConflict(); return }
            rotations[i].index = j
        }
        for i in iconSlots.indices {
            guard let j = moved(iconSlots[i].index) else { markRetainedConflict(); return }
            iconSlots[i].index = j
        }
        for i in slides.indices {
            let range = slides[i].instances
            guard let lo = moved(range.lowerBound), let hi = moved(range.upperBound), hi - lo == range.count
            else { markRetainedConflict(); return }
            slides[i].instances = lo..<hi
        }
    }

    mutating func markRetainedConflict() {
        retainedConflict = true
        mixed = true
    }

    mutating func recomposited(shifted: Bool) {
        serial &+= 1
        if shifted { markRetainedConflict() }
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
        interval: Double?,
        patch: CyclePatch? = nil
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
            curve: curve,
            patch: patch
        ))
        // Display-rate cycles still need a patch slot. Only stepped
        // cycles request a timer deadline from the host.
        if let interval { recordInterval(interval) }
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
        inline: InlineIconPlayback? = nil,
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
            inline: inline,
            pixelSize: pixelSize,
            drawnSize: drawnSize,
            origin: origin,
            mirrored: mirrored,
            aligned: aligned,
            rect: rect
        ))
    }

    var openSlide: SlidePatch? { openSlideIndex.map { slides[$0].patch } }

    var recordedLoopCount: Int {
        slides.reduce(slots.count + rotations.count) { $0 + ($1.counterNode == nil ? 1 : 2) }
    }

    mutating func recordSlide(windowNode: NodeId, counterNode: NodeId?, start: Int, patch: SlidePatch) {
        openSlideIndex = slides.count
        slides.append(SlideSlot(windowNode: windowNode, counterNode: counterNode, instances: start..<start, patch: patch))
    }

    mutating func closeOpenSlide(endIndex: Int) {
        if let idx = openSlideIndex, slides.indices.contains(idx) {
            slides[idx].instances = slides[idx].instances.lowerBound..<endIndex
            openSlideIndex = nil
        }
    }

    /// A retained geometry edit could move two disjoint draws on top of
    /// one another. Keep their enclosing layer stable for the whole run.
    func movesLayerContents(after start: Int) -> Bool {
        rotations.contains { $0.index > start } || iconSlots.contains { $0.index > start }
            || slides.indices.contains { i in
                let range = slides[i].instances
                return range.lowerBound > start || (i != openSlideIndex && range.upperBound > start)
            }
    }

    /// Removing the marker shifts every slot in the tail by one.
    mutating func layerFolded(start: Int, opacity: Float, primitives: Int = 1) {
        for i in slots.indices.reversed() {
            if slots[i].index < start { break }
            if slots[i].index == start {
                if primitives > 1 { slots[i].patch?.disjointFold = true }
                break
            }
            slots[i].index -= 1
            slots[i].scale *= opacity
        }
        if primitives > 1 {
            _ = caretPulse?.remap { $0 > start ? $0 - 1 : $0 }
        } else {
            if let i = rotations.indices.last, rotations[i].index == start + 1 {
                rotations[i].index = start
            }
            if let i = iconSlots.indices.last, iconSlots[i].index == start + 1 {
                iconSlots[i].index = start
            }
            if caretPulse?.fold(start: start, opacity: opacity) == false { caretPulse = nil }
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
        if let node = caretPulse?.node, treeIndex.indices.contains(node) {
            caretPulse?.node = treeIndex[node]
        }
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
            shapes.isEmpty && _cold?.shapeBuilder == nil && dotCycleSpec == nil && iconPayload == nil && pixelsPayload == nil && surfacePayload == nil &&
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
        for slot in cyclePaint.slots {
            for i in 0..<(slot.patch?.updates ?? 1) { out.append(UInt32(slot.index + i)) }
        }
        for r in cyclePaint.rotations { out.append(UInt32(r.index)) }
        for ic in cyclePaint.iconSlots { out.append(UInt32(ic.index)) }
        cyclePaint.caretPulse?.appendIndices(to: &out)
        for slot in dotPaint.slots {
            for index in slot.span { out.append(UInt32(index)) }
        }
        out.sort()
        return (cyclePaint.serial, out)
    }

    /// Loop-only step (`RuntimeCore::loop_step`, commits `45cbf2fb9`, `7940c8375`, `cbe95190f`,
    /// `09ca21f22`, `2162e1b0a`): patches recorded opacity-cycle, rotation-icon, and animated-SVG
    /// icon instances, eligible opacity tracks, live bindings and rigid scrolls in `frame` by advancing
    /// `dt` seconds without running view, layout, or paint.
    /// Returns the ascending deduplicated patched instance indices, or a typed `LoopStepRefusal`.
    public func loopStep(frame: inout RenderFrame, dt: Double, serial: UInt64? = nil, commit: Int? = nil) -> Result<[UInt32], LoopStepRefusal> {
        loopCheck?.begin()
        return stepLoopSlots(frame: &frame, dt: dt, serial: serial, commit: commit, quiet: false)
    }

    /// A normal frame already advanced time, sent input, and sampled tracks.
    /// Share slot validation and instance mutation without doing that work twice.
    func patchQuietLoops(frame: inout RenderFrame, serial: UInt64) -> Result<[UInt32], LoopStepRefusal> {
        stepLoopSlots(frame: &frame, dt: 0, serial: serial, commit: nil, quiet: true)
    }

    private func stepLoopSlots(frame: inout RenderFrame, dt: Double, serial: UInt64?, commit: Int?,
                               quiet: Bool) -> Result<[UInt32], LoopStepRefusal> {
        let dirtyShapes = hasDirtyShapeForMode()
        guard dt.isFinite, dt >= 0 else {
            return .failure(LoopStepRefusal("late"))
        }
        if hasCappedReveal { return .failure(LoopStepRefusal("a reveal")) }
        if hasBusyRetainedLayers || cyclePaint.retainedConflict { return .failure(LoopStepRefusal("retained present")) }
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
        // Held tracks have no slots. Under reduced motion a step must
        // have a running loop and must not advance an animated icon.
        let running = cyclePaint.recordedLoopCount > 0 || dotPaint.waking > 0
        guard liveVisible, cxSettings.viewTimeScale > 0, !isTracing, traceChannels == nil,
              !RasterCheck.enabled else {
            return .failure(LoopStepRefusal("not live"))
        }
        let scaledNow = quiet ? lastScaledAnimNow : cxSettings.scaledTime(at: targetNow)
        guard targetNow.isFinite, scaledNow.isFinite else { return .failure(LoopStepRefusal("late")) }
        let scrollSteps: [ScrollStep]
        let opacityPlan: OpacityPlan
        if quiet {
            scrollSteps = []
            opacityPlan = OpacityPlan()
        } else { do {
            scrollSteps = try planScrollSteps(in: frame, wall: targetNow, at: scaledNow)
            opacityPlan = try planOpacitySteps(in: frame, wall: targetNow, scaled: scaledNow)
        } catch { return .failure(error) } }
        var allowed = AnimSource.loop | AnimSource.iconAnim
        if cyclePaint.caretPulse != nil { allowed |= AnimSource.caretPulse }
        if !scrollSteps.isEmpty { allowed |= AnimSource.scroll }
        if opacityPlan.scene { allowed |= AnimSource.tracks }
        if opacityPlan.live { allowed |= AnimSource.live }
        let nonLoopSources = animSources & ~allowed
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
                (AnimSource.caretPulse, "motion: a pulsing caret"),
            ]
            let why: String = otherReasons.first(where: { (nonLoopSources & $0.0) != 0 }).map { $0.1 } ?? "motion: unknown"
            return .failure(LoopStepRefusal(why))
        }
        let nonLoopResting = !(isAnimating && animSources == 0)
            && !isStale && !hasPendingHiddenWork && !hasPendingActions
            && !hasPendingAfterPresented && !hasAfterPresentedAnswers
            && !hasPendingFrameCaptures && !hasPendingSubtreeCaptures && !hasCaptureAnswers
            && !hasPendingGpuResourceReads && windowEffects.pendingOpacity == nil
            && !forceInitialSettle
            && pendingWindowFrame == nil
            && hoverDelays.isEmpty
            && !isTooltipWaiting
            && fieldSpelling.watch?.wakeAt == nil
            && kitHooks.pressRepeat.nextWakeDeadline(after: currentTime) == nil
            && !filesHeld
            && !hasPendingInput
            && (!livePending || (opacityPlan.tween && !liveLane.waker.isVisiblePending))
            && !hasPullVideoSurface
            && !(pollWakeDeadline().map { $0 <= currentTime } ?? false)
            && !hasOtherPaintDeadline
        if !quiet && !nonLoopResting {
            return .failure(LoopStepRefusal("other motion or a commit"))
        }
        if !quiet, let pollDue = pollWakeDeadline(), pollDue <= targetNow {
            return .failure(LoopStepRefusal("timer due"))
        }
        if !quiet, timerWake.isAsked || polledChange || virtualFill.resuming(at: targetNow)
            || windowedItems.fill.resuming(at: targetNow) {
            return .failure(LoopStepRefusal("a list filling"))
        }
        if !quiet, let otherWake = nextWakeDeadline(after: currentTime, includePaint: true, includeLoops: false),
           otherWake <= targetNow {
            return .failure(LoopStepRefusal("other motion or a commit"))
        }

        let hasRotations = !cyclePaint.rotations.isEmpty
        let hasIcons = !cyclePaint.iconSlots.isEmpty
        let hasLoops = visibleLoopCount != 0
        guard dotPaint.waking == dotPaint.slots.count else {
            return .failure(LoopStepRefusal("a dot cycle paint didn't record"))
        }
        guard hasLoops || hasIcons || cyclePaint.caretPulse != nil || !dotPaint.slots.isEmpty ||
              !opacityPlan.updates.isEmpty || !scrollSteps.isEmpty else {
            return .failure(LoopStepRefusal("no loop"))
        }

        let recordedLoopCount = cyclePaint.recordedLoopCount
        if recordedLoopCount != visibleLoopCount {
            return .failure(LoopStepRefusal(loopRefusalReason()))
        }
        if reducedMotion && (!running || hasIcons) {
            return .failure(LoopStepRefusal("not live"))
        }

        if loopCheck != nil {
            // Headless capture asks directly, bypassing the host's due and
            // large-gap checks. Keep the explicit Swift stepping API intact.
            let maxGap = FrameClock.maxGap + (isAnimating ? 0 : cyclePaint.interval ?? 0)
            if (isAnimating || !hasIcons) && dt > maxGap {
                return .failure(LoopStepRefusal("late"))
            }
            if !isAnimating && !CyclePaint.due(activePaintedLoopWake, since: currentTime, at: targetNow) {
                return .failure(LoopStepRefusal("no loop due"))
            }
        }

        // Verify recorded slots still match `frame.instances` (`slots_hold`).
        for slot in dotPaint.slots where !slot.holds(frame.instances) {
            return .failure(LoopStepRefusal("a slot moved"))
        }
        for slot in cyclePaint.slots {
            if let patch = slot.patch {
                if let reason = patch.reason { return .failure(LoopStepRefusal(reason)) }
                guard patch.holds(frame.instances, at: slot.index),
                      patch.reports.allSatisfy({ reportedPath(at: $0.element) == $0.path }) else {
                    return .failure(LoopStepRefusal("a slot moved"))
                }
                continue
            }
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
            let controls = iconAnimControls(nodeId: slot.node, inline: slot.inline)
            guard textSystem.iconAnimSlotsReady(
                slot.icon,
                pixelSize: slot.pixelSize,
                drawnSize: slot.drawnSize,
                mirrored: slot.mirrored,
                strokeScale: slot.inline == nil ? mountedNode(slot.node)?.el.iconStrokeScaleValue ?? 1 : 1,
                rate: controls?.rate ?? .iconDefault,
                playback: controls?.playback ?? .auto,
                scopeID: slot.inline?.scope(slot.node) ?? slot.node.rawValue
            ) else {
                return .failure(LoopStepRefusal("an animated icon needs an atlas slot"))
            }
        }

        if let rewind = rewindRecorder {
            guard rewind.canRecordUnchanged(writerID: runtimeId, viewport: viewport) else {
                return .failure(LoopStepRefusal("rewind: needs sync"))
            }
            guard !rewindHasInexactSlide else { return .failure(LoopStepRefusal("rewind: slide")) }
            if !rewind.isPaused && rewindHasInexactCycle {
                return .failure(LoopStepRefusal("rewind: keyed cycle"))
            }
        }
        let scaledDelta = scaledNow - lastScaledAnimNow
        let slideSteps: [SlideStep]
        let pulseFill: SIMD4<Float>?
        do {
            slideSteps = try planSlideSteps(in: frame, delta: scaledDelta)
            pulseFill = try planCaretPulse(in: frame, wall: targetNow)
        } catch { return .failure(error) }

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

        guard holdsSplicedShapes(frame) else {
            return .failure(LoopStepRefusal("versioned shape changed"))
        }
        let shapePatches: [PreparedShapePatch]
        do {
            shapePatches = dirtyShapes ? try planLoopShapeSplices(in: frame) : []
        } catch { return .failure(error) }

        if let loopCheck {
            // Patch a value copy before changing any runtime state. The
            // ordinary paint will use the same two clocks and compare once.
            var prediction = frame
            var ignored: [UInt32] = []
            applyOpacitySteps(opacityPlan, at: scaledNow, frame: &prediction, patched: &ignored, predicting: true)
            applyScrollSteps(scrollSteps, frame: &prediction, patched: &ignored, predicting: true)
            applySlideSteps(slideSteps, frame: &prediction, patched: &ignored, predicting: true)
            applyLoopSamples(wall: targetNow, scaled: scaledNow, turns: sampledTurns,
                             frame: &prediction, patched: &ignored, predicting: true)
            if let pulseFill { cyclePaint.caretPulse?.apply(pulseFill, to: &prediction.instances) }
            applyLoopShapeSplices(shapePatches, frame: &prediction, patched: &ignored, predicting: true)
            loopCheck.prediction = .init(wall: targetNow, animation: scaledNow, instances: prediction.instances)
            return .failure(LoopStepRefusal("checked against an ordinary frame"))
        }

        // Drop our old value copy before the first mutation so the common
        // in-place path keeps its instance buffer across animation ticks.
        if let state = versionedShapeState, state.cycleSerial == cyclePaint.serial {
            state.output = nil
        }
        if !quiet {
            if idlePaint.cycleSerial != nil { idlePaint.invalidate() }
            currentTime = targetNow
            lastScaledAnimNow = scaledNow
            scene.setTime(scaledNow)
        }
        var stream = frame.instanceStream
        stream?.proof = nil
        frame.instanceStream = nil
        uploadPrefixTracker.invalidate()
        var patched: [UInt32] = []
        patched.reserveCapacity(cyclePaint.slots.count + cyclePaint.rotations.count + cyclePaint.iconSlots.count)

        // Translations and opacity tracks share one scene sample.
        if !scrollSteps.isEmpty { advanceScrollSteps(scrollSteps, at: scaledNow) }
        if !quiet { advanceSlideSteps(slideSteps) }
        if !quiet, opacityPlan.scene || !scrollSteps.isEmpty || !slideSteps.isEmpty {
            lastFrameOutput?.changed = []
            lastFrameOutput = scene.frameForRendering(at: scaledNow)
        }
        applyOpacitySteps(opacityPlan, at: scaledNow, frame: &frame, patched: &patched)
        applyScrollSteps(scrollSteps, frame: &frame, patched: &patched)
        applySlideSteps(slideSteps, frame: &frame, patched: &patched)

        applyLoopSamples(wall: targetNow, scaled: scaledNow, turns: sampledTurns,
                         frame: &frame, patched: &patched, predicting: false)

        if let pulseFill { applyCaretPulse(pulseFill, wall: targetNow, frame: &frame, patched: &patched) }
        applyLoopShapeSplices(shapePatches, frame: &frame, patched: &patched)
        if quiet && !shapePatches.isEmpty {
            // Keep the slot identities but retire geometry cached for the
            // preceding paint. A shape can enter an existing dirty region.
            let previous = cyclePaint.serial
            cyclePaint.bumpPaint()
            if paintCommands?.serial == previous { paintCommands?.serial = cyclePaint.serial }
            versionedShapeState?.cycleSerial = cyclePaint.serial
        }
        patched.sort()
        var unique: [UInt32] = []
        unique.reserveCapacity(patched.count)
        for idx in patched where unique.last != idx {
            unique.append(idx)
        }
        if unique.first == 0 {
            frame.clearColor = nativeClear(frame.instances.first, width: frame.width, height: frame.height,
                                           publishing: true)
        }
        if !quiet && rewindRecorder != nil { recordRewindSlots(opacityPlan, at: targetNow) }
        uploadPrefixTracker.finishPatch(&frame, base: stream, indices: unique, strict: paintKeepStrict)
        if let bridge = presentBridge, bridge.hasBaseStream {
            guard bridge.syncBaseInstancesFromComposited(frame.instances, patched: unique) else {
                return .failure(LoopStepRefusal("retained draw changed"))
            }
            retainedFrame = frame
        }
        if let state = versionedShapeState, state.cycleSerial == cyclePaint.serial {
            state.output = frame
            state.clear = clearColor
        }
        return .success(unique)
    }

    /// Patch the same command fields for real and checked steps. A forecast
    /// can fill the alternate glyph tile like ordinary paint, but leaves
    /// inspection data, playback clocks and wake deadlines untouched.
    private func applyLoopSamples(wall targetNow: Double, scaled scaledNow: Double, turns sampledTurns: [Float],
                                  frame: inout RenderFrame, patched: inout [UInt32], predicting: Bool) {
        // 1. Sample opacity-cycle slots
        if !dotPaint.slots.isEmpty {
            for i in dotPaint.slots.indices {
                var slot = dotPaint.slots[i]
                guard !slot.matchesSample(at: targetNow, reducedMotion: reducedMotion) else { continue }
                slot.apply(at: targetNow, reducedMotion: reducedMotion, instances: &frame.instances)
                if !predicting { dotPaint.slots[i] = slot }
                for index in slot.span { patched.append(UInt32(index)) }
            }
        }
        if !cyclePaint.slots.isEmpty {
            for slot in cyclePaint.slots {
                let v = slot.curve.sample(at: targetNow)
                if let patch = slot.patch {
                    patch.apply(v, at: slot.index, in: &frame.instances)
                    if !predicting {
                        applyCycleReports(patch, at: v)
                        for i in 0..<patch.updates { patched.append(UInt32(slot.index + i)) }
                    }
                    continue
                }
                let a = slot.ink.w * v * slot.scale
                frame.instances[slot.index].fill = SIMD4(slot.ink.x * a, slot.ink.y * a, slot.ink.z * a, a)
                frame.instances[slot.index].params.w = v * slot.scale
                if predicting { continue }
                updateReportedOpacity(v * slot.opacityScale, at: slot.element)
                hitGeometryByPath[slot.path]?.opacity = v * slot.opacityScale
                kitHooks.unseenPresence.updateCycleOpacity(slot.node, opacity: v * slot.opacityScale)
                patched.append(UInt32(slot.index))
            }
            if !predicting { invalidateNativeMotionElements() }
        }

        // 2. Sample rotation icon slots (`45cbf2fb9`)
        if !cyclePaint.rotations.isEmpty {
            for (slot, turn) in zip(cyclePaint.rotations, sampledTurns) {
                frame.instances[slot.index].params.x = turn
                patched.append(UInt32(slot.index))
            }
        }

        // 3. Sample animated SVG icon slots beside loops (`7940c8375`)
        var iconWakeWall: Double? = nil
        if !cyclePaint.iconSlots.isEmpty {
            var nextWakeScaled: Double? = nil
            var anyLive = false
            var anyMoving = false
            var anyChanged = false
            let pageW = Float(textSystem.glyphAtlas.pagePixelSize.x)
            let pageH = Float(textSystem.glyphAtlas.pagePixelSize.y)
            for slot in cyclePaint.iconSlots {
                let controls = iconAnimControls(nodeId: slot.node, inline: slot.inline)
                let mountT: Double
                let playback: IconPlaybackInput
                if let controls {
                    guard let clip = textSystem.iconAnimClipInfo(slot.icon) else { continue }
                    (mountT, playback) = iconPlaybackSample(
                        IconPlaybackClockKey(node: slot.node, icon: slot.icon, inline: slot.inline), playback: controls.playback,
                        duration: clip.duration, indefinite: clip.isIndefinite, at: scaledNow, advance: !predicting)
                } else {
                    mountT = textSystem.iconAnimIsFinite(slot.icon)
                        ? iconMountTime(node: slot.node, icon: slot.icon, fallback: scaledNow)
                        : 0.0
                    playback = .auto
                }
                guard let anim = textSystem.animatedIconQuadInPlace(
                    slot.icon,
                    pixelSize: slot.pixelSize,
                    drawnSize: slot.drawnSize,
                    origin: slot.origin,
                    mirrored: slot.mirrored,
                    strokeScale: slot.inline == nil ? mountedNode(slot.node)?.el.iconStrokeScaleValue ?? 1 : 1,
                    rate: controls?.rate ?? .iconDefault,
                    at: scaledNow,
                    mountTime: mountT,
                    playback: playback,
                    scopeID: slot.inline?.scope(slot.node) ?? slot.node.rawValue
                ) else {
                    continue
                }
                switch anim.state {
                case .moving:
                    anyLive = true
                    anyMoving = true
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
            if predicting { return }
            animatedIconsShown = anyLive
            animatedIconsActive = anyMoving && cxSettings.viewTimeScale > 0
            iconAnimWake = nextWakeScaled
            animSources &= ~AnimSource.iconAnim
            if animatedIconsActive { animSources |= AnimSource.iconAnim }
            isAnimating = animSources != 0
            if let wakeAt = nextWakeScaled {
                iconWakeWall = targetNow + max(0.0, wakeAt - scaledNow) / Double(cxSettings.viewTimeScale)
            }
            if anyChanged {
                let glyphAtlas = textSystem.glyphAtlas.framePages()
                frame.glyphs = glyphAtlas.bases[0]
                frame.glyphPages = glyphAtlas.bases.count > 1 ? glyphAtlas.bases : []
                frame.glyphGeneration = glyphAtlas.generation
                frame.publishGlyphReceipts(glyphAtlas, atlas: textSystem.glyphAtlas)
            }
        }

        guard !predicting else { return }
        // Rearm earliest loop wake across cycle interval and animated icons
        let cycleWakeWall = cyclePaint.interval.map { targetNow + $0 }
        activePaintedLoopWake = [cycleWakeWall, iconWakeWall].compactMap { $0 }.min()
    }

    internal var rewindCanRecordUnchanged: Bool {
        guard let rewind = rewindRecorder else { return true }
        return rewind.canRecordUnchanged(writerID: runtimeId, viewport: viewport)
            && !rewindHasInexactSlide && (rewind.isPaused || !rewindHasInexactCycle)
    }

    private var visibleLoopCount: Int {
        if let commands = paintCommands, commands.serial == cyclePaint.serial {
            return commands.visibleLoops.count
        }
        if !reducedMotion { return loopRuntime.tracks.count }
        return loopRuntime.tracks.reduce(into: 0) { count, item in
            if !item.value.heldStill(at: scene.store.nodeTime(item.key), reducedMotion: true) { count += 1 }
        }
    }

    private func loopRefusalReason() -> String {
        if let missed = cyclePaint.missed { return missed }
        for (nid, track) in loopRuntime.tracks {
            if track.heldStill(at: scene.store.nodeTime(nid), reducedMotion: reducedMotion) { continue }
            if let commands = paintCommands, commands.serial == cyclePaint.serial,
               !commands.visibleLoops.contains(nid) { continue }
            if cyclePaint.slots.contains(where: { $0.node == nid })
                || cyclePaint.rotations.contains(where: { $0.node == nid })
                || cyclePaint.slides.contains(where: { $0.windowNode == nid || $0.counterNode == nid }) {
                continue
            }
            guard let i = nodeIndexById[nid], i < flatNodes.count else { continue }
            let n = flatNodes[i]
            switch n.el.loopingSpec?.kind {
            case .opacityCycle:
                if n.el.blur != 0 || n.el.rotate != 0 || n.el.hasLayerAffine ||
                    n.el.runtimeExtra(RenderExtrasKey.cacheEnabled) as? Bool == true {
                    return "a cycle in a layer"
                }
                if !n.el.isA11yHidden { return "a cycle screen readers see" }
                if n.el.elLayerOpacity != 1 || n.el.elPaintAlpha != 1 { return "a cycle that fades itself" }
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

    /// Hosts retain only frames whose scheduled work might be serviced in
    /// place. Each tick rechecks the current input, clocks, and all slots.
    func canKeepCycleFrame(_ frame: borrowing RenderFrame) -> Bool {
        let hasMotion = activePaintedLoopWake != nil || (isAnimating &&
            (activePaintedLoopsAnimating || animatedIconsActive || cyclePaint.caretPulse != nil || paintCommands?.opacity.isEmpty == false || paintCommands?.scrolls.isEmpty == false))
        guard hasMotion, !hasOtherPaintDeadline, !cyclePaint.mixed, !textSystem.glyphAtlas.missedThisFrame,
              !isTracing, rewindCanRecordUnchanged, hostDotCycles.isEmpty,
              !hasBusyRetainedLayers, !cyclePaint.retainedConflict,
              cyclePaint.recordedLoopCount == visibleLoopCount,
              !cyclePaint.slots.contains(where: { $0.patch?.reason != nil }),
              frame.elidedLayers.isEmpty, !frame.surfaces.contains(where: { $0.surface.videoAttachment != nil }),
              frame.materials.isEmpty,
              frame.elementShaders.isEmpty, frame.filters.isEmpty,
              frame.instanceStream != nil else { return false }
        return true
    }

    func paintCycleTick(frame: inout RenderFrame, serial: UInt64, commit: Int, at now: Double) -> Bool {
        paintCycleTick(frame: &frame, serial: serial, commit: commit, at: now, allowLateWallCycles: false)
    }

    /// During browser suspension, purely decorative opacity cycles can miss
    /// multiple display intervals. Each such sample depends only on absolute
    /// wall time. Never jump a scaled clock, a paused view or mixed motion.
    private var canResumeWallCycles: Bool {
        guard liveVisible, !isAnimating, !reducedMotion, cxSettings.viewTimeScale == 1,
              activePaintedLoopWake != nil, !cyclePaint.slots.isEmpty, dotPaint.slots.isEmpty,
              cyclePaint.slots.count == visibleLoopCount else { return false }
        return cyclePaint.slots.allSatisfy { scene.store.nodeTimeScale($0.node) == 1 }
    }

    func paintCycleTick(frame: inout RenderFrame, serial: UInt64, commit: Int, at now: Double,
                        allowLateWallCycles: Bool) -> Bool {
        let scale = max(pixelScale, 0.5)
        let vp = SIMD2((viewport.x * scale).bitPattern, (viewport.y * scale).bitPattern)
        guard canKeepCycleFrame(frame), let stream = frame.instanceStream,
              stream.paint == paintCount, stream.scaleBits == scale.bitPattern, stream.viewportBits == vp,
              stream.textEmitKey == textSystem.emitKey(), stream.glyphResets == textSystem.glyphAtlas.resets,
              allShownPixelsCurrent, !textSystem.asyncFallbacksReady,
              frame.srgbBlend == srgbBlend,
              frame.clearColor == clearColorFor([Float(frame.width), Float(frame.height)]),
              now.isFinite, now >= currentTime,
              (!isAnimating && !cyclePaint.iconSlots.isEmpty) ||
                  now - currentTime <= FrameClock.maxGap + (isAnimating ? 0 : cyclePaint.interval ?? 0) ||
                  (allowLateWallCycles && canResumeWallCycles),
              CyclePaint.due(activePaintedLoopWake, since: currentTime, at: now) ||
                  (isAnimating && (activePaintedLoopsAnimating || animatedIconsActive || cyclePaint.caretPulse != nil || paintCommands?.opacity.isEmpty == false || paintCommands?.scrolls.isEmpty == false)) else {
            return false
        }
        let dt = max(0.0, now - currentTime)
        switch loopStep(frame: &frame, dt: dt, serial: serial, commit: commit) {
        case .success(let written):
            LiveFrameLog.current?.frame?.looped = written.count
            frameHadCommitted = false
            return true
        case .failure(let refusal):
            LiveFrameLog.current?.frame?.loopWhy = refusal.reason
            return false
        }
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
        if track.held(reducedMotion) {
            if scale > 0 && !track.heldStill(at: nodeTime, reducedMotion: reducedMotion) {
                activePaintedLoopsAnimating = true
            }
            return
        }
        if track.isActive(at: nodeTime) {
            if scale > 0, let remaining = track.dwellRemaining(at: nodeTime) {
                cyclePaint.otherDeadline()
                wake(after: remaining / scale)
            } else if let interval = track.frameInterval() {
                if scale <= 0 {
                    // Only opacity cycles continue on the wall clock.
                    guard case .opacityCycle = track.spec.kind else { return }
                }
                cyclePaint.recordInterval(interval)
                wake(after: interval)
            } else if scale > 0 {
                activePaintedLoopsAnimating = true
            }
        }
        if scale > 0, let start = track.pendingStart(at: nodeTime) {
            cyclePaint.otherDeadline()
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
                  liveParent.el.hasChildExitOverride else {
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
            timeFor: { scene.store.nodeTime($0) },
            // A hidden node is still mounted, so its loop cools and keeps its
            // clock. An exit snapshot can outlive its children in the scene.
            // It must not lend its old phase to a newly mounted subtree.
            sceneContains: { nodeIndexById[$0] != nil && scene.contains($0) },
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
        guard var sample = loopRuntime.sample(
            id: id, nodeSize: nodeSize, at: now, wall: wallNow, reducedMotion: reducedMotion
        ) else { return nil }
        if sample.offset.x != 0, (mountedNode(id) ?? exitingSnapshots[id])?.mirroredInRtl == true {
            sample.offset.x = -sample.offset.x
        }
        return sample
    }

    func sampleLoopPresentation(id: NodeId, nodeSize: Vec2, wallNow: Double) -> LoopSampleResult? {
        guard !loopRuntime.tracks.isEmpty else { return nil }
        return sampleLoopPresentation(id: id, nodeSize: nodeSize, at: scene.store.nodeTime(id), wallNow: wallNow)
    }

    /// True when any non-sleeping loop needs frame advances (`isAnimating`).
    func hasActiveMotionLoops(at appNow: Double) -> Bool {
        _ = appNow
        if !liveVisible {
            return false
        }
        return activePaintedLoopsAnimating
    }

    /// Earliest wall-clock deadline needed by any active painted `Cycle` frame interval OR delayed `LoopTrack`.
    func nextLoopWakeDeadline(after now: Double) -> Double? {
        if !liveVisible {
            return nil
        }
        guard let wake = activePaintedLoopWake, wake > now else { return nil }
        return wake
    }
}
