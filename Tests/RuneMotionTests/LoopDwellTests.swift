import Testing
@testable import RuneMotion

@Suite("Paced slides and dwell wakeups")
struct LoopDwellTests {
    private let plain = LoopSpec.slide(period: 2, from: .zero, to: Vec2(-0.5,0))
    private let lead = Easing.piecewise([.zero, Vec2(0.2,0), Vec2(1,1)])

    @Test func cadenceNormalizesAndPreservesPhase() {
        let linear = plain.easing(.linear)
        let paced = linear.fps(30)
        #expect(paced == plain.fps(30).easing(.linear))
        #expect(LoopTrack(spec: plain, now: 0).frameInterval() == nil)
        #expect(LoopTrack(spec: linear, now: 0).frameInterval() == nil)
        var track = LoopTrack(spec: paced, now: 0)
        #expect(track.frameInterval() == 1.0 / 30)
        #expect(track.sample(at: 0.5, reduced: false) == 1)
        #expect(track.offset(at: 1, reduced: false) == Vec2(-0.25,0))
        #expect(track.offset(at: 2, reduced: false) == .zero)
        #expect(track.offset(at: 0.3, reduced: true) == Vec2(-0.25,0))
        for raw: Float in [Cycle.DISPLAY_RATE, -15, .nan, .infinity, -.infinity, 0.25] {
            let literal = LoopSpec(period: 2, kind: .slidePaced(from: .zero, to: Vec2(-0.5,0), easing: .linear, fps: raw))
            if raw == 0.25 {
                #expect(LoopTrack(spec: literal, now: 0).frameInterval() == 1)
                #expect(LoopTrack(spec: plain.fps(raw), now: 0).frameInterval() == 1)
            } else {
                #expect(LoopTrack(spec: literal, now: 0).frameInterval() == nil)
                #expect(plain.fps(30).fps(raw) == plain)
                #expect(paced.fps(raw) == linear)
            }
        }
        var fast = linear.fps(60)
        fast.period = 4
        for (t, next) in [(0.73, fast), (1.1, linear)] {
            let phase = track.phase(at: t)
            track.retime(spec: next, at: t)
            #expect(abs(track.phase(at: t) - phase) < 1e-12)
            #expect(track.frameInterval() == LoopTrack(spec: next, now: 0).frameInterval())
        }
        let finite = LoopTrack.withTimes(paced, times: 2, now: 0)
        #expect(finite.isFinite && finite.times == 2)
        #expect(finite.frameInterval() == 1.0 / 30)
        #expect(finite.isActive(at: 3.5))
        #expect(!finite.isActive(at: 4))
        #expect(finite.offset(at: 4, reduced: false) == Vec2(-0.5,0))
    }

    @Test func leadingAndMiddleDwells() throws {
        let spec = LoopSpec.slide(period: 10, from: .zero, to: Vec2(-1,0)).easing(lead)
        let end = Double(Float(0.2)) * 10
        for paced in [spec, spec.fps(30)] {
            let track = LoopTrack(spec: paced, now: 0)
            for t in [0.0, 0.75, 10.0] {
                let expected = end - t.truncatingRemainder(dividingBy: 10)
                #expect(abs(try #require(track.dwellRemaining(at: t)) - expected) < 1e-9)
            }
            for t in [end, end - 1e-12, 5, .nan] { #expect(track.dwellRemaining(at: t) == nil) }
        }
        let middle = Easing.piecewise([.zero, Vec2(0.4,0.5), Vec2(0.6,0.5), Vec2(1,1)])
        let track = LoopTrack(spec: .slide(period: 5, from: .zero, to: Vec2(-1,0)).easing(middle), now: 0)
        let midStart = Double(Float(0.4)) * 5, midEnd = Double(Float(0.6)) * 5
        #expect(track.dwellRemaining(at: 1) == nil)
        for t in [midStart, 2.5] {
            #expect(abs(try #require(track.dwellRemaining(at: t)) - (midEnd - t)) < 1e-9)
        }
        #expect(track.dwellRemaining(at: midEnd) == nil)
    }

    @Test func wrapExtendsOnlyAcrossContinuousDwell() throws {
        let sweep = LoopSpec.slide(period: 10, from: .zero, to: Vec2(-1,0))
        let wrapping = sweep.easing(.piecewise([.zero, Vec2(0.2,0), Vec2(0.5,1), Vec2(0.8,0), Vec2(1,0)]))
        let jump = sweep.easing(.piecewise([.zero, Vec2(0.2,0), Vec2(0.8,1), Vec2(1,1)]))
        let finite = LoopTrack.withTimes(wrapping, times: 2, now: 0)
        for track in [finite, LoopTrack(spec: wrapping, now: 0)] {
            #expect(abs(try #require(track.dwellRemaining(at: 8.5)) - 3.5) < 1e-7)
        }
        #expect(abs(try #require(finite.dwellRemaining(at: 18.5)) - 1.5) < 1e-7)
        #expect(finite.dwellRemaining(at: 20) == nil)
        let discontinuous = LoopTrack(spec: jump, now: 0)
        #expect(abs(try #require(discontinuous.dwellRemaining(at: 8.5)) - 1.5) < 1e-7)
        let flat = LoopTrack(spec: sweep.easing(.piecewise([Vec2(0,0.5), Vec2(1,0.5)])), now: 0)
        #expect(flat.dwellRemaining(at: 0) == 10)
        #expect(flat.dwellRemaining(at: 1) == 9)
    }

    @Test func delayPauseRetimeAndCooling() throws {
        let spec = LoopSpec.slide(period: 10, from: .zero, to: Vec2(-1,0)).easing(lead)
        var later = spec
        later.delay = 1.5
        let delayed = LoopTrack(spec: later, now: 0)
        #expect(delayed.pendingStart(at: 0) == 1.5)
        #expect(delayed.dwellRemaining(at: 0) == nil)
        let end = Double(Float(0.2)) * 10
        #expect(abs(try #require(delayed.dwellRemaining(at: 1.5)) - end) < 1e-9)
        var track = LoopTrack(spec: spec, now: 0)
        var slower = spec
        slower.period = 20
        track.retime(spec: slower, at: 1)
        let remaining = 2 * (end - 1)
        #expect(abs(try #require(track.dwellRemaining(at: 1)) - remaining) < 1e-7)
        track.shift(by: 5)
        #expect(abs(try #require(track.dwellRemaining(at: 6)) - remaining) < 1e-7)
        track.advance(by: 0.5)
        #expect(abs(try #require(track.dwellRemaining(at: 6)) - (remaining - 0.5)) < 1e-7)
        var cooling = LoopTrack(spec: spec, now: 0)
        cooling.setEnabled(false, at: 0.5)
        #expect(cooling.dwellRemaining(at: 0.55) == nil)
    }
}
