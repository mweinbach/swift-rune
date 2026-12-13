import Foundation
import Rune
import Testing
import class RunePerf.MemoryGauge
import class RunePerf.ProcessCountingAllocator
@testable import RunePerfMonitor

// FNV-1a of complete canonical exports from the pinned Rust writer with
// live process gauges removed. These samples have no input or motion events.
// Their only change in #6562 is the updated dictionary before "other".
private func canonicalDigest(_ capture: CaptureExport) -> UInt64 {
    capture.toJSONString().utf8.reduce(0xcbf29ce484222325) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
}

@Suite("Performance JSON format")
struct MonitorCaptureFormatTests {
    private let escaped = "span\"quote\\slash\n\t\u{8}\u{C}\u{1}"

    func incident() throws -> CaptureExport {
        let config = MonitorConfig(minimumSamples: 2, exportCapacity: 64)
        let m = try WindowMonitor(config, counter: ProcessCountingAllocator())
            .withHostSpanTable(.init([escaped, "steady"]))
        m.setVisible(true)
        m.setExportRecording(true)
        let spans = m.hostSpans
        m.stage(0, .redraw, .begin, 10)
        m.stage(100, .runtime, .begin, 10)
        spans.notePollPass()
        spans.recordHostSpan(HostSpanId(1)!, start: 0.0001, end: 0.0006) {}
        spans.recordSystemSample("sys_calm", duration: .microseconds(300))
        m.stage(900, .runtime, .end, 10)
        m.stage(1_000, .redraw, .end, 10)
        m.recordCache(0, counts: .init(hits: 40, misses: 10))
        m.observeEncoded(at: 0.001, seq: 10, outcome: .drawn, updateMs: 1, encodeMs: 0.5,
                         inputToFrame: .milliseconds(4),
                         cache: .init(memoHits: 90, memoMisses: 10, paintHits: 80, paintMisses: 20))
        m.stage(20_000, .redraw, .begin, 11)
        m.stage(20_000, .runtime, .begin, 11)
        spans.recordHostSpan(HostSpanId(0)!, start: 0.0205, end: 0.0245) {}
        spans.recordSystemSample("sys\"spike", duration: .microseconds(3_800))
        m.stage(25_000, .runtime, .end, 11)
        m.stage(26_000, .redraw, .end, 11)
        m.observeEncoded(at: 0.026, seq: 11, outcome: .drawn, updateMs: 5, encodeMs: 2.5,
                         inputToFrame: .milliseconds(12))
        m.draw(40_000, 12, 4, 2)
        var history = ProcessHistory()
        history.setExportRecording(true)
        history.push(.init(at: 0.001, usage: .init(footprint: 80 << 20, resident: 100 << 20), heapLiveBytes: 4_096))
        let meta = ExportMeta(app: "app\"test\\\r\n\0", exportedAtMs: 1_796_474_096_789,
                              displayHz: 59.94, scaleFactor: .infinity, viewport: [1_920, 1_080])
        var capture = m.captureExport(at: 0.040, meta: meta, process: history, processStatus: "active")
        capture.setMemoryBreakdown([])
        return capture
    }

    @Test func escapedDictionariesSparseRowsAndCanonicalCaptureMatchRust() throws {
        let capture = try incident()
        let raw = capture.toJSONString()
        #expect(canonicalDigest(capture) == 0xbe0a2d109118d2fd)
        #expect(!raw.contains("NaN") && !raw.contains("inf") && !raw.contains("Inf"))
        #expect(raw.contains(#""displayHz": 59.94,"#))
        let parsed = try capture.jsonObject()
        #expect(parsed["schema"] as? String == exportSchemaVersion)
        #expect(parsed["exportedAt"] as? String == "2026-12-05T12:34:56.789Z")
        let meta = try parsed.field("meta")
        #expect(meta["app"] as? String == "app\"test\\\r\n\0")
        #expect(meta["scaleFactor"] is NSNull)
        let dict = try parsed.field("dictionaries")
        #expect(dict["stages"] as? [String] == stageNames)
        #expect(dict["hostSpans"] as? [String] == [escaped, "steady"])
        let rows = try parsed.field("frames").rows()
        #expect(rows.count == 3 && rows.allSatisfy { $0.count == 16 })
        #expect(rows[2][8...15].allSatisfy { $0 is NSNull })
        let spikes = try #require(parsed["spikes"] as? [MonitorObject])
        #expect(spikes.count == 2 && spikes[0]["uninstrumentedRuntimeMs"] as? Double == 1)
        #expect(spikes[1]["allocBytes"] is NSNull && spikes[1]["allocCount"] is NSNull)
        #expect(try spikes[0].field("hostSpansMs")["runtime/" + escaped] as? Int == 4)
        #expect(try parsed.field("memory")["primary"] as? String == "footprint")
        #expect(try parsed.field("summary").field("ring")["hostUnavailableCount"] as? Int == 1)
        #if !os(WASI)
        let stream = OutputStream.toMemory()
        stream.open()
        try capture.writeJSON(to: stream)
        stream.close()
        let written = try #require(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        #expect(written.elementsEqual(raw.utf8))
        #endif
        enum Stopped: Error { case cancelled }
        var count = 0
        #expect(throws: Stopped.self) {
            try capture.writeJSON { _ in
                count += 1
                if count == 3 { throw Stopped.cancelled }
            }
        }
        #expect(count == 3)
    }

    @Test func calendarFiniteNumbersAndSignedOffsets() throws {
        let examples: [(UInt64?, String?)] = [
            (0, "1970-01-01T00:00:00.000Z"),
            (951_782_400_000, "2000-02-29T00:00:00.000Z"),
            (1_709_251_199_999, "2024-02-29T23:59:59.999Z"),
            (4_107_542_400_000, "2100-03-01T00:00:00.000Z"),
            (253_402_300_799_999, "9999-12-31T23:59:59.999Z"),
            (253_402_300_800_000, nil), (.max, nil), (nil, nil),
        ]
        let monitor = try WindowMonitor()
        for (time, expected) in examples {
            let json = try monitor.captureExport(at: 0.04, meta: .init(exportedAtMs: time, displayHz: .nan)).jsonObject()
            if let expected { #expect(json["exportedAt"] as? String == expected) }
            else { #expect(json["exportedAt"] is NSNull) }
            #expect(try json.field("meta")["displayHz"] is NSNull)
        }
        #expect(MonitorJSON.number(Float(-0.0)) == "0")
        #expect(MonitorJSON.number(-1e-8) == "-0.00000001")
        #expect(MonitorJSON.number(1e19) == "10000000000000000000")
        #expect(MonitorJSON.ms(UInt64.max) == "18446744073709551.615")
        let frame = ExportFrame(seq: 0, atUs: 0, outcome: .skipped)
        #expect(frame.rowJSON(seqBase: .max, atBase: .max).hasPrefix("[-18446744073709551615,-18446744073709551615,2,null,"))
    }

    @Test func gaugeAggregationAndOverridesUseOriginalUTF8Names() throws {
        let first = "caf\u{e9}", second = "cafe\u{301}"
        let rows = gaugeBreakdown([(first, 15), (second, 10), (first, -5)])
        #expect(rows.map(\.bytes) == [10, 10])
        #expect(rows.map { Array($0.name.utf8) } == [Array(second.utf8), Array(first.utf8)])
        let monitor = try WindowMonitor()
        var capture = monitor.captureExport(at: 0)
        capture.setMemoryBreakdown(rows)
        let changed = capture.withMemoryBreakdown([(first, 42)])
        #expect(changed.memoryBreakdown.map(\.bytes) == [42, 10])
        #expect(changed.memoryBreakdown.map { Array($0.name.utf8) } == [Array(first.utf8), Array(second.utf8)])
    }

    @Test func gaugeMergeRespectsAppRowsEscapingOrderingAndDuplicateRegistrations() throws {
        let m = try WindowMonitor()
        var empty = m.captureExport(at: 0)
        empty.setMemoryBreakdown([])
        #expect(canonicalDigest(empty) == 0x7d42208f0bcb4cf8)
        #expect(try empty.jsonObject().field("memory")["breakdown"] == nil)
        let report = empty.withMemoryBreakdown([
            ("pages", 128), ("transcripts", 1_024), ("alpha", 2_048), ("pages", 4_096), ("esc\"key\\line\n", 512),
        ])
        #expect(report.memoryBreakdown.map(\.name) == ["pages", "alpha", "transcripts", "esc\"key\\line\n"])
        let values = try report.jsonObject().field("memory").field("breakdown")
        #expect(values.count == 4 && values["pages"] as? Int == 4_096 && values["esc\"key\\line\n"] as? Int == 512)
        let merged = gaugeBreakdown([
            ("full", Int64.max), ("full", Int64.max), ("full", 5), ("negative", Int64.min),
            ("plus", 27), ("plus", -20), ("absent", 0), ("alpha", 7),
        ])
        #expect(merged.map(\.bytes) == [UInt64.max, 7, 7])
        #expect(merged.map(\.name) == ["full", "alpha", "plus"])
        let left = MemoryGauge.heap("test.perf_monitor.dup")
        let right = MemoryGauge.heap("test.perf_monitor.dup")
        let zero = MemoryGauge.heap("test.perf_monitor.zero")
        zero.set(0)
        let a = left.track(1_500)
        let b = right.track(2_500)
        let recorded = report.withProcwatchGauges()
        let measured = recorded.memoryBreakdown.filter { $0.name == "test.perf_monitor.dup" }
        #expect(measured.map(\.bytes) == [4_000])
        #expect(recorded.memoryBreakdown.allSatisfy { $0.name != "test.perf_monitor.zero" })
        let overridden = recorded.withMemoryBreakdown([("test.perf_monitor.dup", 128)])
        a.release()
        b.release()
        let refreshed = recorded.withProcwatchGauges()
        #expect(refreshed.memoryBreakdown.contains { $0.name == "transcripts" && $0.bytes == 1_024 })
        #expect(!refreshed.memoryBreakdown.contains { $0.name == "test.perf_monitor.dup" })
        #expect(overridden.withProcwatchGauges().memoryBreakdown.contains { $0.name == "test.perf_monitor.dup" && $0.bytes == 128 })
    }

    @Test func freezeCapturesGaugeBytesAtFreezeInstant() throws {
        let held = MemoryGauge.heap("test.perf_monitor.frozen")
        let lease = held.track(8_192)
        let monitor = try WindowMonitor()
        monitor.setVisible(true)
        monitor.control(.freeze, at: 0)
        lease.release()
        let frozen = try monitor.captureExport(at: 5).jsonObject().field("memory").field("breakdown")
        #expect(frozen["test.perf_monitor.frozen"] as? Int == 8_192)
        monitor.control(.resume, at: 6)
        #expect(!monitor.captureExport(at: 7).memoryBreakdown.contains { $0.name == "test.perf_monitor.frozen" })
    }

    @Test func anonymousResidentColumnAndResidencyStaySeparateFromHeapRows() throws {
        let monitor = try WindowMonitor()
        var history = ProcessHistory()
        history.setExportRecording(true)
        history.push(.init(at: 0, usage: .init(resident: 128 << 20, anonymousResident: 64 << 20), heapLiveBytes: 12 << 20))
        history.push(.init(at: 1, usage: .init(resident: 125 << 20)))
        let mem = try monitor.captureExport(at: 2, process: history).jsonObject().field("memory")
        let cols = ["atMs", "rss", "footprint", "commit", "heapLive", "rssPeak", "footprintPeak", "anonRss"]
        #expect(mem["cols"] as? [String] == cols)
        let rows = try mem.rows()
        #expect(rows.count == 2 && rows.allSatisfy { $0.count == cols.count })
        #expect(rows[0][7] as? Int == 64 << 20 && rows[1][7] is NSNull)

        var residency = WindowResidency(deviceEpoch: 3, windowID: 99)
        residency[.layerSurfaces].addEvictable(8 << 20, 0, 2)
        residency[.cpuGlyphAtlas].addPinned(512 << 10, 256 << 10)
        var capture = monitor.captureExport(at: 0).withResidency(residency)
        capture.setMemoryBreakdown([("app.transcripts", 1 << 20)])
        #expect(capture.residency == residency && canonicalDigest(capture) == 0x58328d9528ebf5c0)
        let memory = try capture.jsonObject().field("memory")
        #expect(try memory.field("breakdown")["app.transcripts"] as? Int == 1 << 20)
        let res = try memory.field("residency")
        #expect(res["deviceEpoch"] as? Int == 3 && res["windowId"] as? Int == 99)
        #expect(try res.field("gpuLogical")["allocated"] as? Int == 8 << 20)
        #expect(try res.field("gpuLogical")["evictable"] as? Int == 8 << 20)
        #expect(try res.field("cpuHeap")["allocated"] as? Int == 512 << 10)
        let owners = try res.field("owners")
        #expect(owners.count == ResourceOwner.allCases.count)
        #expect(try owners.field("layer_surfaces")["domain"] as? String == "gpu_logical")
        #expect(try owners.field("cpu_glyph_atlas")["domain"] as? String == "cpu_heap")
    }
}
