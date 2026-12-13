import RuneMotion

/// A gesture that was declined at its start stays declined until its end.
/// Wheel zoom passes outside this table, even while a pinch is in flight.
internal enum PhasedOwner {
    case idle
    case owned(String)
    case declined
}

internal struct GestureOwners {
    var magnify = PhasedOwner.idle
    var rotate = PhasedOwner.idle
    var pan = PhasedOwner.idle
    var generation: UInt64 = 0

    mutating func cancel() {
        generation &+= 1
        magnify = .idle
        rotate = .idle
        pan = .idle
    }
}

extension Runtime {
    /// Keep delivery synchronous for callers that use the handled result. Once
    /// Began selects an owner, resolve that path anew on every sample. A changed
    /// or ended event outside a stream is an ordinary hit-tested gesture.
    /// Safari asks whether to reserve a gesture before sending its first
    /// deltas. Walk the same hit chain as delivery without invoking a handler.
    func hasMagnifyOrRotate(at point: Vec2) -> Bool {
        var index = gestureStartIndex(at: point)
        while let i = index, flatNodes.indices.contains(i), hoverAllowed(i), !subtreeExiting(i) {
            let node = flatNodes[i]
            if !node.effectiveInert, node.el.hasAuthoredHandlers,
               node.el.handlers.onMagnify != nil || node.el.handlers.onRotate != nil { return true }
            if node.el.isModal { break }
            index = node.parentIndex
        }
        return false
    }

    private func offerPhasedGesture(
        _ key: WritableKeyPath<GestureOwners, PhasedOwner>?,
        phase: GesturePhase,
        point: Vec2,
        hit: Vec2,
        now: Double,
        invoke: (FlatNode, Vec2, inout Tx) -> Bool?
    ) -> Bool {
        let ending = phase == .ended || phase == .cancelled
        let prior: PhasedOwner = key.map { gestureOwners[keyPath: $0] } ?? .idle
        let generation = gestureOwners.generation
        let locked: Bool
        var index: Int?
        if phase == .began {
            index = gestureStartIndex(at: hit)
            locked = false
        } else {
            switch prior {
            case .owned(let path):
                index = nodeByPath[path]
                locked = true
            case .declined:
                if ending, let key { gestureOwners[keyPath: key] = .idle }
                return false
            case .idle:
                index = gestureStartIndex(at: point)
                locked = false
            }
        }
        let captures = phase == .began || locked
        let timing = InteractionGate.isOn
            ? beginInteraction(key == \.pan ? "on_wheel" : "gesture", 2, index.map { flatNodes[$0].path }) : nil
        defer { endInteraction(timing) }
        if let key, captures { gestureOwners[keyPath: key] = ending ? .idle : .declined }
        while let current = index, flatNodes.indices.contains(current),
              hoverAllowed(current), !subtreeExiting(current) {
            let node = flatNodes[current]
            if node.el.hasAuthoredHandlers, let local = contactPosition(current, window: point) {
                var tx = makeTx(at: now, source: current)
                if let answer = invoke(node, local, &tx) {
                    let handled = Tx.took(answer, &tx)
                    if handled, captures, !ending, let key {
                        gestureOwners[keyPath: key] = .owned(node.path)
                    }
                    applyTx(tx, at: now, markDirtyIfNotLiveOnly: handled)
                    if handled || generation != gestureOwners.generation { return handled }
                }
            }
            if locked || node.el.isModal { break }
            index = node.parentIndex
        }
        return false
    }

    @discardableResult
    internal func deliverMagnify(_ event: MagnifyEvent, point: Vec2, hit: Vec2, now: Double) -> Bool {
        offerPhasedGesture(
            event.wheel ? nil : \.magnify,
            phase: event.cancelled ? .ended : event.phase, point: point, hit: hit, now: now
        ) { node, local, tx in
            invokeInputHandler(&tx, element: node.path, onFailure: Optional(true)) { state, tx in
                node.el.handlers.onMagnify?(&state, event.at(local.x, local.y), &tx)
            }
        }
    }

    @discardableResult
    internal func deliverRotate(_ event: RotateEvent, point: Vec2, hit: Vec2, now: Double) -> Bool {
        offerPhasedGesture(
            \.rotate, phase: event.cancelled ? .ended : event.phase, point: point, hit: hit, now: now
        ) { node, local, tx in
            invokeInputHandler(&tx, element: node.path, onFailure: Optional(true)) { state, tx in
                node.el.handlers.onRotate?(&state, event.at(local.x, local.y), &tx)
            }
        }
    }

    @discardableResult
    internal func deliverTouchWheel(_ event: WheelEvent, point: Vec2, hit: Vec2, now: Double) -> Bool {
        offerPhasedGesture(
            \.pan, phase: event.cancelled ? .ended : event.phase, point: point, hit: hit, now: now
        ) { node, local, tx in
            guard let handler = node.el.handlers.onWheel else { return nil }
            let answer = invokeInputHandler(&tx, element: node.path, onFailure: true) { state, tx in
                handler(&state, event.at(local.x, local.y), &tx)
            }
            if case .release? = tx.takeWheelRoute() { return false }
            return answer
        }
    }

    @discardableResult
    public func magnifyEvent(_ event: MagnifyEvent, now: Double? = nil) -> Bool {
        magnify(event, at: Vec2(event.x, event.y), now: now ?? currentTime)
    }

    @discardableResult
    public func rotateEvent(_ event: RotateEvent, now: Double? = nil) -> Bool {
        rotate(event, at: Vec2(event.x, event.y), now: now ?? currentTime)
    }
}
