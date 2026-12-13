import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Rigid scroll patches")
struct ScrollStepTests {
    private let dt = 1.0 / 120
    private func cards(_ scale: Float) -> Runtime<Void> {
        Runtime(state: (), viewport: Vec2(360, 380), pixelScale: scale) { _, _ in
            let list: El<Void> = col().wFull().pt(80).gap(12).shrink(0)
                .child(row().key("layer-card").size(260, 36).px(8).gap(6).opacity(0.6)
                    .bg(Color(r: 0.2, g: 0.3, b: 0.45))
                    .child(el().size(18, 18).bg(.white))
                    .child(col().w(60).clipSoft(0).child(el().size(48, 18).bg(.black))))
                .child(el().key("round-card").size(260, 36).clipRounded(8).bg(.black)
                    .child(el().size(60, 18).bg(.white)))
                .child(el().key("plain-card").size(260, 36).bg(.white).hit())
                .child(el().key("spacer").size(10, 260))
                .child(el().key("off-1").size(260, 40).bg(.black))
                .child(el().key("off-2").size(260, 40).bg(.white))
                .child(el().key("off-3").size(260, 120).bg(.black))
            return col().sizeFull().child(col().key("vp").size(320, 340).scroll().child(list))
        }
    }

    /// Compare against a second runtime using ordinary paint on every tick.
    /// Rejections, including the tick that crosses a clip, must be atomic.
    private func compare<State>(_ fast: Runtime<State>, _ full: Runtime<State>, ticks: Int,
                                minimum: Int, requireFallback: Bool = false, jitter: Bool = false,
                                source: SourceLocation = #_sourceLocation) {
        var frame = fast.renderFrame(at: dt)
        _ = full.renderFrame(at: dt)
        var now = dt, hits = 0, resumed = false
        var refusal: LoopStepRefusal?
        for tick in 0...ticks {
            let delta = jitter ? [dt, dt * 0.875, dt * 1.5, dt * 0.75][tick % 4] : dt
            let old = frame.instances
            let count = fast.paintCount, commits = fast.viewCommitCount
            if tick == ticks {
                // Check the first ordinary frame following a run of patches.
                frame = fast.renderFrame(at: now + delta)
            } else {
                let result = fast.loopStep(frame: &frame, dt: delta)
                #expect(fast.paintCount == count, sourceLocation: source)
                #expect(fast.viewCommitCount == commits, sourceLocation: source)
                switch result {
                case .failure(let reason):
                    if refusal == nil { refusal = reason }
                    if hits > 0 { resumed = true }
                    #expect(fast.currentTime == now, sourceLocation: source)
                    let unchanged = frame.instances == old
                    #expect(unchanged, sourceLocation: source)
                    frame = fast.renderFrame(at: now + delta)
                case .success(let indices):
                    hits += 1
                    #expect(indices == Set(indices).sorted(), sourceLocation: source)
                    for i in old.indices where old[i] != frame.instances[i] {
                        #expect(indices.contains(UInt32(i)), sourceLocation: source)
                    }
                }
            }
            now += delta
            let ordinary = full.renderFrame(at: now)
            let same = frame.instances.count == ordinary.instances.count && frame.instances.withUnsafeBytes { left in
                ordinary.instances.withUnsafeBytes { right in
                    InstanceBytes.same(left, right, 0, ordinary.instances.count)
                }
            }
            if !same {
                Issue.record("Draw commands differ at frame \(tick), scale \(fast.pixelScale)", sourceLocation: source)
                return
            }
            #expect(frame.marks == ordinary.marks, sourceLocation: source)
            let a = fast.elements(), b = full.elements()
            if a != b {
                Issue.record("Element reports differ at frame \(tick), scale \(fast.pixelScale)", sourceLocation: source)
                return
            }
            // A non-looping MotionElement carries a NaN phase.
            func motion(_ runtime: Runtime<State>) -> [MotionElement] {
                runtime.motionElements().map { item in
                    var copy = item
                    if item.loopPhase.isNaN { copy.loopPhase = -1 }
                    return copy
                }
            }
            let sameMotion = motion(fast) == motion(full)
            #expect(sameMotion, sourceLocation: source)
            for item in a {
                let path = item.path
                let lhs = fast.hitGeometryByPath[path], rhs = full.hitGeometryByPath[path]
                let sameHit = lhs?.rect == rhs?.rect && lhs?.clipRect == rhs?.clipRect &&
                    lhs?.outerClip == rhs?.outerClip && lhs?.parentScreenClip == rhs?.parentScreenClip &&
                    lhs?.opacity == rhs?.opacity
                #expect(sameHit, "Hit on \(path), frame \(tick)", sourceLocation: source)
                let sameRects = fast.drawnRectByPath[path] == full.drawnRectByPath[path] &&
                    fast.presentedRectByPath[path] == full.presentedRectByPath[path]
                #expect(sameRects, "Drawn rect on \(path), frame \(tick)", sourceLocation: source)
            }
            #expect(fast.scrollOffsets == full.scrollOffsets, sourceLocation: source)
            for (x, y) in zip(fast.flatNodes, full.flatNodes) {
                let sameLayout = x.clipRect == y.clipRect && x.targetRect == y.targetRect &&
                    x.zoomedTargetRect == y.zoomedTargetRect && x.scrollShift == y.scrollShift &&
                    x.activeClipFades == y.activeClipFades
                #expect(sameLayout, "Layout on \(x.path), frame \(tick)", sourceLocation: source)
            }
        }
        #expect(hits >= minimum, "Scale \(fast.pixelScale), \(String(describing: refusal))", sourceLocation: source)
        if requireFallback { #expect(resumed, sourceLocation: source) }
    }

    @Test func slotStorageKeepsAddressesAndReleasesOnRest() throws {
        let rt = cards(1)
        _ = rt.renderFrame(at: 0)
        rt.update(at: 0) { _, tx in tx.scrollTo("vp", x: 0, y: 180) }
        func identity(_ commands: NativePaintCommands) throws -> SIMD2<UInt> {
            let slot = try #require(commands.scrolls.first)
            #expect(!slot.reports.isEmpty && !slot.commands.isEmpty)
            return SIMD2(slot.reports.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) },
                         slot.commands.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) })
        }
        _ = rt.renderFrame(at: dt)
        let commands = try #require(rt.paintCommands)
        let first = try identity(commands)
        for i in 2...4 {
            _ = rt.renderFrame(at: dt * Double(i))
            let next = try identity(commands)
            #expect(next == first)
            #expect(commands.scrollPool.isEmpty)
        }
        commands.begin(commit: rt.viewCommitCount, serial: commands.serial + 1)
        #expect(commands.scrollPool.count == 1)
        #expect(commands.scrollPool.first?.reports.isEmpty == true)
        #expect(commands.scrollPool.first?.commands.isEmpty == true)
        let parked = commands.retainedBytes
        commands.trimUnused()
        #expect(commands.scrollPool.isEmpty)
        #expect(commands.retainedBytes < parked)
    }

    @Test func layersNestedClipsAndVisibleBoundary() {
        for scale: Float in [1, 1.25, 1.5, 1.75, 2] {
            let fast = cards(scale), full = cards(scale)
            for rt in [fast, full] {
                _ = rt.renderFrame(at: 0)
                rt.update(at: 0) { _, tx in tx.scrollTo("vp", x: 0, y: 180) }
            }
            compare(fast, full, ticks: 60, minimum: 1, requireFallback: true)
        }
    }

    @Test func unrelatedStickyHeaderAndAnchoredOverlayDoNotStopScroll() {
        for lifted in [false, true] {
            for scale: Float in [1, 1.5] {
                func makeRuntime() -> Runtime<Void> {
                    Runtime(state: (), viewport: Vec2(640, 380), pixelScale: scale) { _, _ in
                        let sidebar: El<Void> = col().key("sidebar").size(220, 340).scroll().child(
                            col().wFull().shrink(0)
                                .child(el().key("header").size(200, 28).bg(.white).stickyTop())
                                .child(el().key("button").size(120, 28).bg(.black))
                                .child(el().size(200, 600).bg(.white)))
                        let main: El<Void> = col().key("main").size(320, 340).scroll().child(
                            col().wFull().shrink(0).pt(80).gap(12)
                                .child(el().key("first").size(260, 36).bg(.white))
                                .child(el().key("second").size(260, 36).clipRounded(8).bg(.black)
                                    .child(el().size(60, 18).bg(.white)))
                                .child(el().size(10, 260))
                                .child(el().key("off").size(260, 120).bg(.black)))
                        let pop: El<Void> = el().key("pop").size(80, 24).bg(.white).above("button", gutter: 6)
                        if lifted { return row().sizeFull().child(el().child(pop)).child(sidebar).child(main) }
                        return row().sizeFull().child(sidebar).child(main).child(pop)
                    }
                }
                let fast = makeRuntime(), full = makeRuntime()
                for rt in [fast, full] {
                    _ = rt.renderFrame(at: 0)
                    rt.update(at: 0) { _, tx in tx.scrollTo("main", x: 0, y: 36) }
                }
                compare(fast, full, ticks: 30, minimum: 10)
            }
        }
    }

    @Test func dependentAnchorsAndUnsupportedScrollEffectsRefuseBeforeTick() {
        enum Case: CaseIterable { case offset, fade, cutout, opacity, hover, anchor, boundary, raised, sticky }
        for scenario in Case.allCases {
            for lifted in [false, true] {
                let rt = Runtime<Float>(state: 0.25, viewport: Vec2(360, 380), pixelScale: 1.25) { opacity, _ in
                    var card: El<Float> = el().key("row").size(100, 30).bg(.white)
                    switch scenario {
                    case .opacity: card = card.opacity(opacity)
                    case .hover: card = card.hit()
                    case .sticky: card = card.stickyTop()
                    case .raised: card = card.raise()
                    default: break
                    }
                    var vp: El<Float> = col().key("vp").size(260, 260).scroll()
                        .child(col().shrink(0).wFull().pt(60).child(card).child(el().size(10, 500)))
                    switch scenario {
                    case .offset: vp = vp.onScrollOffset { _ in }
                    case .fade: vp = vp.scrollFade(.strength(24))
                    case .cutout: vp = vp.cutoutCircle(Vec2(20, 20), inner: 4, outer: 8)
                    default: break
                    }
                    let sibling: El<Float> = el().size(30, 30).key("outside").bg(.white)
                    var pop: El<Float> = el().key("pop").size(80, 24).bg(.black)
                    if scenario == .anchor { pop = pop.above("row", gutter: 6) }
                    if scenario == .boundary { pop = pop.above("outside", gutter: 6).anchoredIn("row") }
                    if lifted { return col().sizeFull().child(pop).child(vp).child(sibling) }
                    return col().sizeFull().child(vp).child(sibling).child(pop)
                }
                _ = rt.renderFrame(at: 0)
                if scenario == .hover { rt.pointerMove(to: Vec2(80, 75), at: 0) }
                rt.update(at: 0) { value, tx in
                    if scenario == .opacity { value = 0.9; tx.motionCurve(Curve.linear(0.4)) }
                    tx.scrollTo("vp", x: 0, y: 30)
                }
                var frame = rt.renderFrame(at: dt)
                let offset = rt.scrollOffset(forKey: "vp")
                let previous = frame.instances
                let result = rt.loopStep(frame: &frame, dt: dt)
                #expect(result == .failure(LoopStepRefusal("motion: a scroll")), "scenario \(scenario), lifted \(lifted)")
                #expect(rt.scrollOffset(forKey: "vp") == offset)
                let equal = frame.instances == previous
                #expect(equal)
                #expect(rt.currentTime == dt)
            }
        }
    }

    private func strip(_ scale: Float, rtl: Bool = false) -> Runtime<Void> {
        Runtime(state: (), viewport: Vec2(360, 380), pixelScale: scale) { _, _ in
            let list: El<Void> = row().w(640).shrink(0).pl(80).gap(14)
                .child(el().key("first").size(36, 160).bg(.black).hit())
                .child(el().key("second").size(36, 160).bg(.white))
                .child(el().key("third").size(36, 160).bg(.black))
                .child(el().size(260, 22))
                .child(el().key("last").size(60, 160).bg(.white))
            return row().sizeFull().child(row().key("vp").size(320, 340).dir(rtl ? .rtl : .ltr).scrollX().child(list))
        }
    }

    @Test func bothAxesAndDifferentMotionSources() throws {
        enum Source: CaseIterable { case glide, wheel, coast }
        for (horizontal, rtl) in [(false, false), (true, false), (true, true)] {
            for source in Source.allCases {
                for scale: Float in [1, 1.25, 1.5, 1.75, 2] {
                    let fast = horizontal ? strip(scale, rtl: rtl) : cards(scale)
                    let full = horizontal ? strip(scale, rtl: rtl) : cards(scale)
                    for rt in [fast, full] {
                        _ = rt.renderFrame(at: 0)
                        let path = try #require(rt.element(byKey: "vp")?.path)
                        switch source {
                        case .glide:
                            rt.update(at: 0) { _, tx in tx.scrollTo("vp", x: horizontal ? 36 : 0, y: horizontal ? 0 : 36) }
                        case .wheel:
                            let started = horizontal
                                ? rt.startOrRetargetWheelNotchX(path: path, dx: rtl ? 36 : -36, at: 0)
                                : rt.startOrRetargetWheelNotchY(path: path, dy: -36, at: 0)
                            #expect(started)
                        case .coast:
                            let slot = try #require(rt.nodeByPath[path])
                            let id = rt.flatNodes[slot].nodeId
                            rt.slice2State.touchScroll = .coasting(id: id, horizontal: horizontal)
                            if horizontal { rt.slice2State.scrollHorizontalVelocities[path] = 120 }
                            else { rt.slice2State.scrollModes[path] = ScrollMode.default.toMomentum(120) }
                        }
                    }
                    compare(fast, full, ticks: 25, minimum: 8)
                }
            }
        }
    }

    @Test func scrollingLabelsWithIndependentTracksAndViewports() {
        for scale: Float in [1, 1.25, 1.5, 1.75, 2] {
            func build() -> Runtime<Float> {
                Runtime(state: 0.18, viewport: Vec2(620, 386), pixelScale: scale) { alpha, _ in
                    let list: El<Float> = col().wFull().shrink(0).pt(80.125).gap(12.25)
                        .child(text("Grid Wé 123").key("label").size(180, 32).color(.white))
                        .child(el().key("deep").size(150.625, 36.375).bg(.black))
                        .child(el().size(10, 260))
                        .child(text("Next").size(140, 90).color(.black))
                    return row().sizeFull().gap(6.5)
                        .child(col().key("left").size(210.25, 300).scroll().child(list))
                        .child(el().key("fade").size(80, 90).bg(.white).opacity(alpha))
                        .child(col().key("right").size(230.5, 300).scroll().child(
                            col().wFull().shrink(0).pt(70.25)
                                .child(el().key("badge").size(115, 72).bg(.white))
                                .child(el().size(20, 490))))
                }
            }
            let fast = build(), full = build()
            for rt in [fast, full] {
                _ = rt.renderFrame(at: 0)
                rt.update(at: 0) { alpha, tx in
                    alpha = 0.89
                    tx.motionCurve(.linear(0.48))
                    tx.scrollTo("left", x: 0, y: 34.625)
                    tx.scrollTo("right", x: 0, y: 23.875)
                }
            }
            compare(fast, full, ticks: 35, minimum: 10, jitter: true)
        }
    }

    @Test func newInputOrStaleFrameDoesNotAdvanceScroll() throws {
        enum Reason: CaseIterable { case captured, bounds, command, selection, hover }
        for reason in Reason.allCases {
            let rt = cards(1.5)
            _ = rt.renderFrame(at: 0)
            rt.update(at: 0) { _, tx in tx.scrollTo("vp", x: 0, y: 36) }
            var frame = rt.renderFrame(at: dt)
            let path = try #require(rt.element(byKey: "vp")?.path)
            let slot = try #require(rt.paintCommands?.scrolls.first)
            switch reason {
            case .captured: rt.primaryPointerHeld = true
            case .bounds: rt.scrollMaxExtents[path]?.y += 1
            case .command: frame.instances[slot.start].rect.x += 3
            case .selection: rt.selectionState.isDraggingSelection = true
            case .hover: rt.pointerMove(to: Vec2(10, 175), at: dt)
            }
            let before = frame.instances
            let offset = rt.scrollOffsets[path]
            let clock = rt.currentTime
            let result = rt.loopStep(frame: &frame, dt: dt)
            #expect(result == .failure(LoopStepRefusal("motion: a scroll")), "Reason \(reason)")
            let unchanged = frame.instances == before
            #expect(unchanged)
            #expect(rt.currentTime == clock)
            #expect(rt.scrollOffsets[path] == offset)
        }
    }
}
