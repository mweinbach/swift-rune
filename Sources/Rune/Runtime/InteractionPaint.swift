import RuneMotion

extension El {
    /// A local hover paint is also the scope for descendants' group effects.
    /// Hover scale alone is a separate spatial track.
    var opensHoverScope: Bool {
        if (hoverBg?.a ?? 0) > 0 { return true }
        guard let cold = _cold else { return false }
        return cold.isHoverGroup || cold.hoverGroupShare != nil
            || cold.hoverFill != nil || cold.hoverBorder != nil || cold.hoverRadius != nil
            || tracksHoverBrightness
    }

    var usesGroupPaint: Bool {
        guard let cold = _cold else { return false }
        return cold.groupColor != nil || cold.groupFill != nil || cold.groupBorder != nil || cold.groupRadius != nil
    }
}

/// Paint-only state shared by the reference and native renderers. Resolve every stop
/// against the same group, pointer and press samples, including the release tail.
struct InteractionPaint {
    var group: Float = 0
    var hover: Float = 0
    var press: Float = 0
    var focused = false

    struct Replacement {
        var color: Color
        var weight: Float = 0

        mutating func replace(_ next: Color?, at t: Float) {
            guard t > 0, let next else { return }
            color = color.mixPremul(with: next, t: t)
            weight += (1 - weight) * t
        }

        var gradientKeep: Float { (1 - weight).clamped(to: 0...1) }
    }

    struct Box {
        var tracks: InteractionPaint
        var fill: Color
        var gradientKeep: Float
        var overlay: Color?
    }

    func box<S>(_ rest: Color, _ el: borrowing El<S>, highlight: Bool, srgb: Bool) -> Box {
        let replacement = fill(rest, el)
        let keep = replacement.gradientKeep
        var base = replacement.color
        var layeredOverlay: Color?
        if let tint = overlay(el, highlight: highlight, srgb: srgb) {
            let layered = el.surfacePayload != nil || el.gradient != nil
                || el.runtimeExtra(RenderExtrasKey.radialGradient) != nil
                || el.runtimeExtra(RenderExtrasKey.linearGradient) != nil
            if layered { layeredOverlay = tint }
            else { base = blendColorOver(bottom: base, top: tint, srgb: srgb) }
        }
        return Box(tracks: self, fill: base, gradientKeep: keep, overlay: layeredOverlay)
    }

    func fill<S>(_ rest: Color, _ el: borrowing El<S>) -> Replacement {
        var result = Replacement(color: rest)
        if let cold = el._cold {
            result.replace(cold.groupFill, at: group)
            result.replace(cold.hoverFill, at: hover)
            result.replace(cold.pressFill, at: press)
        }
        return result
    }

    func border<S>(_ rest: Color, _ el: borrowing El<S>) -> Replacement {
        var result = Replacement(color: rest)
        if let cold = el._cold {
            if focused, let ink = cold.focusBorderColor {
                return Replacement(color: ink, weight: 1)
            }
            result.replace(cold.groupBorder, at: group)
            result.replace(cold.hoverBorder, at: hover)
            result.replace(cold.pressBorder, at: press)
        }
        return result
    }

    func radius<S>(_ el: borrowing El<S>) -> Float? {
        if hover > 0, let r = el._cold?.hoverRadius { return r }
        return group > 0 ? el._cold?.groupRadius : nil
    }

    func text<S>(_ rest: Color, _ el: borrowing El<S>) -> Color {
        guard group > 0, let ink = el.groupColor else { return rest }
        return rest.mix(with: ink, t: group)
    }

    /// Tint overlays are composited above gradients. They never change replacement weights.
    func overlay<S>(_ el: borrowing El<S>, highlight: Bool, srgb: Bool) -> Color? {
        var over: Color?
        func apply(_ color: Color?, _ factor: Float) {
            guard factor > 0, let color, color.a > 0 else { return }
            let value = factor >= 1 ? color : color.scaleAlpha(factor)
            if let prev = over { over = blendColorOver(bottom: prev, top: value, srgb: srgb) }
            else { over = value }
        }
        if highlight { apply(el.focusHighlightColor, 1) }
        if focused { apply(el.focusFillColor, 1) }
        apply(el.hoverBg, hover)
        apply(el.pressBg, press)
        return over
    }
}

extension Runtime {
    /// Keyboard focus can light a group on a sibling via the nearest matching ancestor.
    /// Match full keys, never substrings of a component or a sibling key.
    func groupFocused(_ node: borrowing FlatNode) -> Bool {
        guard focusVisible, let focus = focusedPath else { return false }
        if Self.hoverHolds(outer: node.path, inner: focus) { return true }
        guard let key = node.el._cold?.groupFocusKey else { return false }
        var parent = node.parentIndex
        while let i = parent, flatNodes.indices.contains(i) {
            if flatNodes[i].key == key { return Self.hoverHolds(outer: flatNodes[i].path, inner: focus) }
            parent = flatNodes[i].parentIndex
        }
        return false
    }

    func groupPaintLit(_ node: borrowing FlatNode, inherited: Float? = nil) -> Float {
        if node.el._cold?.groupMotionAnims != nil {
            return (scene.get(node.nodeId, Props.GROUP_LIT) ?? 0).clamped(to: 0...1)
        }
        if groupFocused(node) { return 1 }
        if let inherited { return inherited.clamped(to: 0...1) }
        // Raised or dissolving nodes may paint outside the normal tree traversal.
        var parent = node.parentIndex
        while let i = parent, flatNodes.indices.contains(i) {
            if flatNodes[i].el.opensHoverScope {
                return (liveStore.get(Self.hoverTrackId(flatNodes[i].nodeId), Self.hoverProp) ?? 0).clamped(to: 0...1)
            }
            parent = flatNodes[i].parentIndex
        }
        return 0
    }

    func interactionPaint(_ node: borrowing FlatNode, group: Float? = nil, hover: Float,
                          pressed: Bool, focused: Bool, flatFocusWithin: Bool) -> InteractionPaint {
        let el = node.el
        let groupLit = el.usesGroupPaint ? groupPaintLit(node, inherited: group) : 0
        let p = (pressed || lastPressTargetById[node.nodeId] != nil)
            ? (liveStore.get(Self.pressTrackId(node.nodeId), Self.pressProp) ?? (pressed ? 1 : 0))
            : 0
        // A part may draw the focus fill or border of its nearest focusable owner.
        // Keep a nested control independent, just as for custom focus rings.
        var paintsFocus = focused && focusVisible
        if let cold = el._cold, cold.focusFillColor != nil || cold.focusBorderColor != nil {
            let forced = cxSettings.viewDefaults.forceFocusRings
            if forced || (!focused && focusVisible && focusedPath != nil) {
                paintsFocus = !node.effectiveInert && flatNodes.indices.contains(node.index)
                    && flatNodes[node.index].nodeId == node.nodeId
                    && ringOwnerFocused(node.index, forced: forced)
            }
        }
        return InteractionPaint(group: groupLit, hover: flatFocusWithin ? 0 : hover.clamped(to: 0...1),
                                press: p.clamped(to: 0...1), focused: paintsFocus)
    }
}
