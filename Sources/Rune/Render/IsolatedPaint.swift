import Foundation
import RuneMotion
import RuneRef

/// Inputs to a secondary walk of a mounted scene. No layout callback, view,
/// animation step, or host-side frame observer runs in an isolated walk.
struct IsolatedPaintTarget {
    let scale: Float
    let root: PresentedTransform
    let rootID: NodeId?
    var cropBounds: SIMD4<Float>?
    /// Borrow mounted line measurements for crop visibility and field clips.
    /// Never resolve glyphs in the private atlas through these records.
    let measuredLines: [NodeId: RetainedLayoutCoordinator.TextLayoutRecord]
}

private extension FrameOutput {
    /// A child still exiting can occur before its parent in paint order.
    /// Memoize ancestry while filtering, then keep all painter-order ties.
    func isolatedSubtree(_ root: NodeId) -> FrameOutput? {
        let poses = byId
        guard var first = poses[root] else { return nil }
        var membership: [NodeId: Bool] = [root: true]
        var chain: [NodeId] = []
        func contains(_ id: NodeId) -> Bool {
            if let included = membership[id] { return included }
            var current: NodeId? = id
            chain.removeAll(keepingCapacity: true)
            var included = false
            while let next = current {
                if let known = membership[next] {
                    included = known
                    break
                }
                chain.append(next)
                membership[next] = false
                current = poses[next]?.parent
            }
            if included { for item in chain { membership[item] = true } }
            return included
        }

        first.parent = nil
        var selected: [NodeId: Presented] = [root: first]
        var order = [first]
        for node in nodes where node.id != root && contains(node.id) {
            let value = poses[node.id] ?? node
            selected[node.id] = value
            order.append(value)
        }
        return FrameOutput(changed: [], exited: [], events: [], animating: animating,
                           nodes: order, byId: selected)
    }
}

extension Runtime {
    /// Repaint the most recent presentation in device pixels per point.
    public func paintAtScale(_ scale: Float) -> Result<ScaledPaint, SubtreeCaptureError> {
        isolatedPaint(key: nil, at: scale, native: false)
    }

    /// Repaint a rectangle of the last presented UI, preserving the scene's
    /// sibling order and ancestor clips. The rectangle is [x, y, width, height]
    /// in window points. Scale is in device pixels per zoomed view point.
    public func paintRectAtScale(_ rect: SIMD4<Float>, scale: Float) -> Result<ScaledPaint, SubtreeCaptureError> {
        isolatedPaint(key: nil, at: scale, native: false, rect: rect)
    }

    /// Accepts values produced by `toWindow(_:)` directly.
    public func paintRectAtScale(_ rect: [Float], scale: Float) -> Result<ScaledPaint, SubtreeCaptureError> {
        guard rect.count == 4 else { return .failure(.init("scaled rect requires four coordinates")) }
        return paintRectAtScale(SIMD4(rect), scale: scale)
    }

    /// Repaint the named root and descendants in a transparent target.
    public func paintSubtreeAtScale(_ key: String, scale: Float) -> Result<ScaledPaint, SubtreeCaptureError> {
        isolatedPaint(key: key, at: scale, native: false)
    }

    internal func isolatedPaint(key: String?, at scale: Float, native: Bool, rect: SIMD4<Float>? = nil)
        -> Result<ScaledPaint, SubtreeCaptureError> {
        guard paintCount > 0, let frame = lastFrameOutput else {
            return .failure(.init("frame has not been built yet; call Runtime.renderFrame(at:) before painting"))
        }
        guard scale.isFinite, scale > 0 else {
            return .failure(.init("scale must be a finite positive number, got \(scale)"))
        }
        guard pixelScale.isFinite, pixelScale > 0 else {
            return .failure(.init("runtime pixelScale must be finite and positive, got \(pixelScale)"))
        }
        let ratio = scale / pixelScale
        guard ratio.isFinite, ratio > 0 else {
            return .failure(.init("scale \(scale) produces invalid ratio over runtime scale \(pixelScale)"))
        }
        let selected: FrameOutput
        let root: PresentedTransform
        let size: Vec2
        let label: String
        var crop: ScaledRegion?
        if let key {
            guard let index = liveNamedIndex(key), let filtered = frame.isolatedSubtree(flatNodes[index].nodeId) else {
                return .failure(.init("no mounted element with key \"\(key)\""))
            }
            selected = filtered
            label = "element \"\(key)\""
            (size, root) = isolatedTarget(for: index, pose: filtered.nodes[0], scale: scale)
        } else if let rect {
            selected = frame
            root = .identity
            label = "scaled rect target"
            do {
                let (origin, pixels) = try ScaledRegion.validate(rect, scale: scale, zoom: zoom())
                var maxBlur: Float = 0
                if !cxSettings.systemReducedTransparency {
                    for node in flatNodes where !node.isHidden {
                        maxBlur = max(maxBlur, node.el.backdropBlur)
                    }
                }
                crop = ScaledRegion(origin: origin, size: pixels, viewport: viewport,
                                    scale: scale, maxBlur: maxBlur)
                size = Vec2(Float(pixels.x), Float(pixels.y))
            } catch {
                return .failure(error)
            }
        } else {
            selected = frame
            root = .identity
            label = "scaled window target"
            size = Vec2((viewport.x * scale).rounded(), (viewport.y * scale).rounded())
        }
        guard size.x.isFinite, size.y.isFinite, size.x >= 1, size.y >= 1 else {
            return .failure(.init(native ? "\(label) has zero size" : "\(label) has zero pixel size (\(size.x)x\(size.y))"))
        }
        guard size.x <= Float(MAX_SUBTREE_CAPTURE_DIM), size.y <= Float(MAX_SUBTREE_CAPTURE_DIM) else {
            return .failure(.init(native ? "\(label) exceeds capture size limit"
                : "\(label) exceeds max capture dimension \(MAX_SUBTREE_CAPTURE_DIM)"))
        }
        let w = Int(size.x), h = Int(size.y)
        if UInt64(w) * UInt64(h) * 4 > MAX_SUBTREE_CAPTURE_BYTES {
            return .failure(.init("\(label) (\(w)x\(h)) exceeds capture size limit"))
        }
        let target = IsolatedPaintTarget(scale: scale, root: root, rootID: key == nil ? nil : selected.nodes[0].id,
                                         cropBounds: crop?.bounds, measuredLines: nodeTextLayouts)
        // Preserve window geometry for sticky constraints, anchors, and pixel
        // snapping. The isolated traversal produces commands only. No full-size
        // render target is allocated for a window crop.
        let paintViewport = crop == nil ? Vec2(size.x / scale, size.y / scale) : viewport
        let scratch = makeIsolatedPaintRuntime(viewport: paintViewport,
                                               scale: scale, grayscale: !native, transparent: key != nil)
        if let id = target.rootID, let index = scratch.nodeIndexById[id] {
            // Keep the original flat indices. Text caches and child links use
            // them as keys, even when their ancestors are outside the walk.
            scratch.flatNodes[index].parentIndex = nil
            scratch.flatNodes[index].enclosingScrollIndex = nil
            scratch.flatNodes[index].enclosingVScrollIndex = nil
            scratch.flatNodes[index].enclosingHScrollIndex = nil
            if scratch.flatNodes[index].el.anchor != nil { scratch.flatNodes[index].el.anchor = nil }
            if scratch.flatNodes[index].el.stickyConfig != nil { scratch.flatNodes[index].el.stickyConfig = nil }
        }
        var output = RuntimeIdScope.$current.withValue(scratch.runtimeId) {
            Theme.withBlend(srgbBlend) {
                scratch.buildRenderFrame(frameOut: selected, now: lastScaledAnimNow,
                                         freshRaster: true, isolatedTarget: target)
            }
        }
        output.width = w
        output.height = h
        if key != nil { output.clearColor = .zero }
        var paint = ScaledPaint(frame: output, scale: scale, grayscaleText: !native)
        if let crop {
            paint = paint.translated(dx: -crop.origin.x, dy: -crop.origin.y)
            paint.backdropPad = crop.backdropPad(paint.instances)
        }
        return .success(paint)
    }

    internal func makeIsolatedPaintRuntime(viewport: Vec2, scale: Float, grayscale: Bool,
                                          transparent: Bool) -> Runtime<State> {
        let text = textSystem.isolatedPaintSystem(grayscale: grayscale)
        let scratch = Runtime(state: state, viewport: viewport, pixelScale: scale, systemDark: systemDark,
                              reducedMotion: reducedMotion, textSystem: text, waker: Waker(), onKey: nil,
                              runtimeId: RuntimeIdScope.nextId(), view: { _, _ in el() })
        scratch.copyTextDisplayConfiguration(from: self)
        scratch.srgbBlend = srgbBlend
        if transparent { scratch.clearColor = .transparent }
        else if !authoredClear.allowGround { scratch.clearColor = authoredClear.color }
        scratch.fontSmoothing = grayscale ? textSystem.smoothing.drawn(lcdOK: false) : fontSmoothing
        scratch.currentTime = currentTime
        scratch.lastScaledAnimNow = lastScaledAnimNow
        scratch.cxSettings = cxSettings
        scratch.scene = scene
        scratch.liveStore = liveStore
        scratch.shadowTrackCounts = shadowTrackCounts
        scratch.retreatingShadows = retreatingShadows
        scratch.loopRuntime = loopRuntime
        scratch.scrollStore = scrollStore
        scratch.scrollOffsets = scrollOffsets
        scratch.scrollMaxExtents = scrollMaxExtents
        scratch.scrollContentSizes = scrollContentSizes
        scratch.scrollViewportSizes = scrollViewportSizes
        scratch.scrollRequestsState = scrollRequestsState
        scratch.scrollCommands = scrollCommands
        scratch.exitingSnapshots = exitingSnapshots
        scratch.focusedPath = focusedPath
        scratch.focusedKey = focusedKey
        scratch.focusedLinkIndex = focusedLinkIndex
        scratch.windowFocused = windowFocused
        scratch.liveColorTargets = liveColorTargets
        scratch.pointerPosition = pointerPosition
        scratch.hoverWithinPaths = hoverWithinPaths
        scratch.slice2State.scrollExtraYByPath = slice2State.scrollExtraYByPath
        scratch.elSliceRenderState.loopOffsetSyncedIds = elSliceRenderState.loopOffsetSyncedIds
        scratch.flatNodes = flatNodes
        scratch.nodeByPath = nodeByPath
        scratch.nodeIndexById = nodeIndexById
        // A mounted layout can retain UVs into the live glyph atlas. Even at
        // the same scale those are invalid in this walk's private atlas.
        // Keep the mounted geometry and shape visible text on demand.
        scratch.anchorPaintOrder = anchorPaintOrder
        scratch.selectionState = selectionState
        scratch.hoveredPath = hoveredPath
        scratch.hoveredKey = hoveredKey
        scratch.hoveredLink = hoveredLink
        scratch.modifiedPress = modifiedPress
        scratch.pressedPath = pressedPath
        scratch.pressedKey = pressedKey
        scratch.pressedLink = pressedLink
        if pressedLink != nil {
            scratch.slice2State.touchFinger = slice2State.touchFinger
            scratch.linkBoxesByPath = linkBoxesByPath
            scratch.hitGeometryByPath = hitGeometryByPath
        }
        scratch.pressedTint = pressedTint
        scratch.pressScaleTrackOwners = pressScaleTrackOwners
        scratch.interactionScaleTrackOwners = interactionScaleTrackOwners
        return scratch
    }

    /// Start in the parent's presented scale, retaining the root's own turn.
    /// Its own scale and offset are sampled once in the ordinary paint walk.
    private func isolatedTarget(for index: Int, pose: Presented, scale: Float) -> (Vec2, PresentedTransform) {
        let node = flatNodes[index]
        let source = hitGeometryByPath[node.path]?.rect ?? presentedRectByPath[node.path] ?? pose.rect
        let inherited = node.parentIndex.flatMap { presentedScales[flatNodes[$0].path] } ?? Vec2(1, 1)
        let origin = node.anchorAttachNorm ?? node.el.origin
        let pivot = SIMD2((source.x + source.width * node.el.origin.x) * scale,
                          (source.y + source.height * node.el.origin.y) * scale)
        let edges = SIMD4(source.left * scale, source.top * scale, source.right * scale, source.bottom * scale)
        var visual = node.el
        visual.rotate = pose.rotate
        let rotation = presentedRotateY(visual, path: node.path, presented: pose)
        let tilt = presentedRotateX(visual, path: node.path, presented: pose)
        let turn = visual.resolveLayerTransform(rotateX: tilt, rotateY: rotation, pivot: pivot, scale: scale)
        let box = turn?.bounds(edges) ?? edges
        let x0 = box.x.rounded(.down), y0 = box.y.rounded(.down)
        let size = Vec2(max(box.z.rounded(.up) - x0, 0), max(box.w.rounded(.up) - y0, 0))
        let localPivot = Vec2(source.x + source.width * origin.x - x0 / scale,
                              source.y + source.height * origin.y - y0 / scale)
        return (size, PresentedTransform(anchorTo: localPivot, scale: inherited, stillScale: inherited.x))
    }
}
