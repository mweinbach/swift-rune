import Foundation
import RuneMotion
#if canImport(simd)
import simd
#endif

/// Values publishable through `Live<T>` directly to presentation properties without view rebuilds.
public protocol LiveValue: Sendable, Equatable {
    func encodeLiveLanes() -> MotionLanes?
    static func decodeLiveLanes(_ lanes: MotionLanes) -> Self
}

extension Float: LiveValue {
    public func encodeLiveLanes() -> MotionLanes? {
        guard !isNaN else { return nil }
        let clamped = self == 0 ? 0 : self.clamped(to: -Float.greatestFiniteMagnitude...Float.greatestFiniteMagnitude)
        return MotionLanes(clamped)
    }

    public static func decodeLiveLanes(_ lanes: MotionLanes) -> Float {
        lanes.l0
    }
}

extension Vec2: LiveValue {
    public func encodeLiveLanes() -> MotionLanes? {
        guard let lx = x.encodeLiveLanes(), let ly = y.encodeLiveLanes() else { return nil }
        return MotionLanes(lx.l0, ly.l0)
    }

    public static func decodeLiveLanes(_ lanes: MotionLanes) -> Vec2 {
        Vec2(lanes.l0, lanes.l1)
    }
}

extension Color: LiveValue {
    public func encodeLiveLanes() -> MotionLanes? {
        guard let lr = r.encodeLiveLanes(),
              let lg = g.encodeLiveLanes(),
              let lb = b.encodeLiveLanes(),
              let la = a.encodeLiveLanes() else { return nil }
        return MotionLanes(lr.l0, lg.l0, lb.l0, la.l0)
    }

    public static func decodeLiveLanes(_ lanes: MotionLanes) -> Color {
        Color(r: lanes.l0, g: lanes.l1, b: lanes.l2, a: lanes.l3)
    }
}

extension MotionRect: LiveValue {
    public func encodeLiveLanes() -> MotionLanes? {
        guard let ll = left.encodeLiveLanes(),
              let lt = top.encodeLiveLanes(),
              let lr = right.encodeLiveLanes(),
              let lb = bottom.encodeLiveLanes() else { return nil }
        return MotionLanes(ll.l0, lt.l0, lr.l0, lb.l0)
    }

    public static func decodeLiveLanes(_ lanes: MotionLanes) -> MotionRect {
        fromLanes(lanes)
    }
}

/// Coalescing visibility-aware wake handle for `Live` subscriptions (`rune::live::Wake`).
public final class LiveWake: @unchecked Sendable {
    private static let pendingFlag: UInt8 = 1
    private static let hiddenFlag: UInt8 = 2
    private let lock = NSLock()
    private var flags: UInt8 = 0
    private var callback: @Sendable () -> Void

    public init(_ callback: @escaping @Sendable () -> Void) {
        self.callback = callback
    }

    public func visible(_ visible: Bool) {
        _ = visibleReturningWoke(visible)
    }

    @discardableResult
    internal func visibleReturningWoke(_ visible: Bool) -> Bool {
        wakeAfterVisibility(visible, setVisible(visible))
    }

    public func notify() {
        wakeAfterPublish(setPending())
    }

    /// The host may hide a window after a worker publishes, before the
    /// callback. A publication made while hidden belongs to the next show.
    /// Keep the store and delivery steps separate so both races are testable.
    func setVisible(_ visible: Bool) -> UInt8 {
        lock.withLock {
            let old = flags
            if visible { flags &= ~Self.hiddenFlag }
            else { flags |= Self.hiddenFlag }
            return old
        }
    }

    func setPending() -> UInt8 {
        lock.withLock {
            let old = flags
            flags |= Self.pendingFlag
            return old
        }
    }

    @discardableResult
    func wakeAfterVisibility(_ visible: Bool, _ old: UInt8) -> Bool {
        guard visible, old == (Self.hiddenFlag | Self.pendingFlag) else { return false }
        let wake = lock.withLock { callback }
        wake()
        return true
    }

    func wakeAfterPublish(_ old: UInt8) {
        guard old == 0 else { return }
        let wake = lock.withLock { flags & Self.hiddenFlag == 0 ? callback : nil }
        wake?()
    }

    #if DEBUG
    var probe: (visible: Bool, pending: Bool) {
        lock.withLock { (flags & Self.hiddenFlag == 0, flags & Self.pendingFlag != 0) }
    }
    #endif

    @discardableResult
    public func takeVisible() -> Bool {
        lock.lock()
        let had = (flags & Self.pendingFlag) != 0 && (flags & Self.hiddenFlag) == 0
        if had { flags &= ~Self.pendingFlag }
        lock.unlock()
        return had
    }

    /// The font worker publishes its result before notifying this same
    /// wake. Check while holding the wake lock so a concurrent notification
    /// can never be erased by an empty element subscription list.
    internal func discardUnsubscribed(preserving ready: @autoclosure () -> Bool) {
        lock.lock()
        defer { lock.unlock() }
        if flags == Self.pendingFlag && !ready() { flags &= ~Self.pendingFlag }
    }

    /// Keep the subscribed handle installed while the host replaces its callback. A publisher
    /// that already captured this handle still reaches the current window.
    internal func replaceCallback(dirty: Bool, _ callback: @escaping @Sendable () -> Void) {
        lock.lock()
        let previous = self.callback
        self.callback = callback
        if dirty { flags |= Self.pendingFlag }
        let pending = flags == Self.pendingFlag
        lock.unlock()
        // Deinitializers of old captures may publish or install another callback.
        withExtendedLifetime(previous) {}
        if pending { callback() }
    }

    public var isVisiblePending: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flags == Self.pendingFlag
    }
}

/// Subscription handle linking a `Live` source to a `LiveWake` (`rune::live::Subscription`).
public final class LiveSubscription: @unchecked Sendable {
    public let sourceId: UInt64
    private let lock = NSLock()
    private var activeFlag: Bool = true
    weak var wake: LiveWake?

    init(sourceId: UInt64, wake: LiveWake) {
        self.sourceId = sourceId
        self.wake = wake
    }

    /// A source keeps a reusable token per window, including between unmount and
    /// remount. Call while holding the source lock, as for the publisher snapshot.
    static func install(for wake: LiveWake, sourceId: UInt64, in tokens: inout [LiveSubscription]) -> LiveSubscription {
        tokens.removeAll { $0.wake == nil }
        if let existing = tokens.first(where: { $0.wake === wake }) {
            existing.isActive = true
            return existing
        }
        let subscription = LiveSubscription(sourceId: sourceId, wake: wake)
        tokens.append(subscription)
        return subscription
    }

    public var isActive: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return activeFlag
        }
        set {
            lock.lock()
            activeFlag = newValue
            lock.unlock()
        }
    }
}

private enum LiveSourceIdCounter {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var nextId: UInt64 = 1

    static func next() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        let out = nextId
        nextId &+= 1
        return out
    }
}

enum LiveOperation: Sendable, Equatable {
    case set(MotionLanes)
    case snap(MotionLanes)
    case moving(to: MotionLanes, velocity: MotionLanes)
    case pulse(active: MotionLanes, rest: MotionLanes, holdSeconds: Double)
}

final class LiveSource: @unchecked Sendable {
    let id: UInt64 = LiveSourceIdCounter.next()
    private let lock = NSLock()
    private(set) var sequence: UInt64 = 0
    private(set) var lanes: MotionLanes
    private(set) var lastOp: LiveOperation
    private var wakers: [WeakWaker] = []
    private var subscriptions: [LiveSubscription] = []
    let linearSpec: LinearTweenSpec?

    struct WeakWaker {
        weak var ref: Waker?
    }

    struct LinearTweenSpec: Sendable {
        let from: MotionLanes
        let duration: Double

        /// Share exact endpoints and the wide interpolation between layout
        /// probes and paint. Subtracting opposite Float endpoints can overflow.
        func sample(to: MotionLanes, elapsed: Double) -> (value: MotionLanes, active: Bool) {
            let t = duration > 0 ? (elapsed / duration).clamped(to: 0...1) : 1
            if t >= 1 { return (to, false) }
            if t <= 0 { return (from, true) }
            var value = MotionLanes()
            for i in 0..<4 {
                let v = Float(Double(from[i]) * (1 - t) + Double(to[i]) * t)
                value[i] = v == 0 || v.isNaN ? 0 : v
            }
            return (value, true)
        }
    }

    init(initial: MotionLanes, linearSpec: LinearTweenSpec? = nil) {
        self.lanes = initial
        self.lastOp = .set(initial)
        self.linearSpec = linearSpec
    }

    func readSnapshot() -> (seq: UInt64, lanes: MotionLanes, op: LiveOperation) {
        lock.lock()
        defer { lock.unlock() }
        return (sequence, lanes, lastOp)
    }

    /// Current resting scalar value for a non-tween `Float` binding (`Bound::peek_f32`).
    func peekF32() -> Float? {
        guard linearSpec == nil else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return lanes.l0
    }

    /// Wake subscribers even when a revision has no scalar payload.
    @discardableResult
    func bump() -> UInt64 {
        let (revision, direct, observers) = lock.withLock {
            sequence &+= 1
            wakers.removeAll { $0.ref == nil }
            subscriptions.removeAll { $0.wake == nil }
            let active = subscriptions.compactMap { $0.isActive ? $0.wake : nil }
            return (sequence, wakers.compactMap(\.ref), active)
        }
        for waker in direct { waker.wake() }
        for wake in observers { wake.notify() }
        return revision
    }

    /// Only visual subscriptions count. A detached window's weak token
    /// may outlive it until the next publication or subscription.
    func hasActiveSubscribers() -> Bool {
        if linearSpec != nil { return true }
        return lock.withLock {
            subscriptions.contains { $0.isActive && $0.wake != nil }
        }
    }

    func storeQuiet(_ newLanes: MotionLanes) {
        lock.withLock {
            lanes = newLanes
            // Quiet updates keep the operation and sequence, replacing only
            // the target (resting value for a pulse). Snapshot readers compare
            // the target together with the sequence.
            switch lastOp {
            case .set: lastOp = .set(newLanes)
            case .snap: lastOp = .snap(newLanes)
            case .moving(_, let velocity):
                lastOp = .moving(to: newLanes, velocity: velocity)
            case .pulse(let active, _, let hold):
                lastOp = .pulse(active: active, rest: newLanes, holdSeconds: hold)
            }
        }
    }

    func publish(_ newLanes: MotionLanes, snap: Bool) -> Bool {
        var toWake: [Waker] = []
        var wakesToNotify: [LiveWake] = []
        lock.lock()
        let sameKind: Bool
        switch (lastOp, snap) {
        case (.set, false), (.snap, true):
            sameKind = true
        default:
            sameKind = false
        }
        if sameKind && lanes == newLanes {
            lock.unlock()
            return false
        }
        lanes = newLanes
        sequence &+= 1
        lastOp = snap ? .snap(newLanes) : .set(newLanes)
        wakers.removeAll { $0.ref == nil }
        toWake = wakers.compactMap(\.ref)
        subscriptions.removeAll { $0.wake == nil }
        wakesToNotify = subscriptions.compactMap { sub in
            guard sub.isActive, let w = sub.wake else { return nil }
            return w
        }
        lock.unlock()
        for w in toWake { w.wake() }
        for w in wakesToNotify { w.notify() }
        return true
    }

    func publishMoving(_ newLanes: MotionLanes, velocity: MotionLanes) -> Bool {
        var toWake: [Waker] = []
        var wakesToNotify: [LiveWake] = []
        lock.lock()
        lanes = newLanes
        sequence &+= 1
        lastOp = .moving(to: newLanes, velocity: velocity)
        wakers.removeAll { $0.ref == nil }
        toWake = wakers.compactMap(\.ref)
        subscriptions.removeAll { $0.wake == nil }
        wakesToNotify = subscriptions.compactMap { sub in
            guard sub.isActive, let w = sub.wake else { return nil }
            return w
        }
        lock.unlock()
        for w in toWake { w.wake() }
        for w in wakesToNotify { w.notify() }
        return true
    }

    func publishPulse(active: MotionLanes, rest: MotionLanes, holdSeconds: Double) -> Bool {
        var toWake: [Waker] = []
        var wakesToNotify: [LiveWake] = []
        lock.lock()
        lanes = rest
        sequence &+= 1
        lastOp = .pulse(active: active, rest: rest, holdSeconds: holdSeconds)
        wakers.removeAll { $0.ref == nil }
        toWake = wakers.compactMap(\.ref)
        subscriptions.removeAll { $0.wake == nil }
        wakesToNotify = subscriptions.compactMap { sub in
            guard sub.isActive, let w = sub.wake else { return nil }
            return w
        }
        lock.unlock()
        for w in toWake { w.wake() }
        for w in wakesToNotify { w.notify() }
        return true
    }

    func subscribe(_ waker: Waker) {
        lock.lock()
        wakers.removeAll { $0.ref == nil }
        if !wakers.contains(where: { $0.ref === waker }) {
            wakers.append(WeakWaker(ref: waker))
        }
        lock.unlock()
    }

    func subscribe(_ wake: LiveWake) -> LiveSubscription {
        lock.withLock { LiveSubscription.install(for: wake, sourceId: id, in: &subscriptions) }
    }
}

/// Thread-safe, latest-wins observable property source (`rune::Live<T>`).
///
/// Bound elements read `Live<T>` directly at frame presentation time without running the app's
/// `view(state, cx)` function or re-running layout!
public struct Live<T: LiveValue>: Sendable {
    let source: LiveSource

    public init(_ initial: T) {
        let encoded = initial.encodeLiveLanes() ?? .zero
        self.source = LiveSource(initial: encoded)
    }

    init(source: LiveSource) {
        self.source = source
    }

    public func get() -> T {
        T.decodeLiveLanes(source.readSnapshot().lanes)
    }

    /// Whether writes can affect a live visual binding, including a linear tween.
    func hasActiveSubscribers() -> Bool {
        source.hasActiveSubscribers()
    }

    /// Replace only the stored value after a presenter has already landed it.
    /// The pending operation, revision and subscribed windows are untouched.
    public func storeQuiet(_ value: T) {
        if let encoded = value.encodeLiveLanes() { source.storeQuiet(encoded) }
    }

    /// Publishes `value`, waking bound windows only if the value actually changed.
    @discardableResult
    public func set(_ value: T) -> Bool {
        guard let encoded = value.encodeLiveLanes() else { return false }
        return source.publish(encoded, snap: false)
    }

    /// Publishes `value` with an initial `velocity` (units per second) for smoothed bindings
    /// (`rune_core::live::Live::set_with_velocity`, `#2978`).
    ///
    /// A smoothed binding's spring starts at `velocity` instead of carrying its previous velocity;
    /// unsmoothed bindings (and color/rect/rangeValue bindings) land as with `set(_:)`.
    @discardableResult
    public func setWithVelocity(_ value: T, velocity: T) -> Bool {
        guard let encoded = value.encodeLiveLanes(),
              let encodedVelocity = velocity.encodeLiveLanes() else { return false }
        return source.publishMoving(encoded, velocity: encodedVelocity)
    }

    /// Publishes `value` and snaps any `.smooth(...)` spring immediately to rest.
    @discardableResult
    public func snap(_ value: T) -> Bool {
        guard let encoded = value.encodeLiveLanes() else { return false }
        return source.publish(encoded, snap: true)
    }

    /// Pulses smoothed bindings to `active`, holds for `holdSeconds`, then settles to `rest`.
    @discardableResult
    public func pulse(active: T, rest: T, holdSeconds: Double = 0.12) -> Bool {
        guard let act = active.encodeLiveLanes(), let rst = rest.encodeLiveLanes() else { return false }
        return source.publishPulse(active: act, rest: rst, holdSeconds: max(0, holdSeconds))
    }

    /// Smooths changes with an interruptible `RuneMotion` spring while keeping `get()` exact.
    public func smooth(_ spring: Spring) -> Binding<T> {
        smoothWith(Anim<Float>(curve: Curve.from(spring)))
    }

    /// Smooths changes with any `RuneMotion` animation (`rune_core::live::Live::smooth_with`).
    public func smoothWith(_ anim: Anim<Float>) -> Binding<T> {
        Binding(live: self, enter: anim, leave: nil)
    }

    /// Smooths changes with a `RuneMotion` curve (`rune_core::live::Live::smooth_with`).
    public func smoothWith(_ curve: Curve) -> Binding<T> {
        smoothWith(Anim<Float>(curve: curve))
    }

    public var binding: Binding<T> {
        Binding(live: self, spring: nil, restSpring: nil)
    }

    public func subscribe(_ wake: LiveWake) -> LiveSubscription {
        source.subscribe(wake)
    }
}

extension Live where T == Float {
    /// Current resting scalar value for a non-tween `Float` source (`Bound::peek_f32`).
    public func peekF32() -> Float? {
        source.peekF32()
    }
}

/// Property targeted by a `Live` binding (`rune_core::live::Property`).
public enum LiveProperty: String, Sendable, Hashable, Codable {
    case opacity
    case offset
    case scale
    case rotation
    case rotateY
    case rotateX
    case motionBlur
    case motionBlurAffine
    case width
    case height
    case widthFrac
    case heightFrac
    case fill
    case rect
    case blur
    case trim
    case textColor
    case border
    case shadow
    case gradientTop
    case gradientBottom
    case rangeValue
    case conicAngle
    case dashPhase
    case iconProgress

    /// Width and height affect layout. Fractional sizes affect paint only.
    public var isLayoutSize: Bool { self == .width || self == .height }

    /// A color property: moves paint only, never geometry (`Property::is_color`).
    public var isColor: Bool {
        switch self {
        case .fill, .textColor, .border, .shadow, .gradientTop, .gradientBottom:
            return true
        case .opacity, .offset, .scale, .rotation, .rotateY, .rotateX, .motionBlur, .motionBlurAffine, .width, .height, .widthFrac, .heightFrac, .rect, .blur, .trim, .rangeValue, .conicAngle, .dashPhase, .iconProgress:
            return false
        }
    }
}

/// Property binding carrying a `Live<T>` source and optional smoothing animation(s).
public struct Binding<T: LiveValue>: Sendable {
    public let live: Live<T>
    /// Smoothing animation used when moving to a new value (`Binding::enter`).
    public var enter: Anim<Float>?
    /// Smoothing animation used when returning to a pulse's resting value or moving downward (`Binding::leave`).
    public var leave: Anim<Float>?
    private var restThreshold: Float?

    /// Sets both settle thresholds, including a leave animation supplied later.
    public func restWithin(_ position: Float) -> Binding<T> {
        var copy = self
        copy.restThreshold = position.isFinite && position > 0 ? position : nil
        copy.enter = enter?.restWithin(position)
        copy.leave = leave?.restWithin(position)
        return copy
    }

    /// Backward-compatible view onto `enter` when it is a spring or instant (`Spring.none`) curve.
    public var spring: Spring? {
        get {
            guard let enter else { return nil }
            switch enter.curve {
            case .spring(let s): return s
            case .instant: return Spring.none
            default: return nil
            }
        }
        set {
            enter = newValue.map { Anim<Float>(curve: Curve.from($0)) }
        }
    }

    /// Backward-compatible view onto `leave` when it is a spring or instant (`Spring.none`) curve.
    public var restSpring: Spring? {
        get {
            guard let leave else { return nil }
            switch leave.curve {
            case .spring(let s): return s
            case .instant: return Spring.none
            default: return nil
            }
        }
        set {
            leave = newValue.map { Anim<Float>(curve: Curve.from($0)) }
        }
    }

    public init(live: Live<T>, spring: Spring? = nil, restSpring: Spring? = nil) {
        self.live = live
        self.enter = spring.map { Anim<Float>(curve: Curve.from($0)) }
        self.leave = restSpring.map { Anim<Float>(curve: Curve.from($0)) }
    }

    public init(live: Live<T>, enter: Anim<Float>?, leave: Anim<Float>? = nil) {
        self.live = live
        self.enter = enter
        self.leave = leave
    }

    public func rest(_ leaveSpring: Spring) -> Binding<T> {
        restWith(Anim<Float>(curve: Curve.from(leaveSpring)))
    }

    /// Uses `anim` when returning to a `Live.pulse`'s resting value or moving downward (`Binding::rest_with`).
    public func restWith(_ anim: Anim<Float>) -> Binding<T> {
        var copy = self
        if let restThreshold, anim.restWithin == nil {
            copy.leave = anim.restWithin(restThreshold)
        } else {
            copy.leave = anim
        }
        return copy
    }

    /// Uses `curve` when returning to a `Live.pulse`'s resting value or moving downward (`Binding::rest_with`).
    public func restWith(_ curve: Curve) -> Binding<T> {
        restWith(Anim<Float>(curve: curve))
    }
}

extension Binding: Equatable where T == Float {
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.live.source === rhs.live.source && lhs.enter == rhs.enter
            && lhs.leave == rhs.leave && lhs.restThreshold == rhs.restThreshold
    }
}

extension Binding where T == Float {
    /// Current resting scalar value for a non-tween `Float` binding (`Bound::peek_f32`).
    public func peekF32() -> Float? {
        live.source.peekF32()
    }
}

/// Render-time linear tween bound like `Live<T>` (`rune::Tween<T>`).
public struct Tween<T: LiveValue>: Sendable {
    public let live: Live<T>

    public static func linear(from: T, to: T, duration: Double) -> Tween<T> {
        let a = from.encodeLiveLanes() ?? .zero
        let b = to.encodeLiveLanes() ?? .zero
        let src = LiveSource(
            initial: b,
            linearSpec: LiveSource.LinearTweenSpec(from: a, duration: max(0, duration))
        )
        return Tween(live: Live(source: src))
    }

    public var binding: Binding<T> {
        Binding(live: live, spring: nil, restSpring: nil)
    }
}

/// Latest-wins text handle for fixed-layout labels (`rune::LiveText`).
public final class LiveText: @unchecked Sendable {
    private let id: UInt64 = LiveSourceIdCounter.next()
    private let lock = NSLock()
    private var value: String
    private var revision: UInt64 = 0
    private var instant = true
    private var wakers: [LiveSource.WeakWaker] = []
    private var subscriptions: [LiveSubscription] = []

    public init(_ initial: String) {
        self.value = initial
    }

    public func get() -> String {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    @discardableResult
    public func set(_ newText: String) -> Bool { write(newText, instant: false) }

    /// Land a reflowing label without animation, including an in-flight write of the same value.
    @discardableResult
    public func setInstant(_ newText: String) -> Bool { write(newText, instant: true) }

    internal var accessibilityRevision: UInt64 { lock.withLock { revision } }

    func readSnapshot() -> (text: String, instant: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (value, instant)
    }

    func isDirty(_ seen: UInt64?) -> Bool {
        lock.withLock { revision != seen }
    }

    func readMode(_ seen: inout UInt64?) -> (text: String, instant: Bool)? {
        lock.lock()
        defer { lock.unlock() }
        guard seen != revision else { return nil }
        let initial = seen == nil
        seen = revision
        return (value, initial || instant)
    }

    private func write(_ newText: String, instant: Bool) -> Bool {
        var toWake: [Waker] = []
        var wakesToNotify: [LiveWake] = []
        lock.lock()
        if value.utf8.elementsEqual(newText.utf8) && (!instant || self.instant) {
            lock.unlock()
            return false
        }
        revision &+= 1
        self.instant = instant
        value = newText
        wakers.removeAll { $0.ref == nil }
        toWake = wakers.compactMap(\.ref)
        subscriptions.removeAll { $0.wake == nil }
        wakesToNotify = subscriptions.compactMap { sub in
            guard sub.isActive, let w = sub.wake else { return nil }
            return w
        }
        lock.unlock()
        for w in toWake { w.wake() }
        for w in wakesToNotify { w.notify() }
        return true
    }

    func subscribe(_ waker: Waker) {
        lock.lock()
        wakers.removeAll { $0.ref == nil }
        if !wakers.contains(where: { $0.ref === waker }) {
            wakers.append(LiveSource.WeakWaker(ref: waker))
        }
        lock.unlock()
    }

    public func subscribe(_ wake: LiveWake) -> LiveSubscription {
        lock.withLock { LiveSubscription.install(for: wake, sourceId: id, in: &subscriptions) }
    }
}
