import RuneMotion

/// Distant virtual reveals start from an estimate. Once the row occupies the
/// overscan window, refine against measured geometry with a bounded retry count.
internal struct GlideReveal: Sendable, Equatable {
    static let settlePasses = 8

    enum Phase: Sendable, Equatable {
        case approaching(estimatedEnd: Double)
        case settlingExact
    }

    enum Effect: Sendable, Equatable {
        case retarget(Double)
        case mountAndRefine
        case settled
    }

    let id: NodeId
    var phase: Phase
    private(set) var passesLeft = settlePasses

    init(id: NodeId, estimatedEnd: Double) {
        self.id = id
        phase = .approaching(estimatedEnd: estimatedEnd)
    }

    mutating func clampEstimate(maximum: Double) {
        if case .approaching(let estimate) = phase {
            phase = .approaching(estimatedEnd: max(0, min(maximum, estimate)))
        }
    }

    /// Returns true when geometry needs another measurement.
    mutating func tick(offset: Double, viewport: Double, gliding: Bool) -> Bool {
        if case .approaching(let estimate) = phase {
            guard !gliding || abs(offset - estimate) <= max(0, viewport) else { return false }
            phase = .settlingExact
        }
        return true
    }

    mutating func refine(
        mounted: Bool, target: Double, current: Double, aim: Double?,
        viewport: Double, gliding: Bool
    ) -> Effect? {
        guard phase == .settlingExact else { return nil }
        let sameAim = aim.map { abs(target - $0) < 0.5 } ?? false
        let reached = abs(target - current) < 0.5
        if mounted {
            if gliding && sameAim { return nil }
            if !gliding && reached { return .settled }
        } else if abs(target - current) > max(0, viewport) {
            guard passesLeft > 0 else { return .settled }
            passesLeft -= 1
            phase = .approaching(estimatedEnd: target)
            return gliding && sameAim ? nil : .retarget(target)
        } else if gliding && (sameAim || passesLeft == 0) {
            return nil
        }
        guard passesLeft > 0 else { return .settled }
        passesLeft -= 1
        return !mounted && !gliding && reached ? .mountAndRefine : .retarget(target)
    }
}

extension ScrollRequestsState {
    var activeGlide: ScrollRevealTarget? { reveals.first { $0.glide != nil } }

    mutating func cancelGlide(viewport path: String) {
        reveals.removeAll { $0.viewport == path && $0.glide != nil }
    }
}

extension Runtime {
    /// Row offsets are relative to the scroll content. A mounted row's layout
    /// can temporarily include closing rows, so prefer its measured prefix.
    internal func revealContentTop(
        node index: Int, rect: MotionRect, viewport vIdx: Int, offset: Float
    ) -> Double {
        var row = index
        let viewport = flatNodes[vIdx]
        while let parent = flatNodes[row].parentIndex {
            let stack = flatNodes[parent]
            if let list = virtualLists[stack.path], list.scrollPath == viewport.path, !list.axis.horizontal,
               let key = flatNodes[row].key, let item = list.rowPlaces.index(ofAuthoredKey: key) {
                let estimate = stack.el.effectiveVirtualEstimate
                let prefix = list.computeOffsets(estimated: estimate).prefix
                let top = Double(list.top) + Double(list.padTop) + prefix.wide(item)
                return top + Double(rect.top - flatNodes[row].targetRect.top)
            }
            if parent == vIdx { break }
            row = parent
        }
        return Double(rect.top - viewport.targetRect.top) + Double(offset)
    }

    /// Resolve a reveal which depends only on the existing tree, so an idle
    /// `updateIf` can avoid rebuilding a view to inspect a visible row.
    internal func tryFastReveal(_ request: ScrollRevealRequest, at now: Double, snaps: Bool) -> Bool {
        guard (!needsCommit || commitWhyPending == CommitWhy.virtual),
              !flatNodes.isEmpty, pendingScrollReveals.isEmpty,
              pendingScrollOffsets.isEmpty, pendingScrollPages.isEmpty, pendingScrollBottoms.isEmpty,
              !lastViewReadScroll else { return false }
        if let index = flatNodes.indices.first(where: {
            let n = flatNodes[$0]
            return selectsElementSelector(request.key, path: n.path, key: n.key)
                && !subtreeExiting($0)
                && (n.parentIndex.map { Self.inScrollRevealScope(request.scope, path: flatNodes[$0].path) } ?? true)
        }), let vpIndex = flatNodes[index].enclosingVScrollIndex,
           Self.inScrollRevealScope(request.scope, path: flatNodes[vpIndex].path) {
            guard request.unlessVisible else { return false }
            let vp = flatNodes[vpIndex]
            let offset = scrollOffsets[vp.path]?.y ?? 0
            let hit = scrollTarget(in: index, highlight: request.highlight)
            let top = revealContentTop(node: hit.nodeIndex, rect: hit.rect, viewport: vpIndex, offset: offset)
            let visible = visibleViewportBand(start: Double(vp.targetRect.top), height: Double(vp.targetRect.height))
            let cover = max(0, stickyRevealCover(viewport: vpIndex, target: hit.nodeIndex) - visible.inset)
            let position = preciseScrollOffset(path: vp.path).y
            let next = ScrollEdgeMath.reveal(offset: position, top: top - visible.inset - cover,
                height: Double(hit.rect.height) + cover, viewport: visible.height, margin: Double(vp.el.scrollMarginPts))
            let maximum = preciseScrollMax(path: vp.path).y
            guard abs(min(maximum, max(0, next)) - position) < 0.5 else { return false }
            return true
        }
        guard let row = resolveVirtualRowBounds(forKey: request.key, scope: request.scope),
              flatNodes[row.vIdx].el.layout.scrollAxes.contains(.vertical) else { return false }
        let viewport = flatNodes[row.vIdx]
        let height = Double(viewport.targetRect.height)
        guard height > 0, scrollRequestsState.activeGlide.map({ $0.viewport == viewport.path }) ?? true else { return false }
        let limit = preciseScrollMax(path: viewport.path).y
        let current = preciseScrollOffset(path: viewport.path).y
        let end = revealAim(center: request.center, vpIndex: row.vIdx, top: row.itemTop, size: row.itemH,
                            offset: current, maximum: limit, target: nil)
        if !request.animated || snaps || reducedMotion {
            // A pure reveal can remount a distant row without re-running
            // the view. Keep the original request for its measured child.
            guard !request.unlessVisible, layoutSeen.isEmpty,
                  nextCommitKind() == .remount, abs(end - current) > 0.5,
                  viewport.el._cold?.virtualItemsSource == nil
            else { return false }
            let jump = ScrollOffsetRequest(key: viewport.path, x64: nil, y64: end)
            guard applyOffset(jump, to: viewport.path, cut: true, at: cxSettings.scaledTime(at: now)) else { return false }
            pendingScrollReveals.append(request)
            directScrolledPaths.insert(viewport.path)
            frameMovedScrollPaths.insert(viewport.path)
            scrollMovedSinceLastFrame = true
            needsCommit = true
            commitWhyPending |= CommitWhy.virtual
            return true
        }
        guard beginEstimatedReveal(request, viewport: row.vIdx, from: current, to: end,
                                   maximum: limit, at: cxSettings.scaledTime(at: now), cancelHolds: true) else { return false }
        if scrollRequiresCommit {
            needsCommit = true
            commitWhyPending |= scrollCommitWhy
        } else {
            updateScrollPositions(at: now)
        }
        return true
    }

    /// Launch from the near edge of the glide window. A state-changing
    /// commit already cancelled the old holds while draining its requests.
    func beginEstimatedReveal(
        _ request: ScrollRevealRequest, viewport index: Int,
        from current: Double, to end: Double, maximum limit: Double,
        at animationTime: Double, cancelHolds: Bool
    ) -> Bool {
        let viewport = flatNodes[index]
        let height = Double(viewport.targetRect.height)
        guard height > 0, scrollRequestsState.activeGlide.map({ $0.viewport == viewport.path }) ?? true else { return false }
        guard abs(end - current) > max(0.5, ScrollSlack.glideReach * height) else { return false }
        let released = scrollCommands.released.contains(viewport.path)
        if cancelHolds {
            if request.unlessVisible { scrollRequestsState.stepCancel(viewport: viewport.path) }
            else { scrollRequestsState.stepCancel() }
        }
        let launch = min(max(current, end - ScrollSlack.glideReach * height), end + ScrollSlack.glideReach * height)
        dropSlackAwayFromEnd(min(end, launch), path: viewport.path)
        scrollRequestsState.arriveReveal(ScrollRevealTarget(
            scope: request.scope, key: request.key, highlight: request.highlight,
            viewport: viewport.path, center: request.center,
            atEnd: !released && viewport.el.layout.stickBottom && end >= limit - 0.5,
            detached: released, glide: GlideReveal(id: viewport.nodeId, estimatedEnd: end)
        ))
        wasPinnedToBottom.remove(viewport.path)
        applyScrollOffsetRequest(path: viewport.path, x: nil, y: Float(end), glide: MotionTokens.GLIDE,
                                 cut: false, animNow: animationTime, holdHover: false)
        noteScrollSource(.programmatic, path: viewport.path)
        scrollMovedSinceLastFrame = true
        return true
    }

    private func stickyRevealCover(viewport index: Int, target: Int?) -> Double {
        guard !stuckShiftsByPath.isEmpty else { return 0 }
        let frame = flatNodes[index].targetRect
        let path = target.map { flatNodes[$0].path }
        var cover: Double = 0
        for node in flatNodes where node.enclosingVScrollIndex == index {
            guard case .top = node.el.stickyConfig?.edge,
                  let shift = stuckShiftsByPath[node.path]?.y, shift > 0.01 else { continue }
            if let path, node.path == path || path.hasPrefix(node.path + "/") { continue }
            cover = max(cover, Double(node.targetRect.bottom + shift - frame.top))
        }
        return cover
    }

    private func revealAim(center: Bool, vpIndex: Int, top: Double, size: Double,
                           offset: Double, maximum: Double, target: Int?) -> Double {
        let viewport = flatNodes[vpIndex]
        let band = visibleViewportBand(start: Double(viewport.targetRect.top), height: Double(viewport.targetRect.height))
        let cover = max(0, stickyRevealCover(viewport: vpIndex, target: target) - band.inset)
        let y = top - band.inset - cover
        let height = size + cover
        let aim = center
            ? y - max(0, band.height - height) * 0.5
            : ScrollEdgeMath.reveal(offset: offset, top: y, height: height, viewport: band.height,
                                    margin: Double(viewport.el.scrollMarginPts))
        return snapReveal(path: viewport.path, horizontal: false, raw: min(maximum, max(0, aim)),
                          start: y, size: height, viewport: band.height, margin: Double(viewport.el.scrollMarginPts),
                          estimated: target == nil)
    }

    /// The animation store uses Float screen coordinates. Once a distant
    /// reveal reaches the right Float bin, restore the exact document
    /// coordinate before measuring the final mounted row.
    @discardableResult
    func preserveRevealOffset(path: String, y: Double) -> Bool {
        guard wideScrollLayouts[path] != nil, let position = scrollOffsets[path] else { return false }
        let target = min(preciseScrollMax(path: path).y, max(0, y))
        guard Float(target) == position.y, preciseScrollOffset(path: path).y != target else { return false }
        setPreciseScrollY(target, path: path)
        return true
    }

    /// A glide never follows a new node reusing the old path. The only frame
    /// requiring another mount is one that reached the estimate before the row
    /// entered the current virtual window.
    internal func refineGlideReveal(at now: Double) {
        guard let reveal = scrollRequestsState.activeGlide, var glide = reveal.glide else { return }
        let path = reveal.viewport
        guard let index = nodeByPath[path], flatNodes[index].nodeId == glide.id,
              !flatNodes[index].effectiveInert, !subtreeExiting(index),
              flatNodes[index].el.layout.scrollAxes.contains(.vertical) else {
            scrollRequestsState.cancelGlide(viewport: path)
            return
        }
        let current = scrollOffsets[path]?.y ?? 0
        let maximum = preciseScrollMax(path: path).y
        let height = Double(flatNodes[index].targetRect.height)
        let gliding = scrollGlidingPaths.contains(path)
        glide.clampEstimate(maximum: maximum)
        let measure = glide.tick(offset: preciseScrollOffset(path: path).y, viewport: height, gliding: gliding)
        guard let row = scrollRequestsState.reveals.firstIndex(where: { $0.viewport == path }) else { return }
        scrollRequestsState.reveals[row].glide = glide
        guard measure else { return }
        let hit = mountedRevealTarget(reveal)
        let top: Double, size: Double
        if let hit {
            top = revealContentTop(node: hit.nodeIndex, rect: hit.rect, viewport: index, offset: current)
            size = Double(hit.rect.height)
        } else if let estimate = resolveVirtualRowBounds(forKey: reveal.key, scope: reveal.scope), estimate.vIdx == index {
            top = estimate.itemTop
            size = estimate.itemH
        } else {
            stopScroll(path)
            return
        }
        let target = revealAim(center: reveal.center, vpIndex: index, top: top, size: size,
                               offset: preciseScrollOffset(path: path).y, maximum: maximum, target: hit?.nodeIndex)
        let aim = scrollStore.target(NodeId.hash("scroll:" + path), Props.SCROLL).map {
            wideScrollLayouts[path] != nil && $0.y == Float(target) ? target : Double($0.y)
        }
        if !gliding, hit != nil, preserveRevealOffset(path: path, y: target) {
            scrollMovedSinceLastFrame = true
            updateScrollPositions(at: currentTime)
            if scrollRequiresCommit {
                needsCommit = true
                commitWhyPending |= scrollCommitWhy
            }
        }
        let effect = glide.refine(mounted: hit != nil, target: target, current: preciseScrollOffset(path: path).y,
                                  aim: aim, viewport: height, gliding: gliding)
        scrollRequestsState.reveals[row].glide = glide
        switch effect {
        case .settled:
            scrollRequestsState.reveals[row].glide = nil
            // The horizontal viewport may be inside the newly mounted row.
            if hit != nil, let (horizontal, x) = revealRowX(scope: reveal.scope, key: reveal.key),
               applyScrollOffsetRequest(path: horizontal, x: x, y: nil, glide: nil, cut: true,
                                        animNow: now, holdHover: false) {
                noteScrollSource(.programmatic, path: horizontal)
                scrollMovedSinceLastFrame = true
                if scrollRequiresCommit {
                    needsCommit = true
                    commitWhyPending |= scrollCommitWhy
                } else {
                    updateScrollPositions(at: currentTime)
                }
            }
            if !reveal.detached && flatNodes[index].el.layout.stickBottom &&
                preciseScrollOffset(path: path).y >= maximum - 0.5 {
                wasPinnedToBottom.insert(path)
            }
        case .retarget(let y):
            dropSlackAwayFromEnd(y, path: path)
            applyScrollOffsetRequest(path: path, x: nil, y: Float(y), glide: MotionTokens.GLIDE,
                                     cut: false, animNow: now, holdHover: false, preJump: false)
            noteScrollSource(.programmatic, path: path)
        case .mountAndRefine:
            needsCommit = true
            commitWhyPending |= CommitWhy.virtual
        case nil:
            break
        }
    }
}
