#if os(Windows)
import CRuneWin32

/// One broadcast receiver for the desktop group, even while every Rune
/// window is hidden. The host owns it for the lifetime of its event loop.
@MainActor
final class WindowsClockObserver {
    private var handle: OpaquePointer?
    private let handler: @MainActor (ClockChangeKind) -> Void

    init(_ handler: @escaping @MainActor (ClockChangeKind) -> Void) {
        self.handler = handler
        handle = rune_win_clock_create(Unmanaged.passUnretained(self).toOpaque()) { context, raw in
            guard let context else { return }
            let kind: ClockChangeKind
            switch raw {
            case Int32(RuneClockZone): kind = .timeZoneChanged
            case Int32(RuneClockSignificant): kind = .significantTimeChange
            case Int32(RuneClockAdjusted): kind = .systemClockAdjusted
            default: return
            }
            let owner = Unmanaged<WindowsClockObserver>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { owner.handler(kind) }
        }
    }

    func invalidate() {
        let old = handle
        handle = nil
        rune_win_clock_destroy(old)
    }

    isolated deinit { invalidate() }
}
#endif
