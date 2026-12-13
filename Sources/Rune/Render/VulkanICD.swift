import Foundation
#if os(Linux) && canImport(CRuneLinux)
import CRuneLinux
#endif

// MARK: - Linux Vulkan ICD Manifest Discovery & Direct-Driver Loading (`crates/rune/src/render/vulkan_icd.rs`)

public enum VulkanICD {
    public enum DisplaySession: Sendable, Equatable {
        case wayland, x11, none
    }

    /// Match the host's display choice without opening an Xwayland socket
    /// while the main compositor is known to be Wayland.
    public static func selectDisplaySession(_ lookup: (String) -> String?) -> DisplaySession {
        if lookup("WAYLAND_DISPLAY")?.isEmpty == false || lookup("WAYLAND_SOCKET")?.isEmpty == false {
            return .wayland
        }
        return lookup("DISPLAY")?.isEmpty == false ? .x11 : .none
    }

    public static func resolveDisplayDevice<D>(_ session: DisplaySession,
                                               probeWayland: () -> D?, probeX11: () -> D?) -> D? {
        switch session {
        case .wayland: probeWayland()
        case .x11: probeX11()
        case .none: nil
        }
    }

    public static func dri3ReplyRdev(majorVersion: UInt32, nfd: UInt8,
                                      isCharDevice: Bool, rdev: UInt64) -> UInt64? {
        majorVersion >= 1 && nfd == 1 && isCharDevice ? rdev : nil
    }

    public static let displayServerDevice: GpuCompositorDevice? = {
        #if os(Linux) && canImport(CRuneLinux)
        let environment = ProcessInfo.processInfo.environment
        return resolveDisplayDevice(selectDisplaySession { environment[$0] },
                                    probeWayland: { GpuCompositorDevice.current },
                                    probeX11: {
            var number: UInt64 = 0
            guard rune_gpu_x11_device(&number) != 0 else { return nil }
            return GpuCompositorDevice.fromDeviceNumber(number)
        })
        #else
        return nil
        #endif
    }()

    /// Build the input lazily. Pinned selection, validation and a failed
    /// prior attempt bypass both the display query and manifest I/O.
    public static func directDriverInput(
        vulkanBackend: Bool, debugOrValidation: Bool = false, previouslyFailed: Bool = false,
        halHookAvailable: Bool, loaderExtensionSupported: Bool = true,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        appPowerPreference: Bool = GpuPower.preferred() != nil,
        display: () -> GpuCompositorDevice? = { displayServerDevice },
        discover: (String) -> [String]
    ) -> DirectDriverInput {
        var input = DirectDriverInput(
            vulkanBackend: vulkanBackend, debugOrValidation: debugOrValidation,
            previouslyFailed: previouslyFailed, envOverride: hasOverrideEnv { environment[$0] },
            appPowerPreference: appPowerPreference, halHookAvailable: halHookAvailable,
            loaderExtensionSupported: loaderExtensionSupported, compositorDriver: nil,
            candidateLibraries: []
        )
        if decide(input) == .default(.unknownDriver),
           let driver = display()?.driver, icdPrefixes(for: driver) != nil {
            input.compositorDriver = driver
            input.candidateLibraries = discover(driver)
        }
        return input
    }

    public static let maxManifestDirs: Int = 32
    public static let maxDirEntriesPerDir: Int = 256
    public static let maxManifestFiles: Int = 32
    public static let maxManifestBytes: UInt64 = 64 * 1024
    public static let maxCandidateLibs: Int = 8

    public static let overrideEnvVars: [String] = [
        "WGPU_ADAPTER_NAME",
        "WGPU_POWER_PREF",
        "VK_ICD_FILENAMES",
        "VK_DRIVER_FILES",
        "VK_ADD_DRIVER_FILES",
        "VK_LOADER_DRIVERS_SELECT",
        "VK_LOADER_DRIVERS_DISABLE",
        "VK_LOADER_SETTINGS_OVERRIDE",
        "VK_INSTANCE_LAYERS",
        "VK_LOADER_LAYERS_ENABLE",
        "VK_LOADER_LAYERS_DISABLE",
    ]

    public static func hasOverrideEnv(_ lookup: (String) -> String?) -> Bool {
        overrideEnvVars.contains { name in
            if let val = lookup(name), !val.isEmpty { return true }
            return false
        }
    }

    /// Maps a Linux DRM kernel driver name to matching Vulkan ICD manifest filename prefixes.
    public static func icdPrefixes(for kernelDriver: String) -> [String]? {
        switch kernelDriver {
        case "i915", "xe": return ["intel_icd", "intel_hasvk_icd"]
        case "amdgpu": return ["radeon_icd", "amd_icd", "amd_pro_icd"]
        case "nvidia": return ["nvidia_icd"]
        case "nouveau": return ["nouveau_icd"]
        case "msm": return ["freedreno_icd"]
        case "panfrost", "panthor": return ["panfrost_icd"]
        case "v3d": return ["broadcom_icd"]
        case "asahi": return ["asahi_icd"]
        case "powervr": return ["powervr_mesa_icd", "powervr_icd"]
        case "virtio_gpu": return ["virtio_icd"]
        default: return nil
        }
    }

    public struct DirectDriverInput: Sendable, Equatable {
        public var vulkanBackend: Bool
        public var debugOrValidation: Bool
        public var previouslyFailed: Bool
        public var envOverride: Bool
        public var appPowerPreference: Bool
        public var halHookAvailable: Bool
        public var loaderExtensionSupported: Bool
        public var compositorDriver: String?
        public var candidateLibraries: [String]

        public init(
            vulkanBackend: Bool,
            debugOrValidation: Bool = false,
            previouslyFailed: Bool = false,
            envOverride: Bool = false,
            appPowerPreference: Bool = false,
            halHookAvailable: Bool = true,
            loaderExtensionSupported: Bool = true,
            compositorDriver: String?,
            candidateLibraries: [String]
        ) {
            self.vulkanBackend = vulkanBackend
            self.debugOrValidation = debugOrValidation
            self.previouslyFailed = previouslyFailed
            self.envOverride = envOverride
            self.appPowerPreference = appPowerPreference
            self.halHookAvailable = halHookAvailable
            self.loaderExtensionSupported = loaderExtensionSupported
            self.compositorDriver = compositorDriver
            self.candidateLibraries = candidateLibraries
        }
    }

    public enum FallbackReason: String, Sendable, Equatable, Hashable {
        case noVulkanBackend
        case debugOrValidation
        case previouslyFailed
        case envOverride
        case appPowerPreference
        case unpatchedHal
        case extensionAbsent
        case unknownDriver
        case noCandidateLibraries
    }

    public enum DirectDriverPlan: Sendable, Equatable {
        case `default`(FallbackReason)
        case direct([String])
    }

    /// Single pure decision function matching `vulkan_icd::decide`.
    public static func decide(_ input: DirectDriverInput) -> DirectDriverPlan {
        if !input.vulkanBackend { return .default(.noVulkanBackend) }
        if input.debugOrValidation { return .default(.debugOrValidation) }
        if input.previouslyFailed { return .default(.previouslyFailed) }
        if input.envOverride { return .default(.envOverride) }
        if input.appPowerPreference { return .default(.appPowerPreference) }
        if !input.halHookAvailable { return .default(.unpatchedHal) }
        if !input.loaderExtensionSupported { return .default(.extensionAbsent) }
        guard let driver = input.compositorDriver, icdPrefixes(for: driver) != nil else {
            return .default(.unknownDriver)
        }
        if input.candidateLibraries.isEmpty { return .default(.noCandidateLibraries) }
        return .direct(input.candidateLibraries)
    }

    public static func flatpakGlArchTriple(targetArch: String) -> String? {
        switch targetArch {
        case "x86_64": return "x86_64-linux-gnu"
        case "aarch64", "arm64": return "aarch64-linux-gnu"
        case "x86", "i386": return "i386-linux-gnu"
        case "arm": return "arm-linux-gnueabihf"
        case "riscv64": return "riscv64-linux-gnu"
        case "powerpc64": return "powerpc64le-linux-gnu"
        default: return nil
        }
    }

    private static func isXdgPath(_ entry: String) -> Bool {
        entry.hasPrefix("/")
    }

    private static func pushUniqueDir(_ out: inout [String], base: String) {
        guard out.count < maxManifestDirs else { return }
        let dir = URL(fileURLWithPath: base).appendingPathComponent("vulkan").appendingPathComponent("icd.d").path
        if !out.contains(dir) {
            out.append(dir)
        }
    }

    /// Standard Linux Vulkan ICD manifest directories in Vulkan-Loader priority order, including
    /// NixOS and Flatpak.
    public static func icdSearchDirs(
        env: (String) -> String?,
        targetArch: String
    ) -> [String] {
        var dirs: [String] = []
        let home = env("HOME").flatMap { isXdgPath($0) ? $0 : nil }

        if let cfgHome = env("XDG_CONFIG_HOME"), isXdgPath(cfgHome) {
            pushUniqueDir(&dirs, base: cfgHome)
        } else if let home {
            pushUniqueDir(&dirs, base: URL(fileURLWithPath: home).appendingPathComponent(".config").path)
        }

        let cfgList = env("XDG_CONFIG_DIRS").flatMap { $0.isEmpty ? nil : $0 } ?? "/etc/xdg"
        var addedCfg = false
        for part in cfgList.split(separator: ":", omittingEmptySubsequences: false).map(String.init) {
            if isXdgPath(part) {
                pushUniqueDir(&dirs, base: part)
                addedCfg = true
            }
        }
        if !addedCfg {
            pushUniqueDir(&dirs, base: "/etc/xdg")
        }

        pushUniqueDir(&dirs, base: "/etc")

        if let dataHome = env("XDG_DATA_HOME"), isXdgPath(dataHome) {
            pushUniqueDir(&dirs, base: dataHome)
        } else if let home {
            let localShare = URL(fileURLWithPath: home).appendingPathComponent(".local").appendingPathComponent("share").path
            pushUniqueDir(&dirs, base: localShare)
        }

        let dataList = env("XDG_DATA_DIRS").flatMap { $0.isEmpty ? nil : $0 } ?? "/usr/local/share:/usr/share"
        var addedData = false
        for part in dataList.split(separator: ":", omittingEmptySubsequences: false).map(String.init) {
            if isXdgPath(part) {
                pushUniqueDir(&dirs, base: part)
                addedData = true
            }
        }
        if !addedData {
            pushUniqueDir(&dirs, base: "/usr/local/share")
            pushUniqueDir(&dirs, base: "/usr/share")
        }

        pushUniqueDir(&dirs, base: "/run/opengl-driver/share")
        if let triple = flatpakGlArchTriple(targetArch: targetArch) {
            pushUniqueDir(&dirs, base: "/usr/lib/\(triple)/GL")
        }

        return dirs
    }

    public struct ScanStats: Sendable, Equatable {
        public var dirsChecked: Int = 0
        public var manifestsRead: Int = 0
        public init(dirsChecked: Int = 0, manifestsRead: Int = 0) {
            self.dirsChecked = dirsChecked
            self.manifestsRead = manifestsRead
        }
    }

    public enum ParsedManifest: Sendable, Equatable {
        case library(String)
        case skip
        case invalid
    }

    /// Resolves `ICD.library_path` following Vulkan-Loader rules.
    public static func resolveLibraryPath(_ libraryPath: String, manifestDir: String) -> String {
        if libraryPath.hasPrefix("/") {
            return libraryPath
        }
        if libraryPath.contains("/") || libraryPath.contains("\\") {
            return URL(fileURLWithPath: manifestDir).appendingPathComponent(libraryPath).standardizedFileURL.path
        }
        return libraryPath
    }

    /// Parses one Vulkan ICD JSON manifest body, filtering `ICD.library_arch` and
    /// `ICD.is_portability_driver`.
    public static func parseManifestJSON(
        _ data: Data,
        manifestDir: String,
        targetPointerWidth: String
    ) -> ParsedManifest {
        guard let obj = try? JSONSerialization.jsonObject(with: data, options: []),
              let root = obj as? [String: Any],
              let icd = root["ICD"] as? [String: Any]
        else {
            return .invalid
        }
        if let portability = icd["is_portability_driver"] {
            // In Foundation JSONSerialization, booleans bridge as CFBoolean/NSNumber; distinguish
            // booleans from numeric integers using CFGetTypeID or NSNumber type check.
            guard let num = portability as? NSNumber,
                  String(cString: num.objCType) == "c" || String(cString: num.objCType) == "B"
            else {
                return .invalid
            }
            if num.boolValue {
                return .skip
            }
        }
        if let archAny = icd["library_arch"] {
            guard let arch = archAny as? String else { return .invalid }
            if arch != targetPointerWidth { return .skip }
        }
        guard let libPath = icd["library_path"] as? String, !libPath.isEmpty else {
            return .invalid
        }
        return .library(resolveLibraryPath(libPath, manifestDir: manifestDir))
    }

    /// Reads at most `maxManifestBytes` from a regular file (following symlinks), mirroring
    /// `vulkan_icd::read_bounded_manifest`. Returns `nil` if the file cannot be opened, is not
    /// a regular file, or exceeds `maxManifestBytes`.
    private static func readBoundedManifest(at path: String) -> Data? {
        let resolvedURL = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        guard let values = try? resolvedURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let fileSize = values.fileSize,
              fileSize >= 0,
              UInt64(fileSize) <= maxManifestBytes
        else {
            return nil
        }
        guard let handle = try? FileHandle(forReadingFrom: resolvedURL) else { return nil }
        defer { try? handle.close() }
        let limit = Int(maxManifestBytes) + 1
        var data = Data()
        data.reserveCapacity(min(fileSize, Int(maxManifestBytes)))
        do {
            while data.count < limit {
                let remaining = limit - data.count
                guard let chunk = try handle.read(upToCount: remaining), !chunk.isEmpty else {
                    break
                }
                data.append(chunk)
            }
        } catch {
            return nil
        }
        guard UInt64(data.count) <= maxManifestBytes else { return nil }
        return data
    }

    /// Bounded directory scan for JSON manifests matching `kernelDriver`.
    public static func scanCandidateLibraries(
        kernelDriver: String,
        dirs: [String],
        targetPointerWidth: String
    ) -> (libraries: [String], stats: ScanStats)? {
        guard let prefixes = icdPrefixes(for: kernelDriver) else { return nil }
        var libraries: [String] = []
        var stats = ScanStats()
        let fm = FileManager.default

        for dir in dirs.prefix(maxManifestDirs) {
            stats.dirsChecked += 1
            guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            var matching: [String] = []
            for entry in entries.prefix(maxDirEntriesPerDir) {
                if entry.hasSuffix(".json") && prefixes.contains(where: { entry.hasPrefix($0) }) {
                    matching.append(entry)
                }
            }
            matching.sort()
            for name in matching {
                if stats.manifestsRead >= maxManifestFiles { return nil }
                stats.manifestsRead += 1
                let path = URL(fileURLWithPath: dir).appendingPathComponent(name).path
                guard let data = readBoundedManifest(at: path) else {
                    return nil
                }
                switch parseManifestJSON(data, manifestDir: dir, targetPointerWidth: targetPointerWidth) {
                case let .library(lib):
                    if !libraries.contains(lib) && libraries.count < maxCandidateLibs {
                        libraries.append(lib)
                    }
                case .skip:
                    break
                case .invalid:
                    return nil
                }
            }
        }
        return (libraries, stats)
    }

    /// Whether a direct-driver instance's enumerated adapters satisfy the compositor's GPU.
    public static func directAdaptersMatch(
        compositorPci: String?,
        adapters: [GpuFallbackCandidate]
    ) -> Bool {
        if let pci = compositorPci, !pci.isEmpty {
            return adapters.contains {
                !$0.pci.isEmpty && $0.pci.caseInsensitiveCompare(pci) == .orderedSame
            }
        }
        return adapters.contains { $0.deviceType != .cpu }
    }

    public static func selectDirectOrDefault<I>(
        plan: DirectDriverPlan,
        buildDirect: ([String]) -> I,
        matches: (I) -> Bool,
        buildDefault: () -> I
    ) -> (instance: I, usedDirect: Bool) {
        switch plan {
        case .default:
            return (buildDefault(), false)
        case let .direct(paths):
            let direct = buildDirect(paths)
            if matches(direct) {
                return (direct, true)
            }
            return (buildDefault(), false)
        }
    }
}

extension VulkanICD {
    /// Native driver clients provide the actual instance factory. A nil
    /// path list requests the ordinary loader. Never relax adapter rules if
    /// a conformant adapter is visible or if relaxation would add none.
    public static func createLinuxInstance<Instance>(
        plan: DirectDriverPlan,
        compositorPci: String?,
        allowNonconformant: Bool = GpuAdapterPicker.allowsNonConformantVulkanFallback(),
        build: (_ libraries: [String]?, _ allowNonconformant: Bool) -> Instance,
        hasVulkan: (Instance) -> Bool, isDirect: (Instance) -> Bool,
        enumerate: (Instance) -> [GpuFallbackCandidate]
    ) -> (instance: Instance, usedDirect: Bool) {
        func select(_ paths: [String]?) -> (instance: Instance, adapters: [GpuFallbackCandidate]) {
            let first = build(paths, false)
            guard hasVulkan(first) else { return (first, []) }
            let adapters = enumerate(first)
            if !adapters.isEmpty || !allowNonconformant { return (first, adapters) }
            let fallback = build(paths, true)
            let alternatives = hasVulkan(fallback) ? enumerate(fallback) : []
            return alternatives.isEmpty ? (first, []) : (fallback, alternatives)
        }

        if plan == .default(.noVulkanBackend) { return (build(nil, false), false) }
        let selected = selectDirectOrDefault(
            plan: plan, buildDirect: { select($0) },
            matches: { candidate in
                isDirect(candidate.instance)
                    && directAdaptersMatch(compositorPci: compositorPci, adapters: candidate.adapters)
            }, buildDefault: { select(nil) })
        return (selected.instance.instance, selected.usedDirect)
    }
}
