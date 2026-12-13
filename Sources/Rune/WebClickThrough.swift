import Foundation

/// The browser needs hit geometry before the first pointer event. Keep this independent of the
/// renderer so CPU, WebGL and WebGPU canvases use the same half-open window-point rectangles.
struct WebClickThrough: Encodable, Equatable {
    var capture = false
    var rects: [Float] = []

    mutating func append(_ rect: MotionRect, viewport: Vec2) {
        guard rect.left.isFinite, rect.top.isFinite, rect.right.isFinite, rect.bottom.isFinite else { return }
        let x0 = max(rect.left, 0), y0 = max(rect.top, 0)
        let x1 = min(rect.right, viewport.x), y1 = min(rect.bottom, viewport.y)
        guard x0 < x1, y0 < y1 else { return }

        // Bound the containment scan on dense scenes. Scrollers usually subsume most children.
        if rects.count <= 64 * 4 {
            var i = 0
            while i < rects.count {
                if rects[i] <= x0 && rects[i+1] <= y0 && rects[i+2] >= x1 && rects[i+3] >= y1 { return }
                if x0 <= rects[i] && y0 <= rects[i+1] && x1 >= rects[i+2] && y1 >= rects[i+3] {
                    let last = rects.count - 4
                    for j in 0..<4 { rects[i+j] = rects[last+j] }
                    rects.removeLast(4)
                } else {
                    i += 4
                }
            }
        }
        rects.append(x0)
        rects.append(y0)
        rects.append(x1)
        rects.append(y1)
    }

    mutating func collect<State>(_ runtime: Runtime<State>) {
        capture = runtime.pressing() || runtime.pointerCaptured || runtime.touching()
            || runtime.isPointerLocked || runtime.slice2State.autoscroll.active != nil
            || runtime.popupIsOpen || runtime.activeModalPath != nil
        rects.removeAll(keepingCapacity: true)
        let viewport = runtime.windowViewport()
        let zoom = runtime.zoom()
        for i in runtime.flatNodes.indices {
            let node = runtime.flatNodes[i]
            guard let hit = runtime.hitGeometryByPath[node.path], !hit.isExiting,
                  hit.opacity > 0.001 else { continue }
            let scopedHost = runtime.modalScopeState.layers.contains { $0.hostPath == node.path }
            if !scopedHost {
                guard !node.effectiveInert, runtime.hoverAllowed(i), !runtime.subtreeExiting(i) else { continue }
                let el = node.el
                guard el.a11yDisabled || el.a11yHelp != nil || !el.layout.scrollAxes.isEmpty
                        || el.attachedCursor != nil || el.handlers.dropFileHandles != nil
                        || runtime.isInteractivePickTarget(i) || runtime.isDropPickTarget(i) else { continue }
            }
            let local = intersectRects(hit.clipRect, hit.rect)
            guard local.width > 0, local.height > 0 else { continue }
            let screen = intersectRects(hit.outerClip, hit.turn?.bbox(local) ?? local)
            append(screen.scaled(by: zoom), viewport: viewport)
        }
    }
}

/// Keep both buffers for reuse. Only changes in geometry or capture cross the WASM boundary.
struct WebClickThroughSync {
    private var sent = false
    private var previous = WebClickThrough()
    private var next = WebClickThrough()

    mutating func update<State>(_ runtime: Runtime<State>, extra: ((inout [Float]) -> Bool)? = nil) -> Data? {
        next.collect(runtime)
        if let extra { next.capture = extra(&next.rects) || next.capture }
        guard !sent || previous != next, let data = try? JSONEncoder().encode(next) else { return nil }
        swap(&previous, &next)
        sent = true
        return data
    }
}
