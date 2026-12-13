import RuneMotion

public extension Props {
    static let HOVER_SCALE = Prop<Float>(id: PropId(105), propClass: .scale, name: "hover-scale")
    static let GROUP_SCALE = Prop<Float>(id: PropId(106), propClass: .scale, name: "group-scale")
}

extension Runtime {
    /// Compose with base, presence and live scale rather than replacing their lane.
    @inline(__always)
    func interactionScale(_ el: borrowing El<State>, id: NodeId) -> Float {
        let press = el.pressScaleFactor == nil ? 1 : pressScaleValue(for: id)
        return press * hoverAndGroupScale(el, id: id)
    }

    @inline(__always)
    func hoverAndGroupScale(_ el: borrowing El<State>, id: NodeId) -> Float {
        guard let cold = el._cold else { return 1 }
        let hover = cold.hoverScale == nil ? 1 : (scene.get(id, Props.HOVER_SCALE) ?? 1)
        let group = cold.groupScale == nil ? 1 : (scene.get(id, Props.GROUP_SCALE) ?? 1)
        return hover * group
    }

    /// Keep entries sparse. An inactive modifier has no track until its first activation.
    @discardableResult
    func setInteractionScale(
        _ id: NodeId, _ prop: Prop<Float>, factor: Float, active: Bool, snap: Bool, held: Bool,
        curves: (enter: Anim<Float>, exit: Anim<Float>)?
    ) -> Bool {
        let value = active ? factor : 1
        let current = scene.store.target(id, prop) ?? 1
        if snap {
            if value != 1 || scene.store.has(id, prop) { scene.set(id, prop, value) }
        } else {
            guard value != current, !held else { return false }
            if !scene.store.has(id, prop) { scene.set(id, prop, 1) }
            let anim = curves.map { active ? $0.enter : $0.exit }
                ?? Anim<Float>(curve: .spring(active ? MotionTokens.INSTANT : MotionTokens.INSTANT_EXIT))
            scene.store.set(id, prop, to: value, anim: anim, at: scene.now)
        }
        if active || value != current { interactionScaleTrackOwners.insert(id) }
        return current != value
    }

    func nearestHoverScope(above index: Int) -> Int? {
        var scope = flatNodes[index].parentIndex
        while let i = scope, flatNodes.indices.contains(i) {
            if flatNodes[i].el.opensHoverScope { return i }
            scope = flatNodes[i].parentIndex
        }
        return nil
    }

    func memberHoverFlip(_ node: borrowing FlatNode, at index: Int, _ context: HoverFlipContext)
        -> (on: Bool, allowed: Bool) {
        let scope = nearestHoverScope(above: index)
        let lit = scope.map { hoverFlip(flatNodes[$0], at: $0, context).on } ?? false
        let allowed = hoverAllowed(node)
        return (allowed && (lit || groupFocused(node)), allowed)
    }

    func scaleHoverInside(_ node: borrowing FlatNode, at index: Int, current: Float, _ context: HoverFlipContext) -> Bool {
        let pointer = pointerHovers(node, top: context.top)
        let keyboard = focusVisible && node.el._cold?.hoverGroupPointer != true &&
            (focusedPath == node.path || (node.el.isHoverGroup && isFocusWithin(node.path)))
        let shared = node.el.hoverGroupShare.map { context.shared.contains($0) } ?? false
        let inside = pointer || keyboard || shared
        let captured = context.captured == node.path &&
            (inputMachines.secondaryCapture.isHeld ? inside : pressedPointerInside)
        let shadowed = context.alone != index && (context.alonePath.map { Self.hoverHolds(outer: node.path, inner: $0) } ?? false)
        if !shared, let cap = context.captured, !Self.hoverHolds(outer: node.path, inner: cap) {
            guard pointer, current != 1, Self.hoverHolds(outer: cap, inner: node.path) else { return false }
        }
        return !shadowed && (inside || captured)
    }

    /// Hover scale has its own keyboard predicate and respects both disabled states.
    /// Group scale inherits its nearest scope's curves unless the member declares its own.
    func syncInteractionScales(at now: Double, context: HoverFlipContext, cut: Bool, held: Bool) -> Bool {
        if interactionScaleTrackOwners.isEmpty && layoutObservers.interactionScales.isEmpty { return false }
        if now > scene.now { scene.setTime(now) }
        var changed = false
        for id in interactionScaleTrackOwners {
            guard let i = nodeIndexById[id], scene.contains(id) else {
                if !scene.contains(id) { interactionScaleTrackOwners.remove(id) }
                continue
            }
            guard !subtreeExiting(i) else { continue }
            let cold = flatNodes[i].el._cold
            if cold?.hoverScale == nil && scene.store.has(id, Props.HOVER_SCALE) {
                scene.store.remove(id, Props.HOVER_SCALE)
                changed = true
            }
            if cold?.groupScale == nil && scene.store.has(id, Props.GROUP_SCALE) {
                scene.store.remove(id, Props.GROUP_SCALE)
                changed = true
            }
            if cold?.hoverScale == nil && cold?.groupScale == nil { interactionScaleTrackOwners.remove(id) }
        }
        let reduce = reducedMotion || cxSettings.hostReducedMotion
        var unseen: [Bool]?
        for i in layoutObservers.interactionScales {
            let node = flatNodes[i]
            let id = node.nodeId
            guard scene.contains(id), !subtreeExiting(i), let cold = node.el._cold else { continue }
            let enabled = !reduce && hoverAllowed(node) && !isNodeDisabled(i)
            if let factor = cold.hoverScale {
                let current = scene.store.target(id, Props.HOVER_SCALE) ?? 1
                let active = enabled && scaleHoverInside(node, at: i, current: current, context)
                let held = held && (active || !handCarries(i))
                let snap = cut || !enabled || (current != (active ? factor : 1) && !held &&
                    kitHooks.unseenPresence.drewNothing(at: i, nodes: flatNodes, cached: &unseen))
                if setInteractionScale(id, Props.HOVER_SCALE, factor: factor, active: active, snap: snap,
                                       held: held, curves: hoverCurvesById[id]) { changed = true }
            }
            if let factor = cold.groupScale {
                let scope = nearestHoverScope(above: i)
                let lit = scope.map { hoverFlip(flatNodes[$0], at: $0, context).on } ?? false
                let active = enabled && (lit || groupFocused(node))
                let curves = cold.groupMotionAnims ?? scope.flatMap { hoverCurvesById[flatNodes[$0].nodeId] }
                    ?? hoverCurvesById[id]
                let current = scene.store.target(id, Props.GROUP_SCALE) ?? 1
                let held = held && (active || !handCarries(i))
                let snap = cut || !enabled || (current != (active ? factor : 1) && !held &&
                    kitHooks.unseenPresence.drewNothing(at: i, nodes: flatNodes, cached: &unseen))
                if setInteractionScale(id, Props.GROUP_SCALE, factor: factor, active: active, snap: snap,
                                       held: held, curves: curves) { changed = true }
            }
        }
        return changed
    }

    /// Remove the scale about this node's pivot from the node's hit box and
    /// its unanchored descendants. Walk deepest first, so nested pivots still
    /// use their original presentation. Paint and reported geometry stay scaled.
    func restoreInteractionHitRects(_ geometry: inout FrameGeometry<HitGeometry>) {
        guard !interactionScaleTrackOwners.isEmpty else { return }
        for i in layoutObservers.interactionScales.reversed() {
            let node = flatNodes[i]
            guard let owner = geometry[node.path], !owner.isExiting else { continue }
            let k = hoverAndGroupScale(node.el, id: node.nodeId)
            guard k > 1e-5, abs(k - 1) > 1e-5 else { continue }
            let norm = node.anchorAttachNorm ?? node.el.origin
            let anchor = Vec2(owner.rect.left + owner.rect.width * norm.x, owner.rect.top + owner.rect.height * norm.y)
            func unscale(_ r: MotionRect) -> MotionRect {
                MotionRect(left: anchor.x + (r.left - anchor.x) / k, top: anchor.y + (r.top - anchor.y) / k,
                           right: anchor.x + (r.right - anchor.x) / k, bottom: anchor.y + (r.bottom - anchor.y) / k)
            }
            var j = i
            while j < flatNodes.count {
                let member = flatNodes[j]
                if j != i && (member.parentIndex ?? -1) < i { break }
                if j != i && member.el.anchor != nil {
                    let skip = j
                    j += 1
                    while j < flatNodes.count && (flatNodes[j].parentIndex ?? -1) >= skip { j += 1 }
                    continue
                }
                j += 1
                guard var hit = geometry[member.path], hit.turn == owner.turn else { continue }
                let wasOwnClip = hit.clipRect == hit.rect.expandedHorizontally(hit.textOutset)
                hit.rect = unscale(hit.rect)
                if wasOwnClip { hit.clipRect = hit.rect.expandedHorizontally(hit.textOutset) }
                geometry[member.path] = hit
                if var press = elSliceRenderState.pressRestingHitByPath[member.path] {
                    press.rect = unscale(press.rect)
                    elSliceRenderState.pressRestingHitByPath[member.path] = press
                }
            }
        }
    }
}
