import Foundation
import Testing
import RuneMotion
import RuneRef
#if canImport(Metal)
@preconcurrency import Metal
#endif
#if canImport(simd)
import simd
#endif
@testable import Rune

@Suite("Sync3086GpuRenderWindowTests", .serialized)
struct Sync3086GpuRenderWindowTests {
    // MARK: - Helpers

    private static func makeBox(
        _ rect: SIMD4<Float>,
        fill: SIMD4<Float>,
        clip: SIMD4<Float> = NO_CLIP
    ) -> RenderInstance {
        RenderInstance(
            rect: rect,
            radii: .zero,
            fill: fill,
            border: .zero,
            params: SIMD4<Float>(0, KIND_RECT, 0, 0),
            uv: .zero,
            clip: clip,
            fade: .zero
        )
    }

    private static func makeShadow(
        _ rect: SIMD4<Float>,
        blur: Float,
        fill: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 0.8),
        clip: SIMD4<Float> = NO_CLIP
    ) -> RenderInstance {
        RenderInstance(
            rect: rect,
            radii: .zero,
            fill: fill,
            border: .zero,
            params: SIMD4<Float>(0, KIND_SHADOW, blur, 1),
            uv: .zero,
            clip: clip,
            fade: .zero
        )
    }

    private static func makeLayerBegin(
        _ rect: SIMD4<Float>,
        clip: SIMD4<Float> = NO_CLIP,
        opacity: Float = 1.0,
        blur: Float = 0.0
    ) -> RenderInstance {
        RenderInstance(
            rect: rect,
            radii: .zero,
            fill: SIMD4<Float>(0, 0, 0, opacity),
            border: .zero,
            params: SIMD4<Float>(0, KIND_LAYER, blur, 0),
            uv: .zero,
            clip: clip,
            fade: .zero
        )
    }

    private static func makeLayerEnd() -> RenderInstance {
        RenderInstance(
            rect: .zero,
            radii: .zero,
            fill: .zero,
            border: .zero,
            params: SIMD4<Float>(0, KIND_LAYER_END, 0, 0),
            uv: .zero,
            clip: NO_CLIP,
            fade: .zero
        )
    }

    private static func makeRenderFrame(
        width: Int,
        height: Int,
        instances: [RenderInstance],
        clearColor: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 1),
        srgbBlend: Bool = true
    ) -> RenderFrame {
        RenderFrame(
            width: width,
            height: height,
            srgbBlend: srgbBlend,
            clearColor: clearColor,
            glyphs: R8Atlas(width: 1, height: 1, texels: [0]),
            glyphGeneration: 1,
            images: RGBA8Atlas(width: 1, height: 1, texels: [0, 0, 0, 0]),
            imageRevision: 1,
            instances: instances
        )
    }

    #if canImport(Metal) && canImport(QuartzCore)
    private static func readTextureBGRA(_ texture: MTLTexture) -> [UInt8] {
        let w = texture.width
        let h = texture.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        texture.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        return bytes
    }

    private static func makeSharedTarget(device: MTLDevice, width: Int, height: Int, format: MTLPixelFormat = .bgra8Unorm) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        return try #require(device.makeTexture(descriptor: desc))
    }
    #endif

    // MARK: - 1. GpuHandle & Frame::gpu_handle (#2990, b36eb8295)

    #if canImport(Metal) && canImport(QuartzCore)
    @Test("GpuHandle lends Metal device and queue to worker threads for compute dispatch")
    func gpuHandleBuildsAndUploadsFromWorkerThread() throws {
        guard let renderer = try? MetalRenderer() else { return }
        let handle = try #require(renderer.gpuHandle())
        #expect(handle.key == renderer.deviceKey)
        #expect(!handle.isLost)

        let msl = """
        #include <metal_stdlib>
        using namespace metal;
        kernel void double_plus_one(device uint *v [[buffer(0)]], uint gid [[thread_position_in_grid]]) {
            v[gid] = v[gid] * 2u + 1u;
        }
        """

        final class Box: @unchecked Sendable {
            var values: [UInt32]?
        }
        let box = Box()
        let sema = DispatchSemaphore(value: 0)
        let worker = Thread {
            box.values = handle.with { device, queue in
                guard let lib = try? device.makeLibrary(source: msl, options: nil),
                      let fn = lib.makeFunction(name: "double_plus_one"),
                      let pso = try? device.makeComputePipelineState(function: fn) else {
                    return nil
                }
                let input: [UInt32] = [1, 2, 3, 4]
                guard let buf = device.makeBuffer(bytes: input, length: input.count * MemoryLayout<UInt32>.stride, options: .storageModeShared),
                      let cb = queue.makeCommandBuffer(),
                      let enc = cb.makeComputeCommandEncoder() else {
                    return nil
                }
                enc.setComputePipelineState(pso)
                enc.setBuffer(buf, offset: 0, index: 0)
                enc.dispatchThreads(MTLSize(width: 4, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 4, height: 1, depth: 1))
                enc.endEncoding()
                cb.commit()
                cb.waitUntilCompleted()
                let ptr = buf.contents().bindMemory(to: UInt32.self, capacity: 4)
                return Array(UnsafeBufferPointer(start: ptr, count: 4))
            } ?? nil
            sema.signal()
        }
        worker.start()

        // Main thread concurrently submits work on the same command queue while worker runs.
        if let busy = renderer.device.makeBuffer(length: 256, options: .storageModeShared) {
            while sema.wait(timeout: .now()) == .timedOut {
                if let cb = renderer.commandQueue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() {
                    blit.fill(buffer: busy, range: 0..<256, value: 0)
                    blit.endEncoding()
                    cb.commit()
                }
                Thread.sleep(forTimeInterval: 0.001)
            }
        } else {
            _ = sema.wait(timeout: .now() + 10)
        }

        #expect(box.values == [3, 5, 7, 9])
    }

    @Test("GpuHandle lets go when its owning GPU lease drops and reports lost device")
    func gpuHandleLetsGoWithItsGpuAndReportsLoss() throws {
        var owned: WarmedGpuHandle? = WarmGpuCoordinator.warmSynchronously(emitEvents: false)
        guard let initialDevice = owned?.device else { return }
        let renderer = try MetalRenderer(device: initialDevice)
        let handle: GpuHandle
        let expectedKey: DeviceKey
        do {
            let gpu = try #require(owned)
            renderer.attachGpu(gpu)
            expectedKey = gpu.deviceKey
            handle = try #require(renderer.gpuHandle())
        }
        #expect(handle.key == expectedKey)
        #expect(handle.key == renderer.deviceKey)
        #expect(!handle.isLost)
        #expect(handle.with { _, _ in 42 } == 42)

        // Dropping the owning GPU handle immediately invalidates the weak lease.
        owned = nil
        #expect(handle.isLost)
        #expect(handle.with { _, _ in 42 } == nil)
        #expect(renderer.gpuHandle()?.isLost == true)

        // Marking the device lost while GPU is still alive also invalidates the handle.
        guard let warmed2 = WarmGpuCoordinator.warmSynchronously(emitEvents: false) else { return }
        renderer.attachGpu(warmed2)
        let handle2 = try #require(renderer.gpuHandle())
        #expect(!handle2.isLost)
        warmed2.tracker.markLost(reason: "simulated device loss")
        #expect(handle2.isLost)
        #expect(handle2.with { _, _ in 1 } == nil)
    }

    @Test("CompositorFrame.gpuHandle matches frame.deviceKey on Metal")
    func compositorFrameExposesGpuHandleMatchingDeviceKey() throws {
        guard let renderer = try? MetalRenderer() else { return }
        final class ProbeCompositor: Compositor {
            var observedDeviceKey: DeviceKey?
            var observedHandleKey: DeviceKey?
            var ranClosure = false
            var drawsOwnContent: Bool { false }
            func render(frame: CompositorFrame<Int>) {
                observedDeviceKey = frame.deviceKey
                observedHandleKey = frame.gpuHandle()?.key
                ranClosure = frame.gpuHandle()?.with { dev, _ in !dev.name.isEmpty } ?? false
                frame.drawUI()
            }
        }
        let runtime = Runtime<Int>(state: 0, viewport: Vec2(32, 32)) { _, _ in
            el().size(32, 32).bg(Color.rgba8(255, 0, 0))
        }
        let frame = runtime.renderFrame(at: 0)
        let target = try Self.makeSharedTarget(device: renderer.device, width: 32, height: 32)
        let cb = try #require(renderer.commandQueue.makeCommandBuffer())
        let probe = ProbeCompositor()
        _ = try renderer.encodeCompositor(
            AnyCompositor(probe),
            frame: frame,
            into: target,
            commandBuffer: cb,
            runtime: runtime,
            dt: 0,
            updateMilliseconds: 0
        )
        cb.commit()
        cb.waitUntilCompleted()

        #expect(probe.observedDeviceKey == renderer.deviceKey)
        #expect(probe.observedHandleKey == probe.observedDeviceKey)
        #expect(probe.ranClosure)
    }
    #endif

    // MARK: - 2. prewarmGpuWith & PrewarmPrepared (#2991, ad62ba16e)

    @Test("PrewarmPrepared runs callbacks with latest prewarmed device and drops on failure/cancel")
    func prewarmPreparedLifecycleParity() {
        let prepared = PrewarmPrepared()
        let gen = prepared.begin()

        final class Collector: @unchecked Sendable {
            let lock = NSLock()
            var keys: [DeviceKey] = []
            let sema = DispatchSemaphore(value: 0)
            func push(_ k: DeviceKey) {
                lock.lock()
                keys.append(k)
                lock.unlock()
                sema.signal()
            }
            func pop(timeout: Double = 5.0) -> DeviceKey? {
                guard sema.wait(timeout: .now() + timeout) == .success else { return nil }
                lock.lock()
                defer { lock.unlock() }
                return keys.isEmpty ? nil : keys.removeFirst()
            }
        }

        let collector = Collector()
        prepared.add { gpu in collector.push(gpu.key) }
        #expect(collector.pop(timeout: 0.02) == nil, "waits for a device")

        let first = GpuHandle.detached(key: DeviceKey.next())
        prepared.made(generation: gen, gpu: first)
        #expect(collector.pop() == first.key)

        // Late caller runs immediately once a device exists.
        prepared.add { gpu in collector.push(gpu.key) }
        #expect(collector.pop() == first.key)

        // Newer handle in same generation replaces earlier one.
        let second = GpuHandle.detached(key: DeviceKey.next())
        prepared.made(generation: gen, gpu: second)
        prepared.add { gpu in collector.push(gpu.key) }
        #expect(collector.pop() == second.key)

        // New prewarm forgets last handle and ignores superseded generation.
        let newGen = prepared.begin()
        prepared.add { gpu in collector.push(gpu.key) }
        #expect(collector.pop(timeout: 0.02) == nil)
        prepared.made(generation: gen, gpu: GpuHandle.detached(key: DeviceKey.next()))
        #expect(collector.pop(timeout: 0.02) == nil, "superseded generation must be ignored")

        let current = GpuHandle.detached(key: DeviceKey.next())
        prepared.made(generation: newGen, gpu: current)
        #expect(collector.pop() == current.key)

        // Failing or cancelling drops waiting closures unrun.
        final class Flag: @unchecked Sendable {
            let lock = NSLock()
            var ran = false
            func mark() { lock.lock(); ran = true; lock.unlock() }
            var value: Bool { lock.withLock { ran } }
        }
        final class DropTracker: @unchecked Sendable {
            let sema: DispatchSemaphore
            let flag: Flag
            init(sema: DispatchSemaphore, flag: Flag) {
                self.sema = sema
                self.flag = flag
            }
            deinit { sema.signal() }
        }
        let failSema = DispatchSemaphore(value: 0)
        let failFlag = Flag()
        let failGen = prepared.begin()
        do {
            let failDrop = DropTracker(sema: failSema, flag: failFlag)
            prepared.add { [failDrop] _ in failDrop.flag.mark() }
        }
        prepared.failed(generation: failGen)
        #expect(failSema.wait(timeout: .now() + 2.0) == .success)
        #expect(!failFlag.value)

        let cancelSema = DispatchSemaphore(value: 0)
        let cancelFlag = Flag()
        do {
            let cancelDrop = DropTracker(sema: cancelSema, flag: cancelFlag)
            prepared.add { [cancelDrop] _ in cancelDrop.flag.mark() }
        }
        _ = prepared.forget(dropWaiting: true)
        #expect(cancelSema.wait(timeout: .now() + 2.0) == .success)
        #expect(!cancelFlag.value)
    }

    #if os(macOS) && canImport(Metal) && canImport(QuartzCore)
    @Test("prewarmGpuWith hands adopted window renderer the matching prewarmed GpuHandle")
    func prewarmGpuWithHandsPrewarmedDeviceToAdoptedRenderer() throws {
        WarmGpuCoordinator.shared.resetForTesting()
        defer { WarmGpuCoordinator.shared.resetForTesting() }

        final class Handed: @unchecked Sendable {
            let lock = NSLock()
            var handle: GpuHandle?
            let sema = DispatchSemaphore(value: 0)
        }
        let handed = Handed()
        prewarmGpuWith { gpu in
            handed.lock.lock()
            handed.handle = gpu
            handed.lock.unlock()
            handed.sema.signal()
        }
        prewarmGpu()

        var renderer: MetalRenderer? = try MetalRenderer.adoptPrewarmedOrCreate()
        #expect(handed.sema.wait(timeout: .now() + 10.0) == .success)
        let handle = try #require(handed.lock.withLock { handed.handle })
        do {
            let r = try #require(renderer)
            #expect(handle.key == r.deviceKey)
            #expect(handle.with { dev, _ in dev.registryID } == r.device.registryID)
            #expect(!handle.isLost)
        }

        renderer = nil
        #expect(handle.isLost, "handle lets go when adopted renderer drops")
    }
    #endif

    // MARK: - 3. Effect Slot Inside Inline Scope Scissor (#2972, f0f1c5b72)

    #if canImport(Metal) && canImport(QuartzCore)
    @Test("Effect slot inside inline scope is scissored by the enclosing scope clip too")
    func effectSlotInsideInlineScopeIsScissoredByScopeToo() throws {
        guard let renderer = try? MetalRenderer(),
              let paintRenderer = try? MetalRenderer(device: renderer.device) else { return }

        var slot = Self.makeBox(SIMD4<Float>(0, 0, 32, 32), fill: SIMD4<Float>(0, 0, 0, 1))
        slot.params = SIMD4<Float>(0, KIND_EFFECT, 0, 1)
        let scope = Self.makeLayerBegin(
            SIMD4<Float>(0, 0, 32, 32),
            clip: SIMD4<Float>(0, 16, 32, 32),
            opacity: 1.0
        )
        let frame = Self.makeRenderFrame(
            width: 32,
            height: 32,
            instances: [scope, slot, Self.makeLayerEnd()],
            clearColor: .zero,
            srgbBlend: true
        )

        // Build a red fullscreen pipeline on the same device to draw inside the hook encoder.
        let redMSL = """
        #include <metal_stdlib>
        using namespace metal;
        vertex float4 test_red_vs(uint vid [[vertex_id]]) {
            constexpr float2 pts[3] = { float2(-1, -1), float2(3, -1), float2(-1, 3) };
            return float4(pts[vid], 0.0, 1.0);
        }
        fragment float4 test_red_fs() { return float4(1.0, 0.0, 0.0, 1.0); }
        """
        let lib = try renderer.device.makeLibrary(source: redMSL, options: nil)
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = lib.makeFunction(name: "test_red_vs")
        desc.fragmentFunction = lib.makeFunction(name: "test_red_fs")
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        let redPSO = try renderer.device.makeRenderPipelineState(descriptor: desc)

        _ = paintRenderer
        var hookCalls = 0
        let out = try renderer.renderOffscreen(frame, hook: { enc, _ in
            hookCalls += 1
            enc.setRenderPipelineState(redPSO)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        })
        #expect(hookCalls == 1)
        func pixel(_ x: Int, _ y: Int) -> [UInt8] {
            let idx = (y * 32 + x) * 4
            return Array(out.rgba[idx..<(idx + 4)])
        }
        #expect(pixel(16, 8) == [0, 0, 0, 0], "outside inline scope clip must stay untouched")
        #expect(pixel(16, 24) == [255, 0, 0, 255], "inside inline scope clip must be painted")
    }
    #endif

    // MARK: - 4. macOS Display-Link Smooth Pacing, Seqlock, & Timer Tick Slack (#3002, f3713f11d)

    @Test("Frames inside 75% budget admit next vsync tick while bursts still skip")
    func framesInsideThreeQuartersBudgetAdmitNextTickWhileBurstsSkip() {
        let t0 = 10.0
        let period = 1.0 / 60.0
        let firstTarget = t0 + 0.024
        let firstPresent = t0 + 0.010 // 60% of 16.67 ms budget, leaving 6.67 ms > period/4 (4.17 ms)
        let nextNow = t0 + period
        let nextTarget = firstTarget + period

        #expect(
            DisplayLinkPacer.permits(
                lastPresent: firstPresent,
                lastTarget: firstTarget,
                target: nextTarget,
                now: nextNow,
                period: period
            ),
            "10 ms frame at 60 Hz leaves > period/4 and must admit next vsync tick"
        )

        // The display-link minimum gap is now capped at 2 ms. At 60 Hz
        // a 3 ms remainder admits the tick even inside the last quarter.
        func admitsGap(_ gap: Double) -> Bool {
            DisplayLinkPacer.permits(
                lastPresent: nextNow - gap,
                lastTarget: firstTarget,
                target: nextTarget,
                now: nextNow,
                period: period
            )
        }
        #expect(admitsGap(0.003))
        #expect(!admitsGap(0.002))
        #expect(!admitsGap(0.001))
    }

    @Test("Stale coasting ticks are rejected while fresh and active ticks pass")
    func staleCoastingTicksRejectedWhileFreshAndActivePass() {
        let p60 = 1.0 / 60.0
        let p120 = 1.0 / 120.0

        #expect(DisplayLinkConstants.tickIsFresh(tickAge: 0.002, hwPeriod: p60, wasCoasting: true))
        #expect(!DisplayLinkConstants.tickIsFresh(tickAge: 0.006, hwPeriod: p60, wasCoasting: true))
        #expect(DisplayLinkConstants.tickIsFresh(tickAge: 0.002, hwPeriod: p120, wasCoasting: true))
        #expect(!DisplayLinkConstants.tickIsFresh(tickAge: 0.003, hwPeriod: p120, wasCoasting: true))

        #expect(DisplayLinkConstants.tickIsFresh(tickAge: 0.006, hwPeriod: p60, wasCoasting: false))
        #expect(!DisplayLinkConstants.tickIsFresh(tickAge: 0.010, hwPeriod: p60, wasCoasting: false))
        #expect(DisplayLinkConstants.tickIsFresh(tickAge: 0.003, hwPeriod: p120, wasCoasting: false))
        #expect(!DisplayLinkConstants.tickIsFresh(tickAge: 0.005, hwPeriod: p120, wasCoasting: false))

        let core = DisplayLinkCore(period: p120)
        #expect(core.hwPeriod == p120)
    }

    @Test("DisplayLinkCallbackSeqlock coasting and concurrent reads never tear target/firedAt")
    func displayLinkCallbackSeqlockCoastingAndConcurrency() {
        let cb = DisplayLinkCallbackSeqlock()
        // Active coalescing
        #expect(cb.onTick(target: 100, firedAt: 10))
        #expect(!cb.onTick(target: 200, firedAt: 20))
        let snap1 = cb.takeTarget()
        #expect(snap1.target == 200 && snap1.firedAt == 20)
        #expect(cb.onTick(target: 300, firedAt: 30))

        // Coasting for 3 ticks wakes once on final tick
        cb.armCoast(3)
        #expect(!cb.isCoastExpired)
        #expect(!cb.onTick(target: 400, firedAt: 40))
        #expect(!cb.isCoastExpired)
        #expect(!cb.onTick(target: 500, firedAt: 50))
        #expect(!cb.isCoastExpired)
        #expect(cb.onTick(target: 600, firedAt: 60))
        #expect(cb.isCoastExpired)
        #expect(!cb.onTick(target: 700, firedAt: 70))

        // Resuming active keeps latest unread target
        cb.armActive()
        #expect(!cb.isCoastExpired)
        let snap2 = cb.takeTarget()
        #expect(snap2.target == 700 && snap2.firedAt == 70)
        let snap3 = cb.takeTarget()
        #expect(snap3.target == 0 && snap3.firedAt == 0)
        #expect(cb.onTick(target: 800, firedAt: 80))

        // Concurrent writer/reader coherence stress test
        let stress = DisplayLinkCallbackSeqlock()
        let done = DispatchSemaphore(value: 0)
        let writer = Thread {
            for i in UInt64(1)...20_000 {
                stress.onTick(target: i * 1000 + 24, firedAt: i * 1000)
            }
            done.signal()
        }
        writer.start()
        var lastFired: UInt64 = 0
        while done.wait(timeout: .now()) == .timedOut {
            let (t, f) = stress.takeTarget()
            if t != 0 {
                #expect(t == f + 24, "target and firedAt must come from the same tick")
                #expect(f >= lastFired, "firedAt must be monotonic")
                lastFired = f
            }
        }
        let (finalT, finalF) = stress.takeTarget()
        if finalT != 0 {
            #expect(finalT == finalF + 24)
            #expect(finalF >= lastFired)
        }
    }

    @Test("WindowPacingConstants.timerWantsFrame keeps f32 60Hz timers locked within 500us slack")
    func timerWantsFrameKeepsF32DisplayRateLocked() {
        #expect(WindowPacingConstants.timerTickSlack == 0.000_500)
        let due = 1.0 + Double(Float(1.0) / Float(60.0))
        // Next display tick is 100 us earlier than due: within 500 us slack.
        #expect(WindowPacingConstants.timerWantsFrame(wakeDue: due, nextFrame: due - 0.000_100))
        // 50 ms ahead of next tick: must NOT keep display link active.
        #expect(!WindowPacingConstants.timerWantsFrame(wakeDue: due, nextFrame: due - 0.050))
        #expect(!WindowPacingConstants.timerWantsFrame(wakeDue: nil, nextFrame: due))
        #expect(!WindowPacingConstants.timerWantsFrame(wakeDue: due, nextFrame: nil))
    }

    // MARK: - 5. Loop-Only Gates & Retained-Frame Partial Damage + Transparent Scissor Clear (#3040, #3081)

    @Test("LoopFrame tracks touch and resets per frame; LoopGate & OverlayLoopGate reject every blocker")
    func loopFrameAndGatesRejectEveryBlocker() {
        var lf = LoopFrame()
        let first = lf.onlyLoops()
        #expect(first)
        lf.touched()
        let afterTouch = lf.onlyLoops()
        #expect(!afterTouch)
        let afterReset = lf.onlyLoops()
        #expect(afterReset)

        let cleanWindow = LoopGate(untouched: true)
        #expect(cleanWindow.allowed)
        let windowBlockers: [(String, LoopGate)] = [
            ("touched", LoopGate(untouched: false)),
            ("appWakePending", LoopGate(untouched: true, appWakePending: true)),
            ("hidden", LoopGate(untouched: true, hidden: true)),
            ("liveResize", LoopGate(untouched: true, liveResize: true)),
            ("tracing", LoopGate(untouched: true, tracing: true)),
            ("windowFramePending", LoopGate(untouched: true, windowFramePending: true)),
            ("frameMoving", LoopGate(untouched: true, frameMoving: true)),
            ("compositorAnimating", LoopGate(untouched: true, compositorAnimating: true)),
            ("nativeBlocking", LoopGate(untouched: true, nativeBlocking: true)),
        ]
        for (name, gate) in windowBlockers {
            #expect(!gate.allowed, "Window LoopGate blocker \(name) must decline")
        }

        let cleanOverlay = OverlayLoopGate()
        #expect(cleanOverlay.allowed)
        let overlayBlockers: [(String, OverlayLoopGate)] = [
            ("dirty", OverlayLoopGate(dirty: true)),
            ("inputWaiting", OverlayLoopGate(inputWaiting: true)),
            ("hidden", OverlayLoopGate(hidden: true)),
            ("prewarm", OverlayLoopGate(prewarm: true)),
            ("firstSurfaceFrame", OverlayLoopGate(firstSurfaceFrame: true)),
            ("awaitingFrame", OverlayLoopGate(awaitingFrame: true)),
            ("hasCompositor", OverlayLoopGate(hasCompositor: true)),
            ("appWakePending", OverlayLoopGate(appWakePending: true)),
            ("nativeBlocking", OverlayLoopGate(nativeBlocking: true)),
        ]
        for (name, gate) in overlayBlockers {
            #expect(!gate.allowed, "OverlayLoopGate blocker \(name) must decline")
        }
    }

    #if canImport(Metal) && canImport(QuartzCore)
    @Test("armLoop partial redraw matches fresh render across copyDst and blit paths (opaque & transparent)")
    func armLoopOpaqueAndTransparentPartialRedrawMatchesFreshAcrossCopyAndBlitPaths() throws {
        guard let probe = try? MetalRenderer() else { return }
        let device = probe.device
        let size: (UInt32, UInt32) = (128, 64)

        for isTransparent in [false, true] {
            let clear = isTransparent ? SIMD4<Float>.zero : SIMD4<Float>(0.08, 0.1, 0.14, 1.0)
            for copyDst in [true, false] {
                let renderer = try MetalRenderer(device: device)
                var damage = FrameDamage()
                let swap: UInt64 = 1
                let paint: UInt64 = 1

                func makeInstances(spinnerX: Float, alpha: Float) -> [RenderInstance] {
                    var list: [RenderInstance] = []
                    if !isTransparent {
                        list.append(Self.makeBox(SIMD4<Float>(0, 0, 128, 64), fill: clear))
                    }
                    list.append(Self.makeBox(SIMD4<Float>(10, 10, 40, 20), fill: SIMD4<Float>(0.2, 0.5, 0.8, 1.0)))
                    list.append(Self.makeBox(SIMD4<Float>(spinnerX, 14, 20, 20), fill: SIMD4<Float>(0.95 * alpha, 0.85 * alpha, 0.2 * alpha, alpha)))
                    return list
                }

                func drawStep(_ instances: [RenderInstance], looped: [UInt32]?, swapGen: UInt64) throws -> ([UInt8], Result<KeptDraw, LoopDamageDecline>, Bool) {
                    let frame = Self.makeRenderFrame(width: Int(size.0), height: Int(size.1), instances: instances, clearColor: clear, srgbBlend: true)
                    let target = try Self.makeSharedTarget(device: device, width: Int(size.0), height: Int(size.1), format: .bgra8Unorm)
                    let atlas = FrameDamageGlyphAtlas()
                    var usedArmLoop = false
                    if let p = looped,
                       case .success = damage.canPatchLoop(instances: instances, patched: p, size: size, clear: clear, swap: swapGen, atlas: atlas),
                       case .success = renderer.armLoop(paint: paint, instances: instances, patched: p, clear: clear, size: size, format: .bgra8Unorm, copyDst: copyDst)
                    {
                        damage.patched(instances: instances, indices: p)
                        usedArmLoop = true
                    } else {
                        let plan = damage.plan(instances: instances, size: size, clear: clear, swap: swapGen, atlas: atlas, inPlace: true)
                        if case .part(let drawRects, _) = plan {
                            renderer.armDamage(rects: drawRects, clear: clear, size: size, format: .bgra8Unorm, copyDst: copyDst)
                        }
                    }

                    let cb = try #require(renderer.commandQueue.makeCommandBuffer())
                    try renderer.encodeUI(frame: frame, into: target, commandBuffer: cb).get()
                    let shown = renderer.presentedDamageRects()
                    let drawn = renderer.damageDrawn()
                    #expect(renderer.presentedDamageRects() == shown)
                    if case .success(.partial) = drawn {
                        #expect(shown?.isEmpty == false)
                    } else {
                        #expect(shown == nil)
                    }
                    cb.commit()
                    cb.waitUntilCompleted()
                    if looped == nil {
                        renderer.recordHeldInstances(paint: paint, instances: instances)
                    }
                    return (Self.readTextureBGRA(target), drawn, usedArmLoop)
                }

                let spinIndex = UInt32(isTransparent ? 1 : 2)
                // Frame 1: ordinary baseline
                let f1 = makeInstances(spinnerX: 70, alpha: 1.0)
                let (_, d1, used1) = try drawStep(f1, looped: nil, swapGen: swap)
                #expect(!used1)
                if case .success = d1 { Issue.record("first frame should draw whole without kept target") }

                // Frame 2: loop-only step catches up retained texture (KeptDraw.whole)
                let f2 = makeInstances(spinnerX: 76, alpha: 0.6)
                let (_, d2, used2) = try drawStep(f2, looped: [spinIndex], swapGen: swap)
                #expect(used2)
                #expect(d2 == .success(.whole))

                // Frame 3: steady loop-only step moves box further right (must erase old pixels at 76..84 with zero ghosting!)
                let f3 = makeInstances(spinnerX: 84, alpha: 0.9)
                let (px3, d3, used3) = try drawStep(f3, looped: [spinIndex], swapGen: swap)
                #expect(used3)
                #expect(d3 == .success(.partial))

                // Compare pixel-for-pixel against a fresh whole render of f3
                let freshRenderer = try MetalRenderer(device: device)
                let freshTarget = try Self.makeSharedTarget(device: device, width: Int(size.0), height: Int(size.1), format: .bgra8Unorm)
                let freshCB = try #require(freshRenderer.commandQueue.makeCommandBuffer())
                try freshRenderer.encodeUI(
                    frame: Self.makeRenderFrame(width: Int(size.0), height: Int(size.1), instances: f3, clearColor: clear, srgbBlend: true),
                    into: freshTarget,
                    commandBuffer: freshCB
                ).get()
                freshCB.commit()
                freshCB.waitUntilCompleted()
                let whole3 = Self.readTextureBGRA(freshTarget)
                #expect(px3 == whole3, "armLoop partial redraw must match fresh whole render (transparent=\(isTransparent), copyDst=\(copyDst))")

                // Non-zero translucent clear (0 < alpha < 1) must still decline with "clear".
                renderer.armDamage(rects: [SIMD4<UInt32>(0, 0, size.0, size.1)], clear: SIMD4<Float>(0, 0, 0, 0.5), size: size, format: .bgra8Unorm, copyDst: copyDst)
                #expect(renderer.damageDrawn() == .failure(LoopDamageDecline("clear")))

                // Swapchain reset forces armLoop decline -> fallback whole draw
                damage.reset()
                let f4 = makeInstances(spinnerX: 90, alpha: 0.5)
                let (_, d4, used4) = try drawStep(f4, looped: [spinIndex], swapGen: swap + 1)
                #expect(!used4)
                if case .success = d4 { Issue.record("swapchain reset must decline partial damage") }
            }
        }
    }
    #endif

    // MARK: - 6. Unified sizeFits for Layer Slots and Spares (#3072, 0151c7151)

    private struct PlannerTestPools {
        var slots: [LayerHeld?] = []
        var retained: [LayerHeld] = []
        var spare: [LayerHeld] = []

        mutating func apply(_ moves: [LayerPoolMove], stamp: UInt64) {
            func take(_ kept: LayerKept) -> LayerHeld {
                switch kept {
                case .retained(let i):
                    let last = retained.count - 1
                    if i != last { retained.swapAt(i, last) }
                    return retained.removeLast()
                case .spare(let i):
                    let last = spare.count - 1
                    if i != last { spare.swapAt(i, last) }
                    return spare.removeLast()
                }
            }
            for move in moves {
                switch move {
                case .park(let i):
                    if i < slots.count, let h = slots[i] {
                        slots[i] = nil
                        spare.append(h)
                    }
                case .set(let slot, let from):
                    var h = take(from)
                    h.lastUsed = stamp
                    while slots.count <= slot { slots.append(nil) }
                    slots[slot] = h
                case .create(let slot, let size):
                    while slots.count <= slot { slots.append(nil) }
                    slots[slot] = LayerHeld(size: size, lastUsed: stamp)
                case .unblur:
                    break
                case .drop(.retained(let i)):
                    let last = retained.count - 1
                    if i != last { retained.swapAt(i, last) }
                    _ = retained.removeLast()
                case .drop(.spare(let i)):
                    let last = spare.count - 1
                    if i != last { spare.swapAt(i, last) }
                    _ = spare.removeLast()
                }
            }
        }
    }

    @Test("Unified sizeFits lets reopened exact-bucket layers reclaim spares and keeps claimed spares")
    func unifiedSizeFitsReclaimsSparesAndPreventsThinLayerThrashing() {
        func isolated(_ w: Float, _ h: Float) -> LayerPlanScope {
            LayerPlanScope(
                begin: 0,
                end: 1,
                edges: SIMD4<Float>(0, 0, w, h),
                vis: SIMD4<Float>(0, 0, w, h),
                clip: NO_CLIP,
                opacity: 0.5,
                planned: .inline
            )
        }
        func step(_ planner: inout LayerPlanner, _ pools: inout PlannerTestPools, _ layers: [LayerPlanScope], stamp: UInt64) -> [LayerPoolMove] {
            // Mirror `LayersPool.planFrame`: excess slots beyond `layers.count` park into `spare`.
            while pools.slots.count > layers.count {
                if let parked = pools.slots.removeLast() {
                    pools.spare.append(parked)
                }
            }
            while pools.slots.count < layers.count {
                pools.slots.append(nil)
            }
            let snap = LayerPoolSnapshot(slots: pools.slots, retained: pools.retained, spare: pools.spare)
            planner.decide(plan: layers, pools: snap, budget: 64 * 1024 * 1024, isolate: true, maxDim: 4096, maxTarget: 4096)
            let moves = planner.moves
            pools.apply(moves, stamp: stamp)
            planner.settle(len: layers.count, retained: pools.retained.count, spare: pools.spare.count)
            return moves
        }

        // 1. Reopening layers whose 64px bucket exceeds 2x their drawn area must reclaim their parked spare.
        let cases: [(Float, Float, SIMD2<UInt32>)] = [
            (130, 130, SIMD2<UInt32>(192, 192)),
            (70, 70, SIMD2<UInt32>(128, 128)),
            (200, 70, SIMD2<UInt32>(256, 128)),
            (66, 600, SIMD2<UInt32>(128, 640)),
        ]
        for (w, h, bucket) in cases {
            var planner = LayerPlanner()
            var pools = PlannerTestPools()
            let layer = [isolated(w, h)]
            let open = step(&planner, &pools, layer, stamp: 1)
            #expect(open.contains(.create(slot: 0, size: bucket)))
            _ = step(&planner, &pools, [], stamp: 2)
            #expect(pools.spare.count == 1)
            #expect(pools.spare[0].size == bucket)
            let reopen = step(&planner, &pools, layer, stamp: 3)
            #expect(reopen.contains(.set(slot: 0, from: .spare(0))))
            #expect(!reopen.contains { if case .create = $0 { return true }; return false })
            #expect(pools.spare.isEmpty)
        }

        // 2. Claimed 128x64 spare stays in slot on next frame; oversized 128x128 spare is refused.
        do {
            var planner = LayerPlanner()
            var pools = PlannerTestPools()
            pools.spare.append(LayerHeld(size: SIMD2<UInt32>(128, 64)))
            let tiny = [isolated(10, 10)]
            let claim = step(&planner, &pools, tiny, stamp: 1)
            #expect(claim.contains(.set(slot: 0, from: .spare(0))))
            #expect(pools.spare.isEmpty)
            let keep = step(&planner, &pools, tiny, stamp: 2)
            #expect(!keep.contains {
                switch $0 { case .park, .create, .set: return true; default: return false }
            })
            #expect(pools.slots[0]?.size == SIMD2<UInt32>(128, 64))

            var planner2 = LayerPlanner()
            var pools2 = PlannerTestPools()
            pools2.spare.append(LayerHeld(size: SIMD2<UInt32>(128, 128)))
            let refused = step(&planner2, &pools2, tiny, stamp: 1)
            #expect(refused.contains(.create(slot: 0, size: SIMD2<UInt32>(64, 64))))
            #expect(pools2.spare.count == 1)
        }

        // 3. Thin shrinking layer reallocates only at halvings (4 total creates across 640...64).
        do {
            var planner = LayerPlanner()
            var pools = PlannerTestPools()
            var creates = 0
            var stamp: UInt64 = 0
            for width in stride(from: 640, through: 64, by: -1) {
                stamp += 1
                let moves = step(&planner, &pools, [isolated(Float(width), 20)], stamp: stamp)
                creates += moves.filter { if case .create = $0 { return true }; return false }.count
            }
            #expect(creates == 4)
        }
    }

    #if canImport(Metal) && canImport(QuartzCore)
    @Test("LayersPool.acquireTarget reclaims exact-bucket parked spare for 130x130 layer")
    func layersPoolAcquireTargetReclaimsExactBucketSpare() throws {
        guard let dev = MetalAdapterPicker.select() else { return }
        let pool = LayersPool()
        let first = try #require(pool.acquireTarget(device: dev, width: 130, height: 130))
        let allocAfterFirst = pool.stats().allocations
        pool.recycleTarget(first)
        for _ in 0..<4 {
            let reclaimed = try #require(pool.acquireTarget(device: dev, width: 130, height: 130))
            #expect(pool.stats().allocations == allocAfterFirst)
            pool.recycleTarget(reclaimed)
        }
    }
    #endif

    // MARK: - 7. Damage Group Scope Expansion (#3079, 3c25119c6)

    @Test("FrameDamage expands changed KIND_LAYER markers across full clipped scope (all 8 cases)")
    func frameDamageExpandsChangedGroupMarkersAcrossAllCases() throws {
        let size: (UInt32, UInt32) = (400, 300)
        var scratch = FrameDamageScratch()

        func covers(_ rects: [SIMD4<UInt32>], _ box: SIMD4<UInt32>) -> Bool {
            rects.contains { r in r.x <= box.x && r.y <= box.y && r.z >= box.z && r.w >= box.w }
        }

        let boxR = SIMD4<Float>(60, 60, 80, 30)
        let sh = Self.makeShadow(boxR, blur: 20)
        let shBounds = try #require(FrameDamage.instanceBounds(sh, size: size))
        let overflow = Self.makeBox(SIMD4<Float>(210, 80, 24, 24), fill: SIMD4<Float>(0, 1, 0, 1))
        let ovBounds = try #require(FrameDamage.instanceBounds(overflow, size: size))

        // 1. Shadow inside changed opacity group
        let a1 = [Self.makeLayerBegin(boxR, opacity: 0.5), sh, Self.makeBox(boxR, fill: SIMD4<Float>(1, 0, 0, 1)), Self.makeLayerEnd()]
        let b1 = [Self.makeLayerBegin(boxR, opacity: 0.6), sh, Self.makeBox(boxR, fill: SIMD4<Float>(1, 0, 0, 1)), Self.makeLayerEnd()]
        if case .rects(let rs) = FrameDamage.changed(oldFull: a1, newFull: b1, size: size, scratch: &scratch) {
            #expect(covers(rs, shBounds))
        } else {
            Issue.record("case 1 expected rects")
        }

        // 2. Overflowing child & group appear/disappear
        let a2 = [Self.makeLayerBegin(boxR, opacity: 0.5), Self.makeBox(boxR, fill: SIMD4<Float>(1, 0, 0, 1)), overflow, Self.makeLayerEnd()]
        let b2 = [Self.makeLayerBegin(boxR, opacity: 0.6), Self.makeBox(boxR, fill: SIMD4<Float>(1, 0, 0, 1)), overflow, Self.makeLayerEnd()]
        let flat2 = [Self.makeBox(boxR, fill: SIMD4<Float>(1, 0, 0, 1)), overflow]
        for (lhs, rhs) in [(a2, b2), (a2, flat2), (flat2, a2)] {
            if case .rects(let rs) = FrameDamage.changed(oldFull: lhs, newFull: rhs, size: size, scratch: &scratch) {
                #expect(covers(rs, ovBounds))
            } else {
                Issue.record("case 2 expected rects")
            }
        }

        // 3. Nested groups: outer change covers sibling + inner shadow; inner change leaves outer sibling untouched
        let distantOuter = Self.makeBox(SIMD4<Float>(240, 20, 20, 20), fill: SIMD4<Float>(0, 0, 1, 1))
        let innerSh = Self.makeShadow(SIMD4<Float>(150, 120, 30, 20), blur: 12)
        let innerShB = try #require(FrameDamage.instanceBounds(innerSh, size: size))
        let distB = try #require(FrameDamage.instanceBounds(distantOuter, size: size))
        func makeNested(_ outerOp: Float, _ innerOp: Float) -> [RenderInstance] {
            [
                Self.makeLayerBegin(boxR, opacity: outerOp),
                distantOuter,
                Self.makeLayerBegin(SIMD4<Float>(150, 120, 30, 20), opacity: innerOp),
                innerSh,
                Self.makeBox(SIMD4<Float>(150, 120, 30, 20), fill: SIMD4<Float>(1, 1, 0, 1)),
                Self.makeLayerEnd(),
                Self.makeLayerEnd(),
            ]
        }
        if case .rects(let rs) = FrameDamage.changed(oldFull: makeNested(0.5, 0.7), newFull: makeNested(0.6, 0.7), size: size, scratch: &scratch) {
            #expect(covers(rs, distB))
            #expect(covers(rs, innerShB))
        } else {
            Issue.record("case 3 outer expected rects")
        }
        if case .rects(let rs) = FrameDamage.changed(oldFull: makeNested(0.5, 0.7), newFull: makeNested(0.5, 0.8), size: size, scratch: &scratch) {
            #expect(covers(rs, innerShB))
            #expect(!covers(rs, distB))
        } else {
            Issue.record("case 3 inner expected rects")
        }

        // 4. Unaffected group between two changed siblings stays untouched
        let beforeA = Self.makeBox(SIMD4<Float>(10, 10, 10, 10), fill: SIMD4<Float>(1, 0, 0, 1))
        let beforeB = Self.makeBox(SIMD4<Float>(12, 10, 10, 10), fill: SIMD4<Float>(1, 0, 0, 1))
        let midGroup = [Self.makeLayerBegin(SIMD4<Float>(180, 120, 40, 40), opacity: 0.5), Self.makeShadow(SIMD4<Float>(180, 120, 40, 40), blur: 12), Self.makeLayerEnd()]
        let afterA = Self.makeBox(SIMD4<Float>(360, 260, 10, 10), fill: SIMD4<Float>(0, 1, 0, 1))
        let afterB = Self.makeBox(SIMD4<Float>(362, 260, 10, 10), fill: SIMD4<Float>(0, 1, 0, 1))
        if case .rects(let rs) = FrameDamage.changed(oldFull: [beforeA] + midGroup + [afterA], newFull: [beforeB] + midGroup + [afterB], size: size, scratch: &scratch) {
            let midB = try #require(FrameDamage.instanceBounds(midGroup[1], size: size))
            #expect(!covers(rs, midB))
        } else {
            Issue.record("case 4 expected rects")
        }

        // 5. Clipped group: overflowing child outside layer clip does not inflate damage
        let clip = SIMD4<Float>(60, 60, 140, 90)
        let clippedA = [Self.makeLayerBegin(boxR, clip: clip, opacity: 0.5), Self.makeBox(boxR, fill: SIMD4<Float>(1, 0, 0, 1)), overflow, Self.makeLayerEnd()]
        let clippedB = [Self.makeLayerBegin(boxR, clip: clip, opacity: 0.6), Self.makeBox(boxR, fill: SIMD4<Float>(1, 0, 0, 1)), overflow, Self.makeLayerEnd()]
        if case .rects(let rs) = FrameDamage.changed(oldFull: clippedA, newFull: clippedB, size: size, scratch: &scratch) {
            #expect(!covers(rs, ovBounds))
        } else {
            Issue.record("case 5 expected rects")
        }

        // 6. Duplicate identical layer markers where only the second disappears
        let dupLayer = Self.makeLayerBegin(SIMD4<Float>(20, 20, 20, 20), opacity: 0.5)
        let secondChild = Self.makeBox(SIMD4<Float>(260, 180, 24, 24), fill: SIMD4<Float>(0, 1, 1, 1))
        let dupA = [beforeA, dupLayer, Self.makeBox(SIMD4<Float>(20, 20, 20, 20), fill: SIMD4<Float>(1, 1, 1, 1)), Self.makeLayerEnd(), dupLayer, secondChild, Self.makeLayerEnd()]
        let dupB = [beforeB, dupLayer, Self.makeBox(SIMD4<Float>(20, 20, 20, 20), fill: SIMD4<Float>(1, 1, 1, 1)), Self.makeLayerEnd(), secondChild]
        if case .rects(let rs) = FrameDamage.changed(oldFull: dupA, newFull: dupB, size: size, scratch: &scratch) {
            let secB = try #require(FrameDamage.instanceBounds(secondChild, size: size))
            #expect(covers(rs, secB))
        } else {
            Issue.record("case 6 expected rects")
        }

        // 7. Unchanged instance crossing a layer end while another layer appears
        let moved = Self.makeBox(SIMD4<Float>(300, 200, 20, 20), fill: SIMD4<Float>(1, 0, 1, 1))
        let crossA = [Self.makeLayerBegin(boxR, opacity: 0.5), Self.makeBox(SIMD4<Float>(60, 60, 20, 20), fill: SIMD4<Float>(1, 1, 1, 1)), Self.makeLayerEnd(), moved]
        let crossB = [
            Self.makeLayerBegin(boxR, opacity: 0.5),
            Self.makeBox(SIMD4<Float>(60, 60, 20, 20), fill: SIMD4<Float>(1, 1, 1, 1)),
            moved,
            Self.makeLayerEnd(),
            Self.makeLayerBegin(SIMD4<Float>(10, 10, 20, 20), opacity: 0.3),
            Self.makeBox(SIMD4<Float>(10, 10, 20, 20), fill: SIMD4<Float>(1, 1, 1, 1)),
            Self.makeLayerEnd(),
        ]
        switch FrameDamage.changed(oldFull: crossA, newFull: crossB, size: size, scratch: &scratch) {
        case .rects(let rs):
            let movedB = try #require(FrameDamage.instanceBounds(moved, size: size))
            #expect(covers(rs, movedB))
        case .all:
            break
        case .many:
            Issue.record("case 7 unexpected .many")
        }

        // 8. Unclosed changed layer marker falls back safely to .all
        let unclosedA = [Self.makeLayerBegin(boxR, opacity: 0.5), Self.makeBox(boxR, fill: SIMD4<Float>(1, 0, 0, 1))]
        let unclosedB = [Self.makeLayerBegin(boxR, opacity: 0.6), Self.makeBox(boxR, fill: SIMD4<Float>(1, 0, 0, 1))]
        #expect(FrameDamage.changed(oldFull: unclosedA, newFull: unclosedB, size: size, scratch: &scratch) == .all)
    }

    #if canImport(Metal) && canImport(QuartzCore)
    @Test("Changed opacity group partial redraw on Metal leaves zero stale pixels")
    func changedGroupPartialRedrawOnMetalLeavesZeroStalePixels() throws {
        guard let renderer = try? MetalRenderer() else { return }
        let device = renderer.device
        let size: (UInt32, UInt32) = (240, 160)
        let bg = SIMD4<Float>(0.5, 0.5, 0.5, 1.0)
        var damage = FrameDamage()

        func sceneInstances(opacity: Float, overflowChild: Bool) -> [RenderInstance] {
            var list: [RenderInstance] = [Self.makeBox(SIMD4<Float>(0, 0, 240, 160), fill: bg)]
            if opacity < 1.0 {
                list.append(Self.makeLayerBegin(SIMD4<Float>(40, 40, 80, 30), opacity: opacity))
            }
            list.append(Self.makeShadow(SIMD4<Float>(40, 40, 80, 30), blur: 12, fill: SIMD4<Float>(0, 0, 0, 0.8)))
            list.append(Self.makeBox(SIMD4<Float>(40, 40, 80, 30), fill: SIMD4<Float>(0.9, 0.9, 0.9, 1.0)))
            if overflowChild {
                list.append(Self.makeBox(SIMD4<Float>(150, 50, 24, 24), fill: SIMD4<Float>(0.0, 0.85, 0.25, 1.0)))
            }
            if opacity < 1.0 {
                list.append(Self.makeLayerEnd())
            }
            return list
        }

        func drawStep(_ insts: [RenderInstance]) throws -> ([UInt8], Result<KeptDraw, LoopDamageDecline>) {
            let plan = damage.plan(instances: insts, size: size, clear: bg, swap: 1, atlas: FrameDamageGlyphAtlas(), inPlace: true)
            if case .part(let drawRects, _) = plan {
                renderer.armDamage(rects: drawRects, clear: bg, size: size, format: .bgra8Unorm, copyDst: true)
            }
            let target = try Self.makeSharedTarget(device: device, width: Int(size.0), height: Int(size.1), format: .bgra8Unorm)
            let cb = try #require(renderer.commandQueue.makeCommandBuffer())
            let frame = Self.makeRenderFrame(width: Int(size.0), height: Int(size.1), instances: insts, clearColor: bg, srgbBlend: true)
            try renderer.encodeUI(frame: frame, into: target, commandBuffer: cb).get()
            let outcome = renderer.damageDrawn()
            cb.commit()
            cb.waitUntilCompleted()
            return (Self.readTextureBGRA(target), outcome)
        }

        let steps: [(Float, Bool)] = [(0.5, false), (0.5, false), (0.6, false), (1.0, false), (0.5, true), (0.6, true)]
        let (_, d0) = try drawStep(sceneInstances(opacity: steps[0].0, overflowChild: steps[0].1))
        if case .success = d0 { Issue.record("first frame draws whole") }
        let (_, d1) = try drawStep(sceneInstances(opacity: steps[1].0, overflowChild: steps[1].1))
        #expect(d1 == .success(.whole))

        for (opacity, ov) in steps.dropFirst(2) {
            let insts = sceneInstances(opacity: opacity, overflowChild: ov)
            let (keptPx, outcome) = try drawStep(insts)
            #expect(outcome == .success(.partial))

            let fresh = try MetalRenderer(device: device)
            let freshTarget = try Self.makeSharedTarget(device: device, width: Int(size.0), height: Int(size.1), format: .bgra8Unorm)
            let cb = try #require(fresh.commandQueue.makeCommandBuffer())
            try fresh.encodeUI(
                frame: Self.makeRenderFrame(width: Int(size.0), height: Int(size.1), instances: insts, clearColor: bg, srgbBlend: true),
                into: freshTarget,
                commandBuffer: cb
            ).get()
            cb.commit()
            cb.waitUntilCompleted()
            let wholePx = Self.readTextureBGRA(freshTarget)
            #expect(keptPx == wholePx, "partial redraw with opacity=\(opacity) overflow=\(ov) left stale pixels")
        }
    }
    #endif

    // MARK: - 8. Jump-Free Initial Centering (#3055, c52eab594)

    @Test("WindowCreationPlacement.centered precedence, shouldCenterOnCreate, and centeredPhysicalPosition")
    func windowCenteringPolicyAndFirstFitCentering() {
        var cfg = AppWindowPlacementConfig()
        #expect(!cfg.centered)
        #expect(cfg.creationPlacement == .automatic)

        cfg.overrideFromOptions(position: (10, 20))
        cfg.setLogicalPosition((100, 200))
        cfg.setCentered()
        cfg.overrideFromOptions(position: nil)
        #expect(cfg.centered)
        #expect(cfg.creationPlacement == .centered)
        #expect(cfg.physicalPosition == nil)
        #expect(cfg.logicalPosition == nil)

        cfg.overrideFromOptions(position: (30, 40))
        #expect(!cfg.centered)
        #expect(cfg.creationPlacement == .physical(30, 40))

        cfg.setCentered()
        cfg.setLogicalPosition((150, 120))
        #expect(!cfg.centered)
        #expect(cfg.creationPlacement == .logical(150, 120))

        let saved = WindowPlacement(position: (120, 80), contentSize: (900, 600), scale: 1.0, maximized: true)
        cfg.setCentered()
        cfg.setWindowPlacement(saved)
        #expect(!cfg.centered)
        #expect(cfg.initialPlacement == saved)
        #expect(cfg.creationPlacement == .restored(saved))

        // shouldCenterOnCreate
        #expect(WindowPlacementPolicy.shouldCenterOnCreate(centered: true, optionsPosition: nil, logicalPosition: nil, hasPlaceRequest: false, reopenPosition: nil))
        #expect(!WindowPlacementPolicy.shouldCenterOnCreate(centered: false, optionsPosition: nil, logicalPosition: nil, hasPlaceRequest: false, reopenPosition: nil))
        #expect(!WindowPlacementPolicy.shouldCenterOnCreate(centered: true, optionsPosition: (10, 20), logicalPosition: nil, hasPlaceRequest: false, reopenPosition: nil))
        #expect(!WindowPlacementPolicy.shouldCenterOnCreate(centered: true, optionsPosition: nil, logicalPosition: (10, 20), hasPlaceRequest: false, reopenPosition: nil))
        #expect(!WindowPlacementPolicy.shouldCenterOnCreate(centered: true, optionsPosition: nil, logicalPosition: nil, hasPlaceRequest: true, reopenPosition: nil))
        #expect(!WindowPlacementPolicy.shouldCenterOnCreate(centered: true, optionsPosition: nil, logicalPosition: nil, hasPlaceRequest: false, reopenPosition: (200, 100)))

        // centeredPhysicalPosition matches upstream AppKit 1/4-height rule + DPI + min/max clamping
        #expect(
            WindowPlacementPolicy.centeredPhysicalPosition(
                innerSize: .logical(600, 400),
                workOrigin: (0, 0),
                workSize: (1920, 1040),
                scale: 1.5
            ) == (510, 110)
        )
        #expect(
            WindowPlacementPolicy.centeredPhysicalPosition(
                innerSize: .physical(800, 400),
                workOrigin: (64, 32),
                workSize: (1600, 1000),
                scale: 1.0
            ) == (464, 182)
        )
        #expect(
            WindowPlacementPolicy.centeredPhysicalPosition(
                innerSize: .logical(200, 900),
                minInnerSize: .logical(400, 300),
                maxInnerSize: .logical(800, 600),
                workOrigin: (0, 0),
                workSize: (1200, 1000),
                scale: 1.0
            ) == (400, 100)
        )
        #expect(
            WindowPlacementPolicy.centeredPhysicalPosition(
                innerSize: .physical(2400, 1600),
                workOrigin: (40, 24),
                workSize: (1920, 1056),
                scale: 1.0
            ) == (40, 24)
        )

        // FirstFitCenteringState consumes once so subsequent resizes respect ResizeAnchor.
        var fit = FirstFitCenteringState(centerOnFirstFit: true)
        let workArea: [Float] = [0, 0, 1920, 1040]
        let preFit = WindowFrame.target(current: [0, 0, 400, 500], outer: nil, center: true, visible: workArea, anchor: .topLeft)
        #expect(preFit == [760, 135, 400, 500])
        let firstCenter = fit.takeCenterOnFirstFit()
        #expect(firstCenter)
        let fitted = WindowFrame.target(current: preFit, outer: (400, 120), center: firstCenter, visible: workArea, anchor: .topLeft)
        #expect(fitted == [760, 230, 400, 120])
        let secondCenter = fit.takeCenterOnFirstFit()
        #expect(!secondCenter)
        let grown = WindowFrame.target(current: fitted, outer: (400, 260), center: secondCenter, visible: workArea, anchor: .topLeft)
        #expect(grown == [760, 230, 400, 260])
    }

    // MARK: - 9. macOS Launch Policy & Deferred App Icon Wiring (#3052, 5bcecda42)

    @Test("AppIconRegistry tracks custom icon and MacOSDeferredAppIconGate defers until launch finishes")
    func appIconRegistryAndLaunchPolicyIntegration() throws {
        // Minimal valid 1x1 PNG
        let pngBytes = Data([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
            0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
            0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
            0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
            0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
            0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
            0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
            0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
            0x42, 0x60, 0x82,
        ])
        AppIconRegistry.resetForTesting()
        defer { AppIconRegistry.resetForTesting() }

        #expect(!AppIconRegistry.hasCustomIcon)
        try AppIconRegistry.setChoice(.image(pngBytes), applyNative: false)
        #expect(AppIconRegistry.hasCustomIcon)
        try AppIconRegistry.setChoice(.pair(light: pngBytes, dark: pngBytes), applyNative: false)
        #expect(AppIconRegistry.hasCustomIcon)
        try AppIconRegistry.setChoice(.bundle, applyNative: false)
        #expect(!AppIconRegistry.hasCustomIcon)

        // Fresh gate defers icon application until finishLaunch / settle(isLaunching: false).
        let gate = MacOSDeferredAppIconGate()
        final class Counter: @unchecked Sendable {
            let lock = NSLock()
            var count = 0
            func inc() { lock.lock(); count += 1; lock.unlock() }
            var value: Int { lock.withLock { count } }
        }
        let applied = Counter()
        gate.recordIconRequest(isCustom: true, apply: { applied.inc() }, dispatchOnMain: { $0() })
        #expect(gate.hasCustomIcon)
        #expect(!gate.isLaunched)
        #expect(applied.value == 0, "pre-launch icon must wait for DidFinishLaunching")
        #expect(!gate.settle(isLaunching: true, dispatchOnMain: { $0() }))
        #expect(applied.value == 0)
        #expect(gate.settle(isLaunching: false, dispatchOnMain: { $0() }))
        #expect(gate.isLaunched)
        #expect(applied.value == 1)

        // Launch policy keeps bare executables on plain launch regardless of custom icon.
        #expect(!MacOSLaunchPolicy.shouldParallelLaunch(isBundled: false, hasAppIcon: false, plainEnv: false))
        #expect(!MacOSLaunchPolicy.shouldParallelLaunch(isBundled: false, hasAppIcon: true, plainEnv: false))
        // `657ec3e90`: bundled apps default to plain launch too unless `RUNE_LAUNCH_PARALLEL`.
        #expect(!MacOSLaunchPolicy.shouldParallelLaunch(isBundled: true, hasAppIcon: true, plainEnv: false))
        #expect(MacOSLaunchPolicy.shouldParallelLaunch(isBundled: true, plainEnv: false, parallelEnv: true))
        #expect(!MacOSLaunchPolicy.shouldParallelLaunch(isBundled: true, hasAppIcon: true, plainEnv: true))
    }

    // MARK: - 10. CPU Boot Scratch/Pool, Shared Runs, and Lock/Helper Hardening (29ffe62bb, c341bcab6)

    @Test("Bins.refill and CpuPainter scratch reuse match fresh Bins and CpuBoot.paint across shrinking scenes")
    func binsRefillAndCpuPainterReuseMatchFresh() throws {
        let size = (128, 64)
        let red = SIMD4<Float>(1, 0, 0, 1)
        let blue = SIMD4<Float>(0, 0, 1, 1)
        let blur = RenderInstance(
            rect: SIMD4<Float>(8, 8, 48, 24),
            radii: .zero,
            fill: SIMD4<Float>(0.2, 0.2, 0.2, 0.5),
            border: .zero,
            params: SIMD4<Float>(8, KIND_BACKDROP_BLUR, 0, 1),
            uv: .zero,
            clip: NO_CLIP,
            fade: .zero
        )
        let rich: [RenderInstance] = [
            Self.makeBox(SIMD4<Float>(0, 0, 128, 64), fill: red),
            blur,
            Self.makeLayerBegin(SIMD4<Float>(4, 4, 60, 28), opacity: 0.75),
            Self.makeBox(SIMD4<Float>(8, 8, 32, 16), fill: blue),
            Self.makeLayerEnd(),
            Self.makeLayerBegin(SIMD4<Float>(0, 0, 64, 32), opacity: 1.0),
            Self.makeBox(SIMD4<Float>(64, 32, 64, 32), fill: blue),
            Self.makeLayerEnd(),
        ]
        let small: [RenderInstance] = [Self.makeBox(SIMD4<Float>(2, 2, 20, 10), fill: blue)]
        let empty: [RenderInstance] = []

        var reused = CpuBootBin.Bins()
        var scratch = CpuBootBin.BinsScratch()
        var plansInto: [CpuBootBin.PlannedLayer] = []
        var scopeInto: [UInt32: UInt32] = [:]
        var openInto: [CpuBootBin.OpenLayer] = []

        for (insts, dims) in [(rich, (128, 64)), (small, (64, 32)), (empty, (32, 16)), (rich, (128, 64))] {
            let scene = CpuBootScene(
                instances: insts,
                size: dims,
                clear: SIMD4<Float>(0, 0, 0, 1),
                srgbBlend: true
            )
            let fresh = CpuBootBin.Bins.build(for: scene)
            reused.refill(for: scene, scratch: &scratch)
            #expect(reused.cols == fresh.cols && reused.rows == fresh.rows)
            #expect(reused.bounds == fresh.bounds)
            #expect(reused.covered == fresh.covered)
            #expect(reused.within == fresh.within)
            #expect(reused.quiet == fresh.quiet)
            #expect(reused.culled == fresh.culled)
            #expect(reused.blurs.count == fresh.blurs.count)
            #expect(reused.scope == fresh.scope)
            #expect(reused.layers == fresh.layers)
            for t in 0..<fresh.tileCount {
                #expect(Array(reused.tile(t)) == Array(fresh.tile(t)))
            }

            let (wantPlans, wantScope) = CpuBootBin.Bins.planLayers(insts, viewport: (UInt32(dims.0), UInt32(dims.1)))
            CpuBootBin.Bins.planLayersInto(
                insts,
                viewport: (UInt32(dims.0), UInt32(dims.1)),
                plans: &plansInto,
                scope: &scopeInto,
                open: &openInto
            )
            #expect(plansInto == wantPlans)
            #expect(scopeInto == wantScope)
        }

        // Multi-frame CpuPainter exercising spareBins swap, redo reuse, prev.instances reuse, and forget()
        let painter = CpuPainter(threads: 2)
        var retained = [UInt8](repeating: 0, count: size.0 * size.1 * 4)
        var freshBuf = [UInt8](repeating: 0, count: size.0 * size.1 * 4)
        let step2: [RenderInstance] = [
            Self.makeBox(SIMD4<Float>(0, 0, 128, 64), fill: red),
            blur,
            Self.makeBox(SIMD4<Float>(16, 16, 48, 24), fill: blue),
        ]
        let step3: [RenderInstance] = [
            Self.makeBox(SIMD4<Float>(0, 0, 128, 64), fill: blue),
            blur,
            Self.makeBox(SIMD4<Float>(16, 16, 48, 24), fill: red),
        ]
        for (idx, insts) in [rich, step2, step3, small].enumerated() {
            if idx == 2 {
                painter.forget()
                retained = [UInt8](repeating: 0, count: size.0 * size.1 * 4)
            }
            let scene = CpuBootScene(
                instances: insts,
                size: size,
                clear: SIMD4<Float>(0, 0, 0, 1),
                srgbBlend: true
            )
            var retainedTarget = CpuBootTarget(width: size.0, height: size.1, pixels: retained)
            _ = try painter.paint(scene, into: &retainedTarget)
            retained = retainedTarget.pixels

            var freshTarget = CpuBootTarget(width: size.0, height: size.1, pixels: [UInt8](repeating: 0, count: size.0 * size.1 * 4))
            _ = try CpuBoot.paint(scene, into: &freshTarget, threads: 2)
            freshBuf = freshTarget.pixels
            #expect(retained == freshBuf, "frame \(idx) retained CpuPainter output must match fresh CpuBoot.paint")
        }
    }

    @Test("CpuBootPool handles 0/1 threads inline and degrades cleanly on worker spawn failure")
    func cpuBootPoolHardenedSpawnFailure() {
        #if !os(WASI)
        final class AtomicCounter: @unchecked Sendable {
            let lock = NSLock()
            var value = 0
            func add(_ d: Int) { lock.lock(); value += d; lock.unlock() }
            var current: Int { lock.withLock { value } }
        }

        // 0 and 1 thread pools spawn nothing and run inline.
        for requested in [0, 1] {
            var spawns = 0
            let pool = CpuBootPool(threads: requested) { _, _ in
                spawns += 1
                return nil
            }
            #expect(spawns == 0)
            #expect(pool.threads == 1)
            let ran = AtomicCounter()
            pool.run(extra: 4) { ran.add(1) }
            #expect(ran.current == 1)
        }

        // Partial spawn failure at k == 3 stops spawning (contiguous 1..=2) and joins on deinit.
        let alive = AtomicCounter()
        var attempts: [Int] = []
        do {
            let pool = CpuBootPool(threads: 5) { name, worker in
                attempts.append(worker.index)
                if worker.index == 3 { return nil }
                alive.add(1)
                let t = Thread {
                    defer { alive.add(-1) }
                    worker.run()
                }
                t.name = name
                t.start()
                return t
            }
            #expect(attempts == [1, 2, 3])
            #expect(pool.threads == 3)
            #expect(alive.current == 2)
            let ran = AtomicCounter()
            pool.run(extra: 4) { ran.add(1) }
            #expect(ran.current == 3)
        }
        // Pool deinit waits for all spawned workers to exit.
        #expect(alive.current == 0)

        // Failure on k == 1 degrades to caller-only.
        var firstAttempts = 0
        let solo = CpuBootPool(threads: 4) { _, _ in
            firstAttempts += 1
            return nil
        }
        #expect(firstAttempts == 1)
        #expect(solo.threads == 1)
        let soloRan = AtomicCounter()
        solo.run(extra: 3) { soloRan.add(1) }
        #expect(soloRan.current == 1)
        #endif
    }

    #if canImport(Metal) && canImport(QuartzCore)
    @Test("armCycle shares SharedDamageRuns across identical paints and invalidateDamage resets state")
    func armCycleSharesRunsAndInvalidateResetsState() throws {
        guard let renderer = try? MetalRenderer() else { return }
        let clear = SIMD4<Float>(0.1, 0.1, 0.1, 1.0)
        let insts = [
            Self.makeBox(SIMD4<Float>(0, 0, 128, 64), fill: clear),
            Self.makeBox(SIMD4<Float>(20, 20, 16, 16), fill: SIMD4<Float>(1, 1, 0, 1)),
        ]
        let r1 = renderer.armCycle(paint: 7, instances: insts, indices: [1], clear: clear, size: (128, 64), format: .bgra8Unorm, copyDst: true)
        #expect((try? r1.get().isEmpty) == false)
        let runs1 = try #require(renderer.armedDamageRuns)
        _ = renderer.damageDrawn()

        let r2 = renderer.armCycle(paint: 7, instances: insts, indices: [1], clear: clear, size: (128, 64), format: .bgra8Unorm, copyDst: true)
        #expect((try? r2.get().isEmpty) == false)
        let runs2 = try #require(renderer.armedDamageRuns)
        #expect(runs1 === runs2, "repeated armCycle on same paint must share SharedDamageRuns without cloning")

        renderer.invalidateDamage()
        #expect(!renderer.hasRetainedDamageState)
    }
    #endif

    @Test("samePci, WarmMachine.applyEffects, DispatchPolicyParser, OverlayRequestQueue, and reentrant handle dispatch")
    func sharedHelpersAndLockSafety() {
        // GpuFallbackChain.samePci
        #expect(GpuFallbackChain.samePci("0000:01:00.0", "0000:01:00.0"))
        #expect(GpuFallbackChain.samePci("0000:0a:00.0", "0000:0A:00.0"))
        #expect(!GpuFallbackChain.samePci("", ""))
        #expect(!GpuFallbackChain.samePci("0000:01:00.0", "0000:02:00.0"))

        // WarmMachine.applyEffects drops old payload outside lock cleanly
        var stored: String? = "old"
        var incoming: String? = "new"
        let settle1 = WarmMachine.applyEffects([.storePayload, .notifyWaiters], stored: &stored, incoming: &incoming)
        #expect(settle1.stored)
        #expect(settle1.dropped == "old")
        #expect(settle1.notifyWaiters)
        #expect(stored == "new" && incoming == nil)

        let settle2 = WarmMachine.applyEffects([.takePayload], stored: &stored, incoming: &incoming)
        #expect(settle2.taken == "new" && stored == nil)

        // DispatchPolicyParser shared by KeyboardDispatch and PointerDispatch
        for truthy in ["immediate", "IMMEDIATE", " 1 ", "true", "Yes", "on"] {
            #expect(DispatchPolicyParser.parseImmediateOrBatched(truthy) == true)
            #expect(KeyboardDispatch.parseEnv(truthy) == .immediate)
            #expect(PointerDispatch.parseEnv(truthy) == .immediate)
        }
        for falsy in ["batched", "BATCHED", "0", "false", "no", "OFF"] {
            #expect(DispatchPolicyParser.parseImmediateOrBatched(falsy) == false)
            #expect(KeyboardDispatch.parseEnv(falsy) == .batched)
            #expect(PointerDispatch.parseEnv(falsy) == .batched)
        }
        #expect(DispatchPolicyParser.parseImmediateOrBatched("maybe") == nil)

        // OverlayRequestQueue returns rejected elements on closed queue
        var queue = OverlayRequestQueue<Int>()
        #expect(queue.isEmpty && !queue.isClosed)
        #expect(queue.push(1) == nil)
        #expect(queue.push(2) == nil)
        #expect(queue.count == 2)
        #expect(queue.take() == [1, 2])
        #expect(queue.isEmpty)
        #expect(queue.push(3) == nil)
        #expect(queue.close() == [3])
        #expect(queue.isClosed && queue.isEmpty)
        #expect(queue.push(4) == 4)
        #expect(queue.take().isEmpty)

        // WindowHandleExtensionStore invokes callbacks outside its lock (reentrant send does not deadlock)
        let handle = WindowHandle(title: "reentrant")
        handle.setFullScreen(true)
        final class ReentrantTracker: @unchecked Sendable {
            let lock = NSLock()
            var seen: Int = 0
        }
        let tracker = ReentrantTracker()
        WindowHandleExtensionStore.shared.bind(handle: handle) { req in
            let count: Int = tracker.lock.withLock {
                tracker.seen += 1
                return tracker.seen
            }
            if count == 1, case .setFullScreen(true) = req {
                // Reentrant call back into store during bind drain must not deadlock!
                handle.setLogicalPosition((42, 84))
            }
        }
        #expect(tracker.lock.withLock { tracker.seen } == 2)
        WindowHandleExtensionStore.shared.unbind(handle: handle)
    }
}
