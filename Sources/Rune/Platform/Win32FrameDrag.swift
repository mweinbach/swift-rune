import RuneMotion
#if os(Windows)
import CRuneWin32
#endif

/// An ordered caption mask for WM_NCHITTEST. The native window retains
/// these values in window points and converts the cursor at its current DPI.
struct Win32DragHit: Equatable {
    var rect: SIMD4<Float>
    var drag: Bool
}

struct Win32DragHitSync {
    private struct Basis: Equatable {
        var commits, dragHitGeneration: UInt64
        var zoom, scale, width, height: UInt32
        var suppressed: Bool
    }
    private var published: Basis?

    mutating func needsUpdate(commits: UInt64, dragHitGeneration: UInt64, zoom: Float,
                              scale: Float, viewport: Vec2, suppressed: Bool) -> Bool {
        let next = Basis(commits: commits, dragHitGeneration: dragHitGeneration,
                         zoom: zoom.bitPattern, scale: scale.bitPattern,
                         width: viewport.x.bitPattern, height: viewport.y.bitPattern,
                         suppressed: suppressed)
        guard published != next else { return false }
        published = next
        return true
    }

    /// Return nil for an unchanged basis and an empty list to clear the native mask.
    mutating func update<State>(_ runtime: Runtime<State>) -> [Win32DragHit]? {
        let suppressed = runtime.isFullScreen() || runtime.activeModalPath != nil
        if !suppressed && !runtime.layoutObservers.windowDragNodes.isEmpty {
            runtime.syncRetainedHitsForInput()
        }
        guard needsUpdate(commits: runtime.commitCount, dragHitGeneration: runtime.interactionFrame.dragHitGen,
                          zoom: runtime.zoom(), scale: runtime.windowScale(),
                          viewport: runtime.viewport, suppressed: suppressed) else { return nil }
        return suppressed ? [] : runtime.windowDragHits()
    }

    #if os(Windows)
    mutating func publish<State>(_ runtime: Runtime<State>, to window: OpaquePointer) {
        guard let hits = update(runtime) else { return }
        let native = hits.map {
            RuneWinDragHit(left: $0.rect.x, top: $0.rect.y, right: $0.rect.z,
                           bottom: $0.rect.w, drag: $0.drag ? 1 : 0)
        }
        if native.withUnsafeBufferPointer({ rune_win_set_drag_hits(window, $0.baseAddress, $0.count) }) == 0 {
            published = nil
        }
    }
    #endif
}

extension Runtime {
    /// Native caption handling consumes the entire mouse sequence. Any handler
    /// that needs those client messages therefore disqualifies this region.
    private func win32BareDragRegion(_ index: Int) -> Bool {
        let el = flatNodes[index].el
        guard el.isWindowDrag, !el.noWindowDrag, el._cold?.windowResizeEdge == nil else { return false }
        let h = el.handlers
        return h.onClick == nil && h.onClickPress == nil && h.onDoubleClick == nil &&
            h.onPointerDown == nil && h.onDrag == nil && h.dragOut == nil &&
            el.attachedDragOutItem == nil && el.runtimeExtra("dragOut") == nil &&
            h.onSecondaryClick == nil && h.onMiddlePress == nil && h.onHover == nil &&
            h.onHoverChange == nil && h.onPointerMove == nil && h.gestureArenaSetup == nil &&
            textboxInput(index) == nil
    }

    /// Return frontmost-first regions. Include only controls, help and resize
    /// handles that can mask a bare region, excluding ordinary title text.
    func windowDragHits() -> [Win32DragHit] {
        guard activeModalPath == nil, !layoutObservers.windowDragNodes.isEmpty else { return [] }
        syncRetainedHitsForInput()
        let k = zoom()
        func shown(_ index: Int) -> HitGeometry? {
            guard flatNodes.indices.contains(index) else { return nil }
            let node = flatNodes[index]
            guard !node.isHidden, !node.effectiveInert,
                  let hit = hitGeometryByPath[node.path], !hit.isExiting, hit.opacity > 0.001 else { return nil }
            return hit
        }
        func bounds(_ hit: HitGeometry, _ rect: MotionRect) -> SIMD4<Float>? {
            let inner = intersectRects(rect, hit.clipRect)
            guard inner.width > 0, inner.height > 0, hit.turn?.isSingular != true else { return nil }
            let box = intersectRects(hit.turn?.bbox(inner) ?? inner, hit.outerClip)
            guard box.width > 0, box.height > 0 else { return nil }
            return SIMD4(box.left, box.top, box.right, box.bottom) * k
        }
        var union = SIMD4<Float>(.infinity, .infinity, -.infinity, -.infinity)
        var base: Int?
        for i in layoutObservers.windowDragNodes {
            guard let hit = shown(i), win32BareDragRegion(i), let box = bounds(hit, hit.rect) else { continue }
            base = min(base ?? .max, hit.paintOrder)
            union.x = min(union.x, box.x)
            union.y = min(union.y, box.y)
            union.z = max(union.z, box.z)
            union.w = max(union.w, box.w)
        }
        guard let base else { return [] }
        func intersects(_ rect: SIMD4<Float>) -> Bool {
            rect.x < union.z && rect.z > union.x && rect.y < union.w && rect.w > union.y
        }
        var hits: [(order: Int, hit: Win32DragHit)] = []
        for i in layoutObservers.interactionNodes {
            guard let hit = shown(i), hit.paintOrder >= base else { continue }
            let el = flatNodes[i].el
            guard hit.isInteractiveBlocker || el.isWindowDrag || el.noWindowDrag ||
                    el._cold?.windowResizeEdge != nil || el.isSelectable || el.focusable || el.hasEditLens ||
                    el._cold?.imageMenu != nil || el.hasAuthoredHandlers else { continue }
            guard let area = bounds(hit, hit.rect.expandedHorizontally(hit.textOutset)), intersects(area) else { continue }
            hits.append((hit.paintOrder, .init(rect: area, drag: win32BareDragRegion(i))))
        }
        for help in helpState.hits where !help.text.isEmpty {
            guard let i = nodeByPath[help.path], let hit = shown(i), hit.paintOrder >= base,
                  !win32BareDragRegion(i) else { continue }
            let r = MotionRect(left: help.rect.x, top: help.rect.y, right: help.rect.z, bottom: help.rect.w)
            guard let area = bounds(hit, r), intersects(area) else { continue }
            hits.append((hit.paintOrder, .init(rect: area, drag: false)))
        }
        return hits.sorted { $0.order > $1.order }.map(\.hit)
    }
}
