import Foundation
#if os(Linux)
import CRuneDesktopServices
import CRuneLinux
#endif

// =============================================================================
// Wayland external-link `xdg_activation_v1` handoff (`open_url/wayland.rs`, `7515dc393`)
// =============================================================================
//
// When a live Rune Wayland window opens an external URL via `Tx.openURL`, Rune requests a fresh
// `xdg_activation_token_v1` non-blockingly for the requesting window's `wl_surface`, then launches
// the URL handler with `XDG_ACTIVATION_TOKEN` set solely on the child environment so the
// compositor can raise the target handler (e.g. an already-running browser window).
//
// Every enqueued link launches exactly once:
// - if the compositor answers `done` with a non-empty token, the handler receives it;
// - if it answers an empty token, never answers before `WaylandExternalLinks.tokenTimeout`,
//   lacks `xdg_activation_v1`, loses the display, or the source window closes, the unanswered
//   token proxy is destroyed and the handler still runs without a token.

/// Constants and child-process wiring for the Wayland external-link activation handoff
/// (`open_url/wayland.rs`).
public enum WaylandExternalLinks {
    /// Bounded wait for `xdg_activation_token_v1.done` before launching without a token
    /// (`EXTERNAL_TOKEN_TIMEOUT`, 500 ms).
    public static let tokenTimeout: TimeInterval = 0.5

    /// Maximum concurrent in-flight external-link token requests per window (`MAX_IN_FLIGHT`).
    /// Links beyond the cap launch immediately without a token.
    public static let maxInFlight = 16

    /// Child-process command for `xdg-open` (`build_xdg_open_command`): the program, its single
    /// URL argument, and the environment changes applied only to the child.
    public struct XdgOpenCommand: Sendable, Equatable {
        public var program: String
        public var arguments: [String]
        /// Variables set on the child environment.
        public var setEnvironment: [String: String]
        /// Variables removed from the inherited child environment.
        public var removedEnvironment: [String]

        public init(program: String, arguments: [String], setEnvironment: [String: String], removedEnvironment: [String]) {
            self.program = program
            self.arguments = arguments
            self.setEnvironment = setEnvironment
            self.removedEnvironment = removedEnvironment
        }

        /// The child environment derived from `inherited` (never mutates the current process).
        public func environment(inheriting inherited: [String: String]) -> [String: String] {
            var env = inherited
            for key in removedEnvironment { env.removeValue(forKey: key) }
            for (key, value) in setEnvironment { env[key] = value }
            return env
        }
    }

    /// Builds the `xdg-open` child command for `url`, setting `XDG_ACTIVATION_TOKEN` solely on the
    /// child when a non-empty token is supplied (and dropping a stale `DESKTOP_STARTUP_ID`), and
    /// stripping any inherited activation token otherwise (`build_xdg_open_command`).
    public static func xdgOpenCommand(url: String, activationToken: String?) -> XdgOpenCommand {
        assert(!url.hasPrefix("-"))
        // xdg-open's argument loop rejects `--` as an unknown option; validation guarantees a scheme prefix.
        if let token = activationToken, !token.isEmpty {
            return XdgOpenCommand(
                program: "xdg-open", arguments: [url],
                setEnvironment: ["XDG_ACTIVATION_TOKEN": token],
                removedEnvironment: ["DESKTOP_STARTUP_ID"]
            )
        }
        return XdgOpenCommand(
            program: "xdg-open", arguments: [url],
            setEnvironment: [:], removedEnvironment: ["XDG_ACTIVATION_TOKEN"]
        )
    }

    #if os(Linux)
    /// Spawns `xdg-open` non-blockingly with the token handed off only to the child (`open_xdg`).
    /// The child is reaped by `Process` so it never lingers as a zombie.
    public static func openXdg(url: String, activationToken: String?) throws {
        let command = xdgOpenCommand(url: url, activationToken: activationToken)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [command.program] + command.arguments
        process.environment = command.environment(inheriting: ProcessInfo.processInfo.environment)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw OpenUrlError.failed(String(describing: error))
        }
    }
    #endif
}

/// Pure state machine tracking in-flight Wayland `xdg_activation_token_v1` requests for external
/// links opened from one window (`open_url/wayland.rs::ExternalLinkQueue`).
public struct WaylandExternalLinkQueue<Link> {
    /// Inputs driving `step`.
    public enum Event {
        /// A new external link was requested from the window.
        case enqueue(link: Link, canRequestToken: Bool, now: Double)
        /// Issuing or flushing the `xdg_activation_token_v1` request for `attempt` failed.
        case tokenStartFailed(attempt: AttemptToken)
        /// Compositor delivered `xdg_activation_token_v1.done { token }` for `attempt`.
        case tokenDone(attempt: AttemptToken, token: String)
        /// Event-loop turn reached `now` (monotonic seconds).
        case tick(now: Double)
        /// Display/protocol became unavailable, terminal GPU loss tripped, or the window is
        /// hiding/closing/releasing: destroy every unanswered token and launch every pending link
        /// without a token.
        case flushAll
    }

    /// Side effects emitted by `step` in execution order.
    public enum Effect {
        /// Commit a non-blocking `xdg_activation_token_v1` request tagged with `attempt`.
        case requestToken(attempt: AttemptToken)
        /// Destroy the `xdg_activation_token_v1` proxy belonging to `attempt`, if still live.
        case destroyToken(attempt: AttemptToken)
        /// Spawn the external URL opener for `link`, passing `token` via `XDG_ACTIVATION_TOKEN`.
        case launch(link: Link, token: String?)
    }

    fileprivate struct Pending {
        var attempt: AttemptToken
        var deadline: Double
        var link: Link
    }

    private var seq = Seq()
    private var pending: [Pending] = []

    public init() {}

    /// True while at least one external-link token request is awaiting compositor `done`.
    public var hasPending: Bool { !pending.isEmpty }

    /// Number of in-flight external-link token requests.
    public var count: Int { pending.count }

    /// In-flight attempts, oldest first.
    public var pendingAttempts: [AttemptToken] { pending.map(\.attempt) }

    /// Earliest timeout deadline among in-flight external-link token requests.
    public var deadline: Double? { pending.map(\.deadline).min() }

    /// Advances the queue for `event` and returns the effects to execute in order.
    public mutating func step(_ event: Event) -> [Effect] {
        var effects: [Effect] = []
        switch event {
        case .enqueue(let link, let canRequestToken, let now):
            if canRequestToken && pending.count < WaylandExternalLinks.maxInFlight {
                let attempt = seq.nextAttempt()
                pending.append(Pending(attempt: attempt, deadline: now + WaylandExternalLinks.tokenTimeout, link: link))
                effects.append(.requestToken(attempt: attempt))
            } else {
                effects.append(.launch(link: link, token: nil))
            }
        case .tokenStartFailed(let attempt):
            if let index = pending.firstIndex(where: { $0.attempt == attempt }) {
                let entry = pending.remove(at: index)
                effects.append(.destroyToken(attempt: attempt))
                effects.append(.launch(link: entry.link, token: nil))
            }
        case .tokenDone(let attempt, let token):
            if let index = pending.firstIndex(where: { $0.attempt == attempt }) {
                let entry = pending.remove(at: index)
                effects.append(.destroyToken(attempt: attempt))
                effects.append(.launch(link: entry.link, token: token.isEmpty ? nil : token))
            }
        case .tick(let now):
            var index = 0
            while index < pending.count {
                if pending[index].deadline <= now {
                    let entry = pending.remove(at: index)
                    effects.append(.destroyToken(attempt: entry.attempt))
                    effects.append(.launch(link: entry.link, token: nil))
                } else {
                    index += 1
                }
            }
        case .flushAll:
            for entry in pending {
                effects.append(.destroyToken(attempt: entry.attempt))
                effects.append(.launch(link: entry.link, token: nil))
            }
            pending.removeAll()
        }
        return effects
    }
}

extension WaylandExternalLinkQueue.Pending: Sendable where Link: Sendable {}
extension WaylandExternalLinkQueue: Sendable where Link: Sendable {}
extension WaylandExternalLinkQueue.Event: Sendable where Link: Sendable {}
extension WaylandExternalLinkQueue.Event: Equatable where Link: Equatable {}
extension WaylandExternalLinkQueue.Effect: Sendable where Link: Sendable {}
extension WaylandExternalLinkQueue.Effect: Equatable where Link: Equatable {}

#if os(Linux)
/// Live-host driver for the external-link handoff on the SDL Linux host
/// (`platform/activation.rs::Activator::{request,poll,flush}_external_link(s)`).
///
/// A live Wayland window registers itself; `DesktopServices.openURL` then defers each link here.
/// The host turn polls compositor answers and deadlines, and closing the window flushes every
/// pending link without a token. Off Wayland (X11) nothing registers and links open directly.
final class WaylandExternalLinkLauncher: @unchecked Sendable {
    static let shared = WaylandExternalLinkLauncher()

    private let lock = NSLock()
    private var windowID: UInt32?
    private struct Launch {
        var request: OpenUrlRequest
        var reply: HostedLinkReply?
    }
    private var queue = WaylandExternalLinkQueue<Launch>()
    private var tokens: [AttemptToken: any WaylandTokenHandle] = [:]

    struct Driver {
        var supported: (UInt32) -> Bool = { rune_linux_activation_token_supported($0) != 0 }
        var request: (UInt32) -> (any WaylandTokenHandle)? = {
            SDLWaylandToken(rune_linux_activation_token_request($0, nil))
        }
        var open: (String, String?) -> Bool = { rune_desktop_open_url_with_token($0, $1) != 0 }
    }
    private let driver: Driver

    init(driver: Driver = Driver()) { self.driver = driver }

    private static func now() -> Double { ProcessInfo.processInfo.systemUptime }

    /// Registers the live window whose `wl_surface` sources activation tokens. Ignored off Wayland.
    func register(windowID: UInt32) {
        guard driver.supported(windowID) else { return }
        lock.withLock { self.windowID = windowID }
    }

    /// Forgets `windowID`, destroying unanswered tokens and launching its links without a token.
    func unregister(windowID: UInt32) {
        let ready: [(Launch, String?)] = lock.withLock {
            guard self.windowID == windowID else { return [] }
            self.windowID = nil
            return apply(queue.step(.flushAll), window: windowID)
        }
        launch(ready)
    }

    /// Close in-flight requests first, then take deferred links before
    /// running any callbacks. A subsequent reveal reuses this registration.
    func flush(queued: (HostedLinkLaunch) -> Void) {
        guard var ready = lock.withLock({ () -> [(Launch, String?)]? in
            guard let windowID else { return nil }
            return apply(queue.step(.flushAll), window: windowID)
        }) else { return }
        queued { request, reply in
            ready.append((Launch(request: request, reply: reply), nil))
        }
        launch(ready)
    }

    /// Defers `url` behind a token request when a live Wayland window is registered. Returns
    /// `false` when the caller should open the link directly.
    func deferOpen(_ url: OpenUrlRequest, reply: HostedLinkReply? = nil) -> Bool {
        let ready: [(Launch, String?)]? = lock.withLock {
            guard let windowID else { return nil }
            let effects = queue.step(.enqueue(link: Launch(request: url, reply: reply), canRequestToken: true, now: Self.now()))
            return apply(effects, window: windowID)
        }
        guard let ready else { return false }
        launch(ready)
        return true
    }

    /// Dispatches already-read compositor answers without blocking and ticks deadlines.
    func poll() {
        let ready: [(Launch, String?)] = lock.withLock {
            guard let windowID, queue.hasPending else { return [] }
            var out: [(Launch, String?)] = []
            for attempt in queue.pendingAttempts {
                guard let token = tokens[attempt] else { continue }
                switch token.poll() {
                case .waiting: continue
                case let .done(value):
                    out += apply(queue.step(.tokenDone(attempt: attempt, token: value)), window: windowID)
                case .failed:
                    out += apply(queue.step(.tokenStartFailed(attempt: attempt)), window: windowID)
                }
            }
            out += apply(queue.step(.tick(now: Self.now())), window: windowID)
            return out
        }
        launch(ready)
    }

    /// True while a token request is awaiting the compositor (the host shortens its wait).
    var hasPending: Bool { lock.withLock { queue.hasPending } }

    private func apply(_ effects: [WaylandExternalLinkQueue<Launch>.Effect], window: UInt32) -> [(Launch, String?)] {
        var ready: [(Launch, String?)] = []
        var pendingEffects = effects[...]
        while let effect = pendingEffects.popFirst() {
            switch effect {
            case .requestToken(let attempt):
                if let token = driver.request(window) {
                    tokens[attempt] = token
                } else {
                    pendingEffects.append(contentsOf: queue.step(.tokenStartFailed(attempt: attempt)))
                }
            case .destroyToken(let attempt):
                tokens.removeValue(forKey: attempt)?.destroy()
            case .launch(let link, let token):
                ready.append((link, token))
            }
        }
        return ready
    }

    private func launch(_ ready: [(Launch, String?)]) {
        for (link, token) in ready {
            let request = link.request
            let launched = driver.open(UrlOpener.percentEncodeNonAscii(request.url), token)
            if let reply = link.reply {
                reply(launched ? .success(()) : .failure(.failed("the desktop has no available handler for this URL")))
            } else if !launched {
                FileHandle.standardError.write(Data("rune: open_url(\(request.logURL)): the desktop has no available handler for this URL\n".utf8))
            }
        }
    }
}
#endif
