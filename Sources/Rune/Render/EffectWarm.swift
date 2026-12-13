import Foundation

// MARK: - PrewarmEffects Extensions (`crates/rune/src/render/effect_warm/set.rs`)

public extension PrewarmEffects {
    /// Isolated layers (group opacity, masks, and `Rgba16Float` layer targets).
    static let isolation: PrewarmEffects = .layers
    /// `Blend::PlusLighter` layers (`El.plusLighter`).
    /// Note: Wave 1A allocated bits 0..3 as `.blur`, `.backdrop`, `.layers`, `.video`;
    /// bit 4 represents `.plusLighter` cleanly without mutating frozen `Wave1BStubs.swift`.
    static let plusLighter = PrewarmEffects(rawValue: 1 << 4)
    /// Gaussian layer blur (`El.blur`).
    static let layerBlur: PrewarmEffects = .blur
    /// Backdrop blur (`El.backdropBlur`).
    static let backdropBlur: PrewarmEffects = .backdrop
    /// Full upstream effect set including `.plusLighter`.
    static let allEffects: PrewarmEffects = [.isolation, .plusLighter, .layerBlur, .backdropBlur]

    init(_ all: Bool) {
        self = all ? .allEffects : .none
    }

    func with(_ other: PrewarmEffects) -> PrewarmEffects {
        union(other)
    }

    func without(_ other: PrewarmEffects) -> PrewarmEffects {
        subtracting(other)
    }
}

// MARK: - Effect Warm Pacing (`crates/rune/src/render/effect_warm/pace.rs`)

/// Pacing and frame-vs-worker coordination for background effect pipeline compilation.
public enum EffectWarmPace {
    /// No frame prepared for this long: the window rests, and the worker may compile (300 ms).
    public static let quietSeconds: Double = 0.300
    /// A window that never rests (streaming reply / spinner) is warmed after this long anyway (1 s).
    public static let limitSeconds: Double = 1.0

    /// Shared coordination state between one effect-warm worker and the renderer's frames so no
    /// pipeline is ever compiled twice.
    public final class Link: @unchecked Sendable {
        private let lock = NSLock()
        private var framesCount: UInt64 = 0
        private var started: PrewarmEffects = .none
        private var claimed: PrewarmEffects = .none

        public init() {}

        /// Records that a frame was prepared.
        public func noteFrame() {
            lock.withLock { framesCount &+= 1 }
        }

        public var frameCount: UInt64 {
            lock.withLock { framesCount }
        }

        /// The worker is about to build `effect`: returns `false` if a frame claimed it first.
        public func workerStart(_ effect: PrewarmEffects) -> Bool {
            lock.withLock {
                if claimed.contains(effect) { return false }
                started.formUnion(effect)
                return true
            }
        }

        /// A frame needs `effect` now. Returns `true` when the worker has already begun it (the
        /// frame waits for the rest of that build); `false` when the frame builds it itself and
        /// the worker will skip it.
        public func frameBegunOrClaim(_ effect: PrewarmEffects) -> Bool {
            lock.withLock {
                if started.contains(effect) { return true }
                claimed.formUnion(effect)
                return false
            }
        }
    }

    /// How long the worker still waits before compiling: `nil` once the window has prepared no
    /// frame for `quietSeconds`, or once `limitSeconds` has elapsed since the worker started.
    public static func restLeft(
        stillSeconds: Double,
        waitedSeconds: Double,
        quietSeconds: Double = EffectWarmPace.quietSeconds,
        limitSeconds: Double = EffectWarmPace.limitSeconds
    ) -> Double? {
        if stillSeconds >= quietSeconds || waitedSeconds >= limitSeconds {
            return nil
        }
        return min(quietSeconds - stillSeconds, limitSeconds - waitedSeconds)
    }
}

// MARK: - EffectWarm State Machine (`crates/rune/src/render/effect_warm.rs`)

/// Explicit lifecycle state of post-first-frame effect pipeline warming.
public enum EffectWarmState<W: Equatable, H: Equatable>: Equatable {
    case idle
    case warming(token: H)
    case ready(W)
    case consumed
}

/// Inputs to `EffectWarmMachine.step`.
public enum EffectWarmEvent<W: Equatable, H: Equatable>: Equatable {
    case firstFrameFinished(hasWork: Bool)
    case workerSpawned(token: H)
    case spawnFailed
    case workerFinished(W?)
    case allConsumed
    case shaderChanged
    case shutdown
}

/// Side effects returned by `EffectWarmMachine.step`.
public enum EffectWarmEffect<H: Equatable>: Equatable {
    case spawnWorker
    case cancelAndDrain(H)
    case cancelAndJoinNow(H)
}

/// Pure state transition function matching `effect_warm::step`.
public enum EffectWarmMachine {
    public static func step<W: Equatable, H: Equatable>(
        state: inout EffectWarmState<W, H>,
        event: EffectWarmEvent<W, H>
    ) -> [EffectWarmEffect<H>] {
        switch event {
        case let .firstFrameFinished(hasWork):
            guard case .idle = state else { return [] }
            if hasWork {
                return [.spawnWorker]
            } else {
                state = .consumed
                return []
            }
        case let .workerSpawned(token):
            if case .idle = state {
                state = .warming(token: token)
                return []
            }
            return [.cancelAndDrain(token)]
        case .spawnFailed:
            if case .idle = state {
                state = .consumed
            }
            return []
        case let .workerFinished(result):
            guard case let .warming(token) = state else { return [] }
            state = result.map { .ready($0) } ?? .consumed
            return [.cancelAndDrain(token)]
        case .allConsumed:
            if case .ready = state {
                state = .consumed
            }
            return []
        case .shaderChanged:
            let old = state
            state = .idle
            if case let .warming(token) = old {
                return [.cancelAndDrain(token)]
            }
            return []
        case .shutdown:
            let old = state
            state = .consumed
            if case let .warming(token) = old {
                return [.cancelAndJoinNow(token)]
            }
            return []
        }
    }

    /// Maps a `BreakerFeature` to its `PrewarmEffects` flag.
    public static func effect(for feature: BreakerFeature) -> PrewarmEffects {
        switch feature {
        case .isolation: return .isolation
        case .plusLighter: return .plusLighter
        case .layerBlur: return .layerBlur
        }
    }

    /// Expands Wave 1A `.all` so callers passing `PrewarmEffects.all` warm `.plusLighter` too.
    public static func normalizedWanted(_ wanted: PrewarmEffects) -> PrewarmEffects {
        if wanted.contains(.all) {
            return wanted.union(.allEffects)
        }
        return wanted
    }
}

public extension App {
    func prewarmEffects(_ enabled: Bool) -> Self {
        prewarmEffects(PrewarmEffects(enabled))
    }
}

public extension AppWindowSpec {
    func prewarmEffects(_ effects: PrewarmEffects) -> Self {
        var copy = self
        copy.prewarmEffects = effects
        return copy
    }

    func prewarmEffects(_ enabled: Bool) -> Self {
        prewarmEffects(PrewarmEffects(enabled))
    }
}

/// Ignore descendants of invisible groups. The scope stack also carries
/// the additive parent flag used by the isolation planner.
public func neededLayerFeatures(_ instances: [RenderInstance]) -> PrewarmEffects {
    var wanted: PrewarmEffects = []
    var scopes: [UInt8] = []
    for item in instances {
        if item.params.y == KIND_LAYER_END {
            _ = scopes.popLast()
            continue
        }
        guard item.params.y == KIND_LAYER else { continue }
        let parent = scopes.last ?? 0
        let hidden = parent & 1 != 0 || item.fill.w <= 0
        let additive = item.layerBlend == .plusLighter
        scopes.append((hidden ? 1 : 0) | (additive ? 2 : 0))
        guard !hidden else { continue }
        let sigma = layerBlurSigma(item.params.z)
        if additive { wanted.insert(.plusLighter) }
        if sigma > 0 { wanted.insert(.layerBlur) }
        let tag = item.params.w
        let filtered = tag == layerShaderParam || tag == layerMaskParam ||
            tag == layerMotionBlurParam || tag == layerScrollFadeBlurParam || tag == layerDropShadowParam
        if tag == 1 || filtered || item.fill.w < 1 || additive || parent & 2 != 0 ||
            item.layerIsolated || item.layerBlendMode != .normal || sigma > 0 || item.fade.w != 0 ||
            item.clip != NO_CLIP || item.layerTransform != nil || item.radii.w != 0 {
            wanted.insert(.isolation)
        }
    }
    return wanted
}
