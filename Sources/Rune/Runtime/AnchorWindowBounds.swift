// crates/rune/src/runtime/anchor/layout.rs
import RuneMotion

extension Runtime {
    /// A hardware keyboard or a pan of the visual viewport can change the
    /// available overlay rectangle without changing the view's layout size.
    @discardableResult
    internal func requestAnchorRelayout() -> Bool {
        guard !anchorPaintOrder.targets.isEmpty || flatNodes.contains(where: { $0.el.anchor != nil }) else {
            return false
        }
        needsCommit = true
        pendingResizeRelayout = true
        commitWhyPending |= CommitWhy.relayout
        return true
    }

    func anchorWindowBounds() -> SIMD4<Float> {
        AnchorLayoutHelper.insetWindowBounds(viewport: viewport,
                                            windowSize: cxWindowSize(),
                                            visible: cxViewportMetrics().visible,
                                            safeArea: cxSettings.safeAreaInsets,
                                            keyboardInset: keyboardInset(), zoom: zoom())
    }
}

extension AnchorLayoutHelper {
    /// Insets use host points. The visible viewport has already been converted
    /// to view points. Overlapping keyboard and safe areas count only once.
    static func insetWindowBounds(viewport: Vec2, windowSize: Vec2, visible: SIMD4<Float>,
                                  safeArea: SIMD4<Float>, keyboardInset: Float,
                                  zoom: Float) -> SIMD4<Float> {
        func clean(_ x: Float) -> Float { x.isFinite && x > 0 ? x : 0 }
        let w = clean(viewport.x), h = clean(viewport.y)
        let k = zoom.isFinite && zoom > 1e-3 ? zoom : 1
        let left = min(w, clean(safeArea.w) / k)
        let top = min(h, clean(safeArea.x) / k)
        let right = max(left, w - clean(safeArea.y) / k)
        let bottom = max(top, h - max(clean(safeArea.z), clean(keyboardInset)) / k)
        guard visible != SIMD4(0, 0, clean(windowSize.x), clean(windowSize.y)) else {
            return [left, top, right, bottom]
        }
        let vx = min(w, clean(visible.x)), vy = min(h, clean(visible.y))
        let x = max(left, vx), y = max(top, vy)
        return [x, y, max(x, min(right, vx + clean(visible.z))), max(y, min(bottom, vy + clean(visible.w)))]
    }

    static func overlayBounds(_ anchor: Anchor, viewport: Vec2, windowBounds: SIMD4<Float>?,
                              boundary: MotionRect?) -> [Float] {
        var bounds = SIMD4<Float>(0, 0, max(0, viewport.x), max(0, viewport.y))
        if !anchor.backdrop, let windowBounds { bounds = windowBounds }
        guard let boundary else { return [bounds.x, bounds.y, bounds.z, bounds.w] }
        let left = min(bounds.z, max(bounds.x, boundary.left))
        let top = min(bounds.w, max(bounds.y, boundary.top))
        return [left, top, min(bounds.z, max(left, boundary.right)), min(bounds.w, max(top, boundary.bottom))]
    }
}
