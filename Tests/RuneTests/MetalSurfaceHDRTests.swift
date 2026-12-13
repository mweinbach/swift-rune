#if canImport(Metal) && canImport(QuartzCore) && (os(macOS) || os(iOS))
import CoreGraphics
import Foundation
@preconcurrency import Metal
@preconcurrency import QuartzCore
import Testing
@testable import Rune

@Suite("Metal standalone surface configuration")
struct MetalSurfaceHDRTests {
    @Test @MainActor
    func invalidPairLeavesConfigurationAndHostColorSpaceIntact() throws {
        guard let native = MTLCreateSystemDefaultDevice()?.makeCommandQueue() else { return }
        let queue = MetalUploadQueue(native)
        let layer = CAMetalLayer()
        let initial = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        layer.colorspace = initial
        let surface = MetalSurface(layer: layer)
        #expect(surface.withLayer { $0 === layer })
        let installed = surface.setFrameSlotWake({})
        let ticketed = surface.setFrameSlotWakeTicketed(ticket: { 3 }, wake: { _ in })
        let removed = surface.setFrameSlotWake(nil)
        #expect(installed && ticketed && removed)
        #expect(surface.takeFrameTimeoutReason() == nil)
        #expect(surface.displayHdrInfo() == DisplayHdrInfo())
        #expect(!surface.isOccluded)
        var config = MetalSurface.Configuration(width: 48, height: 64, format: .rgba16Float,
                                                colorSpace: .extendedSrgbLinear,
                                                usage: [.renderAttachment, .copySrc],
                                                alphaMode: .postMultiplied, desiredMaximumFrameLatency: 0)
        try surface.configure(queue, config)
        #expect(layer.wantsExtendedDynamicRangeContent)
        #expect(layer.pixelFormat == .rgba16Float)
        #expect(!layer.framebufferOnly)
        #expect(!layer.isOpaque)
        #expect(layer.maximumDrawableCount == 2)
        #expect(layer.drawableSize == CGSize(width: 48, height: 64))
        let valid = config
        config.format = .bgra8Unorm
        #expect(throws: GpuValidationError.self) { try surface.configure(queue, config) }
        #expect(surface.configuration == valid)
        #expect(layer.pixelFormat == .rgba16Float)
        config.colorSpace = .srgb
        try surface.configure(queue, config)
        #expect(!layer.wantsExtendedDynamicRangeContent)
        #expect(layer.colorspace?.name.map { CFEqual($0, CGColorSpace.sRGB) } == true)
        config.colorSpace = .auto
        config.desiredMaximumFrameLatency = 5
        try surface.configure(queue, config)
        #expect(layer.colorspace?.name.map { CFEqual($0, CGColorSpace.displayP3) } == true)
        #expect(layer.maximumDrawableCount == 3)
        layer.colorspace = nil
        config.colorSpace = .displayP3
        try surface.configure(queue, config)
        #expect(layer.colorspace?.name.map { CFEqual($0, CGColorSpace.displayP3) } == true)
        config.colorSpace = .auto
        try surface.configure(queue, config)
        #expect(layer.colorspace == nil)
    }

    @Test @MainActor
    func validMetadataOnlyAppliesWhenAvailableAndClearsOnSdr() throws {
        guard let native = MTLCreateSystemDefaultDevice()?.makeCommandQueue() else { return }
        let layer = CAMetalLayer()
        let surface = MetalSurface(layer: layer)
        let queue = MetalUploadQueue(native)
        try surface.configure(queue, .init(width: 32, height: 32, format: .rgba16Float, colorSpace: .extendedSrgb))
        let metadata = EdrMetadata.hdr10(minNits: 0, maxNits: 1_000, opticalOutputScale: 100)
        #expect(surface.setEdrMetadata(metadata) == EdrMetadata.isAvailable)
        let original = layer.edrMetadata
        #expect(!surface.setEdrMetadata(.hlgWithAmbientViewingEnvironment([1])))
        #expect(layer.edrMetadata === original)
        try surface.configure(queue, .init(width: 32, height: 32))
        #expect(layer.edrMetadata == nil)
        #expect(!layer.wantsExtendedDynamicRangeContent)
    }

    @Test @MainActor
    func busySurfaceReturnsBeforeNextDrawableAndTimeoutIsConsumable() throws {
        guard let native = MTLCreateSystemDefaultDevice()?.makeCommandQueue() else { return }
        let queue = MetalUploadQueue(native)
        let surface = MetalSurface(layer: CAMetalLayer())
        try surface.configure(queue, .init(width: 1, height: 1, desiredMaximumFrameLatency: 1))
        let serial = queue.retirement.submit(surfaceID: surface.surfaceID)
        #expect(surface.getCurrentTexture() == nil)
        #expect(surface.status == .timeout)
        #expect(surface.takeFrameTimeoutReason() == .slotBusy)
        #expect(surface.takeFrameTimeoutReason() == nil)
        queue.retirement.markCompleted(serial)
        queue.retirement.poll()
    }
}
#endif
