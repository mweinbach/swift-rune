#if canImport(Metal) && (os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
import Foundation
@preconcurrency import Metal

public extension MetalCounterCapabilities {
    init(device: MTLDevice) {
        self.init(counterSets: device.counterSets?.map(\.name) ?? [],
                  stage: device.supportsCounterSampling(.atStageBoundary),
                  blit: device.supportsCounterSampling(.atBlitBoundary),
                  draw: device.supportsCounterSampling(.atDrawBoundary),
                  dispatch: device.supportsCounterSampling(.atDispatchBoundary))
    }
}

/// Storage for one Metal timestamp or occlusion set. Attach it to the pass
/// descriptor before creating the encoder. Resolve after ending that pass.
public final class MetalQuerySet {
    public let device: MTLDevice
    public let kind: GpuQueryKind
    public let count: UInt32
    public let capabilities: MetalCounterCapabilities
    public let timestampPeriod: Float
    private let visibility: MTLBuffer?
    private let timestamps: MTLCounterSampleBuffer?
    private var timestampScratch: MTLBuffer?

    public init(device: MTLDevice, kind: GpuQueryKind, count: UInt32, label: String = "Rune queries") throws {
        self.device = device
        self.kind = kind
        self.count = count
        let bytes = try GpuQueryCheck.validateCount(count, label: label)
        capabilities = MetalCounterCapabilities(device: device)
        timestampPeriod = GpuQueryCheck.timestampPeriod(forDevice: device.name)
        switch kind {
        case .occlusion:
            guard let raw = device.makeBuffer(length: Int(bytes), options: .storageModeShared) else {
                throw GpuCapturedError.outOfMemory("\(label): Metal could not allocate \(bytes)-byte occlusion query buffer")
            }
            raw.label = label
            visibility = raw
            timestamps = nil
        case .timestamp:
            guard let set = device.counterSets?.first(where: { $0.name == MetalTimestampSupport.timestampCounterSetName }) else {
                throw GpuValidationError("\(label): Metal device has no timestamp counter set")
            }
            let descriptor = MTLCounterSampleBufferDescriptor()
            descriptor.label = label
            descriptor.storageMode = .shared
            descriptor.counterSet = set
            descriptor.sampleCount = Int(count)
            timestamps = try device.makeCounterSampleBuffer(descriptor: descriptor)
            visibility = nil
        }
    }

    public func attachOcclusion(to descriptor: MTLRenderPassDescriptor) throws -> GpuOcclusionTracker {
        guard let visibility else { throw GpuValidationError("Occlusion visibility requires an Occlusion query set") }
        descriptor.visibilityResultBuffer = visibility
        return try GpuOcclusionTracker(queryCount: count)
    }

    private func samples(beginning: UInt32?, end: UInt32?, call: String) throws -> MTLCounterSampleBuffer? {
        guard try GpuQueryCheck.validateTimestampWrites(actual: kind, count: count, beginning: beginning,
                                                        end: end, call: call) else { return nil }
        guard capabilities.timestampStage, let timestamps else {
            throw GpuValidationError("\(call): pass timestamp writes are unavailable")
        }
        return timestamps
    }

    public func attachTimestamps(to descriptor: MTLRenderPassDescriptor, beginning: UInt32?, end: UInt32?) throws {
        guard let buffer = try samples(beginning: beginning, end: end, call: "begin_render_pass") else { return }
        let attachment = descriptor.sampleBufferAttachments[0]!
        attachment.sampleBuffer = buffer
        attachment.startOfVertexSampleIndex = beginning.map(Int.init) ?? MTLCounterDontSample
        attachment.endOfVertexSampleIndex = MTLCounterDontSample
        attachment.startOfFragmentSampleIndex = MTLCounterDontSample
        attachment.endOfFragmentSampleIndex = end.map(Int.init) ?? MTLCounterDontSample
    }

    public func attachTimestamps(to descriptor: MTLComputePassDescriptor, beginning: UInt32?, end: UInt32?) throws {
        guard let buffer = try samples(beginning: beginning, end: end, call: "begin_compute_pass") else { return }
        let attachment = descriptor.sampleBufferAttachments[0]!
        attachment.sampleBuffer = buffer
        attachment.startOfEncoderSampleIndex = beginning.map(Int.init) ?? MTLCounterDontSample
        attachment.endOfEncoderSampleIndex = end.map(Int.init) ?? MTLCounterDontSample
    }

    private func timestamp(_ index: UInt32, enabled: Bool, call: String) throws -> MTLCounterSampleBuffer {
        _ = try GpuQueryCheck.validateIndex(actual: kind, expected: .timestamp, count: count, index: index, call: call)
        guard enabled, let timestamps else { throw GpuValidationError("\(call): timestamp sampling is unavailable") }
        return timestamps
    }

    public func writeTimestamp(_ index: UInt32, on encoder: MTLRenderCommandEncoder) throws {
        guard encoder.device === device else { throw GpuValidationError("Timestamp encoder belongs to a different device") }
        let buffer = try timestamp(index, enabled: capabilities.drawBoundary, call: "RenderPass::write_timestamp")
        encoder.sampleCounters(sampleBuffer: buffer, sampleIndex: Int(index), barrier: true)
    }

    public func writeTimestamp(_ index: UInt32, on encoder: MTLComputeCommandEncoder) throws {
        guard encoder.device === device else { throw GpuValidationError("Timestamp encoder belongs to a different device") }
        let buffer = try timestamp(index, enabled: capabilities.dispatchBoundary, call: "ComputePass::write_timestamp")
        encoder.sampleCounters(sampleBuffer: buffer, sampleIndex: Int(index), barrier: true)
    }

    public func writeTimestamp(_ index: UInt32, on encoder: MTLBlitCommandEncoder) throws {
        guard encoder.device === device else { throw GpuValidationError("Timestamp encoder belongs to a different device") }
        let buffer = try timestamp(index, enabled: capabilities.blitBoundary, call: "CommandEncoder::write_timestamp")
        encoder.sampleCounters(sampleBuffer: buffer, sampleIndex: Int(index), barrier: true)
    }

    /// Apple GPUs that expose stage boundaries alone still support a timestamp
    /// between passes. A nonempty four-byte blit gives the end sample a stage.
    public func writeTimestamp(_ index: UInt32, into command: MTLCommandBuffer) throws {
        guard command.device === device else { throw GpuValidationError("Timestamp command belongs to a different device") }
        let buffer = try timestamp(index, enabled: capabilities.timestampStage, call: "CommandEncoder::write_timestamp")
        if capabilities.blitBoundary {
            guard let encoder = command.makeRuneBlitCommandEncoder() else {
                throw GpuCapturedError.internal("Metal could not start a timestamp blit")
            }
            encoder.sampleCounters(sampleBuffer: buffer, sampleIndex: Int(index), barrier: true)
            encoder.endEncoding()
            return
        }
        guard let scratch = timestampScratch ?? command.device.makeBuffer(length: 4, options: .storageModePrivate) else {
            throw GpuCapturedError.outOfMemory("Metal could not allocate timestamp scratch storage")
        }
        timestampScratch = scratch
        let descriptor = MTLBlitPassDescriptor()
        let attachment = descriptor.sampleBufferAttachments[0]!
        attachment.sampleBuffer = buffer
        attachment.startOfEncoderSampleIndex = MTLCounterDontSample
        attachment.endOfEncoderSampleIndex = Int(index)
        guard let encoder = command.makeRuneBlitCommandEncoder(descriptor: descriptor) else {
            throw GpuCapturedError.internal("Metal could not start a timestamp blit")
        }
        encoder.fill(buffer: scratch, range: 0..<4, value: 1)
        encoder.endEncoding()
    }

    public func resolve(first: UInt32, count length: UInt32, to destination: MTLBuffer,
                        offset: UInt64, usage: GpuBufferUsage, on encoder: MTLBlitCommandEncoder) throws {
        guard encoder.device === device, destination.device === device else {
            throw GpuValidationError("Query resolution resources belong to a different device")
        }
        try MetalWriteCheck.checkResolveQuerySet(queries: count, first: first, count: length,
            destination: .init(size: UInt64(destination.length), usage: usage), offset: offset).get()
        guard length > 0 else { return }
        if let visibility, let span = GpuQueryCheck.occlusionCopySpan(first: first, count: length) {
            encoder.copy(from: visibility, sourceOffset: span.offset, to: destination,
                         destinationOffset: Int(offset), size: span.size)
        } else if let timestamps {
            encoder.resolveCounters(timestamps, range: Int(first)..<Int(first + length),
                                    destinationBuffer: destination, destinationOffset: Int(offset))
        }
    }
}

public extension GpuOcclusionTracker {
    mutating func begin(_ index: UInt32, on encoder: MTLRenderCommandEncoder) throws {
        encoder.setVisibilityResultMode(.boolean, offset: try begin(index))
    }

    mutating func end(on encoder: MTLRenderCommandEncoder) throws {
        encoder.setVisibilityResultMode(.disabled, offset: try end())
    }

    @discardableResult
    mutating func finish(on encoder: MTLRenderCommandEncoder) -> UInt32? {
        guard let pending = finish() else { return nil }
        encoder.setVisibilityResultMode(.disabled, offset: pending.offset)
        return pending.index
    }
}
#endif
