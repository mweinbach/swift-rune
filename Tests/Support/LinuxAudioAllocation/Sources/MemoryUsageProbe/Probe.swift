// Verify the current-process memory-only path without replacing the
// allocator used by applications or by the regular test suite.
import CAllocationCounter
import RunePerf
#if os(Linux) && canImport(Glibc)
import Glibc
#endif

@main
struct MemoryUsageProbe {
    static func main() {
        #if os(Linux) && canImport(Glibc)
        guard rune_probe_allocation_counter_available() != 0 else {
            print("Skipped memory usage checks on non-glibc Linux")
            return
        }
        // Warm Swift runtime metadata outside the measured region.
        guard let product = Procwatch.osVersion() else {
            preconditionFailure("Expected an OS identity on Linux")
        }
        var sameIdentity = true
        rune_probe_count_allocations()
        for _ in 0..<256 {
            sameIdentity = sameIdentity && product === Procwatch.osVersion() && product === osVersion()
        }
        let versionCounts = rune_probe_stop_counting()
        precondition(sameIdentity, "OS version was not cached")
        precondition(versionCounts.caller == 0, "Cached OS queries made \(versionCounts.caller) allocations")
        print("256 cached OS version lookups completed without caller allocations.")

        let first = Procwatch.memoryUsage()
        precondition((first.resident ?? 0) > 0)
        var valid = true
        rune_probe_count_allocations()
        for _ in 0..<256 {
            let sample = Procwatch.memoryUsage()
            valid = valid && sample.fds == nil && sample.cpuTime == nil
                && sample.anonymousResident != nil && (sample.resident ?? 0) > 0
        }
        let counters = rune_probe_stop_counting()
        precondition(valid, "Memory-only sampling missed process counters")
        precondition(counters.caller == 0, "Process memory sampling made \(counters.caller) allocations")
        print("256 memory-only samples completed without caller allocations.")
        #else
        print("Memory usage allocation checks require glibc on Linux.")
        #endif
    }
}
