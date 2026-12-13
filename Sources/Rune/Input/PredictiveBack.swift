public typealias BackGestureHandler<State> = (inout State, BackGestureEvent, inout Tx) -> Bool

extension El {
    /// Handles a predictive Back phase at this surface. Return false to
    /// offer that phase to the next eligible surface or to the application.
    public consuming func onBackGesture(_ handler: @escaping BackGestureHandler<State>) -> Self {
        var copy = self
        copy.handlers.onBackGesture = handler
        return copy
    }
}

extension Runtime {
    private func allowsPredictiveBack(_ index: Int) -> Bool {
        let node = flatNodes[index]
        return !node.isHidden && !node.effectiveInert && !subtreeExiting(index)
            && a11yModalMember(node.path) != false
    }

    /// Includes surfaces which can consume the ordinary Escape fallback
    /// even if no control implements interactive Back progress.
    public func hasBackGestureHandler() -> Bool {
        guard !isPanicked else { return false }
        if onBackGesture != nil || escapeModalPath() != nil ||
           focusedPath.flatMap({ focusedInputElement(at: $0) }) != nil { return true }
        for i in flatNodes.indices {
            let handlers = flatNodes[i].el.handlers
            guard handlers.onEscape != nil || handlers.onBackGesture != nil, allowsPredictiveBack(i) else { continue }
            if handlers.onEscape != nil || !isNodeDisabled(i) { return true }
        }
        return false
    }

    @discardableResult
    public func handleBackGesture(_ event: BackGestureEvent) -> Bool { backGesture(event) }

    /// Route the normalized event in descending escape-band and paint order.
    /// Declining a phase clears provisional live-only and local-only flags.
    @discardableResult
    public func backGesture(_ event: BackGestureEvent) -> Bool {
        guard !inBackGesture, !isPanicked, let event = event.sanitized() else { return false }
        inBackGesture = true
        defer { inBackGesture = false }
        enterWindowTurn()
        defer { leaveWindowTurn() }
        var candidates = [(index: Int, band: Int32, order: Int, handler: BackGestureHandler<State>)]()
        let order = paintOrderPaths
        for i in flatNodes.indices {
            let node = flatNodes[i]
            guard let hook = node.el.handlers.onBackGesture, allowsPredictiveBack(i), !isNodeDisabled(i) else { continue }
            candidates.append((i, effectiveEscapeBand(i)?.rank ?? EscapeBand.default.rank,
                               order.firstIndex(of: node.path) ?? i, hook))
        }
        guard !candidates.isEmpty || onBackGesture != nil else { return false }
        candidates.sort { left, right in
            left.band != right.band ? left.band > right.band : left.order > right.order
        }
        let time = currentTime
        var tx = makeTx(at: time)
        func offer(_ callback: BackGestureHandler<State>) -> Bool {
            let accepted = invokeInputHandler(&tx, onFailure: false) { state, tx in
                callback(&state, event, &tx)
            }
            return Tx.took(accepted, &tx)
        }
        for candidate in candidates {
            if offer(candidate.handler) {
                if isNodeLocalOnly(candidate.index) { tx.localOnly() }
                applyTx(tx, at: time, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested, liveOnlyLabel: "onBackGesture")
                return true
            }
            if tx.discardedForPanic || isPanicked { return false }
        }
        guard let app = onBackGesture, offer(app) else { return false }
        applyTx(tx, at: time, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested, liveOnlyLabel: "onBackGesture")
        return true
    }
}
