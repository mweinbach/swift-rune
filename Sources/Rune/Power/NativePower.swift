#if os(Linux) || os(Windows)
#if os(Linux)
import CRuneLinux
#else
import CRuneWin32
#endif

/// Signals are serialized by the GLib worker or hidden Win32 window.
/// The native owner keeps the receiver alive through the final callback.
private final class PowerReceiver {
    let emit: @Sendable (PowerEvent) -> Void
    private var locked: Bool?
    private var wakeState = WinWakeState.awake

    init(_ emit: @escaping @Sendable (PowerEvent) -> Void) { self.emit = emit }

    func logind(session: Bool, value: Bool) {
        if !session { emit(mapLogindPrepareForSleep(goingToSleep: value)) }
        else if let event = stepLogindLockedHint(lastLocked: &locked, locked: value) { emit(event) }
    }

    func windows(session: Bool, code: UInt, automatic: Bool) {
        let event = session ? mapWinSessionChange(wparam: code)
            : stepWinPower(state: &wakeState, wparam: code) { automatic }
        if let event { emit(event) }
    }
}

/// Stop can be signalled from any thread. Neither the UI thread nor the
/// final reference to a PowerWatch has to wait for a system-bus round trip.
final class NativePowerWatch: @unchecked Sendable {
    private let handle: OpaquePointer

    init?(emit: @escaping @Sendable (PowerEvent) -> Void) {
        let owner = Unmanaged.passRetained(PowerReceiver(emit))
        #if os(Linux)
        let native = rune_linux_power_start(owner.toOpaque(), { context, session, value in
            guard let context else { return }
            let receiver = Unmanaged<PowerReceiver>.fromOpaque(context).takeUnretainedValue()
            receiver.logind(session: session != 0, value: value != 0)
        }, { context in
            if let context { Unmanaged<PowerReceiver>.fromOpaque(context).release() }
        })
        #else
        let native = rune_win_power_start(owner.toOpaque(), { context, session, code, automatic in
            guard let context else { return }
            let receiver = Unmanaged<PowerReceiver>.fromOpaque(context).takeUnretainedValue()
            receiver.windows(session: session != 0, code: code, automatic: automatic != 0)
        }, { context in
            if let context { Unmanaged<PowerReceiver>.fromOpaque(context).release() }
        })
        #endif
        guard let native else { owner.release(); return nil }
        handle = native
    }

    deinit {
        #if os(Linux)
        rune_linux_power_stop(handle)
        #else
        rune_win_power_stop(handle)
        #endif
    }
}
#endif
