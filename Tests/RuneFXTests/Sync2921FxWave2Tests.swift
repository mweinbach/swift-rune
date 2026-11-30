import Foundation
import Rune
import RuneMotion
import Testing
@testable import RuneFX

#if canImport(Metal)
@preconcurrency import Metal
#endif

#if canImport(CRuneGL) && canImport(CRuneOffscreenGL)
import CRuneGL
import CRuneOffscreenGL
#endif

@Suite("RuneFX Wave 2 Sync Parity Tests (eff95e80..596e51e7)")
struct Sync2921FxWave2Tests {
    private let card = FxShape.rounded(x: 100, y: 100, w: 240, h: 140, radius: 18)

    // MARK: - KNOBS SSOT (`crates/rune-fx/src/params_tests.rs`)

    private func assertKnobsMatch<T>(
        _ typeName: String,
        defaultValue: T,
        knobs: [Knob],
        expectedCount: Int,
        fieldOf: (T, String) -> Float?
    ) {
        #expect(knobs.count == expectedCount, "\(typeName): KNOBS count changed; update test mapping")
        var seen: Set<String> = []
        for knob in knobs {
            #expect(!seen.contains(knob.name), "\(typeName): duplicate knob \(knob.name)")
            seen.insert(knob.name)
            #expect(
                knob.min.isFinite && knob.max.isFinite && knob.default.isFinite,
                "\(typeName).\(knob.name): non-finite knob"
            )
            #expect(knob.min < knob.max, "\(typeName).\(knob.name): min >= max (\(knob.min)...\(knob.max))")
            #expect(
                (knob.min...knob.max).contains(knob.default),
                "\(typeName).\(knob.name): default \(knob.default) outside \(knob.min)...\(knob.max)"
            )
            let value = fieldOf(defaultValue, knob.name)
            #expect(value != nil, "\(typeName): unmapped knob \(knob.name)")
            if let value {
                #expect(
                    knob.default == value,
                    "\(typeName).\(knob.name): KNOBS default \(knob.default) disagrees with init() default \(value)"
                )
            }
        }
    }

    @Test("All param KNOBS match init() defaults and sit within declared bounds")
    func allParamsKnobsMatchDefaultAndSitWithinBounds() {
        assertKnobsMatch("GlowParams", defaultValue: GlowParams(), knobs: GlowParams.knobs, expectedCount: 11) { d, name in
            switch name {
            case "radius": return d.radius
            case "intensity": return d.intensity
            case "inner": return d.inner
            case "occlusion": return d.occlusion
            case "breathe": return d.breathe
            case "breathe_period": return d.breathePeriod
            case "heat": return d.heat
            case "hot": return d.hot
            case "aura_speed": return d.auraSpeed
            case "rim_width": return d.rimWidth
            case "reach": return d.reach
            default: return nil
            }
        }

        assertKnobsMatch("PulseParams", defaultValue: PulseParams(), knobs: PulseParams.knobs, expectedCount: 10) { d, name in
            switch name {
            case "count": return Float(d.count)
            case "period": return d.period
            case "reach": return d.reach
            case "width": return d.width
            case "intensity": return d.intensity
            case "duration": return d.duration
            case "repeat": return d.repeatInterval
            case "lag": return d.lag
            case "head_radius": return d.headRadius
            case "occlusion": return d.occlusion
            default: return nil
            }
        }

        assertKnobsMatch("ElectricParams", defaultValue: ElectricParams(), knobs: ElectricParams.knobs, expectedCount: 12) { d, name in
            switch name {
            case "amplitude": return d.amplitude
            case "frequency": return d.frequency
            case "speed": return d.speed
            case "core_width": return d.coreWidth
            case "intensity": return d.intensity
            case "glow": return d.glow
            case "forks": return d.forks
            case "flicker": return d.flicker
            case "strands": return Float(d.strands)
            case "gap": return d.gap
            case "fork_len": return d.forkLen
            case "occlusion": return d.occlusion
            default: return nil
            }
        }

        assertKnobsMatch("FireParams", defaultValue: FireParams(), knobs: FireParams.knobs, expectedCount: 14) { d, name in
            switch name {
            case "height": return d.height
            case "scale": return d.scale
            case "speed": return d.speed
            case "intensity": return d.intensity
            case "embers": return Float(d.embers)
            case "ember_rise": return d.emberRise
            case "ember_size": return d.emberSize
            case "ember_life": return d.emberLife
            case "warp": return d.warp
            case "sides": return d.sides
            case "base_glow": return d.baseGlow
            case "occlusion": return d.occlusion
            case "swirl": return d.swirl
            case "smoke": return d.smoke
            default: return nil
            }
        }

        assertKnobsMatch("MotionBlurParams", defaultValue: MotionBlurParams(), knobs: MotionBlurParams.knobs, expectedCount: 3) { d, name in
            switch name {
            case "shutter_angle": return d.shutterAngle
            case "max_samples": return Float(d.maxSamples)
            case "px_per_sample": return d.pxPerSample
            default: return nil
            }
        }
    }

    // MARK: - LensParams veil & frostSigma (`crates/rune-fx/src/tests.rs`)

    @Test("LensParams.veil packs into c0.a and clamps edge values")
    func lensVeilPacksInC0AlphaAndClampsEdges() throws {
        let def = LensParams()
        #expect(def.veil == 0.0)
        #expect(def.frostSigma == LensParams.defaultFrostSigma)
        #expect(LensParams.defaultFrostSigma == 18.0)

        let layer = Fx.lens(def).on(card)
        #expect(!layer.isAnimating)
        let (_, inst, _) = try #require(layer.pack())
        #expect(inst.c0 == SIMD4<Float>(1.0, 1.0, 1.0, 0.0))

        let dark = rgb(0x18181b)
        let veiled = Fx.lens(LensParams(tint: dark, veil: 0.6)).on(card)
        #expect(!veiled.isAnimating)
        let (_, veiledInst, _) = try #require(veiled.pack())
        #expect(veiledInst.c0 == SIMD4<Float>(dark.r, dark.g, dark.b, 0.6))

        let cases: [(Float, Float)] = [
            (-0.5, 0.0),
            (0.0, 0.0),
            (0.35, 0.35),
            (1.0, 1.0),
            (2.5, 1.0),
            (.nan, 0.0),
            (.infinity, 0.0),
            (-.infinity, 0.0),
        ]
        for (raw, want) in cases {
            let (_, packed, _) = try #require(Fx.lens(LensParams(tint: dark, veil: raw)).on(card).pack())
            #expect(packed.c0.w == want, "veil=\(raw)")
        }
    }

    @Test("LensParams.frostBlurPt scales with frostSigma and clears shader frost on zero/non-finite")
    func lensFrostBlurPtScalesWithFrostSigmaAndClampsEdges() throws {
        #expect(FxPackConstants.lensFrostSigma == LensParams.defaultFrostSigma)
        #expect(LensParams().frostBlurPt() == 0.0)
        #expect(LensParams(frost: 1.0).frostBlurPt() == 18.0)
        #expect(LensParams(frost: 0.5).frostBlurPt() == 9.0)
        #expect(LensParams(frost: 1.0, frostSigma: 6.0).frostBlurPt() == 6.0)
        #expect(LensParams(frost: 1.0, frostSigma: 32.0).frostBlurPt() == 32.0)
        #expect(LensParams(frost: 1.0, frostSigma: 1000.0).frostBlurPt() == 1000.0)
        #expect(LensParams(frost: 2.0, frostSigma: 28.0).frostBlurPt() == 28.0)

        let zeroCases: [(Float, Float)] = [
            (0.0, 28.0),
            (-0.5, 28.0),
            (1.0, 0.0),
            (1.0, -12.0),
            (.nan, 18.0),
            (1.0, .nan),
            (.infinity, 18.0),
            (1.0, .infinity),
            (1.0, -.infinity),
        ]
        for (frost, sigma) in zeroCases {
            let p = LensParams(frost: frost, frostSigma: sigma)
            #expect(p.frostBlurPt() == 0.0, "frost=\(frost), frostSigma=\(sigma)")
            let (_, inst, _) = try #require(Fx.lens(p).on(card).pack())
            #expect(inst.p1.y == 0.0, "zero effective blur clears shader frost: frost=\(frost), frostSigma=\(sigma)")
        }

        // Fluted glass stays on the fixed 18 pt constant.
        #expect(FxPackConstants.lensFrostSigma == 18.0)
    }

    // MARK: - Blur Weight Pool & Lazy Attachment Load (`crates/rune-fx/src/tests.rs`)

    @Test("Blur weight pool shares constant 1.0 and repeated weights and bounds at 256 slots")
    func blurWeightPoolSharesConstantAndRepeatedWeightsAndBoundsAt256() {
        var weights: [UInt32] = []
        // Exact 1.0 always maps to permanent slot 0 without uploading or consuming capacity.
        let one = allocBlurWeight(&weights, frac: 1.0)
        #expect(one?.slot == 0 && one?.needsUpload == false)
        #expect(weights.isEmpty)

        // Signed zero normalizes to positive zero and deduplicates.
        let posZero = allocBlurWeight(&weights, frac: 0.0)
        let negZero = allocBlurWeight(&weights, frac: -0.0)
        #expect(posZero?.slot == 1 && posZero?.needsUpload == true)
        #expect(negZero?.slot == 1 && negZero?.needsUpload == false)

        // Repeated fractional weights reuse their slot without re-uploading.
        let half1 = allocBlurWeight(&weights, frac: 0.5)
        let half2 = allocBlurWeight(&weights, frac: 0.5)
        #expect(half1?.slot == 2 && half1?.needsUpload == true)
        #expect(half2?.slot == 2 && half2?.needsUpload == false)

        // Fill the remaining slots up to fxBlurSlots - 1 = 255 distinct fractional weights.
        for i in 3..<fxBlurSlots {
            let frac = Float(i) / Float(fxBlurSlots + 1)
            let got = allocBlurWeight(&weights, frac: frac)
            #expect(got?.slot == i && got?.needsUpload == true)
        }
        #expect(weights.count == fxBlurSlots - 1)

        // Existing weights and 1.0 still succeed when full; a brand-new weight falls back cleanly.
        let oneFull = allocBlurWeight(&weights, frac: 1.0)
        let halfFull = allocBlurWeight(&weights, frac: 0.5)
        #expect(oneFull?.slot == 0 && oneFull?.needsUpload == false)
        #expect(halfFull?.slot == 2 && halfFull?.needsUpload == false)
        #expect(allocBlurWeight(&weights, frac: 0.123456) == nil)
        #expect(weights.count == fxBlurSlots - 1)

        // Clearing for the next frame restores capacity.
        weights.removeAll()
        let reset = allocBlurWeight(&weights, frac: 0.123456)
        #expect(reset?.slot == 1 && reset?.needsUpload == true)
    }

    @Test("Blur pyramid attachments clear on first pass of a frame and load thereafter")
    func blurAttachmentsClearAtTheirFirstPassOfAFrameAndLoadAfter() {
        var cleared: UInt32 = 0
        // One layer's passes: down mips 0...2, then up mips 1, 0.
        for a: UInt32 in [0, 1, 2, 17, 16] {
            #expect(blurLoad(&cleared, attachment: a) == .clear, "attachment \(a) starts the frame cleared")
        }
        // A second layer blurred before the first is drawn keeps what the first wrote.
        for a: UInt32 in [0, 1, 2, 3, 18, 17, 16] {
            let want: FxBlurLoadOp = (a == 3 || a == 18) ? .clear : .load
            #expect(blurLoad(&cleared, attachment: a) == want, "attachment \(a)")
        }
        // `prepare` resets the mask for the next frame.
        cleared = 0
        #expect(blurLoad(&cleared, attachment: 0) == .clear)
    }

    // MARK: - Device Support (`crates/rune-fx/src/support.rs` + `tests.rs`)

    private func supportError(_ result: Result<Void, FxUnsupported>) -> FxUnsupported? {
        switch result {
        case .success: return nil
        case .failure(let err): return err
        }
    }

    @Test("fxSupport requires vertex storage, fragment storage, and at least two storage buffers")
    func supportNeedsVertexAndFragmentStorageAndTwoBuffers() {
        let full = FxDownlevelCapabilities.default
        #expect(supportError(fxSupport(downlevel: full, limits: .default)) == nil)
        #expect(supportError(fxSupport(downlevel: full, limits: .downlevelDefaults)) == nil)

        // WebGL2: no storage buffers in any stage.
        let webgl2 = FxDownlevelCapabilities(flags: [
            .nonPowerOfTwoMipmappedTextures,
            .comparisonSamplers,
            .shaderF16InF32,
            .msl2_1,
        ])
        #expect(supportError(fxSupport(downlevel: webgl2, limits: .downlevelWebGL2Defaults)) == .vertexStorage)

        let empty = FxDownlevelCapabilities(flags: [])
        #expect(supportError(fxSupport(downlevel: empty, limits: .downlevelWebGL2Defaults)) == .vertexStorage)
        #expect(
            supportError(fxSupport(downlevel: full, limits: .downlevelWebGL2Defaults))
                == .storageBuffers(needed: 2, allowed: 0)
        )

        let fragmentOnly = FxDownlevelCapabilities(flags: FxDownlevelFlags.all.subtracting(.vertexStorage))
        #expect(supportError(fxSupport(downlevel: fragmentOnly, limits: .default)) == .vertexStorage)

        let vertexOnly = FxDownlevelCapabilities(flags: FxDownlevelFlags.all.subtracting(.fragmentStorage))
        #expect(supportError(fxSupport(downlevel: vertexOnly, limits: .default)) == .fragmentStorage)

        let one = FxDeviceLimits(maxStorageBuffersPerShaderStage: 1)
        #expect(supportError(fxSupport(downlevel: full, limits: one)) == .storageBuffers(needed: 2, allowed: 1))

        // DisplayGpuAdapter helper and error descriptions.
        #expect(supportError(fxSupport(adapter: DisplayGpuAdapter(backend: .webGL2, device: "WebGL2"))) == .vertexStorage)
        #expect(supportError(fxSupport(adapter: DisplayGpuAdapter(backend: .metal, device: "Apple GPU"))) == nil)
        #expect(FxUnsupported.vertexStorage.description.contains("VERTEX_STORAGE"))
        #expect(FxUnsupported.fragmentStorage.description.contains("FRAGMENT_STORAGE"))
        #expect(FxUnsupported.storageBuffers(needed: 2, allowed: 1).description.contains("max_storage_buffers_per_shader_stage"))
    }

    // MARK: - Boxed MotionSamples, Size Bounds & In-Place Updates (`tests/alloc.rs`, `tests.rs`)

    @Test("MotionSamples stay boxed out of Fx and FxLayer within upstream size bounds")
    func motionSamplesStayOutOfEveryLayer() {
        #expect(MemoryLayout<MotionSamplesBox>.size == MemoryLayout<UnsafeRawPointer>.size)
        #expect(MemoryLayout<Fx>.size <= 168, "Fx is \(MemoryLayout<Fx>.size) bytes")
        #expect(MemoryLayout<FxLayer>.size <= 256, "FxLayer is \(MemoryLayout<FxLayer>.size) bytes")
        #expect(
            2_400 * MemoryLayout<FxLayer>.stride <= 600 * 1024,
            "2,400 FxLayers take \(2_400 * MemoryLayout<FxLayer>.stride) bytes"
        )

        let shape = FxShape.rounded(x: 0, y: 0, w: 64, h: 32, radius: 8)
        var layers: [FxLayer] = []
        layers.reserveCapacity(2_400)
        for i in 0..<2_400 {
            let fx: Fx = switch i % 10 {
            case 0: .glow(GlowParams())
            case 1: .pulse(PulseParams())
            case 2: .electric(ElectricParams())
            case 3: .fire(FireParams())
            case 4: .lens(LensParams())
            case 5: .shimmer(ShimmerParams())
            case 6: .sparkles(SparkleParams())
            case 7: .aurora(AuroraParams())
            case 8: .grain(GrainParams())
            default: .fill(FillParams(.liquidMetal(.chrome())))
            }
            layers.append(fx.on(shape).at(0.5))
        }
        #expect(layers.count == 2_400)
    }

    @Test("In-place boxed MotionSamples updates reuse storage, pack identically, and respect CoW")
    func motionBlurInPlaceSampleUpdatePacksIdenticallyAndRespectsCoW() throws {
        let rest = FxRect(x: 48, y: 24, w: 48, h: 48)
        let shape = FxShape.rounded(x: rest.x, y: rest.y, w: rest.w, h: rest.h, radius: 8)
        let src = FxRect(x: 0, y: 0, w: 160, h: 96)
        let p = MotionBlurParams()
        let s1 = MotionSamples.fromTrack(p, rest: rest, at: 0.05, scale: 1.0) { t in RuneFX.Pose(x: t * 900.0) }
        let s2 = MotionSamples.fromTrack(p, rest: rest, at: 0.15, scale: 1.0) { t in RuneFX.Pose(x: t * 1800.0) }

        var reused = Fx.motionBlur(p, s1).on(shape).source(slot: 0, rect: src).at(0.05)
        let boxID0: ObjectIdentifier? = if case .motionBlur(_, let box) = reused.fx { box.storageIdentity } else { nil }

        // Unique owner: setMotionSamples and updateMotionSamples reuse the exact same heap box!
        reused.setMotionSamples(s2)
        reused.time = 0.15
        let boxID1: ObjectIdentifier? = if case .motionBlur(_, let box) = reused.fx { box.storageIdentity } else { nil }
        #expect(boxID0 != nil && boxID0 == boxID1, "uniquely owned MotionSamplesBox must mutate in place")

        let fresh = Fx.motionBlur(p, s2).on(shape).source(slot: 0, rect: src).at(0.15)
        var packedReused = try #require(reused.pack())
        var packedFresh = try #require(fresh.pack())
        var xfReused: [SIMD4<Float>] = []
        var xfFresh: [SIMD4<Float>] = []
        reused.fillTables(into: &packedReused.inst, data: &xfReused)
        fresh.fillTables(into: &packedFresh.inst, data: &xfFresh)

        #expect(packedReused.kind == packedFresh.kind)
        #expect(packedReused.bounds == packedFresh.bounds)
        #expect(packedReused.inst == packedFresh.inst)
        #expect(xfReused == xfFresh)

        // Steady-state updateFromTrack loop reuses box & xforms storage without changing box identity.
        for frame in 1...30 {
            let now = Float(frame) / 60.0
            reused.updateMotionSamples { samples in
                samples.updateFromTrack(p, rest: rest, at: now, scale: 1.0) { t in RuneFX.Pose(x: t * 1200.0) }
            }
            reused.time = now
            #expect(reused.isAnimating)
            #expect(reused.fx.cost.source)
            #expect(!reused.fx.needsBackdrop)
        }
        let boxID2: ObjectIdentifier? = if case .motionBlur(_, let box) = reused.fx { box.storageIdentity } else { nil }
        #expect(boxID2 == boxID0, "30 steady frames keep the same MotionSamplesBox storage")

        // Value semantics (CoW): copying `reused` isolates future mutations.
        let snapshot = reused
        let snapshotPacked = try #require(snapshot.pack())
        reused.setMotionSamples(s1)
        let boxID3: ObjectIdentifier? = if case .motionBlur(_, let box) = reused.fx { box.storageIdentity } else { nil }
        #expect(boxID3 != boxID0, "shared MotionSamplesBox splits on write")
        #expect(try #require(snapshot.pack()).inst == snapshotPacked.inst)
    }

    // MARK: - Metal GPU Integration Tests

    #if canImport(Metal)
    private func makeTexture(
        device: MTLDevice,
        width: Int,
        height: Int,
        format: MTLPixelFormat,
        usage: MTLTextureUsage = [.renderTarget, .shaderRead]
    ) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = usage
        desc.storageMode = .shared
        return try #require(device.makeTexture(descriptor: desc))
    }

    private func readRGBA8(from tex: MTLTexture) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: tex.width * tex.height * 4)
        tex.getBytes(&bytes, bytesPerRow: tex.width * 4, from: MTLRegionMake2D(0, 0, tex.width, tex.height), mipmapLevel: 0)
        return bytes
    }

    private func makeStripedBackdrop(
        device: MTLDevice,
        width: Int,
        height: Int,
        cell: Int,
        format: MTLPixelFormat = .rgba8Unorm_srgb
    ) throws -> MTLTexture {
        let tex = try makeTexture(device: device, width: width, height: height, format: format, usage: [.shaderRead])
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let at = (y * width + x) * 4
                let bright = (x % cell) < (cell / 2)
                pixels[at + 0] = bright ? 0 : 20
                pixels[at + 1] = bright ? 229 : 20
                pixels[at + 2] = bright ? 255 : 20
                pixels[at + 3] = 255
            }
        }
        pixels.withUnsafeBytes { raw in
            tex.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: width * 4)
        }
        return tex
    }

    private func flatLens(x: Float, y: Float, w: Float, h: Float, frost: Float) -> FxLayer {
        Fx.lens(LensParams(depth: 0.0, magnification: 1.0, frost: frost, shadow: 0.0, rim: 0.0))
            .on(.rounded(x: x, y: y, w: w, h: h, radius: 8.0))
            .at(1.0)
    }

    private func pxRGB(_ rgba: [UInt8], width: Int, x: Int, y: Int) -> [UInt8] {
        let at = (y * width + x) * 4
        return [rgba[at], rgba[at + 1], rgba[at + 2]]
    }

    private func renderLenses(
        device: MTLDevice,
        queue: MTLCommandQueue,
        fx: FxRenderer,
        width: Int,
        height: Int,
        backdrop: MTLTexture,
        layers: [FxLayer],
        format: MTLPixelFormat = .rgba8Unorm_srgb
    ) throws -> ([Bool], [UInt8]) {
        let target = try makeTexture(device: device, width: width, height: height, format: format)
        let stats = fx.prepare(
            frame: FxFrame(viewport: SIMD2<UInt32>(UInt32(width), UInt32(height)), scale: 1.0, layers: layers)
        ).stats
        #expect(Int(stats.drawn) == layers.count)
        let cmd = try #require(queue.makeCommandBuffer())
        var blurred: [Bool] = []
        blurred.reserveCapacity(layers.count)
        for i in 0..<layers.count {
            blurred.append(try fx.blurBackdrop(commandBuffer: cmd, backdrop: backdrop, layer: i))
            let rpd = MTLRenderPassDescriptor()
            rpd.colorAttachments[0].texture = target
            rpd.colorAttachments[0].loadAction = (i == 0) ? .clear : .load
            rpd.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
            rpd.colorAttachments[0].storeAction = .store
            let pass = try #require(cmd.makeRenderCommandEncoder(descriptor: rpd))
            try fx.drawLayer(encoder: pass, format: format, origin: .zero, layer: i)
            pass.endEncoding()
        }
        cmd.commit()
        cmd.waitUntilCompleted()
        #expect(cmd.status == .completed)
        return (blurred, readRGBA8(from: target))
    }

    private func requireMetalDevice(function: String = #function) -> MTLDevice? {
        if let device = MTLCreateSystemDefaultDevice() {
            return device
        }
        if ProcessInfo.processInfo.environment["RUNE_ALLOW_NO_GPU"] == "1" {
            print("skip \(function): no Metal GPU device (RUNE_ALLOW_NO_GPU=1)")
            return nil
        }
        Issue.record("No Metal GPU device available for \(function); set RUNE_ALLOW_NO_GPU=1 to skip GPU tests")
        return nil
    }

    @Test("All MSL shaders compile cleanly via MTLDevice.makeLibrary(source:)")
    func allMSLShadersCompileFromSourceViaMakeLibrary() throws {
        guard let device = requireMetalDevice() else { return }
        for entry in RuneFXShaders.precompileEntries {
            let lib = try device.makeLibrary(source: entry.source, options: nil)
            #expect(lib.functionNames.contains(entry.requiredFunction), "Missing \(entry.requiredFunction) in \(entry.name)")
        }
        // Verify FxRenderer.supported accepts real Metal device and matches init.
        #expect(supportError(FxRenderer.supported(device: device)) == nil)
        _ = try FxRenderer(device: device, pixelFormat: .rgba8Unorm_srgb)
    }

    @Test("Twelve frosted lenses all blur evenly independent of draw order (blur_slots.rs)")
    func twelveFrostedLensesAllBlurTheirBackdrop() throws {
        guard let device = requireMetalDevice(),
              let queue = device.makeCommandQueue() else { return }
        let cols = 4, rows = 3, cell = 64
        let w = (cols + 2) * cell
        let h = (rows + 2) * cell
        let bd = try makeStripedBackdrop(device: device, width: w, height: h, cell: cell)
        let fx = try FxRenderer(device: device, pixelFormat: .rgba8Unorm_srgb)

        var forward: [FxLayer] = []
        for row in 0..<rows {
            for col in 0..<cols {
                forward.append(flatLens(
                    x: Float((col + 1) * cell + 4),
                    y: Float((row + 1) * cell + 4),
                    w: Float(cell - 8),
                    h: Float(cell - 8),
                    frost: 1.0
                ))
            }
        }
        let (blurredFwd, imgFwd) = try renderLenses(device: device, queue: queue, fx: fx, width: w, height: h, backdrop: bd, layers: forward)
        #expect(blurredFwd.allSatisfy { $0 }, "all 12 frosted lenses must build their blur pyramid")

        let first = pxRGB(imgFwd, width: w, x: cell + 40, y: cell + 32)
        #expect(first[1] > 80 && first[2] > 90, "lens 0 blurs cyan into dark half: \(first)")
        for idx in 1..<forward.count {
            let col = idx % cols + 1
            let row = idx / cols + 1
            let sample = pxRGB(imgFwd, width: w, x: col * cell + 40, y: row * cell + 32)
            for c in 0..<3 {
                #expect(abs(Int(sample[c]) - Int(first[c])) <= 4, "lens \(idx) mismatch: \(sample) vs \(first)")
            }
        }

        let reverse = Array(forward.reversed())
        let fxRev = try FxRenderer(device: device, pixelFormat: .rgba8Unorm_srgb)
        let (blurredRev, imgRev) = try renderLenses(device: device, queue: queue, fx: fxRev, width: w, height: h, backdrop: bd, layers: reverse)
        #expect(blurredRev.allSatisfy { $0 })
        let worst = zip(imgFwd, imgRev).map { abs(Int($0) - Int($1)) }.max() ?? 0
        #expect(worst <= 2, "frosting must not depend on draw order (max diff \(worst))")
    }

    @Test("Twenty-four mixed-sigma lenses and fluted glass all blur (blur_slots.rs)")
    func twentyFourMixedSigmaLensesAndFlutedGlassAllBlur() throws {
        guard let device = requireMetalDevice(),
              let queue = device.makeCommandQueue() else { return }
        let cols = 6, rows = 4, cell = 64
        let w = cols * cell, h = rows * cell
        let bd = try makeStripedBackdrop(device: device, width: w, height: h, cell: cell)
        let fx = try FxRenderer(device: device, pixelFormat: .rgba8Unorm_srgb)

        let frosts: [Float] = [
            0.05, 4.0 / 18.0, 0.28, 0.33, 0.39, 8.0 / 18.0,
            0.48, 0.52, 0.56, 0.60, 0.64, 0.68,
            0.72, 0.76, 0.80, 0.84, 16.0 / 18.0, 0.91,
            0.93, 0.95, 0.97, 0.98, 0.99, 1.0,
        ]
        let layers: [FxLayer] = frosts.enumerated().map { i, frost in
            let col = (i % cols) * cell
            let row = (i / cols) * cell
            let shape = FxShape.rounded(x: Float(col + 4), y: Float(row + 4), w: Float(cell - 8), h: Float(cell - 8), radius: 8)
            if i % 3 == 2 {
                return Fx.fill(FillParams(.flutedGlass(FlutedGlassParams(
                    refraction: 0.0,
                    frost: frost,
                    dispersion: 0.0,
                    highlight: 0.0
                )))).on(shape).at(1.0)
            } else {
                return flatLens(x: Float(col + 4), y: Float(row + 4), w: Float(cell - 8), h: Float(cell - 8), frost: frost)
            }
        }

        let (blurred, img) = try renderLenses(device: device, queue: queue, fx: fx, width: w, height: h, backdrop: bd, layers: layers)
        #expect(blurred.allSatisfy { $0 }, "all 24 mixed-sigma layers must blur")
        let last = pxRGB(img, width: w, x: 5 * cell + 40, y: 3 * cell + 32)
        #expect(last[1] > 80 && last[2] > 90, "24th mixed-sigma lens blurs its backdrop: \(last)")
    }

    @Test("Repeated and exact-mip weights exceed 256 lenses without fallback (blur_slots.rs)")
    func repeatedAndExactMipWeightsExceed256LensesWithoutFallback() throws {
        guard let device = requireMetalDevice(),
              let queue = device.makeCommandQueue() else { return }
        let w = 128, h = 128
        let bd = try makeStripedBackdrop(device: device, width: w, height: h, cell: 64)
        let fx = try FxRenderer(device: device, pixelFormat: .rgba8Unorm_srgb)

        let palette: [Float] = [1.0, 0.6, 0.85, 8.0 / 18.0, 16.0 / 18.0]
        let layers: [FxLayer] = (0..<300).map { i in
            flatLens(x: 8, y: 8, w: 48, h: 48, frost: palette[i % palette.count])
        }
        fx.prepare(frame: FxFrame(viewport: SIMD2<UInt32>(UInt32(w), UInt32(h)), scale: 1.0, layers: layers))
        let cmd = try #require(queue.makeCommandBuffer())
        for i in 0..<layers.count {
            let ok = try fx.blurBackdrop(commandBuffer: cmd, backdrop: bd, layer: i)
            #expect(ok, "lens \(i) sharing repeated/exact-mip weights must not exhaust blur slots")
        }
        cmd.commit()
        cmd.waitUntilCompleted()
        #expect(cmd.status == .completed)
    }

    @Test("Distinct fractional weights past 255 fall back gracefully and reset next frame (blur_slots.rs)")
    func distinctWeightsPastBlurSlotsFallBackGracefullyAndResetNextFrame() throws {
        guard let device = requireMetalDevice(),
              let queue = device.makeCommandQueue() else { return }
        let w = 128, h = 128
        let bd = try makeStripedBackdrop(device: device, width: w, height: h, cell: 64)
        let fx = try FxRenderer(device: device, pixelFormat: .rgba8Unorm_srgb)

        let count = 260
        let lo: Float = 4.5 / 18.0
        let hi: Float = 7.5 / 18.0
        let layers: [FxLayer] = (0..<count).map { i in
            let t = Float(i) / Float(count - 1)
            return flatLens(x: 8, y: 8, w: 48, h: 48, frost: lo + (hi - lo) * t)
        }

        for frameIdx in 0..<2 {
            let (blurred, img) = try renderLenses(device: device, queue: queue, fx: fx, width: w, height: h, backdrop: bd, layers: layers)
            let okCount = blurred.filter { $0 }.count
            #expect(okCount == 255, "frame \(frameIdx): first 255 distinct weights fit slots 1...255")
            #expect(blurred[..<255].allSatisfy { $0 })
            #expect(blurred[255...].allSatisfy { !$0 }, "frame \(frameIdx): layers past BLUR_SLOTS fall back cleanly")
            let center = pxRGB(img, width: w, x: 32, y: 32)
            #expect(center.contains { $0 > 20 }, "frame \(frameIdx): fallback layer still renders backdrop: \(center)")
        }
    }

    @Test("Blur pyramid lives only while a frame has a frosted layer (lifecycle.rs)")
    func blurPyramidLivesOnlyWhileFrameHasFrostedLayer() throws {
        guard let device = requireMetalDevice() else { return }
        let fx = try FxRenderer(device: device, pixelFormat: .rgba8Unorm)
        let vp = SIMD2<UInt32>(96, 96)
        let glow = Fx.glow(GlowParams(radius: 10.0, intensity: 0.8))
            .on(.rounded(x: 24, y: 24, w: 48, h: 48, radius: 8)).at(0.5)
        let frosted = Fx.lens(LensParams(frost: 0.6))
            .on(.rounded(x: 16, y: 16, w: 48, h: 48, radius: 12)).at(0.5)
        let zeroSigma = Fx.lens(LensParams(frost: 1.0, frostSigma: 0.0))
            .on(.rounded(x: 16, y: 16, w: 48, h: 48, radius: 12)).at(0.5)

        fx.prepare(frame: FxFrame(viewport: vp, layers: [glow]))
        #expect(!fx.hasBlurPyramid, "no frosted layer, no pyramid")
        fx.prepare(frame: FxFrame(viewport: vp, layers: [zeroSigma]))
        #expect(!fx.hasBlurPyramid, "frostSigma=0 does not allocate pyramid")
        fx.prepare(frame: FxFrame(viewport: vp, layers: [glow, frosted]))
        #expect(fx.hasBlurPyramid)
        fx.prepare(frame: FxFrame(viewport: vp, layers: [glow, frosted]))
        #expect(fx.hasBlurPyramid, "kept while frosted layer stays")
        fx.prepare(frame: FxFrame(viewport: vp, layers: [glow]))
        #expect(!fx.hasBlurPyramid, "freed with the last frosted layer")
        fx.prepare(frame: FxFrame(viewport: vp, layers: []))
        #expect(!fx.hasBlurPyramid)
        fx.prepare(frame: FxFrame(viewport: vp, layers: [frosted]))
        #expect(fx.hasBlurPyramid, "made again when frost comes back")
    }

    @Test("Idle frames submit nothing and prepareWithEncoder draws identically without extra submissions (lifecycle.rs)")
    func idleFramesSubmitNothingAndPrepareWithEncoderMatchesPrepare() throws {
        guard let device = requireMetalDevice(),
              let queue = device.makeCommandQueue() else { return }
        let vp = SIMD2<UInt32>(96, 96)
        let glow = Fx.glow(GlowParams(radius: 10.0, intensity: 0.8))
            .on(.rounded(x: 24, y: 24, w: 48, h: 48, radius: 8)).at(0.5)

        // 1. Idle frames submit nothing.
        let fxIdle = try FxRenderer(device: device, pixelFormat: .rgba8Unorm)
        #expect(fxIdle.uploadStats == nil, "uploadStats is nil before first prepare")
        fxIdle.prepare(frame: FxFrame(viewport: vp, layers: [glow]))
        let first = try #require(fxIdle.uploadStats)
        #expect(first.submits <= 1, "first frame's uploads go in at most one submission")
        for _ in 0..<3 {
            fxIdle.prepare(frame: FxFrame(viewport: vp, layers: []))
        }
        let idle = try #require(fxIdle.uploadStats)
        #expect(idle.writes == first.writes && idle.submits == first.submits, "idle frames perform zero writes/submits")

        // 2. prepareWithEncoder draws pixel-identically to prepare with 0 separate submissions.
        func draw(_ fx: FxRenderer, layers: [FxLayer], intoEncoder: Bool) throws -> [UInt8] {
            let target = try makeTexture(device: device, width: 96, height: 96, format: .rgba8Unorm)
            let cmd = try #require(queue.makeCommandBuffer())
            let stats = intoEncoder
                ? fx.prepareWithEncoder(commandBuffer: cmd, frame: FxFrame(viewport: vp, layers: layers)).stats
                : fx.prepare(frame: FxFrame(viewport: vp, layers: layers)).stats
            #expect(Int(stats.drawn) == layers.count)
            let rpd = MTLRenderPassDescriptor()
            rpd.colorAttachments[0].texture = target
            rpd.colorAttachments[0].loadAction = .clear
            rpd.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
            rpd.colorAttachments[0].storeAction = .store
            let pass = try #require(cmd.makeRenderCommandEncoder(descriptor: rpd))
            try fx.drawAll(encoder: pass, layers: layers)
            pass.endEncoding()
            cmd.commit()
            cmd.waitUntilCompleted()
            #expect(cmd.status == .completed)
            return readRGBA8(from: target)
        }

        let queued = try FxRenderer(device: device, pixelFormat: .rgba8Unorm)
        let want = try draw(queued, layers: [glow], intoEncoder: false)
        #expect(want.indices.contains { $0 % 4 < 3 && want[$0] > 8 }, "glow drew something")

        let fxEnc = try FxRenderer(device: device, pixelFormat: .rgba8Unorm)
        for n in 0..<3 {
            let got = try draw(fxEnc, layers: [glow], intoEncoder: true)
            #expect(got == want, "frame \(n) drew differently from prepare()")
        }
        let stats = try #require(fxEnc.uploadStats)
        #expect(stats.submits == 0, "no upload submission besides the frame's own")
        #expect(stats.writes >= 3, "each frame uploaded its layer: \(stats)")
        #expect(stats.direct == stats.writes || stats.flushes >= 3)
    }

    @Test("Layers blurred before any is drawn keep their own frost (lifecycle.rs)")
    func layersBlurredBeforeAnyIsDrawnKeepTheirOwnFrost() throws {
        guard let device = requireMetalDevice(),
              let queue = device.makeCommandQueue() else { return }
        let w = 384, h = 128, cell = 64
        let bd = try makeStripedBackdrop(device: device, width: w, height: h, cell: cell, format: .rgba8Unorm)
        let layers = [
            flatLens(x: 4.0 + Float(cell) * 0.5, y: 36.0, w: 56.0, h: 56.0, frost: 1.0),
            flatLens(x: 4.0 + Float(cell) * 4.5, y: 36.0, w: 56.0, h: 56.0, frost: 1.0),
        ]

        func run(blurAllFirst: Bool) throws -> [UInt8] {
            let fx = try FxRenderer(device: device, pixelFormat: .rgba8Unorm)
            let target = try makeTexture(device: device, width: w, height: h, format: .rgba8Unorm)
            fx.prepare(frame: FxFrame(viewport: SIMD2<UInt32>(UInt32(w), UInt32(h)), scale: 1.0, layers: layers))
            let cmd = try #require(queue.makeCommandBuffer())
            if blurAllFirst {
                for i in 0..<layers.count {
                    #expect(try fx.blurBackdrop(commandBuffer: cmd, backdrop: bd, layer: i))
                }
            }
            for i in 0..<layers.count {
                if !blurAllFirst {
                    #expect(try fx.blurBackdrop(commandBuffer: cmd, backdrop: bd, layer: i))
                }
                let rpd = MTLRenderPassDescriptor()
                rpd.colorAttachments[0].texture = target
                rpd.colorAttachments[0].loadAction = (i == 0) ? .clear : .load
                rpd.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
                rpd.colorAttachments[0].storeAction = .store
                let pass = try #require(cmd.makeRenderCommandEncoder(descriptor: rpd))
                try fx.drawLayer(encoder: pass, format: .rgba8Unorm, origin: .zero, layer: i)
                pass.endEncoding()
            }
            cmd.commit()
            cmd.waitUntilCompleted()
            #expect(cmd.status == .completed)
            return readRGBA8(from: target)
        }

        let interleaved = try run(blurAllFirst: false)
        let batched = try run(blurAllFirst: true)
        let worst = zip(interleaved, batched).map { abs(Int($0) - Int($1)) }.max() ?? 0
        #expect(worst <= 2, "first lens lost its frost to second's blur (max channel diff \(worst))")
    }

    @Test("Motion blur shutter and directional render trails consistently and match in-place updates (motion_blur.rs)")
    func motionBlurShutterAndDirectionalRenderTrailsConsistently() throws {
        guard let device = requireMetalDevice(),
              let queue = device.makeCommandQueue() else { return }
        let w = 160, h = 96
        let src = try makeTexture(device: device, width: w, height: h, format: .rgba8Unorm_srgb, usage: [.shaderRead])
        var srcPixels = [UInt8](repeating: 0, count: w * h * 4)
        for y in 24..<72 {
            for x in 48..<96 {
                let at = (y * w + x) * 4
                srcPixels[at + 0] = 255
                srcPixels[at + 1] = 136
                srcPixels[at + 2] = 40
                srcPixels[at + 3] = 255
            }
        }
        srcPixels.withUnsafeBytes { raw in
            src.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: w * 4)
        }

        let fx = try FxRenderer(device: device, pixelFormat: .rgba8Unorm_srgb)
        let rest = FxRect(x: 48, y: 24, w: 48, h: 48)
        let srcRect = FxRect(x: 0, y: 0, w: Float(w), h: Float(h))
        func track(_ t: Float) -> RuneFX.Pose { RuneFX.Pose(x: (t - 0.1) * 1800.0) }

        func renderMotion(_ layer: FxLayer) throws -> [UInt8] {
            let target = try makeTexture(device: device, width: w, height: h, format: .rgba8Unorm_srgb)
            let stats = fx.prepare(
                frame: FxFrame(viewport: SIMD2<UInt32>(UInt32(w), UInt32(h)), scale: 1.0, layers: [layer], sources: [src])
            ).stats
            #expect(stats.drawn == 1)
            let cmd = try #require(queue.makeCommandBuffer())
            let rpd = MTLRenderPassDescriptor()
            rpd.colorAttachments[0].texture = target
            rpd.colorAttachments[0].loadAction = .clear
            rpd.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
            rpd.colorAttachments[0].storeAction = .store
            let pass = try #require(cmd.makeRenderCommandEncoder(descriptor: rpd))
            try fx.drawLayer(encoder: pass, format: .rgba8Unorm_srgb, origin: .zero, layer: 0)
            pass.endEncoding()
            cmd.commit()
            cmd.waitUntilCompleted()
            #expect(cmd.status == .completed)
            return readRGBA8(from: target)
        }

        for mode in [BlurMode.shutter, .directional] {
            let p = MotionBlurParams(mode: mode, shutterAngle: 180.0)
            let s = MotionSamples.fromTrack(p, rest: rest, at: 0.1, scale: 1.0, track: track)
            #expect(s.isMoving && s.count > 4)
            let layer = Fx.motionBlur(p, s)
                .on(.rounded(x: rest.x, y: rest.y, w: rest.w, h: rest.h, radius: 8.0))
                .source(slot: 0, rect: srcRect)
                .at(0.1)
            let pixels = try renderMotion(layer)
            var lit = 0
            for i in stride(from: 3, to: pixels.count, by: 4) where pixels[i] > 0 {
                lit += 1
            }
            let restArea = 48 * 48
            #expect(lit > restArea, "\(mode) trail must extend beyond rest rect (\(lit) <= \(restArea))")

            let s0 = MotionSamples.fromTrack(p, rest: rest, at: 0.0, scale: 1.0) { _ in RuneFX.Pose() }
            var reused = Fx.motionBlur(p, s0)
                .on(.rounded(x: rest.x, y: rest.y, w: rest.w, h: rest.h, radius: 8.0))
                .source(slot: 0, rect: srcRect)
                .at(0.1)
            reused.setMotionSamples(s)
            let pixelsReused = try renderMotion(reused)
            #expect(pixels == pixelsReused, "\(mode) in-place boxed sample update must render identically")
        }
    }

    // MARK: - Runtime + MetalRenderer + FxRenderer Integration (`in_layer.rs`, `blur_slots.rs`)

    private struct EmptyState {}

    private func box() -> El<EmptyState> { el() }

    private func renderScene(
        device: MTLDevice,
        width: Float,
        height: Float,
        scale: Float = 1.0,
        srgb: Bool = false,
        formatsOut: inout [MTLPixelFormat],
        blurredOut: inout [Bool],
        effectForMark: @escaping (UInt32) -> Fx,
        view: @escaping () -> El<EmptyState>
    ) throws -> Frame {
        let ui = try MetalRenderer(device: device)
        let fxComp = try FxRenderer(device: device, pixelFormat: .rgba8Unorm_srgb, options: FxOptions(dither: false, srgbBlend: srgb))
        fxComp.addFormat(.bgra8Unorm)
        fxComp.addFormat(.bgra8Unorm_srgb)
        fxComp.addFormat(.rgba8Unorm)
        fxComp.addFormat(.rgba8Unorm_srgb)
        fxComp.addFormat(.rgba16Float)
        fxComp.setSrgbBlend(srgb)

        let rt = Runtime<EmptyState>(state: EmptyState(), viewport: Vec2(width, height), pixelScale: scale) { _, _ in view() }
        rt.setSrgbBlend(srgb)
        let rf = rt.renderFrame(at: 0)
        fxComp.setFadeStops(rf.fadeStops)

        let effectInstances: [RenderInstance] = rf.instances.filter { $0.params.y == KIND_EFFECT }
        let layers: [FxLayer] = effectInstances.map { inst in
            let k = max(inst.params.w, 1.0)
            let r = max(max(abs(inst.radii.x), abs(inst.radii.y)), max(abs(inst.radii.z), abs(inst.radii.w))) / k
            let mark = UInt32(inst.params.x)
            return effectForMark(mark)
                .on(.rounded(x: inst.rect.x / k, y: inst.rect.y / k, w: inst.rect.z / k, h: inst.rect.w / k, radius: r))
                .at(1.0)
                .opacity(inst.fill.w)
        }
        let slots: [FxSlot] = effectInstances.map { inst in
            FxSlot(scale: max(inst.params.w, 1.0), clip: inst.clip, fade: inst.fade)
        }
        let vp = SIMD2<UInt32>(UInt32(rf.width), UInt32(rf.height))
        fxComp.prepare(frame: FxFrame(viewport: vp, scale: 1.0, layers: layers), slots: slots)

        var seenFormats: [MTLPixelFormat] = []
        var seenBlurred: [Bool] = []
        let out = try ui.renderOffscreen(rf, backdropHook: { phase, site in
            let layerIdx = Int(site.index)
            guard layerIdx < layers.count else { return }
            switch phase {
            case .backdrop(let cb):
                if let bd = site.backdrop {
                    let ok = (try? fxComp.blurBackdrop(commandBuffer: cb, backdrop: bd, layer: layerIdx)) ?? false
                    seenBlurred.append(ok)
                }
            case .draw(let enc):
                seenFormats.append(site.pixelFormat)
                try? fxComp.drawLayer(encoder: enc, format: site.pixelFormat, origin: site.origin, layer: layerIdx)
            }
        })
        formatsOut = seenFormats
        blurredOut = seenBlurred
        return out
    }

    @Test("Lens veil mixes tint under rim light and scales with presence (in_layer.rs)")
    func lensVeilMixesTintUnderRimLightAndScalesWithPresence() throws {
        guard let device = requireMetalDevice() else { return }

        func scene() -> El<EmptyState> {
            box().size(96, 96)
                .bg(Color.hex("#e8f4ff")!)
                .child(box().absolute(x: 16, y: 16).size(64, 64).rounded(16).effect(1).effectBackdrop(true))
        }

        func veilLens(_ veil: Float, presence: Float) -> Fx {
            Fx.lens(LensParams(
                depth: 0.0,
                magnification: 1.0,
                presence: presence,
                shadow: 0.0,
                rim: 1.6,
                tint: rgb(0x18181b),
                veil: veil
            ))
        }

        for srgb in [false, true] {
            var f: [MTLPixelFormat] = []
            var b: [Bool] = []
            let base = try renderScene(device: device, width: 96, height: 96, srgb: srgb, formatsOut: &f, blurredOut: &b, effectForMark: { _ in veilLens(0.0, presence: 1.0) }, view: scene)
            let mid = try renderScene(device: device, width: 96, height: 96, srgb: srgb, formatsOut: &f, blurredOut: &b, effectForMark: { _ in veilLens(0.6, presence: 1.0) }, view: scene)
            let full = try renderScene(device: device, width: 96, height: 96, srgb: srgb, formatsOut: &f, blurredOut: &b, effectForMark: { _ in veilLens(1.0, presence: 1.0) }, view: scene)
            let absent = try renderScene(device: device, width: 96, height: 96, srgb: srgb, formatsOut: &f, blurredOut: &b, effectForMark: { _ in veilLens(0.6, presence: 0.0) }, view: scene)
            let defLens = try renderScene(device: device, width: 96, height: 96, srgb: srgb, formatsOut: &f, blurredOut: &b, effectForMark: { _ in
                Fx.lens(LensParams(depth: 0.0, magnification: 1.0, shadow: 0.0, rim: 1.6, tint: rgb(0x18181b)))
            }, view: scene)

            #expect(base.rgba == defLens.rgba, "srgb=\(srgb): default veil=0 must draw bit-identically")

            let p0 = base.pixel(x: 48, y: 48)
            let p60 = mid.pixel(x: 48, y: 48)
            let p100 = full.pixel(x: 48, y: 48)
            #expect(Int(p0.x) > Int(p60.x) + 40 && Int(p60.x) > Int(p100.x) + 40, "srgb=\(srgb): interior darkens monotonically")
            #expect(p100.x <= 40 && p100.y <= 40 && p100.z <= 45, "srgb=\(srgb): veil=1 reaches #18181b: \(p100)")

            // Rim light sits above the veil: lit top rim stays distinctly brighter than dark body.
            let rimPx = full.pixel(x: 48, y: 17)
            #expect(
                Int(rimPx.x) > Int(p100.x) + 45 && Int(rimPx.y) > Int(p100.y) + 45 && Int(rimPx.z) > Int(p100.z) + 45,
                "srgb=\(srgb): specular rim visible over veil=1: rim=\(rimPx) body=\(p100)"
            )

            // At presence = 0, veil does not paint over #e8f4ff (232, 244, 255).
            let pAbs = absent.pixel(x: 48, y: 48)
            #expect(
                abs(Int(pAbs.x) - 0xe8) <= 3 && abs(Int(pAbs.y) - 0xf4) <= 3 && abs(Int(pAbs.z) - 0xff) <= 3,
                "srgb=\(srgb): presence=0 suppresses veil: \(pAbs)"
            )
        }
    }

    @Test("Lens frostSigma widens blur monotonically above 18 pt at 2x scale (in_layer.rs)")
    func lensFrostSigmaWidensBlurMonotonicallyAbove18Pt() throws {
        guard let device = requireMetalDevice() else { return }

        func wideStep() -> El<EmptyState> {
            box().size(96, 96)
                .bg(Color.hex("#202020")!)
                .child(box().absolute(x: 0, y: 0).size(48, 96).bg(Color.hex("#00e5ff")!))
                .child(box().absolute(x: 8, y: 8).size(80, 80).effect(1).effectBackdrop(true))
        }

        func sigmaLens(_ sigma: Float) -> Fx {
            Fx.lens(LensParams(depth: 0.0, magnification: 1.0, frost: 1.0, shadow: 0.0, rim: 0.0, frostSigma: sigma))
        }

        var f: [MTLPixelFormat] = []
        var b: [Bool] = []
        let s0 = try renderScene(device: device, width: 96, height: 96, scale: 2.0, formatsOut: &f, blurredOut: &b, effectForMark: { _ in sigmaLens(0.0) }, view: wideStep)
        let s6 = try renderScene(device: device, width: 96, height: 96, scale: 2.0, formatsOut: &f, blurredOut: &b, effectForMark: { _ in sigmaLens(6.0) }, view: wideStep)
        let s18 = try renderScene(device: device, width: 96, height: 96, scale: 2.0, formatsOut: &f, blurredOut: &b, effectForMark: { _ in sigmaLens(18.0) }, view: wideStep)
        let s18Def = try renderScene(device: device, width: 96, height: 96, scale: 2.0, formatsOut: &f, blurredOut: &b, effectForMark: { _ in
            Fx.lens(LensParams(depth: 0.0, magnification: 1.0, frost: 1.0, shadow: 0.0, rim: 0.0))
        }, view: wideStep)
        let s32 = try renderScene(device: device, width: 96, height: 96, scale: 2.0, formatsOut: &f, blurredOut: &b, effectForMark: { _ in sigmaLens(32.0) }, view: wideStep)

        #expect(s18.rgba == s18Def.rgba, "default frostSigma must match explicit 18.0 pt bit-identically")

        let sharp = s0.pixel(x: 104, y: 96)
        #expect(abs(Int(sharp.x) - 32) <= 4 && abs(Int(sharp.z) - 32) <= 4, "frostSigma=0 stays sharp: \(sharp)")

        let p6 = s6.pixel(x: 136, y: 96)
        let p18 = s18.pixel(x: 136, y: 96)
        let p32 = s32.pixel(x: 136, y: 96)
        #expect(
            Int(p6.z) + 8 < Int(p18.z) && Int(p18.z) + 8 < Int(p32.z),
            "cyan spread at 20pt past step grows monotonically: 6pt=\(p6), 18pt=\(p18), 32pt=\(p32)"
        )
    }

    @Test("Self-fading glass with effectAppliesOpacity samples real backdrop while fading ancestor stays Backdrop Root (in_layer.rs)")
    func selfFadingFrostedGlassSamplesRealBackdropWhileFadingAncestorStaysBackdropRoot() throws {
        guard let device = requireMetalDevice() else { return }

        let frostedFx: (UInt32) -> Fx = { _ in
            Fx.lens(LensParams(depth: 0.0, magnification: 1.0, frost: 0.85, shadow: 0.0, rim: 0.0))
        }

        // 1. Self-fading glass with effectAppliesOpacity(true): draws in frame pass (no rgba16Float layer), blurs real cyan.
        var selfFormats: [MTLPixelFormat] = []
        var b: [Bool] = []
        let selfFaded = try renderScene(device: device, width: 96, height: 96, formatsOut: &selfFormats, blurredOut: &b, effectForMark: frostedFx) {
            box().size(96, 96).bg(Color.hex("#202020")!)
                .child(box().absolute(x: 0, y: 0).size(48, 96).bg(Color.hex("#00e5ff")!))
                .child(
                    box().absolute(x: 16, y: 16).size(64, 64).opacity(0.5)
                        .effect(1).effectBackdrop(true).effectAppliesOpacity(true)
                        .child(box().absolute(x: 48, y: 48).size(10, 10).bg(Color.hex("#ffffff")!))
                )
        }
        #expect(!selfFormats.contains(.rgba16Float), "self-fading glass must draw in frame pass: \(selfFormats)")
        let blurred = selfFaded.pixel(x: 54, y: 48)
        #expect(blurred.y > 42 && blurred.z > 48, "self-fading glass blurs real cyan backdrop: \(blurred)")

        // 2. Fading ancestor with empty layer: Backdrop Root (rgba16Float), no outer cyan bleed.
        var ancFormats: [MTLPixelFormat] = []
        let ancFaded = try renderScene(device: device, width: 96, height: 96, formatsOut: &ancFormats, blurredOut: &b, effectForMark: frostedFx) {
            box().size(96, 96).bg(Color.hex("#202020")!)
                .child(box().absolute(x: 0, y: 0).size(48, 96).bg(Color.hex("#00e5ff")!))
                .child(
                    box().absolute(x: 16, y: 16).size(64, 64).opacity(0.5)
                        .child(box().absolute(x: 0, y: 0).size(64, 64).effect(1).effectBackdrop(true).effectAppliesOpacity(true))
                )
        }
        #expect(ancFormats.contains(.rgba16Float), "fading ancestor must keep an rgba16Float Backdrop Root layer: \(ancFormats)")
        let isolated = ancFaded.pixel(x: 54, y: 48)
        #expect(isolated.y <= 38 && isolated.z <= 38, "fading ancestor stays Backdrop Root: \(isolated)")

        // 3. Self-fading glass child inside a fading ancestor that drew its own cyan stripe: blurs ancestor's stripe.
        var nestedFormats: [MTLPixelFormat] = []
        let nested = try renderScene(device: device, width: 96, height: 96, formatsOut: &nestedFormats, blurredOut: &b, effectForMark: frostedFx) {
            box().size(96, 96).bg(Color.hex("#202020")!)
                .child(
                    box().absolute(x: 16, y: 16).size(64, 64).opacity(0.5)
                        .child(box().absolute(x: 0, y: 0).size(32, 64).bg(Color.hex("#00e5ff")!))
                        .child(box().absolute(x: 0, y: 0).size(64, 64).effect(1).effectBackdrop(true).effectAppliesOpacity(true).opacity(0.5))
                )
        }
        let nestedPx = nested.pixel(x: 52, y: 48)
        #expect(nestedPx.y > 38 && nestedPx.z > 42, "self-fading glass child blurs ancestor's stripe: \(nestedPx)")
    }

    @Test("Twelve frosted lenses through drawWithBackdrop all blur evenly (blur_slots.rs)")
    func twelveFrostedLensesThroughDrawWithBackdrop() throws {
        guard let device = requireMetalDevice() else { return }
        let cols = 4, rows = 3
        let cell: Float = 64.0
        let w = Float(cols + 2) * cell
        let h = Float(rows + 2) * cell

        var formats: [MTLPixelFormat] = []
        var blurred: [Bool] = []
        let out = try renderScene(
            device: device,
            width: w,
            height: h,
            formatsOut: &formats,
            blurredOut: &blurred,
            effectForMark: { _ in
                Fx.lens(LensParams(depth: 0.0, magnification: 1.0, frost: 1.0, shadow: 0.0, rim: 0.0))
            }
        ) {
            var root = box().size(w, h).bg(Color.hex("#141414")!)
            for col in 0..<(cols + 2) {
                root = root.child(
                    box().absolute(x: Float(col) * cell, y: 0).size(cell * 0.5, h).bg(Color.hex("#00e5ff")!)
                )
            }
            var mark: UInt64 = 1
            for row in 0..<rows {
                for col in 0..<cols {
                    root = root.child(
                        box().absolute(x: Float(col + 1) * cell + 4.0, y: Float(row + 1) * cell + 4.0)
                            .size(cell - 8.0, cell - 8.0)
                            .rounded(8.0)
                            .effect(mark)
                            .effectBackdrop(true)
                    )
                    mark += 1
                }
            }
            return root
        }

        #expect(blurred.count == 12)
        #expect(blurred.allSatisfy { $0 }, "all 12 drawWithBackdrop lenses must build blur pyramids")
        let first = out.pixel(x: 64 + 40, y: 64 + 32)
        #expect(first.y > 80 && first.z > 90, "first lens blurs cyan into dark half: \(first)")
        for idx in 1..<12 {
            let col = idx % cols + 1
            let row = idx / cols + 1
            let sample = out.pixel(x: col * 64 + 40, y: row * 64 + 32)
            let dr = abs(Int(sample.x) - Int(first.x))
            let dg = abs(Int(sample.y) - Int(first.y))
            let db = abs(Int(sample.z) - Int(first.z))
            #expect(dr <= 4 && dg <= 4 && db <= 4, "lens \(idx) mismatch: \(sample) vs \(first)")
        }
    }

    @Test("Explicit scroll-fade stops clip effect slots via setFadeStops and clip_alpha_stops (common.wgsl)")
    func explicitScrollFadeStopsClipEffectSlotOnMetal() throws {
        guard let device = requireMetalDevice(),
              let queue = device.makeCommandQueue() else { return }

        func packStops(_ s0: (Float, Float), _ s1: (Float, Float), _ s2: (Float, Float)) -> SIMD2<Float> {
            func q(_ v: Float) -> UInt32 { UInt32(min(max((v * 200.0).rounded(), 0.0), 200.0)) }
            let lo = q(s0.0) | (q(s0.1) << 8) | (q(s1.0) << 16)
            let hi = q(s1.1) | (q(s2.0) << 8) | (q(s2.1) << 16)
            return SIMD2<Float>(Float(lo), Float(hi))
        }

        let fx = try FxRenderer(device: device, pixelFormat: .rgba8Unorm)
        let layer = Fx.fill(FillParams(.plastic(PlasticParams(color: rgb(0xffffff), roughness: 1.0))))
            .on(.rounded(x: 0, y: 0, w: 64, h: 64, radius: 0))
        // Left edge fade width = 32 px (IEEE-754 f16 bit pattern 0x5000 in fade.x), bit 7 (0x80) set on edge 0 in fade.z -> stops curve.
        let fadeX: UInt32 = 0x5000
        let slot = FxSlot().clip(SIMD4<Float>(8, 0, 64, 64), fade: SIMD4<UInt32>(fadeX, 0, 0x80, 0))

        func renderAlpha(stops: SIMD2<Float>) throws -> UInt8 {
            let target = try makeTexture(device: device, width: 64, height: 64, format: .rgba8Unorm)
            fx.setFadeStops(stops)
            fx.prepare(frame: FxFrame(viewport: SIMD2<UInt32>(64, 64), scale: 1.0, layers: [layer]), slots: [slot])
            let cmd = try #require(queue.makeCommandBuffer())
            let rpd = MTLRenderPassDescriptor()
            rpd.colorAttachments[0].texture = target
            rpd.colorAttachments[0].loadAction = .clear
            rpd.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
            rpd.colorAttachments[0].storeAction = .store
            let enc = try #require(cmd.makeRenderCommandEncoder(descriptor: rpd))
            try fx.drawLayer(encoder: enc, format: .rgba8Unorm, origin: .zero, layer: 0)
            enc.endEncoding()
            cmd.commit()
            cmd.waitUntilCompleted()
            let bytes = readRGBA8(from: target)
            // Sample at x = 24 (16 px into the 32 px fade band -> x_norm = 0.5).
            return bytes[(32 * 64 + 24) * 4 + 3]
        }

        let highCurve = packStops((0.2, 0.8), (0.5, 0.85), (0.8, 0.95))
        let lowCurve = packStops((0.2, 0.05), (0.5, 0.15), (0.8, 0.25))
        let aHigh = try renderAlpha(stops: highCurve)
        let aLow = try renderAlpha(stops: lowCurve)
        #expect(aHigh > 195 && aHigh < 235, "high stop curve at t=0.5 should be ~0.85 (~217), got \(aHigh)")
        #expect(aLow > 25 && aLow < 55, "low stop curve at t=0.5 should be ~0.15 (~38), got \(aLow)")

        // Verify setFadeStops takes effect at the next prepare (not before).
        let targetBeforePrepare = try makeTexture(device: device, width: 64, height: 64, format: .rgba8Unorm)
        fx.setFadeStops(highCurve) // NOT prepared yet -> should still draw with lowCurve!
        let cmd = try #require(queue.makeCommandBuffer())
        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = targetBeforePrepare
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        rpd.colorAttachments[0].storeAction = .store
        let enc = try #require(cmd.makeRenderCommandEncoder(descriptor: rpd))
        try fx.drawLayer(encoder: enc, format: .rgba8Unorm, origin: .zero, layer: 0)
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        let beforeBytes = readRGBA8(from: targetBeforePrepare)
        #expect(beforeBytes[(32 * 64 + 24) * 4 + 3] == aLow, "setFadeStops must take effect at the next prepare")
    }
    #endif

    // MARK: - OpenGL Shader Parity (`common.glsl`, `distort.frag`, `FxGLRenderer`)

    #if canImport(CRuneGL) && canImport(CRuneOffscreenGL)
    @MainActor
    @Test("OpenGL distort.frag veil, common.glsl clip_alpha_stops, and idle blur pyramid free match Metal")
    func openGLVeilFadeStopsAndIdlePyramidFree() throws {
        let context = try OffscreenGLContext()
        defer { context.close() }
        let gl = try FxGLRenderer(resolve: OffscreenGLContext.resolve)
        defer { gl.close() }
        try gl.warmAll()

        // 1. GLSL distort.frag lens veil darkens bright backdrop toward dark tint under rim.
        var message = [CChar](repeating: 0, count: 512)
        let device = try #require(rune_gl_pass_open(OffscreenGLContext.resolve, &message, message.count))
        defer { rune_gl_pass_close(device) }

        let w = 64, h = 64
        var bdPixels = [UInt8](repeating: 0, count: w * h * 4)
        for i in stride(from: 0, to: bdPixels.count, by: 4) {
            bdPixels[i + 0] = 0xe8
            bdPixels[i + 1] = 0xf4
            bdPixels[i + 2] = 0xff
            bdPixels[i + 3] = 255
        }
        let bdTex = rune_gl_pass_texture(device, RuneGLPassRGBA8, Int32(w), Int32(h), bdPixels, 1, &message, message.count)
        try #require(bdTex != 0)
        defer { rune_gl_pass_delete_texture(device, bdTex) }

        let shape = FxShape.rounded(x: 8, y: 8, w: 48, h: 48, radius: 12)
        let clearLens = Fx.lens(LensParams(depth: 0, magnification: 1, shadow: 0, rim: 1.6, tint: rgb(0x18181b), veil: 0.0)).on(shape)
        let veiledLens = Fx.lens(LensParams(depth: 0, magnification: 1, shadow: 0, rim: 1.6, tint: rgb(0x18181b), veil: 0.9)).on(shape)
        let clearImg = try gl.renderOffscreen(viewport: SIMD2(UInt32(w), UInt32(h)), layers: [clearLens], backdrop: bdTex)
        let veiledImg = try gl.renderOffscreen(viewport: SIMD2(UInt32(w), UInt32(h)), layers: [veiledLens], backdrop: bdTex)
        #expect(Int(clearImg.pixel(x: 32, y: 32).x) > Int(veiledImg.pixel(x: 32, y: 32).x) + 120)

        // 2. GLSL idle blur pyramid allocation & release.
        let frosted = Fx.lens(LensParams(depth: 0, magnification: 1, frost: 0.8, shadow: 0, rim: 0)).on(shape)
        _ = try gl.renderOffscreen(viewport: SIMD2(UInt32(w), UInt32(h)), layers: [frosted], backdrop: bdTex)
        #expect(gl.hasBlurPyramid)
        _ = try gl.renderOffscreen(viewport: SIMD2(UInt32(w), UInt32(h)), layers: [clearLens], backdrop: bdTex)
        #expect(!gl.hasBlurPyramid, "GL blur pyramid should free on next non-frosted frame")

        // 3. GLSL common.glsl clip_alpha_stops via setFadeStops.
        func packStops(_ s0: (Float, Float), _ s1: (Float, Float), _ s2: (Float, Float)) -> SIMD2<Float> {
            func q(_ v: Float) -> UInt32 { UInt32(min(max((v * 200.0).rounded(), 0.0), 200.0)) }
            let lo = q(s0.0) | (q(s0.1) << 8) | (q(s1.0) << 16)
            let hi = q(s1.1) | (q(s2.0) << 8) | (q(s2.1) << 16)
            return SIMD2<Float>(Float(lo), Float(hi))
        }
        let solid = Fx.fill(FillParams(.plastic(PlasticParams(color: rgb(0xffffff), roughness: 1.0))))
            .on(.rounded(x: 0, y: 0, w: 64, h: 64, radius: 0))
        let fadeSlot = FxSlot().clip(SIMD4<Float>(8, 0, 64, 64), fade: SIMD4<UInt32>(0x5000, 0, 0x80, 0))
        gl.setFadeStops(packStops((0.2, 0.8), (0.5, 0.85), (0.8, 0.95)))
        let glHigh = try gl.renderOffscreen(viewport: SIMD2(64, 64), layers: [solid], slots: [fadeSlot])
        gl.setFadeStops(packStops((0.2, 0.05), (0.5, 0.15), (0.8, 0.25)))
        let glLow = try gl.renderOffscreen(viewport: SIMD2(64, 64), layers: [solid], slots: [fadeSlot])
        let aHigh = glHigh.pixel(x: 24, y: 32).w
        let aLow = glLow.pixel(x: 24, y: 32).w
        #expect(aHigh > 195 && aHigh < 235, "GL high stop curve at t=0.5: \(aHigh)")
        #expect(aLow > 25 && aLow < 55, "GL low stop curve at t=0.5: \(aLow)")
    }
    #endif
}
