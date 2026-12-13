// crates/rune/src/platform/activation.rs
#if os(Linux)
import CRuneLinux

enum WaylandTokenResult { case waiting, done(String), failed }
enum WaylandActivationDelivery { case binding, sent, failed }

protocol LinuxActivationWire: AnyObject {
    func input(window: UInt32) -> WaylandActivation.InputContext?
    func begin(window: UInt32, input: WaylandActivation.InputContext, appID: String?) -> Bool
    func poll() -> WaylandTokenResult
    func destroy()
    func activate(window: UInt32, token: String) -> WaylandActivationDelivery
}

/// A token has its own Wayland event queue. Close it before delivering
/// either the window activation or the link callback, including on cancel.
protocol WaylandTokenHandle: AnyObject {
    func poll() -> WaylandTokenResult
    func destroy()
}

final class SDLWaylandToken: WaylandTokenHandle {
    private var request: OpaquePointer?

    init?(_ raw: OpaquePointer?) {
        guard let raw else { return nil }
        request = raw
    }

    deinit { destroy() }

    func poll() -> WaylandTokenResult {
        var raw: UnsafeMutablePointer<CChar>?
        let result = rune_linux_activation_token_poll(request, &raw)
        if result == 0 { return .waiting }
        guard result > 0, let raw else { return .failed }
        defer { rune_linux_activation_token_free_string(raw) }
        return .done(String(cString: raw))
    }

    func destroy() {
        guard let request else { return }
        rune_linux_activation_token_destroy(request)
        self.request = nil
    }
}

private final class SDLActivationWire: LinuxActivationWire {
    private var request: SDLWaylandToken?

    func input(window: UInt32) -> WaylandActivation.InputContext? {
        var seat: UInt32 = 0, serial: UInt32 = 0, surface: UInt32 = 0
        guard rune_linux_activation_input(window, &seat, &serial, &surface) > 0 else { return nil }
        return .init(seat: seat, serial: serial, sourceSurface: surface)
    }

    func begin(window: UInt32, input: WaylandActivation.InputContext, appID: String?) -> Bool {
        guard appID?.utf8.contains(0) != true else { return false }
        request = SDLWaylandToken(rune_linux_activation_begin(window, input.seat, input.serial, appID))
        return request != nil
    }

    func poll() -> WaylandTokenResult { request?.poll() ?? .failed }
    func destroy() { request = nil }

    func activate(window: UInt32, token: String) -> WaylandActivationDelivery {
        switch rune_linux_activation_send(window, token) {
        case 1: .sent
        case 0: .binding
        default: .failed
        }
    }
}

/// Owns a single request for one target window. The triggering input may
/// have occurred on a different window sharing the same Wayland display.
/// A false return asks the host to request attention instead of focus.
final class LinuxWindowActivator {
    private let wire: any LinuxActivationWire
    private var seq = Seq()
    private var state = WaylandActivation.State.idle
    private var target: UInt32 = 0
    private var delivery: (token: String, until: Double)?

    var deadline: Double? { state.deadline ?? delivery?.until }

    init(wire: any LinuxActivationWire = SDLActivationWire()) {
        self.wire = wire
    }

    deinit { close() }

    func request(window: UInt32, source: UInt32?, token: String?, appID: String?, now: Double) -> Bool {
        target = window
        delivery = nil
        let input = token == nil ? source.flatMap { wire.input(window: $0) } : nil
        let event = WaylandActivation.Event.activate(token: token, input: input,
                                                     canRequestToken: input != nil, now: now)
        return apply(event, now: now, source: source, appID: appID)
    }

    func poll(now: Double) -> Bool {
        if let pending = delivery {
            delivery = nil
            return send(pending.token, now: now, until: pending.until)
        }
        guard let attempt = state.attempt else { return true }
        // Dispatch already-queued completions before considering a timeout.
        switch wire.poll() {
        case .waiting: return apply(.tick(now: now), now: now)
        case let .done(token): return apply(.tokenDone(attempt: attempt, token: token), now: now)
        case .failed: return apply(.tokenFailed(attempt: attempt), now: now)
        }
    }

    func cancel() {
        delivery = nil
        _ = apply(.cancel, now: 0)
    }

    func close() { cancel() }

    private func apply(_ event: WaylandActivation.Event, now: Double, source: UInt32? = nil,
                       appID: String? = nil) -> Bool {
        let until: Double
        if case .activate = event { until = now + WaylandActivation.tokenTimeout }
        else { until = state.deadline ?? now }
        for effect in WaylandActivation.step(seq: &seq, state: &state, event: event) {
            switch effect {
            case .destroyToken:
                wire.destroy()
            case let .requestToken(attempt, input):
                guard let source, wire.begin(window: source, input: input, appID: appID) else {
                    return apply(.tokenFailed(attempt: attempt), now: now)
                }
            case let .activate(token):
                return send(token, now: now, until: until)
            case .requestAttention:
                return false
            }
        }
        return true
    }

    private func send(_ token: String, now: Double, until: Double) -> Bool {
        guard !token.utf8.contains(0) else { return false }
        switch wire.activate(window: target, token: token) {
        case .sent: return true
        case .failed: return false
        case .binding:
            guard now < until else { return false }
            delivery = (token, until)
            return true
        }
    }
}
#endif
