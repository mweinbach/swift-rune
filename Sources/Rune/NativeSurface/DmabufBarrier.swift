import Foundation

/// Queue-family ownership transfer and cache barrier planning for imported Linux dmabufs
/// (`crates/rune-media/src/native_surface/dmabuf_barrier.rs`, `#2825`).
///
/// Pure data and selection logic kept platform-independent so barrier parameters, fallback
/// behaviour when `VK_EXT_queue_family_foreign` is unavailable, and per-batch image
/// deduplication are verified on every host OS.
public enum DmabufBarrier {
    /// Matches `VK_QUEUE_FAMILY_EXTERNAL` (`~1u32` = `0xFFFF_FFFE`).
    public static let vkQueueFamilyExternal: UInt32 = ~UInt32(1)
    /// Matches `VK_QUEUE_FAMILY_FOREIGN_EXT` (`~2u32` = `0xFFFF_FFFD`).
    public static let vkQueueFamilyForeignExt: UInt32 = ~UInt32(2)

    /// Which external queue family owns an imported dmabuf while the external producer writes it.
    public enum ExternalQueueFamily: Sendable, Equatable, Hashable {
        /// `VK_EXT_queue_family_foreign` is enabled on the Vulkan device (`VK_QUEUE_FAMILY_FOREIGN_EXT`).
        case foreign
        /// Fallback when `VK_EXT_queue_family_foreign` is not enabled (`VK_QUEUE_FAMILY_EXTERNAL` +
        /// global memory barrier to force GPU cache invalidation and flushes).
        case externalFallback

        public static func fromExtensionSupport(_ hasQueueFamilyForeign: Bool) -> ExternalQueueFamily {
            hasQueueFamilyForeign ? .foreign : .externalFallback
        }

        public var raw: UInt32 {
            switch self {
            case .foreign: return DmabufBarrier.vkQueueFamilyForeignExt
            case .externalFallback: return DmabufBarrier.vkQueueFamilyExternal
            }
        }
    }

    /// Direction of an external dmabuf ownership transfer around Rune's GPU copy.
    public enum TransferPhase: Sendable, Equatable, Hashable {
        /// Before copy: acquire from external producer and transition `GENERAL -> TRANSFER_SRC_OPTIMAL`.
        case acquire
        /// After copy: release back to external producer and transition `TRANSFER_SRC_OPTIMAL -> GENERAL`.
        case release
    }

    /// Vulkan ownership transitions differ between raw copies, a YCbCr
    /// conversion pass and a texture directly sampled by application shaders.
    public enum ReadTarget: Sendable, Equatable, Hashable {
        case transferSrc, shaderRead, directSample
    }

    public enum ImageLayout: Sendable, Equatable, Hashable {
        case general
        case transferSrcOptimal
        case shaderReadOnlyOptimal
    }

    public enum PipelineStage: Sendable, Equatable, Hashable {
        case topOfPipe
        case transfer
        case fragmentShader
        case bottomOfPipe
        case allCommands
    }

    public enum AccessMask: Sendable, Equatable, Hashable {
        case none
        case transferRead
        case shaderRead
        case memoryWrite
        case memoryReadWrite
    }

    /// Global `VkMemoryBarrier` emitted alongside image barriers in the `externalFallback` path.
    public struct MemoryBarrierSpec: Sendable, Equatable, Hashable {
        public var srcAccess: AccessMask
        public var dstAccess: AccessMask

        public init(srcAccess: AccessMask, dstAccess: AccessMask) {
            self.srcAccess = srcAccess
            self.dstAccess = dstAccess
        }
    }

    /// Complete specification for a single `vkCmdPipelineBarrier` call acquiring or releasing a
    /// batch of imported dmabuf images.
    public struct BarrierSpec: Sendable, Equatable, Hashable {
        public var srcStage: PipelineStage
        public var dstStage: PipelineStage
        public var srcAccess: AccessMask
        public var dstAccess: AccessMask
        public var oldLayout: ImageLayout
        public var newLayout: ImageLayout
        public var srcQueueFamily: UInt32
        public var dstQueueFamily: UInt32
        public var memoryBarrier: MemoryBarrierSpec?

        public static func plan(
            phase: TransferPhase,
            external: ExternalQueueFamily,
            queueFamilyIndex: UInt32
        ) -> BarrierSpec {
            planFor(phase: phase, target: .transferSrc, external: external, queueFamilyIndex: queueFamilyIndex)
        }

        public static func planFor(
            phase: TransferPhase,
            target: ReadTarget,
            external: ExternalQueueFamily,
            queueFamilyIndex: UInt32
        ) -> BarrierSpec {
            let layout: ImageLayout = target == .transferSrc ? .transferSrcOptimal : .shaderReadOnlyOptimal
            let access: AccessMask = target == .transferSrc ? .transferRead : .shaderRead
            let stage: PipelineStage = switch target {
            case .transferSrc: .transfer
            case .shaderRead: .fragmentShader
            case .directSample: .allCommands
            }
            let foreign = external == .foreign
            switch phase {
            case .acquire:
                return BarrierSpec(
                    srcStage: foreign ? .topOfPipe : .allCommands, dstStage: stage,
                    srcAccess: .none, dstAccess: access,
                    oldLayout: .general, newLayout: layout,
                    srcQueueFamily: external.raw, dstQueueFamily: queueFamilyIndex,
                    memoryBarrier: foreign ? nil : MemoryBarrierSpec(srcAccess: .memoryWrite, dstAccess: access)
                )
            case .release:
                return BarrierSpec(
                    srcStage: stage, dstStage: foreign ? .bottomOfPipe : .allCommands,
                    srcAccess: access, dstAccess: .none,
                    oldLayout: layout, newLayout: .general,
                    srcQueueFamily: queueFamilyIndex, dstQueueFamily: external.raw,
                    memoryBarrier: foreign ? nil : MemoryBarrierSpec(srcAccess: access, dstAccess: .memoryReadWrite)
                )
            }
        }
    }

    /// Deduplicates image handles in a batch into `out` while preserving first-seen order so the same
    /// `VkImage` is never transitioned twice in one acquire or release `vkCmdPipelineBarrier`
    /// (`dmabuf_barrier.rs::dedup_handles_into`, `f73a2eaa6`).
    public static func dedupHandlesInto<T: Equatable>(_ handles: [T], into out: inout [T]) {
        out.removeAll(keepingCapacity: true)
        out.reserveCapacity(handles.count)
        for handle in handles {
            if !out.contains(handle) {
                out.append(handle)
            }
        }
    }

    /// Deduplicates image handles in a batch while preserving first-seen order so the same `VkImage`
    /// is never transitioned twice in one acquire or release `vkCmdPipelineBarrier`.
    public static func dedupHandles<T: Equatable>(_ handles: [T]) -> [T] {
        var unique: [T] = []
        dedupHandlesInto(handles, into: &unique)
        return unique
    }
}
