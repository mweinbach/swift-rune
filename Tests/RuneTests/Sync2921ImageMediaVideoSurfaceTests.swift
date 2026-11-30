import Foundation
import Testing
@testable import Rune
#if canImport(Metal)
@preconcurrency import Metal
#endif

@Suite("Wave 1B rune-media Video, Thumbnails, and NativeSurface parity (eff95e80..596e51e7)")
struct Sync2921ImageMediaVideoSurfaceTests {

    // MARK: - Thumbnails

    private final class FakeThumbnailDecoder: ThumbnailDecoderProtocol, @unchecked Sendable {
        private let lock = NSLock()
        var decodedTimes: [Double] = []
        let delaySeconds: Double

        init(delaySeconds: Double = 0.0) {
            self.delaySeconds = delaySeconds
        }

        func decode(at time: Double, maxSize: UInt32, precision _: ThumbnailPrecision) -> Result<ThumbnailDecodedFrame, ThumbnailError> {
            if delaySeconds > 0 {
                Thread.sleep(forTimeInterval: delaySeconds)
            }
            lock.withLock { decodedTimes.append(time) }
            let side = min(maxSize, 4)
            let rgba = [UInt8](repeating: 200, count: Int(side * side * 4))
            return .success(ThumbnailDecodedFrame(width: side, height: side, rgba: rgba, actualTime: time))
        }

        var recordedTimes: [Double] { lock.withLock { decodedTimes } }
    }

    @Test("Thumbnails deduplicates timestamps, decodes ascending, rejects NaN, and preserves headers/redaction")
    func thumbnailsPlanDedupAndHeaders() throws {
        let req = Player.request("https://example.com/clip.mp4")
            .header("Authorization", "Bearer secret-token")
            .thumbnails()
            .times([3.0, -2.0, .nan, 1.0, 0.0, 3.0])
            .maxSize(64)
            .precision(.nearestKeyframe)

        #expect(!req.debugDescription.contains("secret-token"))
        #expect(req.debugDescription.contains("Authorization"))

        let decoder = FakeThumbnailDecoder()
        let strip = req.startWithDecoder { _, _, _, _ in .success(decoder) }
        strip.wait()
        #expect(strip.isDone)
        #expect(strip.count == 6)
        #expect(strip.completed == 6)
        // Decoded ascending, deduplicated: 0.0 (from -2.0 and 0.0), 1.0, 3.0 (from 3.0 x2)
        #expect(decoder.recordedTimes == [0.0, 1.0, 3.0])

        #expect(strip.frame(0)?.actualTime == 3.0)
        #expect(strip.frame(1)?.actualTime == 0.0)
        #expect(strip.frame(2)?.error == "invalid timestamp")
        #expect(strip.frame(3)?.actualTime == 1.0)
        #expect(strip.frame(4)?.actualTime == 0.0)
        #expect(strip.frame(5)?.actualTime == 3.0)
        let frame0Size = try #require(strip.frame(0)?.size)
        #expect(frame0Size == (4, 4))

        // Empty request settles immediately
        let empty = Thumbnails.request("clip.mp4").start()
        #expect(empty.isEmpty)
        #expect(empty.isDone)

        // Unsupported helper settles all slots without threads
        let unsup = ThumbnailRequest.new("clip.mp4").at(1.0).startUnsupported()
        #expect(unsup.isDone)
        #expect(unsup.frame(0)?.error != nil)
    }

    @Test("Thumbnails cancel stops remaining frames while preserving landed slots")
    func thumbnailsCancel() {
        let decoder = FakeThumbnailDecoder(delaySeconds: 0.02)
        let strip = ThumbnailRequest.new("clip.mp4")
            .times([0.0, 1.0, 2.0, 3.0, 4.0, 5.0])
            .startWithDecoder { _, _, _, _ in .success(decoder) }
        Thread.sleep(forTimeInterval: 0.01)
        strip.cancel()
        strip.wait()
        #expect(strip.isDone)
        #expect(strip.completed == 6)
        let cancelledCount = strip.frames.filter { $0.error == "cancelled" }.count
        #expect(cancelledCount >= 1)
    }

    // MARK: - NV12 & PCM Helpers

    @Test("VideoNV12Converter converts NV12/BGRA with orientation and BT.709->sRGB LUT; VideoPCM decodes unaligned f32")
    func nv12AndPcmHelpers() throws {
        // 2x2 NV12 full-range mid-grey (Y=128, Cb=128, Cr=128) with BT.709 transfer
        let frame = try ByteFrame(
            width: 2,
            height: 2,
            format: .nv12Full,
            color: SurfaceColorInfo(matrix: .bt709, transfer: .bt709),
            planes: [Data([128, 128, 128, 128]), Data([128, 128])]
        )
        let converted = try VideoNV12Converter.byteFrameToRGBA(frame, orient: .up).get()
        #expect(converted.width == 2 && converted.height == 2)
        #expect(converted.rgba.count == 16)
        #expect(converted.rgba[3] == 255)
        // BT.709 0.502 -> linear ~0.27 -> sRGB ~0.556 (~142), strictly brighter than linear passthrough 128
        #expect(converted.rgba[0] > 135 && converted.rgba[0] < 150)

        // VideoPCM unaligned bytes with 2 trailing partial bytes dropped
        var raw: [UInt8] = []
        for f in [Float(0.25), Float(-0.75)] {
            var v = f
            withUnsafeBytes(of: &v) { raw.append(contentsOf: $0) }
        }
        raw.append(contentsOf: [0xAA, 0xBB])
        let decoded = VideoPCM.decodeF32Samples(raw)
        #expect(decoded == [0.25, -0.75])
    }

    // MARK: - VideoPhases & Player Extensions

    @Test("VideoPhases supports seekFast, step with snap-before-step FrameCursor, and setOutputDevice")
    func videoPhasesSnapAndStep() {
        var c = VideoPhases.PhaseControl(kind: .video)
        let meta = VideoPhases.PhaseMeta(duration: 1.0, size: (16, 16), frame: 0.1, sound: true)
        _ = VideoPhases.phaseStep(&c, .open(.success(meta)))
        c.setOutputDevice("BuiltInSpeakerDevice")
        #expect(c.outputDevice == "BuiltInSpeakerDevice")
        #expect(c.outputGeneration == 1)

        // Play, create player, become ready, show frame 0.05 -> cursor is offBoundary
        _ = VideoPhases.phaseStep(&c, .play)
        _ = VideoPhases.phaseStep(&c, .playerMade(created: 0.0))
        _ = VideoPhases.phaseStep(&c, .item(.ready, now: 0.1))
        let rec1 = VideoPhases.phaseStep(&c, .reconcile(now: 0.1))
        #expect(rec1.contains(.setOutputDevice))
        _ = VideoPhases.phaseStep(&c, .framed(shown: 0.05))
        #expect(c.presented == 0.05)
        #expect(c.cursor == .offBoundary)

        // Step(+1) while offBoundary emits snapForStep before stepBy (#2286)
        _ = VideoPhases.phaseStep(&c, .step(1))
        #expect(!c.isPlaying)
        #expect(c.isSeeking)
        let rec2 = VideoPhases.phaseStep(&c, .reconcile(now: 0.2))
        var snapAttempt: AttemptToken?
        for eff in rec2 {
            if case .snapForStep(let att, let frames) = eff {
                snapAttempt = att
                #expect(frames == 1)
            }
        }
        #expect(snapAttempt != nil)
        #expect(c.stage.isSnapping)

        // Completing snap emits stepBy; reporting .stepped aligns cursor
        let afterSnap = VideoPhases.phaseStep(&c, .snapDone(attempt: snapAttempt!, finished: true))
        #expect(afterSnap.contains { if case .stepBy(1, _) = $0 { return true }; return false })
        _ = VideoPhases.phaseStep(&c, .stepped)
        #expect(c.cursor == .aligned)
        _ = VideoPhases.phaseStep(&c, .framed(shown: 0.15))
        #expect(!c.isSeeking)

        // Next step(+1) from aligned cursor skips snap and calls stepBy directly!
        _ = VideoPhases.phaseStep(&c, .step(1))
        let rec3 = VideoPhases.phaseStep(&c, .reconcile(now: 0.3))
        #expect(rec3.contains { if case .stepBy(1, _) = $0 { return true }; return false })

        // seekFast emits seekFastTo
        _ = VideoPhases.phaseStep(&c, .seekFast(0.5))
        let rec4 = VideoPhases.phaseStep(&c, .reconcile(now: 0.4))
        #expect(rec4.contains(.seekFastTo(0.5)))
    }

    @Test("Player exposes seekFast, step, isSeeking, presentedTime, frameDuration, and outputDevice")
    func playerNewApiSurface() {
        let p = Player.file("/tmp/nonexistent-sync2921-test.mp4")
        p.openMetadataForTest(VideoMeta(kind: .video, duration: 1.0, size: (32, 18), hasSound: true, reportedFrameDuration: 0.1))
        #expect(p.frameDuration == 0.1)
        #expect(p.naturalSize?.0 == 32 && p.naturalSize?.1 == 18)
        #expect(!p.isSeeking) // headless is never seeking
        p.setOutputDevice("Device-A")
        #expect(p.outputDevice == "Device-A")
        p.setOutputDevice("")
        #expect(p.outputDevice == nil)
        p.seekFast(to: 0.4)
        #expect(abs(p.time - 0.4) < 1e-6)
        p.step(by: 1)
        #expect(p.time > 0.45 && p.time < 0.6)
        p.step(by: 0)
        #expect(!p.isPlaying)
    }

    // MARK: - WindowsVideoState

    @Test("WindowsVideoState machines cover LayerChannel, EosPhase, Landing, AudioSkip, and off-lock Pipe")
    func windowsVideoStateMachines() {
        var ch: WindowsVideoState.LayerChannel<Int> = .initial
        #expect(WindowsVideoState.stepLayer(&ch, .ask(.init(640, 360))) == [.pokeDecoder])
        #expect(ch.followAction(hasLayer: false) == .create(.init(640, 360)))
        WindowsVideoState.stepLayer(&ch, .attach(7))
        WindowsVideoState.stepLayer(&ch, .notePresented(pts: 1.25, generation: 2))
        WindowsVideoState.stepLayer(&ch, .markShown(size: .init(640, 360), generation: 2))
        #expect(ch.isShowing(size: .init(640, 360), generation: 2))
        #expect(ch.presented(generation: 2) == 1.25)
        WindowsVideoState.stepLayer(&ch, .flush)
        #expect(ch.presented(generation: 2) == nil)

        var eos: WindowsVideoState.EosPhase = .open
        WindowsVideoState.stepEos(&eos, .clipEnded(generation: 1, audioEnd: 4.5))
        #expect(eos.isEnded(generation: 1))
        #expect(eos.audioEnd(generation: 1) == 4.5)
        #expect(WindowsVideoState.stepEos(&eos, .audioMuted(generation: 1)) == [.wakeUi])
        #expect(eos.audioEnd(generation: 1) == nil)

        // Exact seek past last frame triggers RetryLast
        var landing = WindowsVideoState.Landing.forSeek(target: 10.0, exact: true)
        let keptFirst = landing.keeps(time: 4.9, frame: 0.04)
        #expect(!keptFirst)
        let retryTarget = landing.ended()
        #expect(retryTarget == 4.9)
        let keptRetry = landing.keeps(time: 4.9, frame: 0.04)
        #expect(keptRetry)
        #expect(landing.isLanded)

        // Keyframe seek keeps first picture immediately
        var fast = WindowsVideoState.Landing.forSeek(target: 10.0, exact: false)
        let keptFast = fast.keeps(time: 2.0, frame: 0.04)
        #expect(keptFast)

        // Pipe.landSeeks unlocks inbox while executing slow seek
        let pipe = WindowsVideoState.Pipe<Int, Int>()
        pipe.withInbox { $0.seek = .init(to: 3.0, generation: 1, exact: true) }
        var landed: [Double] = []
        pipe.landSeeks { ask in
            landed.append(ask.to)
            // Re-locking inside seekFn proves the inbox lock was released!
            pipe.withInbox { inbox in
                if ask.to == 3.0 {
                    inbox.seek = .init(to: 5.0, generation: 2, exact: false)
                }
            }
        }
        #expect(landed == [3.0, 5.0])
    }

    // MARK: - NativeSurface, Shaders, Barriers & Pipeline Workers

    @Test("NativeSurface filtered/stamp, YCbCrMatrix#5/#6, unpackF16, 7-bit fade, and BT.709->sRGB")
    func nativeSurfaceAndShaderMath() throws {
        let surface = NativeSurface()
        let nearest = surface.filtered(.nearest)
        #expect(surface.imageFilter == .linear)
        #expect(nearest.imageFilter == .nearest)
        #expect(nearest.key == surface.key)

        let s0 = surface.stamp
        let bytes = try ByteFrame(
            width: 2,
            height: 1,
            format: .rgba,
            color: SurfaceColorInfo(matrix: .bt709, transfer: .bt709),
            planes: [Data([128, 128, 128, 255, 255, 0, 0, 255])]
        )
        try surface.pushBytes(bytes, frameId: 1)
        let s1 = surface.stamp
        #expect(s1.0 == s0.0 && s1.1 > s0.1)

        #if canImport(CoreVideo) && canImport(IOSurface) && canImport(Metal)
        #expect(CoreVideoPixelBuffer.parseYCbCrMatrixAttachment("YCbCrMatrix#5", width: 1920, height: 1080) == .bt601)
        #expect(CoreVideoPixelBuffer.parseYCbCrMatrixAttachment("YCbCrMatrix#6", width: 1920, height: 1080) == .bt601)
        #endif

        // Pure-u32 f16 decoding
        #expect(unpackSurfaceF16(0x0000) == 0.0)
        #expect(unpackSurfaceF16(0x3C00) == 1.0)
        #expect(unpackSurfaceF16(0xBC00) == -1.0)
        #expect(unpackSurfaceF16(0x4000) == 2.0)
        #expect(unpackSurfaceF16(0x7C00).isInfinite)
        #expect(unpackSurfaceF16(0x7E00).isNaN)

        // 7-bit offset + bit-7 stop-tag linear fallback (#1329)
        let packedWidth16: UInt32 = 0x4800 // +8.0 in f16
        let stopTaggedOffset: UInt32 = 0x80 | 64 // bit 7 set (stop-tagged), 7-bit offset = 64/127
        let (widths, offsets) = unpackSurfaceFade(SIMD4<UInt32>(packedWidth16, 0, stopTaggedOffset, 0))
        #expect(widths.x == -8.0) // negated to linear fallback!
        #expect(abs(offsets.x - (64.0 / 127.0)) < 1e-4)

        // Transfer code & BT.709 -> sRGB (#1927)
        #expect(surfaceTransferCode(transfer: .srgb, srgbBlend: false) == 0.0)
        #expect(surfaceTransferCode(transfer: .bt709, srgbBlend: false) == 1.0)
        #expect(surfaceTransferCode(transfer: .srgb, srgbBlend: true) == 2.0)
        #expect(surfaceTransferCode(transfer: .bt709, srgbBlend: true) == 3.0)

        let frame = NativeSurfaceVideoFrame(
            id: 1,
            size: (2, 1),
            format: .rgba,
            color: SurfaceColorInfo(matrix: .bt709, transfer: .bt709),
            orient: .up,
            source: .bytes(bytes)
        )
        let srgbSampler = try SurfacePlaneSampler(frame: frame, srgbBlend: true, filter: .nearest)
        let sampled = srgbSampler.sample(bufferPixel: SIMD2(0.25, 0.5), displaySize: SIMD2(4, 2), exact: false)
        let expected = ByteFrame.bt709ToSRGB(128.0 / 255.0)
        #expect(abs(sampled.x - expected) < 1e-5)
    }

    @Test("DmabufBarrier plans foreign vs external-fallback barriers and deduplicates handles")
    func dmabufBarrierPlanning() {
        #expect(DmabufBarrier.ExternalQueueFamily.fromExtensionSupport(true) == .foreign)
        #expect(DmabufBarrier.ExternalQueueFamily.fromExtensionSupport(false) == .externalFallback)

        let foreignAcq = DmabufBarrier.BarrierSpec.plan(phase: .acquire, external: .foreign, queueFamilyIndex: 3)
        #expect(foreignAcq.srcQueueFamily == DmabufBarrier.vkQueueFamilyForeignExt)
        #expect(foreignAcq.dstQueueFamily == 3)
        #expect(foreignAcq.oldLayout == .general && foreignAcq.newLayout == .transferSrcOptimal)
        #expect(foreignAcq.memoryBarrier == nil)

        let fallbackRel = DmabufBarrier.BarrierSpec.plan(phase: .release, external: .externalFallback, queueFamilyIndex: 3)
        #expect(fallbackRel.srcQueueFamily == 3)
        #expect(fallbackRel.dstQueueFamily == DmabufBarrier.vkQueueFamilyExternal)
        #expect(fallbackRel.memoryBarrier == DmabufBarrier.MemoryBarrierSpec(srcAccess: .transferRead, dstAccess: .memoryReadWrite))

        #expect(DmabufBarrier.dedupHandles([4, 2, 4, 9, 2, 1]) == [4, 2, 9, 1])
    }

    @Test("SurfacePipeline gate, parked resolves, completion/read workers, uniform cache, and timing pool")
    func surfacePipelineWorkersAndCaches() {
        let gate = SurfaceConfigureGate()
        let parked = ParkedResolves<Int>()
        parked.park(10)
        parked.park(20)
        gate.beginConfigure()
        var flushed: [Int] = []
        #expect(!parked.flush(gate: gate) { flushed.append(contentsOf: $0) })
        #expect(flushed.isEmpty)
        gate.endConfigure()
        #expect(parked.flush(gate: gate) { flushed.append(contentsOf: $0) })
        #expect(flushed == [10, 20])

        // CompletionWorker coalesces wakes and joins cleanly on stop
        let pollBox = CounterBox()
        let worker = SurfaceCompletionWorker {
            pollBox.increment()
            return .queueEmpty
        }
        worker.wake()
        let deadline = Date().addingTimeInterval(2.0)
        while pollBox.value < 1 && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.002)
        }
        #expect(pollBox.value >= 1)
        worker.stop()
        #expect(worker.wakeHandle.isStopped)

        // ReadWorker processes FIFO and stops cleanly
        let seen = SeenListBox()
        let reader = SurfaceReadWorker<Int> { item in
            seen.append(item)
            return true
        }
        #expect(reader.send(1))
        #expect(reader.send(2))
        let deadline2 = Date().addingTimeInterval(2.0)
        while seen.values.count < 2 && Date() < deadline2 {
            Thread.sleep(forTimeInterval: 0.002)
        }
        #expect(seen.values == [1, 2])
        reader.stop()
        #expect(reader.isStopped)
        #expect(!reader.send(3))

        // ReadWorker dropped without explicit stop() must deinit cleanly and exit its OS thread
        final class WeakReadWorker {
            weak var worker: SurfaceReadWorker<Int>?
        }
        let weakBox = WeakReadWorker()
        let droppedProcessed = SeenListBox()
        do {
            let ephemeral = SurfaceReadWorker<Int>(name: "rune-read-drop-test") { item in
                droppedProcessed.append(item)
                return true
            }
            weakBox.worker = ephemeral
            #expect(ephemeral.send(99))
            let waitDrop = Date().addingTimeInterval(2.0)
            while droppedProcessed.values.isEmpty && Date() < waitDrop {
                Thread.sleep(forTimeInterval: 0.002)
            }
        }
        #expect(droppedProcessed.values == [99])
        #expect(weakBox.worker == nil)

        // CompletionWorker rapid wake burst never drops a wakeup when transitioning through .queueEmpty
        let burstPolls = CounterBox()
        let burstDone = CounterBox()
        let burstWorker = SurfaceCompletionWorker {
            burstPolls.increment()
            if burstPolls.value <= 20 {
                return .queueEmpty
            }
            burstDone.increment()
            return .queueEmpty
        }
        for _ in 0..<25 {
            burstWorker.wake()
            Thread.sleep(forTimeInterval: 0.0005)
        }
        let burstDeadline = Date().addingTimeInterval(2.0)
        while burstPolls.value < 2 && Date() < burstDeadline {
            Thread.sleep(forTimeInterval: 0.002)
        }
        #expect(burstPolls.value >= 2)
        burstWorker.stop()
        #expect(burstWorker.wakeHandle.isStopped)

        // UniformCache skips identical uploads and stays coherent across stagingLost
        var cache = SurfaceUniformCache()
        let u1 = [UInt8](repeating: 1, count: 32)
        let up1 = cache.updateFull(u1, stagingLost: 0)
        #expect(up1)
        let up2 = cache.updateFull(u1, stagingLost: 0)
        #expect(!up2)
        let up3 = cache.updateViewport([UInt8](repeating: 1, count: 16), stagingLost: 0)
        #expect(!up3)
        let up4 = cache.updateViewport([UInt8](repeating: 2, count: 16), stagingLost: 0)
        #expect(up4)
        let up5 = cache.updateFull(u1, stagingLost: 1)
        #expect(up5)

        // TimingBufferPool recycles up to 8 slots
        let pool = SurfaceTimingBufferPool<Int>()
        let a = pool.acquire { 1 }
        pool.recycle(a)
        let b = pool.acquire { 2 }
        #expect(b == 1)
        #expect(pool.allocatedPairs == 1)
    }

    #if canImport(Metal)
    @Test("SurfaceRenderer defaults srgbBlend by format, compiles self-contained video MSL, and exposes surfaceTexture")
    func surfaceRendererMetalParity() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let srgbRenderer = try SurfaceRenderer(device: device, pixelFormat: .bgra8Unorm)
        #expect(srgbRenderer.srgbBlend == true)
        let linearRenderer = try SurfaceRenderer(device: device, pixelFormat: .bgra8Unorm_srgb)
        #expect(linearRenderer.srgbBlend == false)

        let surface = NativeSurface()
        let bytes = try ByteFrame(width: 4, height: 2, format: .bgra, color: .srgb, planes: [Data(repeating: 255, count: 4 * 2 * 4)])
        try surface.pushBytes(bytes, frameId: 9)
        let imported = try #require(try srgbRenderer.surfaceTexture(for: surface))
        #expect(imported.frameId == 9)
        #expect(imported.size == (4, 2))
        #expect(imported.planes.count == 1)
        #expect(imported.chroma == nil)
    }
    #endif

    private final class CounterBox: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func increment() { lock.withLock { count += 1 } }
        var value: Int { lock.withLock { count } }
    }

    private final class SeenListBox: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [Int] = []
        func append(_ x: Int) { lock.withLock { items.append(x) } }
        var values: [Int] { lock.withLock { items } }
    }
}
