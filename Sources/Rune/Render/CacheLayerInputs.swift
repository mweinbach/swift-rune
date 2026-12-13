// crates/rune/src/runtime/paint/cache_layer.rs
import RuneMotion

/// Inputs that can affect the contents of a cache between commits. A live
/// branch can't open a layer. A checked branch may keep the raster, but must
/// compare the newly painted content before borrowing it (including on zoom).
struct CacheLayerInputs {
    var live = false
    var checkContent = false
    /// The bitmap is reusable for a pan, but scaling it would also scale
    /// descendant labels and strokes explicitly kept in screen units.
    var screenUnits = false
    var hash: UInt64 = 0

    /// Give each field its own domain and include the owner even for zero
    /// values. Folding in draw order distinguishes equal revisions on adjacent
    /// siblings and avoids the cancellation of identical child contributions.
    mutating func include(_ node: NodeId, _ tag: Field, _ value: UInt64) {
        hash = (hash ^ UInt64(tag.rawValue)) &* 0x100000001b3
        hash = (hash ^ node.rawValue) &* 0x100000001b3
        hash = (hash ^ value) &* 0x100000001b3
    }

    enum Field: UInt8 {
        case focus, hover, press, linkHover, linkPress, linkFocus
        case selection, windowFocus, mark, scroll, held, pinned, inputScroll
        case material, group, opacity, highlight, position, brightness, rotate
        case ownerFocus, pressTint, screenUnits, conicAngle, dashPhase
    }

    mutating func includeRange(_ node: NodeId, _ field: Field, _ range: Range<Int>) {
        include(node, field, UInt64(truncatingIfNeeded: range.lowerBound))
        include(node, field, UInt64(truncatingIfNeeded: range.upperBound))
    }

    mutating func includeFloat(_ node: NodeId, _ field: Field, _ value: Float) {
        include(node, field, value == 0 ? 0 : UInt64(value.bitPattern))
    }
}

extension Runtime {
    /// Sample once on the first cached layer of a paint. An app can change
    /// the icon registry or font policy independently of a view commit.
    func cacheEnvironmentHash() -> UInt64 {
        var h = Hasher()
        h.combine(liveLayoutGeneration)
        h.combine(cxSettings.viewDefaults.forceFocusRings)
        let ring = defaultFocusRingOutline
        h.combine(ring.width)
        h.combine(ring.offset)
        h.combine(ring.color)
        h.combine(textSystem.smoothing.rawValue)
        h.combine(textSystem.currentFontEpoch)
        h.combine(IconSwapRegistry.swapGeneration)
        h.combine(cxSettings.systemReducedTransparency)
        h.combine(invertColors())
        h.combine(systemAccent().selection(dark: systemDark))
        h.combine(systemDark)
        return UInt64(bitPattern: Int64(h.finalize()))
    }

    /// A ring can belong to a wrapper, a child of the focused element, or a
    /// named sibling. Resolve the same owner as paint instead of hashing the
    /// focus path into every unrelated cache in the window.
    private func cacheFocusMask(_ n: borrowing FlatNode, _ el: borrowing El<State>, focused: Bool) -> UInt64 {
        guard !n.effectiveInert else { return 0 }
        let forced = cxSettings.viewDefaults.forceFocusRings
        guard focusedPath != nil || forced else { return 0 }
        var mask: UInt64 = 0
        if (forced || focused || el.drawsCustomFocusRing || el.focusWithinRing != nil),
           !hasActiveTextLinks(el),
           nodeFocusRing(el, at: n.index, path: n.path, focused: focused, forced: forced,
                         fallback: defaultFocusRingOutline) != nil {
            mask |= 1
        }
        if focused {
            mask |= 2
            if focusVisible { mask |= 4 }
        }
        if el.focusWithinFlat && isFocusWithin(n.path) { mask |= 8 }
        return mask
    }

    func sampleCacheInputs(
        _ inputs: inout CacheLayerInputs, node n: borrowing FlatNode, el: borrowing El<State>,
        descendant: Bool, tracksMaterials: Bool, reducedTransparency: Bool,
        selection: Range<Int>?, marks: [SelectionMark]?
    ) {
        let id = n.nodeId
        // Backdrop blur on the owner is emitted outside its cached layer.
        // Descendant blur and shadows which cut holes in a blur read through
        // the raster and must instead be painted with the current backdrop.
        if n.isSticky || el.anchor != nil || (descendant && (el.isRaised || el._cold?.clipInScrollEnabled == true))
            || el.backdropBlur > 0 && !reducedTransparency
                && (descendant || !el.shadows.isEmpty || hasRetreatingShadows(id)) {
            inputs.live = true
            return
        }
        if !growthRows.isEmpty,
           growthRows[(el.foldGlideSpec == nil ? "growth:" : "fold:") + n.path]?.track.moving == true {
            inputs.live = true
            return
        }
        if wordRevealStore.phases[id]?.isFading == true || el.advanceInRun != nil
            || slice2State.scrollSlacks[n.path].map({ $0.height != 0 }) == true {
            inputs.live = true
            return
        }
        if let bindings = el._cold?.liveBindings {
            for b in bindings where b.target == .conicAngle || b.target == .dashPhase {
                let key = LiveKey(path: n.path, target: b.target).id
                let conic = b.target == .conicAngle
                let prop = conic ? Props.CONIC_ANGLE : Props.DASH_PHASE
                if liveStore.isMoving(key, prop) || isLinearTweenActive(b.source) {
                    inputs.live = true
                    return
                }
                inputs.includeFloat(id, conic ? .conicAngle : .dashPhase, liveStore.get(key, prop) ?? b.peekF32() ?? 0)
            }
        }
        if el.isSecure || el.inheritsSecureText || el.pixelsPayload != nil || el.surfacePayload != nil || el._cold?.nativeView != nil
            || el._cold?.webImageUrl != nil || el.runtimeExtra(RenderExtrasKey.effectSpec) != nil
            || el.pillChips.contains(where: { $0.pillPixels != nil || $0.inlineImage != nil || $0.bareImage != nil })
            || (el.elementShader.map { $0.usesClock || $0.hasLive || $0.hasTextures } ?? false) {
            inputs.live = true
            return
        }
        let focused = focusedPath == n.path
        if let lens = el.handlers.editLens, focused || lens.get(state).isSecure
            || (flightLaunches?.placeholderAlpha(id, now: lastScaledAnimNow, reduced: reducedMotion) ?? 1) < 1 {
            inputs.live = true
            return
        }
        if caretBlinkMachine.isTargetNode(id) {
            inputs.live = true
            return
        }
        if el.runtimeExtra("systemMaterial") != nil {
            if tracksMaterials { inputs.live = true; return }
            inputs.include(id, .material, systemDark ? 1 : 0)
        }

        // Swift can also update these payloads between commits. A full comparison
        // keeps the atlas, link hit boxes and edit geometry in sync with paint.
        if el.liveText != nil || browseFocusPath == n.path || el.hasEditLens || el.imagePayload != nil
            || el.terminalGridPayload != nil || el._cold?.positionedTextPayload != nil
            || el.elementShader != nil || el._cold?.retainedLayerSpec != nil
            || nodeTextLayouts[id]?.box.paragraphs?.waiting == true {
            inputs.checkContent = true
        }
        if n.screenScale.any || el.isScreenBox {
            inputs.screenUnits = true
            inputs.include(id, .screenUnits,
                (n.screenScale.nonScalingStrokes ? 1 : 0) | (n.screenScale.screenText ? 2 : 0) | (el.isScreenBox ? 4 : 0))
        }
        let mask = cacheFocusMask(n, el, focused: focused)
        if mask != 0 { inputs.include(id, .focus, mask) }
        if hasActiveTextLinks(el) {
            inputs.checkContent = true
            if hoveredPath == n.path, let hover = hoveredLink, hover.path == n.path {
                inputs.include(id, .linkHover, UInt64(truncatingIfNeeded: hover.linkIndex))
            }
            if let pressed = activeLinkPress(on: n.path) {
                inputs.include(id, .linkPress, UInt64(truncatingIfNeeded: pressed))
            }
            if focused && focusVisible {
                inputs.include(id, .linkFocus, UInt64(truncatingIfNeeded: focusedLinkIndex ?? 0))
            }
        }
        if let selection {
            inputs.includeRange(id, .selection, selection)
            inputs.include(id, .windowFocus, caretWindowFocused ? 1 : 0)
        }
        if let marks, let content = n.el.markableDisplayedText {
            for mark in marks where mark.matches(content) {
                inputs.includeRange(id, .mark, mark.range)
            }
        }
        if let scroll = scrollOffsets[n.path] {
            inputs.includeFloat(id, .scroll, scroll.x)
            inputs.includeFloat(id, .scroll, scroll.y)
            if let extra = slice2State.scrollExtraYByPath[n.path] { inputs.includeFloat(id, .scroll, extra) }
            if slice2State.scrollHeldByPath[n.path] == true { inputs.include(id, .held, 1) }
            if wasPinnedToBottom.contains(n.path) { inputs.include(id, .pinned, 1) }
        }
        if let off = inputMachines.inputScroll[n.path] { inputs.includeFloat(id, .inputScroll, off) }
    }
}
