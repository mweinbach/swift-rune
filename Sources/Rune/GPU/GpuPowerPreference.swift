import Foundation
#if os(Linux) && canImport(CRuneLinux)
import CRuneLinux
#elseif os(Windows) && canImport(CRuneWin32)
import CRuneWin32
#endif

/// The order for future GPU requests when the environment does not choose
/// an adapter. A preference is a hint and does not pin the fallback policy.
public enum GpuPowerPreference: UInt8, Sendable, Codable, CaseIterable {
    case none = 0
    case lowPower = 1
    case highPerformance = 2

    public var webValue: String? {
        switch self {
        case .none: nil
        case .lowPower: "low-power"
        case .highPerformance: "high-performance"
        }
    }

    static func environment(_ value: String?) -> Self? {
        switch value?.lowercased() {
        case "low": .lowPower
        case "high": .highPerformance
        case "none": Self.none
        default: nil
        }
    }
}

public typealias PowerPreference = GpuPowerPreference

/// Explicit state for testing selection independently of process startup.
public final class GpuPowerPreferenceStore: @unchecked Sendable {
    private let lock = NSLock()
    private var selection: GpuPowerPreference = .none
    private let publish: @Sendable (UInt32) -> Void

    public init() { publish = { _ in } }

    fileprivate init(publish: @escaping @Sendable (UInt32) -> Void) { self.publish = publish }

    @discardableResult
    public func choose(_ preference: GpuPowerPreference) -> Bool {
        lock.withLock {
            guard selection != preference else { return false }
            selection = preference
            publish(UInt32(preference.rawValue))
            return true
        }
    }

    public var current: GpuPowerPreference { lock.withLock { selection } }

    public var preferred: GpuPowerPreference? {
        let preference = current
        return preference == .none ? nil : preference
    }

    public func clear() { choose(.none) }
}

public enum GpuPower {
    static let store = GpuPowerPreferenceStore { value in
        #if (os(Linux) && canImport(CRuneLinux)) || (os(Windows) && canImport(CRuneWin32))
        rune_gpu_set_power_preference(value)
        #endif
    }

    public static func current() -> GpuPowerPreference { store.current }
    public static func preferred() -> GpuPowerPreference? { store.preferred }

    static func update(_ preference: GpuPowerPreference, store: GpuPowerPreferenceStore,
                       invalidate: () -> Void) -> Bool {
        guard store.choose(preference) else { return false }
        invalidate()
        return true
    }
}

public extension GpuFallbackChain {
    static func backendRank(_ backend: GpuBackend) -> UInt8 {
        switch backend {
        case .vulkan, .metal, .dx12, .webGpu: 0
        case .gl: 1
        case .software: 2
        case .auto: 0
        }
    }
}

extension GpuAdapterCandidate {
    var backendRank: UInt8 { GpuFallbackChain.backendRank(named: backend) }

    func powerRank(_ preference: GpuPowerPreference) -> UInt8 {
        guard preference != .none else { return 0 }
        if isSoftware { return 4 }
        switch deviceType.lowercased() {
        case "virtualgpu", "virtual": return 2
        case "other": return 3
        case "cpu": return 4
        default: return isLowPower == (preference == .lowPower) ? 0 : 1
        }
    }
}

public extension GpuAdapterPicker {
    static func explicitPower(environment: GpuPowerPreference?, app: GpuPowerPreference?)
        -> (preference: GpuPowerPreference, reason: GpuPickReason)? {
        if let environment { return (environment, .envPower) }
        if let app, app != .none { return (app, .appPower(app)) }
        return nil
    }

    static func bestAdapter(in candidates: [GpuAdapterCandidate], presented: Bool,
                            power: GpuPowerPreference) -> Int? {
        func key(_ index: Int) -> (Int, UInt8, UInt8, Int) {
            let info = candidates[index]
            return (info.isSoftware ? 1 : 0, info.backendRank, info.powerRank(power), index)
        }
        return candidates.indices.lazy.filter {
            !presented || (candidates[$0].supportsSurface && !candidates[$0].isHeadless)
        }.min { key($0) < key($1) }
    }

    static func isHardwareDXGIAdapter(vendor: UInt32, device: UInt32, software: Bool) -> Bool {
        !software && (vendor != 0x1414 || device != 0x008c)
    }
}
