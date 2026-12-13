/// Install every window's shortcut and menu receivers before the first
/// window runs its setup or queued updates. A startup update may configure
/// a later window, including one which has no native handle yet.
final class WindowLaunchBindings {
    private let wake = Waker()
    private var owner: (any HostedWindowEntry)?
    private var shortcuts: ShortcutGuard?

    static func prepare(_ windows: [AnyWindowSpec], headless: Bool = false) -> [WindowLaunchBindings?] {
        windows.map { spec in
            guard !spec.handle.isClosed, let entry = spec.nativeHostEntry else { return nil }
            return WindowLaunchBindings(entry, headless: headless)
        }
    }

    init(_ entry: any HostedWindowEntry, headless: Bool = false) {
        owner = entry
        entry.markMenusRunning(true)
        shortcuts = entry.attachShortcuts(wake: wake, headless: headless)
    }

    /// A raw AppSpec has no shared queue until the native host builds it.
    var attached: Bool { shortcuts != nil }

    /// Keep the registration alive, including any activations already
    /// queued by the backend. The session now owns both guards.
    func take(waker: Waker) -> ShortcutGuard? {
        wake.setCallback { waker.wake() }
        owner = nil
        defer { shortcuts = nil }
        return shortcuts
    }

    /// A failed startup or rejected entry must release its registrations
    /// before the next creation attempt, even if no session was installed.
    func cancel() {
        shortcuts?.close()
        shortcuts = nil
        owner?.markMenusRunning(false)
        owner = nil
    }

    deinit { cancel() }
}
