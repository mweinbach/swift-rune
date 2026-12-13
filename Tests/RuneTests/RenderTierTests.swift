// crates/rune/src/runtime/tests/renderer_kind_backing.rs
import RuneRef
import Testing
@testable import Rune

@Suite("Renderer tier, software adapters and gliding policy")
struct RenderTierTests {
    private typealias Adapter = GpuFallbackCandidate

    @Test func tierEncodingAndPredicates() {
        let tiers: [RenderTier?] = [nil, .hardwareGpu, .softwareCpu, .softwareGpu]
        #expect(tiers.map(RenderTier.encodeOpt) == [0, 1, 2, 3])
        for tier in RenderTier.allCases {
            #expect(tier.isHardware == (tier == .hardwareGpu))
            #expect(tier.isSoftware == (tier != .hardwareGpu))
            #expect(tier.isCpu == (tier == .softwareCpu))
            #expect(tier.isSoftwareGpu == (tier == .softwareGpu))
            #expect(RenderTier(rawValue: tier.toU8()) == tier)
        }
        #expect(MemoryLayout<RenderTier?>.size == 1)
    }

    @Test func previewsStayUnclassifiedUntilTheDeviceIsKnown() {
        for mode: CpuFirst in [.auto, .gpu] {
            #expect(initialCpuRenderTier(mode, gpuFailed: false, handoverPossible: true) == nil)
            #expect(initialCpuRenderTier(mode, gpuFailed: false, handoverPossible: false) == .softwareCpu)
            #expect(initialCpuRenderTier(mode, gpuFailed: true, handoverPossible: true) == .softwareCpu)
        }
        #expect(initialCpuRenderTier(.only, gpuFailed: false, handoverPossible: true) == .softwareCpu)
    }

    @Test func gpuClassificationUsesDriverAndPciIdentityAndPreservesVirtualAcceleration() {
        for adapter in [
            Adapter(index: 0, name: "NVIDIA GeForce RTX", backend: "dx12", deviceType: .discreteGpu),
            Adapter(index: 0, name: "Intel Iris Xe", backend: "Dx12"),
            Adapter(index: 0, name: "Virtio-GPU Venus", backend: "Vulkan", deviceType: .virtualGpu),
            Adapter(index: 0, name: "VMware SVGA3D", backend: "OpenGL", deviceType: .virtualGpu),
            Adapter(index: 0, name: "virgl", backend: "gl", deviceType: .virtualGpu),
            Adapter(index: 0, name: "Apple Paravirtual device", backend: "Metal"),
            Adapter(index: 0, name: "AMD Radeon RX", backend: "gl", deviceType: .discreteGpu),
        ] {
            #expect(renderTierForAdapter(adapter) == .hardwareGpu)
        }
        for adapter in [
            Adapter(index: 0, name: "", backend: "Dx12", deviceType: .cpu),
            Adapter(index: 0, name: "", backend: "DX12", deviceType: .other, vendor: 0x1414, device: 0x008c),
            Adapter(index: 0, name: "Microsoft Basic Render Driver", backend: "Dx12", deviceType: .other),
            Adapter(index: 0, name: "llvmpipe (LLVM 19.1.0, 256 bits)", backend: "Vulkan", deviceType: .cpu),
            Adapter(index: 0, name: "softpipe", backend: "opengl", deviceType: .other),
            Adapter(index: 0, name: "Google SwiftShader", backend: "Vulkan", deviceType: .other),
        ] {
            #expect(renderTierForAdapter(adapter) == .softwareGpu)
            #expect(!GpuPresentPolicy.outlineGlidingForAdapterWith(adapter, override: nil))
            #expect(GpuPresentPolicy.outlineGlidingForAdapterWith(adapter, override: true))
        }
        let adapter = Adapter(index: 0, name: "Mesa", backend: "Vulkan", deviceType: .other)
        #expect(renderTierForAdapter(adapter, driver: "Mesa LaVaPiPe") == .softwareGpu)
        #expect(!GpuPresentPolicy.outlineGlidingForAdapterWith(adapter, driver: "WARP (test)", override: nil))
        #expect(GpuPresentPolicy.outlineGlidingForAdapterWith(adapter, driver: "warpSpeed", override: nil))
    }

    @Test func outlineGlideDistinguishesIntelIntegratedTiersByWholeTokens() {
        func adapter(_ name: String, _ id: UInt32 = 0, _ kind: GpuDeviceType = .integratedGpu) -> Adapter {
            Adapter(index: 0, name: name, backend: "Vulkan", deviceType: kind, vendor: 0x8086, device: id)
        }
        for id: UInt32 in [0x0150, 0x016F, 0x0412, 0x1600, 0x22B3, 0x1912, 0x5A84, 0x591B, 0x3EA0,
                           0x9BC5, 0x3184, 0x87C0, 0x87CA, 0x8A52, 0x4540, 0x4E7F] {
            #expect(GpuPresentPolicy.isLowFillRateIntelIGpu(adapter("Intel Graphics", id)))
            #expect(!GpuPresentPolicy.isLowFillRateIntelIGpu(adapter("Intel Graphics", id, .discreteGpu)))
        }
        for name in ["HD Graphics 630", "UHD Graphics 620", "UHD Graphics P630", "Iris(R) Plus", "Iris Pro 580",
                     "Iris(R) Xe Graphics", "UHD Graphics 730", "UHD Graphics 770", "UHD Graphics",
                     "Graphics", "Xeon", "Arcade", "archive", "Xe2a", "Xe3D"] {
            let a = adapter("Intel(R) \(name)")
            #expect(renderTierForAdapter(a) == .hardwareGpu)
            #expect(!GpuPresentPolicy.outlineGlidingForAdapterWith(a, override: nil))
            #expect(GpuPresentPolicy.outlineGlidingForAdapterWith(a, override: true))
        }
        for a in [adapter("Intel Arc Graphics", 0x3EA0), adapter("Intel Iris Xe2", 0x4540),
                  adapter("INTEL (xe3) Graphics"), adapter("Intel Iris Xe", 0x5912, .discreteGpu)] {
            #expect(GpuPresentPolicy.outlineGlidingForAdapterWith(a, override: nil))
            #expect(!GpuPresentPolicy.outlineGlidingForAdapterWith(a, override: false))
        }
        for input in ["on", " 1", " \n YeS", "true"] { #expect(GpuPresentPolicy.parseOutlineGlideOverride(input) == true) }
        for input in ["Off", "0 ", " NO\n", "FaLsE"] { #expect(GpuPresentPolicy.parseOutlineGlideOverride(input) == false) }
        for input in ["", "auto", "sometimes", nil] { #expect(GpuPresentPolicy.parseOutlineGlideOverride(input) == nil) }
    }

    @MainActor @Test func switchingBetweenSoftwareGpuAndCpuRestoresExistingAndNewPixels() throws {
        func solid(_ pixel: [UInt8]) -> Pixels {
            Pixels.fromRGBA(width: 16, height: 16, rgba: Array(repeating: pixel, count: 256).flatMap { $0 })
        }
        let red: [UInt8] = [220,40,30,255], green: [UInt8] = [30,210,60,255]
        let first = solid(red), second = solid(green)
        let runtime = Runtime(state: false, viewport: Vec2(64, 64), pixelScale: 1) { show, _ in
            let root: El<Bool> = col().size(64,64).child(el().key("first").size(16,16).pixels(first))
            return show ? root.child(el().key("second").size(16,16).pixels(second)) : root
        }
        func sample() -> [[UInt8]] {
            let frame = runtime.renderFrame(at: 0)
            return frame.instances.filter { $0.params.y == KIND_IMAGE }.map { q in
                let bytes = frame.images.texels
                let offset = 4 * (Int(q.uv.y) * Int(frame.images.width) + Int(q.uv.x))
                return Array(bytes[offset..<(offset + 4)])
            }
        }
        let gpu = DisplayGpuAdapter(backend: .openGL, device: "llvmpipe")
        runtime.installGpuTier(gpu)
        _ = runtime.renderFrame(at: 0)
        #expect(runtime.renderTier() == .softwareGpu && runtime.rendererKind() == .gpu)
        #expect(runtime.imagePacker.backing == .gpu && runtime.imagePacker.cpuBytes == 0)
        runtime.installCpuTier(nil)
        #expect(runtime.imagePacker.backing == .cpu)
        #expect(sample() == [red])
        runtime.update { show, tx in show = true; tx.instant() }
        _ = runtime.renderFrame(at: 0)
        runtime.settleAll()
        #expect(sample() == [red, green])
        runtime.installCpuTier(.softwareCpu)
        #expect(sample() == [red, green])
        runtime.installGpuTier(gpu)
        #expect(runtime.imagePacker.backing == .gpu && runtime.imagePacker.cpuBytes == 0)
        runtime.clearGpuLoss(nil, handle: nil, lostEpoch: nil)
        #expect(runtime.renderTier() == nil)
    }
}

extension RenderTierTests {
    @Test func hardwareOnlySelectionDistinguishesDeferredSoftwareFromUnavailableDrivers() throws {
        let software = GpuAdapterCandidate(name: "Mesa CPU", backend: "Vulkan", deviceType: "Other",
                                          driver: "lavapipe")
        let warp = GpuAdapterCandidate(name: "Basic", backend: "Dx12", deviceType: "Other",
                                      vendor: 0x1414, device: 0x008c)
        let hardware = GpuAdapterCandidate(name: "Virtio-GPU Venus", backend: "Vulkan", deviceType: "VirtualGpu")
        #expect(software.isSoftware && warp.isSoftware && !hardware.isSoftware)
        func pick(_ candidates: [GpuAdapterCandidate], hardwareOnly: Bool = true,
                  env: [String: String] = [:]) -> Result<GpuPickOutcome, GpuPickRequirementError> {
            GpuAdapterPicker.pickQuietWithRequirement(candidates: candidates, presented: true,
                                                       hardwareOnly: hardwareOnly, env: env, appPower: nil)
        }
        #expect(pick([software]) == .failure(.noHardwareAdapter("only software GPU adapter available (Mesa CPU)")))
        #expect(pick([warp]) == .failure(.noHardwareAdapter("only software GPU adapter available (Basic)")))
        #expect(pick([]) == .failure(.unavailable("no usable GPU adapter found")))
        let choice = try pick([software, hardware]).get()
        #expect(choice.reason == .lowPower && choice.index == 1 && choice.hardwareCount == 1)
        let named = try pick([software, hardware], env: ["WGPU_ADAPTER_NAME": "Mesa"]).get()
        #expect(named.reason == .envName && named.index == 0)
        let optional = try pick([software], hardwareOnly: false).get()
        #expect(optional.reason == .lowPower && optional.index == 0)
        #expect(pick([software], env: ["WGPU_POWER_PREF": "high"]) ==
                .failure(.noHardwareAdapter("only software GPU adapter available (Mesa CPU)")))
    }

    @Test func pinnedSelectionDoesNotInvokeHardwareProbeAndSoftwarePciDoesNotWin() throws {
        let s = GpuAdapterCandidate(name: "llvmpipe", backend: "Vulkan", pciBusId: "0000:01:00.0")
        let h = GpuAdapterCandidate(name: "AMD Radeon RX", backend: "Vulkan", isPrimaryDisplay: true)
        var requests = 0, checks = 0, enumerations = 0
        func pick(_ env: [String: String], compositor: String? = nil) throws -> GpuPickReason {
            let result = GpuAdapterPicker.pickWithRequirement(
                env: env, appPower: nil, compositor: compositor, presented: true, hasSurface: false,
                hardwareOnly: true, enumerate: { enumerations += 1; return [s,h] },
                displays: { { $0.isPrimaryDisplay } }, request: { _ in requests += 1; return .success(1) },
                softwareLabel: { _ in checks += 1; return nil }
            )
            return try result.get().reason
        }
        #expect(try pick(["WGPU_ADAPTER_NAME": "llvm"]) == .envName)
        #expect(requests == 0 && checks == 0 && enumerations == 1)
        #expect(try pick([:], compositor: s.pciBusId) == .display)
        #expect(requests == 0 && checks == 0 && enumerations == 2)
        #expect(try pick(["WGPU_POWER_PREF": "high"]) == .envPower)
        #expect(requests == 1 && checks == 1 && enumerations == 2)
    }

    @Test func preferGpuBypassesIdleDeferralEvenForSoftwareAdapters() {
        var probed = false
        let choice = Win32CpuHandover.idleHandover(mode: .gpu, policy: .automatic, readyAndDue: true) {
            probed = true
            return false
        }
        #expect(choice == .start(deferSoftware: false))
        // Probe to choose a plain HWND for WARP, without skipping the job.
        #expect(probed)
        #expect(!LinuxCpuHandover.defersSoftware(mode: .gpu, policy: .automatic))
        #expect(!CpuFirst.gpu.opensOnCPU(policy: .automatic, transparent: false,
                                         hasGPU: false, poolGPU: .cpu))
        #expect(CpuFirst.auto.opensOnCPU(policy: .automatic, transparent: false,
                                         hasGPU: false, poolGPU: .cpu))
        #expect(!CpuFirst.gpu.macOSOpensOnCPU(policy: .automatic, hasGPU: false, hasMetalDevice: true))
        #expect(CpuFirst.gpu.macOSOpensOnCPU(policy: .automatic, hasGPU: false, hasMetalDevice: false))
    }
}
