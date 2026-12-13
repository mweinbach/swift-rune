import Testing
@testable import Rune

@Suite("Media clock drift and readiness")
struct MediaClockBoundaryTests {
    @Test func indicesAndRates() {
        #expect(FrameIndex(-1).clampNonNegative() == .zero)
        #expect(FrameIndex.zero.isNonNegative)
        #expect(FrameIndex(.max).next() == FrameIndex(.max))
        #expect(FrameIndex(.min).prev() == FrameIndex(.min))
        #expect(FrameIndex(.max).checkedAdd(1) == nil)
        #expect(FrameIndex(.min).checkedSub(1) == nil)
        #expect(FrameRate.ntsc23_976.description == "24000/1001 fps")
        #expect(FrameRate.fps60.description == "60 fps")
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func durationsUseTheFullUnsignedMediaTimeRange() {
        let exact = Duration.seconds(UInt64.max) + .nanoseconds(999_999_999)
        let time = RationalTime(exact)
        #expect(time.toDurationRound() == exact)
        #expect(FrameRate.fps60.frameAtDuration(exact) == FrameIndex(.max))
        let above = RationalTime(exact + .nanoseconds(1))
        #expect(above.toDurationFloor() == nil)
        let carry = RationalTime(exact + Duration(attoseconds: 500_000_000))
        #expect(carry.toDurationFloor() == exact)
        #expect(carry.toDurationRound() == nil)
        #expect(carry.toDurationCeil() == nil)
        #expect(RationalTime(Duration(attoseconds: .min)).isNegative)
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func exactUnitsAndFullWidthArithmetic() throws {
        #expect(FrameIndex(.max).diff(FrameIndex(.min)) == Int128(UInt64.max))
        #expect(RationalTime.zero.isZero)
        #expect(RationalTime.milliseconds(-500).isNegative)
        #expect(RationalTime.milliseconds(-500).description == "-1/2s")
        #expect(RationalTime.microseconds(500).checkedNeg() == .nanoseconds(-500_000))
        #expect(RationalTime(.min, 1)?.checkedNeg() == nil)
        let oneThird = try #require(RationalTime(1, 3))
        let oneSixth = try #require(RationalTime(1, 6))
        #expect(oneSixth.absDiff(oneThird) == oneSixth)
        #expect(oneThird.checkedAdd(oneSixth) == .milliseconds(500))
        #expect(oneThird.toDurationCeil() == .nanoseconds(333_333_334))
        #expect(RationalTime(1, 2_000_000_000)?.toDurationRound() == .nanoseconds(1))
        #expect(FrameRate.fps60.frameAtAudioSamples(.max, sampleRate: 1) == FrameIndex(.max))
        #expect(FrameRate.fps60.frameAtAudioSamples(100, sampleRate: 0) == nil)
        let bigA = try #require(RationalTime((1 << 100) + 1, 1 << 100))
        let bigB = try #require(RationalTime((1 << 100) + 2, 1 << 100))
        let tiny = try #require(RationalTime(1, UInt128.max))
        #expect(tiny.checkedAdd(.zero) == nil)
        #expect(RationalTime.zero.checkedAdd(tiny) == nil)
        #expect(tiny.checkedSub(.zero) == nil)
        #expect(tiny.absDiff(.zero) == nil)
        #expect(tiny.checkedSub(tiny) == .zero)
        #expect(RationalTime(1, UInt128(Int128.max))?.checkedAdd(.zero) != nil)
        #expect(bigA < bigB)
        #expect(bigB.checkedNeg()! < bigA.checkedNeg()!)
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func exactFrameBoundariesAndSteppedRoundTrips() throws {
        for rate in [FrameRate.ntsc23_976, .ntsc29_97, .ntsc59_94, .fps24, .fps30, .fps60] {
            for frame: FrameIndex in [-5, -1, 0, 1, 2, 23, 24, 29, 30, 1_000, 14_385, 17_982] {
                let time = rate.frameTime(frame)
                #expect(rate.frameAtTime(time) == frame)
                #expect(rate.frameAtTime(time.checkedSub(.nanoseconds(1))!) == frame.prev())
                if frame.isNonNegative {
                    #expect(rate.frameAtDuration(time.toDurationCeil()!) == frame)
                } else {
                    #expect(time.toDurationFloor() == nil)
                }
            }
            var clock = MediaFrameClock.stepped(rate)
            var forward: [RationalTime] = [clock.presentationTime]
            for _ in 1...1_500 { forward.append(try clock.stepNext().presentationTime) }
            var previous: [RationalTime] = []
            for _ in 1...1_500 { previous.append(try clock.stepPrev().presentationTime) }
            #expect(previous == Array(forward.dropLast().reversed()))
            #expect(clock.currentFrame == .zero)
            #expect(clock.presentationTime == .zero)
        }
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func tenMinutesOfNTSCPlaybackWithAndWithoutStalls() throws {
        let cases: [(FrameRate, Int, FrameIndex)] = [(.ntsc23_976, 1_024, 14_385), (.ntsc29_97, 512, 17_982)]
        for (rate, quantum, endpoint) in cases {
            var clock = MediaFrameClock.realtime(rate)
            let duration = rate.frameDurationRational
            for sample in stride(from: 0, through: 600 * 48_000, by: quantum) {
                let previous = clock.currentFrame
                let step = try clock.syncAudioSamples(UInt64(sample), sampleRate: 48_000)
                guard step.frame >= previous, step.avOffset >= .zero,
                      step.avOffset < duration, step.droppedFrames == 0 else {
                    Issue.record("Clock drifted at audio sample \(sample) for \(rate)")
                    break
                }
            }
            #expect(try clock.syncAudio(.seconds(600)).frame == endpoint)
            #expect(clock.totalDroppedFrames == 0)
            clock.enterRealtime(originFrame: .zero, originAudio: .zero)
            _ = try clock.syncAudio(.zero)
            var elapsed: Int64 = 0
            var dropped: UInt64 = 0
            var iteration = 0
            while elapsed < 600_000 {
                elapsed = min(elapsed + (iteration % 20 == 0 ? 250 : 16), 600_000)
                let previous = clock.currentFrame
                let step = try clock.syncAudio(.milliseconds(elapsed))
                dropped += UInt64(max(0, step.frame.diff(previous) - 1))
                guard step.totalDroppedFrames == dropped, step.avOffset >= .zero, step.avOffset < duration else {
                    Issue.record("Unexpected phase or dropped count at \(elapsed) ms for \(rate)")
                    break
                }
                iteration += 1
            }
            #expect(clock.totalDroppedFrames > 0)
            #expect(clock.enterSteppedAtCurrent().frame == endpoint)
            try clock.seekFrame(500)
            clock.enterRealtimeFromCurrent(originAudio: .seconds(10))
            #expect(try clock.syncAudio(.seconds(610)).frame == endpoint.saturatingAdd(500))
        }
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func failureOrderAndBarrierState() throws {
        var clock = MediaFrameClock.stepped(.fps25)
        let tokens = try clock.registerReadinessMany([.videoDecoder, .image, .font])
        #expect(clock.barrierStatus?.isPending == true)
        let failed = try clock.markFailed(tokens[2], reason: "third")
        #expect(failed.status?.isFailed == true)
        #expect(clock.barrier?.isFinished == false)
        try clock.markFailed(tokens[0], reason: "first")
        try clock.markReady(tokens[1])
        #expect(clock.barrier?.isReady == false)
        #expect(clock.barrier?.isFinished == true)
        #expect(clock.barrier?.failures.map(\.reason) == ["first", "third"])
        #expect(clock.barrier?.readyCount == 1)
        clock.setRate(.fps30)
        let stale = try clock.markReady(tokens[1])
        #expect(stale.isStale)
        #expect(stale.status == nil)
        #expect(clock.barrier?.isReady == true)
        #expect(throws: ClockError.wrongMode(expected: .realtime, actual: .stepped)) {
            try clock.syncAudio(.seconds(0))
        }
    }
}
