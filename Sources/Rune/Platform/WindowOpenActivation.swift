// crates/rune/src/window/host/lifecycle/show.rs
enum WindowOpenActivation {
    /// The startup environment is always consumed on the first open, even
    /// if another process supplied a more specific token. A handoff, by
    /// contrast, can remain available for the next eligible window.
    static func resolve(explicit: String?, environment: String?, handed: () -> String?) -> String? {
        if let explicit, !explicit.isEmpty { return explicit }
        if let environment, !environment.isEmpty { return environment }
        return handed()
    }

    static func queued<State>(visible: Bool, shared: AppShared<State>, handle: String?) -> String? {
        guard visible else { return nil }
        let appToken = shared.takeActivationToken()
        return handle ?? appToken
    }
}

#if os(Linux)
import CRuneLinux
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

@MainActor
enum LinuxWindowActivation {
    /// SDL delivers key, pointer and touch input on the event-loop thread.
    /// The most recent press may have opened a different toplevel.
    private(set) static var source: UInt32?

    static func press(_ event: RuneLinuxEvent) {
        switch event.kind {
        case RuneLinuxKey, RuneLinuxButton:
            if event.active && !event.repeated { source = event.windowID }
        case RuneLinuxTouchDown: source = event.windowID
        default: break
        }
    }

    static func forget(_ id: UInt32) {
        if source == id { source = nil }
    }

    static func token(for explicit: String?) -> String? {
        let environment = SingleInstance.launchToken
        if getenv("XDG_ACTIVATION_TOKEN") != nil { unsetenv("XDG_ACTIVATION_TOKEN") }
        if getenv("DESKTOP_STARTUP_ID") != nil { unsetenv("DESKTOP_STARTUP_ID") }
        return WindowOpenActivation.resolve(explicit: explicit, environment: environment) {
            InstanceLaunches.shared.takeToken()
        }
    }
}
#endif
