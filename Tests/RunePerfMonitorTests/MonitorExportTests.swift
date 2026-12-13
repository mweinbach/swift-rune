import Foundation
import Testing
import Rune
@testable import RunePerfMonitor

typealias MonitorObject = [String: Any]

extension Dictionary where Key == String, Value == Any {
    func field(_ key: String) throws -> MonitorObject {
        try #require(self[key] as? MonitorObject)
    }

    func rows() throws -> [[Any]] { try #require(self["rows"] as? [[Any]]) }
}

extension CaptureExport {
    func jsonObject() throws -> MonitorObject {
        let object = try JSONSerialization.jsonObject(with: Data(toJSONString().utf8))
        return try #require(object as? MonitorObject)
    }
}

@Suite("Performance capture and export")
struct MonitorExportTests {
    @Test func lazyRingWrapsReleasesAndDefersDeactivationWhileFrozen() throws {
        for capacity in [0, Int.max] {
            let m = try WindowMonitor(.init(exportCapacity: capacity))
            m.setExportRecording(true)
            #expect(!m.isExportRingAllocated)
        }
        let m = try WindowMonitor(.init(exportCapacity: 4))
        m.setVisible(true)
        m.draw(0, 0, 1, 0.5)
        #expect(!m.isExportRingAllocated && m.exportFrameCount == 0)
        m.setExportRecording(true)
        #expect(m.isExportRingAllocated)
        for i in 1...6 { m.draw(Double(i) * 1_000, UInt64(i), 1, 0.5) }
        #expect(m.exportFrameCount == 4)
        let wrapped = try m.captureExport(at: 0.006).jsonObject()
        let frames = try wrapped.field("frames")
        let ring = try wrapped.field("summary").field("ring")
        #expect(frames["seqBase"] as? Int == 3 && ring["spanMs"] as? Int == 3)
        #expect(try frames.rows().map { $0[0] as? Int } == [0, 1, 2, 3])
        m.setExportRecording(false)
        #expect(!m.isExportRingAllocated)
        m.setExportRecording(true)
        m.draw(10_000, 10, 6, 1)
        m.control(.freeze, at: 0.010)
        m.setExportRecording(false)
        #expect(m.isExportRingAllocated)
        m.draw(11_000, 11, 9, 1)
        #expect(m.exportFrameCount == 1)
        m.control(.clear, at: 0.012)
        #expect(!m.isExportRingAllocated)
        m.control(.resume, at: 0.013)
        m.setExportRecording(true)
        m.draw(14_000, 14, 6, 1)
        m.control(.freeze, at: 0.014)
        m.setExportRecording(false)
        #expect(m.isExportRingAllocated)
        m.control(.resume, at: 0.015)
        #expect(!m.isExportRingAllocated)
        m.setExportRecording(true)
        m.draw(16_000, 16, 6, 1)
        m.control(.freeze, at: 0.016)
        m.releaseExportRing()
        #expect(!m.isExportRingAllocated)
    }

    @Test func slowNonDrawsRetainedExcludingPacingOnlyTime() throws {
        let m = try WindowMonitor().withHostSpanTable(.init(["poll.work"]))
        m.setVisible(true)
        m.setExportRecording(true)
        m.stage(0, .redraw, .begin, 1)
        m.stage(200, .redraw, .end, 1)
        m.observeEncoded(at: 0.0002, seq: 1, outcome: .unchanged, updateMs: 0.2, encodeMs: 0)
        m.stage(1_000, .redraw, .begin, 2)
        m.stage(1_050, .present, .begin, 2)
        m.stage(3_050, .present, .end, 2)
        m.stage(3_100, .redraw, .end, 2)
        m.observeEncoded(at: 0.0031, seq: 2, outcome: .unchanged, updateMs: nil, encodeMs: nil)
        m.stage(4_000, .redraw, .begin, 3)
        m.stage(4_100, .runtime, .begin, 3)
        m.hostSpans.recordHostSpan(HostSpanId(0)!, start: 0.0041, end: 0.0048) {}
        m.stage(4_900, .runtime, .end, 3)
        m.stage(5_000, .redraw, .end, 3)
        m.observeEncoded(at: 0.005, seq: 3, outcome: .unchanged, updateMs: 1, encodeMs: 0)
        #expect(m.snapshot(at: 0.005).latency.isEmpty && m.exportFrameCount == 1)
        let report = try m.captureExport(at: 0.005, processStatus: "idle").jsonObject()
        let ring = try report.field("summary").field("ring")
        #expect(ring["omittedQuietAttempts"] as? Int == 2)
        let frame = try #require(report.field("frames").rows().first)
        #expect(frame[2] as? Int == 1 && frame[3] is NSNull)
        #expect(frame[11] as? [Int] == [stageIndex(.runtime), 0, 700])
        let all = try WindowMonitor(.init(quietAttemptThresholdUs: 0))
        all.setVisible(true)
        all.setExportRecording(true)
        all.observeEncoded(at: 0, seq: 1, outcome: .skipped, updateMs: nil, encodeMs: nil)
        #expect(all.exportFrameCount == 1)
    }

    @Test func frozenHistoryClipsFutureSamplesReclaimAndSlope() throws {
        var history = ProcessHistory()
        history.setExportRecording(true)
        for (seconds, rss) in [(0, 100), (5, 105), (8, 108), (12, 999)] {
            history.push(.init(at: Double(seconds), usage: .init(resident: UInt64(rss) << 20, privateCommit: 500)))
        }
        history.recordRestReclaim(at: 12, beforeRss: 999 << 20, afterRss: 500 << 20)
        let m = try WindowMonitor()
        m.setVisible(true)
        m.draw(5_000_000, 1, 1, 0)
        m.control(.freeze, at: 8)
        let memory = try m.captureExport(at: 20, process: history, processStatus: "active").jsonObject().field("memory")
        let rows = try memory.rows()
        #expect(rows.count == 3 && rows.map { $0[0] as? Int } == [-5_000, 0, 3_000])
        #expect(memory["lastRestReclaim"] is NSNull)
        let slope = try #require(memory["slopeRssBytesPerSec"] as? Double)
        #expect(abs(slope - 1_048_576) < 2)
    }

    @Test func peakIsPinnedWithHostAttributionAcrossExportRingEviction() throws {
        let m = try WindowMonitor(.init(peakHold: .milliseconds(500), exportCapacity: 64))
            .withHostSpanTable(.init(["peak.span"]))
        m.setVisible(true)
        m.setExportRecording(true)
        for i in 0..<16 { m.draw(Double(i) * 1_000, UInt64(i), 20 + Double(i), 0) }
        m.stage(2_000_000, .redraw, .begin, 100)
        m.stage(2_000_000, .runtime, .begin, 100)
        m.hostSpans.recordHostSpan(HostSpanId(0)!, start: 2.0001, end: 2.0009) {}
        m.stage(2_001_000, .runtime, .end, 100)
        m.stage(2_001_000, .redraw, .end, 100)
        m.draw(2_001_000, 100, 8, 0)
        for i in 1...80 { m.draw(2_002_000 + Double(i) * 1_000, 100 + UInt64(i), 1, 0) }
        let capture = m.captureExport(at: 2.1)
        #expect(capture.spikeCount == 16 && capture.frameCount == 64)
        let spikes = try #require(capture.jsonObject()["spikes"] as? [MonitorObject])
        #expect(spikes.count == 16)
        let held = try #require(spikes.first { $0["seq"] as? Int == 100 })
        #expect(try held.field("hostSpansMs")["runtime/peak.span"] as? Double == 0.8)
    }

    @Test func fastPathsExportStaysOptionalAndPreservesColumns() throws {
        let m = try WindowMonitor()
        m.setVisible(true)
        m.setExportRecording(true)
        m.draw(1_000, 1, 1.5, 0.5)
        let legacy = try m.captureExport(at: 0.001).jsonObject()
        #expect(legacy["fastPaths"] == nil)
        let frames = try legacy.field("frames")
        #expect((frames["cols"] as? [String])?.count == 16)
        #expect(try frames.rows().first?.count == 16)
        m.feed(2, 1, 2, 10, 5, 2, nil)
        let cpu = try m.captureExport(at: 0.002).jsonObject().field("fastPaths")
        #expect(cpu["remount"] != nil && cpu["upload"] == nil)
        let gpu = try ordinaryFastPathWindow().captureExport(at: 0.003).jsonObject()
        let paths = try gpu.field("fastPaths")
        #expect(paths["windowId"] == nil && paths["deviceEpoch"] == nil)
        let remount = try paths.field("remount")
        #expect(remount["classified"] as? Int == 8 && remount["boundedRate"] as? Double == 0.75)
        #expect(try remount.field("blockers")["boundaryStyle"] as? Int == 2)
        let upload = try paths.field("upload")
        #expect(upload["candidateCalls"] as? Int == 6 && upload["writeCallHitRate"] as? Double == 0.5)
        #expect(upload["candidateHitRate"] as? Double == 5 / 6.0)
        #expect(try upload.field("rejectReasons")["layerOrEffectActive"] as? Int == 1)
        #expect(try gpu.field("frames").rows().count == 3)
        #expect(try gpu.field("summary").field("rollingWindow")["samples"] as? Int == 3)
    }
}
