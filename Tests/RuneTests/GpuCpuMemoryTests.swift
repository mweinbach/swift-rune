import Foundation
import Testing
@testable import Rune

@Suite("CPU-side device and pipeline heap attribution")
struct GpuCpuMemoryTests {
    private final class Device {}

    @Test func leaseIsHeapOnlyAndReleasedLeasesStayEmpty() {
        #expect(WGPU_CPU_GAUGE.name == "rune.gpu.wgpu_cpu")
        #expect(WGPU_CPU_GAUGE.kind == .heap)
        let lease = wgpuCpuLease()
        #expect(lease.bytes == 0)
        lease.set(8192)
        #expect(WGPU_CPU_GAUGE.bytes >= 8192)
        lease.set(3072)
        #expect(lease.bytes == 3072)
        lease.release()
        lease.release()
        lease.set(64)
        #expect(lease.bytes == 0)
    }

    @Test func deviceIsCountedOnceAndAnEvictionRetiresOnlyItsGeneration() {
        let device = Device()
        defer { withExtendedLifetime(device) {} }
        let id = ObjectIdentifier(device)
        let cache = DevicePipelineRegistry()
        #expect(cache.wgpuCpuLeasedBytes(for: id) == 0)
        var first: DevicePipelineGuard? = cache.register(id)
        let sibling = cache.register(id)
        #expect(first?.isEvicted == false)
        #expect(cache.wgpuCpuLeasedBytes(for: id) == WGPU_CPU_DEVICE_BYTES)
        first = nil
        #expect(cache.wgpuCpuLeasedBytes(for: id) == WGPU_CPU_DEVICE_BYTES)
        func group(_ variant: Int) -> Int {
            cache.resolve(device: id, family: "blur", module: 1, variant: variant, pipelineCount: 5) { variant }
        }
        _ = DevicePipelineRegistry.withoutCache { group(0) }
        #expect(cache.wgpuCpuLeasedBytes(for: id) == WGPU_CPU_DEVICE_BYTES)
        for variant in 0..<16 { _ = group(variant) }
        let full = cache.wgpuCpuLeasedBytes(for: id)
        #expect(full > WGPU_CPU_DEVICE_BYTES + 16 * 5 * WGPU_CPU_PIPELINE_BYTES)
        for variant in 0..<80 { _ = group(variant) }
        #expect(cache.count(for: id) == 16)
        #expect(cache.wgpuCpuLeasedBytes(for: id) == full)
        cache.invalidate(device: id)
        #expect(cache.wgpuCpuLeasedBytes(for: id) == WGPU_CPU_DEVICE_BYTES)
        _ = cache.resolve(device: id, family: "blur", module: 1, variant: 0) {
            sibling.evict()
            return 3
        }
        #expect(cache.wgpuCpuLeasedBytes(for: id) == 0)
        do {
            let replacement = cache.register(id)
            sibling.evict()
            #expect(cache.wgpuCpuLeasedBytes(for: id) == WGPU_CPU_DEVICE_BYTES)
            withExtendedLifetime(replacement) {}
        }
        #expect(cache.wgpuCpuLeasedBytes(for: id) == 0)
    }

    @Test func rejectedModuleIsRechargedOnlyWhenTheReplacementPublishes() throws {
        enum Rejection: Error { case unavailable }
        let modules = GpuShaderModuleCache<Int, Int>()
        #expect(modules.wgpuCpuLeasedBytes == 0)
        let value = try modules.makeState(for: 1, load: { precompiled in
            (precompiled ? 3 : 5, precompiled)
        }, onReject: { _ in
            #expect(modules.wgpuCpuLeasedBytes < WGPU_CPU_SHADER_MODULE_BYTES)
        }, build: { value, precompiled in
            if precompiled { throw Rejection.unavailable }
            return value
        })
        #expect(value == 5)
        let charged = modules.wgpuCpuLeasedBytes
        #expect(charged >= WGPU_CPU_SHADER_MODULE_BYTES && charged < 2 * WGPU_CPU_SHADER_MODULE_BYTES)
        _ = try modules.resolve(for: 1) { _ in throw Rejection.unavailable }
        #expect(modules.wgpuCpuLeasedBytes == charged)
        modules.drop(where: { _ in true }, forgetRefusals: true)
        #expect(modules.wgpuCpuLeasedBytes < WGPU_CPU_SHADER_MODULE_BYTES)
    }

    #if canImport(Dispatch) && !os(WASI)
    @Test func pendingFailedAndLinkedElementsOwnDistinctStorage() {
        let shared = ElementShaderDeviceCache<Int>(retainsBase: true)
        let base = 2 * WGPU_CPU_LAYOUT_BYTES + WGPU_CPU_SAMPLER_BYTES
        #expect(shared.wgpuCpuLeasedBytes == base)
        let waiter = Waker()
        shared.syncWatchers(format: 1, hashes: [8, 9], wake: waiter)
        let watching = shared.wgpuCpuLeasedBytes
        #expect(watching > base)
        shared.detach(waiter)
        #expect(shared.wgpuCpuLeasedBytes < watching)
        let key = ElementShaderPipelineKey(contentHash: 8, format: 1)
        shared.putFailed(key)
        #expect(shared.wgpuCpuLeasedBytes < base + WGPU_CPU_PIPELINE_BYTES)
        shared.put(key, 11)
        let linked = shared.wgpuCpuLeasedBytes
        #expect(linked >= base + WGPU_CPU_PIPELINE_BYTES)
        shared.put(key, 12)
        #expect(shared.wgpuCpuLeasedBytes == linked)
        #expect(shared.get(key) == 12)
    }
    #endif
}
