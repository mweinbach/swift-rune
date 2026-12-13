import Foundation

/// Adapter state observed by a desktop CPU host before it submits a frame.
enum CpuGpuState: Sendable {
    case waiting, building, softwareDeferred, handingOver, failed
}

enum NeedsGpuPaint: Sendable {
    case waitForGpu, keepPreviousFrame, paintDegraded, unavailable
}

enum NeedsGpuEscalation: Sendable {
    case stayOnCpu, probeHardwareOnly, escalateAllowSoftware, gpuUnavailable
}

struct NeedsGpuPolicy: Equatable, Sendable {
    let paint: NeedsGpuPaint
    let escalation: NeedsGpuEscalation
}

/// A window can report a blocked handover, then later discover that no
/// GPU is usable. Keep a separate diagnostic for that terminal result.
struct NeedsGpuLogGate {
    private(set) var fallbackLogged = false
    private(set) var unavailableLogged = false

    mutating func take(_ escalation: NeedsGpuEscalation) -> Bool {
        if escalation == .gpuUnavailable {
            guard !unavailableLogged else { return false }
            unavailableLogged = true
        } else {
            guard !fallbackLogged else { return false }
            fallbackLogged = true
        }
        return true
    }
}

extension CpuFirst {
    /// Decide independently what can be shown now and which adapter to
    /// request. An inexpensive visual approximation can keep a window live
    /// while a hardware adapter starts, without forcing a software GPU.
    func needsGpuPolicy(policy: GpuFallbackPolicy, gpuState: CpuGpuState,
                        firstFrameReady: Bool, reason: NeedsGpu) -> NeedsGpuPolicy {
        let cosmetic = reason.isCosmeticModifier
        let hold: NeedsGpuPaint = firstFrameReady ? .keepPreviousFrame : .waitForGpu
        let pending: NeedsGpuPaint = firstFrameReady && reason.isDegradable ? .paintDegraded : hold
        switch gpuState {
        case .failed:
            // No CPU stand-in exists for an external surface. Never replace
            // the last visible frame with a permanently blank rectangle.
            let canPaint = reason.isDegradable && reason != .nativeSurfaces
            return NeedsGpuPolicy(paint: canPaint ? .paintDegraded :
                                    (firstFrameReady ? .keepPreviousFrame : .unavailable),
                                  escalation: cosmetic ? .stayOnCpu : .gpuUnavailable)
        case .handingOver:
            return NeedsGpuPolicy(paint: hold, escalation: .stayOnCpu)
        case .softwareDeferred:
            if cosmetic { return NeedsGpuPolicy(paint: .paintDegraded, escalation: .stayOnCpu) }
            return NeedsGpuPolicy(paint: pending, escalation: .escalateAllowSoftware)
        case .waiting, .building:
            if cosmetic && self == .only {
                return NeedsGpuPolicy(paint: .paintDegraded, escalation: .stayOnCpu)
            }
            let probe = cosmetic && (self == .auto || self == .gpu) && policy == .automatic
            return NeedsGpuPolicy(paint: pending, escalation: probe ? .probeHardwareOnly : .escalateAllowSoftware)
        }
    }
}

extension CpuFirst {
    static func parseEnv(_ value: String) -> CpuFirst? {
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "0", "off": .off
        case "only": .only
        case "auto": .auto
        case "gpu", "prefer-gpu": .gpu
        default: nil
        }
    }

    func resolve(_ environmentValue: String?) -> CpuFirst {
        environmentValue.flatMap(Self.parseEnv) ?? self
    }

    func effective() -> CpuFirst {
        resolve(ProcessInfo.processInfo.environment["RUNE_CPU_FIRST"])
    }

    func opensOnCPU(transparent: Bool, hasGPU: Bool, livePoolGPU: Bool) -> Bool {
        guard !transparent, !hasGPU else { return false }
        switch self {
        case .auto, .gpu: return !livePoolGPU
        case .only: return true
        case .off: return false
        }
    }

    func opensOnCPU(policy: GpuFallbackPolicy, transparent: Bool,
                    hasGPU: Bool, poolGPU: GpuDeviceType?) -> Bool {
        let deferSoftware = (self == .auto || self == .gpu) && policy == .automatic && poolGPU == .cpu
        return opensOnCPU(transparent: transparent, hasGPU: hasGPU, livePoolGPU: poolGPU != nil && !deferSoftware)
    }

    func gpuOwed(readyAndDue: Bool) -> Bool { readyAndDue && self != .only }

    func transparentGPUFallback(visible: Bool, transparent: Bool, policy: GpuFallbackPolicy,
                                failure: GpuFallbackFailure) -> Bool {
        guard visible && transparent && self != .off && policy != .pinned else { return false }
        switch failure {
        case .deviceCreate, .surfaceCreate, .surfaceUnsupported: return true
        default: return false
        }
    }

    static func linuxDegradedWhenGPUFailed(_ failed: Bool, _ reason: NeedsGpu) -> Bool {
        failed && reason.isDegradable && reason != .nativeSurfaces
    }

    func macOSOpensOnCPU(policy: GpuFallbackPolicy, hasGPU: Bool, hasMetalDevice: @autoclosure () -> Bool) -> Bool {
        guard !hasGPU else { return false }
        switch self {
        case .auto, .gpu: return policy == .automatic && !hasMetalDevice()
        case .only: return true
        case .off: return false
        }
    }

    func mobileAutoPrewarm(hasGPU: Bool) -> Bool { !hasGPU && self != .only }

    static var painterThreads: Int {
        min(6, max(1, ProcessInfo.processInfo.activeProcessorCount))
    }
}

extension AppWindowSpec {
    /// Overrides the app's startup mode for this particular window.
    public func cpuFirst(_ mode: CpuFirst) -> Self {
        var copy = self
        copy.cpuFirst = mode
        return copy
    }
}
