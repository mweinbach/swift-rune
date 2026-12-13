import Foundation
import Testing
@testable import Rune
#if canImport(Dispatch) && !os(WASI)
import Dispatch
#endif

@Suite("Custom shader keys and render-device cache")
struct ElementShaderCompilerTests {
    @Test func blake3SourceAndFxStateFollowTranslationAndRemap() throws {
        let spec = ShaderSpec("WGSL fixture")
        #expect(spec.contentHash == 0xdac4_b533_77a1_cad8)
        var draw = ElementShaderDraw(layerInstance: 1, spec: spec, logicalSize: SIMD2(20, 10),
                                     elementRect: SIMD4(10, 20, 40, 20), scale: 2, time: 0,
                                     params: [], paramCount: 0)
        #expect(draw.stateHash == 0x7630_7786_5450_6b88)
        var marker = RenderInstance.beginLayer(bounds: SIMD4(10, 20, 40, 20), clip: NO_CLIP)
        marker.params.w = layerShaderParam
        marker.uv = packU64ToFloat4(draw.stateHash)
        var instances = [marker, .init(), marker]
        draw.translate(dx: -10, dy: -20, in: &instances, subtree: 1..<3, hint: 1)
        #expect(draw.stateHash == 0x7fb4_8403_a473_583b)
        #expect(draw.elementRect == SIMD4(0, 0, 40, 20))
        #expect(instances[0].uv == marker.uv)
        #expect(instances[2].uv == packU64ToFloat4(draw.stateHash))
        let remapped = try #require(ElementShaderDraw.remap([draw], to: instances).first)
        #expect(remapped.layerInstance == 2)
        let uniforms = remapped.uniformBlock(layerRect: SIMD4(0, 0, 40, 20), srgbBlend: false)
        #expect(uniforms[4] == 0 && uniforms[5] == 0)
    }

    #if canImport(Dispatch) && !os(WASI)
    private typealias Compiler = ElementShaderCompiler<UInt64>
    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var keys: [UInt64] = []
        var builds: [UInt64] { lock.withLock { keys } }
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)

        func compiler(_ shared: Compiler.DeviceCache? = nil, block: ShaderSpec? = nil,
                      report: @escaping (String) -> Void = { _ in }) -> Compiler {
            Compiler(shared: shared, report: report) { [self] spec, format, _ in
                lock.withLock { keys.append(spec.contentHash) }
                if spec == block {
                    started.signal()
                    guard release.wait(timeout: .now() + 10) == .success else { throw Failed.timeout }
                }
                if spec.source == "invalid" { throw Failed.invalid }
                return spec.contentHash ^ format
            }
        }

        private enum Failed: Error { case timeout, invalid }
    }

    @Test func demandIsUnshadedUntilWakeAndReusedByAnIdenticalRequest() throws {
        let spec: ShaderSpec = "invert"
        let wake = DispatchSemaphore(value: 0), waker = Waker { wake.signal() }
        let recorder = Recorder(), cache = recorder.compiler(block: spec)
        #expect(cache.pipeline(for: spec, format: 1, wake: waker) == nil)
        try #require(recorder.started.wait(timeout: .now() + 10) == .success)
        #expect(cache.checking && cache.count == 1)
        #expect(cache.pipeline(for: "invert", format: 1, wake: waker) == nil)
        recorder.release.signal()
        try #require(wake.wait(timeout: .now() + 10) == .success)
        #expect(cache.poll())
        #expect(!cache.poll())
        #expect(!cache.checking)
        #expect(cache.pipeline(for: spec, format: 1, wake: waker) == spec.contentHash ^ 1)
        #expect(recorder.builds == [spec.contentHash])
    }

    @Test func invalidSourcePublishesFailureAndWakesOnlyOnce() throws {
        let shared = Compiler.DeviceCache(), recorder = Recorder()
        let failures = DispatchSemaphore(value: 0), wake = DispatchSemaphore(value: 0)
        let cache = recorder.compiler(shared) { _ in failures.signal() }
        let spec: ShaderSpec = "invalid", waker = Waker { wake.signal() }
        #expect(cache.pipeline(for: spec, format: 1, wake: waker) == nil)
        cache.waitElementShaders()
        #expect(cache.isBroken(spec.contentHash))
        #expect(shared.count == 0)
        #expect(shared.failedCount == 1)
        #expect(cache.pipeline(for: spec, format: 1, wake: waker) == nil)
        #expect(failures.wait(timeout: .now()) == .success)
        #expect(failures.wait(timeout: .now()) == .timedOut)
        #expect(wake.wait(timeout: .now()) == .success)
        #expect(wake.wait(timeout: .now()) == .timedOut)
        #expect(recorder.builds == [spec.contentHash])
    }

    @Test(arguments: ["valid", "invalid"])
    func prewarmResultWakesOnlyCurrentWatchersOnTheSameDeviceAndFormat(_ input: String) throws {
        let spec = ShaderSpec(input)
        let shared = Compiler.DeviceCache(), recorder = Recorder()
        let producer = recorder.compiler(shared, block: spec)
        let sibling = recorder.compiler(shared), otherFormat = recorder.compiler(shared)
        let live = DispatchSemaphore(value: 0), stale = DispatchSemaphore(value: 0)
        let wake = Waker { live.signal() }, detached = Waker { stale.signal() }
        let other = Waker { stale.signal() }
        defer { recorder.release.signal() }
        let hash = spec.contentHash
        sibling.watch([hash], format: 4, wake: detached)
        otherFormat.watch([hash], format: 5, wake: other)
        producer.prewarmShader(spec, format: 4)
        try #require(recorder.started.wait(timeout: .now() + 10) == .success)
        var reported = ShaderStatus.failed
        sibling.syncStatuses(format: 4, watched: [hash, hash], wake: wake) { key, state in
            #expect(key == hash)
            reported = state
        }
        #expect(reported == .pending)
        recorder.release.signal()
        try #require(live.wait(timeout: .now() + 10) == .success)
        producer.waitElementShaders()
        #expect(stale.wait(timeout: .now()) == .timedOut)
        #expect(live.wait(timeout: .now()) == .timedOut)
        #expect(otherFormat.shaderStatusByHash(hash, format: 5) == .pending)
        sibling.syncStatuses(format: 4, watched: [hash], wake: wake) { _, state in reported = state }
        #expect(reported == (input == "valid" ? .ready : .failed))
        #expect(sibling.count == 0)
        #expect(recorder.builds == [hash])
        withExtendedLifetime((detached, other)) {}
    }

    @Test func failureCacheAccessRefreshesRecencyAndSuccessSupersedesFailure() {
        let shared = Compiler.DeviceCache()
        func key(_ n: Int) -> ElementShaderPipelineKey { .init(contentHash: UInt64(n), format: 4) }
        for n in 0..<maxShaderPipelines { shared.putFailed(key(n)) }
        #expect(shared.status(key(0)) == .failed)
        shared.putFailed(key(maxShaderPipelines))
        #expect(shared.status(key(1)) == .pending)
        #expect(shared.status(key(0)) == .failed)
        shared.put(key(0), 12)
        shared.putFailed(key(0))
        #expect(shared.status(key(0)) == .ready)
        #expect(shared.failedCount == maxShaderPipelines - 1)
    }

    @Test func unwatchedWindowReleasesWakeAndIgnoresLaterPublications() {
        let shared = Compiler.DeviceCache(), recorder = Recorder()
        let producer = recorder.compiler(shared), viewer = recorder.compiler(shared)
        let spec: ShaderSpec = "same source"
        let stale = DispatchSemaphore(value: 0)
        weak var weakWake: Waker?
        do {
            let wake = Waker { stale.signal() }
            weakWake = wake
            viewer.watch([spec.contentHash], format: 2, wake: wake)
        }
        #expect(weakWake == nil)
        let current = Waker { stale.signal() }
        viewer.watch([spec.contentHash], format: 2, wake: current)
        viewer.watch([], format: 2, wake: current)
        producer.prewarmShader(spec, format: 2)
        producer.waitElementShaders()
        #expect(stale.wait(timeout: .now()) == .timedOut)
        withExtendedLifetime(current) {}
    }

    @Test func captureClaimsQueuedPipelineEvenWithAWindowWaker() throws {
        let spec: ShaderSpec = "screenshot", blocker: ShaderSpec = "prewarm"
        let recorder = Recorder(), cache = recorder.compiler(block: blocker)
        let wake = DispatchSemaphore(value: 0), waker = Waker { wake.signal() }
        cache.prewarmShader(blocker, format: 1)
        try #require(recorder.started.wait(timeout: .now() + 10) == .success)
        #expect(cache.pipeline(for: spec, format: 1, wake: waker) == nil)
        #expect(cache.pipeline(for: spec, format: 1, wake: waker, sync: true) == spec.contentHash ^ 1)
        recorder.release.signal()
        cache.waitElementShaders()
        #expect(recorder.builds == [blocker.contentHash, spec.contentHash])
        #expect(wake.wait(timeout: .now()) == .timedOut)
        #expect(!cache.checking)
    }

    @Test func firstSuccessfulPresentationWarmsWithoutResurrectingReplacedSpecs() throws {
        let recorder = Recorder(), cache = recorder.compiler()
        cache.setPrewarmShaders(["old"])
        let stale = try #require(cache.warmAfterPresentation(format: 1))
        #expect(recorder.builds.isEmpty)
        #expect(cache.warmAfterPresentation(format: 1) == nil)
        cache.setPrewarmShaders(["new"])
        stale(true)
        let failed = try #require(cache.warmAfterPresentation(format: 1))
        failed(false)
        cache.waitElementShaders()
        #expect(recorder.builds.isEmpty)
        let retry = try #require(cache.warmAfterPresentation(format: 1))
        stale(true)
        retry(true)
        retry(true)
        cache.waitElementShaders()
        #expect(recorder.builds == [ShaderSpec("new").contentHash])
        #expect(cache.warmAfterPresentation(format: 1) == nil)
    }

    @Test func prewarmSharesPerDeviceAndSeparatesFormatsAndEntryPoints() {
        let shared = Compiler.DeviceCache(), recorder = Recorder()
        let a = recorder.compiler(shared), b = recorder.compiler(shared)
        let def: ShaderSpec = "both", alt = ShaderSpec.withEntryPoint("both", "alt")
        a.setPrewarmShaders([def, alt, def])
        a.warmElementShaders(format: 1)
        a.waitElementShaders()
        #expect(a.count == 2 && shared.count == 2)
        #expect(b.pipeline(for: def, format: 1, wake: Waker()) == def.contentHash ^ 1)
        #expect(b.pipeline(for: alt, format: 1, wake: Waker()) == alt.contentHash ^ 1)
        #expect(recorder.builds == [def.contentHash, alt.contentHash])
        #expect(b.pipeline(for: def, format: 2) == def.contentHash ^ 2)
        a.warmElementShaders(format: 2)
        a.waitElementShaders()
        #expect(shared.count == 4)
        #expect(recorder.builds == [def.contentHash, alt.contentHash, def.contentHash, alt.contentHash])
    }

    @Test func localAndSharedCachesHaveBoundedLRUAndProtectActiveWork() throws {
        let shared = Compiler.DeviceCache(), recorder = Recorder()
        let spec: ShaderSpec = "active", cache = recorder.compiler(shared, block: spec)
        #expect(cache.pipeline(for: spec, format: 1, wake: Waker()) == nil)
        try #require(recorder.started.wait(timeout: .now() + 10) == .success)
        for i in 0..<maxShaderPipelines {
            let other = ShaderSpec(String(i))
            #expect(cache.pipeline(for: other, format: 1) != nil)
        }
        #expect(cache.checking)
        #expect(cache.count == maxShaderPipelines)
        #expect(shared.count == maxShaderPipelines)
        recorder.release.signal()
        cache.waitElementShaders()
        #expect(!cache.checking)
        #expect(cache.pipeline(for: spec, format: 1) != nil)
        let b = recorder.compiler(shared)
        #expect(b.pipeline(for: spec, format: 1) != nil)
        #expect(recorder.builds.count == maxShaderPipelines + 1)
        #expect(b.pipeline(for: "0", format: 1) != nil)
        #expect(recorder.builds.count == maxShaderPipelines + 2)
        #expect(shared.count == maxShaderPipelines)
    }
    #endif
}
