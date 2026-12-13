#if os(Linux)
import CRuneLinux

/// The native listener collects seats even when the window has no open
/// popups. Only the SDL thread may call the observer. No Wayland proxy or
/// surface pointer is retained by the serial tracker.
final class LinuxSerialObserver {
    private var state = WaylandSerial.State()
    // A popup host can capture a trigger before it has any surfaces, so
    // remember the removal even if no host is currently registered for input.
    private(set) var seatRemoval: (epoch: UInt64, seat: UInt32)?

    func attach(to group: OpaquePointer?) {
        rune_linux_popups_serial_observer(group, Unmanaged.passUnretained(self).toOpaque(), Self.observe)
    }

    static let observe: RuneLinuxSerialObserver = { context, event, seat, surface, value, down, out in
        guard let context else { return false }
        let listener = Unmanaged<LinuxSerialObserver>.fromOpaque(context).takeUnretainedValue()
        let input: WaylandSerial.Event
        switch event {
        case RuneSerialSeatAdded: input = .seatAdded(seat: seat)
        case RuneSerialSeatRemoved:
            listener.seatRemoval = (max(1, (listener.seatRemoval?.epoch ?? 0) &+ 1), seat)
            input = .seatRemoved(seat: seat)
        case RuneSerialCapabilities:
            // wl_seat.capability bitfield.
            input = .capabilities(seat: seat, pointer: value & 1 != 0,
                                  touch: value & 4 != 0, keyboard: value & 2 != 0)
        case RuneSerialPointerEnter: input = .pointerEnter(seat: seat, surface: surface)
        case RuneSerialPointerLeave: input = .pointerLeave(seat: seat, surface: surface)
        case RuneSerialButton: input = .pointerButton(seat: seat, serial: value, pressed: down)
        case RuneSerialTouchDown:
            // The tracker retains just the last down, independent of the contact ID.
            input = .touchDown(seat: seat, surface: surface, id: 0, serial: value)
        case RuneSerialKeyboardEnter: input = .keyboardEnter(seat: seat, surface: surface)
        case RuneSerialKeyboardLeave: input = .keyboardLeave(seat: seat, surface: surface)
        case RuneSerialKey: input = .keyboardKey(seat: seat, serial: value, pressed: down)
        case RuneSerialFocusLost: input = .windowFocusLost(surface: surface)
        case RuneSerialSurfaceDestroyed: input = .surfaceDestroyed(surface: surface)
        case RuneSerialActivation:
            guard let out, let latest = listener.state.latestActivationInput() else { return false }
            out.pointee.seat = latest.seat
            out.pointee.serial = latest.serial
            out.pointee.surface = latest.sourceSurface ?? 0
            return true
        case RuneSerialGrab:
            guard let out, let latest = listener.state.latestPopupGrabForSurface(surface) else { return false }
            let kind: RuneLinuxPopupInputKind = switch latest.kind {
            case .keyboard: RunePopupKeyboard
            case .pointer: RunePopupPointer
            case .touch: RunePopupTouch
            }
            out.pointee = RuneLinuxSerialValue(seat: latest.seat, serial: latest.serial, surface: surface, kind: kind)
            return true
        default: return false
        }
        // Seat capability changes are already handled by the native listener.
        _ = WaylandSerial.step(state: &listener.state, event: input)
        return true
    }
}
#endif
