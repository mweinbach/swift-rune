// crates/rune-gpu/src/{present_policy,pick}.rs
import Foundation

extension GpuAdapterPicker {
    /// Driver names are evidence across all backends. Virtual hardware such
    /// as Venus and virgl must be distinguished from software rasterizers.
    public static func isSoftwareInfo(_ adapter: GpuFallbackCandidate, driver: String = "") -> Bool {
        if adapter.isSoftware { return true }
        if adapter.vendor == 0x1414 && adapter.device == 0x008c &&
            adapter.backend.caseInsensitiveCompare("dx12") == .orderedSame { return true }
        return isSoftwareDriverName(adapter.name) || isSoftwareDriverName(driver)
    }

    static func isSoftwareDriverName(_ text: String) -> Bool {
        if text.isEmpty { return false }
        // The same set of exact driver tokens applies to non-GL driver names.
        return GpuFallbackChain.isSoftwareAdapter(backend: "gl", deviceType: .other, name: text)
            || text.lowercased().contains("microsoft basic render driver")
    }
}

extension GpuPresentPolicy {
    public static let qualcommVendorID: UInt32 = 0x5143
    public static let armVendorID: UInt32 = 0x13b5
    public static let imaginationVendorID: UInt32 = 0x1010

    public static func isMobileGpu(_ adapter: GpuFallbackCandidate) -> Bool {
        switch adapter.vendor {
        case qualcommVendorID, armVendorID, imaginationVendorID: return true
        default: break
        }
        let name = adapter.name.lowercased()
        let tokens = words(name)
        return name.contains("adreno") || tokens.contains("mali") || tokens.contains("immortalis") ||
            name.contains("powervr") || name.contains("xclipse")
    }

    public static let outlineGlideEnv = "RUNE_OUTLINE_GLIDE"

    public static func parseOutlineGlideOverride(_ raw: String?) -> Bool? {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "1", "true", "on", "yes": true
        case "0", "false", "off", "no": false
        default: nil
        }
    }

    public static func isLegacyIntelIGpuDeviceID(_ device: UInt32) -> Bool {
        switch device {
        case 0x0150...0x016f, 0x1600...0x16ff, 0x22b0...0x22b3, 0x1900...0x19ff,
             0x5a84...0x5a85, 0x5900...0x59ff, 0x3e90...0x3eff, 0x9b00...0x9bff,
             0x3184...0x3185, 0x87c0, 0x87ca, 0x8a50...0x8a7f, 0x4540...0x457f,
             0x4e50...0x4e7f:
            return true
        default:
            return isIntelHaswellDeviceID(device)
        }
    }

    private static func words(_ name: String) -> [Substring] {
        name.lowercased().split { !$0.isASCII || !($0.isLetter || $0.isNumber) }
    }

    public static func isLowFillRateIntelIGpu(_ adapter: GpuFallbackCandidate) -> Bool {
        guard adapter.vendor == intelVendorID, adapter.deviceType == .integratedGpu else { return false }
        let tokens = words(adapter.name)
        // Gen12 Xe-LP (including Iris Xe and UHD 7xx) still benefits from
        // cached glyph quads. Avoid guessing the generation from model digits.
        return !tokens.contains("arc") && !tokens.contains("xe2") && !tokens.contains("xe3")
    }

    /// Cached quads avoid excessive fragment load while gliding at fixed
    /// scale. Glyph scaling remains independent of this preference.
    public static func outlineGlidingForAdapterWith(
        _ adapter: GpuFallbackCandidate, driver: String = "", override: Bool?
    ) -> Bool {
        if let override { return override }
        #if os(Android) || os(iOS)
        return false
        #else
        func softwareName(_ text: String) -> Bool {
            text.lowercased().contains("microsoft basic render")
                || text.lowercased().contains("software renderer")
                || words(text).contains("warp")
        }
        return !GpuAdapterPicker.isSoftwareInfo(adapter, driver: driver)
            && !softwareName(adapter.name) && !softwareName(driver)
            && !isLowFillRateIntelIGpu(adapter) && !isMobileGpu(adapter)
        #endif
    }

    public static func outlineGlidingForAdapter(_ adapter: GpuFallbackCandidate, driver: String = "") -> Bool {
        outlineGlidingForAdapterWith(adapter, driver: driver,
            override: parseOutlineGlideOverride(ProcessInfo.processInfo.environment[outlineGlideEnv]))
    }
}
