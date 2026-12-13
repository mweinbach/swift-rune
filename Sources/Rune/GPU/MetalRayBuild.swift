#if canImport(Metal)
import Foundation
@preconcurrency import Metal

public struct MetalTriangleGeometry {
    public var size: GpuBlasTriangleSize
    public var vertices: MetalBufferStore
    public var firstVertex: UInt32
    public var vertexStride: UInt64
    public var indices: MetalBufferStore?
    public var firstIndex: UInt32?
    public var transforms: MetalBufferStore?
    public var transformOffset: UInt64?

    public init(
        size: GpuBlasTriangleSize, vertices: MetalBufferStore, firstVertex: UInt32 = 0, vertexStride: UInt64 = 12,
        indices: MetalBufferStore? = nil, firstIndex: UInt32? = nil,
        transforms: MetalBufferStore? = nil, transformOffset: UInt64? = nil
    ) {
        self.size = size
        self.vertices = vertices
        self.firstVertex = firstVertex
        self.vertexStride = vertexStride
        self.indices = indices
        self.firstIndex = firstIndex
        self.transforms = transforms
        self.transformOffset = transformOffset
    }
}

public struct MetalBoxGeometry {
    public var size: GpuBlasAABBSize
    public var boxes: MetalBufferStore
    public var stride: UInt64
    public var byteOffset: UInt32

    public init(size: GpuBlasAABBSize, boxes: MetalBufferStore, stride: UInt64 = 24, byteOffset: UInt32 = 0) {
        self.size = size
        self.boxes = boxes
        self.stride = stride
        self.byteOffset = byteOffset
    }
}

public enum MetalBlasGeometry {
    case triangles([MetalTriangleGeometry])
    case aabbs([MetalBoxGeometry])
}

public struct MetalBlasBuild {
    public let blas: MetalBlas
    public let geometry: MetalBlasGeometry

    public init(_ blas: MetalBlas, geometry: MetalBlasGeometry) {
        self.blas = blas
        self.geometry = geometry
    }
}

public struct MetalRayInstance {
    public var blas: MetalBlas
    public var transform: GpuRayTransform
    public var mask: UInt8
    public var customData: UInt32

    public init(_ blas: MetalBlas, transform: GpuRayTransform = .identity, mask: UInt8 = 255, customData: UInt32 = 0) {
        self.blas = blas
        self.transform = transform
        self.mask = mask
        self.customData = customData
    }
}

public struct MetalTlasBuild {
    public let tlas: MetalTlas
    public let instances: [MetalRayInstance?]

    public init(_ tlas: MetalTlas, instances: [MetalRayInstance?]) {
        self.tlas = tlas
        self.instances = instances
    }
}

/// One owner records references. The completion handler retains an immutable
/// snapshot of the allocations selected by this particular encoding.
final class MetalRayResources: @unchecked Sendable {
    var allocations: [AnyObject] = []

    func snapshot(_ store: MetalBufferStore, device: MTLDevice) throws -> MTLBuffer {
        let view = store.snapshot()
        guard let raw = view.metalBuffer, raw.device === device else {
            throw GpuValidationError("Acceleration structure input belongs to a different device")
        }
        allocations.append(view)
        return raw
    }

    /// On older hardware, useResource is the equivalent per-encoder path.
    /// Always keep the exact dependency list until execution completes.
    func register(_ dependencies: [MetalBlas], on commands: MTLCommandBuffer,
                  residency: Bool, use: (MTLResource) -> Void) {
        guard !dependencies.isEmpty else { return }
        allocations.append(contentsOf: dependencies)
        #if compiler(>=6.0)
        if #available(macOS 15, iOS 18, tvOS 18, visionOS 2, *), residency {
            let descriptor = MTLResidencySetDescriptor()
            descriptor.initialCapacity = dependencies.count
            descriptor.label = "Rune ray query dependencies"
            if let set = try? commands.device.makeResidencySet(descriptor: descriptor) {
                for dependency in dependencies { set.addAllocation(dependency.structure) }
                set.commit()
                commands.useResidencySet(set)
                allocations.append(set)
                return
            }
        }
        #endif
        for dependency in dependencies { use(dependency.structure) }
    }

    func retainUntilComplete(_ commands: MTLCommandBuffer) {
        commands.addCompletedHandler { [self] _ in withExtendedLifetime(self) {} }
    }
}

private extension MetalBufferStore {
    var rayInfo: GpuRayBufferInfo { .init(size: UInt64(size), usage: usage) }
}

extension MetalRayQuery {
    private struct Bottom {
        let blas: MetalBlas
        let descriptor: MTLPrimitiveAccelerationStructureDescriptor
        let shape: GpuBlasGeometrySizes
        let refit: Bool
        let offset: Int
    }

    private struct Top {
        let tlas: MetalTlas
        let descriptor: MTLInstanceAccelerationStructureDescriptor
        let ids: [UInt64]
        let dependencies: [MetalBlas]
        let refit: Bool
        let offset: Int
    }

    private func reserve(_ scratch: Scratch, refit: Bool, cursor: inout Int) throws -> Int {
        let length = refit ? scratch.refit : scratch.build
        guard let aligned = GpuRayQuery.alignScratchSize(UInt64(length)),
              let bytes = Int(exactly: aligned), bytes <= device.maxBufferLength - cursor else {
            throw GpuValidationError("Acceleration structure scratch size exceeds the device limit")
        }
        defer { cursor += bytes }
        return cursor
    }

    private func prepare(_ build: MetalBlasBuild, cursor: inout Int,
                         keep: MetalRayResources) throws -> Bottom {
        let blas = build.blas
        guard blas.structure.device === device else { throw GpuValidationError("Foreign BLAS") }
        let shape: GpuBlasGeometrySizes
        var geometry: [MTLAccelerationStructureGeometryDescriptor] = []
        switch (blas.sizes, build.geometry) {
        case let (.triangles(created), .triangles(items)):
            guard items.count <= created.count else { throw GpuValidationError("Too many triangle geometries") }
            for (i, item) in items.enumerated() {
                let checked = try GpuRayQuery.triangles(
                    created: created[i], build: item.size, flags: blas.flags, vertexBuffer: item.vertices.rayInfo,
                    firstVertex: item.firstVertex, vertexStride: item.vertexStride, indexBuffer: item.indices?.rayInfo,
                    firstIndex: item.firstIndex, transformBuffer: item.transforms?.rayInfo, transformOffset: item.transformOffset
                )
                guard let stride = Int(exactly: checked.vertexStride) else {
                    throw GpuValidationError("Vertex stride exceeds platform width")
                }
                let entry = try Self.triangleDescriptor(item.size)
                entry.vertexBuffer = try keep.snapshot(item.vertices, device: device)
                entry.vertexBufferOffset = Int(checked.vertexOffset)
                entry.vertexStride = stride
                if let indices = item.indices, let offset = checked.indexOffset {
                    entry.indexBuffer = try keep.snapshot(indices, device: device)
                    entry.indexBufferOffset = Int(offset)
                }
                if let transforms = item.transforms, let offset = checked.transformOffset {
                    entry.transformationMatrixBuffer = try keep.snapshot(transforms, device: device)
                    entry.transformationMatrixBufferOffset = Int(offset)
                }
                geometry.append(entry)
            }
            shape = .triangles(items.map { $0.size })
        case let (.aabbs(created), .aabbs(items)):
            guard items.count <= created.count else { throw GpuValidationError("Too many bounding box geometries") }
            for (i, item) in items.enumerated() {
                let checked = try GpuRayQuery.boxes(created: created[i], build: item.size, buffer: item.boxes.rayInfo,
                                                    stride: item.stride, offset: item.byteOffset)
                guard let stride = Int(exactly: checked.stride) else {
                    throw GpuValidationError("Bounding box stride exceeds platform width")
                }
                let entry = Self.boxDescriptor(item.size)
                entry.boundingBoxBuffer = try keep.snapshot(item.boxes, device: device)
                entry.boundingBoxBufferOffset = Int(checked.byteOffset)
                entry.boundingBoxStride = stride
                geometry.append(entry)
            }
            shape = .aabbs(items.map { $0.size })
        default:
            throw GpuValidationError("Build geometry type does not match BLAS creation")
        }
        let descriptor = Self.primitiveDescriptor(flags: blas.flags, sizes: shape, geometry: geometry)
        let refit = try blas.refit(for: shape)
        let offset = try reserve(blas.scratch, refit: refit, cursor: &cursor)
        keep.allocations.append(blas)
        return Bottom(blas: blas, descriptor: descriptor, shape: shape, refit: refit, offset: offset)
    }

    private func prepare(_ build: MetalTlasBuild, building: Set<ObjectIdentifier>,
                         cursor: inout Int, keep: MetalRayResources) throws -> Top {
        let tlas = build.tlas
        guard tlas.structure.device === device else { throw GpuValidationError("Foreign TLAS") }
        var ids: [UInt64] = []
        var seen = Set<ObjectIdentifier>()
        var dependencies: [MetalBlas] = []
        var bytes: [UInt8] = []
        for case let item? in build.instances {
            try GpuRayQuery.validateInstance(customData: item.customData, count: UInt32(ids.count + 1),
                                             maximum: tlas.maxInstances)
            let blas = item.blas
            let key = ObjectIdentifier(blas)
            guard blas.structure.device === device, building.contains(key) || blas.isBuilt else {
                throw GpuValidationError("TLAS instance references an unbuilt or foreign BLAS")
            }
            guard bytes.count <= device.maxBufferLength - GpuRayQuery.indirectInstanceDescriptorBytes else {
                throw GpuValidationError("TLAS descriptors exceed device buffer limit")
            }
            let id = blas.resourceID
            bytes.append(contentsOf: try item.transform.instanceDescriptor(mask: item.mask,
                                                                          customData: item.customData, resourceID: id))
            ids.append(id)
            if seen.insert(key).inserted { dependencies.append(blas) }
        }
        let instances: MTLBuffer
        if bytes.isEmpty {
            instances = zero
        } else {
            guard let buffer = device.makeBuffer(length: bytes.count, options: .storageModeShared) else {
                throw GpuCapturedError.outOfMemory("Metal could not allocate TLAS instance data")
            }
            bytes.withUnsafeBytes { source in
                if let address = source.baseAddress { buffer.contents().copyMemory(from: address, byteCount: source.count) }
            }
            instances = buffer
        }
        let descriptor = Self.instanceDescriptor(flags: tlas.flags, count: ids.count, buffer: instances)
        let refit = tlas.refit(for: ids)
        let offset = try reserve(tlas.scratch, refit: refit, cursor: &cursor)
        keep.allocations.append(tlas)
        keep.allocations.append(instances)
        return Top(tlas: tlas, descriptor: descriptor, ids: ids, dependencies: dependencies, refit: refit, offset: offset)
    }

    /// Validate the whole batch and reserve disjoint aligned scratch slices
    /// before encoding. A TLAS may reference any BLAS in the same batch.
    public func build(blas: [MetalBlasBuild] = [], tlas: [MetalTlasBuild] = [],
                      on commands: MTLCommandBuffer) throws {
        guard commands.device === device, commands.status == .notEnqueued else {
            throw GpuValidationError("Ray builds require an open command buffer on the owning device")
        }
        if blas.isEmpty && tlas.isEmpty { return }
        var cursor = 0
        let keep = MetalRayResources()
        let bottoms = try blas.map { try prepare($0, cursor: &cursor, keep: keep) }
        let building = Set(bottoms.map { ObjectIdentifier($0.blas) })
        let tops = try tlas.map { try prepare($0, building: building, cursor: &cursor, keep: keep) }
        let scratch: MTLBuffer
        if cursor == 0 {
            scratch = zero
        } else {
            guard let allocated = device.makeBuffer(length: cursor, options: .storageModePrivate) else {
                throw GpuCapturedError.outOfMemory("Metal could not allocate acceleration structure scratch")
            }
            scratch = allocated
        }
        keep.allocations.append(scratch)
        keep.retainUntilComplete(commands)
        func encode(_ encoder: MTLAccelerationStructureCommandEncoder, _ target: MTLAccelerationStructure,
                    _ descriptor: MTLAccelerationStructureDescriptor, _ refit: Bool, _ offset: Int) {
            if refit {
                encoder.refit(sourceAccelerationStructure: target, descriptor: descriptor,
                              destinationAccelerationStructure: target, scratchBuffer: scratch, scratchBufferOffset: offset)
            } else {
                encoder.build(accelerationStructure: target, descriptor: descriptor,
                              scratchBuffer: scratch, scratchBufferOffset: offset)
            }
        }
        if !bottoms.isEmpty {
            guard let encoder = commands.makeAccelerationStructureCommandEncoder() else {
                throw GpuCapturedError.outOfMemory("Metal could not create a BLAS encoder")
            }
            for plan in bottoms {
                encode(encoder, plan.blas.structure, plan.descriptor, plan.refit, plan.offset)
                if let size = plan.blas.compactSize {
                    encoder.writeCompactedSize(accelerationStructure: plan.blas.structure, buffer: size, offset: 0)
                }
            }
            encoder.endEncoding()
        }
        if !tops.isEmpty {
            guard let encoder = commands.makeAccelerationStructureCommandEncoder() else {
                throw GpuCapturedError.outOfMemory("Metal could not create a TLAS encoder")
            }
            for plan in tops {
                keep.register(plan.dependencies, on: commands, residency: useResidencySets) {
                    encoder.useResource($0, usage: .read)
                }
                encode(encoder, plan.tlas.structure, plan.descriptor, plan.refit, plan.offset)
            }
            encoder.endEncoding()
        }
        for plan in bottoms { plan.blas.built(plan.shape, refit: plan.refit) }
        for plan in tops { plan.tlas.built(plan.ids, dependencies: plan.dependencies, refit: plan.refit) }
    }
}
#endif
