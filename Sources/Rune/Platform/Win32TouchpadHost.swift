#if os(Windows)
import CRuneWin32

// The COM apartment calls back synchronously on the owner thread. Finish
// updating the state and releasing Swift's exclusive access before asking
// Direct Manipulation to reset a viewport, which can call us again.
private func receiveTouchpad(_ context: UnsafeMutableRawPointer?, _ kind: RuneWinTouchpadKind, _ current: Int32,
                             _ previous: Int32, _ matrix: UnsafePointer<Float>?) -> Int32 {
    guard let context else { return 0 }
    let host = Unmanaged<Win32TouchpadHost>.fromOpaque(context).takeUnretainedValue()
    switch kind {
    case RUNE_WIN_DM_CONTACT:
        return host.submit(.contactClaimed) | RUNE_WIN_DM_WAKE
    case RUNE_WIN_DM_INTERACTION:
        return host.submit(.interaction(.init(native: current)))
    case RUNE_WIN_DM_STATUS:
        return host.submit(.status(.init(native: current), previous: .init(native: previous)))
    case RUNE_WIN_DM_TRANSFORM:
        guard let matrix, let t = Win32DirectManipulation.Transform(
            xx: matrix[0], yy: matrix[3], tx: matrix[4], ty: matrix[5]
        ) else { return 0 }
        return host.submit(.transform(t))
    default: return 0
    }
}

internal final class Win32TouchpadHost {
    typealias DM = Win32DirectManipulation
    private var machine = DM()
    private var pending: [DM.Effect] = []
    private var window: OpaquePointer?
    var shouldPoll: Bool { window != nil && (machine.shouldPoll || !pending.isEmpty) }

    init?(_ window: OpaquePointer) {
        guard rune_win_touchpad_install(window, Unmanaged.passUnretained(self).toOpaque(), receiveTouchpad) != 0
        else { return nil }
        self.window = window
    }

    func close() {
        guard let mounted = window else { return }
        window = nil
        rune_win_touchpad_close(mounted)
    }

    deinit { close() }

    fileprivate func submit(_ event: DM.Event) -> Int32 {
        let polling = machine.shouldPoll
        var flags: Int32 = 0
        for effect in machine.step(event) {
            if effect == .resetViewport { flags |= RUNE_WIN_DM_RESET }
            else { pending.append(effect) }
        }
        if !polling && machine.shouldPoll { flags |= RUNE_WIN_DM_WAKE }
        return flags
    }

    func poll(cancel: Bool) -> (steps: [DM.Effect], mods: Mods) {
        guard let window, shouldPoll else { return ([], .none) }
        if cancel { _ = submit(.cancel) }
        let bits = rune_win_touchpad_poll(window, cancel ? 1 : 0)
        if !cancel { _ = submit(.pollTick) }
        let steps = pending
        pending = []
        return (steps, Win32KeyMap.modifiers(bits))
    }
}
#endif
