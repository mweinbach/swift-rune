import Testing
import Foundation
@testable import Rune
import RuneMotion
#if canImport(simd)
import simd
#endif
#if canImport(Metal)
@preconcurrency import Metal
#endif

@Suite("Sync2921 GPU & Render Shaders / ABI / rune-gpu Parity Tests")
struct Sync2921GpuRenderShadersAndGpuTests {
    // MARK: - Struct Strides & Alignment

    @Test("Uniform and instance GPU struct strides match WGSL/MSL layouts")
    func structStridesAndAlignment() {
        #expect(MemoryLayout<RenderGlobals>.stride == 48)
        #expect(MemoryLayout<RenderInstance>.stride == 128)
        #expect(MemoryLayout<GPUSpringTrack>.stride == 48)
        #expect(MemoryLayout<GPUSpringNode>.stride == 144)
        #expect(MemoryLayout<BackdropBlurSchedule.Uniforms>.stride == 64)
        #expect(MemoryLayout<RenderGlobals>.alignment == 16)
        #expect(MemoryLayout<RenderInstance>.alignment == 16)
        #expect(MemoryLayout<BackdropBlurSchedule.Uniforms>.alignment == 16)
    }

    // MARK: - Runtime MSL Shader Compilation (all pipelines)

    @Test("All updated MSL shaders compile cleanly via MTLDevice.makeLibrary(source:)")
    func allMSLShadersCompileAtRuntime() throws {
        #if canImport(Metal)
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let sources: [(String, String, [String])] = [
            ("shader", RenderShaders.shaderMSL, ["vs", "vs_springs", "fs"]),
            ("windfoil", RenderShaders.windfoilMSL(dualSource: false), ["vs", "vs_springs", "fs_windfoil"]),
            ("windfoil_rgb", RenderShaders.windfoilMSL(dualSource: true), ["vs", "vs_springs", "fs_windfoil"]),
            ("backdrop_blur", RenderShaders.backdropBlurMSL, ["backdrop_blur_vs", "backdrop_blur_down", "backdrop_blur_up"]),
            ("backdrop_composite", RenderShaders.backdropCompositeMSL, ["backdrop_composite_vs", "backdrop_composite_fs"]),
            ("layer_blur", RenderShaders.layerBlurMSL, ["layer_blur_vs", "layer_blur_fs"]),
            ("legacy_rune", MetalRenderer.mslSource, ["rune_vertex", "rune_fragment", "rune_fullscreen_vertex", "rune_blur_fragment", "rune_layer_composite_fragment", "rune_backdrop_fragment"]),
        ]
        for (name, source, expectedFunctions) in sources {
            let library = try device.makeLibrary(source: source, options: nil)
            for fn in expectedFunctions {
                #expect(
                    library.makeFunction(name: fn) != nil,
                    "Expected Metal function '\(fn)' in shader '\(name)'"
                )
            }
        }
        #endif
    }

    // MARK: - Pure-u32 IEEE-754 f16 Unpacking (`clip.wgsl` / `abi_tests.rs`)

    @Test("Pure-u32 unpackF16 matches f16BitsToF32 across all 65,536 bit patterns")
    func exhaustiveUnpackF16Parity() {
        for raw in UInt32(0)...UInt32(0xFFFF) {
            let a = unpackF16(raw)
            let b = f16BitsToF32(UInt16(raw))
            if a.isNaN {
                #expect(b.isNaN, "NaN mismatch at raw=0x\(String(raw, radix: 16))")
            } else {
                #expect(a.bitPattern == b.bitPattern, "Bit mismatch at raw=0x\(String(raw, radix: 16)): \(a) vs \(b)")
            }
        }
        let pair = unpackF16x2(UInt32(f32ToF16Bits(12.5)) | (UInt32(f32ToF16Bits(-3.25)) << 16))
        #expect(abs(pair.x - 12.5) < 1e-3)
        #expect(abs(pair.y - (-3.25)) < 1e-3)
    }

    // MARK: - 7-bit Fade Offsets + ScrollFade::stops (`#1329`)

    @Test("packFade / unpackFade preserve 7-bit offsets and STOP_FADE_BIAS stop flag")
    func packFadeWithStopFlag() {
        let clip = SIMD4<Float>(10, 20, 200, 100)
        let origin = SIMD4<Float>(5, 10, 215, 130)
        // Left & bottom use stop-curve flag (`+ STOP_FADE_BIAS`), top & right use smoothstep.
        let width = SIMD4<Float>(12 + STOP_FADE_BIAS, 16, 20, 24 + STOP_FADE_BIAS)
        let packed = packFade(width: width, origin: origin, clip: clip)
        // Bit 7 in byte 0 (left) and byte 3 (bottom) should be set; bytes 1 & 2 clear.
        #expect((packed.z & 0x80) != 0)
        #expect(((packed.z >> 8) & 0x80) == 0)
        #expect(((packed.z >> 16) & 0x80) == 0)
        #expect(((packed.z >> 24) & 0x80) != 0)

        let decoded = unpackFade(packed)
        #expect(abs(decoded.width.x - 12.0) < 0.05)
        #expect(abs(decoded.width.y - 16.0) < 0.05)
        #expect(abs(decoded.width.z - 20.0) < 0.05)
        #expect(abs(decoded.width.w - 24.0) < 0.05)
        #expect(abs(decoded.offset.x - (5.0 / 12.0)) < 0.02)
        #expect(abs(decoded.offset.w - (30.0 / 24.0).clamped(to: 0...1)) < 0.02)
    }

    @Test("packFadeStops / unpackFadeStops / rampFadeStops evaluate 3-stop piecewise-linear curves")
    func packAndRampFadeStops() {
        let stops = [
            ScrollFadeStop(0.25, 0.1),
            ScrollFadeStop(0.5, 0.6),
            ScrollFadeStop(0.8, 0.9),
        ]
        let packed = packFadeStops(stops)
        #expect(packed != .zero)
        let (ts, ys) = unpackFadeStops(packed)
        #expect(abs(ts.x - 0.25) <= 0.006)
        #expect(abs(ts.y - 0.50) <= 0.006)
        #expect(abs(ts.z - 0.80) <= 0.006)
        #expect(abs(ys.x - 0.10) <= 0.006)
        #expect(abs(ys.y - 0.60) <= 0.006)
        #expect(abs(ys.z - 0.90) <= 0.006)

        #expect(rampFadeStops(0.0, fade: 100.0, ts: ts, ys: ys) == 0.0)
        #expect(rampFadeStops(100.0, fade: 100.0, ts: ts, ys: ys) == 1.0)
        #expect(abs(rampFadeStops(50.0, fade: 100.0, ts: ts, ys: ys) - 0.6) < 0.02)
        // Midpoint between (0.5, 0.6) and (0.8, 0.9) is 0.65 -> ~0.75.
        #expect(abs(rampFadeStops(65.0, fade: 100.0, ts: ts, ys: ys) - 0.75) < 0.02)
    }

    // MARK: - RenderInstance Per-Kind Opacity, Translation, Points & foldEndLayer

    @Test("RenderInstance.scaleOpacity skips fill on LayerEnd/Effect and scales border only on stroked kinds")
    func instanceScaleOpacityAndTranslation() {
        var rect = RenderInstance(
            rect: SIMD4<Float>(10, 20, 100, 50),
            radii: SIMD4<Float>(4, 4, 4, 4),
            fill: SIMD4<Float>(1, 0, 0, 1),
            border: SIMD4<Float>(0, 1, 0, 1),
            params: SIMD4<Float>(2, KIND_RECT, 0, 0)
        )
        rect.scaleOpacity(0.5)
        #expect(abs(rect.fill.w - 0.5) < 1e-6)
        #expect(abs(rect.border.w - 0.5) < 1e-6)

        var effect = RenderInstance(
            rect: SIMD4<Float>(0, 0, 40, 40),
            fill: SIMD4<Float>(0, 0, 0, 0.8),
            border: packU64F32(42),
            params: SIMD4<Float>(0, KIND_EFFECT, 0, 1)
        )
        effect.scaleOpacity(0.5)
        // Effect fill encodes mark bits and effectAppliesOpacity, so fold must NOT clobber fill.w!
        #expect(abs(effect.fill.w - 0.8) < 1e-6)
        #expect(effect.effectMarkValue() == 42)

        // Outline glyph (kind 2 && radii.w > 0) translates radii.xy alongside rect.xy.
        var outlineGlyph = RenderInstance(
            rect: SIMD4<Float>(10, 20, 16, 16),
            radii: SIMD4<Float>(10, 20, 0, 1),
            params: SIMD4<Float>(0, KIND_GLYPH, 0, 0)
        )
        outlineGlyph.translateGeometry(dx: 5, dy: -3)
        #expect(outlineGlyph.rect.x == 15)
        #expect(outlineGlyph.rect.y == 17)
        #expect(outlineGlyph.radii.x == 15)
        #expect(outlineGlyph.radii.y == 17)

        // Wrapped image (kind 7 && params.w > 1.5) translates border.xy alongside rect.xy.
        var wrappedImg = RenderInstance(
            rect: SIMD4<Float>(10, 20, 64, 64),
            border: SIMD4<Float>(10, 20, 32, 32),
            params: SIMD4<Float>(0, KIND_IMAGE, 0, Float(IMAGE_WRAP_REPEAT))
        )
        wrappedImg.translateGeometry(dx: 7, dy: 9)
        #expect(wrappedImg.border.x == 17)
        #expect(wrappedImg.border.y == 29)
    }

    @Test("foldEndLayer keeps fading KIND_BACKDROP_BLUR layers wrapped (#1800) and folds plain rect layers")
    func foldEndLayerBehavior() {
        // Plain opacity-only layer with one unclipped rect folds cleanly.
        var plain: [RenderInstance] = [
            RenderInstance.beginLayer(bounds: SIMD4<Float>(0, 0, 40, 40), clip: NO_CLIP, spec: LayerSpec(opacity: 0.5)),
            RenderInstance(rect: SIMD4<Float>(0, 0, 40, 40), fill: SIMD4<Float>(1, 0, 0, 1.0), params: SIMD4<Float>(0, KIND_RECT, 0, 0), clip: NO_CLIP),
        ]
        var surfaces: [SurfaceDraw] = []
        var marks: [UInt32] = [0, 7]
        foldEndLayer(instances: &plain, surfaces: &surfaces, marks: &marks, start: 0, surfaceStart: 0)
        #expect(plain.count == 1)
        #expect(abs(plain[0].fill.w - 0.5) < 1e-6)
        #expect(marks == [7])

        // Fading backdrop blur layer must NOT fold (#1800): LayerEnd is appended so layer stays wrapped.
        var backdrop: [RenderInstance] = [
            RenderInstance.beginLayer(bounds: SIMD4<Float>(0, 0, 40, 40), clip: NO_CLIP, spec: LayerSpec(opacity: 0.5)),
            RenderInstance(rect: SIMD4<Float>(0, 0, 40, 40), params: SIMD4<Float>(8, KIND_BACKDROP_BLUR, 0, 0), clip: NO_CLIP),
        ]
        var bdMarks: [UInt32] = [0, 9]
        foldEndLayer(instances: &backdrop, surfaces: &surfaces, marks: &bdMarks, start: 0, surfaceStart: 0)
        #expect(backdrop.count == 3)
        #expect(backdrop.first?.params.y == KIND_LAYER)
        #expect(backdrop.last?.params.y == KIND_LAYER_END)
    }

    // MARK: - rune-gpu Policies, Fallback Chain, Configure Gate, Indirect & Metal Validation

    @Test("GpuMemoryPolicy normalizes manual block sizes and stores process-wide policy")
    func gpuMemoryPolicyNormalization() {
        let store = GpuMemoryPolicyStore()
        #expect(store.current() == .memoryUsage)
        #expect(store.hints() == .manual(suballocatedDeviceMemoryBlockSize: (4 << 20)..<(8 << 20)))

        let tiny = GpuMemoryPolicy.manual(blockSize: 0..<1)
        let norm = tiny.normalized
        if case .manual(let range) = norm {
            #expect(range.lowerBound >= 1)
            #expect(range.upperBound >= range.lowerBound)
        } else {
            Issue.record("Expected manual policy")
        }

        #expect(store.choose(.performance))
        #expect(!store.choose(.performance)) // unchanged returns false
        #expect(store.hints() == .performance)
    }

    @Test("GpuFallbackChain orders hardware before software, decides fallback, and forgives losses after 5 minutes")
    func gpuFallbackChainBehavior() {
        #expect(GpuFallbackChain.decide(policy: .automatic, failure: .deviceCreate) == .moveOn)
        #expect(GpuFallbackChain.decide(policy: .automatic, failure: .outOfMemory) == .stop)
        #expect(GpuFallbackChain.decide(policy: .pinned, failure: .deviceCreate) == .stop)

        let hw = GpuFallbackCandidate(
            index: 0, name: "AMD RX", backend: "vulkan", deviceType: .discreteGpu,
            vendor: 0x1002, device: 1, pci: "0000:01:00.0", surfaceSupported: true, translucent: true
        )
        let igpu = GpuFallbackCandidate(
            index: 1, name: "Intel UHD", backend: "vulkan", deviceType: .integratedGpu,
            vendor: 0x8086, device: 2, pci: "0000:00:02.0", surfaceSupported: true, translucent: true
        )
        let sw = GpuFallbackCandidate(
            index: 2, name: "llvmpipe", backend: "vulkan", deviceType: .cpu,
            vendor: 0x10005, device: 0, pci: "", surfaceSupported: true, translucent: true
        )
        let ordered = GpuFallbackChain.orderFallbacks(
            tried: [hw],
            candidates: [sw, hw, igpu]
        )
        #expect(ordered == [1, 2]) // integrated hardware before software, excluding failed hw

        // Loss forgiveness after 5 minutes (`forgiveLossSeconds`).
        var lossState = GpuLossState.clean(mode: .hardware)
        _ = GpuFallbackChain.stepLoss(
            state: &lossState,
            event: .replace(now: 10.0, policy: .automatic, softwareAvailable: true)
        )
        #expect(lossState.effectiveLosses(at: 20.0) == 1)
        #expect(lossState.effectiveLosses(at: 10.0 + GpuFallbackChain.forgiveLossSeconds + 1.0) == 0)

        // 3 rapid losses on hardware switch to software fallback when available.
        _ = GpuFallbackChain.stepLoss(
            state: &lossState,
            event: .replace(now: 11.0, policy: .automatic, softwareAvailable: true)
        )
        let effects3 = GpuFallbackChain.stepLoss(
            state: &lossState,
            event: .replace(now: 12.0, policy: .automatic, softwareAvailable: true)
        )
        #expect(effects3.contains(.replace(mode: .software, switchedToSoftware: true)))
    }

    @Test("GpuConfigureGate, LazyTextureInit, IndirectDispatchValidator, Dx12CompilerPicker, and D3d11InteropPolicy")
    func configureGateLazyInitAndIndirectValidation() {
        let gate = GpuConfigureGate()
        let submitted = gate.trySubmit { 42 }
        #expect(submitted == 42)
        let nestedResult: Int? = gate.configuring {
            gate.trySubmit { 99 } // blocked while configuring
        }
        #expect(nestedResult == nil)

        // LazyTextureInit clears uninitialized subresource on load, skips clear on subsequent reads.
        var state = LazyTextureInit.State.new(shape: LazyTextureInit.Shape(mips: 2, layers: 1))
        let range0 = LazyTextureInit.SubresourceRange(baseMip: 0, mips: 1, baseLayer: 0, layers: 1)
        let readEffects = LazyTextureInit.step(state: &state, event: .read(range0))
        #expect(readEffects == [.clearSubresource(LazyTextureInit.Subresource(mip: 0, layer: 0))])
        #expect(LazyTextureInit.step(state: &state, event: .read(range0)).isEmpty)

        // IndirectDispatchValidator checks usage, 4-byte alignment, and 12-byte bounds.
        #expect(IndirectDispatchValidator.validateDispatch(usage: [.indirect], offset: 4, bufferSize: 16) == .success(4))
        if case .failure(let err) = IndirectDispatchValidator.validateDispatch(usage: [.storage], offset: 0, bufferSize: 16) {
            #expect(err.message.contains("INDIRECT"))
        } else {
            Issue.record("Expected missing INDIRECT usage error")
        }
        if case .failure(let err) = IndirectDispatchValidator.validateDispatch(usage: [.indirect], offset: 2, bufferSize: 16) {
            #expect(err.message.contains("multiple"))
        } else {
            Issue.record("Expected unaligned offset error")
        }
        if case .failure(let err) = IndirectDispatchValidator.validateDispatch(usage: [.indirect], offset: 8, bufferSize: 16) {
            #expect(err.message.contains("exceeds"))
        } else {
            Issue.record("Expected out-of-bounds error")
        }

        // Dx12CompilerPicker & D3d11InteropPolicy
        #expect(Dx12CompilerPicker.fromExe("relative/app.exe") == .fxc)
        #expect(D3d11InteropPolicy.isValidSystemDllName("d3d11.dll"))
        #expect(!D3d11InteropPolicy.isValidSystemDllName("../evil.dll"))
        #expect(D3d11InteropPolicy.isValidSharedTargetSize(width: 128, height: 128))
        #expect(!D3d11InteropPolicy.isValidSharedTargetSize(width: 0, height: 128))
    }

    @Test("MetalWriteCheck, GpuErrorScopeStack, MetalDeviceLostState, and GpuBackendPolicy OS floors")
    func metalBackendValidationAndFloors() {
        let scopes = GpuErrorScopeStack()
        let tok = scopes.push(.validation)
        #expect(scopes.capture(.validation, message: "bad offset"))
        let popped = scopes.pop(tok)
        #expect(popped == .validation("bad offset"))

        let lost = MetalDeviceLostState()
        #expect(!lost.isLost)
        lost.markLost(reason: .unknown, message: "gpu hung")
        lost.markLost(reason: .destroyed, message: "second ignored")
        #expect(lost.isLost)
        #expect(lost.lossInfo?.reason == .unknown)
        #expect(lost.lossInfo?.message == "gpu hung")

        // MetalWriteCheck: texture write bounds & buffer copy alignment
        let target = MetalWriteCheck.Target(
            format: .rgba8Unorm,
            dimension: .d2,
            size: GpuExtent3D(width: 64, height: 64),
            mips: 1,
            samples: 1
        )
        #expect(MetalWriteCheck.isFullMip(target: target, mip: 0, origin: .zero, size: GpuExtent3D(width: 64, height: 64)))
        let writeOk = MetalWriteCheck.checkWrite(
            place: MetalWriteCheck.Place(target: target, usage: [.copyDst, .textureBinding], mip: 0, aspect: .all, origin: .zero),
            size: GpuExtent3D(width: 4, height: 4),
            layout: GpuTexelCopyLayout(offset: 0, bytesPerRow: 16, rowsPerImage: 4),
            dataLength: 64
        )
        if case .failure(let err) = writeOk {
            Issue.record("Expected valid write, got \(err)")
        }

        let badAlign = MetalWriteCheck.checkBufferCopy(
            src: MetalWriteCheck.BufferSide(size: 64, usage: [.copySrc]),
            from: 2,
            dst: MetalWriteCheck.BufferSide(size: 64, usage: [.copyDst]),
            to: 0,
            size: 16,
            same: false
        )
        #expect(badAlign == .failure(.unalignedBuffer))

        // OS floor checks
        #expect(GpuBackendPolicy.macosFloor == 13)
        #expect(GpuBackendPolicy.iosFloor == 16)
        #expect(GpuBackendPolicy.gate(backend: .metal, osMajor: 12, unavailable: false, isIOS: false) == .webGpu)
        #expect(GpuBackendPolicy.gate(backend: .metal, osMajor: 14, unavailable: false, isIOS: false) == .metal)
        #expect(GpuBackendPolicy.gate(backend: .metal, osMajor: 15, unavailable: false, isIOS: true) == .webGpu)
        #expect(GpuBackendPolicy.gate(backend: .metal, osMajor: 17, unavailable: false, isIOS: true) == .metal)

        // Block-compressed near-UInt32.max dimensions must not overflow UInt32 in MetalWriteCheck.linear
        let hugeTarget = MetalWriteCheck.Target(
            format: .bc7RgbaUnorm,
            dimension: .d2,
            size: GpuExtent3D(width: UInt32.max, height: UInt32.max),
            mips: 1,
            samples: 1
        )
        let hugeAligned = MetalWriteCheck.checkWrite(
            place: MetalWriteCheck.Place(target: hugeTarget, usage: [.copyDst], mip: 0, aspect: .all, origin: .zero),
            size: GpuExtent3D(width: UInt32.max - 3, height: 4),
            layout: GpuTexelCopyLayout(offset: 0, bytesPerRow: nil, rowsPerImage: nil),
            dataLength: 16
        )
        #expect(hugeAligned == .failure(.dataTooShort))
        let hugeUnaligned = MetalWriteCheck.checkWrite(
            place: MetalWriteCheck.Place(target: hugeTarget, usage: [.copyDst], mip: 0, aspect: .all, origin: .zero),
            size: GpuExtent3D(width: UInt32.max - 1, height: 4),
            layout: GpuTexelCopyLayout(offset: 0, bytesPerRow: nil, rowsPerImage: nil),
            dataLength: 16
        )
        #expect(hugeUnaligned == .failure(.unaligned))
    }

    @Test("CpuBootShade.image wrapped path saturates huge float coordinates without trapping")
    func cpuBootImageWrappedHugeFloatNoTrap() {
        let page = CpuBootImage(
            width: 4,
            height: 4,
            data: [UInt8](repeating: 255, count: 4 * 4 * 4)
        )
        for wrapMode: Float in [2.0, 3.0, 4.0] {
            for flags: Float in [0.0, Float(IMAGE_FLAG_NEAREST), 1e30] {
                var inst = RenderInstance(
                    rect: SIMD4<Float>(0, 0, 100, 100),
                    radii: .zero,
                    fill: SIMD4<Float>(1, 1, 1, 1),
                    border: SIMD4<Float>(0, 0, 1e-35, 1e-35),
                    params: SIMD4<Float>(Float(RenderPrimitiveKind.image.rawValue), 0, flags, wrapMode),
                    uv: SIMD4<Float>(0, 0, 4, 4),
                    clip: SIMD4<Float>(0, 0, 100, 100)
                )
                let c1 = CpuBootShade.image(inst, page: page, p: SIMD2<Float>(50.5, 50.5))
                #expect(c1.x.isFinite && c1.y.isFinite && c1.z.isFinite && c1.w.isFinite)

                // Huge uv origin/size values also must saturate cleanly without trapping
                inst.uv = SIMD4<Float>(1e30, -1e30, 1e30, 1e30)
                inst.border = SIMD4<Float>(0, 0, 10, 10)
                let c2 = CpuBootShade.image(inst, page: page, p: SIMD2<Float>(50.5, 50.5))
                #expect(c2.x.isFinite && c2.y.isFinite && c2.z.isFinite && c2.w.isFinite)
            }
        }
    }
}
