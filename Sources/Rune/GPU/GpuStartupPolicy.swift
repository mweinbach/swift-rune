import Foundation

/// Feature names used by Rune when choosing a device and sizing its limits.
/// Native callers still check their backend's feature support before drawing.
public struct GpuRequiredFeatures: OptionSet, Sendable, Hashable {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }

    public static let immediates = Self(rawValue: 1 << 0)
    public static let multiview = Self(rawValue: 1 << 1)
    public static let textureBindingArray = Self(rawValue: 1 << 2)
    public static let bufferBindingArray = Self(rawValue: 1 << 3)
    public static let storageResourceBindingArray = Self(rawValue: 1 << 4)
    public static let accelerationStructureBindingArray = Self(rawValue: 1 << 5)
    public static let timestampQuery = Self(rawValue: 1 << 6)
    public static let polygonModeLine = Self(rawValue: 1 << 7)
    public static let dualSourceBlending = Self(rawValue: 1 << 8)
    public static let experimentalRayQuery = Self(rawValue: 1 << 9)
    public static let experimentalMeshShader = Self(rawValue: 1 << 10)
    public static let experimentalMeshShaderMultiview = Self(rawValue: 1 << 11)
    public static let experimentalRayTracingPipelines = Self(rawValue: 1 << 12)
    public static let experimentalRayHitVertexReturn = Self(rawValue: 1 << 13)
    public static let experimentalMeshShaderPoints = Self(rawValue: 1 << 14)
    public static let experimentalCooperativeMatrix = Self(rawValue: 1 << 15)
    public static let allExperimental: Self = [
        .experimentalRayQuery, .experimentalMeshShader, .experimentalMeshShaderMultiview,
        .experimentalRayTracingPipelines, .experimentalRayHitVertexReturn,
        .experimentalMeshShaderPoints, .experimentalCooperativeMatrix
    ]
}

/// Explicit permission to request experimental features on a new device.
public enum GpuExperimentalFeatures: Sendable {
    case disabled, enabled

    public var isEnabled: Bool { self == .enabled }

    public func filter(_ features: GpuRequiredFeatures) -> GpuRequiredFeatures {
        isEnabled ? features : features.subtracting(.allExperimental)
    }

    public func resolve(adapter: GpuRequiredFeatures, optional: GpuRequiredFeatures)
        -> (required: GpuRequiredFeatures, token: Self) {
        let required = adapter.intersection(filter(optional))
        return (required, required.isDisjoint(with: .allExperimental) ? .disabled : self)
    }
}

/// Resolve the global startup choices before consulting a parked device.
/// Each mutation returns before running the invalidation callback.
final class GpuStartupPolicy: @unchecked Sendable {
    static let shared = GpuStartupPolicy()

    private let lock = NSLock()
    private var experimental: GpuExperimentalFeatures = .disabled
    private var cache = true
    private var backend: GpuBackend = .auto

    var features: GpuExperimentalFeatures { lock.withLock { experimental } }
    var pipelineCache: Bool { lock.withLock { cache } }
    var chosenBackend: GpuBackend { lock.withLock { backend } }

    @discardableResult
    func chooseExperimental(_ features: GpuExperimentalFeatures, invalidate: () -> Void) -> Bool {
        let changed = lock.withLock {
            guard experimental != features else { return false }
            experimental = features
            return true
        }
        if changed { invalidate() }
        return changed
    }

    @discardableResult
    func chooseBackend(_ value: GpuBackend, env: String?, invalidate: () -> Void) -> Bool {
        let changed = lock.withLock {
            let previous = GpuBackendPolicy.resolve(env: env, chosen: backend)
            backend = value
            return GpuBackendPolicy.resolve(env: env, chosen: value) != previous
        }
        if changed { invalidate() }
        return changed
    }

    static func cacheOverride(_ raw: String?) -> Bool? {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "1", "yes", "true", "on": true
        case "0", "no", "false", "off": false
        default: nil
        }
    }

    @discardableResult
    func chooseCache(_ enabled: Bool, env: String?, invalidate: () -> Void) -> Bool {
        let changed = lock.withLock {
            guard enabled != cache else { return false }
            cache = enabled
            return true
        }
        if changed && Self.cacheOverride(env) == nil { invalidate() }
        return changed
    }
}

public extension GpuBackendPolicy {
    static func missingForNative(_ wanted: GpuRequiredFeatures, native: GpuRequiredFeatures,
                                 experimental: GpuExperimentalFeatures = currentGpuExperimentalFeatures())
        -> GpuRequiredFeatures {
        experimental.filter(wanted).subtracting(native)
    }
}

/// A headless launch creates its own offscreen target. Drop an unclaimed
/// native prewarm without invalidating the device held by a parked window.
func discardPrewarm() {
    #if canImport(Metal)
    WarmGpuCoordinator.shared.slot.discard()
    #elseif (os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    OpenGLWarmup.shared.discard()
    #endif
}

func invalidatePrewarmForPolicy() {
    #if canImport(Metal)
    WarmGpuCoordinator.shared.invalidateForPolicyChange()
    #elseif (os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    OpenGLWarmup.shared.discard()
    #endif
}

func chooseGpuBackend(_ backend: GpuBackend) {
    #if canImport(Metal)
    // The Swift host also supports explicit per-window CPU selection.
    // That choice never changes the GPU used by other windows.
    guard backend == .metal || backend == .webGpu || backend == .auto else { return }
    GpuStartupPolicy.shared.chooseBackend(backend, env: ProcessInfo.processInfo.environment["RUNE_GPU_BACKEND"],
                                         invalidate: invalidatePrewarmForPolicy)
    #endif
}

/// Begin warming a compatible backend, after applying the app's choice.
public func prewarmGpuOn(_ backend: GpuBackend) {
    chooseGpuBackend(backend)
    guard GpuBackendPolicy.windowBackend(backend) == GpuBackendPolicy.defaultBackend else { return }
    prewarmGpu()
}

/// Modify limits for future devices. The modifier receives the adapter's
/// capabilities and mutable Rune defaults. Device creation may be concurrent.
public func setGpuLimits(_ modify: @escaping GpuLimits.Modifier) {
    GpuLimits.store.install(modify, invalidate: invalidatePrewarmForPolicy)
}

@discardableResult
public func setGpuExperimentalFeatures(_ features: GpuExperimentalFeatures) -> Bool {
    GpuStartupPolicy.shared.chooseExperimental(features, invalidate: invalidatePrewarmForPolicy)
}

public func currentGpuExperimentalFeatures() -> GpuExperimentalFeatures {
    GpuStartupPolicy.shared.features
}

/// Controls disk persistence of native pipeline programs where the driver
/// supports it. RUNE_PIPELINE_CACHE can override the API for a process.
@discardableResult
public func setPipelineCache(_ enabled: Bool) -> Bool {
    GpuStartupPolicy.shared.chooseCache(enabled, env: ProcessInfo.processInfo.environment["RUNE_PIPELINE_CACHE"]) {
        #if os(Linux) || os(Android)
        invalidatePrewarmForPolicy()
        #endif
    }
}

public func pipelineCacheEnabled() -> Bool { GpuStartupPolicy.shared.pipelineCache }

public extension App {
    func gpuLimits(_ modify: @escaping GpuLimits.Modifier) -> Self {
        setGpuLimits(modify)
        return self
    }

    func gpuExperimentalFeatures(_ features: GpuExperimentalFeatures) -> Self {
        setGpuExperimentalFeatures(features)
        return self
    }

    func pipelineCache(_ enabled: Bool) -> Self {
        setPipelineCache(enabled)
        return self
    }
}
