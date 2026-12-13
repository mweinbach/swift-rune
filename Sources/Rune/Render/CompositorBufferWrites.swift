#if canImport(Metal)
import Foundation
@preconcurrency import Metal
import RuneStaging

/// Writes issued by a compositor belong to that frame's command buffer.
/// They must not be flushed onto the renderer's independent upload queue.
/// A single frame can record several writes to the same destination with
/// GPU work in between, so even a shared destination uses ordered copies.
final class CompositorBufferWrites {
    private weak var uploader: AtlasUploader?
    private let pool: Staging
    private let encoder: MetalStagingCommandEncoder

    init(command: MTLCommandBuffer, uploader: AtlasUploader?) {
        self.uploader = uploader
        let queue = command.commandQueue
        encoder = MetalStagingCommandEncoder(commandBuffer: command)
        if let cached = uploader?.frameWritePool, cached.queue === queue, !cached.pool.busy {
            pool = cached.pool
        } else {
            pool = Staging(backend: MetalStagingBackend(device: queue.device, queue: queue),
                           direct: { _, _, _ in false })
            // Nested compositors use separate staging memory while the
            // outer frame still has recorded but unsealed chunks.
            if uploader?.frameWritePool?.pool.busy != true {
                uploader?.frameWritePool = (queue, pool)
            }
        }
    }

    func record(_ buffer: MTLBuffer, offset: Int, data: UnsafeRawBufferPointer) {
        pool.writeBuffer(MetalStagingBufferHandle(buffer), offset: offset, data: data)
        pool.record(into: encoder)
    }

    func finish() {
        pool.flush(into: encoder)
        uploader?.syncStagingCpuGauge()
    }
}

extension AtlasUploader {
    public var frameWriteStats: StagingStats { frameWritePool?.pool.stats ?? StagingStats() }
    public var hasOversizedUploadsInFlight: Bool { frameWritePool?.pool.hasOversizedInFlight == true }

    func recordFrameWriteResidency(in usage: inout GpuResourceUsage) {
        guard let data = frameWritePool?.pool.residency(), data.allocatedBytes != 0 else { return }
        usage[.stagingBuffers].add(bytes: data.allocatedBytes, count: data.allocations)
        var owner = OwnerResidency()
        owner.addClassified(allocated: data.allocatedBytes, used: data.usedBytes, pinned: data.pinnedBytes,
                            evictable: data.evictableBytes, inFlight: data.inFlightBytes,
                            allocations: data.allocations)
        usage.stagingResidency = owner
    }
}
#endif
