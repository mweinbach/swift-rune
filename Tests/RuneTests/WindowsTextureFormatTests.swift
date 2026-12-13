import Testing
@testable import Rune

@Suite("D3D11 and D3D12 shared texture validation")
struct WindowsTextureFormatTests {
    @Test func dxgiFormatsAndRangeToggle() throws {
        let cases: [(Int32, String, SurfacePixelFormat, SurfacePixelFormat, SurfaceTransfer, [WindowsTextureFormat.Plane])] = [
            (10, "RGBA16F", .rgba16Float, .rgba16Float, .linear, [.rgba16Float]),
            (87, "BGRA8", .bgra, .bgra, .srgb, [.bgra8Unorm]),
            (103, "NV12", .nv12Video, .nv12Full, .bt709, [.r8Unorm, .rg8Unorm]),
            (104, "P010", .p010Video, .p010Full, .bt709, [.r16Unorm, .rg16Unorm])
        ]
        for (dxgi, name, video, full, transfer, planes) in cases {
            let format = try WindowsTextureFormat(dxgi: dxgi)
            #expect(format.label == name)
            #expect(format.format() == video)
            #expect(format.format(fullRange: true) == full)
            #expect(try WindowsTextureFormat(video) == format)
            #expect(try WindowsTextureFormat(full) == format)
            #expect(format.defaultColor.transfer == transfer)
            #expect(format.copyPlanes == planes)
        }
        for code: Int32 in [0, 28, 61, 105, -1] {
            #expect(throws: NativeSurfaceError.self) { try WindowsTextureFormat(dxgi: code) }
        }
        #expect(throws: NativeSurfaceError.self) { try WindowsTextureFormat(.rgba) }
    }

    #if os(Windows)
    @Test func invalidNamedGPUFrameReportsItsCodedLayout() throws {
        let empty = SharedTexture.named("RuneInvalidDimensions", width: 0, height: 8)
        #expect(throws: FrameError.invalidCodedSize) {
            try VideoFrame.fromGPU(.fromSharedTexture(empty), frameId: 1)
        }
        for format: SurfacePixelFormat in [.nv12Video, .nv12Full, .p010Video, .p010Full] {
            let odd = SharedTexture.named("RuneInvalidChroma", width: 15, height: 8).withFormat(format)
            #expect(throws: FrameError.oddBiplanarDimensions(format: format, width: 15, height: 8)) {
                try VideoFrame.fromGPU(.fromSharedTexture(odd), frameId: 1)
            }
        }
    }
    #endif

    @Test func dimensionsAndCropBounds() throws {
        try WindowsTextureFormat.bgra.validateDimensions((1, 1))
        try WindowsTextureFormat.rgba16Float.validateDimensions((5, 3))
        try WindowsTextureFormat.p010.validateDimensions((16384, 16384))
        for size: (UInt32, UInt32) in [(0, 16), (16, 0), (16385, 16), (16, 16385)] {
            #expect(throws: NativeSurfaceError.self) { try WindowsTextureFormat.bgra.validateDimensions(size) }
        }
        let odd = CropRect(x: 1, y: 1, width: 2, height: 4)
        try WindowsTextureFormat.bgra.validateCrop(odd, size: (10, 10))
        for format: WindowsTextureFormat in [.nv12, .p010] {
            #expect(throws: NativeSurfaceError.self) { try format.validateDimensions((12, 15)) }
            #expect(throws: NativeSurfaceError.self) { try format.validateDimensions((15, 12)) }
            #expect(throws: NativeSurfaceError.self) { try format.validateCrop(odd, size: (10, 10)) }
            try format.validateCrop(CropRect(x: 6, y: 2, width: 4, height: 8), size: (10, 10))
            for pixel: UInt32 in [8, .max - 1] {
                #expect(throws: FrameError.invalidCrop) {
                    try format.validateCrop(CropRect(x: pixel, width: 4, height: 8), size: (10, 10))
                }
                #expect(throws: FrameError.invalidCrop) {
                    try format.validateCrop(CropRect(y: pixel, width: 4, height: 8), size: (10, 10))
                }
            }
        }
        #expect(!WindowsTextureFormat.validHandle(nil))
        #expect(!WindowsTextureFormat.validHandle(UnsafeMutableRawPointer(bitPattern: UInt.max)))
        #expect(WindowsTextureFormat.validHandle(UnsafeMutableRawPointer(bitPattern: 1)))
    }

    @Test func descriptorsAndMipZeroSliceSelection() throws {
        var source = WindowsTextureDescriptor(width: 400, height: 200, arraySize: 3, format: .p010)
        try source.validateShared(size: (400, 200), expected: .p010Full, slice: 2)
        #expect(throws: NativeSurfaceError.self) { try source.validateShared(size: (400, 200), expected: .bgra, slice: 0) }
        #expect(throws: NativeSurfaceError.self) { try source.validateShared(size: (200, 400), expected: .p010Video, slice: 0) }
        #expect(throws: NativeSurfaceError.self) { try source.validate(slice: 3) }
        source.mipLevels = 4
        #expect(try source.subresource(slice: 2) == 8)
        try source.validate(slice: 2, singleMip: false)
        #expect(throws: NativeSurfaceError.self) { try source.validate(slice: 2) }
        source.mipLevels = 0
        #expect(throws: NativeSurfaceError.self) { try source.validate(slice: 2, singleMip: false) }
        source.mipLevels = .max
        #expect(throws: NativeSurfaceError.self) { try source.subresource(slice: 2) }
        source.mipLevels = 1
        source.sampleCount = 4
        #expect(throws: NativeSurfaceError.self) { try source.validate(slice: 2) }
        source.sampleCount = 1
        source.arraySize = 0
        #expect(throws: NativeSurfaceError.self) { try source.validate(slice: 0) }
    }
}
