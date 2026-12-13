import Testing
@testable import Rune

@Suite("Ray query validation and instance packing")
struct GpuRayQueryTests {
    let rt: GpuRequiredFeatures = [.experimentalRayQuery]
    let triangle = GpuBlasTriangleSize(vertexCount: 6, indexFormat: .uint32, indexCount: 6, flags: .opaque)
    let box = GpuBlasAABBSize(primitiveCount: 2)

    @Test func adapterCapabilitiesAndLimitsRequireRaytracingAndMSL24() throws {
        var caps = MetalCapabilities()
        caps.mslVersion = .init(2, 4)
        #expect(GpuRayQueryLimits.adapter(caps) == .zero)
        caps.supportsRaytracing = true
        caps.mslVersion = .init(2, 3)
        #expect(GpuRayQueryLimits.adapter(caps) == .zero)
        caps.mslVersion = .init(2, 4)
        #expect(GpuRayQueryLimits.adapter(caps) == .metal)
        var limits = GpuDeviceLimits.defaults
        limits.maxBlasGeometryCount = 42
        limits.maxTlasInstanceCount = UInt32.max
        limits.maxBlasPrimitiveCount = 16_000
        limits.maxAccelerationStructuresPerShaderStage = 30
        #expect(GpuRayQueryLimits.metal.clamped(features: [], requested: limits) == .zero)
        let enabled = GpuRayQueryLimits.metal.clamped(features: rt, requested: limits)
        #expect(enabled.maxBlasGeometryCount == 42)
        #expect(enabled.maxBlasPrimitiveCount == 16_000)
        #expect(enabled.maxTlasInstanceCount == 1 << 24)
        #expect(enabled.maxAccelerationStructuresPerShaderStage == 29)
        #expect(throws: GpuValidationError.self) { try GpuRayQuery.requireFeatures([], vertexReturn: true) }
        #expect(throws: GpuValidationError.self) { try GpuRayQuery.requireFeatures(rt, vertexReturn: true) }
        try GpuRayQuery.requireFeatures([.experimentalRayQuery, .experimentalRayHitVertexReturn], vertexReturn: true)
    }

    @Test func activeRayTypeMustMatchTheLayoutAndFeatureGate() throws {
        let key = MetalResourceBinding(group: 0, binding: 1)
        let resources: [GpuBindGroupLayoutEntry] = [
            .init(binding: 1, visibility: .compute, type: .accelerationStructure(vertexReturn: true)),
            .init(binding: 2, visibility: .compute, type: .texture())
        ]
        #expect(throws: GpuValidationError.self) {
            try MetalBindingLayout(groups: [resources], features: rt)
        }
        let layout = try MetalBindingLayout(groups: [resources], features: [rt, .experimentalRayHitVertexReturn])
        try layout.validateRayBinding(key, stage: .compute, vertexReturn: true)
        try layout.validateRayBinding(.init(group: 0, binding: 2), stage: .compute, vertexReturn: nil)
        for qualifier: Bool? in [false, nil] {
            #expect(throws: GpuValidationError.self) {
                try layout.validateRayBinding(key, stage: .compute, vertexReturn: qualifier)
            }
        }
        #expect(throws: GpuValidationError.self) {
            try layout.validateRayBinding(key, stage: .fragment, vertexReturn: true)
        }
        #expect(throws: GpuValidationError.self) {
            try layout.validateRayBinding(.init(group: 0, binding: 2), stage: .compute, vertexReturn: false)
        }
    }

    @Test func validatesCreationLimitsIndexPairsAndTransformFlags() throws {
        let limits = GpuRayQueryLimits(maxBlasPrimitiveCount: 6, maxBlasGeometryCount: 1,
                                       maxTlasInstanceCount: 4, maxAccelerationStructuresPerShaderStage: 1)
        try GpuRayQuery.validateBlas(features: rt, limits: limits, flags: [], sizes: .triangles([triangle]))
        try GpuRayQuery.validateBlas(features: rt, limits: limits, flags: [], sizes: .aabbs([box]))
        for sizes: GpuBlasGeometrySizes in [
            .triangles([triangle, triangle]), .triangles([.init(vertexCount: 7)]),
            .triangles([.init(vertexCount: 3, indexFormat: .uint16)]),
            .triangles([.init(vertexCount: 3, indexCount: 3)]),
            .triangles([.init(vertexFormat: .float32x2, vertexCount: 3)]),
            .triangles([.init(vertexCount: 3, indexFormat: .uint32, indexCount: 21)]),
            .aabbs([.init(primitiveCount: 7)]), .aabbs([box, box])
        ] {
            #expect(throws: GpuValidationError.self) {
                try GpuRayQuery.validateBlas(features: rt, limits: limits, flags: [], sizes: sizes)
            }
        }
        try GpuRayQuery.validateTlas(features: rt, limits: limits, flags: [.allowUpdate], maxInstances: 4)
        for (features, flags, count) in [
            (rt, GpuAccelerationStructureFlags.useTransform, UInt32(1)),
            (rt, [], 5), (rt, .allowRayHitVertexReturn, 1), ([], [], 1)
        ] {
            #expect(throws: GpuValidationError.self) {
                try GpuRayQuery.validateTlas(features: features, limits: limits, flags: flags, maxInstances: count)
            }
        }
    }

    @Test func checksTriangleSpansUsageAndTransforms() throws {
        func check(stride: UInt64 = 12, first: UInt32 = 0, usage: GpuBufferUsage = .blasInput,
                   flags: GpuAccelerationStructureFlags = .useTransform,
                   indexCount: UInt32 = 6, firstIndex: UInt32? = 0, transform: UInt64? = 16) throws -> GpuRayQuery.Triangles {
            var input = triangle
            input.indexCount = indexCount
            return try GpuRayQuery.triangles(created: triangle, build: input, flags: flags,
                                             vertexBuffer: .init(size: 72, usage: usage),
                                             firstVertex: first, vertexStride: stride,
                                             indexBuffer: .init(size: 24, usage: .blasInput), firstIndex: firstIndex,
                                             transformBuffer: .init(size: 64, usage: .blasInput), transformOffset: transform)
        }
        let geometry = try check()
        #expect(geometry.triangleCount == 2)
        #expect(geometry.vertexOffset == 0 && geometry.vertexStride == 12)
        #expect(geometry.indexOffset == 0 && geometry.indexFormat == .uint32)
        #expect(geometry.transformOffset == 16)
        for stride: UInt64 in [8, 14, .max - 3] {
            #expect(throws: GpuValidationError.self) { try check(stride: stride) }
        }
        #expect(throws: GpuValidationError.self) { try check(first: 1) }
        #expect(throws: GpuValidationError.self) { try check(usage: .vertex) }
        #expect(throws: GpuValidationError.self) { try check(flags: []) }
        #expect(throws: GpuValidationError.self) { try check(indexCount: 5) }
        #expect(throws: GpuValidationError.self) { try check(firstIndex: nil) }
        #expect(throws: GpuValidationError.self) { try check(firstIndex: 1) }
        #expect(throws: GpuValidationError.self) { try check(transform: 8) }
        #expect(throws: GpuValidationError.self) { try check(transform: 32) }
        #expect(throws: GpuValidationError.self) { try check(transform: nil) }
    }

    @Test func checksBoxInputAlignmentBoundsAndScratchOverflow() throws {
        let buffer = GpuRayBufferInfo(size: 64, usage: .blasInput)
        let a = try GpuRayQuery.boxes(created: box, build: box, buffer: buffer, offset: 8)
        #expect(a.primitiveCount == 2 && a.byteOffset == 8 && a.stride == 24)
        for (stride, offset) in [(UInt64(16), UInt32(0)), (28, 0), (24, 4), (24, 24), (.max - 7, 0)] {
            #expect(throws: GpuValidationError.self) {
                try GpuRayQuery.boxes(created: box, build: box, buffer: buffer, stride: stride, offset: offset)
            }
        }
        #expect(throws: GpuValidationError.self) {
            try GpuRayQuery.boxes(created: box, build: box, buffer: .init(size: 64, usage: .storage))
        }
        #expect(GpuRayQuery.alignScratchSize(0) == 0)
        #expect(GpuRayQuery.alignScratchSize(1) == 256)
        #expect(GpuRayQuery.alignScratchSize(256) == 256)
        #expect(GpuRayQuery.alignScratchSize(257) == 512)
        #expect(GpuRayQuery.alignScratchSize(.max) == nil)
    }

    @Test func refitRequiresMatchingShapeOrOrderedBottomLevelIds() {
        let shape: GpuBlasGeometrySizes = .triangles([triangle])
        #expect(GpuRayQuery.canRefitBlas(flags: .allowUpdate, mode: .preferUpdate, previous: shape, next: shape))
        #expect(!GpuRayQuery.canRefitBlas(flags: [], mode: .preferUpdate, previous: shape, next: shape))
        #expect(!GpuRayQuery.canRefitBlas(flags: .allowUpdate, mode: .build, previous: shape, next: shape))
        #expect(!GpuRayQuery.canRefitBlas(flags: .allowUpdate, mode: .preferUpdate, previous: shape, next: .aabbs([box])))
        #expect(GpuRayQuery.canRefitTlas(flags: .allowUpdate, mode: .preferUpdate, previous: [2, 3], next: [2, 3]))
        #expect(!GpuRayQuery.canRefitTlas(flags: .allowUpdate, mode: .preferUpdate, previous: [2, 3], next: [3, 2]))
        #expect(!GpuRayQuery.canRefitTlas(flags: .allowUpdate, mode: .preferUpdate, previous: [], next: []))
    }

    @Test func indirectInstanceIsTightlyPackedInMetalColumnOrder() throws {
        let transform = GpuRayTransform(x: .init(1, 2, 3, 4), y: .init(5, 6, 7, 8), z: .init(9, 10, 11, 12))
        let bytes = try transform.instanceDescriptor(mask: 0x3f, customData: 0x123456, resourceID: 0x1234_5678_aabb_ccdd)
        #expect(bytes.count == 72)
        let words = bytes.withUnsafeBytes { ptr in
            (0..<18).map { ptr.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self) }
        }
        #expect(words.prefix(12).map(Float.init(bitPattern:)) == [1, 5, 9, 2, 6, 10, 3, 7, 11, 4, 8, 12])
        #expect(Array(words.suffix(6)) == [0, 0x3f, 0, 0x123456, 0xaabb_ccdd, 0x1234_5678])
        #expect(throws: GpuValidationError.self) {
            try transform.instanceDescriptor(mask: 1, customData: 1 << 24, resourceID: 1)
        }
        #expect(throws: GpuValidationError.self) {
            try GpuRayQuery.validateInstance(customData: 0, count: 2, maximum: 1)
        }
    }
}
