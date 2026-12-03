import Foundation

// =============================================================================
// Secondary-launch argument delivery for `App.onOpenArgs` and the session-bus opt-out
// (`open_url/incoming.rs` ARGS_INBOX, `open_url/instance.rs` should_serve_dbus/start_dbus,
//  upstream 239089f70)
// =============================================================================

/// Inbox for forwarded secondary-instance launches (`Inbox<LaunchArgs>`): buffers payloads until the
/// first window listens, delivers to the front listener, and reports whether a payload was taken.
public final class IncomingArgsInbox: @unchecked Sendable {
    public typealias ListenerSink = @Sendable (LaunchArgs) -> Void

    private enum Funnel {
        case unprepared(kept: [LaunchArgs])
        case launch(kept: [LaunchArgs])
        case listening(listeners: [(id: UInt64, sink: ListenerSink)])
        case closed
    }

    /// A window's place among the listeners; cancelling (or releasing) it stops its deliveries.
    public final class Listening: @unchecked Sendable {
        private weak var inbox: IncomingArgsInbox?
        private let id: UInt64
        private var active = true
        private let lock = NSLock()

        fileprivate init(inbox: IncomingArgsInbox, id: UInt64) {
            self.inbox = inbox
            self.id = id
        }

        public func cancel() {
            let wasActive = lock.withLock { () -> Bool in
                let previous = active
                active = false
                return previous
            }
            guard wasActive else { return }
            inbox?.removeListener(id: id)
        }

        deinit { cancel() }
    }

    private let lock = NSLock()
    private var funnel: Funnel = .unprepared(kept: [])
    private var nextListenerID: UInt64 = 0
    private var preparedOnce = false

    public init() {}

    /// The process inbox (`ARGS_INBOX`).
    public static let shared = IncomingArgsInbox()

    /// Whether an event loop ever prepared this inbox. Hosts that never run a loop with the
    /// inbox (bundled macOS apps, iOS) must not have their reopens swallowed by kept payloads.
    public var hasBeenPrepared: Bool { lock.withLock { preparedOnce } }

    /// Begins another desktop event loop, keeping payloads buffered for its first window.
    public func beginWindowGroup() {
        lock.withLock {
            switch funnel {
            case .closed:
                funnel = .unprepared(kept: [])
            case .listening(let listeners) where listeners.isEmpty:
                funnel = .unprepared(kept: [])
            default:
                break
            }
        }
    }

    /// Before the event loop starts: installs `glue` and buffers payloads until a window listens.
    public func prepare(glue: IncomingURLGlue) {
        lock.withLock {
            preparedOnce = true
            if case .unprepared(let kept) = funnel, !glue.handledElsewhere(), glue.install() {
                funnel = .launch(kept: kept)
            }
        }
    }

    /// Registers a listening sink and replays buffered payloads in order.
    @discardableResult
    public func listen(glue: IncomingURLGlue, sink: @escaping ListenerSink) -> Listening? {
        let (listening, kept): (Listening?, [LaunchArgs]) = lock.withLock {
            var listeners: [(id: UInt64, sink: ListenerSink)] = []
            var buffered: [LaunchArgs] = []
            switch funnel {
            case .listening(let existing):
                listeners = existing
            case .launch(let k):
                buffered = k
            case .unprepared(let k):
                guard glue.install() else { return (nil, []) }
                buffered = k
            case .closed:
                guard glue.install() else { return (nil, []) }
            }
            let id = nextListenerID
            nextListenerID += 1
            listeners.append((id: id, sink: sink))
            funnel = .listening(listeners: listeners)
            return (Listening(inbox: self, id: id), buffered)
        }
        guard let listening else { return nil }
        for launch in kept { sink(launch) }
        return listening
    }

    /// `listen_args`: sends payloads to `hook` through `shared`'s ordered update queue (waking the
    /// loop) while the returned guard lives, if the app has the hook.
    @discardableResult
    public func listen<State>(
        hook: ((inout State, LaunchArgs, inout Tx) -> Void)?,
        shared: AppShared<State>,
        glue: IncomingURLGlue,
        afterDelivery: (@Sendable () -> Void)? = nil
    ) -> Listening? {
        guard let hook else { return nil }
        nonisolated(unsafe) let callback = hook
        return listen(glue: glue) { [weak shared] launch in
            shared?.enqueueUpdate { state, tx in
                callback(&state, launch, &tx)
                afterDelivery?()
            }
        }
    }

    /// Stops keeping payloads once startup windows exist, removing `glue` if nobody listens.
    public func settle(glue: IncomingURLGlue) {
        let shouldRemove = lock.withLock { () -> Bool in
            switch funnel {
            case .listening(let listeners) where !listeners.isEmpty:
                return false
            case .launch, .listening:
                funnel = .closed
                return true
            case .unprepared, .closed:
                funnel = .closed
                return false
            }
        }
        if shouldRemove { glue.remove() }
    }

    /// `try_receive`: delivers to the first listener, or keeps the payload before `settle`.
    /// Returns `true` when it was delivered or kept, `false` when it was dropped.
    @discardableResult
    public func receive(_ launch: LaunchArgs) -> Bool {
        let (taken, sink): (Bool, ListenerSink?) = lock.withLock {
            switch funnel {
            case .unprepared(var kept):
                kept.append(launch)
                funnel = .unprepared(kept: kept)
                return (true, nil)
            case .launch(var kept):
                kept.append(launch)
                funnel = .launch(kept: kept)
                return (true, nil)
            case .listening(let listeners):
                guard let first = listeners.first else { return (false, nil) }
                return (true, first.sink)
            case .closed:
                return (false, nil)
            }
        }
        sink?(launch)
        return taken
    }

    /// One-window hosts (macOS unbundled executables): prepare, listen with `hook`, and settle.
    @discardableResult
    public func startSingleWindow<State>(
        hook: ((inout State, LaunchArgs, inout Tx) -> Void)?,
        shared: AppShared<State>
    ) -> Listening? {
        let glue = DesktopArgsGlue()
        beginWindowGroup()
        prepare(glue: glue)
        let listening = listen(hook: hook, shared: shared, glue: glue)
        settle(glue: glue)
        return listening
    }

    private func removeListener(id: UInt64) {
        lock.withLock {
            if case .listening(var listeners) = funnel {
                listeners.removeAll { $0.id == id }
                funnel = .listening(listeners: listeners)
            }
        }
    }
}

/// `NativeArgs`: forwarded arguments need no OS handler, only a desktop single-instance transport.
public final class DesktopArgsGlue: IncomingURLGlue {
    public init() {}
    public func handledElsewhere() -> Bool { false }
    public func install() -> Bool {
        #if os(Windows) || os(Linux) || os(macOS)
        return true
        #else
        return false
        #endif
    }
    public func remove() {}
}

/// What a later launch hands this process (`handoff::Launch`): its raw arguments and caller working
/// directory (for `App.onOpenArgs` and quitting restarts), its activation token, and whether it came
/// from a secondary CLI process (`deliverArgs`) rather than a D-Bus `Activate`/`Open` call.
public struct InstanceHandoff: Equatable, Sendable {
    public var args: [OSString]
    public var cwd: OSString?
    public var token: String?
    public var deliverArgs: Bool

    public init(args: [OSString], cwd: OSString? = nil, token: String? = nil, deliverArgs: Bool = true) {
        self.args = args
        self.cwd = cwd
        self.token = token
        self.deliverArgs = deliverArgs
    }

    /// `handoff::launch`: a decoded socket/pipe launch.
    public init(message: InstanceFrame.DecodedMessage) {
        self.init(args: message.args, cwd: message.cwd, token: message.token, deliverArgs: true)
    }

    /// The UTF-8 arguments, skipping non-UTF-8 ones (`sort_with` never panics on them).
    public var utf8Arguments: [String] { args.compactMap(\.string) }
    /// The arguments as strings, replacing invalid sequences (what a restart can pass to `Process`).
    public var lossyArguments: [String] { args.map(\.lossyString) }
}

/// Linux `org.freedesktop.Application` session-bus gating (`App.singleInstanceDbus`).
public enum SingleInstanceDbus {
    /// `should_serve_dbus`: serve only when enabled, claimed, and not released.
    public static func shouldServe(enabled: Bool, claimedID: String?, released: Bool) -> Bool {
        enabled && !released && claimedID != nil
    }
}
