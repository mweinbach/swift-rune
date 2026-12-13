#if canImport(Metal)
import Foundation
@preconcurrency import Metal

/// Bottom-level acceleration structure, its geometry capacity and the state
/// of an optional asynchronous compaction-size read.
public final class MetalBlas: @unchecked Sendable {
    public let structure: MTLAccelerationStructure
    public let sizes: GpuBlasGeometrySizes
    public let flags: GpuAccelerationStructureFlags
    public let updateMode: GpuAccelerationStructureUpdateMode
    let scratch: MetalRayQuery.Scratch
    let compactSize: MTLBuffer?
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var lastShape: GpuBlasGeometrySizes?
    private var compaction: Compaction = .idle
    private var lastRefit = false

    private enum Compaction {
        case idle, waiting, ready(Int), compacted
    }

    public var resourceID: UInt64 {
        withUnsafeBytes(of: structure.gpuResourceID) { $0.loadUnaligned(as: UInt64.self) }
    }

    public var isBuilt: Bool { lock.withLock { lastShape != nil } }
    public var lastBuildWasRefit: Bool { lock.withLock { lastRefit } }
    public var readyForCompaction: Bool {
        lock.withLock {
            if case .ready = compaction { return true }
            return false
        }
    }

    init(_ structure: MTLAccelerationStructure, sizes: GpuBlasGeometrySizes, flags: GpuAccelerationStructureFlags,
         mode: GpuAccelerationStructureUpdateMode, scratch: MetalRayQuery.Scratch, compactSize: MTLBuffer?) {
        self.structure = structure
        self.sizes = sizes
        self.flags = flags
        updateMode = mode
        self.scratch = scratch
        self.compactSize = compactSize
    }

    func refit(for shape: GpuBlasGeometrySizes) throws -> Bool {
        try lock.withLock {
            let refit = GpuRayQuery.canRefitBlas(flags: flags, mode: updateMode, previous: lastShape, next: shape)
            if case .compacted = compaction, !refit {
                throw GpuValidationError("A compacted BLAS cannot be rebuilt with new geometry")
            }
            return refit
        }
    }

    func built(_ shape: GpuBlasGeometrySizes, refit: Bool) {
        lock.withLock {
            lastShape = shape
            lastRefit = refit
            generation &+= 1
            if case .compacted = compaction { return }
            compaction = .idle
        }
    }

    /// Call after submitting a build to this queue. A later build invalidates
    /// the waiting generation. Completion is delivered on poll or submission.
    public func prepareCompaction(on queue: MetalUploadQueue,
                                  completion: @escaping @Sendable (Bool) -> Void) throws {
        guard queue.device === structure.device, compactSize != nil else {
            throw GpuValidationError("BLAS compaction requires allowCompaction and the owning device")
        }
        let token = try lock.withLock {
            guard case .idle = compaction, lastShape != nil else {
                throw GpuValidationError("Compaction needs a built BLAS without an outstanding preparation")
            }
            compaction = .waiting
            return generation
        }
        queue.retirement.mapAfterWork { [self] success in
            let prepared = lock.withLock {
                guard generation == token, case .waiting = compaction else { return false }
                guard success, let compactSize else {
                    compaction = .idle
                    return false
                }
                let size = compactSize.contents().load(as: UInt32.self)
                guard size > 0 else {
                    compaction = .idle
                    return false
                }
                compaction = .ready(Int(size))
                return true
            }
            completion(prepared)
        }
    }

    /// Encode the compacting copy into the caller's command stream. Existing
    /// instances continue referencing the original until explicitly replaced.
    public func compact(on commands: MTLCommandBuffer) throws -> MetalBlas {
        let (length, shape) = try lock.withLock {
            guard case .ready(let size) = compaction, let shape = lastShape,
                  commands.device === structure.device, commands.status == .notEnqueued else {
                throw GpuValidationError("BLAS is not ready for compaction on this device")
            }
            return (size, shape)
        }
        guard let raw = commands.device.makeAccelerationStructure(size: length),
              let encoder = commands.makeAccelerationStructureCommandEncoder() else {
            throw GpuCapturedError.outOfMemory("Metal could not allocate a compacted BLAS")
        }
        let result = MetalBlas(raw, sizes: sizes, flags: flags, mode: updateMode, scratch: scratch, compactSize: nil)
        result.lastShape = shape
        result.compaction = .compacted
        result.generation = 1
        encoder.copyAndCompact(sourceAccelerationStructure: structure, destinationAccelerationStructure: raw)
        encoder.endEncoding()
        commands.addCompletedHandler { [self, result] _ in withExtendedLifetime((self, result)) {} }
        return result
    }
}

/// A top-level structure keeps its referenced bottom-level allocations alive
/// and exposes an ordered identity list for refit decisions.
public final class MetalTlas: @unchecked Sendable {
    public let structure: MTLAccelerationStructure
    public let maxInstances: UInt32
    public let flags: GpuAccelerationStructureFlags
    public let updateMode: GpuAccelerationStructureUpdateMode
    let scratch: MetalRayQuery.Scratch
    private let lock = NSLock()
    private var lastIDs: [UInt64]?
    private var dependencies: [MetalBlas] = []
    private var revision: UInt64 = 0
    private var lastRefit = false

    public var generation: UInt64 { lock.withLock { revision } }
    public var isBuilt: Bool { lock.withLock { lastIDs != nil } }
    public var lastBuildWasRefit: Bool { lock.withLock { lastRefit } }

    init(_ structure: MTLAccelerationStructure, maxInstances: UInt32, flags: GpuAccelerationStructureFlags,
         mode: GpuAccelerationStructureUpdateMode, scratch: MetalRayQuery.Scratch) {
        self.structure = structure
        self.maxInstances = maxInstances
        self.flags = flags
        updateMode = mode
        self.scratch = scratch
    }

    func refit(for ids: [UInt64]) -> Bool {
        lock.withLock { GpuRayQuery.canRefitTlas(flags: flags, mode: updateMode, previous: lastIDs, next: ids) }
    }

    func built(_ ids: [UInt64], dependencies: [MetalBlas], refit: Bool) {
        lock.withLock {
            lastIDs = ids
            self.dependencies = dependencies
            lastRefit = refit
            revision &+= 1
        }
    }

    func snapshotDependencies() throws -> [MetalBlas] {
        try lock.withLock {
            guard lastIDs != nil else { throw GpuValidationError("Cannot bind an unbuilt TLAS") }
            return dependencies
        }
    }
}

public final class MetalRayQuery {
    struct Scratch {
        let build: Int
        let refit: Int
    }

    public let device: MTLDevice
    public let features: GpuRequiredFeatures
    public let limits: GpuRayQueryLimits
    public var useResidencySets: Bool
    let zero: MTLBuffer

    public init(device: MTLDevice, features: GpuRequiredFeatures, limits: GpuDeviceLimits? = nil,
                useResidencySets: Bool = true) throws {
        let hardware = MetalCapabilities(device: device, includeCounters: false)
        try GpuRayQuery.requireFeatures(features)
        guard hardware.supportsRayQuery, hardware.features.isSuperset(of: features.intersection([
            .experimentalRayQuery, .experimentalRayHitVertexReturn, .extendedAccelerationStructureVertexFormats
        ])) else {
            throw GpuValidationError("Metal ray queries require raytracing support and Metal Shading Language 2.4")
        }
        guard let zero = device.makeBuffer(length: 256, options: .storageModeShared) else {
            throw GpuCapturedError.outOfMemory("Metal could not allocate the zero geometry buffer")
        }
        self.zero = zero
        self.device = device
        self.features = features
        self.limits = GpuRayQueryLimits.adapter(hardware).clamped(features: features, requested: limits ?? .metal(device))
        self.useResidencySets = useResidencySets
    }

    private func allocate(_ descriptor: MTLAccelerationStructureDescriptor,
                          label: String) throws -> (MTLAccelerationStructure, Scratch) {
        let sizes = device.accelerationStructureSizes(descriptor: descriptor)
        guard sizes.accelerationStructureSize >= 0, sizes.buildScratchBufferSize >= 0,
              sizes.refitScratchBufferSize >= 0,
              let structure = device.makeAccelerationStructure(size: max(1, sizes.accelerationStructureSize)) else {
            throw GpuCapturedError.outOfMemory("Metal could not allocate \(label)")
        }
        structure.label = label
        return (structure, .init(build: sizes.buildScratchBufferSize, refit: sizes.refitScratchBufferSize))
    }

    public func makeBlas(sizes: GpuBlasGeometrySizes, flags: GpuAccelerationStructureFlags = [],
                         updateMode: GpuAccelerationStructureUpdateMode = .build,
                         label: String = "Rune BLAS") throws -> MetalBlas {
        try GpuRayQuery.validateBlas(features: features, limits: limits, flags: flags, sizes: sizes)
        let geometries: [MTLAccelerationStructureGeometryDescriptor]
        switch sizes {
        case .triangles(let entries):
            geometries = try entries.map { spec in
                let geometry = try Self.triangleDescriptor(spec)
                geometry.vertexBuffer = zero
                if spec.indexFormat != nil { geometry.indexBuffer = zero }
                if flags.contains(.useTransform) { geometry.transformationMatrixBuffer = zero }
                return geometry
            }
        case .aabbs(let entries):
            geometries = entries.map { spec in
                let geometry = Self.boxDescriptor(spec)
                geometry.boundingBoxBuffer = zero
                return geometry
            }
        }
        let descriptor = Self.primitiveDescriptor(flags: flags, sizes: sizes, geometry: geometries)
        let (structure, scratch) = try allocate(descriptor, label: label)
        var compactSize: MTLBuffer?
        if flags.contains(.allowCompaction) {
            guard let buffer = device.makeBuffer(length: 8, options: .storageModeShared) else {
                throw GpuCapturedError.outOfMemory("Metal could not allocate the compaction-size output")
            }
            compactSize = buffer
        }
        return .init(structure, sizes: sizes, flags: flags, mode: updateMode, scratch: scratch, compactSize: compactSize)
    }

    public func makeTlas(maxInstances: UInt32, flags: GpuAccelerationStructureFlags = [],
                         updateMode: GpuAccelerationStructureUpdateMode = .build,
                         label: String = "Rune TLAS") throws -> MetalTlas {
        try GpuRayQuery.validateTlas(features: features, limits: limits, flags: flags, maxInstances: maxInstances)
        let descriptor = Self.instanceDescriptor(flags: flags, count: Int(maxInstances), buffer: zero)
        let (structure, scratch) = try allocate(descriptor, label: label)
        return .init(structure, maxInstances: maxInstances, flags: flags, mode: updateMode, scratch: scratch)
    }

    private static func usage(_ flags: GpuAccelerationStructureFlags, extended: Bool) -> MTLAccelerationStructureUsage {
        var usage = MTLAccelerationStructureUsage()
        if flags.contains(.allowUpdate) { usage.insert(.refit) }
        if flags.contains(.preferFastBuild) { usage.insert(.preferFastBuild) }
        if extended { usage.insert(.extendedLimits) }
        return usage
    }

    private static func applyFlags(_ flags: GpuGeometryFlags, to geometry: MTLAccelerationStructureGeometryDescriptor) {
        geometry.opaque = flags.contains(.opaque)
        geometry.allowDuplicateIntersectionFunctionInvocation = !flags.contains(.noDuplicateAnyHitInvocation)
    }

    static func triangleDescriptor(_ spec: GpuBlasTriangleSize) throws -> MTLAccelerationStructureTriangleGeometryDescriptor {
        let geometry = MTLAccelerationStructureTriangleGeometryDescriptor()
        switch spec.vertexFormat {
        case .float32x3: geometry.vertexFormat = .float3
        case .float32x2: geometry.vertexFormat = .float2
        case .float16x2: geometry.vertexFormat = .half2
        case .float16x4: geometry.vertexFormat = .half4
        case .snorm16x2: geometry.vertexFormat = .short2Normalized
        case .snorm16x4: geometry.vertexFormat = .short4Normalized
        default: throw GpuValidationError("Unsupported ray query vertex format")
        }
        if let format = spec.indexFormat { geometry.indexType = format == .uint16 ? .uint16 : .uint32 }
        geometry.triangleCount = Int(spec.triangleCount)
        applyFlags(spec.flags, to: geometry)
        return geometry
    }

    static func boxDescriptor(_ spec: GpuBlasAABBSize) -> MTLAccelerationStructureBoundingBoxGeometryDescriptor {
        let geometry = MTLAccelerationStructureBoundingBoxGeometryDescriptor()
        geometry.boundingBoxCount = Int(spec.primitiveCount)
        geometry.boundingBoxStride = 24
        applyFlags(spec.flags, to: geometry)
        return geometry
    }

    static func primitiveDescriptor(
        flags: GpuAccelerationStructureFlags, sizes: GpuBlasGeometrySizes,
        geometry: [MTLAccelerationStructureGeometryDescriptor]
    ) -> MTLPrimitiveAccelerationStructureDescriptor {
        let descriptor = MTLPrimitiveAccelerationStructureDescriptor()
        let limit = GpuRayQuery.standardMaxPrimitives
        let extended: Bool
        switch sizes {
        case .triangles(let specs):
            extended = specs.contains { $0.vertexCount > limit || $0.triangleCount > limit }
        case .aabbs(let specs):
            extended = specs.contains { $0.primitiveCount > limit }
        }
        descriptor.geometryDescriptors = geometry
        descriptor.usage = usage(flags, extended: extended)
        return descriptor
    }

    static func instanceDescriptor(flags: GpuAccelerationStructureFlags, count: Int,
                                   buffer: MTLBuffer) -> MTLInstanceAccelerationStructureDescriptor {
        let descriptor = MTLInstanceAccelerationStructureDescriptor()
        descriptor.instanceDescriptorType = .indirect
        descriptor.instanceCount = count
        descriptor.instanceDescriptorBuffer = buffer
        descriptor.instanceDescriptorBufferOffset = 0
        descriptor.instanceDescriptorStride = GpuRayQuery.indirectInstanceDescriptorBytes
        descriptor.usage = usage(flags, extended: count > GpuRayQuery.standardMaxPrimitives)
        return descriptor
    }
}
#endif
