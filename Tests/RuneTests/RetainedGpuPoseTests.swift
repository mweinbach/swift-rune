import Testing
import RuneRef
@testable import Rune

@MainActor
@Suite("Retained GPU pose submission")
struct RetainedGpuPoseTests {
    private let white = SIMD4<Float>(1, 1, 1, 1)
    private let red = SIMD4<Float>(1, 0, 0, 1)
    private let green = SIMD4<Float>(0, 1, 0, 1)
    private let blue = SIMD4<Float>(0, 0, 1, 1)
    private let yellow = SIMD4<Float>(1, 1, 0, 1)
    private let viewport = SIMD2<UInt32>(80, 40)

    private func box(_ rect: SIMD4<Float>, _ color: SIMD4<Float>) -> RenderInstance {
        RenderInstance(rect: rect, fill: color, params: SIMD4(0, KIND_RECT, 0, 1))
    }

    private func scene() -> PoseArmInput {
        let prefix = box(SIMD4(0, 0, 80, 40), blue)
        let first = box(SIMD4(10, 5, 10, 20), red)
        let second = box(SIMD4(20, 5, 10, 20), green)
        let suffix = box(SIMD4(65, 0, 4, 40), white)
        let plan = PosePlan(encodedFrameId: 81, layerId: 17, contentKey: 5,
                            prefixEnd: 1, retainedStart: 1, retainedEnd: 3, totalInstances: 4,
                            projection: SIMD4(-8, -6, 0, 0), scissorPx: SIMD4(22, 13, 13, 10),
                            chrome: [PoseChromeQuad(slot: 3, instance: suffix)])
        let base = RenderFrame(width: 80, height: 40, srgbBlend: true)
        return PoseArmInput(frame: base, prefix: [prefix], retained: [first, second], suffix: [suffix],
                            plan: plan, baseStreamRev: 99)
    }

    private func sceneWithStationaryLayers(blur: Float = 0) -> PoseArmInput {
        let prefix: [RenderInstance] = [
            box([0,0,80,40], blue),
            .beginLayer(bounds: [0,0,30,40], clip: NO_CLIP, spec: .init(opacity: 0.5)),
            box([0,0,30,40], red),
            .beginLayer(bounds: [14,3,16,30], clip: NO_CLIP, spec: .init(opacity: 0.8)),
            box([14,3,16,30], green), .endLayer(), .endLayer()
        ]
        let retained = [box([30,5,20,20], green)]
        let suffix: [RenderInstance] = [
            .beginLayer(bounds: [55,0,25,40], clip: NO_CLIP, spec: .init(opacity: 0.75, blur: blur)),
            box([55,0,25,40], white), .endLayer(), box([77,0,2,40], yellow)
        ]
        let plan = PosePlan(encodedFrameId: 82, layerId: 19, contentKey: 6,
                            prefixEnd: 7, retainedStart: 7, retainedEnd: 8, totalInstances: 12,
                            projection: .zero, scissorPx: [0,0,80,40],
                            chrome: [PoseChromeQuad(slot: 11, instance: suffix[3])])
        return PoseArmInput(frame: RenderFrame(width: 80, height: 40, srgbBlend: true),
                            prefix: prefix, retained: retained, suffix: suffix,
                            plan: plan, baseStreamRev: 120)
    }

    @Test func onlyCompleteStationaryScopesCanArm() throws {
        let input = sceneWithStationaryLayers()
        #expect(input.valid)
        #expect(input.stationaryScopes == [1...6, 8...10])
        let captures = try #require(PoseLayerCapture.plan(input))
        #expect(captures.count == 2)
        let crop = captures[1].crop(input.frame)
        #expect(crop.instances.count == 3)
        #expect(crop.clearColor == .zero)
        #expect(crop.width >= 25 && crop.height == 40)
        var invalid = input
        invalid.plan.retainedEnd = 10
        #expect(!invalid.valid)
        invalid = input
        invalid.plan.prefixEnd = 6
        invalid.plan.retainedStart = 6
        #expect(!invalid.valid)
        invalid = input
        invalid.frame.instances[1].params.w = layerScrollFadeBlurParam
        #expect(!invalid.valid)
        invalid = input
        invalid.plan.chrome[0].slot = 4
        #expect(!invalid.valid)
        let pose = PoseGpuState()
        pose.install(input, format: 5)
        #expect(!pose.canExecute(invalid.plan))
        var direct = input.plan
        direct.chrome[0].slot = 0
        #expect(pose.canExecute(direct))
    }

    @Test func unsupportedBrowserPoseMarkerUsesCurrentOrdinaryFrame() {
        var input = sceneWithStationaryLayers()
        input.frame.instances[1].params.w = layerScrollFadeBlurParam
        let driver = WebPresentationRenderer()
        driver.enabled = true
        driver.setViewport(viewport)
        var fallback = input.frame
        fallback.instances = [box([0,0,80,40], yellow)]
        var count = 0
        driver.stagePoseArm(input) { count += 1; return fallback }
        let submitted = driver.prepare(input.frame)
        #expect(driver.packet == nil && !driver.isPoseArmed())
        #expect(count == 1)
        #expect(submitted.instances == fallback.instances)
    }

    @Test func refusesInvalidBoundariesMarkersAndChrome() {
        let input = scene()
        #expect(input.valid)
        let mismatch = PoseArmInput(frame: input.frame, prefix: [], retained: input.frame.instances, suffix: [],
                                    plan: input.plan)
        #expect(!mismatch.valid)
        let changes: [(inout PoseArmInput) -> Void] = [
            { $0.plan.prefixEnd = 2 }, { $0.plan.retainedStart = 4 }, { $0.plan.retainedEnd = 5 },
            { $0.plan.totalInstances = 5 }, { $0.plan.projection.z = 1 }, { $0.plan.projection.x = .nan },
            { $0.plan.chromeCount = 3 }, { $0.plan.chromeCount = 2 }, { $0.plan.chrome[0].slot = 1 },
            { $0.plan.chrome[0].slot = 4 }, { $0.plan.chrome[0].instance.params.y = KIND_GLYPH },
            { $0.plan.chrome[0].instance.fade.w = 1 }, { $0.frame.instances[3].fade.z = 1 },
            { $0.frame.instances[3].params.y = KIND_IMAGE }, { $0.frame.instances[2].params.y = KIND_LAYER },
            { $0.frame.instances[1].params.y = KIND_BACKDROP_BLUR }, { $0.frame.instances[0].params.y = KIND_EFFECT },
            { $0.plan.chrome.append($0.plan.chrome[0]); $0.plan.chromeCount = 2 },
        ]
        for (index, change) in changes.enumerated() {
            var invalid = input
            change(&invalid)
            #expect(!invalid.valid, "invalid retained pose case \(index)")
        }
        var clipped = input.plan
        clipped.scissorPx = SIMD4(30, 20, .max, .max)
        #expect(clipped.clampedScissor(to: viewport) == SIMD4(30, 20, 50, 20))
        clipped.scissorPx = SIMD4(.max, .max, .max, .max)
        #expect(clipped.clampedScissor(to: viewport) == SIMD4(80, 40, 0, 0))
    }

    @Test func byteExactChromeAndTelemetryAdvanceOnlyAfterSuccessfulEncoding() throws {
        let input = scene()
        let pose = PoseGpuState()
        pose.install(input, format: 5)
        var plan = input.plan
        let original = try #require(pose.writes(plan))
        #expect(original.submit == .projectionOnly && pose.poseDraws == 0)
        pose.didSubmit(original)
        plan.chrome[0].instance.uv.x = -0.0
        let changed = try #require(pose.writes(plan))
        #expect(changed.submit.chromeBytesWritten == 128 && pose.chromeBytes == 0)
        let retry = try #require(pose.writes(plan))
        #expect(retry.submit == changed.submit)
        pose.didSubmit(retry)
        #expect(pose.lastSubmit?.chromeBytesWritten == 128)
        let repeated = try #require(pose.writes(plan))
        #expect(repeated.submit == .projectionOnly && pose.lastSubmit == nil)
        pose.didSubmit(repeated)
        #expect(pose.projectionWrites == 3 && pose.chromeQuadWrites == 1 && pose.chromeBytes == 128)
        let taken = pose.takeLastSubmit()
        #expect(taken == .projectionOnly && pose.takeLastSubmit() == nil)
        let before = pose.bindingEpoch
        pose.disarm()
        #expect(!pose.canExecute(plan) && pose.bindingEpoch != before)
    }

    @Test func switchingChromeOrderNeverHidesAChangedResidentSlot() throws {
        var input = scene()
        let prefix = PoseChromeQuad(slot: 0, instance: input.frame.instances[0])
        input.plan.chrome.append(prefix)
        input.plan.chromeCount = 2
        let state = PoseGpuState()
        state.install(input, format: 1)
        var plan = input.plan
        plan.chrome.swapAt(0, 1)
        let swapped = try #require(state.writes(plan))
        #expect(swapped.submit == .projectionOnly)
        state.didSubmit(swapped)
        plan.chromeCount = 1
        plan.chrome[0] = input.plan.chrome[0]
        plan.chrome[0].instance.fill = red
        let single = try #require(state.writes(plan))
        #expect(single.submit.chromeQuadsWritten == 1)
        state.didSubmit(single)
        var both = input.plan
        both.chrome.swapAt(0, 1)
        let restored = try #require(state.writes(both))
        #expect(restored.changed & 2 != 0)
    }

    #if canImport(CRuneOffscreenGL) || canImport(Metal)
    private func renderer(_ gpu: OffscreenGPURenderer) -> any PoseRenderer {
        #if canImport(Metal)
        return gpu.metal
        #else
        return gpu.gl
        #endif
    }

    private func sample(_ frame: Frame, _ x: Int, _ y: Int) -> [UInt8] {
        let start = (frame.width * y + x) * 4
        return Array(frame.rgba[start..<start + 4])
    }

    #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    @Test func outlineAdoptionDisarmsAPoseButKeepsItsCurrentScrollFallback() throws {
        try withTestGLTarget { driver, capture in
            let input = scene()
            driver.stagePoseArm(input)
            _ = try capture(80, 40) { try driver.draw(input.frame) }
            #expect(driver.isPoseArmed())
            let epochs = driver.poseEpochs()
            var calls = 0
            driver.stagePoseOp(.poseOnly(input.plan)) {
                calls += 1
                var frame = input.frame
                frame.instances[0].fill = self.yellow
                return frame
            }
            #expect(driver.prepareOutlineText(lcd: false).outlines)
            #expect(driver.lastInstances() == nil)
            #expect(!driver.isPoseArmed())
            #expect(driver.poseEpochs().1 != epochs.1)
            let fallback = try capture(80, 40) { try driver.draw(input.frame) }
            #expect(calls == 1)
            #expect(sample(fallback, 3, 3) == [255, 255, 0, 255])
            #expect(driver.gpuPose.stagedFallback == nil)
            driver.stagePoseArm(input)
            let resumed = try capture(80, 40) { try driver.draw(input.frame) }
            #expect(driver.isPoseArmed() && driver.poseDraws() == 1)
            #expect(sample(resumed, 3, 3) == [0, 0, 255, 255])
        }
    }
    #endif

    @Test func stalePoseRecomposesCurrentContentOnceOnTheOwnerThread() throws {
        let gpu = try OffscreenGPURenderer()
        let driver = renderer(gpu)
        let input = scene()
        var calls = 0
        let fallback = {
            calls += 1
            var updated = input.frame
            updated.instances[0].fill = yellow
            return updated
        }
        driver.stagePoseArm(input, fallback: fallback)
        _ = try gpu.renderOffscreen(input.frame)
        #expect(driver.gpuPose.stagedFallback == nil && calls == 0)
        driver.stagePoseOp(.poseOnly(input.plan), fallback: fallback)
        _ = try gpu.renderOffscreen(input.frame)
        #expect(driver.gpuPose.stagedFallback == nil && calls == 0)
        var stale = input.plan
        stale.contentKey = 99
        driver.stagePoseOp(.poseOnly(stale), fallback: fallback)
        let current = try gpu.renderOffscreen(input.frame)
        #expect(calls == 1 && !driver.isPoseArmed() && driver.takeLastPoseSubmit() == nil)
        #expect(sample(current, 3, 3) == [255, 255, 0, 255])
        driver.stagePoseOp(.poseOnly(stale), fallback: fallback)
        driver.clearStagedPose()
        #expect(driver.gpuPose.stagedFallback == nil)
        let original = try gpu.renderOffscreen(input.frame)
        #expect(calls == 1 && sample(original, 3, 3) == [0, 0, 255, 255])
    }

    @Test func isolatedPrefixAndSuffixStayFixedAcrossPoseSubmissions() throws {
        let gpu = try OffscreenGPURenderer()
        let driver = renderer(gpu)
        for sigma: Float in [0, 3] {
            let input = sceneWithStationaryLayers(blur: sigma)
            let ordinary = try gpu.renderOffscreen(input.frame)
            driver.stagePoseArm(input)
            let armed = try gpu.renderOffscreen(input.frame)
            try #require(driver.isPoseArmed())
            #expect(driver.lastPoseSubmit() == .projectionOnly)
            for (x, y) in [(3, 4), (20, 12), (32, 10), (60, 20), (77, 10)] {
                let expected = sample(ordinary, x, y), actual = sample(armed, x, y)
                #expect(zip(expected, actual).allSatisfy { abs(Int($0) - Int($1)) <= 1 })
            }
            var moved = input.plan
            moved.projection = [-7,0,0,0]
            driver.stagePoseOp(.poseOnly(moved))
            let shifted = try gpu.renderOffscreen(input.frame)
            #expect(driver.lastPoseSubmit() == .projectionOnly)
            #expect(sample(shifted, 32, 10) == [0,0,255,255])
            #expect(sample(shifted, 60, 10) == sample(armed, 60, 10))
            #expect(sample(shifted, 20, 12) == sample(armed, 20, 12))
            #expect(sample(shifted, 77, 10) == sample(armed, 77, 10))
            driver.disarmPose()
        }
    }

    @Test func translatedReadbackAndBoundedChromePreserveStaticPixels() throws {
        let gpu = try OffscreenGPURenderer()
        let driver = renderer(gpu)
        let input = scene()
        let base = input.frame
        driver.stagePoseArm(input)
        let active = try gpu.renderOffscreen(base)
        #expect(driver.isPoseArmed() && driver.takeStagedPoseOp() == nil)
        #expect(driver.isArmedFor(layerId: 17, contentKey: 5, baseStreamRev: 99, viewport: viewport))
        #expect(!driver.isArmedFor(layerId: 17, contentKey: 5, baseStreamRev: 100, viewport: viewport))
        #expect(!driver.canPreflightPose(layerId: 17, contentKey: 55, viewport: viewport))
        #expect(driver.lastPoseSubmit() == .projectionOnly)
        #expect(sample(active, 15, 10) == [0, 0, 255, 255])
        #expect(sample(active, 21, 16) == [0, 0, 255, 255])
        #expect(sample(active, 22, 16) == [255, 0, 0, 255])
        #expect(sample(active, 27, 22) == [255, 0, 0, 255])
        #expect(sample(active, 28, 22) == [0, 255, 0, 255])
        #expect(sample(active, 34, 13) == [0, 255, 0, 255])
        #expect(sample(active, 35, 13) == [0, 0, 255, 255])
        #expect(sample(active, 32, 23) == [0, 0, 255, 255])
        #expect(sample(active, 67, 12) == [255, 255, 255, 255])
        let initialStats = try #require(gpu.uploadFastPathSnapshot())

        var plan = input.plan
        plan.encodedFrameId = 82
        plan.projection = SIMD4(1.5, 0, 0, 0)
        plan.scissorPx = SIMD4(0, 0, .max, .max)
        plan.chrome[0].instance = box(SIMD4(45, 4, 4, 26), yellow)
        driver.stagePoseOp(.poseOnly(plan))
        let updated = try gpu.renderOffscreen(base)
        #expect(driver.lastPoseSubmit() == .withChromeQuads(wroteProjection: true, chromeQuadsWritten: 1))
        #expect(sample(updated, 12, 10) == [255, 0, 0, 255])
        #expect(sample(updated, 19, 10) == [0, 255, 0, 255])
        #expect(sample(updated, 65, 10) == [0, 0, 255, 255])
        #expect(sample(updated, 47, 12) == [255, 255, 0, 255])
        driver.stagePoseOp(.poseOnly(plan))
        let same = try gpu.renderOffscreen(base)
        #expect(driver.lastPoseSubmit() == .projectionOnly)
        #expect(updated.rgba == same.rgba)

        plan.scissorPx = .zero
        plan.chrome = [PoseChromeQuad(slot: 0, instance: box(SIMD4(0, 0, 80, 40), red)), input.plan.chrome[0]]
        plan.chromeCount = 2
        driver.stagePoseOp(.poseOnly(plan))
        let empty = try gpu.renderOffscreen(base)
        #expect(sample(empty, 19, 10) == [255, 0, 0, 255])
        #expect(sample(empty, 65, 10) == [255, 255, 255, 255])
        #expect(driver.poseDraws() == 4 && driver.pose16BWrites() == 4)
        #expect(driver.poseChromeBytes() == 384 && driver.poseChromeQuadWrites() == 3)
        let taken = driver.takeLastPoseSubmit()
        #expect(taken?.chromeQuadsWritten == 2 && driver.lastPoseSubmit() == nil)
        let final = try #require(gpu.uploadFastPathSnapshot())
        #expect(final.uploadedBytes == initialStats.uploadedBytes && final.writeCalls == initialStats.writeCalls)

        let ordinary = try gpu.renderOffscreen(base)
        #expect(!driver.isPoseArmed())
        #expect(sample(ordinary, 15, 10) == [255, 0, 0, 255])
        #expect(sample(ordinary, 25, 12) == [0, 255, 0, 255])
        #expect(sample(ordinary, 31, 12) == [0, 0, 255, 255])
        #expect(sample(ordinary, 66, 12) == [255, 255, 255, 255])
    }

    @Test func movingImageAndGlyphUseArmedOverflowPagesAndLocalClip() throws {
        let gpu = try OffscreenGPURenderer()
        let driver = renderer(gpu)
        var input = scene()
        input.frame.glyphPages = [
            R8Atlas(width: 1, height: 1, texels: [0]),
            R8Atlas(width: 10, height: 20, texels: [UInt8](repeating: 255, count: 200))
        ]
        input.frame.imagePages = [
            RGBA8Atlas(width: 1, height: 1, texels: [255, 0, 0, 255]),
            RGBA8Atlas(width: 1, height: 1, texels: [0, 255, 0, 255])
        ]
        input.frame.instances[1] = RenderInstance(
            rect: SIMD4(10, 5, 10, 20), fill: yellow, params: SIMD4(0, KIND_GLYPH, 1, 1),
            clip: SIMD4(13, 6, 18, 20))
        input.frame.instances[2] = RenderInstance(
            rect: SIMD4(20, 5, 10, 20), fill: white, params: SIMD4(1, KIND_IMAGE, 0, 1),
            uv: SIMD4(0, 0, 1, 1))
        input.plan.scissorPx = SIMD4(0, 0, .max, .max)
        driver.stagePoseArm(input)
        let posed = try gpu.renderOffscreen(input.frame)
        #expect(driver.isPoseArmed())
        #expect(sample(posed, 19, 16) == [0, 0, 255, 255])
        #expect(sample(posed, 22, 16) == [255, 255, 0, 255])
        #expect(sample(posed, 26, 16) == [0, 0, 255, 255])
        #expect(sample(posed, 31, 16) == [0, 255, 0, 255])
        var next = input.plan
        next.projection = .zero
        driver.stagePoseOp(.poseOnly(next))
        let unposed = try gpu.renderOffscreen(input.frame)
        #expect(driver.lastPoseSubmit() == .projectionOnly)
        #expect(sample(unposed, 14, 10) == [255, 255, 0, 255])
        #expect(sample(unposed, 25, 10) == [0, 255, 0, 255])
        let ordinary = try gpu.renderOffscreen(input.frame)
        #expect(unposed.rgba == ordinary.rgba)
    }

    @Test func staleRevisionAndResizeRetireThenResumeWithoutAStaleUpload() throws {
        let gpu = try OffscreenGPURenderer()
        let driver = renderer(gpu)
        let input = scene()
        var fallback = input.frame
        fallback.instances = [box(SIMD4(0, 0, 80, 40), yellow)]
        driver.stagePoseOp(.armAndDraw(plan: input.plan, baseStreamRev: input.baseStreamRev + 1), armInput: input)
        let refused = try gpu.renderOffscreen(fallback)
        #expect(sample(refused, 24, 14) == [255, 255, 0, 255])
        #expect(!driver.isPoseArmed() && driver.lastPoseSubmit() == nil)
        driver.stagePoseArm(input)
        let posed = try gpu.renderOffscreen(fallback)
        #expect(sample(posed, 24, 14) == [255, 0, 0, 255])
        let epochs = driver.poseEpochs()
        fallback.width = 79
        driver.stagePoseOp(.poseOnly(input.plan))
        let resized = try gpu.renderOffscreen(fallback)
        #expect(sample(resized, 24, 14) == [255, 255, 0, 255])
        #expect(!driver.isPoseArmed() && driver.lastPoseSubmit() == nil)
        fallback.width = 80
        driver.stagePoseArm(input)
        let resumed = try gpu.renderOffscreen(fallback)
        #expect(resumed.rgba == posed.rgba)
        let refreshed = driver.poseEpochs()
        #expect(refreshed.0 != epochs.0 && refreshed.1 != epochs.1)
    }
    #endif
}
