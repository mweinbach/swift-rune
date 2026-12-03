import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(WinSDK)
import WinSDK
#endif

// MARK: - process_age (`tooling/perf_warn/launch.rs`, `edb36c63f` + `d47072718`)

extension PerfLaunch {
    /// The browser host's `performance.now()` in milliseconds: how long the page has existed,
    /// counted from the start of its navigation (`performance.timeOrigin`). The web host
    /// installs it; `nil` (the default, and on native targets) reports no page age
    /// (`rune_core::time::page_clock::page_age`, `edb36c63f`).
    nonisolated(unsafe) public static var pagePerformanceNow: (@Sendable () -> Double)? = nil

    /// How long the page has existed, from `performance.now()` read raw; `nil` for a reading
    /// that isn't a finite, non-negative time (`rune_core::time::page_age`).
    public static func pageAge(performanceNowMs: Double?) -> TimeInterval? {
        guard let ms = performanceNowMs, ms.isFinite, ms >= 0 else { return nil }
        return ms / 1000.0
    }

    /// Linux `process_age` from `/proc` text and the boot clock (`d47072718`).
    ///
    /// Field 22 of `/proc/self/stat` is the start in clock ticks since boot (10 ms on most
    /// systems), so the age lies in the tick before `now - start`. The main thread's time on a
    /// CPU and waiting for one (`/proc/self/schedstat`, in ns; zeros where the kernel keeps no
    /// such stats) is at most the age, and is the age while the thread has never blocked (no
    /// voluntary context switch), as before `main`; otherwise the age is taken as the middle of
    /// what is left of the tick. Fields after the command's closing parenthesis start at field 3.
    public static func linuxProcessAge(
        stat: String,
        schedstat: String?,
        status: String?,
        ticksPerSecond ticks: Double,
        bootNow now: Double
    ) -> TimeInterval? {
        guard let close = stat.lastIndex(of: ")") else { return nil }
        let fields = stat[stat.index(after: close)...].split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" })
        guard fields.count > 19, let start = Double(fields[19]), ticks > 0 else { return nil }
        let ran: Double? = schedstat.flatMap { s in
            let ns = s.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" })
            guard ns.count >= 2, let a = Double(ns[0]), let b = Double(ns[1]) else { return nil }
            let ran = (a + b) * 1e-9
            return ran > 0 ? ran : nil
        }
        let neverBlocked = status.map { s in
            s.split(separator: "\n").contains { line in
                guard line.hasPrefix("voluntary_ctxt_switches:") else { return false }
                return line.dropFirst("voluntary_ctxt_switches:".count).trimmingCharacters(in: .whitespaces) == "0"
            }
        } ?? false
        let latest = max(now - start / ticks, 0)
        let earliest = min(max(now - (start + 1) / ticks, 0), latest)
        func clamp(_ v: Double) -> Double { min(max(v, earliest), latest) }
        switch ran {
        case let ran? where neverBlocked: return clamp(ran)
        case let ran?: return (clamp(ran) + latest) / 2
        case nil: return (earliest + latest) / 2
        }
    }

    /// How long this process has run from the system's record of its start (`system_process_age`).
    static func systemProcessAge() -> TimeInterval? {
        #if os(macOS)
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        let rc = mib.withUnsafeMutableBufferPointer { buf in
            sysctl(buf.baseAddress, u_int(buf.count), &info, &size, nil, 0)
        }
        guard rc == 0 else { return nil }
        let startTv = info.kp_proc.p_starttime
        var nowTv = timeval()
        guard gettimeofday(&nowTv, nil) == 0 else { return nil }
        let elapsed = Double(nowTv.tv_sec - startTv.tv_sec) + Double(nowTv.tv_usec - startTv.tv_usec) / 1_000_000.0
        return max(0.0, elapsed)
        #elseif os(Linux) && (canImport(Glibc) || canImport(Musl))
        // Both /proc reads come before the clock, so neither runs past it.
        guard let stat = try? String(contentsOfFile: "/proc/self/stat", encoding: .utf8) else { return nil }
        let schedstat = try? String(contentsOfFile: "/proc/self/schedstat", encoding: .utf8)
        let status = try? String(contentsOfFile: "/proc/self/status", encoding: .utf8)
        let ticks = Double(sysconf(Int32(_SC_CLK_TCK)))
        var now = timespec()
        guard ticks > 0, clock_gettime(CLOCK_BOOTTIME, &now) == 0 else { return nil }
        let bootNow = Double(now.tv_sec) + Double(now.tv_nsec) * 1e-9
        return linuxProcessAge(stat: stat, schedstat: schedstat, status: status, ticksPerSecond: ticks, bootNow: bootNow)
        #elseif os(Windows) && canImport(WinSDK)
        var created = FILETIME(), exited = FILETIME(), kernel = FILETIME(), user = FILETIME()
        // The current-process pseudo-handle is borrowed, not closed.
        guard GetProcessTimes(GetCurrentProcess(), &created, &exited, &kernel, &user) else { return nil }
        // FILETIME counts 100 ns ticks from 1601.
        let raw = (UInt64(created.dwHighDateTime) << 32) | UInt64(created.dwLowDateTime)
        guard raw >= 116_444_736_000_000_000 else { return nil }
        let start = Double(raw - 116_444_736_000_000_000) * 100e-9
        let age = Date().timeIntervalSince1970 - start
        return age >= 0 ? age : nil
        #else
        return nil
        #endif
    }
}
