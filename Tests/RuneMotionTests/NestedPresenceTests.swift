import Testing
@testable import RuneMotion

@Suite("Nested transitions")
struct NestedPresenceTests {
    private let box = NodeSpec(.fromXYWH(0, 0, 200, 200)).transition(.opacity)
    private let parent = NodeId(1), card = NodeId(2), label = NodeId(3), delay = NodeId(4)

    @Test func spatialEntranceDoesNotDoubleParentFade() throws {
        for fading in [true, false] {
            for reduced in [false, true] {
                var scene = Scene()
                scene.setReducedMotion(reduced)
                scene.insert(parent, box.transition(fading ? .opacity : .move(edge: .leading)), .animated)
                scene.insert(card, box.parent(parent).transition(.scale(0.9)), .animated)
                scene.insert(label, box.parent(card), .animated)
                _ = scene.frameAt(0)
                let p = try #require(scene.presented(parent))
                let c = try #require(scene.presented(card))
                let child = try #require(scene.presented(label))
                #expect(p.opacity == (fading ? 0 : 1))
                #expect(c.phase == (fading && reduced ? .present : .entering))
                #expect(abs(c.transform.sx - (reduced ? 1 : 0.9)) < 1e-4)
                #expect(c.opacity == (fading ? 1 : 0))
                #expect(child.phase == .present && child.opacity == 1)
                _ = scene.frameAt(0.05)
                if !reduced {
                    let x = try #require(scene.presented(card)).transform.sx
                    #expect(x > 0.9 && x < 1)
                }
                _ = scene.frameAt(2)
                #expect(scene.phase(parent) == .present && scene.phase(card) == .present)
                scene.remove(card)
                _ = scene.frameAt(2.05)
                let leaving = try #require(scene.presented(card))
                #expect(leaving.opacity < 1)
                if !reduced { #expect(leaving.transform.sx < 1) }
            }
        }
    }

    @Test func offsetRevealAndExplicitDelayStillRunUnderAParentFade() throws {
        var scene = Scene()
        scene.insert(parent, box, .animated)
        let moving = NodeSpec(.fromXYWH(0, 10, 100, 40)).transition(.offset(y: 20))
        let wiped = NodeSpec(.fromXYWH(0, 60, 100, 40)).transition(.reveal(edge: .top))
        scene.insert(card, moving.parent(parent), .animated)
        scene.insert(label, wiped.parent(parent), .animated)
        scene.insertDelayed(delay, box.parent(parent), .animated, delay: 0.15)
        _ = scene.frameAt(0)
        #expect(scene.phase(card) == .entering && scene.phase(label) == .entering)
        #expect(abs(try #require(scene.presented(card)).rect.top - 30) < 1e-3)
        #expect(try #require(scene.presented(label)).mask.inset.bottom > 30)
        #expect(scene.phase(delay) == .entering)
        #expect(scene.presented(delay)?.opacity == 0)
        _ = scene.frameAt(0.10)
        #expect(scene.presented(delay)?.opacity == 0)
        _ = scene.frameAt(0.21)
        #expect(try #require(scene.presented(delay)).opacity > 0)
    }

    @Test func plainChildrenRideParentAndExitRemovesTheWholeSubtree() {
        var scene = Scene()
        scene.insert(parent, box, .animated)
        scene.insert(card, box.parent(parent), .animated)
        scene.insert(label, box.parent(card), .animated)
        scene.insert(delay, box.parent(parent).transition(.scale(0.95)), .animated)
        _ = scene.frameAt(0)
        #expect(scene.phase(parent) == .entering && scene.phase(delay) == .entering)
        #expect(scene.phase(card) == .present && scene.phase(label) == .present)
        _ = scene.frameAt(1)
        scene.remove(parent)
        let newcomer = NodeId(80), late = NodeId(81)
        scene.insert(newcomer, box.parent(parent).transition(.scale(0.9)), .animated)
        scene.insertDelayed(late, box.parent(parent), .animated, delay: 0.1)
        #expect(scene.phase(newcomer) == .present && scene.phase(late) == .present)
        _ = scene.frameAt(3)
        for node in [parent, card, label, delay, newcomer, late] { #expect(!scene.contains(node)) }

        scene.insert(label, box.parent(parent), .initial)
        _ = scene.frameAt(4)
        #expect(scene.contains(label) && scene.presented(label)?.parent == nil)
    }

    @Test func independentOpacityAndSpatialProgressRemainContinuous() {
        let transition = Transition.blurReplace()
        let insertion = transition.insertion.kitRules(removal: false)
        let removal = transition.removal.kitRules(removal: true)
        var mounted = PresenceState.landed
        var generation: UInt32 = 0
        _ = stepPhase(state: &mounted, generation: &generation,
            event: .mount(ins: insertion, animate: true, entrance: .instant, fxEntrance: .instant))
        let samples: [(Float, Float)] = [(0.25,0.9), (0.8,0.3), (0.5,1), (1,0.4)]
        for (pose, effects) in samples {
            var state = mounted
            func sample(_ p: Float, _ fx: Float) -> Fx {
                lerpFxSplit(state.pair.0, state.pair.1, p, fx)
            }
            let before = sample(pose, effects)
            _ = stepPhase(state: &state, generation: &generation,
                event: .exit(rem: removal, exit: .instant, p: pose, effects: effects, fxExit: .instant))
            #expect(state.isExiting)
            let after = sample(pose, effects)
            let out = sample(0.7, 0.25)
            _ = stepPhase(state: &state, generation: &generation,
                event: .revive(ins: insertion, entrance: .instant, p: 0.7, effects: 0.25, fxEntrance: .instant))
            #expect(state.isEntering)
            let revived = sample(0.7, 0.25)
            for index in [0,1,6] {
                #expect(abs(fxAt(before,index) - fxAt(after,index)) < 1e-4)
                #expect(abs(fxAt(out,index) - fxAt(revived,index)) < 1e-4)
            }
        }
    }
}
