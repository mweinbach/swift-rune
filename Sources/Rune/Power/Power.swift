import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

// MARK: - System Power & Session Lock Lifecycle (`crates/rune/src/power.rs`)

/// macOS sleep/wake deduplication state (`power::MacWakeState`).
/// Ensures normal user wakes emit `.didWake(user: true)` once regardless of whether
/// `NSWorkspaceScreensDidWakeNotification` arrives before or after `NSWorkspaceDidWakeNotification`,
/// while dark wakes emit `.didWake(user: false)` first and upgrade to `.didWake(user: true)`
/// if displays later wake.
public enum MacWakeState: Sendable, Equatable, Hashable {
    case awake
    case sleeping
    case wakingUser
    case darkAwake
}

/// Notifications observed on macOS by `MacPowerWatch` (`power::MacSignal`).
public enum MacPowerSignal: Sendable, Equatable, Hashable {
    case willSleep
    case didWake(displayAsleep: Bool)
    case screensDidWake
    case screenLocked
    case screenUnlocked
}

/// Pure transition function mapping a macOS workspace / distributed notification into a `PowerEvent`
/// (`power::step_mac`).
public func stepMacPower(state: inout MacWakeState, signal: MacPowerSignal) -> PowerEvent? {
    switch signal {
    case .willSleep:
        state = .sleeping
        return .willSleep
    case .didWake(let displayAsleep):
        let user = (state == .wakingUser) || !displayAsleep
        state = user ? .awake : .darkAwake
        return .didWake(user: user)
    case .screensDidWake:
        switch state {
        case .sleeping:
            state = .wakingUser
            return nil
        case .darkAwake:
            state = .awake
            return .didWake(user: true)
        case .awake, .wakingUser:
            return nil
        }
    case .screenLocked:
        return .screenLocked
    case .screenUnlocked:
        return .screenUnlocked
    }
}

/// Win32 power broadcast and session change constants (`power.rs`).
public enum WinPowerConstants {
    public static let pbtApmSuspend: UInt = 0x0004
    public static let pbtApmResumeSuspend: UInt = 0x0007
    public static let pbtApmResumeAutomatic: UInt = 0x0012
    public static let wtsSessionLock: UInt = 0x0007
    public static let wtsSessionUnlock: UInt = 0x0008
}

/// Windows wake-deduplication state (`power::WinWakeState`).
public enum WinWakeState: Sendable, Equatable, Hashable {
    case awake
    case sleeping
    case darkAwake
    case userWoke
}

/// Pure transition mapping a Windows `WM_POWERBROADCAST` `wParam` into a `PowerEvent`
/// (`power::step_win_power`).
public func stepWinPower(
    state: inout WinWakeState,
    wparam: UInt,
    isResumeAutomatic: () -> Bool
) -> PowerEvent? {
    switch wparam {
    case WinPowerConstants.pbtApmSuspend:
        state = .sleeping
        return .willSleep
    case WinPowerConstants.pbtApmResumeAutomatic:
        let automatic = isResumeAutomatic()
        state = automatic ? .darkAwake : .userWoke
        return .didWake(user: !automatic)
    case WinPowerConstants.pbtApmResumeSuspend:
        switch state {
        case .userWoke:
            state = .awake
            return nil
        case .awake, .sleeping, .darkAwake:
            state = .awake
            return .didWake(user: true)
        }
    default:
        return nil
    }
}

/// Pure mapper translating a Windows `WM_WTSSESSION_CHANGE` `wParam` into a `PowerEvent`
/// (`power::map_win_session_change`).
public func mapWinSessionChange(wparam: UInt) -> PowerEvent? {
    switch wparam {
    case WinPowerConstants.wtsSessionLock:
        return .screenLocked
    case WinPowerConstants.wtsSessionUnlock:
        return .screenUnlocked
    default:
        return nil
    }
}

/// Pure mapper translating a systemd-logind `PrepareForSleep(bool)` signal into a `PowerEvent`
/// (`power::map_logind_prepare_for_sleep`).
public func mapLogindPrepareForSleep(goingToSleep: Bool) -> PowerEvent {
    goingToSleep ? .willSleep : .didWake(user: true)
}

/// Pure deduplicating mapper for systemd-logind session `LockedHint` updates
/// (`power::step_logind_locked_hint`).
public func stepLogindLockedHint(lastLocked: inout Bool?, locked: Bool) -> PowerEvent? {
    if lastLocked == locked {
        return nil
    }
    lastLocked = locked
    return locked ? .screenLocked : .screenUnlocked
}

/// Thermal pressure level used by display-link pacing (`platform/display_link_machine.rs`).
public enum ThermalPressure: String, Sendable, Equatable, Hashable, Comparable {
    case nominal
    case fair
    case serious
    case critical

    private var rank: Int {
        switch self {
        case .nominal: return 0
        case .fair: return 1
        case .serious: return 2
        case .critical: return 3
        }
    }

    public static func < (lhs: ThermalPressure, rhs: ThermalPressure) -> Bool {
        lhs.rank < rhs.rank
    }

    /// Reads the host OS thermal pressure level when available, else `.nominal`.
    public static func current() -> ThermalPressure {
        #if os(macOS) || os(iOS) || os(tvOS) || os(visionOS)
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        @unknown default: return .nominal
        }
        #else
        return .nominal
        #endif
    }

    /// Reads whether the OS Low Power Mode is currently enabled.
    public static func isLowPowerModeEnabled() -> Bool {
        #if os(macOS) || os(iOS) || os(tvOS) || os(visionOS)
        return ProcessInfo.processInfo.isLowPowerModeEnabled
        #else
        return false
        #endif
    }
}

/// Event-loop subsystem owning the platform power & session-lock watcher (`power::PowerWatch`).
/// Starts lazily when at least one live host has registered `App.onPower` and tears down
/// automatically when no listener remains or on `shutdown()` / `deinit`.
public final class PowerWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var started: Bool = false
    private var cancelPlatform: (@Sendable () -> Void)?

    public init() {}

    public var isRunning: Bool {
        lock.withLock { started }
    }

    /// Synchronizes watcher lifetime with whether any live host needs `PowerEvent` delivery.
    public func sync(
        needed: Bool,
        emit: @escaping @Sendable (PowerEvent) -> Void
    ) {
        if !needed {
            shutdown()
            return
        }
        let shouldStart = lock.withLock { () -> Bool in
            guard !started else { return false }
            started = true
            return true
        }
        guard shouldStart else { return }
        startPlatform(emit: emit)
    }

    private func startPlatform(emit: @escaping @Sendable (PowerEvent) -> Void) {
        #if os(macOS)
        let startBlock: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            let watch = MacPowerWatch(emit: emit)
            let keepAlive = self.lock.withLock { () -> Bool in
                guard self.started else { return false }
                self.cancelPlatform = {
                    watch?.stop()
                }
                return true
            }
            if !keepAlive {
                watch?.stop()
            }
        }
        if Thread.isMainThread {
            MainActor.assumeIsolated { startBlock() }
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { startBlock() }
            }
        }
        #else
        _ = emit
        #endif
    }

    /// Tears down any active platform watcher observers (`PowerWatch::shutdown`).
    public func shutdown() {
        let cancel = lock.withLock { () -> (@Sendable () -> Void)? in
            started = false
            let fn = cancelPlatform
            cancelPlatform = nil
            return fn
        }
        cancel?()
    }

    deinit {
        shutdown()
    }
}
