import Testing
import Rune
@testable import RunePerfMonitor

@Suite("Packed performance monitor storage")
struct ExportPackingTests {
    @Test func packedFieldsPreserveBoundaryValuesAndFlagOverruns() throws {
        #expect(MemoryLayout<ExportFrame>.stride <= 152)
        var frame = ExportFrame(seq: 42, atUs: 123_456_789, outcome: .drawn)
        frame.flags = exportFlagStageValid | exportFlagHostValid | exportFlagHasAlloc
        frame.pacingUs = 1_234
        frame.omittedHostUs = 555
        frame.runtimeUninstrumentedUs = 777
        frame.workUs = 4_567
        frame.inputToFrameUs = 9_876
        frame.uiAllocBytes = 262_144
        frame.uiAllocCount = 17
        frame.pollCount = 3
        frame.setGpuStats(.init(drawCalls: 42, renderPasses: 4, damagePct: 19))
        var names = [String]()
        frame.setTopSystem("sys.render", in: &names)
        frame.topSystemUs = 888
        var stages = StageMicroseconds()
        for index in 0..<exportStageCount {
            stages[index] = switch index {
            case 0: 0
            case 1: 1
            case 2: 2_000_000
            case 3: 0xab_cdef
            case 19: 0xff_ffff
            default: UInt32(index * 1_337)
            }
        }
        frame.stagesUs = stages
        var entries = HostSpanEntries()
        var omitted: UInt32 = 0
        for i in 0..<8 {
            let us = i == 7 ? 0x7f_ffff : UInt32((i + 1) * 10_000)
            entries.insert(.init(stageIdx: UInt8(i + 10), spanId: UInt8(i * 2), us: us), omitted: &omitted)
        }
        frame.hostSpans = entries
        #expect(!frame.isSaturated && frame.hasGpuStats)
        #expect(frame.drawCalls == 42 && frame.renderPasses == 4 && frame.damagePct == 19)
        #expect(frame.stagesUs == stages && frame.hostSpanLen == 8 && frame.hostSpans == entries)
        #expect(frame.stageUs(-1) == 0 && frame.stageUs(exportStageCount) == 0)
        #expect(frame.topSystem(from: names) == "sys.render" && frame.topSystemUs == 888)
        #expect(frame.pacingUs == 1_234 && frame.workUs == 4_567 && frame.inputToFrameUs == 9_876)
        #expect(frame.omittedHostUs == 555 && frame.runtimeUninstrumentedUs == 777)
        #expect(frame.uiAllocBytes == 262_144 && frame.uiAllocCount == 17 && frame.pollCount == 3)
        #expect(frame.gpuUs == nil)
        frame.setGpuUs(1_850)
        #expect(frame.gpuUs == 1_850 && !frame.isSaturated)
        frame.setGpuUs(.max)
        #expect(frame.isSaturated && frame.gpuUs == 0xff_fffe)
        frame.setStageUs(20_000_000, at: 4)
        frame.workUs = .max
        frame.inputToFrameUs = .max
        frame.uiAllocBytes = UInt64(UInt32.max) + 1
        entries.insert(.init(stageIdx: 3, spanId: 1, us: 10_000_000), omitted: &omitted)
        frame.hostSpans = entries
        #expect(frame.stageUs(4) == 0xff_ffff)
        #expect(frame.workUs == UInt32.max - 1 && frame.inputToFrameUs == UInt32.max - 1)
        #expect(frame.uiAllocBytes == UInt32.max)
        #expect(frame.hostSpans.first?.us == 0x7f_ffff && frame.hostSpans.first?.stageIdx == 3)
    }

    @Test func namesUseExactAuthoredBytesAndBoundedSlots() {
        var frame = ExportFrame(seq: 1, atUs: 0, outcome: .drawn)
        var names = [String]()
        for name in ["é", "e\u{301}", "é"] { frame.setTopSystem(name, in: &names) }
        #expect(names.count == 2 && frame.topSystemIdx == 1)
        for index in 2..<255 { frame.setTopSystem("name.\(index)", in: &names) }
        frame.topSystemUs = 80
        #expect(frame.topSystemIdx == 255 && !frame.isSaturated)
        frame.setTopSystem("over", in: &names)
        #expect(frame.topSystemIdx == 0 && frame.topSystemUs == 0 && frame.isSaturated)
        #expect(frame.topSystem(from: names) == nil && names.count == 255)
    }

    @Test func visibleMonitorReservesOnlyTheInitialExportBatch() throws {
        let m = try WindowMonitor()
        let hidden = m.retainedBytes
        #expect(hidden <= 5_000)
        m.setExportRecording(true)
        #expect(!m.isExportRingAllocated && m.retainedBytes == hidden)
        m.setVisible(true)
        let visible = m.retainedBytes
        #expect(m.isExportRingAllocated && visible < 220 * 1_024)
        let ring = try #require(ExportRing(capacity: m.config.exportCapacity))
        #expect(ring.allocatedCapacity == 64)
        m.setVisible(false)
        #expect(!m.isExportRingAllocated)
        #expect(visible - m.retainedBytes == ring.retainedBytes)
        m.setVisible(true)
        m.control(.freeze, at: 0)
        m.setVisible(false)
        #expect(m.isExportRingAllocated)
        m.control(.resume, at: 0.01)
        #expect(!m.isExportRingAllocated)
        m.draw(20_000, 1, 1, 0)
        #expect(m.isExportRingAllocated && m.exportFrameCount == 1)
        m.setVisible(true)
        for i in 2...64 { m.draw(Double(i * 20_000), UInt64(i), 1, 0) }
        let at64 = m.retainedBytes
        m.draw(1_300_000, 65, 1, 0)
        #expect(m.retainedBytes == at64 + 64 * MemoryLayout<ExportFrame>.stride)
        m.setVisible(false)
        #expect(m.exportFrameCount == 65)
        m.control(.clear, at: 1.35)
        #expect(!m.isExportRingAllocated && m.exportFrameCount == 0)
    }

    @Test func geometricGrowthPreservesFIFOAndBackfillsNewestMatchingSequence() throws {
        let ring = try #require(ExportRing(capacity: 150))
        for i in 0..<201 {
            let attempt = AttemptRecord(seq: UInt64(i), epoch: 0, at: Double(i), outcome: .drawn,
                                        work: .milliseconds(1), stages: nil,
                                        hostAttr: .unavailable(.interrupted), inputToFrame: nil, uiAlloc: nil,
                                        breached: false, triggerHit: false, quietThresholdUs: 0)
            ring.recordAttempt(attempt)
            let expected = i < 64 ? 64 : (i < 128 ? 128 : 150)
            #expect(ring.allocatedCapacity == expected)
        }
        #expect(ring.frames().map(\.seq) == (51...200).map(UInt64.init))
        #expect(!ring.backfillGpuUs(seq: 50, gpuUs: 11))
        #expect(ring.backfillGpuUs(seq: 51, gpuUs: 12))
        #expect(ring.frames().first?.gpuUs == 12)
        ring.clear()
        #expect(ring.frames().isEmpty && ring.allocatedCapacity == 150)
    }

    @Test func heldAndWorstSpansRemainBoundToTheirOwnDrawnSequence() throws {
        let m = try WindowMonitor().withHostSpanTable(.init(["render"]))
        m.setVisible(true)
        m.stage(0, .redraw, .begin, 1)
        m.stage(100, .runtime, .begin, 1)
        m.hostSpans.recordHostSpan(HostSpanId(0)!, start: 0.00015, end: 0.00095) {}
        m.stage(1_000, .runtime, .end, 1)
        m.stage(1_100, .redraw, .end, 1)
        m.observe(.encoded(.init(updateMs: 4, encodeMs: 2, at: 0.0011, seq: 1, refreshHz: 120)))
        let first = try #require(m.hostSpansForSeq(1))
        #expect(first.runtimeAttributedUs == 800 && m.lastDrawnHostAttribution == .available(first))
        m.observe(.encoded(.init(outcome: .skipped, at: 0.003, seq: 2, refreshHz: .nan)))
        #expect(m.displayHz == 120 && m.lastDrawnHostAttribution == .available(first))
        #expect(m.heldPeakHostSpans(at: 0.1) == first && m.worstHostSpans == first)
        let frozenSnapshot = m.snapshot(at: 0.1)
        for i in 3...185 { m.draw(1_000 * Double(i), UInt64(i), 1, 0) }
        #expect(m.worstHostSpans == nil && m.heldPeakHostSpans(at: 0.2) == first)
        #expect(m.hostSpansForSeq(1) == first && m.heldPeakHostSpans(at: 2) == nil)
        m.control(.freeze, at: 0.2)
        #expect(m.heldPeakHostSpans(at: 2) == first)
        m.setHostSpanTable(.empty)
        #expect(m.worstHostSpans == nil && m.heldPeakHostSpans(at: 2) == nil)
        #expect(frozenSnapshot.heldPeakHostSpans == first && frozenSnapshot.worstHostSpans == first)
    }
}
