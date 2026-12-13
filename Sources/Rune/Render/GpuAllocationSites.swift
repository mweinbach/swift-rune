import Foundation
import RunePerf

/// One contributor per process. Window teardown removes its value without
/// keeping the renderer, its owner or any native resources alive for a dump.
final class GpuAllocationSites: @unchecked Sendable {
    static let enabled: GpuAllocationSites? = {
        #if os(WASI)
        return nil
        #elseif RUNE_ALLOC_SITES
        return GpuAllocationSites(tracker: .shared)
        #else
        let environment = ProcessInfo.processInfo.environment
        guard environment["PROCWATCH_ALLOC_SITES"]?.isEmpty == false ||
              environment["RUNE_ALLOC_SITES"] == "1" else { return nil }
        return GpuAllocationSites(tracker: .shared)
        #endif
    }()

    private let lock = NSLock()
    private var windows: [ObjectIdentifier: GpuResourceUsage] = [:]

    init(tracker: AllocTracker) {
        tracker.contribute("gpu") { [weak self] in self?.report() ?? "" }
    }

    func publish(_ usage: GpuResourceUsage?, owner: GpuRuntimeRequests) {
        lock.lock()
        windows[ObjectIdentifier(owner)] = usage
        lock.unlock()
    }

    /// Native APIs do not expose wgpu's suballocator. Report only the resources
    /// held by the renderers, grouping their labels in stable order.
    func report() -> String {
        lock.lock()
        let snapshot = windows
        lock.unlock()
        guard !snapshot.isEmpty else { return "" }

        var combined = GpuResourceUsage()
        for usage in snapshot.values {
            for kind in GpuResourceKind.allCases {
                let allocation = usage[kind]
                combined[kind].add(bytes: allocation.bytes, count: allocation.count)
            }
        }

        let textures = combined.textureTotals, buffers = combined.bufferTotals
        var report = "textures \(textures.count) \(textures.bytes)\nbuffers \(buffers.count) \(buffers.bytes)\n"
        report += "allocations \(combined.total.count)\n"
        for kind in GpuResourceKind.allCases where !combined[kind].isEmpty {
            report += "alloc \(combined.bytes(kind)) \(kind.rawValue)\n"
        }
        return report
    }
}
