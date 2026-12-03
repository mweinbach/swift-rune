import Foundation

/// Browser Screen Wake Lock driver for `App.keepAwake` / `Tx.setKeepAwake` (upstream
/// `38695c064`, `platform/web/{app,frame,input}.rs` + `bridge.js` `syncKeepAwake`).
///
/// The page polls `rune_web_keep_awake` after each event and frame: 1 asks it to acquire a
/// `navigator.wakeLock` screen lock, 0 to release it, -1 means no change. Browsers drop the lock
/// whenever the page is hidden; `rune-web-wake-lock.mjs` re-acquires it on `visibilitychange`
/// while still wanted, so the host only reports what the app wants.
public struct WebKeepAwake: Sendable, Equatable {
    /// Whether the app currently wants the screen kept awake.
    public private(set) var wanted: Bool = false
    /// The command the page has not read yet (1 acquire, 0 release, -1 none).
    public private(set) var pending: Int32 = -1

    public init(wanted: Bool = false) {
        if wanted { set(true) }
    }

    /// Records the app's wish; a change queues a command for the page. Returns whether it changed.
    @discardableResult
    public mutating func set(_ on: Bool) -> Bool {
        guard on != wanted else { return false }
        wanted = on
        pending = on ? 1 : 0
        return true
    }

    /// Drains the queued command.
    public mutating func take() -> Int32 {
        defer { pending = -1 }
        return pending
    }
}

extension WebAppHost {
    /// Applies `App.keepAwake` at startup or a `Tx.setKeepAwake` request (`host.window_keep_awake`).
    @discardableResult
    public func setKeepAwake(_ on: Bool) -> Bool {
        keepAwake.set(on)
    }

    /// The page's next wake-lock command, after draining any runtime keep-awake request.
    public func takeKeepAwakeCommand() -> Int32 {
        if let requested = keepAwakeSource?() { keepAwake.set(requested) }
        return keepAwake.take()
    }
}
