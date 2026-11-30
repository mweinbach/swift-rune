import Foundation

/// Packed 11-lane visual look at one endpoint of a transition:
/// `[0] opacity, [1] scale, [2] offset.x, [3] offset.y, [4] frac.x, [5] frac.y, [6] blur, [7] hidden, [8] draw, [9] opacityWindow.0, [10] opacityWindow.1`.
internal typealias Fx = (Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float)

internal let fxIdentity: Fx = (1.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 1.0)

@inline(__always)
internal func fxOf(_ e: TransitionEffect) -> Fx {
    (
        e.zeroOpacity ?? 1.0,
        (e.zeroScale.x + e.zeroScale.y) * 0.5,
        e.pointOffset.x,
        e.pointOffset.y,
        e.relativeOffset.x,
        e.relativeOffset.y,
        e.zeroBlur,
        e.reveal != nil ? 1.0 : 0.0,
        e.draw,
        e.opacityWindow.0,
        e.opacityWindow.1
    )
}

@inline(__always)
internal func fxAt(_ f: Fx, _ k: Int) -> Float {
    switch k {
    case 0: return f.0
    case 1: return f.1
    case 2: return f.2
    case 3: return f.3
    case 4: return f.4
    case 5: return f.5
    case 6: return f.6
    case 7: return f.7
    case 8: return f.8
    case 9: return f.9
    case 10: return f.10
    default: return 0.0
    }
}

@inline(__always)
internal func fxSet(_ f: inout Fx, _ k: Int, _ v: Float) {
    switch k {
    case 0: f.0 = v
    case 1: f.1 = v
    case 2: f.2 = v
    case 3: f.3 = v
    case 4: f.4 = v
    case 5: f.5 = v
    case 6: f.6 = v
    case 7: f.7 = v
    case 8: f.8 = v
    case 9: f.9 = v
    case 10: f.10 = v
    default: break
    }
}

/// Exact at both ends: `a` at p = 0, `b` at p = 1. Lane 0 uses `a`'s opacity window when set.
@inline(__always)
internal func lerpFx(_ a: Fx, _ b: Fx, _ p: Float) -> Fx {
    let q = 1.0 - p
    var out0 = a.0 * q + b.0 * p
    let lo = a.9
    let hi = a.10
    if hi - lo >= minOpacityWindow && (lo > 0.0 || hi < 1.0) {
        if p <= 0.0 {
            out0 = a.0
        } else if p >= 1.0 {
            out0 = b.0
        } else {
            let t = ((p - lo) / (hi - lo)).clamped(to: 0.0...1.0)
            let s = t * t * (3.0 - 2.0 * t)
            out0 = a.0 * (1.0 - s) + b.0 * s
        }
    }
    return (
        out0,
        a.1 * q + b.1 * p,
        a.2 * q + b.2 * p,
        a.3 * q + b.3 * p,
        a.4 * q + b.4 * p,
        a.5 * q + b.5 * p,
        a.6 * q + b.6 * p,
        a.7 * q + b.7 * p,
        a.8 * q + b.8 * p,
        a.9 * q + b.9 * p,
        a.10 * q + b.10 * p
    )
}

/// The look at presence `p`. Under Reduce Motion only the fade plays (linear crossfade).
@inline(__always)
internal func sampleFx(_ a: Fx, _ b: Fx, _ p: Float, reduced: Bool) -> Fx {
    if reduced {
        return (a.0 * (1.0 - p) + b.0 * p, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 1.0)
    } else {
        return lerpFx(a, b, p)
    }
}

internal enum PresenceState: Sendable {
    case entering(at0: Fx, at1: Fx)
    case present(at0: Fx, at1: Fx)
    case exiting(at0: Fx, at1: Fx)

    static let landed: PresenceState = .present(at0: fxIdentity, at1: fxIdentity)

    @inline(__always)
    func `public`(_ generation: UInt32) -> ScenePhase {
        switch self {
        case .entering: return .entering
        case .present: return .present
        case .exiting: return .exiting(generation: generation)
        }
    }

    @inline(__always)
    var isPresent: Bool {
        if case .present = self { return true }
        return false
    }

    @inline(__always)
    var isEntering: Bool {
        if case .entering = self { return true }
        return false
    }

    @inline(__always)
    var isExiting: Bool {
        if case .exiting = self { return true }
        return false
    }

    @inline(__always)
    var isResting: Bool {
        if case .present = self { return true }
        return false
    }

    @inline(__always)
    var pair: (Fx, Fx) {
        switch self {
        case let .entering(a, b), let .present(a, b), let .exiting(a, b):
            return (a, b)
        }
    }

    mutating func setPair(_ at0: Fx, _ at1: Fx) {
        switch self {
        case .entering: self = .entering(at0: at0, at1: at1)
        case .present: self = .present(at0: at0, at1: at1)
        case .exiting: self = .exiting(at0: at0, at1: at1)
        }
    }
}

internal enum PhaseEvent {
    case mount(ins: TransitionEffect, animate: Bool, entrance: Anim<Float>)
    case revive(ins: TransitionEffect, entrance: Anim<Float>, p: Float)
    case land(ins: TransitionEffect)
    case appear
    case fadeIn(entrance: Anim<Float>)
    case exit(rem: TransitionEffect, exit: Anim<Float>, p: Float)
    case settle
    case faded(p: Float)
}

internal enum PhaseAct {
    case land(Float)
    case landIfNeeded(Float)
    case ensure
    case run(target: Float, anim: Anim<Float>)
    case dirty
    case anchor(Vec2)
    case reveal(Reveal?)
    case retire
    case unmount
    case intent(seconds: Float)
}

internal func stepPhase(
    state: inout PresenceState,
    generation: inout UInt32,
    event: PhaseEvent
) -> [PhaseAct] {
    var acts: [PhaseAct] = []
    switch event {
    case let .mount(ins, animate, entrance):
        let at0 = fxOf(ins)
        generation = 0
        acts.append(.anchor(ins.anchor))
        acts.append(.reveal(ins.reveal))
        if animate {
            state = .entering(at0: at0, at1: fxIdentity)
            acts.append(.land(0.0))
            acts.append(.run(target: 1.0, anim: entrance))
            acts.append(.intent(seconds: entrance.curve.logicalDuration))
        } else {
            state = .present(at0: at0, at1: fxIdentity)
            acts.append(.landIfNeeded(1.0))
        }
        acts.append(.dirty)

    case let .revive(ins, entrance, p):
        let (old0, old1) = state.pair
        generation &+= 1
        let at0: Fx
        if p <= 0.001 {
            at0 = fxOf(ins)
        } else {
            // Keep the current look at p, land exactly on identity at 1. The fade window
            // (lanes 9..=10) isn't re-solved: it resets to linear, which the re-solved opacity
            // lane assumes.
            let cur = lerpFx(old0, old1, p)
            let q = max(1.0 - p, 1e-3)
            var solved = fxIdentity
            for k in 0..<9 {
                fxSet(&solved, k, (fxAt(cur, k) - fxAt(fxIdentity, k) * p) / q)
            }
            solved.9 = 0.0
            solved.10 = 1.0
            at0 = solved
        }
        state = .entering(at0: at0, at1: fxIdentity)
        acts.append(.dirty)
        acts.append(.run(target: 1.0, anim: entrance))
        acts.append(.intent(seconds: entrance.curve.logicalDuration))

    case let .land(ins):
        generation &+= 1
        state = .present(at0: fxOf(ins), at1: fxIdentity)
        acts.append(.anchor(ins.anchor))
        acts.append(.reveal(ins.reveal))
        acts.append(.land(1.0))
        acts.append(.dirty)

    case .appear:
        let (_, at1) = state.pair
        state = .present(at0: fxIdentity, at1: at1)
        acts.append(.land(1.0))
        acts.append(.dirty)

    case let .fadeIn(entrance):
        let (at0, at1) = state.pair
        state = .entering(at0: at0, at1: at1)
        acts.append(.land(0.0))
        acts.append(.run(target: 1.0, anim: entrance))
        acts.append(.dirty)

    case let .exit(rem, exitAnim, p):
        if case .exiting = state {
            return []
        }
        let (old0, old1) = state.pair
        let unplayed = p < 1e-3
        if unplayed && lerpFx(old0, old1, p).0 < 1.0 / 512.0 {
            acts.append(.unmount)
            return acts
        }
        var target = fxOf(rem)
        generation &+= 1
        let new1: Fx
        if p >= 0.999 {
            new1 = fxIdentity
        } else if unplayed {
            new1 = lerpFx(old0, old1, p)
        } else {
            // Mid-entrance: keep the current look at p, land exactly on the removal effect
            // at 0. The fade window (lanes 9..=10) isn't re-solved: it resets to linear,
            // which the re-solved opacity lane assumes.
            let cur = lerpFx(old0, old1, p)
            target.9 = 0.0
            target.10 = 1.0
            var solved = fxIdentity
            let denom = max(p, 1e-3)
            for k in 0..<9 {
                fxSet(&solved, k, fxAt(target, k) + (fxAt(cur, k) - fxAt(target, k)) / denom)
            }
            solved.9 = 0.0
            solved.10 = 1.0
            new1 = solved
        }
        state = .exiting(at0: target, at1: new1)
        if rem.zeroScale != Vec2(1, 1) {
            acts.append(.anchor(rem.anchor))
        }
        if rem.reveal != nil {
            acts.append(.reveal(rem.reveal))
        }
        acts.append(.dirty)
        if unplayed {
            acts.append(.land(1.0))
        } else {
            acts.append(.ensure)
        }
        acts.append(.run(target: 0.0, anim: exitAnim))
        acts.append(.intent(seconds: exitAnim.curve.logicalDuration))

    case .settle:
        switch state {
        case let .entering(at0, at1):
            state = .present(at0: at0, at1: at1)
        case .exiting:
            acts.append(.retire)
        case .present:
            break
        }

    case let .faded(p):
        if case let .exiting(at0, at1) = state {
            if lerpFx(at0, at1, p).0 < 1.0 / 255.0 {
                acts.append(.retire)
            }
        }
    }
    return acts
}
