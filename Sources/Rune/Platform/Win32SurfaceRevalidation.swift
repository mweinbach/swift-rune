/// Console and remote attachments can replace a DWM composition device
/// without changing the window size or reporting a GL context loss.
enum Win32SessionChange: Equatable {
    case attached, detached, locked, unlocked

    init?(_ wparam: UInt32) {
        switch wparam {
        case 1, 3: self = .attached
        case 2, 4: self = .detached
        case 7: self = .locked
        case 8: self = .unlocked
        default: return nil
        }
    }

    var revalidates: Bool { self == .attached || self == .unlocked }
}

struct Win32SurfaceRevalidation {
    enum Action { case ignore, suspendUntilNonZero, keepHealthy, invalidateAndRedraw }

    private(set) var pending = false
    private(set) var suspended = false
    mutating func sessionChanged(_ wparam: UInt32) {
        if Win32SessionChange(wparam)?.revalidates == true { pending = true }
    }
    mutating func displayChanged() { pending = true }
    mutating func resized(width: Int32, height: Int32) {
        if suspended && width > 0 && height > 0 { pending = true }
    }
    mutating func reset() { self = .init() }

    static func decideSessionRevalidate(
        finished: Bool, hasWindow: Bool, cpuDraws: Bool, terminalLatched: Bool, minimized: Bool,
        size: (UInt32, UInt32), gpuLost: Bool, handoverValid: Bool, surfaceOK: Bool
    ) -> Action {
        if finished || !hasWindow || cpuDraws || terminalLatched { return .ignore }
        if minimized || size.0 == 0 || size.1 == 0 { return .suspendUntilNonZero }
        if !gpuLost && handoverValid && surfaceOK { return .keepHealthy }
        return .invalidateAndRedraw
    }

    mutating func take(finished: Bool, hasWindow: Bool, cpuDraws: Bool, terminalLatched: Bool,
                       minimized: Bool, size: (UInt32, UInt32), gpuLost: Bool, handoverValid: Bool,
                       surfaceOK: Bool) -> Action {
        guard pending else { return .ignore }
        pending = false
        let action = Self.decideSessionRevalidate(
            finished: finished, hasWindow: hasWindow, cpuDraws: cpuDraws, terminalLatched: terminalLatched,
            minimized: minimized, size: size, gpuLost: gpuLost, handoverValid: handoverValid, surfaceOK: surfaceOK)
        suspended = action == .suspendUntilNonZero
        return action
    }
}

/// A valid visual can host a replacement swap chain. A lost composition
/// device or a different HWND target slot always requires a new visual.
enum Win32ReattachTarget: Equatable {
    struct Existing: Equatable {
        let generation: UInt64
        let topmost: Bool
        let valid: Bool
    }
    case reuseHandover
    case reconstructHandover(dropExisting: Bool, topmost: Bool)
    case warpHwndFallback(dropExisting: Bool)
    case plainHwnd(dropExisting: Bool)

    static func shouldFallbackToWarpHwnd(transparent: Bool, policy: GpuFallbackPolicy,
                                          override: Dx12SwapchainKind?, hasHandover: Bool,
                                          isWarp: Bool) -> Bool {
        !transparent && hasHandover && policy == .automatic && isWarp &&
            GpuPresentPolicy.warpHandoverPrefersHwnd(override: override)
    }

    static func plan(mode: GpuMode, transparent: Bool, policy: GpuFallbackPolicy,
                     override: Dx12SwapchainKind?, kind: Dx12SwapchainKind,
                     existing: Existing?, lostTopmost: Bool?, desiredTopmost: Bool?) -> Self {
        let drop = existing != nil
        if shouldFallbackToWarpHwnd(transparent: transparent, policy: policy, override: override,
                                    hasHandover: true, isWarp: mode == .software) {
            return .warpHwndFallback(dropExisting: drop)
        }
        guard kind == .dxgiFromVisual, let slot = desiredTopmost ?? existing?.topmost ?? lostTopmost
        else { return .plainHwnd(dropExisting: drop) }
        if let existing, existing.valid && existing.generation != 0 && existing.topmost == slot {
            return .reuseHandover
        }
        return .reconstructHandover(dropExisting: drop, topmost: slot)
    }
}

/// Terminal loss forbids replacing a lost renderer, but a healthy renderer
/// can retry the presentation surface. Charge each recreation exactly once.
struct Win32RebindRecovery {
    enum Failure: Equatable { case retryAt(Double), retryNow, latchTerminal }
    private(set) var retries: SurfaceRetries
    private(set) var deadline: Double?
    private(set) var pending = false

    init(mode: GpuMode = .hardware) { retries = SurfaceRetries(mode: mode) }

    mutating func invalidate() {
        pending = true
        retries.noteLost()
    }

    mutating func retry(at now: Double, policy: GpuLossPolicy, fallback: GpuFallbackPolicy,
                        softwareAvailable: Bool) -> GpuLossEffect? {
        guard pending, now >= (deadline ?? now) else { return nil }
        pending = false
        deadline = nil
        return retries.attempt(now: now, policy: policy == .terminal ? .pinned : fallback,
                               softwareAvailable: policy == .recover && softwareAvailable)
    }

    mutating func commitFailed(at now: Double, policy: GpuLossPolicy, fallback: GpuFallbackPolicy,
                               softwareAvailable: Bool) -> Failure {
        invalidate()
        deadline = retries.lossRetry(now: now, policy: policy == .terminal ? .pinned : fallback,
                                     softwareAvailable: policy == .recover && softwareAvailable)
        if let deadline { return .retryAt(deadline) }
        if policy == .terminal {
            _ = retry(at: now, policy: policy, fallback: fallback, softwareAvailable: softwareAvailable)
            return .latchTerminal
        }
        return .retryNow
    }

    mutating func presented() {
        deadline = nil
        pending = false
        retries.notePresented()
    }
}
