import Foundation
#if canImport(CRuneProcwatch)
import CRuneProcwatch
#endif

/// A sampler dump uses the line format accepted by procwatch symbolizers.
extension AllocSiteSampler {
    struct Module {
        var base: UInt
        var size: UInt32
        var path: String
    }

    static let process = AllocSiteSampler()

    func report(heap: ProcessHeapStats?, tracker: AllocTracker, modules: [Module],
                nativeHeaps: () -> String) -> String {
        var out = "interval \(Self.interval)\ndropped \(droppedCount)\n"
        out += "heap \(heap?.liveBytes ?? 0) \(heap?.peakBytes ?? 0)\n"
        for module in modules {
            out += "module \(String(module.base, radix: 16)) \(String(module.size, radix: 16)) \(module.path)\n"
        }
        guard isReady else { return out }
        for var site in collectLiveSites() {
            out += "site \(site.liveBytes) \(site.liveBlocks) \(site.sampledBytes)"
            let depth = min(Int(site.depth), Self.framesCount)
            withUnsafeBytes(of: &site.frames) { bytes in
                for pc in bytes.bindMemory(to: UInt.self).prefix(depth) {
                    out += " \(String(pc, radix: 16))"
                }
            }
            out += "\n"
        }
        out += "section nt-heaps\n"
        out += nativeHeaps()
        tracker.formatContributedSections(into: &out)
        return out
    }
}

#if canImport(CRuneProcwatch)
/// Native heap callbacks return after HeapUnlock. Swift is free to allocate
/// while it formats the captured entries for the report.
final class NativeHeapReport {
    var text = ""

    static let visit: RuneHeapVisitor = { context, handle, stats, regions, big in
        guard let context, let stats else { return }
        let report = Unmanaged<NativeHeapReport>.fromOpaque(context).takeUnretainedValue()
        let info = stats.pointee
        report.text += "ntheap \(String(handle, radix: 16)) busy \(info.busy) blocks \(info.blocks)\n"
        for region in UnsafeBufferPointer(start: regions, count: info.regions) {
            report.text += "region \(String(region.address, radix: 16)) \(region.committed) \(region.uncommitted)\n"
        }
        for block in UnsafeBufferPointer(start: big, count: info.big) {
            report.text += "big \(String(block.address, radix: 16)) \(block.size)\n"
        }
    }

    #if os(Windows)
    static func collect() -> String {
        let report = NativeHeapReport()
        rune_process_heaps(visit, Unmanaged.passUnretained(report).toOpaque())
        return report.text
    }
    #endif
}
#endif

#if os(Windows) && canImport(CRuneProcwatch)
private struct WindowsSiteHost: AllocSiteHost {
    static let sampling = ProcessInfo.processInfo.environment["PROCWATCH_ALLOC_SITES"]?.isEmpty == false

    func capture(into frames: inout [UInt]) -> Int {
        frames.withUnsafeMutableBufferPointer { rune_allocation_stack($0.baseAddress, $0.count) }
    }

    func zeroed(size: Int) -> UnsafeMutableRawPointer? {
        rune_allocation_zeroed(size)
    }

    func release(region: UnsafeMutableRawPointer, size: Int) {
        rune_allocation_release(region)
    }

    private final class Modules {
        var entries: [AllocSiteSampler.Module] = []

        static func collect() -> [AllocSiteSampler.Module] {
            let modules = Modules()
            rune_process_modules({ context, base, size, name, length in
                guard let context else { return }
                let list = Unmanaged<Modules>.fromOpaque(context).takeUnretainedValue()
                let path = String(decoding: UnsafeBufferPointer(start: name, count: length), as: UTF16.self)
                list.entries.append(.init(base: base, size: size, path: path))
            }, Unmanaged.passUnretained(modules).toOpaque())
            return modules.entries
        }
    }

    func startDumper() {
        rune_allocation_listen { pid, index in
            AllocSiteSampler.unsampled {
                guard let directory = ProcessInfo.processInfo.environment["PROCWATCH_ALLOC_SITES"],
                      !directory.isEmpty else { return }
                let path = URL(fileURLWithPath: directory, isDirectory: true)
                    .appendingPathComponent("alloc-sites-\(pid)-\(index).txt")
                let report = AllocSiteSampler.process.report(
                    heap: ProcessCountingAllocator.shared.heap(), tracker: .shared,
                    modules: Modules.collect(), nativeHeaps: NativeHeapReport.collect
                )
                try? Data(report.utf8).write(to: path)
            }
        }
    }
}
#endif

extension ProcessCountingAllocator {
    /// Call on the main thread before starting workers in a process built
    /// with `--sanitize address`. Only allocation traffic is observed. Live
    /// heap totals still require the application's allocation and free hooks.
    @discardableResult
    public static func installSanitizerTraffic() -> Bool {
        #if canImport(CRuneProcwatch)
        return rune_allocation_install_traffic()
        #else
        return false
        #endif
    }

    func sanitizerTraffic() -> ThreadTraffic? {
        #if canImport(CRuneProcwatch)
        var requests: UInt64 = 0, bytes: UInt64 = 0
        if self === Self.shared, rune_allocation_thread_traffic(&requests, &bytes) {
            return ThreadTraffic(requests: requests, bytes: bytes)
        }
        #endif
        return nil
    }

    /// Pointer-aware hooks for applications using their own allocator. The
    /// shared counter also participates in Windows allocation site dumps.
    public func recordAlloc(pointer: UnsafeRawPointer, size: Int) {
        recordAlloc(size: size)
        sample(pointer, size: size)
    }

    public func recordDealloc(pointer: UnsafeRawPointer, size: Int) {
        forget(pointer)
        recordDealloc(size: size)
    }

    public func recordRealloc(old: UInt, oldSize: Int, new: UnsafeRawPointer, newSize: Int) {
        guard oldSize >= 0, newSize >= 0 else { return }
        if let old = UnsafeRawPointer(bitPattern: old) { forget(old) }
        recordRealloc(oldSize: oldSize, newSize: newSize)
        sample(new, size: newSize)
    }

    private func sample(_ pointer: UnsafeRawPointer, size: Int) {
        #if os(Windows) && canImport(CRuneProcwatch)
        guard self === Self.shared, WindowsSiteHost.sampling else { return }
        try? AllocSiteSampler.process.allocated(host: WindowsSiteHost(),
                                               pointer: UInt(bitPattern: pointer), size: size)
        #endif
    }

    private func forget(_ pointer: UnsafeRawPointer) {
        #if os(Windows) && canImport(CRuneProcwatch)
        guard self === Self.shared, WindowsSiteHost.sampling else { return }
        AllocSiteSampler.process.freed(pointer: UInt(bitPattern: pointer))
        #endif
    }
}
