import Foundation
import Testing
@testable import Rune

@Suite("Frame observers and GPU timing")
struct FrameGpuReportTests {
    @Test func hardwareReportsFollowTheSampledGateAndDoNotLeakBetweenAttempts() throws {
        let gate = FrameGate(true)
        var events = [FrameObservation]()
        var frames = [FrameEncoded]()
        let reports = FrameReports<Void>(onFrameEncoded: { frames.append($0) },
                                         observation: ObservationSlot(gate: gate) { events.append($0) })
        let outside = reports.beginAttempt(gate.state())
        let outer = FrameGpuStats(drawCalls: 38, renderPasses: 2, damagePct: 43)
        reports.setGpuStats(outer)
        gate.setEnabled(false)
        let inner = reports.beginAttempt(gate.state())
        reports.setGpuStats(.init(drawCalls: 9))
        reports.deliverGpuTime(.init(seq: 0, gpuUs: 200))
        reports.record(.init(outcome: .skipped, skipped: .timeout))
        reports.endAttempt(inner)
        #expect(events.isEmpty && frames.first?.gpuStats == nil)
        let metadata = GpuMeta(adapterName: "screen GPU", backend: "vulkan", frameLatency: 2)
        let completion = CompletedGpuTime(seq: 0, gpuUs: 81)
        reports.deliverGpuMeta(metadata)
        reports.deliverGpuTime(completion)
        reports.record(.init())
        reports.endAttempt(outside)
        let frame = try #require(frames.last)
        #expect(frame.gpuStats == outer && frame.seq == 1)
        #expect(events == [.gpuMeta(metadata), .gpuTime(completion), .encoded(frame)])
        reports.record(.init())
        #expect(frames.last?.gpuStats == nil && events.count == 3)
        let json = try JSONEncoder().encode(frame)
        #expect(try JSONDecoder().decode(FrameEncoded.self, from: json) == frame)
    }

    @Test func activeEncoderOnlyLendsTheObserverForGPUCompletions() {
        let meta = GpuMeta(adapterName: "A", backend: "metal")
        let completed = CompletedGpuTime(seq: 12, gpuUs: 183)
        var deliveries: [FrameObservation] = []
        var slot: ObservationSlot?
        let host = HostObservability(.init(onFrameObservation: { event in
            switch event {
            case .gpuTime, .gpuMeta, .encoded, .fastPaths:
                deliveries.append(event)
                // A callback cannot recursively reborrow its own active sink.
                if case .gpuMeta = event { slot?.deliverGpuTime(completed) }
            default: break
            }
        }))
        slot = host.observationSlot
        let reports = FrameReports<Void>(observation: slot)
        let frame = host.enterFrame(reports)
        reports.deliverGpuMeta(meta)
        slot?.deliverEncoded(.init())
        slot?.deliverFastPaths(.init(gateEpoch: 0, seq: 0, remount: .init(), upload: nil))
        reports.deliverGpuTime(completed)
        frame.end()
        reports.endAttempt(frame.savedAttempt)
        #expect(deliveries == [.gpuMeta(meta), .gpuTime(completed)])
    }

    @Test func unchangedAndSkippedConsumeStatsWithoutApplyingThem() {
        var frames = [FrameEncoded]()
        let reports = FrameReports<Void>(onFrameEncoded: { frames.append($0) })
        for outcome in [FrameOutcome.unchanged, .skipped] {
            reports.setGpuStats(.init(drawCalls: 24, damagePct: 50))
            reports.record(.init(outcome: outcome))
            reports.record(.init())
        }
        #expect(frames.count == 4 && frames.allSatisfy { $0.gpuStats == nil })
        let damage = DamageFastPathSnapshot().withProducer(42)
        let sample = FrameFastPaths(gateEpoch: 1, seq: 0, remount: .init(), upload: nil)
        #expect(sample.damage == nil)
        #expect(sample.withDamage(damage).damage == damage)
    }
}
