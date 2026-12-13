import Foundation

// Trigger-aware shortcut registrations (`shortcuts/mod.rs::{Trigger, ShortcutDetails, Backend}` and
// `shortcuts/service/machine.rs::Bindings` after b95c7652a).

/// What a global shortcut registration listens for (`mod.rs::Trigger`).
internal enum ShortcutTrigger: Sendable, Hashable, CustomStringConvertible {
    case chord(ParsedShortcut)
    case doublePress(DoublePress)

    /// Chords conflict when equal; double-presses conflict when their modifiers overlap on a
    /// physical key; a chord never conflicts with a double-press (`Trigger::conflicts_with`).
    func conflicts(with other: ShortcutTrigger) -> Bool {
        switch (self, other) {
        case let (.chord(a), .chord(b)): return a == b
        case let (.doublePress(a), .doublePress(b)): return a.modifier.conflicts(with: b.modifier)
        default: return false
        }
    }

    var chord: ParsedShortcut? {
        if case .chord(let shortcut) = self { return shortcut }
        return nil
    }

    var description: String {
        switch self {
        case .chord(let shortcut): return shortcut.description
        case .doublePress(let trigger): return trigger.description
        }
    }
}

/// Optional desktop metadata and phase preference for a global shortcut registration
/// (`mod.rs::ShortcutDetails`).
internal struct ShortcutDetails: Sendable, Hashable {
    var id: String?
    var description: String?
    /// True when the caller asked for release events (hold-to-talk). Backends that need an extra
    /// hook for releases (Windows `WH_KEYBOARD_LL`) only install it when this is true.
    var wantsRelease: Bool

    init(id: String? = nil, description: String? = nil, wantsRelease: Bool = false) {
        self.id = id
        self.description = description
        self.wantsRelease = wantsRelease
    }

    static let `default` = ShortcutDetails()

    static func named(_ id: String, _ description: String) -> ShortcutDetails {
        func trim(_ s: String) -> String? {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return ShortcutDetails(id: trim(id), description: trim(description), wantsRelease: false)
    }

    func portalId(_ shortcut: Shortcut) -> String { id ?? shortcut.description }

    func portalDescription(_ shortcut: Shortcut) -> String {
        description ?? "Shortcut \(shortcut)"
    }

    static func hold() -> ShortcutDetails { ShortcutDetails(wantsRelease: true) }

    static func namedHold(_ id: String, _ description: String) -> ShortcutDetails {
        var details = named(id, description)
        details.wantsRelease = true
        return details
    }
}

/// Optional backend capabilities added by b95c7652a (`mod.rs::Backend::{register_with,
/// register_double_press}`). Drivers that only conform to `ShortcutBackendDriver` register chords
/// press-only and refuse double-presses with `.unsupported`.
internal protocol ShortcutPhaseBackendDriver: ShortcutBackendDriver {
    /// Registers a chord with its metadata; `details.wantsRelease` asks the backend to report
    /// `.released` through the sink as well.
    func register(id: UInt32, shortcut: ParsedShortcut, details: ShortcutDetails) -> Result<Void, ShortcutError>
    /// Registers a modifier double-press (feed key events into a `ShortcutDoubleTapDispatcher`).
    func registerDoublePress(id: UInt32, trigger: DoublePress, wantsRelease: Bool) -> Result<Void, ShortcutError>
}

internal struct ShortcutRegistration: Sendable {
    let id: ShortcutId
    let shortcut: ParsedShortcut
    let details: ShortcutDetails
}

/// A single portal consent dialog can cover an entire startup batch.
internal protocol ShortcutBatchBackendDriver: ShortcutBackendDriver {
    func registerBatch(_ items: [ShortcutRegistration]) -> [Result<Void, ShortcutError>]
}

internal extension ParsedShortcut {
    private static let portalNames = [
        "escape": "Escape", "enter": "Return", "tab": "Tab", "backspace": "BackSpace",
        "delete": "Delete", "insert": "Insert", "home": "Home", "end": "End", "pageup": "Prior",
        "pagedown": "Next", "left": "Left", "right": "Right", "up": "Up", "down": "Down",
        "printscreen": "Print", "quote": "apostrophe", "backquote": "grave"
    ]

    var portalTrigger: String {
        var trigger = ""
        for (bit, prefix) in [(Self.ctrlBit, "CTRL+"), (Self.altBit, "ALT+"),
                              (Self.shiftBit, "SHIFT+"), (Self.superBit, "LOGO+")] where mods & bit != 0 {
            trigger += prefix
        }
        if let name = Self.portalNames[keyName] { return trigger + name }
        return trigger + (keyName.hasPrefix("f") && keyName.utf8.count > 1 ? keyName.uppercased() : keyName)
    }
}

extension ShortcutPhaseBackendDriver {
    func register(id: UInt32, shortcut: ParsedShortcut, details: ShortcutDetails) -> Result<Void, ShortcutError> {
        register(id: id, shortcut: shortcut)
    }

    func registerDoublePress(id: UInt32, trigger: DoublePress, wantsRelease: Bool) -> Result<Void, ShortcutError> {
        .failure(.unsupported)
    }
}

/// Dispatches a registration to whichever capability the driver has.
internal func registerShortcutTrigger(
    on driver: any ShortcutBackendDriver,
    id: UInt32,
    trigger: ShortcutTrigger,
    details: ShortcutDetails
) -> Result<Void, ShortcutError> {
    switch trigger {
    case .chord(let shortcut):
        if let phased = driver as? any ShortcutPhaseBackendDriver {
            return phased.register(id: id, shortcut: shortcut, details: details)
        }
        return driver.register(id: id, shortcut: shortcut)
    case .doublePress(let doublePress):
        if let phased = driver as? any ShortcutPhaseBackendDriver {
            return phased.registerDoublePress(id: id, trigger: doublePress, wantsRelease: details.wantsRelease)
        }
        return .failure(.unsupported)
    }
}

// MARK: - Bindings machine (`service/machine.rs::Bindings` with `Trigger`)

/// A host engine's registrations, keyed by trigger (`machine.rs::Bindings<N>`).
internal enum ShortcutTriggerBindingsState<Backend> {
    case virtual([UInt32: ShortcutTrigger])
    case disconnected
    case connected(native: Backend, registrations: [UInt32: ShortcutTrigger])

    var registrations: [UInt32: ShortcutTrigger] {
        switch self {
        case .virtual(let regs), .connected(_, let regs): return regs
        case .disconnected: return [:]
        }
    }

    /// The registration of `shortcut`, if this engine holds one.
    func find(_ shortcut: ParsedShortcut) -> UInt32? {
        registrations.first { $0.value.chord == shortcut }?.key
    }

    /// The double-press registration matching physical `modifier`, if this engine holds one.
    func findDoublePress(_ modifier: ShortcutModifier) -> UInt32? {
        registrations.first { entry in
            if case .doublePress(let d) = entry.value { return d.modifier.matchesKey(modifier) }
            return false
        }?.key
    }

    /// True if any registration in this engine conflicts with `trigger`.
    func hasConflict(_ trigger: ShortcutTrigger) -> Bool {
        registrations.values.contains { $0.conflicts(with: trigger) }
    }
}

internal enum ShortcutTriggerBindEvent<Backend> {
    /// `claimed`: another App in this process holds a conflicting trigger.
    case register(id: UInt32, trigger: ShortcutTrigger, claimed: Bool)
    case opened(native: Backend, id: UInt32, trigger: ShortcutTrigger)
    case bound(id: UInt32, trigger: ShortcutTrigger)
    case rejected(ShortcutError)
    case unregister(UInt32)
    case unbound(UInt32)
    case release
}

internal enum ShortcutTriggerBindEffect<Backend> {
    case refuse(ShortcutError)
    case connect(id: UInt32, trigger: ShortcutTrigger)
    case bind(id: UInt32, trigger: ShortcutTrigger)
    case unbind(UInt32)
    case claim(id: UInt32, trigger: ShortcutTrigger)
    case disclaim(UInt32)
    case disclaimAll([UInt32: ShortcutTrigger])
    case disconnect(Backend)
}

/// Pure trigger-bindings state machine (`machine.rs::step_bindings`).
internal func stepShortcutTriggerBindings<Backend>(
    _ state: inout ShortcutTriggerBindingsState<Backend>,
    event: ShortcutTriggerBindEvent<Backend>
) -> [ShortcutTriggerBindEffect<Backend>] {
    switch event {
    case let .register(id, trigger, claimed):
        switch state {
        case .virtual(var regs):
            if regs.values.contains(where: { $0.conflicts(with: trigger) }) {
                return [.refuse(.alreadyInUse(owner: nil))]
            }
            regs[id] = trigger
            state = .virtual(regs)
            return []
        case .disconnected:
            return claimed ? [.refuse(.alreadyInUse(owner: nil))] : [.connect(id: id, trigger: trigger)]
        case .connected(_, let regs):
            if claimed || regs.values.contains(where: { $0.conflicts(with: trigger) }) {
                return [.refuse(.alreadyInUse(owner: nil))]
            }
            return [.bind(id: id, trigger: trigger)]
        }

    case let .opened(native, id, trigger):
        state = .connected(native: native, registrations: [:])
        return [.bind(id: id, trigger: trigger)]

    case let .bound(id, trigger):
        guard case .connected(let native, var regs) = state else { return [] }
        regs[id] = trigger
        state = .connected(native: native, registrations: regs)
        return [.claim(id: id, trigger: trigger)]

    case .rejected(let error):
        var out: [ShortcutTriggerBindEffect<Backend>] = []
        if let disc = disconnectTriggerBindingsIfEmpty(&state) { out.append(disc) }
        out.append(.refuse(error))
        return out

    case .unregister(let id):
        switch state {
        case .virtual(var regs):
            if regs.removeValue(forKey: id) != nil {
                state = .virtual(regs)
                return []
            }
            return [.refuse(.unknownId("\(id)"))]
        case .connected(_, let regs) where regs[id] != nil:
            return [.unbind(id)]
        default:
            return [.refuse(.unknownId("\(id)"))]
        }

    case .unbound(let id):
        guard case .connected(let native, var regs) = state else { return [] }
        regs.removeValue(forKey: id)
        state = .connected(native: native, registrations: regs)
        // The backend retires before its claim goes, so no App can take the trigger while this
        // one's native grab is still live.
        var out: [ShortcutTriggerBindEffect<Backend>] = []
        if let disc = disconnectTriggerBindingsIfEmpty(&state) { out.append(disc) }
        out.append(.disclaim(id))
        return out

    case .release:
        switch state {
        case .virtual:
            state = .virtual([:])
            return []
        case .disconnected:
            return []
        case .connected(let native, let regs):
            state = .disconnected
            return [.disconnect(native), .disclaimAll(regs)]
        }
    }
}

private func disconnectTriggerBindingsIfEmpty<Backend>(
    _ state: inout ShortcutTriggerBindingsState<Backend>
) -> ShortcutTriggerBindEffect<Backend>? {
    guard case .connected(let native, let regs) = state, regs.isEmpty else { return nil }
    state = .disconnected
    return .disconnect(native)
}

// MARK: - Process-wide double-press claims (`service.rs::NATIVE` for `Trigger::DoublePress`)

/// Every App's native double-press registrations in this process, with the App's title, so a
/// conflict between two Apps can name its owner. Chord claims stay in `ShortcutProcessClaims`.
internal final class ShortcutDoublePressClaims: @unchecked Sendable {
    static let shared = ShortcutDoublePressClaims()

    private struct Claim {
        var engineID: ObjectIdentifier
        var regID: UInt32
        var trigger: DoublePress
        var owner: String
    }

    private let lock = NSLock()
    private var claims: [Claim] = []

    init() {}

    /// The title of an App whose claim overlaps `trigger`'s modifier, if any.
    func owner(conflictingWith trigger: DoublePress) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return claims.first { $0.trigger.modifier.conflicts(with: trigger.modifier) }?.owner
    }

    func isClaimed(_ trigger: DoublePress) -> Bool { owner(conflictingWith: trigger) != nil }

    func claim(_ trigger: DoublePress, engineID: ObjectIdentifier, regID: UInt32, owner: String) {
        lock.lock()
        claims.append(Claim(engineID: engineID, regID: regID, trigger: trigger, owner: owner))
        lock.unlock()
    }

    func disclaim(engineID: ObjectIdentifier, regID: UInt32) {
        lock.lock()
        claims.removeAll { $0.engineID == engineID && $0.regID == regID }
        lock.unlock()
    }

    func disclaimAll(engineID: ObjectIdentifier) {
        lock.lock()
        claims.removeAll { $0.engineID == engineID }
        lock.unlock()
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return claims.count
    }
}

// MARK: - Handler kinds (`service/delivery.rs::Handler`)

/// A registration's handler: press-only, or phase-aware (hold-to-talk) (`delivery.rs::Handler<S>`).
internal enum ShortcutHandler<State>: Sendable {
    case press(@Sendable (inout State, inout Tx) -> Void)
    case phase(@Sendable (inout State, GlobalShortcutEvent, inout Tx) -> Void)

    var wantsRelease: Bool {
        if case .phase = self { return true }
        return false
    }

    /// Runs the handler for `phase`; a press-only handler ignores `.released`. Returns whether it ran.
    func invoke(id: UInt32, phase: ShortcutPhase, state: inout State, tx: inout Tx) -> Bool {
        switch self {
        case .press(let f):
            guard phase == .pressed else { return false }
            f(&state, &tx)
            return true
        case .phase(let f):
            f(&state, GlobalShortcutEvent(id: id, phase: phase), &tx)
            return true
        }
    }
}
