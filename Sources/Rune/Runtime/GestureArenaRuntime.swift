import RuneMotion

private typealias ArenaCallback<State> = (inout State, ArenaOutput, inout Tx) -> Void
private let mouseArenaContact = UInt64.max

private struct ArenaParticipant<State> {
    var path: String
    var key: String?
    var members: Range<Int>
    var handler: ArenaCallback<State>
    var lastWindow: Vec2
    var lastLocal: Vec2

    func has(_ status: ArenaMemberStatus, in arena: GestureArena) -> Bool {
        members.contains { arena.memberStatus(ArenaMemberId(rawValue: UInt32($0))) == status }
    }
}

private final class ActiveGesture<State> {
    let arena = GestureArena()
    var participants: [ArenaParticipant<State>] = []
    var sequence: UInt64 = 0
    var touch: Bool
    var suppressed = false
    var timeOffset: Double?
    var heldContenders: [ArenaMemberId] = []
    var activation: PressActivation?

    init(touch: Bool, activation: PressActivation?) {
        self.touch = touch
        self.activation = activation
    }

    /// A device clock may have a different epoch. Preserve elapsed input
    /// time while aligning this sequence's deadlines with the frame clock.
    func time(_ time: Double, frame: Double) -> Double {
        guard time.isFinite else { return frame }
        if !touch { return time }
        if timeOffset == nil { timeOffset = frame - time }
        let mapped = time + (timeOffset ?? 0)
        return mapped.isFinite ? mapped : frame
    }

    var finished: Bool {
        arena.state == .resolved && (arena.winners.isEmpty || (arena.contacts.isEmpty && !arena.isHeld))
    }

    var holderWon: Bool {
        heldContenders.contains { arena.winners.contains($0) }
    }
}

private struct GestureDelivery<State> {
    var sequence: UInt64
    var path: String
    var output: ArenaOutput
    var fallback: ArenaCallback<State>
    var cancelled: Bool
    var activation: PressActivation?
    var arrival: Double?
}

internal struct GestureBridge<State> {
    fileprivate var active: ActiveGesture<State>?
    fileprivate var queue: [GestureDelivery<State>] = []
    fileprivate var sequence: UInt64 = 0
    fileprivate var cancelledThrough: UInt64 = 0
    var hasPending: Bool { !queue.isEmpty }
    var nextDeadline: Double? { active?.arena.nextDeadline }
    var hasMouse: Bool { active?.touch == false && active?.arena.contacts.isEmpty == false }
    var hasTouch: Bool { active?.touch == true && active?.arena.contacts.isEmpty == false }

    func rebindPath(from old: String, to next: String) {
        guard let active else { return }
        for i in active.participants.indices where active.participants[i].path == old {
            active.participants[i].path = next
        }
    }

    func windowMoved(dx: Float, dy: Float) {
        guard let active else { return }
        for i in active.participants.indices {
            active.participants[i].lastWindow.x -= dx
            active.participants[i].lastWindow.y -= dy
        }
    }
}

private extension RecognizerOutput {
    var isCancelled: Bool {
        switch self {
        case .tap, .doubleTap, .longPress: return false
        case .pan(_, _, _, _, _, _, _, let cancelled),
             .pinch(_, _, _, _, _, let cancelled),
             .rotate(_, _, _, _, _, let cancelled): return cancelled
        }
    }

    func mapPosition(_ local: (Vec2) -> Vec2) -> Self {
        switch self {
        case .tap(let p, let t): return .tap(pos: local(p), time: t)
        case .doubleTap(let p, let t): return .doubleTap(pos: local(p), time: t)
        case .longPress(let p, let t): return .longPress(pos: local(p), time: t)
        case .pan(let phase, let p, let dx, let dy, let x, let y, let t, let cancelled):
            return .pan(phase: phase, pos: local(p), dx: dx, dy: dy, totalDx: x, totalDy: y,
                        time: t, cancelled: cancelled)
        case .pinch(let phase, let mid, let delta, let count, let t, let cancelled):
            return .pinch(phase: phase, mid: local(mid), delta: delta, contactCount: count,
                          time: t, cancelled: cancelled)
        case .rotate(let phase, let mid, let degrees, let count, let t, let cancelled):
            return .rotate(phase: phase, mid: local(mid), degrees: degrees, contactCount: count,
                           time: t, cancelled: cancelled)
        }
    }
}

extension Runtime {
    private func arenaVisible(_ i: Int) -> Bool {
        let node = flatNodes[i]
        guard node.targetRect.width > 0, node.targetRect.height > 0 else { return false }
        var cursor: Int? = i
        while let index = cursor {
            if flatNodes[index].el.opacity <= 0.001 { return false }
            cursor = flatNodes[index].parentIndex
        }
        return true
    }

    private func liveArenaHandler(_ path: String) -> (Int, ArenaCallback<State>)? {
        guard let i = nodeByPath[path], hoverAllowed(i), !subtreeExiting(i), !isNodeDisabled(i),
              arenaVisible(i), let handler = flatNodes[i].el.handlers.onGestureArena else { return nil }
        return (i, handler)
    }

    private func arenaChain(_ pos: Vec2) -> [Int] {
        guard layoutObservers.hasGestureArena else { return [] }
        var i = rawGestureStartIndex(at: pos)
        var result: [Int] = []
        while let index = i, hoverAllowed(index), !subtreeExiting(index) {
            let node = flatNodes[index]
            if node.el.hasAuthoredHandlers, node.el.handlers.onGestureArena != nil,
               !isNodeDisabled(index), arenaVisible(index) {
                result.append(index)
            }
            i = node.parentIndex
        }
        return result
    }

    private func queueArena(_ active: ActiveGesture<State>, _ outputs: [ArenaOutput], cancelled: Bool = false) {
        for item in outputs {
            guard let index = active.participants.firstIndex(where: {
                $0.members.contains(Int(item.member.rawValue))
            }) else { continue }
            var participant = active.participants[index]
            let mapped = item.output.mapPosition { p in
                if let i = nodeByPath[participant.path], let local = contactPosition(i, window: p) {
                    participant.lastWindow = p
                    participant.lastLocal = local
                    return local
                }
                return Vec2(participant.lastLocal.x + (p.x - participant.lastWindow.x),
                            participant.lastLocal.y + (p.y - participant.lastWindow.y))
            }
            active.participants[index] = participant
            gestureBridge.queue.append(GestureDelivery(sequence: active.sequence, path: participant.path,
                        output: ArenaOutput(member: item.member, output: mapped), fallback: participant.handler,
                        cancelled: cancelled || mapped.isCancelled, activation: active.activation,
                        arrival: InputTime.arrival()))
        }
    }

    /// Cancel only the legacy owners, leaving independently captured raw
    /// contacts and the winning recognizers in control of their sequences.
    private func cancelLegacyForArena(at now: Double) {
        if slice2State.touchFinger != nil || pressedPath != nil || activeDrag != nil ||
            longPress.active != nil || selectionState.isDraggingSelection {
            cancelSingleTouchForGestureTakeover(at: now)
        }
        cancelActiveEdgeDrag(at: now)
        cancelTouchMulti(at: now, includingTrackpad: false)
        sync2921.activePressPointForTx = nil
        primaryPointerHeld = false
        longPress.mouse = nil
        cancelTouchHold()
        clearTitlebarPress()
        slice2State.autoscroll.cancel()
        armedDragOut = nil
        selectionState.armedForDrift = nil
        inputMachines.pressClicks.clear()
        inputMachines.firstDoubleClick = nil
        inputMachines.currentDoubleClickPair = nil
    }

    private func flushPreviousArena(_ active: ActiveGesture<State>) {
        if active.arena.state == .held, let deadline = active.arena.nextDeadline {
            let out = active.arena.advanceClock(deadline)
            queueArena(active, out, cancelled: active.arena.winners.isEmpty)
        } else {
            queueArena(active, active.arena.cancel(), cancelled: true)
        }
    }

    private func startArena(_ chain: [Int], id: UInt64, pos: Vec2, time: Double,
                            touch: Bool, activation: PressActivation?) -> Bool {
        guard !chain.isEmpty else { return false }
        let active = ActiveGesture<State>(touch: touch, activation: activation)
        for index in chain {
            let node = flatNodes[index]
            guard let setup = node.el.handlers.gestureArenaSetup,
                  let action = node.el.handlers.onGestureArena else { continue }
            let first = active.arena.memberCount
            setup(active.arena)
            let end = active.arena.memberCount
            if end > first {
                active.participants.append(ArenaParticipant(path: node.path, key: node.key,
                    members: first..<end, handler: action, lastWindow: pos,
                    lastLocal: contactPosition(index, window: pos) ?? .zero))
            }
        }
        guard !active.participants.isEmpty else { return false }
        gestureBridge.sequence &+= 1
        if gestureBridge.sequence == 0 {
            gestureBridge.sequence = 1
            gestureBridge.cancelledThrough = 0
        }
        active.sequence = gestureBridge.sequence
        return stepArena(active, .down(id, pos, active.time(time, frame: nowClock())).withTouch(touch))
    }

    internal func arenaDown(_ id: UInt64 = mouseArenaContact, at pos: Vec2, time: Double, touch: Bool) -> Bool {
        guard gestureBridge.active != nil || layoutObservers.hasGestureArena else { return false }
        let activation = touch ? nil : pressActivations.held(.primary)
        if let active = gestureBridge.active {
            gestureBridge.active = nil
            let arena = active.arena
            if !arena.contacts.isEmpty {
                if active.touch != touch || !touch {
                    queueArena(active, arena.cancel(), cancelled: true)
                } else {
                    let t = active.time(time, frame: nowClock())
                    if arena.contacts.get(id) != nil {
                        queueArena(active, arena.dispatch(.pointer(.cancel(id, pos, t))), cancelled: true)
                    }
                    if !active.finished { return stepArena(active, .down(id, pos, t)) }
                }
            } else if arena.state == .held && active.touch == touch {
                let chain = arenaChain(pos)
                let overlaps = active.participants.contains { participant in
                    participant.has(.pending, in: arena) && chain.contains { flatNodes[$0].path == participant.path }
                }
                if overlaps {
                    active.heldContenders = arena.holdingMembers
                    active.activation = activation
                    let t = active.time(time, frame: nowClock())
                    queueArena(active, arena.dispatch(.pointer(.down(id, pos, t).withTouch(touch))))
                    if arena.state != .resolved {
                        gestureBridge.active = active
                        return false
                    }
                    if active.holderWon {
                        active.suppressed = true
                        cancelLegacyForArena(at: time)
                        if !active.finished { gestureBridge.active = active }
                        return true
                    }
                } else {
                    flushPreviousArena(active)
                }
                return startArena(chain, id: id, pos: pos, time: time, touch: touch, activation: activation)
            } else {
                flushPreviousArena(active)
            }
        }
        return startArena(arenaChain(pos), id: id, pos: pos, time: time, touch: touch, activation: activation)
    }

    internal func arenaSample(_ id: UInt64 = mouseArenaContact, kind: ArenaPointerKind,
                              at pos: Vec2, time: Double, touch: Bool) -> Bool {
        guard let active = gestureBridge.active, active.touch == touch,
              active.arena.contacts.get(id) != nil else { return false }
        gestureBridge.active = nil
        return stepArena(active, ArenaPointerEvent(contactId: id, kind: kind, pos: pos,
                         time: active.time(time, frame: nowClock()), touch: touch))
    }

    private func stepArena(_ active: ActiveGesture<State>, _ event: ArenaPointerEvent) -> Bool {
        let noWinner = active.arena.winners.isEmpty
        let outputs = active.arena.dispatch(.pointer(event))
        queueArena(active, outputs, cancelled: event.kind == .cancel)
        if noWinner && !active.arena.winners.isEmpty {
            if !active.heldContenders.isEmpty && !active.holderWon {
                if active.arena.state == .resolved { return false }
            } else {
                active.suppressed = true
                cancelLegacyForArena(at: event.time)
            }
        }
        if !active.finished { gestureBridge.active = active }
        return active.suppressed
    }

    internal func fireArenaClock(at now: Double) {
        guard let active = gestureBridge.active else { return }
        gestureBridge.active = nil
        let noWinner = active.arena.winners.isEmpty
        queueArena(active, active.arena.advanceClock(now))
        if noWinner && !active.arena.winners.isEmpty && !active.arena.contacts.isEmpty {
            active.suppressed = true
            cancelLegacyForArena(at: now)
        }
        if !active.finished { gestureBridge.active = active }
    }

    @discardableResult
    internal func cancelGestureArena(invalidatePending: Bool) -> Bool {
        if invalidatePending { gestureBridge.cancelledThrough = gestureBridge.sequence }
        guard let active = gestureBridge.active else { return false }
        gestureBridge.active = nil
        queueArena(active, active.arena.cancel(), cancelled: true)
        return true
    }

    internal func syncGestureArena(at now: Double) {
        guard let active = gestureBridge.active else { return }
        gestureBridge.active = nil
        let arena = active.arena
        var live = false
        var dead: [ArenaMemberId] = []
        for index in active.participants.indices {
            var p = active.participants[index]
            if nodeByPath[p.path] == nil, let key = p.key {
                let candidates = flatNodes.lazy.filter {
                    matchesAuthoredKey($0.key, key) && SelectionMath.sameKeyedPath(p.path, $0.path)
                }.prefix(2)
                if candidates.count == 1, let node = candidates.first { p.path = node.path }
            }
            if let (_, handler) = liveArenaHandler(p.path) {
                p.handler = handler
                active.participants[index] = p
                if p.has(.pending, in: arena) || p.has(.accepted, in: arena) { live = true }
            } else if p.has(.accepted, in: arena) {
                queueArena(active, arena.cancel(), cancelled: true)
                return
            } else {
                for raw in p.members {
                    let id = ArenaMemberId(rawValue: UInt32(raw))
                    if arena.memberStatus(id) == .pending { dead.append(id) }
                }
            }
        }
        guard live else {
            queueArena(active, arena.cancel(), cancelled: true)
            return
        }
        let noWinner = arena.winners.isEmpty
        for id in dead { queueArena(active, arena.resolve(id, .reject)) }
        if noWinner && !arena.winners.isEmpty && !arena.contacts.isEmpty {
            if !active.heldContenders.isEmpty && !active.holderWon {
                if arena.state == .resolved { return }
            } else {
                active.suppressed = true
                cancelLegacyForArena(at: now)
            }
        }
        if !active.finished { gestureBridge.active = active }
    }

    /// Cancellation inside a callback may enqueue terminal samples. Drain
    /// them in order, dropping superseded non-terminal actions from that run.
    internal func dispatchPendingArena(at now: Double) {
        guard !gestureBridge.queue.isEmpty else { return }
        var i = 0
        while i < gestureBridge.queue.count {
            let action = gestureBridge.queue[i]
            i += 1
            if !action.cancelled && action.sequence <= gestureBridge.cancelledThrough { continue }
            let fresh = liveArenaHandler(action.path)
            guard let handler = fresh?.1 ?? (action.cancelled ? action.fallback : nil) else { continue }
            InputTime.withArrival(action.arrival) {
                var tx = makeTx(at: now, sourcePath: action.path)
                tx.pressActivationValue = action.activation
                let traceTiming = beginInteraction("on_gesture_arena", 2, action.path)
                defer { endInteraction(traceTiming) }
                invokeInputHandler(&tx, element: action.path) { state, tx in handler(&state, action.output, &tx) }
                applyTx(tx, at: now, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested)
            }
        }
        gestureBridge.queue.removeAll(keepingCapacity: true)
    }
}
