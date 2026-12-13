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

    package static func imageStartBoottime() -> UInt64? {
        #if canImport(CRuneProcwatch) && os(Linux)
        var stamp: UInt64 = 0
        return rune_perf_image_start_boottime(&stamp) ? stamp : nil
        #else
        return nil
        #endif
    }
}
