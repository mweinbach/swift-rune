import Testing
@testable import Rune

@Suite("Compact Metal wide color")
struct CompactWideColorTests {
    typealias Format = CompactWideColorFormat
    typealias Check = MetalWriteCheck

    @Test func onlyOpaqueExtendedSRGBAndApple3UseThePackedFormat() {
        for compact in [false, true] {
            for hardware in [false, true] {
                for format: GpuTextureFormat in [.rgba16Float, .rgb10a2Unorm, .rgba8Unorm, .bgra8UnormSrgb] {
                    for alpha: SurfaceCompositeAlphaMode in [.auto, .opaque, .preMultiplied, .postMultiplied, .inherit] {
                        for space in SurfaceColorSpace.allCases {
                            let actual = Format.resolve(compact: compact, supportsBgr10Xr: hardware,
                                                        format: format, alphaMode: alpha, colorSpace: space)
                            if compact && hardware && format == .rgba16Float && !alpha.isTranslucent &&
                                (space == .extendedSrgb || space == .extendedSrgbLinear) {
                                #expect(actual == (space == .extendedSrgb ? .bgr10Xr : .bgr10XrSrgb))
                                #expect(actual?.layerColorSpace == .extendedSrgb)
                                #expect(actual?.bytesPerPixel == 4)
                            } else {
                                #expect(actual == nil)
                            }
                        }
                    }
                }
            }
        }
        #expect(Format.bgr10Xr.metalRawValue == 554)
        #expect(Format.bgr10XrSrgb.metalRawValue == 555)
    }

    @Test func slotsStayIndependentAndMSAARejectsCompactResolve() throws {
        var slots = CompactColorTargets()
        #expect(slots.isEmpty)
        slots[7] = .bgr10Xr
        slots[0] = .bgr10XrSrgb
        var colors = [GpuTextureFormat?](repeating: .rgba16Float, count: 8)
        colors[1] = .bgra8Unorm
        try slots.validate(colors: colors, samples: 1)
        #expect(slots[7] == .bgr10Xr && slots[1] == nil && slots[0] == .bgr10XrSrgb)
        #expect(throws: GpuValidationError.self) { try slots.validate(colors: colors, samples: 4) }
        slots[1] = .bgr10Xr
        #expect(throws: GpuValidationError.self) { try slots.validate(colors: colors, samples: 1) }
        slots[1] = nil
        slots[7] = nil
        slots[0] = nil
        #expect(slots.isEmpty)
    }

    @Test func copiesUseFourBytesAndRejectCrossStorageBlits() throws {
        let size = GpuExtent3D(width: 64, height: 4)
        let target = Check.Target(format: .rgba16Float, size: size, compactXr: true)
        let xr = Check.Place(target: target, usage: [.copySrc, .copyDst])
        var f16 = xr
        f16.target.compactXr = false
        let layout = GpuTexelCopyLayout(bytesPerRow: 256)
        let buffer = Check.BufferSide(size: 1024, usage: .copyDst)
        let valid = Check.checkTexelCopy(place: xr, direction: .textureToBuffer, buffer: buffer,
                                         layout: layout, size: size)
        let span = try #require(try valid.get())
        #expect(span.row == 256 && span.bytes == 0..<1024)
        #expect(Check.checkWrite(place: xr, size: size, layout: layout, dataLength: 1024) == .success(span))
        #expect(Check.checkTexelCopy(place: f16, direction: .textureToBuffer, buffer: buffer,
                                     layout: layout, size: size) == .failure(.bytesPerRow))
        #expect(Check.checkTextureCopy(src: xr, dst: f16, same: false, size: size) == .failure(.formats))
        #expect(Check.checkTextureCopy(src: xr, dst: xr, same: false, size: size) == .success(true))
        var invalid = target
        invalid.format = .bgra8Unorm
        #expect(invalid.blockCopySize() == nil)
    }

    private func pack(_ r: Float, _ g: Float, _ b: Float) -> [UInt8] {
        func code(_ x: Float) -> UInt32 { UInt32(max(0, min(1023, (x * 510 + 384).rounded()))) }
        let word = code(b) | (code(g) << 10) | (code(r) << 20)
        return (0..<4).map { UInt8(truncatingIfNeeded: word >> (8 * $0)) }
    }

    @Test func capturePreservesNegativeAndExtendedChannels() throws {
        #expect(abs(FrameCapture.decodeXr10Channel(0) + 0.7529412) < 0.00001)
        #expect(FrameCapture.decodeXr10Channel(384) == 0)
        #expect(FrameCapture.decodeXr10Channel(894) == 1)
        #expect(abs(FrameCapture.decodeXr10Channel(1022) - 1.2509804) < 0.00001)
        let color = Color.p3(1, 0, 0)
        let bytes = pack(Color.extendedSrgbEncode(color.r), Color.extendedSrgbEncode(color.g),
                         Color.extendedSrgbEncode(color.b))
        let rect = SIMD4<UInt32>(0,0,1,1)
        for gamma in [true,false] {
            let result = try FrameCapture.decodeRegionToStraightLinear(
                bytes, rowBytes: 4, region: rect, format: .bgr10Xr, srgbBlend: gamma).get()
            let p = try #require(result.first)
            #expect(abs(p.x - 1.2249) < 0.004)
            #expect(abs(p.y + 0.0421) < 0.004 && p.y < 0)
            #expect(abs(p.z + 0.0196) < 0.004 && p.z < 0)
            #expect(p.w == 1)
            let preview = try FrameCapture.decodeRegionToStraightRGBA(
                bytes, rowBytes: 4, region: rect, format: .bgr10Xr, srgbBlend: gamma).get()
            #expect(preview == [255,0,0,255])
        }
    }

    @Test func allGraysKeepDistinctCodesAndRoundedOutput() throws {
        var data: [UInt8] = [], expected: [UInt8] = []
        for i in 0...255 {
            let c = Float(i) / 255
            data += pack(c,c,c)
            let b = UInt8(i)
            expected += [b,b,b,255]
        }
        let rect = SIMD4<UInt32>(0,0,256,1)
        let linear = try FrameCapture.decodeRegionToStraightLinear(
            data, rowBytes: 1024, region: rect, format: .bgr10Xr).get()
        #expect(linear.count == 256)
        var previous: Float = -1
        for (i,p) in linear.enumerated() {
            #expect(p.x == p.y && p.y == p.z && p.w == 1)
            let c = Color.extendedSrgbEncode(p.x)
            #expect(c > previous && abs(c - Float(i) / 255) <= 1 / 512)
            previous = c
        }
        let srgb = try FrameCapture.decodeRegionToStraightRGBA(
            data, rowBytes: 1024, region: rect, format: .bgr10Xr).get()
        #expect(srgb == expected)
    }

    @Test func paddedCropAndShortInput() throws {
        var data = [UInt8](repeating: 0, count: 512)
        let top: Float = 638 / 510
        data.replaceSubrange(260..<264, with: pack(top, top, top))
        let rect = SIMD4<UInt32>(1,1,1,1)
        let pixels = try FrameCapture.decodeRegionToStraightLinear(
            data, rowBytes: 256, region: rect, format: .bgr10Xr).get()
        let p = try #require(pixels.first)
        #expect(abs(p.x - 1.67) < 0.01 && p.x == p.y && p.y == p.z && p.w == 1)
        data.removeLast(249)
        #expect(throws: CaptureError.self) {
            try FrameCapture.decodeRegionToStraightLinear(
                data, rowBytes: 256, region: rect, format: .bgr10Xr).get()
        }
    }
}
