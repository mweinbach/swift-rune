import Testing
@testable import Rune

struct SurfaceTranslucencyTests {
    private typealias Policy = SurfaceTranslucency
    private let pick = GpuPickOutcome(index: 0, reason: .display, hardwareCount: 2)

    @Test func premultipliedWinsAndWindowsRequiresDirectComposition() {
        let all: [SurfaceCompositeAlphaMode] = [.opaque, .inherit, .postMultiplied, .preMultiplied]
        #expect(Policy.mode(supported: all, backend: .dx12, windows: true) == .preMultiplied)
        #expect(Policy.mode(supported: all, backend: .vulkan, windows: true) == nil)
        #expect(Policy.mode(supported: all, backend: .gl, windows: true) == nil)
        #expect(Policy.mode(supported: [.opaque, .inherit, .postMultiplied], backend: .metal,
                            windows: false) == .postMultiplied)
        #expect(Policy.mode(supported: [.opaque, .inherit], backend: .gl, windows: false) == .inherit)
        #expect(Policy.mode(supported: [.opaque], backend: .gl, windows: false) == nil)
    }

    @Test func neverReplaceHardwareWithSoftware() {
        let cpu = GpuAdapterCandidate(name: "lavapipe", backend: "Vulkan", deviceType: "Cpu")
        for hardware in ["DiscreteGpu", "IntegratedGpu", "VirtualGpu", "Other"] {
            let real = GpuAdapterCandidate(name: "GPU", backend: "Vulkan", deviceType: hardware)
            var seen: [Int] = []
            let index = Policy.prefer(in: [real, cpu], pick: pick, windows: false) { i in
                seen.append(i)
                return i == 0 ? [.opaque] : [.preMultiplied]
            }
            #expect(index == 0)
            #expect(seen == [0])
            #expect(Policy.prefer(in: [cpu, real], pick: pick, windows: false) {
                $0 == 0 ? [] : [.preMultiplied]
            } == 1)
        }
        #expect(Policy.prefer(in: [cpu, cpu], pick: pick, windows: false) {
            $0 == 0 ? [] : [.preMultiplied]
        } == 1)
    }

    @Test func compatibleOriginalAvoidsAdditionalProbesAndWindowsSkipsWrongBackends() {
        let adapters: [GpuAdapterCandidate] = [.init(name: "window", backend: "Vulkan"),
                                               .init(name: "GL", backend: "OpenGL"),
                                               .init(name: "DComp", backend: "DX12")]
        var probes: [Int] = []
        func modes(_ i: Int) -> [SurfaceCompositeAlphaMode] {
            probes.append(i)
            return [.preMultiplied]
        }
        #expect(Policy.prefer(in: adapters, pick: pick, windows: false, modes: modes) == 0)
        #expect(probes == [0])
        probes = []
        #expect(Policy.prefer(in: adapters, pick: pick, windows: true, modes: modes) == 2)
        #expect(probes == [2])
        #expect(Policy.prefer(in: [], pick: pick, windows: false, modes: modes) == nil)
    }

    @Test func compositorAndSurfaceFilterBeforePowerAndBackendRanking() {
        let a = "0000:01:00.0"
        let b = "0000:02:00.0"
        let adapters: [GpuAdapterCandidate] = [
            .init(name: "current", backend: "Vulkan", pciBusId: a),
            .init(name: "other", backend: "Vulkan", pciBusId: b),
            .init(name: "unavailable", backend: "Vulkan", pciBusId: a, supportsSurface: false),
            .init(name: "integrated", backend: "GL", pciBusId: a),
            .init(name: "discrete", backend: "Vulkan", deviceType: "DiscreteGpu", pciBusId: a, isLowPower: false),
            .init(name: "low-power", backend: "Vulkan", pciBusId: a)
        ]
        var seen: [Int] = []
        var fromCompositor = pick
        fromCompositor.compositor = a
        let index = Policy.prefer(in: adapters, pick: fromCompositor, windows: false) { i in
            seen.append(i)
            return i == 0 ? [.opaque] : [.postMultiplied]
        }
        #expect(index == 5)
        #expect(seen == [0, 3, 4, 5])
        #expect(Policy.prefer(in: Array(adapters.dropLast()), pick: fromCompositor, windows: false) {
            $0 == 0 ? [] : [.postMultiplied]
        } == 4)
    }

    @Test func deviceReuseChecksRequestedSupportedFeaturesAndExperimentalPermission() {
        let gpu = GpuAdapterCandidate(name: "native", backend: "Metal")
        var probes = 0
        func serves(_ wanted: GpuRequiredFeatures, experimental: GpuExperimentalFeatures = .disabled,
                    automatic: Bool = true, translucent: Bool = false) -> Bool {
            Policy.serves(gpu, enabled: [.timestampQuery], adapter: [.timestampQuery, .experimentalRayQuery],
                          wanted: wanted, experimental: experimental,
                          automaticMetal: automatic, translucent: translucent, windows: false) {
                probes += 1
                return [.postMultiplied]
            }
        }
        #expect(serves([.timestampQuery, .experimentalRayQuery]))
        #expect(!serves(.experimentalRayQuery, experimental: .enabled))
        #expect(!serves(.polygonModeLine))
        #expect(serves(.polygonModeLine, automatic: false))
        #expect(probes == 0)
        #expect(serves(.timestampQuery, translucent: true))
        #expect(probes == 1)
    }
}
