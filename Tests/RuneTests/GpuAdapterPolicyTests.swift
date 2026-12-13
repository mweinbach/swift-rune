import Testing
@testable import Rune

@Suite("Window and offscreen adapter policy")
struct GpuAdapterPolicyTests {
    @Test func missingAdapterSkipRequiresAnExplicitEnvironmentFlag() {
        let key = GpuAdapterPicker.allowNoGpuEnvironment
        #expect(key == "RUNE_ALLOW_NO_GPU")
        for value in ["1", "true", "TRUE", "yes"] {
            #expect(GpuAdapterPicker.allowNoGpuTests(environment: [key: value]))
        }
        for value in ["", "0", "on", "True", "YES", " yes"] {
            #expect(!GpuAdapterPicker.allowNoGpuTests(environment: [key: value]))
        }
        #expect(!GpuAdapterPicker.allowNoGpuTests(environment: [:]))
    }

    private var integrated: GpuAdapterCandidate {
        .init(name: "Integrated", backend: "GL", pciBusId: "0000:01:00.0", isPrimaryDisplay: true)
    }
    private var discrete: GpuAdapterCandidate {
        .init(name: "Discrete", backend: "Vulkan", deviceType: "DiscreteGpu",
              pciBusId: "0000:02:00.0", isLowPower: false)
    }

    @Test func wiringOrderOnlyInvalidatesStaleGpuChoices() {
        let store = GpuPowerPreferenceStore()
        var invalidations: [GpuPowerPreference] = []
        #expect(store.preferred == nil)
        for value in [GpuPowerPreference.none, .lowPower, .lowPower, .highPerformance, .none, .none] {
            let previous = store.current
            let changed = GpuPower.update(value, store: store) { invalidations.append(store.current) }
            #expect(changed == (previous != value))
            #expect(store.current == value)
            #expect(store.preferred == (value == .none ? nil : value))
        }
        #expect(invalidations == [.lowPower, .highPerformance, .none])
        #expect(GpuPowerPreference.none.webValue == nil)
        #expect(GpuPowerPreference.lowPower.webValue == "low-power")
        #expect(GpuPowerPreference.highPerformance.webValue == "high-performance")
    }

    @Test func explicitPowerBypassesEnumerationButNeverOverridesAnAdapterName() throws {
        let candidates = [integrated, discrete]
        var enumerations = 0, displays = 0
        var requested = [GpuPowerPreference]()
        func pick(_ env: [String: String], _ power: GpuPowerPreference) throws -> (Int, GpuPickReason, Int?) {
            try GpuAdapterPicker.pickWith(
                env: env, appPower: power, compositor: integrated.pciBusId,
                presented: true, hasSurface: true,
                enumerate: { enumerations += 1; return candidates },
                displays: { displays += 1; return { $0.isPrimaryDisplay } },
                request: { requested.append($0); return .success(9) }
            ).get()
        }
        let app = try pick([:], .highPerformance)
        #expect(app.0 == 9 && app.1 == .appPower(.highPerformance) && app.2 == nil)
        #expect(!app.1.isFromEnv && app.1.policy == .automatic)
        #expect(app.1.descriptionText == "app power preference (HighPerformance)")
        #expect(GpuPickReason.appPower(.lowPower).descriptionText == "app power preference (LowPower)")
        #expect(GpuPickReason.appPower(.none).descriptionText == "app power preference")
        let env = try pick(["WGPU_POWER_PREF": "LoW"], .highPerformance)
        #expect(env.1 == .envPower && env.1.isFromEnv && env.1.policy == .automatic)
        let explicitNone = try pick(["WGPU_POWER_PREF": "none"], .lowPower)
        #expect(explicitNone.1 == .envPower)
        #expect(requested == [.highPerformance, .lowPower, .none])
        #expect(enumerations == 0 && displays == 0)
        let named = try pick(["WGPU_ADAPTER_NAME": "scRe", "WGPU_POWER_PREF": "low"], .lowPower)
        #expect(named.0 == 1 && named.1 == .envName && named.2 == 2)
        #expect(named.1.policy == .pinned)
        #expect(throws: GpuPickError.self) { try pick(["WGPU_ADAPTER_NAME": "missing"], .lowPower) }
        let implicit = try pick([:], .none)
        #expect(implicit.0 == 0 && implicit.1 == .compositor)
        #expect(requested.count == 3 && enumerations == 3 && displays == 0)
    }

    @Test func missesReuseOneEnumerationAndKeepPresentationAndRequestFailuresDistinct() throws {
        for hasSurface in [false, true] {
            for presented in [false, true] {
                var enumerations = 0
                let result = try GpuAdapterPicker.pickWith(
                    env: [:], appPower: nil, compositor: "0000:0a:00.0",
                    presented: presented, hasSurface: hasSurface,
                    enumerate: { enumerations += 1; return [integrated, discrete] },
                    displays: { { $0.isPrimaryDisplay } },
                    request: { _ in .failure(.noMatch("unexpected adapter request")) }
                ).get()
                #expect(result.index == 0 && enumerations == 1 && result.enumerated == 2)
                #expect(result.reason == (presented || hasSurface ? .display : .windowGpu))
            }
        }
        let failure = GpuPickError.noMatch("no GPU adapter: No suitable graphics adapter found")
        let result = GpuAdapterPicker.pickWith(
            env: [:], appPower: nil, compositor: nil, presented: false, hasSurface: false,
            enumerate: { Issue.record("unnecessary enumeration"); return [] }, displays: { nil },
            request: { power in
                #expect(power == .lowPower)
                return .failure(failure)
            }
        )
        #expect(throws: failure) { try result.get() }
        #expect(try GpuAdapterPicker.skipTestWithoutGpu(failure.description, allow: true))
        #expect(throws: GpuPickError.self) { try GpuAdapterPicker.skipTestWithoutGpu(failure.description, allow: false) }
        for error in ["no GPU adapter matches WGPU_ADAPTER_NAME=foo", "no GPU device: out of memory", "shader rejected"] {
            #expect(throws: GpuPickError.self) { try GpuAdapterPicker.skipTestWithoutGpu(error, allow: true) }
        }
    }

    @Test func hardwarePrecedesSoftwareAndVulkanPrecedesGlForTheSameAdapter() throws {
        var vulkan = integrated
        vulkan.backend = "Vulkan"
        let software = GpuAdapterCandidate(name: "llvmpipe", backend: "Vulkan", deviceType: "Cpu", isSoftware: true)
        let adapters = [software, integrated, vulkan]
        #expect(GpuAdapterPicker.bestAdapter(in: adapters, presented: true, power: .lowPower) == 2)
        #expect(GpuAdapterPicker.bestAdapter(in: [software, integrated], presented: true, power: .none) == 1)
        let named = try GpuAdapterPicker.pickQuiet(candidates: adapters, presented: true,
                                                   env: ["WGPU_ADAPTER_NAME": "integrated"], appPower: nil).get()
        #expect(named.index == 2 && named.fromEnv && named.policy == .pinned)
        let compositor = try GpuAdapterPicker.pickQuiet(candidates: adapters, presented: true,
                                                        compositor: integrated.pciBusId, env: [:], appPower: nil).get()
        #expect(compositor.index == 2 && compositor.hardwareCount == 2)
        #expect(compositor.onCompositorDevice(vulkan) && compositor.shows(integrated))
        #expect(!compositor.shows(discrete) && !compositor.shows(software))
        #expect(named.shows(discrete) && named.shows(software))
        vulkan.supportsSurface = false
        let onlyGL = try GpuAdapterPicker.pickQuiet(candidates: [vulkan, integrated], presented: true,
                                                    compositor: integrated.pciBusId, env: [:], appPower: nil).get()
        #expect(onlyGL.index == 1)
        let fallback = try GpuAdapterPicker.pickSoftwareQuiet(candidates: adapters, presented: true).get()
        #expect(fallback.index == 0 && fallback.reason == .softwareFallback && fallback.policy == .pinned)
        #expect(!fallback.fromEnv)
    }

    @Test func softwareAndHeadlessWarpAreExcludedFromTheDxgiHardwareSet() {
        #expect(!GpuAdapterPicker.isHardwareDXGIAdapter(vendor: 0x1414, device: 0x8c, software: false))
        #expect(!GpuAdapterPicker.isHardwareDXGIAdapter(vendor: 0x10de, device: 0, software: true))
        #expect(GpuAdapterPicker.isHardwareDXGIAdapter(vendor: 0x1414, device: 1, software: false))
        #expect(GpuAdapterPicker.isHardwareDXGIAdapter(vendor: 0x8086, device: 0x8c, software: false))
    }

    @Test func compositorIdentitiesAcceptPlatformGpusAndLowercasePciIds() {
        for name in ["xe", "i915", "amdgpu", "panthor", "v3d", "virtio_gpu"] {
            let device = GpuCompositorDevice.fromLinks(device: "../../../0000:0B:00.0", driver: "../pci/drivers/" + name)
            #expect(device == GpuCompositorDevice(pci: "0000:0b:00.0", driver: name))
        }
        #expect(GpuCompositorDevice.fromLinks(device: "../1002000000.v3d", driver: "../platform/drivers/v3d")
                == GpuCompositorDevice(driver: "v3d"))
        #expect(GpuCompositorDevice.fromLinks(device: "../../../0000:00:02.0", driver: nil)
                == GpuCompositorDevice(pci: "0000:00:02.0"))
        for device in [nil, "../bogus", "../0000:AF:0:0", "../0000:00:0g.0"] {
            #expect(GpuCompositorDevice.fromLinks(device: device, driver: "/") == nil)
        }
    }

    @Test func surfaceProbesSeparateExplicitGlFromTheLazyLinuxFallback() {
        typealias Policy = GpuBackendPolicy
        #expect(Policy.androidSurfaceBackends == [.vulkan, .gl])
        #expect(Policy.singleBackendMatches(.vulkan, expected: [.vulkan]))
        #expect(!Policy.singleBackendMatches(.gl, expected: [.vulkan, .gl]))
        #expect(!Policy.singleBackendMatches(.gl, expected: [.vulkan]))
        for raw in ["gl", "gles", "GL", "GLES", " gl ", " Gles "] {
            #expect(Policy.activeWgpuBackends(windows: false, linux: true, glesEnabled: true, env: raw) == [.gl])
            #expect(Policy.activeWgpuBackends(windows: true, linux: false, glesEnabled: false, env: raw) == [.dx12])
            #expect(!Policy.linuxLazyGlEnabled(linux: true, env: raw))
            #expect(!Policy.defaulted(env: raw, chosen: nil))
            #expect(Policy.resolve(env: raw, chosen: .metal) == .gl)
        }
        for raw in [nil, "", "wgpu", "metal", "vulkan", "bogus"] {
            #expect(Policy.activeWgpuBackends(windows: false, linux: true, glesEnabled: true, env: raw) == [.vulkan])
            #expect(Policy.linuxLazyGlEnabled(linux: true, env: raw))
            #expect(!Policy.linuxLazyGlEnabled(linux: false, env: raw))
        }
        #expect(Policy.nonAppleReason(glesEnabled: true, env: " GLES ") == "RUNE_GPU_BACKEND=gles")
        #expect(Policy.nonAppleReason(glesEnabled: false, env: " GLES ") == "")
        #expect(Policy.gate(backend: .metal, osMajor: 12, unavailable: false, isIOS: false) == .webGpu)
        #expect(Policy.gate(backend: .metal, osMajor: 17, unavailable: true, isIOS: true) == .webGpu)
        #expect(Policy.reasonFor(native: false, env: "metal", chosen: .metal, defaultBackend: .metal,
                                 osMajor: 17, unavailable: "no MTLSharedEvent") ==
                "Rune's Metal backend unavailable: no MTLSharedEvent")
    }
}
