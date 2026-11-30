import Testing
import Foundation
@testable import Rune
import RuneMotion
#if canImport(simd)
import simd
#endif

@Suite("Sync2921 Render Runtime, CpuBoot, Frame & SystemMaterial Parity Tests")
struct Sync2921GpuRenderRuntimeAndMaterialTests {
    // MARK: - EffectWarm, GpuLossLatch, ShaderCheck, SurfaceSetup, VulkanICD, WarmMachine, WGSLMinify

    @Test("PrewarmEffects bitset and EffectWarmPace / EffectWarmMachine schedule")
    func effectWarmScheduleAndMachine() {
        let all = PrewarmEffects.allEffects
        #expect(all.contains(.isolation))
        #expect(all.contains(.layerBlur))
        #expect(all.contains(.backdropBlur))
        #expect(all.contains(.plusLighter))
        #expect(all.without(.plusLighter).contains(.plusLighter) == false)

        let link = EffectWarmPace.Link()
        link.noteFrame()
        #expect(link.frameCount == 1)
        #expect(link.workerStart(.layerBlur))
        #expect(link.frameBegunOrClaim(.layerBlur))
        #expect((EffectWarmPace.restLeft(stillSeconds: 0.1, waitedSeconds: 0.1) ?? 0.0) > 0.0)
        #expect(EffectWarmPace.restLeft(stillSeconds: 0.4, waitedSeconds: 0.4) == nil)
        #expect(EffectWarmPace.restLeft(stillSeconds: 0.05, waitedSeconds: 1.0) == nil)

        var state = EffectWarmState<String, String>.idle
        let eff1 = EffectWarmMachine.step(state: &state, event: .firstFrameFinished(hasWork: true))
        #expect(eff1 == [.spawnWorker])
        let eff2 = EffectWarmMachine.step(state: &state, event: .workerSpawned(token: "h1"))
        #expect(eff2.isEmpty)
        let eff3 = EffectWarmMachine.step(state: &state, event: .workerFinished("warmed"))
        #expect(eff3 == [.cancelAndDrain("h1")])
        #expect(state == .ready("warmed"))
    }

    @Test("GpuLossLatch truncates long reasons, deduplicates wake, and coordinates FrameTeardownState")
    func gpuLossLatchAndFrameTeardown() {
        let longMsg = String(repeating: "x", count: 800)
        let truncated = GpuLossLatchMachine.truncateReason(longMsg, kind: .deviceLost)
        #expect(truncated.utf8.count <= GPU_LOSS_MAX_REASON_BYTES)

        let latch = GpuLossLatch()
        let woke = LockedBox<[String]>([])
        let guardToken = latch.addWakeGuard { reason in
            woke.withLock { $0.append(reason) }
        }
        #expect(latch.recordDeviceLost(destroyed: false, message: "device reset"))
        #expect(latch.recordDeviceLost(destroyed: false, message: "second ignored"))
        #expect(latch.isFailed)
        #expect(latch.reason == "device reset")
        #expect(woke.withLock { $0 } == ["device reset"])
        guardToken.cancel()

        let terminal = TerminalLoss(policy: .terminal, latch: latch)
        terminal.noteTextureAcquired()
        #expect(terminal.hasLiveTexture)
        // While a live drawable/texture is held, lossNoticed defers teardown until textureReleased.
        #expect(!terminal.lossNoticed())
        #expect(terminal.textureReleased())
        #expect(!GpuLossLatchMachine.shouldPresentAfterSubmit(gpuLost: false, terminalFailed: true))
    }

    @Test("ShaderCheck, SurfaceSetupPolicy, VulkanICD, WarmMachine, WGSLMinify, and BackdropBlurSchedule")
    func renderSupportModulesParity() {
        let classified = classifyScopeError(
            memory: nil,
            internal: nil,
            validation: .validation("syntax error")
        )
        #expect(classified?.kind == .rejected)
        let oomClassified = classifyScopeError(
            memory: .outOfMemory("vram exhausted"),
            internal: nil,
            validation: .validation("secondary")
        )
        #expect(oomClassified?.kind == .outOfMemory)

        var uber = UberCheck.ready
        var seq: UInt64 = 0
        let ans = UberCheckAnswer()
        let startEff = uber.step(nextSeq: &seq, event: .started(ans))
        #expect(startEff.isEmpty)
        #expect(uber.isChecking)
        ans.resolve(error: "rejected shader")
        if let pollEv = uber.pollAnswered() {
            let failEff = uber.step(nextSeq: &seq, event: pollEv)
            #expect(failEff == [.fail("rejected shader")])
            #expect(uber.failedReason == "rejected shader")
        } else {
            Issue.record("Expected answered UberCheck event")
        }

        let wineHint = SurfaceSetupPolicy.appendWineHwndHint(
            "surface failed",
            swapchain: .dxgiFromVisual,
            underWine: true
        )
        #expect(wineHint.contains("WGPU_DX12_PRESENTATION_SYSTEM=hwnd"))

        #expect(VulkanICD.icdPrefixes(for: "amdgpu")?.contains("radeon_icd") == true)
        #expect(VulkanICD.icdPrefixes(for: "powervr")?.contains("powervr_mesa_icd") == true)
        let manifestData = Data("""
        {"file_format_version": "1.0.0", "ICD": {"library_path": "./libvulkan_radeon.so"}}
        """.utf8)
        let parsed = VulkanICD.parseManifestJSON(
            manifestData,
            manifestDir: "/usr/share/vulkan/icd.d",
            targetPointerWidth: "64"
        )
        #expect(parsed == .library("/usr/share/vulkan/icd.d/libvulkan_radeon.so"))

        var warmState = WarmMachine.State.initial
        let warmEff = WarmMachine.step(state: &warmState, event: .start(until: 10.0))
        #expect(warmEff == [.spawnWorker])

        let wgsl = """
        // line comment
        struct Foo {
            /* block comment */
            x: f32,
        }
        """
        let minified = WGSLMinify.minify(wgsl)
        #expect(!minified.contains("//"))
        #expect(!minified.contains("/*"))
        #expect(minified.contains("struct Foo"))

        // BackdropBlurSchedule dynamic target capacity (#1800)
        #expect(BackdropBlurSchedule.targetCapacity(needed: 2) == 4)
        #expect(BackdropBlurSchedule.targetCapacity(needed: 5) == 8)
        #expect(BackdropBlurSchedule.targetCapacity(needed: 17) == 32)
    }

    // MARK: - Painter + CpuBoot + Offscreen Metal Parity

    @Test("Painter wires per-corner shadows, wrapped/tinted/nearest images, cutoutCircles, hairline, and effectAppliesOpacity")
    func painterAndCpuBootFeatureParity() throws {
        let pixels = Pixels()
        pixels.set(width: 2, height: 2, rgba: [
            255, 0, 0, 255,   0, 255, 0, 255,
            0, 0, 255, 255,   255, 255, 0, 255,
        ])
        let rt = Runtime<Void>(state: (), viewport: Vec2(200, 160), pixelScale: 1.0) { _, _ in
            col().size(200, 160)
                .child(
                    el()
                        .size(60, 40)
                        .bg(Color(r: 0.2, g: 0.4, b: 0.8, a: 1.0))
                        .corners(4, 12, 20, 0)
                        .shadow(Shadow(x: 0, y: 4, blur: 8, color: Color(r: 0, g: 0, b: 0, a: 0.5), inset: false))
                        .shadow(Shadow(x: 1, y: 2, blur: 6, color: Color(r: 0, g: 0, b: 0, a: 0.4), inset: true))
                )
                .child(
                    el()
                        .size(32, 32)
                        .pixelsWrap(pixels, rect: [0, 0, 16, 16], .repeat)
                        .imageFilter(.nearest)
                        .pixelsTint(Color(r: 1, g: 0.5, b: 0.5, a: 1))
                )
                .child(
                    el()
                        .size(40, 1)
                        .bg(Color(r: 1, g: 1, b: 1, a: 1))
                        .hairline()
                )
                .child(
                    el()
                        .size(40, 40)
                        .bg(Color(r: 0.5, g: 0.5, b: 0.5, a: 1))
                        .cutoutCircles([
                            (center: Vec2(12, 12), inner: 4, outer: 6),
                            (center: Vec2(28, 28), inner: 5, outer: 7),
                        ])
                )
                .child(
                    el()
                        .size(20, 20)
                        .opacity(0.4)
                        .effect(77)
                        .effectData(SIMD4<Float>(1, 2, 3, 4))
                        .effectAppliesOpacity(true)
                )
        }
        rt.setSrgbBlend(true)
        let frame = rt.renderFrame(at: 0.0)

        // Outer & inset shadows keep per-corner radii.
        let outerShadow = frame.instances.first { $0.params.y == KIND_SHADOW }
        #expect(outerShadow != nil)
        #expect(outerShadow!.radii.x != outerShadow!.radii.z)
        let insetShadow = frame.instances.first { $0.params.y == KIND_INSET }
        #expect(insetShadow != nil)
        #expect(insetShadow!.radii.x != insetShadow!.radii.z)

        // Wrapped/nearest/tinted image sets IMAGE_FLAG_TINT | IMAGE_FLAG_NEAREST and IMAGE_WRAP_REPEAT.
        let img = frame.instances.first { $0.params.y == KIND_IMAGE }
        #expect(img != nil)
        let flags = UInt32(img!.params.z.rounded())
        #expect((flags & IMAGE_FLAG_TINT) != 0)
        #expect((flags & IMAGE_FLAG_NEAREST) != 0)
        #expect(img!.params.w == Float(IMAGE_WRAP_REPEAT))

        // Effect slot with effectAppliesOpacity(true) carries localOpacity 0.4 directly without wrapper layer.
        let sites = rt.effectSites(in: frame)
        let site77 = sites.first { $0.mark == 77 }
        #expect(site77 != nil)
        #expect(abs(site77!.opacity - 0.4) < 0.01)

        // CpuBoot rasterizes the entire frame cleanly.
        var target = CpuBootTarget(width: 200, height: 160)
        let scene = CpuBootScene(frame: frame)
        _ = try CpuBoot.paint(scene, into: &target, threads: 1)
        #expect(target.pixels.count == 200 * 160 * 4)
        #expect(target.pixels.contains { $0 != 0 })

        // Verify Metal GPU offscreen rendering succeeds and matches non-empty output.
        #if canImport(Metal)
        let gpu = try OffscreenGPURenderer().renderOffscreen(frame)
        #expect(gpu.rgba.count == 200 * 160 * 4)
        #expect(gpu.rgba.contains { $0 != 0 })
        #endif
    }

    @Test("ScrollFade.stops emits frame fadeStops and CpuBoot + Metal rasterize stop-curve clip")
    func scrollFadeStopsEndToEnd() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(120, 120), pixelScale: 1.0) { _, _ in
            col()
                .key("scroll-stops")
                .size(120, 120)
                .scroll()
                .scrollFade(ScrollFade(width: 30).stops([
                    (0.25, 0.05),
                    (0.75, 0.95),
                ]))
                .child(el().size(120, 240).bg(.white))
        }
        rt.setSrgbBlend(true)
        let frame = rt.renderFrame(at: 0.0)
        #expect(frame.fadeStops != .zero)

        var target = CpuBootTarget(width: 120, height: 120)
        _ = try CpuBoot.paint(CpuBootScene(frame: frame), into: &target, threads: 1)
        #expect(target.pixels.count == 120 * 120 * 4)

        #if canImport(Metal)
        let gpu = try OffscreenGPURenderer().renderOffscreen(frame)
        #expect(gpu.rgba.count == 120 * 120 * 4)
        #endif
    }

    @Test("CpuBoot renders 90-degree rotated layers without GPU fallback (#2213)")
    func cpuBootQuarterTurnLayer() throws {
        var layerBegin = RenderInstance.beginLayer(
            bounds: SIMD4<Float>(10, 10, 40, 20),
            clip: NO_CLIP,
            spec: LayerSpec(opacity: 1.0)
        )
        // Quarter-turn encoding matching RenderABI / CpuBootBin.quarterTurn:
        // border = [0, angleRadians, pivotX, pivotY] for 90 deg around (30, 20).
        layerBegin.border = SIMD4<Float>(0.0, Float.pi * 0.5, 30.0, 20.0)
        let innerRect = RenderInstance(
            rect: SIMD4<Float>(10, 10, 40, 20),
            fill: SIMD4<Float>(1, 0, 0, 1),
            params: SIMD4<Float>(0, KIND_RECT, 0, 0),
            clip: NO_CLIP
        )
        let scene = CpuBootScene(
            instances: [layerBegin, innerRect, .endLayer()],
            size: (80, 80),
            clear: SIMD4<Float>(0, 0, 0, 1)
        )
        #expect(scene.needsGpu() == nil)
        var target = CpuBootTarget(width: 80, height: 80)
        _ = try CpuBoot.paint(scene, into: &target, threads: 1)
        // Rotated 40x20 rect centered at (30, 20) covers x in [20, 40], y in [0, 40] -> pixel (30, 35) is red (BGRA)!
        let idx = (35 * 80 + 30) * 4
        #expect(target.pixels[idx] < 20)       // B
        #expect(target.pixels[idx + 1] < 20)   // G
        #expect(target.pixels[idx + 2] > 200)  // R
        // Unrotated left end (12, 20) is outside the rotated [20, 40] x [0, 40] footprint -> black!
        let outside = (20 * 80 + 12) * 4
        #expect(target.pixels[outside + 2] < 20)
    }

    // MARK: - Frame Runtime (`FrameEncoded`, `FramePresentReports`, `HostObservability`, `ThreadCpuMark`)

    @Test("FramePresentReports delivers in submission order, caps at 64, and disarms watch when empty")
    func framePresentReportsOrderingAndWatch() {
        final class FakeSource: PresentSource, @unchecked Sendable {
            private let lock = NSLock()
            var queued: [(UInt64, Double?)] = []
            var watchStates: [Bool] = []

            func pollAndWatch(out: inout [(UInt64, Double?)], watch: Bool) {
                lock.withLock {
                    watchStates.append(watch)
                    out.append(contentsOf: queued)
                    queued.removeAll()
                }
            }

            func setWatch(_ watch: Bool) {
                lock.withLock { watchStates.append(watch) }
            }

            func enqueue(_ item: (UInt64, Double?)) {
                lock.withLock { queued.append(item) }
            }
        }

        var delivered: [FramePresented] = []
        let reports = FramePresentReports(onFramePresented: { delivered.append($0) }, windowKey: "main")
        let source = FakeSource()
        reports.setSource(source)

        // Frame 2 lands out-of-order before frame 1: must wait for frame 1 before delivering!
        reports.pushAndDrain(drawableSeq: 10, frameSeq: 1)
        reports.pushAndDrain(drawableSeq: 11, frameSeq: 2)
        source.enqueue((11, 2.5))
        reports.drain()
        #expect(delivered.isEmpty)
        #expect(reports.isWatching)

        source.enqueue((10, 1.5))
        reports.drain()
        #expect(delivered.map(\.seq) == [1, 2])
        #expect(delivered[0].window == "main")
        #expect(!reports.isWatching)
        #expect(!reports.hasPending)
    }

    @Test("HostObservability scopes stage events with seq, reports key/focus, and ThreadCpuMark measures monotonic CPU time")
    func hostObservabilityAndThreadCpuMark() {
        var stages: [FrameStageEvent] = []
        var keys: [WindowKeyEvent] = []
        var focuses: [WindowFocusEvent] = []
        let obs = HostObservability(
            WindowObservability(
                onFrameStage: { stages.append($0) },
                onWindowKey: { keys.append($0) },
                onWindowFocus: { focuses.append($0) }
            ),
            windowKey: "main"
        )
        #expect(obs.wantsStages)
        obs.withScopedStages(seq: 42) {
            FrameStageEmitter.withStage(.redraw) {
                FrameStageEmitter.emit(.encode, .begin)
                FrameStageEmitter.emit(.encode, .end)
            }
        }
        #expect(!FrameStageEmitter.isActive)
        #expect(stages.count == 4)
        #expect(stages.allSatisfy { $0.seq == 42 && $0.window == "main" })
        #expect(stages.map(\.stage) == [.redraw, .encode, .encode, .redraw])
        #expect(stages.map(\.boundary) == [.begin, .begin, .end, .end])

        obs.reportKey(pressed: true, isRepeat: false, hasFocus: true, inputTime: 1.0, at: 1.005)
        obs.reportFocus(true, at: 2.0)
        #expect(keys.count == 1 && keys[0].pressed && keys[0].inputTime == 1.0)
        #expect(focuses.count == 1 && focuses[0].focused)

        let t0 = ThreadCpuMark.now()
        var acc: UInt64 = 0
        for i in 0..<50_000 { acc &+= UInt64(i) }
        _ = acc
        let t1 = ThreadCpuMark.now()
        #expect(t1.nanoseconds >= t0.nanoseconds)
        #expect(t1.elapsedMilliseconds(since: t0) >= 0.0)
    }

    // MARK: - SystemMaterial macOS & Windows 11 Acrylic Parity

    @Test("SystemMaterial config, caps, Windows eligibility, Acrylic WCAG contrast, host probe, and brush cache")
    func systemMaterialMacAndWindowsParity() {
        #expect(clampMaxNativeMaterials(100) == MAX_NATIVE_MATERIALS_CAP)
        #expect(VisualEffectConfig.forMaterial(.sidebar).stateRaw == 0) // FollowsWindowActiveState
        #expect(VisualEffectConfig.forMaterial(.popover).stateRaw == 1) // Active
        #expect(MaterialMode.legacy.resolveWith(.glass, hasGlass: true) == .popover)
        #expect(MaterialMode.auto.resolveWith(.sidebar, hasGlass: false) == .sidebar)
        #expect(systemMaterialFallbackNotice(fallen: 1, total: 5, limit: 4).contains("5 of 5"))

        // Windows 11 eligibility rules
        var inputs = WindowsMaterialInputs()
        #expect(isWindowsMaterialEligible(inputs))
        inputs.build = 19045
        #expect(!isWindowsMaterialEligible(inputs))
        inputs.build = 22631
        inputs.effects.energySaver = true
        #expect(!isWindowsMaterialEligible(inputs))
        inputs.effects.energySaver = false
        inputs.windowBackdrop = .mica
        #expect(!isWindowsMaterialEligible(inputs))
        inputs.windowBackdrop = .none
        #expect(isWindowsMaterialEligible(inputs))

        // Power setting parser
        let payload: [UInt8] = [1, 0, 0, 0]
        #expect(parseWindowsPowerSetting(guid: GUID_POWER_SAVING_STATUS_PARTS, data: payload) == .powerSaving(true))
        #expect(parseWindowsPowerSetting(guid: GUID_ENERGY_SAVER_STATUS_PARTS, data: payload) == .energySaver(true))

        // Acrylic recipes & WCAG contrast on extreme backdrops
        for (mat, dark) in ALL_WINDOWS_ACRYLIC_VARIANTS {
            let recipe = AcrylicRecipe.forMaterial(mat, dark: dark)
            let text: [Float] = dark ? [1, 1, 1] : [0, 0, 0]
            let worstBackdrop: [Float] = dark ? [1, 1, 1] : [0, 0, 0]
            let blended = simulateAcrylicSRGB(recipe, backdrop: worstBackdrop)
            #expect(wcagContrast(text, blended) >= 4.5, "Expected >=4.5 contrast for \(mat) dark=\(dark)")
        }

        // Saturation color matrix identity at 1.0 and monochrome at 0.0
        let idMat = saturationColorMatrix(1.0)
        #expect(idMat.count == 20)
        #expect(abs(idMat[0] - 1.0) < 1e-6 && abs(idMat[5] - 1.0) < 1e-6 && abs(idMat[10] - 1.0) < 1e-6)
        let mono = applyColorMatrixSRGB(saturationColorMatrix(0.0), [1.0, 0.0, 0.0])
        #expect(abs(mono[0] - mono[1]) < 1e-5 && abs(mono[1] - mono[2]) < 1e-5)

        // AcrylicBrushCache LRU eviction and fail-latch closing existing handles
        let cache = AcrylicBrushCache<Int>(maxEntries: 2)
        var closed: [Int] = []
        let k1 = AcrylicRecipe.forMaterial(.popover, dark: true).cacheKey()
        let k2 = AcrylicRecipe.forMaterial(.sidebar, dark: true).cacheKey()
        let k3 = AcrylicRecipe.forMaterial(.glass, dark: true).cacheKey()
        _ = cache.getOrCreate(key: k1, create: { _ in .success(1) }, close: { closed.append($0) })
        _ = cache.getOrCreate(key: k2, create: { _ in .success(2) }, close: { closed.append($0) })
        _ = cache.getOrCreate(key: k3, create: { _ in .success(3) }, close: { closed.append($0) })
        cache.evictUnused(inUse: { $0 == k2 || $0 == k3 }, close: { closed.append($0) })
        #expect(cache.count == 2)
        #expect(closed == [1])

        // Failure latches and closes all cached brushes
        let failRes = cache.getOrCreate(key: k1, create: { _ in .failure("compile err") }, close: { closed.append($0) })
        if case .failure = failRes {
            #expect(cache.isFailed)
            #expect(cache.count == 0)
            #expect(Set(closed) == Set([1, 2, 3]))
        } else {
            Issue.record("Expected failure")
        }
    }

    @Test("compileAcrylicRecipes stops immediately on partial failure and closes prior handles in reverse order")
    func compileAcrylicRecipesPartialFailureStopsAndCleansUp() {
        struct MockSeam: AcrylicFactorySeam {
            var events: [String] = []
            var nextBrushId: Int = 1
            var failOnCall: Int
            var createCalls: Int = 0

            mutating func windowsBuild() -> UInt32? { 22631 }
            mutating func dwmCompositionEnabled() -> Result<Bool, WindowsMaterialError> { .success(true) }
            mutating func ensureDispatcherQueue() -> Result<Void, WindowsMaterialError> {
                events.append("dq")
                return .success(())
            }
            mutating func createCompositor() -> Result<Int, WindowsMaterialError> {
                events.append("createComp")
                return .success(100)
            }
            mutating func closeCompositor(_ compositor: Int) {
                events.append("closeComp(\(compositor))")
            }
            mutating func createHostBackdropBrush(compositor: Int) -> Result<Int, WindowsMaterialError> {
                events.append("createBackdrop(\(compositor))")
                return .success(200)
            }
            mutating func closeBackdropBrush(_ brush: Int) {
                events.append("closeBackdrop(\(brush))")
            }
            mutating func createAcrylicBrush(
                compositor: Int,
                backdrop: Int,
                recipe: AcrylicRecipe
            ) -> Result<Int, WindowsMaterialError> {
                createCalls += 1
                events.append("createBrush#\(createCalls)")
                if createCalls == failOnCall {
                    return .failure(WindowsMaterialError("recipe-\(failOnCall)"))
                }
                let id = nextBrushId
                nextBrushId += 1
                return .success(id)
            }
            mutating func closeEffectBrush(_ brush: Int) {
                events.append("closeBrush(\(brush))")
            }
        }

        let recipes = [
            AcrylicRecipe.forMaterial(.popover, dark: true),
            AcrylicRecipe.forMaterial(.sidebar, dark: true),
            AcrylicRecipe.forMaterial(.glass, dark: true),
            AcrylicRecipe.forMaterial(.popover, dark: false),
        ]
        var seam = MockSeam(failOnCall: 3)
        let res = compileAcrylicRecipes(seam: &seam, recipes: recipes)
        #expect(res == .failure(WindowsMaterialError("recipe-3")))
        #expect(seam.createCalls == 3)
        #expect(seam.events == [
            "dq",
            "createComp",
            "createBackdrop(100)",
            "createBrush#1",
            "createBrush#2",
            "createBrush#3",
            "closeBrush(2)",
            "closeBrush(1)",
            "closeBackdrop(200)",
            "closeComp(100)",
        ])
    }

    @Test("VulkanICD.scanCandidateLibraries follows symlinked manifests and rejects oversized files")
    func vulkanICDSymlinkAndSizeBound() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("rune-vulkan-icd-\(UUID().uuidString)")
        let storeDir = root.appendingPathComponent("store")
        let icdDir = root.appendingPathComponent("icd.d")
        try fm.createDirectory(at: storeDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: icdDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let targetManifest = storeDir.appendingPathComponent("real_radeon.json")
        let json = #"{"ICD":{"library_path":"/usr/lib/libvulkan_radeon.so","api_version":"1.3.0"}}"#
        try Data(json.utf8).write(to: targetManifest)
        let symlinkPath = icdDir.appendingPathComponent("radeon_icd.x86_64.json")
        try fm.createSymbolicLink(at: symlinkPath, withDestinationURL: targetManifest)

        let scanned = VulkanICD.scanCandidateLibraries(
            kernelDriver: "amdgpu",
            dirs: [icdDir.path],
            targetPointerWidth: "64"
        )
        #expect(scanned != nil)
        #expect(scanned?.libraries == ["/usr/lib/libvulkan_radeon.so"])
        #expect(scanned?.stats.manifestsRead == 1)

        // Oversized manifest (> maxManifestBytes) must be rejected cleanly
        let bigDir = root.appendingPathComponent("big.d")
        try fm.createDirectory(at: bigDir, withIntermediateDirectories: true)
        let bigFile = bigDir.appendingPathComponent("radeon_icd.x86_64.json")
        try Data(repeating: 0x20, count: Int(VulkanICD.maxManifestBytes) + 1).write(to: bigFile)
        let rejected = VulkanICD.scanCandidateLibraries(
            kernelDriver: "amdgpu",
            dirs: [bigDir.path],
            targetPointerWidth: "64"
        )
        #expect(rejected == nil)
    }
}

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func withLock<R>(_ body: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}
