import RuneMotion

/// A one-shot guard for a bottom-following viewport. The target can be a
/// mounted element, a scoped descendant or an unmounted virtual row.
internal struct ScrollBottomStop: Equatable {
    let key: String
    let topOffset: Float
}

extension El {
    internal var scrollBottomStop: ScrollBottomStop? {
        runtimeExtra("stickBottomStop") as? ScrollBottomStop
    }

    /// Pause bottom follow when it would push the named row above the
    /// supplied inset. Resuming manually keeps following that row. Change
    /// the key, or remove and restore the guard, to arm it again.
    public func stickBottomStopAt(_ key: String, topOffset: Float = 0) -> Self {
        var copy = self
        copy.setStickBottomStopAt(key, topOffset: topOffset)
        return copy
    }

    public func stickBottomStopAt(_ key: String, _ topOffset: Float) -> Self {
        stickBottomStopAt(key, topOffset: topOffset)
    }

    public mutating func setStickBottomStopAt(_ key: String, topOffset: Float = 0) {
        if key.isEmpty {
            if scrollBottomStop != nil { runtimeExtras["stickBottomStop"] = nil }
        } else {
            let offset: Float = topOffset.isFinite && topOffset != 0 ? topOffset : 0
            runtimeExtras["stickBottomStop"] = ScrollBottomStop(key: key, topOffset: offset)
        }
    }

    public mutating func setStickBottomStopAt(_ key: String, _ topOffset: Float) {
        setStickBottomStopAt(key, topOffset: topOffset)
    }
}

extension Runtime {
    private func scrollStopPosition(
        viewport index: Int, stop: ScrollBottomStop
    ) -> (y: Double, estimated: Bool)? {
        let viewport = flatNodes[index]
        let key = stop.key
        let scoped = key.utf8.contains(47)
        let inset = Double(stop.topOffset)
        // Local layout includes presented growth and fold placement. Sum in
        // Double so a rebased viewport never loses one-point row boundaries.
        func top(_ target: Int) -> Double {
            var current = target
            var result = 0.0
            while current > index {
                let node = flatNodes[current]
                result += Double(node.localRect.top) + Double(node.growthContentShiftY)
                guard let parent = node.ancestorIndex else { break }
                current = parent
            }
            return result
        }
        var skip: Int?
        var direct: Double?
        var descendant: Double?
        for i in (index + 1)..<flatNodes.count {
            let node = flatNodes[i]
            guard let parent = node.ancestorIndex, parent >= index else { break }
            if let skip, parent >= skip { continue }
            skip = nil
            if node.el.anchor != nil || node.isHidden || scene.isExiting(node.nodeId) || !scene.hasNode(node.nodeId) {
                skip = i
                continue
            }
            if selectsElementSelector(key, path: node.path, key: node.key) {
                let origin = wideScrollLayouts[viewport.path]?.origin ?? 0
                let y = top(i) + origin - inset
                return y.isFinite ? (max(0, y), false) : nil
            }
            // Exact keys win across every list before a path is interpreted
            // as a child of an unmounted row.
            if direct == nil, let list = virtualLists[node.path], !list.axis.horizontal,
               list.scrollPath == viewport.path {
                let items = list.axis.isGrid ? list.axis.gridTiles : list.rowPlaces
                func estimatedTop(_ item: Int) -> Double {
                    let row = list.axis.row(of: item)
                    let base = max(0, top(i)) + Double(list.padTop)
                    return base + list.computeOffsets(estimated: node.el.effectiveVirtualEstimate).prefix.extents.offset(of: row) - inset
                }
                if let item = items.index(ofAuthoredKey: key) {
                    direct = estimatedTop(item)
                } else if scoped, descendant == nil,
                          let item = Self.virtualRevealRow(key, in: items, path: node.path),
                          !list.isMounted(list.axis.row(of: item)) {
                    descendant = estimatedTop(item)
                }
            }
            if node.el.layout.scrollAxes.contains(.vertical) { skip = i }
        }
        guard let y = direct ?? descendant, y.isFinite else { return nil }
        return (max(0, y), true)
    }

    private func landScrollStop(_ position: Double, path: String) {
        let y = setPreciseScrollY(position, path: path)
        let offset = Vec2(scrollOffsets[path]?.x ?? 0, y)
        scrollOffsets[path] = offset
        scrollStore.snap(NodeId.hash("scroll:" + path), Props.SCROLL, to: offset)
        scrollGlidingPaths.remove(path)
        scrollOffsetAims.removeValue(forKey: path)
        scrollCommands.bottomGlides.remove(path)
        wasPinnedToBottom.remove(path)
        scrollCommands.released.insert(path)
        scrollRequestsState.releasePin(viewport: path)
        updateScrollMode(forPath: path, event: .unpin)
        slice2State.scrollSlacks[path] = ScrollSlack.landed(window: (viewport.x, viewport.y))
        slice2State.scrollExtraYByPath[path] = 0
        noteScrollSource(.programmatic, path: path)
        scrollMovedSinceLastFrame = true
    }

    /// Apply the guard before scene sampling. When an estimate was used, mount
    /// that row immediately and re-evaluate the measured target before paint.
    internal func settleScrollBottomStops(at now: Double) {
        let epsilon = 1e-4
        defer { commandedBottomStops.removeAll(keepingCapacity: true) }
        if !disarmedBottomStops.isEmpty {
            disarmedBottomStops = disarmedBottomStops.filter { path, key in
                guard let index = nodeByPath[path] else { return false }
                let node = flatNodes[index]
                return node.el.layout.stickBottom && node.el.layout.scrollAxes.contains(.vertical)
                    && matchesAuthoredKey(node.el.scrollBottomStop?.key, key)
            }
        }
        var pending: [(path: String, key: String, expected: Double)] = []
        for index in layoutObservers.bottomViewports {
            let node = flatNodes[index]
            let path = node.path
            guard node.el.layout.scrollAxes.contains(.vertical), let stop = node.el.scrollBottomStop,
                  disarmedBottomStops[path] == nil else { continue }
            let direct = commandedBottomStops.contains(path) || directScrolledPaths.contains(path)
                || scrollCommands.pendingSources[path] == .direct || isTouchOwning(path: path, horizontal: false)
            guard wasPinnedToBottom.contains(path) || direct,
                  let target = scrollStopPosition(viewport: index, stop: stop) else { continue }
            let maximum = preciseScrollMax(path: path).y
            guard maximum > target.y + epsilon else { continue }
            disarmedBottomStops[path] = stop.key
            if direct { continue }
            landScrollStop(target.y, path: path)
            pending.append((path, stop.key, target.y))
        }
        guard !pending.isEmpty else { return }
        updateScrollPositions(at: now)
        // The layout commit may already have started moving the content
        // toward the unrestricted end. Land the viewport's immediate content
        // at the stop before sampling. Child transitions are independent.
        for item in pending {
            guard let parent = nodeByPath[item.path] else { continue }
            let origin = flatNodes[parent].targetRect.origin
            for child in layoutObservers.bottomChildren[parent] ?? [] {
                let node = flatNodes[child]
                if node.el.anchor == nil {
                    scene.landFrame(node.nodeId, node.targetRect.offsetBy(Vec2(-origin.x, -origin.y)))
                }
            }
        }
        guard !activeVirtualPaths.isEmpty else { return }
        for _ in 0..<3 {
            if !virtualListsNeedWindowUpdate() { break }
            commitFor(why: CommitWhy.virtual, at: now, cut: true)
            var moved = false
            for slot in pending.indices {
                let (path, key, expected) = pending[slot]
                guard let index = nodeByPath[path], !wasPinnedToBottom.contains(path),
                      abs(preciseScrollOffset(path: path).y - expected) < 1e-4,
                      let stop = flatNodes[index].el.scrollBottomStop, matchesAuthoredKey(stop.key, key),
                      let target = scrollStopPosition(viewport: index, stop: stop), !target.estimated else { continue }
                let maximum = preciseScrollMax(path: path).y
                if maximum <= target.y + epsilon {
                    disarmedBottomStops.removeValue(forKey: path)
                    scrollCommands.released.remove(path)
                    wasPinnedToBottom.insert(path)
                    let y = setPreciseScrollY(maximum, path: path)
                    scrollOffsets[path, default: .zero].y = y
                    scrollStore.snap(NodeId.hash("scroll:" + path), Props.SCROLL, to: scrollOffsets[path] ?? .zero)
                    moved = true
                } else if abs(target.y - expected) > epsilon {
                    landScrollStop(target.y, path: path)
                    pending[slot].expected = target.y
                    moved = true
                }
            }
            if !moved { break }
            updateScrollPositions(at: now)
        }
    }
}
