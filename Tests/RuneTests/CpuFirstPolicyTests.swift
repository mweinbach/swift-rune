import Testing
@testable import Rune

@Suite("Desktop CPU startup policy")
struct CpuFirstPolicyTests {
    @Test func overrides() {
        #expect(CpuFirst.auto.resolve("  OfF  ") == .off)
        #expect(CpuFirst.only.resolve("0") == .off)
        #expect(CpuFirst.off.resolve("ONLY") == .only)
        #expect(CpuFirst.only.resolve("auto") == .auto)
        #expect(CpuFirst.only.resolve("1") == .only)
        #expect(CpuFirst.off.resolve(nil) == .off)
    }

    @Test func windowSpecOverridesDoNotMutateTheAppOrSiblingWindows() {
        let app = App(state: 0) { _, _ in el() }.cpuFirst(.off)
        let primary = AppWindowSpec.fromApp("main", app)
        let child = primary.cpuFirst(.only)
        #expect(primary.cpuFirst == .off && app.cpuFirstMode == .off)
        #expect(child.cpuFirst == .only)
        #expect(child.cpuFirst.resolve("auto") == .auto)
    }

    @Test func preferGpuDefersPooledSoftwareExceptPinned() {
        #expect(CpuFirst.off.resolve("  PrEfer-GPU ") == .gpu)
        #expect(CpuFirst.auto.resolve("GPU") == .gpu)
        #expect(CpuFirst.gpu.resolve("off") == .off)
        #expect(CpuFirst.gpu.mobileAutoPrewarm(hasGPU: false))
        #expect(CpuFirst.gpu.opensOnCPU(policy: .automatic, transparent: false, hasGPU: false, poolGPU: .cpu))
        #expect(!CpuFirst.gpu.opensOnCPU(policy: .pinned, transparent: false, hasGPU: false, poolGPU: .cpu))
        #expect(!CpuFirst.gpu.opensOnCPU(policy: .automatic, transparent: true, hasGPU: false, poolGPU: .cpu))
        #expect(CpuFirst.gpu.macOSOpensOnCPU(policy: .automatic, hasGPU: false, hasMetalDevice: false))
        let start = WebStart.resolve(cpuFirst: .gpu, embedded: false, document: false)
        #expect(start == .cpuFirstGpu && start.isCpuFirst)
        #expect(!WebMath.rejectSoftwareAdapters(start: start))
        #expect(WebMath.rejectSoftwareAdapters(start: .cpuFirst))
        #expect(WebStart.resolve(cpuFirst: .gpu, embedded: true, document: false) == .gpuFirst)
    }

    @Test func poolEligibility() {
        for mode: CpuFirst in [.auto, .gpu, .only, .off] {
            #expect(!mode.opensOnCPU(transparent: true, hasGPU: false, livePoolGPU: false))
            #expect(!mode.opensOnCPU(transparent: false, hasGPU: true, livePoolGPU: false))
            #expect(mode.opensOnCPU(transparent: false, hasGPU: false, livePoolGPU: false) == (mode != .off))
            #expect(mode.opensOnCPU(transparent: false, hasGPU: false, livePoolGPU: true) == (mode == .only))
            #expect(mode.gpuOwed(readyAndDue: true) == (mode != .only))
            #expect(!mode.gpuOwed(readyAndDue: false))
        }
        #expect(CpuFirst.auto.opensOnCPU(policy: .automatic, transparent: false, hasGPU: false, poolGPU: .cpu))
        #expect(!CpuFirst.auto.opensOnCPU(policy: .pinned, transparent: false, hasGPU: false, poolGPU: .cpu))
        #expect(!CpuFirst.auto.opensOnCPU(policy: .automatic, transparent: false, hasGPU: false, poolGPU: .integratedGpu))
    }

    @Test func transparentFallback() {
        for reason: GpuFallbackFailure in [.deviceCreate, .surfaceCreate, .surfaceUnsupported] {
            #expect(CpuFirst.auto.transparentGPUFallback(visible: true, transparent: true, policy: .automatic, failure: reason))
            #expect(!CpuFirst.auto.transparentGPUFallback(visible: true, transparent: true, policy: .pinned, failure: reason))
            #expect(!CpuFirst.off.transparentGPUFallback(visible: true, transparent: true, policy: .automatic, failure: reason))
        }
        for reason: GpuFallbackFailure in [.surfaceRefused, .shaderRejected, .outOfMemory, .deviceLost] {
            #expect(!CpuFirst.auto.transparentGPUFallback(visible: true, transparent: true, policy: .automatic, failure: reason))
        }
        #expect(CpuFirst.auto.macOSOpensOnCPU(policy: .automatic, hasGPU: false, hasMetalDevice: false))
        #expect(!CpuFirst.auto.macOSOpensOnCPU(policy: .automatic, hasGPU: false, hasMetalDevice: true))
        #expect(!CpuFirst.only.mobileAutoPrewarm(hasGPU: false))
        #expect(CpuFirst.off.mobileAutoPrewarm(hasGPU: false))
        #expect(CpuFirst.linuxDegradedWhenGPUFailed(true, .layerMask))
        #expect(!CpuFirst.linuxDegradedWhenGPUFailed(true, .outlineGlyph))
        #expect(!CpuFirst.linuxDegradedWhenGPUFailed(false, .layerMask))
    }
}
