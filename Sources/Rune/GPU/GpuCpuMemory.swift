import RunePerf

/// Conservative CPU heap estimates for retained graphics objects. The gauge
/// name and units match Rune's wgpu backend. Metal and GL use their native
/// object counts. GPU allocations and opaque driver mappings stay separate.
public let WGPU_CPU_GAUGE = MemoryGauge.heap("rune.gpu.wgpu_cpu")
public let WGPU_CPU_DEVICE_BYTES = 128 * 1024
public let WGPU_CPU_PIPELINE_BYTES = 16 * 1024
public let WGPU_CPU_SHADER_MODULE_BYTES = 32 * 1024
public let WGPU_CPU_LAYOUT_BYTES = 1024
public let WGPU_CPU_SAMPLER_BYTES = 512
public let WGPU_CPU_PIPELINE_CACHE_BYTES = 4 * 1024
public let WGPU_CPU_PIPELINE_CACHE_COORD_BYTES = 256

public func wgpuCpuLease() -> MemoryLease { .empty(gauge: WGPU_CPU_GAUGE) }

/// Each owner updates its contribution under its existing cache lock.
struct GpuCpuMemory: Sendable {
    private let lease = wgpuCpuLease()
    var bytes: Int { Int(clamping: lease.bytes) }

    func sync(backing: Int = 0, device: Bool = false, pipelines: Int = 0, shaderModules: Int = 0,
              layouts: Int = 0, samplers: Int = 0, archiveOpen: Bool = false, coordinator: Bool = false) {
        // Widen before multiplying so a large archive plus the retained
        // object estimates fit even on 32-bit clients.
        var total = Int64(backing)
        if device { total += Int64(WGPU_CPU_DEVICE_BYTES) }
        total += Int64(pipelines) * Int64(WGPU_CPU_PIPELINE_BYTES)
        total += Int64(shaderModules) * Int64(WGPU_CPU_SHADER_MODULE_BYTES)
        total += Int64(layouts) * Int64(WGPU_CPU_LAYOUT_BYTES)
        total += Int64(samplers) * Int64(WGPU_CPU_SAMPLER_BYTES)
        if archiveOpen { total += Int64(WGPU_CPU_PIPELINE_CACHE_BYTES) }
        if coordinator { total += Int64(WGPU_CPU_PIPELINE_CACHE_COORD_BYTES) }
        lease.set(total)
    }
}
