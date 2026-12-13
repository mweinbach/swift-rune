import RuneMotion

/// Removing one shadow from a mounted element keeps its current, fixed
/// geometry until the colour spring at that slot finishes fading out.
struct RetreatingShadow {
    var slot: Int
    var shape: Shadow
}

extension Runtime {
    @inline(__always)
    func hasRetreatingShadows(_ id: NodeId) -> Bool {
        !retreatingShadows.isEmpty && retreatingShadows[id] != nil
    }

    /// Resolve the colour separately from geometry. Changing from inset to
    /// outer or swapping between box and alpha-cast shadows replaces a
    /// slot outright. A returning shadow of the same kind can
    /// pick up a running fade, including its current velocity.
    func commitShadowColor(
        _ id: NodeId, slot: Int, previous: Shadow?, priorFade: Shadow?,
        shadow: Shadow, isFresh: Bool, spring: Spring?
    ) {
        let prop = shadowColorProps[slot]
        let prior = previous ?? priorFade
        guard !isFresh, let spring, spring != .none,
              prior == nil || (prior?.inset == shadow.inset && prior?.isAlphaCast == shadow.isAlphaCast) else {
            scene.store.remove(id, prop)
            return
        }
        let target = shadow.color.motionColor
        if !scene.store.has(id, prop) {
            if let prior {
                guard prior.color != shadow.color else { return }
                scene.snap(id, prop, prior.color.motionColor)
            } else {
                guard shadow.color.a > 0 else { return }
                scene.snap(id, prop, shadow.color.alpha(0).motionColor)
            }
        }
        scene.animate(id, prop, to: target, spring: spring)
    }

    /// Freeze a removed shadow at its presented geometry before dropping
    /// the geometry track. Subsequent commits must not restart its fade.
    func retireShadow(
        _ id: NodeId, slot: Int, previous: Shadow, spring: Spring?
    ) -> RetreatingShadow? {
        let prop = shadowColorProps[slot]
        let moving = scene.store.isAnimating(id, prop)
        let color = moving ? (scene.store.get(id, prop).map(Color.init) ?? previous.color) : previous.color
        guard let spring, spring != .none, color.a > 0 || moving else {
            scene.store.remove(id, prop)
            return nil
        }
        var shape = previous
        let geom = Self.shadowGeomProp(slot)
        if liveStore.isAnimating(id, geom), let g = liveStore.get(id, geom) {
            shape.x = g.left
            shape.y = g.top
            shape.blur = max(0, g.right)
            shape.spread = g.bottom
        }
        shape.color = color.alpha(0)
        if !moving { scene.snap(id, prop, color.motionColor) }
        scene.animate(id, prop, to: shape.color.motionColor, spring: spring)
        return RetreatingShadow(slot: slot, shape: shape)
    }

    /// Release settled colour slots on the very frame they land. The view
    /// need not rebuild to retire the geometry or stop contributing bleed.
    func landShadowFades() {
        guard !retreatingShadows.isEmpty else { return }
        for (id, entries) in retreatingShadows {
            let mounted = scene.contains(id)
            guard !mounted || entries.contains(where: {
                !scene.store.isAnimating(id, shadowColorProps[$0.slot])
            }) else { continue }
            let remaining = entries.filter { entry in
                let prop = shadowColorProps[entry.slot]
                if mounted && scene.store.isAnimating(id, prop) { return true }
                scene.store.remove(id, prop)
                return false
            }
            retreatingShadows[id] = remaining.isEmpty ? nil : remaining
        }
    }

    func appendingRetreatingShadows(_ id: NodeId, to shadows: [Shadow]) -> [Shadow] {
        guard !retreatingShadows.isEmpty, let entries = retreatingShadows[id] else { return shadows }
        var result = shadows
        for entry in entries {
            let prop = shadowColorProps[entry.slot]
            if let color = scene.store.get(id, prop), color.a > 0 {
                var presented = entry.shape
                presented.color = Color(color)
                result.append(presented)
            }
        }
        return result
    }
}
