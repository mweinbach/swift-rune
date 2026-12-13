import Testing
@testable import Rune

@Suite("GPU binding arrays")
struct GpuBindingArrayTests {
    private typealias ArrayCheck = GpuBindingArrays
    private typealias Entry = GpuBindGroupLayoutEntry
    private typealias Feature = GpuRequiredFeatures
    private let limits = GpuBindingArrayLimits(maxElementsPerShaderStage: 12, maxSamplerElementsPerShaderStage: 4)

    private func expectError(_ fragment: String, _ body: () throws -> Void) {
        do {
            try body()
            Issue.record("Expected a binding failure containing \(fragment)")
        } catch let error as GpuValidationError {
            #expect(error.message.contains(fragment))
        } catch {
            Issue.record("Unexpected validation error \(error)")
        }
    }

    @Test func featuresRequireTierTwoAndSufficientCompilerAndDeviceFamilies() {
        let arrays = ArrayCheck.metalFeatures
        #expect(ArrayCheck.minimumTextureMSL == MetalShaderVersion(3, 0))
        #expect(ArrayCheck.minimumBufferMSL == MetalShaderVersion(2, 0))
        #expect(Feature.metal.contains(arrays))
        var caps = MetalCapabilities()
        caps.mslVersion = .init(4, 0)
        caps.metal3 = true
        #expect(caps.features.intersection(arrays).isEmpty)
        caps.argumentBuffersTier2 = true
        #expect(caps.features.contains(arrays))
        caps.mslVersion = .init(1, 2)
        #expect(caps.features.intersection(arrays).isEmpty)
        caps.mslVersion = .init(2, 4)
        #expect(caps.features.intersection(arrays) == .bufferBindingArray)
        caps.metal3 = false
        caps.mslVersion = .init(3, 0)
        #expect(caps.features.intersection(arrays) == .bufferBindingArray)
        caps.apple3 = true
        #expect(caps.features.intersection(arrays) == arrays.subtracting(.storageResourceBindingArray))
        caps.apple3 = false
        caps.mac2 = true
        #expect(caps.features.intersection(arrays) == arrays)
    }

    @Test func hardwareElementAndSamplerLimits() {
        var capabilities = MetalCapabilities()
        func check(_ elements: UInt32, _ samplers: UInt32) {
            let expected = GpuBindingArrayLimits(maxElementsPerShaderStage: elements,
                                                 maxSamplerElementsPerShaderStage: samplers)
            #expect(GpuBindingArrayLimits(capabilities) == expected)
        }
        check(31, 16)
        capabilities.apple4 = true
        check(96, 16)
        capabilities.argumentBuffersTier2 = true
        check(1_000_000, 16)
        capabilities.apple6 = true
        check(1_000_000, 128)
        capabilities.mac2 = true
        check(1_000_000, 1_024)
        capabilities.apple9 = true
        check(1_000_000, 500_000)
    }

    @Test func requiredFeaturesAndUnsupportedResources() throws {
        func required(_ type: GpuBindingType) throws -> Feature {
            try ArrayCheck.requiredFeatures(for: type, binding: 7)
        }
        #expect(try required(.texture()) == .textureBindingArray)
        #expect(try required(.sampler(.comparison)) == .textureBindingArray)
        #expect(try required(.storageTexture(access: .readWrite, format: .r32Uint))
                == [.textureBindingArray, .storageResourceBindingArray])
        #expect(try required(.buffer(type: .uniform)) == .bufferBindingArray)
        #expect(try required(.buffer(type: .storage(readOnly: true)))
                == [.bufferBindingArray, .storageResourceBindingArray])
        for type: GpuBufferBindingType in [.uniform, .storage(readOnly: false)] {
            expectError("dynamic offsets") {
                _ = try required(.buffer(type: type, hasDynamicOffset: true))
            }
        }
        expectError("binding 7 arrays of external textures") { _ = try required(.externalTexture) }
        expectError("acceleration structures") { _ = try required(.accelerationStructure()) }
    }

    @Test func layoutCountsByStageAndAcrossGroups() throws {
        let tex = Entry(binding: 0, visibility: .vertexFragment, type: .texture(), count: 8)
        let sampler = Entry(binding: 1, visibility: .vertex, type: .sampler(), count: 4)
        let scalar = Entry(binding: 2, visibility: .vertexFragment, type: .buffer(type: .uniform))
        let compute = Entry(binding: 3, visibility: .compute, type: .texture(), count: 12)
        let extra = Entry(binding: 4, visibility: .vertex, type: .texture(), count: 1)
        func validate(_ entries: [Entry], features: Feature = .metal) throws {
            try ArrayCheck.validateLayoutEntries(entries, features: features, limits: limits)
        }
        try validate([compute, tex, scalar, sampler])
        try validate([scalar], features: [])
        expectError("duplicate") { try validate([tex, tex], features: []) }
        expectError("TEXTURE_BINDING_ARRAY") { try validate([tex], features: .bufferBindingArray) }
        expectError("vertex stage binding array elements (13)") { try validate([tex, sampler, extra]) }
        expectError("vertex stage binding array elements (13)") {
            try ArrayCheck.validatePipelineLayoutEntries([[tex, sampler], [extra]], limits: limits)
        }
        expectError("sampler binding array elements (8)") {
            try ArrayCheck.validatePipelineLayoutEntries([[sampler], [sampler]], limits: limits)
        }
        for dimension: GpuTextureViewDimension in [.cube, .cubeArray] {
            var storage = compute
            storage.type = .storageTexture(access: .writeOnly, format: .rgba8Unorm, viewDimension: dimension)
            expectError("STORAGE_RESOURCE_BINDING_ARRAY") { try validate([storage], features: .textureBindingArray) }
            expectError("cannot use") { try validate([storage]) }
        }
        var invalid = sampler
        invalid.count = 0
        expectError("invalid argument buffer element count") { try validate([invalid]) }
        var huge = sampler
        huge.type = .texture()
        huge.count = .max
        expectError("4294967296") {
            try ArrayCheck.validatePipelineLayoutEntries([[huge], [extra]], limits: .init(maxElementsPerShaderStage: .max))
        }
    }

    @Test func arrayLengthsRequirePartialFeatureAndAtLeastOneElement() throws {
        var entry = Entry(binding: 1, visibility: .fragment, type: .sampler(), count: 4)
        func length(_ actual: Int, _ features: Feature = []) throws {
            try ArrayCheck.validateArrayBindingLength(actual, entry: entry, features: features)
        }
        try length(4)
        try length(1, .partiallyBoundBindingArray)
        expectError("PARTIALLY_BOUND_BINDING_ARRAY") { try length(1) }
        expectError("at least one") { try length(0, .partiallyBoundBindingArray) }
        expectError("exceeding layout count 4") { try length(5, .partiallyBoundBindingArray) }
        expectError("single resource") { try ArrayCheck.validateSingleBindingExpected(entry) }
        entry.count = nil
        try ArrayCheck.validateSingleBindingExpected(entry)
        expectError("expects a single resource") { try length(1) }
    }

    @Test func textureElementsValidateUsageDimensionsAndStorageFormat() throws {
        var entry = Entry(binding: 8, visibility: .compute, type: .texture(), count: 2)
        func texture(_ format: GpuTextureFormat = .rgba8Unorm, aspect: GpuTextureAspect = .all,
                     dimension: GpuTextureViewDimension = .d2, samples: UInt32 = 1,
                     usage: GpuTextureUsage = .textureBinding) throws {
            let info = GpuTextureArrayElement(format: format, aspect: aspect, dimension: dimension,
                                              sampleCount: samples, usage: usage)
            try ArrayCheck.validateTextureArrayElement(info, entry: entry, index: 1)
        }
        try texture()
        expectError("binding 8[1] texture lacks TEXTURE_BINDING") { try texture(usage: []) }
        expectError("dimension") { try texture(dimension: .cube) }
        expectError("combined depth-stencil") { try texture(.depth32FloatStencil8) }
        try texture(.depth32FloatStencil8, aspect: .depthOnly)
        try texture(.depth32FloatStencil8, aspect: .stencilOnly)
        expectError("multisampled=false") { try texture(samples: 4) }
        entry.type = .texture(multisampled: true)
        try texture(samples: 4)
        expectError("multisampled=true") { try texture() }
        entry.type = .storageTexture(access: .readOnly, format: .rgba8Unorm)
        try texture(usage: .storageBinding)
        expectError("STORAGE_BINDING") { try texture() }
        expectError("dimension") { try texture(dimension: .d3, usage: .storageBinding) }
        expectError("storage format") { try texture(.r8Unorm, usage: .storageBinding) }
        expectError("multisampled") { try texture(samples: 2, usage: .storageBinding) }
        entry.type = .sampler()
        expectError("texture arrays") { try texture() }
    }

    @Test func bufferRangesRespectUsagesMinSizeAndIntegerOverflow() throws {
        var entry = Entry(binding: 6, visibility: .compute,
                          type: .buffer(type: .storage(readOnly: false), minBindingSize: 32), count: 2)
        @discardableResult func buffer(_ offset: UInt64, _ size: UInt64? = nil,
                                       _ usage: GpuBufferUsage = .storage) throws -> UInt64 {
            try ArrayCheck.validateBufferArrayElement(.init(size: 128, usage: usage), offset: offset,
                                                       size: size, entry: entry, index: 0)
        }
        #expect(try buffer(96) == 32)
        #expect(try buffer(0, 64) == 64)
        expectError("binding 6[0] buffer lacks STORAGE") { try buffer(0, nil, .uniform) }
        expectError("non-zero") { try buffer(128) }
        expectError("min_binding_size 32") { try buffer(100) }
        expectError("offset 129 exceeds") { try buffer(129) }
        expectError("range 96..129") { try buffer(96, 33) }
        expectError("overflows u64") { try buffer(1, .max) }
        entry.type = .buffer(type: .uniform)
        expectError("UNIFORM") { try buffer(0) }
        #expect(try buffer(0, nil, .uniform) == 128)
        entry.type = .sampler()
        expectError("buffer arrays") { try buffer(0) }
    }

    @Test func argumentBytesAndRuntimeSizedShaderCounts() {
        #expect(ArrayCheck.argumentEntryBytes == 8)
        #expect(ArrayCheck.argumentBufferByteLength(0) == nil)
        #expect(ArrayCheck.argumentBufferByteLength(3) == 24)
        #expect(ArrayCheck.argumentBufferByteLength(Int.max / 8 + 1) == nil)
        #expect(ArrayCheck.shaderArrayCount(fromShader: 0, fromLayout: 0) == 1)
        #expect(ArrayCheck.shaderArrayCount(fromShader: 4, fromLayout: 7) == 7)
        #expect(ArrayCheck.shaderArrayCount(fromShader: 8, fromLayout: 3) == 8)
    }
}
