import Foundation
import RunePerf

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(WinSDK)
import WinSDK
#endif

// MARK: - process_age on Linux and Windows (`tooling/perf_warn/launch.rs`, `d47072718`)
// (macOS stays in PerfWarn.swift; the browser page age from `edb36c63f` is S2's `RunePageClock`.)

extension PerfLaunch {
    static let maximumDirectPreInitSeconds: Double = 0.05

    static func linuxStatStartTicks(_ stat: String) -> Double? {
        guard let close = stat.lastIndex(of: ")") else { return nil }
        let fields = stat[stat.index(after: close)...].split(whereSeparator: \.isWhitespace)
        guard fields.count > 19 else { return nil }
        return Double(fields[19])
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
        linuxProcessAge(stat: stat, schedstat: schedstat, status: status,
                        ticksPerSecond: ticks, bootNow: now, imageStart: nil)
    }

    private static func linuxProcessAge(
        stat: String?, schedstat: String?, status: String?, ticksPerSecond ticks: Double,
        bootNow now: Double, imageStart: Double?
    ) -> TimeInterval? {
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
        return linuxProcessAge(startTicks: stat.flatMap(linuxStatStartTicks), ticksPerSecond: ticks,
                               ran: ran, neverBlocked: neverBlocked, bootNow: now, imageStart: imageStart)
    }

    /// If the executable was loaded well after the kernel started this
    /// process, its inherited start tick includes unrelated work before exec.
    static func linuxProcessAge(startTicks: Double?, ticksPerSecond ticks: Double, ran: Double?,
                                neverBlocked: Bool, bootNow now: Double, imageStart: Double?) -> TimeInterval? {
        guard now.isFinite, now >= 0 else { return nil }
        let image = imageStart.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        let imageAge = image.map { max(0, now - $0) }
        guard let start = startTicks, start.isFinite, start >= 0, ticks.isFinite, ticks > 0 else { return imageAge }
        let endTick = (start + 1) / ticks
        if let image, image - endTick >= maximumDirectPreInitSeconds { return imageAge }

        let latest = max(now - start / ticks, 0)
        let earliest = min(max(now - endTick, 0), latest)
        func clamp(_ v: Double) -> Double { min(max(v, earliest), latest) }
        switch ran.flatMap({ $0.isFinite && $0 > 0 ? $0 : nil }) {
        case let ran? where neverBlocked: return clamp(ran)
        case let ran?: return (clamp(ran) + latest) / 2
        case nil: return (earliest + latest) / 2
        }
    }

    /// How long this process has run from the system's record of its start on Linux and Windows
    /// (`system_process_age`); `nil` elsewhere.
    static func systemProcessAge() -> TimeInterval? {
        #if os(Linux) && (canImport(Glibc) || canImport(Musl))
        // Both /proc reads come before the clock, so neither runs past it.
        let stat = try? String(contentsOfFile: "/proc/self/stat", encoding: .utf8)
        let schedstat = try? String(contentsOfFile: "/proc/self/schedstat", encoding: .utf8)
        let status = try? String(contentsOfFile: "/proc/self/status", encoding: .utf8)
        let ticks = Double(sysconf(Int32(_SC_CLK_TCK)))
        var now = timespec()
        guard clock_gettime(CLOCK_BOOTTIME, &now) == 0 else { return nil }
        let bootNow = Double(now.tv_sec) + Double(now.tv_nsec) * 1e-9
        let image = ProcessTimingProbes.imageStartBoottime().map { Double($0) * 1e-9 }
        return linuxProcessAge(stat: stat, schedstat: schedstat, status: status,
                               ticksPerSecond: ticks, bootNow: bootNow, imageStart: image)
        #elseif os(Windows) && canImport(WinSDK)
        var created = FILETIME(), exited = FILETIME(), kernel = FILETIME(), user = FILETIME()
        // The current-process pseudo-handle is borrowed, not closed.
        guard GetProcessTimes(GetCurrentProcess(), &created, &exited, &kernel, &user).boolValue else { return nil }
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
