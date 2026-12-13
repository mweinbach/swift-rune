// crates/rune/src/power.rs, power/{linux,macos,win32}.rs (#6241)
#if os(macOS)
import CRuneAppKit
#elseif os(Windows)
import CRuneWin32
#elseif os(Linux)
import CRuneLinux
#endif
#if canImport(Dispatch)
import Dispatch
import Foundation
#endif

/// Time since the last keyboard, pointer or other input in the OS session,
/// including activity in other applications. Returns nil when unavailable.
///
/// Linux queries the session bus on demand in the background. The first call
/// returns nil while the probe warms. Later calls extrapolate the last sample
/// with monotonic time, including during a refresh.
public func systemIdleTime() -> Duration? {
    #if os(macOS)
    SystemIdleTime.mac(seconds: rune_mac_system_idle_seconds())
    #elseif os(Windows)
    var now: UInt32 = 0, lastInput: UInt32 = 0
    guard rune_win_idle_ticks(&now, &lastInput) != 0 else { return nil }
    return SystemIdleTime.windows(now: now, lastInput: lastInput)
    #elseif os(Linux) && canImport(Dispatch)
    SystemIdleTime.cache.query()
    #else
    nil
    #endif
}

enum SystemIdleTime {
    static func mac(seconds: Double) -> Duration? {
        guard seconds.isFinite, seconds >= 0, seconds < Double(UInt64.max) else { return nil }
        let whole = UInt64(seconds)
        let nanos = ((seconds - Double(whole)) * 1_000_000_000).rounded(.toNearestOrEven)
        return .seconds(whole) + .nanoseconds(Int64(nanos))
    }

    static func windows(now: UInt32, lastInput: UInt32) -> Duration {
        .milliseconds(now &- lastInput)
    }

    #if os(Linux) && canImport(Dispatch)
    // The session and its mutable backend preference belong exclusively to
    // this cache's serial queue. Creating a session does no IPC.
    private final class Session {
        private let handle = rune_linux_idle_create()
        deinit { rune_linux_idle_destroy(handle) }

        func read() -> Duration? {
            var value: UInt64 = 0
            switch rune_linux_idle_query(handle, &value) {
            case RuneLinuxIdleMilliseconds: return .milliseconds(value)
            case RuneLinuxIdleSeconds: return .seconds(value)
            default: return nil
            }
        }
    }

    static let cache = AsyncIdleCache(probe: Session().read)
    #endif
}

#if canImport(Dispatch)
/// Readers only hold the snapshot lock while copying or publishing state.
/// The serial worker owns the probe, and no worker is scheduled while idle.
final class AsyncIdleCache: @unchecked Sendable {
    private let worker = DispatchQueue(label: "rune-idle-probe", qos: .utility)
    private let refresh: Duration
    private let unavailableRetry: Duration
    private let now: @Sendable () -> Duration
    private let probe: () -> Duration?
    private let lock = NSLock()
    private var snapshot: (at: Duration, idle: Duration?)?
    private var inFlight = false

    init(refresh: Duration = .milliseconds(250),
         unavailableRetry: Duration = .seconds(5),
         now: @escaping @Sendable () -> Duration = {
             .nanoseconds(DispatchTime.now().uptimeNanoseconds)
         },
         probe: sending @escaping () -> Duration?) {
        self.refresh = refresh
        self.unavailableRetry = unavailableRetry
        self.now = now
        self.probe = probe
    }

    func query() -> Duration? {
        let time = now()
        let (value, schedule) = lock.withLock { () -> (Duration?, Bool) in
            var value: Duration?
            if let snapshot {
                let elapsed = max(.zero, time - snapshot.at)
                value = snapshot.idle.map { $0 + elapsed }
                if elapsed < (snapshot.idle == nil ? unavailableRetry : refresh) {
                    return (value, false)
                }
            }
            guard !inFlight else { return (value, false) }
            inFlight = true
            return (value, true)
        }
        if schedule {
            worker.async { [self] in
                let idle = probe()
                let completed = now()
                lock.withLock {
                    snapshot = (completed, idle)
                    inFlight = false
                }
            }
        }
        return value
    }
}
#endif
