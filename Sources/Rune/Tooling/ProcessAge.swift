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

// MARK: - Native process age (`tooling/perf_warn/launch.rs`)

extension PerfLaunch {
    static let maximumDirectPreInitNS: UInt64 = 50_000_000
    static let maximumDirectPreInitSeconds = Double(maximumDirectPreInitNS) * 1e-9

    static func macOSProcessStartNS(seconds: UInt64, microseconds: UInt64) -> UInt64? {
        guard microseconds < 1_000_000 else { return nil }
        let (sec, overflow) = seconds.multipliedReportingOverflow(by: 1_000_000_000)
        let (result, carry) = sec.addingReportingOverflow(microseconds * 1_000)
        return overflow || carry ? nil : result
    }

    /// The BSD timestamp is inherited from fork. Include the loader interval
    /// for direct launches, but exclude a launcher that waited before exec.
    /// Keep elapsed time monotonic even if the system clock jumps.
    static func macOSProcessAgeNS(processStart: UInt64?, nowRealtime: UInt64?, nowMonotonic: UInt64?,
                                  imageRealtime: UInt64?, imageMonotonic: UInt64?) -> UInt64? {
        func elapsed(_ now: UInt64?, _ start: UInt64?) -> UInt64? {
            guard let now, let start else { return nil }
            return max(now, start) - start
        }
        let mono = elapsed(nowMonotonic, imageMonotonic)
        let image = mono ?? elapsed(nowRealtime, imageRealtime)
        guard let processStart else { return image }
        if let imageRealtime {
            let before = max(processStart, imageRealtime) - processStart
            if before >= maximumDirectPreInitNS { return image }
            if let mono {
                let (total, overflow) = before.addingReportingOverflow(mono)
                return overflow ? .max : total
            }
        } else if let mono {
            return mono
        }
        guard let nowRealtime, nowRealtime >= processStart else { return image }
        return nowRealtime - processStart
    }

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

    static func systemProcessAge() -> TimeInterval? {
        #if os(macOS)
        func read(_ clock: clockid_t) -> UInt64? {
            var now = timespec()
            guard clock_gettime(clock, &now) == 0, now.tv_sec >= 0, (0..<1_000_000_000).contains(now.tv_nsec)
            else { return nil }
            let (seconds, overflow) = UInt64(now.tv_sec).multipliedReportingOverflow(by: 1_000_000_000)
            let (result, carry) = seconds.addingReportingOverflow(UInt64(now.tv_nsec))
            return overflow || carry ? nil : result
        }
        let start = ProcessTimingProbes.macOSProcessStart().flatMap {
            macOSProcessStartNS(seconds: $0.seconds, microseconds: $0.microseconds)
        }
        let image = ProcessTimingProbes.macOSImageStart()
        let mono = read(CLOCK_MONOTONIC)
        let real = image.monotonic == nil || mono == nil ? read(CLOCK_REALTIME) : nil
        return macOSProcessAgeNS(processStart: start, nowRealtime: real, nowMonotonic: mono,
                                 imageRealtime: image.realtime, imageMonotonic: image.monotonic).map { Double($0) * 1e-9 }
        #elseif os(Linux) && (canImport(Glibc) || canImport(Musl))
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
