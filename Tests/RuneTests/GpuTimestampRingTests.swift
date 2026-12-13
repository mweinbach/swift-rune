import Testing
@testable import Rune

@Suite("GPU frame timing")
struct GpuTimestampRingTests {
    @Test func idleAndInFlightStateFollowCompletionAndAbort() throws {
        let ring = GpuTimestampRing()
        #expect(ring.hasIdleSlot && !ring.hasInFlightWork)
        var tickets: [GpuTimestampRing.Ticket] = []
        for sequence in 0..<GPU_TIMER_SLOTS {
            let ticket = try #require(ring.armFrame(UInt64(sequence)))
            if sequence == 0 { #expect(!ring.hasInFlightWork) }
            _ = ring.onSubmitted(deferResolve: sequence.isMultiple(of: 2))
            tickets.append(ticket)
        }
        #expect(!ring.hasIdleSlot && ring.hasInFlightWork)
        ring.complete(tickets[0], gpuUs: 137)
        #expect(ring.pollCompleted().first?.gpuUs == 137)
        #expect(ring.hasIdleSlot && ring.hasInFlightWork)
        _ = ring.pollCompleted(deviceLost: true)
        #expect(ring.hasIdleSlot && !ring.hasInFlightWork)
    }

    @Test func callbacksFollowBothSubmissionPaths() {
        for deferred in [false, true] {
            var phase = SlotPhase()
            #expect(stepSlot(&phase, .mapReady) == nil)
            #expect(stepSlot(&phase, .encode(frameSeq: 5)) == nil)
            #expect(phase == .recorded(frameSeq: 5))
            #expect(stepSlot(&phase, .encode(frameSeq: 6)) == nil)
            #expect(phase == .recorded(frameSeq: 5))
            #expect(stepSlot(&phase, .submitted(deferResolve: deferred)) == (deferred ? .awaitGpuDone : .requestMap))
            if deferred {
                #expect(phase == .awaitingGpu(frameSeq: 5))
                #expect(stepSlot(&phase, .mapReady) == nil)
                #expect(stepSlot(&phase, .gpuWorkDone) == .resolveAndMap)
            }
            #expect(phase == .mapping(frameSeq: 5))
            #expect(stepSlot(&phase, .abortEncode) == nil)
            #expect(stepSlot(&phase, .gpuWorkDone) == nil)
            #expect(stepSlot(&phase, .mapReady) == .readAndUnmap(frameSeq: 5))
            #expect(phase == .idle)
            #expect(stepSlot(&phase, .mapReady) == nil)
            stepSlot(&phase, .encode(frameSeq: 8))
            stepSlot(&phase, .abortEncode)
            #expect(phase == .idle)
            for reset in [SlotEvent.reset, .mapFailed] {
                phase = .mapping(frameSeq: 7)
                #expect(stepSlot(&phase, reset) == .recoverStaging)
                #expect(phase == .idle)
            }
            for initial in [SlotPhase.idle, .recorded(frameSeq: 1), .awaitingGpu(frameSeq: 1)] {
                phase = initial
                #expect(stepSlot(&phase, .reset) == nil)
                #expect(phase == .idle)
            }
        }
    }

    @Test func rejectedWindowSubmitCannotPublishAfterItsSlotIsReused() throws {
        let ring = GpuTimestampRing()
        var abandoned = [GpuTimestampRing.Ticket]()
        for index in 0..<(GPU_TIMER_SLOTS * 2) {
            _ = try #require(ring.armFrame(UInt64(index)))
            ring.holdForWindowSubmit()
            let ticket = try #require(ring.onSubmitted(deferResolve: index.isMultiple(of: 2)))
            if index.isMultiple(of: 2) { ring.complete(ticket, gpuUs: 17) }
            #expect(ring.pollCompleted().isEmpty)
            ring.abortActive()
            abandoned.append(ticket)
        }
        _ = try #require(ring.armFrame(41))
        ring.holdForWindowSubmit()
        let current = try #require(ring.onSubmitted(deferResolve: true))
        ring.finishWindowSubmit()
        for ticket in abandoned { ring.complete(ticket, gpuUs: 23) }
        #expect(ring.pollCompleted().isEmpty)
        ring.complete(current, gpuUs: 61)
        #expect(Array(ring.pollCompleted()) == [GpuTimestampSample(frameSeq: 41, gpuUs: 61)])
    }

    @Test func noStallAndNoCrossTalkAfterReuse() throws {
        let ring = GpuTimestampRing()
        var pending: [GpuTimestampRing.Ticket] = []
        for seq in 100..<(100 + GPU_TIMER_SLOTS) {
            #expect(ring.armFrame(UInt64(seq)) != nil)
            pending.append(try #require(ring.onSubmitted(deferResolve: seq % 2 == 0)))
        }
        #expect(ring.armFrame(104) == nil)
        #expect(ring.pollCompleted().isEmpty)
        ring.complete(pending[0], gpuUs: 400)
        #expect(Array(ring.pollCompleted()) == [GpuTimestampSample(frameSeq: 100, gpuUs: 400)])
        let next = try #require(ring.armFrame(200))
        #expect(next.index == pending[0].index)
        #expect(next.generation != pending[0].generation)
        #expect(ring.onSubmitted(deferResolve: true) == next)
        ring.complete(pending[0], gpuUs: 123)
        #expect(ring.pollCompleted().isEmpty)
        ring.complete(next, gpuUs: 800)
        ring.complete(pending[0], gpuUs: nil)
        ring.complete(pending[2], gpuUs: 0)
        ring.complete(pending[3], gpuUs: nil)
        ring.complete(pending[1], gpuUs: 350)
        let samples = ring.pollCompleted()
        #expect(samples.len == 3)
        #expect(Array(samples.iter()) == [
            GpuTimestampSample(frameSeq: 200, gpuUs: 800),
            GpuTimestampSample(frameSeq: 101, gpuUs: 350),
            GpuTimestampSample(frameSeq: 102, gpuUs: 0)
        ])
        #expect(ring.pollCompleted().isEmpty)
    }

    @Test func abortedDeviceLostAndFullBatches() throws {
        let ring = GpuTimestampRing()
        let cancelled = try #require(ring.armFrame(1))
        ring.abortActive()
        #expect(ring.onSubmitted(deferResolve: false) == nil)
        ring.complete(cancelled, gpuUs: 1)
        #expect(ring.pollCompleted().isEmpty)
        ring.armFrame(2)
        let lost = try #require(ring.onSubmitted(deferResolve: true))
        #expect(ring.pollCompleted(deviceLost: true).isEmpty)
        for seq in 3...6 {
            let ticket = try #require(ring.armFrame(UInt64(seq)))
            #expect(ring.onSubmitted(deferResolve: false) == ticket)
            ring.complete(lost, gpuUs: 1)
            ring.complete(ticket, gpuUs: UInt32(seq))
        }
        var batch = ring.pollCompleted()
        batch.push(GpuTimestampSample(frameSeq: 7, gpuUs: 7))
        #expect(batch.count == 4)
        #expect(batch.map(\.frameSeq).sorted() == [3, 4, 5, 6])
    }

    @Test func conversionRoundsSaturatesAndRejectsInvalidIntervals() {
        #expect(ticksToGpuUs(10_000, 1_510_000, 1) == 1_500)
        #expect(ticksToGpuUs(100, 1_600, 1) == 2)
        #expect(ticksToGpuUs(100, 1_599, 1) == 1)
        #expect(ticksToGpuUs(1_000, 13_000, 83.333) == 1_000)
        #expect(ticksToGpuUs(50, 250_050, 10) == 2_500)
        #expect(ticksToGpuUs(42, 42, 1) == 0)
        #expect(ticksToGpuUs(0, .max, 1000) == .max)
        #expect(ticksToGpuUs(0, 0, 1) == nil)
        #expect(ticksToGpuUs(500, 400, 1) == nil)
        for period: Float in [0, -1, .nan, .infinity] {
            #expect(ticksToGpuUs(10, 1_000, period) == nil)
        }
    }

    @Test func drawCountersResetBetweenFrames() {
        let counters = FrameDrawCounters()
        #expect(counters.take() == FrameDrawStats())
        counters.addPass()
        counters.addPasses(2)
        counters.addDraws(7)
        counters.addDraws(5)
        #expect(counters.take() == FrameDrawStats(drawCalls: 12, renderPasses: 3))
        #expect(counters.take() == FrameDrawStats())
        counters.addDraws(100_000)
        counters.addPasses(500)
        counters.addDraws(.max)
        counters.addPasses(.max)
        #expect(counters.take() == FrameDrawStats(drawCalls: .max, renderPasses: .max))
        counters.markTimestampsWritten()
        #expect(counters.takeTimestampsWritten())
        #expect(!counters.takeTimestampsWritten())
        counters.addDraws()
        counters.addPass()
        counters.markTimestampsWritten()
        counters.reset()
        #expect(counters.take() == FrameDrawStats())
        #expect(!counters.timestampsWritten)
    }
}
