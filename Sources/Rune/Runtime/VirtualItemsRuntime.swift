import Foundation
import RuneMotion

// MARK: - App-Windowed Virtual Items Container (`crates/rune/src/runtime/virtual_items/{mod,fill}.rs`)

extension Runtime {
    /// Read-only scan to avoid mutating memoized `El` subtrees when no `VirtualItems` exist.
    internal func treeContainsVirtualItems(_ element: El<State>) -> Bool {
        if element._cold?.virtualItemsSource != nil { return true }
        for child in element.children {
            if treeContainsVirtualItems(child) { return true }
        }
        return false
    }

    /// Expands `El.virtualItems(_:)` sources in `element` into top/bottom spacers plus the visible
    /// item window (with overscan) before layout & flattening (`crates/rune/src/runtime/virtual_items/mod.rs`).
    internal func materializeVirtualItemsTree(
        _ element: inout El<State>,
        path: String,
        enclosingScrollPath: String?,
        viewportHeight: Float
    ) {
        let nextScrollPath = element.layout.scrollAxes.contains(.vertical) ? path : enclosingScrollPath

        if let source = element._cold?.virtualItemsSource {
            let count = max(0, source.count)
            let scrollPath = nextScrollPath ?? path
            let scrollY = max(0, scrollOffsets[scrollPath]?.y ?? 0)
            let vpH = max(1.0, scrollViewportSizes[scrollPath]?.y ?? viewportHeight)
            let (overscanScreens, preloadEdge) = element._cold?.virtualOverscan ?? (0.5, 0.25)
            let margin = max(overscanScreens, preloadEdge) * vpH
            let windowTop = max(0, scrollY - margin)
            let windowBottom = scrollY + vpH + margin

            var st = sync2921.virtualItemsState[path] ?? VirtualItemsWindowState()
            let gap = max(0, element.layout.rowGap)
            let padTop = max(0, element.layout.padding.top)

            // Compute prefix heights to determine visible slice `[first...last]`
            var y: Float = padTop
            var firstIdx: Int? = nil
            var lastIdx: Int = -1
            var leadingHeight: Float = 0
            var trailingHeight: Float = 0

            // Fast cumulative estimate using measured heights where available.
            var heights: [Float] = []
            heights.reserveCapacity(count)
            for i in 0..<count {
                let k = source.key(at: i)
                let h = st.measuredHeights[k] ?? max(1.0, source.estimatedHeight(at: i))
                heights.append(h)
            }

            for i in 0..<count {
                let h = heights[i]
                let itemTop = y
                let itemBottom = y + h
                if itemBottom >= windowTop && itemTop <= windowBottom {
                    if firstIdx == nil {
                        firstIdx = i
                        leadingHeight = max(0, itemTop - padTop)
                    }
                    lastIdx = i
                }
                y = itemBottom + (i + 1 < count ? gap : 0)
            }

            if count > 0 && firstIdx == nil {
                // Clamp window to last item if scrolled past end, or first item if before start.
                if windowTop >= y {
                    firstIdx = count - 1
                    lastIdx = count - 1
                    leadingHeight = max(0, y - padTop - heights[count - 1])
                } else {
                    firstIdx = 0
                    lastIdx = min(count - 1, 0)
                    leadingHeight = 0
                }
            }

            var builtChildren: [El<State>] = []
            if let start = firstIdx, lastIdx >= start {
                let totalContent = max(0, y - padTop)
                var windowSpan: Float = 0
                for i in start...lastIdx {
                    windowSpan += heights[i] + (i < lastIdx ? gap : 0)
                }
                let consumed = leadingHeight + windowSpan + (start > 0 ? gap : 0)
                trailingHeight = max(0, totalContent - consumed)

                if leadingHeight > 0.5 {
                    let topSpacer = El<State>(direction: .column)
                        .key("__rune_vi_top")
                        .h(leadingHeight)
                        .a11yHidden()
                    builtChildren.append(topSpacer)
                }

                for i in start...lastIdx {
                    let itemKey = source.key(at: i)
                    var child = source.build(at: i)
                    if child.keyId == nil {
                        child = child.key(itemKey)
                    }
                    builtChildren.append(child)
                }

                if trailingHeight > 0.5 {
                    let botSpacer = El<State>(direction: .column)
                        .key("__rune_vi_bottom")
                        .h(trailingHeight)
                        .a11yHidden()
                    builtChildren.append(botSpacer)
                }

                st.firstIndex = start
                st.lastIndex = lastIdx
            } else {
                st.firstIndex = 0
                st.lastIndex = 0
            }

            sync2921.virtualItemsState[path] = st
            element.children = builtChildren
            // Keep source attached for queries, children now materialized for this frame.
            return
        }

        guard !element.children.isEmpty else { return }
        for i in element.children.indices where treeContainsVirtualItems(element.children[i]) {
            let childPath: String
            if let k = element.children[i].keyId {
                childPath = "\(path)/@\(k)"
            } else {
                childPath = "\(path)/\(i)"
            }
            materializeVirtualItemsTree(
                &element.children[i],
                path: childPath,
                enclosingScrollPath: nextScrollPath,
                viewportHeight: viewportHeight
            )
        }
    }

    /// Records measured heights of materialized `VirtualItems` children after layout (`virtual_items/fill.rs`).
    internal func recordMeasuredVirtualItemHeights() {
        guard !sync2921.virtualItemsState.isEmpty else { return }
        for (containerPath, var st) in sync2921.virtualItemsState {
            guard let cIdx = nodeByPath[containerPath] else { continue }
            var changed = false
            for i in flatNodes.indices where flatNodes[i].parentIndex == cIdx {
                let child = flatNodes[i]
                guard let key = child.key, key != "__rune_vi_top", key != "__rune_vi_bottom" else { continue }
                let h = child.targetRect.height
                if h > 0.5, abs((st.measuredHeights[key] ?? -1) - h) > 0.25 {
                    st.measuredHeights[key] = h
                    changed = true
                }
            }
            if changed {
                sync2921.virtualItemsState[containerPath] = st
            }
        }
    }

    /// Computes range-centered, device-pixel-snapped scroll offset for `Tx.scrollKeyCenterAt` (`7286a3c5f`).
    internal func resolveScrollKeyCenterAt(key: String, centerY: Float, at now: Double) -> Bool {
        if let anchor = mountedScrollAnchor(key: key) {
            var walk: Int? = flatNodes[anchor.index].parentIndex
            var viewportIdx: Int? = nil
            while let p = walk, flatNodes.indices.contains(p) {
                if flatNodes[p].el.layout.scrollAxes.contains(.vertical) {
                    viewportIdx = p
                    break
                }
                walk = flatNodes[p].parentIndex
            }
            guard let vpIdx = viewportIdx else { return false }
            let vp = flatNodes[vpIdx]
            let targetNode = flatNodes[anchor.index]
            let currentOffset = scrollOffsets[vp.path] ?? .zero
            let itemCenterInContent = (targetNode.unscrolledRect.top - vp.unscrolledRect.top) + targetNode.unscrolledRect.height * 0.5
            let rawY = itemCenterInContent - centerY
            let scale = max(1.0, pixelScale)
            let snappedY = (rawY * scale).rounded() / scale
            let maxExt = scrollMaxExtents[vp.path] ?? .zero
            let clampedY = snappedY.clamped(to: 0...max(0, maxExt.y))
            setScrollOffset(path: vp.path, next: Vec2(currentOffset.x, clampedY), glide: nil, cut: true, animNow: now)
            sync2921.scrollSources[vp.path] = .programmatic
            return true
        }

        // Unmounted item inside a `VirtualItems` container: estimate prefix height to center target row.
        for node in flatNodes {
            guard let source = node.el._cold?.virtualItemsSource else { continue }
            let count = max(0, source.count)
            guard count > 0 else { continue }
            let st = sync2921.virtualItemsState[node.path] ?? VirtualItemsWindowState()
            let gap = max(0, node.el.layout.rowGap)
            let padTop = max(0, node.el.layout.padding.top)
            var y: Float = padTop
            var foundTop: Float? = nil
            var foundH: Float = 0
            for i in 0..<count {
                let k = source.key(at: i)
                let h = st.measuredHeights[k] ?? max(1.0, source.estimatedHeight(at: i))
                if k == key, foundTop == nil {
                    foundTop = y
                    foundH = h
                }
                y += h + (i + 1 < count ? gap : 0)
            }
            guard let itemTop = foundTop else { continue }
            let totalContent = max(0, y - padTop)

            var walk: Int? = node.index
            var viewportIdx: Int? = nil
            while let p = walk, flatNodes.indices.contains(p) {
                if flatNodes[p].el.layout.scrollAxes.contains(.vertical) {
                    viewportIdx = p
                    break
                }
                walk = flatNodes[p].parentIndex
            }
            guard let vpIdx = viewportIdx else { continue }
            let vp = flatNodes[vpIdx]
            let currentOffset = scrollOffsets[vp.path] ?? .zero
            let containerOffset = (vpIdx == node.index) ? 0 : (node.unscrolledRect.top - vp.unscrolledRect.top)
            let itemCenterInContent = containerOffset + itemTop + foundH * 0.5
            let rawY = itemCenterInContent - centerY
            let scale = max(1.0, pixelScale)
            let snappedY = (rawY * scale).rounded() / scale
            let vpH = max(1.0, scrollViewportSizes[vp.path]?.y ?? vp.targetRect.height)
            let maxY = max(scrollMaxExtents[vp.path]?.y ?? 0, max(0, totalContent - vpH))
            let clampedY = snappedY.clamped(to: 0...maxY)
            setScrollOffset(path: vp.path, next: Vec2(currentOffset.x, clampedY), glide: nil, cut: true, animNow: now)
            sync2921.scrollSources[vp.path] = .programmatic
            dirtyCommit(at: now)
            return true
        }
        return false
    }

    /// Current `ScrollSource` for viewport `path` or element key (`2db083d7c`).
    public func scrollSource(for path: String) -> ScrollSource {
        if let direct = sync2921.scrollSources[path] {
            return direct
        }
        if let idx = flatNodes.firstIndex(where: { selectsElementSelector(path, path: $0.path, key: $0.key) }) {
            return sync2921.scrollSources[flatNodes[idx].path] ?? .direct
        }
        return .direct
    }
}
