import Foundation
#if canImport(Darwin)
import Darwin
#if os(macOS)
import CRuneProcwatch
#endif
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Android)
import Android
#elseif canImport(WinSDK)
import WinSDK
#endif

/// Lightweight process counters. Each field stays nil if unsupported or
/// unavailable. The macOS footprint and resident memory are independent.
public struct Usage: Sendable, Equatable, Codable {
    public var footprint: UInt64?
    public var footprintPeak: UInt64?
    public var resident: UInt64?
    public var residentPeak: UInt64?
    public var privateCommit: UInt64?
    public var anonymousResident: UInt64?
    public var fds: UInt32?
    public var cpuTime: Duration?

    public init(footprint: UInt64? = nil, footprintPeak: UInt64? = nil,
                resident: UInt64? = nil, residentPeak: UInt64? = nil, privateCommit: UInt64? = nil,
                anonymousResident: UInt64? = nil, fds: UInt32? = nil, cpuTime: Duration? = nil) {
        self.footprint = footprint
        self.footprintPeak = footprintPeak
        self.resident = resident
        self.residentPeak = residentPeak
        self.privateCommit = privateCommit
        self.anonymousResident = anonymousResident
        self.fds = fds
        self.cpuTime = cpuTime
    }

    // Accumulate before dividing. A tick count and the timebase product
    // can both overflow UInt64 even for representable final durations.
    static func duration(ticks a: UInt64, _ b: UInt64, numerator: UInt32, denominator: UInt32) -> Duration? {
        guard numerator > 0 && denominator > 0 else { return nil }
        let first = a.multipliedFullWidth(by: UInt64(numerator))
        let second = b.multipliedFullWidth(by: UInt64(numerator))
        let (low, carry) = first.low.addingReportingOverflow(second.low)
        let high = first.high + second.high + (carry ? 1 : 0)
        let divisor = UInt64(denominator) * 1_000_000_000
        guard high < divisor else { return nil }
        let (seconds, remainder) = divisor.dividingFullWidth((high: high, low: low))
        return .seconds(seconds) + .nanoseconds(remainder / UInt64(denominator))
    }

    static func duration(userSeconds: Int64, userMicros: Int64, systemSeconds: Int64, systemMicros: Int64) -> Duration? {
        guard userSeconds >= 0 && userMicros >= 0 && systemSeconds >= 0 && systemMicros >= 0 else { return nil }
        let micros = UInt64(userMicros) + UInt64(systemMicros)
        let (seconds, overflow) = UInt64(userSeconds).addingReportingOverflow(UInt64(systemSeconds))
        let (whole, carry) = seconds.addingReportingOverflow(micros / 1_000_000)
        guard !overflow && !carry else { return nil }
        return .seconds(whole) + .microseconds(micros % 1_000_000)
    }
}

extension Procwatch {
    /// Samples the process's memory counters without enumerating file
    /// descriptors, querying CPU time or taking a process snapshot.
    public static func memoryUsage() -> Usage {
        #if os(macOS)
        macOSUsage(memoryOnly: true)
        #elseif os(Linux) || os(Android)
        Usage.linuxMemory()
        #elseif os(Windows)
        Usage.windowsMemory()
        #else
        Usage()
        #endif
    }

    #if os(macOS)
    static var timebase: (numer: UInt32, denom: UInt32)? {
        let packed = rune_procwatch_mach_timebase()
        guard packed != 0 else { return nil }
        return (UInt32(truncatingIfNeeded: packed >> 32), UInt32(truncatingIfNeeded: packed))
    }

    private static func macOSUsage(memoryOnly: Bool) -> Usage {
        let pid = getpid()
        var usage = Usage(fds: memoryOnly ? nil : ProcessSampler.sampleOpenFDs(pid: pid))
        var ru = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &ru) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        guard ok == 0 else { return usage }
        usage.footprint = ru.ri_phys_footprint
        usage.footprintPeak = ru.ri_lifetime_max_phys_footprint
        usage.resident = ru.ri_resident_size
        if !memoryOnly, let info = timebase {
            usage.cpuTime = Usage.duration(ticks: ru.ri_system_time, ru.ri_user_time,
                                           numerator: info.numer, denominator: info.denom)
        }
        return usage
    }
    #endif

    /// Samples the current process without walking threads or the heap.
    public static func usage() -> Usage {
        #if os(macOS)
        return macOSUsage(memoryOnly: false)
        #elseif os(Linux) || os(Android)
        return Usage.procUsage(memory: Usage.linuxMemory, cpu: Usage.processCPU)
        #elseif os(Windows)
        var usage = memoryUsage()
        var creation = FILETIME(), exit = FILETIME(), kernel = FILETIME(), user = FILETIME()
        if GetProcessTimes(GetCurrentProcess(), &creation, &exit, &kernel, &user) {
            func ticks(_ t: FILETIME) -> UInt64 { UInt64(t.dwHighDateTime) << 32 | UInt64(t.dwLowDateTime) }
            usage.cpuTime = Usage.duration(ticks: ticks(kernel), ticks(user), numerator: 100, denominator: 1)
        }
        return usage
        #else
        return Usage()
        #endif
    }
}

extension Usage {
    /// Android can deny access to procfs even when process CPU accounting is available.
    static func procUsage(memory: () -> Usage, cpu: () -> Duration?) -> Usage {
        var result = memory()
        result.cpuTime = cpu()
        return result
    }

    #if os(Linux) || os(Android)
    static func processCPU() -> Duration? {
        var ru = rusage()
        #if canImport(Glibc)
        let process = RUSAGE_SELF.rawValue
        #else
        let process = RUSAGE_SELF
        #endif
        guard getrusage(process, &ru) == 0 else { return nil }
        return Usage.duration(userSeconds: Int64(ru.ru_utime.tv_sec),
                              userMicros: Int64(ru.ru_utime.tv_usec),
                              systemSeconds: Int64(ru.ru_stime.tv_sec),
                              systemMicros: Int64(ru.ru_stime.tv_usec))
    }

    static func linuxMemory() -> Usage {
        let path: StaticString = "/proc/self/status"
        let fd = open(UnsafeRawPointer(path.utf8Start).assumingMemoryBound(to: CChar.self), O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return Usage() }
        defer { _ = close(fd) }
        return parseLinuxStatus { buffer in
            while true {
                let n = read(fd, buffer.baseAddress!, buffer.count)
                if n >= 0 || errno != EINTR { return n }
            }
        }
    }
    #endif

    /// A short or oversized line cannot contribute half a counter. Status
    /// lines may straddle any number of kernel reads.
    static func parseLinuxStatus(_ read: (UnsafeMutableRawBufferPointer) -> Int) -> Usage {
        // The large dynamic scratch allocation falls back to malloc in
        // debug builds. Use inline bytes for the 4 KiB read and 256-byte
        // line so measuring memory does not perturb the heap sample.
        let lineBlock = InlineFour(repeating: SIMD64<UInt8>.zero)
        var scratch = (InlineFour(repeating: InlineFour(repeating: lineBlock)), lineBlock)
        return withUnsafeMutableBytes(of: &scratch) { bytes in
            let input = UnsafeMutableRawBufferPointer(rebasing: bytes[..<4096])
            let line = UnsafeMutableRawBufferPointer(rebasing: bytes[4096...])
            var length = 0
            var out = Usage()
            while true {
                let n = read(input)
                if n == 0 { return out }
                guard n > 0 && n <= input.count else { return Usage() }
                for i in 0..<n {
                    if input[i] == 10 {
                        if length <= line.count {
                            out.statusLine(UnsafeRawBufferPointer(rebasing: UnsafeRawBufferPointer(line)[..<length]))
                        }
                        length = 0
                    } else if length <= line.count {
                        if length < line.count { line[length] = input[i] }
                        length += 1
                    }
                }
            }
        }
    }

    private mutating func statusLine(_ line: UnsafeRawBufferPointer) {
        if line.starts(with: "VmRSS:".utf8) { resident = Self.kilobytes(line, from: 6) }
        else if line.starts(with: "VmHWM:".utf8) { residentPeak = Self.kilobytes(line, from: 6) }
        else if line.starts(with: "RssAnon:".utf8) { anonymousResident = Self.kilobytes(line, from: 8) }
    }

    private static func kilobytes(_ bytes: UnsafeRawBufferPointer, from start: Int) -> UInt64? {
        func blank(_ c: UInt8) -> Bool { c == 32 || c == 9 || c == 10 || c == 12 || c == 13 }
        var i = start
        while i < bytes.count && blank(bytes[i]) { i += 1 }
        let first = i
        var number: UInt64 = 0
        while i < bytes.count && bytes[i] >= 48 && bytes[i] <= 57 {
            let (scaled, overflow) = number.multipliedReportingOverflow(by: 10)
            let (next, carry) = scaled.addingReportingOverflow(UInt64(bytes[i] - 48))
            guard !overflow && !carry else { return nil }
            number = next
            i += 1
        }
        guard i > first && i < bytes.count && blank(bytes[i]) else { return nil }
        while i < bytes.count && blank(bytes[i]) { i += 1 }
        guard i + 2 <= bytes.count && bytes[i] == 107 && bytes[i + 1] == 66 else { return nil }
        i += 2
        while i < bytes.count && blank(bytes[i]) { i += 1 }
        guard i == bytes.count && number <= UInt64.max / 1024 else { return nil }
        return number * 1024
    }

    /// The Win32 API accepts multiple revisions of PROCESS_MEMORY_COUNTERS.
    /// Only use tail fields confirmed by the returned byte count.
    static func readWindowsMemory(_ call: (UnsafeMutableRawBufferPointer) -> Bool) -> Usage {
        let word = MemoryLayout<UInt>.stride
        let basic = 8 + 8 * word
        let ex = basic + word
        let ex2 = ex + word + 8
        return withUnsafeTemporaryAllocation(byteCount: ex2, alignment: 8) { bytes in
            for index in 0..<2 {
                let n = index == 0 ? ex2 : ex
                let buffer = UnsafeMutableRawBufferPointer(rebasing: bytes[..<n])
                buffer.initializeMemory(as: UInt8.self, repeating: 0)
                buffer.storeBytes(of: UInt32(n), as: UInt32.self)
                guard call(buffer) else { continue }
                let written = min(n, Int(buffer.load(as: UInt32.self)))
                return Usage(resident: UInt64(buffer.load(fromByteOffset: 8 + word, as: UInt.self)),
                             residentPeak: UInt64(buffer.load(fromByteOffset: 8, as: UInt.self)),
                             privateCommit: written >= ex ? UInt64(buffer.load(fromByteOffset: basic, as: UInt.self)) : nil,
                             anonymousResident: written >= ex2 ? UInt64(buffer.load(fromByteOffset: ex, as: UInt.self)) : nil)
            }
            return Usage()
        }
    }

    #if os(Windows)
    static func windowsMemory() -> Usage {
        readWindowsMemory { buffer in
            let counters = buffer.baseAddress!.assumingMemoryBound(to: PROCESS_MEMORY_COUNTERS.self)
            return K32GetProcessMemoryInfo(GetCurrentProcess(), counters, DWORD(buffer.count))
        }
    }
    #endif
}
