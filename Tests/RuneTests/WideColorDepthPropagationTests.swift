import Testing
@testable import Rune
#if canImport(Metal) && canImport(QuartzCore) && (os(macOS) || os(iOS))
import CoreGraphics
@preconcurrency import Metal
@preconcurrency import QuartzCore
#endif

@Suite("Wide color storage on embedded and native surfaces")
@MainActor
struct WideColorDepthPropagationTests {
    @Test func specificationRoundTripKeepsDepthSeparateFromBlend() throws {
        let base = AppSpec(size: Vec2(32,32), state: 7) { _,_ in el() }
        #expect(base.wideColorDepth == .float16 && !base.wideColor)
        let custom = base.wideColor().wideColorBlend(.srgb).wideColorDepth(.compact)
        let builder = App(custom)
        #expect(builder.wideColorEnabled && builder.wideColorBlendValue == .srgb)
        #expect(builder.wideColorDepthValue == .compact)
        #expect(builder.intoSpec().wideColorDepth == .compact)
        let reset = builder.wideColorDepth(.float16).intoSpec()
        #expect(reset.wideColor && reset.wideColorBlend == .srgb && reset.wideColorDepth == .float16)
        #expect(AppWindowSpec(key: "second", app: custom).wideColorDepth == .compact)
        #if canImport(Metal) && canImport(QuartzCore)
        let layerHost = try LayerHost(spec: custom)
        #else
        let layerHost = LayerHost(spec: custom)
        #endif
        #expect(layerHost.runtime.wideColorDepth() == .compact)
        #expect(layerHost.runtime.srgbBlend && layerHost.runtime.edrWideColor)
        layerHost.runtime.update { _,tx in tx.setWideColorDepth(.float16) }
        #expect(layerHost.runtime.wideColorDepth() == .float16)
        #expect(custom.wideColorDepth == .compact)
    }

    #if canImport(Metal) && canImport(QuartzCore) && (os(macOS) || os(iOS))
    @Test func requestOnlyTakesEffectAtConfigureAndNeverStripsAlpha() throws {
        guard let raw = MTLCreateSystemDefaultDevice()?.makeCommandQueue() else { return }
        let queue = MetalUploadQueue(raw)
        let layer = CAMetalLayer()
        let surface = MetalSurface(layer: layer)
        var configuration = MetalSurface.Configuration(
            width: 512, height: 320, format: .rgba16Float, colorSpace: .extendedSrgbLinear,
            usage: [.renderAttachment,.copySrc], alphaMode: .opaque
        )
        try surface.configure(queue, configuration)
        #expect(layer.pixelFormat == .rgba16Float)
        #expect(setSurfaceCompactWideColor(surface, true))
        #expect(surfaceCompactWideColor(surface) == nil)
        try surface.configure(queue, configuration)
        let supported = supportsBgr10Xr(raw.device)
        #expect(surfaceCompactWideColor(surface) == (supported ? .bgr10XrSrgb : nil))
        #expect(layer.wantsExtendedDynamicRangeContent)
        if supported {
            #expect(layer.pixelFormat.rawValue == 555)
            #expect(layer.colorspace?.name.map { CFEqual($0, CGColorSpace.extendedSRGB) } == true)
            if let frame = surface.getCurrentTexture() {
                let texture = try #require(frame.texture)
                #expect(textureCompactWideColor(texture) == .bgr10XrSrgb)
                #expect(texture.width == 512 && texture.height == 320)
                #expect(texture.allocatedSize >= 512 * 320 * 4)
                #expect(texture.allocatedSize < 512 * 320 * 8)
                try frame.discard()
            }
        }
        configuration.colorSpace = .extendedSrgb
        try surface.configure(queue, configuration)
        #expect(surfaceCompactWideColor(surface) == (supported ? .bgr10Xr : nil))
        configuration.alphaMode = .postMultiplied
        try surface.configure(queue, configuration)
        #expect(!layer.isOpaque && layer.pixelFormat == .rgba16Float)
        #expect(surfaceCompactWideColor(surface) == nil)
        configuration.alphaMode = .auto
        _ = setSurfaceCompactWideColor(surface, false)
        try surface.configure(queue, configuration)
        #expect(layer.isOpaque && layer.pixelFormat == .rgba16Float)
    }

    @Test func mixedColorAttachmentsSpecializeBySlotAcrossBundleReplays() throws {
        guard let device = MTLCreateSystemDefaultDevice(), supportsBgr10Xr(device),
              let commandQueue = device.makeCommandQueue() else { return }
        let queue = MetalUploadQueue(commandQueue)
        let library = try device.makeLibrary(source: """
            #include <metal_stdlib>
            using namespace metal;
            struct Fragment { float4 first [[color(0)]]; float4 second [[color(1)]]; };
            vertex float4 vertex_main(uint i [[vertex_id]]) {
                return float4(i == 1 ? 3.0 : -1.0, i == 2 ? 3.0 : -1.0, 0.0, 1.0);
            }
            fragment Fragment fragment_main() {
                return Fragment{ float4(1.2249,-0.0421,-0.0196,1), float4(0.1,0.8,0.3,1) };
            }
            """, options: nil)
        let vs = try #require(library.makeFunction(name: "vertex_main"))
        let fs = try #require(library.makeFunction(name: "fragment_main"))
        let context = GpuPassContext(colorFormats: [.rgba16Float, .rgba16Float])
        let pipeline = try MetalBundlePipeline(
            device: device, context: context, layout: MetalBindingLayout(groups: [], features: []),
            vertex: vs, fragment: fs)
        let bundle = try MetalRenderBundleEncoder(device: device, context: context)
        try bundle.setPipeline(pipeline)
        try bundle.draw(vertices: 0..<3)
        let draw = try bundle.finish()
        let size = GpuExtent3D(width: 32, height: 1)
        let target = MetalWriteCheck.Target(format: .rgba16Float, size: size)
        let packed = try #require(createCompactWideColorTexture(queue, target, .bgr10XrSrgb))
        let half = try queue.makeTexture(target, usage: [.renderAttachment,.copySrc])
        #expect(textureCompactWideColor(packed) == .bgr10XrSrgb)
        #expect(try packed.makeView().texture.pixelFormat.rawValue == 555)
        let expected = [SIMD3<Float>(1.2249,-0.0421,-0.0196), SIMD3<Float>(0.1,0.8,0.3)]
        for index in [0,1,0] {
            let resources = index == 0 ? [packed,half] : [half,packed]
            let pass = MTLRenderPassDescriptor()
            for (i,target) in resources.enumerated() {
                let slot = try #require(pass.colorAttachments[i])
                slot.texture = target.texture
                slot.loadAction = .clear
                slot.storeAction = .store
            }
            let read = try MetalBufferStore(device: device, size: 256, usage: [.copyDst,.mapRead])
            let commands = try queue.makeRecording()
            try commands.withRenderPass(pass, context: context, targets: resources, bundles: [draw]) { encoder in
                try encoder.executeBundles([draw])
            }
            try commands.withBlits { batch in
                try batch.copyTextureToBuffer(from: .init(packed), to: read,
                                              layout: .init(bytesPerRow: 256), size: size)
            }
            let serial = try queue.submit([commands])
            #expect(queue.poll(wait: true) == serial)
            #expect(commands.commandBuffer.status == .completed)
            let bytes = Array(read.snapshot().bytes.prefix(4))
            let pixels = try FrameCapture.decodeRegionToStraightLinear(
                bytes, rowBytes: 4, region: SIMD4(0,0,1,1), format: .bgr10Xr).get()
            let color = try #require(pixels.first)
            for i in 0..<3 { #expect(abs(color[i] - expected[index][i]) <= 0.005) }
        }
    }
    #endif
}
