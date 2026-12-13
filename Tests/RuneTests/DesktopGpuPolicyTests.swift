import Testing
@testable import Rune

@Suite("Desktop CPU-first fallback decisions")
struct DesktopGpuPolicyTests {
    private let cosmetic: [NeedsGpu] = [
        .rotatedLayer, .layerBlurUnsupported, .filteredLayer, .layerMotionBlur,
        .layerDropShadow, .backdropInLayer, .scrollFadeBlur,
    ]
    private let hard: [NeedsGpu] = [
        .nativeSurfaces, .linearBlend, .compositor, .effect, .elementShader, .layerMask,
        .unknownKind(99), .target, .slugText, .outlineGlyph, .unbalancedLayer, .atlasResets,
    ]

    @Test func purelyVisualModifiersDoNotForceSoftwareGpuStartup() {
        for reason in cosmetic {
            #expect(reason.isCosmeticModifier && reason.isDegradable)
            for ready in [false, true] {
                for state: CpuGpuState in [.softwareDeferred, .failed] {
                    let choice = CpuFirst.auto.needsGpuPolicy(policy: .automatic, gpuState: state,
                                                              firstFrameReady: ready, reason: reason)
                    #expect(choice == NeedsGpuPolicy(paint: .paintDegraded, escalation: .stayOnCpu))
                }
                for state: CpuGpuState in [.waiting, .building] {
                    let only = CpuFirst.only.needsGpuPolicy(policy: .automatic, gpuState: state,
                                                            firstFrameReady: ready, reason: reason)
                    #expect(only == NeedsGpuPolicy(paint: .paintDegraded, escalation: .stayOnCpu))
                    let paint: NeedsGpuPaint = ready ? .paintDegraded : .waitForGpu
                    let auto = CpuFirst.auto.needsGpuPolicy(policy: .automatic, gpuState: state,
                                                            firstFrameReady: ready, reason: reason)
                    #expect(auto == NeedsGpuPolicy(paint: paint, escalation: .probeHardwareOnly))
                    #expect(CpuFirst.gpu.needsGpuPolicy(policy: .automatic, gpuState: state,
                                                       firstFrameReady: ready, reason: reason) == auto)
                    for (mode, policy) in [(CpuFirst.gpu, GpuFallbackPolicy.pinned),
                                           (.off, .automatic), (.auto, .pinned)] {
                        let gpu = mode.needsGpuPolicy(policy: policy, gpuState: state,
                                                       firstFrameReady: ready, reason: reason)
                        #expect(gpu == NeedsGpuPolicy(paint: paint, escalation: .escalateAllowSoftware))
                    }
                }
            }
        }
    }

    @Test func hardBlockersEscapeSoftwareDeferralAndOnlyMode() {
        for reason in hard {
            #expect(!reason.isCosmeticModifier)
            for mode: CpuFirst in [.auto, .only, .gpu, .off] {
                for state: CpuGpuState in [.waiting, .building, .softwareDeferred] {
                    let first = mode.needsGpuPolicy(policy: .automatic, gpuState: state,
                                                    firstFrameReady: false, reason: reason)
                    let next = mode.needsGpuPolicy(policy: .automatic, gpuState: state,
                                                   firstFrameReady: true, reason: reason)
                    #expect(first == NeedsGpuPolicy(paint: .waitForGpu, escalation: .escalateAllowSoftware))
                    let paint: NeedsGpuPaint = reason.isDegradable ? .paintDegraded : .keepPreviousFrame
                    #expect(next == NeedsGpuPolicy(paint: paint, escalation: .escalateAllowSoftware))
                }
            }
        }
    }

    @Test func permanentFailureNeverSubstitutesABlankNativeSurface() {
        for ready in [false, true] {
            for reason in hard {
                let choice = CpuFirst.auto.needsGpuPolicy(policy: .automatic, gpuState: .failed,
                                                          firstFrameReady: ready, reason: reason)
                let fallback: NeedsGpuPaint = ready ? .keepPreviousFrame : .unavailable
                let expected = reason.isDegradable && reason != .nativeSurfaces ? .paintDegraded : fallback
                #expect(choice == NeedsGpuPolicy(paint: expected, escalation: .gpuUnavailable))
            }
            for reason in hard + cosmetic {
                let choice = CpuFirst.auto.needsGpuPolicy(policy: .automatic, gpuState: .handingOver,
                                                          firstFrameReady: ready, reason: reason)
                let paint: NeedsGpuPaint = ready ? .keepPreviousFrame : .waitForGpu
                #expect(choice == NeedsGpuPolicy(paint: paint, escalation: .stayOnCpu))
            }
        }
        #expect(!CpuFirst.linuxDegradedWhenGPUFailed(true, .nativeSurfaces))
    }

    @Test func hardCauseAfterAnEarlierBlurOwnsTheDiagnostic() {
        var blur = RenderInstance.beginLayer(bounds: SIMD4(0, 0, 64, 32), clip: NO_CLIP, spec: .init(opacity: 1))
        blur.params.z = 4
        for (tag, reason) in [(layerShaderParam, NeedsGpu.elementShader), (layerMaskParam, .layerMask)] {
            var hard = blur
            hard.params.w = tag
            let scene = CpuBootScene(instances: [blur, hard], size: (64, 32))
            #expect(scene.needsGpu() == .filteredLayer)
            #expect(scene.hardNeedsGpuCause()?.reason == reason)
            #expect(scene.hardNeedsGpuCause()?.instance == 1)
            #expect(scene.desktopReason(.filteredLayer) == reason)
            #expect(scene.desktopReason(.target) == .target)
        }
        let scene = CpuBootScene(instances: [blur], size: (64, 32), srgbBlend: false)
        // Swift's linear-light CPU painter already handles this blend mode.
        #expect(scene.hardNeedsGpuCause() == nil)
        #expect(scene.desktopReason(.filteredLayer) == .filteredLayer)
    }

    @Test func terminalDiagnosticSurvivesEarlierHandoverLog() {
        var gate = NeedsGpuLogGate()
        let events: [NeedsGpuEscalation] = [.probeHardwareOnly, .stayOnCpu, .escalateAllowSoftware,
                                             .gpuUnavailable, .gpuUnavailable]
        let log = events.map { gate.take($0) }
        #expect(log == [true, false, false, true, false])
    }

    @Test func windowsProbesOnlyAnUnresolvedAutomaticCosmeticFrame() {
        var probes = 0
        func decide(_ state: CpuGpuState, _ reason: NeedsGpu, _ result: Bool?,
                    mode: CpuFirst = .auto, policy: GpuFallbackPolicy = .automatic) -> (NeedsGpuPolicy, Bool) {
            Win32CpuHandover.needsGpuDecision(mode: mode, policy: policy, gpuState: state,
                                              firstFrameReady: false, reason: reason) {
                probes += 1
                return result
            }
        }
        let software = decide(.waiting, .filteredLayer, false)
        let preferGpu = decide(.waiting, .filteredLayer, false, mode: .gpu)
        #expect(preferGpu.1 && preferGpu.0 == software.0)
        #expect(software.1 && software.0 == NeedsGpuPolicy(paint: .paintDegraded, escalation: .stayOnCpu))
        for info: Bool? in [true, nil] {
            let other = decide(.waiting, .filteredLayer, info)
            #expect(!other.1 && other.0.escalation == .probeHardwareOnly)
        }
        #expect(probes == 4)
        _ = decide(.waiting, .layerMask, false)
        _ = decide(.building, .filteredLayer, false)
        _ = decide(.waiting, .filteredLayer, false, mode: .only)
        _ = decide(.waiting, .filteredLayer, false, policy: .pinned)
        _ = decide(.softwareDeferred, .filteredLayer, true)
        #expect(probes == 4)
    }

    @Test func metalDeviceDiscoveryIsLazy() {
        var probes = 0
        func probe() -> Bool { probes += 1; return false }
        // Keep probe() inside the autoclosure. #expect otherwise evaluates
        // its subexpressions eagerly to capture argument diagnostics.
        func cpu(_ mode: CpuFirst, _ policy: GpuFallbackPolicy, hasGPU: Bool = false) -> Bool {
            mode.macOSOpensOnCPU(policy: policy, hasGPU: hasGPU, hasMetalDevice: probe())
        }
        #expect(cpu(.only, .automatic))
        #expect(!cpu(.auto, .pinned))
        #expect(!cpu(.auto, .automatic, hasGPU: true))
        #expect(!cpu(.off, .automatic))
        #expect(probes == 0)
        #expect(cpu(.auto, .automatic))
        #expect(probes == 1)
    }
}
