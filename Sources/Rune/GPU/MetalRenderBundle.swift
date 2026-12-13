#if canImport(Metal)
import Foundation
@preconcurrency import Metal

/// Native pipelines retain the layout and target facts used to create them.
/// Metal does not expose all of those facts on an MTLRenderPipelineState.
public struct MetalBundlePipeline {
    public let state: MTLRenderPipelineState
    public let context: GpuPassContext
    public let layout: MetalBindingLayout
    public var primitive: MTLPrimitiveType = .triangle
    public var depthStencil: MTLDepthStencilState?
    public var writesDepth = false
    public var writesStencil = false
    public var depthClip: MetalDepthClipSetting = .clip
    public var depthBias: (constant: Float, slopeScale: Float, clamp: Float) = (0, 0, 0)
    public var cullMode: MTLCullMode = .none
    public var frontFacing: MTLWinding = .counterClockwise
    public var triangleFillMode: MTLTriangleFillMode = .fill
    var requiredVertices: UInt8 = 0
    var compactSpecializer: MetalCompactSpecializer?
    public var vertexSizes: [MetalStorageBinding] = []
    public var fragmentSizes: [MetalStorageBinding] = []

    public init(state: MTLRenderPipelineState, context: GpuPassContext, layout: MetalBindingLayout) {
        self.state = state
        self.context = context
        self.layout = layout
    }
}

private struct BundleIndexBuffer {
    let store: MetalBufferStore
    let format: GpuIndexFormat
    let offset: Int
    let limit: UInt64
    var indexType: MTLIndexType { format == .uint16 ? .uint16 : .uint32 }
}

private struct BundleVertexBuffer {
    let store: MetalBufferStore
    let offset: Int
}

private struct BundleGroup {
    let group: MetalBindGroup
    let offsets: [UInt32]
}

private enum BundleDraw {
    case direct(Range<UInt32>, Range<UInt32>)
    case indexed(Range<UInt32>, Int32, Range<UInt32>)
    case indirect(IndirectDrawKind, MetalBufferStore, Int, UInt32)

    var indexed: Bool {
        switch self {
        case .indexed, .indirect(.drawIndexed, _, _, _): true
        default: false
        }
    }
}

private enum BundleCommand {
    case pipeline(MetalBundlePipeline)
    case group(Int, BundleGroup?)
    case vertex(Int, BundleVertexBuffer?)
    case index(BundleIndexBuffer)
    case immediates(Int, [UInt8])
    case draw(BundleDraw)
}

/// Record once, replay with the current buffer generations. The encoder keeps
/// its first validation failure so a caller cannot accidentally finish and
/// submit a valid-looking prefix of a rejected bundle.
public final class MetalRenderBundleEncoder {
    public let context: GpuPassContext
    public let device: MTLDevice
    private let supportsIndirect: Bool
    private var pipeline: MetalBundlePipeline?
    private var index: BundleIndexBuffer?
    private var commands: [BundleCommand] = []
    private var live: MetalDrawEncoder?
    private var failure: Error?
    private var finished = false

    public init(device: MTLDevice, context: GpuPassContext, features: GpuRequiredFeatures? = nil) throws {
        let caps = MetalCapabilities(device: device, includeCounters: false)
        let enabled = features ?? caps.features
        guard caps.features.isSuperset(of: enabled) else {
            throw GpuValidationError("Requested render bundle features are unavailable")
        }
        try context.validateBundle(limits: .metal(device), features: enabled, samples: .init(device: device))
        self.context = context
        self.device = device
        supportsIndirect = caps.supportsIndirectFirstInstance
    }

    private func record(_ make: () throws -> BundleCommand?) throws {
        guard !finished else { throw GpuValidationError("Render bundle encoder is already finished") }
        if let failure { throw failure }
        do {
            if let command = try make() {
                if let live { try live.issue(command) }
                else { commands.append(command) }
            }
        } catch {
            failure = error
            throw error
        }
    }

    private func check(_ store: MetalBufferStore) throws {
        guard store.metalBuffer?.device === device else {
            throw GpuValidationError("Render bundle buffer belongs to a different device")
        }
    }

    public func setPipeline(_ pipeline: MetalBundlePipeline) throws {
        try record {
            guard pipeline.state.device === device, pipeline.depthStencil.map({ $0.device === device }) ?? true else {
                throw GpuValidationError("Render bundle pipeline belongs to a different device")
            }
            try context.checkPipeline(pipeline.context, writesDepth: pipeline.writesDepth,
                                      writesStencil: pipeline.writesStencil)
            self.pipeline = pipeline
            return .pipeline(pipeline)
        }
    }

    public func setBindGroup(_ group: MetalBindGroup?, index: Int, offsets: [UInt32] = []) throws {
        try record {
            guard (0..<MetalBindingLayout.groupCountLimit).contains(index) else {
                throw GpuValidationError("Invalid render bundle group index")
            }
            guard let group else {
                guard offsets.isEmpty else { throw GpuValidationError("Unbinding a group requires zero offsets") }
                return .group(index, nil)
            }
            guard group.device === device else { throw GpuValidationError("Bind group belongs to a different device") }
            try group.validateOffsets(offsets)
            return .group(index, .init(group: group, offsets: offsets))
        }
    }

    public func setVertexBuffer(_ store: MetalBufferStore?, slot: Int, offset: UInt64 = 0, size: UInt64? = nil) throws {
        try record {
            guard (0..<MetalVertexBindings.slotCount).contains(slot) else {
                throw GpuValidationError("Invalid render bundle vertex slot")
            }
            guard let store else {
                guard offset == 0 && size == nil else { throw GpuValidationError("Unbinding a vertex slot requires no range") }
                return .vertex(slot, nil)
            }
            try check(store)
            try GpuBundleCheck.vertexBuffer(usage: store.usage, offset: offset, size: size, bufferSize: UInt64(store.size))
            return .vertex(slot, .init(store: store, offset: Int(offset)))
        }
    }

    public func setIndexBuffer(_ store: MetalBufferStore, format: GpuIndexFormat,
                               offset: UInt64 = 0, size: UInt64? = nil) throws {
        try record {
            try check(store)
            let limit = try GpuBundleCheck.indexBuffer(usage: store.usage, format: format, offset: offset,
                                                        size: size, bufferSize: UInt64(store.size))
            let binding = BundleIndexBuffer(store: store, format: format, offset: Int(offset), limit: limit)
            self.index = binding
            return .index(binding)
        }
    }

    public func setImmediates(offset: UInt32 = 0, bytes: [UInt8]) throws {
        try record {
            guard let pipeline else { throw GpuValidationError("No render pipeline bound for immediate data") }
            try GpuBundleCheck.immediates(offset: offset, length: bytes.count,
                                        layoutSize: pipeline.layout.immediateSize,
                                        maximum: UInt32(MetalRenderPassState.maxImmediateSize))
            return bytes.isEmpty ? nil : .immediates(Int(offset), bytes)
        }
    }

    private func checkDraw(indexed: Bool) throws {
        guard pipeline != nil else { throw GpuValidationError("Render bundle draw requires a pipeline") }
        if indexed && index == nil { throw GpuValidationError("Indexed bundle draw requires an index buffer") }
    }

    public func draw(vertices: Range<UInt32>, instances: Range<UInt32> = 0..<1) throws {
        try record {
            try checkDraw(indexed: false)
            if vertices.isEmpty || instances.isEmpty { return nil }
            return .draw(.direct(vertices, instances))
        }
    }

    public func drawIndexed(indices: Range<UInt32>, baseVertex: Int32 = 0, instances: Range<UInt32> = 0..<1) throws {
        try record {
            try checkDraw(indexed: true)
            if let index { try GpuBundleCheck.indexedDrawRange(indices, limit: index.limit) }
            if indices.isEmpty || instances.isEmpty { return nil }
            return .draw(.indexed(indices, baseVertex, instances))
        }
    }

    public func drawIndirect(_ store: MetalBufferStore, offset: UInt64 = 0, count: UInt32 = 1,
                             kind: IndirectDrawKind = .draw) throws {
        try record {
            try checkDraw(indexed: kind == .drawIndexed)
            guard supportsIndirect else { throw GpuValidationError("Metal device cannot draw indirectly") }
            try check(store)
            let position = try IndirectDispatchValidator.validateDraw(
                callName: "Render bundle drawIndirect", kind: kind, usage: store.usage,
                offset: offset, count: count, bufferSize: UInt64(store.size)
            ).get()
            return count == 0 ? nil : .draw(.indirect(kind, store, position, count))
        }
    }

    /// A live pass shares the bundle validator but emits each command
    /// immediately, so a changed vertex store takes effect on the next draw.
    func beginLive(_ encoder: MTLRenderCommandEncoder, commands: MTLCommandBuffer, compact: CompactColorTargets,
                   actions: MetalSharedActions) {
        live = MetalDrawEncoder(encoder: encoder, commands: commands, context: context,
                               depthCache: MetalDefaultDepthStencilCache(), compact: compact, actions: actions,
                               hardware: MetalRasterHardware(knownDefaults: true))
    }

    func closeLive() {
        finished = true
        live = nil
        pipeline = nil
        index = nil
    }

    func replay(_ bundles: [MetalRenderBundle]) throws {
        guard let live, !finished else { throw GpuValidationError("Render pass is closed") }
        try live.reset()
        pipeline = nil
        index = nil
        for bundle in bundles {
            try bundle.execute(on: live.encoder, commands: live.buffer, context: context, compact: live.compact,
                               actions: live.actions, hardware: live.hardware)
        }
    }

    public func finish() throws -> MetalRenderBundle {
        guard !finished, live == nil else { throw GpuValidationError("Render bundle encoder is already finished") }
        finished = true
        defer {
            commands = []
            pipeline = nil
            index = nil
        }
        if let failure { throw failure }
        return MetalRenderBundle(device: device, context: context, commands: commands)
    }
}

/// An immutable command list. A new replay starts with empty bindings, zero
/// immediate bytes, and no inherited index or vertex buffers. Scissor and
/// viewport remain owned by the caller's render pass.
public final class MetalRenderBundle {
    public let device: MTLDevice
    public let context: GpuPassContext
    private let commands: [BundleCommand]
    private let depthCache = MetalDefaultDepthStencilCache()
    private let groups: [MetalBindGroup]
    public var commandCount: Int { commands.count }

    fileprivate init(device: MTLDevice, context: GpuPassContext, commands: [BundleCommand]) {
        self.device = device
        self.context = context
        self.commands = commands
        var unique: [ObjectIdentifier: MetalBindGroup] = [:]
        for case .group(_, let binding?) in commands {
            unique[ObjectIdentifier(binding.group)] = binding.group
        }
        self.groups = Array(unique.values)
    }

    /// Initialize lazy textures before entering the render pass. Calling this
    /// again is a no-op until a bound subresource has been discarded.
    public func prepareForRead(on commandBuffer: MTLCommandBuffer) throws {
        try prepareForRead(on: commandBuffer, actions: nil)
    }

    func prepareForRead(on commandBuffer: MTLCommandBuffer, actions: MetalSharedActions?) throws {
        guard commandBuffer.device === device else { throw GpuValidationError("Foreign Metal command buffer") }
        let clear = MetalTextureClearEncoder(device: device)
        for group in groups {
            try group.prepareForRead(on: commandBuffer, clear: clear, actions: actions)
        }
    }

    public static func encode(
        _ bundles: [MetalRenderBundle], on commandBuffer: MTLCommandBuffer,
        descriptor: MTLRenderPassDescriptor, context: GpuPassContext,
        configure: (MTLRenderCommandEncoder) -> Void = { _ in }
    ) throws {
        for bundle in bundles {
            try context.checkBundle(bundle.context)
            try bundle.prepareForRead(on: commandBuffer)
        }
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
            throw GpuCapturedError.outOfMemory("Metal could not create a render bundle encoder")
        }
        defer { encoder.endEncoding() }
        configure(encoder)
        for bundle in bundles {
            try bundle.execute(on: encoder, commands: commandBuffer, context: context)
        }
    }

    public func execute(on encoder: MTLRenderCommandEncoder, commands buffer: MTLCommandBuffer,
                        context pass: GpuPassContext) throws {
        try execute(on: encoder, commands: buffer, context: pass, compact: .init(), actions: nil,
                    hardware: MetalRasterHardware(knownDefaults: false))
    }

    fileprivate func execute(on encoder: MTLRenderCommandEncoder, commands buffer: MTLCommandBuffer,
                             context pass: GpuPassContext, compact: CompactColorTargets,
                             actions: MetalSharedActions?, hardware: MetalRasterHardware) throws {
        guard encoder.device === device, buffer.device === device else {
            throw GpuValidationError("Render bundle belongs to a different Metal device")
        }
        try pass.checkBundle(context)
        guard !groups.contains(where: { $0.needsTextureInitialization(in: actions) }) else {
            throw GpuValidationError("Call prepareForRead before opening a render pass with lazy textures")
        }

        let draw = MetalDrawEncoder(encoder: encoder, commands: buffer, context: pass, depthCache: depthCache, compact: compact,
                                    actions: actions, hardware: hardware)
        for command in commands { try draw.issue(command) }
        try draw.reset()
    }
}

/// The same binding order, snapshot lifetime, and slot restoration apply
/// when replaying a bundle and when submitting commands directly.
/// Hardware settings outlive a bundle's logical groups. An external caller
/// may have changed the encoder, so its first use writes every raster field.
private final class MetalRasterHardware {
    private var known: Bool
    private var raster = MetalRasterState()
    private var last: MTLRenderPipelineState?

    init(knownDefaults: Bool) { known = knownDefaults }

    func apply(_ next: MetalBundlePipeline, state: MTLRenderPipelineState,
               to encoder: MTLRenderCommandEncoder) {
        if last !== state {
            encoder.setRenderPipelineState(state)
            last = state
        }
        let desired = MetalRasterState(cull: next.cullMode.rawValue, winding: next.frontFacing.rawValue,
                                       fill: next.triangleFillMode.rawValue, clampDepth: next.depthClip == .clamp)
        var changes = raster.transition(to: desired)
        if !known { changes = .all; known = true }
        if changes.contains(.cull) { encoder.setCullMode(next.cullMode) }
        if changes.contains(.winding) { encoder.setFrontFacing(next.frontFacing) }
        if changes.contains(.fill) { encoder.setTriangleFillMode(next.triangleFillMode) }
        if changes.contains(.depthClip) { encoder.setDepthClipMode(desired.clampDepth ? .clamp : .clip) }
    }

    func resetDepthClip(on encoder: MTLRenderCommandEncoder) {
        if raster.resetDepthClip() { encoder.setDepthClipMode(.clip) }
    }
}

private final class MetalDrawEncoder {
    let encoder: MTLRenderCommandEncoder
    let buffer: MTLCommandBuffer
    private let pass: GpuPassContext
    private let depthCache: MetalDefaultDepthStencilCache
    private var device: MTLDevice { encoder.device }
    private var generations: [Int: UInt64] = [:]
    private var groupsByIndex: [Int: BundleGroup] = [:]
    private var vertices: [Int: BundleVertexBuffer] = [:]
    private var dirtyVertices: UInt8 = 0
    private var index: BundleIndexBuffer?
    private var bindings: MetalPassBindings?
    private var current: MetalBundlePipeline?
    let compact: CompactColorTargets
    let actions: MetalSharedActions?
    let hardware: MetalRasterHardware

    init(encoder: MTLRenderCommandEncoder, commands: MTLCommandBuffer, context: GpuPassContext,
         depthCache: MetalDefaultDepthStencilCache, compact: CompactColorTargets, actions: MetalSharedActions?,
         hardware: MetalRasterHardware) {
        self.hardware = hardware
        self.actions = actions
        self.compact = compact
        self.encoder = encoder
        buffer = commands
        pass = context
        self.depthCache = depthCache
    }

    func reset() throws {
        if current?.depthStencil != nil {
            guard let state = depthCache.state(for: device) else {
                throw GpuCapturedError.outOfMemory("Metal could not restore the depth-stencil defaults")
            }
            encoder.setDepthStencilState(state)
            encoder.setDepthBias(0, slopeScale: 0, clamp: 0)
        }
        hardware.resetDepthClip(on: encoder)
        groupsByIndex.removeAll(keepingCapacity: true)
        vertices.removeAll(keepingCapacity: true)
        generations.removeAll(keepingCapacity: true)
        current = nil
        index = nil
        bindings = nil
        dirtyVertices = 0
    }

    func issue(_ command: BundleCommand) throws {
        switch command {
        case let .pipeline(pipeline):
            if bindings?.layout != pipeline.layout {
                let fresh = try MetalPassBindings(commandBuffer: buffer, layout: pipeline.layout)
                fresh.textureActions = actions
                fresh.inheritHardware(from: bindings)
                bindings = fresh
            }
            let state = try pipeline.state(for: compact)
            current = pipeline
            hardware.apply(pipeline, state: state, to: encoder)
            if let state = pipeline.depthStencil {
                encoder.setDepthStencilState(state)
                encoder.setDepthBias(pipeline.depthBias.constant, slopeScale: pipeline.depthBias.slopeScale,
                                     clamp: pipeline.depthBias.clamp)
            } else if pass.depthStencil != nil {
                guard let state = depthCache.state(for: device) else {
                    throw GpuCapturedError.outOfMemory("Metal could not create a default depth-stencil state")
                }
                encoder.setDepthStencilState(state)
                encoder.setDepthBias(0, slopeScale: 0, clamp: 0)
            }
        case let .group(slot, binding):
            groupsByIndex[slot] = binding
        case let .vertex(slot, vertex):
            vertices[slot] = vertex
            if vertex == nil {
                encoder.setVertexBuffer(nil, offset: 0, index: MetalVertexBindings.bufferCount - slot - 1)
                bindings?.invalidate()
            }
            dirtyVertices |= 1 << slot
        case let .index(binding):
            index = binding
        case let .immediates(offset, bytes):
            try bindings?.setImmediates(offset: offset, bytes: bytes)
        case let .draw(draw):
            guard let bindings, let pipeline = current else {
                throw GpuValidationError("Missing render bundle pipeline")
            }
            var needed = pipeline.requiredVertices
            while needed != 0 {
                let slot = needed.trailingZeroBitCount
                guard vertices[slot] != nil else {
                    throw GpuValidationError(reporting: "Metal draw is missing vertex buffer \(slot)")
                }
                needed &= needed - 1
            }
            for i in pipeline.layout.groups.indices {
                let bound = groupsByIndex[i]
                if bound == nil && !pipeline.layout.groups[i].isEmpty {
                    throw GpuValidationError(reporting: "Render bundle draw is missing group \(i)")
                }
                guard bound?.group.needsTextureInitialization(in: actions) != true else {
                    throw GpuValidationError("Prepare first-read textures before opening the render encoder")
                }
                try bindings.setBindGroup(bound?.group, index: i, offsets: bound?.offsets ?? [])
            }
            try bindings.apply(to: encoder, vertexSizes: pipeline.vertexSizes, fragmentSizes: pipeline.fragmentSizes)
            dirtyVertices |= bindings.takeClobberedVertexSlots()
            for (slot, vertex) in vertices where generations[slot] != vertex.store.generation {
                dirtyVertices |= 1 << slot
            }
            while dirtyVertices != 0 {
                let slot = dirtyVertices.trailingZeroBitCount
                dirtyVertices &= dirtyVertices - 1
                if let vertex = vertices[slot] {
                    generations[slot] = vertex.store.generation
                    let data = try bindings.snapshot(vertex.store)
                    let target = MetalVertexBindings.bufferCount - slot - 1
                    bindings.invalidateVertexBuffer(target)
                    encoder.setVertexBuffer(data, offset: vertex.offset, index: target)
                }
            }
            try Self.issue(draw, index: index, primitive: pipeline.primitive, bindings: bindings, encoder: encoder)
        }
    }

    private static func issue(_ draw: BundleDraw, index: BundleIndexBuffer?, primitive: MTLPrimitiveType,
                              bindings: MetalPassBindings, encoder: MTLRenderCommandEncoder) throws {
        let indexed: (BundleIndexBuffer, MTLBuffer)?
        if draw.indexed {
            guard let index else { throw GpuValidationError("Missing render bundle index buffer") }
            indexed = (index, try bindings.snapshot(index.store))
        } else {
            indexed = nil
        }
        switch draw {
        case let .direct(vertices, instances):
            encoder.drawPrimitives(type: primitive, vertexStart: Int(vertices.lowerBound), vertexCount: vertices.count,
                                   instanceCount: instances.count, baseInstance: Int(instances.lowerBound))
        case let .indexed(indices, base, instances):
            guard let (index, buffer) = indexed else { return }
            let offset = index.offset + Int(indices.lowerBound) * Int(index.format.stride)
            encoder.drawIndexedPrimitives(type: primitive, indexCount: indices.count, indexType: index.indexType,
                                          indexBuffer: buffer, indexBufferOffset: offset, instanceCount: instances.count,
                                          baseVertex: Int(base), baseInstance: Int(instances.lowerBound))
        case let .indirect(kind, store, offset, count):
            let indirect = try bindings.snapshot(store)
            for i in 0..<Int(count) {
                let at = offset + i * Int(kind.stride)
                if let (index, buffer) = indexed {
                    encoder.drawIndexedPrimitives(type: primitive, indexType: index.indexType,
                                                  indexBuffer: buffer, indexBufferOffset: index.offset,
                                                  indirectBuffer: indirect, indirectBufferOffset: at)
                } else {
                    encoder.drawPrimitives(type: primitive, indirectBuffer: indirect, indirectBufferOffset: at)
                }
            }
        }
    }
}
#endif
