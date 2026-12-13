import RuneMotion

/// A painted surface above a named element, in the coordinates returned by
/// Runtime.presented. The box includes the visible part of the surface even
/// where it extends beyond the queried element.
public struct Occluder: Sendable, Equatable {
    /// Visible x, y, width and height in view points.
    public let rect: [Float]
    /// Corner radii from top left clockwise. Clipped corners become square.
    public let radii: [Float]
    /// Effective opacity, including all enclosing layers.
    public let alpha: Float
    /// The composited uniform fill, or nil for a non-uniform surface.
    public let color: Color?

    public func isOpaque() -> Bool { alpha >= 0.999 }

    internal var bounds: MotionRect { .fromXYWH(rect[0], rect[1], rect[2], rect[3]) }

    internal init(box: MotionRect, radii: [Float], alpha: Float, color: Color?) {
        rect = LayoutReadConstants.rectArray(box)
        self.radii = radii
        self.alpha = alpha
        self.color = color?.alpha(alpha)
    }

    func clipped(to viewport: MotionRect) -> Self? {
        let shown = intersectRects(bounds, viewport)
        guard shown.width > 0, shown.height > 0 else { return nil }
        return Self(box: shown, radii: Self.clipRadii(radii, box: bounds, shown: shown), alpha: alpha, color: color)
    }

    func faded(by opacity: Float) -> Self? {
        let value = (alpha * opacity).clamped(to: 0...1)
        guard value.isFinite && value > 0.0005 else { return nil }
        return Self(box: bounds, radii: radii, alpha: value, color: color)
    }

    static func clipRadii(_ raw: [Float], box: MotionRect, shown: MotionRect) -> [Float] {
        let l = shown.left > box.left + 0.01
        let t = shown.top > box.top + 0.01
        let r = shown.right < box.right - 0.01
        let b = shown.bottom < box.bottom - 0.01
        let limit = max(0, min(shown.width, shown.height) * 0.5)
        return [l || t, r || t, r || b, l || b].enumerated().map { index, clip in
            clip || !raw[index].isFinite ? 0 : min(limit, abs(raw[index]))
        }
    }

    /// Is the entire inner shape contained by the rounded outer surface?
    /// Rectangular containment alone misses a corner poking through a curve.
    static func contains(_ outer: MotionRect, radii: [Float], inner: MotionRect, innerRadii: [Float]) -> Bool {
        let l = inner.left - outer.left
        let t = inner.top - outer.top
        let r = outer.right - inner.right
        let b = outer.bottom - inner.bottom
        guard min(l, t, r, b) >= -1e-4 else { return false }
        func corner(_ index: Int, _ x: Float, _ y: Float) -> Bool {
            let radius = radii[index]
            if radius <= 0 || x >= radius || y >= radius { return true }
            let d = max(0, radius - max(0, innerRadii[index]))
            let dx = max(0, d - max(0, x))
            let dy = max(0, d - max(0, y))
            return dx * dx + dy * dy <= d * d + 1e-4
        }
        return corner(0, l, t) && corner(1, r, t) && corner(2, r, b) && corner(3, l, b)
    }
}

private struct VisibleSurfaces {
    var target: MotionRect?
    private var covers: [(MotionRect, [Float])] = []
    private(set) var result: [Occluder] = []

    init(over target: MotionRect?) { self.target = target }

    mutating func append(_ surface: Occluder, coversWith radii: [Float]?) {
        let rect = surface.bounds
        if let target, rect.right <= target.left || rect.left >= target.right
            || rect.bottom <= target.top || rect.top >= target.bottom { return }
        for (box, corners) in covers where Occluder.contains(box, radii: corners, inner: rect, innerRadii: surface.radii) {
            return
        }
        if let radii, covers.count < 64 { covers.append((rect, radii)) }
        result.append(surface)
    }
}

extension Runtime {
    /// Returns surfaces overlapping the target, in paint order. An opaque
    /// panel hides paint wholly contained in it, including its own controls.
    /// Text, borders and shadows alone are excluded.
    public func drawnAbove(_ key: String) -> [Occluder] {
        guard !key.isEmpty, viewport.x.isFinite, viewport.y.isFinite, viewport.x > 0, viewport.y > 0 else { return [] }
        syncRetainedHitsForInput()
        let viewport = MotionRect.fromXYWH(0, 0, viewport.x, viewport.y)
        let reports = surfacePaintOrder()
        guard let target = reports.firstIndex(where: {
            selectsElementSelector(key, path: $0.path, key: $0.key)
                && (nodeByPath[$0.path] != nil || $0.exiting)
        }), let visible = visibleBox(reports[target], in: viewport) else { return [] }
        return drawnAbove(reports, target: target, visible: visible, viewport: viewport)
    }

    /// Resolve unkeyed native views by their mounted node. The supplied
    /// visible bounds are edges in view points, after clipping and transforms.
    internal func drawnAboveNode(_ targetIndex: Int, _ targetVisible: SIMD4<Float>) -> [Occluder] {
        let v = targetVisible
        guard flatNodes.indices.contains(targetIndex), viewport.x.isFinite, viewport.y.isFinite,
              viewport.x > 0, viewport.y > 0, v.x.isFinite, v.y.isFinite, v.z.isFinite, v.w.isFinite,
              v.z > v.x, v.w > v.y else { return [] }
        syncRetainedHitsForInput()
        let reports = surfacePaintOrder()
        let path = flatNodes[targetIndex].path
        guard let target = reports.firstIndex(where: { !$0.exiting && $0.path == path }) else { return [] }
        return drawnAbove(reports, target: target, visible: .fromXYWH(v.x, v.y, v.z - v.x, v.w - v.y),
                          viewport: .fromXYWH(0, 0, viewport.x, viewport.y))
    }

    private func drawnAbove(_ reports: [ElementInfo], target: Int, visible: MotionRect,
                            viewport: MotionRect) -> [Occluder] {
        var surfaces = VisibleSurfaces(over: visible)
        collectSurfaces(reports, above: target, in: viewport, into: &surfaces)
        for raw in helpState.drawnOccluders + appDragState.previewOccluders {
            guard let surface = raw.clipped(to: viewport) else { continue }
            surfaces.append(surface, coversWith: surface.isOpaque() ? surface.radii : nil)
        }
        return surfaces.result
    }

    internal func previewSurfaces(opacity: Float) -> [Occluder] {
        guard opacity.isFinite, opacity > 0.001 else { return [] }
        let window = MotionRect.fromXYWH(0, 0, viewport.x, viewport.y)
        var surfaces = VisibleSurfaces(over: nil)
        collectSurfaces(surfacePaintOrder(), above: nil, in: window, into: &surfaces)
        return surfaces.result.compactMap { $0.faded(by: min(1, opacity)) }
    }

    /// Inspection restores parent-child order for raised and anchored subtrees.
    /// The paint stream keeps those subtrees at the height where they were drawn.
    private func surfacePaintOrder() -> [ElementInfo] {
        let paths = paintOrderPaths
        let reports = elements()
        guard !paths.isEmpty, !paths.elementsEqual(reports.lazy.map(\.path)) else { return reports }
        var indices: [String: [Int]] = [:]
        for index in reports.indices.reversed() {
            indices[reports[index].path, default: []].append(index)
        }
        return paths.compactMap { path in
            guard let index = indices[path]?.popLast() else { return nil }
            return reports[index]
        }
    }

    private func visibleBox(_ report: ElementInfo, in viewport: MotionRect) -> MotionRect? {
        let v = report.visible
        guard v.count >= 4, v.allSatisfy(\.isFinite), v[2] > 0, v[3] > 0 else { return nil }
        let bounds = intersectRects(.fromXYWH(v[0], v[1], v[2], v[3]), viewport)
        return bounds.width > 0 && bounds.height > 0 ? bounds : nil
    }

    private func collectSurfaces(
        _ reports: [ElementInfo], above target: Int?, in viewport: MotionRect, into surfaces: inout VisibleSurfaces
    ) {
        let skip = target.map { reports[$0].path + "/" }
        let start = target.map { $0 + 1 } ?? 0
        for i in start..<reports.count {
            let info = reports[i]
            if let skip, info.path.hasPrefix(skip) { continue }
            guard let shown = visibleBox(info, in: viewport) else { continue }
            let node: FlatNode
            if info.exiting, let exiting = exitingSnapshots.values.first(where: { $0.path == info.path }) {
                node = exiting
            } else if let index = nodeByPath[info.path], flatNodes.indices.contains(index) {
                node = flatNodes[index]
            } else { continue }
            let el = node.el
            let opacity = (info.opacity * info.layerOpacity * el.elPaintAlpha).clamped(to: 0...1)
            guard opacity.isFinite, opacity > 0.001 else { continue }
            let paint = interactionPaint(node, hover: info.hover, pressed: info.press > 0,
                                         focused: info.focused, flatFocusWithin: el.focusWithinFlat && isFocusWithin(node.path))
            guard let resolved = occludingFill(node, report: info, paint: paint, opacity: opacity) else { continue }
            let turned = hitGeometryByPath[node.path]?.turn != nil
            let raw = info.rect
            guard raw.count >= 4 else { continue }
            let full = MotionRect.fromXYWH(raw[0], raw[1], raw[2], raw[3])
            var radii = [Float](repeating: 0, count: 4)
            if !turned {
                let corners = paint.radius(el).map { Array(repeating: $0, count: 4) } ?? info.cornerRadii
                radii = Occluder.clipRadii(corners.map { $0 * info.scale }, box: full, shown: shown)
            }
            let surface = Occluder(box: shown, radii: radii, alpha: resolved.alpha, color: resolved.color)
            let clip = el.runtimeExtra(RenderExtrasKey.clipSpec) as? RenderClipSpec
            let noFade = node.parentIndex.map {
                !flatNodes.indices.contains($0) || flatNodes[$0].el.clipFade == nil
            } ?? true
            let solid = resolved.solid && !turned && el.slant == 0 && clip?.cutoutCircle == nil
                && (el._cold?.cutoutCircles?.isEmpty ?? true) && el.mask == nil && el.motionBlur == nil && !el.hasAlphaCast
                && el.blendMode == .normal && info.blur <= 0 && noFade && !info.inGrowingRow
            var cover: [Float]?
            if solid {
                if el.runtimeExtra(RenderExtrasKey.continuousCorners) as? Bool == true {
                    let half = min(shown.width, shown.height) * 0.5
                    cover = radii.map { min(half, $0 * 1.53) }
                } else { cover = radii }
            }
            surfaces.append(surface, coversWith: cover)
        }
    }

    private func occludingFill(
        _ node: FlatNode, report: ElementInfo, paint: InteractionPaint, opacity: Float
    ) -> (alpha: Float, color: Color?, solid: Bool)? {
        let el = node.el
        let uniform = report.effectiveFill ?? .transparent
        let alpha = uniform.a * opacity
        let replacement = paint.fill(report.baseFill, el)
        let keep = replacement.gradientKeep
        var low = replacement.color.a.clamped(to: 0...1)
        var high = low
        var varying = false
        func over(_ top: Float, _ bottom: Float) -> Float { top + bottom * (1 - top) }
        func addGradient(_ amounts: [Float]) {
            guard let lo = amounts.min(), let hi = amounts.max(), hi * keep * opacity > 0.0005 else { return }
            varying = true
            low = over((lo * keep).clamped(to: 0...1), low)
            high = over((hi * keep).clamped(to: 0...1), high)
        }
        if let stops = el.gradientOverlayStops {
            addGradient(stops.enumerated().map { i, stop in
                guard i < radialStopProps.count else { return stop.color.a }
                return scene.get(node.nodeId, radialStopProps[i]).map { Color($0).a } ?? stop.color.a
            })
        } else if let gradient = el.gradient {
            switch gradient {
            case let .linear(top, bottom, _), let .radial(top, bottom):
                func value(_ target: BoundLiveProperty.Target, _ base: Color) -> Float {
                    guard el.liveBindings.contains(where: { $0.target == target }) else { return base.a }
                    return presentedLiveColor(NodeId.hash("live:\(node.path):\(target)"))?.a ?? base.a
                }
                addGradient([value(.gradientTop, top), value(.gradientBottom, bottom)])
            }
        }
        if varying {
            let active = (report.focused && (focusVisible || (el.focusHighlightColor != nil && hoveredHighlightActive)))
                || isHighlightedMenuNode(node, isFocused: report.focused)
            if let tint = paint.overlay(el, highlight: active, srgb: srgbBlend) {
                low = over(tint.a, low)
                high = over(tint.a, high)
            }
        }
        let solid = alpha >= 0.999 || (varying && low * opacity >= 0.999)
        if el.pixelsPayload != nil || el.imagePayload != nil {
            let tint = el._cold?.pixelsTint?.a ?? 1
            if tint * opacity > 0.0005 {
                varying = true
                high = over(tint, high)
                low = high
            }
        }
        if el.surfacePayload != nil || el._cold?.webImageUrl != nil || el.elementShader != nil
            || el.mask != nil || el.motionBlur != nil || el.hasAlphaCast || el.terminalGridPayload != nil
            || el.blendMode != .normal || el.runtimeExtra(RenderExtrasKey.effectSpec) != nil {
            varying = true
            low = 1
            high = 1
        }
        if varying {
            let value = low >= 0.999 ? opacity : (low + high) * 0.5 * opacity
            return value > 0.0005 ? (value, nil, solid) : nil
        }
        if alpha > 0.0005 { return (alpha, uniform, solid) }
        if report.backdropBlur > 0 || el.attachedSystemMaterial != nil { return (opacity, nil, false) }
        return nil
    }
}
