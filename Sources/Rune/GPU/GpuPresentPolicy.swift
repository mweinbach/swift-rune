import Foundation

public extension Dx12SwapchainKind {
    static func environmentOverride(_ value: String?) -> Self? {
        switch value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "hwnd": .dxgiFromHwnd
        case "visual": .dxgiFromVisual
        default: nil
        }
    }
}

/// Adapter-specific safeguards for legacy Windows drivers. Modern hardware
/// and non-DXGI backends keep their normal damage policy.
public struct GpuPresentPolicy: Sendable, Equatable {
    public static let intelVendorID: UInt32 = 0x8086
    public static let minIntelDx12PartialPresentMajor: UInt16 = 21
    public let isDx12Warp: Bool
    public let isLegacyIntelDx12: Bool

    public init(backend: GpuBackend, deviceType: GpuDeviceType, vendor: UInt32, device: UInt32, driver: String) {
        isDx12Warp = backend == .dx12 && (deviceType == .cpu || (vendor == 0x1414 && device == 0x008c))
        isLegacyIntelDx12 = backend == .dx12 && vendor == Self.intelVendorID
            && (Self.isIntelHaswellDeviceID(device) || Self.isLegacyIntelDx12Driver(driver))
    }

    public static func parseDx12DriverVersion(_ driver: String) -> SIMD4<UInt16>? {
        let fields = driver.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ".", omittingEmptySubsequences: false)
        guard fields.count == 4 else { return nil }
        var version = SIMD4<UInt16>.zero
        for (index, field) in fields.enumerated() {
            guard !field.isEmpty, field.utf8.allSatisfy({ (48...57).contains($0) }),
                  let value = UInt16(field) else { return nil }
            version[index] = value
        }
        return version
    }

    public static func isLegacyIntelDx12Driver(_ driver: String) -> Bool {
        guard let major = parseDx12DriverVersion(driver)?.x else { return false }
        return major > 0 && major < minIntelDx12PartialPresentMajor
    }

    public static func isIntelHaswellDeviceID(_ device: UInt32) -> Bool {
        switch device >> 8 {
        case 0x04, 0x0a, 0x0c, 0x0d: break
        default: return false
        }
        guard device & 0xf0 <= 0x20 else { return false }
        switch device & 0xf {
        case 2, 6, 0xa, 0xb, 0xe: return true
        default: return false
        }
    }

    public var wholeFramesReason: String? {
        if isDx12Warp { return "dx12 warp" }
        if isLegacyIntelDx12 { return "legacy intel dx12" }
        return nil
    }

    public var forcesWholeFrames: Bool { isDx12Warp || isLegacyIntelDx12 }

    public static func warpHandoverPrefersHwnd(override: Dx12SwapchainKind?) -> Bool {
        override != .dxgiFromVisual
    }

    public func dx12HandoverSwapchainKind(override: Dx12SwapchainKind?) -> Dx12SwapchainKind {
        override ?? (isDx12Warp ? .dxgiFromHwnd : .dxgiFromVisual)
    }
}
