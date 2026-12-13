import Foundation

/// Process-wide sleep inhibition is independent of window visibility.
public enum KeepAwakeScope: Sendable, Hashable {
    /// Prevent idle system sleep while allowing normal display dimming and locking.
    case system
    /// Keep the display and system awake.
    case display
}

/// Indicates whether this build contains a backend. System policy or a missing
/// desktop service can still prevent the requested inhibition from taking effect.
public func keepAwakeSupported(_ scope: KeepAwakeScope) -> Bool {
    #if (os(macOS) && canImport(IOKit)) || os(Windows) || (os(Linux) && canImport(CRuneLinux) && canImport(Dispatch))
    true
    #else
    false
    #endif
}

/// Holds one system or display sleep request until released or deallocated.
/// Retain the guard for the lifetime of the work that requires the hold.
public final class KeepAwakeGuard: KeepAwakeHold, @unchecked Sendable {
    public let scope: KeepAwakeScope
    private let lock = NSLock()
    private var releaseHold: (() -> Void)?

    init(_ scope: KeepAwakeScope, release: @escaping () -> Void) {
        self.scope = scope
        self.releaseHold = release
    }

    public static func acquire(_ scope: KeepAwakeScope, reason: String) throws(KeepAwakeError) -> KeepAwakeGuard {
        #if os(macOS) && canImport(IOKit)
        let hold = try MacKeepAwakeHold.acquire(scope: scope, reason: reason).get()
        return KeepAwakeGuard(scope, release: hold.release)
        #elseif os(Windows)
        return try Win32KeepAwakeWorker.shared.acquire(scope)
        #elseif os(Linux) && canImport(CRuneLinux) && canImport(Dispatch)
        return LinuxSleepInhibitor.shared(scope).acquire(app: RuneAppIdentity.appId ?? "rune", reason: reason)
        #elseif os(Linux)
        throw .unsupported("Linux sleep inhibition requires D-Bus support")
        #else
        throw .unsupported("sleep inhibition is unavailable on this platform")
        #endif
    }

    public static func system(_ reason: String) throws(KeepAwakeError) -> KeepAwakeGuard {
        try acquire(.system, reason: reason)
    }

    public static func display(_ reason: String) throws(KeepAwakeError) -> KeepAwakeGuard {
        try acquire(.display, reason: reason)
    }

    /// True while this client owns its request. Linux resolves it asynchronously.
    public var isActive: Bool { lock.withLock { releaseHold != nil } }

    public func release() {
        let release = lock.withLock { () -> (() -> Void)? in
            defer { releaseHold = nil }
            return releaseHold
        }
        release?()
    }

    deinit { release() }
}
