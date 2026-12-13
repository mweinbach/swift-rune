import RuneMotion
import Testing
@testable import Rune

@Suite("Paint track lifetimes", .serialized)
struct PaintTrackLifecycleTests {
    private struct State {
        var shadows: [Shadow] = []
        var reduced = false
    }

    private let outer = Shadow(x: 0, y: 0, blur: 20, spread: 10, color: .black.alpha(0.5))
    private let inset = Shadow(x: 0, y: 2, blur: 8, color: .black.alpha(0.5), inset: true)

    private func scene(_ shadows: [Shadow] = [], left: Float = 20, reduced: Bool = false) -> Runtime<State> {
        Runtime(state: State(shadows: shadows, reduced: reduced), viewport: Vec2(200, 120)) { state, cx in
            cx.reducedMotion(state.reduced)
            var card: El<State> = el().key("card").absolute(x: left, y: 20).size(80, 40).bg(.white.alpha(0.5))
            for shadow in state.shadows { card = card.shadow(shadow) }
            return el().size(200, 120).child(card)
        }
    }

    @Test(arguments: [false, true])
    func fadeSurvivesRebuildAndPrunesEvenAtTheViewportEdge(outside: Bool) throws {
        let rt = scene([outer], left: outside ? -90 : 20)
        func shadows(_ frame: Int) -> [RenderInstance] {
            rt.renderFrame(at: Double(frame) / 120).instances.filter { $0.params.y == KIND_SHADOW }
        }
        #expect(shadows(0).count == 1)
        #expect(rt.scene.store.trackLen == 0)
        rt.update { s, _ in s.shadows.removeAll() }
        _ = shadows(1)
        let second = try #require(shadows(2).first)
        let pose = try #require(rt.presentedPose("card")?.shadows.first)
        #expect(second.fill.w > 0 && second.fill.w < 0.5)
        #expect(abs(second.fill.w - pose.color.a) < 1e-5)
        #expect(pose.spread == 10 && pose.blur == 20 && !pose.inset)
        rt.update { _, _ in }
        _ = shadows(3)
        let fourth = try #require(shadows(4).first)
        #expect(fourth.fill.w < second.fill.w)
        for i in 5...360 where rt.isAnimating { _ = shadows(i) }
        #expect(rt.retreatingShadows.isEmpty)
        #expect(rt.scene.store.trackLen == 0)
        #expect(shadows(361).isEmpty)
        #expect(!rt.isAnimating)
    }

    @Test(arguments: ["instant", "reduced", "disabled"])
    func noColourSpringLeavesNoShadowTracks(mode: String) throws {
        let rt = scene(reduced: mode == "reduced")
        _ = rt.renderFrame(at: 0)
        for i in 1...4 {
            let adding = !i.isMultiple(of: 2)
            rt.update { s, tx in
                s.shadows = adding ? [inset] : []
                if mode == "instant" { tx.instant() }
                if mode == "disabled" { tx.colorMotion(.none) }
            }
            let instances = rt.renderFrame(at: Double(i) / 120).instances.filter { $0.params.y == KIND_INSET }
            #expect(instances.count == (adding ? 1 : 0))
            if adding {
                let instance = try #require(instances.first)
                #expect(abs(instance.fill.w - 0.5) < 1e-5)
            }
            #expect(rt.retreatingShadows.isEmpty)
            #expect(rt.scene.store.trackLen == 0)
            #expect(!rt.isAnimating)
        }
    }

    @Test func eachSlotFinishesItsOwnFadeAndSurvivesReversal() throws {
        let rt = scene()
        _ = rt.renderFrame(at: 0)
        rt.update { s, _ in s.shadows = [outer, inset] }
        for i in 1...6 { _ = rt.renderFrame(at: Double(i) / 120) }
        let both = try #require(rt.presentedPose("card")?.shadows)
        try #require(both.count == 2)
        #expect(both.allSatisfy { $0.color.a > 0.02 && $0.color.a < 0.48 })
        rt.update { s, _ in s.shadows = [outer] }
        let seventh = rt.renderFrame(at: 7.0 / 120)
        let leaving = try #require(seventh.instances.first { $0.params.y == KIND_INSET })
        #expect(abs(leaving.fill.w - both[1].color.a) < 0.12)
        for i in 8...17 { _ = rt.renderFrame(at: Double(i) / 120) }
        let beforeReadd = try #require(rt.presentedPose("card")?.shadows.last)
        #expect(beforeReadd.inset && beforeReadd.color.a > 0 && beforeReadd.color.a < 0.48)
        rt.update { s, _ in s.shadows = [outer, inset] }
        let returning = try #require(rt.renderFrame(at: 18.0 / 120).instances.first { $0.params.y == KIND_INSET })
        #expect(abs(returning.fill.w - beforeReadd.color.a) < 0.12)
        #expect(rt.retreatingShadows.isEmpty)
        for i in 19...360 where rt.isAnimating { _ = rt.renderFrame(at: Double(i) / 120) }
        let settled = try #require(rt.presentedPose("card")?.shadows)
        #expect(settled == [outer, inset])
        #expect(!rt.isAnimating)
    }
}
