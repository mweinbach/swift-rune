public typealias NetworkChangeHandler<State> = (inout State, NetworkStatus, inout Tx) -> Void

/// Shared with the active Cx so a memoized read in a nested builder has
/// the same dependency identity as a read at the top of the view.
internal final class NetworkReadSignal {
    var value = NetworkStatus.unknown
    let reads = ViewReadDependency()
    var host: NetworkWatch.Subscription?
}

extension Cx {
    /// Reading this status opts the enclosing view or memo into updates.
    public func networkStatus() -> NetworkStatus {
        guard let signal = envState.network else { return .unknown }
        signal.reads.record()
        return signal.value
    }
}

extension Runtime {
    public func networkStatus() -> NetworkStatus { networkSignal.value }

    public func wantsNetworkWatch() -> Bool {
        onNetworkChange != nil || networkSignal.reads.observed(in: memo)
    }

    /// Native hosts install this after wiring their event-loop waker.
    /// Headless, embedded, browser and Android hosts drive the status themselves.
    internal func attachNetworkWatch(_ watch: NetworkWatch = .shared, eager: Bool = false) {
        guard networkSignal.host == nil else { return }
        networkSignal.host = NetworkWatch.Subscription(watch: watch, waker: waker, eager: eager)
        syncNetworkWatch()
    }

    internal func detachNetworkWatch() { networkSignal.host = nil }

    internal func syncNetworkWatch() {
        networkSignal.host?.sync(wantsNetworkWatch())
    }

    internal func drainNetworkChanges(at now: Double) {
        guard let host = networkSignal.host else { return }
        for status in host.take() {
            guard host === networkSignal.host else { break }
            _ = setNetworkStatus(status, at: now)
        }
    }

    /// Seed or synchronize the host path without invoking the transition hook.
    @discardableResult
    public func syncNetworkStatus(_ status: NetworkStatus) -> Bool {
        let clean = status.sanitized()
        guard clean != networkSignal.value else { return false }
        networkSignal.value = clean
        if networkSignal.reads.changed(in: memo) { markNeedsCommit() }
        return true
    }

    /// Report a transition from the host or a headless fixture. Duplicate
    /// notifications and invalid flags on an offline route are coalesced.
    @discardableResult
    public func setNetworkStatus(_ status: NetworkStatus) -> Bool {
        setNetworkStatus(status, at: currentTime)
    }

    private func setNetworkStatus(_ status: NetworkStatus, at now: Double) -> Bool {
        guard syncNetworkStatus(status) else { return false }
        let clean = networkSignal.value
        if let hook = onNetworkChange, !isPanicked {
            performUpdate(at: now, phase: .handler) { state, tx in
                hook(&state, clean, &tx)
            }
        }
        return true
    }
}
