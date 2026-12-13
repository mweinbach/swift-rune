// crates/rune/src/runtime/tests/live_conic_dash.rs
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Conic and dash paint phases")
struct LivePaintPhaseTests {
    private static func halo<S>() -> El<S> {
        el().key("halo").size(80, 40).conicGradient(fromAngle: 0.25,
            stops: [(0, .white), (0.5, .black), (1, .white)])
    }

    private static func ants<S>() -> El<S> {
        el().key("ants").size(80, 40).border(2, .white).borderDashPhase(1).borderDash(8, 4)
    }

    private func sample(_ frame: borrowing RenderFrame) throws -> (angle: Float, phase: Float) {
        let angle = try #require(frame.instances.first { $0.params.y == KIND_RADIAL && $0.uv.z < 0 })
        let phase = try #require(frame.instances.first { $0.params.y == KIND_DASHED && $0.uv.w == 0 })
        return (angle.uv.w, phase.uv.z)
    }

    private func expect(_ frame: borrowing RenderFrame, _ angle: Float, _ phase: Float,
                        at source: SourceLocation = #_sourceLocation) throws {
        let actual = try sample(frame)
        #expect(abs(actual.angle - angle) < 1e-4, sourceLocation: source)
        #expect(abs(actual.phase - phase) < 1e-4, sourceLocation: source)
    }

    @Test func loopsAdvanceWithoutLayoutOrViewWork() throws {
        for (reduced, essential) in [(false, false), (true, false), (true, true)] {
            let runtime = Runtime(state: (), viewport: Vec2(200, 200), pixelScale: 1, reducedMotion: reduced) { _, _ in
                col().size(200, 200)
                    .child(Self.halo().looping(.conicAngle(period: 2).essential(essential)))
                    .child(Self.ants().looping(.dashPhase(period: 0.8).essential(essential)))
            }
            try expect(runtime.renderFrame(at: 0), 0.25, 1)
            let initial = try #require(runtime.element(byKey: "halo")).rect
            let running = !reduced || essential
            #expect(runtime.isAnimating == running)
            try expect(runtime.renderFrame(at: 0.5), running ? 0.25 + .pi / 2 : 0.25, running ? 8.5 : 1)
            try expect(runtime.renderFrame(at: 1), running ? 0.25 + .pi : 0.25, running ? 4 : 1)
            #expect(runtime.element(byKey: "halo")?.rect == initial)
            #expect(runtime.viewCommitCount == 1)
        }
    }

    @Test func finiteLoopsPaceAndSettleAtAuthoredValues() throws {
        let runtime = Runtime(state: (), viewport: Vec2(200, 200), pixelScale: 2) { _, _ in
            col().size(200, 200)
                .child(Self.halo().looping(.conicAngle(period: 1).fps(24)).loopTimes(2))
                .child(Self.ants().looping(.dashPhase(period: 0.5).fps(24)).loopTimes(2))
        }
        try expect(runtime.renderFrame(at: 0), 0.25, 2)
        let wake = try #require(runtime.nextWakeDeadline(after: 0))
        #expect(abs(wake - 1 / 24) < 1e-5)
        try expect(runtime.renderFrame(at: 0.25), 0.25 + .pi / 2, 14)
        try expect(runtime.renderFrame(at: 2), 0.25, 2)
        #expect(!runtime.isAnimating && runtime.nextWakeDeadline(after: 2) == nil)
        #expect(runtime.viewCommitCount == 1)
    }

    private final class Model {
        var active = true
        var views = 0
        let angle = Live<Float>(0.75)
        let phase = Live<Float>(3.5)
    }

    private func make(cached: Bool) -> Runtime<Model> {
        Runtime(state: Model(), viewport: Vec2(200, 200), pixelScale: 1) { model, _ in
            model.views += 1
            var halo: El<Model> = Self.halo(), ants: El<Model> = Self.ants()
            if model.active {
                halo = halo.liveConicAngle(model.angle)
                ants = ants.liveDashPhase(model.phase)
            }
            return el().size(200, 200).child(col().key("card").size(120, 96).cache(cached)
                .child(halo).child(ants))
        }
    }

    @Test func liveOverridesSanitizeRebindAndFallBackToAuthorValues() throws {
        let runtime = make(cached: false)
        let model = runtime.state
        try expect(runtime.renderFrame(at: 0), 0.75, 3.5)
        model.angle.set(2 * .pi + 1.25)
        model.phase.set(9)
        #expect(runtime.livePending)
        try expect(runtime.renderFrame(at: 0.01), 1.25, 9)
        #expect(!runtime.isAnimating)
        // Live<Float> rejects NaN and bounds infinity before either reaches paint.
        #expect(!model.angle.set(.nan))
        #expect(model.phase.set(.infinity))
        try expect(runtime.renderFrame(at: 0.02), 1.25, .greatestFiniteMagnitude)
        model.angle.set(2.1)
        model.phase.set(5.25)
        try expect(runtime.renderFrame(at: 0.03), 2.1, 5.25)
        #expect(model.views == 1 && runtime.viewCommitCount == 1)
        runtime.update { _, _ in }
        try expect(runtime.renderFrame(at: 0.04), 2.1, 5.25)
        runtime.update { model, _ in model.active = false }
        try expect(runtime.renderFrame(at: 0.05), 0.25, 1)
        model.phase.set(11)
        #expect(!runtime.livePending)
        try expect(runtime.renderFrame(at: 0.06), 0.25, 1)
    }

    @Test func cacheSignatureAndPaintHashTrackBothBindings() throws {
        let runtime = make(cached: true)
        let initial = runtime.renderFrame(at: 0)
        let id = try #require(runtime.flatNodes.first { $0.key == "card" }?.nodeId)
        var entry = try #require(runtime.elSliceRenderState.nodeCaches[id])
        var marker = try #require(initial.instances.first { $0.params.y == KIND_LAYER && $0.params.w == 1 })
        for index in 1...2 {
            runtime.residentCacheTracker.replaceAll(with: [id.rawValue: entry.signature])
            if index == 1 { runtime.state.angle.set(2) } else { runtime.state.phase.set(8) }
            let frame = runtime.renderFrame(at: Double(index) / 60)
            try expect(frame, 2, index == 1 ? 3.5 : 8)
            let next = try #require(runtime.elSliceRenderState.nodeCaches[id])
            let layer = try #require(frame.instances.first { $0.params.y == KIND_LAYER && $0.params.w == 1 })
            #expect(next.signature != entry.signature && next.paintHash != entry.paintHash)
            #expect(layer.uv != marker.uv)
            entry = next
            marker = layer
        }
        #expect(runtime.state.views == 1)
    }

    @Test func smoothingTweenAndCompositionUsePaintOnlyValues() throws {
        let angle = Live<Float>(0), phase = Live<Float>(0)
        let spring = Spring(duration: 0.25, bounce: 0)
        let runtime = Runtime(state: (), viewport: Vec2(200, 200), pixelScale: 1) { _, _ in
            col().size(200, 200)
                .child(Self.halo().liveConicAngle(angle.smooth(spring)))
                .child(Self.ants().liveDashPhase(phase.smooth(spring)))
        }
        try expect(runtime.renderFrame(at: 0), 0, 0)
        angle.set(.pi / 2)
        phase.set(10)
        let mid = try sample(runtime.renderFrame(at: 0.05))
        #expect(mid.angle > 0 && mid.angle < .pi / 2)
        #expect(mid.phase > 0 && mid.phase < 10)
        for tick in 7...120 { _ = runtime.renderFrame(at: Double(tick) / 120) }
        try expect(runtime.renderFrame(at: 1.01), .pi / 2, 10)
        #expect(!runtime.livePending && runtime.viewCommitCount == 1)
        runtime.reducedMotion = true
        angle.set(0)
        phase.set(0)
        try expect(runtime.renderFrame(at: 1.02), 0, 0)

        let turn = Tween<Float>.linear(from: 0, to: .pi, duration: 1)
        let march = Tween<Float>.linear(from: 0, to: 12, duration: 1)
        let both = Runtime(state: (), viewport: Vec2(200, 200), pixelScale: 1) { _, _ in
            col().size(200, 200)
                .child(Self.halo().liveConicAngle(turn).looping(.conicAngle(period: 2)))
                .child(Self.ants().liveDashPhase(march).looping(.dashPhase(period: 2)))
        }
        try expect(both.renderFrame(at: 0), 0, 0)
        try expect(both.renderFrame(at: 0.5), .pi, 9)
        try expect(both.renderFrame(at: 1), 0, 18)
        #expect(both.viewCommitCount == 1)
    }

    @Test func invalidLengthsRevertToSolidAndPhaseIsOrderIndependent() {
        let border: El<Void> = el().border(1, .white).borderDashPhase(5)
        #expect(border.dashedBorder == nil)
        #expect(border.borderDash(1, 3).dashedBorder?.phase == 5)
        #expect(border.borderDash(0, 3).dashedBorder == nil)
        #expect(border.borderDash(1, .infinity).dashedBorder == nil)
        #expect(border.borderDash(1, 3).borderDashPhase(.nan).dashedBorder?.phase == 0)
    }
}
