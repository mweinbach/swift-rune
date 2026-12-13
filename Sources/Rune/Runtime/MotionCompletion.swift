import RuneMotion

/// An in-flight transaction can be copied, merged and replayed. Its one-shot
/// registration is shared by those copies and consumed when the runtime latches it.
internal final class AnimationCompletionRequest {
    typealias Callback = (inout StateAccess, Bool, inout Tx) -> Void

    let token: UInt64
    private var callback: Callback?

    init(_ token: UInt64, callback: @escaping Callback) {
        self.token = token
        self.callback = callback
    }

    func take() -> Callback? {
        defer { callback = nil }
        return callback
    }
}

extension Tx {
    internal static let animationCompletionsKey = "rune.animationCompletions"

    internal var animationCompletions: [AnimationCompletionRequest] {
        get { runtimeActions[Self.animationCompletionsKey] as? [AnimationCompletionRequest] ?? [] }
        set { runtimeActions[Self.animationCompletionsKey] = newValue }
    }

    /// Runs once when the next animation carrying this token finishes or is
    /// canceled. Reusing a token registers callbacks in first-in, first-out order.
    public mutating func onAnimComplete<State>(
        _ token: UInt64, _ callback: @escaping (inout State, Bool, inout Tx) -> Void
    ) {
        guard token != 0 else { return }
        onAnimCompleteErased(token) { state, finished, tx in
            state.cast(State.self) { callback(&$0, finished, &tx) }
        }
    }

    /// Registers a one-shot completion for callers holding erased state.
    public mutating func onAnimCompleteErased(
        _ token: UInt64, _ callback: @escaping (inout StateAccess, Bool, inout Tx) -> Void
    ) {
        guard token != 0 else { return }
        animationCompletions.append(AnimationCompletionRequest(token, callback: callback))
    }
}

extension El {
    /// Receives the token and finish status for any tagged animation on this
    /// element. Removing the element drops its handler. Use a transaction
    /// completion to observe a cancellation caused by unmounting.
    public func onAnimComplete(
        _ callback: @escaping (inout State, UInt64, Bool, inout Tx) -> Void
    ) -> Self {
        var result = self
        result.handlers.onAnimComplete = callback
        return result
    }
}

/// Lifetime follows the window's runtime. Storage is allocated lazily on first
/// registration or tagged completion; ordinary frame ticks need no queue.
internal final class MotionCompletions {
    struct Action {
        var path: String?
        var token: UInt64
        var finished: Bool
    }
    private static let pendingLimit = 256
    private static let eventLimit = 1024

    private var callbacks: [(token: UInt64, body: AnimationCompletionRequest.Callback)] = []
    private var buffer: [MotionEvent] = []
    private var head = 0
    var actions: [Action] = []

    var pendingCallbackCount: Int { callbacks.count }
    var events: ArraySlice<MotionEvent> { buffer[head...] }

    func register(_ request: AnimationCompletionRequest) {
        guard request.token != 0, let body = request.take() else { return }
        if callbacks.count == Self.pendingLimit { callbacks.removeFirst() }
        callbacks.append((request.token, body))
    }

    func record(_ event: MotionEvent, token: UInt64, path: String?, finished: Bool) {
        if buffer.count - head == Self.eventLimit {
            head += 1
            if head == Self.eventLimit {
                buffer.removeFirst(head)
                head = 0
            }
        }
        buffer.append(event)
        if path != nil || callbacks.contains(where: { $0.token == token }) {
            actions.append(Action(path: path, token: token, finished: finished))
        }
    }

    func takeCallback(_ token: UInt64) -> AnimationCompletionRequest.Callback? {
        guard let index = callbacks.firstIndex(where: { $0.token == token }) else { return nil }
        return callbacks.remove(at: index).body
    }

    func takeEvents() -> [MotionEvent] {
        if head != 0 { buffer.removeFirst(head) }
        head = 0
        var result = [MotionEvent]()
        swap(&buffer, &result)
        return result
    }

    func trimUnused() {
        if head != 0 { buffer.removeFirst(head); head = 0 }
        if buffer.capacity > max(16, 2 * buffer.count) { buffer = buffer.map { $0 } }
        if callbacks.capacity > max(8, 2 * callbacks.count) { callbacks = callbacks.map { $0 } }
        if actions.capacity > max(8, 2 * actions.count) { actions = actions.map { $0 } }
    }
}

extension Runtime {
    /// The most recent 1,024 tagged completions since the last drain, in dispatch order.
    public func motionEvents() -> ArraySlice<MotionEvent> {
        motionCompletions?.events ?? []
    }

    /// Transfers and clears the completion log without consuming pending handlers.
    public func takeMotionEvents() -> [MotionEvent] {
        motionCompletions?.takeEvents() ?? []
    }

    @inline(__always)
    internal func registerMotionCompletions(_ tx: borrowing Tx) {
        guard !tx.runtimeActions.isEmpty else { return }
        for request in tx.animationCompletions {
            if motionCompletions == nil { motionCompletions = MotionCompletions() }
            motionCompletions?.register(request)
        }
    }

    @discardableResult
    internal func queueMotionCompletions(_ events: borrowing [MotionEvent]) -> Bool {
        guard !events.isEmpty else { return false }
        for index in events.indices {
            let event = events[index]
            guard case let .completed(token, node, _, finished) = event, token != 0 else { continue }
            if motionCompletions == nil { motionCompletions = MotionCompletions() }
            var path: String?
            if let i = nodeIndexById[node], flatNodes[i].el.handlers.onAnimComplete != nil {
                path = flatNodes[i].path
            }
            motionCompletions?.record(event, token: token, path: path, finished: finished)
        }
        return motionCompletions?.actions.isEmpty == false
    }

    /// Dispatch at the start of the next turn, before polling. Resolve the
    /// current handler by path to avoid holding a removed element alive.
    @discardableResult
    internal func deliverMotionCompletions(at now: Double) -> Bool {
        guard let completions = motionCompletions, !completions.actions.isEmpty else { return false }
        var batch: [MotionCompletions.Action] = []
        swap(&batch, &completions.actions)
        var ran = false
        for action in batch {
            let once = completions.takeCallback(action.token)
            let observer = action.path.flatMap { nodeByPath[$0] }.flatMap { flatNodes[$0].el.handlers.onAnimComplete }
            guard once != nil || observer != nil else { continue }
            var transaction = makeTx(at: now)
            withPanicScope {
                dispatchScoped(&transaction, element: action.path) { state, tx in
                    if let once {
                        StateAccess.one(&state) { once(&$0, action.finished, &tx) }
                    }
                    if let observer {
                        let flags = once != nil ? tx.takeChainFlags() : nil
                        observer(&state, action.token, action.finished, &tx)
                        if let flags { tx.mergeChainFlags(flags) }
                    }
                }
            }
            if absorbPanic(&transaction, phase: .handler, at: now) { break }
            applyTx(transaction, at: now, markDirtyIfNotLiveOnly: true, why: CommitWhy.input, countAsInput: false)
            ran = true
        }
        return ran
    }
}

/// Quiet commits carry no new intent. Under Reduce Motion, a changed spatial
/// target with a completion token still settles in this tick without a delay.
@inline(__always)
internal func spatialAnimation<Value: Animatable>(
    _ motion: Anim<Value>?, quiet: Bool, reduced: Bool
) -> Anim<Value>? {
    guard !quiet, let motion else { return nil }
    guard reduced else { return motion }
    return motion.token == 0 ? nil : Anim(curve: .instant, token: motion.token)
}
