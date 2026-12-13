import RuneMotion

extension El {
    /// A CSS box shadow, including its optional spread or inset.
    public consuming func boxShadow(_ shadow: Shadow) -> Self {
        self.shadow(shadow)
    }

    /// Cast a shadow from the painted alpha of this element and its children.
    /// Blur uses the CSS radius, twice the standard deviation in points.
    /// The first four slots share the ordinary shadow springs.
    public consuming func dropShadow(x: Float, y: Float, blur: Float, color: Color) -> Self {
        guard shadows.count < MAX_DROP_SHADOWS else { return self }
        var shape = Shadow(x: x, y: y, blur: blur, color: color)
        shape.alphaCast = true
        return shadow(shape)
    }

    @inline(__always)
    var hasAlphaCast: Bool { shadows.contains(where: \.isAlphaCast) }
}

extension Runtime {
    /// Receives the spring-resolved shadow list, including the frozen geometry
    /// of fading slots. The same list feeds the box path, which skips these
    /// entries. Opacity already belongs to the subtree inside the layer.
    func resolveDropShadows(_ shadows: [Shadow], authoredCount: Int,
                            liveShadowColor: Color?, paintStore: AnimationStore, node: NodeId,
                            layerInstance: UInt32, boxRect: SIMD4<Float>, scale: Float) -> LayerDropShadowDraw? {
        guard !shadows.isEmpty else { return nil }
        var entries: [DropShadowEntry] = []
        for (index, shadow) in shadows.enumerated() where shadow.isAlphaCast && !shadow.inset {
            var ink = shadow.color
            if index < authoredCount {
                if index == 0, let liveShadowColor {
                    ink = liveShadowColor
                } else if index < shadowColorProps.count, let current = paintStore.get(node, shadowColorProps[index]) {
                    ink = Color(current)
                }
                ink.a *= shadowLoopAlpha(node, index)
            }
            guard ink.a > 0 else { continue }
            entries.append(DropShadowEntry(offsetPx: SIMD2(shadow.x * scale, shadow.y * scale),
                                           sigmaPx: max(shadow.blur, 0) * scale * 0.5,
                                           color: premulSIMD4(ink, srgb: srgbBlend)))
            if entries.count == MAX_DROP_SHADOWS { break }
        }
        guard !entries.isEmpty else { return nil }
        return LayerDropShadowDraw(layerInstance: layerInstance, boxRect: boxRect, raw: entries)
    }
}
