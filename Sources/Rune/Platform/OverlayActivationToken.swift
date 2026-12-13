// SPDX-License-Identifier: MIT
import Foundation

/// Each asynchronous request has exactly one owner, even when startup is
/// abandoned before a host exists or queued work is removed on shutdown.
final class OverlayActivationReply: @unchecked Sendable {
    private let lock = NSLock()
    private var reply: (@Sendable (String?) -> Void)?

    init(_ reply: @escaping @Sendable (String?) -> Void) { self.reply = reply }

    func finish(_ token: String?) {
        let callback = lock.withLock {
            defer { reply = nil }
            return reply
        }
        callback?(token)
    }

    deinit { finish(nil) }
}

@MainActor
final class OverlayActivationQueue {
    typealias Activation = LayerShellActivation
    private struct Request {
        var state: Activation.State
        let reply: OverlayActivationReply
        let dispatch: () -> Activation.TokenPoll
        let dispose: () -> Void
    }

    private var requests = [Request]()
    var pending: Bool { !requests.isEmpty }

    func begin(_ reply: OverlayActivationReply, now: Double,
               dispatch: @escaping () -> Activation.TokenPoll, dispose: @escaping () -> Void) {
        requests.append(Request(state: .pending(deadline: now + Activation.timeout),
                                reply: reply, dispatch: dispatch, dispose: dispose))
    }

    func poll(now: Double) {
        var next = [Request]()
        var completed = [(OverlayActivationReply, String?)]()
        for var request in requests {
            let event: Activation.Event
            switch request.dispatch() {
            case .pending: event = .tick(now: now)
            case .done(let token): event = token.map(Activation.Event.done) ?? .failed
            }
            for case let .complete(token) in Activation.step(state: &request.state, event: event) {
                completed.append((request.reply, token))
            }
            if request.state.isPending { next.append(request) }
            else { request.dispose() }
        }
        // Dispose finished proxies and publish the next queue before invoking
        // callbacks. A reply may synchronously request a second token or close.
        requests = next
        for (reply, token) in completed { reply.finish(token) }
    }

    func cancel() {
        let cancelled = requests
        requests.removeAll()
        for request in cancelled { request.dispose() }
        for request in cancelled { request.reply.finish(nil) }
    }
}

#if os(Linux)
import CRuneDesktopServices
import CRuneLinux

/// The source surface and seat live on GDK's display, separate from SDL's
/// window connection. Only dispatch already-queued Wayland callbacks here.
@MainActor
final class LinuxOverlayActivation {
    private final class Mapping {
        let display: UnsafeMutableRawPointer
        let surface: UnsafeMutableRawPointer
        var live = true

        init(display: UnsafeMutableRawPointer, surface: UnsafeMutableRawPointer) {
            self.display = display
            self.surface = surface
            rune_desktop_linux_overlay_activation_watch(display, surface, 1)
        }

        func end() {
            live = false
            rune_desktop_linux_overlay_activation_watch(display, surface, 0)
        }
    }

    private var mapping: Mapping?
    private let queue = OverlayActivationQueue()
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    var pending: Bool { queue.pending }

    func mapped(_ window: OpaquePointer) {
        guard let display = rune_overlay_wayland_display(window),
              let surface = rune_overlay_wayland_surface(window) else { return }
        guard mapping?.surface != surface || mapping?.display != display else { return }
        unmap()
        mapping = Mapping(display: display, surface: surface)
    }

    func unmap() {
        // An already-committed token remains valid after the source was hidden.
        mapping?.end()
        mapping = nil
    }

    func begin(_ reply: OverlayActivationReply, window: OpaquePointer) {
        guard let mapping, let wire = rune_linux_activation_create(mapping.display, mapping.surface) else {
            reply.finish(nil)
            return
        }
        var name: UInt32 = 0
        var committed = false
        func commit() -> Bool {
            var serial: UInt32 = 0
            let seat = rune_desktop_linux_overlay_activation_input(mapping.display, mapping.surface, &serial)
            return rune_linux_activation_request(wire, serial, seat, nil)
        }
        // A launch may hide the surface immediately. Use known globals to
        // commit first and let only the answer outlive this particular map.
        if let registry = rune_overlay_activation_registry(window, &name) {
            committed = rune_linux_activation_bind(wire, registry, name) && commit()
        }
        guard committed || (name == 0 && rune_linux_flash_discover(wire)) else {
            rune_linux_flash_destroy(wire)
            reply.finish(nil)
            return
        }
        queue.begin(reply, now: now) {
            guard committed || mapping.live else { return .done(nil) }
            var value: UnsafePointer<CChar>?
            switch Int(rune_linux_flash_poll(wire, &value)) {
            case RuneFlashWaiting: return .pending
            case RuneFlashBound:
                committed = commit()
                return committed ? .pending : .done(nil)
            case RuneFlashToken: return .done(value.map { String(cString: $0) })
            default: return .done(nil)
            }
        } dispose: { rune_linux_flash_destroy(wire) }
    }

    func poll() { queue.poll(now: now) }
    func close() { unmap(); queue.cancel() }
}
#endif
