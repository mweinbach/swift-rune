#if os(macOS)
import AppKit
#endif

/// Delivers one application reopen to the same set of hosts before deciding
/// whether a default window should be shown. A torn-down host returns nil.
@MainActor
enum NativeReopen {
    struct Session: Sendable {
        let candidate: @MainActor () -> DesktopReopenCandidate?
        let notify: @MainActor (Bool) -> Bool
        let applyPending: @MainActor () -> Void
        let reopen: @MainActor () -> Void
    }

    /// WindowHandle requests made in hooks may post to the main queue. Resolve
    /// the target on the next turn, after those requests and direct app updates.
    static func notify(
        _ sessions: [Session], suppressed: () -> Bool, accessory: () -> Bool
    ) -> Bool {
        guard !suppressed() else { return false }
        let visible = DesktopReopen.hasVisible(sessions.compactMap { $0.candidate() })
        var handled = false
        for session in sessions where session.candidate() != nil {
            if session.notify(visible) { handled = true }
        }
        return !handled && !suppressed() && !accessory()
    }

    static func restore(
        _ sessions: [Session], suppressed: () -> Bool, unhide: () -> Void
    ) {
        guard !suppressed() else { return }
        for session in sessions where session.candidate() != nil { session.applyPending() }
        guard !suppressed() else { return }
        unhide()
        let candidates = sessions.map {
            $0.candidate() ?? DesktopReopenCandidate(reopenable: false, visible: false)
        }
        if let index = DesktopReopen.target(candidates) { sessions[index].reopen() }
    }

    #if os(macOS)
    static func send(_ sessions: [Session]) -> Bool {
        guard !sessions.isEmpty else { return false }
        // AppKit can ask while dispatching an event that still borrows app state.
        DispatchQueue.main.async {
            guard notify(sessions, suppressed: { MacOSWindowLifecycle.suppressReopen },
                         accessory: { NSApp.activationPolicy() != .regular }) else { return }
            DispatchQueue.main.async {
                restore(sessions, suppressed: { MacOSWindowLifecycle.suppressReopen }) {
                    if NSApp.isHidden { NSApp.unhide(nil) }
                }
            }
        }
        return true
    }
    #endif
}
