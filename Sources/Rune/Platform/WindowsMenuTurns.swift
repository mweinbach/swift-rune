#if os(Windows)
import CRuneWin32

@MainActor
final class WindowsMenuTurns {
    private let tick: () -> Void

    init(_ tick: @escaping () -> Void) {
        self.tick = tick
        rune_win_set_menu_turn(Unmanaged.passUnretained(self).toOpaque()) { raw in
            guard let raw else { return }
            let turns = Unmanaged<WindowsMenuTurns>.fromOpaque(raw).takeUnretainedValue()
            MainActor.assumeIsolated { turns.tick() }
        }
    }

    func uninstall() { rune_win_set_menu_turn(nil, nil) }
}
#endif
