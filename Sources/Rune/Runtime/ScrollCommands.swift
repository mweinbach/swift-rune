import RuneMotion

internal struct ScrollCommands {
    var released: Set<String> = []
    var bottomGlides: Set<String> = []
    var wheelForward: (gesture: AttemptToken, target: NodeId)?
    var directPages: Set<Int> = []
    var pendingSources: [String: ScrollSource] = [:]
    var wideOffsets: [String: SIMD2<Double>] = [:]

    /// Multiple causes can alter the same viewport before a single report.
    mutating func note(_ source: ScrollSource, path: String) {
        let previous = pendingSources[path] ?? .none
        if source != previous { pendingSources[path] = previous.merged(with: source) }
    }

    func offset(_ value: Vec2, path: String) -> SIMD2<Double> {
        guard let precise = wideOffsets[path] else { return SIMD2(Double(value.x), Double(value.y)) }
        return SIMD2(
            Float(precise.x) == value.x ? precise.x : Double(value.x),
            Float(precise.y) == value.y ? precise.y : Double(value.y)
        )
    }

    mutating func store(_ value: SIMD2<Double>, path: String) {
        if value.x != Double(Float(value.x)) || value.y != Double(Float(value.y)) {
            wideOffsets[path] = value
        } else {
            wideOffsets.removeValue(forKey: path)
        }
    }

    mutating func record(
        _ request: ScrollOffsetRequest, path: String, offset: Vec2, maximum: SIMD2<Double>
    ) {
        // A glide can land short of the target while it is still travelling.
        var value = self.offset(offset, path: path)
        if let x = request.x64 {
            let aim = min(max(0, x), maximum.x)
            value.x = Float(aim) == offset.x ? aim : Double(offset.x)
        }
        if let y = request.y64 {
            let aim = min(max(0, y), maximum.y)
            value.y = Float(aim) == offset.y ? aim : Double(offset.y)
        }
        store(value, path: path)
    }
}

extension ScrollSource {
    internal func merged(with next: ScrollSource) -> ScrollSource {
        next.priority > priority ? next : self
    }

    internal var priority: Int {
        switch self {
        case .none: 0
        case .programmatic: 1
        case .edgeReturn: 2
        case .momentum: 3
        case .direct: 4
        }
    }
}

extension Runtime {
    /// Whether this viewport, or the vertical viewport containing the key,
    /// follows its content's bottom. A detached reader can still be at the end.
    public func scrollPinned(forKey key: String) -> Bool? {
        guard let index = scrollViewportForOffset(key: key, x: nil, y: 0) else { return nil }
        let node = flatNodes[index]
        return node.el.layout.stickBottom && wasPinnedToBottom.contains(node.path)
            && !scrollCommands.released.contains(node.path)
    }

    public func scrollOffset64(forKey key: String) -> SIMD2<Double> {
        scrollOffsetF64(forKey: key) ?? .zero
    }

    internal func noteScrollSource(_ source: ScrollSource, path: String) {
        guard source != .none else { return }
        scrollCommands.note(source, path: path)
        sync2921.scrollSources[path] = scrollCommands.pendingSources[path]
    }

    internal func takeScrollSource(path: String) -> ScrollSource {
        scrollCommands.pendingSources.removeValue(forKey: path) ?? .none
    }

    /// Consume the part of a growth gap that now fits in the document. Keep
    /// any gap beyond the end so a reader looking at those rows sees no jump.
    internal func adjustRequestedSlack(_ target: Double, path: String) {
        guard var slack = slice2State.scrollSlacks[path], target.isFinite else { return }
        let limit = preciseScrollMax(path: path).y
        if target < limit - 1e-6 {
            slack = .landed(window: slack.window)
        } else {
            let previous = preciseScrollOffset(path: path).y
            guard slack.fold(into: previous, maximum: limit) != previous else { return }
        }
        slice2State.scrollSlacks[path] = slack
        slice2State.scrollExtraYByPath[path] = slack.height
    }

    /// Resolve against the latest jump or the destination of a running glide.
    /// An omitted lane keeps its current position and running motion.
    private func resolveRelativeOffset(_ request: inout ScrollOffsetRequest, path: String) {
        let axes = nodeByPath[path].map { flatNodes[$0].el.layout.scrollAxes } ?? .both
        var base = preciseScrollOffset(path: path)
        let maximum = preciseScrollMax(path: path)
        let aims = scrollOffsetAims[path]
        if let glide = aims?.lanes[0] { base.x = Double(glide.aim) }
        if let glide = aims?.lanes[1] { base.y = Double(glide.aim) }
        else if axes.contains(.vertical), request.y64?.isFinite == true,
                let slack = slice2State.scrollSlacks[path] {
            base.y += Double(slack.height)
        }

        func relative(_ delta: Double?, _ horizontal: Bool) -> Double? {
            guard let delta, delta.isFinite,
                  axes.contains(horizontal ? .horizontal : .vertical) else { return nil }
            let index = horizontal ? 0 : 1
            let limit = maximum[index].isFinite ? max(0, maximum[index]) : 0
            let start = min(limit, max(0, base[index]))
            let end = start + delta
            guard end.isFinite else { return nil }
            let raw = min(limit, max(0, end))
            let direction: Double = raw == start ? 0 : raw > start ? 1 : -1
            return snapOffset(path: path, horizontal: horizontal, raw: raw,
                              start: raw == start ? nil : start, direction: direction)
        }
        request.x64 = relative(request.x64, true)
        request.y64 = relative(request.y64, false)
        request.relative = false
    }

    @discardableResult
    internal func applyOffset(_ req: ScrollOffsetRequest, to path: String, cut: Bool, at time: Double) -> Bool {
        var req = req
        if req.relative {
            resolveRelativeOffset(&req, path: path)
            guard req.x64 != nil || req.y64 != nil else { return false }
        } else if scrollSnaps[path] != nil {
            if let x = req.x64 { req.x64 = snapOffset(path: path, horizontal: true, raw: x) }
            if let y = req.y64 { req.y64 = snapOffset(path: path, horizontal: false, raw: y) }
        }
        if let target = req.y64 {
            if !slice2State.scrollSlacks.isEmpty { adjustRequestedSlack(target, path: path) }
            scrollRequestsState.cancelGlide(viewport: path)
            if let index = nodeByPath[path], flatNodes[index].el.scrollBottomStop != nil {
                commandedBottomStops.insert(path)
            }
        }
        let before = scrollOffsets[path] ?? .zero
        let prior = preciseScrollOffset(path: path)
        let moved = applyScrollOffsetRequest(path: path, x: req.x, y: req.y, glide: req.glide,
            cut: cut, animNow: time, recordJump: true, hand: req.hand, preJump: req.preJump)
        let after = scrollOffsets[path] ?? .zero
        let maximum = preciseScrollMax(path: path)
        scrollCommands.record(req, path: path, offset: after, maximum: maximum)
        let current = preciseScrollOffset(path: path)
        let shifted = abs(current.y - prior.y) > 1e-3 || abs(current.x - prior.x) > 1e-3
        if before != after || moved || shifted { noteScrollSource(req.source, path: path) }
        if shifted && !moved && before == after {
            scrollMovedByHand.insert(path)
            pendingScrollJumpPaths.remove(path)
            if !req.hand { armScrollNudge(path: path, at: currentTime) }
        }
        if maximum.y - current.y > 1 { wasPinnedToBottom.remove(path) }
        return moved || (shifted && before == after)
    }

    /// An exhausted, detached viewport re-arms only when no parent consumes
    /// the wheel. Chaining to an outer viewport leaves the reader detached.
    internal func rearmReleasedBottom(path: String, at y: Float) {
        guard scrollCommands.released.contains(path), y >= (scrollMaxExtents[path]?.y ?? 0) - 0.5 else { return }
        scrollCommands.released.remove(path)
        wasPinnedToBottom.insert(path)
    }

    @discardableResult
    internal func releaseBottoms(_ keys: [String]) -> Bool {
        var changed = false
        for key in keys {
            guard let index = scrollViewportForOffset(key: key, x: nil, y: 0),
                  flatNodes[index].el.layout.stickBottom else { continue }
            let path = flatNodes[index].path
            let pin = wasPinnedToBottom.remove(path) != nil
            let nid = NodeId.hash("scroll:" + path)
            let target = scrollStore.target(nid, Props.SCROLL)?.y
            let maximum = scrollMaxExtents[path]?.y ?? 0
            let glidingToEnd = scrollGlidingPaths.contains(path) && target.map { $0 >= maximum - 0.5 } == true
                && scrollCommands.bottomGlides.contains(path)
            if glidingToEnd {
                // Stop the vertical lane only. A horizontal glide can continue.
                let current = scrollOffsets[path] ?? .zero
                applyScrollOffsetRequest(path: path, x: nil, y: current.y, glide: nil, cut: true,
                                         animNow: currentTime, holdHover: false)
                wasPinnedToBottom.remove(path)
            }
            if scrollCommands.released.insert(path).inserted || pin || glidingToEnd { changed = true }
            scrollRequestsState.releasePin(viewport: path)
            slice2State.scrollSlacks[path]?.follow = false
            updateScrollMode(forPath: path, event: .unpin)
        }
        return changed
    }
}

extension ScrollRequestsState {
    mutating func releasePin(viewport: String) {
        for index in reveals.indices where reveals[index].viewport == viewport {
            reveals[index].atEnd = false
            reveals[index].detached = true
        }
    }
}
