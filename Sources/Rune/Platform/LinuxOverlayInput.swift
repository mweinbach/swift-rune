#if os(Linux) && canImport(CRuneLinux)
import CRuneLinux

/// Layer-shell and X11 overlay keys follow the ordinary SDL window's
/// physical-key then text dispatch order. GDK supplies the keymap and IME.
enum LinuxOverlayInput {
    static func sample(_ event: RuneOverlayEvent) -> PointerTelemetry {
        let pressure = event.has_pressure != 0 ? Float(event.pressure) : nil
        switch event.contact {
        case 1:
            return .touch(event.pointer_id, pressure.map { PointerMetrics(pressure: $0) })
        case 2, 3:
            return .pen(event.pointer_id, PointerMetrics(
                pressure: pressure, tiltX: Float(event.tilt_x) * 90, tiltY: Float(event.tilt_y) * 90,
                twist: Float(event.twist),
                tangentialPressure: event.has_slider != 0 ? Float(event.slider) : nil,
                eraser: event.contact == 3, barrel: event.barrel != 0))
        default:
            return .mouse
        }
    }

    static func key<State>(_ event: RuneOverlayEvent, mods: Mods, runtime: Runtime<State>, at now: Double) -> Bool {
        let key = LinuxKeyMap.namedKeysym(UInt32(bitPattern: event.code)) ??
            LinuxDesktopKey.logical(Int32(bitPattern: event.unicode), mods: mods)
        if case .media = key, !runtime.mediaKeysEnabled { return false }
        var raw = RuneLinuxEvent()
        raw.kind = RuneLinuxKey
        raw.code = event.keycode
        raw.scan = event.scan
        raw.active = event.active != 0
        raw.repeated = event.repeated != 0
        raw.modifiers = event.modifiers
        let result = LinuxDesktopKey.dispatch(raw, logical: key, mods: mods,
            hasAccelerator: false, runtime: runtime, at: now)
        // A non-editing space was already dispatched as a named key.
        // Do not also synthesize a text event from its Unicode value.
        return result.handled || (raw.active && !result.waitsForText && key == .space)
    }

    static func text<State>(_ event: RuneOverlayEvent, mods: Mods, runtime: Runtime<State>, at now: Double,
                            x11: Bool = false) -> Bool {
        guard let utf8 = event.text, let value = String(validatingCString: utf8) else { return false }
        if event.kind == RuneOverlayPreedit {
            guard runtime.hasImeTarget && !runtime.hasSecureFocus else { return false }
            let cursor = LinuxDesktopKey.preeditSelection(in: value, start: event.start, length: 0)
            return runtime.dispatchLinuxPreedit(value, cursor: cursor, x11: x11, at: now)
        }
        guard !value.isEmpty else { return false }
        if runtime.hasImeTarget && !runtime.hasSecureFocus && runtime.dispatchImeEvent(.commit(value), at: now) {
            return true
        }
        return runtime.keyDown(KeyEvent(key: .text(value), mods: mods), isRepeat: event.repeated != 0, at: now)
    }
}
#endif
