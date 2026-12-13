extension App {
    /// Bound how long a programmatic close or quit waits for Wayland to process
    /// `flash(true)`. The default, `nil` or a nonpositive duration, never waits.
    /// User closes and session end always bypass the wait. Ignored off Wayland.
    public func flashWait(_ wait: Duration?) -> Self {
        var copy = self
        copy.flashWaitValue = WaylandFlash.normalize(wait)
        return copy
    }
}

extension AppWindowSpec {
    /// The per-window equivalent of `App.flashWait(_:)`.
    public func flashWait(_ wait: Duration?) -> Self {
        var copy = self
        copy.flashWaitValue = WaylandFlash.normalize(wait)
        return copy
    }
}

/// One budget covers registry discovery, the serial-free token and display
/// sync. A timeout suppresses further waits until a reply or a fresh show.
struct WaylandFlash: Sendable {
    enum Phase: Equatable, Sendable { case registry, token, sync }

    private struct Request: Sendable {
        var phase: Phase
        let attempt: AttemptToken
        let deadline: Double
    }

    enum Event: Sendable {
        case start(canRequest: Bool, wait: Duration, now: Double)
        case startWhileBinding(wait: Duration, now: Double)
        case registryDone(supported: Bool, now: Double)
        case tokenDone(AttemptToken, token: String)
        case syncDone(AttemptToken)
        case failed(AttemptToken)
        case tick(now: Double)
        case cancel
        case shown
    }

    enum Effect: Sendable, Equatable {
        case beginRegistry(AttemptToken)
        case destroyRegistry(AttemptToken)
        case requestToken(AttemptToken)
        case destroyToken(AttemptToken)
        case activateAndSync(AttemptToken, token: String)
        case clearSync(AttemptToken)
        case destroySync(AttemptToken)
    }

    private var seq = Seq()
    private var pending: Request?
    private(set) var isTimedOut = false

    var phase: Phase? { pending?.phase }
    var attempt: AttemptToken? { pending?.attempt }
    var deadline: Double? { pending?.deadline }
    var isPending: Bool { pending != nil }
    var blocksClose: Bool { isPending && !isTimedOut }

    static func normalize(_ wait: Duration?) -> Duration? {
        guard let wait, wait > .zero else { return nil }
        return wait
    }

    private mutating func cancel() -> Effects<Effect> {
        guard let request = pending else { return .none }
        pending = nil
        switch request.phase {
        case .registry: return .one(.destroyRegistry(request.attempt))
        case .token: return .one(.destroyToken(request.attempt))
        case .sync: return .one(.destroySync(request.attempt))
        }
    }

    private mutating func start(binding: Bool, wait: Duration, now: Double) -> Effects<Effect> {
        guard wait > .zero else { return cancel() }
        let continuing = binding && phase == .registry
        var effects = continuing ? .none : cancel()
        let token = seq.nextAttempt()
        pending = Request(phase: binding ? .registry : .token, attempt: token,
                          deadline: CleanupState.computeDeadline(now: now, timeout: wait))
        if !continuing { effects.push(binding ? .beginRegistry(token) : .requestToken(token)) }
        return effects
    }

    mutating func step(_ event: Event) -> Effects<Effect> {
        switch event {
        case let .start(canRequest, wait, now):
            return canRequest ? start(binding: false, wait: wait, now: now) : cancel()
        case let .startWhileBinding(wait, now):
            return start(binding: true, wait: wait, now: now)
        case let .registryDone(supported, now):
            guard let request = pending, request.phase == .registry else { return .none }
            guard supported else { return cancel() }
            guard now < request.deadline else {
                pending = nil
                isTimedOut = true
                return .none
            }
            pending?.phase = .token
            return .one(.requestToken(request.attempt))
        case let .tokenDone(id, token):
            guard attempt == id, phase == .token else { return .none }
            guard !token.isEmpty else {
                isTimedOut = false
                return cancel()
            }
            pending?.phase = .sync
            return .two(.destroyToken(id), .activateAndSync(id, token: token))
        case let .syncDone(id):
            guard attempt == id, phase == .sync else { return .none }
            pending = nil
            isTimedOut = false
            return .one(.clearSync(id))
        case let .failed(id):
            return attempt == id ? cancel() : .none
        case let .tick(now):
            guard let deadline, now >= deadline else { return .none }
            isTimedOut = true
            return cancel()
        case .cancel:
            return cancel()
        case .shown:
            isTimedOut = false
            return .none
        }
    }
}
