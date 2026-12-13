import Testing
@testable import Rune

@MainActor
@Suite("Per-frame compositor participation")
struct PreparedDefaultUITests {
    private final class Probe: Compositor {
        typealias State = Void
        var drawsOwnContent = false
        var partialFrames = false
        var callback: (CompositorFrame<Void>) -> Void = { $0.drawUI() }
        func render(frame: CompositorFrame<Void>) { callback(frame) }
    }

    @Test func onlyWholeParticipationHidesRendererDamage() {
        let damage: [SIMD4<UInt32>] = [[10, 20, 30, 40]]
        for activity in [CompositorActivity.absent, .delegated, .partial] {
            #expect(activity.presentedDamage(damage) == damage)
            #expect(activity.presentedDamage([]) == [])
            #expect(activity.presentedDamage(nil) == nil)
        }
        #expect(CompositorActivity.whole.presentedDamage(damage) == nil)
        #expect(CompositorActivity.whole.presentedDamage([]) == nil)
    }

    @Test func quietFramesReenterTheDefaultPathAfterSlotsOrMarksDisappear() {
        let probe = Probe()
        let compositor = AnyCompositor(probe)
        var frame = RenderFrame(width: 100, height: 80, instances: [.zero])
        frame.marks = [0]
        #expect(frame.compositorActivity(nil as AnyCompositor<Void>?) == .absent)
        #expect(frame.compositorActivity(compositor) == .delegated)
        frame.marks = [17]
        #expect(frame.compositorActivity(compositor) == .whole)
        probe.partialFrames = true
        #expect(frame.compositorActivity(compositor) == .partial)
        frame.marks = [0]
        frame.instances[0].params.y = KIND_EFFECT
        #expect(frame.compositorActivity(compositor) == .partial)
        frame.instances[0].params.y = KIND_RECT
        #expect(frame.compositorActivity(compositor) == .delegated)
        probe.drawsOwnContent = true
        #expect(frame.compositorActivity(compositor) == .partial)
        probe.partialFrames = false
        #expect(frame.compositorActivity(compositor).wholeReason == "compositor")
    }

    @Test func compositorTransitionsReseedEverySwapchainBufferBeforePartialCopies() {
        let probe = Probe()
        probe.partialFrames = true
        let compositor = AnyCompositor(probe)
        var frame = RenderFrame(width: 320, height: 240, instances: [.zero])
        let target = CopyRingTarget.preserving(generation: 1, bufferCount: 3)
        var ring = CopyRing()
        let dirty: [SIMD4<UInt32>] = [[280, 12, 20, 20]]
        func draw() -> CopyPlan {
            let policy = frame.compositorActivity(compositor)
            return ring.planCopy(policy.copyTarget(target), size: (320, 240),
                                 partial: !policy.active, rects: dirty)
        }
        for _ in 0..<3 { #expect(draw() == .whole) }
        #expect(draw() == .subRects(dirty))
        frame.instances[0].params.y = KIND_EFFECT
        #expect(draw() == .whole)
        #expect(ring.seededFrames == 0)
        frame.instances[0].params.y = KIND_RECT
        probe.drawsOwnContent = true
        #expect(draw() == .whole)
        #expect(ring.seededFrames == 0)
        probe.drawsOwnContent = false
        for _ in 0..<3 { #expect(draw() == .whole) }
        #expect(draw() == .subRects(dirty))
        frame.marks = [9]
        #expect(draw() == .whole)
        #expect(ring.seededFrames == 0)
    }

    @Test func preparedShadowIsOneShotAndRequiresUnchangedTargetAndUpload() {
        let frame = RenderFrame(width: 96, height: 80, clearColor: [0, 0, 0, 1], instances: [.zero])
        let viewport = SIMD2(96, 80)
        func consume(_ next: RenderFrame, size: SIMD2<Int>? = nil, sequence: UInt64 = 19,
                     paint: UInt64? = 7, shadow: Bool = true) -> DefaultUIPrepared.Result {
            var latch = DefaultUIPrepared()
            latch.latch(sequence: 19, viewport: viewport, frame: frame, paint: 7)
            let result = latch.take(sequence: sequence, viewport: size ?? viewport, frame: next,
                                    paint: paint, shadowMatches: shadow)
            #expect(!latch.isPrepared)
            #expect(latch.take(sequence: 19, viewport: viewport, frame: frame, paint: 7,
                               shadowMatches: true) == .notPrepared)
            return result
        }
        #expect(consume(frame) == .ready)
        var next = frame
        next.clearColor.x = -0.0
        #expect(consume(next) == .ready)
        next.clearColor.x = 1
        #expect(consume(next, sequence: 18) == .targetMismatch)
        #expect(consume(frame, size: [97, 80]) == .targetMismatch)
        #expect(consume(frame, sequence: 20) == .uploadChanged)
        #expect(consume(frame, paint: nil) == .uploadChanged)
        #expect(consume(frame, paint: 8) == .uploadChanged)
        #expect(consume(frame, shadow: false) == .uploadChanged)
        next = frame
        next.srgbBlend.toggle()
        #expect(consume(next) == .uploadChanged)
        next = frame
        next.fadeStops.y += 0.5
        #expect(consume(next) == .uploadChanged)
        next = frame
        next.instances.append(.zero)
        #expect(consume(next) == .uploadChanged)
    }

    #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    @Test func delegationStillCallsTheCompositorAndOnlyTheFirstUIIsAutomatic() throws {
        try withTestGLTarget { renderer, capture in
            let runtime = Runtime(state: (), viewport: Vec2(64, 48), pixelScale: 1) { _, _ in
                el().sizeFull().bg(.black)
            }
            let probe = Probe()
            let compositor = AnyCompositor(probe)
            var decisions: [Bool?] = []
            probe.callback = { frame in
                decisions.append(renderer.compositorAllowsDamage)
                frame.drawUI()
                decisions.append(renderer.compositorAllowsDamage)
            }
            var frame = runtime.renderFrame(at: 0)
            for slot: UInt32 in [0, 9, 0] {
                frame.marks = [slot]
                _ = try capture(64, 48) {
                    let calls = try renderer.draw(frame, compositor: compositor, runtime: runtime, at: 0)
                    #expect(calls == 1)
                }
            }
            #expect(decisions == [nil, false, false, false, nil, false])
            #expect(renderer.compositorAllowsDamage == nil)
        }
    }
    #endif
}
