import RuneMotion

/// Find the first representable y for which max - y <= threshold. Rounding
/// the subtraction just once as max - threshold gives the wrong side near
/// cancellation. The finite Double domain needs at most 64 comparisons.
internal func farFromBottomOffsetCut(_ maximum: Double, _ threshold: Double) -> Double {
    let sign = UInt64(1) << 63
    func ordered(_ value: Double) -> UInt64 {
        let bits = value.bitPattern
        return bits & sign == 0 ? bits | sign : ~bits
    }
    func value(_ bits: UInt64) -> Double {
        Double(bitPattern: bits & sign == 0 ? ~bits : bits & ~sign)
    }

    guard maximum - (-Double.greatestFiniteMagnitude) > threshold else { return -.infinity }
    if maximum - Double.greatestFiniteMagnitude > threshold { return .infinity }
    var lo = ordered(-.greatestFiniteMagnitude), hi = ordered(.greatestFiniteMagnitude)
    while hi - lo > 1 {
        let mid = lo + (hi - lo) / 2
        if maximum - value(mid) > threshold { lo = mid } else { hi = mid }
    }
    return value(hi)
}

extension Runtime {
    /// Capture the intersection of the observer half-lines containing the
    /// logical scroll position. A new report is needed at the excluded end.
    func viewportThresholdBounds(_ viewport: Int) -> ScrollThresholdBounds? {
        guard flatNodes.indices.contains(viewport) else { return nil }
        let node = flatNodes[viewport], path = node.path
        guard !node.el.layout.scrollAxes.isEmpty else { return .unconstrained }
        let slack = slice2State.scrollSlacks[path]
        guard scrollOffsets[path] != nil, slice2State.scrollModes[path]?.hand.laid == nil,
              (slack?.height ?? 0) == 0, slack?.moving != true else { return nil }
        let maximum = preciseScrollMax(path: path).y
        let y = preciseScrollOffset(path: path).y
        guard y.isFinite, maximum.isFinite, maximum >= 0 else { return nil }
        var bounds = ScrollThresholdBounds(scrollMaxYPt: maximum)
        func intersect(_ cut: Double, below: Bool) {
            if below {
                bounds.maxPt = min(bounds.maxPt, cut)
                bounds.maxInclusive = false
            } else {
                bounds.minPt = max(bounds.minPt, cut)
            }
        }
        let atBottom = maximum - 1
        if node.el.layout.stickBottom {
            guard !wasPinnedToBottom.contains(path), y < atBottom else { return nil }
            intersect(atBottom, below: true)
        }
        let h = node.el.handlers
        if h.atBottomReport != nil { intersect(atBottom, below: y < atBottom) }
        if let spec = h.farFromBottomReport {
            let threshold = Double(farFromBottomThreshold(viewport, minimum: spec.min, frameKey: spec.frameKey))
            guard threshold.isFinite else { return nil }
            intersect(farFromBottomOffsetCut(maximum, threshold), below: maximum - y > threshold)
        }
        if let spec = h.nearTopReport {
            let threshold = Double(spec.threshold)
            guard threshold.isFinite else { return nil }
            intersect(threshold, below: y < threshold)
        }
        return bounds.minPt < bounds.maxPt ? bounds : nil
    }

    /// Arming before first delivery or on an unreported crossing would allow
    /// a subsequent pose frame to bypass the application callback.
    func viewportObserversReported(_ viewport: Int, at y: Double) -> Bool {
        guard flatNodes.indices.contains(viewport) else { return false }
        let node = flatNodes[viewport], path = node.path
        guard !node.el.layout.scrollAxes.isEmpty else { return true }
        let maximum = preciseScrollMax(path: path).y
        guard y.isFinite, maximum.isFinite, slice2State.scrollModes[path]?.hand.laid == nil else { return false }
        let h = node.el.handlers
        if h.atBottomReport != nil, atBottomStates[node.nodeId] != (y >= maximum - 1) { return false }
        if let spec = h.farFromBottomReport {
            let threshold = Double(farFromBottomThreshold(viewport, minimum: spec.min, frameKey: spec.frameKey))
            guard threshold.isFinite, farFromBottomStates[node.nodeId] == (maximum - y > threshold)
            else { return false }
        }
        if let spec = h.nearTopReport {
            guard spec.threshold.isFinite, nearTopStates[node.nodeId] == (y < Double(spec.threshold))
            else { return false }
        }
        return true
    }

    func retainedScrollObserversSettled() -> Bool {
        guard let content = presentBridge?.contents.first else { return true }
        guard let index = nodeIndexById[content.rootNode] else { return false }
        let node = flatNodes[index]
        guard !node.el.layout.scrollAxes.isEmpty else { return true }
        guard scrollOffsets[node.path] != nil, !pendingScrollThresholds.contains(where: { $0.path == node.path }) else { return false }
        let y = preciseScrollOffset(path: node.path).y
        return content.paintedCoverage.thresholdBounds.admits(y) && viewportObserversReported(index, at: y)
    }
}

enum ScrollThresholdKind { case atBottom, farFromBottom, nearTop }

extension Runtime {
    var wantsPendingPoseArm: Bool {
        guard !hasPendingInput, !isStale, let bridge = presentBridge else { return false }
        return bridge.wantsLazyPoseArm && !bridge.alreadyAttemptedArmForCurrentRev
    }

    func drainScrollThresholdReports(at now: Double) {
        guard !pendingScrollThresholds.isEmpty else { return }
        let batch = pendingScrollThresholds
        pendingScrollThresholds.removeAll(keepingCapacity: true)
        for (path, kind, value) in batch {
            if panicRecovery.caughtInFrame { break }
            guard let i = nodeByPath[path], flatNodes.indices.contains(i),
                  !flatNodes[i].isHidden, !subtreeExiting(i) else { continue }
            let h = flatNodes[i].el.handlers
            let callback: ((inout State, Bool) -> Bool)? = switch kind {
            case .atBottom: h.atBottomReport
            case .farFromBottom: h.farFromBottomReport?.handler
            case .nearTop: h.nearTopReport?.handler
            }
            guard let callback else { continue }
            var changed = false
            var tx = makeTx(at: now, source: i)
            dispatchScoped(&tx, element: path) { state, _ in changed = callback(&state, value) }
            if changed && !tx.discardedForPanic {
                applyTx(tx, at: now, markDirtyIfNotLiveOnly: true, external: false)
            }
        }
    }
}
