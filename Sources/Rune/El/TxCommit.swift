import Foundation
import RuneMotion

/// What a handler asks of a commit's motion (`crates/rune/src/el/tx/commit.rs`).
public enum TxCommit: String, Sendable, Equatable {
    /// Animate this change; motion an earlier change set going keeps running.
    case animate
    /// Layout lands because no input prompted the commit. A requested live tail can still grow.
    case unprompted
    /// Apply this change at once; motion an earlier change set going keeps running.
    case instant
    /// Apply this change at once and land every running track, pinning stick-to-bottom viewports
    /// to their end (`Tx.settle` / `Runtime.settleAll`).
    case settle
    /// Apply this change at once and land every running track without re-pinning scrolled-up
    /// stick-to-bottom viewports (a window uncovering, unhiding or restoring).
    case settleKeepScroll
    /// Land every running track, and still animate this change's own layout (`settle` then `animated`).
    case settleAnimated

    public init(snaps: Bool, lands: Bool) {
        switch (snaps, lands) {
        case (false, false): self = .animate
        case (true, false): self = .instant
        case (true, true): self = .settle
        case (false, true): self = .settleAnimated
        }
    }

    /// True when this change's own layout applies at once instead of moving on its spring.
    public var snaps: Bool {
        self == .unprompted || self == .instant || self == .settle || self == .settleKeepScroll
    }

    /// True when this change lands every running track (growth, reveals and motion).
    public var lands: Bool {
        self == .settle || self == .settleKeepScroll || self == .settleAnimated
    }

    /// True when this change also re-pins stick-to-bottom viewports to their end (`Tx.settle` /
    /// `Runtime.settleAll`). A window reveal settle (`.settleKeepScroll`) lands motion without
    /// throwing away a reader's scrolled-up position (`17fec8d01`).
    public var pinsBottom: Bool {
        self == .settle || self == .settleAnimated
    }

    public func snap(_ snaps: Bool) -> TxCommit {
        if self == .settleKeepScroll && snaps {
            return .settleKeepScroll
        }
        return TxCommit(snaps: snaps, lands: lands)
    }

    internal func withoutInput() -> TxCommit { self == .animate ? .unprompted : instant() }

    public func instant() -> TxCommit {
        snap(true)
    }

    public func animated() -> TxCommit {
        snap(false)
    }

    /// Two handlers' intents for one commit: either may snap, land, or pin stick-to-bottom viewports.
    public func merge(_ other: TxCommit) -> TxCommit {
        let s = snaps || other.snaps
        let l = lands || other.lands
        let p = pinsBottom || other.pinsBottom
        switch (s, l, p) {
        case (false, false, _): return .animate
        case (true, false, _): return .instant
        case (true, true, true): return .settle
        case (true, true, false): return .settleKeepScroll
        case (false, true, _): return .settleAnimated
        }
    }
}

/// Whether the next commit lands running motion, and whether it also re-pins scrolled-up
/// `stickBottom` viewports (`crates/rune/src/runtime/commit.rs::PendingSettle`, `17fec8d01`).
public enum PendingSettle: UInt8, Sendable, Equatable {
    case none = 0
    /// Window uncover, unhide or restore: land motion without re-pinning scrolled-up viewports.
    case keepScroll = 1
    /// Explicit `Runtime.settleAll()`: land motion and pin stick-to-bottom viewports.
    case pinBottom = 2
}

/// The motion a change's layout moves on (`Tx.motion` / `Tx.motionCurve`).
public enum MotionSource: Sendable, Equatable {
    case spring(Spring)
    case curve(anim: Anim<Float>, spring: Spring)

    public static func fromAnim(_ anim: Anim<Float>) -> MotionSource {
        let spring: Spring
        switch anim.curve {
        case .spring(let s):
            spring = s
        default:
            spring = Spring(duration: max(0.01, anim.curve.logicalDuration), bounce: 0.0)
        }
        return .curve(anim: anim, spring: spring)
    }

    public var spring: Spring {
        switch self {
        case .spring(let s), .curve(_, let s):
            return s
        }
    }

    public var anim: Anim<Float> {
        switch self {
        case .spring(let s):
            return Anim(curve: .spring(s))
        case .curve(let anim, _):
            return anim
        }
    }
}

/// Reveal or centering scroll request (`Tx.scrollIntoView`, `Tx.scrollCenter`, etc.).
public struct ScrollRevealRequest: Sendable, Equatable {
    public var scope: String?
    public var key: String
    public var highlight: String?
    public var center: Bool
    public var unlessVisible: Bool
    public var animated: Bool

    public init(scope: String? = nil, key: String, highlight: String? = nil,
                center: Bool = false, unlessVisible: Bool = false, animated: Bool = true) {
        self.scope = scope
        self.key = key
        self.highlight = highlight
        self.center = center
        self.unlessVisible = unlessVisible
        self.animated = animated
    }

    public static func intoView(scope: String? = nil, key: String) -> ScrollRevealRequest {
        ScrollRevealRequest(scope: scope, key: key, center: false, animated: false)
    }

    public static func center(scope: String? = nil, key: String, animated: Bool = true) -> ScrollRevealRequest {
        ScrollRevealRequest(scope: scope, key: key, center: true, animated: animated)
    }
}

/// Offset or anchored scroll request (`Tx.scrollTo`, `Tx.scrollToX`, `Tx.scrollKeyTo`, `Tx.scrollKeyCenterAt`, etc.).
public struct ScrollOffsetRequest: Sendable, Equatable {
    public var key: String
    /// Full document coordinates. The Float accessors preserve the original
    /// Swift API at the boundary to renderable viewport geometry.
    public var x64: Double?
    public var y64: Double?
    public var x: Float? {
        get { x64.map(Float.init) }
        set { x64 = newValue.map(Double.init) }
    }
    public var y: Float? {
        get { y64.map(Float.init) }
        set { y64 = newValue.map(Double.init) }
    }
    /// Relative viewport requests use the latest queued position on each requested axis.
    internal var relative = false
    public var preJump = true
    public var source: ScrollSource = .programmatic
    public var glide: Spring?
    public var anchor: Bool
    public var centerAnchor: Bool
    /// True for hand-driven glides (`Tx.scrollToWithHand`, a32871137): releases the hover hold,
    /// cancels any held press in the scrolled viewport, and reports the move as by hand.
    public var hand: Bool

    public init(
        key: String,
        x: Float? = nil,
        y: Float? = nil,
        glide: Spring? = nil,
        anchor: Bool = false,
        centerAnchor: Bool = false,
        hand: Bool = false
    ) {
        self.key = key
        x64 = x.map(Double.init)
        y64 = y.map(Double.init)
        self.glide = glide
        source = hand ? .direct : .programmatic
        self.anchor = anchor
        self.centerAnchor = centerAnchor
        self.hand = hand
    }

    public init(key: String, x64: Double?, y64: Double?, anchor: Bool = false) {
        self.init(key: key, anchor: anchor)
        self.x64 = x64
        self.y64 = y64
    }
}
