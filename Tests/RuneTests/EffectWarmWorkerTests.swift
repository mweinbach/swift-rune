import Foundation
import Testing
@testable import Rune
#if canImport(Dispatch)
import Dispatch
#endif
#if canImport(Metal)
import Metal
#endif

@Suite("Demand-driven effect compilation")
struct EffectWarmWorkerTests {
    @Test func pollingConsumesOnlyTheCurrentDriverAnswerOutsideAFrame() {
        let breakers = PipelineBreakers()
        let stale = UberCheckAnswer()
        breakers.beginCheck(.isolation, answer: stale)
        breakers.shaderChanged()
        stale.resolve(error: "Stale")
        #expect(!breakers.pollChecks())
        let accept = UberCheckAnswer(), refuse = UberCheckAnswer()
        breakers.beginCheck(.isolation, answer: accept)
        breakers.beginCheck(.plusLighter, answer: refuse)
        #expect(!breakers.pollChecks())
        #expect(breakers.checkingGpu(.plusLighter) { 10 } == nil)
        accept.resolve(error: nil)
        refuse.resolve(error: "Unsupported blend mode")
        var failures: [BreakerFeature] = []
        let changed = breakers.pollChecks { feature, reason in
            #expect(reason == "Unsupported blend mode")
            #expect(breakers.isBroken(feature))
            failures.append(feature)
        }
        #expect(changed && failures == [.plusLighter])
        #expect(breakers.health(for: .isolation) == .working)
        #expect(!breakers.pollChecks())
        #expect(breakers.checkingGpu(.plusLighter) { 10 } == nil)
        breakers.shaderChanged()
        #expect(breakers.checkingGpu(.plusLighter) { 10 } == 10)
    }

    @Test func firstFrameNamesOnlyVisibleIsolatedLayerFeatures() {
        let bounds = SIMD4<Float>(0, 0, 32, 32)
        func begin(_ spec: LayerSpec = LayerSpec()) -> RenderInstance {
            .beginLayer(bounds: bounds, clip: NO_CLIP, spec: spec)
        }
        let end = RenderInstance.endLayer()
        let plain = RenderInstance(rect: bounds)
        #expect(neededLayerFeatures([plain, begin(), plain, end]).isEmpty)
        let additive = begin(LayerSpec(blend: .plusLighter))
        let blur = begin(LayerSpec(blur: 4))
        #expect(neededLayerFeatures([begin(LayerSpec(opacity: 0)), additive, blur, plain, end, end, end]).isEmpty)
        #expect(neededLayerFeatures([begin(LayerSpec(opacity: 0.5)), plain, end]) == .isolation)
        #expect(neededLayerFeatures([additive, plain, end]) == [.isolation, .plusLighter])
        #expect(neededLayerFeatures([blur, plain, end]) == [.isolation, .layerBlur])
        #expect(neededLayerFeatures([.beginLayer(bounds: bounds, clip: SIMD4(0, 0, 16, 16)), plain, end]) == .isolation)
        for tag in [layerMaskParam, layerMotionBlurParam, layerScrollFadeBlurParam, layerShaderParam, 1] {
            var filtered = begin()
            filtered.params.w = tag
            #expect(neededLayerFeatures([filtered, plain, end]) == .isolation)
        }
    }

    @Test func appAndWindowOptInByNameOrBoolean() {
        let app = App(state: ()) { _, _ in el() }
        #expect(app.prewarmEffectsValue == .none)
        #expect(AppWindowSpec(app: app).prewarmEffects == .none)
        let enabled = app.prewarmEffects(true)
        #expect(enabled.prewarmEffectsValue == .allEffects)
        let named = enabled.prewarmEffects([.plusLighter, .layerBlur])
        let window = AppWindowSpec(app: named)
        #expect(window.prewarmEffects == [.plusLighter, .layerBlur])
        #expect(window.prewarmEffects(false).prewarmEffects == .none)
        #expect(window.prewarmEffects(.backdropBlur).prewarmEffects == .backdropBlur)
        #expect(SharedWindowSettings(window).prewarm == named.prewarmEffectsValue)
    }

    #if canImport(Dispatch) && !os(WASI)
    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var recorded: [PrewarmEffects] = []
        var entries: [PrewarmEffects] { lock.withLock { recorded } }
        func record(_ effect: PrewarmEffects) { lock.withLock { recorded.append(effect) } }
    }

    @Test func completesOnlyNamedAndUnclaimedEffectsOnce() throws {
        let worker = EffectWarmWorker<Int>(quiet: 0, limit: 0)
        let recorder = Recorder()
        #expect(worker.afterFrame(built: [], build: { _ in 0 }) == nil)
        worker.setWanted(.all)
        let start = try #require(worker.afterFrame(built: .plusLighter) { effect in
            recorder.record(effect)
            return Int(effect.rawValue)
        })
        #expect(!worker.active)
        #expect(recorder.entries.isEmpty)
        #expect(worker.harvest(.layerBlur) == nil)
        start(true)
        start(true)
        worker.wait()
        #expect(recorder.entries == [.isolation, .backdropBlur])
        let product = try #require(worker.harvest(.isolation))
        #expect(try product.get() == Int(PrewarmEffects.isolation.rawValue))
        var applied: [PrewarmEffects] = []
        #expect(worker.poll { effect, _ in applied.append(effect) })
        #expect(applied == [.backdropBlur])
        #expect(worker.afterFrame(built: [], build: { _ in 0 }) == nil)
        worker.shaderChanged()
        let retry = try #require(worker.afterFrame(built: .allEffects.subtracting(.plusLighter)) { effect in
            recorder.record(effect)
            return 0
        })
        retry(true)
        worker.wait()
        #expect(recorder.entries == [.isolation, .backdropBlur, .plusLighter])
        worker.shutdown()
        #expect(!worker.active)
    }

    @Test func timingSurvivesHarvestAndResetsForTheNextCompiler() throws {
        EffectWarmTiming.calibrateCpuClock()
        let worker = EffectWarmWorker<Int>(quiet: 0, limit: 0)
        let timing = worker.timing
        worker.setWanted(.layerBlur)
        let start = try #require(worker.afterFrame(built: []) { _ in 42 })
        #expect(timing.sample == nil)
        start(true)
        worker.wait()
        let measured = try #require(timing.sample)
        #expect(measured.wallMs >= 0 && measured.wallMs.isFinite)
        #expect(measured.cpuMs >= 0 && measured.cpuMs.isFinite)
        #expect(worker.poll { _, _ in })
        #expect(timing.sample == measured)
        worker.shaderChanged()
        let refused = try #require(worker.afterFrame(built: []) { _ in 7 })
        #expect(timing.sample == nil)
        refused(false)
        worker.wait()
        #expect(timing.sample == nil)
    }

    @Test func aFrameMeetingAnActiveBuildWaitsOnlyForItsOwnResult() throws {
        let worker = EffectWarmWorker<Int>(quiet: 0, limit: 0)
        worker.setWanted([.isolation, .layerBlur])
        let began = DispatchSemaphore(value: 0)
        let enteredNext = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let start = try #require(worker.afterFrame(built: []) { effect in
            if effect == .isolation {
                began.signal()
                Thread.sleep(forTimeInterval: 0.01)
                return 19
            }
            enteredNext.signal()
            _ = release.wait(timeout: .now() + 5)
            return 42
        })
        start(true)
        try #require(began.wait(timeout: .now() + 5) == .success)
        let answer = try #require(worker.harvest(.isolation))
        #expect(try answer.get() == 19)
        try #require(enteredNext.wait(timeout: .now() + 5) == .success)
        #expect(worker.active)
        #expect(worker.harvest(.isolation) == nil)
        release.signal()
        worker.wait()
        #expect(try worker.harvest(.layerBlur)?.get() == 42)
    }

    @Test func anUnfinishedOrFailedFirstFrameAndShaderReplacementDiscardWork() throws {
        let worker = EffectWarmWorker<Int>(quiet: 0, limit: 0)
        worker.setWanted(.isolation)
        let recorder = Recorder()
        let discarded = try #require(worker.afterFrame(built: []) { recorder.record($0); return 1 })
        worker.shaderChanged()
        discarded(true)
        let failed = try #require(worker.afterFrame(built: []) { recorder.record($0); return 2 })
        failed(false)
        worker.wait()
        #expect(!worker.poll { _, _ in Issue.record("Dropped work produced a pipeline") })
        #expect(recorder.entries.isEmpty)
        worker.shaderChanged()
        let began = DispatchSemaphore(value: 0)
        let finish = DispatchSemaphore(value: 0)
        let active = try #require(worker.afterFrame(built: []) { _ in
            began.signal()
            _ = finish.wait(timeout: .now() + 5)
            return 3
        })
        active(true)
        try #require(began.wait(timeout: .now() + 5) == .success)
        worker.shaderChanged()
        finish.signal()
        let next = try #require(worker.afterFrame(built: []) { _ in 4 })
        next(true)
        worker.wait()
        #expect(try worker.harvest(.isolation)?.get() == 4)
        worker.shutdown()
    }

    @Test func steadyFramesHaveABoundedDelayAndShutdownInterruptsRest() throws {
        let worker = EffectWarmWorker<Int>(quiet: 3, limit: 0.05)
        worker.setWanted(.layerBlur)
        let began = DispatchSemaphore(value: 0)
        let start = try #require(worker.afterFrame(built: []) { _ in began.signal(); return 9 })
        start(true)
        let deadline = Date(timeIntervalSinceNow: 4)
        while Date() < deadline && worker.active {
            worker.noteFrame()
            Thread.sleep(forTimeInterval: 0.002)
        }
        #expect(began.wait(timeout: .now()) == .success)
        worker.wait()
        #expect(try worker.harvest(.layerBlur)?.get() == 9)

        let resting = EffectWarmWorker<Int>(quiet: 10, limit: 10)
        resting.setWanted(.isolation)
        let recorder = Recorder()
        let pending = try #require(resting.afterFrame(built: []) { recorder.record($0); return 0 })
        let before = ProcessInfo.processInfo.systemUptime
        pending(true)
        resting.noteFrame()
        resting.shutdown()
        #expect(ProcessInfo.processInfo.systemUptime - before < 3)
        #expect(recorder.entries.isEmpty)
    }

    @Test func errorsStayLocalToTheirOwnFeature() throws {
        enum Failure: Error { case refused }
        let worker = EffectWarmWorker<Int>(quiet: 0, limit: 0)
        worker.setWanted([.plusLighter, .backdropBlur])
        let start = try #require(worker.afterFrame(built: []) { effect in
            if effect == .plusLighter { throw Failure.refused }
            return 10
        })
        start(true)
        worker.wait()
        #expect(throws: Failure.refused) { try worker.harvest(.plusLighter)?.get() }
        #expect(try worker.harvest(.backdropBlur)?.get() == 10)
    }
    #endif

    #if canImport(Metal) && canImport(QuartzCore)
    @Test func offscreenStaysColdUntilExplicitPresentationAndPipelinesAreReused() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let renderer = try MetalRenderer()
        renderer.setPrewarmEffects([.isolation, .plusLighter])
        _ = try renderer.renderOffscreen(RenderFrame(width: 8, height: 8))
        #expect(!renderer.hasActiveEffectWarmWorker)
        #expect(renderer.renderEngine.builtEffects.isEmpty)
        let command = try #require(renderer.commandQueue.makeCommandBuffer())
        renderer.renderEngine.warmAfterPresentation(command)
        #expect(!renderer.hasActiveEffectWarmWorker)
        command.commit()
        command.waitUntilCompleted()
        renderer.waitEffectWarm()
        #expect(renderer.renderEngine.builtEffects == [.isolation, .plusLighter])
        let pipeline = try #require(renderer.renderEngine.pipelineAddFloat)
        renderer.precheckLayerFeatures([.beginLayer(bounds: SIMD4(0, 0, 8, 8), clip: NO_CLIP,
                                                   spec: LayerSpec(blend: .plusLighter)), .endLayer()])
        #expect(renderer.renderEngine.pipelineAddFloat === pipeline)
        #expect(renderer.pipelineBreakers.health(for: .plusLighter) == .working)
    }
    #endif
}
