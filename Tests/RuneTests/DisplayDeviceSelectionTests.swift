import Foundation
import Testing
@testable import Rune

@Suite("Linux display device selection")
struct DisplayDeviceSelectionTests {
    @Test func resolvesOneSessionAndNeverForcesXwayland() {
        let cases: [([String: String], VulkanICD.DisplaySession)] = [
            ([:], .none), (["DISPLAY": ""], .none),
            (["DISPLAY": ":0"], .x11), (["DISPLAY": ":4.2", "WAYLAND_DISPLAY": "", "WAYLAND_SOCKET": ""], .x11),
            (["DISPLAY": ":1", "WAYLAND_DISPLAY": "wayland-1"], .wayland),
            (["DISPLAY": ":1", "WAYLAND_SOCKET": "27"], .wayland),
            (["WAYLAND_SOCKET": "0"], .wayland), (["WAYLAND_DISPLAY": "wayland-0"], .wayland)
        ]
        for (environment, expected) in cases {
            let session = VulkanICD.selectDisplaySession { environment[$0] }
            #expect(session == expected)
            for result: String? in ["v3d", nil] {
                var calls: [VulkanICD.DisplaySession] = []
                let device = VulkanICD.resolveDisplayDevice(session,
                    probeWayland: { calls.append(.wayland); return result },
                    probeX11: { calls.append(.x11); return result })
                #expect(calls == (expected == .none ? [] : [expected]))
                #expect(device == (expected == .none ? nil : result))
            }
        }
    }

    @Test func exactlyOneDRI3CharacterDevice() {
        let number: UInt64 = 226 << 8 | 128
        for major: UInt32 in [0, 1, 2] {
            for count: UInt8 in [0, 1, 2] {
                for valid in [false, true] {
                    let reply = VulkanICD.dri3ReplyRdev(majorVersion: major, nfd: count,
                                                        isCharDevice: valid, rdev: number)
                    #expect(reply == (valid && major > 0 && count == 1 ? number : nil))
                }
            }
        }
    }

    @Test func overridesAndPowerPreferenceBypassBothDRI3AndDriverDiscovery() {
        var probes = 0, scans = 0
        func decide(_ environment: [String: String], _ appPower: Bool = false,
                    vulkan: Bool = true, debug: Bool = false, prior: Bool = false,
                    hook: Bool = true) -> VulkanICD.DirectDriverPlan {
            let request = VulkanICD.directDriverInput(
                vulkanBackend: vulkan, debugOrValidation: debug, previouslyFailed: prior, halHookAvailable: hook,
                environment: environment, appPowerPreference: appPower,
                display: { probes += 1; return GpuCompositorDevice(driver: "v3d") },
                discover: { name in scans += 1; return [name] })
            return VulkanICD.decide(request)
        }
        for name in VulkanICD.overrideEnvVars {
            #expect(decide([name: "override"], true) == .default(.envOverride))
        }
        #expect(decide([:], true) == .default(.appPowerPreference))
        #expect(decide([:], false, vulkan: false) == .default(.noVulkanBackend))
        #expect(decide([:], false, debug: true) == .default(.debugOrValidation))
        #expect(decide([:], false, prior: true) == .default(.previouslyFailed))
        #expect(decide([:], false, hook: false) == .default(.unpatchedHal))
        #expect(probes == 0 && scans == 0)
        #expect(decide(["DISPLAY": ":0", "WGPU_POWER_PREF": ""]) == .direct(["v3d"]))
        #expect(probes == 1 && scans == 1)
    }

    @Test func broadcomX11ManifestsAndAbsentDRI3() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["lvp", "broadcom", "radeon", "freedreno"] {
            let manifest = #"{"ICD":{"library_path":"/usr/lib/aarch64-linux-gnu/libvulkan_\#(name).so","library_arch":"64"}}"#
            try Data(manifest.utf8).write(to: root.appendingPathComponent("\(name)_icd.aarch64.json"))
        }
        var reads = 0
        func choose(_ display: GpuCompositorDevice?) -> VulkanICD.DirectDriverPlan {
            let request = VulkanICD.directDriverInput(
                vulkanBackend: true, halHookAvailable: true, environment: ["DISPLAY": ":0"],
                appPowerPreference: false, display: { display },
                discover: { driver in
                    let scan = VulkanICD.scanCandidateLibraries(kernelDriver: driver, dirs: [root.path],
                                                                targetPointerWidth: "64")
                    reads += scan?.stats.manifestsRead ?? 0
                    return scan?.libraries ?? []
                })
            return VulkanICD.decide(request)
        }
        #expect(choose(nil) == .default(.unknownDriver))
        #expect(reads == 0)
        let plan = choose(GpuCompositorDevice(driver: "v3d"))
        #expect(plan == .direct(["/usr/lib/aarch64-linux-gnu/libvulkan_broadcom.so"]))
        #expect(reads == 1)
        let fallback = VulkanICD.selectDirectOrDefault(plan: plan, buildDirect: { _ in "limited" },
                                                       matches: { _ in false }, buildDefault: { "all" })
        #expect(!fallback.usedDirect && fallback.instance == "all")
    }
}

extension DisplayDeviceSelectionTests {
    @Test func relaxAdapterConformanceOnlyAfterAnEmptyEnumeration() {
        let pci = "0000:0a:00.0"
        let hardware = GpuFallbackCandidate(index: 0, name: "GPU", backend: "Vulkan", pci: pci)
        for first in [false, true] {
            for second in [false, true] {
                for allow in [false, true] {
                    var builds: [Bool] = []
                    let result = VulkanICD.createLinuxInstance(
                        plan: .default(.envOverride), compositorPci: pci, allowNonconformant: allow,
                        build: { paths, relaxed in
                            #expect(paths == nil)
                            builds.append(relaxed)
                            return relaxed
                        }, hasVulkan: { _ in true }, isDirect: { _ in false },
                        enumerate: { ($0 ? second : first) ? [hardware] : [] })
                    #expect(builds == (first || !allow ? [false] : [false, true]))
                    #expect(result.instance == (!first && second && allow))
                    #expect(!result.usedDirect)
                }
            }
        }
    }

    @Test func directDriverRequiresTheVulkanBackendAndTheCompositorAdapter() {
        let expected = "0000:0A:00.0"
        let paths = ["/example/mesa.so"]
        for hasHal in [false, true] {
            for direct in [false, true] {
                for matches in [false, true] {
                    var unlimited = 0, probes = 0
                    let result = VulkanICD.createLinuxInstance(
                        plan: .direct(paths), compositorPci: expected, allowNonconformant: true,
                        build: { libraries, _ in
                            if libraries == nil { unlimited += 1 }
                            else { #expect(libraries == paths) }
                            return libraries != nil
                        }, hasVulkan: { !$0 || hasHal }, isDirect: { $0 && direct },
                        enumerate: { restricted in
                            if restricted { probes += 1 }
                            let pci = restricted && !matches ? "0000:01:00.0" : expected.lowercased()
                            return [GpuFallbackCandidate(index: 0, name: "GPU", backend: "Vulkan", pci: pci)]
                        })
                    let wanted = hasHal && direct && matches
                    #expect(result.usedDirect == wanted)
                    #expect(result.instance == wanted)
                    #expect(unlimited == (wanted ? 0 : 1))
                    #expect(probes == (hasHal ? 1 : 0))
                }
            }
        }
    }
}
