import Foundation
import Rune
import Testing
#if canImport(Metal)
import Metal
#endif
#if canImport(CoreVideo) && canImport(IOSurface)
import CoreVideo
import IOSurface
#endif

/// Exercise the same public API that a producer importing Rune can call.
@Suite("Public surface and frame APIs")
struct NativeSurfacePublicAPITests {
    @Test func externalTextureDescriptorsAndOrientedImports() throws {
        let options = ExternalTextureOptions().withColorSpace(.linearSRGB).withApplyOrient(true)
        let descriptor = try externalTextureDescriptor(
            size: (16, 8), format: .nv12Video,
            color: .init(matrix: .bt709, transfer: .bt709, gamut: .displayP3),
            orient: .rotate90CW, options: options, label: "public-api-check"
        )
        #expect(descriptor.width == 8 && descriptor.height == 16)
        #expect(descriptor.format == .nv12)
        let surface = NativeSurface()
        try surface.pushBytesOriented(.synthetic(width: 16, height: 8, index: 1),
                                      orient: .rotate270CW, frameId: 7)
        let retained = try #require(surface.currentFrame())
        #expect(retained.orient == .rotate270CW)
        #expect(retained.orient.upright(width: retained.size.0, height: retained.size.1) == (8, 16))
        #expect(throws: FrameError.invalidOrient) {
            try surface.pushBytesOriented(.synthetic(width: 16, height: 8, index: 2),
                orient: Orient(m00: 2, m01: 0, m10: 0, m11: 1), frameId: 8)
        }
        #expect(surface.currentFrame()?.id == 7)
        #if canImport(Metal)
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let importer = try SurfaceImporter(device: device)
        #else
        let importer = SurfaceImporter()
        #endif
        let transformed = try #require(try surface.externalTexture(using: importer))
        #expect(transformed.dimensions == (8, 16))
        let raw = try #require(try importer.importExternal(surface, options: options.withApplyOrient(false)))
        #expect(raw.dimensions == (16, 8))
        let bound = try raw.imported.externalTexture(options: options)
        #expect(bound.descriptor == transformed.descriptor)
        #expect(bound.frameId == 7)
    }

    #if canImport(Metal) || (canImport(CRuneGL) && canImport(CRuneOffscreenGL))
    @MainActor
    @Test func rendererCanExposeRawOrUprightExternalTextures() throws {
        #if canImport(Metal)
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let renderer = try SurfaceRenderer(device: device)
        #else
        let context = try OffscreenGLContext()
        defer { context.close() }
        let renderer = try SurfaceRenderer(glResolver: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES)
        #endif
        defer { renderer.clear() }
        let surface = NativeSurface()
        try surface.pushBytesOriented(.synthetic(width: 16, height: 8, index: 0),
                                      orient: .rotate90CW, frameId: 19)
        let display = try #require(try renderer.surfaceExternalTexture(for: surface))
        let raw = try #require(try renderer.surfaceExternalTexture(
            for: surface, options: .init(colorSpace: .sourceEncoded, applyOrient: false)
        ))
        #expect(display.dimensions == (8, 16))
        #expect(raw.dimensions == (16, 8))
        #expect(display.revision == raw.revision && raw.frameId == 19)
    }
    #endif

    private final class Releases: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func note() { lock.withLock { value += 1 } }
    }

    @Test func nativeFramePublicationAndRetirement() throws {
        let contract: GPUFrameContract = GPUFrame.contract()
        #expect(contract == NativeSurface.gpuFrameContract())
        #expect(contract == .current())

        #if os(Linux) || os(Windows) || (canImport(CoreVideo) && canImport(IOSurface) && canImport(Metal))
        let surface = NativeSurface()
        let releases = Releases()
        #if os(Linux)
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data(count: 16 * 8 * 4).write(to: path)
        defer { try? FileManager.default.removeItem(at: path) }
        let file = try FileHandle(forReadingFrom: path)
        defer { try? file.close() }
        func make() throws -> Dmabuf {
            let plane = DmabufPlane(fd: file.fileDescriptor, stride: 64, modifier: Dmabuf.modifierLinear)
            return Dmabuf(buffer: try DmabufBuffer(plane: plane, size: (16, 8), fourcc: Dmabuf.formatARGB8888))
        }
        try surface.pushDmabufOriented(make(), orient: .rotate270CW, frameId: 6)
        let fence = try ProducerFence.fromSyncFile(borrowing: file.fileDescriptor)
        #expect(fence.waitMode == .gpuOrDefer)
        let frame = try GPUFrame.fromDmabuf(make()).withProducerFence(fence)
        #elseif os(Windows)
        let texture = SharedTexture.named("rune-public-frame", width: 16, height: 8)
        try surface.pushSharedOriented(texture, orient: .rotate270CW, frameId: 6)
        let frame = GPUFrame.fromSharedTexture(texture.releaseFence("rune-public-fence", value: 7))
        #else
        let pixels = try CoreVideoPixelBuffer.fromBytes(.synthetic(width: 16, height: 8, index: 0))
        try surface.pushOriented(pixels, orient: .rotate270CW, frameId: 6)
        let frame = GPUFrame.fromPixelBuffer(pixels)
        #endif
        #expect(surface.currentFrame()?.orient == .rotate270CW)
        try surface.pushGPUFrame(frame.withOrient(.rotate90CW).withColor(.srgb)
            .onRelease { releases.note() }, frameId: 7)
        #expect(surface.currentFrame()?.id == 7)
        #expect(surface.currentFrame()?.orient == .rotate90CW)
        #expect(releases.count == 0)
        surface.clear()
        #expect(releases.count == 1)

        let hdr = SurfaceColorInfo(matrix: .bt2020, transfer: .pq, gamut: .bt2020)
        #if os(Linux)
        let second = try GPUFrame.fromDmabuf(make()).withColor(hdr).withHDRPeakNits(2000)
        #elseif os(Windows)
        let second = GPUFrame.fromSharedTexture(texture.withFormat(.p010Video).withFullRange(false)
            .withColor(hdr).withHDRPeakNits(2000).arraySlice(1))
        #else
        let second = GPUFrame.fromPixelBuffer(pixels.withColor(hdr).withHDRPeakNits(2000))
        #endif
        try surface.pushGPUFrameOriented(second, orient: .flipH, frameId: 8)
        let latest = try #require(surface.currentFrame())
        #expect(latest.orient == .flipH && latest.color == hdr)
        #expect(latest.hdrPeakNits == 2000)
        #if os(Windows)
        #expect(latest.format == .p010Video)
        #endif
        #endif
    }

    #if os(Windows)
    @Test func gpuConstructorsRejectMissingWindowsResources() {
        #expect(throws: NativeSurfaceError.self) {
            _ = try GPUFrame.fromNTHandle(nil, width: 16, height: 8, format: .bgra)
        }
        #expect(throws: NativeSurfaceError.self) { _ = try GPUFrame.fromD3D11Texture(nil) }
        #expect(throws: NativeSurfaceError.self) { _ = try GPUFrame.fromD3D12Resource(nil) }
    }
    #elseif canImport(CoreVideo) && canImport(IOSurface) && canImport(Metal)
    @Test func wrapsTypedAndBorrowedIOSurfaceStorage() throws {
        let pixels = try CoreVideoPixelBuffer.fromBytes(.synthetic(width: 16, height: 8, index: 1))
        let storage = try #require(CVPixelBufferGetIOSurface(pixels.cvBuffer)?.takeUnretainedValue())
        let surface = NativeSurface()
        let explicit = try CoreVideoPixelBuffer(validating: pixels.cvBuffer, color: .srgb)
        try surface.push(explicit, frameId: 0)
        #expect(surface.currentFrame()?.color == .srgb)
        try surface.pushGPUFrame(.fromCVPixelBuffer(pixels.cvBuffer), frameId: 1)
        try surface.pushGPUFrame(.fromIOSurface(storage, color: .srgb), frameId: 2)
        let pointer = Unmanaged.passUnretained(storage).toOpaque()
        try withExtendedLifetime(storage) {
            try surface.pushGPUFrame(.fromIOSurface(pointer, color: .srgb), frameId: 3)
        }
        let latest = try #require(surface.currentFrame())
        #expect(latest.id == 3 && latest.color == .srgb)
        #expect(latest.size == (16, 8))
        #expect(throws: NativeSurfaceError.self) { _ = try GPUFrame.fromIOSurface(nil, color: .srgb) }
    }
    #endif
}
