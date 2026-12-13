#if os(Linux)
import CRuneDesktopServices
import Glibc
import RuneMotion

/// One Swift controller per private Wayland data-device queue. Native event
/// dispatch never calls user handlers. It negotiates offers synchronously and
/// saves work for each window's next normal host turn.
internal final class LinuxWaylandAppDrag {
    private typealias Machine = WaylandAppDragMachine
    private var wire = WaylandAppDragWire()

    private static func channel(for id: UInt32) -> (LinuxWaylandAppDrag, RuneWaylandPayloadWindow)? {
        var window = RuneWaylandPayloadWindow()
        guard rune_wayland_payload_window(id, &window) != 0, let channel = window.channel else { return nil }
        if let owner = window.owner {
            return (Unmanaged<LinuxWaylandAppDrag>.fromOpaque(owner).takeUnretainedValue(), window)
        }
        let controller = LinuxWaylandAppDrag()
        let owner = Unmanaged.passRetained(controller).toOpaque()
        rune_wayland_payload_bind(channel, owner) { context, channel, event in
            guard let context, let channel, let event else { return }
            let owner = Unmanaged<LinuxWaylandAppDrag>.fromOpaque(context)
            owner.takeUnretainedValue().receive(event.pointee, channel: channel)
            if event.pointee.kind == RunePayloadShutdown { owner.release() }
        }
        return (controller, window)
    }

    private func drive(_ event: Machine.Event, channel: OpaquePointer) {
        let commands = wire.drive(event)
        for command in commands {
            switch command {
            case .start(let source, let serial, let actions):
                if rune_wayland_payload_start(channel, source.origin.id, serial, source.id.raw,
                                              source.mime, actions ?? 0) == 0 {
                    // Keep the runtime's ordinary local pointer path usable.
                    _ = wire.drive(.cancelLocal(active: nil))
                }
            case .accept(let id, let serial, let mime):
                if let mime { rune_wayland_payload_accept(channel, id, serial, mime) }
                else { rune_wayland_payload_accept(channel, id, serial, nil) }
            case .setActions(let id, let allowed, let preferred):
                rune_wayland_payload_actions(channel, id, allowed, preferred)
            case .finishOffer(let id): rune_wayland_payload_finish(channel, id)
            case .destroyOffer(let id): rune_wayland_payload_destroy_offer(channel, id)
            case .destroySource(let id): rune_wayland_payload_destroy_source(channel, id.raw)
            case .flush: rune_wayland_payload_flush(channel)
            case .enqueue: break // Already routed by WaylandAppDragWire.
            }
        }
    }

    private func receive(_ native: RuneWaylandPayloadEvent, channel: OpaquePointer) {
        let event: Machine.Event
        switch native.kind {
        case RunePayloadEnter:
            let target = Machine.Surface(id: native.window, token: native.token)
            event = .enter(.init(
                seat: native.seat, id: native.offer, version: native.version, serial: native.serial,
                selected: .fromWaylandMask(native.selected), target: wire.registered(target) ? target : nil,
                point: Vec2(native.x, native.y)
            ))
        case RunePayloadMotion: event = .motion(seat: native.seat, point: Vec2(native.x, native.y))
        case RunePayloadLeave: event = .leave(seat: native.seat)
        case RunePayloadDrop: event = .drop(seat: native.seat)
        case RunePayloadAction: event = .action(offer: native.offer, selected: .fromWaylandMask(native.selected))
        case RunePayloadCancelled where native.drag != 0:
            event = .sourceCancelled(AppDragId(raw: native.drag))
        case RunePayloadFinished where native.drag != 0:
            event = .sourceFinished(AppDragId(raw: native.drag))
        case RunePayloadCancelLocal: event = .cancelLocal(active: nil)
        case RunePayloadSeatRemoved: event = .seatRemoved(native.seat)
        case RunePayloadDisplayLost: event = .displayLost
        case RunePayloadShutdown: event = .shutdown
        default: return
        }
        drive(event, channel: channel)
    }

    static func take<State>(
        windowID: UInt32, runtime: Runtime<State>, visible: Bool, at now: Double
    ) -> Bool {
        guard let (controller, window) = channel(for: windowID), let channel = window.channel else { return false }
        let surface = Machine.Surface(id: windowID, token: window.token)
        controller.wire.register(surface)
        let queued = controller.wire.take(surface)
        let changed = runtime.takeWaylandAppDrag(queued, visible: visible, at: now)
        let id = runtime.appDragState.store.peek()?.id
        controller.drive(.cancelLocal(active: id), channel: channel)
        if visible, let id, runtime.ownsActiveAppDrag, controller.wire.attempt(id, from: surface),
           window.can_start != 0 {
            let mime = Machine.privateMime(pid: UInt32(getpid()), nonce: .random(in: .min ... .max), id: id)
            let source = Machine.Source(id: id, mime: mime, seat: window.seat, origin: surface, version: window.version)
            controller.drive(.start(source, serial: window.serial), channel: channel)
        }
        return changed
    }

    static func ownsSource<State>(windowID: UInt32, runtime: Runtime<State>) -> Bool {
        guard runtime.ownsActiveAppDrag, let id = runtime.appDragState.store.peek()?.id,
              let (owner, window) = channel(for: windowID) else { return false }
        return owner.wire.machine.origin(for: id) == Machine.Surface(id: windowID, token: window.token)
    }

    static func close(windowID: UInt32) {
        guard let (controller, window) = channel(for: windowID), let channel = window.channel else { return }
        let surface = Machine.Surface(id: windowID, token: window.token)
        controller.drive(.unregister(surface), channel: channel)
        rune_wayland_payload_unregister(channel, windowID, surface.token)
    }
}
#endif
