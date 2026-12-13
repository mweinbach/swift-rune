import Foundation
import Testing
@testable import Rune

@Suite("Decoded frame geometry and lifetime")
struct VideoFrameBuilderTests {
    private final class Releases: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = 0
        var count: Int { lock.withLock { stored } }
        func increment() { lock.withLock { stored += 1 } }
    }

    @Test func displayComposition() throws {
        let geometry = try DisplayGeometry(codedSize: (1920, 1088))
        #expect(geometry.crop.isFull(geometry.codedSize))
        let cropped = try geometry.withCropInsets(left: 0, top: 0, right: 0, bottom: 8)
        #expect(cropped.crop.origin == (0, 0))
        #expect(cropped.crop.size == (1920, 1080))
        #expect(cropped.cropPixelRect == SIMD4(0, 0, 1920, 1080))
        #expect(cropped.cropUVRect == SIMD4(0, 0, 1, Float(1080) / 1088))
        let anamorphic = try DisplayGeometry(codedSize: (720, 576))
            .withSampleAspect(SampleAspect(num: 32, den: 24))
        #expect(anamorphic.sampleAspect.description == "4:3")
        #expect(anamorphic.unrotatedDisplaySize == (960, 576))
        #expect(anamorphic.withTransform(a: 0, b: 1, c: -1, d: 0).displaySize == (576, 960))
        #expect(SampleAspect(1, .max)?.applyToSize((1, 1)).0 == 1)
        #expect(SampleAspect(.max, 1)?.applyToSize((.max, 9)).0 == MAX_FRAME_DIMENSION)
        #expect(throws: FrameError.invalidSampleAspect(num: 0, den: 1)) { try SampleAspect(num: 0, den: 1) }
        #expect(throws: FrameError.invalidCrop) {
            try CropRect(x: .max, width: 1, height: 1).validateWithin((.max, .max))
        }
        #expect(throws: FrameError.invalidOrient) {
            try cropped.composeOrient(Orient(m00: 1, m01: .nan, m10: 0, m11: 1))
        }
        for rotation in Rotation.allCases {
            for flip in Flip.allCases {
                let oriented = cropped.withRotation(rotation, flip: flip)
                let matrix = Orient.fromRotationFlip(rotation, flip)
                #expect(oriented.orient == matrix)
                #expect(try oriented.composeOrient(matrix.inverse) == cropped)
                #expect(oriented.rotation.withFlip(oriented.isFlippedHorizontal ? .horizontal : .none) == matrix)
                #expect(oriented.displayWidth == (rotation.swapsAxes ? 1080 : 1920))
                #expect(oriented.displayHeight == (rotation.swapsAxes ? 1920 : 1080))
            }
        }
    }

    private func bytes() throws -> ByteFrame {
        try ByteFrame(width: 4, height: 2, format: .bgra, color: .srgb,
                      planes: [Data(repeating: 255, count: 32)])
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func rawPlaneAdmissionReportsGeometryAndByteLengths() throws {
        #expect(throws: FrameError.invalidCodedSize) {
            try VideoFrame.fromBytes(width: 16_385, height: 2, format: .p010Video, plane0: Data(), frameId: 1)
        }
        for format: SurfacePixelFormat in [.nv12Video, .nv12Full, .p010Video, .p010Full] {
            #expect(throws: FrameError.oddBiplanarDimensions(format: format, width: 15, height: 8)) {
                try VideoFrame.fromBytes(width: 15, height: 8, format: format,
                                         plane0: Data(count: 120), plane1: Data(count: 60), frameId: 1)
            }
        }
        let invalid = NativeSurfaceVideoFrame(id: 2, size: (15, 8), format: .nv12Video, color: .bt709,
                                              orient: .up, source: .bytes(try bytes()))
        #expect(throws: FrameError.oddBiplanarDimensions(format: .nv12Video, width: 15, height: 8)) {
            _ = try VideoFrameBuilder(frame: invalid)
        }
        #expect(throws: FrameError.planeLengthMismatch(plane: 0, expected: 256, actual: 10)) {
            try VideoFrame.fromBytes(width: 8, height: 8, format: .bgra, plane0: Data(count: 10), frameId: 2)
        }
        #expect(throws: FrameError.planeLengthMismatch(plane: 1, expected: 0, actual: 1)) {
            try VideoFrame.fromBytes(width: 8, height: 8, format: .bgra, plane0: Data(count: 256),
                                     plane1: Data(count: 1), frameId: 2)
        }
        #expect(throws: FrameError.planeLengthMismatch(plane: 1, expected: 64, actual: 0)) {
            _ = try VideoFrame.builderFromBytes(width: 8, height: 8, format: .p010Video, plane0: Data(count: 128), frameId: 2)
        }
        let frame = try VideoFrame.builderFromBytes(width: 8, height: 8, format: .nv12Full, color: .bt709,
                                                    plane0: Data(count: 64), plane1: Data(count: 32), frameId: 3)
            .rotation(.deg90).build()
        #expect(frame.id == 3 && frame.memory == .cpu(96))
        #expect(frame.bytes?.planes.count == 2 && frame.color == .bt709)
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func builderCarriesMetadataAndReleasesAfterLastSnapshot() throws {
        let surface = NativeSurface()
        let releases = Releases()
        let weakHandle: WeakVideoFrame
        do {
            let frame = try VideoFrame.builderFromBytes(bytes(), frameId: 91)
                .cropInsets(left: 1, top: 0, right: 1, bottom: 0)
                .sampleAspect(SampleAspect(2, 1)!)
                .rotation(.deg90, flip: .horizontal)
                .frameIndex(-4).streamId(93).pts(.milliseconds(-80)).duration(.milliseconds(20))
                .residentMemory(.init(cpuBytes: 48, gpuBytes: 256))
                .hdrPeakNits(12_000)
                .onRelease { releases.increment() }
                .build()
            let unique = frame.isUnique
            #expect(unique)
            weakHandle = frame.downgrade()
            #expect(frame.weakCount >= 1)
            #expect(weakHandle.strongCount >= 1)
            #expect(frame.ptrEq(weakHandle.upgrade()!))
            #expect(frame.codedWidth == 4 && frame.codedHeight == 2)
            #expect(frame.displayWidth == 2 && frame.displayHeight == 4)
            #expect(frame.orient == .transpose)
            #expect(frame.storageKind == .cpu)
            #expect(frame.byteSize == 304)
            surface.pushVideoFrame(frame)
            #expect(surface.currentFrame()?.hdrPeakNits == SurfaceHDR.pqPeakNits)
            #expect(surface.latestVideoFrame()?.ptrEq(frame) == true)
            #expect(surface.latestVideoFrame()?.streamId == 93)
            #expect(surface.latestVideoFrame()?.frameIndex == -4)
            #expect(surface.latestVideoFrame()?.pts == .milliseconds(-80))
            #expect(surface.latestVideoFrame()?.duration == .milliseconds(20))
            #expect(frame.refCount >= 2)
        }
        #expect(weakHandle.isAlive)
        #expect(releases.count == 0)
        surface.clear()
        #expect(!weakHandle.isAlive)
        #expect(weakHandle.upgrade() == nil)
        #expect(weakHandle.strongCount == 0)
        #expect(releases.count == 1)
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func abandonedAndRejectedBuildersReleaseOnlyTheLatestHook() throws {
        let old = Releases(), current = Releases()
        do {
            let builder = try VideoFrameBuilder(bytes: bytes(), frameId: 1)
                .onRelease { old.increment() }
                .onRelease { current.increment() }
            _ = consume builder
        }
        #expect(old.count == 0)
        #expect(current.count == 1)
        let other = try DisplayGeometry(codedSize: (3, 1))
        #expect(throws: FrameError.codedSizeMismatch) {
            _ = try VideoFrameBuilder(bytes: bytes(), frameId: 1)
                .onRelease { current.increment() }
                .displayGeometry(other).build()
        }
        #expect(current.count == 2)
        let memory = FrameMemory.cpu(.max).saturatingAdd(.gpu(1))
        #expect(memory.totalBytes == .max)
        #expect(memory.saturatingSub(memory).isEmpty)
    }
}
