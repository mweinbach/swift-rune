import Testing
@testable import Rune

@Suite("Display-bound GPU selection")
struct GpuDisplayGenerationTests {
    private final class Instance {
        var current = true
    }

    @Test func displayRegistrationIsolatesHeadlessWindowAndVulkanCaches() {
        var generation = GpuDisplayGeneration()
        var cache = GpuInstanceCache<GpuInstanceKey, Instance>()
        func lookup(_ backends: Set<GpuBackend>) -> Instance {
            cache.cachedInstance(key: generation.key(backends), isCurrent: { $0.current }) {
                (Instance(), false)
            }
        }
        let vk = lookup([.vulkan])
        let headless = lookup([.gl])
        #expect(vk !== headless)
        #expect(generation.deferLinuxGlWarmup(backends: [.gl]))
        #expect(!generation.deferLinuxGlWarmup(backends: [.vulkan]))
        #expect(!generation.allowLinuxLazyGlForDisplay(presented: true))
        #expect(generation.allowLinuxLazyGlForDisplay(presented: false))
        #expect(generation.deferLinuxSoftwareWarmup(software: true, env: nil))
        #expect(!generation.deferLinuxSoftwareWarmup(software: false, env: nil))
        #expect(!generation.deferLinuxSoftwareWarmup(software: true, env: "gl"))
        #expect(generation.allowLinuxGlForPick(vk, presented: false, env: nil, in: cache))
        #expect(!generation.allowLinuxGlForPick(vk, presented: true, env: nil, in: cache))
        generation.setDisplay(true, evicting: &cache)
        let window = lookup([.gl])
        let mixed = lookup([.gl, .vulkan])
        #expect(window !== headless)
        #expect(lookup([.gl]) === window)
        #expect(lookup([.vulkan]) === vk)
        #expect(cache.count == 4)
        #expect(!generation.deferLinuxGlWarmup(backends: [.gl]))
        #expect(!generation.deferLinuxSoftwareWarmup(software: true, env: nil))
        #expect(generation.allowLinuxGlForPick(vk, presented: true, env: nil, in: cache))
        #expect(!generation.allowLinuxGlForPick(vk, presented: true, env: "gles", in: cache))
        #expect(!generation.allowLinuxGlForPick(Instance(), presented: true, env: nil, in: cache))
        #expect(!generation.allowLinuxGlForPick(mixed, presented: false, env: nil, in: cache))
        let first = generation.current
        generation.setDisplay(false, evicting: &cache)
        #expect(generation.current == 0)
        #expect(cache.count == 2)
        #expect(lookup([.gl]) === headless)
        generation.setDisplay(true, evicting: &cache)
        #expect(generation.current != 0 && generation.current != first)
        #expect(lookup([.gl]) !== window)
        #expect(lookup([.vulkan]) === vk)
    }

    @Test func wrappedGenerationsNeverUseTheHeadlessKey() {
        var generation = GpuDisplayGeneration(counter: .max)
        var cache = GpuInstanceCache<GpuInstanceKey, Instance>()
        generation.setDisplay(true, evicting: &cache)
        #expect(generation.key([.gl]).displayGeneration == 1)
        #expect(generation.key([.vulkan]).displayGeneration == 0)
    }

    @Test func cacheReplacesAStaleFactoryInPlaceAndPreservesTheDirectDriver() {
        var cache = GpuInstanceCache<Int, Instance>()
        let direct = cache.cachedInstance(key: 7, isCurrent: { $0.current }) { (Instance(), true) }
        func ordinary() -> Instance {
            cache.cachedInstance(key: 7, requireNonDirect: true, isCurrent: { $0.current }) { (Instance(), false) }
        }
        let first = ordinary()
        #expect(first !== direct)
        #expect(first === ordinary())
        first.current = false
        let replacement = ordinary()
        #expect(replacement !== first)
        #expect(replacement === ordinary())
        #expect(cache.count == 2)
        #expect(cache.cachedInstance(key: 7, isCurrent: { $0.current }) { (Instance(), false) } === direct)
    }

    @Test func adapterNamesClassifyGLRasterizersIndependentlyOfTheDeviceType() {
        for name in ["llvmpipe (LLVM 17.0)", "LAVAPIPE", "softPipe", "Mesa swrast", "Google SwiftShader",
                     "Mesa OffScreen", "Software Rasterizer"] {
            #expect(GpuFallbackChain.isSoftwareAdapter(backend: "OpenGL ES", deviceType: .other, name: name))
            #expect(GpuAdapterCandidate(name: name, backend: "Gl", deviceType: "Other").isSoftware)
            #expect(!GpuFallbackChain.isSoftwareAdapter(backend: "Vulkan", deviceType: .other, name: name))
        }
        #expect(!GpuFallbackChain.isSoftwareAdapter(backend: "GL", deviceType: .other, name: "Mesa Intel Arc"))
        #expect(GpuFallbackChain.isSoftwareAdapter(backend: "Dx12", deviceType: .cpu, name: "WARP"))
    }

    @Test func nativeHardwareRanksAboveGLHardwareThenNativeSoftwareThenGLSoftware() {
        let fallback: [GpuFallbackCandidate] = [
            .init(index: 1, name: "llvmpipe", backend: "Gl", deviceType: .other),
            .init(index: 2, name: "lavapipe", backend: "Vulkan", deviceType: .cpu),
            .init(index: 3, name: "Intel", backend: "Gl"),
            .init(index: 4, name: "AMD", backend: "Vulkan", deviceType: .discreteGpu),
            .init(index: 5, name: "Intel", backend: "Vulkan", surfaceSupported: false),
        ]
        #expect(GpuFallbackChain.orderFallbacks(tried: [], candidates: fallback) == [4, 3, 2, 1])
        #expect(GpuFallbackChain.orderFallbacks(tried: [fallback[3]], candidates: fallback) == [3, 2, 1])
        var special = fallback
        special[3].translucent = false
        #expect(GpuFallbackChain.orderFallbacks(tried: [], candidates: special, wantTranslucent: true) == [3, 4, 2, 1])
        special[2].pci = "abcd"
        special[1].pci = "abcd"
        #expect(GpuFallbackChain.orderFallbacks(tried: [], candidates: special, compositorPci: "ABCD") == [3, 4, 2, 1])
    }

    @Test func lazyGlProbesOnlyForMissingOrSoftwareVulkan() throws {
        let vk = GpuAdapterCandidate(name: "hardware", backend: "Vulkan")
        let softVk = GpuAdapterCandidate(name: "lavapipe", backend: "Vulkan", deviceType: "Cpu")
        let gl = GpuAdapterCandidate(name: "hardware", backend: "GL")
        let softGl = GpuAdapterCandidate(name: "llvmpipe", backend: "GL", deviceType: "Other")
        var probes = 0
        func pick(_ primary: [GpuAdapterCandidate], _ fallback: [GpuAdapterCandidate],
                  allow: Bool = true, env: [String: String] = [:]) throws -> LazyGlChoice<GpuPickOutcome> {
            try GpuAdapterPicker.pickLinux(
                primary: primary, presented: true, allowGl: allow, env: env, appPower: nil
            ) { probes += 1; return fallback }.get()
        }
        let hw = GpuPickOutcome(index: 0, reason: .lowPower, hardwareCount: 1)
        let sw = GpuPickOutcome(index: 0, reason: .lowPower, hardwareCount: 0)
        #expect(try pick([vk], [gl]) == .primary(hw))
        #expect(try pick([softVk], [gl], allow: false) == .primary(sw))
        // Explicit adapter-name enumeration counts every match, including software.
        #expect(try pick([softVk], [gl], env: ["WGPU_ADAPTER_NAME": "lavapipe"])
                == .primary(.init(index: 0, reason: .envName, hardwareCount: 1)))
        #expect(probes == 0)
        #expect(try pick([softVk], [gl]) == .gl(hw))
        #expect(try pick([softVk], [softGl]) == .primary(sw))
        #expect(try pick([softVk], []) == .primary(sw))
        #expect(try pick([], [gl]) == .gl(hw))
        #expect(try pick([], [softGl]) == .gl(sw))
        #expect(probes == 5)
        let failure: Result<LazyGlChoice<Int>, GpuPickError> = GpuFallbackChain.pickWithLazyGl(
            primary: .failure(.noMatch("vulkan")), allowGl: true,
            isPinned: { _ in false }, isSoftware: { _ in false }, probeGl: { .failure(.noMatch("gl")) })
        #expect(failure == .failure(.noMatch("vulkan")))
    }

    @Test func fallbackFailureAndLossTablesPreserveTheFirstUsefulError() {
        let persistent: [GpuFallbackFailure] = [.deviceCreate, .surfaceUnsupported, .surfaceRefused,
                                               .shaderRejected, .repeatedDeviceLost]
        let transient: [GpuFallbackFailure] = [.outOfMemory, .deviceLost, .surfaceCreate]
        for kind in persistent + transient {
            #expect(GpuFallbackChain.decide(policy: .pinned, failure: kind) == .stop)
            #expect(GpuFallbackChain.decide(policy: .automatic, failure: kind)
                    == (persistent.contains(kind) ? .moveOn : .stop))
        }
        var state = GpuFallbackState.first(policy: .automatic)
        func step(_ event: GpuFallbackEvent) -> [GpuFallbackEffect] {
            GpuFallbackChain.step(state: &state, event: event)
        }
        #expect(step(.failed(kind: .shaderRejected, error: "primary")) == [.enumerateFallbacks])
        #expect(step(.candidates([6, 3])) == [.tryCandidate(6)])
        #expect(step(.failed(kind: .deviceCreate, error: "second")) == [.tryCandidate(3)])
        #expect(step(.failed(kind: .surfaceRefused, error: "third")) == [.finishErr("primary")])
        state = .needFallbacks(firstError: "pool")
        #expect(step(.candidates([8])) == [.tryCandidate(8)])
        #expect(step(.failed(kind: .outOfMemory, error: "oom")) == [.finishErr("oom")])
        state = .needFallbacks(firstError: "prewarm")
        #expect(step(.candidates([])) == [.finishErr("prewarm")])
    }

    @Test func driverErrorIdentityAndDeduplicationUseExactBytes() {
        var log = GpuErrorLog()
        func note(_ value: String) -> GpuErrorNote { log.note(value) }
        #expect(note("café") == .first)
        #expect(note("café") == .quiet)
        #expect(note("cafe\u{301}") == .new)
        #expect(note("allocation") == .new)
        #expect(note("missing binding") == .new)
        #expect(note("format") == .mute)
        #expect(note("driver") == .quiet)
        let first = GpuFallbackCandidate(index: 0, name: "café", pci: "00:ab")
        let second = GpuFallbackCandidate(index: 1, name: "cafe\u{301}", pci: "00:AB")
        #expect(!first.sameAdapter(as: second))
        #expect(GpuFallbackChain.samePci(first.pci, second.pci))
        #expect(!GpuFallbackChain.samePci("", ""))
        #expect(!GpuFallbackChain.isSoftwareAdapter(backend: "GL", deviceType: .other, name: "ſoftpipe"))
    }

    @Test func lossBackoffForgivesOnlyCompletedIntervalsAndExhaustsEachMode() {
        var state = GpuLossState.clean(mode: .hardware)
        func step(_ event: GpuLossEvent) -> [GpuLossEffect] {
            GpuFallbackChain.stepLoss(state: &state, event: event)
        }
        func replace(_ at: Double) -> [GpuLossEffect] {
            step(.replace(now: at, policy: .automatic, softwareAvailable: true))
        }
        let hardware: [GpuLossEffect] = [.replace(mode: .hardware, switchedToSoftware: false)]
        #expect(replace(0) == hardware)
        #expect(replace(1) == hardware)
        #expect(state.effectiveLosses(at: 0) == 2)
        #expect(state.effectiveLosses(at: 300.999) == 2)
        #expect(state.effectiveLosses(at: 301) == 1)
        #expect(state.effectiveLosses(at: .greatestFiniteMagnitude) == 0)
        #expect(state.nextBackoff(now: 2, policy: .automatic, softwareAvailable: true, baseSeconds: 0.5) == 3)
        #expect(state.nextBackoff(now: 2, policy: .pinned, softwareAvailable: true, baseSeconds: 0.5) == nil)
        #expect(state.nextBackoff(now: 2, policy: .automatic, softwareAvailable: false, baseSeconds: 0.5) == nil)
        #expect(replace(301) == hardware)
        #expect(replace(302) == [.replace(mode: .software, switchedToSoftware: true)])
        #expect(step(.replaceFailed(now: 303)) == [])
        #expect(replace(304) == [.replace(mode: .software, switchedToSoftware: false)])
        #expect(replace(305) == [.giveUp])
        #expect(replace(3600) == [.giveUp])
        state = .clean(mode: .hardware)
        #expect(step(.onSoftware) == [])
        #expect(state == .clean(mode: .software))
        #expect(step(.noSoftwareAdapter) == [])
        #expect(state == .givenUp)
    }

    @Test func scopeCapturesAllThreeErrorsAndUnwindsOnThrow() {
        let stack = GpuErrorScopeStack()
        let sentinel = stack.push(.validation)
        let (answer, errors) = stack.withErrorScopes {
            #expect(stack.depth == 4)
            stack.capture(.internal, message: "device")
            stack.capture(.outOfMemory, message: "budget")
            stack.capture(.validation, message: "binding")
            stack.capture(.validation, message: "duplicate")
            return 42
        }
        #expect(answer == 42)
        #expect(errors.internal == .internal("device"))
        #expect(errors.memory == .outOfMemory("budget"))
        #expect(errors.validation == .validation("binding"))
        #expect(stack.depth == 1)
        #expect(throws: GpuCapturedError.self) {
            _ = try stack.withErrorScopes { throw GpuCapturedError.internal("abort") }
        }
        #expect(stack.depth == 1)
        #expect(stack.pop(sentinel) == nil)
    }
}
