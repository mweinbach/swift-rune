import Foundation
import RuneMotion
import Testing
@testable import Rune

@Suite("Rewind ring budgets, sparse updates and frozen format")
struct RewindTapeStorageTests {
    private typealias Q = RewindTape.Quantized
    private let viewport = Vec2(320, 200)
    private let q: Q = (1, 2, 3, 4, 5)

    @Test func budgetCountsPackedMarksAndGaugeCountsOnlyOwnedLabelBytes() {
        var tape = RewindTape()
        #expect(RewindRecorder.defaultMaxBytes == 2 * 1024 * 1024)
        #expect(RewindRecorder.defaultWindowSeconds == 30)
        #expect(tape.window == 30)
        for recorder in [RewindRecorder(), RewindRecorder.newPrivacySafe()] {
            #expect(recorder.maxBytes == 2 * 1024 * 1024 && recorder.windowSeconds == 30)
        }
        #expect(tape.maxBytes == RewindRecorder.defaultMaxBytes)
        tape.begin(at: 0, viewport: viewport)
        tape.sampleTagged(nodeID: 10, q: q, secure: false, staticName: "static") { "never" }
        tape.sample(nodeID: 11, name: "dynamic", q: q)
        tape.end()
        let budget = tape.bytes
        #expect(tape.ringBytes == 12)
        #expect(budget == 12 + 8 + 2 * 97 + 13)
        #expect(tape.nameHeapBytes == "dynamic".utf8.count)
        #expect(tape.recordUnchanged(writerID: 0, at: 0.001, viewport: viewport) == true)
        #expect(tape.bytes == budget + 8)
        var copy = tape
        copy.privacySafe = true
        #expect(copy.nameHeapBytes == 0)
        #expect(copy.names == ["static", ""])
        #expect(copy.bytes == budget + 8 - "dynamic".utf8.count)
        #expect(tape.names == ["static", "dynamic"])
        #expect(copy.heapBytes == copy.gaugeBytes)
        #expect(tape.heapBytes == tape.gaugeBytes)
    }

    @Test func absoluteWordCompatibilityAtWrappingDeltasAndReappearance() throws {
        let a: Q = (.min, 0, .max, -100, 1)
        let b: Q = (.max, 0, .min, -100, 1)
        var tape = RewindTape()
        for (i, value) in [a, b, nil, a, a].enumerated() {
            tape.begin(at: Double(i) / 3, viewport: viewport)
            if let value { tape.sample(nodeID: 25, name: "dot", q: value) }
            tape.end()
        }
        let full: [UInt32] = [31, 0x80000000, 0, 0x7fffffff, UInt32(bitPattern: -100), 1]
        let expected: [UInt32] = full + [5, 0x7fffffff, 0x80000000, 0] + full
        #expect(tape.words == expected)
        #expect(tape.frames.map(\.len) == [6, 3, 1, 6, 0])
        #expect(tape.frames.map(\.index) == [0, 1, 2, 3, 4])
        #expect(tape.frames.map(\.t) == [0, 0.333333, 0.666667, 1, 1.333333])
        let clip = RewindClip(tape.frozen())
        #expect(Array(clip.frameWords(1)) == [5, 0x7fffffff, 0x80000000])
        #expect(clip.frame(2).isEmpty)
        #expect(clip.frame(3).count == 1)
        let data = try JSONEncoder().encode(clip)
        let decoded = try JSONDecoder().decode(RewindClip.self, from: data)
        #expect(decoded == clip)
        #expect(decoded.frameWords(0).elementsEqual(full))
        #expect(decoded.frameWords(4).isEmpty)
    }

    @Test func authoredClipPreservesExactTimesAndDistinctUTF8Keys() {
        let a = RewindElementSnapshot(key: "\u{e9}", rect: .fromXYWH(1.01, 2, 3, 4), opacity: 1)
        let b = RewindElementSnapshot(key: "e\u{301}", rect: .fromXYWH(9.09, 2, 3, 4), opacity: 1)
        let frames = [
            RewindFrame(index: 17, timeSeconds: 1.123456789, elements: [a, b]),
            RewindFrame(index: 4, timeSeconds: 0.0000001, elements: [b, a]),
        ]
        let clip = RewindClip(frames: frames)
        #expect(clip.frames == frames)
        #expect(clip.id(forKey: a.key) == 0)
        #expect(clip.id(forKey: b.key) == 1)
        var tape = RewindTape()
        tape.begin(at: 0, viewport: viewport)
        tape.sample(key: a.key, q: q)
        tape.sample(key: b.key, q: q)
        tape.end()
        #expect(tape.names.count == 2)
    }

    @Test func sparseUpdatesPreflightIdentityAndMaintainTheFullRecordingBaseline() {
        var tape = RewindTape()
        tape.begin(at: 0, viewport: viewport)
        for node in 1...2 { tape.sample(nodeID: UInt64(node), name: "node-\(node)", q: q) }
        tape.end(writerID: 5)
        let full = tape.words
        let after: Q = (.min, 2, 3, 4, 5)
        #expect(tape.recordSlotDeltas(writerID: 5, at: 1, viewport: viewport,
                                       deltas: [(1, after, true), (9, q, false)]) == false)
        #expect(tape.recordSlotDeltas(writerID: 6, at: 1, viewport: viewport, deltas: []) == false)
        #expect(tape.recordSlotDeltas(writerID: 5, at: 1, viewport: Vec2(0, 0), deltas: []) == false)
        #expect(tape.words == full)
        #expect(tape.names == ["node-1", "node-2"])
        #expect(tape.recordSlotDeltas(writerID: 5, at: 1, viewport: viewport,
                                      deltas: [(1, after, true), (2, q, false)]) == true)
        #expect(tape.names == ["", "node-2"])
        #expect(tape.words == full + [1, 0x80000000])
        tape.begin(at: 2, viewport: viewport)
        tape.sample(nodeID: 1, name: "redacted", q: after)
        tape.end(writerID: 5)
        #expect(tape.words == full + [1, 0x80000000, 32])
        #expect(tape.recordSlotDeltas(writerID: 5, at: 3, viewport: viewport, deltas: [(2, q, false)]) == false)
        tape.paused = true
        #expect(tape.recordSlotDeltas(writerID: 99, at: 3, viewport: viewport, deltas: []) == true)
        #expect(tape.frames.count == 3)
        tape.paused = false
        #expect(tape.recordSlotDeltas(writerID: 5, at: 3, viewport: viewport, deltas: []) == false)
    }

    @Test func clockResetKeepsTheLatestStateAndDropsTheEarlierTimeDomain() {
        var tape = RewindTape(window: .infinity)
        for (i, time) in [Double.nan, 0.125, .infinity, 6000, 6001].enumerated() {
            tape.begin(at: time, viewport: viewport)
            tape.sample(nodeID: 7, name: "field", q: (Int32(i), 2, 3, 4, 5))
            tape.end()
        }
        #expect(tape.frames.map(\.t) == [0, 0.125, 0.125, 6000, 6001])
        #expect(tape.anchorCount == 1)
        #expect(tape.recordUnchanged(writerID: 0, at: 1.25, viewport: viewport) == true)
        #expect(tape.frames == [.init(index: 5, t: 1.25, len: 0)])
        #expect(tape.anchorCount == 0 && tape.ringBytes == 0)
        #expect(tape.base[0]?.0 == 4)
        #expect(RewindClip(tape.frozen()).frame(0).first?.snapshot.left == 0.04)
    }

    @Test func oldChunksRetireImmediatelyWhileTheNewestBaselineSurvives() {
        var tape = RewindTape(window: 60)
        for j in 0..<160 {
            tape.begin(at: Double(j) * 0.01, viewport: viewport)
            for node in 0..<300 {
                let value: Q = (Int32(j), Int32(node), 4000, 2000, 1_000)
                tape.sample(nodeID: UInt64(node), name: "item", q: value)
            }
            tape.end(writerID: 4)
        }
        let peak = tape.heapBytes
        #expect(tape.ringBytes > RewindDeltaRing.chunkSize * 5)
        #expect(tape.recordUnchanged(writerID: 4, at: 90, viewport: viewport) == true)
        #expect(tape.ringBytes == 0 && tape.frames.count == 1)
        #expect(tape.heapBytes + 5 * RewindDeltaRing.chunkSize < peak)
        #expect(tape.heapBytes == tape.gaugeBytes)
        let frame = RewindClip(tape.frozen()).frame(0)
        #expect(frame.count == 300)
        #expect(frame.first?.snapshot.left == 1.59)
    }

    @Test func trimHonorsAbsoluteAndRatioThresholdsAndScansDisjointRanges() {
        func recording(total: Int, kept: Int) -> RewindTape {
            var tape = RewindTape(window: 0.1)
            for step in 0...1 {
                tape.begin(at: Double(step), viewport: viewport)
                for i in 0..<(step == 0 ? total : kept) {
                    tape.sampleTagged(nodeID: UInt64(i), q: q, secure: false, staticName: i < kept ? "cell" : nil) {
                        "temporary-\(i)"
                    }
                }
                tape.end()
            }
            _ = tape.recordUnchanged(writerID: 0, at: 2, viewport: viewport)
            return tape
        }
        for (total, kept, expected) in [(610, 10, 10), (1220, 900, 900), (1100, 900, 1100)] {
            var tape = recording(total: total, kept: kept)
            #expect(tape.deadSlotsUpperBound == total - kept)
            tape.trimUnused()
            #expect(tape.names.count == expected)
            #expect(tape.compactAt == 2048)
            if expected == kept { #expect(tape.nameHeapBytes == 0) }
            #expect(tape.heapBytes == tape.gaugeBytes)
            #expect(RewindClip(tape.frozen()).frame(0).count == kept)
        }
        var tape = RewindTape(window: 0.25)
        for step in 0...1 {
            tape.begin(at: Double(step), viewport: viewport)
            for i in 0..<512 { tape.sample(nodeID: UInt64(i + step * 512), name: "id", q: q) }
            tape.end()
        }
        #expect(tape.deadSlotsUpperBound == 512)
        let bytes = tape.ringBytes
        tape.trimUnused()
        tape.trimUnused()
        #expect(tape.names.count == 1024 && tape.ringBytes == bytes)
    }

    @Test func compactRemapsRingHeadersAndReconstructsAllVisibleSamples() {
        var tape = RewindTape(window: 0.25)
        tape.begin(at: 0, viewport: viewport)
        for i in 0..<600 { tape.sample(nodeID: UInt64(10_000 + i), name: "old", q: q) }
        tape.end()
        var expected: [[UInt64: Q]] = []
        for step in 1...100 {
            tape.begin(at: Double(step) * 0.01, viewport: viewport)
            var live: [UInt64: Q] = [:]
            for node in 0..<42 where (step + node) % 11 != 0 {
                let origin = step.isMultiple(of: 2) ? Int32.min : Int32.max
                let value: Q = (origin, Int32(step + node), Int32(node), -9000, Int32(step % 4))
                live[UInt64(node)] = value
                tape.sample(nodeID: UInt64(node), name: "item-\(node)", q: value)
            }
            tape.end()
            expected.append(live)
        }
        let priorBytes = tape.ringBytes
        tape.trimUnused()
        #expect(tape.names.count == 42)
        #expect(tape.ringBytes < priorBytes)
        let clip = RewindClip(tape.frozen())
        var state = tape.base
        #expect(clip.len >= 20 && clip.len < expected.count)
        var exact = true
        for k in 0..<clip.len {
            RewindTape.decode(clip.frameWords(k)) { id, mask, components in
                if mask == 0 {
                    state[Int(id)] = nil
                } else {
                    var value = state[Int(id)] ?? (0, 0, 0, 0, 0)
                    for f in 0..<5 where mask & (1 << f) != 0 {
                        RewindTape.setField(&value, at: f, value: RewindTape.field(components, at: f))
                    }
                    state[Int(id)] = value
                }
            }
            let wanted = expected[expected.count - clip.len + k]
            var count = 0
            for i in state.indices {
                guard let actual = state[i] else { continue }
                count += 1
                guard let node = clip.nodeID(i), let target = wanted[node], target == actual else {
                    exact = false
                    continue
                }
            }
            if count != wanted.count || count != clip.frame(k).count { exact = false }
        }
        #expect(exact)
    }
}
