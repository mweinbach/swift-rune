import Foundation
import Testing
@testable import Rune

@Suite("PCM and clip boundary diagnostics")
struct AudioBoundaryDetailTests {
    @Test func invalidClipSlicesAndReadsReportTheRangeOrPath() throws {
        let clip = try AudioClip.fromPcmI16(sampleRate: 48_000, channels: 2, samples: [0, 0, 0, 0])
        #expect(throws: AudioClipError.invalidRange("slice 1..3 must satisfy start < end <= 2")) {
            try clip.slice(1..<3)
        }
        #if !os(WASI)
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            _ = try AudioClip.fromFile(missing)
            Issue.record("Missing audio file unexpectedly opened")
        } catch AudioClipError.io(let reason) {
            #expect(reason.hasPrefix(missing.path + ": "))
        }
        #endif
    }

    @Test func ringValidationDistinguishesOverflowFromAnOversizedAllocation() {
        func make(_ count: Int, _ channels: UInt16 = 2) throws -> StreamingPcmRing {
            try StreamingPcmRing(sampleRate: 48_000, channels: channels, capacityFrames: count)
        }
        #expect(throws: ScrubError.invalidConfig("ring capacity_frames must be at least 1")) { try make(0) }
        #expect(throws: ScrubError.invalidConfig("ring sample count overflow")) { try make(.max) }
        #expect(throws: ScrubError.invalidConfig("ring byte size overflow")) { try make(.max, 1) }
        #expect(throws: ScrubError.invalidConfig("ring buffer size 8388616 bytes exceeds cap of 8388608 bytes")) {
            try make(1_048_577)
        }
        #expect(throws: ScrubError.invalidFormat("channel count 9 outside 1..=8")) { try make(1, 9) }
        #expect(throws: ScrubError.invalidFormat("sample rate 1 Hz outside 8000..=192000")) {
            try StreamingPcmRing(sampleRate: 1, channels: 2, capacityFrames: 1)
        }
    }

    @Test func sourceAndDestinationAlignmentReportChannelCountAndLength() throws {
        var ring = try StreamingPcmRing(sampleRate: 48_000, channels: 2, capacityFrames: 2)
        let badInput = ScrubError.invalidFormat("sample slice length 3 is not a multiple of 2 channels")
        #expect(throws: badInput) { try ring.pushBackRolling([1, 2, 3]) }
        #expect(throws: badInput) { try ring.pushFrontRolling([1, 2, 3]) }
        #expect(ring.isEmpty)
        let clip = try AudioClip.fromPcmI16(sampleRate: 48_000, channels: 2, samples: [0, 0])
        var buffer = [Float](repeating: 0, count: 3)
        #expect(throws: ScrubError.invalidFormat("destination length 3 is not a multiple of 2 channels")) {
            try buffer.withUnsafeMutableBufferPointer { try clip.readWindow(startFrame: 0, into: $0) }
        }
    }
}
