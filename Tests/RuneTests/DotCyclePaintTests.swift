import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Compact dot animation paint")
struct DotCyclePaintTests {
    private static func grid(fps: Float = 30, color: Color = .white) -> DotCycle {
        var dots: [DotCycleDot] = []
        for i in 0..<25 {
            let position = SIMD2<Float>(Float(i % 5) * 3 + 1, Float(i / 5) * 3 + 1)
            let cycle = Cycle(period: 1.8, phase: Float(i) / 25,
                              stops: [(0, 1), (0.25, 0.7), (0.5, 0.2), (0.75, 0.5), (1, 1)], still: 0.35)
            dots.append(DotCycleDot(x: position.x, y: position.y, size: 2, radius: 0.48,
                                    still: i == 12 ? 0.64 : 0.12, cycle: i == 12 ? nil : cycle))
        }
        return DotCycle(view: 16, color: color, fps: fps, dots: dots)
    }

    private static func spinner<State>(_ spec: DotCycle = grid()) -> El<State> {
        el().key("spin").size(16, 16).pixelSnap(false).dotCycle(spec)
    }

    private static func dots(_ frame: RenderFrame) -> [RenderInstance] {
        frame.instances.filter { $0.params.y == KIND_RECT && $0.rect.z > 0 && $0.rect.z <= 5 }
    }

    @Test func sampledClockAndReferenceStayOnTheSameStep() throws {
        let spec = Self.grid(fps: 10)
        #expect(spec.sampleClock(0.099) == 0)
        #expect(spec.sampleClock(0.1) == 0.1)
        #expect(spec.sampleClock(-0.001) == -0.1)
        #expect(spec.sampleClock(-0.0).bitPattern == 0)
        #expect(spec.sampleClock(.greatestFiniteMagnitude) == .greatestFiniteMagnitude)
        #expect(spec.sampleClock(.nan).isNaN)
        for fps: Float in [Cycle.DISPLAY_RATE, -1, .nan, .infinity] {
            #expect(Self.grid(fps: fps).sampleClock(0.1234) == 0.1234)
        }
        let rt = Runtime(state: (), viewport: Vec2(80, 80)) { _, _ in Self.spinner(spec) }
        let initial = rt.renderFrame(at: 0)
        let slots = rt.dotPaint.slots
        let a = rt.renderFrame(at: 0.075)
        #expect(a.instances == initial.instances)
        let prior = try #require(slots.first)
        let slot = try #require(rt.dotPaint.slots.first)
        #expect(slot.samePaintedSample(as: prior, at: 0.075, reducedMotion: false))
        #expect(!slot.matchesSample(at: 0.1, reducedMotion: false))
        let b = rt.renderFrame(at: 0.101)
        #expect(b.instances != initial.instances)
    }

    @Test func fixedCadencePatchesEveryDotAndKeepsOneNode() throws {
        let rt = Runtime(state: (), viewport: Vec2(80, 80)) { _, _ in Self.spinner() }
        rt.setPaintKeepCopies(true)
        var frame = rt.renderFrame(at: 0)
        let info = rt.cyclePaintInfo()
        let due = try #require(rt.nextWakeDeadline(after: 0))
        #expect(abs(due - 1.0 / 30.0) < 1e-6)
        #expect(!rt.isAnimating)
        #expect(Self.dots(frame).count == 25 && rt.dotPaint.slots.count == 1)
        #expect(info.indices.count == 25)
        #expect(rt.element(byKey: "spin") != nil)
        let paints = rt.paintCount
        let first = frame.instances
        let updates = try rt.loopStep(frame: &frame, dt: due, serial: info.paint, commit: rt.viewCommitCount).get()
        #expect(updates == info.indices && rt.paintCount == paints)
        #expect(frame.instances != first)
        let fresh = rt.renderFrame(at: due)
        #expect(fresh.instances == frame.instances)
        #expect(rt.paintKeepLastKept == 1 && rt.paintKeepMismatches == 0)
        #expect(abs(Self.dots(fresh)[12].fill.w - 0.64) < 1e-6)
        let next = try #require(rt.nextWakeDeadline(after: due))
        #expect(abs(next - 2 * due) < 1e-6)
    }

    @Test func movedOrUnstableSlotsRefuseBeforeChangingTheFrame() throws {
        let rt = Runtime(state: (), viewport: Vec2(80, 80)) { _, _ in Self.spinner() }
        var frame = rt.renderFrame(at: 0)
        let first = try #require(rt.cyclePaintInfo().indices.first)
        frame.instances[Int(first) + 3].params.y = KIND_SHADOW
        let saved = frame.instances
        let result = rt.loopStep(frame: &frame, dt: 0.05)
        guard case let .failure(why) = result else { Issue.record("patched a stale dot range"); return }
        #expect(why.reason == "a slot moved")
        #expect(rt.currentTime == 0 && frame.instances == saved)

        var spec = Self.grid()
        spec.dots[0].cycle?.stops = [(0, 0), (1, 1)]
        let unstable = Runtime(state: spec, viewport: Vec2(80, 80)) { spec, _ in Self.spinner(spec) }
        var firstFrame = unstable.renderFrame(at: 0)
        #expect(unstable.cyclePaintInfo().indices.isEmpty)
        #expect(Self.dots(firstFrame).count == 24)
        #expect(unstable.nextWakeDeadline(after: 0) != nil)
        if case .success = unstable.loopStep(frame: &firstFrame, dt: 0.1) {
            Issue.record("a zero-alpha cycle changes the instance count")
        }
        #expect(Self.dots(unstable.renderFrame(at: 0.1)).count == 25)
    }

    @Test func reducedStillAndLegacyGeometryAgreeOnRetina() throws {
        let rt = Runtime(state: (), viewport: Vec2(100, 60), pixelScale: 2) { _, _ in
            el().key("root").size(100, 60).child(
                el().key("clip").dir(.rtl).absolute(x: 10, y: 10).size(40, 10).clipSoft(0)
                    .child(Self.spinner().continuousCorners()))
        }
        rt.setSystemReducedMotion(true)
        let frame = rt.renderFrame(at: 0.1)
        let spinner = try #require(rt.element(byKey: "spin"))
        let gpu = Self.dots(frame)
        try #require(gpu.count == 25)
        #expect(gpu[0].rect.x == spinner.rect[0] * 2 + 26)
        #expect(gpu[0].rect.y == spinner.rect[1] * 2 + 2)
        #expect(gpu[0].rect.z == 4 && gpu[0].radii.x == -0.96)
        #expect(gpu[0].fill.w == 0.35 && gpu[12].fill.w == 0.64)
        #expect(gpu[0].clip.w <= 40)
        #expect(rt.nextLoopWakeDeadline(after: 0.1) == nil)
        let legacy = rt.frame(at: 0.1).primitives.filter { $0.rect.z == 4 }
        #expect(legacy.map(\.rect) == gpu.map(\.rect))
        #expect(legacy.map(\.fill.w) == gpu.map(\.fill.w))
        #expect(legacy.map(\.radii) == gpu.map(\.radii))
    }

    @Test func translationReusesOnlyGeometryAndCachesStayLive() throws {
        let rt = Runtime(state: Float(8), viewport: Vec2(200, 80), pixelScale: 1) { x, _ in
            el().key("root").wFull().hFull().child(
                el().key("cache").absolute(x: x, y: 2).size(30, 30).cache().child(Self.spinner()))
        }
        rt.nativeDotCycles = true
        let first = Self.dots(rt.renderFrame(at: 0))
        try #require(first.count == 25)
        let next = Self.dots(rt.renderFrame(at: 0.2))
        #expect(first.map(\.fill) != next.map(\.fill))
        #expect(rt.hostDotCycles.isEmpty && rt.paintKeepLastKept > 0)
        rt.state = 24
        rt.markNeedsCommit()
        _ = rt.renderFrame(at: 0.3)
        rt.settleAll()
        let shifted = Self.dots(rt.renderFrame(at: 0.4))
        try #require(shifted.count == first.count)
        #expect(shifted[0].rect.x - first[0].rect.x == 16)
        #expect(rt.paintKeepMismatches == 0)
        #expect(rt.nextLoopWakeDeadline(after: 0.4) != nil)
    }

    @Test func hostLayerPointsPhaseAndStableOcclusionOrder() throws {
        let rt = Runtime(state: false, viewport: Vec2(100, 60), pixelScale: 2) { covered, _ in
            var root: El<Bool> = el().key("root").size(100, 60).child(
                el().key("clip").dir(.rtl).absolute(x: 10, y: 10).size(40, 10).clipSoft(0)
                    .child(Self.spinner().mark(299)))
            if covered {
                root = root.child(el().key("cover").absolute(x: 10, y: 10).size(48, 24).bg(.black))
            }
            return root
        }
        rt.nativeDotCycles = true
        let first = rt.renderFrame(at: 0)
        let draw = try #require(rt.hostDotCycles.first)
        #expect(draw.mirrorX && Self.dots(first).isEmpty)
        #expect(rt.nextLoopWakeDeadline(after: 0) == nil)
        let points = draw.points(scale: 2)
        #expect(points.rect.z == 16 && points.clip.w == 10)
        #expect(points.clip.y == 10)
        let epoch = HostDotCycleDraw.phaseBeginTime(epoch: 2, mediaNow: 111, period: 2, phase: 0.25)
        #expect(epoch == 108.5)

        rt.state = true
        rt.markNeedsCommit()
        // The newly mounted cover is transparent at the start of its fade.
        _ = rt.renderFrame(at: 0.1)
        let frame = rt.renderFrame(at: 0.2)
        #expect(rt.hostDotCycles.isEmpty)
        try #require(Self.dots(frame).count == 25)
        let coverIndex = try #require(frame.instances.firstIndex { $0.params.y == KIND_RECT && $0.rect.z == 96 })
        let last = try #require(rt.cyclePaintInfo().indices.last)
        #expect(Int(last) < coverIndex)
        #expect(frame.marks[Int(last)] == 299)
        #expect(rt.nextLoopWakeDeadline(after: 0.2) != nil)
    }

    private enum Context: CaseIterable {
        case eligible, clearSibling, cover, modal, reduced, stopped, frozenNode, linear, parentFade, localFade,
             layerOpacity, dimmed, cached, blurred, rotated, scaled, nonUniform, skewed, slanted, masked, fadeClip,
             roundClip, brightness, grayscale, blend, headless
    }

    @Test func hostEligibilityMatrix() {
        for variant in Context.allCases {
            let rt = Runtime(state: variant, viewport: Vec2(200, 120), pixelScale: 1) { variant, cx in
                if variant == .stopped { cx.timeScale(0) }
                let spec = Self.grid(color: Color(r: 0.9, g: 0.9, b: 0.95, a: 0.8))
                var spin: El<Context> = Self.spinner(spec)
                switch variant {
                case .frozenNode: spin = spin.timeScale(0)
                case .localFade: spin = spin.opacity(0.6)
                case .layerOpacity: spin = spin.layerOpacity(0.6)
                case .dimmed: spin = spin.dim(0.6)
                case .slanted: spin = spin.slant(0.25)
                default: break
                }
                var host: El<Context> = el().key("parent").absolute(x: 20, y: 20).size(40, 40).child(spin)
                switch variant {
                case .parentFade: host = host.opacity(0.75)
                case .cached: host = host.cache()
                case .blurred: host = host.blur(2)
                case .rotated: host = host.rotate(0.4)
                case .scaled: host = host.scale(1.5)
                case .nonUniform: host = host.scaleXY(1.2, 1)
                case .skewed: host = host.skewXY(0.2, 0)
                case .masked: host = host.maskFadeX(4, 4)
                case .fadeClip: host = host.clipFade(left: 4, top: 4, right: 4, bottom: 4)
                case .roundClip: host = host.clipRounded(6)
                case .brightness: host = host.brightness(0.8)
                case .grayscale: host = host.grayscale(1)
                case .blend: host = host.blendMode(.multiply)
                default: break
                }
                var root: El<Context> = el().key("root").size(200, 120).child(host)
                if variant == .clearSibling || variant == .cover || variant == .modal {
                    let x: Float = variant == .clearSibling ? 120 : 24
                    root = root.child(el().key("sibling").absolute(x: x, y: 24).size(60, 40)
                        .bg(.black).modal(variant == .modal))
                }
                return root
            }
            rt.nativeDotCycles = variant != .headless
            rt.srgbBlend = variant != .linear
            if variant == .reduced { rt.setSystemReducedMotion(true) }
            let frame = rt.renderFrame(at: 0)
            let native = variant == .eligible || variant == .clearSibling
            #expect(rt.hostDotCycles.count == (native ? 1 : 0), "host eligibility for \(variant)")
            #expect(Self.dots(frame).count == (native ? 0 : 25), "fallback visibility for \(variant)")
        }
    }

    @Test func offscreenAndStaticDotsSleepAndDisplayCadenceRuns() {
        let rt = Runtime(state: (), viewport: Vec2(50, 50)) { _, _ in
            el().size(50, 50).child(Self.spinner().absolute(x: 80, y: 0))
        }
        _ = rt.renderFrame(at: 0)
        #expect(!rt.isAnimating && rt.nextLoopWakeDeadline(after: 0) == nil)
        let display = Runtime(state: (), viewport: Vec2(50, 50)) { _, _ in Self.spinner(Self.grid(fps: 0)) }
        _ = display.renderFrame(at: 0)
        #expect(display.isAnimating && display.nextLoopWakeDeadline(after: 0) == nil)
        let still = DotCycle(view: 8, color: .white,
                             dots: [DotCycleDot(x: 0, y: 0, size: 4, radius: 2, still: 0.5)])
        let paused = Runtime(state: still, viewport: Vec2(16, 16)) { spec, _ in Self.spinner(spec) }
        let first = paused.renderFrame(at: 0)
        #expect(first.instances.first?.fill.w == 0.5)
        #expect(!paused.isAnimating && paused.nextLoopWakeDeadline(after: 0) == nil)
    }
}
