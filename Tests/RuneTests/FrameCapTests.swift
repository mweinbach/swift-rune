import Testing
@testable import Rune

@Suite("Desktop frame caps and redraw admission")
struct FrameCapTests {
    private let start = 42.0

    private func drawCount(_ cap: inout FrameCap, jitter: Double = 0.0003) -> Int {
        var now = start
        var count = 0
        while now < start + 1 {
            switch cap.request(at: now) {
            case .allow:
                count += 1
                cap.notePresented(frameStart: now, submitted: now + 0.001)
                now += 0.001
            case .defer(let until):
                #expect(until > now)
                now = until + jitter
                #expect(cap.takeDue(now) == true)
            }
        }
        return count
    }

    @Test func invalidCapsAreUncapped() {
        for fps: Float? in [nil, 0, -0.0, -30, .nan, .infinity, -.infinity, .greatestFiniteMagnitude] {
            for focused in [true, false] {
                var cap = FrameCap(ambientFps: fps, unfocusedFps: fps, focused: focused)
                #expect(!cap.enabled)
                #expect(cap.capPeriod(at: start) == nil)
                #expect(cap.admitOnce() == false)
                for i in 0..<16 {
                    let now = start + Double(i) / 240
                    #expect(cap.request(at: now) == .allow)
                    #expect(cap.deadline(now) == nil)
                    cap.notePresented(frameStart: now, submitted: now + 0.0005)
                }
            }
        }
        #expect(FrameCap(ambientPeriod: 0, unfocusedPeriod: 0) == FrameCap())
        #expect(ambientPeriodFromFps(0.25) == 1)
        #expect(ambientPeriodFromFps(30) == 33_333_333 * 1e-9)
        var link = DisplayLinkCore()
        link.setAmbientFPS(.nan)
        link.setUnfocusedFPS(0.5)
        #expect(link.ambientPeriod == nil)
        #expect(link.unfocusedPeriod == 1)
    }

    @Test func steeringAndIdleBounds() {
        var active = FrameCap(ambientFps: 30, unfocusedFps: 10)
        for i in 0..<240 {
            let now = start + Double(i) / 240
            if i.isMultiple(of: 8) { #expect(active.noteInput(at: now) == false) }
            #expect(active.request(at: now) == .allow)
            active.notePresented(frameStart: now, submitted: now + 0.0004)
        }
        var run = FrameCap(ambientFps: 30, unfocusedFps: 10)
        #expect(run.noteInput(at: start) == false)
        for i in 0...480 {
            let now = start + Double(i) / 240
            #expect(run.request(at: now) == .allow)
            run.notePresented(frameStart: now, submitted: now + 0.0004)
        }
        let end = start + STEERED_RUN_MAX
        #expect(run.request(at: end + 0.004) == .defer(until: end + 33_333_333 * 1e-9))
        var gap = FrameCap(ambientFps: 30, unfocusedFps: nil)
        gap.noteInput(at: start)
        #expect(gap.capPeriod(at: start + STEERED_RUN_GAP + 0.05) == nil)
        #expect(gap.capPeriod(at: start + STEERED_IDLE) == nil)
        #expect(gap.capPeriod(at: start + STEERED_IDLE + 0.001) == ambientPeriodFromFps(30))
    }

    @Test func phaseLockDoesNotProduceCatchupBursts() throws {
        for fps in [30, 60] {
            var cap = FrameCap(ambientFps: Float(fps), unfocusedFps: 15)
            #expect(drawCount(&cap) == fps)
        }
        var stalled = FrameCap(ambientFps: 30, unfocusedFps: nil)
        let period = try #require(stalled.capPeriod(at: start))
        stalled.notePresented(frameStart: start, submitted: start + 0.001)
        let late = start + 1.5 * period
        #expect(stalled.request(at: late) == .allow)
        stalled.notePresented(frameStart: late, submitted: late + 0.001)
        #expect(stalled.request(at: late + 0.002) == .defer(until: late + period))
    }

    @Test func focusAndAmbientComposeMonotonically() {
        var cap = FrameCap(ambientFps: 60, unfocusedFps: 30, focused: false)
        #expect(drawCount(&cap) == 30)
        let slower = FrameCap(ambientFps: 20, unfocusedFps: 30, focused: false)
        #expect(slower.capPeriod(at: start) == ambientPeriodFromFps(20))
        var blur = FrameCap(ambientFps: 60, unfocusedFps: 30)
        blur.noteInput(at: start)
        blur.notePresented(frameStart: start, submitted: start + 0.001)
        #expect(blur.steering.isSteered(at: start + 0.005))
        #expect(blur.setFocused(false) == false)
        #expect(!blur.focused)
        #expect(blur.steering == .ambient)
        #expect(blur.request(at: start + 0.005) == .defer(until: start + 33_333_333 * 1e-9))
    }

    @Test func steeringWakesEvenUnfocusedWindows() {
        for focused in [true, false] {
            var cap = FrameCap(ambientFps: 10, unfocusedFps: 1, focused: focused)
            cap.notePresented(frameStart: start, submitted: start + 0.001)
            let until = start + (focused ? 0.1 : 1)
            #expect(cap.request(at: start + 0.005) == .defer(until: until))
            #expect(cap.deadline(start + 0.005) == until)
            let input = start + 0.006
            #expect(cap.noteInput(at: input) == true)
            #expect(!cap.deferred)
            #expect(cap.deadline(input) == nil)
            #expect(cap.request(at: input) == .allow)
            cap.notePresented(frameStart: input, submitted: input + 0.001)
            #expect(cap.request(at: input + 0.004) == .allow)
        }
    }

    @Test func focusGainReleasesExactlyOneRedraw() {
        for ambient: Float? in [60, nil] {
            var cap = FrameCap(ambientFps: ambient, unfocusedFps: 1, focused: false)
            cap.notePresented(frameStart: start, submitted: start + 0.001)
            #expect(cap.request(at: start + 0.004) == .defer(until: start + 1))
            let gain = start + 0.005
            #expect(cap.setFocused(true) == true)
            #expect(cap.steering == .ambient)
            #expect(cap.request(at: gain) == .allow)
            cap.notePresented(frameStart: gain, submitted: gain + 0.001)
            let next: FrameCapDecision = ambient == nil ? .allow : .defer(until: gain + 16_666_667 * 1e-9)
            #expect(cap.request(at: gain + 0.004) == next)
            #expect(cap.setFocused(true) == false)
            #expect(cap.request(at: gain + 0.006) == next)
        }
    }

    @Test func duplicateRequestsStarvationAndNestedPaint() {
        var state = WindowRedraw.idle
        var cap = FrameCap(ambientFps: 30, unfocusedFps: nil)
        #expect(state.step(.ask(start), cap: &cap) == .request)
        #expect(state == .asked(at: start))
        #expect(state.takeOnPaint() == false)
        #expect(state.step(.paint) == .none)
        cap.notePresented(frameStart: start, submitted: start + 0.001)
        #expect(state.step(.ask(start + 0.001), cap: &cap) == .none)
        #expect(state == .paintingAgain)
        #expect(state.step(.painted) == .none)
        #expect(state == .wants)
        #expect(state.step(.turnEnds(now: start + 0.002, paints: true), cap: &cap) == .none)
        #expect(cap.deferred)
        #expect(state == .idle)
        #expect(state.step(.turnEnds(now: start + WindowRedraw.starve + 0.002, paints: true), cap: &cap) == .none)
        for ms in [5, 10, 20, 30] {
            #expect(state.step(.ask(start + 0.001 * Double(ms)), cap: &cap) == .none)
            #expect(state == .idle)
        }
        let due = start + 33_333_333 * 1e-9
        #expect(cap.deadline(due + 0.005) == due + 0.005)
        #expect(cap.takeDue(due) == true)
        #expect(cap.takeDue(due) == false)
        #expect(state.step(.ask(due), cap: &cap) == .request)
        #expect(state.step(.ask(due + 0.001), cap: &cap) == .request)
        #expect(state == .asked(at: due))
        let starved = due + WindowRedraw.starve
        #expect(state.step(.turnEnds(now: starved, paints: false), cap: &cap) == .none)
        #expect(state.step(.turnEnds(now: starved, paints: true), cap: &cap) == .paintNow)
        #expect(state == .painting)
        #expect(state.step(.painted) == .none)
        #expect(state.step(.ask(starved)) == .request)
        #expect(state.step(.drewOutsidePaint) == .none)
        #expect(state.takeOnPaint() == true)
        #expect(state == .idle)
    }

    @Test func urgentResetAndDeadlineClamping() {
        var cap = FrameCap(ambientFps: 30, unfocusedFps: 1, focused: false)
        cap.notePresented(frameStart: start, submitted: start + 0.001)
        let now = start + 0.002
        func deadline(_ c: FrameCap, due: Double?, poll: Double?, motion: Double?) -> Double? {
            c.clampRuntimeDeadline(now: now, poll: due.map { (start, $0) }, pollDeadline: poll,
                                   motionDeadline: motion, subFrameThreshold: 1 / 60)
        }
        #expect(deadline(cap, due: start, poll: start + 0.008, motion: nil) == start + 1)
        #expect(deadline(cap, due: nil, poll: nil, motion: start + 1 / 60) == start + 1)
        let slow = start + 0.2
        #expect(deadline(cap, due: slow, poll: slow, motion: nil) == slow)
        #expect(cap.request(at: now) == .defer(until: start + 1))
        #expect(deadline(cap, due: slow, poll: slow, motion: nil) == start + 1)
        cap.clearDeferred()
        #expect(!cap.deferred)
        #expect(cap.request(at: start + 0.005) == .defer(until: start + 1))
        #expect(cap.admitOnce() == true)
        #expect(cap.request(at: start + 0.006) == .allow)
        cap.notePresented(frameStart: start + 0.006, submitted: start + 0.007)
        #expect(cap.request(at: start + 0.01) == .defer(until: start + 0.006 + 1))
        cap.armUrgent()
        #expect(cap.deadline(now) == now)
        #expect(cap.takeDue(now) == true)
        #expect(cap.request(at: now) == .allow)
        cap.resetTiming()
        #expect(!cap.deferred && !cap.focused && cap.enabled)
        #expect(cap.request(at: start + 0.012) == .allow)
    }
}
