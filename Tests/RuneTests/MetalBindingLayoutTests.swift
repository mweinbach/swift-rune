import Testing
@testable import Rune

@Suite("Metal stage binding layout")
struct MetalBindingLayoutTests {
    private typealias Entry = GpuBindGroupLayoutEntry
    private let limits = GpuBindingArrayLimits(maxElementsPerShaderStage: 32, maxSamplerElementsPerShaderStage: 8)

    @Test func stagesAllocateIndependentlyInBindingOrderAndPreserveSparseGroups() throws {
        let a = Entry(binding: 7, visibility: .vertexFragment, type: .sampler())
        let b = Entry(binding: 1, visibility: .vertexFragment, type: .texture())
        let c = Entry(binding: 4, visibility: [.fragment, .compute], type: .texture(), count: 5)
        let d = Entry(binding: 3, visibility: .fragment, type: .externalTexture)
        let e = Entry(binding: 0, visibility: .vertex, type: .buffer(type: .uniform))
        let f = Entry(binding: 2, visibility: [.vertex, .compute], type: .buffer(type: .storage(readOnly: false)))
        let g = Entry(binding: 5, visibility: .compute, type: .buffer(type: .storage(readOnly: true)), count: 7)
        let layout = try MetalBindingLayout(groups: [[a, b, c], [], [d, e, f, g]], features: .metal,
                                            limits: limits, immediateSize: 16)
        #expect(layout.groups.map { $0.map(\.binding) } == [[1, 4, 7], [], [0, 2, 3, 5]])
        #expect(layout.entry(group: 0, binding: 7) == a)
        #expect(layout.entry(group: 1, binding: 7) == nil)
        #expect(layout.entry(group: .max, binding: 0) == nil)
        #expect(layout.entry(group: 0, binding: 5) == nil)
        #expect(layout.hasBindingArrays)
        #expect(layout.storageArrayLengths == [.init(group: 2, binding: 5): 7])
        let vertex = layout[.vertex]
        #expect(vertex.immediatesBuffer == 0)
        #expect(vertex.bases[1] == vertex.bases[2])
        #expect(vertex.target(group: 0, binding: 1) == .texture(0, mutable: false))
        #expect(vertex.target(group: 0, binding: 7) == .sampler(0))
        #expect(vertex.target(group: 0, binding: 4) == nil)
        #expect(vertex.target(group: 2, binding: 0) == .buffer(1, mutable: false))
        #expect(vertex.target(group: 2, binding: 2) == .buffer(2, mutable: true))
        #expect(vertex.sizesBuffer == 3)
        #expect(layout.fragment.target(group: 0, binding: 4) == .argumentBuffer(1))
        #expect(layout.fragment.target(group: 2, binding: 3) == .externalTexture(planes: [1, 2, 3], parameters: 2))
        #expect(layout.fragment.sizesBuffer == nil)
        #expect(layout.compute.target(group: 2, binding: 5) == .argumentBuffer(3))
        #expect(layout.compute.sizesBuffer == 4)
    }

    @Test func shaderUseMustMatchArrayShapeVisibilityAndIndexingFeatures() throws {
        let a = Entry(binding: 3, visibility: .fragment, type: .texture(), count: 8)
        let b = Entry(binding: 4, visibility: .compute, type: .storageTexture(access: .readWrite, format: .rgba8Unorm), count: 4)
        let c = Entry(binding: 1, visibility: .compute, type: .buffer(type: .uniform), count: 4)
        let key = MetalResourceBinding(group: 0, binding: 3)
        let base = try MetalBindingLayout(groups: [[a]], features: .textureBindingArray, limits: limits)
        try base.validateShaderBinding(key, stage: .fragment, isArray: true)
        #expect(throws: GpuValidationError.self) {
            try base.validateShaderBinding(key, stage: .fragment, isArray: false)
        }
        #expect(throws: GpuValidationError.self) {
            try base.validateShaderBinding(key, stage: .vertex, isArray: true)
        }
        #expect(throws: GpuValidationError.self) {
            try base.validateShaderBinding(key, stage: .fragment, isArray: true, nonUniformIndex: true)
        }
        let all = try MetalBindingLayout(groups: [[a, b, c]], features: .metal, limits: limits)
        try all.validateShaderBinding(key, stage: .fragment, isArray: true, nonUniformIndex: true)
        try all.validateShaderBinding(.init(group: 0, binding: 4), stage: .compute, isArray: true, nonUniformIndex: true)
        #expect(throws: GpuValidationError.self) {
            try all.validateShaderBinding(.init(group: 0, binding: 1), stage: .compute, isArray: true, nonUniformIndex: true)
        }
    }

    @Test func invalidFeaturesLimitsAndOverflowAreRejectedBeforeEncoding() throws {
        let ray = Entry(binding: 7, visibility: .compute, type: .accelerationStructure())
        let vertexReturn = Entry(binding: 8, visibility: .vertex, type: .accelerationStructure(vertexReturn: true))
        #expect(throws: GpuValidationError.self) { try MetalBindingLayout(groups: [[ray]], features: []) }
        #expect(throws: GpuValidationError.self) { try MetalBindingLayout(groups: [[vertexReturn]], features: .metal) }
        #expect(throws: GpuValidationError.self) {
            try MetalBindingLayout(groups: [[ray], [ray]], features: .metal, maxAccelerationStructuresPerStage: 1)
        }
        let live = try MetalBindingLayout(groups: [[ray, vertexReturn]], features: [.metal, .experimentalRayHitVertexReturn])
        #expect(live.compute.target(group: 0, binding: 7) == .accelerationStructure(0))
        #expect(live.vertex.target(group: 0, binding: 8) == .accelerationStructure(0))
        #expect(throws: GpuValidationError.self) {
            try MetalBindingLayout(groups: Array(repeating: [], count: 9), features: .metal)
        }
        #expect(throws: GpuValidationError.self) { try MetalBindingLayout(groups: [], features: .metal, immediateSize: 4_097) }
        for type: GpuBindingType in [.texture(), .sampler(), .buffer(type: .uniform), .externalTexture] {
            let entries = (0..<256).map { Entry(binding: UInt32($0), visibility: .fragment, type: type) }
            #expect(throws: GpuValidationError.self) { try MetalBindingLayout(groups: [entries], features: .metal) }
        }
    }

    @Test func dynamicOffsetsAndSizesSpillAndReuseWithoutStaleWords() {
        var words = MetalBindingWords()
        for count in [0, 4, 16, 17, 1025, 3, 17, 0] {
            let sample = (0..<count).map { UInt32($0 + count) }
            words.replace(with: sample)
            #expect(words.matches(sample))
            #expect(words.withBytes { $0.count } == count * 4)
            if count > 0 { #expect(words[count - 1] == UInt32(count * 2 - 1)) }
            words.removeAll()
            for item in sample { words.append(item) }
            #expect(words.matches(sample))
            #expect(!words.matches(sample + [1]))
            let loaded = words.withBytes { Array($0.bindMemory(to: UInt32.self)) }
            #expect(loaded == sample)
        }
    }

    @Test func topEightSlotsTrackTheCorrectVertexBuffers() {
        #expect(MetalVertexBindings.slot(for: -1) == nil)
        #expect(MetalVertexBindings.slot(for: 31) == nil)
        #expect(MetalVertexBindings.clobberMask(at: 31) == 0)
        #expect(MetalVertexBindings.clobberMask(at: 22) == 0)
        for index in 0..<8 {
            #expect(MetalVertexBindings.slot(for: index) == 30 - index)
            #expect(MetalVertexBindings.clobberMask(at: 30 - index) == 1 << index)
        }
    }
}
