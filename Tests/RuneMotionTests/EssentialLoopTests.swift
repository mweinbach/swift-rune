import Testing
import RuneMotion

@Suite("Essential motion and paint loop timing")
struct EssentialLoopTests {
    @Test func essentialSurvivesPacingAndRetiming() {
        let specs: [LoopSpec] = [
            .rotation(period: 2), .opacity(period: 2, low: 0.1, high: 0.9),
            .scale(period: 2, low: 0.3, high: 1.5),
            .slide(period: 2, from: .zero, to: Vec2(8, 0)),
            .conicAngle(period: 2), .dashPhase(period: 2)
        ]
        for spec in specs {
            #expect(!spec.essential && spec.held(true) && !spec.held(false))
            let chosen = spec.essential()
            #expect(!chosen.held(true))
            #expect(chosen.essential(false) == spec)
            #expect(chosen.fps(24) == spec.fps(24).essential())
            #expect(chosen.easing(.linear) == spec.easing(.linear).essential())
            let retained = LoopTrack(spec: chosen, now: 0)
            let normal = LoopTrack(spec: spec, now: 0)
            for i in 0...120 {
                let t = Double(i) / 60
                #expect(retained.sample(at: t, reduced: true) == normal.sample(at: t, reduced: false))
                #expect(retained.scale(at: t, reduced: true) == normal.scale(at: t, reduced: false))
                #expect(retained.offset(at: t, reduced: true) == normal.offset(at: t, reduced: false))
                #expect(!retained.heldStill(at: t, reducedMotion: true))
            }
        }
    }

    @Test func heldTracksWaitOnlyForEnvelopesTheyUse() {
        for spec in [LoopSpec.scale(period: 1, low: 0.5, high: 1),
                     LoopSpec.slide(period: 1, from: .zero, to: Vec2(1, 0))] {
            var track = LoopTrack(spec: spec, now: 0)
            #expect(track.heldStill(at: 0, reducedMotion: true))
            track.setEnabled(false, at: 0)
            #expect(!track.heldStill(at: 0.05, reducedMotion: true))
            #expect(track.heldStill(at: 5, reducedMotion: true))
            track.setEnabled(true, at: 5, snap: true)
            #expect(track.heldStill(at: 5, reducedMotion: true))
            track.setEnabled(false, at: 5, snap: true)
            #expect(!track.isActive(at: 5))
        }
        var rotation = LoopTrack(spec: .rotation(period: 1), now: 0)
        rotation.setEnabled(false, at: 0)
        #expect(rotation.heldStill(at: 0.05, reducedMotion: true))
        #expect(!rotation.heldStill(at: 0.05, reducedMotion: false))
    }

    @Test func finiteSweepAndDashPlayWholePeriods() {
        for (base, unit) in [(LoopSpec.conicAngle(period: 0.5), 2 * Float.pi),
                             (LoopSpec.dashPhase(period: 0.5), Float(1))] {
            #expect(base.fps(25).fps(0) == base)
            var track = LoopTrack.withTimes(base.fps(25), times: 2, now: 1)
            #expect(track.frameInterval() == 1.0 / 25)
            #expect(track.isFinite && track.isActive(at: 1.5))
            #expect(track.sample(at: 1.25, reduced: false) == unit / 2)
            #expect(track.sample(at: 1.25, reduced: true) == 0)
            #expect(track.sample(at: 1.5, reduced: false) == 0)
            #expect(track.sample(at: 1.75, reduced: false) == unit / 2)
            #expect(track.sample(at: 2, reduced: false) == unit)
            #expect(!track.isActive(at: 2))
            track.retimeWithTimes(spec: base, times: nil, at: 2)
            #expect(!track.isFinite)
            let phase = track.phase(at: 2.375)
            track.retime(spec: base.fps(30), at: 2.375)
            #expect(track.phase(at: 2.375) == phase)
            #expect(LoopTrack.withTimes(base, times: 0, now: 0).phase(at: 0) == 1)
        }
    }
}
