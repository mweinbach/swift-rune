import RuneMotion

/// A recording samples a node before any child is emitted. This keeps a
/// parent's ink independent of descendants and excludes filtering aprons.
struct MotionGatePixelProbe {
    var exact: SIMD4<Float>
    var box: SIMD4<Float>
    var glyph: MotionGateGlyphProbe?

    init(exact: SIMD4<Float>, box: SIMD4<Float>, instances: [RenderInstance],
         glyphs: ArraySlice<(index: Int, normUV: SIMD4<Float>, texW: Float, texH: Float, page: UInt16, forceScaled: Bool)>,
         icon: Bool, masks: [SIMD3<Float>: Float], crops: [Int: SIMD2<Float>] = [:]) {
        self.exact = exact
        self.box = box
        var bounds = SIMD4<Float>(.infinity, .infinity, -.infinity, -.infinity)
        var origins: [SIMD2<Float>] = []
        for fix in glyphs where instances.indices.contains(fix.index) {
            let q = instances[fix.index]
            guard q.params.y == KIND_GLYPH else { continue }
            let phase = masks[SIMD3(fix.normUV.x, fix.normUV.y, Float(fix.page))]
            if icon && phase == 0 { continue }
            // Desktop glyph quads have whole-pixel origins. Their masks
            // carry the rest of the vertical displacement. Use the same
            // ink origin as the motion grid when a phase wraps at 1 px.
            var r = q.rect
            r.y += phase ?? 0
            if let crop = crops[fix.index] {
                r.y += crop.x
                r.w += crop.y - crop.x
            }
            bounds.x = min(bounds.x, r.x)
            bounds.y = min(bounds.y, r.y)
            bounds.z = max(bounds.z, r.x + r.z)
            bounds.w = max(bounds.w, r.y + r.w)
            origins.append(SIMD2(r.x, r.y))
        }
        if !origins.isEmpty { glyph = MotionGateGlyphProbe(bounds: bounds, origins: origins) }
    }
}

extension Runtime {
    /// The presented paint of each mounted or departing element, in draw order.
    public func paints() -> [MotionGateRecording.PaintKey: MotionGatePaint] {
        typealias Key = MotionGateRecording.PaintKey
        var nodes: [Key: FlatNode] = [:]
        for node in flatNodes { nodes[Key(path: node.path, exiting: false)] = node }
        for node in exitingSnapshots.values { nodes[Key(path: node.path, exiting: true)] = node }

        var paints: [Key: MotionGatePaint] = [:]
        // A lifted child may paint after siblings. Its inherited values still come from its layout parent.
        var ancestry: [(layerOpacity: Float, intent: UInt16, instant: Bool, group: Float, brightness: Float)] = []
        let groupHovered = makeGroupHoverPredicate()
        for node in flatNodes {
            let parent = node.parentIndex.flatMap { ancestry.indices.contains($0) ? ancestry[$0] : nil }
            let el = node.el
            let isGroup = el.opensHoverScope
            let group = isGroup
                ? liveStore.get(Self.hoverTrackId(node.nodeId), Self.hoverProp) ?? (groupHovered(node) ? 1 : 0)
                : parent?.group ?? 0
            ancestry.append((
                (parent?.layerOpacity ?? 1) * el.elLayerOpacity,
                (parent?.intent ?? 0) | (el.runtimeExtras[MotionGateExtraKey.motionIntent] as? UInt16 ?? 0),
                (parent?.instant ?? false) || el.hasInstantChanges || el.runtimeExtras[MotionGateExtraKey.instantChanges] as? Bool == true,
                group,
                paintBrightness(
                    nid: node.nodeId, el: el, parent: parent?.brightness ?? 1,
                    flatFocusWithin: el.focusWithinFlat && isFocusWithin(node.path),
                    hoverFrac: { liveStore.get(Self.hoverTrackId(node.nodeId), Self.hoverProp) ?? 0 }
                )
            ))
        }
        for (rank, e) in elements().enumerated() {
            let key = Key(path: e.path, exiting: e.exiting)
            guard let node = nodes[key], paints[key] == nil else { continue }
            let el = node.el
            let id = node.nodeId
            let parent = node.parentIndex.flatMap { ancestry.indices.contains($0) ? ancestry[$0] : nil }
            let alpha = el.elPaintAlpha * el.elLayerOpacity * (parent?.layerOpacity ?? 1)
            func live(_ target: BoundLiveProperty.Target) -> Color? {
                guard el.liveBindings.contains(where: { $0.target == target }) else { return nil }
                return presentedLiveColor(NodeId.hash("live:\(node.path):\(target)"))
            }
            func color(_ prop: Prop<MotionColor>, _ fallback: Color) -> Color {
                guard let value = scene.store.get(id, prop) else { return fallback }
                return value == fallback.motionColor ? fallback : Color(value)
            }

            let state = interactionPaint(node, group: parent?.group, hover: e.hover,
                                         pressed: e.press > 0, focused: e.focused,
                                         flatFocusWithin: el.focusWithinFlat && isFocusWithin(node.path))
            let replacement = state.fill(e.baseFill, el)
            var paint = MotionGatePaint()
            paint.colors[MotionGatePaint.cFill] = (e.effectiveFill ?? .transparent).scaleAlpha(alpha)
            let border = el.runtimeExtras[RenderExtrasKey.borderGradient] as? RenderBorderGradientSpec
            let width = border?.width ?? el.borderWidth
            if width > 0 {
                let rest = live(.borderColor) ?? color(Props.BORDER, border?.top ?? el.borderColor)
                paint.colors[MotionGatePaint.cBorder] = state.border(rest, el).color.scaleAlpha(alpha)
            }
            paint.pointer = SIMD2(max(state.hover, state.group), state.press)
            let paintsInk = el.plainText != nil || el.richSpans != nil || el.advanceInRun != nil
                || el.handlers.editLens != nil || el.iconPayload != nil
            if paintsInk {
                let fallback = e.textColor ?? cxSettings.viewDefaults.textForeground
                let ink = live(.textColor) ?? color(Props.TEXT_COLOR, el.textColor ?? fallback)
                paint.colors[MotionGatePaint.cText] = state.text(ink, el).scaleAlpha(alpha)
            }
            paint.sizes[MotionGatePaint.sRadius] = (state.radius(el) ?? e.radius) * e.scale
            paint.sizes[MotionGatePaint.sBorder] = width
            paint.sizes[MotionGatePaint.sBlur] = e.blur
            paint.sizes[MotionGatePaint.sBackdrop] = e.backdropBlur
            if let (index, sh) = presentedLoopShadows(for: id, authored: el.shadows).enumerated().first(where: { !$0.element.inset }) {
                let override = index == 0 && !el.shadows.isEmpty ? live(.shadowColor) : nil
                let presented = override.map { $0.scaleAlpha(shadowLoopAlpha(id, index)) } ?? sh.color
                paint.colors[MotionGatePaint.cShadow] = presented.scaleAlpha(alpha)
                paint.sizes[MotionGatePaint.sShadow] = sh.blur + abs(sh.spread) + max(abs(sh.x), abs(sh.y))
            }
            let stops: (Color, Color)?
            if let overlay = el.gradientOverlayStops, let first = overlay.first, let last = overlay.last {
                let end = overlay.count - 1
                stops = (color(radialStopProps[0], first.color), end < radialStopProps.count ? color(radialStopProps[end], last.color) : last.color)
            } else {
                switch el.gradient {
                case let .linear(top, bottom, _), let .radial(top, bottom): stops = (top, bottom)
                case nil: stops = nil
                }
            }
            if let (top, bottom) = stops {
                let opacity = alpha * replacement.gradientKeep
                paint.colors[MotionGatePaint.cGradient] = (live(.gradientTop) ?? top).scaleAlpha(opacity)
                paint.gradientEnd = (live(.gradientBottom) ?? bottom).scaleAlpha(opacity)
            }
            if let outline = el.elOutline, outline.width > 0 {
                paint.colors[MotionGatePaint.cOutline] = outline.color.scaleAlpha(alpha)
            } else if el.focusRingWidth > 0 {
                paint.colors[MotionGatePaint.cOutline] = el.focusRingColor ?? .transparent
            }
            // `paint_probe.rs`: the composed subtree brightness scales every probed colour.
            let effB = key.exiting ? 1 : nodeIndexById[id].flatMap { ancestry.indices.contains($0) ? ancestry[$0].brightness : nil } ?? 1
            if abs(effB - 1) > 1e-6 {
                for k in paint.colors.indices { paint.colors[k] = paint.colors[k].brightness(effB) }
                paint.gradientEnd = paint.gradientEnd.brightness(effB)
            }
            paint.effect = (el.runtimeExtras[RenderExtrasKey.effectSpec] as? RenderEffectSpec)?.data
            paint.image = el.pixelsPayload.map { ($0.id, $0.generation) }
            paint.rank = UInt32(rank)
            paint.intent = (parent?.intent ?? 0) | (el.runtimeExtras[MotionGateExtraKey.motionIntent] as? UInt16 ?? 0)
            paint.instant = (parent?.instant ?? false) || el.hasInstantChanges || el.runtimeExtras[MotionGateExtraKey.instantChanges] as? Bool == true
            paint.atOnce = MotionGatePaintUtils.atOnceBits(
                motion: el.runtimeExtras[MotionGateExtraKey.ownMotionNone] as? Bool ?? false,
                blur: el.blurMotionOverride.map { $0.animation.curve == .instant }
            )
            if let probe = motionPixelProbes[id] {
                paint.exactPx = probe.exact
                paint.boxPx = probe.box
                paint.glyphPx = probe.glyph
            }
            paints[key] = paint
        }
        return paints
    }
}
