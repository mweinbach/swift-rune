import Testing
@testable import Rune
import RuneMotion

@Suite("Gesture arena resolution and recognition")
struct GestureArenaParityTests {
    private struct Candidate: ArenaMember {
        var priority: Int
        var accepts: Bool
        init(_ priority: Int = 0, accepts: Bool = false) {
            self.priority = priority
            self.accepts = accepts
        }
        mutating func onEvent(_ event: ArenaEvent, contacts: ContactTracker,
                              out: inout [RecognizerOutput]) -> ArenaDecision {
            accepts ? .accept : .pending
        }
        mutating func onResolve(_ resolution: ArenaResolution, out: inout [RecognizerOutput]) {
            if resolution == .accepted { out.append(.tap(pos: .zero, time: Double(priority))) }
        }
        mutating func reset() {}
    }

    @Test func duplicateContactUpdatesPositionButPreservesOriginPairAndCentroid() throws {
        var tracker = ContactTracker()
        let first = tracker.down(2, Vec2(1,2), 0)
        let duplicate = tracker.down(2, Vec2(0,8), 0.25)
        #expect(first && !duplicate)
        tracker.down(8, Vec2(0,0), 1)
        #expect(tracker.primaryPair?.0.id == 2 && tracker.primaryPair?.1.id == 8)
        #expect(tracker.centroid == Vec2(0,4) && tracker.meanRadius == 4)
        tracker.down(9, Vec2(4,5), .nan)
        tracker.moveTo(8, Vec2(0,.infinity), 2)
        #expect(tracker.count == 2 && tracker.get(8)?.pos == .zero)
        let old = tracker.up(2)
        #expect(old?.origin == Vec2(1,2) && old?.pos == Vec2(0,8))
        #expect(old?.downTime == 0 && old?.lastTime == 0.25)
        tracker.clear()
        #expect(tracker.centroid == nil && tracker.meanRadius == nil)
    }

    @Test func heldSingleUsesFirstReleaseTimeWhenDoubleTapTimesOut() throws {
        let arena = GestureArena()
        let one = arena.add(TapRecognizer.exclusive())
        let two = arena.add(DoubleTapRecognizer())
        #expect(arena.dispatch(.pointer(.down(1, .zero, 0))).isEmpty)
        #expect(arena.dispatch(.pointer(.up(1, Vec2(3,4), 0.08))).isEmpty)
        let deadline = try #require(arena.nextDeadline)
        #expect(deadline == 0.08 + ArenaDefaults.doubleTapInterval)
        #expect(arena.advanceClock(deadline - 0.001).isEmpty)
        #expect(arena.state == .held && arena.isHeld && arena.winner == nil)
        let result = arena.advanceClock(deadline)
        #expect(result == [ArenaOutput(member: one, output: .tap(pos: Vec2(3,4), time: 0.08))])
        #expect(arena.memberStatus(one) == .accepted && arena.memberStatus(two) == .rejected)
        #expect(arena.state == .resolved && arena.nextDeadline == nil)
        #expect(arena.advanceClock(5).isEmpty)
    }

    @Test(arguments: [true, false])
    func exclusiveTapLosesToSecondTap(_ acceptOnDown: Bool) {
        let arena = GestureArena()
        let one = arena.add(TapRecognizer.exclusive())
        let two = arena.add(DoubleTapRecognizer().withAcceptOnSecondDown(acceptOnDown))
        arena.dispatch(.pointer(.down(1, Vec2(50,60), 1)))
        arena.dispatch(.pointer(.up(1, Vec2(50,60), 1.05)))
        let down = arena.dispatch(.pointer(.down(2, Vec2(58,64), 1.2)))
        let up = arena.dispatch(.pointer(.up(2, Vec2(59,64), 1.26)))
        let expected = acceptOnDown ? RecognizerOutput.doubleTap(pos: Vec2(58,64), time: 1.2)
                                    : RecognizerOutput.doubleTap(pos: Vec2(59,64), time: 1.26)
        #expect(down + up == [ArenaOutput(member: two, output: expected)])
        #expect(down.isEmpty != acceptOnDown)
        #expect(arena.memberStatus(one) == .rejected && arena.winner == two)
        #expect(arena.advanceClock(2).isEmpty)
    }

    @Test func outsideSecondTapReleasesTheFirstAndUnopposedTapFiresImmediately() {
        let arena = GestureArena()
        let tap = arena.add(TapRecognizer.exclusive())
        arena.dispatch(.pointer(.down(1, .zero, 0)))
        #expect(arena.dispatch(.pointer(.up(1, .zero, 0.01))).first?.member == tap)
        arena.reset()
        let double = arena.add(DoubleTapRecognizer())
        arena.dispatch(.pointer(.down(1, .zero, 0)))
        arena.dispatch(.pointer(.up(1, .zero, 0.01)))
        let event = arena.dispatch(.pointer(.down(2, Vec2(30,30), 0.1)))
        #expect(event == [ArenaOutput(member: tap, output: .tap(pos: .zero, time: 0.01))])
        #expect(arena.memberStatus(double) == .rejected)
        arena.clear()
        arena.add(TapRecognizer())
        arena.add(DoubleTapRecognizer())
        arena.dispatch(.pointer(.down(1, .zero, 0)))
        #expect(arena.dispatch(.pointer(.up(1, .zero, 0.02))).count == 1)
        #expect(!arena.isHeld)
    }

    @Test func virtualTimeAndSlopControlLongPress() {
        let arena = GestureArena()
        let long = arena.add(LongPressRecognizer().withDelay(0.6))
        let tap = arena.add(TapRecognizer())
        arena.dispatch(.pointer(.down(1, Vec2(12,8), 10)))
        arena.dispatch(.pointer(.moveTo(1, Vec2(10,10), 10.1)))
        #expect(arena.nextDeadline == 10.6 && arena.advanceClock(10.59).isEmpty)
        let fired = arena.advanceClock(10.6)
        #expect(fired == [ArenaOutput(member: long, output: .longPress(pos: Vec2(10,10), time: 10.6))])
        #expect(arena.memberStatus(tap) == .rejected && arena.nextDeadline == nil)
        #expect(arena.dispatch(.pointer(.up(1, Vec2(10,10), 10.7))).isEmpty)
        arena.reset()
        arena.dispatch(.pointer(.down(3, .zero, 1)))
        arena.dispatch(.pointer(.moveTo(3, Vec2(8,1), 1.3)))
        #expect(arena.advanceClock(2).isEmpty && arena.memberStatus(long) == .rejected)
    }

    @Test func axisClaimSubtractsSlopAndRejectsTheOtherDirection() {
        let arena = GestureArena()
        let tap = arena.add(TapRecognizer())
        let h = arena.add(PanRecognizer.horizontal())
        let v = arena.add(PanRecognizer.vertical())
        arena.dispatch(.pointer(.down(1, .zero, 0)))
        #expect(arena.dispatch(.pointer(.moveTo(1, Vec2(5,4), 0.1))).isEmpty)
        let p = Vec2(12,4)
        let started = arena.dispatch(.pointer(.moveTo(1, p, 0.2)))
        #expect(started == [
            ArenaOutput(member: h, output: .pan(phase: .began, pos: p, dx: 0, dy: 0, totalDx: 0, totalDy: 0,
                                                time: 0.2, cancelled: false)),
            ArenaOutput(member: h, output: .pan(phase: .changed, pos: p, dx: 4, dy: 4, totalDx: 4, totalDy: 4,
                                                time: 0.2, cancelled: false))
        ])
        #expect(arena.memberStatus(tap) == .rejected && arena.memberStatus(v) == .rejected)
        let end = arena.dispatch(.pointer(.up(1, p, 0.25)))
        #expect(end.first?.output == .pan(phase: .ended, pos: p, dx: 0, dy: 0, totalDx: 4, totalDy: 4,
                                          time: 0.25, cancelled: false))
    }

    @Test func priorityAndStableOrderResolveSameStepAndSweep() {
        let arena = GestureArena()
        let low = arena.add(Candidate(-100, accepts: true))
        let first = arena.addWithPriority(Candidate(-50, accepts: true), 8)
        let tied = arena.add(Candidate(8, accepts: true))
        let result = arena.dispatch(.pointer(.down(3, .zero, 1)))
        #expect(result.map { $0.member } == [first] && arena.winner == first)
        #expect(arena.memberStatus(low) == .rejected && arena.memberStatus(tied) == .rejected)
        arena.reset()
        #expect(arena.sweep().first?.member == first)
        arena.reset()
        arena.resolve(first, .reject)
        #expect(arena.winner == nil)
        arena.resolve(tied, .reject)
        #expect(arena.winner == low)
        arena.clear()
        #expect(arena.memberCount == 0 && arena.memberStatus(first) == nil)
    }

    @Test func holdsSuspendSweepAndInvalidReleasesCannotPromote() {
        let arena = GestureArena()
        let a = arena.add(Candidate())
        let b = arena.add(Candidate(1))
        #expect(arena.hold(a) && arena.hold(a))
        #expect(arena.close().isEmpty && arena.sweep().isEmpty && arena.state == .held)
        #expect(arena.release(b).isEmpty && arena.isHeld)
        #expect(arena.release(a).first?.member == b)
        #expect(arena.winner == b && arena.state == .resolved && !arena.hold(a))
    }

    @Test func cancellationAndBlurEndExactlyOnceWithoutGhostTaps() {
        let arena = GestureArena()
        _ = arena.add(TapRecognizer.exclusive())
        _ = arena.add(DoubleTapRecognizer())
        arena.dispatch(.pointer(.down(1, .zero, 0)))
        arena.dispatch(.pointer(.up(1, .zero, 0.01)))
        #expect(arena.blur(0.1).isEmpty && arena.advanceClock(10).isEmpty)
        arena.clear()
        let pan = arena.add(PanRecognizer().withSlop(0))
        arena.dispatch(.pointer(.down(9, .zero, 0)))
        arena.dispatch(.pointer(.moveTo(9, Vec2(4,6), 0.1)))
        let ended = arena.blur(0.2)
        #expect(ended.count == 1 && arena.memberStatus(pan) == .cancelled)
        #expect(ended.first?.output == .pan(phase: .ended, pos: Vec2(4,6), dx: 0, dy: 0,
                                            totalDx: 4, totalDy: 6, time: 0.1, cancelled: true))
        #expect(arena.contacts.isEmpty && arena.cancel().isEmpty)
    }

    @Test func simultaneousPairsSurviveResetAndIgnoreInvalidSamples() {
        let arena = GestureArena()
        let pan = arena.add(PanRecognizer().withSlop(0))
        let pinch = arena.add(PinchRotateRecognizer.pinchOnly().withSpanSlop(0))
        let rotate = arena.add(PinchRotateRecognizer.rotateOnly().withRotateSlopDeg(0))
        arena.allowSimultaneous(pan, pinch)
        arena.allowSimultaneous(pinch, rotate)
        arena.allowSimultaneous(rotate, pan)
        for _ in 0..<2 {
            arena.reset()
            arena.dispatch(.pointer(.down(1, Vec2(.nan, 0), 0)))
            arena.dispatch(.pointer(.down(1, .zero, .infinity)))
            #expect(arena.contacts.isEmpty && arena.areSimultaneous(pan, rotate))
            arena.dispatch(.pointer(.down(1, .zero, 0)))
            arena.dispatch(.pointer(.down(2, Vec2(80,0), 0)))
            let output = arena.dispatch(.pointer(.moveTo(1, Vec2(-20,32), 0.01)))
            #expect(output.count == 6 && arena.winners == [pan, pinch, rotate])
            #expect(arena.dispatch(.pointer(.moveTo(91, .zero, 0.02))).isEmpty)
            #expect(arena.dispatch(.pointer(.moveTo(1, Vec2(.nan,0), 0.03))).isEmpty)
            #expect(arena.cancel().count == 3)
        }
    }

    @Test func dominanceAndContactReplacementKeepIndependentChannelsStable() {
        for mode in [GestureDominance.simultaneous, .dominantLock, .pinchRotateExclusive,
                     .custom(panPinch: false, panRotate: true, pinchRotate: false)] {
            let arena = GestureArena()
            let recognizer = PinchRotateRecognizer().withDominance(mode)
                .withSpanSlop(1).withPanSlop(1).withRotateSlopDeg(1)
            arena.add(recognizer)
            for id in 0..<12 { arena.dispatch(.pointer(.down(UInt64(id), Vec2(Float(id)*80,0), 0))) }
            #expect(arena.contacts.count == 12)
            let result = arena.dispatch(.pointer(.moveTo(1, Vec2(110,-35), 0.1)))
            let channels: [GestureChannel] = result.compactMap {
                switch $0.output {
                case .pan(.began, _, _, _, _, _, _, _): return .pan
                case .pinch(.began, _, _, _, _, _): return .pinch
                case .rotate(.began, _, _, _, _, _): return .rotate
                default: return nil
                }
            }
            switch mode {
            case .simultaneous: #expect(channels == [.pan, .pinch, .rotate])
            case .dominantLock: #expect(channels == [.pan])
            case .pinchRotateExclusive: #expect(channels == [.pan, .pinch])
            case .custom: #expect(channels == [.pan, .rotate])
            }
            #expect(arena.dispatch(.pointer(.cancel(11, .zero, 0.11))).isEmpty)
            #expect(arena.dispatch(.pointer(.up(0, .zero, 0.12))).isEmpty)
            #expect(arena.contacts.primaryPair?.0.id == 1 && arena.contacts.primaryPair?.1.id == 2)
            #expect(arena.dispatch(.pointer(.moveTo(2, Vec2(160,0), 0.13))).isEmpty)
            #expect(arena.dispatch(.pointer(.moveTo(7, Vec2(600,5), 0.14))).isEmpty)
            #expect(arena.blur(0.15).count == channels.count)
        }
    }
}
