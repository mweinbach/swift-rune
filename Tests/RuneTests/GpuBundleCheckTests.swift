import Testing
@testable import Rune

@Suite("Metal render bundle validation")
struct GpuBundleCheckTests {
    let samples = MetalSampleCounts(x2: true, x4: true, x8: true)

    private func check(_ context: GpuPassContext, colors: UInt32 = 8, bytes: UInt32 = 64,
                       features: GpuRequiredFeatures = .metal) throws {
        var limits = GpuDeviceLimits.defaults
        limits.maxColorAttachments = colors
        limits.maxColorAttachmentBytesPerSample = bytes
        try context.validateBundle(limits: limits, features: features, samples: samples)
    }

    @Test func acceptsSparseMrtMsaaAndIndependentAspects() throws {
        let colors = GpuPassContext(colorFormats: [.bgra8UnormSrgb, nil, .rgba16Float], sampleCount: 4)
        try check(colors)
        #expect(colors.colorFormats == [.bgra8UnormSrgb, nil, .rgba16Float])
        #expect(colors.depthReadOnly && colors.stencilReadOnly)
        let stencil = GpuPassContext(colorFormats: [], depthStencil: .stencil8)
        try check(stencil)
        #expect(stencil.depthReadOnly && !stencil.stencilReadOnly)
        let depth = GpuPassContext(colorFormats: [], depthStencil: .depth32Float)
        try check(depth)
        #expect(!depth.depthReadOnly && depth.stencilReadOnly)
        let mixed = GpuPassContext(colorFormats: [.rgba8Unorm], depthStencil: .depth24PlusStencil8, depthReadOnly: true)
        try check(mixed)
        #expect(mixed.depthReadOnly && !mixed.stencilReadOnly)
    }

    @Test func rejectsUnsupportedAttachmentsSamplesAndFeatures() {
        for context in [
            GpuPassContext(colorFormats: []),
            .init(colorFormats: [nil, nil]),
            .init(colorFormats: Array(repeating: .rgba8Unorm, count: 9)),
            .init(colorFormats: Array(repeating: .rgba32Float, count: 5)),
            .init(colorFormats: [.depth32Float]), .init(colorFormats: [.rgb9e5Ufloat]),
            .init(colorFormats: [.bc1RgbaUnorm]), .init(colorFormats: [], depthStencil: .rgba8Unorm),
            .init(colorFormats: [.r8Unorm], sampleCount: 0),
            .init(colorFormats: [.r8Unorm], sampleCount: 16),
            .init(colorFormats: [.r8Unorm], multiview: 2)
        ] {
            #expect(throws: GpuValidationError.self) { try check(context) }
        }
        #expect(throws: GpuValidationError.self) {
            try check(.init(colorFormats: [.rgba8Unorm, nil, nil, nil, nil]), colors: 4)
        }
        #expect(throws: GpuValidationError.self) {
            try check(.init(colorFormats: [.rg11b10Ufloat]), features: [])
        }
        #expect(throws: GpuValidationError.self) {
            try GpuPassContext(colorFormats: [.rgba8Unorm], sampleCount: 2)
                .validateBundle(features: .metal, samples: .init(x4: true))
        }
        #expect(throws: GpuValidationError.self) {
            try GpuPassContext(colorFormats: [], depthStencil: .depth32Float, sampleCount: 4)
                .validateBundle(features: .metal, samples: .init(x2: true))
        }
    }

    @Test func byteCostIncludesAlignmentAndPackedColorStorage() throws {
        #expect(GpuTextureFormat.rgba8Unorm.targetPixelByteCost == 8)
        #expect(GpuTextureFormat.rgba8Uint.targetPixelByteCost == 4)
        #expect(GpuTextureFormat.rgb10a2Unorm.targetPixelByteCost == 8)
        #expect(GpuTextureFormat.rgba32Float.targetPixelByteCost == 16)
        #expect(GpuTextureFormat.stencil8.targetPixelByteCost == nil)
        let aligned = GpuPassContext(colorFormats: [.r8Unorm, .r32Float])
        #expect(throws: GpuValidationError.self) { try check(aligned, bytes: 7) }
        try check(aligned, bytes: 8)
    }

    @Test func targetsAndReadOnlyPermissionsAreDirectional() throws {
        let base = GpuPassContext(colorFormats: [.bgra8Unorm], depthStencil: .depth24PlusStencil8)
        let locked = GpuPassContext(colorFormats: [.bgra8Unorm], depthStencil: .depth24PlusStencil8,
                                    depthReadOnly: true, stencilReadOnly: true)
        try base.checkBundle(locked)
        #expect(throws: GpuValidationError.self) { try locked.checkBundle(base) }
        try locked.checkPipeline(base, writesDepth: false, writesStencil: false)
        #expect(throws: GpuValidationError.self) {
            try locked.checkPipeline(base, writesDepth: true, writesStencil: false)
        }
        #expect(throws: GpuValidationError.self) {
            try locked.checkPipeline(base, writesDepth: false, writesStencil: true)
        }
        for mismatch in [
            GpuPassContext(colorFormats: [.bgra8Unorm, nil], depthStencil: .depth24PlusStencil8),
            .init(colorFormats: [.bgra8Unorm], depthStencil: .depth32Float),
            .init(colorFormats: [.bgra8Unorm], depthStencil: .depth24PlusStencil8, sampleCount: 2),
            .init(colorFormats: [.bgra8Unorm], depthStencil: .depth24PlusStencil8, multiview: 2)
        ] {
            #expect(throws: GpuValidationError.self) { try base.checkBundle(mismatch) }
            #expect(throws: GpuValidationError.self) {
                try base.checkPipeline(mismatch, writesDepth: false, writesStencil: false)
            }
        }
    }

    @Test func indexAndVertexRangesAndImmediatesAreCheckedBeforeEncoding() throws {
        #expect(try GpuBundleCheck.indexBuffer(usage: .index, format: .uint16, offset: 2, bufferSize: 11) == 4)
        #expect(try GpuBundleCheck.indexBuffer(usage: .index, format: .uint32, offset: 4, size: 8, bufferSize: 16) == 2)
        for (usage, offset, size) in [(GpuBufferUsage.index, UInt64(1), UInt64(4)), (.vertex, 0, 4),
                                      (.index, 32, 4), (.index, 4, 13), (.index, 4, UInt64.max)] {
            #expect(throws: GpuValidationError.self) {
                try GpuBundleCheck.indexBuffer(usage: usage, format: .uint32, offset: offset, size: size, bufferSize: 16)
            }
        }
        try GpuBundleCheck.indexedDrawRange(2..<4, limit: 4)
        try GpuBundleCheck.indexedDrawRange(4..<4, limit: 4)
        #expect(throws: GpuValidationError.self) { try GpuBundleCheck.indexedDrawRange(5..<5, limit: 4) }
        try GpuBundleCheck.vertexBuffer(usage: .vertex, offset: 4, size: 12, bufferSize: 16)
        #expect(throws: GpuValidationError.self) {
            try GpuBundleCheck.vertexBuffer(usage: .vertex, offset: 2, bufferSize: 16)
        }
        #expect(throws: GpuValidationError.self) {
            try GpuBundleCheck.vertexBuffer(usage: .vertex, offset: 4, size: .max, bufferSize: .max)
        }
        try GpuBundleCheck.immediates(offset: 4, length: 12, layoutSize: 16, maximum: 16)
        for (offset, count) in [(UInt32(2), 4), (4, 5), (12, 8), (.max - 3, 8), (0, Int.max)] {
            #expect(throws: GpuValidationError.self) {
                try GpuBundleCheck.immediates(offset: offset, length: count, layoutSize: 16, maximum: 32)
            }
        }
    }
}
