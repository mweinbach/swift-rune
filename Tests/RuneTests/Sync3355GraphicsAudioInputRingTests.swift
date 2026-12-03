import Foundation
import XCTest
@testable import Rune

/// Port of upstream `crates/rune-media/src/audio/input/ring_tests.rs` (54288d903).
final class Sync3355GraphicsAudioInputRingTests: XCTestCase {
    func testRingFifoAndWraparoundPreserveOrder() {
        var ring = AudioInputSampleRing(requestedSamples: 6, channels: 1)
        XCTAssertEqual(ring.capacity, 6)
        XCTAssertEqual(ring.pushDropOldest([1, 2, 3, 4]), 0)
        XCTAssertEqual(ring.len, 4)

        var out = [Float](repeating: 0, count: 2)
        XCTAssertEqual(ring.tryRead(&out), 2)
        XCTAssertEqual(out, [1, 2])
        XCTAssertEqual(ring.len, 2)

        // Push 4 more so the write wraps past index 6 back to 0.
        XCTAssertEqual(ring.pushDropOldest([5, 6, 7, 8]), 0)
        XCTAssertEqual(ring.len, 6)

        var all = [Float](repeating: 0, count: 8)
        XCTAssertEqual(ring.tryRead(&all), 6)
        XCTAssertEqual(Array(all[..<6]), [3, 4, 5, 6, 7, 8])
        XCTAssertEqual(ring.len, 0)
        XCTAssertEqual(ring.dropped, 0)
    }

    func testRingDropsOldestFramesUnderBackpressure() {
        var ring = AudioInputSampleRing(requestedSamples: 4, channels: 1)
        XCTAssertEqual(ring.pushDropOldest([1, 2, 3]), 0)
        // Pushing 3 more exceeds capacity 4 by 2: oldest 2 samples (1.0, 2.0) drop.
        XCTAssertEqual(ring.pushDropOldest([4, 5, 6]), 2)
        XCTAssertEqual(ring.dropped, 2)
        XCTAssertEqual(ring.len, 4)

        var out = [Float](repeating: 0, count: 4)
        XCTAssertEqual(ring.tryRead(&out), 4)
        XCTAssertEqual(out, [3, 4, 5, 6])
    }

    func testRingPushLargerThanCapacityKeepsNewestTail() {
        var ring = AudioInputSampleRing(requestedSamples: 4, channels: 1)
        XCTAssertEqual(ring.pushDropOldest([10, 20]), 0)
        // Existing 2 + 6 incoming with capacity 4 -> 4 dropped, keeping [3, 4, 5, 6].
        XCTAssertEqual(ring.pushDropOldest([1, 2, 3, 4, 5, 6]), 4)
        XCTAssertEqual(ring.dropped, 4)
        var out = [Float](repeating: 0, count: 4)
        XCTAssertEqual(ring.tryRead(&out), 4)
        XCTAssertEqual(out, [3, 4, 5, 6])
    }

    func testRingMaintainsStereoFrameAlignmentAndBoundsCapacity() {
        // Odd requested size rounds up to whole stereo frames.
        var ring = AudioInputSampleRing(requestedSamples: 5, channels: 2)
        XCTAssertEqual(ring.capacity, 6)

        // Trailing half-frame (5th sample) is ignored.
        XCTAssertEqual(ring.pushDropOldest([1, -1, 2, -2, 99]), 0)
        XCTAssertEqual(ring.len, 4)

        // Reading into a 1-sample buffer returns 0 rather than splitting a stereo frame.
        var tiny = [Float](repeating: 0, count: 1)
        XCTAssertEqual(ring.tryRead(&tiny), 0)

        // Reading into a 3-sample buffer reads 1 complete frame (2 samples).
        var odd = [Float](repeating: 0, count: 3)
        XCTAssertEqual(ring.tryRead(&odd), 2)
        XCTAssertEqual(Array(odd[..<2]), [1, -1])

        // Huge requested capacity is strictly bounded.
        let bounded = AudioInputSampleRing(requestedSamples: Int.max, channels: 2)
        XCTAssertLessThanOrEqual(bounded.capacity, AUDIO_INPUT_MAX_BUFFER_SAMPLES)
        XCTAssertEqual(bounded.capacity % 2, 0)
    }

    func testRingClearAndZeroCapacityRequest() {
        var ring = AudioInputSampleRing(requestedSamples: 0, channels: 3)
        // A zero request still holds one whole frame.
        XCTAssertEqual(ring.capacity, 3)
        XCTAssertEqual(ring.pushDropOldest([1, 2, 3]), 0)
        ring.clear()
        XCTAssertEqual(ring.len, 0)
        var out = [Float](repeating: 0, count: 3)
        XCTAssertEqual(ring.tryRead(&out), 0)
    }

    func testChunkRmsPeakHandlesSilenceSignalClippingAndNonFinite() {
        XCTAssertTrue(audioInputChunkRmsPeak([]) == (0, 0))
        XCTAssertTrue(audioInputChunkRmsPeak([0, 0, 0]) == (0, 0))

        let (rms, peak) = audioInputChunkRmsPeak([0.5, -0.5, 0.5, -0.5])
        XCTAssertEqual(rms, 0.5, accuracy: 1e-5)
        XCTAssertEqual(peak, 0.5, accuracy: 1e-5)

        let (rmsClip, peakClip) = audioInputChunkRmsPeak([2, -2])
        XCTAssertEqual(rmsClip, 1)
        XCTAssertEqual(peakClip, 1)

        let (rmsNaN, peakNaN) = audioInputChunkRmsPeak([.nan, .infinity, 0.5, 0.5])
        XCTAssertTrue(rmsNaN.isFinite && rmsNaN > 0 && rmsNaN < 0.5, "rms=\(rmsNaN)")
        XCTAssertEqual(peakNaN, 0.5, accuracy: 1e-5)
    }

    func testDecodeF32LEIntoHandlesUnalignedAndTrailingBytes() {
        var bytes: [UInt8] = [0xAA] // force odd alignment offset
        withUnsafeBytes(of: Float(0.25).bitPattern.littleEndian) { bytes.append(contentsOf: $0) }
        withUnsafeBytes(of: Float(-0.75).bitPattern.littleEndian) { bytes.append(contentsOf: $0) }
        bytes.append(contentsOf: [0x01, 0x02]) // trailing partial sample

        var out: [Float] = [99]
        bytes.withUnsafeBytes { raw in
            audioInputDecodeF32LE(UnsafeRawBufferPointer(rebasing: raw[1...]), into: &out)
        }
        XCTAssertEqual(out, [0.25, -0.75])
    }
}
