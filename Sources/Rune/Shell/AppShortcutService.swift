import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

// MARK: - Attachment State Machine (shortcuts/service/machine.rs)

/// Attachment state for an `App`'s shortcut routing (`machine.rs::Attachment`).
internal enum ShortcutAttachmentState<Job> {
    case detached
    /// `host` is the routed host's generation: the wake is its, and only it takes `jobs`.
    case attached(owner: ObjectIdentifier, wake: Waker, host: UInt64, jobs: [Job])
    case closed
}

internal enum ShortcutAttachEvent<Job> {
    case attach(owner: ObjectIdentifier, wake: Waker, host: UInt64)
    case call(from: ObjectIdentifier, shared: Bool)
    case post(Job)
    case drain(host: UInt64)
    case close
}

internal enum ShortcutAttachEffect<Job> {
    case refuse
    case run(wake: Waker)
    case wait
    case wake(Waker)
    case jobs([Job])
    case release([Job])
}

/// Pure step function for `ShortcutAttachmentState` (`machine.rs::step_attachment`).
internal func stepShortcutAttachment<Job>(
    _ state: inout ShortcutAttachmentState<Job>,
    event: ShortcutAttachEvent<Job>
) -> [ShortcutAttachEffect<Job>] {
    switch event {
    case let .attach(owner, wake, host):
        // Callers already waiting stay queued for the new host, which only its own wake
        // brings to them: the old host's wake now drains nothing.
        let jobs: [Job]
        if case .attached(_, _, _, let existing) = state {
            jobs = existing
        } else {
            jobs = []
        }
        state = .attached(owner: owner, wake: wake, host: host, jobs: jobs)
        return jobs.isEmpty ? [] : [.wake(wake)]

    case let .call(from, shared):
        switch state {
        case .attached(let owner, let wake, _, _) where shared || owner == from:
            return [.run(wake: wake)]
        case .attached:
            return [.wait]
        case .detached, .closed:
            return [.refuse]
        }

    case .post(let job):
        switch state {
        case .attached(let owner, let wake, let host, var jobs):
            jobs.append(job)
            state = .attached(owner: owner, wake: wake, host: host, jobs: jobs)
            return [.wake(wake)]
        case .detached, .closed:
            return []
        }

    case .drain(let asking):
        switch state {
        case .attached(let owner, let wake, let host, let jobs) where host == asking && !jobs.isEmpty:
            state = .attached(owner: owner, wake: wake, host: host, jobs: [])
            return [.jobs(jobs)]
        default:
            return []
        }

    case .close:
        let prev = state
        state = .closed
        if case .attached(_, _, _, let jobs) = prev {
            return [.release(jobs)]
        }
        return []
    }
}

// MARK: - Thread Identity, Hooks & Host Wake (shortcuts/service.rs)

internal func currentShortcutThreadID() -> ObjectIdentifier {
    final class ThreadToken: NSObject {}
    let key = "rune.shortcut.threadToken"
    let dict = RuneExecutionContext.locals
    if let existing = dict[key] as? ThreadToken {
        return ObjectIdentifier(existing)
    }
    let token = ThreadToken()
    dict[key] = token
    return ObjectIdentifier(token)
}

internal enum ShortcutTestHooks {
    private static let beforeWakeKey = "rune.shortcut.beforeWake"
    private static let beforeDequeueKey = "rune.shortcut.beforeDequeue"

    private final class HookBox: NSObject {
        let fn: () -> Void
        init(_ fn: @escaping () -> Void) { self.fn = fn }
    }

    static func setBeforeWake(_ hook: (() -> Void)?) {
        let dict = RuneExecutionContext.locals
        if let hook {
            dict[beforeWakeKey] = HookBox(hook)
        } else {
            dict.removeObject(forKey: beforeWakeKey)
        }
    }

    static func takeBeforeWake() -> (() -> Void)? {
        let dict = RuneExecutionContext.locals
        guard let box = dict[beforeWakeKey] as? HookBox else { return nil }
        dict.removeObject(forKey: beforeWakeKey)
        return box.fn
    }

    static func setBeforeDequeue(_ hook: (() -> Void)?) {
        let dict = RuneExecutionContext.locals
        if let hook {
            dict[beforeDequeueKey] = HookBox(hook)
        } else {
            dict.removeObject(forKey: beforeDequeueKey)
        }
    }

    static func takeBeforeDequeue() -> (() -> Void)? {
        let dict = RuneExecutionContext.locals
        guard let box = dict[beforeDequeueKey] as? HookBox else { return nil }
        dict.removeObject(forKey: beforeDequeueKey)
        return box.fn
    }
}

/// A host's wake, which stops for good as the host closes (`service.rs::HostWake`).
/// Lock is held only to clone the waker, never through the wake invocation.
internal final class ShortcutHostWake: @unchecked Sendable {
    private let lock = NSLock()
    private var waker: Waker?

    private init(_ wake: Waker) {
        self.waker = wake
    }

    static func make(_ wake: Waker) -> (waker: Waker, closer: ShortcutHostWake) {
        let host = ShortcutHostWake(wake)
        let wrapped = Waker {
            host.wake()
        }
        return (wrapped, host)
    }

    func wake() {
        if let pause = ShortcutTestHooks.takeBeforeWake() {
            pause()
        }
        lock.lock()
        let w = waker
        lock.unlock()
        w?.wake()
    }

    func close() {
        lock.lock()
        let taken = waker
        waker = nil
        lock.unlock()
        _ = taken
    }
}

/// What a backend calls when a registration transitions: `(id, phase, activationToken)`
/// (`mod.rs::Sink`, phase added by b95c7652a). Press-only backends always pass `.pressed`.
internal typealias ShortcutSink = @Sendable (UInt32, ShortcutPhase, String?) -> Void
internal typealias ShortcutConnectFn = @Sendable (_ wayland: Bool, _ sink: @escaping ShortcutSink) -> Result<any ShortcutBackendDriver, ShortcutError>

// MARK: - macOS Disabled Symbolic HotKey Fallback (`shortcuts/macos.rs`, `#1792`)

/// Pure logic for retrying a Carbon `RegisterEventHotKey` registration as `SHARED` (`0`) when
/// `EXCLUSIVE` (`1`) fails with `eventHotKeyExistsErr` (`-9878`) solely because a disabled
/// system symbolic hotkey holds the chord (such as unchecked Spotlight ⌘Space).
public enum MacOSShortcutFallback {
    public static let eventHotKeyExistsErr: Int32 = -9878
    public static let sharedOption: UInt32 = 0
    public static let exclusiveOption: UInt32 = 1

    public struct SymbolicEntry: Sendable, Equatable {
        public var keyCode: UInt32
        public var modifiers: UInt32
        public var enabled: Bool

        public init(keyCode: UInt32, modifiers: UInt32, enabled: Bool) {
            self.keyCode = keyCode
            self.modifiers = modifiers
            self.enabled = enabled
        }
    }

    /// True iff `symbolic` contains at least one disabled entry for `(keyCode, modifiers)` and
    /// zero enabled entries for that chord (`shortcuts/macos.rs::disabled_only_symbolic`).
    public static func isDisabledOnlySymbolic(
        keyCode: UInt32,
        modifiers: UInt32,
        in symbolic: [SymbolicEntry]
    ) -> Bool {
        var sawDisabled = false
        for entry in symbolic where entry.keyCode == keyCode && entry.modifiers == modifiers {
            if entry.enabled { return false }
            sawDisabled = true
        }
        return sawDisabled
    }

    /// Registers exclusively first so another app's exclusive hold returns `.alreadyInUse`.
    /// Only when Carbon returns `-9878` for a disabled-only symbolic hotkey does it retry once
    /// with `sharedOption` (`shortcuts/macos.rs::register_with_fallback`, `#1792`).
    public static func registerWithFallback<T>(
        keyCode: UInt32,
        modifiers: UInt32,
        tryRegister: (UInt32) -> (status: Int32, handle: T),
        symbolicHotKeys: () -> [SymbolicEntry]
    ) -> Result<T, ShortcutError> {
        let first = tryRegister(exclusiveOption)
        if first.status == 0 {
            return .success(first.handle)
        }
        if first.status == eventHotKeyExistsErr {
            let entries = symbolicHotKeys()
            if isDisabledOnlySymbolic(keyCode: keyCode, modifiers: modifiers, in: entries) {
                let retry = tryRegister(sharedOption)
                if retry.status == 0 {
                    return .success(retry.handle)
                }
                if retry.status == eventHotKeyExistsErr {
                    return .failure(.alreadyInUse(owner: nil))
                }
                return .failure(.rejectedByOS("Carbon RegisterEventHotKey failed (\(retry.status))"))
            }
            return .failure(.alreadyInUse(owner: nil))
        }
        return .failure(.rejectedByOS("Carbon RegisterEventHotKey failed (\(first.status))"))
    }
}

// MARK: - Native macOS Driver Bridge

#if os(macOS)
/// S3 hook (b95c7652a, `macos.rs`): a Carbon backend that also reports `kEventHotKeyReleased`
/// conforms to this so hold-to-talk chords deliver `.released`. Decode the Carbon event kind with
/// `GlobalShortcutKeyDecoding.carbonEventPhase(_:)`.
@MainActor
internal protocol MacOSGlobalHotKeyPhaseReporting: AnyObject {
    func register(id: String, chord: Chord, onPhase: @escaping @Sendable (ShortcutPhase) -> Void) -> Result<Void, ShortcutError>
}

/// One raw `NSEvent` a modifier monitor observed (`macos.rs::dispatch_ns_event`).
internal enum MacOSModifierMonitorEvent: Sendable {
    /// `NSEventTypeFlagsChanged`: `keyCode`, raw `modifierFlags`, `timestamp` seconds.
    case flagsChanged(keyCode: UInt16, flags: UInt64, timestampSeconds: Double)
    /// `NSEventTypeKeyDown` of any key (cancels pending double-presses).
    case keyDown
}

/// S3 hook (b95c7652a, `macos.rs::ensure_monitors`): a backend that can install `NSEvent` global +
/// local monitors for `flagsChanged`/`keyDown` conforms to this. The returned token removes the
/// monitors when released; until a backend conforms, double-press registration is `.unsupported`.
@MainActor
internal protocol MacOSGlobalModifierMonitoring: AnyObject {
    func installModifierMonitors(_ onEvent: @escaping @Sendable (MacOSModifierMonitorEvent) -> Void) -> Result<AnyObject, ShortcutError>
}

/// Carries an opaque monitor token out of a main-actor closure; only the owning driver touches it.
private final class MacOSModifierMonitorToken: @unchecked Sendable {
    let token: AnyObject
    init(_ token: AnyObject) { self.token = token }
}

internal final class MacOSGlobalHotKeyDriver: ShortcutPhaseBackendDriver {
    private var backend: MacOSGlobalHotKeyBackend?
    private let sink: ShortcutSink
    private var idStrings: [UInt32: String] = [:]
    private let doubleTaps: ShortcutDoubleTapDispatcher
    private var monitorToken: AnyObject?

    init(sink: @escaping ShortcutSink) throws {
        self.sink = sink
        self.doubleTaps = ShortcutDoubleTapDispatcher(sink: sink)
        if Thread.isMainThread {
            self.backend = try MainActor.assumeIsolated {
                try MacOSGlobalHotKeyBackend()
            }
        } else {
            throw ShortcutError.rejectedByOS("Global hotkeys require main thread")
        }
    }

    func register(id: UInt32, shortcut: ParsedShortcut) -> Result<Void, ShortcutError> {
        register(id: id, shortcut: shortcut, details: .default)
    }

    func register(id: UInt32, shortcut: ParsedShortcut, details: ShortcutDetails) -> Result<Void, ShortcutError> {
        guard Thread.isMainThread, let backend else {
            return .failure(.rejectedByOS("Global hotkeys require main thread"))
        }
        guard let chord = try? Chord.parse(shortcut.description, platform: .mac) else {
            return .failure(.invalidAccelerator(shortcut.description))
        }
        let idStr = "hub-\(id)"
        let sink = self.sink
        let res = MainActor.assumeIsolated { () -> Result<Void, ShortcutError> in
            if details.wantsRelease, let phased = (backend as AnyObject) as? any MacOSGlobalHotKeyPhaseReporting {
                return phased.register(id: idStr, chord: chord) { phase in
                    sink(id, phase, nil)
                }
            }
            return backend.register(id: idStr, chord: chord) {
                sink(id, .pressed, nil)
            }
        }
        if case .success = res {
            idStrings[id] = idStr
        }
        return res
    }

    func registerDoublePress(id: UInt32, trigger: DoublePress, wantsRelease: Bool) -> Result<Void, ShortcutError> {
        guard Thread.isMainThread, let backend else {
            return .failure(.rejectedByOS("Global hotkeys require main thread"))
        }
        let supported = MainActor.assumeIsolated {
            (backend as AnyObject) is any MacOSGlobalModifierMonitoring
        }
        guard supported else { return .failure(.unsupported) }
        if case .failure(let error) = doubleTaps.register(id, trigger) {
            return .failure(error)
        }
        if monitorToken == nil {
            let doubleTaps = self.doubleTaps
            let installed: Result<MacOSModifierMonitorToken, ShortcutError> = MainActor.assumeIsolated {
                guard let monitoring = (backend as AnyObject) as? any MacOSGlobalModifierMonitoring else {
                    return .failure(.unsupported)
                }
                return monitoring.installModifierMonitors({ event in
                    switch event {
                    case let .flagsChanged(keyCode, flags, timestampSeconds):
                        doubleTaps.handleMacOSFlagsChanged(keyCode: keyCode, flags: flags, timestampSeconds: timestampSeconds)
                    case .keyDown:
                        doubleTaps.handleOtherKeyDown()
                    }
                }).map(MacOSModifierMonitorToken.init)
            }
            switch installed {
            case .success(let box):
                monitorToken = box.token
            case .failure(let error):
                _ = doubleTaps.unregister(id)
                return .failure(error)
            }
        }
        _ = wantsRelease
        return .success(())
    }

    func unregister(id: UInt32) -> Result<Void, ShortcutError> {
        guard Thread.isMainThread, let backend else {
            return .failure(.rejectedByOS("Global hotkeys require main thread"))
        }
        if doubleTaps.contains(id) {
            let result = doubleTaps.unregister(id)
            if doubleTaps.isEmpty { monitorToken = nil }
            return result
        }
        guard let idStr = idStrings.removeValue(forKey: id) else {
            return .failure(.unknownId("\(id)"))
        }
        return MainActor.assumeIsolated {
            _ = backend.unregister(id: idStr)
            return .success(())
        }
    }
}
#endif

/// SDL reports the actual video driver, which is authoritative for a native
/// Wayland window. An XWayland window can still prefer the desktop-wide portal.
internal struct LinuxShortcutEnvironment: Sendable {
    static let cached = LinuxShortcutEnvironment(ProcessInfo.processInfo.environment)
    let session: String?
    let waylandDisplay: Bool
    let x11Display: Bool

    init(_ environment: [String: String]) {
        func value(_ key: String) -> String? {
            environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        session = value("XDG_SESSION_TYPE")?.lowercased()
        waylandDisplay = value("WAYLAND_DISPLAY")?.isEmpty == false
        x11Display = value("DISPLAY")?.isEmpty == false
    }

    func connect<Backend>(
        wayland: Bool, open: (Bool) -> Result<Backend, ShortcutError>
    ) -> Result<Backend, ShortcutError> {
        let preferPortal = wayland || session == "wayland" || (session != "x11" && waylandDisplay)
        if preferPortal {
            let portal = open(true)
            if case .success = portal { return portal }
            if wayland || !x11Display { return portal }
        }
        return x11Display ? open(false) : .failure(.unsupported)
    }
}

internal func defaultShortcutConnect(wayland: Bool, sink: @escaping ShortcutSink) -> Result<any ShortcutBackendDriver, ShortcutError> {
    #if os(macOS)
    do {
        return .success(try MacOSGlobalHotKeyDriver(sink: sink))
    } catch let err as ShortcutError {
        return .failure(err)
    } catch {
        return .failure(.rejectedByOS("\(error)"))
    }
    #elseif (os(Windows) || os(Linux)) && canImport(CRuneDesktopServices)
    func open(_ nativeWayland: Bool) -> Result<any ShortcutBackendDriver, ShortcutError> {
        do {
            return .success(try DesktopShortcutDriver(wayland: nativeWayland, sink: sink))
        } catch {
            return .failure(error)
        }
    }
    #if os(Linux)
    return LinuxShortcutEnvironment.cached.connect(wayland: wayland, open: open)
    #else
    return open(false)
    #endif
    #else
    _ = sink
    return .failure(.unsupported)
    #endif
}

private func nativeSystemShortcutOwner(_ shortcut: ParsedShortcut) -> String? {
    #if os(macOS)
    guard Thread.isMainThread,
          let chord = try? Chord.parse(shortcut.description, platform: .mac) else {
        return nil
    }
    return MainActor.assumeIsolated {
        MacOSGlobalHotKeyBackend.systemOwner(for: chord)
    }
    #else
    _ = shortcut
    return nil
    #endif
}

// MARK: - Service Engine & Thread-Local Storage

internal typealias ShortcutEngineJob = @Sendable (ShortcutServiceEngine) -> Void

internal struct ShortcutRegistrationRequest: Sendable {
    let id: ShortcutId
    let trigger: ShortcutTrigger
    let details: ShortcutDetails
}

internal final class ShortcutServiceEngine {
    let title: String
    let wayland: Bool
    let sink: ShortcutSink
    let connect: ShortcutConnectFn
    let claims: ShortcutProcessClaims
    let doublePressClaims: ShortcutDoublePressClaims
    var bindings: ShortcutTriggerBindingsState<any ShortcutBackendDriver>

    init(
        title: String,
        wayland: Bool,
        sink: @escaping ShortcutSink,
        connect: @escaping ShortcutConnectFn = defaultShortcutConnect,
        bindings: ShortcutTriggerBindingsState<any ShortcutBackendDriver>,
        claims: ShortcutProcessClaims = .shared,
        doublePressClaims: ShortcutDoublePressClaims = .shared
    ) {
        self.title = title
        self.wayland = wayland
        self.sink = sink
        self.connect = connect
        self.bindings = bindings
        self.claims = claims
        self.doublePressClaims = doublePressClaims
    }

    deinit {
        release()
    }

    private var engineID: ObjectIdentifier { ObjectIdentifier(self) }

    func register(id: UInt32, shortcut: ParsedShortcut) -> Result<Void, ShortcutError> {
        registerTrigger(id: id, trigger: .chord(shortcut), details: .default)
    }

    /// Another App in this process holding a conflicting trigger refuses the registration even
    /// when the backend would not (`service.rs::Engine::register_trigger`).
    func registerTrigger(id: UInt32, trigger: ShortcutTrigger, details: ShortcutDetails) -> Result<Void, ShortcutError> {
        let alreadyClaimed: Bool
        if case .virtual = bindings {
            alreadyClaimed = false
        } else {
            switch trigger {
            case .chord(let shortcut): alreadyClaimed = claims.isClaimed(shortcut)
            case .doublePress(let doublePress): alreadyClaimed = doublePressClaims.isClaimed(doublePress)
            }
        }
        return apply(.register(id: id, trigger: trigger, claimed: alreadyClaimed), details: details)
    }

    /// Consent belongs to the whole set, but a backend may grant only a subset.
    /// Keep results in declaration order, claiming only the confirmed triggers.
    func registerBatch(_ items: [ShortcutRegistrationRequest]) -> [Result<Void, ShortcutError>] {
        if items.isEmpty { return [] }
        if items.count == 1 {
            let item = items[0]
            return [registerTrigger(id: item.id, trigger: item.trigger, details: item.details)]
        }
        if case .virtual = bindings {
            return items.map { registerTrigger(id: $0.id, trigger: $0.trigger, details: $0.details) }
        }
        var results = Array<Result<Void, ShortcutError>>(repeating: .success(()), count: items.count)
        var chords: [(Int, ShortcutRegistration)] = []
        var doubles: [Int] = []
        var accepted: [ShortcutTrigger] = []
        for (index, item) in items.enumerated() {
            let trigger = item.trigger
            if bindings.hasConflict(trigger) || accepted.contains(where: { $0.conflicts(with: trigger) }) {
                results[index] = .failure(.alreadyInUse(owner: title))
                continue
            }
            switch trigger {
            case .chord(let shortcut):
                if claims.isClaimed(shortcut) {
                    results[index] = .failure(.alreadyInUse(owner: owner(of: shortcut)))
                    continue
                }
                chords.append((index, ShortcutRegistration(id: item.id, shortcut: shortcut, details: item.details)))
            case .doublePress(let doublePress):
                if doublePressClaims.isClaimed(doublePress) {
                    results[index] = .failure(.alreadyInUse(owner: owner(ofDoublePress: doublePress)))
                    continue
                }
                doubles.append(index)
            }
            accepted.append(trigger)
        }
        guard !accepted.isEmpty else { return results }
        if case .disconnected = bindings {
            switch connect(wayland, sink) {
            case .success(let driver): bindings = .connected(native: driver, registrations: [:])
            case .failure(let error):
                for (index, _) in chords { results[index] = .failure(error) }
                for index in doubles { results[index] = .failure(error) }
                return results
            }
        }
        guard case .connected(let driver, _) = bindings else { return results }
        func record(_ result: Result<Void, ShortcutError>, at index: Int) {
            let item = items[index]
            switch result {
            case .success:
                results[index] = apply(.bound(id: item.id, trigger: item.trigger), details: item.details)
            case .failure: results[index] = result
            }
        }
        if !chords.isEmpty, let batch = driver as? any ShortcutBatchBackendDriver {
            let outcomes = batch.registerBatch(chords.map { $0.1 })
            for (offset, entry) in chords.enumerated() {
                record(outcomes.indices.contains(offset) ? outcomes[offset] : .failure(.notRunning), at: entry.0)
            }
        } else {
            for (index, chord) in chords {
                record(registerShortcutTrigger(on: driver, id: chord.id, trigger: .chord(chord.shortcut),
                    details: chord.details), at: index)
            }
        }
        for index in doubles {
            let item = items[index]
            record(registerShortcutTrigger(on: driver, id: item.id, trigger: item.trigger, details: item.details), at: index)
        }
        if bindings.registrations.isEmpty { _ = apply(.rejected(.unsupported), details: .default) }
        return results
    }

    /// Who holds a conflicting double-press: this App or another Rune App in the process.
    func owner(ofDoublePress trigger: DoublePress) -> String? {
        if bindings.hasConflict(.doublePress(trigger)) { return title }
        if case .virtual = bindings { return nil }
        return doublePressClaims.owner(conflictingWith: trigger)
    }

    func unregister(id: UInt32) -> Result<Void, ShortcutError> {
        apply(.unregister(id), details: .default)
    }

    func owner(of shortcut: ParsedShortcut) -> String? {
        if bindings.find(shortcut) != nil {
            return title
        }
        if case .virtual = bindings {
            return nil
        }
        return claims.owner(of: shortcut) ?? nativeSystemShortcutOwner(shortcut)
    }

    func release() {
        _ = apply(.release, details: .default)
    }

    private func apply(
        _ event: ShortcutTriggerBindEvent<any ShortcutBackendDriver>,
        details: ShortcutDetails
    ) -> Result<Void, ShortcutError> {
        var answer: Result<Void, ShortcutError> = .success(())
        for effect in stepShortcutTriggerBindings(&bindings, event: event) {
            switch effect {
            case .refuse(let err):
                if case .alreadyInUse(owner: nil) = err,
                   case .register(_, let trigger, _) = event {
                    switch trigger {
                    case .chord(let sc): answer = .failure(.alreadyInUse(owner: owner(of: sc)))
                    case .doublePress(let dp): answer = .failure(.alreadyInUse(owner: owner(ofDoublePress: dp)))
                    }
                } else {
                    answer = .failure(err)
                }
            case let .connect(id, trigger):
                switch connect(wayland, sink) {
                case .success(let driver):
                    answer = apply(.opened(native: driver, id: id, trigger: trigger), details: details)
                case .failure(let err):
                    answer = .failure(err)
                }
            case let .bind(id, trigger):
                guard case .connected(let driver, _) = bindings else {
                    answer = .failure(.rejectedByOS("not connected"))
                    continue
                }
                switch registerShortcutTrigger(on: driver, id: id, trigger: trigger, details: details) {
                case .success:
                    answer = apply(.bound(id: id, trigger: trigger), details: details)
                case .failure(let err):
                    answer = apply(.rejected(err), details: details)
                }
            case .unbind(let id):
                guard case .connected(let driver, _) = bindings else {
                    answer = .failure(.unknownId("\(id)"))
                    continue
                }
                switch driver.unregister(id: id) {
                case .success:
                    answer = apply(.unbound(id), details: details)
                case .failure(let err):
                    answer = .failure(err)
                }
            case let .claim(id, trigger):
                switch trigger {
                case .chord(let shortcut):
                    claims.claim(shortcut: shortcut, engineID: engineID, regID: id, owner: title)
                case .doublePress(let doublePress):
                    doublePressClaims.claim(doublePress, engineID: engineID, regID: id, owner: title)
                }
            case .disclaim(let id):
                claims.disclaim(engineID: engineID, regID: id)
                doublePressClaims.disclaim(engineID: engineID, regID: id)
            case .disclaimAll:
                claims.disclaimAll(engineID: engineID)
                doublePressClaims.disclaimAll(engineID: engineID)
            case .disconnect:
                // Driver drops as `bindings` transitioned to `.disconnected` / `effect` goes out of scope.
                break
            }
        }
        return answer
    }
}

internal final class ThreadLocalEnginesBox: NSObject {
    var entries: [UInt64: (generation: UInt64, engine: ShortcutServiceEngine)] = [:]
}

internal enum ThreadLocalEngines {
    private static let key = "rune.shortcut.engines"

    static func table() -> ThreadLocalEnginesBox {
        let dict = RuneExecutionContext.locals
        if let existing = dict[key] as? ThreadLocalEnginesBox {
            return existing
        }
        let created = ThreadLocalEnginesBox()
        dict[key] = created
        return created
    }

    static func holds(key: UInt64, shortcut: ParsedShortcut) -> Bool {
        table().entries[key]?.engine.bindings.find(shortcut) != nil
    }
}

// MARK: - Receiving Thread-Local Scope

internal enum ShortcutReceiving {
    private static let key = "rune.shortcut.receivingGeneration"

    private final class GenBox: NSObject {
        let generation: UInt64
        init(_ generation: UInt64) { self.generation = generation }
    }

    static var current: UInt64? {
        (RuneExecutionContext.locals[key] as? GenBox)?.generation
    }

    static func replace(with next: UInt64?) -> UInt64? {
        let dict = RuneExecutionContext.locals
        let prev = (dict[key] as? GenBox)?.generation
        if let next {
            dict[key] = GenBox(next)
        } else {
            dict.removeObject(forKey: key)
        }
        return prev
    }
}

/// Restores the prior receiving generation when dropped (`service.rs::Receiving`).
internal final class ShortcutReceivingScope {
    private let previous: UInt64?
    private var ended = false

    init(_ previous: UInt64?) {
        self.previous = previous
    }

    func end() {
        guard !ended else { return }
        ended = true
        _ = ShortcutReceiving.replace(with: previous)
    }

    deinit {
        end()
    }
}

// MARK: - Counters, Control, Hub, Delivery, Guard

private final class ShortcutGlobalCounters: @unchecked Sendable {
    let lock = NSLock()
    var nextOwner: UInt64 = 1
    var nextId: UInt32 = 1
    var nextGeneration: UInt64 = 1

    func takeOwner() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        let v = nextOwner
        nextOwner &+= 1
        return v
    }

    func takeId() -> Result<UInt32, ShortcutError> {
        lock.lock()
        defer { lock.unlock() }
        guard nextId < UInt32.max else {
            return .failure(.rejectedByOS("shortcut id space exhausted"))
        }
        let v = nextId
        nextId += 1
        return .success(v)
    }

    func takeGeneration() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        let v = nextGeneration
        nextGeneration &+= 1
        return v
    }
}

private let shortcutGlobalCounters = ShortcutGlobalCounters()

internal final class ShortcutStamp: @unchecked Sendable {
    private let lock = NSLock()
    private var value: UInt64 = 0

    func load() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func store(_ next: UInt64) {
        lock.lock()
        value = next
        lock.unlock()
    }
}

internal final class ShortcutLiveToken: @unchecked Sendable {}

internal final class ShortcutControl: @unchecked Sendable {
    let key: UInt64 = shortcutGlobalCounters.takeOwner()
    let lock = NSLock()
    var attachment: ShortcutAttachmentState<ShortcutEngineJob> = .detached
    var hosts: UInt64 = 0
    var currentGeneration: UInt64 = 0

    func isCurrent(_ generation: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return currentGeneration == generation
    }

    func call<T: Sendable>(
        _ body: @escaping @Sendable (ShortcutServiceEngine) -> Result<T, ShortcutError>
    ) -> Result<T, ShortcutError> {
        callStamped(nil, body)
    }

    func callStamped<T: Sendable>(
        _ stamp: ShortcutStamp?,
        _ body: @escaping @Sendable (ShortcutServiceEngine) -> Result<T, ShortcutError>
    ) -> Result<T, ShortcutError> {
        callStampedMany(stamp.map { [$0] } ?? [], body)
    }

    func callStampedMany<T: Sendable>(
        _ stamps: [ShortcutStamp],
        _ body: @escaping @Sendable (ShortcutServiceEngine) -> Result<T, ShortcutError>
    ) -> Result<T, ShortcutError> {
        lock.lock()
        let call = ShortcutAttachEvent<ShortcutEngineJob>.call(from: currentShortcutThreadID(), shared: false)
        let effect = stepShortcutAttachment(&attachment, event: call).first
        for stamp in stamps { stamp.store(hosts) }
        switch effect {
        case .run(let wake):
            lock.unlock()
            guard let entry = ThreadLocalEngines.table().entries[key] else {
                return .failure(.notRunning)
            }
            let result = body(entry.engine)
            wake.wake()
            return result

        case .wait:
            #if os(WASI)
            // A synchronous reply from another host thread is impossible on this reactor.
            lock.unlock()
            return .failure(.notRunning)
            #else
            let box = ShortcutReplyBox<T>()
            let wakes = postShortcutJob(&attachment, box: box, body: body)
            lock.unlock()
            for wake in wakes {
                wake.wake()
            }
            return box.wait()
            #endif

        default:
            lock.unlock()
            return .failure(.notRunning)
        }
    }
}

#if !os(WASI)
private func postShortcutJob<T: Sendable>(
    _ state: inout ShortcutAttachmentState<ShortcutEngineJob>,
    box: ShortcutReplyBox<T>,
    body: @escaping @Sendable (ShortcutServiceEngine) -> Result<T, ShortcutError>
) -> [Waker] {
    let sender = ShortcutSenderToken(box)
    let posted = stepShortcutAttachment(&state, event: .post { engine in
        let value = body(engine)
        sender.deliver(value)
    })
    return posted.compactMap { eff in
        if case .wake(let wake) = eff {
            return wake
        }
        return nil
    }
}

private final class ShortcutSenderToken<T>: @unchecked Sendable {
    private let box: ShortcutReplyBox<T>
    init(_ box: ShortcutReplyBox<T>) { self.box = box }
    func deliver(_ value: Result<T, ShortcutError>) {
        box.deliver(value)
    }
    deinit {
        box.deliver(.failure(.notRunning))
    }
}

private final class ShortcutReplyBox<T>: @unchecked Sendable {
    private let sem = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var result: Result<T, ShortcutError> = .failure(.notRunning)
    private var resolved = false

    func deliver(_ value: Result<T, ShortcutError>) {
        lock.lock()
        let shouldSignal = !resolved
        if shouldSignal {
            result = value
            resolved = true
        }
        lock.unlock()
        if shouldSignal {
            sem.signal()
        }
    }

    func wait() -> Result<T, ShortcutError> {
        sem.wait()
        lock.lock()
        let out = result
        lock.unlock()
        return out
    }

    deinit {
        deliver(.failure(.notRunning))
    }
}
#endif

internal final class ShortcutHandlersBox<State>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [UInt32: (stamp: ShortcutStamp, handler: ShortcutHandler<State>)] = [:]

    func insert(
        id: UInt32,
        stamp: ShortcutStamp,
        handler: @escaping @Sendable (inout State, inout Tx) -> Void
    ) {
        insert(id: id, stamp: stamp, entry: .press(handler))
    }

    func insert(id: UInt32, stamp: ShortcutStamp, entry: ShortcutHandler<State>) {
        lock.lock()
        storage[id] = (stamp, entry)
        lock.unlock()
    }

    @discardableResult
    func remove(id: UInt32) -> ShortcutHandler<State>? {
        lock.lock()
        defer { lock.unlock() }
        return storage.removeValue(forKey: id)?.handler
    }

    func handler(for id: UInt32) -> ShortcutHandler<State>? {
        lock.lock()
        defer { lock.unlock() }
        return storage[id]?.handler
    }

    func retainAfter(ended: UInt64) {
        lock.lock()
        storage = storage.filter { $0.value.stamp.load() > ended }
        lock.unlock()
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return storage.count
    }

    var isEmpty: Bool { count == 0 }

    var sortedKeys: [UInt32] {
        lock.lock()
        defer { lock.unlock() }
        return storage.keys.sorted()
    }
}

/// Per-`AppShared` shortcut service hub (`service.rs::Hub<S>`).
public final class ShortcutHub<State>: @unchecked Sendable {
    internal let control = ShortcutControl()
    internal let handlers = ShortcutHandlersBox<State>()
    /// The newest host's delivery, so `unregister` can synthesize a clean `.released` for a held
    /// phase-aware registration (`service.rs::Hub::active_delivery`).
    internal let activeDelivery = ShortcutActiveDelivery<State>()
    private let lock = NSLock()
    private var pendingEntries: [ShortcutPendingEntry<State>] = []
    private var configuredEntries: Bool = false
    private var errorsList: [ShortcutError] = []
    private var titleValue: String = ""
    private var unmodifiedAllowed: Bool = false

    public init() {}

    public func named(_ title: String) {
        lock.lock()
        if titleValue.isEmpty {
            titleValue = title
        }
        lock.unlock()
    }

    public func currentTitle() -> String {
        lock.lock()
        defer { lock.unlock() }
        return titleValue
    }

    public func allowUnmodified() {
        setAllowUnmodified(true)
    }

    internal func setAllowUnmodified(_ allow: Bool) {
        lock.lock()
        unmodifiedAllowed = allow
        lock.unlock()
    }

    internal var hasPendingEntries: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !pendingEntries.isEmpty
    }

    internal var hasAppShortcuts: Bool {
        lock.lock()
        let hasPendingOrConfigured = configuredEntries || !pendingEntries.isEmpty
        lock.unlock()
        return hasPendingOrConfigured || !handlers.isEmpty
    }

    public var isUnmodifiedAllowed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return unmodifiedAllowed
    }

    internal func enqueuePending(
        _ shortcut: Result<ParsedShortcut, ShortcutError>,
        handler: @escaping @Sendable (inout State, inout Tx) -> Void
    ) {
        enqueuePending(shortcut.map(ShortcutTrigger.chord), details: .default, handler: .press(handler))
    }

    internal func enqueuePending(
        _ trigger: Result<ShortcutTrigger, ShortcutError>,
        details: ShortcutDetails,
        handler: ShortcutHandler<State>
    ) {
        lock.lock()
        configuredEntries = true
        pendingEntries.append(ShortcutPendingEntry(trigger: trigger, details: details, handler: handler))
        lock.unlock()
    }

    internal func takePending() -> [ShortcutPendingEntry<State>] {
        lock.lock()
        let out = pendingEntries
        pendingEntries.removeAll()
        lock.unlock()
        return out
    }

    internal func recordError(_ error: ShortcutError) {
        lock.lock()
        errorsList.append(error)
        lock.unlock()
    }

    public func takeErrors() -> [ShortcutError] {
        lock.lock()
        let out = errorsList
        errorsList.removeAll()
        lock.unlock()
        return out
    }

    public func register(
        _ shortcut: ParsedShortcut,
        handler: @escaping @Sendable (inout State, inout Tx) -> Void
    ) -> Result<UInt32, ShortcutError> {
        register(trigger: .chord(shortcut), details: .default, handler: .press(handler))
    }

    private func prepareRegistration(_ trigger: ShortcutTrigger) -> Result<ShortcutId, ShortcutError> {
        switch trigger {
        case .chord(let shortcut):
            if !isUnmodifiedAllowed {
                do {
                    try shortcut.requireModifier()
                } catch let err as ShortcutError {
                    return .failure(err)
                } catch {
                    return .failure(.invalidAccelerator("\(error)"))
                }
            }
        case .doublePress(let doublePress):
            if case .failure(let err) = doublePress.validate() { return .failure(err) }
        }
        return shortcutGlobalCounters.takeId()
    }

    /// Registers any trigger kind with its handler (`service.rs::Hub::register`).
    internal func register(
        trigger: ShortcutTrigger,
        details: ShortcutDetails,
        handler: ShortcutHandler<State>
    ) -> Result<UInt32, ShortcutError> {
        let id: ShortcutId
        switch prepareRegistration(trigger) {
        case .success(let value): id = value
        case .failure(let error): return .failure(error)
        }
        let stamp = ShortcutStamp()
        handlers.insert(id: id, stamp: stamp, entry: handler)
        let res = control.callStamped(stamp) { engine in
            engine.registerTrigger(id: id, trigger: trigger, details: details)
        }
        if case .failure(let err) = res {
            handlers.remove(id: id)
            return .failure(err)
        }
        return .success(id)
    }

    /// Install handlers before contacting the backend, since activation may arrive
    /// as soon as the portal grants a shortcut, even before the bind call returns.
    internal func registerPending() -> [ShortcutError] {
        let pending = takePending()
        var errors = [ShortcutError?](repeating: nil, count: pending.count)
        var indices: [Int] = []
        var stamps: [ShortcutStamp] = []
        var requests: [ShortcutRegistrationRequest] = []
        for (index, item) in pending.enumerated() {
            let trigger: ShortcutTrigger
            switch item.trigger {
            case .failure(let error): errors[index] = error; continue
            case .success(let value): trigger = value
            }
            switch prepareRegistration(trigger) {
            case .failure(let error): errors[index] = error
            case .success(let id):
                let stamp = ShortcutStamp()
                handlers.insert(id: id, stamp: stamp, entry: item.handler)
                requests.append(.init(id: id, trigger: trigger, details: item.details))
                indices.append(index)
                stamps.append(stamp)
            }
        }
        if !requests.isEmpty {
            let result = control.callStampedMany(stamps) { [requests] engine in
                .success(engine.registerBatch(requests))
            }
            for (offset, request) in requests.enumerated() {
                switch result.map({ $0[offset] }).flatMap({ $0 }) {
                case .success: break
                case .failure(let error):
                    handlers.remove(id: request.id)
                    errors[indices[offset]] = error
                }
            }
        }
        return errors.compactMap { $0 }
    }

    /// Releases `id`. A phase-aware registration whose handler already observed `.pressed`
    /// gets exactly one synthesized `.released` (`service.rs::Hub::unregister`).
    public func unregister(_ id: UInt32) -> Result<Void, ShortcutError> {
        let handlers = self.handlers
        let activeDelivery = self.activeDelivery
        return control.call { engine in
            let res = engine.unregister(id: id)
            if case .success = res,
               let removed = handlers.remove(id: id),
               removed.wantsRelease,
               let delivery = activeDelivery.current,
               delivery.cancelHeld(id) == .released {
                queueShortcutSyntheticRelease(delivery: delivery, id: id, handler: removed)
            }
            return res
        }
    }

    public func owner(of shortcut: ParsedShortcut) -> String? {
        let res = control.call { engine in
            .success(engine.owner(of: shortcut))
        }
        if case .success(let name) = res {
            return name
        }
        return nil
    }

    public func fire(_ shortcut: ParsedShortcut) -> Result<Void, ShortcutError> {
        firePhase(shortcut, .pressed)
    }

    /// Presses or releases `shortcut` as a backend would, holding nothing, so the wake runs under
    /// no lock (`service.rs::HubCore::fire_phase`).
    public func firePhase(_ shortcut: ParsedShortcut, _ phase: ShortcutPhase) -> Result<Void, ShortcutError> {
        let res: Result<(UInt32, ShortcutSink), ShortcutError> = control.call { engine in
            guard let id = engine.bindings.find(shortcut) else {
                return .failure(.unknownId("\(shortcut)"))
            }
            return .success((id, engine.sink))
        }
        switch res {
        case .success(let (id, sink)):
            sink(id, phase, nil)
            return .success(())
        case .failure(let err):
            return .failure(err)
        }
    }

    /// Delivers `phase` for the double-press registration matching physical `modifier`, as a
    /// backend's detector would (`service.rs::HubCore::fire_double_press`).
    public func fireDoublePress(_ modifier: ShortcutModifier, _ phase: ShortcutPhase) -> Result<Void, ShortcutError> {
        let res: Result<(UInt32, ShortcutSink), ShortcutError> = control.call { engine in
            guard let id = engine.bindings.findDoublePress(modifier) else {
                return .failure(.unknownId("double-\(modifier)"))
            }
            return .success((id, engine.sink))
        }
        switch res {
        case .success(let (id, sink)):
            sink(id, phase, nil)
            return .success(())
        case .failure(let err):
            return .failure(err)
        }
    }
}

/// A startup registration waiting for the first host (`service.rs::Pending<S>`).
internal struct ShortcutPendingEntry<State>: Sendable {
    var trigger: Result<ShortcutTrigger, ShortcutError>
    var details: ShortcutDetails
    var handler: ShortcutHandler<State>
}

/// Weak, lock-guarded pointer to the newest host's `ShortcutDelivery`.
internal final class ShortcutActiveDelivery<State>: @unchecked Sendable {
    private let lock = NSLock()
    private weak var delivery: ShortcutDelivery<State>?

    var current: ShortcutDelivery<State>? {
        lock.lock()
        defer { lock.unlock() }
        return delivery
    }

    func set(_ next: ShortcutDelivery<State>) {
        lock.lock()
        delivery = next
        lock.unlock()
    }
}

// MARK: - Delivery & Activation Routing

internal final class ShortcutDelivery<State>: @unchecked Sendable {
    weak var shared: AppShared<State>?
    let generation: UInt64
    let wake: Waker
    weak var live: ShortcutLiveToken?
    private let pressedLock = NSLock()
    /// The host's transitions, oldest first. Each update queued for them runs the oldest, so
    /// however hosts pass updates along, this host runs its transitions in arrival order.
    private var pressed: [(id: UInt32, phase: ShortcutPhase, token: String?)] = []
    /// Which phase-aware shortcuts have been delivered `.pressed` and not yet `.released`, so
    /// repeats/orphans are deduplicated and `unregister` synthesizes a clean `.released` iff the
    /// handler actually observed `.pressed` (`delivery.rs::Delivery::held`).
    private let heldLock = NSLock()
    private var held = ShortcutHoldTracker()

    var pressedCount: Int {
        pressedLock.lock()
        defer { pressedLock.unlock() }
        return pressed.count
    }

    init(shared: AppShared<State>, generation: UInt64, wake: Waker, live: ShortcutLiveToken) {
        self.shared = shared
        self.generation = generation
        self.wake = wake
        self.live = live
    }

    func push(id: UInt32, phase: ShortcutPhase = .pressed, token: String?) {
        pressedLock.lock()
        pressed.append((id, phase, token))
        pressedLock.unlock()
    }

    func popFront() -> (id: UInt32, phase: ShortcutPhase, token: String?)? {
        pressedLock.lock()
        defer { pressedLock.unlock() }
        guard !pressed.isEmpty else { return nil }
        return pressed.removeFirst()
    }

    /// Applies a backend transition to the hold tracker, returning the phase to deliver.
    func transitionHeld(_ id: UInt32, _ phase: ShortcutPhase) -> ShortcutPhase? {
        heldLock.lock()
        defer { heldLock.unlock() }
        return held.transition(id, phase)
    }

    /// Cancels `id`'s hold, returning `.released` iff its handler had observed `.pressed`.
    func cancelHeld(_ id: UInt32) -> ShortcutPhase? {
        heldLock.lock()
        defer { heldLock.unlock() }
        return held.cancel(id)
    }

    func isHeld(_ id: UInt32) -> Bool {
        heldLock.lock()
        defer { heldLock.unlock() }
        return held.isHeld(id)
    }
}

/// What a backend calls when its shortcut transitions: it queues the event and wakes the
/// engine's own host, never the window that connected last (`delivery.rs::sink`).
internal func makeShortcutSink<State>(delivery: ShortcutDelivery<State>) -> ShortcutSink {
    return { id, phase, token in
        guard delivery.live != nil, let shared = delivery.shared else { return }
        delivery.push(id: id, phase: phase, token: token)
        shared.queueUpdateIfWithoutWake(makeShortcutDeliverUpdate(delivery: delivery))
        delivery.wake.wake()
    }
}

/// Queues a synthetic `.released` for `id` when a held shortcut is unregistered after its handler
/// observed `.pressed` (`delivery.rs::queue_synthetic_release`).
internal func queueShortcutSyntheticRelease<State>(
    delivery: ShortcutDelivery<State>,
    id: UInt32,
    handler: ShortcutHandler<State>
) {
    guard delivery.live != nil, let shared = delivery.shared else { return }
    shared.queueUpdateIfWithoutWake(makeShortcutSyntheticReleaseUpdate(delivery: delivery, id: id, handler: handler))
    delivery.wake.wake()
}

private func makeShortcutSyntheticReleaseUpdate<State>(
    delivery: ShortcutDelivery<State>,
    id: UInt32,
    handler: ShortcutHandler<State>
) -> @Sendable (_ state: inout State, _ tx: inout Tx) -> Bool {
    return { state, tx in
        guard let shared = delivery.shared,
              shared.shortcuts.control.isCurrent(delivery.generation) else {
            return false
        }
        guard ShortcutReceiving.current == delivery.generation else {
            guard delivery.live != nil else { return false }
            shared.queueUpdateIfWithoutWake(makeShortcutSyntheticReleaseUpdate(delivery: delivery, id: id, handler: handler))
            delivery.wake.wake()
            return false
        }
        return handler.invoke(id: id, phase: .released, state: &state, tx: &tx)
    }
}

private func makeShortcutDeliverUpdate<State>(
    delivery: ShortcutDelivery<State>
) -> @Sendable (_ state: inout State, _ tx: inout Tx) -> Bool {
    return { state, tx in
        func discard() -> Bool {
            _ = delivery.popFront()
            return false
        }
        guard let shared = delivery.shared else {
            return discard()
        }
        guard shared.shortcuts.control.isCurrent(delivery.generation) else {
            return discard()
        }
        guard ShortcutReceiving.current == delivery.generation else {
            guard delivery.live != nil else {
                return discard()
            }
            shared.queueUpdateIfWithoutWake(makeShortcutDeliverUpdate(delivery: delivery))
            delivery.wake.wake()
            return false
        }
        guard let (id, rawPhase, token) = delivery.popFront() else {
            return false
        }
        guard let handler = shared.shortcuts.handlers.handler(for: id) else {
            return false
        }
        let phase: ShortcutPhase
        if handler.wantsRelease {
            guard let next = delivery.transitionHeld(id, rawPhase) else { return false }
            phase = next
        } else {
            guard rawPhase == .pressed else { return false }
            phase = rawPhase
        }
        tx.shortcutActivationToken = token
        let ran = handler.invoke(id: id, phase: phase, state: &state, tx: &tx)
        tx.shortcutActivationToken = nil
        return ran
    }
}

// MARK: - Guard, Attaching & Closing

internal struct ShortcutClosing {
    var ended: UInt64
    var current: Bool
}

internal final class ShortcutAttaching {
    let control: ShortcutControl
    let generation: UInt64
    let wake: Waker
    let closesWake: ShortcutHostWake
    let live: ShortcutLiveToken

    fileprivate init(
        control: ShortcutControl,
        generation: UInt64,
        wake: Waker,
        closesWake: ShortcutHostWake,
        live: ShortcutLiveToken
    ) {
        self.control = control
        self.generation = generation
        self.wake = wake
        self.closesWake = closesWake
        self.live = live
    }

    func route<State>(shared: AppShared<State>) -> ShortcutGuard {
        control.lock.lock()
        control.hosts &+= 1
        control.currentGeneration = generation
        let routed = stepShortcutAttachment(
            &control.attachment,
            event: .attach(owner: currentShortcutThreadID(), wake: wake, host: generation)
        )
        control.lock.unlock()

        for eff in routed {
            if case .wake(let w) = eff {
                w.wake()
            }
        }

        let handlers = shared.shortcuts.handlers
        let cleanup: (UInt64) -> Void = { ended in
            handlers.retainAfter(ended: ended)
        }
        let guardObj = ShortcutGuard(
            control: control,
            generation: generation,
            cleanup: cleanup,
            live: live,
            closesWake: closesWake
        )
        for error in shared.shortcuts.registerPending() {
            if let data = "rune: \(error)\n".data(using: .utf8) {
                FileHandle.standardError.write(data)
            }
            shared.shortcuts.recordError(error)
        }
        return guardObj
    }
}

/// Host-owned shortcut service guard (`service.rs::Guard`).
/// Closing or dropping releases the engine, routing, and host handlers.
public final class ShortcutGuard {
    private let control: ShortcutControl
    internal let generation: UInt64
    internal var cleanup: ((UInt64) -> Void)?
    private var live: ShortcutLiveToken?
    internal var liveToken: ShortcutLiveToken? { live }
    private weak var closesWake: ShortcutHostWake?
    private var didCloseRouting = false
    private var didReleaseEngine = false
    private var didEnd = false
    private var stagedClosing: ShortcutClosing?

    fileprivate init(
        control: ShortcutControl,
        generation: UInt64,
        cleanup: @escaping (UInt64) -> Void,
        live: ShortcutLiveToken,
        closesWake: ShortcutHostWake
    ) {
        self.control = control
        self.generation = generation
        self.cleanup = cleanup
        self.live = live
        self.closesWake = closesWake
    }

    public static func attach<State>(
        shared: AppShared<State>,
        wake: Waker,
        headless: Bool,
        wayland: Bool = false
    ) -> ShortcutGuard {
        attachWith(shared: shared, wake: wake, headless: headless, wayland: wayland, connect: defaultShortcutConnect)
    }

    internal static func attachWith<State>(
        shared: AppShared<State>,
        wake: Waker,
        headless: Bool,
        wayland: Bool = false,
        connect: @escaping ShortcutConnectFn
    ) -> ShortcutGuard {
        install(shared: shared, wake: wake, headless: headless, wayland: wayland, connect: connect)
            .route(shared: shared)
    }

    internal static func install<State>(
        shared: AppShared<State>,
        wake: Waker,
        headless: Bool,
        wayland: Bool = false,
        connect: @escaping ShortcutConnectFn = defaultShortcutConnect
    ) -> ShortcutAttaching {
        let control = shared.shortcuts.control
        let title = shared.shortcuts.currentTitle()
        let bindings: ShortcutTriggerBindingsState<any ShortcutBackendDriver> = headless ? .virtual([:]) : .disconnected
        let live = ShortcutLiveToken()
        let (hostWake, closer) = ShortcutHostWake.make(wake)
        let generation = shortcutGlobalCounters.takeGeneration()
        let delivery = ShortcutDelivery(shared: shared, generation: generation, wake: hostWake, live: live)
        shared.shortcuts.activeDelivery.set(delivery)
        let engine = ShortcutServiceEngine(
            title: title,
            wayland: wayland,
            sink: makeShortcutSink(delivery: delivery),
            connect: connect,
            bindings: bindings
        )
        ThreadLocalEngines.table().entries[control.key] = (generation, engine)
        return ShortcutAttaching(
            control: control,
            generation: generation,
            wake: hostWake,
            closesWake: closer,
            live: live
        )
    }

    internal func receiving() -> ShortcutReceivingScope {
        let prev = ShortcutReceiving.replace(with: generation)
        return ShortcutReceivingScope(prev)
    }

    public func withReceiving<R>(_ body: () throws -> R) rethrows -> R {
        let scope = receiving()
        defer { scope.end() }
        return try body()
    }

    public func drain() {
        if let pause = ShortcutTestHooks.takeBeforeDequeue() {
            pause()
        }
        control.lock.lock()
        let effects = stepShortcutAttachment(&control.attachment, event: .drain(host: generation))
        control.lock.unlock()

        guard case .jobs(let jobs) = effects.first else { return }
        guard let installed = ThreadLocalEngines.table().entries[control.key],
              installed.generation == generation else {
            return
        }
        for job in jobs {
            job(installed.engine)
        }
    }

    internal func closeRouting() -> ShortcutClosing {
        if let staged = stagedClosing, didCloseRouting {
            return staged
        }
        didCloseRouting = true
        closesWake?.close()
        live = nil
        control.lock.lock()
        let closed = stepShortcutAttachment(&control.attachment, event: .close)
        let ended = control.hosts
        let current = control.currentGeneration == generation
        control.lock.unlock()
        // Drop queued jobs outside lock.
        _ = closed
        let closing = ShortcutClosing(ended: ended, current: current)
        stagedClosing = closing
        return closing
    }

    internal func releaseEngine(_ closing: inout ShortcutClosing) {
        guard !didReleaseEngine else { return }
        didReleaseEngine = true
        _ = closing
        let table = ThreadLocalEngines.table()
        if let existing = table.entries[control.key], existing.generation == generation {
            table.entries.removeValue(forKey: control.key)
        }
    }

    internal func end(_ closing: ShortcutClosing) {
        guard !didEnd else { return }
        didEnd = true
        guard closing.current else { return }
        if let fn = cleanup {
            cleanup = nil
            fn(closing.ended)
        }
    }

    public func close() {
        var closing = closeRouting()
        releaseEngine(&closing)
        end(closing)
    }

    deinit {
        close()
    }
}
