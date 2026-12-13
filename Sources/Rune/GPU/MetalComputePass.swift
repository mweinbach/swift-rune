/// Compute thread dimensions and Metal's separately allocated workgroup
/// arguments. Each dynamic allocation starts on a 16-byte boundary.
public struct MetalComputeWorkgroup: Sendable, Equatable {
    public let threads: SIMD3<UInt32>
    public let memoryLengths: [UInt32]
    public let invocationCount: UInt32
    private let maxGroups: UInt32

    public init(entry: MetalShaderEntryPoint, staticMemory: UInt64 = 0,
                limits: GpuDeviceLimits = .defaults) throws {
        guard entry.stage == .compute, let size = entry.workgroupSize else {
            throw GpuValidationError("A compute entry with specialized workgroup dimensions is required")
        }
        try self.init(threads: size, memory: entry.workgroupMemory, staticMemory: staticMemory, limits: limits)
    }

    public init(threads: SIMD3<UInt32>, memory: [UInt32] = [],
                staticMemory: UInt64 = 0, limits: GpuDeviceLimits = .defaults) throws {
        guard threads.x > 0, threads.y > 0, threads.z > 0,
              threads.x <= limits.maxComputeWorkgroupSizeX,
              threads.y <= limits.maxComputeWorkgroupSizeY,
              threads.z <= limits.maxComputeWorkgroupSizeZ,
              UInt64(threads.x) * UInt64(threads.y) <= UInt64(limits.maxComputeInvocationsPerWorkgroup / threads.z)
        else { throw GpuValidationError("Compute threadgroup dimensions exceed the device limits") }

        let maximum = UInt64(limits.maxComputeWorkgroupStorageSize)
        guard staticMemory <= maximum, memory.count <= 31 else {
            throw GpuValidationError("Compute shader exceeds the device's threadgroup storage limits")
        }
        var remaining = maximum - staticMemory
        memoryLengths = try memory.map { requested in
            let aligned = (UInt64(requested) + 15) & ~UInt64(15)
            guard aligned <= remaining else {
                throw GpuValidationError("Compute workgroup allocations exceed the device's threadgroup storage")
            }
            remaining -= aligned
            return UInt32(aligned)
        }
        self.threads = threads
        invocationCount = threads.x * threads.y * threads.z
        maxGroups = limits.maxComputeWorkgroupsPerDimension
    }

    /// Empty dispatches do not bind resources or issue a GPU command.
    public func shouldDispatch(_ groups: SIMD3<UInt32>) throws -> Bool {
        if groups.x == 0 || groups.y == 0 || groups.z == 0 { return false }
        guard groups.max() <= maxGroups else {
            throw GpuValidationError("Compute workgroup count exceeds the device limit")
        }
        return true
    }
}

#if canImport(Metal)
@preconcurrency import Metal

public final class MetalComputePipeline {
    public let state: MTLComputePipelineState
    public let layout: MetalBindingLayout
    public let workgroup: MetalComputeWorkgroup
    public let sizes: [MetalStorageBinding]

    public init(state: MTLComputePipelineState, layout: MetalBindingLayout,
                threads: SIMD3<UInt32>, memory: [UInt32] = [], sizes: [MetalStorageBinding] = []) throws {
        var limits = GpuDeviceLimits.metal(state.device)
        limits.maxComputeInvocationsPerWorkgroup = min(limits.maxComputeInvocationsPerWorkgroup,
                                                       UInt32(clamping: state.maxTotalThreadsPerThreadgroup))
        try layout[.compute].validateBufferSlots()
        workgroup = try .init(threads: threads, memory: memory,
                              staticMemory: UInt64(state.staticThreadgroupMemoryLength), limits: limits)
        self.state = state
        self.layout = layout
        self.sizes = sizes
    }

    public convenience init(function: MTLFunction, layout: MetalBindingLayout,
                            threads: SIMD3<UInt32>, memory: [UInt32] = [], sizes: [MetalStorageBinding] = [],
                            cache: MetalPipelineCache? = nil, label: String? = nil) throws {
        let descriptor = MTLComputePipelineDescriptor()
        descriptor.computeFunction = function
        descriptor.label = label
        let state: MTLComputePipelineState
        if let cache {
            state = try cache.makeComputePipelineState(descriptor: descriptor)
        } else {
            state = try function.device.makeComputePipelineState(descriptor: descriptor, options: [], reflection: nil)
        }
        try self.init(state: state, layout: layout, threads: threads, memory: memory, sizes: sizes)
    }
}

/// A pass stages its operations until the end of the recording closure.
/// This lets first-read texture clears run on the same command buffer
/// before the compute encoder opens, including for late bind groups.
public final class MetalComputePass {
    private enum Command {
        case pipeline(MetalComputePipeline)
        case group(Int, MetalBindGroup?, [UInt32])
        case immediates(Int, [UInt8])
        case timestamp(MetalQuerySet, UInt32)
        case dispatch(SIMD3<UInt32>)
        case indirect(MetalBufferStore, Int)
    }

    private let device: MTLDevice
    private let supportsIndirect: Bool
    private var pending: [Command] = []
    private var pipeline: MetalComputePipeline?
    private var groups: [Int: MetalBindGroup] = [:]
    private var closed = false

    fileprivate init(device: MTLDevice) {
        self.device = device
        supportsIndirect = MetalCapabilities(device: device, includeCounters: false).supportsIndirectFirstInstance
    }

    private func checkOpen() throws {
        if closed { throw GpuValidationError("Compute pass is already closed") }
    }

    public func setPipeline(_ pipeline: MetalComputePipeline) throws {
        try checkOpen()
        guard pipeline.state.device === device else {
            throw GpuValidationError("Compute pipeline belongs to a different device")
        }
        if pipeline === self.pipeline { return }
        self.pipeline = pipeline
        pending.append(.pipeline(pipeline))
    }

    public func setBindGroup(_ group: MetalBindGroup?, index: Int, offsets: [UInt32] = []) throws {
        try checkOpen()
        guard (0..<MetalBindingLayout.groupCountLimit).contains(index) else {
            throw GpuValidationError("Invalid compute group index")
        }
        do {
            if let group {
                guard group.device === device else { throw GpuValidationError("Foreign Metal compute group") }
                try group.validateOffsets(offsets)
            } else if !offsets.isEmpty {
                throw GpuValidationError("Unbinding a compute group requires zero offsets")
            }
        } catch {
            // A failed replacement must not expose the previous resources to
            // later dispatches, even if the caller catches the validation error.
            groups.removeValue(forKey: index)
            pending.append(.group(index, nil, []))
            throw error
        }
        groups[index] = group
        pending.append(.group(index, group, offsets))
    }

    public func setImmediates(offset: UInt32 = 0, bytes: [UInt8]) throws {
        try checkOpen()
        guard let pipeline, offset <= pipeline.layout.immediateSize,
              bytes.count <= Int(pipeline.layout.immediateSize - offset) else {
            throw GpuValidationError("Immediate data exceeds the compute pipeline layout")
        }
        pending.append(.immediates(Int(offset), bytes))
    }

    public func writeTimestamp(_ index: UInt32, in set: MetalQuerySet) throws {
        try checkOpen()
        guard set.device === device, set.capabilities.dispatchBoundary else {
            throw GpuValidationError("Compute timestamp set is unavailable for this device")
        }
        _ = try GpuQueryCheck.validateIndex(actual: set.kind, expected: .timestamp,
                                            count: set.count, index: index, call: "write_timestamp")
        pending.append(.timestamp(set, index))
    }

    private func checkGroups(_ pipeline: MetalComputePipeline) throws {
        for (index, entries) in pipeline.layout.groups.enumerated() {
            guard let group = groups[index] else {
                if entries.isEmpty { continue }
                throw GpuValidationError(reporting: "Missing compute bind group \(index)")
            }
            if group.layoutEntries != entries {
                throw GpuValidationError(reporting: "Mismatched compute bind group \(index)")
            }
        }
    }

    public func dispatchWorkgroups(x: UInt32, y: UInt32 = 1, z: UInt32 = 1) throws {
        try checkOpen()
        let counts = SIMD3(x, y, z)
        guard let pipeline, try pipeline.workgroup.shouldDispatch(counts) else { return }
        try checkGroups(pipeline)
        pending.append(.dispatch(counts))
    }

    public func dispatchWorkgroupsIndirect(_ store: MetalBufferStore, offset: UInt64 = 0) throws {
        try checkOpen()
        guard supportsIndirect else { throw GpuValidationError("Metal device does not support indirect dispatch") }
        guard store.metalBuffer?.device === device else { throw GpuValidationError("Foreign indirect dispatch buffer") }
        let start = try IndirectDispatchValidator.validateDispatch(
            usage: store.usage, offset: offset, bufferSize: UInt64(store.size)).get()
        guard let pipeline else { return }
        try checkGroups(pipeline)
        pending.append(.indirect(store, start))
    }

    fileprivate func close() {
        closed = true
        pending.removeAll()
        groups.removeAll()
        pipeline = nil
    }

    fileprivate func encode(into commands: MTLCommandBuffer, descriptor: MTLComputePassDescriptor, label: String?,
                            actions: MetalSharedActions) throws {
        try checkOpen()
        let clear = MetalTextureClearEncoder(device: device)
        for case .group(_, let group?, _) in pending {
            try group.prepareForRead(on: commands, clear: clear, actions: actions)
        }
        guard let encoder = commands.makeComputeCommandEncoder(descriptor: descriptor) else {
            throw GpuCapturedError.outOfMemory("Metal could not create a compute encoder")
        }
        defer { encoder.endEncoding() }
        encoder.label = label
        var bindings: MetalPassBindings?
        var current: MetalComputePipeline?
        var groupsByIndex: [Int: (group: MetalBindGroup, offsets: [UInt32])] = [:]
        for command in pending {
            switch command {
            case let .pipeline(next):
                if bindings?.layout != next.layout {
                    let fresh = try MetalPassBindings(commandBuffer: commands, layout: next.layout)
                    fresh.textureActions = actions
                    fresh.inheritHardware(from: bindings)
                    bindings = fresh
                }
                current = next
                encoder.setComputePipelineState(next.state)
                for (index, bytes) in next.workgroup.memoryLengths.enumerated() {
                    encoder.setThreadgroupMemoryLength(Int(bytes), index: index)
                }
            case let .group(index, group, offsets):
                groupsByIndex[index] = group.map { ($0, offsets) }
            case let .immediates(offset, data):
                try bindings?.setImmediates(offset: offset, bytes: data)
            case let .timestamp(set, index):
                try set.writeTimestamp(index, on: encoder)
            case .dispatch, .indirect:
                guard let bindings, let current else { throw GpuValidationError("Missing compute pipeline") }
                for index in current.layout.groups.indices {
                    let bound = groupsByIndex[index]
                    try bindings.setBindGroup(bound?.group, index: index, offsets: bound?.offsets ?? [])
                }
                try bindings.apply(to: encoder, sizes: current.sizes)
                let threads = Self.size(current.workgroup.threads)
                if case let .dispatch(groups) = command {
                    encoder.dispatchThreadgroups(Self.size(groups), threadsPerThreadgroup: threads)
                } else if case let .indirect(store, offset) = command {
                    let buffer = try bindings.snapshot(store)
                    encoder.dispatchThreadgroups(indirectBuffer: buffer, indirectBufferOffset: offset,
                                                 threadsPerThreadgroup: threads)
                }
            }
        }
    }

    private static func size(_ v: SIMD3<UInt32>) -> MTLSize {
        MTLSize(width: Int(v.x), height: Int(v.y), depth: Int(v.z))
    }
}

public extension MetalRecordedCommands {
    /// Encode all dispatches into one ordered pass. An error in the caller's
    /// closure discards its staged commands, and closes the escaped handle.
    func withComputePass<R>(label: String? = nil, timestamps: MetalQuerySet? = nil,
                            beginning: UInt32? = nil, end: UInt32? = nil,
                            _ body: (MetalComputePass) throws -> R) throws -> R {
        try withExclusivePass {
            let descriptor = MTLComputePassDescriptor()
            if let timestamps {
                guard timestamps.device === commandBuffer.device else {
                    throw GpuValidationError("Compute timestamps belong to a different device")
                }
                try timestamps.attachTimestamps(to: descriptor, beginning: beginning, end: end)
            } else if beginning != nil || end != nil {
                throw GpuValidationError("Missing query set for compute pass timestamps")
            }
            let pass = MetalComputePass(device: commandBuffer.device)
            defer { pass.close() }
            let result = try body(pass)
            try pass.encode(into: commandBuffer, descriptor: descriptor, label: label, actions: textureActions)
            return result
        }
    }
}
#endif
