import Testing
import Rune
@testable import RunePerfMonitor

extension WindowMonitor {
    func feed(_ millis: Double, _ gateEpoch: UInt64, _ seq: UInt64, _ runtime: UInt64,
              _ bounded: UInt64, _ style: UInt64, _ upload: UploadFastPathSnapshot?,
              interior: UInt64 = 0, work: Double = 2) {
        let remount = RemountFastPathSnapshot(producerID: runtime, bounded: bounded,
                                              blockers: .init(boundaryStyle: style, interiorHazard: interior))
        observe(.fastPaths(.init(gateEpoch: gateEpoch, seq: seq, remount: remount, upload: upload)))
        draw(millis * 1_000, seq, work, 0)
    }
}

func simulatedUpload(_ device: UInt64, _ stats: UInt64, _ writes: UInt64, _ hits: UInt64,
                     patched: UInt64 = 0, fallback: UInt64 = 0, layer: UInt64 = 0) -> UploadFastPathSnapshot {
    let scanned = (writes - hits) * 100
    return UploadFastPathSnapshot(
        writeCalls: writes, patchedCalls: patched, prefixHits: hits, prefixFallbacks: fallback,
        skippedPrefixInstances: hits * 200, skippedPrefixBytes: hits * 200 * 128,
        scannedInstances: scanned, scannedBytes: scanned * 128, comparedInstances: scanned + hits * 3,
        proofComparedInstances: hits * 3, uploadedSpans: writes, uploadedInstances: writes * 10,
        uploadedBytes: writes * 10 * 128,
        rejectReasons: .init(atlasEpochChanged: fallback - layer, layerOrEffectActive: layer)
    ).withProducer(deviceEpoch: device, statsEpoch: stats)
}

func ordinaryFastPathWindow() throws -> WindowMonitor {
    let m = try WindowMonitor()
    m.setVisible(true)
    m.setExportRecording(true)
    m.feed(1, 1, 10, 42, 500, 120, simulatedUpload(7, 3, 10_000, 6_000, patched: 400, fallback: 500, layer: 350),
           interior: 80)
    m.feed(2, 1, 11, 42, 503, 121, simulatedUpload(7, 3, 10_005, 6_002, patched: 401, fallback: 501, layer: 351),
           interior: 80, work: 2.2)
    m.feed(3, 1, 12, 42, 506, 122, simulatedUpload(7, 3, 10_010, 6_005, patched: 401, fallback: 501, layer: 351),
           interior: 80, work: 2.4)
    return m
}

@Suite("Monitor fast paths")
struct MonitorFastPathTests {
    @Test func hiddenMonitorDoesNotAllocateFastPathState() throws {
        #expect(MemoryLayout<ExportFrame>.stride <= 160)
        #expect(MemoryLayout<FrameCacheCounts>.size == 16)
        let monitor = try WindowMonitor()
        #expect(monitor.retainedBytes == MemoryLayout<LatencyHistogram>.size)
        #expect(!monitor.gate.enabled)
        if monitor.gate.enabled { monitor.feed(1, 1, 0, 1, 3, 0, nil) }
        #expect(monitor.snapshot(at: 0.001).fastPaths == nil)
        #expect(monitor.retainedBytes == MemoryLayout<LatencyHistogram>.size)
    }

    @Test func firstSampleIsBaselineAndCPUHasNoUploadGroup() throws {
        let m = try WindowMonitor()
        m.setVisible(true)
        m.feed(1, 1, 10, 42, 500, 120, simulatedUpload(7, 3, 10_000, 6_000, patched: 400, fallback: 500, layer: 350),
               interior: 80)
        let base = try #require(m.snapshot(at: 0.001).fastPaths)
        #expect(base.remount.observedSamples == 1 && base.remount.classified == 0)
        #expect(base.remount.blocked == 0 && base.remount.bounded == 0 && base.remount.boundedRate == nil)
        let gpu = try #require(base.upload)
        #expect(gpu.observedSamples == 1 && gpu.writeCalls == 0 && gpu.candidateCalls == 0)
        #expect(gpu.writeCallHitRate == nil && gpu.candidateHitRate == nil)
        let sample = try #require(ordinaryFastPathWindow().snapshot(at: 0.003).fastPaths)
        let cpu = sample.remount
        #expect(cpu.observedSamples == 3 && cpu.intervalResets == 0)
        #expect(cpu.bounded == 6 && cpu.blocked == 2 && cpu.classified == 8 && cpu.boundedRate == 0.75)
        #expect(cpu.blockers.boundaryStyle == 2 && cpu.blockers.interiorHazard == 0)
        let split = try #require(sample.upload)
        #expect(split.observedSamples == 3 && split.writeCalls == 10)
        #expect(split.prefixHits == 5 && split.prefixFallbacks == 1 && split.candidateCalls == 6)
        #expect(split.noCandidateCalls == 3 && split.patchedCalls == 1 && split.otherCalls == 4)
        #expect(split.candidateHitRate == 5 / 6.0 && split.writeCallHitRate == 0.5)
        #expect(split.rejectReasons.layerOrEffectActive == 1)
        let cpuWindow = try WindowMonitor()
        cpuWindow.setVisible(true)
        let reservedVisibleBuffers = cpuWindow.retainedBytes - MemoryLayout<LatencyHistogram>.size
        cpuWindow.feed(1, 1, 1, 9, 10, 2, nil)
        cpuWindow.feed(2, 1, 2, 9, 14, 3, nil)
        let cpuOnly = try #require(cpuWindow.snapshot(at: 0.002).fastPaths)
        #expect(cpuOnly.remount.bounded == 4 && cpuOnly.upload == nil)
        #expect(cpuWindow.retainedBytes == MemoryLayout<LatencyHistogram>.size + reservedVisibleBuffers +
                FastPathObserver.retainedBytes)
        cpuWindow.setVisible(false)
        cpuWindow.releaseExportRing()
        // Release drops the observer but preserves the rolling history and
        // the plot/statistics buffers that setVisible pre-reserved for it.
        #expect(cpuWindow.retainedBytes - reservedVisibleBuffers == MemoryLayout<LatencyHistogram>.size)
        #expect(cpuWindow.latestFrame?.seq == 2)
    }

    @Test func explicitFreezeTriggerFreezeAndClearNeverFallBackToLive() throws {
        let m = try WindowMonitor(.init(workBudget: .milliseconds(5)))
        m.setVisible(true)
        m.control(.freeze, at: 0.0005)
        m.feed(1, 1, 1, 1, 30, 3, simulatedUpload(1, 1, 20, 10))
        #expect(m.snapshot(at: 0.002).fastPaths == nil)
        m.control(.clear, at: 0.0025)
        #expect(m.snapshot(at: 0.0025).capture == .frozen && !m.gate.enabled)
        m.control(.resume, at: 0.0025)
        m.feed(3, 1, 1, 1, 10, 0, simulatedUpload(1, 1, 10, 5))
        m.feed(4, 1, 2, 1, 15, 2, simulatedUpload(1, 1, 14, 8, fallback: 1, layer: 1))
        m.control(.freeze, at: 0.0045)
        m.feed(5, 1, 3, 1, 99, 99, simulatedUpload(1, 1, 99, 99))
        let pinned = try #require(m.snapshot(at: 0.005).fastPaths)
        #expect(pinned.remount.bounded == 5 && pinned.remount.blocked == 2 && pinned.upload?.writeCalls == 4)
        m.control(.clear, at: 0.0055)
        #expect(m.snapshot(at: 0.006).fastPaths == nil)
        m.control(.arm, at: 0.006)
        m.feed(7, 3, 10, 1, 100, 10, simulatedUpload(1, 1, 50, 20, fallback: 2, layer: 2))
        m.feed(8, 3, 11, 1, 104, 11, simulatedUpload(1, 1, 54, 23, fallback: 3, layer: 3), work: 8)
        #expect(m.snapshot(at: 0.008).capture == .frozen)
        m.feed(9, 3, 12, 1, 200, 50, simulatedUpload(1, 1, 90, 60, fallback: 3, layer: 3))
        let trigger = try #require(m.snapshot(at: 0.009).fastPaths)
        #expect(trigger.remount.observedSamples == 2 && trigger.remount.bounded == 4 && trigger.remount.blocked == 1)
        let upload = try #require(trigger.upload)
        #expect(upload.observedSamples == 2 && upload.writeCalls == 4)
        #expect(upload.prefixHits == 3 && upload.prefixFallbacks == 1)
    }

    @Test func countersResetIndependentlyOnRendererRollbackGateAndWindowChange() throws {
        let m = try WindowMonitor()
        let other = try WindowMonitor()
        m.setVisible(true)
        other.setVisible(true)
        m.feed(1, 1, 1, 101, 10, 0, simulatedUpload(1, 1, 100, 80))
        m.feed(2, 1, 2, 101, 16, 2, simulatedUpload(1, 1, 110, 88, fallback: 1, layer: 1))
        other.feed(1.5, 1, 1, 202, 40, 5, simulatedUpload(1, 9, 500, 100, fallback: 10, layer: 10))
        other.feed(2.5, 1, 2, 202, 41, 8, simulatedUpload(1, 9, 503, 101, fallback: 12, layer: 12))
        #expect(m.snapshot(at: 0.0025).fastPaths?.remount.bounded == 6)
        #expect(other.snapshot(at: 0.0025).fastPaths?.remount.bounded == 1)

        m.feed(3, 1, 3, 101, 18, 2, simulatedUpload(2, 2, 2, 1))
        m.feed(4, 1, 4, 101, 20, 2, simulatedUpload(2, 2, 5, 3))
        let recreated = try #require(m.snapshot(at: 0.004).fastPaths)
        #expect(recreated.remount.observedSamples == 4 && recreated.remount.bounded == 10 && recreated.remount.intervalResets == 0)
        let gpu = try #require(recreated.upload)
        #expect(gpu.observedSamples == 2 && gpu.writeCalls == 3 && gpu.prefixHits == 2 && gpu.intervalResets == 1)
        m.feed(5, 1, 5, 101, 21, 2, simulatedUpload(2, 2, 3, 1))
        let reset = try #require(m.snapshot(at: 0.005).fastPaths?.upload)
        #expect(reset.observedSamples == 1 && reset.writeCalls == 0 && reset.intervalResets == 2)
        m.feed(6, 3, 8, 101, 50, 9, simulatedUpload(2, 2, 20, 10))
        let gap = try #require(m.snapshot(at: 0.006).fastPaths)
        #expect(gap.remount.observedSamples == 1 && gap.remount.bounded == 0 && gap.remount.intervalResets == 1)
        #expect(gap.upload?.observedSamples == 1 && gap.upload?.intervalResets == 3)
        m.feed(7, 3, 9, 303, 2, 0, simulatedUpload(2, 5, 1, 0))
        m.feed(8, 3, 10, 303, 5, 1, simulatedUpload(2, 5, 4, 2))
        let switched = try #require(m.snapshot(at: 0.008).fastPaths)
        #expect(switched.remount.observedSamples == 2 && switched.remount.bounded == 3)
        #expect(switched.remount.intervalResets == 2 && switched.remount.blocked == 1)
        #expect(switched.upload?.observedSamples == 2 && switched.upload?.writeCalls == 3)
        m.control(.arm, at: 0.0085)
        #expect(m.snapshot(at: 0.0085).fastPaths == nil)
    }
}
