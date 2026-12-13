import Testing
@testable import Rune
#if canImport(Metal) && canImport(QuartzCore)
import Metal
#endif

@Suite("Retained damage memory")
struct DamageMemoryTests {
    private func rect(_ x: Float) -> RenderInstance {
        RenderInstance(rect: SIMD4(x, 1, 8, 8), fill: SIMD4(repeating: 1),
                       params: SIMD4(0, KIND_RECT, 0, 1), clip: NO_CLIP)
    }

    private func frame(_ x: Float, _ generation: UInt64) -> RenderFrame {
        var frame = RenderFrame(width: 256, height: 128, instances: [rect(x), rect(200)])
        frame.instanceStream = InstanceStream(paint: 1, generation: generation, scaleBits: 0,
                                              viewportBits: .zero, textEmitKey: 0, glyphResets: 0)
        frame.imagePageRevisions = [1]
        frame.glyphPageRevisions = [1]
        frame.imageDamage = .none
        return frame
    }

    @Test func scratchReleasesSparesWithoutInvalidatingSubmittedRuns() throws {
        var scratch = DamageCullScratch()
        let size: DamageCull.Size = (256, 128)
        let burst = Array(repeating: rect(5), count: 8_192)
        let area = SIMD4<Int32>(0, 0, 64, 64)
        let prior = try scratch.cull(burst, size: size, rects: Array(repeating: area, count: 8))
        #expect(scratch.shares(prior))
        let now = try scratch.cull([rect(100), rect(3)], size: size, rects: [area])
        #expect(!scratch.shares(prior))
        let peak = scratch.storageBytes
        scratch.trimUnused()
        #expect(scratch.storageBytes < peak / 2)
        #expect(now.runs == [[1..<2]])
        #expect(prior.runs == Array(repeating: [0..<8192], count: 8))
        let retained = scratch.storageBytes
        scratch.trimUnused()
        #expect(scratch.storageBytes == retained)
        try scratch.sync([], size: size)
        _ = try scratch.cull([], size: size, rects: [])
        scratch.trimUnused()
        #expect(scratch.storageBytes == 0)
    }

    @Test func occlusionTrimReleasesDeepScopesAndKeepsSmallVisibilityValid() {
        var visibility = InstanceOcclusion()
        let begin = RenderInstance.beginLayer(bounds: SIMD4(0, 0, 80, 80), clip: NO_CLIP,
                                               spec: LayerSpec(opacity: 0.5))
        let nested = Array(repeating: begin, count: 96) +
            Array(repeating: RenderInstance.endLayer(), count: 96)
        visibility.rebuild(nested)
        #expect(visibility.heapBytes >= 96 * MemoryLayout<Int>.stride)
        let cover = RenderInstance(rect: SIMD4(0, 0, 1000, 1000), fill: SIMD4(repeating: 1),
                                   params: SIMD4(0, KIND_RECT, 0, 1), clip: NO_CLIP)
        var small = rect(20)
        small.rect.y = 20
        visibility.rebuild(Array(repeating: small, count: 2999) + [cover], fences: Array(0..<128))
        let peak = visibility.heapBytes
        #expect(visibility.occludedBy.count == 3000)
        visibility.rebuild(Array(repeating: small, count: 99) + [cover], fences: [1, 2, 3, 4])
        #expect(visibility.heapBytes >= peak && visibility.coveringIndex(for: 90) == 99)
        visibility.trimUnused()
        #expect(visibility.heapBytes < peak && visibility.occludedBy.capacity <= 2048)
        #expect(visibility.surfaceFences.capacity <= 32 && visibility.coveringIndex(for: 90) == 99)
        visibility.rebuild([small])
        visibility.trimUnused()
        #expect(visibility.heapBytes == 0)
    }

    @Test func trimWaitsUntilCapacityExceedsTwiceTheWarmFloor() {
        var items: [UInt8] = [1, 2, 3]
        items.reserveCapacity(200)
        let warm = items.capacity
        DamageMemory.trim(&items, floor: warm / 2 + 1)
        #expect(items.capacity == warm)
        DamageMemory.trim(&items, floor: 16)
        #expect(items.capacity < warm && items.capacity >= 16)
        #expect(items == [1, 2, 3])
        items.removeAll(keepingCapacity: true)
        DamageMemory.trim(&items, floor: 1024)
        #expect(items.capacity == 0)
    }

    @Test func damageGaugeIsPerOwnerAndResetsOnRelease() {
        guard !FrameDamage.wholeFrames else { return }
        let a = frame(10, 1), b = frame(12, 2), c = frame(14, 3)
        var damage = HardwareFrameDamage()
        #expect(damage.gaugeBytes == 0)
        _ = damage.plan(a, previous: nil, flat: true, skipPrefix: 0, swap: 1)
        _ = damage.plan(b, previous: a.instances, flat: true, skipPrefix: 0, swap: 1)
        #expect(damage.gaugeBytes > 0)
        var fork = damage
        fork.reset()
        #expect(fork.gaugeBytes == 0)
        #expect(damage.gaugeBytes > 0)
        damage.trimUnused()
        let next = damage.plan(c, previous: b.instances, flat: true, skipPrefix: 0, swap: 1)
        if case let .part(_, present) = next?.plan {
            #expect(!present.isEmpty)
        } else { Issue.record("Trimming lost the live frame receipt") }
        damage.reset()
        #expect(damage.gaugeBytes == 0)
    }

    @Test func dirtyRectProjectionClampsBeforeNarrowing() {
        var extreme = rect(-1e30)
        extreme.clip = SIMD4(-1e35, -1e35, 1e35, 1e35)
        extreme.rect.z = 2e30
        let r = RetainedDamagePolicy.pixelBounds(of: extreme, width: .max, height: .max)
        #expect(r.x == 0 && r.z == .max && r.y == 0 && r.w == 10)
        extreme.rect.x = 1e30
        #expect(RetainedDamagePolicy.gatherDirtyRects(instances: [extreme], width: .max, height: .max).isEmpty)
    }

    #if (canImport(Metal) && canImport(QuartzCore)) || ((os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL))
    // crates/rune/src/render/damaged/unfocus_tests.rs
    @Test @MainActor func sustainedUnfocusReleasesTheCopyAndParkedLayerThenRecovers() throws {
        guard !FrameDamage.wholeFrames else { return }
        #if canImport(Metal)
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        #endif
        let renderer = try OffscreenGPURenderer()
        let scene = frame(4, 1)
        var layered = scene
        layered.instances += [
            RenderInstance.beginLayer(bounds: SIMD4(4, 0, 40, 40), clip: NO_CLIP, spec: LayerSpec(opacity: 0.6)),
            rect(8), rect(12), RenderInstance.endLayer()
        ]
        _ = try renderer.renderOffscreen(layered)
        func draw(_ i: Int) throws {
            let next = frame(Float(i + 2), UInt64(i + 1))
            #if canImport(Metal)
            let backend = renderer.metal
            _ = try backend.renderEngine.renderOffscreen(next, commandQueue: backend.commandQueue) { target, buffer in
                backend.armDamage(rects: [SIMD4(0, 0, 48, 24)], clear: next.clearColor, size: (256, 128),
                                  format: target.pixelFormat, copyDst: true)
                try backend.encodeUI(frame: next, into: target, commandBuffer: buffer).get()
            }
            #else
            _ = try renderer.renderOffscreen(next)
            #endif
        }
        for i in 1...3 { try draw(i) }
        let ready = renderer.gpuResourceUsage()
        #expect(ready.bytes(.damageCopy) >= 256 * 128 * 4)
        #expect(ready.bytes(.layerTargetsSpare) > 0)

        let t = ContinuousClock.Instant.now
        #expect(!renderer.onWindowFocus(false, at: t))
        #expect(!renderer.trimUnfocusedResources(at: t + .milliseconds(1_999)))
        #expect(renderer.gpuResourceUsage().bytes(.damageCopy) == ready.bytes(.damageCopy))
        #expect(!renderer.onWindowFocus(true, at: t + .milliseconds(1_999)))
        #expect(!renderer.trimUnfocusedResources(at: t + .milliseconds(3_500)))
        #expect(renderer.gpuResourceUsage().bytes(.layerTargetsSpare) == ready.bytes(.layerTargetsSpare))

        let t1 = t + .milliseconds(3_600)
        #expect(!renderer.onWindowFocus(false, at: t1))
        #expect(!renderer.onWindowFocus(false, at: t1 + .milliseconds(500)))
        #expect(renderer.trimUnfocusedResources(at: t1 + .seconds(2)))
        let released = renderer.gpuResourceUsage()
        #expect(released.bytes(.damageCopy) == 0)
        #expect(released.bytes(.layerTargetsSpare) == 0)
        renderer.releaseDamageCopy()
        #expect(renderer.isDamageSustainedUnfocused(at: t1 + .seconds(3)))
        #expect(!renderer.trimUnfocusedResources(at: t1 + .seconds(3)))
        #expect(!renderer.onWindowFocus(true, at: t1 + .seconds(4)))
        #expect(!renderer.isDamageSustainedUnfocused(at: t1 + .seconds(5)))
        for i in 4...6 { try draw(i) }
        #expect(renderer.gpuResourceUsage().bytes(.damageCopy) >= 256 * 128 * 4)
    }
    #endif

    #if canImport(Metal) && canImport(QuartzCore)
    @Test @MainActor func metalDisarmDoesNotAgeTheCurrentTextureAndCopyRequestsUseAnExactBlit() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let renderer = try MetalRenderer(device: device)
        let full = try MetalRenderer(device: device)
        let size: (UInt32, UInt32) = (256, 128)
        let draw = [SIMD4<UInt32>(0, 0, 48, 24)]
        for i in 1...4 {
            let scene = frame(Float(i * 2), UInt64(i))
            let image = try renderer.renderEngine.renderOffscreen(scene, commandQueue: renderer.commandQueue) { target, commands in
                renderer.armDamage(rects: draw, clear: scene.clearColor, size: size,
                                   format: target.pixelFormat, copyDst: i.isMultiple(of: 2))
                try renderer.encodeUI(frame: scene, into: target, commandBuffer: commands).get()
            }
            let expected = try full.renderOffscreen(scene)
            #expect(image.rgba == expected.rgba)
            let result = renderer.damageDrawn()
            if i > 1 {
                #expect(renderer.lastDamageRestore == .blit)
                let before = try #require(renderer.retainedDamageResidency())
                #expect(before.current && before.bytes >= 256 * 128 * 4)
                #expect(!renderer.trimDamageActive())
                if i > 2 { #expect(result == .success(.partial)) }
            }
        }
        let current = try #require(renderer.retainedDamageResidency())
        renderer.armDamage(rects: draw, clear: .zero, size: size,
                           format: .bgra8Unorm_srgb, copyDst: true)
        renderer.disarmDamage()
        #expect(!renderer.isDamageArmed)
        let after = try #require(renderer.retainedDamageResidency())
        #expect(current.bytes == after.bytes && after.current)
        #expect(renderer.trimDamageIdle())
        #expect(!renderer.trimDamageIdle())
        #expect(renderer.retainedDamageResidency() == nil)
        #expect(renderer.lastDamageRestore == nil)
    }
    #endif

    #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    #if !canImport(Metal)
    @Test @MainActor func unfocusedAnimationKeepsOnlyTheRequiredDisplayRoot() throws {
        guard !FrameDamage.wholeFrames else { return }
        let renderer = try OffscreenGPURenderer()
        let start = try renderer.renderOffscreen(frame(2, 1))
        #expect(renderer.gl.retainedDamageResidency()?.current == true)
        #expect(!renderer.onWindowFocus(false, at: .now - .seconds(3)))
        for i in 2...3 {
            let output = try renderer.renderOffscreen(frame(Float(i * 2), UInt64(i)))
            #expect(output.rgba != start.rgba)
            #expect(renderer.gl.retainedDamageResidency()?.current == false)
            #expect(renderer.gl.presentedDamageRects() == nil)
            #expect(renderer.gl.damageGaugeBytes == 0)
            #expect(renderer.isDamageSustainedUnfocused())
        }
        #expect(!renderer.onWindowFocus(true))
        _ = try renderer.renderOffscreen(frame(8, 4))
        #expect(renderer.gl.retainedDamageResidency()?.current == true)
    }
    #endif

    @Test @MainActor func gpuReleaseAndRestReleaseDamageGauge() throws {
        guard !FrameDamage.wholeFrames else { return }
        let context = try OffscreenGLContext()
        defer { context.close() }
        let renderer = try PortableGLRenderer(resolve: OffscreenGLContext.resolve,
                                              isGLES: OffscreenGLContext.isGLES,
                                              bundledShaderAssets: true,
                                              shaderSource: PortableGLRenderer.bundledShader)
        defer { renderer.close() }
        for i in 1...3 {
            let scene = frame(Float(i * 2), UInt64(i))
            _ = try context.withFramebuffer(width: scene.width, height: scene.height) { try renderer.draw(scene) }
            let target = try #require(renderer.retainedDamageResidency())
            #expect(target.bytes >= 4 * 128 * 256 && target.current)
            #expect(renderer.lastDamageRestore == .blit)
            #expect(!renderer.trimDamageActive())
            #expect(renderer.damageGaugeBytes > 0)
            #expect(renderer.uploadGaugeBytes >= scene.instances.count * 128)
            switch i {
            case 1: renderer.releaseDamageCopy()
            case 2: renderer.giveBackForWindowRest(all: false)
            default: renderer.close()
            }
            #expect(renderer.damageGaugeBytes == 0)
            #expect(renderer.retainedDamageResidency() == nil)
            #expect(renderer.lastDamageRestore == nil)
            if i == 3 { #expect(renderer.uploadGaugeBytes == 0) }
        }
    }
    #endif
}
