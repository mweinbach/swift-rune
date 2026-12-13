import Foundation
#if os(macOS) && canImport(AudioToolbox)
import AudioToolbox
#endif
#if canImport(CRuneMedia)
import CRuneMedia
#endif
import Testing
@testable import Rune

@Suite("Native PCM buffer boundaries")
struct AudioHardwareBufferTests {
    @Test("CoreAudio buffer lists validate counts against the entire variable-length allocation")
    func channelLists() {
        func channels(_ declared: UInt32, _ counts: [UInt32], length: Int? = nil) -> UInt16? {
            var storage = [UInt64](repeating: 0, count: 1 + counts.count * 2)
            return storage.withUnsafeMutableBytes { raw in
                raw.storeBytes(of: declared, as: UInt32.self)
                for (i, count) in counts.enumerated() {
                    raw.storeBytes(of: count, toByteOffset: 8 + i * 16, as: UInt32.self)
                }
                return AudioHardwareBuffers.channelCount(
                    .init(start: raw.baseAddress, count: length ?? raw.count), offset: 8, stride: 16
                )
            }
        }
        #expect(channels(0, []) == 0)
        #expect(channels(1, [2]) == 2)
        #expect(channels(3, [2, 1, 4]) == 7)
        #expect(channels(2, [2, 1, 4], length: 47) == 3)
        #expect(channels(2, [.max, .max]) == UInt16.max)
        #expect(channels(0, [], length: 7) == nil)
        #expect(channels(1, [1], length: 23) == nil)
        #expect(channels(2, [2, 1], length: 39) == nil)
        #expect(channels(.max, [2]) == nil)
        #expect(AudioHardwareBuffers.channelCount(.init(start: nil, count: 0), offset: 8, stride: 16) == nil)
    }

    @Test func rejectsUnalignedAndTruncatedNativeListsBeforeReading() {
        var storage = [UInt64](repeating: 0, count: 4)
        storage.withUnsafeMutableBytes { bytes in
            let full = UnsafeRawBufferPointer(bytes)
            for length in 0..<8 {
                let prefix = UnsafeRawBufferPointer(rebasing: full.prefix(length))
                #expect(AudioHardwareBuffers.channelCount(prefix, offset: 8, stride: 16) == nil)
            }
            for shift in 1..<MemoryLayout<UnsafeRawPointer>.alignment {
                let unaligned = UnsafeRawBufferPointer(rebasing: full.dropFirst(shift))
                #expect(AudioHardwareBuffers.channelCount(unaligned, offset: 8, stride: 16) == nil)
            }
            #expect(AudioHardwareBuffers.channelCount(full, offset: 8, stride: 0) == nil)
            #expect(AudioHardwareBuffers.channelCount(full, offset: 0, stride: 16) == nil)
            #expect(AudioHardwareBuffers.channelCount(full, offset: .max, stride: 16) == nil)
        }
    }

    #if os(macOS) && canImport(AudioToolbox)
    @Test func coreAudioListUsesTheNativeVariableLengthLayout() throws {
        let offset = try #require(MemoryLayout<AudioBufferList>.offset(of: \.mBuffers))
        let stride = MemoryLayout<AudioBuffer>.stride
        #expect(MemoryLayout<AudioBufferList>.offset(of: \.mNumberBuffers) == 0)
        #expect(MemoryLayout<AudioBuffer>.offset(of: \.mNumberChannels) == 0)
        #expect(offset == MemoryLayout<AudioBuffer>.alignment)
        #expect(offset + stride == MemoryLayout<AudioBufferList>.size)

        let allocation = UnsafeMutableRawBufferPointer.allocate(
            byteCount: offset + stride * 3, alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { allocation.deallocate() }
        allocation.initializeMemory(as: UInt8.self, repeating: 0)
        allocation.storeBytes(of: UInt32(3), as: UInt32.self)
        let bytes = UnsafeRawBufferPointer(allocation)
        func channels() -> UInt16? {
            AudioHardwareBuffers.channelCount(bytes, offset: offset, stride: stride)
        }
        let channelCounts: [UInt32] = [2, 4, 1]
        for (index, value) in channelCounts.enumerated() {
            allocation.storeBytes(of: value, toByteOffset: offset + index * stride, as: UInt32.self)
        }
        #expect(channels() == 7)
        allocation.storeBytes(of: UInt32(8), toByteOffset: offset + 2 * stride, as: UInt32.self)
        #expect(channels() == 14)
        let short = UnsafeRawBufferPointer(rebasing: bytes.dropLast())
        #expect(AudioHardwareBuffers.channelCount(short, offset: offset, stride: stride) == nil)
    }
    #endif

    @Test func captureReusesPreallocatedScratchAcrossUnalignedShortReads() {
        let pcm = (0..<256).map { Float($0) * 0.001 }
        var bytes: [UInt8] = [0]
        for sample in pcm {
            withUnsafeBytes(of: sample.bitPattern.littleEndian) { bytes.append(contentsOf: $0) }
        }
        var samples: [Float] = []
        samples.reserveCapacity(512)
        let capacity = samples.capacity
        let initial = samples.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) }
        for _ in 0..<8 {
            bytes.withUnsafeBytes { raw in
                audioInputDecodeF32LE(UnsafeRawBufferPointer(rebasing: raw.dropFirst()), into: &samples)
            }
            let address = samples.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) }
            #expect(samples == pcm)
            #expect(capacity == samples.capacity && initial == address)
        }
    }

    @Test("Byte count rejects overflow, invalid stride and oversized native buffers")
    func frameSizes() {
        #expect(AudioHardwareBuffers.byteCount(frames: 400, stride: 8, capacity: 3_200) == 3_200)
        #expect(AudioHardwareBuffers.byteCount(frames: 400, stride: 8, capacity: 3_199) == nil)
        #expect(AudioHardwareBuffers.byteCount(frames: Int.max, stride: 8, capacity: Int.max) == nil)
        #expect(AudioHardwareBuffers.byteCount(frames: -1, stride: 8, capacity: 8) == nil)
        #expect(AudioHardwareBuffers.byteCount(frames: 1, stride: 0, capacity: 8) == nil)
    }

    #if canImport(CRuneMedia)
    @Test("WASAPI byte copies reject invalid descriptors and use unaligned device storage")
    func wasapiAlignmentAndFormat() {
        #expect(rune_pcm_float_format(3, 2, 32, 8) == 1)
        #expect(rune_pcm_float_format(3, 0, 32, 0) == 0)
        #expect(rune_pcm_float_format(3, .max, 32, 4) == 0)
        #expect(rune_pcm_float_format(1, 2, 32, 8) == 0)
        #expect(rune_pcm_float_format(3, 2, 24, 8) == 0)
        #expect(rune_pcm_float_format(3, 2, 32, 4) == 0)
        let source: [Float] = [0.5, -0.5, 0.25, -1.0]
        var buffer = [UInt8](repeating: 0xbb, count: 18)
        source.withUnsafeBytes { bytes in
            buffer.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
                let out = dst.baseAddress!.advanced(by: 1)
                #expect(rune_pcm_copy_frames(nil, 16, bytes.baseAddress, 16, 2, 8) == 0)
                #expect(rune_pcm_copy_frames(out, 16, nil, 16, 2, 8) == 0)
                #expect(rune_pcm_copy_frames(out, 16, bytes.baseAddress, 16, 0, 8) == 0)
                #expect(rune_pcm_copy_frames(out, 16, bytes.baseAddress, 16, .max, 8) == 0)
                #expect(rune_pcm_copy_frames(out, 16, bytes.baseAddress, 15, 2, 8) == 0)
                #expect(rune_pcm_copy_frames(out, 15, bytes.baseAddress, 16, 2, 8) == 0)
                #expect(dst.allSatisfy { $0 == 0xbb })
                #expect(rune_pcm_copy_frames(out, 16, bytes.baseAddress, 16, 2, 8) == 1)
                #expect(dst[1..<17].elementsEqual(bytes))
                #expect(dst[0] == 0xbb && dst[17] == 0xbb)
            }
        }
    }
    #endif

    @Test("Huge finite durations saturate rather than wrapping the frame clock")
    func durationSaturation() {
        #expect(AudioMachine.secondsToFrames(.greatestFiniteMagnitude, sampleRate: 48_000) == .max)
        #expect(AudioMachine.secondsToFrames(.nan, sampleRate: 48_000) == 0)
    }

    @Test("AudioQueue slots return exactly once and preserve accepted frame accounting")
    func outputQueue() {
        let pool = AudioQueuePool<Int>(capacity: 3)
        #expect(pool.register(20))
        #expect(!pool.register(20))
        #expect(pool.register(21))
        #expect(pool.register(22))
        #expect(!pool.register(23))
        #expect(pool.next() == 20)
        #expect(pool.next(reserving: 12) == 20)
        #expect(pool.next(reserving: 5) == 21)
        #expect(pool.next(reserving: 24) == 22)
        #expect(pool.isFull)
        #expect(pool.latency == 41)
        pool.release(21)
        pool.release(21)
        pool.release(100)
        #expect(!pool.isFull)
        #expect(pool.latency == 36)
        #expect(pool.next(reserving: 3) == 21)
        #expect(pool.latency == 39)
        pool.didReset()
        pool.release(20)
        #expect(!pool.isFull)
        #expect(pool.latency == 0)
        pool.invalidate()
        #expect(pool.defaultChanged)
        #expect(pool.next(reserving: 5) == nil)
    }
}
