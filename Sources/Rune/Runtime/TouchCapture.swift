import RuneMotion

internal struct QueuedContact {
    var order: UInt64
    var id: UInt64
    var phase: TouchPhase
    var position: Vec2
    var time: Double
    var holdClock: Double?
    var arrival: Double?
    var telemetry: PointerTelemetry?
    var chain: [String]
}

internal struct TouchCapture<State> {
    var order: UInt64
    var path: String
    var last: TouchContact
    var handler: (inout State, TouchContact, inout Tx) -> Bool
}

extension Runtime {
    /// Contacts remain bound to a stable path. Look up the current handler
    /// after each view update, keeping the old one solely for cancellation.
    private func touchTarget(_ path: String) -> (Int, (inout State, TouchContact, inout Tx) -> Bool)? {
        guard let i = nodeByPath[path], hoverAllowed(i), !subtreeExiting(i),
              let f = flatNodes[i].el.handlers.onTouch else { return nil }
        return (i, f)
    }

    /// Unlike hit testing, implicit capture deliberately ignores bounds and
    /// clipping after the initial press. Reverse transforms even outside.
    internal func contactPosition(_ i: Int, window: Vec2) -> Vec2? {
        let node = flatNodes[i]
        let geometry = hitGeometryByPath[node.path]
        let rect = geometry?.rect ?? presentedRectByPath[node.path] ?? node.targetRect
        let p: Vec2
        if let turn = geometry?.turn {
            guard let mapped = turn.unturnPoint(window) else { return nil }
            p = mapped
        } else {
            p = window
        }
        let sx = node.localSize.x > 0 ? rect.width / node.localSize.x : node.inheritedScale
        let sy = node.localSize.y > 0 ? rect.height / node.localSize.y : node.inheritedScale
        return Vec2((p.x - rect.x) / max(1e-4, sx), (p.y - rect.y) / max(1e-4, sy))
    }

    private func contactSample(
        _ i: Int, id: UInt64, phase: TouchPhase, window: Vec2, time: Double,
        last: TouchContact? = nil
    ) -> TouchContact? {
        guard let local = contactPosition(i, window: window) else { return nil }
        var event = TouchContact(id: id, phase: phase)
        event.x = local.x
        event.y = local.y
        event.w = flatNodes[i].localSize.x
        event.h = flatNodes[i].localSize.y
        event.startX = last?.startX ?? local.x
        event.startY = last?.startY ?? local.y
        event.windowX = window.x
        event.windowY = window.y
        event.time = time
        let fallback = phase == .cancelled ? last?.telemetry : nil
        event.telemetry = pointerTelemetry.active ?? fallback ?? .touch(id)
        return event
    }

    @discardableResult
    private func deliverTouchCapture(_ capture: TouchCapture<State>) -> Bool {
        let event = capture.last
        var tx = makeTx(at: event.time, sourcePath: capture.path)
        let traceTiming = beginInteraction("on_touch", 2, capture.path)
        defer { endInteraction(traceTiming) }
        let took = Tx.took(invokeInputHandler(&tx, element: capture.path, onFailure: true) { state, tx in capture.handler(&state, event, &tx) }, &tx)
        guard !tx.discardedForPanic else { return false }
        applyTx(tx, at: event.time, markDirtyIfNotLiveOnly: took)
        return true
    }

    @discardableResult
    private func cancelTouchCapture(_ capture: TouchCapture<State>, at now: Double) -> Bool {
        var removed = capture
        if let (i, fresh) = touchTarget(capture.path) {
            removed.handler = fresh
            let p = Vec2(capture.last.windowX, capture.last.windowY)
            if let local = contactPosition(i, window: p) {
                removed.last.x = local.x
                removed.last.y = local.y
                removed.last.w = flatNodes[i].localSize.x
                removed.last.h = flatNodes[i].localSize.y
            }
        }
        removed.last.phase = .cancelled
        removed.last.time = now.isFinite ? now : currentTime
        return deliverTouchCapture(removed)
    }

    /// Detach all owners before calling out. A cancellation can itself request
    /// cancelPointer or start a new contact with a just-released id.
    @discardableResult
    internal func cancelTouchCaptures(at now: Double) -> Bool {
        touchQueueEpoch &+= 1
        pendingTouches.removeAll(keepingCapacity: true)
        heldContacts.removeAll(keepingCapacity: true)
        guard !touchCaptures.isEmpty else { return false }
        let removed = touchCaptures.values.sorted { $0.order < $1.order }
        touchCaptures.removeAll(keepingCapacity: true)
        for capture in removed {
            guard cancelTouchCapture(capture, at: now) else { break }
        }
        return true
    }

    internal func syncTouchCaptures(at now: Double) {
        guard !touchCaptures.isEmpty else { return }
        var removed: [TouchCapture<State>] = []
        for id in Array(touchCaptures.keys) {
            guard let capture = touchCaptures[id] else { continue }
            if let (_, fresh) = touchTarget(capture.path) {
                touchCaptures[id]?.handler = fresh
            } else {
                touchCaptures.removeValue(forKey: id)
                if heldContacts[id]?.order == capture.order { heldContacts.removeValue(forKey: id) }
                removed.append(capture)
            }
        }
        removed.sort { $0.order < $1.order }
        for capture in removed {
            guard cancelTouchCapture(capture, at: now) else { break }
        }
    }

    /// Preserve the synchronous path when no raw handlers are interested. Once
    /// a callback has to run, queue subsequent contacts in arrival order too:
    /// a declined finger can be the missing half of a built-in pinch.
    internal func enqueueTouchContact(
        id: UInt64, phase: TouchPhase, at p: Vec2, time: Double, holdClock: Double?
    ) -> Bool {
        guard layoutObservers.hasRawTouch || !pendingTouches.isEmpty || heldContacts[id] != nil else { return false }
        var chain: [String] = []
        let order: UInt64
        if phase == .started {
            var index = rawGestureStartIndex(at: p)
            while let i = index, hoverAllowed(i), !subtreeExiting(i) {
                let node = flatNodes[i]
                if node.el.hasAuthoredHandlers, node.el.handlers.onTouch != nil { chain.append(node.path) }
                if node.el.isModal { break }
                index = node.parentIndex
            }
            if chain.isEmpty && pendingTouches.isEmpty && heldContacts[id] == nil { return false }
            touchCaptureSequence &+= 1
            order = touchCaptureSequence
            heldContacts[id] = (order, p)
        } else {
            guard !pendingTouches.isEmpty || heldContacts[id] != nil else { return false }
            order = heldContacts[id]?.order ?? 0
            if phase == .moved { heldContacts[id]?.point = p }
            else { heldContacts.removeValue(forKey: id) }
        }
        pendingTouches.append(QueuedContact(
            order: order, id: id, phase: phase, position: p, time: time, holdClock: holdClock,
            arrival: InputTime.arrival(), telemetry: pointerTelemetry.active, chain: chain
        ))
        return true
    }

    internal func dispatchPendingTouches() {
        guard !pendingTouches.isEmpty else { return }
        let queue = pendingTouches
        pendingTouches = []
        let epoch = touchQueueEpoch
        for event in queue {
            guard touchQueueEpoch == epoch else { break }
            InputTime.withArrival(event.arrival) {
                let old = replacePointerTelemetry(event.telemetry)
                let oldID = pointerTelemetry.touchEventId
                pointerTelemetry.touchEventId = event.id
                defer {
                    pointerTelemetry.touchEventId = oldID
                    replacePointerTelemetry(old)
                }
                if !routeTouchContact(event), epoch == touchQueueEpoch {
                    if heldContacts[event.id]?.order == event.order { heldContacts.removeValue(forKey: event.id) }
                    builtinTouch(id: event.id, phase: event.phase, at: event.position, time: event.time,
                                 holdClock: event.holdClock)
                }
            }
        }
    }

    /// Return true when this contact belongs to a raw callback. A declined
    /// start falls through to the existing single and multi-finger machines.
    private func routeTouchContact(_ queued: QueuedContact) -> Bool {
        let id = queued.id, phase = queued.phase, p = queued.position, time = queued.time
        if phase == .started {
            let epoch = touchQueueEpoch
            if let previous = touchCaptures.removeValue(forKey: id) {
                cancelTouchCapture(previous, at: time)
            } else if let previous = sync2921.activeTouches[id] {
                builtinTouch(id: id, phase: .cancelled, at: previous.pos, time: time, holdClock: nil)
            }
            guard touchQueueEpoch == epoch else { return true }
            var pending: Tx?
            for path in queued.chain {
                if let (i, f) = touchTarget(path),
                   let event = contactSample(i, id: id, phase: phase, window: p, time: time) {
                    var tx = pending ?? makeTx(at: time)
                    let traceTiming = beginInteraction("on_touch", 2, path)
                    defer { endInteraction(traceTiming) }
                    let took = Tx.took(invokeInputHandler(&tx, element: path, onFailure: true) { state, tx in f(&state, event, &tx) }, &tx)
                    // Failure consumes this action and retires the entire
                    // stage. Never recreate a retired touch capture.
                    guard touchQueueEpoch == epoch else { return true }
                    if took {
                        if isNodeLocalOnly(i) { tx.localOnly() }
                        touchCaptures[id] = TouchCapture(order: queued.order, path: path,
                                                         last: event, handler: f)
                        applyTx(tx, at: time)
                        return true
                    }
                    pending = tx
                }
            }
            if let pending {
                applyTx(pending, at: time, markDirtyIfNotLiveOnly: false)
                if pending.cancelPointerRequested { return true }
            }
            return false
        }
        guard var capture = touchCaptures[id], capture.order == queued.order else { return false }
        guard let (i, fresh) = touchTarget(capture.path),
              let event = contactSample(i, id: id, phase: phase, window: p, time: time, last: capture.last) else {
            touchCaptures.removeValue(forKey: id)
            if heldContacts[id]?.order == capture.order { heldContacts.removeValue(forKey: id) }
            cancelTouchCapture(capture, at: time)
            return true
        }
        capture.last = event
        capture.handler = fresh
        if phase == .moved { touchCaptures[id] = capture }
        else { touchCaptures.removeValue(forKey: id) }
        deliverTouchCapture(capture)
        return true
    }

    /// A ray can miss the application plane during capture. Use the contact's
    /// own last mapped point for terminal events, keeping other fingers intact.
    @discardableResult
    public func dispatchMappedTouch(id: UInt64, phase: TouchPhase, at point: Vec2?, time: Double) -> Bool {
        dispatchMappedTouch(id: id, phase: phase, at: point, time: time, holdClock: nil)
    }

    @discardableResult
    internal func dispatchMappedTouch(
        id: UInt64, phase: TouchPhase, at point: Vec2?, time: Double, holdClock: Double?
    ) -> Bool {
        if let point, point.x.isFinite, point.y.isFinite {
            touch(id: id, phase: phase, at: point, time: time, holdClock: holdClock)
            return true
        }
        guard phase == .ended || phase == .cancelled, touching() else { return false }
        let last = touchCaptures[id].map { Vec2($0.last.windowX, $0.last.windowY) }
            ?? heldContacts[id]?.point ?? sync2921.activeTouches[id]?.pos ?? pointer() ?? .zero
        touch(id: id, phase: .cancelled, at: last, time: time, holdClock: holdClock)
        return true
    }
}
