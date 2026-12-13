import Testing
import Rune
@testable import RunePerfMonitor

@Suite("Observed render attempts in captures")
struct GpuObserverIntegrationTests {
    @Test func encodePublishesMetadataAndCompletesThePreviousGPUQuery() throws {
        let monitor = try WindowMonitor(.init(exportCapacity: 256))
        monitor.setVisible(true)
        monitor.setExportRecording(true)
        let host = HostObservability(.init(onFrameObservation: { monitor.observe($0) }))
        let reports = FrameReports<Void>(observation: host.observationSlot)
        let metadata = GpuMeta(adapterName: "Apple M4 Pro", backend: "metal", presentMode: "Fifo", frameLatency: 2)
        let first = host.enterFrame(reports)
        let initialEncode = FrameStageEmitter.enter(.encode)
        reports.deliverGpuMeta(metadata)
        initialEncode.end()
        first.end()
        reports.setGpuStats(.init(drawCalls: 22, renderPasses: 2, damagePct: 15))
        let seq = reports.drawnWithPresent(at: 0.0015, presentReturned: 0.0016, started: 0, updateMs: 0.8)
        reports.endAttempt(first.savedAttempt)
        #expect(seq == 0)
        monitor.control(.arm, at: 0.005)

        let next = host.enterFrame(reports)
        let followingEncode = FrameStageEmitter.enter(.encode)
        reports.deliverGpuTime(.init(seq: 0, gpuUs: 910))
        followingEncode.end()
        next.end()
        reports.setGpuStats(.init(gpuUs: 640, drawCalls: 40, renderPasses: 3, damagePct: 100,
                                  wholeWhy: "most of it changed"))
        let nextSeq = reports.drawnWithPresent(at: 0.026, presentReturned: 0.0261, started: 0.018, updateMs: 6.5)
        reports.endAttempt(next.savedAttempt)
        #expect(nextSeq == 1)
        let object = try monitor.captureExport(at: 0.03).jsonObject()
        let gpu = try object.field("meta").field("gpu")
        #expect(gpu["adapterName"] as? String == "Apple M4 Pro")
        #expect(gpu["backend"] as? String == "metal")
        #expect(gpu["presentMode"] as? String == "Fifo")
        #expect(gpu["frameLatency"] as? Int == 2)
        #expect(gpu["forcesWholeFrames"] as? Bool == false)
        let frames = try object.field("frames")
        let rows = try frames.rows()
        try #require((frames["cols"] as? [String])?.count == 20 && rows.count == 2)
        #expect(Array(rows[0].suffix(4)) as? [Int] == [910, 22, 2, 15])
        #expect(Array(rows[1].suffix(4)) as? [Int] == [640, 40, 3, 100])
        let spikes = try #require(object["spikes"] as? [MonitorObject])
        #expect(spikes.count == 1 && spikes.first?["seq"] as? Int == 1)
        #expect(spikes.first?["gpuMs"] as? Double == 0.64)
    }
}
