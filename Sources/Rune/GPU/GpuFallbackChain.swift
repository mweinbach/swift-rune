import Foundation

// MARK: - GPU Adapter Fallback Chain & Repeated Device-Loss State Machine (`crates/rune-gpu/src/fallback.rs`)

/// Portable GPU device classification matching `wgpu::DeviceType`.
public enum GpuDeviceType: String, Sendable, Equatable, Hashable, Codable {
    case integratedGpu
    case discreteGpu
    case virtualGpu
    case other
    case cpu
}

/// Whether the fallback chain may replace the first adapter with another (`fallback::Policy`).
public enum GpuFallbackPolicy: String, Sendable, Equatable, Hashable, Codable {
    /// Rune chose the adapter automatically: persistent adapter/surface failures move on.
    case automatic
    /// The user (`WGPU_ADAPTER_NAME`) or app explicitly named this adapter: never replace it.
    case pinned
}

/// Why an adapter attempt failed (`fallback::Failure`).
public enum GpuFallbackFailure: String, Sendable, Equatable, Hashable, Codable {
    case deviceCreate
    case surfaceUnsupported
    case surfaceRefused
    case shaderRejected
    case outOfMemory
    case deviceLost
    case repeatedDeviceLost
    case surfaceCreate
}

/// Pure choice returned by `GpuFallbackChain.decide` (`fallback::Decision`).
public enum GpuFallbackDecision: String, Sendable, Equatable, Hashable, Codable {
    case moveOn
    case stop
}

/// Plain-data description of an enumerated adapter for pure deduplication and fallback ordering
/// (`fallback::Candidate`).
public struct GpuFallbackCandidate: Sendable, Equatable, Hashable {
    public var index: Int
    public var name: String
    public var backend: String
    public var deviceType: GpuDeviceType
    public var vendor: UInt32
    public var device: UInt32
    public var pci: String
    public var surfaceSupported: Bool
    public var translucent: Bool

    public init(
        index: Int,
        name: String,
        backend: String = "Metal",
        deviceType: GpuDeviceType = .integratedGpu,
        vendor: UInt32 = 0,
        device: UInt32 = 0,
        pci: String = "",
        surfaceSupported: Bool = true,
        translucent: Bool = true
    ) {
        self.index = index
        self.name = name
        self.backend = backend
        self.deviceType = deviceType
        self.vendor = vendor
        self.device = device
        self.pci = pci
        self.surfaceSupported = surfaceSupported
        self.translucent = translucent
    }

    /// A GL driver can expose a rasterizer as an "other" device.
    public var isSoftware: Bool {
        GpuFallbackChain.isSoftwareAdapter(backend: backend, deviceType: deviceType, name: name)
    }

    /// Whether two candidates refer to the same adapter.
    public func sameAdapter(as other: GpuFallbackCandidate) -> Bool {
        backend == other.backend
            && vendor == other.vendor
            && device == other.device
            && deviceType == other.deviceType
            && name.utf8.elementsEqual(other.name.utf8)
            && (pci.isEmpty && other.pci.isEmpty || GpuFallbackChain.samePci(pci, other.pci))
    }
}

/// Explicit state of one adapter-selection and surface-configuration attempt (`fallback::State`).
public enum GpuFallbackState: Sendable, Equatable {
    case first(policy: GpuFallbackPolicy)
    case needFallbacks(firstError: String)
    case trying(current: Int, remaining: [Int], firstError: String)
    case done
    case exhausted(error: String)

    public var firstError: String? {
        switch self {
        case let .needFallbacks(firstError), let .trying(_, _, firstError):
            return firstError
        case .first, .done, .exhausted:
            return nil
        }
    }
}

/// Inputs to `GpuFallbackChain.step` (`fallback::Event`).
public enum GpuFallbackEvent: Sendable, Equatable {
    case succeeded
    case failed(kind: GpuFallbackFailure, error: String)
    case candidates([Int])
}

/// Actions the caller carries out for a transition of `GpuFallbackChain.step` (`fallback::Effect`).
public enum GpuFallbackEffect: Sendable, Equatable {
    case enumerateFallbacks
    case tryCandidate(Int)
    case finishOk(fellBack: Bool)
    case finishErr(String)
}

/// Which tier of the adapter fallback stack the window is currently drawing on (`fallback::GpuMode`).
public enum GpuMode: String, Sendable, Equatable, Hashable, Codable {
    case hardware
    case software
}

/// Explicit state machine for repeated device-loss accounting across `GpuMode`s (`fallback::LossState`).
public enum GpuLossState: Sendable, Equatable {
    case clean(mode: GpuMode)
    case counting(mode: GpuMode, losses: UInt8, lastLoss: Double)
    case givenUp

    public static let `default`: GpuLossState = .clean(mode: .hardware)

    public static func forMode(_ mode: GpuMode) -> GpuLossState {
        .clean(mode: mode)
    }

    /// Current GPU mode, or `nil` once given up.
    public var mode: GpuMode? {
        switch self {
        case let .clean(mode), let .counting(mode, _, _):
            return mode
        case .givenUp:
            return nil
        }
    }

    /// Effective recorded losses in the active mode at `now` (monotonic seconds) after forgiving
    /// one loss per `GpuFallbackChain.forgiveLossSeconds` (5 minutes) elapsed since `lastLoss`.
    public func effectiveLosses(at now: Double) -> UInt8 {
        switch self {
        case .clean:
            return 0
        case let .counting(_, losses, lastLoss):
            let elapsed = max(0.0, now - lastLoss)
            let intervals = elapsed / GpuFallbackChain.forgiveLossSeconds
            let forgiven = UInt8(min(intervals, Double(losses)))
            return losses &- forgiven
        case .givenUp:
            return GpuFallbackChain.lossLimit
        }
    }

    /// Next retry deadline from `now` (increasing with consecutive losses in the current mode),
    /// or `nil` if the next loss at `now` would exhaust the fallback stack and give up.
    public func nextBackoff(
        now: Double,
        policy: GpuFallbackPolicy,
        softwareAvailable: Bool,
        baseSeconds: Double
    ) -> Double? {
        switch self {
        case .givenUp:
            return nil
        case .clean:
            return now + baseSeconds
        case let .counting(mode, _, _):
            let remaining = effectiveLosses(at: now)
            let canFallback = mode == .hardware
                && softwareAvailable
                && GpuFallbackChain.decide(policy: policy, failure: .repeatedDeviceLost) == .moveOn
            if remaining.addingReportingOverflow(1).partialValue >= GpuFallbackChain.lossLimit
                || remaining == UInt8.max
            {
                if !canFallback {
                    return nil
                }
            }
            let mult = Double(max(remaining, 1))
            return now + baseSeconds * mult
        }
    }
}

/// Inputs to `GpuFallbackChain.stepLoss` (`fallback::LossEvent`).
public enum GpuLossEvent: Sendable, Equatable {
    case replace(now: Double, policy: GpuFallbackPolicy, softwareAvailable: Bool)
    case replaceFailed(now: Double)
    case onSoftware
    case noSoftwareAdapter
}

/// Actions the caller carries out for a transition of `GpuFallbackChain.stepLoss` (`fallback::LossEffect`).
public enum GpuLossEffect: Sendable, Equatable {
    case replace(mode: GpuMode, switchedToSoftware: Bool)
    case giveUp
}

/// Pure GPU adapter fallback chain and repeated-loss state machine (`crates/rune-gpu/src/fallback.rs`).
public enum GpuFallbackChain {
    /// Losses in one GPU mode before falling back to the next mode (or giving up).
    public static let lossLimit: UInt8 = 3

    /// Forgive one recorded loss per 5 minutes elapsed since the previous loss in the same mode.
    public static let forgiveLossSeconds: Double = 5.0 * 60.0

    /// Whether this target platform can have a software adapter fallback (WARP on Windows,
    /// llvmpipe/lavapipe on Linux; Metal on macOS exposes no software adapter).
    public static var softwareFallbackAvailable: Bool {
        #if os(macOS) || os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
        return false
        #else
        return true
        #endif
    }

    /// Pure choice function: whether `failure` under `policy` should move on to the next adapter.
    public static func decide(policy: GpuFallbackPolicy, failure: GpuFallbackFailure) -> GpuFallbackDecision {
        switch policy {
        case .pinned:
            return .stop
        case .automatic:
            switch failure {
            case .deviceCreate, .surfaceUnsupported, .surfaceRefused, .shaderRejected, .repeatedDeviceLost:
                return .moveOn
            case .outOfMemory, .deviceLost, .surfaceCreate:
                return .stop
            }
        }
    }

    /// `PowerPreference::LowPower`'s order; a software adapter (`cpu`) is last.
    public static func powerRank(_ device: GpuDeviceType) -> UInt8 {
        switch device {
        case .integratedGpu: return 0
        case .discreteGpu: return 1
        case .virtualGpu: return 2
        case .other: return 3
        case .cpu: return 4
        }
    }

    static func backendRank(named backend: String) -> UInt8 {
        switch backend.lowercased() {
        case "gl", "gles", "opengl", "opengles", "opengl es", "webgl2", "webgl 2": 1
        case "noop", "software": 2
        default: 0
        }
    }

    /// Some GL implementations omit the CPU device type. Driver names
    /// are meaningful here only on GL, never on a native Vulkan device.
    public static func isSoftwareAdapter(backend: String, deviceType: GpuDeviceType, name: String) -> Bool {
        if deviceType == .cpu { return true }
        guard backendRank(named: backend) == 1 else { return false }
        func scan(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
            for token in softwareGLNames where token.count <= bytes.count {
                for start in 0...(bytes.count - token.count) where lowerASCII(bytes[start]) == token[0] {
                    if bytes[start..<(start + token.count)].elementsEqual(token, by: { lowerASCII($0) == $1 }) {
                        return true
                    }
                }
            }
            return false
        }
        return name.utf8.withContiguousStorageIfAvailable(scan) ?? Array(name.utf8).withUnsafeBufferPointer(scan)
    }

    private static func lowerASCII(_ byte: UInt8) -> UInt8 {
        (65...90).contains(byte) ? byte + 32 : byte
    }

    private static let softwareGLNames: [[UInt8]] = [
        "llvmpipe", "lavapipe", "softpipe", "swrast", "swiftshader", "mesa offscreen", "software rasterizer",
    ].map { Array($0.utf8) }

    /// Case-insensitive non-empty PCI bus-ID comparison shared across adapter selection & fallback (`same_pci`, `#29ffe62bb`).
    public static func samePci(_ a: String, _ b: String) -> Bool {
        !a.isEmpty && a.utf8.elementsEqual(b.utf8, by: { lowerASCII($0) == lowerASCII($1) })
    }

    /// Orders fallback `candidates` to try after `tried` failed, returning their `candidate.index`
    /// values in attempt order (first element tried first).
    public static func orderFallbacks(
        tried: [GpuFallbackCandidate],
        candidates: [GpuFallbackCandidate],
        displays: [(vendor: UInt32, device: UInt32)] = [],
        compositorPci: String? = nil,
        wantTranslucent: Bool = false
    ) -> [Int] {
        // Compute the name classification and display rank once per adapter.
        var ranked: [(Int, Int, Int, Int, UInt16, Int)] = []
        ranked.reserveCapacity(candidates.count)
        for candidate in candidates where candidate.surfaceSupported
            && !tried.contains(where: { $0.sameAdapter(as: candidate) }) {
            ranked.append(sortKey(candidate, displays: displays, compositorPci: compositorPci,
                                  wantTranslucent: wantTranslucent))
        }
        ranked.sort { $0 < $1 }
        return ranked.map { $0.5 }
    }

    private static func sortKey(
        _ candidate: GpuFallbackCandidate,
        displays: [(vendor: UInt32, device: UInt32)],
        compositorPci: String?,
        wantTranslucent: Bool
    ) -> (Int, Int, Int, Int, UInt16, Int) {
        let isCpu = candidate.isSoftware ? 1 : 0
        let notCompositor: Int
        if let pci = compositorPci {
            notCompositor = samePci(pci, candidate.pci) ? 0 : 1
        } else {
            notCompositor = 0
        }
        let displayRank: Int
        if isCpu != 0 {
            displayRank = Int.max
        } else {
            displayRank = displays.firstIndex { $0.vendor == candidate.vendor && $0.device == candidate.device } ?? Int.max
        }
        let lacksTranslucent = (wantTranslucent && !candidate.translucent) ? 1 : 0
        let deviceRank = (UInt16(backendRank(named: candidate.backend)) << 8) | UInt16(powerRank(candidate.deviceType))
        return (isCpu, notCompositor, displayRank, lacksTranslucent, deviceRank, candidate.index)
    }

    /// Advances the adapter fallback state machine by one `event`.
    public static func step(state: inout GpuFallbackState, event: GpuFallbackEvent) -> [GpuFallbackEffect] {
        let current = state
        switch (current, event) {
        case (.first, .succeeded):
            state = .done
            return [.finishOk(fellBack: false)]
        case let (.first(policy), .failed(kind, error)):
            switch decide(policy: policy, failure: kind) {
            case .moveOn:
                state = .needFallbacks(firstError: error)
                return [.enumerateFallbacks]
            case .stop:
                state = .exhausted(error: error)
                return [.finishErr(error)]
            }
        case let (.needFallbacks(firstError), .candidates(candidates)):
            var stack = Array(candidates.reversed())
            if let next = stack.popLast() {
                state = .trying(current: next, remaining: stack, firstError: firstError)
                return [.tryCandidate(next)]
            } else {
                state = .exhausted(error: firstError)
                return [.finishErr(firstError)]
            }
        case (.trying, .succeeded):
            state = .done
            return [.finishOk(fellBack: true)]
        case let (.trying(_, remaining, firstError), .failed(kind, error)):
            switch decide(policy: .automatic, failure: kind) {
            case .moveOn:
                var nextStack = remaining
                if let next = nextStack.popLast() {
                    state = .trying(current: next, remaining: nextStack, firstError: firstError)
                    return [.tryCandidate(next)]
                } else {
                    state = .exhausted(error: firstError)
                    return [.finishErr(firstError)]
                }
            case .stop:
                state = .exhausted(error: error)
                return [.finishErr(error)]
            }
        default:
            return []
        }
    }

    /// Advances the repeated-device-loss state machine by one `event`.
    public static func stepLoss(state: inout GpuLossState, event: GpuLossEvent) -> [GpuLossEffect] {
        switch (state, event) {
        case (.givenUp, .replace):
            return [.giveUp]
        case let (.clean(mode), .replace(now, policy, softwareAvailable)),
             let (.counting(mode, _, _), .replace(now, policy, softwareAvailable)):
            let prev = state.effectiveLosses(at: now)
            let count = prev == UInt8.max ? UInt8.max : prev &+ 1
            if count < lossLimit {
                state = .counting(mode: mode, losses: count, lastLoss: now)
                return [.replace(mode: mode, switchedToSoftware: false)]
            } else if mode == .hardware
                && softwareAvailable
                && decide(policy: policy, failure: .repeatedDeviceLost) == .moveOn
            {
                state = .clean(mode: .software)
                return [.replace(mode: .software, switchedToSoftware: true)]
            } else {
                state = .givenUp
                return [.giveUp]
            }
        case let (.clean(.software), .replaceFailed(now)):
            state = .counting(mode: .software, losses: 1, lastLoss: now)
            return []
        case (.clean(.hardware), .onSoftware), (.counting(.hardware, _, _), .onSoftware):
            state = .clean(mode: .software)
            return []
        case (_, .noSoftwareAdapter):
            state = .givenUp
            return []
        default:
            return []
        }
    }
}
