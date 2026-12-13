import Foundation
import Testing
@testable import RuneRef
@testable import Rune

@Suite("Oracle Layer Bounds & GPU Tolerance Tests")
struct OracleLayerAndGpuTests {
    private static func makePrim(
        kind: Float,
        p0: Float = 0.0,
        p2: Float = 0.0,
        uv: [Float] = [0.0, 0.0, 0.0, 0.0],
        clip: [Float] = oracleNoClip
    ) -> OraclePrimitive {
        OraclePrimitive(
            node: 0,
            source: "",
            rect: [20.0, 30.0, 40.0, 50.0],
            radii: [0.0, 0.0, 0.0, 0.0],
            fill: [1.0, 1.0, 1.0, 1.0],
            border: [0.0, 0.0, 0.0, 0.0],
            params: [p0, kind, p2, 0.0],
            uv: uv,
            clip: clip,
            fade: [0.0, 0.0, 0.0, 0.0],
            fadeOrigin: nil,
            turn: nil,
            clipRadii: nil
        )
    }

    private static func makeInstance(from p: OraclePrimitive) -> RenderInstance {
        let kind = p.params[1]
        let clip = SIMD4<Float>(p.clip[0], p.clip[1], p.clip[2], p.clip[3])
        return RenderInstance(
            rect: SIMD4<Float>(p.rect[0], p.rect[1], p.rect[2], p.rect[3]),
            radii: kind == 2.0 ? .zero : SIMD4<Float>(p.radii[0], p.radii[1], p.radii[2], p.radii[3]),
            fill: SIMD4<Float>(p.fill[0], p.fill[1], p.fill[2], p.fill[3]),
            border: SIMD4<Float>(p.border[0], p.border[1], p.border[2], p.border[3]),
            params: kind == 2.0
                ? SIMD4<Float>(p.params[0], p.params[1], 0.0, p.params[3])
                : SIMD4<Float>(p.params[0], p.params[1], p.params[2], p.params[3]),
            uv: SIMD4<Float>(p.uv[0], p.uv[1], p.uv[2], p.uv[3]),
            clip: clip,
            fade: .zero
        )
    }

    private static func adapter(backend: RefGpuBackend, vendor: UInt32, name: String) -> RefAdapterInfo {
        RefAdapterInfo(
            name: name,
            vendor: vendor,
            device: 0,
            deviceType: .discreteGpu,
            driver: "",
            driverInfo: "",
            backend: backend
        )
    }

    // MARK: - layer_tests.rs

    @Test("layer_tests.rs: non_image_non_backdrop_layer_bounds_stay_unchanged")
    func nonImageNonBackdropLayerBoundsStayUnchanged() {
        // Rect: 1 + 2 * params[2]
        #expect(OracleLayer.primitiveLayerBounds(Self.makePrim(kind: 0.0, p0: 0.0, p2: 3.0)) == [13.0, 23.0, 67.0, 87.0])
        // Shadow: 1 + 3 * params[2]
        #expect(OracleLayer.primitiveLayerBounds(Self.makePrim(kind: 1.0, p0: 0.0, p2: 4.0)) == [7.0, 17.0, 73.0, 93.0])
        // Glyph (unrotated): exact rect
        #expect(OracleLayer.primitiveLayerBounds(Self.makePrim(kind: 2.0, p0: 0.0, p2: 5.0)) == [20.0, 30.0, 60.0, 80.0])
        // Inset, Segment, Triangle: flat 1 px
        for kind: Float in [3.0, 5.0, 6.0] {
            #expect(OracleLayer.primitiveLayerBounds(Self.makePrim(kind: kind, p0: 0.0, p2: 9.0)) == [19.0, 29.0, 61.0, 81.0], "kind \(kind)")
        }
        // Gradient, Dashed, Radial: 1 + 2 * params[2]
        for kind: Float in [4.0, 10.0, 11.0] {
            #expect(OracleLayer.primitiveLayerBounds(Self.makePrim(kind: kind, p0: 0.0, p2: 2.5)) == [14.0, 24.0, 66.0, 86.0], "kind \(kind)")
        }
        // Effect: 1 + params[2]
        #expect(OracleLayer.primitiveLayerBounds(Self.makePrim(kind: 12.0, p0: 0.0, p2: 6.0)) == [13.0, 23.0, 67.0, 87.0])
        // Banded shadow clamps to uv window.
        var banded = Self.makePrim(kind: 1.0, p0: 0.0, p2: 10.0)
        banded.uv = [2.0, 4.0, -30.0, 40.0]
        #expect(OracleLayer.primitiveLayerBounds(banded) == [22.0, 34.0, 50.0, 70.0])
    }

    @Test("layer_tests.rs: image_flags_backdrop_blur_and_unknown_kinds_grow_by_flat_one")
    func imageFlagsBackdropBlurAndUnknownKindsGrowByFlatOne() {
        // Kind 7 (Image): params[2] is a flags bitmask (premul/tint/nearest), never a softness radius.
        #expect(OracleLayer.primitiveLayerBounds(Self.makePrim(kind: 7.0, p0: 0.0, p2: 7.0)) == [19.0, 29.0, 61.0, 81.0])
        // Kind 13 (BackdropBlur): grows by BACKDROP_COMPOSITE_GROW (1 px), never 1 + 2 * params[2].
        #expect(OracleLayer.primitiveLayerBounds(Self.makePrim(kind: 13.0, p0: 6.0, p2: 12.0)) == [19.0, 29.0, 61.0, 81.0])
        // Unknown / out-of-range kinds grow by 1 px and do not trigger Rect/Shadow band clamping.
        for bad: Float in [-1.0, 1.5, 14.0, 99.0] {
            var p = Self.makePrim(kind: bad, p0: 0.0, p2: 10.0)
            p.uv = [2.0, 4.0, -30.0, 40.0]
            #expect(OracleLayer.primitiveLayerBounds(p) == [19.0, 29.0, 61.0, 81.0], "kind \(bad)")
        }
    }

    // MARK: - gpu_tests.rs

    @Test("gpu_tests.rs: composite_tolerance_is_three_only_for_nvidia_dx12")
    func compositeToleranceIsThreeOnlyForNvidiaDx12() {
        #expect(OracleGPU.compositeTolerance(for: Self.adapter(backend: .dx12, vendor: 0x10DE, name: "NVIDIA GeForce")) == 3)
        #expect(
            OracleGPU.compositeTolerance(for: Self.adapter(backend: .vulkan, vendor: 0x10DE, name: "NVIDIA GeForce"))
                == OracleGPU.defaultTolerance,
            "NVIDIA under Vulkan is not measured and stays at 2"
        )
        #expect(OracleGPU.compositeTolerance(for: Self.adapter(backend: .gl, vendor: 0x10DE, name: "NVIDIA GeForce")) == OracleGPU.defaultTolerance)
        #expect(OracleGPU.compositeTolerance(for: Self.adapter(backend: .dx12, vendor: 0x1002, name: "AMD Radeon Graphics")) == OracleGPU.defaultTolerance)
        #expect(OracleGPU.compositeTolerance(for: Self.adapter(backend: .dx12, vendor: 0x1414, name: "Microsoft Basic Render Driver")) == OracleGPU.defaultTolerance)
        #expect(OracleGPU.compositeTolerance(for: Self.adapter(backend: .dx12, vendor: 0x8086, name: "Intel Iris Xe")) == OracleGPU.defaultTolerance)
        #expect(OracleGPU.compositeTolerance(for: Self.adapter(backend: .metal, vendor: 0x106B, name: "Apple M4 Pro")) == OracleGPU.defaultTolerance)

        // Single-primitive scene always stays at defaultTolerance (2) even on NVIDIA DX12.
        let nvidiaDx12 = Self.adapter(backend: .dx12, vendor: 0x10DE, name: "NVIDIA GeForce")
        let single = OracleGenerator.seeded(seed: 0, count: 1)
        let multi = OracleGenerator.seeded(seed: 0, count: 4)
        #expect(OracleGPU.sceneTolerance(for: single, adapter: nvidiaDx12) == OracleGPU.defaultTolerance)
        #expect(OracleGPU.sceneTolerance(for: multi, adapter: nvidiaDx12) == 3)

        let appleMetal = Self.adapter(backend: .metal, vendor: 0x106B, name: "Apple M4 Pro")
        #expect(OracleGPU.sceneTolerance(for: single, adapter: appleMetal) == OracleGPU.defaultTolerance)
        #expect(OracleGPU.sceneTolerance(for: multi, adapter: appleMetal) == OracleGPU.defaultTolerance)
    }

    @Test("gpu_tests.rs: try_new_returns_error_without_panicking_when_no_gpu and offscreen defaults (#2129/#2143)")
    func tryNewAndOffscreenFormatDefaults() {
        switch RefGpuRenderer.tryNew(logAdapter: false) {
        case .success(let gpu):
            #expect(!gpu.adapterInfo.name.isEmpty)
            #expect(gpu.offscreenFormat == .linear)
            #expect(gpu.srgbBlend == false)
        case .failure(let err):
            #expect(err.message.hasPrefix("no GPU adapter:"), "unexpected error: \(err)")
        }

        // #2129: offscreen default is sRGB (`OFFSCREEN_FORMAT`), linear oracle is `OFFSCREEN_FORMAT_LINEAR`.
        #expect(RefOffscreenFormat.offscreenDefault == .srgb)
        #expect(RefOffscreenFormat.offscreenDefault.srgbBlend == true)
        #expect(RefOffscreenFormat.offscreenLinear == .linear)
        #expect(RefOffscreenFormat.offscreenLinear.srgbBlend == false)
        #expect(OFFSCREEN_FORMAT == .rgba8Unorm)
        #expect(OFFSCREEN_FORMAT_LINEAR == .rgba8UnormSrgb)

        // #2143: RUNE_ALLOW_NO_GPU=1 env gate parsing and testNew skip path.
        for truthy in ["1", "true", "TRUE", "yes"] {
            #expect(OracleGPU.allowNoGpu(environment: ["RUNE_ALLOW_NO_GPU": truthy]) == true)
        }
        for falsy in ["0", "false", "no", ""] {
            #expect(OracleGPU.allowNoGpu(environment: ["RUNE_ALLOW_NO_GPU": falsy]) == false)
        }
        #expect(OracleGPU.allowNoGpu(environment: [:]) == false)

        #if !os(WASI)
        let skipped = RefGpuRenderer.testNew(
            environment: ["RUNE_ALLOW_NO_GPU": "1"],
            logAdapter: false,
            tryCreate: { .failure(RefGpuRendererError("no GPU adapter: synthetic headless")) }
        )
        #expect(skipped == nil)
        #endif
    }

    @Test func atlasCopyClampsColumnsWithoutChangingTheSourceStride() {
        let generated = OracleAtlas(width: 37, height: 3, data: Array(0..<111))
        var buffer = [UInt8](repeating: 207, count: 40 * 4)
        let height = OracleGPU.mergeGeneratedAtlas(generated, into: &buffer, atlasWidth: 40, offsetX: 2, offsetY: 1)
        #expect(height == 4)
        for row in 0..<3 {
            let start = (row + 1) * 40 + 2
            #expect(buffer[(start - 1)] == 207)
            #expect(buffer[start..<(start + 32)].elementsEqual(generated.data[(row * 37)..<(row * 37 + 32)]))
            #expect(buffer[start + 32] == 207)
        }
    }

    @Test("gpu.rs: mergeGeneratedAtlas grows lazy 256 KiB glyph atlas cleanly (#2260)")
    func mergeGeneratedAtlasGrowsLazyAtlas() {
        let atlasWidth = GlyphAtlas.atlasSize
        // Simulate lazy 256 KiB initial backing (2048 × 128).
        var bytes = [UInt8](repeating: 0, count: atlasWidth * GlyphAtlas.cpuStartRows)
        bytes[1 * atlasWidth + 1] = 200
        let generated = OracleGenerator.seeded(seed: 0, count: 1).atlas
        #expect(generated.width == 32 && generated.height == 32)

        let height = OracleGPU.mergeGeneratedAtlas(generated, into: &bytes, atlasWidth: atlasWidth)
        #expect(height == 992)
        #expect(bytes.count == atlasWidth * 992)
        // Existing top rows preserved.
        #expect(bytes[1 * atlasWidth + 1] == 200)
        // Generated 32×32 texels copied at (960, 960).
        for y in 0..<32 {
            for x in 0..<32 {
                #expect(bytes[(960 + y) * atlasWidth + (960 + x)] == generated.data[y * 32 + x])
            }
        }

        // Full 2048×2048 atlas keeps its existing height without shrinking.
        var full = [UInt8](repeating: 0, count: atlasWidth * atlasWidth)
        let fullHeight = OracleGPU.mergeGeneratedAtlas(generated, into: &full, atlasWidth: atlasWidth)
        #expect(fullHeight == UInt32(atlasWidth))
        #expect(full.count == atlasWidth * atlasWidth)
        #expect(full[960 * atlasWidth + 960] == generated.data[0])
    }

    @Test("gpu_tests.rs: every_kind_layer_bounds_match_rune")
    func everyKindLayerBoundsMatchRune() {
        let clips: [[Float]] = [oracleNoClip, [15.0, 22.0, 65.0, 75.0]]
        for kind in RenderPrimitiveKind.allCases {
            if kind == .layer || kind == .layerEnd {
                continue
            }
            for clip in clips {
                for p2: Float in [0.0, 4.5, 7.0, 12.0] {
                    let p = Self.makePrim(kind: kind.floatValue, p0: 0.0, p2: p2, uv: [0.0, 0.0, 0.0, 0.0], clip: clip)
                    let inst = Self.makeInstance(from: p)
                    let got = OracleLayer.primitiveLayerBounds(p)
                    let want = inst.layerBounds()
                    #expect(got == [want.x, want.y, want.z, want.w], "\(kind) p2=\(p2) clip=\(clip)")
                }
                if kind == .rect || kind == .shadow {
                    let p = Self.makePrim(kind: kind.floatValue, p0: 0.0, p2: 10.0, uv: [2.0, 4.0, -30.0, 40.0], clip: clip)
                    let inst = Self.makeInstance(from: p)
                    let got = OracleLayer.primitiveLayerBounds(p)
                    let want = inst.layerBounds()
                    #expect(got == [want.x, want.y, want.z, want.w], "banded \(kind) clip=\(clip)")
                }
                if kind == .glyph {
                    let p = Self.makePrim(kind: kind.floatValue, p0: 0.65, p2: 0.0, uv: [0.0, 0.0, 0.0, 0.0], clip: clip)
                    let inst = Self.makeInstance(from: p)
                    let got = OracleLayer.primitiveLayerBounds(p)
                    let want = inst.layerBounds()
                    let wantArr = [want.x, want.y, want.z, want.w]
                    for (a, b) in zip(got, wantArr) {
                        #expect(abs(a - b) < 1e-5, "rotated glyph clip=\(clip): \(got) vs \(wantArr)")
                    }
                }
            }
        }
        // Unknown/out-of-range kinds match rune's None fallback (including banded uv not firing).
        for bad: Float in [-1.0, 1.5, 14.0, 99.0] {
            for clip in clips {
                let p = Self.makePrim(kind: bad, p0: 0.0, p2: 10.0, uv: [2.0, 4.0, -30.0, 40.0], clip: clip)
                let inst = Self.makeInstance(from: p)
                let got = OracleLayer.primitiveLayerBounds(p)
                let want = inst.layerBounds()
                #expect(got == [want.x, want.y, want.z, want.w], "unknown kind \(bad) clip=\(clip)")
            }
        }
    }
}
