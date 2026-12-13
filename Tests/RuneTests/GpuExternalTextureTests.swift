import Testing
@testable import Rune

@Suite("GPU external texture ABI and validation")
struct GpuExternalTextureTests {
    private typealias Check = GpuExternalTexture
    private typealias Plane = GpuExternalTexture.Plane
    private func word(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        bytes.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }

    @Test func packsColumnMajorParametersAndAlignedGamutColumns() throws {
        let descriptor = try ExternalTextureDescriptor(
            width: 1920, height: 1080, format: .nv12, label: "video",
            yuvConversionMatrix: [1.164, 1.164, 1.164, 0, 0, -0.213, 2.112, 0,
                                  1.793, -0.533, 0, 0, -0.969, 0.300, -1.129, 1],
            gamutConversionMatrix: [0.822, 0.033, 0.017, 0.177, 0.966, 0.072, 0.001, 0.001, 0.911],
            srcTransferFunction: .init(a: 1.099, b: 0.018, g: 2.222, k: 4.5),
            dstTransferFunction: .srgb,
            sampleTransform: [0.5, 0, 0, -0.5, 0.25, 0.75],
            loadTransform: [1, 0, 0, -1, 0, 1079]
        )
        let bytes = descriptor.gpuParameterBytes()
        try #require(bytes.count == 208)
        let gamut: [Float] = [0.822, 0.033, 0.017, 0, 0.177, 0.966, 0.072, 0, 0.001, 0.001, 0.911, 0]
        let transfers: [Float] = [1.099, 0.018, 2.222, 4.5, 1.055, 0.0031308, 2.4, 12.92]
        let expected = descriptor.yuvConversionMatrix + gamut + transfers
            + descriptor.sampleTransform + descriptor.loadTransform
        for (index, value) in expected.enumerated() {
            #expect(word(bytes, index * 4) == value.bitPattern)
        }
        #expect(Array(bytes[192...]) == [128, 7, 0, 0, 56, 4, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0])
    }

    @Test func directViewsUseIdentityAndZeroExtentSentinel() throws {
        let view = try ExternalTextureDescriptor(width: 0, height: 0, format: .rgba)
        let bytes = view.gpuParameterBytes()
        try #require(bytes.count == Check.parameterBytes)
        for offset in stride(from: 0, to: 112, by: 4) {
            let diagonal = [0, 20, 40, 60, 64, 84, 104].contains(offset)
            #expect(word(bytes, offset) == (diagonal ? Float(1).bitPattern : 0))
        }
        for offset in stride(from: 112, to: 144, by: 4) {
            #expect(word(bytes, offset) == Float(1).bitPattern)
        }
        for offset in [144, 168] {
            let transform = (0..<6).map { Float(bitPattern: word(bytes, offset + $0 * 4)) }
            #expect(transform == [1, 0, 0, 1, 0, 0])
        }
        #expect(word(bytes, 192) == 0 && word(bytes, 196) == 0)
        #expect(word(bytes, 200) == 1 && word(bytes, 204) == 0)
        let planar = try ExternalTextureDescriptor(width: 16, height: 16, format: .yu12)
        #expect(word(planar.gpuParameterBytes(), 200) == 3)
        #expect(throws: GpuValidationError.self) {
            try ExternalTextureDescriptor(width: 1, height: 1, format: .rgba, sampleTransform: [0])
        }
    }

    @Test func acceptedPlaneSetsIncludeP010AndPlanarYUV() throws {
        func validate(_ format: ExternalTextureFormat, _ planes: [GpuTextureFormat]) throws {
            let descriptor = try ExternalTextureDescriptor(width: 64, height: 32, format: format)
            try Check.validate(descriptor, planes: planes.map { Plane(format: $0) }, features: .externalTexture)
        }
        try validate(.rgba, [.rgba8Unorm])
        try validate(.rgba, [.bgra8Unorm])
        try validate(.rgba, [.rgba16Float])
        try validate(.nv12, [.r8Unorm, .rg8Unorm])
        try validate(.nv12, [.r16Unorm, .rg16Unorm])
        try validate(.yu12, [.r8Unorm, .r8Unorm, .r8Unorm])
        #expect(ExternalTextureFormat.rgba.expectedComponents(plane: 0) == 4)
        #expect(ExternalTextureFormat.rgba.expectedComponents(plane: 1) == nil)
        #expect(ExternalTextureFormat.nv12.expectedComponents(plane: 0) == 1)
        #expect(ExternalTextureFormat.nv12.expectedComponents(plane: 1) == 2)
        #expect(ExternalTextureFormat.nv12.expectedComponents(plane: 2) == nil)
        #expect(ExternalTextureFormat.yu12.expectedComponents(plane: 2) == 1)
        #expect(ExternalTextureFormat.yu12.expectedComponents(plane: 3) == nil)
    }

    @Test func planeValidationRequiresDeviceFeatureAndFilterableFloats() throws {
        let rgba = try ExternalTextureDescriptor(width: 12, height: 4, format: .rgba)
        let valid = Plane(format: .rgba8Unorm)
        for features: GpuRequiredFeatures in [[], .clearTexture] {
            #expect(throws: GpuValidationError.self) {
                try Check.validate(rgba, planes: [valid], features: features)
            }
        }
        let invalid: [[Plane]] = [
            [], [valid, valid], [.init(format: .rgba8Unorm, sampleCount: 2)],
            [.init(format: .rgba8Unorm, usage: .copyDst)], [.init(format: .rgba8Unorm, dimension: .d2Array)],
            [.init(format: .depth32Float)], [.init(format: .depth32FloatStencil8)],
            [.init(format: .rgba8Unorm, aspect: .stencilOnly)], [.init(format: .rgba8Uint)],
            [.init(format: .rgba32Float)], [.init(format: .rg8Unorm)], [.init(format: .r16Unorm)]
        ]
        for planes in invalid {
            #expect(throws: GpuValidationError.self) {
                try Check.validate(rgba, planes: planes, features: .externalTexture)
            }
        }
        try Check.validate(rgba, planes: [.init(format: .rgba32Float)], features: [.externalTexture, .float32Filterable])
        let nv12 = try ExternalTextureDescriptor(width: 12, height: 4, format: .nv12)
        #expect(throws: GpuValidationError.self) {
            try Check.validate(nv12, planes: [.init(format: .r8Unorm), valid], features: .externalTexture)
        }
    }

    @Test func directViewsRestrictFormatsSamplesMipsAndDimensions() throws {
        for format: GpuTextureFormat in [.bgra8Unorm, .rgba8Unorm, .rgba16Float] {
            try Check.validateTextureView(.init(format: format), binding: 0)
        }
        let invalid: [Plane] = [
            .init(format: .bgra8UnormSrgb), .init(format: .rgba8UnormSrgb), .init(format: .r8Unorm),
            .init(format: .rgba8Unorm, dimension: .cube), .init(format: .rgba8Unorm, sampleCount: 4),
            .init(format: .rgba8Unorm, mipLevelCount: 2), .init(format: .rgba8Unorm, usage: .storageBinding)
        ]
        for plane in invalid {
            #expect(throws: GpuValidationError.self) { try Check.validateTextureView(plane, binding: 4) }
        }
    }

    @Test func layoutRequiresExternalFeatureAndASingleBinding() throws {
        var entry = GpuBindGroupLayoutEntry(binding: 4, visibility: .fragment, type: .externalTexture)
        #expect(throws: GpuValidationError.self) { try Check.validateLayoutEntry(entry, features: []) }
        try Check.validateLayoutEntry(entry, features: .externalTexture)
        entry.count = 1
        #expect(throws: GpuValidationError.self) { try Check.validateLayoutEntry(entry, features: .metal) }
        entry.type = .texture()
        try Check.validateLayoutEntry(entry, features: [])
    }

    @Test func expandedSlotsReserveThreePlanesAndOneParameterBuffer() throws {
        #expect(Check.expandedPlaneIndices(0) == nil)
        #expect(Check.expandedPlaneIndices(1) == SIMD3(0, 0, 0))
        #expect(Check.expandedPlaneIndices(2) == SIMD3(0, 1, 0))
        #expect(Check.expandedPlaneIndices(3) == SIMD3(0, 1, 2))
        #expect(Check.expandedPlaneIndices(4) == nil)
        let last = try #require(Check.Slots(textures: 252, buffers: 254))
        #expect(last.planes == SIMD3(252, 253, 254))
        #expect(last.parameters == 254 && last.nextTextures == 255 && last.nextBuffers == 255)
        #expect(Check.Slots(textures: 253, buffers: 0) == nil)
        #expect(Check.Slots(textures: 0, buffers: 255) == nil)
    }
}
