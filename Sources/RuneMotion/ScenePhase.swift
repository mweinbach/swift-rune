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
    lerpFxSplit(a, b, p, p)
}

/// The effects curve drives opacity (including its motion window) and blur.
/// All displacement, scale, reveal and path-drawing channels follow spatial progress.
@inline(__always)
internal func lerpFxSplit(_ a: Fx, _ b: Fx, _ p: Float, _ effects: Float) -> Fx {
    let q = 1.0 - p
    var out0 = a.0 * (1 - effects) + b.0 * effects
    let lo = a.9
    let hi = a.10
    if hi - lo >= minOpacityWindow && (lo > 0.0 || hi < 1.0) {
        if effects <= 0.0 {
            out0 = a.0
        } else if effects >= 1.0 {
            out0 = b.0
        } else {
            let t = ((effects - lo) / (hi - lo)).clamped(to: 0.0...1.0)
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
        a.6 * (1 - effects) + b.6 * effects,
        a.7 * q + b.7 * p,
        a.8 * q + b.8 * p,
        a.9 * q + b.9 * p,
        a.10 * q + b.10 * p
    )
}

/// The look at presence `p`. Under Reduce Motion only the fade plays (linear crossfade).
@inline(__always)
internal func sampleFx(_ a: Fx, _ b: Fx, _ p: Float, reduced: Bool) -> Fx {
    sampleFxSplit(a, b, p, p, reduced: reduced)
}

@inline(__always)
internal func sampleFxSplit(_ a: Fx, _ b: Fx, _ p: Float, _ effects: Float, reduced: Bool) -> Fx {
    if reduced {
        return (a.0 * (1.0 - effects) + b.0 * effects, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 1.0)
    } else {
        return lerpFxSplit(a, b, p, effects)
    }
}

internal enum PresenceState: Sendable {
    case entering(at0: Fx, at1: Fx)
    case present(at0: Fx, at1: Fx)
    case exiting(at0: Fx, at1: Fx)

    var hasActiveBlur: Bool {
        switch self {
        case .present: return false
        case let .entering(a, b), let .exiting(a, b): return a.6 > 0 || b.6 > 0
        }
    }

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
    case mount(ins: TransitionEffect, animate: Bool, entrance: Anim<Float>, fxEntrance: Anim<Float>? = nil)
    case revive(ins: TransitionEffect, entrance: Anim<Float>, p: Float, effects: Float? = nil, fxEntrance: Anim<Float>? = nil)
    case land(ins: TransitionEffect)
    case appear
    case fadeIn(entrance: Anim<Float>, fxEntrance: Anim<Float>? = nil, allowBlur: Bool = true)
    case exit(rem: TransitionEffect, exit: Anim<Float>, p: Float, effects: Float? = nil, fxExit: Anim<Float>? = nil)
    case settle
    case faded(p: Float)
}

internal enum PhaseAct {
    case land(Float)
    case landIfNeeded(Float)
    case ensure
    case run(target: Float, anim: Anim<Float>)
    case landFx(Float)
    case landFxIfTracked(Float)
    case ensureFx(Float)
    case runFx(target: Float, anim: Anim<Float>)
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
    case let .mount(ins, animate, entrance, fxEntrance):
        let at0 = fxOf(ins)
        generation = 0
        acts.append(.anchor(ins.anchor))
        acts.append(.reveal(ins.reveal))
        if animate {
            state = .entering(at0: at0, at1: fxIdentity)
            acts.append(.land(0.0))
            acts.append(.run(target: 1.0, anim: entrance))
            if let fxEntrance {
                acts.append(.landFx(0))
                acts.append(.runFx(target: 1, anim: fxEntrance))
            }
            acts.append(.intent(seconds: max(entrance.curve.logicalDuration, fxEntrance?.curve.logicalDuration ?? 0)))
        } else {
            state = .present(at0: at0, at1: fxIdentity)
            acts.append(.landIfNeeded(1.0))
        }
        acts.append(.dirty)

    case let .revive(ins, entrance, p, override, fxEntrance):
        let effects = override ?? p
        let (old0, old1) = state.pair
        generation &+= 1
        var at0 = fxOf(ins)
        // Solve each endpoint from its own progress. On reversal both curves may
        // already have run, or just one may still be waiting for its delay.
        if p > 0.001 || effects > 0.001 {
            let cur = lerpFxSplit(old0, old1, p, effects)
            for k in 0..<9 {
                let progress = k == 0 || k == 6 ? effects : p
                guard progress > 0.001 else { continue }
                let q = max(1 - progress, 1e-3)
                fxSet(&at0, k, (fxAt(cur, k) - fxAt(fxIdentity, k) * progress) / q)
            }
            if effects > 0.001 {
                at0.9 = 0
                at0.10 = 1
            }
        }
        state = .entering(at0: at0, at1: fxIdentity)
        acts.append(.dirty)
        acts.append(.run(target: 1, anim: entrance))
        if let fxEntrance {
            acts.append(.ensureFx(effects))
            acts.append(.runFx(target: 1, anim: fxEntrance))
        }
        acts.append(.intent(seconds: max(entrance.curve.logicalDuration, fxEntrance?.curve.logicalDuration ?? 0)))

    case let .land(ins):
        generation &+= 1
        state = .present(at0: fxOf(ins), at1: fxIdentity)
        acts.append(.anchor(ins.anchor))
        acts.append(.reveal(ins.reveal))
        acts.append(.land(1.0))
        acts.append(.landFxIfTracked(1))
        acts.append(.dirty)

    case .appear:
        let (_, at1) = state.pair
        state = .present(at0: fxIdentity, at1: at1)
        acts.append(.land(1.0))
        acts.append(.landFxIfTracked(1))
        acts.append(.dirty)

    case let .fadeIn(entrance, fxEntrance, allowBlur):
        var (at0, at1) = state.pair
        if !allowBlur { at0.6 = 0; at1.6 = 0 }
        state = .entering(at0: at0, at1: at1)
        acts.append(.land(0.0))
        acts.append(.run(target: 1.0, anim: entrance))
        if let fxEntrance {
            acts.append(.landFx(0))
            acts.append(.runFx(target: 1, anim: fxEntrance))
        }
        acts.append(.dirty)

    case let .exit(rem, exitAnim, p, override, fxExit):
        if state.isExiting { return [] }
        let effects = override ?? p
        let (old0, old1) = state.pair
        let cur = lerpFxSplit(old0, old1, p, effects)
        let unplayed = p < 1e-3
        let unplayedFx = effects < 1e-3
        if unplayedFx && cur.0 < 1.0 / 512.0 {
            return [.unmount]
        }
        var target = fxOf(rem)
        generation &+= 1
        var new1 = fxIdentity
        for k in 0..<9 {
            let progress = k == 0 || k == 6 ? effects : p
            guard progress < 0.999 else { continue }
            let current = fxAt(cur, k)
            let start = fxAt(target, k)
            let solved = progress < 1e-3 ? current : start + (current - start) / progress
            fxSet(&new1, k, solved)
        }
        if effects < 0.999, !unplayedFx {
            target.9 = 0
            target.10 = 1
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
        if let fxExit {
            acts.append(unplayedFx ? .landFx(1) : .ensureFx(effects))
            acts.append(.runFx(target: 0, anim: fxExit))
        }
        acts.append(.intent(seconds: max(exitAnim.curve.logicalDuration, fxExit?.curve.logicalDuration ?? 0)))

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
