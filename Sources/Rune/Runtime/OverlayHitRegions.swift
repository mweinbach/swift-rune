import RuneMotion

extension Runtime {
    /// Explicit overlay input regions from the last presentation. Edges are
    /// [left, top, right, bottom] in view points, before window zoom.
    public func hitRegions() -> [SIMD4<Float>] {
        var regions: [SIMD4<Float>] = []
        forEachOverlayRegion { rect in
            regions.append(SIMD4(rect.left, rect.top, rect.right, rect.bottom))
        }
        return regions
    }

    /// Explicit native input regions in logical window points, including zoom.
    public func overlayInteractiveRegions() -> [MotionRect] {
        let scale = zoom()
        var regions: [MotionRect] = []
        forEachOverlayRegion { regions.append(scale == 1 ? $0 : $0.scaled(by: scale)) }
        return regions
    }

    private func forEachOverlayRegion(_ visit: (MotionRect) -> Void) {
        // The presenter can move a layer without committing a new layout.
        // Its projected clips and paint order also handle nested viewports,
        // raised children, and fallbacks that have no retained instance span.
        syncRetainedHitsForInput()
        for index in 0..<paintOrderCount {
            let path = paintOrderPath(at: index)
            // Modal isolation suppresses in-window hits on the panel, but
            // the compositor must still route its outside click to the
            // overlay. Authored inertness includes hidden ancestors.
            guard let slot = nodeByPath[path], flatNodes.indices.contains(slot),
                  flatNodes[slot].el.explicitHit, !flatNodes[slot].authoredInert,
                  let hit = hitGeometryByPath[path], acceptsPointer(slot, geometry: hit, at: nil) else { continue }
            var rect = intersectRects(hit.rect.expandedHorizontally(hit.textOutset), hit.clipRect)
            guard rect.width > 0 && rect.height > 0 else { continue }
            if let turn = hit.turn {
                guard !turn.isSingular else { continue }
                rect = turn.bbox(rect)
            }
            rect = intersectRects(rect, hit.outerClip)
            if rect.width > 0 && rect.height > 0 { visit(rect) }
        }
    }
}
