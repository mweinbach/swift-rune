#if os(macOS) && arch(arm64) && canImport(CRuneProcwatch)
import CRuneProcwatch

/// A retained reference to the thread that created this value. The C
/// implementation never suspends its caller or accepts external thread IDs.
package final class LocalInteractionThread: @unchecked Sendable {
    private let target: OpaquePointer

    package init?() {
        guard let target = rune_perf_interaction_thread_current() else { return nil }
        self.target = target
    }
    deinit { rune_perf_interaction_thread_destroy(target) }

    package static var generation: UInt64 { rune_perf_images_generation() }

    package func sample(maxFrames: Int) -> (pcs: [UInt], waiting: Bool, cpuUs: UInt64, generation: UInt64)? {
        var waiting = false
        var cpuUs: UInt64 = 0
        var generation: UInt64 = 0
        let pcs = [UInt](unsafeUninitializedCapacity: maxFrames) { buffer, used in
            used = rune_perf_interaction_sample(target, buffer.baseAddress, buffer.count, &waiting, &cpuUs, &generation)
        }
        return pcs.isEmpty ? nil : (pcs, waiting, cpuUs, generation)
    }
}
#endif
