/// One process per desktop ID publishes to Unity. All others queue for ownership and
/// contribute over their unique D-Bus names, so a crashed process cannot strand a badge.
internal struct LauncherPeer {
    enum Mode { case single, acquiring, owner, peer }
    enum Action: Sendable, Equatable {
        case acquire, release
        case emit(LauncherEntryState)
        case report(LauncherEntryState)
        case clear
    }

    private(set) var mode: Mode = .single
    private var local: LauncherEntryState = .empty
    private var peers: [String: LauncherEntryState] = [:]
    private var lastEmitted: LauncherEntryState?
    private var lastReported: LauncherEntryState?

    var combined: LauncherEntryState { peers.values.reduce(local) { $0.merged($1) } }

    mutating func setLocal(_ state: LauncherEntryState) -> [Action] {
        local = state
        switch mode {
        case .single: return emit(local)
        case .acquiring: return []
        case .owner: return emit(combined)
        case .peer: return report()
        }
    }

    mutating func setMultiprocess(_ enabled: Bool) -> [Action] {
        if enabled {
            guard mode == .single else { return [] }
            mode = .acquiring
            return [.acquire]
        }
        guard mode != .single else { return [] }
        var actions: [Action] = []
        if mode == .peer, let lastReported, !lastReported.isEmpty { actions.append(.clear) }
        mode = .single
        lastReported = nil
        peers.removeAll()
        actions.append(.release)
        return actions + emit(local)
    }

    mutating func acquired(owner: Bool) -> [Action] {
        guard mode == .acquiring else { return [] }
        lastReported = nil
        peers.removeAll()
        mode = owner ? .owner : .peer
        if owner { return emit(combined) }
        lastEmitted = nil
        return report()
    }

    mutating func ownerChanged(_ newOwner: String, mine: String) -> [Action] {
        guard mode != .single else { return [] }
        if newOwner.isEmpty {
            if mode == .owner {
                mode = .peer
                peers.removeAll()
                lastReported = nil
            }
            return []
        }
        if newOwner == mine {
            guard mode != .owner else { return [] }
            let promoted = mode == .peer
            mode = .owner
            peers.removeAll()
            lastReported = nil
            return emit(combined, force: promoted)
        }
        mode = .peer
        peers.removeAll()
        lastEmitted = nil
        lastReported = nil
        return report()
    }

    mutating func receive(_ state: LauncherEntryState, from sender: String, mine: String) -> [Action] {
        guard mode == .owner, !sender.isEmpty, sender != mine, (peers[sender] ?? .empty) != state else { return [] }
        peers[sender] = state.isEmpty ? nil : state
        return emit(combined)
    }

    mutating func vanished(_ sender: String) -> [Action] {
        guard mode == .owner, peers.removeValue(forKey: sender) != nil else { return [] }
        return emit(combined)
    }

    private mutating func emit(_ state: LauncherEntryState, force: Bool = false) -> [Action] {
        guard force || (lastEmitted ?? .empty) != state else { return [] }
        lastEmitted = state
        return [.emit(state)]
    }

    private mutating func report() -> [Action] {
        guard (lastReported ?? .empty) != local else { return [] }
        lastReported = local
        return [local.isEmpty ? .clear : .report(local)]
    }
}
