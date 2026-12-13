/// Applies timer effects in order and returns the attempt whose loader should start.
@discardableResult
public func applyStep(_ step: LazyStep, key: WakeKey, tx: inout Tx) -> LazyAttempt? {
    var started: LazyAttempt?
    for effect in step.effects {
        switch effect {
        case .startLoad(let attempt): started = attempt
        case .wakeAt(let due): tx.wakeAtKey(key, due)
        case .cancelWake: tx.cancelWake(key)
        }
    }
    return started
}

private func applySlotStep<Value, Failure>(
    _ slot: LazySlot<Value, Failure>, _ step: LazyStep, key: WakeKey, tx: inout Tx,
    start: (LazyAttempt, LazyCompleter<Value, Failure>) -> Void
) -> Bool {
    if let attempt = applyStep(step, key: key, tx: &tx) {
        start(attempt, slot.completer(attempt))
    }
    return step.changed
}

/// Use this as the return value of a poll hook. Timer changes and retries
/// still run on frames when a view rebuild is unnecessary.
@discardableResult
public func driveSlot<Value, Failure>(
    _ slot: LazySlot<Value, Failure>, key: WakeKey, tx: inout Tx,
    start: (LazyAttempt, LazyCompleter<Value, Failure>) -> Void
) -> Bool {
    applySlotStep(slot, slot.poll(at: tx.clock), key: key, tx: &tx, start: start)
}

@discardableResult
public func startSlot<Value, Failure>(
    _ slot: LazySlot<Value, Failure>, key: WakeKey, tx: inout Tx,
    start: (LazyAttempt, LazyCompleter<Value, Failure>) -> Void
) -> Bool {
    applySlotStep(slot, slot.load(at: tx.clock), key: key, tx: &tx, start: start)
}

@discardableResult
public func retrySlot<Value, Failure>(
    _ slot: LazySlot<Value, Failure>, key: WakeKey, tx: inout Tx,
    start: (LazyAttempt, LazyCompleter<Value, Failure>) -> Void
) -> Bool {
    applySlotStep(slot, slot.retry(at: tx.clock), key: key, tx: &tx, start: start)
}

@discardableResult
public func reloadSlot<Value, Failure>(
    _ slot: LazySlot<Value, Failure>, key: WakeKey, tx: inout Tx,
    start: (LazyAttempt, LazyCompleter<Value, Failure>) -> Void
) -> Bool {
    applySlotStep(slot, slot.reload(at: tx.clock), key: key, tx: &tx, start: start)
}

@discardableResult
public func resetSlot<Value, Failure>(_ slot: LazySlot<Value, Failure>, key: WakeKey, tx: inout Tx) -> Bool {
    let step = slot.reset()
    applyStep(step, key: key, tx: &tx)
    return step.changed
}

public func lazyEl<Value, Failure, State>(
    _ slot: LazySlot<Value, Failure>, placeholder: () -> El<State>,
    failed: (LazyError<Failure>) -> El<State>, ready: (Value) -> El<State>
) -> El<State> {
    lazyStateEl(slot.state, idle: placeholder, loading: placeholder, failed: failed, ready: ready)
}

public func lazyStateEl<Value, Failure, State>(
    _ state: LazyState<Value, Failure>, idle: () -> El<State>, loading: () -> El<State>,
    failed: (Failure) -> El<State>, ready: (Value) -> El<State>
) -> El<State> {
    switch state {
    case .idle: idle()
    case .loading: loading()
    case .failed(let error): failed(error)
    case .ready(let value): ready(value)
    }
}

/// Builds the first matching branch. The closures execute immediately and only
/// for that branch. Calling finish with no match returns an empty element.
public struct LazyView<Value, Failure, State> {
    private let state: LazyState<Value, LazyError<Failure>>
    private var built: El<State>?

    public init(_ slot: LazySlot<Value, Failure>) { state = slot.state }

    private func build(_ make: () -> El<State>) -> Self {
        guard built == nil else { return self }
        var result = self
        result.built = make()
        return result
    }

    public func idle(_ make: () -> El<State>) -> Self { state.isIdle ? build(make) : self }
    public func loading(_ make: () -> El<State>) -> Self { state.isLoading ? build(make) : self }
    public func placeholder(_ make: () -> El<State>) -> Self {
        state.isIdle || state.isLoading ? build(make) : self
    }
    public func failed(_ make: (LazyError<Failure>) -> El<State>) -> Self {
        guard case .failed(let error) = state else { return self }
        return build { make(error) }
    }
    public func ready(_ make: (Value) -> El<State>) -> Self {
        guard case .ready(let value) = state else { return self }
        return build { make(value) }
    }

    public func finish() -> El<State> { built ?? el() }
}
