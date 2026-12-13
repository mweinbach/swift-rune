// Windows Precision Touchpad events. Direct Manipulation supplies cumulative
// transforms, including after an inertia interruption. Keep the previous
// transform until Ready resets the native viewport to the identity.
internal struct Win32DirectManipulation: Sendable {
    static let armPolls = 12
    static let interactionPolls = 1800
    private static let motionThreshold = 1e-4
    private static let scaleThreshold = 1e-5
    private static let pinchSwitchThreshold = 1e-4

    enum Status: Int32, Sendable {
        case building, enabled, disabled, running, inertia, ready, suspended
        init(native: Int32) { self = Self(rawValue: native) ?? .suspended }
        var active: Bool { self == .running || self == .inertia }
    }

    enum Interaction: Int32, Sendable {
        case begin, manipulation, tap, hold, crossSlide, pinchZoom
        case end = 100
        case unknown = -1
        init(native: Int32) { self = Self(rawValue: native) ?? .unknown }
    }

    struct Transform: Sendable, Equatable {
        var x: Double
        var y: Double
        var scale: Double

        static let identity = Self(x: 0, y: 0, scale: 1)

        init(x: Double, y: Double, scale: Double) {
            self.x = x
            self.y = y
            self.scale = scale
        }

        init?(xx: Float, yy: Float, tx: Float, ty: Float) {
            guard xx.isFinite, yy.isFinite, xx > 0, yy > 0, tx.isFinite, ty.isFinite else { return nil }
            let a = Double(xx), b = Double(yy)
            self.init(x: tx == 0 ? 0 : Double(tx), y: ty == 0 ? 0 : Double(ty),
                      scale: abs(a - b) <= 1e-6 ? a : (a * b).squareRoot())
        }
    }

    enum Mode: Sendable, Equatable { case pending, scroll, pinch }
    enum Pending: Sendable, Equatable {
        case none, claimed, interacting

        var rearmed: State {
            switch self {
            case .none: .idle
            case .claimed: .armed(armPolls)
            case .interacting: .interacting(interactionPolls)
            }
        }
    }

    enum State: Sendable, Equatable {
        case idle
        case armed(Int)
        case interacting(Int)
        case running(Mode, Transform)
        case inertia(started: Bool, Transform, Pending)
        case draining(Transform, Pending)

        var active: Bool {
            switch self {
            case .running, .inertia, .draining: true
            default: false
            }
        }
    }

    enum Event: Sendable {
        case contactClaimed, pollTick, cancel
        case interaction(Interaction)
        case status(Status, previous: Status)
        case transform(Transform)
    }

    enum Effect: Sendable, Equatable {
        case wheel(Double, Double, GesturePhase, momentum: Bool = false, cancelled: Bool = false)
        case pinch(Double, GesturePhase, cancelled: Bool = false)
        case resetViewport
    }

    private(set) var state = State.idle
    var shouldPoll: Bool { state != .idle }

    private mutating func finish(cancelled: Bool) -> Effects<Effect> {
        defer { state = .idle }
        switch state {
        case .running(.scroll, _): return .one(.wheel(0, 0, .ended, cancelled: cancelled))
        case .running(.pinch, _): return .one(.pinch(0, .ended, cancelled: cancelled))
        case .inertia(true, _, _): return .one(.wheel(0, 0, .ended, momentum: true, cancelled: cancelled))
        default: return .none
        }
    }

    // InteractionBegin can arrive long before the first movement. A new
    // contact while the previous stream drains must survive its Ready event.
    private mutating func setContact(_ contact: Pending) {
        func updated(_ old: Pending) -> Pending {
            contact == .claimed && old == .interacting ? old : contact
        }
        switch state {
        case .idle, .armed: state = contact.rearmed
        case .interacting: state = updated(.interacting).rearmed
        case .inertia(let started, let t, let previous): state = .inertia(started: started, t, updated(previous))
        case .draining(let t, let previous): state = .draining(t, updated(previous))
        case .running: break
        }
    }

    mutating func step(_ event: Event) -> Effects<Effect> {
        switch event {
        case .cancel: return finish(cancelled: true)
        case .contactClaimed: setContact(.claimed)
        case .pollTick:
            switch state {
            case .armed(let left): state = left <= 1 ? .idle : .armed(left - 1)
            case .interacting(let left): state = left <= 1 ? .idle : .interacting(left - 1)
            default: break
            }
        case .interaction(let interaction):
            switch interaction {
            case .begin: setContact(.interacting)
            case .end: setContact(.none)
            case .manipulation, .hold, .crossSlide, .pinchZoom:
                switch state {
                case .armed, .interacting: state = .interacting(Self.interactionPolls)
                default: break
                }
            case .tap, .unknown: break
            }
        case .status(let current, let previous): return status(current, previous: previous)
        case .transform(let transform): return update(transform)
        }
        return .none
    }

    private mutating func status(_ current: Status, previous: Status) -> Effects<Effect> {
        guard current != previous else { return .none }
        switch current {
        case .running:
            switch state {
            case .running: break
            case .inertia(let started, let t, _):
                // Catching scroll inertia keeps the translation, but its
                // scale is always 1, even after a previous pinch drain.
                state = .running(.pending, Transform(x: t.x, y: t.y, scale: 1))
                if started { return .one(.wheel(0, 0, .ended, momentum: true)) }
            case .draining(let t, _): state = .running(.pending, t)
            default: state = .running(.pending, .identity)
            }
        case .inertia:
            switch state {
            case .running(.scroll, let t):
                state = .inertia(started: true, t, .none)
                return .two(.wheel(0, 0, .ended), .wheel(0, 0, .began, momentum: true))
            case .running(.pinch, let t):
                state = .draining(t, .none)
                return .one(.pinch(0, .ended))
            case .running(.pending, let t): state = .inertia(started: false, t, .none)
            case .inertia, .draining: break
            default: state = .inertia(started: false, .identity, .none)
            }
        case .ready:
            guard state.active else { return previous.active ? .one(.resetViewport) : .none }
            let pending: Pending
            switch state {
            case .inertia(_, _, let next), .draining(_, let next): pending = next
            default: pending = .none
            }
            var effects = finish(cancelled: false)
            effects.push(.resetViewport)
            state = pending.rearmed
            return effects
        case .disabled, .suspended: return finish(cancelled: true)
        case .building, .enabled:
            if state.active { return finish(cancelled: true) }
        }
        return .none
    }

    private mutating func update(_ current: Transform) -> Effects<Effect> {
        guard current.scale > 0, current.scale.isFinite, current.x.isFinite, current.y.isFinite else { return .none }
        switch state {
        case .idle, .armed, .interacting: break
        case .draining(_, let pending):
            // Pinch inertia is never sent as scroll, even if its pivot moves.
            state = .draining(current, pending)
        case .inertia(let started, let t, let pending):
            let x = current.x - t.x, y = current.y - t.y
            guard x.isFinite, y.isFinite, abs(x) > Self.motionThreshold || abs(y) > Self.motionThreshold else { break }
            state = .inertia(started: true, Transform(x: current.x, y: current.y, scale: 1), pending)
            let move = Effect.wheel(x, y, .changed, momentum: true)
            return started ? .one(move) : .two(.wheel(0, 0, .began, momentum: true), move)
        case .running(let mode, let t):
            let x = current.x - t.x, y = current.y - t.y, delta = current.scale / t.scale - 1
            guard x.isFinite, y.isFinite, delta.isFinite else { break }
            let translated = Transform(x: current.x, y: current.y, scale: t.scale)
            if mode == .pinch {
                let moved = abs(delta) > Self.scaleThreshold
                state = .running(.pinch, moved ? current : translated)
                return moved ? .one(.pinch(delta, .changed)) : .none
            }
            if abs(delta) > (mode == .scroll ? Self.pinchSwitchThreshold : Self.scaleThreshold) {
                var effects = Effects<Effect>()
                if mode == .scroll { effects.push(.wheel(0, 0, .ended, cancelled: true)) }
                state = .running(.pinch, current)
                effects.push(.pinch(0, .began))
                effects.push(.pinch(delta, .changed))
                return effects
            }
            if abs(x) > Self.motionThreshold || abs(y) > Self.motionThreshold {
                state = .running(.scroll, translated)
                let move = Effect.wheel(x, y, .changed)
                return mode == .pending ? .two(.wheel(0, 0, .began), move) : .one(move)
            }
        }
        return .none
    }
}

extension Runtime {
    /// Deliver precise pixels on the original axes. Default scrolling owns
    /// Shift routing, and Ctrl may synthesize pinch only during direct input.
    @discardableResult
    internal func dispatchTouchpad(_ effect: Win32DirectManipulation.Effect, scale: Float, mods: Mods, now: Double) -> Bool {
        switch effect {
        case .resetViewport: return false
        case .pinch(let delta, let phase, let cancelled):
            guard let point = pointer(), Float(delta).isFinite else { return false }
            _ = magnify(MagnifyEvent(delta: Float(delta), phase: phase, cancelled: cancelled), at: point, now: now)
        case .wheel(let x, let y, let phase, let momentum, let cancelled):
            guard scale.isFinite, scale > 0 else { return false }
            let dx = Float(x) / scale, dy = Float(y) / scale
            guard dx.isFinite, dy.isFinite else { return false }
            guard let point = pointer() else {
                return unmappedWheel(phase, cancelled: cancelled, now: now)
            }
            if !momentum, mods.ctrl, !mods.alt, pinchWheel(dy: dy, at: point, now: now) { return true }
            let factor = zoom()
            guard factor.isFinite, factor > 0 else { return false }
            let viewX = dx / factor, viewY = dy / factor
            guard viewX.isFinite, viewY.isFinite else { return false }
            let event = WheelEvent(dx: viewX == 0 ? 0 : viewX, dy: viewY == 0 ? 0 : viewY,
                                   precise: true, notch: false, phase: phase, mods: mods, momentum: momentum,
                                   x: point.x, y: point.y, time: now, cancelled: cancelled)
            wheel(event, at: point, now: now)
        }
        return true
    }
}
