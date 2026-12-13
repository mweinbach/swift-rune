import RuneMotion

/// Placement state is allocated on demand. A runtime with no native children
/// stores no additional draw list and installs no responder observers.
final class NativeViewRuntime {
    var draws: [NativeViewDraw] = []
    var radii: [NodeId: SIMD4<Float>] = [:]
    var focus = NativeViewFocus()
    let inbox = NativeFocusInbox()

    init(waker: Waker) {
        inbox.setWake { [weak waker] in waker?.wake() }
    }

    deinit { inbox.setWake(nil) }
}

extension Runtime {
    /// Visible child views in painter's order, including on unsupported hosts
    /// and in headless inspection. Rectangles use physical device pixels.
    public func nativeViews() -> [NativeViewDraw] { nativeViewState?.draws ?? [] }

    @discardableResult
    internal func ensureNativeViews() -> NativeViewRuntime {
        if let nativeViewState { return nativeViewState }
        let state = NativeViewRuntime(waker: waker)
        nativeViewState = state
        return state
    }

    internal func collectNativeViewDraws() {
        guard !layoutObservers.nativeViews.isEmpty else {
            nativeViewState?.draws.removeAll(keepingCapacity: true)
            nativeViewState?.radii.removeAll(keepingCapacity: true)
            return
        }
        let host = ensureNativeViews()
        host.draws.removeAll(keepingCapacity: true)
        let scale = pixelScale
        let window = MotionRect.fromXYWH(0, 0, viewport.x, viewport.y)
        let ordered = layoutObservers.nativeViews.sorted {
            (hitGeometryByPath[flatNodes[$0].path]?.paintOrder ?? 0)
                < (hitGeometryByPath[flatNodes[$1].path]?.paintOrder ?? 0)
        }
        func deviceRect(_ r: MotionRect) -> SIMD4<Float> {
            SIMD4(r.left, r.top, r.width, r.height) * scale
        }
        for i in ordered {
            let node = flatNodes[i]
            guard !node.isHidden, let view = node.el._cold?.nativeView,
                  activeModalPath == nil || modalMemberPaths.contains(node.path),
                  !subtreeExiting(i), let hit = hitGeometryByPath[node.path], !hit.isExiting,
                  hit.rect.width > 0, hit.rect.height > 0 else { continue }
            var alpha = hit.opacity * node.el.elPaintAlpha
            var ancestor: Int? = i
            while let a = ancestor {
                alpha *= flatNodes[a].el.elLayerOpacity
                ancestor = flatNodes[a].parentIndex
            }
            guard alpha > 0.001 else { continue }
            let box = hit.turn?.bbox(hit.rect) ?? hit.rect
            var clip = intersectRects(hit.outerClip, window)
            if hit.turn == nil { clip = intersectRects(clip, hit.clipRect) }
            let visible = intersectRects(box, clip)
            guard visible.width > 0, visible.height > 0 else { continue }
            let epsilon = 0.01 / max(scale, 0.001)
            let cuts = visible.left > box.left + epsilon || visible.top > box.top + epsilon
                || visible.right < box.right - epsilon || visible.bottom < box.bottom - epsilon
            let rect = deviceRect(hit.rect)
            let radii = host.radii[node.nodeId] ?? SIMD4<Float>(node.el.corners.array)
            let radius = min(max(abs(radii.x), abs(radii.y), abs(radii.z), abs(radii.w)) * scale,
                             min(rect.z, rect.w) * 0.5)
            let edges = SIMD4(visible.left, visible.top, visible.right, visible.bottom)
            let occluders = drawnAboveNode(i, edges).map { item in
                Occluder(box: .fromXYWH(item.rect[0] * scale, item.rect[1] * scale,
                                        item.rect[2] * scale, item.rect[3] * scale),
                         radii: item.radii.map { $0 * scale }, alpha: item.alpha, color: item.color)
            }
            host.draws.append(NativeViewDraw(
                id: node.nodeId, view: view, rect: rect, clip: cuts ? deviceRect(visible) : nil, radius: radius,
                continuous: node.el.runtimeExtra(RenderExtrasKey.continuousCorners) as? Bool == true,
                opacity: min(1, alpha), inert: node.effectiveInert,
                ignoresInvertColors: node.el.smartInvertExempt, occluders: occluders
            ))
        }
    }

    private func nativeViewAt(_ index: Int) -> NativeView? {
        guard flatNodes.indices.contains(index) else { return nil }
        let node = flatNodes[index]
        guard let view = node.el._cold?.nativeView, view.takesTabFocus,
              !node.effectiveInert, !node.el.a11yDisabled,
              activeModalPath == nil || modalMemberPaths.contains(node.path),
              !subtreeExiting(index), canFocusIndex(index) else { return nil }
        return view
    }

    private var focusedNativeViewId: NativeViewId? {
        guard let path = focusedPath, let i = nodeByPath[path] else { return nil }
        return nativeViewAt(i)?.id
    }

    internal func reconcileNativeViewFocus(moved: Bool, keepEntry: Bool) {
        guard nativeViewState != nil || !layoutObservers.nativeViews.isEmpty else { return }
        let focused = focusedNativeViewId
        ensureNativeViews().focus.reconcile(focused, moved: moved, keepEntry: keepEntry)
    }

    internal func takeNativeViewFocusCommand() -> NativeResponderCommand? {
        nativeViewState?.focus.takeCommand()
    }

    internal func nativeViewFocusBeforeFrame(at now: Double) {
        guard let host = nativeViewState else { return }
        let events = host.inbox.takeAll()
        if !events.isEmpty { _ = applyNativeViewFocusEvents(events, at: now) }
    }

    @discardableResult
    internal func applyNativeViewFocusEvents(_ events: [NativeFocusEvent], at now: Double) -> Bool {
        guard !events.isEmpty else { return false }
        let host = ensureNativeViews()
        var changed = false
        for event in events {
            switch event {
            case let .entered(view, seq):
                if host.focus.onEntered(view, seq: seq), focusKeyboard { changed = true }
            case let .refused(view, seq):
                if host.focus.onRefused(view, seq: seq), focusKeyboard { changed = true }
            case .clickedIn(let view):
                guard let i = layoutObservers.nativeViews.last(where: { nativeViewAt($0)?.id == view }) else {
                    host.focus.requestReclaim(view)
                    continue
                }
                let path = flatNodes[i].path
                host.focus.onClickedIn(view)
                if focusedPath != path || focusKeyboard {
                    host.focus.syncingFromPlatform = true
                    setFocus(path: path, keyboard: false, at: now)
                    focusKeyboard = false
                    focusVisible = false
                    host.focus.syncingFromPlatform = false
                    changed = true
                }
            case .tabbedOut(let view, let dir):
                #if os(iOS)
                let liveTap = layoutObservers.nativeViews.contains { nativeViewAt($0)?.id == view }
                #else
                let liveTap = false
                #endif
                guard liveTap || host.focus.acceptsTabOut(view, focused: focusedNativeViewId) else {
                    if host.focus.owner == .rune { host.focus.requestReclaim(view) }
                    continue
                }
                changed = advanceTabFocus(backward: dir == .backward, leavingNative: view) || changed
            }
        }
        return changed
    }
}

protocol NativeViewWindowSource: AnyObject {
    var nativeViewState: NativeViewRuntime? { get }
    func nativeViews() -> [NativeViewDraw]
    func takeNativeViewFocusCommand() -> NativeResponderCommand?
}

extension Runtime: NativeViewWindowSource {}
