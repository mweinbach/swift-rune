#if canImport(CRuneProcwatch)
import CRuneProcwatch
#endif

/// Native process and thread clocks used by Rune's developer warnings.
package enum ProcessTimingProbes {
    package static func majorPageFaults() -> UInt64? {
        #if canImport(CRuneProcwatch) && !os(WASI)
        var count: UInt64 = 0
        return rune_perf_thread_major_faults(&count) ? count : nil
        #else
        return nil
        #endif
    }

    #if os(macOS) && canImport(CRuneProcwatch)
    package static func macOSImageStart() -> (realtime: UInt64?, monotonic: UInt64?) {
        var real: UInt64 = .max, mono: UInt64 = .max
        rune_perf_macos_image_start(&real, &mono)
        return (real == .max ? nil : real, mono == .max ? nil : mono)
    }

    package static func macOSProcessStart() -> (seconds: UInt64, microseconds: UInt64)? {
        var sec: UInt64 = 0, us: UInt64 = 0
        return rune_perf_macos_process_start(&sec, &us) ? (sec, us) : nil
    }
    #endif

    package static func imageStartBoottime() -> UInt64? {
        #if canImport(CRuneProcwatch) && os(Linux)
        var stamp: UInt64 = 0
        return rune_perf_image_start_boottime(&stamp) ? stamp : nil
        #else
        return nil
        #endif
    }
}
