import Foundation
import Testing
@testable import Rune
#if canImport(CoreVideo) && canImport(IOSurface) && canImport(Metal)
import CoreVideo
import IOSurface
import Metal
#endif

@Suite("GPU frame builder, native handles and producer release")
struct GPUFrameTests {
    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var log: [Int] = []
        func note(_ n: Int) { lock.withLock { log.append(n) } }
        var values: [Int] { lock.withLock { log } }
    }

    private func sample() throws -> Dmabuf {
        try Dmabuf(width: 16, height: 8, plane: DmabufPlane(fd: 0, stride: 64))
    }

    @Test func contractsDescribeTheTarget() {
        let contract = GPUFrame.contract()
        #expect(contract == NativeSurface.gpuFrameContract())
        #expect(GPUFrameContract.macOS.zeroCopy)
        #expect(!GPUFrameContract.linux.zeroCopy)
        #expect(GPUFrameContract.windows.gpuReleaseFence)
        #expect(!GPUFrameContract.android.gpuReleaseFence)
        let web = GPUFrameContract.web
        #expect(web.supported && web.oriented && web.releaseCallbackOnSkip)
        #expect(!web.zeroCopy && !web.gpuReleaseFence && !web.producerAcquireFence)
        for supported in [GPUFrameContract.macOS, .linux, .android, .windows] {
            #expect(supported.supported && supported.producerAcquireFence)
            #expect(supported.oriented && supported.releaseCallbackOnSkip)
        }
        #expect(!GPUFrameContract.unsupported.supported)
        #expect(!GPUFrameContract.unsupported.releaseCallbackOnSkip)
        #if os(Linux)
        #expect(contract == .linux)
        #elseif os(macOS)
        #expect(contract == .macOS)
        #elseif os(Windows)
        #expect(contract == .windows)
        #elseif os(Android)
        #expect(contract == .android)
        #elseif os(WASI)
        #expect(contract == .web)
        #endif
    }

    @Test func everyOrientationAndExplicitOverride() throws {
        let surface = NativeSurface()
        let turns: [Orient] = [.up, .rotate90CW, .rotate180, .rotate270CW, .flipH, .flipV, .transpose, .transverse]
        for (index, turn) in turns.enumerated() {
            let frame = try GPUFrame.fromDmabuf(sample()).withOrient(turn)
            let raw = frame.size
            let upright = frame.uprightSize
            #expect(raw?.0 == 16 && raw?.1 == 8)
            #expect(upright?.0 == (turn.swaps ? 8 : 16))
            #expect(upright?.1 == (turn.swaps ? 16 : 8))
            try surface.pushGPUFrame(frame, frameId: UInt64(index))
            #expect(surface.currentFrame()?.orient == turn)
            try surface.pushGPUFrameOriented(.fromDmabuf(sample()).withOrient(.rotate180),
                                               orient: turn, frameId: UInt64(index + 8))
            #expect(surface.currentFrame()?.orient == turn)
        }
    }

    @Test func overridesGatePeakOnHDRTransfer() throws {
        let surface = NativeSurface()
        let hdr = SurfaceColorInfo(matrix: .bt2020, transfer: .pq, gamut: .bt2020)
        let original = try sample().withColor(hdr).withHDRPeakNits(1_800)
        try surface.pushGPUFrame(.fromDmabuf(original), frameId: 1)
        #expect(surface.currentFrame()?.color == hdr)
        #expect(surface.currentFrame()?.hdrPeakNits == 1_800)
        try surface.pushGPUFrame(.fromDmabuf(original).withColor(.srgb).withHDRPeakNits(2_000), frameId: 2)
        #expect(surface.currentFrame()?.hdrPeakNits == nil)
        try surface.pushGPUFrame(.fromDmabuf(sample()).withColor(hdr).withHDRPeakNits(2_000), frameId: 3)
        #expect(surface.currentFrame()?.hdrPeakNits == 2_000)
        #expect(surface.currentFrame()?.color.gamut == .bt2020)
    }

    @Test func abandonedReplacedRejectedAndSkippedPublications() throws {
        let calls = Calls()
        func abandon() throws {
            _ = try GPUFrame.fromDmabuf(sample()).onRelease { calls.note(0) }.onRelease { calls.note(1) }
        }
        try abandon()
        #expect(calls.values == [1])
        func publish() throws {
            let surface = NativeSurface()
            try surface.pushGPUFrame(.fromDmabuf(sample().onRead { _ in calls.note(20) })
                .onRelease { [weak surface] in
                    _ = surface?.currentFrame()
                    calls.note(3)
                }, frameId: 1)
            let invalid = Orient(m00: 1, m01: 1, m10: 1, m11: 1)
            #expect(throws: FrameError.invalidOrient) {
                try surface.pushGPUFrame(.fromDmabuf(sample()).withOrient(invalid)
                    .onRelease { calls.note(2) }, frameId: 9)
            }
            #expect(surface.currentFrame()?.id == 1)
            #expect(calls.values == [1, 2])
            try surface.pushGPUFrame(.fromDmabuf(sample()).onRelease {
                calls.note(4)
                throw FrameError.invalidOrient
            }, frameId: 2)
            #expect(calls.values == [1, 2, 3])
            surface.clear()
            surface.clear()
            #expect(calls.values == [1, 2, 3, 4])
            try surface.pushGPUFrame(.fromDmabuf(sample()).onRelease { calls.note(5) }, frameId: 3)
        }
        try publish()
        #expect(calls.values == [1, 2, 3, 4, 5])
    }

    @Test func releaseTransfersToPlatformHandle() throws {
        let calls = Calls()
        func unwrap() throws {
            let handle = try GPUFrame.fromDmabuf(sample()).onRelease { calls.note(1) }.intoHandle()
            withExtendedLifetime(handle) { #expect(calls.values.isEmpty) }
        }
        try unwrap()
        #expect(calls.values == [1])
    }

    @Test func replacingSharedAndExclusiveReleaseHooks() {
        let calls = Calls()
        func exercise() {
            let slot = FrameReleaseSlot()
            slot.attach(FrameRelease { calls.note(1) })
            slot.attach(FrameRelease { calls.note(2) })
            #expect(calls.values.isEmpty)
            let shared = FrameRelease { calls.note(3) }
            withExtendedLifetime(shared) {
                slot.attach(shared)
                slot.attach(FrameRelease { calls.note(4) })
                #expect(calls.values.isEmpty)
            }
            withExtendedLifetime(slot) {}
        }
        exercise()
        #expect(calls.values.sorted() == [3, 4])
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func videoFrameBuilderFreezesNativeProperties() throws {
        let calls = Calls()
        let surface = NativeSurface()
        func publish() throws {
            let gpu = try GPUFrame.fromDmabuf(sample()).withOrient(.rotate90CW).onRelease { calls.note(2) }
            let video = try VideoFrame.builderFromGPU(gpu, frameId: 8)
                .cropInsets(left: 2, top: 1, right: 2, bottom: 1)
                .onRelease { calls.note(1) }.build()
            #expect(video.storageKind == .gpu)
            #expect(video.memory.gpuBytes == 16 * 8 * 4)
            #expect(video.displayWidth == 6 && video.displayHeight == 12)
            #expect(video.bytes == nil)
            surface.pushVideoFrame(video)
            #expect(surface.latestVideoFrame() === video)
        }
        try publish()
        #expect(calls.values.isEmpty)
        surface.clear()
        #expect(calls.values.sorted() == [1, 2])
    }

    #if canImport(CoreVideo) && canImport(IOSurface) && canImport(Metal)
    @Test func pixelBufferReleaseOnClearAndReentry() throws {
        let surface = NativeSurface()
        let calls = Calls()
        func publish() throws {
            let pixels = try CoreVideoPixelBuffer.fromBytes(.synthetic(width: 16, height: 8, index: 0))
                .onRelease { calls.note(0) }
            try surface.pushGPUFrame(.fromPixelBuffer(pixels).onRelease { [weak surface] in
                _ = surface?.currentFrame()
                calls.note(1)
            }, frameId: 1)
        }
        try publish()
        #expect(calls.values.isEmpty)
        surface.clear()
        #expect(calls.values == [1])
    }
    #endif
}
