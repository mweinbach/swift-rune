import RuneRef
import Testing
@testable import Rune

@Suite("Retained damage admission")
struct RetainedDamagePolicyTests {
    private func candidate(_ name: String, _ device: UInt32 = 0, type: GpuDeviceType = .integratedGpu,
                           vendor: UInt32 = 0x8086, backend: String = "dx12") -> GpuFallbackCandidate {
        GpuFallbackCandidate(index: 0, name: name, backend: backend, deviceType: type,
                             vendor: vendor, device: device)
    }

    @Test func pciIdentifiersWinOverMarketNames() {
        let legacy: [UInt32] = [0x5912, 0x3e92, 0x9bc5, 0x1912, 0x0412, 0x8a52,
                                0x0400, 0x04ff, 0x0a08, 0x0c45, 0x0d04, 0x1600, 0x163f,
                                0x22b0, 0x22b3, 0x1a84, 0x5a85, 0x87c0, 0x87ca, 0x3185,
                                0x4541, 0x457f, 0x4e51, 0x4e7f]
        for id in legacy {
            #expect(isIntelPreXeIntegratedDeviceID(id))
            #expect(isLowFillRateUma(candidate("Intel graphics", id)))
            #expect(!isLowFillRateUma(candidate("Intel HD Graphics", id, type: .discreteGpu)))
            #expect(!isLowFillRateUma(candidate("Intel HD Graphics", id, vendor: 0x1002)))
        }
        for id: UInt32 in [0x9a49, 0x46a6, 0xa7a0, 0x7d55, 0x64a0, 0x163f + 1, 0x22af,
                           0x9b20, 0x87c1, 0x4540, 0x4e50, 0x4e80] {
            #expect(!isIntelPreXeIntegratedDeviceID(id))
            #expect(!isLowFillRateUma(candidate("Intel UHD Graphics P630", id)))
        }
        for name in ["Intel(R) HD Graphics 630", "Intel UHD Graphics 600", "UHD Graphics P699",
                     "Intel(R) Iris(R) Plus Graphics", "Intel UHD Graphics 770 / HD Graphics"] {
            let gpu = candidate(name)
            #expect(RetainedDamagePolicy.forAdapterInfoWith(gpu, useAppleTbdr: false) == .lowFillRateUma)
            #expect(RetainedDamagePolicy.forAdapterInfoWith(gpu, useAppleTbdr: true) == .appleTbdr)
        }
        for name in ["Intel Iris Xe Graphics", "Intel(R) Arc(TM)", "UHD Graphics 770", "UHD Graphics",
                     "Intel UHD Graphics 600A", "UHD Graphics P700", "Intel UHD Graphics 599"] {
            #expect(!isLowFillRateUma(candidate(name)))
        }
        #expect(isLowFillRateUma(candidate("llvmpipe", type: .cpu, vendor: 0, backend: "vulkan")))
        #expect(isLowFillRateUma(candidate("WARP", 0x8c, type: .other, vendor: 0x1414)))
        #expect(!isLowFillRateUma(candidate("hardware", 0x8c, type: .other, vendor: 0x1414, backend: "vulkan")))
    }

    @Test func exactMemoryAndAreaThresholds() {
        let low = RetainedDamagePolicy.lowFillRateUma
        #expect(LOW_FILL_RATE_UMA_GATE_MIN_BYTES == 4_194_304)
        #expect(!low.gatesTargetFor((1023, 1024), format: .rgba8Unorm))
        #expect(!low.gatesTargetFor((1024, 1024), format: .rgba8Unorm))
        #expect(low.shortensBehindReleaseFor((1024, 1024), format: .rgba8Unorm))
        #expect(!low.gatesTargetFor((512, 1024), format: .rgba16Float))
        #expect(!low.exceedsCapFor((8192, 8192), format: .rgba16Float))
        #expect(!RetainedDamagePolicy.appleTbdr.gatesTargetFor((2048, 1024), format: .rgba8Unorm))
        #expect(RetainedDamagePolicy.appleTbdr.gatesTargetFor((2049, 1024), format: .rgba8Unorm))
        #expect(RetainedDamagePolicy.appleTbdr.exceedsCapFor((2049, 2048), format: .rgba16Float))
        #expect(low.rejectReason(exceededCap: false) == "low fill rate uma area")
        #expect(RetainedDamagePolicy.standard.rejectReason(exceededCap: false) == "damage gate")
        #expect(RetainedDamagePolicy.appleTbdr.rejectReason(exceededCap: true) == "apple tbdr size")
        #expect(RetainedDamagePolicy.appleTbdr.rejectReason(exceededCap: false) == "apple tbdr area")
    }

    @Test func onlySustainedSmallUpdatesArmReplay() {
        var gate = RetainedReplayGate()
        gate.policy = .mobileTbdr
        let size = SIMD2<UInt32>(1920, 1200)
        let small = [SIMD4<Int32>(0, 0, 384, 1200)]
        let sidebar = [SIMD4<Int32>(0, 0, 385, 1200)]
        func draw(_ edges: [SIMD4<Int32>], success: Bool = true) -> Bool {
            let partial = gate.arm(size: size, srgbBlend: false, edges: edges)
            gate.finish(success: success, partial: partial)
            return partial
        }
        for _ in 0..<6 { #expect(!draw(small)) }
        #expect(!draw(sidebar))
        for _ in 0..<7 { #expect(!draw(small)) }
        #expect(!draw([]))
        for _ in 0..<8 { #expect(!draw(small)) }
        #expect(draw(small))
        #expect(gate.state.allocated?.size == size)
        #expect(!draw(sidebar))
        #expect(draw(small))
        for _ in 1..<16 { #expect(!draw([])) }
        #expect(gate.state.allocated != nil)
        #expect(!draw([]))
        #expect(gate.state == .cold)
        for _ in 0..<7 { #expect(!draw(small)) }
        #expect(!draw(small, success: false))
        #expect(gate.state == .cold)
    }

    @Test func allPoliciesDropStaleCopiesAfterSixteenWholeFrames() {
        let spec = RetainedDamageSpec(size: SIMD2(1920,1080), format: 0, viewFormat: 0,
                                      bytesPerPixel: 4, needsBlit: true)
        for policy: RetainedDamagePolicy in [.standard, .appleTbdr, .lowFillRateUma, .mobileTbdr] {
            var state = RetainedDamageState.current(spec, sincePartial: 0)
            let threshold = 16
            for _ in 1..<threshold { state.step(.missed, policy: policy) }
            #expect(state.allocated == spec)
            state.step(.missed, policy: policy)
            #expect(state == .cold)
        }
    }

    @Test func mobileTilesClassifyByVendorAndDriverWithoutFalseWordMatches() {
        for (name, vendor): (String, UInt32) in [
            ("Adreno (TM) 750", 0), ("ARM Mali-G610 MC6", 0), ("Immortalis-G715", 0),
            ("PowerVR BXM", 0), ("Samsung Xclipse 940", 0), ("Unknown", 0x5143),
            ("Unknown", 0x13b5), ("Unknown", 0x1010)
        ] {
            let gpu = candidate(name, vendor: vendor, backend: "vulkan")
            #expect(GpuPresentPolicy.isMobileGpu(gpu))
            #expect(!GpuPresentPolicy.outlineGlidingForAdapterWith(gpu, override: nil))
            #expect(GpuPresentPolicy.outlineGlidingForAdapterWith(gpu, override: true))
            #expect(RetainedDamagePolicy.forAdapterInfoWith(gpu, useAppleTbdr: false, isAndroid: false) == .mobileTbdr)
        }
        let desktop = candidate("Maliable rendering", vendor: 0, backend: "gl")
        #expect(!GpuPresentPolicy.isMobileGpu(desktop))
        #expect(RetainedDamagePolicy.forAdapterInfoWith(desktop, useAppleTbdr: false, isAndroid: true) == .mobileTbdr)
        #expect(RetainedDamagePolicy.forAdapterInfoWith(desktop, useAppleTbdr: false, isAndroid: false) == .standard)
    }

    @Test func ordinaryUmaKeepsLargePatchesEligible() {
        var state = RetainedDamageState.cold
        let target = RetainedDamageSpec(size: SIMD2(2560,1440), format: 0, viewFormat: 0,
                                        bytesPerPixel: 4, needsBlit: true)
        #expect(state.step(.arm(target, pixels: 2_500_000), policy: .lowFillRateUma) == .primeDirect)
        state.step(.finish(partial: false), policy: .lowFillRateUma)
        #expect(state.step(.arm(target, pixels: 2_500_000), policy: .lowFillRateUma) == .allocate)
    }

    #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    @MainActor @Test func nativeReplayUsesTheActualTargetSize() throws {
        guard !FrameDamage.wholeFrames else { return }
        try withTestGLTarget { renderer, render in
            renderer.replayGate.policy = .mobileTbdr
            let runtime = Runtime(state: false, viewport: Vec2(1920, 1200), pixelScale: 1) { active, _ in
                el().sizeFull().bg(.black).child(el().key("test").absolute(x: 15, y: 15)
                    .size(16, 16).bg(active ? Color(r: 1, g: 0.1, b: 1) : .white))
            }
            func present(_ t: Double) throws -> [SIMD4<UInt32>]? {
                let scene = runtime.renderFrame(at: t)
                _ = try render(scene.width, scene.height) { try renderer.draw(scene) }
                return renderer.presentedDamageRects()
            }
            _ = try present(0)
            runtime.update(at: 0.05) { value, _ in value = true }
            for i in 0..<8 {
                let partial = try present(0.05 + Double(i) / 120)
                #expect(partial == nil)
                if case let .gated(_, streak, armed) = renderer.replayGate.state {
                    #expect(streak == i + 1)
                    #expect(!armed)
                } else {
                    Issue.record("Expected a settled gated draw after update \(i)")
                }
            }
            let eligible = try present(0.05 + 8.0 / 120)
            #expect(eligible?.count == 1)
            renderer.releaseDamageCopy()
            #expect(renderer.replayGate.state == .cold)
        }
    }
    #endif
}
