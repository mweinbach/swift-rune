/// Surface loss and drawable starvation use separate retry policies. Losing
/// the graphics device leaves an outstanding paint until a replacement
/// actually presents, including when there is no ordinary animation work.
public struct SurfaceRetries: Sendable, Equatable {
    public static let tries = GpuFallbackChain.lossLimit
    public static let backoff: Double = 0.1

    private var state: GpuLossState
    private var needsPresent = false

    public init(mode: GpuMode = .hardware) {
        state = .forMode(mode)
    }

    public var mode: GpuMode? { state.mode }

    public func failures(at now: Double) -> UInt8 { state.effectiveLosses(at: now) }

    public func recoveryPaintDue(lost: Bool, waiting: Bool) -> Bool {
        (needsPresent || lost) && !waiting
    }

    public mutating func noteLost() { needsPresent = true }

    public mutating func notePresented() { needsPresent = false }

    public mutating func attempt(now: Double, policy: GpuFallbackPolicy, softwareAvailable: Bool) -> GpuLossEffect {
        noteLost()
        return GpuFallbackChain.stepLoss(state: &state, event: .replace(now: now, policy: policy,
            softwareAvailable: softwareAvailable)).first ?? .giveUp
    }

    public func retry(now: Double, policy: GpuFallbackPolicy, softwareAvailable: Bool) -> Double? {
        state.nextBackoff(now: now, policy: policy, softwareAvailable: softwareAvailable,
                          baseSeconds: Self.backoff)
    }

    public func lossRetry(now: Double, policy: GpuFallbackPolicy, softwareAvailable: Bool) -> Double? {
        retry(now: now, policy: policy, softwareAvailable: softwareAvailable)
    }

    public mutating func noteReplaceFailed(now: Double) {
        _ = GpuFallbackChain.stepLoss(state: &state, event: .replaceFailed(now: now))
    }

    public mutating func noteSoftware() {
        _ = GpuFallbackChain.stepLoss(state: &state, event: .onSoftware)
    }

    public mutating func noteNoSoftware() {
        _ = GpuFallbackChain.stepLoss(state: &state, event: .noSoftwareAdapter)
    }
}
