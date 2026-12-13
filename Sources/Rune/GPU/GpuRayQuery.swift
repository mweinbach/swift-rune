// crates/rune-gpu/src/ray_query.rs

public extension GpuBufferUsage {
    static let blasInput = Self(rawValue: 1 << 10)
    static let tlasInput = Self(rawValue: 1 << 11)
}

public extension GpuRequiredFeatures {
    static let extendedAccelerationStructureVertexFormats = Self(rawValue: 1 << 41)
}

public struct GpuAccelerationStructureFlags: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let allowUpdate = Self(rawValue: 1 << 0)
    public static let allowCompaction = Self(rawValue: 1 << 1)
    public static let preferFastTrace = Self(rawValue: 1 << 2)
    public static let preferFastBuild = Self(rawValue: 1 << 3)
    public static let lowMemory = Self(rawValue: 1 << 4)
    public static let useTransform = Self(rawValue: 1 << 5)
    public static let allowRayHitVertexReturn = Self(rawValue: 1 << 6)
}

public struct GpuGeometryFlags: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let opaque = Self(rawValue: 1)
    public static let noDuplicateAnyHitInvocation = Self(rawValue: 2)
}

public enum GpuAccelerationStructureUpdateMode: Equatable, Sendable {
    case build, preferUpdate
}

public struct GpuRayQueryLimits: Equatable, Sendable {
    public let maxBlasPrimitiveCount: UInt32
    public let maxBlasGeometryCount: UInt32
    public let maxTlasInstanceCount: UInt32
    public let maxAccelerationStructuresPerShaderStage: UInt32

    public init(maxBlasPrimitiveCount: UInt32, maxBlasGeometryCount: UInt32,
                maxTlasInstanceCount: UInt32, maxAccelerationStructuresPerShaderStage: UInt32) {
        self.maxBlasPrimitiveCount = maxBlasPrimitiveCount
        self.maxBlasGeometryCount = maxBlasGeometryCount
        self.maxTlasInstanceCount = maxTlasInstanceCount
        self.maxAccelerationStructuresPerShaderStage = maxAccelerationStructuresPerShaderStage
    }

    public static let zero = Self(maxBlasPrimitiveCount: 0, maxBlasGeometryCount: 0,
                                  maxTlasInstanceCount: 0, maxAccelerationStructuresPerShaderStage: 0)
    public static let metal = Self(maxBlasPrimitiveCount: 1 << 28, maxBlasGeometryCount: 1 << 24,
                                   maxTlasInstanceCount: 1 << 24, maxAccelerationStructuresPerShaderStage: 29)

    public static func adapter(_ hardware: MetalCapabilities) -> Self {
        hardware.supportsRayQuery ? .metal : .zero
    }

    public func clamped(features: GpuRequiredFeatures, requested: GpuDeviceLimits) -> Self {
        guard features.contains(.experimentalRayQuery) else { return .zero }
        return .init(
            maxBlasPrimitiveCount: min(maxBlasPrimitiveCount, requested.maxBlasPrimitiveCount),
            maxBlasGeometryCount: min(maxBlasGeometryCount, requested.maxBlasGeometryCount),
            maxTlasInstanceCount: min(maxTlasInstanceCount, requested.maxTlasInstanceCount),
            maxAccelerationStructuresPerShaderStage: min(maxAccelerationStructuresPerShaderStage,
                                                          requested.maxAccelerationStructuresPerShaderStage)
        )
    }
}

public struct GpuBlasTriangleSize: Sendable, Equatable {
    public var vertexFormat: GpuVertexFormat
    public var vertexCount: UInt32
    public var indexFormat: GpuIndexFormat?
    public var indexCount: UInt32?
    public var flags: GpuGeometryFlags

    public init(vertexFormat: GpuVertexFormat = .float32x3, vertexCount: UInt32,
                indexFormat: GpuIndexFormat? = nil, indexCount: UInt32? = nil, flags: GpuGeometryFlags = []) {
        self.vertexFormat = vertexFormat
        self.vertexCount = vertexCount
        self.indexFormat = indexFormat
        self.indexCount = indexCount
        self.flags = flags
    }

    public var triangleCount: UInt32 { (indexCount ?? vertexCount) / 3 }
}

public struct GpuBlasAABBSize: Sendable, Equatable {
    public var primitiveCount: UInt32
    public var flags: GpuGeometryFlags

    public init(primitiveCount: UInt32, flags: GpuGeometryFlags = []) {
        self.primitiveCount = primitiveCount
        self.flags = flags
    }
}

public enum GpuBlasGeometrySizes: Sendable, Equatable {
    case triangles([GpuBlasTriangleSize])
    case aabbs([GpuBlasAABBSize])

    var count: Int {
        switch self {
        case .triangles(let entries): entries.count
        case .aabbs(let entries): entries.count
        }
    }

    /// Metal refit compatibility depends on primitive counts, order and
    /// geometry flags. Vertex positions may change without forcing a rebuild.
    func matchesShape(_ other: Self) -> Bool {
        guard count == other.count else { return false }
        switch (self, other) {
        case let (.triangles(a), .triangles(b)):
            return zip(a, b).allSatisfy { $0.triangleCount == $1.triangleCount && $0.flags == $1.flags }
        case let (.aabbs(a), .aabbs(b)): return a == b
        default: return false
        }
    }
}

public struct GpuRayBufferInfo: Sendable, Equatable {
    public let size: UInt64
    public let usage: GpuBufferUsage
    public init(size: UInt64, usage: GpuBufferUsage) {
        self.size = size
        self.usage = usage
    }
}

public struct GpuRayTransform: Equatable, Sendable {
    public var x: SIMD4<Float>
    public var y: SIMD4<Float>
    public var z: SIMD4<Float>

    public init(x: SIMD4<Float>, y: SIMD4<Float>, z: SIMD4<Float>) {
        self.x = x
        self.y = y
        self.z = z
    }

    public static let identity = Self(x: .init(1, 0, 0, 0), y: .init(0, 1, 0, 0), z: .init(0, 0, 1, 0))

    /// Metal packs each column in twelve bytes. SIMD3<Float> has a sixteen
    /// byte stride, so write scalar words rather than copying a SIMD array.
    public func instanceDescriptor(mask: UInt8, customData: UInt32, resourceID: UInt64) throws -> [UInt8] {
        try GpuRayQuery.validateInstance(customData: customData, count: 1, maximum: 1)
        var words: [UInt32] = []
        words.reserveCapacity(18)
        for i in 0..<4 {
            words.append(x[i].bitPattern)
            words.append(y[i].bitPattern)
            words.append(z[i].bitPattern)
        }
        words += [0, UInt32(mask), 0, customData, UInt32(truncatingIfNeeded: resourceID), UInt32(resourceID >> 32)]
        return words.withUnsafeBytes { Array($0) }
    }
}

public enum GpuRayQuery {
    public static let indirectInstanceDescriptorBytes = 72
    public static let standardMaxPrimitives: UInt32 = 1 << 24

    public struct Triangles: Equatable, Sendable {
        public let triangleCount: UInt32
        public let vertexOffset: UInt64
        public let vertexStride: UInt64
        public let indexOffset: UInt64?
        public let indexFormat: GpuIndexFormat?
        public let transformOffset: UInt64?
    }

    public struct Boxes: Equatable, Sendable {
        public let primitiveCount: UInt32
        public let byteOffset: UInt64
        public let stride: UInt64
    }

    public static func requireFeatures(_ features: GpuRequiredFeatures, vertexReturn: Bool = false) throws {
        guard features.contains(.experimentalRayQuery) else {
            throw GpuValidationError("Ray queries require experimentalRayQuery")
        }
        if vertexReturn && !features.contains(.experimentalRayHitVertexReturn) {
            throw GpuValidationError("Ray hit vertex return requires experimentalRayHitVertexReturn")
        }
    }

    public static func validateBlas(
        features: GpuRequiredFeatures, limits: GpuRayQueryLimits, flags: GpuAccelerationStructureFlags,
        sizes: GpuBlasGeometrySizes
    ) throws {
        try requireFeatures(features, vertexReturn: flags.contains(.allowRayHitVertexReturn))
        guard sizes.count <= limits.maxBlasGeometryCount else {
            throw GpuValidationError("Too many geometries for a bottom-level acceleration structure")
        }
        switch sizes {
        case .triangles(let descriptors):
            for (i, entry) in descriptors.enumerated() {
                guard (entry.indexFormat == nil) == (entry.indexCount == nil) else {
                    throw GpuValidationError("Geometry \(i) requires both an index count and format or neither")
                }
                guard entry.vertexFormat == .float32x3 ||
                        (features.contains(.extendedAccelerationStructureVertexFormats) &&
                         vertexLayout(entry.vertexFormat) != nil) else {
                    throw GpuValidationError("Unsupported triangle vertex format \(entry.vertexFormat)")
                }
                guard entry.vertexCount <= limits.maxBlasPrimitiveCount,
                      entry.triangleCount <= limits.maxBlasPrimitiveCount else {
                    throw GpuValidationError("Geometry \(i) exceeds the primitive count limit")
                }
            }
        case .aabbs(let descriptors):
            if descriptors.contains(where: { $0.primitiveCount > limits.maxBlasPrimitiveCount }) {
                throw GpuValidationError("Bounding box geometry exceeds the primitive count limit")
            }
        }
    }

    public static func validateTlas(
        features: GpuRequiredFeatures, limits: GpuRayQueryLimits,
        flags: GpuAccelerationStructureFlags, maxInstances: UInt32
    ) throws {
        try requireFeatures(features, vertexReturn: flags.contains(.allowRayHitVertexReturn))
        guard !flags.contains(.useTransform) else {
            throw GpuValidationError("Only bottom-level geometry can use a transform buffer")
        }
        guard maxInstances <= limits.maxTlasInstanceCount else {
            throw GpuValidationError("Too many top-level instances")
        }
    }

    static func vertexLayout(_ format: GpuVertexFormat) -> (minimum: UInt64, alignment: UInt64)? {
        switch format {
        case .float32x3: (12, 4)
        case .float32x2: (8, 4)
        case .float16x2, .snorm16x2: (4, 2)
        case .float16x4, .snorm16x4: (6, 2)
        default: nil
        }
    }

    private static func check(
        _ info: GpuRayBufferInfo, first: UInt32, count: UInt32, stride: UInt64, role: String
    ) throws -> UInt64 {
        guard info.usage.contains(.blasInput) else {
            throw GpuValidationError("\(role) buffer must have BLAS input usage")
        }
        guard stride != 0, UInt64(first) + UInt64(count) <= info.size / stride else {
            throw GpuValidationError("\(role) range exceeds buffer size")
        }
        return UInt64(first) * stride
    }

    public static func triangles(
        created: GpuBlasTriangleSize, build: GpuBlasTriangleSize, flags: GpuAccelerationStructureFlags,
        vertexBuffer: GpuRayBufferInfo, firstVertex: UInt32 = 0, vertexStride: UInt64 = 12,
        indexBuffer: GpuRayBufferInfo? = nil, firstIndex: UInt32? = nil,
        transformBuffer: GpuRayBufferInfo? = nil, transformOffset: UInt64? = nil
    ) throws -> Triangles {
        guard created.flags == build.flags, created.vertexFormat == build.vertexFormat,
              build.vertexCount <= created.vertexCount, created.indexFormat == build.indexFormat,
              (created.indexCount == nil) == (build.indexCount == nil) else {
            throw GpuValidationError("Triangle build differs from the creation descriptor")
        }
        guard let layout = vertexLayout(build.vertexFormat), vertexStride >= layout.minimum,
              vertexStride.isMultiple(of: layout.alignment) else {
            throw GpuValidationError("Triangle vertex stride is too small or misaligned")
        }
        let vertexOffset = try check(vertexBuffer, first: firstVertex, count: build.vertexCount,
                                     stride: vertexStride, role: "Vertex")
        var indexOffset: UInt64?
        if let count = build.indexCount {
            guard let capacity = created.indexCount, count <= capacity, count.isMultiple(of: 3),
                  let format = build.indexFormat, let indexBuffer, let firstIndex else {
                throw GpuValidationError("Indexed triangles require valid index triplets, format, buffer and first index")
            }
            indexOffset = try check(indexBuffer, first: firstIndex, count: count, stride: format.stride, role: "Index")
        } else if indexBuffer != nil || build.indexFormat != nil {
            throw GpuValidationError("Non-indexed triangles cannot have an index buffer")
        }

        if flags.contains(.useTransform) {
            guard let transformBuffer, transformBuffer.usage.contains(.blasInput),
                  let transformOffset, transformOffset.isMultiple(of: 16),
                  transformOffset <= transformBuffer.size, transformBuffer.size - transformOffset >= 48 else {
                throw GpuValidationError("Expected a 16-byte aligned, 48-byte triangle transform in a BLAS input buffer")
            }
        } else if transformBuffer != nil {
            throw GpuValidationError("A transform buffer requires useTransform")
        }
        return Triangles(triangleCount: build.triangleCount, vertexOffset: vertexOffset,
                         vertexStride: vertexStride, indexOffset: indexOffset, indexFormat: build.indexFormat,
                         transformOffset: transformBuffer == nil ? nil : transformOffset)
    }

    public static func boxes(created: GpuBlasAABBSize, build: GpuBlasAABBSize, buffer: GpuRayBufferInfo,
                             stride: UInt64 = 24, offset: UInt32 = 0) throws -> Boxes {
        guard created.flags == build.flags, build.primitiveCount <= created.primitiveCount else {
            throw GpuValidationError("Bounding box build differs from the creation descriptor")
        }
        guard offset.isMultiple(of: 8), stride.isMultiple(of: 8), stride >= 24 else {
            throw GpuValidationError("Bounding boxes require an eight-byte aligned offset and stride of at least 24")
        }
        guard buffer.usage.contains(.blasInput), UInt64(offset) <= buffer.size,
              UInt64(build.primitiveCount) <= (buffer.size - UInt64(offset)) / stride else {
            throw GpuValidationError("Bounding box range exceeds a BLAS input buffer")
        }
        return Boxes(primitiveCount: build.primitiveCount, byteOffset: UInt64(offset), stride: stride)
    }

    public static func validateInstance(customData: UInt32, count: UInt32, maximum: UInt32) throws {
        guard customData <= 0x00ff_ffff else { throw GpuValidationError("Instance custom data exceeds 24 bits") }
        guard count <= maximum else { throw GpuValidationError("Instance count exceeds the allocated capacity") }
    }

    public static func canRefitBlas(
        flags: GpuAccelerationStructureFlags, mode: GpuAccelerationStructureUpdateMode,
        previous: GpuBlasGeometrySizes?, next: GpuBlasGeometrySizes
    ) -> Bool {
        flags.contains(.allowUpdate) && mode == .preferUpdate && previous?.matchesShape(next) == true
    }

    public static func canRefitTlas(
        flags: GpuAccelerationStructureFlags, mode: GpuAccelerationStructureUpdateMode,
        previous: [UInt64]?, next: [UInt64]
    ) -> Bool {
        flags.contains(.allowUpdate) && mode == .preferUpdate && !next.isEmpty && previous == next
    }

    public static func alignScratchSize(_ size: UInt64) -> UInt64? {
        let (rounded, overflow) = size.addingReportingOverflow(255)
        return overflow ? nil : rounded & ~UInt64(255)
    }
}
