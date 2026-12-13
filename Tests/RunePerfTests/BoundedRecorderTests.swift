import Foundation
import Testing
@testable import RunePerf

@Suite("Bounded frame recording")
struct BoundedRecorderTests {
    @Test func orderedAndLateArrivalsWrapAndPruneWithoutChangingOrder() {
        for capacity in [1, 3, 64, 130] {
            var ring = FrameSampleWindow(capacity: capacity)
            var expected: [FrameSample] = []
            for i in 0..<800 {
                let now = UInt64(i)
                let late = now > 20 && i % 17 == 0
                let sample = FrameSample(window: 1, seq: now, outcome: .drawn,
                                         updateMs: Double(i % 16), renderMs: 10,
                                         timestampMs: late ? now - 20 : now)
                ring.append(sample)
                expected.append(sample)
                if expected.count > capacity { expected.removeFirst() }
                if i % 20 == 0 {
                    let cutoff = now > 13 ? now - 13 : 0
                    ring.prune(before: cutoff)
                    expected.removeAll { $0.timestampMs < cutoff }
                }
                if i % 11 == 0 {
                    #expect(Array(ring) == expected)
                    #expect(ring.latestAnomalies == expected.reversed().filter(\.isAnomaly).prefix(20).map { $0 })
                }
            }
            ring.prune(before: .max)
            #expect(ring.isEmpty)
        }
    }

    @Test func reusedMetricScratchPreservesUnknownSamplesAndQuantiles() {
        let recorder = PerfRecorder(capacity: 127)
        for i in 0..<241 {
            recorder.recordFrame(.init(
                window: UInt64(i % 3), seq: UInt64(i), outcome: .drawn,
                updateMs: i % 3 == 0 ? nil : Double(i), renderMs: 1,
                inputToFrameMs: i % 5 == 0 ? Double(i % 100) : nil,
                gpuMs: nil, allocatedBytes: i == 220 ? .max : nil,
                timestampMs: UInt64(i)
            ))
        }
        let metrics = recorder.frameWindow.metrics()
        #expect(metrics.work == recorder.workMsStats)
        #expect(metrics.inputLatency == recorder.inputToFrameMsStats)
        #expect(metrics.gpu == nil)
        #expect(metrics.allocations?.count == 1)
        #expect(metrics.allocations?.max == Double(UInt64.max))
        #expect(metrics.allocations == recorder.allocatedBytesStats)
        #expect(MemoryLayout<IncidentDetector.MinuteFloor>.size <= 32)
    }

    @Test func sustainedSlowFramesUseSourceWindowAndSaturatingTimestamps() {
        let recorder = PerfRecorder(capacity: 6)
        let detector = IncidentDetector()
        for (i, source) in [7, 8, 7, 8, 7].enumerated() {
            let sample = FrameSample(window: 1, seq: UInt64(i), outcome: .drawn,
                                     updateMs: 20, renderMs: 0, source: UInt64(source),
                                     timestampMs: UInt64(500 - i))
            recorder.recordFrame(sample)
            let incident = detector.detectRecentFrame(
                sample: sample, recent: recorder.frameWindow,
                windowId: sample.window, sourceId: sample.source
            )
            #expect((incident?.kind == .longFrames) == (i == 4))
        }
    }

    @Test func mutatedSamplesAreSanitizedBeforeAdmission() throws {
        let recorder = PerfRecorder()
        var input = FrameSample(window: 1, seq: 2, outcome: .drawn)
        input.updateMs = -12
        input.renderMs = 80
        input.inputToFrameMs = .infinity
        input.gpuMs = .nan
        #expect(!recorder.accept(input))
        let stored = try #require(recorder.recentFrames.first)
        #expect(stored.workMs == nil && stored.updateMs == nil && stored.renderMs == 80)
        #expect(stored.inputToFrameMs == nil && stored.gpuMs == nil)
    }

    #if !os(WASI)
    @Test func boundedQueueRejectsOverflowAndDrainsInOrder() {
        let queue = PerfFileRecorder.BoundedSampleQueue(capacity: 4)
        func sample(_ sequence: UInt64) -> FrameSample {
            .init(window: 1, seq: sequence, outcome: .drawn, timestampMs: sequence)
        }
        for i in 0..<4 { #expect(queue.trySend(sample(UInt64(i)))) }
        for i in 0..<128 {
            #expect(!queue.trySend(sample(.max)))
            guard case .sample(let next) = queue.receive(deadline: nil) else {
                Issue.record("Expected the oldest queued sample")
                return
            }
            #expect(next.seq == UInt64(i))
            #expect(queue.trySend(sample(UInt64(i + 4))))
        }
        queue.close()
        #expect(!queue.trySend(sample(.max)))
        for i in 128..<132 {
            guard case .sample(let next) = queue.receive(deadline: nil) else {
                Issue.record("The closed queue must drain its remaining samples")
                return
            }
            #expect(next.seq == UInt64(i))
        }
        guard case .disconnected = queue.receive(deadline: nil) else {
            Issue.record("Expected disconnect after draining")
            return
        }
    }

    @Test func escapedByteLimitIsExactAcrossFlushesAndPreservesPreviousFileOnError() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("rune-perf-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("sample.json")
        let input: [String: Any] = [
            "a": String(repeating: "\"\u{0}\n\r\t\u{8}\u{c}\\/🐢", count: 2_000),
            "b": [UInt64.max, true, 0.25, NSNull()] as [Any],
            "c": ["test": false],
        ]
        let expected = try JSONSerialization.data(withJSONObject: input, options: [.sortedKeys])
        try PerfStoreWriter.writeAtomicJSON(directory: directory, name: "sample.json",
                                             object: input, limit: expected.count)
        #expect(try Data(contentsOf: destination) == expected)
        #expect(throws: PerfRecorderError.io("performance record exceeds byte cap")) {
            try PerfStoreWriter.writeAtomicJSON(directory: directory, name: "sample.json",
                                                 object: input, limit: expected.count - 1)
        }
        #expect(throws: (any Error).self) {
            try PerfStoreWriter.writeAtomicJSON(directory: directory, name: "sample.json",
                                                 object: ["bad": Double.infinity], limit: 1024)
        }
        #expect(try Data(contentsOf: destination) == expected)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["sample.json"])
        try PerfStoreWriter.writeAtomicJSON(directory: directory, name: "sample.json", object: [:], limit: 2)
        #expect(try Data(contentsOf: destination) == Data("{}".utf8))
    }
    #endif
}
