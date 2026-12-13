import Foundation
import Testing
@testable import RuneMotion

@Suite("Upstream Sync Motion Parity (eff95e80..596e51e7)")
struct UpstreamSyncMotionTests {
    private static let hz: Double = 120.0
    private let X = Prop<Float>.custom(64, .spatial, name: "x")
    private let N = NodeId(7)

    private func spec(_ x: Float, _ y: Float, _ w: Float, _ h: Float) -> NodeSpec {
        NodeSpec(MotionRect.fromXYWH(x, y, w, h))
    }

    private func find(_ out: [Presented], _ id: NodeId) -> Presented? {
        out.first { $0.node == id }
    }

    // MARK: - Clock / ManualClock (clock.rs)

    @Test("manual_clock_steps_pauses_scales_seeks_and_converts")
    func manualClockStepsPausesScalesSeeksAndConverts() {
        var c = ManualClock(120.0)
        #expect(abs(c.frameInterval - 1.0 / 120.0) < 1e-12)
        #expect(c.frameCount == 0)
        #expect(c.now == 0.0)
        for _ in 0..<60 {
            c.step()
        }
        #expect(c.frameCount == 60)
        #expect(abs(c.now - 0.5) < 1e-9)

        c.pause()
        #expect(c.isPaused)
        #expect(abs(c.step() - 0.5) < 1e-9)
        #expect(c.frameCount == 61)

        c.resume()
        #expect(!c.isPaused)
        c.setScale(0.5)
        #expect(c.scale == 0.5)
        #expect(abs(c.step() - (0.5 + 0.5 / 120.0)) < 1e-12)

        c.seek(to: 2.25)
        #expect(c.now == 2.25)
        let snap = Clock(c)
        #expect(snap.now == 2.25)
        #expect(snap.scale == 0.5)
        #expect(snap.frameCount == c.frameCount)
        #expect(snap.frameInterval == c.frameInterval)
    }

    // MARK: - Looping & Sequence (looping_tests.rs, sequence.rs)

    @Test("repeating_sequence_wraps_holds_first_pose_reduced_cools_and_retimes_smoothly")
    func repeatingSequenceWrapsHoldsFirstPoseReducedCoolsAndRetimesSmoothly() {
        let beats: [Beat] = [
            Beat(at: 0.0).opacity(0.4).scale(0.8),
            Beat(at: 0.5).opacity(1.0).scale(1.0).easing(.linear),
            Beat(at: 1.0).opacity(0.4).scale(0.8).easing(.linear),
        ]
        let fast: [Beat] = [
            Beat(at: 0.0).opacity(0.4).scale(0.8),
            Beat(at: 0.25).opacity(1.0).scale(1.0).easing(.linear),
            Beat(at: 0.5).opacity(0.4).scale(0.8).easing(.linear),
        ]
        let spec = LoopSpec.sequence(MotionSequence(frames: beats).delay(0.2).repeating())
        var t = LoopTrack(spec: spec, now: 1.0)
        #expect(!t.isFinite)
        #expect(t.pendingStart(at: 1.0) == 1.2)
        #expect(!t.isActive(at: 1.1))
        #expect(t.isActive(at: 1.2))

        // Wraps across multiple periods.
        let p1 = t.pose(at: 1.45, reduced: false)!
        let p2 = t.pose(at: 2.45, reduced: false)!
        #expect(abs(p1.opacity - 0.7) < 1e-5 && abs(p1.scale - 0.9) < 1e-5)
        #expect(abs(p2.opacity - p1.opacity) < 1e-5 && abs(p2.scale - p1.scale) < 1e-5)
        #expect(t.isActive(at: 5.0), "repeating sequence stays active past its period")

        // Reduced motion holds the calm first pose.
        let red = t.pose(at: 1.45, reduced: true)!
        #expect(red.opacity == 0.4 && red.scale == 0.8)
        #expect(t.sample(at: 1.45, reduced: true) == 0.4)

        // finish() leaves periodic loops alone; advance() moves their rhythm.
        t.finish()
        #expect(t.isActive(at: 1.45))
        t.advance(by: 0.25)
        let peak = t.pose(at: 1.45, reduced: false)!
        #expect(abs(peak.opacity - 1.0) < 1e-5 && abs(peak.scale - 1.0) < 1e-5)

        // Retiming preserves presented phase.
        let before = t.phase(at: 1.6)
        t.retime(spec: LoopSpec.sequence(MotionSequence(frames: fast).repeating()), at: 1.6)
        #expect(abs(t.phase(at: 1.6) - before) < 1e-9)

        // Cooling via setEnabled(false) eases opacity and scale smoothly toward neutral (1.0, 1.0).
        let atCool = t.pose(at: 2.0, reduced: false)!
        t.setEnabled(false, at: 2.0)
        #expect(t.pose(at: 2.0, reduced: false) == atCool)
        #expect(t.isActive(at: 2.01), "cooling keeps settle frames")
        #expect(!t.isActive(at: 10.0), "settled cooled track stops asking for frames")
        let rested = t.pose(at: 10.0, reduced: false)!
        #expect(abs(rested.opacity - 1.0) < 1e-5 && abs(rested.scale - 1.0) < 1e-5)
    }

    @Test("finite_slide_plays_n_periods_and_rests_at_end_pose")
    func finiteSlidePlaysNPeriodsAndRestsAtEndPose() {
        let linear = LoopSpec.slide(period: 0.5, from: Vec2(0, 0), to: Vec2(2, 0)).easing(.linear)

        // n = 0 rests immediately at `to` with no active frames and no pending wake.
        var delayedZero = linear
        delayedZero.delay = 0.2
        let zero = LoopTrack.withTimes(delayedZero, times: 0, now: 1.0)
        #expect(zero.isFinite)
        #expect(zero.times == 0)
        #expect(!zero.isActive(at: 1.0))
        #expect(zero.pendingStart(at: 1.0) == nil)
        #expect(zero.phase(at: 1.0) == 1.0)
        #expect(zero.offset(at: 1.0, reduced: false) == Vec2(2, 0))
        #expect(zero.offset(at: 1.0, reduced: true) == Vec2(2, 0))

        // n = 1 with delay waits, sweeps once, and rests at `to`.
        var delayed = linear
        delayed.delay = 0.1
        let once = LoopTrack.withTimes(delayed, times: 1, now: 2.0)
        #expect(once.pendingStart(at: 2.0) == 2.1)
        #expect(!once.isActive(at: 2.05))
        #expect(once.offset(at: 2.05, reduced: false) == Vec2(0, 0))
        #expect(once.isActive(at: 2.1))
        #expect(abs(once.offset(at: 2.35, reduced: false)!.x - 1.0) < 1e-5)
        #expect(once.isActive(at: 2.59))
        #expect(!once.isActive(at: 2.6), "inactive once total duration elapses")
        #expect(once.phase(at: 2.6) == 1.0)
        #expect(once.offset(at: 2.6, reduced: false) == Vec2(2, 0))
        #expect(once.offset(at: 2.2, reduced: true) == Vec2(2, 0), "reduced motion lands at end pose")

        // advance() leaves finite slides alone; finish() lands them early.
        var early = LoopTrack.withTimes(linear, times: 2, now: 0.0)
        early.advance(by: 0.4)
        #expect(early.phase(at: 0.25) == 0.5)
        early.finish()
        #expect(!early.isActive(at: 0.25))
        #expect(early.offset(at: 0.25, reduced: false) == Vec2(2, 0))

        // n = 2 wraps after the first period and rests at `to` after the second.
        let twice = LoopTrack.withTimes(linear, times: 2, now: 0.0)
        #expect(abs(twice.offset(at: 0.25, reduced: false)!.x - 1.0) < 1e-5)
        #expect(twice.isActive(at: 0.5))
        #expect(twice.phase(at: 0.5) == 0.0, "wraps at period 1")
        #expect(abs(twice.offset(at: 0.75, reduced: false)!.x - 1.0) < 1e-5)
        #expect(!twice.isActive(at: 1.0), "stops after 2 periods")
        #expect(twice.phase(at: 1.0) == 1.0)
        #expect(twice.offset(at: 1.0, reduced: false) == Vec2(2, 0))

        // Default eased slide works identically and retimeWithTimes restarts on change.
        let eased = LoopSpec.slide(period: 0.5, from: Vec2(-1, 0), to: Vec2(3, 0))
        var track = LoopTrack.withTimes(eased, times: 1, now: 0.0)
        #expect(abs(track.offset(at: 0.25, reduced: false)!.x - 1.0) < 1e-5)
        #expect(!track.isActive(at: 0.5))
        #expect(track.offset(at: 0.5, reduced: false) == Vec2(3, 0))
        // Unchanged (spec, times) is a no-op.
        track.retimeWithTimes(spec: eased, times: 1, at: 1.0)
        #expect(!track.isActive(at: 1.0))
        // Changing times restarts from now.
        track.retimeWithTimes(spec: eased, times: 2, at: 1.0)
        #expect(track.isActive(at: 1.25))
        #expect(!track.isActive(at: 2.0))
        // Switching back to infinite resumes periodic wrapping.
        track.retimeWithTimes(spec: eased, times: nil, at: 2.0)
        #expect(!track.isFinite)
        #expect(track.times == nil)
        #expect(track.isActive(at: 10.0))

        // Non-slide loop kinds ignore `times`.
        let spin = LoopTrack.withTimes(LoopSpec.rotation(period: 1.0), times: 2, now: 0.0)
        #expect(!spin.isFinite)
        #expect(spin.times == nil)
        #expect(spin.isActive(at: 10.0))
        _ = once.offset(at: 3.0, reduced: false)
    }

    @Test("a_sequence_blends_translate_and_rotate_and_only_moving_ones_report_motion")
    func sequenceBlendsTranslateAndRotateAndOnlyMovingOnesReportMotion() {
        let shake: [Beat] = [
            Beat(at: 0.0),
            Beat(at: 0.1).translate(-4.0, 0.0).rotate(0.2).easing(.linear),
            Beat(at: 0.2).easing(.linear),
        ]
        let fade: [Beat] = [Beat(at: 0.0).opacity(0.0), Beat(at: 0.2)]
        let track = LoopTrack(spec: .sequence(MotionSequence(frames: shake)), now: 0.0)
        let (tr, turn) = track.motion(at: 0.05, reduced: false)!
        #expect(abs(tr.x + 2.0) < 1e-5 && tr.y == 0.0 && abs(turn - 0.1) < 1e-5)
        let atRest = track.motion(at: 0.5, reduced: false)
        #expect(atRest?.translate == .zero && atRest?.rotate == 0.0)
        #expect(LoopTrack(spec: .sequence(MotionSequence(frames: fade)), now: 0.0).motion(at: 0.1, reduced: false) == nil)

        // A one-shot sequence the element dropped lets go of its motion at once.
        var dropped = track
        dropped.setEnabled(false, at: 0.05)
        #expect(dropped.motion(at: 0.05, reduced: false) == nil)

        // So does a repeating one: the element's own springs take it home, not a cooling tail.
        var looping = LoopTrack(spec: .sequence(MotionSequence(frames: shake).repeating()), now: 0.0)
        #expect(looping.motion(at: 0.15, reduced: false) != nil)
        looping.setEnabled(false, at: 0.1)
        #expect(looping.motion(at: 0.15, reduced: false) == nil)
        looping.setEnabled(true, at: 0.2)
        #expect(looping.motion(at: 0.25, reduced: false) != nil)
    }

    @Test("releasing_sequence_returns_to_neutral_rest_when_not_playing_and_leaves_default_unchanged")
    func releasingSequenceReturnsToNeutralRestWhenNotPlayingAndLeavesDefaultUnchanged() {
        let flourish: [Beat] = [
            Beat(at: 0.0).opacity(0.4).scale(0.8).translate(-4.0, 2.0).rotate(-0.5),
            Beat(at: 0.4).opacity(0.6).scale(1.2).translate(8.0, -6.0).rotate(.pi).easing(.linear),
        ]
        let held = MotionSequence(frames: flourish).delay(0.2)
        let released = MotionSequence(frames: flourish).delay(0.2).release()
        // Default one-shot still rests at its last beat; release rests at neutral.
        #expect(held.rest() == flourish[1])
        let rest = released.rest()
        #expect(rest.opacity == 1.0 && rest.scale == 1.0 && rest.translate == .zero && rest.rotate == 0.0)
        #expect(released.moves)

        let spec = LoopSpec.sequence(released)
        var track = LoopTrack(spec: spec, now: 1.0)
        #expect(track.isFinite)
        // Before delay (CSS animation-fill-mode: none): neutral rest pose, asleep with one wake.
        #expect(track.pendingStart(at: 1.0) == 1.2)
        #expect(!track.isActive(at: 1.1))
        #expect(track.pose(at: 1.1, reduced: false) == rest)
        #expect(track.sample(at: 1.1, reduced: false) == 1.0)
        let mBefore = track.motion(at: 1.1, reduced: false)
        #expect(mBefore?.translate == .zero && mBefore?.rotate == 0.0)

        // At start and mid-play: active and sampling beats.
        #expect(track.isActive(at: 1.2))
        #expect(track.pose(at: 1.2, reduced: false) == flourish[0])
        let mid = track.pose(at: 1.4, reduced: false)!
        #expect(abs(mid.opacity - 0.5) < 1e-5 && abs(mid.scale - 1.0) < 1e-5)
        #expect(abs(mid.translate.x - 2.0) < 1e-5 && abs(mid.translate.y + 2.0) < 1e-5)
        #expect(abs(mid.rotate - (Float.pi - 0.5) * 0.5) < 1e-5)

        // Unchanged spec does not restart.
        track.retime(spec: spec, at: 1.4)
        #expect(track.pose(at: 1.4, reduced: false) == mid)

        // At and after end: inactive, phase rests at 1.0, pose returns to neutral.
        #expect(!track.isActive(at: 1.6))
        #expect(track.pendingStart(at: 1.6) == nil)
        #expect(track.phase(at: 1.6) == 1.0)
        #expect(track.pose(at: 1.6, reduced: false) == rest)
        #expect(track.sample(at: 1.6, reduced: false) == 1.0)
        let mAfter = track.motion(at: 1.6, reduced: false)
        #expect(mAfter?.translate == .zero && mAfter?.rotate == 0.0)

        // Reduce Motion rests immediately at neutral at any time.
        #expect(track.pose(at: 1.4, reduced: true) == rest)
        #expect(track.sample(at: 1.4, reduced: true) == 1.0)
        let mRed = track.motion(at: 1.4, reduced: true)
        #expect(mRed?.translate == .zero && mRed?.rotate == 0.0)

        // finish() lands immediately at neutral and stays done when re-enabled.
        var settled = LoopTrack(spec: spec, now: 1.0)
        settled.finish()
        #expect(!settled.isActive(at: 1.4))
        #expect(settled.pendingStart(at: 1.0) == nil)
        #expect(settled.pose(at: 1.4, reduced: false) == rest)
        settled.setEnabled(false, at: 1.4)
        settled.setEnabled(true, at: 1.5)
        #expect(!settled.isActive(at: 1.5))
        #expect(settled.pose(at: 1.5, reduced: false) == rest)

        // Cooling mid-play lets go, re-enabling before end resumes and still releases on end.
        var cooled = LoopTrack(spec: spec, now: 1.0)
        cooled.setEnabled(false, at: 1.3)
        #expect(!cooled.isActive(at: 1.3))
        #expect(cooled.pose(at: 1.3, reduced: false) == rest)
        #expect(cooled.motion(at: 1.3, reduced: false) == nil)
        cooled.setEnabled(true, at: 1.4)
        #expect(cooled.isActive(at: 1.4))
        #expect(abs(cooled.pose(at: 1.4, reduced: false)!.opacity - 0.5) < 1e-5)
        #expect(!cooled.isActive(at: 1.6))
        #expect(cooled.pose(at: 1.6, reduced: false) == rest)

        // Switching between hold and release restarts the finite track.
        track.retime(spec: LoopSpec.sequence(held), at: 2.0)
        #expect(track.pendingStart(at: 2.0) == 2.2)
        #expect(track.pose(at: 3.0, reduced: false) == flourish[1])
    }

    // MARK: - Scene & Store Compaction (scene/compact_tests.rs)

    @Test("shrink_to_live_compacts_unmounted_nodes_and_tracks_preserving_live_state")
    func shrinkToLiveCompactsUnmountedNodesAndTracksPreservingLiveState() {
        var scene = Scene()
        let root = NodeId(1)
        scene.insert(root, spec(0, 0, 900, 700), .initial)
        let kept = [NodeId(2), NodeId(3), NodeId(4)]
        for (i, id) in kept.enumerated() {
            scene.insert(id, spec(10, Float(i) * 30.0, 200, 24).parent(root), .initial)
        }
        for i in UInt64(0)..<2000 {
            let id = NodeId(100 + i)
            scene.insert(id, spec(0, Float(i) * 20.0, 800, 18).parent(root), .initial)
            scene.set(id, Props.OPACITY, 0.9)
        }
        _ = scene.frameAt(0.0)
        #expect(scene.count == 2004)
        #expect(scene.nodes.capacity >= 2004)

        // Unmount all 2000 temporary nodes and settle.
        for i in UInt64(0)..<2000 {
            scene.remove(NodeId(100 + i))
        }
        _ = scene.frameAt(1.0)
        #expect(scene.count == 4)
        let allKept = [root] + kept
        let before = allKept.map { ($0, scene.world($0), scene.presented($0)) }

        scene.shrinkToLive()
        #expect(scene.nodes.capacity <= 64, "nodes capacity shrank: \(scene.nodes.capacity)")
        #expect(scene.rests.capacity <= 64, "rests capacity shrank: \(scene.rests.capacity)")
        #expect(scene.free.isEmpty)
        #expect(scene.count == 4)

        // Live nodes keep identical geometry, presented state, and accept new animations cleanly.
        for (id, w, p) in before {
            #expect(scene.world(id) == w)
            #expect(scene.presented(id) == p)
        }
        scene.setFrame(kept[0], .fromXYWH(20, 40, 220, 28), LayoutAnim(Spring.snappy(duration: 0.25, extraBounce: 0.0)))
        let out = scene.frameAt(1.016)
        #expect(out.animating, "compacted live node still animates cleanly")

        // Calling shrinkToLive while animating does not drop active motion.
        scene.shrinkToLive()
        #expect(scene.store.isAnimatingAny)
    }

    @Test("shrink_to_live_is_idempotent_and_compacts_to_zero_live_nodes")
    func shrinkToLiveIsIdempotentAndHandlesZeroLiveNodes() {
        var scene = Scene()
        for i in UInt64(1)...200 {
            let id = NodeId(i)
            scene.insert(id, spec(0, Float(i), 20, 20), .initial)
            scene.set(id, Props.OPACITY, 0.5)
        }
        _ = scene.frameAt(0.0)
        for i in UInt64(1)...200 {
            scene.unmount(NodeId(i))
        }
        _ = scene.frameAt(0.1)
        scene.shrinkToLive()
        #expect(scene.isEmpty)
        #expect(scene.nodes.capacity == 0)
        #expect(scene.store.trackLen == 0)
        // Idempotent second call
        scene.shrinkToLive()
        #expect(scene.isEmpty)
        #expect(scene.nodes.capacity == 0)
    }

    // MARK: - Transition (transition_tests.rs)

    @Test("kit_rules_repairs_an_invalid_opacity_window")
    func kitRulesRepairsInvalidOpacityWindow() {
        func window(_ w: (Float, Float)) -> (Float, Float) {
            TransitionEffect(zeroOpacity: 0.0, opacityWindow: w).kitRules(removal: false).opacityWindow
        }
        #expect(window((.nan, 1.0)) == (0.0, 1.0))
        #expect(window((0.2, .infinity)) == (0.0, 1.0))
        #expect(window((-0.5, 1.5)) == (0.0, 1.0))
        #expect(window((0.8, 0.2)) == (0.0, 1.0))
        #expect(window((0.5, 0.5)) == (0.0, 1.0))
        #expect(window((0.3, 0.9)) == (0.3, 0.9))
    }

    @Test("a_fade_window_without_a_fade_shows_nothing")
    func fadeWindowWithoutFadeShowsNothing() {
        #expect(TransitionEffect(opacityWindow: (0.45, 1.0)).showsNothing)
        #expect(!TransitionEffect(zeroOpacity: 0.0, opacityWindow: (0.45, 1.0)).showsNothing)
    }

    @Test("fade_last_sets_removal_window_and_clamps_edge_inputs")
    func fadeLastSetsRemovalWindowAndClampsEdgeInputs() {
        let t = Transition.move(edge: .leading).fadeLast(0.01)
        #expect(t.insertion.opacityWindow == (0.0, 1.0))
        #expect(t.removal.opacityWindow == (0.0, 0.01))
        let rem = t.removal.kitRules(removal: true)
        #expect(rem.zeroOpacity == 0.0)
        #expect(rem.opacityWindow == (0.0, 0.01))

        let cases: [(Float, (Float, Float))] = [
            (0.0, (0.0, minOpacityWindow)),
            (-0.5, (0.0, minOpacityWindow)),
            (-.infinity, (0.0, minOpacityWindow)),
            (1e-6, (0.0, minOpacityWindow)),
            (0.25, (0.0, 0.25)),
            (1.0, (0.0, 1.0)),
            (2.5, (0.0, 1.0)),
            (.infinity, (0.0, 1.0)),
            (.nan, (0.0, 1.0)),
        ]
        for (input, expected) in cases {
            let built = Transition.move(edge: .leading).fadeLast(input)
            #expect(built.removal.opacityWindow == expected, "input \(input)")
            let ruled = built.removal.kitRules(removal: true)
            #expect(ruled.opacityWindow == expected, "kitRules for input \(input)")
            #expect(ruled.zeroOpacity == 0.0)
        }

        let combined = Transition.move(edge: .leading).fadeLast(0.01).combined(with: Transition.offset(x: 8.0, y: 0.0))
        #expect(combined.removal.opacityWindow == (0.0, 0.01))
        let asym = Transition.asymmetric(insertion: .opacity, removal: Transition.slide.fadeLast(0.02))
        #expect(asym.removal.opacityWindow == (0.0, 0.02))
    }

    // MARK: - ScenePhase (scene/phase_tests.rs)

    private func rollTransition() -> Transition {
        let t = Transition.roll(edge: .top)
        return Transition(
            insertion: t.insertion.kitRules(removal: false),
            removal: t.removal.kitRules(removal: true),
            popLayout: t.popLayout,
            springs: t.springs
        )
    }

    private func phaseOpacity(_ state: PresenceState, _ p: Float) -> Float {
        let (at0, at1) = state.pair
        return lerpFx(at0, at1, p).0
    }

    private func hasRetire(_ acts: [PhaseAct]) -> Bool {
        acts.contains { if case .retire = $0 { return true }; return false }
    }

    @Test("roll_exit_mid_entrance_keeps_opacity_continuous")
    func rollExitMidEntranceKeepsOpacityContinuous() {
        let t = rollTransition()
        var state = PresenceState.landed
        var gen: UInt32 = 0
        _ = stepPhase(state: &state, generation: &gen, event: .mount(ins: t.insertion, animate: true, entrance: .instant))
        for p: Float in [0.2, 0.5, 0.7, 0.95] {
            var s = state
            let before = phaseOpacity(s, p)
            _ = stepPhase(state: &s, generation: &gen, event: .exit(rem: t.removal, exit: .instant, p: p))
            #expect(s.isExiting)
            let after = phaseOpacity(s, p)
            #expect(abs(after - before) < 1e-4, "p \(p): \(before) -> \(after)")
        }
    }

    @Test("roll_revive_mid_exit_keeps_opacity_continuous")
    func rollReviveMidExitKeepsOpacityContinuous() {
        let t = rollTransition()
        var state = PresenceState.landed
        var gen: UInt32 = 0
        _ = stepPhase(state: &state, generation: &gen, event: .mount(ins: t.insertion, animate: false, entrance: .instant))
        _ = stepPhase(state: &state, generation: &gen, event: .exit(rem: t.removal, exit: .instant, p: 1.0))
        for p: Float in [0.35, 0.6, 0.9] {
            var s = state
            let before = phaseOpacity(s, p)
            _ = stepPhase(state: &s, generation: &gen, event: .revive(ins: t.insertion, entrance: .instant, p: p))
            #expect(s.isEntering)
            let after = phaseOpacity(s, p)
            #expect(abs(after - before) < 1e-4, "p \(p): \(before) -> \(after)")
        }
    }

    @Test("faded_retires_a_roll_exit_once_its_window_has_closed")
    func fadedRetiresRollExitOnceWindowHasClosed() {
        let t = rollTransition()
        var state = PresenceState.landed
        var gen: UInt32 = 0
        _ = stepPhase(state: &state, generation: &gen, event: .mount(ins: t.insertion, animate: false, entrance: .instant))
        _ = stepPhase(state: &state, generation: &gen, event: .exit(rem: t.removal, exit: .instant, p: 1.0))
        #expect(hasRetire(stepPhase(state: &state, generation: &gen, event: .faded(p: 0.29))))
        #expect(!hasRetire(stepPhase(state: &state, generation: &gen, event: .faded(p: 0.6))))
    }

    @Test("reduced_sample_keeps_a_stationary_crossfade_whole")
    func reducedSampleKeepsStationaryCrossfadeWhole() {
        let t = rollTransition()
        let ins = fxOf(t.insertion)
        let rem = fxOf(t.removal)
        for p: Float in [0.0, 0.1, 0.3, 0.5, 0.8, 1.0] {
            let incoming = sampleFx(ins, fxIdentity, p, reduced: true)
            let outgoing = sampleFx(rem, fxIdentity, 1.0 - p, reduced: true)
            #expect(abs(incoming.0 + outgoing.0 - 1.0) < 1e-6, "p \(p)")
            for k in 1..<11 {
                #expect(fxAt(incoming, k) == fxAt(fxIdentity, k))
            }
        }
    }

    @Test("lerp_fx_is_exact_at_both_ends")
    func lerpFxIsExactAtBothEnds() {
        var a = fxIdentity
        a.0 = 0.0
        for (lo, hi): (Float, Float) in [(0.45, 1.0), (0.0, 0.3), (1.0, 1.0), (0.5, 0.5)] {
            a.9 = lo
            a.10 = hi
            #expect(lerpFx(a, fxIdentity, 0.0).0 == 0.0)
            #expect(lerpFx(a, fxIdentity, 1.0).0 == 1.0)
        }
        a.9 = 0.45
        a.10 = 1.0
        #expect(lerpFx(a, fxIdentity, 0.4).0 == 0.0)
    }

    @Test("move_edge_fade_last_stays_opaque_across_travel_and_fades_at_end")
    func moveEdgeFadeLastStaysOpaqueAcrossTravelAndFadesAtEnd() {
        let t = Transition.move(edge: .leading).fadeLast(0.01)
        let ins = t.insertion.kitRules(removal: false)
        let rem = t.removal.kitRules(removal: true)

        var state = PresenceState.landed
        var gen: UInt32 = 0
        _ = stepPhase(state: &state, generation: &gen, event: .mount(ins: ins, animate: false, entrance: .instant))
        _ = stepPhase(state: &state, generation: &gen, event: .exit(rem: rem, exit: .instant, p: 1.0))

        for p: Float in [1.0, 0.9, 0.5, 0.1, 0.02, 0.01] {
            #expect(phaseOpacity(state, p) == 1.0, "expected full opacity across travel at p=\(p)")
            #expect(!hasRetire(stepPhase(state: &state, generation: &gen, event: .faded(p: p))))
        }

        var prev: Float = 1.0
        for p: Float in [0.009, 0.007, 0.005, 0.003, 0.001, 0.0] {
            let op = phaseOpacity(state, p)
            #expect(op.isFinite && op >= 0.0 && op <= 1.0)
            #expect(op < prev)
            prev = op
        }
        #expect(abs(phaseOpacity(state, 0.005) - 0.5) < 1e-6)
        #expect(phaseOpacity(state, 0.0) == 0.0)
        #expect(hasRetire(stepPhase(state: &state, generation: &gen, event: .faded(p: 0.0))))
    }

    @Test("fade_last_edge_inputs_never_produce_nan_or_divide_by_zero")
    func fadeLastEdgeInputsNeverProduceNaNOrDivideByZero() {
        for fraction: Float in [0.0, -0.5, -10.0, 1e-6, 0.01, 1.0, 2.0, .nan, .infinity, -.infinity] {
            let rem = Transition.move(edge: .leading).fadeLast(fraction).removal.kitRules(removal: true)
            let at0 = fxOf(rem)
            for p: Float in [0.0, 0.0005, 0.001, 0.005, 0.01, 0.5, 1.0] {
                let op = lerpFx(at0, fxIdentity, p).0
                #expect(op.isFinite && op >= 0.0 && op <= 1.0)
            }
            #expect(lerpFx(at0, fxIdentity, 0.0).0 == 0.0)
            #expect(lerpFx(at0, fxIdentity, 1.0).0 == 1.0)
            if fraction <= 0.0 {
                #expect(lerpFx(at0, fxIdentity, 0.01).0 == 1.0)
                #expect(lerpFx(at0, fxIdentity, 0.5).0 == 1.0)
            }
        }
    }

    @Test("scene_move_edge_fade_last_keeps_exit_opaque_until_leaving_footprint")
    func sceneMoveEdgeFadeLastKeepsExitOpaqueUntilLeavingFootprint() {
        var scene = Scene()
        let pane = NodeId(1)
        let rect = MotionRect.fromXYWH(0, 0, 200, 400)
        scene.setTransitionMotion(
            pane,
            enter: Curve.tween(duration: 0.2, easing: .linear),
            exit: Curve.tween(duration: 0.2, easing: .linear)
        )
        scene.insert(
            pane,
            NodeSpec(rect).transition(Transition.move(edge: .leading).fadeLast(0.01)),
            .initial
        )
        _ = scene.frameAt(0.0)

        scene.remove(pane)
        for t in [0.05, 0.10, 0.15, 0.19] {
            let out = scene.frameAt(t)
            let p = find(out.changed, pane)!
            #expect(p.opacity == 1.0, "pane must stay fully opaque while travelling at t=\(t)")
            #expect(p.rect.x < 0.0, "pane must be translating out through leading edge at t=\(t)")
            #expect(out.exited.isEmpty, "pane must not exit before leaving its footprint at t=\(t)")
        }

        let out = scene.frameAt(0.199)
        let p = find(out.changed, pane)!
        #expect(p.opacity > 0.0 && p.opacity < 1.0)

        let endOut = scene.frameAt(0.201)
        #expect(endOut.exited == [pane])
    }

    // MARK: - MotionTrace (trace_tests.rs)

    private func traceHeader() -> TraceHeader {
        TraceHeader(launch: "test", width: 200.0, height: 100.0, hz: 60.0, scale: 1.0)
    }

    private func parseJSON(_ line: String) -> [String: Any]? {
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return obj
    }

    @Test("keyed_churn_prunes_maps_and_never_reuses_retired_ids")
    func keyedChurnPrunesMapsAndNeverReusesRetiredIds() {
        let buf = SharedBuffer()
        let trace = MotionTrace.inMemory(header: traceHeader(), buffer: buf)
        var scene = Scene()
        scene.setTrace(trace)

        let root = NodeId(1)
        let pinned = NodeId(2)
        let toggle = NodeId(3)
        scene.insert(root, spec(0, 0, 20, 20), .initial)
        scene.traceName(root, "root")
        scene.traceNamespace(root, ("rune", "test"))
        scene.insert(pinned, spec(10, 0, 20, 20).parent(root), .initial)
        scene.traceName(pinned, "pinned")
        scene.traceNamespace(pinned, ("rune", "test"))

        var liveCounts: [Int] = []
        var toggleMounted = false
        var prevRow: NodeId? = nil

        for n in UInt64(0)..<128 {
            if let old = prevRow {
                scene.unmount(old)
                prevRow = nil
            }
            let row = NodeId(1000 + n)
            scene.insert(row, spec(20, Float(n), 20, 20).parent(root), .initial)
            scene.traceName(row, "row")
            scene.traceNamespace(row, ("rune", "test"))
            prevRow = row

            let wantToggle = (n / 16) % 2 == 0
            if wantToggle && !toggleMounted {
                scene.insert(toggle, spec(40, 0, 20, 20).parent(root), .initial)
                scene.traceName(toggle, "toggle")
                scene.traceNamespace(toggle, ("rune", "test"))
                toggleMounted = true
            } else if !wantToggle && toggleMounted {
                scene.unmount(toggle)
                toggleMounted = false
            }

            _ = scene.frameAt(Double(n) / 60.0)
            let live = scene.count
            let counts = trace.debugStateCounts
            #expect(counts.ids == live, "frame \(n): ids must track live nodes")
            #expect(counts.described == live, "frame \(n): described must track live nodes")
            #expect(counts.states == live, "frame \(n): states must track live nodes")
            #expect(counts.names == live, "frame \(n): names must track live nodes")
            #expect(counts.namespaces == live, "frame \(n): namespaces must track live nodes")
            liveCounts.append(live)
        }

        _ = scene.takeTrace()
        let lines = buf.contents().split(separator: "\n").map(String.init)
        let frames = Array(lines.dropFirst())
        #expect(frames.count == liveCounts.count)

        var live = Set<UInt32>()
        var retired = Set<UInt32>()
        var described = Set<UInt32>()
        var toggleIds = Set<UInt32>()

        for (n, line) in frames.enumerated() {
            let obj = parseJSON(line)!
            var frameMetas = Set<UInt32>()
            if let ms = obj["m"] as? [[String: Any]] {
                for m in ms {
                    let id = UInt32((m["id"] as! NSNumber).uint32Value)
                    let nm = m["nm"] as! String
                    let pv = (m["pv"] as? NSNumber).map { UInt32($0.uint32Value) }
                    #expect(!retired.contains(id), "frame \(n): retired id \(id) reused in m")
                    #expect(frameMetas.insert(id).inserted, "frame \(n): duplicate id \(id) in m")
                    if let pv {
                        #expect(!retired.contains(pv), "frame \(n): retired parent id \(pv) in m")
                    }
                    if nm == "toggle" {
                        toggleIds.insert(id)
                    }
                    described.insert(id)
                }
            }
            if let es = obj["e"] as? [[Any]] {
                for e in es {
                    let id = UInt32((e[0] as! NSNumber).uint32Value)
                    #expect(!retired.contains(id), "frame \(n): retired id \(id) reused in e")
                    #expect(described.contains(id), "frame \(n): id \(id) emitted in e before m")
                    live.insert(id)
                }
            }
            if let gs = obj["g"] as? [NSNumber] {
                for g in gs {
                    let id = UInt32(g.uint32Value)
                    #expect(live.remove(id) != nil, "frame \(n): id \(id) in g was not live")
                    #expect(retired.insert(id).inserted, "frame \(n): id \(id) retired twice")
                }
            }
            #expect(live.count == liveCounts[n], "frame \(n): live ids must match live nodes")
        }

        #expect(toggleIds.count == 4, "remounted toggle must get a fresh id each cycle: \(toggleIds)")
        #expect(retired.count == 127 + toggleIds.count)
        #expect(live.count == 3, "root, pinned, row-127")
    }

    @Test("unmounting_an_untraced_node_does_not_allocate_or_emit_a_phantom_id")
    func unmountingUntracedNodeDoesNotAllocateOrEmitPhantomId() {
        let buf = SharedBuffer()
        let trace = MotionTrace.inMemory(header: traceHeader(), buffer: buf)
        let ghost = NodeId(77)
        trace.name(ghost, "ghost")
        trace.namespace(ghost, ("rune", "test"))
        trace.frame(at: 0.0, presented: [], gone: [ghost])
        let counts = trace.debugStateCounts
        #expect(counts.ids == 0)
        #expect(counts.described == 0)
        #expect(counts.names == 0)
        #expect(counts.namespaces == 0)
        #expect(counts.nextId == 1)
        let lines = buf.contents().split(separator: "\n").map(String.init)
        #expect(!lines[1].contains("\"g\":"), "never-presented node must not emit g: \(lines[1])")
    }

    @Test("animated_exit_prunes_on_final_frame_and_remount_allocates_fresh_id")
    func animatedExitPrunesOnFinalFrameAndRemountAllocatesFreshId() {
        let buf = SharedBuffer()
        let trace = MotionTrace.inMemory(header: traceHeader(), buffer: buf)
        var scene = Scene()
        scene.setTrace(trace)

        let item = NodeId(42)
        scene.insert(item, spec(0, 0, 20, 20).transition(.opacity), .initial)
        scene.traceName(item, "toast")
        scene.traceNamespace(item, ("rune", "test"))
        _ = scene.frameAt(0.0)

        scene.remove(item)
        var t = 0.0
        while scene.contains(item) {
            t += 1.0 / 60.0
            _ = scene.frameAt(t)
        }
        let counts = trace.debugStateCounts
        #expect(counts.ids == 0)
        #expect(counts.described == 0)
        #expect(counts.states == 0)
        #expect(counts.names == 0)
        #expect(counts.namespaces == 0)

        t += 1.0 / 60.0
        scene.insert(item, spec(0, 0, 20, 20).transition(.opacity), .initial)
        scene.traceName(item, "toast")
        _ = scene.frameAt(t)
        _ = scene.takeTrace()

        let lines = buf.contents().split(separator: "\n").dropFirst().map(String.init)
        var toastMetaIds: [UInt32] = []
        var goneIds: [UInt32] = []
        for line in lines {
            let obj = parseJSON(line)!
            if let ms = obj["m"] as? [[String: Any]] {
                for m in ms where (m["nm"] as? String) == "toast" {
                    toastMetaIds.append(UInt32((m["id"] as! NSNumber).uint32Value))
                }
            }
            if let gs = obj["g"] as? [NSNumber] {
                for g in gs {
                    goneIds.append(UInt32(g.uint32Value))
                }
            }
        }
        #expect(toastMetaIds == [1, 2], "remount after animated exit must allocate a new monotonic id")
        #expect(goneIds == [1])
    }

    // MARK: - Cascade (tests/integration/cascade.rs)

    private func cascadeTree() -> Scene {
        var s = Scene()
        let parent = NodeId(1)
        let child = NodeId(2)
        let grandchild = NodeId(3)
        s.insert(parent, spec(10, 20, 200, 100), .initial)
        s.insert(child, spec(5, 6, 50, 40).parent(parent), .initial)
        s.insert(grandchild, spec(1, 2, 10, 10).parent(child), .initial)
        _ = s.frameAt(0.0)
        #expect(s.frameAt(1.0 / Self.hz).changed.isEmpty, "at rest")
        return s
    }

    private func walkScene(_ s: inout Scene, until: Double) -> [[Presented]] {
        var frames: [[Presented]] = []
        var t = 2.0 / Self.hz
        while t <= until + 1e-9 {
            frames.append(s.frameAt(t).changed)
            t += 1.0 / Self.hz
        }
        return frames
    }

    private func assertCascades(_ frames: [[Presented]], bits: UInt32, _ what: String) {
        let parentId = NodeId(1)
        let childId = NodeId(2)
        let grandchildId = NodeId(3)
        var seen = 0
        for (k, out) in frames.enumerated() {
            guard let parent = find(out, parentId) else {
                #expect(find(out, childId) == nil, "\(what): frame \(k) presents the child alone")
                continue
            }
            seen += 1
            for id in [childId, grandchildId] {
                let p = find(out, id)
                #expect(p != nil, "\(what): frame \(k) presents parent but not \(id)")
                if let p {
                    #expect((p.flags & TraceFlags.ancestorAnimated) != 0, "\(what): frame \(k) \(id)")
                }
            }
            if let child = find(out, childId) {
                let own = (parent.flags >> 8) & 0xff
                if own != 0 {
                    #expect(((child.flags >> 16) & own) == own, "\(what): frame \(k) child carries parent intent")
                    #expect((own & bits) != 0, "\(what): frame \(k) parent intent")
                }
            }
        }
        #expect(seen > 3, "\(what): the parent animated for \(seen) frames")
    }

    @Test("subtree_props_present_the_children_with_the_parent")
    func subtreePropsPresentChildrenWithParent() {
        let spring = Spring(duration: 0.3, bounce: 0.0)
        let parent = NodeId(1)
        let cases: [(String, UInt32, (inout Scene, Spring) -> Void)] = [
            ("offset", TraceIntent.position, { s, a in s.animate(parent, Props.OFFSET, to: Vec2(40, -12), spring: a) }),
            ("opacity", TraceIntent.opacity, { s, a in s.animate(parent, Props.OPACITY, to: 0.25, spring: a) }),
            ("scale", TraceIntent.size, { s, a in s.animate(parent, Props.UNIFORM_SCALE, to: 0.5, spring: a) }),
            ("rotation", TraceIntent.position, { s, a in s.animate(parent, Props.ROTATE, to: 0.7, spring: a) }),
            ("blur", TraceIntent.transition, { s, a in s.animate(parent, Props.BLUR_SCALAR, to: 8.0, spring: a) }),
            ("mask", TraceIntent.reveal, { s, a in s.animate(parent, Props.MASK, to: Sides(top: 4, right: 0, bottom: 4, left: 0), spring: a) }),
            ("frame", TraceIntent.position | TraceIntent.size, { s, a in s.setFrame(parent, .fromXYWH(60, 80, 240, 120), a) }),
        ]
        for (what, bits, start) in cases {
            var s = cascadeTree()
            start(&s, spring)
            let frames = walkScene(&s, until: 1.5)
            assertCascades(frames, bits: bits, what)
        }
    }

    @Test("a_moving_parent_carries_its_children")
    func movingParentCarriesItsChildren() {
        let parent = NodeId(1)
        let child = NodeId(2)
        var s = cascadeTree()
        let before = s.presented(child)!.rect
        s.animate(parent, Props.OFFSET, to: Vec2(40, -12), spring: Spring(duration: 0.3, bounce: 0.0))
        let frames = walkScene(&s, until: 2.0)
        var moved = false
        for out in frames {
            guard let p = find(out, parent), let c = find(out, child) else { continue }
            #expect(abs(c.rect.x - p.rect.x - 5.0) <= 0.5)
            #expect(abs(c.rect.y - p.rect.y - 6.0) <= 0.5)
            moved = moved || c.rect.x != before.x
        }
        #expect(moved)
        let after = s.presented(child)!.rect
        #expect(after.x == before.x + 40.0 && after.y == before.y - 12.0)
    }

    @Test("a_parent_fill_or_radius_presents_the_parent_alone")
    func parentFillOrRadiusPresentsParentAlone() {
        let parent = NodeId(1)
        let child = NodeId(2)
        let grandchild = NodeId(3)
        let cases: [(String, (inout Scene, Spring) -> Void)] = [
            ("fill", { s, a in s.animate(parent, Props.FILL, to: .rgba(0.2, 0.4, 0.9, 1.0), spring: a) }),
            ("radius", { s, a in s.animate(parent, Props.CORNERS, to: .all(12.0), spring: a) }),
            ("both", { s, a in
                s.animate(parent, Props.FILL, to: .rgba(0.9, 0.1, 0.1, 1.0), spring: a)
                s.animate(parent, Props.CORNERS, to: Corners(6, 6, 0, 0), spring: a)
            }),
        ]
        for (what, start) in cases {
            var s = cascadeTree()
            let childBefore = s.presented(child)!
            let grandchildBefore = s.presented(grandchild)!
            let parentBefore = s.presented(parent)!
            start(&s, Spring(duration: 0.3, bounce: 0.0))
            let frames = walkScene(&s, until: 2.0)
            let presentedCount = frames.filter { find($0, parent) != nil }.count
            #expect(presentedCount > 3, "\(what): the parent animates")
            for (k, out) in frames.enumerated() {
                #expect(find(out, child) == nil && find(out, grandchild) == nil, "\(what): frame \(k) presents the subtree")
                if let p = find(out, parent) {
                    #expect(p.rect == parentBefore.rect && p.opacity == parentBefore.opacity &&
                            p.transform == parentBefore.transform && p.anchor == parentBefore.anchor &&
                            p.blur == parentBefore.blur && p.mask == parentBefore.mask, "\(what): frame \(k)")
                }
            }
            #expect(s.presented(child) == childBefore, "\(what): child unchanged")
            #expect(s.presented(grandchild) == grandchildBefore, "\(what): grandchild unchanged")
            #expect(s.rest(child) == nil, "\(what): nothing moves the child")
            #expect(!s.frameAt(3.0).animating, "\(what): it settles")
        }
    }

    @Test("a_fill_beside_a_move_still_presents_the_subtree")
    func fillBesideMoveStillPresentsSubtree() {
        let spring = Spring(duration: 0.3, bounce: 0.0)
        let parent = NodeId(1)
        let child = NodeId(2)
        let grandchild = NodeId(3)

        var s = cascadeTree()
        s.animate(parent, Props.FILL, to: .rgba(0.2, 0.4, 0.9, 1.0), spring: spring)
        _ = s.frameAt(2.0 / Self.hz)
        s.animate(parent, Props.OFFSET, to: Vec2(0, 30), spring: spring)
        let frames = walkScene(&s, until: 1.5)
        assertCascades(frames, bits: TraceIntent.position, "fill and offset")

        // A frame set while the fill runs moves the subtree in the frame it's set.
        var s2 = cascadeTree()
        s2.animate(parent, Props.FILL, to: .rgba(0.2, 0.4, 0.9, 1.0), spring: spring)
        _ = s2.frameAt(2.0 / Self.hz)
        s2.setFrame(parent, .fromXYWH(30, 20, 200, 100), .instant)
        let out = s2.frameAt(3.0 / Self.hz)
        let c = find(out.changed, child)!
        #expect(c.rect.x == 35.0)
        #expect(find(out.changed, grandchild) != nil)
    }

    @Test("a_child_fill_presents_the_child_alone")
    func childFillPresentsChildAlone() {
        let parent = NodeId(1)
        let child = NodeId(2)
        let grandchild = NodeId(3)
        var s = cascadeTree()
        s.animate(child, Props.FILL, to: .rgba(0.2, 0.4, 0.9, 1.0), spring: Spring(duration: 0.3, bounce: 0.0))
        let frames = walkScene(&s, until: 1.5)
        #expect(frames.filter { find($0, child) != nil }.count > 3)
        for out in frames {
            #expect(find(out, parent) == nil && find(out, grandchild) == nil)
        }
    }

    // MARK: - Presence Draw (tests/integration/presence_draw.rs)

    private func drawSpec(_ transition: Transition) -> NodeSpec {
        let sp = SpringPair(enter: Spring(duration: 0.4, bounce: 0.0), exit: Spring(duration: 0.4, bounce: 0.0))
        return NodeSpec(.fromXYWH(0, 0, 120, 40)).transition(transition.springs(sp))
    }

    private func primedScene() -> Scene {
        var s = Scene()
        s.insert(NodeId(9), spec(0, 0, 10, 10), .initial)
        _ = s.frameAt(0.0)
        return s
    }

    private func stepRange(_ s: inout Scene, from: Double, until: Double) -> Double {
        var t = from
        while t + 1.0 / Self.hz <= until + 1e-9 {
            t += 1.0 / Self.hz
            _ = s.frameAt(t)
        }
        return t
    }

    private func reverseDraw(_ s: inout Scene, _ id: NodeId, _ transition: Transition, from: Double) -> Double {
        let t = stepRange(&s, from: from, until: from + 0.1)
        let p = s.store.sample(id, Props.PRESENCE)!
        #expect(p > 0.1 && p < 0.9)
        let before = find(s.frameAt(t).changed, id)!
        s.remove(id)
        let after = find(s.frameAt(t).changed, id)!
        #expect(abs(before.draw - after.draw) < 1e-4, "draw jumped \(before.draw) -> \(after.draw)")
        #expect(abs(before.opacity - after.opacity) < 1e-4, "opacity jumped \(before.opacity) -> \(after.opacity)")
        if case .exiting = after.phase {} else { Issue.record("expected exiting phase") }
        return t
    }

    private func reviveDraw(_ s: inout Scene, _ id: NodeId, _ transition: Transition, from: Double) {
        let t = stepRange(&s, from: from, until: from + 0.1)
        let p = s.store.sample(id, Props.PRESENCE)!
        #expect(p > 0.1 && p < 0.9)
        let before = find(s.frameAt(t).changed, id)!
        s.insert(id, drawSpec(transition), .animated)
        let after = find(s.frameAt(t).changed, id)!
        #expect(abs(before.draw - after.draw) < 1e-4, "revive draw jumped \(before.draw) -> \(after.draw)")
        #expect(abs(before.opacity - after.opacity) < 1e-4, "revive opacity jumped \(before.opacity) -> \(after.opacity)")
        #expect(after.phase == .entering)
        _ = stepRange(&s, from: t, until: t + 2.0)
        let rest = s.presented(id)!
        #expect(rest.phase == .present && rest.draw == 1.0 && rest.opacity == 1.0)
    }

    @Test("an_entrance_removed_mid_flight_keeps_its_drawing")
    func entranceRemovedMidFlightKeepsItsDrawing() {
        let id = NodeId(1)
        for transition in [
            Transition.asymmetric(insertion: .draw, removal: .opacity),
            Transition.asymmetric(insertion: .opacity, removal: .draw),
            Transition.draw,
            Transition.push(from: .bottom).combined(with: .draw),
        ] {
            var s = primedScene()
            s.insert(id, drawSpec(transition), .animated)
            _ = reverseDraw(&s, id, transition, from: 0.0)
        }
    }

    @Test("an_exit_from_an_entrance_that_never_played_revives_with_its_drawing")
    func exitFromUnplayedEntranceRevivesWithItsDrawing() {
        let id = NodeId(1)
        for transition in [Transition.draw, Transition.asymmetric(insertion: .draw, removal: .opacity)] {
            var s = primedScene()
            s.insertDelayed(id, drawSpec(transition), .animated, delay: 0.5)
            _ = s.frameAt(0.0)
            s.remove(id)
            reviveDraw(&s, id, transition, from: 0.0)
        }
    }

    @Test("an_entrance_turned_round_twice_keeps_its_drawing")
    func entranceTurnedRoundTwiceKeepsItsDrawing() {
        let id = NodeId(1)
        for transition in [
            Transition.asymmetric(insertion: .draw, removal: .opacity),
            Transition.asymmetric(insertion: .opacity, removal: .draw),
        ] {
            var s = primedScene()
            s.insert(id, drawSpec(transition), .animated)
            let t = reverseDraw(&s, id, transition, from: 0.0)
            reviveDraw(&s, id, transition, from: t)
        }
    }

    // MARK: - Scene Integration (tests/integration/scene.rs)

    @Test("a_bottom_riding_child_stays_pinned_while_parent_grows_upward")
    func bottomRidingChildStaysPinnedWhileParentGrowsUpward() {
        let (root, panel, field, exiting) = (NodeId(1), NodeId(2), NodeId(3), NodeId(4))
        var s = Scene()
        s.insert(root, spec(0, 0, 400, 90), .initial)
        s.insert(panel, spec(0, 0, 400, 90).parent(root), .initial)
        s.insert(field, spec(0, 40, 400, 50).parent(panel), .initial)
        s.insert(exiting, spec(0, 0, 400, 40).parent(panel), .initial)
        s.setRideVertical(panel, 1.0)
        s.setRideVertical(field, 1.0)
        s.setRideVertical(exiting, 1.0)
        #expect(s.rideVertical(field) == 1.0)
        #expect(s.rideVertical(root) == 0.0)
        _ = s.frameAt(0.0)

        // Grow root & panel upward by +160 while keeping bottom pinned at y=250 in scene space.
        s.translateRootY(root, 160.0)
        s.setFrame(root, .fromXYWH(0, 0, 400, 250), Spring(duration: 0.3, bounce: 0.0))
        s.setFrame(panel, .fromXYWH(0, 0, 400, 250), Spring(duration: 0.3, bounce: 0.0))
        s.setFrame(field, .fromXYWH(0, 200, 400, 50), Spring(duration: 0.3, bounce: 0.0))
        s.remove(exiting)

        #expect(!s.store.isAnimating(field, Props.FRAME), "field kept its distance to the bottom")
        for step in 0..<30 {
            let t = Double(step) / Self.hz
            _ = s.frameAt(t)
            let rootR = s.presented(root)!.rect
            let fieldR = s.presented(field)!.rect
            #expect(abs(rootR.y + rootR.height - 250.0) < 1e-2, "step \(step): root bottom drifted: \(rootR)")
            #expect(fieldR == .fromXYWH(0, 200, 400, 50), "step \(step): field slid: \(fieldR)")
            #expect(s.rest(field) == nil, "step \(step): stationary bottom-riding child reports no rest delta")
            if let ex = s.presented(exiting) {
                #expect(ex.rect == .fromXYWH(0, 160, 400, 40), "step \(step): exiting row kept distance to field: \(ex.rect)")
            }
        }
    }

    @Test("exiting_tracks_nodes_leaving_across_exit_revive_unmount_and_slot_reuse")
    func exitingTracksNodesLeavingAcrossExitReviveUnmountAndSlotReuse() {
        var s = Scene()
        let (p, c, other, reused) = (NodeId(1), NodeId(2), NodeId(3), NodeId(4))
        s.insert(p, spec(0, 0, 100, 40), .initial)
        s.insert(c, spec(0, 0, 40, 20).parent(p), .initial)
        s.insert(other, spec(0, 50, 100, 40), .animated)
        _ = s.frameAt(0.0)
        #expect(s.exiting.isEmpty)

        // Removing adds the node once; duplicate remove does not duplicate it.
        s.remove(c)
        s.remove(c)
        #expect(s.exiting == [c])

        // Reviving mid-exit removes it immediately.
        _ = s.frameAt(0.05)
        s.insert(c, spec(0, 0, 40, 20).parent(p), .animated)
        #expect(s.exiting.isEmpty)

        // Landing an exiting node via Mount.initial removes it immediately.
        s.remove(c)
        #expect(s.exiting == [c])
        s.insert(c, spec(0, 0, 40, 20).parent(p), .initial)
        #expect(s.exiting.isEmpty)

        // Unmounting a parent drops both the parent and any exiting child from exiting.
        s.remove(c)
        s.remove(p)
        #expect(s.exiting.sorted { $0.rawValue < $1.rawValue } == [p, c])
        s.unmount(p)
        #expect(s.exiting.isEmpty)

        // Reusing a freed slot does not resurrect stale exiting state.
        s.insert(reused, spec(0, 0, 60, 20), .initial)
        _ = s.frameAt(0.1)
        #expect(s.exiting.isEmpty)

        // An exit that plays out to completion clears itself when retired.
        s.remove(reused)
        #expect(s.exiting == [reused])
        var t = 0.1
        while t < 3.0 && s.contains(reused) {
            t += 1.0 / Self.hz
            _ = s.frameAt(t)
        }
        #expect(!s.contains(reused))
        #expect(s.exiting.isEmpty)
    }

    @Test("transition_motion_drives_enter_exit_revive_and_respects_reduced_motion")
    func transitionMotionDrivesEnterExitReviveAndRespectsReducedMotion() {
        var s = Scene()
        let id = NodeId(101)
        let tr = Transition.opacity

        // Timed linear enter (0.4 s) and exit (0.2 s).
        s.setTransitionMotion(id, enter: Curve.linear(0.4), exit: Curve.linear(0.2))
        s.insert(id, spec(0, 0, 80, 40).transition(tr), .animated)
        _ = s.frameAt(0.0)
        #expect(s.presented(id)!.opacity < 0.01)

        _ = s.frameAt(0.2)
        let midEnter = s.presented(id)!.opacity
        #expect(abs(midEnter - 0.5) < 0.05)

        _ = s.frameAt(0.41)
        #expect(abs(s.presented(id)!.opacity - 1.0) < 1e-4)
        #expect(s.phase(id) == .present)

        // Exit runs on the 0.2 s linear curve.
        s.remove(id)
        _ = s.frameAt(0.51)
        let midExit = s.presented(id)!.opacity
        #expect(abs(midExit - 0.5) < 0.08)

        // Reviving mid-exit uses the custom enter curve (0.4 s linear; settles at 0.51 + 0.4 = 0.91).
        s.insert(id, spec(0, 0, 80, 40).transition(tr), .animated)
        _ = s.frameAt(0.81)
        let midRevive = s.presented(id)!.opacity
        #expect(abs(midRevive - 0.75) < 0.08)
        _ = s.frameAt(0.95)
        #expect(s.phase(id) == .present)

        // Clearing reverts to Transition.springs on the next exit, and removing cleans up.
        s.clearTransitionMotion(id)
        s.setTransition(id, Transition.opacity.springs(SpringPair(enter: Spring(duration: 0.3, bounce: 0.0), exit: .none)))
        s.remove(id)
        _ = s.frameAt(1.01)
        #expect(!s.contains(id))

        // Anim.instant stays instant even under Reduce Motion.
        let instantId = NodeId(102)
        s.setReducedMotion(true)
        s.setTransitionMotion(instantId, enter: Anim<Float>.instant, exit: Anim<Float>.instant)
        s.insert(instantId, spec(0, 0, 80, 40).transition(tr), .animated)
        _ = s.frameAt(1.05)
        #expect(abs(s.presented(instantId)!.opacity - 1.0) < 1e-4)
        #expect(s.phase(instantId) == .present)
        s.remove(instantId)
        _ = s.frameAt(1.06)
        #expect(!s.contains(instantId))

        // A long timed curve reduces to REDUCED_FADE (~0.18 s) under Reduce Motion.
        let reducedId = NodeId(103)
        s.setTransitionMotion(reducedId, enter: Curve.linear(2.0), exit: Curve.linear(2.0))
        s.insert(reducedId, spec(0, 0, 80, 40).transition(tr), .animated)
        _ = s.frameAt(1.06)
        _ = s.frameAt(1.30)
        #expect(s.phase(reducedId) == .present)
    }

    @Test("reduced_motion_instant_match_geometry_and_zero_tween_transition_add_no_fade")
    func reducedMotionInstantMatchGeometryAndZeroTweenTransitionAddNoFade() {
        var s = Scene()
        s.setReducedMotion(true)
        s.insert(NodeId(1), spec(0, 0, 10, 10), .initial)
        _ = s.frameAt(0.0)

        // Zero-duration timed transition must stay instant under Reduce Motion.
        let id = NodeId(200)
        s.setTransitionMotion(id, enter: Curve.linear(0.0), exit: Curve.linear(0.0))
        s.insert(id, spec(0, 0, 80, 40).transition(.opacity), .animated)
        let out = s.frameAt(0.1)
        #expect(!out.animating)
        #expect(s.phase(id) == .present)
        #expect(s.presented(id)!.opacity == 1.0)
        s.remove(id)
        let out2 = s.frameAt(0.2)
        #expect(!out2.animating)
        #expect(!s.contains(id))

        // matchGeometry with an instant LayoutAnim must not gain a crossfade under Reduce Motion.
        let (from, to) = (NodeId(201), NodeId(202))
        s.insert(from, spec(0, 0, 60, 30), .initial)
        _ = s.frameAt(0.3)
        s.insert(to, spec(120, 40, 100, 50), .initial)
        s.matchGeometry(from, to, .instant)
        let out3 = s.frameAt(0.3)
        #expect(!out3.animating)
        #expect(!s.contains(from))
        #expect(s.phase(to) == .present)
        #expect(s.presented(to)!.opacity == 1.0)
        #expect(s.presented(to)!.rect == .fromXYWH(120, 40, 100, 50))
    }

    @Test("match_geometry_accounts_for_own_offset_on_source_target_and_rematch")
    func matchGeometryAccountsForOwnOffsetOnSourceTargetAndRematch() {
        func close(_ a: MotionRect, _ b: MotionRect, _ tol: Float) -> Bool {
            abs(a.x - b.x) < tol && abs(a.y - b.y) < tol && abs(a.width - b.width) < tol && abs(a.height - b.height) < tol
        }

        // 1. Source own offset + target own offset.
        var s = Scene()
        let (a, b, c) = (NodeId(1), NodeId(2), NodeId(3))
        s.insert(a, spec(0, 0, 40, 40), .initial)
        s.set(a, Props.OFFSET, Vec2(30, 20))
        _ = s.frameAt(0.0)
        #expect(s.presented(a)!.rect == .fromXYWH(30, 20, 40, 40))

        s.insert(b, spec(200, 100, 40, 40), .initial)
        s.set(b, Props.OFFSET, Vec2(-50, 40))
        s.matchGeometry(a, b, LayoutAnim(MotionTokens.REFLOW).screen())
        _ = s.frameAt(0.001)
        let first = s.presented(b)!.rect
        #expect(close(first, .fromXYWH(30, 20, 40, 40), 1.0))
        #expect(s.samplingError().maxDevicePxError < 0.05)

        // 2. Mid-flight re-match from b (which has own offset) to c (which also has own offset).
        var t = 0.001
        for _ in 0..<12 {
            t += 1.0 / 120.0
            _ = s.frameAt(t)
            #expect(s.samplingError().maxDevicePxError < 0.05)
        }
        let mid = s.presented(b)!.rect
        s.insert(c, spec(100, 200, 40, 40), .initial)
        s.set(c, Props.OFFSET, Vec2(15, -25))
        s.matchGeometryFromFlight(b, c, delta: [0, 0, 0, 0], radiusScale: 1.0, LayoutAnim(MotionTokens.REFLOW).screen())
        t += 0.001
        _ = s.frameAt(t)
        let after = s.presented(c)!.rect
        #expect(close(after, mid, 2.0))

        // 3. Lands cleanly at target's layout + own offset (applied once), with pathLead nil at rest.
        for _ in 0..<240 {
            t += 1.0 / 120.0
            _ = s.frameAt(t)
        }
        #expect(s.presented(c)!.rect == .fromXYWH(115, 175, 40, 40))
        #expect(s.pathLead(c) == nil)

        // 4. Target offset set after matchGeometry (the live_offset latch order) still applies only at destination.
        var s2 = Scene()
        let (from, to) = (NodeId(10), NodeId(11))
        s2.insert(from, spec(0, 0, 40, 40), .initial)
        _ = s2.frameAt(0.0)
        s2.insert(to, spec(200, 100, 40, 40), .initial)
        s2.matchGeometry(from, to, LayoutAnim(MotionTokens.REFLOW).screen())
        s2.set(to, Props.OFFSET, Vec2(-50, 40))
        _ = s2.frameAt(0.001)
        let first2 = s2.presented(to)!.rect
        #expect(close(first2, .fromXYWH(0, 0, 40, 40), 1.0))
        _ = s2.frameAt(2.0)
        #expect(s2.presented(to)!.rect == .fromXYWH(150, 140, 40, 40))
    }

    @Test("screen_travel_preserves_own_offset_on_entry_and_exit")
    func screenTravelPreservesOwnOffsetOnEntryAndExit() {
        var s = Scene()
        let n = NodeId(1)
        s.insert(n, spec(0, 0, 40, 40), .initial)
        s.set(n, Props.OFFSET, Vec2(30, 20))
        _ = s.frameAt(0.0)
        #expect(s.presented(n)!.rect == .fromXYWH(30, 20, 40, 40))

        s.setFrame(n, .fromXYWH(200, 100, 40, 40), LayoutAnim(MotionTokens.REFLOW).screen())
        _ = s.frameAt(0.001)
        let r = s.presented(n)!.rect
        #expect(abs(r.x - 30.0) < 1.0 && abs(r.y - 20.0) < 1.0)
        #expect(s.samplingError().maxDevicePxError < 0.05)

        // Leave screen travel mid-flight back to parent space without jumping.
        _ = s.frameAt(0.1)
        let before = s.presented(n)!.rect
        s.setFrame(n, .fromXYWH(100, 50, 40, 40), LayoutAnim(MotionTokens.REFLOW))
        _ = s.frameAt(0.101)
        let after = s.presented(n)!.rect
        #expect(abs(after.x - before.x) < 2.0 && abs(after.y - before.y) < 2.0)
        _ = s.frameAt(3.0)
        #expect(s.presented(n)!.rect == .fromXYWH(130, 70, 40, 40))
    }

    @Test("match_geometry_blends_own_rotation_along_shortest_arc_and_rematches")
    func matchGeometryBlendsOwnRotationAlongShortestArcAndRematches() {
        func angleDiff(_ a: Float, _ b: Float) -> Float {
            abs(shortestAngleDelta(from: a, to: b))
        }

        // 1. Both rotated (0.3 -> 0.9) and mid-flight re-match to 1.2.
        var s = Scene()
        let (a, b, c) = (NodeId(1), NodeId(2), NodeId(3))
        s.insert(a, spec(0, 0, 40, 40), .initial)
        s.set(a, Props.ROTATE, 0.3)
        _ = s.frameAt(0.0)
        #expect(abs(s.presented(a)!.transform.rot - 0.3) < 1e-5)

        s.insert(b, spec(200, 100, 40, 40), .initial)
        s.set(b, Props.ROTATE, 0.9)
        s.matchGeometry(a, b, LayoutAnim(MotionTokens.REFLOW).screen())
        _ = s.frameAt(0.001)
        #expect(angleDiff(s.presented(b)!.transform.rot, 0.3) < 0.02)

        var t = 0.001
        for _ in 0..<15 {
            t += 1.0 / 120.0
            _ = s.frameAt(t)
        }
        let midRot = s.presented(b)!.transform.rot
        #expect(midRot > 0.4 && midRot < 0.85)

        s.insert(c, spec(100, 200, 40, 40), .initial)
        s.set(c, Props.ROTATE, 1.2)
        s.matchGeometryFromFlight(b, c, delta: [0, 0, 0, 0], radiusScale: 1.0, LayoutAnim(MotionTokens.REFLOW).screen())
        t += 0.001
        _ = s.frameAt(t)
        #expect(angleDiff(s.presented(c)!.transform.rot, midRot) < 0.03)
        _ = s.frameAt(t + 3.0)
        #expect(abs(s.presented(c)!.transform.rot - 1.2) < 1e-4)

        // 2. Shortest arc wrap-around across +/-PI (3.0 -> -3.0) never passes near 0.
        var s2 = Scene()
        let (a2, b2) = (NodeId(10), NodeId(11))
        s2.insert(a2, spec(0, 0, 40, 40), .initial)
        s2.set(a2, Props.ROTATE, 3.0)
        _ = s2.frameAt(0.0)
        s2.insert(b2, spec(200, 100, 40, 40), .initial)
        s2.set(b2, Props.ROTATE, -3.0)
        s2.matchGeometry(a2, b2, LayoutAnim(MotionTokens.REFLOW).screen())
        for k in 1..<200 {
            _ = s2.frameAt(Double(k) / 120.0)
            let r = s2.presented(b2)!.transform.rot
            #expect(angleDiff(r, .pi) < 0.35, "frame \(k): took long arc: \(r)")
        }

        // 3. Late target rotation (live_rotation latch order) and same-rect pathLead hold.
        var s3 = Scene()
        let (a3, b3) = (NodeId(20), NodeId(21))
        s3.insert(a3, spec(0, 0, 40, 40), .initial)
        _ = s3.frameAt(0.0)
        s3.insert(b3, spec(0, 0, 40, 40), .initial)
        s3.matchGeometry(a3, b3, LayoutAnim(MotionTokens.REFLOW).screen())
        s3.set(b3, Props.ROTATE, 0.8)
        _ = s3.frameAt(0.001)
        #expect(s3.presented(b3)!.transform.rot < 0.05)
        #expect(s3.pathLead(b3) == nil)
        _ = s3.frameAt(3.0)
        #expect(abs(s3.presented(b3)!.transform.rot - 0.8) < 1e-4)
    }

    @Test("match_geometry_scaled_records_handover_scales_radius_and_reports_path_end")
    func matchGeometryScaledRecordsHandoverScalesRadiusAndReportsPathEnd() {
        var s = Scene()
        let (from, to) = (NodeId(1), NodeId(2))
        s.insert(from, spec(10, 20, 40, 30).radius(8.0), .initial)
        _ = s.frameAt(0.0)
        s.insert(to, spec(200, 150, 80, 60).radius(4.0), .initial)
        s.matchGeometryScaled(from, to, scale: 2.0, anchor: Vec2(10, 20), anchorTo: Vec2(50, 60), offset: .zero, LayoutAnim(MotionTokens.REFLOW).screen())

        let handovers = s.takeHandovers()
        #expect(handovers.count == 1)
        #expect(handovers[0] == Handover(from: from, to: to, start: .fromXYWH(50, 60, 80, 60), end: .fromXYWH(200, 150, 80, 60)))
        #expect(s.takeHandovers().isEmpty)
        #expect(s.pathEnd(to) == .fromXYWH(200, 150, 80, 60))

        _ = s.frameAt(0.0)
        let p = s.presented(to)!
        #expect(abs(p.corners.topLeft - 16.0) < 0.5, "radius starts scaled by 2x")
        _ = s.frameAt(3.0)
        #expect(s.pathEnd(to) == nil)
        #expect(s.presented(to)!.rect == .fromXYWH(200, 150, 80, 60))
    }

    // MARK: - AnimationStore Integration (tests/integration/store.rs)

    @Test("empty_keyframes_are_a_no_op")
    func emptyKeyframesAreANoOp() {
        let empty = Keyframes<Float>()
        #expect(empty.isEmpty)

        // First call on a fresh property: returns nil, does not trap or create a track.
        var s = AnimationStore()
        #expect(s.playKeyframes(N, X, empty) == nil)
        #expect(!s.has(N, X))
        #expect(s.trackLen == 0)
        #expect(s.activeLen == 0)

        // Non-empty keyframes create/play a track and return its TrackId.
        s.set(N, X, 0.0)
        let kf = Keyframes<Float>().linear(10.0, duration: 0.2).linear(20.0, duration: 0.2)
        #expect(!kf.isEmpty)
        let id = s.playKeyframes(N, X, kf)!
        #expect(s.trackId(N, X) == id)
        s.tickAt(0.1)
        let epochBefore = s.epoch(id)
        #expect(abs(s.get(N, X)! - 5.0) < 1e-3)

        // Later call on an existing animating property: returns nil and leaves the track untouched.
        #expect(s.playKeyframes(N, X, empty) == nil)
        #expect(s.trackId(N, X) == id)
        #expect(s.epoch(id) == epochBefore)
        #expect(s.isAnimating(N, X))
        s.tickAt(0.4)
        #expect(abs(s.get(N, X)! - 20.0) < 1e-3)

        // Reduced motion behaves the same.
        var r = AnimationStore()
        r.setReducedMotion(true)
        #expect(r.playKeyframes(N, X, empty) == nil)
        #expect(!r.has(N, X))
        #expect(r.playKeyframes(N, X, kf) != nil)
    }

    @Test("is_lane_animating_tracks_individual_lanes_and_delays")
    func isLaneAnimatingTracksIndividualLanesAndDelays() {
        var s = AnimationStore()
        s.set(N, Props.FRAME, .fromXYWH(10, 20, 100, 50))
        s.animate(N, Props.FRAME, to: .fromXYWH(10, 20, 200, 50), anim: Anim(spring: MotionTokens.SETTLE))
        #expect(s.isAnimating(N, Props.FRAME))
        #expect(!s.isLaneAnimating(N, Props.FRAME, lane: 0))
        #expect(!s.isLaneAnimating(N, Props.FRAME, lane: 1))
        #expect(s.isLaneAnimating(N, Props.FRAME, lane: 2))
        #expect(!s.isLaneAnimating(N, Props.FRAME, lane: 3))
        #expect(!s.isLaneAnimating(N, Props.FRAME, lane: 4))

        // Delayed lane reports animating while waiting, then clears once settled.
        s.animate(N, Props.FRAME, to: .fromXYWH(10, 20, 200, 120), anim: Anim(spring: MotionTokens.SETTLE, delay: 0.2))
        #expect(s.isLaneAnimating(N, Props.FRAME, lane: 3))
        s.tickAt(5.0)
        #expect(!s.isAnimating(N, Props.FRAME))
        for lane in 0..<4 {
            #expect(!s.isLaneAnimating(N, Props.FRAME, lane: lane))
        }
    }

    @Test("is_moving_excludes_waiting_and_frozen_tracks")
    func isMovingExcludesWaitingAndFrozenTracks() {
        var s = AnimationStore()
        s.set(N, Props.PRESENCE, 0.0)
        // Waiting on a delayed start: isAnimating is true, isMoving is false.
        s.animate(N, Props.PRESENCE, to: 1.0, anim: Anim(spring: MotionTokens.SETTLE, delay: 0.25))
        #expect(s.isAnimating(N, Props.PRESENCE))
        #expect(!s.isMoving(N, Props.PRESENCE))
        // Once delay elapses, track becomes due / moving.
        s.setTime(0.25)
        #expect(s.isMoving(N, Props.PRESENCE))
        s.tick()
        #expect(s.isMoving(N, Props.PRESENCE))
        // Frozen node clock: isAnimating is true, isMoving is false.
        s.setNodeTimeScale(N, 0.0)
        #expect(s.isAnimating(N, Props.PRESENCE))
        #expect(!s.isMoving(N, Props.PRESENCE))
        // Resumed and settled: both false.
        s.setNodeTimeScale(N, 1.0)
        s.tickAt(5.0)
        #expect(!s.isAnimating(N, Props.PRESENCE))
        #expect(!s.isMoving(N, Props.PRESENCE))
    }

    @Test("reduced_motion_leaves_zero_duration_curves_and_keyframes_instant")
    func reducedMotionLeavesZeroDurationCurvesAndKeyframesInstant() {
        for cls in [PropClass.opacity, .color, .presence] {
            #expect(cls.forReducedMotion(.linear(0.0)) == .instant)
            #expect(cls.forReducedMotion(.tween(duration: 0.0, easing: .easeOut)) == .instant)
            #expect(cls.forReducedMotion(.easeInOut(0.0)) == .instant)
            #expect(cls.forReducedMotion(.spring(.none)) == .instant)
            #expect(cls.forReducedMotion(.hermite(duration: 0.0, endVelocity: 0.0)) == .instant)
        }

        var s = AnimationStore()
        s.setReducedMotion(true)
        s.set(N, Props.OPACITY, 0.0)
        s.animate(N, Props.OPACITY, to: 1.0, anim: Anim(curve: .linear(0.0)))
        s.tickAt(0.0)
        #expect(s.get(N, Props.OPACITY) == 1.0)
        #expect(!s.isAnimating(N, Props.OPACITY))

        s.set(N, Props.FILL, MotionColor.hex(0xff0000))
        s.animate(N, Props.FILL, to: MotionColor.hex(0x0000ff), anim: Anim(curve: .tween(duration: 0.0, easing: .easeInOut)))
        s.tickAt(0.0)
        let fill = s.get(N, Props.FILL)!
        #expect(abs(fill.b - 1.0) < 1e-3 && fill.r < 1e-3)
        #expect(!s.isAnimating(N, Props.FILL))

        // Instant keyframes (moveTo / 0 s segments) must not gain a reduced-motion fade.
        s.set(N, Props.OPACITY, 0.0)
        s.playKeyframes(N, Props.OPACITY, Keyframes<Float>().moveTo(1.0))
        s.tickAt(0.0)
        #expect(s.get(N, Props.OPACITY) == 1.0)
        #expect(!s.isAnimating(N, Props.OPACITY))

        s.set(N, Props.OPACITY, 0.0)
        s.playKeyframes(N, Props.OPACITY, Keyframes<Float>().linear(0.5, duration: 0.0).linear(1.0, duration: 0.0))
        s.tickAt(0.0)
        #expect(s.get(N, Props.OPACITY) == 1.0)
        #expect(!s.isAnimating(N, Props.OPACITY))

        // Short positive tween keeps its shorter duration instead of stretching to 0.18 s.
        #expect(PropClass.opacity.forReducedMotion(.linear(0.05)) == .easeInOut(0.05))
        s.set(N, Props.OPACITY, 0.0)
        s.playKeyframes(N, Props.OPACITY, Keyframes<Float>().spring(1.0, .none))
        s.tickAt(0.0)
        #expect(s.get(N, Props.OPACITY) == 1.0)
        #expect(!s.isAnimating(N, Props.OPACITY))

        // Positive-duration opacity keyframes still collapse to the short reduced fade.
        s.set(N, Props.OPACITY, 0.0)
        s.playKeyframes(N, Props.OPACITY, Keyframes<Float>().linear(0.5, duration: 0.2).linear(1.0, duration: 0.2))
        s.tickAt(0.09)
        let mid = s.get(N, Props.OPACITY)!
        #expect(mid > 0.3 && mid < 0.7)
        s.tickAt(0.18)
        #expect(s.get(N, Props.OPACITY) == 1.0)
    }

    private func clampedRelease(_ minV: Float, _ maxV: Float, _ decay: Decay) -> Release<Float> {
        .decayClamped(decay: decay, min: minV, max: maxV, spring: MotionTokens.GLIDE)
    }

    private func fling(_ x: Float, _ v: Float, _ how: Release<Float>, until: Double) -> ([Float], AnimationStore) {
        var s = AnimationStore()
        s.set(N, X, x)
        s.release(N, X, velocity: v, how: how)
        var seen: [Float] = []
        var k = 1
        while Double(k) / 120.0 <= until {
            s.tickAt(Double(k) / 120.0)
            seen.append(s.get(N, X)!)
            k += 1
        }
        return (seen, s)
    }

    @Test("a_fling_whose_bound_rounds_onto_its_asymptote_still_lands_on_it")
    func flingWhoseBoundRoundsOntoAsymptoteStillLandsOnIt() {
        let x: Float = 0.001
        let v: Float = 10.040_286
        let k = Decay.IOS_FAST
        #expect(x + v / k.rate > 1.0 && 1.0 - (1.0 - x) * k.rate / v <= 0.0)
        let (seen, s) = fling(x, v, clampedRelease(0.0, 1.0, k), until: 5.0)
        let allFinite = seen.allSatisfy(\.isFinite)
        #expect(allFinite)
        #expect(s.get(N, X) == 1.0)
        #expect(!s.isAnimating(N, X))
        #expect(!s.running)
    }

    @Test("flings_at_their_bound_settle_finite_for_every_rounding")
    func flingsAtBoundSettleFiniteForEveryRounding() {
        let stepEps = Float(Foundation.pow(2.0, -25.0))
        for decay in [Decay.IOS_NORMAL, Decay.IOS_FAST] {
            let k = decay.rate
            for hi: Float in [1.0, 123.456, 500.0, 3000.0] {
                for x: Float in [0.0, 0.001, hi * 0.5] {
                    let exact = (hi - x) * k
                    for d in -40...40 {
                        let v = exact * (1.0 + Float(d) * stepEps)
                        let (seen, s) = fling(x, v, clampedRelease(0.0, hi, decay), until: 12.0)
                        let at = s.get(N, X)!
                        let allFinite = seen.allSatisfy(\.isFinite)
                        #expect(allFinite)
                        #expect(at >= x && at <= hi + 1e-3)
                        #expect(!s.running)
                    }
                }
            }
        }
    }

    @Test("swapped_bounds_release_as_ordered_ones")
    func swappedBoundsReleaseAsOrderedOnes() {
        for (x, v): (Float, Float) in [(-10, 0), (520, -50), (100, 3000), (400, -3000), (250, 0)] {
            let (swapped, _) = fling(x, v, clampedRelease(500, 0, .IOS_NORMAL), until: 6.0)
            let (ordered, _) = fling(x, v, clampedRelease(0, 500, .IOS_NORMAL), until: 6.0)
            #expect(swapped == ordered)
        }
    }

    @Test("still_and_huge_flings_settle_on_or_inside_their_bounds")
    func stillAndHugeFlingsSettleOnOrInsideBounds() {
        let (_, s0) = fling(250, 0, clampedRelease(0, 500, .IOS_NORMAL), until: 2.0)
        #expect(s0.get(N, X) == 250.0)
        #expect(!s0.running)
        for (v, end): (Float, Float) in [(1e5, 500.0), (-1e5, 0.0)] {
            let (seen, s) = fling(250, v, clampedRelease(0, 500, .IOS_NORMAL), until: 20.0)
            let allFinite = seen.allSatisfy(\.isFinite)
            #expect(allFinite)
            #expect(s.get(N, X) == end)
            #expect(!s.running)
        }
    }

    private func findSettleTime(_ store: inout AnimationStore, _ prop: Prop<Float>, start: Double) -> Double {
        var t = start
        for _ in 0..<4000 {
            t += 0.002
            store.tickAt(t)
            if !store.isAnimating(N, prop) {
                return t
            }
        }
        Issue.record("track \(prop.name) did not settle within 8 s")
        return t
    }

    private func runAdditiveVsMerged(
        _ prop: Prop<Float>,
        pixelScale: Float,
        retargets: Int,
        amplitude: Float
    ) -> (AnimationStore, AnimationStore, Double) {
        let spring = Spring(duration: 0.4, bounce: 0.0)
        var added = AnimationStore()
        added.setPixelScale(pixelScale)
        added.set(N, prop, 0.0)
        var t = 0.0
        for i in 1...retargets {
            t = Double(i) * 0.01
            added.setTime(t)
            let target = (i % 2 == 1 ? amplitude : amplitude * 0.5) + Float(i) * (amplitude * 0.05)
            added.animate(N, prop, to: target, anim: spring.additive(as: Float.self))
        }
        let x = added.sample(N, prop)!
        let v = added.sampleVelocity(N, prop)!
        let target = added.target(N, prop)!

        var merged = AnimationStore()
        merged.setPixelScale(pixelScale)
        merged.setTime(t)
        merged.set(N, prop, x)
        merged.animateWithVelocity(N, prop, to: target, velocity: v, anim: spring.merge(as: Float.self))
        return (added, merged, t)
    }

    @Test("additive_other_collapse_and_under_cap_stack_stay_c1_continuous")
    func additiveOtherCollapseAndUnderCapStackStayC1Continuous() {
        let other = Prop<Float>.custom(65, .other, name: "other")
        var (underAdd, underMrg, tU) = runAdditiveVsMerged(other, pixelScale: 2.0, retargets: 4, amplitude: 100.0)
        for k in 0..<80 {
            let tt = tU + Double(k) * 0.005
            underAdd.setTime(tt)
            underMrg.setTime(tt)
            let (xa, va) = (underAdd.sample(N, other)!, underAdd.sampleVelocity(N, other)!)
            let (xm, vm) = (underMrg.sample(N, other)!, underMrg.sampleVelocity(N, other)!)
            #expect(abs(xa - xm) < 2e-3)
            #expect(abs(va - vm) < 5e-2)
        }
        var (added, merged, t0) = runAdditiveVsMerged(other, pixelScale: 2.0, retargets: 9, amplitude: 100.0)
        let tAdd = findSettleTime(&added, other, start: t0)
        let tMrg = findSettleTime(&merged, other, start: t0)
        #expect(abs(tAdd - tMrg) <= 0.004)
    }

    @Test("additive_collapse_respects_class_eps_and_pixel_scale")
    func additiveCollapseRespectsClassEpsAndPixelScale() {
        let other = Prop<Float>.custom(66, .other, name: "other")
        var (scaleAdd, scaleMrg, t0) = runAdditiveVsMerged(Props.UNIFORM_SCALE, pixelScale: 2.0, retargets: 9, amplitude: 1.0)
        var (otherAdd, _, _) = runAdditiveVsMerged(other, pixelScale: 2.0, retargets: 9, amplitude: 1.0)
        let tScaleAdd = findSettleTime(&scaleAdd, Props.UNIFORM_SCALE, start: t0)
        let tScaleMrg = findSettleTime(&scaleMrg, Props.UNIFORM_SCALE, start: t0)
        let tOtherAdd = findSettleTime(&otherAdd, other, start: t0)
        #expect(abs(tScaleAdd - tScaleMrg) <= 0.004)
        #expect(tScaleAdd > tOtherAdd + 0.05)

        var (sp1Add, sp1Mrg, t1) = runAdditiveVsMerged(X, pixelScale: 1.0, retargets: 9, amplitude: 100.0)
        var (sp3Add, sp3Mrg, t3) = runAdditiveVsMerged(X, pixelScale: 3.0, retargets: 9, amplitude: 100.0)
        let tSp1Add = findSettleTime(&sp1Add, X, start: t1)
        let tSp1Mrg = findSettleTime(&sp1Mrg, X, start: t1)
        let tSp3Add = findSettleTime(&sp3Add, X, start: t3)
        let tSp3Mrg = findSettleTime(&sp3Mrg, X, start: t3)
        #expect(abs(tSp1Add - tSp1Mrg) <= 0.004)
        #expect(abs(tSp3Add - tSp3Mrg) <= 0.004)
        #expect(tSp1Add + 0.03 < tSp3Add)
    }

    // MARK: - Upstream Sync 596e51e7..33cf66c7 (347d68d13, 2d480018f, 0cc60937d)

    @Test("flight_rematched_between_ticks_in_scrolled_view_starts_at_drawn_rect")
    func flightRematchedBetweenTicksInScrolledViewStartsAtDrawnRect() {
        let scrollY: Float = -1737.0
        func drawnY(_ s: Scene, _ id: NodeId) -> Float {
            let y = s.presented(id)!.rect.y
            let t = s.get(id, Props.TRAVEL)?.y ?? 1.0
            return y + scrollY * t
        }
        var s = Scene()
        let (a, b, c) = (NodeId(1), NodeId(2), NodeId(3))
        s.insert(a, spec(0, 2000, 200, 32), .initial)
        _ = s.frameAt(0.0)

        let anim = LayoutAnim(Spring(duration: 0.095, bounce: 0.0))
        s.insert(b, spec(0, 2033, 200, 32), .initial)
        s.matchGeometryOffset(a, b, offset: Vec2(0, scrollY), anim)
        let t1 = 1.0 / 60.0
        _ = s.frameAt(t1)
        let before = drawnY(s, b)

        // Input arrives 12 ms after the last tick, before the next frame.
        s.setTime(t1 + 0.012)
        s.insert(c, spec(0, 2066, 200, 32), .initial)
        s.matchGeometryFromFlight(b, c, delta: [0, scrollY, 0, scrollY], radiusScale: 1.0, anim)
        _ = s.frameAt(t1 + 1.0 / 60.0)
        let after = drawnY(s, c)
        #expect(abs(after - before) < 33.0, "between-ticks rematch jumped: before=\(before), after=\(after)")
    }

    @Test("chained_between_ticks_rematches_in_scrolled_view_do_not_compound_drift")
    func chainedBetweenTicksRematchesInScrolledViewDoNotCompoundDrift() {
        let scrollY: Float = -1737.0
        let rowH: Float = 33.0
        let startRow = 55
        func drawnY(_ s: Scene, _ id: NodeId) -> Float {
            let y = s.presented(id)!.rect.y
            let t = s.get(id, Props.TRAVEL)?.y ?? 1.0
            return y + scrollY * t
        }
        var s = Scene()
        var prev = NodeId(1)
        let firstY = Float(startRow) * rowH
        s.insert(prev, spec(0, firstY, 200, rowH), .initial)
        _ = s.frameAt(0.0)

        let anim = LayoutAnim(Spring(duration: 0.095, bounce: 0.0))
        let startScreenY = firstY + scrollY
        var t = 0.0
        let dt = 1.0 / 60.0
        var prevDrawn = startScreenY
        for step in 1...15 {
            let next = NodeId(UInt64(step + 1))
            let rowY = Float(startRow + step) * rowH
            let targetScreenY = rowY + scrollY
            s.insert(next, spec(0, rowY, 200, rowH), .initial)
            if step == 1 {
                s.matchGeometryOffset(prev, next, offset: Vec2(0, scrollY), anim)
            } else {
                s.setTime(t + 0.012)
                s.matchGeometryFromFlight(prev, next, delta: [0, scrollY, 0, scrollY], radiusScale: 1.0, anim)
            }
            t += dt
            _ = s.frameAt(t)
            let curDrawn = drawnY(s, next)
            #expect(
                curDrawn >= startScreenY - 4.0 && curDrawn <= targetScreenY + 4.0,
                "step \(step): drawnY=\(curDrawn) escaped [\(startScreenY), \(targetScreenY)] (prev=\(prevDrawn))"
            )
            #expect(
                abs(curDrawn - prevDrawn) < rowH * 2.0,
                "step \(step): jumped from \(prevDrawn) to \(curDrawn)"
            )
            prevDrawn = curDrawn
            prev = next
        }

        _ = s.frameAt(t + 2.0)
        let finalTarget = Float(startRow + 15) * rowH + scrollY
        let landed = drawnY(s, prev)
        #expect(abs(landed - finalTarget) < 0.5, "landed=\(landed), expected=\(finalTarget)")
    }

    @Test("a_child_under_a_removed_parent_roots_instead_of_panicking")
    func aChildUnderARemovedParentRootsInsteadOfPanicking() {
        var scene = Scene()
        let gone = NodeId(7)
        scene.insert(gone, spec(0, 0, 10, 10), .initial)
        scene.unmount(gone)
        #expect(scene.slot(gone) == nil, "the parent is gone from the scene")
        let child = NodeId(8)
        scene.insert(child, spec(0, 0, 5, 5).parent(gone), .initial)
        let i = scene.slot(child)
        #expect(i != nil, "the child still mounts")
        if let i {
            #expect(scene.nodes[i].alive)
            #expect(scene.nodes[i].parent == Scene.noneIdx, "a stale parent id roots the node")
        }
    }

    @Test("present_dirty_matches_full_walk_across_clean_paint_only_cascade_present_and_compact")
    func presentDirtyMatchesFullWalkAcrossCleanPaintOnlyCascadePresentAndCompact() {
        func assertScenesMatch(_ fast: Scene, _ reference: Scene, ids: [NodeId], step: String) {
            #expect(fast.changed == reference.changed, "\(step): changed slice mismatch")
            for id in ids {
                #expect(fast.contains(id) == reference.contains(id), "\(step): contains(\(id))")
                #expect(fast.presented(id) == reference.presented(id), "\(step): presented(\(id))")
                #expect(fast.exactRect(id) == reference.exactRect(id), "\(step): exactRect(\(id))")
                #expect(fast.world(id) == reference.world(id), "\(step): world(\(id))")
                #expect(fast.rest(id) == reference.rest(id), "\(step): rest(\(id))")
            }
            #expect(
                fast.nodes.allSatisfy { !$0.dirty && !$0.paintDirty && !$0.cascades },
                "\(step): fast left stale dirty/cascades flags"
            )
            #expect(fast.dirtySlots.isEmpty && !fast.dirtyAll, "\(step): fast left dirty queue")
        }

        func populate(_ s: inout Scene) {
            s.insert(NodeId(1), spec(0, 0, 500, 400), .initial)
            s.insert(NodeId(2), spec(520, 0, 300, 400), .initial)
            for p: UInt64 in 3...8 {
                let root = p <= 6 ? NodeId(1) : NodeId(2)
                s.insert(
                    NodeId(p),
                    spec(10, Float(p - 3) * 50, 200, 40)
                        .parent(root)
                        .transition(.opacity),
                    .initial
                )
            }
            for c: UInt64 in 9...20 {
                let p = NodeId(3 + ((c - 9) % 6))
                s.insert(
                    NodeId(c),
                    spec(4, 4, 80, 16)
                        .parent(p)
                        .fill(MotionColor.rgba(0.2, 0.3, 0.4, 1.0))
                        .radius(4.0),
                    .initial
                )
            }
            for g: UInt64 in 21...30 {
                let c = NodeId(9 + ((g - 21) % 10))
                s.insert(
                    NodeId(g),
                    spec(2, 2, 20, 10).parent(c),
                    .initial
                )
            }
            s.setRideTrailing(NodeId(9), true)
            s.setRideVertical(NodeId(10), 1.0)
        }

        var fast = Scene(pixelScale: 1.0)
        var refScene = Scene(pixelScale: 1.0)
        refScene.forceFullPresent = true
        let allIds = (UInt64(1)...UInt64(30)).map(NodeId.init)
        populate(&fast)
        populate(&refScene)

        func stepBoth(_ t: Double, _ label: String) {
            let fastOut = fast.frameAt(t).changed
            let refOut = refScene.frameAt(t).changed
            #expect(fastOut == refOut, "\(label)")
            assertScenesMatch(fast, refScene, ids: allIds, step: label)
        }

        // 1. Initial full mount.
        stepBoth(0.0, "initial mount")

        // 2. Clean frames + clean present() after frame(): zero changed nodes.
        stepBoth(1.0 / 120.0, "clean frame 1")
        #expect(fast.changed.isEmpty)
        fast.present()
        refScene.present()
        #expect(fast.changed.isEmpty, "clean present() after clean frame produces nothing")
        assertScenesMatch(fast, refScene, ids: allIds, step: "clean present()")

        // 3. Paint-only dirty (FILL + RADIUS on two children in reverse order of tree order):
        //    children and grandchildren of NodeId(12) and NodeId(9) must NOT cascade!
        fast.set(NodeId(12), Props.FILL, MotionColor.rgba(0.8, 0.1, 0.2, 1.0))
        fast.set(NodeId(9), Props.RADIUS, Corners.all(8.0))
        refScene.set(NodeId(12), Props.FILL, MotionColor.rgba(0.8, 0.1, 0.2, 1.0))
        refScene.set(NodeId(9), Props.RADIUS, Corners.all(8.0))
        stepBoth(2.0 / 120.0, "sparse paint-only set")
        #expect(
            fast.changed.map(\.node) == [NodeId(9), NodeId(12)],
            "paint-only changes emit in tree order without cascading to grandchildren"
        )

        // 4. Child marked paintDirty BEFORE parent marked dirty in the same commit:
        //    must still cascade from parent through child down to grandchild!
        fast.set(NodeId(9), Props.FILL, MotionColor.rgba(0.1, 0.9, 0.3, 1.0))
        fast.setFrame(NodeId(3), .fromXYWH(24, 0, 240, 48), MotionTokens.SMOOTH)
        refScene.set(NodeId(9), Props.FILL, MotionColor.rgba(0.1, 0.9, 0.3, 1.0))
        refScene.setFrame(NodeId(3), .fromXYWH(24, 0, 240, 48), MotionTokens.SMOOTH)
        stepBoth(3.0 / 120.0, "child paintDirty before parent dirty")
        stepBoth(4.0 / 120.0, "cascading spring tick")

        // 5. Post-frame present() with both landFrame and paint-only set (with trace enabled too).
        let fastBuf = SharedBuffer()
        let refBuf = SharedBuffer()
        let hdr = TraceHeader(launch: "test", width: 800, height: 600, hz: 120, scale: 1.0)
        fast.setTrace(MotionTrace.inMemory(header: hdr, buffer: fastBuf))
        refScene.setTrace(MotionTrace.inMemory(header: hdr, buffer: refBuf))
        stepBoth(5.0 / 120.0, "trace enabled dirtyAll")

        fast.landFrame(NodeId(5), .fromXYWH(18, 102, 200, 40))
        fast.set(NodeId(14), Props.RADIUS, Corners.all(6.0))
        fast.present()
        refScene.landFrame(NodeId(5), .fromXYWH(18, 102, 200, 40))
        refScene.set(NodeId(14), Props.RADIUS, Corners.all(6.0))
        refScene.present()
        assertScenesMatch(fast, refScene, ids: allIds, step: "present() after frame()")

        // 6. Settle springs, unmount a subtree (animated exit + retirement), pixel scale, compact.
        for k in 6..<120 {
            stepBoth(Double(k) / 120.0, "settling")
        }
        fast.remove(NodeId(8))
        refScene.remove(NodeId(8))
        for k in 0..<40 {
            stepBoth(1.1 + Double(k) / 120.0, "animated exit + retire")
        }
        fast.unmount(NodeId(7))
        fast.setPixelScale(2.0)
        refScene.unmount(NodeId(7))
        refScene.setPixelScale(2.0)
        stepBoth(2.0, "unmount + pixel scale")

        fast.set(NodeId(11), Props.FILL, MotionColor.rgba(0.5, 0.5, 0.5, 1.0))
        fast.shrinkToLive()
        refScene.set(NodeId(11), Props.FILL, MotionColor.rgba(0.5, 0.5, 0.5, 1.0))
        refScene.shrinkToLive()
        stepBoth(2.01, "dirty across shrinkToLive")

        // 7. Timed paint-only animation ticks only that single node per frame.
        let radiusAnim = Anim<Corners>.tween(duration: 0.1, easing: .easeOut)
        fast.animate(NodeId(11), Props.RADIUS, to: Corners.all(12.0), anim: radiusAnim)
        refScene.animate(NodeId(11), Props.RADIUS, to: Corners.all(12.0), anim: radiusAnim)
        stepBoth(2.02, "timed radius start")
        stepBoth(2.05, "timed radius mid")
        #expect(fast.changed.count == 1)
        #expect(fast.changed[0].node == NodeId(11))
        #expect(fastBuf.contents() == refBuf.contents(), "JSONL motion trace matches bit-for-bit")
    }

    @Test("shrink_to_live_with_many_live_nodes_preserves_order_and_is_idempotent")
    func shrinkToLiveWithManyLiveNodesPreservesOrderAndIsIdempotent() {
        var scene = Scene()
        scene.insert(NodeId(1), spec(0, 0, 800, 600), .initial)
        for i: UInt64 in 2...100 {
            scene.insert(
                NodeId(i),
                spec(0, Float(i) * 10.0, 120, 8).parent(NodeId(1)),
                .initial
            )
        }
        _ = scene.frameAt(0.0)
        #expect(scene.count == 100)
        #expect(!scene.orderDirty && scene.order.count == 100)
        let nodesPtr = scene.nodes.withUnsafeBufferPointer(\.baseAddress)
        let orderPtr = scene.order.withUnsafeBufferPointer(\.baseAddress)
        let dirtyCap = scene.dirtySlots.capacity
        #expect(dirtyCap >= 100)

        // >64 live nodes and 0 dead nodes: shrinkToLive must be a true no-op.
        scene.shrinkToLive()
        #expect(scene.nodes.withUnsafeBufferPointer(\.baseAddress) == nodesPtr, "nodes must not reallocate with 0 dead nodes")
        #expect(scene.order.withUnsafeBufferPointer(\.baseAddress) == orderPtr, "order must not be cleared or reallocated")
        #expect(scene.order.count == 100)
        #expect(!scene.orderDirty)
        #expect(scene.dirtySlots.capacity == dirtyCap)

        // Unmount 50 nodes after growing sparse (500 temporary nodes), then dirty >=33 live nodes
        // before shrinkToLive: first call compacts, second call allocates and moves nothing.
        for i: UInt64 in 200..<700 {
            scene.insert(NodeId(i), spec(0, 0, 10, 10).parent(NodeId(1)), .initial)
        }
        _ = scene.frameAt(0.1)
        for i: UInt64 in 51...100 {
            scene.unmount(NodeId(i))
        }
        for i: UInt64 in 200..<700 {
            scene.unmount(NodeId(i))
        }
        _ = scene.frameAt(0.2)
        #expect(scene.count == 50)
        for i: UInt64 in 2...40 {
            scene.set(NodeId(i), Props.OPACITY, Float(0.75))
        }
        #expect(scene.dirtySlots.count >= 33)

        scene.shrinkToLive()
        let nodesPtr1 = scene.nodes.withUnsafeBufferPointer(\.baseAddress)
        let restsPtr1 = scene.rests.withUnsafeBufferPointer(\.baseAddress)
        let dirtyPtr1 = scene.dirtySlots.withUnsafeBufferPointer(\.baseAddress)
        let dirtyCap1 = scene.dirtySlots.capacity

        scene.shrinkToLive()
        #expect(scene.nodes.withUnsafeBufferPointer(\.baseAddress) == nodesPtr1, "second shrinkToLive must be idempotent on nodes")
        #expect(scene.rests.withUnsafeBufferPointer(\.baseAddress) == restsPtr1, "second shrinkToLive must be idempotent on rests")
        #expect(scene.dirtySlots.withUnsafeBufferPointer(\.baseAddress) == dirtyPtr1, "second shrinkToLive must be idempotent on dirtySlots")
        #expect(scene.dirtySlots.capacity == dirtyCap1)
    }

    @Test("exact_rect_preserves_unquantized_shown_rect")
    func exactRectPreservesUnquantizedShownRect() {
        for scale: Float in [1.0, 1.5, 2.0] {
            var scene = Scene()
            scene.setPixelScale(scale)
            let parent = NodeId(1)
            let child = NodeId(2)
            let pFrame = MotionRect.fromXYWH(1.1111, 2.2222, 200.0, 200.0)
            let cFrame = MotionRect.fromXYWH(11.2345, 2.5669, 48.0049, 48.0049)
            scene.insert(parent, NodeSpec(pFrame), .initial)
            scene.insert(child, NodeSpec(cFrame).parent(parent), .initial)

            #expect(scene.exactRect(child) == nil, "scale \(scale): nil before first present")
            _ = scene.frameAt(0.0)

            let expected = cFrame.translated(Vec2(pFrame.x, pFrame.y))
            let exact = scene.exactRect(child)
            let snapped = scene.presented(child)?.rect
            #expect(exact == expected, "scale \(scale): exactRect must match unquantized shown rect")
            #expect(snapped != exact, "scale \(scale): Presented.rect stays 1/64-quantized")

            let off = Vec2(0.0031, -0.0027)
            scene.set(child, Props.OFFSET, off)
            _ = scene.frameAt(1.0 / 60.0)
            // #5284 accumulates ancestor and local translations in Double before
            // rounding each Swift edge. An intermediate Float loses one bit here.
            let expectedOff = MotionRect(
                left: Float(Double(pFrame.x) + Double(cFrame.left) + Double(off.x)),
                top: Float(Double(pFrame.y) + Double(cFrame.top) + Double(off.y)),
                right: Float(Double(pFrame.x) + Double(cFrame.right) + Double(off.x)),
                bottom: Float(Double(pFrame.y) + Double(cFrame.bottom) + Double(off.y))
            )
            #expect(expectedOff != expected.translated(off))
            #expect(scene.exactRect(child) == expectedOff, "scale \(scale): exactRect includes offset")

            scene.shrinkToLive()
            #expect(scene.exactRect(child) == expectedOff, "scale \(scale): survives compaction")

            scene.unmount(child)
            #expect(scene.exactRect(child) == nil, "scale \(scale): nil after unmount")
        }
    }
}
