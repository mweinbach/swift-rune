import RuneMotion

/// Wayland provides no desktop positions for other toplevels. A private
/// wl_data_source lets the compositor route motion between surfaces without
/// exporting the typed payload. The MIME is an identity, never a data format.
internal struct WaylandAppDragMachine {
    typealias Action = WaylandDropMachine.SelectedAction
    static let prefix = "application/x-rune-app-drag-"
    static let operations: UInt32 = 1 | 2 // copy | move
    static let preferred: UInt32 = 2

    static func privateMime(pid: UInt32, nonce: UInt64, id: AppDragId) -> String {
        prefix + [UInt64(pid), nonce, id.raw].map { String($0, radix: 16) }.joined(separator: "-")
    }

    /// A native surface id is reusable. Every registration has a unique token.
    struct Surface: Equatable {
        var id: UInt32
        var token: UInt64
    }

    struct Source: Equatable {
        var id: AppDragId
        var mime: String
        var seat: UInt32
        var origin: Surface
        var version: UInt32
    }

    struct Offer: Equatable {
        var seat: UInt32
        var id: UInt32
        var version: UInt32
        var serial: UInt32
        var selected: Action
        var target: Surface?
        var point: Vec2
    }

    enum Step: Equatable {
        case hover(AppDragId, Vec2)
        case leave(AppDragId)
        case drop(AppDragId, Vec2)
        case end(AppDragId, outside: Bool)

        var id: AppDragId {
            switch self {
            case .hover(let id, _), .leave(let id), .drop(let id, _), .end(let id, _): id
            }
        }
    }

    enum Event {
        case start(Source, serial: UInt32)
        case enter(Offer)
        case motion(seat: UInt32, point: Vec2)
        case action(offer: UInt32, selected: Action)
        case leave(seat: UInt32)
        case replaced(seat: UInt32)
        case drop(seat: UInt32)
        case sourceCancelled(AppDragId)
        case sourceFinished(AppDragId)
        case cancelLocal(active: AppDragId?)
        case unregister(Surface)
        case seatRemoved(UInt32)
        case displayLost
        case shutdown
    }

    enum Effect: Equatable {
        case start(Source, serial: UInt32, actions: UInt32?)
        case accept(UInt32, serial: UInt32, mime: String?)
        case setActions(UInt32, allowed: UInt32, preferred: UInt32)
        case finishOffer(UInt32)
        case destroyOffer(UInt32)
        case destroySource(AppDragId)
        case enqueue(Surface, Step)
        case flush
    }

    enum State: Equatable {
        case idle
        case active(Source, Offer?)
        // Keep a v3 source alive until the compositor finishes or cancels it.
        case dropped(AppDragId, Surface)
    }

    private(set) var state: State = .idle

    var isActive: Bool { activeMime != nil }

    var activeMime: String? {
        if case .active(let source, _) = state { return source.mime }
        return nil
    }

    func matches(_ mimes: [String]) -> Bool {
        activeMime.map(mimes.contains) ?? false
    }

    func owns(seat: UInt32) -> Bool {
        if case .active(_, let offer) = state { return offer?.seat == seat }
        return false
    }

    func owns(offer id: UInt32) -> Bool {
        if case .active(_, let offer) = state { return offer?.id == id }
        return false
    }

    func origin(for id: AppDragId) -> Surface? {
        switch state {
        case .active(let source, _) where source.id == id: source.origin
        case .dropped(let drag, let origin) where drag == id: origin
        default: nil
        }
    }

    private static func reject(_ offer: Offer) -> [Effect] {
        var effects: [Effect] = [.accept(offer.id, serial: offer.serial, mime: nil)]
        if offer.version >= 3 { effects.append(.setActions(offer.id, allowed: 0, preferred: 0)) }
        return effects
    }

    private static func retire(_ offer: Offer?, id: AppDragId, leave: Bool) -> [Effect] {
        guard let offer else { return [] }
        var effects: [Effect] = []
        if leave, let target = offer.target { effects.append(.enqueue(target, .leave(id))) }
        effects.append(.destroyOffer(offer.id))
        return effects
    }

    mutating func step(_ event: Event) -> [Effect] {
        switch event {
        case .start(let source, let serial):
            var effects: [Effect] = []
            switch state {
            case .active(let previous, let offer):
                if previous.id == source.id { return [] }
                effects = Self.retire(offer, id: previous.id, leave: true)
                effects.append(.destroySource(previous.id))
            case .dropped(let id, _): effects.append(.destroySource(id))
            case .idle: break
            }
            state = .active(source, nil)
            effects.append(.start(source, serial: serial, actions: source.version >= 3 ? Self.operations : nil))
            effects.append(.flush)
            return effects
        case .enter(let offer):
            guard case .active(let source, let previous) = state else {
                return Self.reject(offer) + [.destroyOffer(offer.id), .flush]
            }
            var effects = Self.retire(previous, id: source.id, leave: true)
            if let target = offer.target {
                effects.append(.accept(offer.id, serial: offer.serial, mime: source.mime))
                if offer.version >= 3 {
                    effects.append(.setActions(offer.id, allowed: Self.operations, preferred: Self.preferred))
                }
                effects.append(.enqueue(target, .hover(source.id, offer.point)))
            } else {
                effects += Self.reject(offer)
            }
            state = .active(source, offer)
            effects.append(.flush)
            return effects
        case .motion(let seat, let point):
            guard case .active(let source, var offer?) = state, offer.seat == seat,
                  let target = offer.target else { return [] }
            offer.point = point
            state = .active(source, offer)
            return [.enqueue(target, .hover(source.id, point))]
        case .action(let id, let selected):
            if case .active(let source, var offer?) = state, offer.id == id {
                offer.selected = selected
                state = .active(source, offer)
            }
            return []
        case .leave(let seat), .replaced(let seat):
            guard case .active(let source, let offer?) = state, offer.seat == seat else { return [] }
            state = .active(source, nil)
            return Self.retire(offer, id: source.id, leave: true) + [.flush]
        case .drop(let seat):
            guard case .active(let source, let offer?) = state, offer.seat == seat else { return [] }
            guard let target = offer.target else {
                state = .active(source, nil)
                return [.destroyOffer(offer.id), .flush]
            }
            var effects: [Effect] = [.enqueue(target, .drop(source.id, offer.point))]
            if offer.version >= 3 && offer.selected.isFinalAction {
                effects.append(.finishOffer(offer.id))
            }
            effects.append(.destroyOffer(offer.id))
            if source.version >= 3 {
                state = .dropped(source.id, source.origin)
            } else {
                state = .idle
                effects.append(.destroySource(source.id))
            }
            effects.append(.flush)
            return effects
        case .sourceCancelled(let id), .sourceFinished(let id):
            guard let origin = origin(for: id) else { return [] }
            defer { state = .idle }
            guard case .active(_, let offer) = state else { return [.destroySource(id), .flush] }
            let outside: Bool
            if case .sourceFinished = event { outside = true }
            else { outside = offer?.target == nil }
            return Self.retire(offer, id: id, leave: true) + [
                .destroySource(id), .enqueue(origin, .end(id, outside: outside)), .flush,
            ]
        case .cancelLocal(let active):
            guard case .active(let source, let offer) = state, source.id != active else { return [] }
            state = .idle
            return Self.retire(offer, id: source.id, leave: true) + [.destroySource(source.id), .flush]
        case .unregister(let surface):
            switch state {
            case .active(let source, let offer):
                if source.origin == surface {
                    state = .idle
                    return Self.retire(offer, id: source.id, leave: offer?.target != surface)
                        + [.destroySource(source.id), .flush]
                }
                if offer?.target == surface, var detached = offer {
                    detached.target = nil
                    state = .active(source, detached)
                    return Self.reject(detached) + [.flush]
                }
            case .dropped(let id, let origin) where origin == surface:
                state = .idle
                return [.destroySource(id), .flush]
            default: break
            }
            return []
        case .seatRemoved(let seat):
            guard case .active(let source, let offer) = state else { return [] }
            if source.seat == seat {
                state = .idle
                return Self.retire(offer, id: source.id, leave: true) + [
                    .destroySource(source.id), .enqueue(source.origin, .end(source.id, outside: false)), .flush,
                ]
            }
            if offer?.seat == seat {
                state = .active(source, nil)
                return Self.retire(offer, id: source.id, leave: true) + [.flush]
            }
            return []
        case .displayLost:
            defer { state = .idle }
            guard case .active(let source, _) = state else { return [] }
            // Dead displays cannot receive Wayland requests.
            return [.enqueue(source.origin, .end(source.id, outside: false))]
        case .shutdown:
            defer { state = .idle }
            switch state {
            case .active(let source, let offer):
                return Self.retire(offer, id: source.id, leave: false) + [.destroySource(source.id), .flush]
            case .dropped(let id, _): return [.destroySource(id), .flush]
            case .idle: return []
            }
        }
    }
}

/// One per display. Queue ownership is checked again when a window drains it,
/// so delayed events cannot leak into a newly created window with a reused id.
internal struct WaylandAppDragWire {
    typealias Machine = WaylandAppDragMachine
    typealias Step = Machine.Step
    typealias Surface = Machine.Surface

    private struct Bucket {
        var token: UInt64
        var pending: [Step] = []
    }

    private(set) var machine = Machine()
    private var windows: [UInt32: Bucket] = [:]
    private var lastAttempted: AppDragId?

    mutating func register(_ surface: Surface) {
        if windows[surface.id]?.token != surface.token { windows[surface.id] = Bucket(token: surface.token) }
    }

    func registered(_ surface: Surface) -> Bool { windows[surface.id]?.token == surface.token }

    /// A press serial grants a single attempt, even when a competing OS drag
    /// or a missing grab makes native startup unavailable.
    mutating func attempt(_ id: AppDragId, from origin: Surface) -> Bool {
        guard registered(origin), id != lastAttempted else { return false }
        lastAttempted = id
        return true
    }

    @discardableResult
    mutating func push(_ step: Step, to surface: Surface) -> Bool {
        guard registered(surface) else { return false }
        if case .hover(let id, _) = step,
           case .hover(let previous, _)? = windows[surface.id]?.pending.last, previous == id {
            windows[surface.id]?.pending.removeLast()
        }
        windows[surface.id]?.pending.append(step)
        return true
    }

    mutating func take(_ surface: Surface) -> [Step] {
        guard registered(surface), let pending = windows[surface.id]?.pending else { return [] }
        windows[surface.id]?.pending = []
        return pending
    }

    /// Return only native protocol effects. Runtime actions are deferred until
    /// the target window's next host input turn.
    mutating func drive(_ event: Machine.Event) -> [Machine.Effect] {
        switch event {
        case .unregister(let surface) where registered(surface):
            for case .drop(let id, _) in take(surface) {
                if let source = machine.origin(for: id), source != surface {
                    push(.end(id, outside: false), to: source)
                }
            }
            windows[surface.id] = nil
        case .cancelLocal(nil): lastAttempted = nil
        case .shutdown: windows.removeAll()
        default: break
        }
        var native: [Machine.Effect] = []
        for effect in machine.step(event) {
            if case .enqueue(let surface, let step) = effect {
                push(step, to: surface)
            } else {
                native.append(effect)
            }
        }
        return native
    }
}

extension Runtime {
    /// Consume compositor events under the same host input scope as native
    /// pointer events. Never give a pending step to the next payload session.
    @discardableResult
    internal func takeWaylandAppDrag(
        _ steps: [WaylandAppDragMachine.Step], visible: Bool, at now: Double
    ) -> Bool {
        guard !steps.isEmpty else { return false }
        return hostInput(.pointer) {
            var changed = false
            let store = appDragState.store
            for step in steps where store.isActive(id: step.id) {
                switch step {
                case .hover(_, let position):
                    if visible {
                        pointerMove(to: inputPoint(fromWindow: position), at: now)
                        changed = true
                    }
                case .leave:
                    pointerLeave(at: now)
                    changed = true
                case .drop(let id, let position):
                    if visible {
                        pointerUp(at: inputPoint(fromWindow: position), button: .primary, mods: .none, at: now)
                        changed = true
                    } else if let source = store.take(ifId: id) {
                        store.pushPendingEnd(window: source.sourceWindow, id: id, outcome: .cancelled)
                    }
                case .end(_, let outside):
                    if finishCoveredAppDragRelease(outside: outside, screen: nil, at: now) { changed = true }
                }
            }
            return changed
        }
    }
}
