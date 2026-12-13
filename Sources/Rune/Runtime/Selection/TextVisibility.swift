import RuneMotion

extension Runtime {
    /// Unlike a hit test, copying and dragging across a scroll viewport can
    /// include text outside the viewport. Exclude collapsed clips and missing
    /// paint ancestry without culling content by its position.
    func isTextHidden(_ index: Int) -> Bool {
        guard flatNodes.indices.contains(index) else { return true }
        var cursor: Int? = index
        var alpha: Float = 1
        var layerAlpha: Float = 1
        while let i = cursor {
            let n = flatNodes[i]
            let el = n.el
            cursor = n.parentIndex
            if n.isHidden || el.opacity <= 0.001 { return true }
            layerAlpha *= el.elLayerOpacity
            if layerAlpha <= 0.001 { return true }
            if el.anchor != nil, anchorPaintOrder.targets[n.nodeId] == nil { return true }
            if let parent = n.parentIndex, flatNodes[parent].el._cold?.inlineBoxes != nil,
               n.targetRect.width <= 0 && n.targetRect.height <= 0 { return true }

            let p = scene.presented(n.nodeId)
            var own = p?.opacity ?? el.opacity
            var scale = p?.scale ?? el.authoredScale
            for binding in el.liveBindings where binding.target == .opacity || binding.target == .scale {
                let id = NodeId.hash("live:\(n.path):\(binding.target)")
                if binding.target == .opacity {
                    own = liveStore.get(id, Props.OPACITY) ?? own
                } else if let v = liveStore.get(id, Props.SCALE) {
                    scale = Vec2(scale.x * v.x, scale.y * v.y)
                }
            }
            if own <= 0.001 {
                // A first-frame presence fade still represents authored text.
                guard p?.phase == .entering,
                      scene.store.isMoving(n.nodeId, Props.PRESENCE)
                        || scene.store.isMoving(n.nodeId, Props.PRESENCE_OPACITY) else { return true }
                own = scene.get(n.nodeId, Props.OPACITY) ?? el.opacity
            }
            if let group = el.groupOpacity {
                var ancestor = n.parentIndex
                var hover: Float = 0
                while let a = ancestor {
                    if flatNodes[a].el.opensHoverScope {
                        hover = scene.get(flatNodes[a].nodeId, Props.HOVER) ?? 0
                        break
                    }
                    ancestor = flatNodes[a].parentIndex
                }
                own *= resolveGroupOpacityFactor(nodeId: n.nodeId, group: group, nodePath: n.path,
                    inheritedGroupFrac: hover, sampledRest: scene.get(n.nodeId, Props.GROUP_REST))
            }
            alpha *= own
            if alpha <= 0.001 || abs(scale.x) <= 1e-6 || abs(scale.y) <= 1e-6 { return true }
            if el.resolvedTurn(rotate: 0, rotateX: presentedRotateX(el, path: n.path, presented: p),
                               rotateY: presentedRotateY(el, path: n.path, presented: p),
                               pivot: .zero, pixelsPerPoint: 1)?.isSingular == true { return true }
            var rect = p?.rect ?? n.targetRect
            el.applyLiveSizeFractions(&rect, store: liveStore, path: n.path)
            if let mask = p?.mask, !mask.isNone {
                let inset = mask.inset
                if rect.width <= inset.left + inset.right || rect.height <= inset.top + inset.bottom { return true }
            }
            let rounded = el.clipRadius != nil || el.clipCorners != nil
            if i != index {
                if rounded || !el.layout.scrollAxes.isEmpty {
                    if rect.width <= 0 || rect.height <= 0 { return true }
                } else if el.layout.clipOverflow || el.clipFade != nil {
                    if (el.childClipAxes != .y && rect.width <= 0) || (el.childClipAxes != .x && rect.height <= 0) { return true }
                }
            } else if rounded || n.elided != nil || el.textStyle.wrap == .ellipsis || el.isTruncateFadeEnabled {
                let inset = textInsets(n)
                if rect.width <= inset.left + inset.right || rect.height <= inset.top + inset.bottom { return true }
            }
        }
        return false
    }
}
