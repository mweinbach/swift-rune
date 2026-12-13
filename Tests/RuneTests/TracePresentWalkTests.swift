import Foundation
import Testing
@testable import Rune

@Suite("Trace queue preserves presentation order")
struct TracePresentWalkTests {
    private typealias Report = (seq: UInt64, atNs: UInt64?)

    private final class Source: TracePresentSource, @unchecked Sendable {
        private let lock = NSLock()
        private var events: [Report] = []
        func report(_ seq: UInt64, _ time: UInt64?) {
            lock.withLock { events.append((seq, time)) }
        }
        func take() -> [Report] {
            lock.withLock {
                defer { events.removeAll() }
                return events
            }
        }
    }

    // Model submission order directly with an array of lines. A report
    // can be skipped, still pending, or delivered at a millisecond offset.
    private struct Reference {
        struct Pending {
            let frame: Int
            let seq: UInt64?
            let continuous: Bool
            var report: Double??
        }
        var pending: [Pending] = []
        var reports: [(UInt64, Double?)] = []
        var last: Double?
        var output: [String] = []
        var frame = 0

        mutating func poll() {
            for (seq, time) in reports {
                if let index = pending.firstIndex(where: { $0.seq == seq }) {
                    pending[index].report = .some(time)
                }
            }
            reports.removeAll()
        }

        mutating func drain(flush: Bool) {
            poll()
            while let item = pending.first {
                if !flush, item.seq != nil, item.report == nil, frame - item.frame < 32 { return }
                pending.removeFirst()
                var line = "{\"t\":\(item.frame)"
                if let report = item.report {
                    if let report {
                        line += ",\"present_ms\":\(report)"
                        if item.continuous, let last {
                            let duration = ((report - last) * 1000).rounded() / 1000
                            line += ",\"present_dt_ms\":\(duration)"
                        }
                    } else {
                        line += ",\"present_ms\":null"
                    }
                }
                last = item.report ?? nil
                output.append(line + "}")
            }
        }
    }

    @Test func exhaustivePushReportFlushWaitAndTimeoutSequences() {
        let origin: UInt64 = 40_000_000
        var combinations = 1
        for length in 1...5 {
            combinations *= 9
            for order in 0..<combinations {
                let source = Source()
                let queue = TracePresentsQueue(source: source, startNs: origin, hz: 60)
                var expected = Reference()
                var output: [String] = []
                var code = order
                for index in 0..<length {
                    let event = code % 9
                    code /= 9
                    switch event {
                    case 0, 1, 2, 8:
                        let seq: UInt64? = event < 2 ? UInt64(event + 1) : nil
                        let continuous = event != 1
                        for _ in 0..<(event == 8 ? 32 : 1) {
                            expected.frame += 1
                            let line = "{\"t\":\(expected.frame)"
                            queue.push(lineWithoutBrace: line, seq: seq, continuous: continuous,
                                       targetMs: nil, into: &output)
                            expected.pending.append(.init(frame: expected.frame, seq: seq,
                                                          continuous: continuous))
                            expected.drain(flush: false)
                        }
                    case 3, 4, 5:
                        let seq: UInt64 = event == 4 ? 2 : 1
                        let micros = UInt64(index + 1) * 7333
                        source.report(seq, event == 5 ? nil : origin + 1000 * micros)
                        expected.reports.append((seq, event == 5 ? nil : Double(micros) / 1000))
                    case 6:
                        queue.flush(into: &output)
                        expected.drain(flush: true)
                    default:
                        expected.poll()
                        let waiting = expected.pending.contains { $0.seq != nil && $0.report == nil }
                        guard queue.hasOutstandingPresents() == waiting else {
                            Issue.record("Waiting disagreed after event \(index) of \(order) with length \(length)")
                            return
                        }
                    }
                    guard output == expected.output else {
                        Issue.record("Output differed after event \(index) of \(order) with length \(length)")
                        return
                    }
                }
                queue.flush(into: &output)
                expected.drain(flush: true)
                guard output == expected.output else {
                    Issue.record("Flushing disagreed after sequence \(order) with length \(length)")
                    return
                }
            }
        }
    }

    @Test func cadenceRequiresTwoConsecutiveLandedFrames() {
        let source = Source()
        let queue = TracePresentsQueue(source: source, startNs: 20_000_000, hz: 60)
        var lines: [String] = []
        let frames: [UInt64?] = [30_000_000, 38_500_000, 520_000_000, nil, 530_000_000, 12_000_000]
        for (index, time) in frames.enumerated() {
            let seq = UInt64(index)
            source.report(seq, time)
            queue.push(lineWithoutBrace: "{\"t\":\(index)", seq: seq, continuous: index != 2,
                       targetMs: nil, into: &lines)
        }
        #expect(lines == [
            "{\"t\":0,\"present_ms\":10.0}",
            "{\"t\":1,\"present_ms\":18.5,\"present_dt_ms\":8.5}",
            "{\"t\":2,\"present_ms\":500.0}",
            "{\"t\":3,\"present_ms\":null}",
            "{\"t\":4,\"present_ms\":510.0}",
            "{\"t\":5,\"present_ms\":-8.0,\"present_dt_ms\":-518.0}",
        ])
    }
}
