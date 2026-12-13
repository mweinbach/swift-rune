import Foundation
import Testing
@testable import Rune
#if canImport(Metal)
import Metal
#endif

/// Ports `rune-image/src/pixels_tests.rs` (`9975c7b2e`), `compose_tests.rs` request_redraw,
/// `render/warmup.rs::shutdown_gpu`, `rune-gpu/src/shared_texture_tests.rs` + `metal/texture_tests.rs`
/// (`8da223116`), `render/external_gpu_tests.rs` (`e698c68d8`), and the partial-frame gate of
/// `render/damaged_effect_tests.rs` (`73a372dd6`).
@Suite("Sync3355 graphics: shared Pixels, compose redraw, GPU devices, partial frames", .serialized)
@MainActor
struct Sync3355GraphicsGpuDeviceTests {
    private func base(_ bytes: [UInt8]) -> UnsafeRawPointer? {
        bytes.withUnsafeBytes { $0.baseAddress }
    }

    // MARK: - pixels_tests.rs (9975c7b2e)

    @Test("Pixels.fromRGBA moves the buffer zero-copy and rejects mismatched lengths")
    func pixelsFromRGBA() {
        let raw: [UInt8] = [11, 22, 33, 255, 44, 55, 66, 128]
        let rawBase = base(raw)
        let px = Pixels.fromRGBA(width: 2, height: 1, rgba: raw)
        #expect(px.size.width == 2 && px.size.height == 1)
        #expect(px.generation > 0, "first placement stages it immediately")
        let borrowed: (UnsafeRawPointer?, [UInt8])? = px.withRGBA { _, _, b in (self.base(b), b) }
        #expect(borrowed?.0 == rawBase)
        #expect(borrowed?.1 == raw)
        // Replacing hands the exact original storage back.
        let returned = px.replace(width: 0, height: 0, rgba: [])
        #expect(returned == raw)
        #expect(Pixels.fromRGBA(width: 2, height: 2, rgba: [0, 0, 0, 0]).size.width == 0)
        #expect(Pixels.fromRGBA(width: 0, height: 0, rgba: []).size.width == 0)
        #expect(Pixels.fromRGBA(width: .max, height: .max, rgba: [0, 0, 0, 0]).size.width == 0)
    }

    @Test("Pixels.fromShared / setShared share caller bytes zero-copy and keep replace semantics")
    func pixelsShared() {
        let (w, h): (UInt32, UInt32) = (4, 2)
        let bytesA = (0..<UInt8(w * h * 4)).map { $0 }
        let sharedA = SharedPixelBytes(bytesA)
        let px = Pixels.fromShared(width: w, height: h, sharedA)
        #expect(px.sharedBytes === sharedA)
        #expect(px.size.width == w && px.size.height == h)
        #expect(px.toRGBA()?.rgba == bytesA)
        #expect(px.rgbaBytes() == bytesA)
        let ptr: UnsafeRawPointer?? = px.withRGBA { _, _, b in self.base(b) }
        #expect(ptr == .some(base(sharedA.bytes)), "withRGBA borrows the shared bytes zero-copy")
        let copyPtr: UnsafeRawPointer?? = px.withCopyPixels { cp in
            if case .straight(_, _, let bytes) = cp { return self.base(bytes) }
            return nil
        }
        #expect(copyPtr == .some(base(sharedA.bytes)))

        // setShared swaps in new bytes, releases the old, and advances the generation.
        let gen = px.generation
        let sharedB = SharedPixelBytes([UInt8](repeating: 77, count: Int(w * h * 4)))
        px.setShared(width: w, height: h, sharedB)
        #expect(px.sharedBytes === sharedB)
        #expect(px.generation > gen)
        weak let weakA = sharedA
        _ = weakA

        // A mismatched setShared leaves the current frame and signature untouched.
        let sig = px.signature
        px.setShared(width: w, height: h, SharedPixelBytes([0, 0, 0, 0]))
        #expect(px.signature == sig)
        #expect(px.sharedBytes === sharedB)

        // Clearing with empty bytes, then Vec replace ping-pong.
        px.setShared(width: 0, height: 0, SharedPixelBytes([]))
        #expect(px.size.width == 0 && px.size.height == 0)
        #expect(px.withRGBA { _, _, _ in () } == nil)
        px.setShared(width: w, height: h, sharedB)
        let vecBuf = [UInt8](repeating: 9, count: Int(w * h * 4))
        #expect(px.replace(width: w, height: h, rgba: vecBuf).isEmpty, "replacing shared bytes returns nothing")
        #expect(px.sharedBytes == nil)
        let recycled = px.replace(width: w, height: h, rgba: [UInt8](repeating: 8, count: Int(w * h * 4)))
        #expect(recycled == vecBuf)
        #expect(sharedB.bytes == [UInt8](repeating: 77, count: Int(w * h * 4)), "caller bytes are never mutated")

        #expect(Pixels.fromShared(width: 2, height: 2, SharedPixelBytes([0, 0, 0, 0])).size.width == 0)
        #expect(Pixels.fromShared(width: 0, height: 0, SharedPixelBytes([])).size.width == 0)
    }

    // MARK: - compose_tests.rs request_redraw + warmup.rs shutdown_gpu (9975c7b2e)

    @Test("CompositorFrame.requestRedraw latches exactly one follow-up frame")
    func requestRedrawLatch() {
        let rt = Runtime<Void>(state: (), viewport: Vec2(32, 32), pixelScale: 1) { _, _ in el().size(32, 32) }
        rt.renderFrame(at: 0)
        #if canImport(Metal)
        let frame = CompositorFrame(deviceKey: DeviceKey.next(), pixelSize: (32, 32), dt: 0, updateMilliseconds: 0,
                                    srgbBlend: true, runtime: rt)
        #else
        let frame = CompositorFrame(deviceKey: DeviceKey.next(), pixelSize: (32, 32), dt: 0, updateMilliseconds: 0,
                                    srgbBlend: true, runtime: rt)
        #endif
        #expect(!frame.redrawRequested)
        frame.requestRedraw()
        #expect(frame.redrawRequested, "pending until the follow-up render takes it")
        #expect(frame.takeRedrawRequest())
        #expect(!frame.redrawRequested)
        #expect(!frame.takeRedrawRequest(), "the follow-up frame returns to idle")
    }

    @Test("shutdownGpu drains with nothing running")
    func shutdownGpuIdle() {
        // Earlier rendering tests can leave asynchronous program-cache
        // writes in flight. Drain those with the normal host budget before
        // testing the idle path. Reopen the global slot on every backend.
        #if canImport(Metal)
        defer { WarmGpuCoordinator.shared.reopenPrewarm() }
        #elseif (os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL) && canImport(CRuneGL)
        defer { OpenGLWarmup.shared.reopen() }
        #endif
        #expect(shutdownGpu())
        #expect(shutdownGpu(timeout: 1))
    }

    // MARK: - shared_texture_tests.rs (8da223116)

    @Test("Paravirtual device names are detected")
    func paravirtualNames() {
        for name in ["Apple Paravirtual device", "Apple Paravirtual device GPU", "APPLE PARAVIRTUAL DEVICE", "paravirtual"] {
            #expect(MetalSharedTexturePolicy.isParavirtualDevice(name), "\(name)")
        }
        for name in ["Apple M1", "Apple M4 Max", "AMD Radeon Pro 5500M", "Intel(R) Iris(TM) Plus Graphics", "Apple", ""] {
            #expect(!MetalSharedTexturePolicy.isParavirtualDevice(name), "\(name)")
        }
    }

    @Test("Paravirtual devices never use shared textures even with the Apple family")
    func paravirtualKeepsPrivate() {
        typealias P = MetalSharedTexturePolicy
        #expect(!P.deviceSupportsSharedTextures(appleFamily: true, name: "Apple Paravirtual device"))
        #expect(!P.deviceSupportsSharedTextures(appleFamily: true, name: "Apple Paravirtual device GPU"))
        #expect(!P.deviceSupportsSharedTextures(appleFamily: false, name: "Apple Paravirtual device"))
        #expect(P.deviceSupportsSharedTextures(appleFamily: true, name: "Apple M1"))
        #expect(P.deviceSupportsSharedTextures(appleFamily: true, name: "Apple M4 Max"))
        #expect(!P.deviceSupportsSharedTextures(appleFamily: false, name: "Intel(R) Iris(TM) Plus Graphics"))
        #expect(!P.deviceSupportsSharedTextures(appleFamily: false, name: "AMD Radeon Pro 5500M"))
    }

    @Test("Sampled atlases follow device shared-texture support; GPU-written textures stay private")
    func sampledAtlasPolicy() {
        typealias P = MetalSharedTexturePolicy
        let apple = P.deviceSupportsSharedTextures(appleFamily: true, name: "Apple M4")
        let para = P.deviceSupportsSharedTextures(appleFamily: true, name: "Apple Paravirtual device")
        let sampled: [P.Usage] = [[.textureBinding, .copyDst], [.textureBinding, .copyDst], [.textureBinding, .copyDst], [.textureBinding]]
        for usage in sampled {
            #expect(P.useSharedTexture(deviceSupports: apple, usage: usage))
            #expect(!P.useSharedTexture(deviceSupports: para, usage: usage))
        }
        let alwaysPrivate: [(P.Usage, P.Format, Int)] = [
            ([.textureBinding, .copyDst, .renderAttachment, .copySrc], .color, 1),
            ([.renderAttachment, .textureBinding, .copySrc], .color, 1),
            ([.textureBinding, .storageBinding], .color, 1),
            ([.textureBinding, .copyDst, .copySrc], .color, 1),
            ([.textureBinding, .copyDst], .color, 4),
            ([.textureBinding, .copyDst], .depthStencil, 1),
        ]
        for (usage, format, samples) in alwaysPrivate {
            #expect(!P.useSharedTexture(deviceSupports: apple, usage: usage, format: format, sampleCount: samples))
            #expect(!P.useSharedTexture(deviceSupports: para, usage: usage, format: format, sampleCount: samples))
        }
    }

    #if canImport(Metal)
    @Test("Device policy matches the host GPU and forcing private storage keeps CPU uploads working")
    func devicePolicyAndPrivateUploads() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return }
        let expected = MetalSharedTexturePolicy.deviceSupportsSharedTextures(appleFamily: device.supportsFamily(.apple1), name: device.name)
        #expect(MetalSharedTexturePolicy.sharedTextures(on: device) == expected)
        MetalSharedTexturePolicy.setSharedTextures(false, for: device)
        defer { MetalSharedTexturePolicy.setSharedTextures(nil, for: device) }
        let mode = MetalSharedTexturePolicy.cpuWritableSampledStorage(on: device)
        #if os(macOS)
        #expect(mode == .managed)
        #else
        #expect(mode == .shared)
        #endif
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 32, height: 32, mipmapped: false)
        desc.usage = .shaderRead
        desc.storageMode = mode
        let tex = try #require(device.makeTexture(descriptor: desc))
        let texel: [UInt8] = [40, 200, 120, 255]
        let patch: [UInt8] = (0..<(16 * 16 * 4)).map { texel[$0 % 4] }
        tex.replace(region: MTLRegionMake2D(8, 8, 16, 16), mipmapLevel: 0, withBytes: patch, bytesPerRow: 16 * 4)
        _ = queue
        var out = [UInt8](repeating: 0, count: 4)
        tex.getBytes(&out, bytesPerRow: 4, from: MTLRegionMake2D(12, 12, 1, 1), mipmapLevel: 0)
        #expect(out == [40, 200, 120, 255])
    }
    #endif

    // MARK: - external_gpu_tests.rs (e698c68d8)

    @Test("Limit validation accepts the default, downlevel, and WebGL2 profiles")
    func limitsAcceptProfiles() {
        for limits in [GpuDeviceLimits.defaults, .downlevelDefaults, .downlevelWebGL2] {
            if case .failure(let e) = GpuLimitsValidation.validate(limits) { Issue.record("\(e)") }
        }
    }

    @Test("Limit validation names each shortfall")
    func limitsRejectEachShortfall() {
        let base = GpuDeviceLimits.downlevelWebGL2
        let cases: [(String, (inout GpuDeviceLimits) -> Void)] = [
            ("max_texture_dimension_2d", { $0.maxTextureDimension2D = 1024 }),
            ("max_bind_groups", { $0.maxBindGroups = 0 }),
            ("max_bindings_per_bind_group", { $0.maxBindingsPerBindGroup = 4 }),
            ("max_uniform_buffers_per_shader_stage", { $0.maxUniformBuffersPerShaderStage = 1 }),
            ("max_sampled_textures_per_shader_stage", { $0.maxSampledTexturesPerShaderStage = 2 }),
            ("max_samplers_per_shader_stage", { $0.maxSamplersPerShaderStage = 0 }),
            ("max_dynamic_uniform_buffers_per_pipeline_layout", { $0.maxDynamicUniformBuffersPerPipelineLayout = 0 }),
            ("max_vertex_buffers", { $0.maxVertexBuffers = 0 }),
            ("max_vertex_attributes", { $0.maxVertexAttributes = 7 }),
            ("max_vertex_buffer_array_stride", { $0.maxVertexBufferArrayStride = 64 }),
            ("max_inter_stage_shader_variables", { $0.maxInterStageShaderVariables = 8 }),
            ("max_color_attachments", { $0.maxColorAttachments = 0 }),
            ("max_uniform_buffer_binding_size", { $0.maxUniformBufferBindingSize = 1024 }),
            ("max_buffer_size", { $0.maxBufferSize = 2048 }),
            ("min_uniform_buffer_offset_alignment", { $0.minUniformBufferOffsetAlignment = 512 }),
            ("min_uniform_buffer_offset_alignment", { $0.minUniformBufferOffsetAlignment = 0 }),
        ]
        for (name, mutate) in cases {
            var limits = base
            mutate(&limits)
            if case .failure(let e) = GpuLimitsValidation.validate(limits) {
                #expect(e.message.contains(name), "\(e) should name \(name)")
            } else {
                Issue.record("expected a shortfall on \(name)")
            }
        }
    }

    #if canImport(Metal)
    @Test("ExternalGpu rejects low limits and a foreign queue, and adopts a headless device that renders")
    func externalGpuAdoptsDevice() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return }
        var low = GpuDeviceLimits.metal(device)
        low.maxTextureDimension2D = 1024
        if case .failure(let e) = ExternalGpu.tryFrom(device: device, commandQueue: queue, limits: low) {
            #expect(e.message.contains("max_texture_dimension_2d"))
        } else {
            Issue.record("a device limited to 1024 px textures must be rejected")
        }
        let gpu = try ExternalGpu.tryFrom(device: device, commandQueue: queue).get()
        #expect(!gpu.isLost, "a freshly adopted GPU is not lost")
        #expect(gpu.gpuHandle().key == gpu.key)
        #expect(gpu.lease.device.registryID == device.registryID)

        let rt = Runtime<Void>(state: (), viewport: Vec2(32, 32), pixelScale: 1) { _, _ in
            el().wFull().hFull().bg(Color(r: 1, g: 0, b: 0, a: 1))
        }
        let renderer = try OffscreenGPURenderer(gpu: gpu)
        let frame = try renderer.renderRuntimeToOffscreen(rt, at: 0)
        let center = (16 * frame.width + 16) * 4
        #expect(frame.rgba[center] > 240 && frame.rgba[center + 1] < 15 && frame.rgba[center + 2] < 15)
    }
    #endif

    // MARK: - damaged_effect_tests.rs gate (73a372dd6)

    @Test("Effect slots draw whole unless an opted-in compositor leaves them unchanged without backdrops")
    func partialFrameEffectGate() {
        #if canImport(Metal) && canImport(QuartzCore)
        func frame(backdrop: Bool) -> RenderFrame {
            var effect = RenderInstance(rect: SIMD4(10, 10, 100, 60), fill: SIMD4(1, 1, 1, 1),
                                        params: SIMD4(backdrop ? 1 : 0, KIND_EFFECT, 0, 1), uv: .zero, clip: NO_CLIP)
            effect.params.x = backdrop ? 1 : 0
            return RenderFrame(width: 200, height: 100, instances: [effect])
        }
        let plain = RenderFrame(width: 200, height: 100, instances: [])
        func ok(_ r: Result<Void, LoopDamageDecline>) -> Bool { if case .success = r { return true }; return false }
        #expect(ok(RenderFrameEngine.redrawsInPlace(plain, slots: false)))
        #expect(!ok(RenderFrameEngine.redrawsInPlace(frame(backdrop: false), slots: false)))
        #expect(ok(RenderFrameEngine.redrawsInPlace(frame(backdrop: false), slots: true)))
        #expect(!ok(RenderFrameEngine.redrawsInPlace(frame(backdrop: true), slots: true)))

        guard let renderer = try? MetalRenderer() else { return }
        #expect(!renderer.armedForCompositor)
        renderer.effectsUnchanged()
        #expect(renderer.renderEngine.damageSlots == .off, "effectsUnchanged does nothing without opting in")
        renderer.armForCompositor(true)
        #expect(renderer.armedForCompositor)
        renderer.effectsUnchanged()
        #expect(renderer.renderEngine.damageSlots == .unchanged)
        _ = renderer.damageDrawn()
        #expect(renderer.renderEngine.damageSlots == .off, "each frame re-arms")
        #endif
    }
}
