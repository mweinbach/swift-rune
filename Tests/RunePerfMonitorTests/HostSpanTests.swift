import Testing
import Rune
@testable import RunePerfMonitor

@Suite("Host attribution")
struct HostSpanTests {
    private let first = HostSpanId(0)!
    private let second = HostSpanId(1)!

    @Test func tableValidationAndCompactBoundedStorage() throws {
        func check<T: Sendable>(_: T.Type) {}
        check(WindowMonitor.self)
        check(HostSpanHandle.self)
        #expect(MemoryLayout<ExportFrame>.stride <= 160)
        #expect(MemoryLayout<FrameCacheCounts>.size == 16)
        #expect(stageNames.count == exportStageCount && stageNames.last == "other")
        #expect(HostSpanId(-1) == nil && HostSpanId(15) != nil && HostSpanId(16) == nil)
        #expect(throws: HostSpanError.emptyTable) { try HostSpanTable([]) }
        #expect(throws: HostSpanError.emptyName(index: 1)) { try HostSpanTable(["ok", ""]) }
        #expect(throws: HostSpanError.duplicateName(first: 0, duplicate: 2)) {
            try HostSpanTable(["a", "b", "a"])
        }
        #expect(throws: HostSpanError.tooManySpans(count: 17, max: 16)) {
            try HostSpanTable((0..<17).map { "s\($0)" })
        }
        let table = try HostSpanTable(["servers.runtime", "run_per_server"])
        #expect(table.name(first) == "servers.runtime" && table.nameByIndex(1) == "run_per_server")
    }

    private func monitor() throws -> WindowMonitor {
        let result = try WindowMonitor().withHostSpanTable(HostSpanTable(["servers", "work", "plugins"]))
        result.setVisible(true)
        return result
    }

    private func summary(_ monitor: WindowMonitor) throws -> HostSpanSummary {
        guard case .available(let summary) = monitor.lastHostAttribution else {
            throw MissingSummary.noSummary
        }
        return summary
    }

    private enum MissingSummary: Error { case noSummary }

    @Test func exclusiveSubtractionAndLazyRelease() throws {
        let m = try monitor()
        let spans = m.hostSpans
        #expect(!spans.isAccumAllocated)
        m.stage(0, .redraw, .begin, 1)
        m.stage(100, .runtime, .begin, 1)
        let answer = spans.recordHostSpan(first, start: 0.00015, end: 0.00095) {
            spans.recordHostSpan(second, start: 0.00025, end: 0.00045) {
                spans.recordHostSpan(first, start: 0.0003, end: 0.00038) {}
            }
            return spans.recordHostSpan(HostSpanId(2)!, start: 0.0006, end: 0.00075) { 42 }
        }
        #expect(answer == 42 && spans.isAccumAllocated)
        m.stage(1_000, .runtime, .end, 1)
        m.stage(1_100, .redraw, .end, 1)
        m.draw(1_100, 1, 1, 0.1)
        let sum = try summary(m)
        #expect(sum.entries.map(\.spanId) == [0, 2, 1])
        #expect(sum.entries.map(\.us) == [530, 150, 120])
        #expect(sum.runtimeAttributedUs == 800 && sum.runtimeAttributedNs == 800_000)
        #expect(sum.omittedUs == 0)
        m.releaseExportRing()
        #expect(!spans.isAccumAllocated)
        m.stage(2_000, .redraw, .begin, 2)
        spans.recordHostSpan(first, start: 0.00201, end: 0.00205) {}
        m.stage(2_100, .redraw, .end, 2)
        m.draw(2_100, 2, 0.1, 0)
        #expect(spans.isAccumAllocated)
        m.setHostSpanTable(.empty)
        #expect(!spans.isAccumAllocated)
    }

    @Test func nestedRuntimeStagesReduceUnattributedTimeWithoutDoubleCounting() throws {
        let m = try monitor()
        m.setExportRecording(true)
        let spans = m.hostSpans
        // The burn is identical in both frames. Only the second frame
        // accounts for the runtime work surrounding the 200 µs host poll.
        m.stage(0, .redraw, .begin, 1)
        m.stage(0, .runtime, .begin, 1)
        spans.recordHostSpan(first, start: 0.0001, end: 0.0003) {}
        m.stage(1_000, .runtime, .end, 1)
        m.stage(1_000, .redraw, .end, 1)
        m.draw(1_000, 1, 1, 0)
        m.stage(2_000, .redraw, .begin, 2)
        m.stage(2_000, .runtime, .begin, 2)
        spans.recordHostSpan(first, start: 0.00205, end: 0.00225) {}
        let nested: [(Double, FrameStage, StageBoundary)] = [
            (250, .input, .begin), (280, .input, .begin), (360, .input, .end), (400, .input, .end),
            (400, .commit, .begin), (430, .commit, .begin), (450, .view, .begin), (550, .view, .end),
            (600, .commit, .end), (650, .commit, .end),
            (650, .layout, .begin), (670, .layout, .begin), (720, .layout, .end), (750, .layout, .end),
            (750, .motion, .begin), (800, .paint, .begin), (820, .paint, .begin), (900, .paint, .end),
            (920, .paint, .end), (950, .motion, .end),
            (1_000, .runtime, .end), (1_000, .redraw, .end),
        ]
        for (offset, stage, edge) in nested { m.stage(2_000 + offset, stage, edge, 2) }
        m.draw(3_000, 2, 1, 0)
        let times = try #require(m.latestFrame?.stages)
        #expect(times.get(.runtime) == .microseconds(300))
        #expect(times.get(.input) == .microseconds(150))
        #expect(times.get(.commit) == .microseconds(150))
        #expect(times.get(.view) == .microseconds(100))
        #expect(times.get(.layout) == .microseconds(100))
        #expect(times.get(.motion) == .microseconds(80))
        #expect(times.get(.paint) == .microseconds(120))
        #expect(times.totalExclusiveNanos == 1_000_000)
        let frames = m.exportSource(at: 0.003).frames
        #expect(frames.map(\.runtimeUninstrumentedUs) == [800, 100])
    }

    @Test func nestedRuneStageSuspendsAndResumesHostSpan() throws {
        let m = try monitor()
        let h = m.hostSpans
        m.stage(0, .redraw, .begin, 7)
        m.stage(0, .runtime, .begin, 7)
        h.recordHostSpan(first, start: 0.0001, end: 0.0009) {
            m.stage(200, .view, .begin, 7)
            h.recordHostSpan(second, start: 0.00025, end: 0.0004) {}
            m.stage(500, .view, .end, 7)
            m.stage(500, .layout, .begin, 7)
            m.stage(550, .text, .begin, 7)
            m.stage(650, .text, .end, 7)
            m.stage(700, .layout, .end, 7)
        }
        m.stage(1_000, .runtime, .end, 7)
        m.stage(1_000, .redraw, .end, 7)
        m.draw(1_000, 7, 1, 0)
        let times = try #require(m.latestFrame?.stages)
        #expect(times.get(.runtime) == .microseconds(500) && times.get(.layout) == .microseconds(100))
        let sum = try summary(m)
        #expect(sum.runtimeAttributedUs == 300)
        #expect(sum.stageAttributedUs[stageIndex(.view)] == 150)
        #expect(sum.stageAttributedUs[stageIndex(.layout)] == 0)
        #expect(sum.entries.map(\.us) == [300, 150])
    }

    @Test func topEightOmissionsPollAndRawNanosecondRanking() throws {
        let m = try monitor()
        m.setHostSpanTable(try .init((0..<10).map { "s\($0)" }))
        let spans = m.hostSpans
        m.stage(0, .redraw, .begin, 0)
        m.stage(0, .runtime, .begin, 0)
        var elapsed = 0
        func charge(_ index: Int, _ duration: Int) {
            let start = Double(elapsed) * 1e-6
            elapsed += duration
            spans.recordHostSpan(HostSpanId(index)!, start: start, end: Double(elapsed) * 1e-6) {}
        }
        spans.notePollPass()
        charge(0, 100)
        spans.notePollPass()
        charge(0, 250)
        for i in 1..<10 { charge(i, i * 20) }
        spans.recordSystemSample("", duration: .seconds(1))
        spans.recordSystemSample("first", duration: .nanoseconds(1_100))
        spans.recordSystemSample("longest", duration: .nanoseconds(1_400))
        spans.recordSystemSample("tie", duration: .nanoseconds(1_400))
        m.stage(Double(elapsed), .runtime, .end, 0)
        m.stage(Double(elapsed), .redraw, .end, 0)
        m.draw(Double(elapsed), 0, 1, 0.2)
        let sum = try summary(m)
        #expect(sum.pollCount == 2 && sum.topSystem == "longest" && sum.topSystemUs == 1)
        #expect(sum.entries.map(\.spanId) == [0, 9, 8, 7, 6, 5, 4, 3])
        #expect(sum.omittedUs == 60 && sum.totalMeasuredUs == 1_250)
        #expect(sum.runtimeAttributedNs == 1_250_000)
    }

    @Test func invalidSpansNeverPoisonStageAccountingOrLaterTokens() throws {
        let m = try monitor()
        let spans = m.hostSpans
        m.stage(0, .redraw, .begin, 1)
        _ = spans.enterSpan(HostSpanId(15)!, at: 0)
        m.stage(500, .redraw, .end, 1)
        m.draw(500, 1, 0.5, 0.1)
        #expect(m.lastHostAttribution == .unavailable(.unknownSpan) && m.latestFrame?.stages != nil)
        m.stage(1_000, .redraw, .begin, 2)
        for i in 0...maxSpanDepth { _ = spans.enterSpan(first, at: 0.001 + Double(i) * 1e-6) }
        m.stage(1_500, .redraw, .end, 2)
        m.draw(1_500, 2, 0.4, 0.1)
        #expect(m.lastHostAttribution == .unavailable(.spanDepthOverflow))
        m.stage(2_000, .redraw, .begin, 3)
        let token = try #require(spans.enterSpan(first, at: 0.00205))
        spans.exitSpan(token, at: 0.0021)
        _ = spans.enterSpan(second, at: 0.00215)
        spans.exitSpan(token, at: 0.0022)
        m.stage(2_300, .redraw, .end, 3)
        m.draw(2_300, 3, 0.3, 0)
        #expect(m.lastHostAttribution == .unavailable(.unbalancedSpan))

        let other = try monitor()
        other.stage(3_000, .redraw, .begin, 4)
        let foreign = try #require(other.hostSpans.enterSpan(first, at: 0.00301))
        m.stage(3_000, .redraw, .begin, 4)
        let own = try #require(spans.enterSpan(first, at: 0.00302))
        spans.exitSpan(foreign, at: 0.00305)
        spans.exitSpan(own, at: 0.00312)
        m.stage(3_200, .redraw, .end, 4)
        m.draw(3_200, 4, 0.2, 0)
        #expect(try summary(m).entries.first?.us == 100)

        m.stage(4_000, .redraw, .begin, 5)
        m.stage(4_010, .runtime, .begin, 5)
        let crossing = try #require(spans.enterSpan(first, at: 0.00402))
        m.stage(4_050, .view, .begin, 5)
        spans.exitSpan(crossing, at: 0.00408)
        m.stage(4_100, .view, .end, 5)
        m.stage(4_150, .runtime, .end, 5)
        m.stage(4_200, .redraw, .end, 5)
        m.draw(4_200, 5, 0.2, 0)
        #expect(m.lastHostAttribution == .unavailable(.unbalancedSpan))
        m.stage(5_000, .redraw, .begin, 6)
        _ = spans.enterSpan(first, at: 0.0049)
        m.draw(5_100, 6, 0.1, 0)
        #expect(m.lastHostAttribution == .unavailable(.nonMonotonicTimestamp))

        m.stage(6_000, .redraw, .begin, 7)
        let stale = try #require(spans.enterSpan(first, at: 0.00601))
        m.stage(6_100, .redraw, .begin, 7)
        spans.exitSpan(stale, at: 0.00612)
        m.stage(6_200, .redraw, .end, 7)
        m.draw(6_200, 7, 0.1, 0)
        #expect(try summary(m).entries.isEmpty)
    }

    @Test func encodingMismatchDoesNotConsumeAndThrownWorkUnwinds() throws {
        enum SampleError: Error { case failed }
        let m = try monitor()
        let spans = m.hostSpans
        m.stage(7_000, .redraw, .begin, 9)
        spans.recordHostSpan(first, start: 0.00701, end: 0.00711) {}
        m.stage(7_200, .redraw, .end, 9)
        m.draw(7_200, 999, 0.2, 0)
        #expect(m.lastHostAttribution == .unavailable(.sequenceMismatch) && m.latestFrame?.stages == nil)
        m.draw(7_200, 9, 0.2, 0)
        #expect(m.latestFrame?.stages != nil)
        #expect(try summary(m).entries.first?.us == 100)
        m.stage(9_000, .redraw, .begin, 10)
        #expect(throws: SampleError.failed) {
            try spans.recordHostSpan(second, start: 0.0091, end: 0.00925) { throw SampleError.failed }
        }
        m.stage(9_300, .redraw, .end, 10)
        m.draw(9_300, 10, 0.3, 0)
        #expect(try summary(m).entries.first == HostSpanEntry(stageIdx: 0, spanId: 1, us: 150))
        m.setExportRecording(true)
        m.stage(10_000, .redraw, .begin, 11)
        m.stage(10_000, .runtime, .begin, 11)
        spans.recordHostSpan(first, start: 0.0100001, end: 0.0100007) {}
        m.stage(10_001.4, .runtime, .end, 11)
        m.stage(10_001.4, .redraw, .end, 11)
        m.draw(10_001.4, 11, 6, 0)
        #expect(m.exportSource(at: 0.1).frames.last?.runtimeUninstrumentedUs == 1)
    }

    @Test func disabledIdleAndDetachedHandlesDoNotReadTheClock() throws {
        var m: WindowMonitor? = try WindowMonitor().withHostSpanTable(HostSpanTable(["work"]))
        let spans = m!.hostSpans
        var calls = 0
        let clock = { calls += 1; return Double(calls) * 0.0001 }
        #expect(spans.recordHostSpan(first, clock: clock) { 123 } == 123)
        m?.setVisible(true)
        _ = spans.recordHostSpan(first, clock: clock) { 456 }
        #expect(calls == 0)
        m?.stage(0, .redraw, .begin, 1)
        spans.recordHostSpan(first, clock: clock) {
            #expect(calls == 1)
            m?.setVisible(false)
        }
        #expect(calls == 1)
        m?.setVisible(true)
        m?.stage(500, .redraw, .begin, 2)
        m = nil
        #expect(spans.recordHostSpan(first, clock: clock) { 789 } == 789)
        #expect(calls == 1)
    }
}
