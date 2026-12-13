import Testing
import RuneMotion
@testable import Rune

@Suite struct RewindTaggedTests {
    private let viewport = Vec2(400, 250)
    private let q: RewindTape.Quantized = (100, 200, 4_000, 3_000, 1_000)

    @Test func secureTransitionWipesNamesEvenWithinSameFrame() {
        var tape = RewindTape()
        var evaluated = 0
        tape.begin(at: 0, viewport: viewport)
        tape.sampleTagged(nodeID: 1, q: q, secure: false, staticName: "password_input") { evaluated += 1; return "" }
        tape.sampleTagged(nodeID: 2, q: q, secure: false, staticName: nil) { evaluated += 1; return "private-value" }
        tape.sampleTagged(nodeID: 3, q: q, secure: false, staticName: "") { evaluated += 1; return "" }
        tape.sampleTagged(nodeID: 4, q: q, secure: false, staticName: "public") { evaluated += 1; return "" }
        tape.end()
        #expect(evaluated == 1)
        #expect(tape.names == ["password_input", "private-value", "", "public"])
        let previousBytes = tape.bytes
        tape.begin(at: 1, viewport: viewport)
        for id in 1...3 {
            tape.sampleTagged(nodeID: UInt64(id), q: q, secure: true, staticName: nil) {
                evaluated += 1
                return "must not read"
            }
        }
        tape.sampleTagged(nodeID: 4, q: q, secure: false, staticName: "public") { "" }
        tape.end()
        #expect(tape.names == ["", "", "", "public"])
        #expect(tape.omittedDynamicNames == 2)
        #expect(tape.bytes == previousBytes + 8 - "password_inputprivate-value".utf8.count)
        #expect(evaluated == 1)
        tape.begin(at: 2, viewport: viewport)
        tape.sampleTagged(nodeID: 1, q: q, secure: false, staticName: "password_input") { "" }
        tape.sampleTagged(nodeID: 5, q: q, secure: false, staticName: "just-added") { "" }
        tape.sampleTagged(nodeID: 5, q: q, secure: true, staticName: "just-added") { "" }
        tape.scrubNodeName(4)
        tape.scrubNodeName(999)
        tape.end()
        #expect(tape.names.allSatisfy { $0.isEmpty })
        #expect(tape.omittedDynamicNames == 4)
        #expect(tape.toFrames()[0].elements.allSatisfy { $0.key.isEmpty })
    }

    @Test func safeModeAvoidsDynamicNameStorageAndLegacyKeys() {
        var tape = RewindTape()
        tape.privacySafe = true
        var evaluated = false
        tape.begin(at: 0, viewport: viewport)
        tape.sampleTagged(nodeID: 22, q: q, secure: false, staticName: nil) { evaluated = true; return "sensitive" }
        tape.sampleTagged(nodeID: 30, q: q, secure: true, staticName: "editor") { evaluated = true; return "sensitive" }
        tape.sample(key: "legacy", q: q)
        tape.end()
        #expect(!evaluated && tape.omittedDynamicNames == 3)
        #expect(tape.names == ["", "", ""])
        let recorder = RewindRecorder.newPrivacySafe()
        #expect(recorder.isPrivacySafe)
        let sample = RewindElementSnapshot(key: "untrusted", rect: .fromXYWH(1, 2, 3, 4), opacity: 1)
        recorder.recordFrame(at: 0, elements: [sample])
        recorder.recordFrame(at: 1, elements: [sample])
        let clip = recorder.snapshotClip()
        #expect(clip.names == [""] && clip.omittedDynamicNames == 1)
        #expect(!recorder.isPaused && clip.len == 2)
        _ = recorder.freeze()
        #expect(recorder.isPaused)
    }

    @Test func zeroDeltaFramesPreserveSparseStateAndRespectWriterAndViewport() {
        var fast = RewindTape(window: 0.5, maxBytes: 8_000)
        var full = fast
        let unsynchronized = fast.recordUnchanged(writerID: 7, at: 0, viewport: viewport)
        #expect(!unsynchronized)
        for frame in 0..<200 {
            let time = Double(frame) / 60
            var pose = q
            pose.0 = Int32(100 + frame / 10)
            full.begin(at: time, viewport: viewport)
            full.sample(nodeID: 1, name: "card", q: pose)
            full.end(writerID: 7)
            if frame.isMultiple(of: 10) {
                fast.begin(at: time, viewport: viewport)
                fast.sample(nodeID: 1, name: "card", q: pose)
                fast.end(writerID: 7)
            } else {
                let appended = fast.recordUnchanged(writerID: 7, at: time, viewport: viewport)
                #expect(appended)
            }
        }
        #expect(fast.toFrames() == full.toFrames())
        #expect(fast.words == full.words && fast.frames == full.frames)
        #expect(fast.base.first??.0 == full.base.first??.0)
        #expect(!fast.canRecordUnchanged(writerID: 9, viewport: viewport))
        #expect(!fast.canRecordUnchanged(writerID: 7, viewport: Vec2(401, 250)))
        fast.paused = true
        let count = fast.frames.count
        let skipped = fast.recordUnchanged(writerID: 9, at: 10, viewport: viewport)
        #expect(skipped)
        #expect(fast.frames.count == count)
        fast.markNeedsResync()
        #expect(fast.paused)
        fast.paused = false
        #expect(!fast.canRecordUnchanged(writerID: 7, viewport: viewport))
    }

    @Test func heapGaugeTracksEvictionCompactionAndRelease() {
        var tape = RewindTape(window: 0.1, maxBytes: 1 << 20)
        for frame in 0..<10 {
            tape.begin(at: Double(frame), viewport: viewport)
            for id in 0..<200 {
                tape.sample(nodeID: UInt64(id + frame * 200), name: "row", q: q)
            }
            tape.end(writerID: 2)
        }
        #expect(tape.heapBytes == tape.gaugeBytes)
        let high = tape.heapBytes
        for frame in 10...12 {
            tape.begin(at: Double(frame), viewport: viewport)
            tape.sample(nodeID: 7, name: "row", q: q)
            tape.end(writerID: 2)
        }
        let frames = tape.toFrames()
        tape.trimUnused()
        #expect(tape.heapBytes == tape.gaugeBytes)
        tape.rest()
        #expect(tape.heapBytes == tape.gaugeBytes)
        #expect(tape.heapBytes < high && tape.names.count == 1)
        #expect(tape.toFrames() == frames)
    }
}
