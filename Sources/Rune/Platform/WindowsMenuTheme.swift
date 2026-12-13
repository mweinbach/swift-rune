#if os(Windows)
import CRuneWin32
import Foundation

/// PreferredAppMode is process-wide. Never invoke uxtheme under the lock,
/// since refreshing policy or menus can re-enter the owning window.
final class WindowsMenuTheme: @unchecked Sendable {
    static let shared = WindowsMenuTheme()
    private let lock = NSLock()
    private var controller = Win32DarkMode.ModeController()

    private func run(_ actions: Win32DarkMode.ModeActions) {
        guard actions != .none else { return }
        rune_win_menu_effects(actions.setMode ?? 0, actions.refresh ? 1 : 0, actions.flush ? 1 : 0)
    }

    func setBase(_ theme: Win32DarkMode.MenuTheme) {
        run(lock.withLock { controller.setBase(theme) })
    }

    func enterQuery(flushIfSystem: Bool) {
        run(lock.withLock { controller.enterQuery(flushIfSystem: flushIfSystem) })
    }

    func exitQuery() {
        run(lock.withLock { controller.exitQuery() })
    }

    func enterPopup(dark: Bool) -> Bool? {
        let update = lock.withLock { controller.pushPopup(dark: dark) }
        run(update.actions)
        return update.previous
    }

    func exitPopup(previous: Bool?) {
        run(lock.withLock { controller.popPopup(previous: previous) })
    }
}

/// Scoped to TrackPopupMenuEx itself, even when another window becomes
/// focused or the owner is destroyed during User32's nested message loop.
func win32PopupThemeScope(_ enter: Int32, _ value: Int32) -> Int32 {
    if enter != 0 {
        let previous = WindowsMenuTheme.shared.enterPopup(dark: value != 0)
        return previous.map { $0 ? 1 : 0 } ?? -1
    }
    WindowsMenuTheme.shared.exitPopup(previous: value < 0 ? nil : value != 0)
    return 0
}

func win32MenuQueryScope(_ enter: Int32, _ area: UnsafePointer<UInt16>?, _ length: UInt32) -> Int32 {
    if enter != 0 {
        guard length < 64 else { return 0 }
        let units = area.map { Array(UnsafeBufferPointer(start: $0, count: Int(length))) }
        guard Win32DarkMode.shouldRefreshColorPolicyArea(units) else { return 0 }
        WindowsMenuTheme.shared.enterQuery(flushIfSystem: true)
    } else {
        WindowsMenuTheme.shared.exitQuery()
    }
    return 1
}
#endif
