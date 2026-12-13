import Testing
@testable import Rune
#if canImport(Metal)
import Metal
#endif

@Suite("Metal block uploads and queue checks")
struct MetalTextureUploadTests {
    typealias Check = MetalWriteCheck

    @Test func compressedDescriptorsGateFeaturesDimensionsViewsAndUsage() throws {
        var bc = Check.Target(format: .bc1RgbaUnorm, size: .init(width: 12, height: 8), mips: 4)
        try Check.validateCompressedTexture(bc, usage: .sampleAndCopy, deviceFeatures: .textureCompressionBC,
                                            viewFormats: [.bc1RgbaUnormSrgb])
        func rejected(_ target: Check.Target, features: GpuRequiredFeatures = .metal,
                      usage: GpuTextureUsage = .copyDst, views: [GpuTextureFormat] = []) -> Bool {
            do {
                try Check.validateCompressedTexture(target, usage: usage, deviceFeatures: features, viewFormats: views)
                return false
            } catch { return error is GpuValidationError }
        }
        #expect(rejected(bc, features: []))
        #expect(rejected(bc, usage: []))
        #expect(rejected(bc, usage: [.storageBinding, .copyDst]))
        #expect(rejected(bc, usage: .renderAttachment))
        #expect(rejected(bc, views: [.bc2RgbaUnormSrgb]))
        #expect(rejected(bc, views: [.rgba8Unorm]))
        bc.samples = 4
        #expect(rejected(bc))
        bc.samples = 1
        bc.dimension = .d1
        #expect(rejected(bc))
        bc.dimension = .d3
        #expect(rejected(bc, features: .textureCompressionBC))
        try Check.validateCompressedTexture(bc, usage: .copySrc, deviceFeatures: [.textureCompressionBC, .textureCompressionBCSliced3D])
        bc.format = .etc2Rgb8Unorm
        #expect(rejected(bc))
        bc.format = .astc4x4Hdr
        #expect(rejected(bc, features: [.textureCompressionASTC, .textureCompressionASTCSliced3D]))
        try Check.validateCompressedTexture(bc, usage: .textureBinding,
                                            deviceFeatures: [.textureCompressionASTCHdr, .textureCompressionASTCSliced3D])
        bc.dimension = .d2
        bc.size.depthOrArrayLayers = 0
        #expect(rejected(bc))
        bc.size = .init(width: 13, height: 8)
        #expect(rejected(bc))
        bc.size = .init(width: 8, height: 10)
        #expect(rejected(bc))
        bc.size = .init(width: 8, height: 8, depthOrArrayLayers: 64)
        bc.mips = 5
        #expect(rejected(bc))
        bc.dimension = .d3
        #expect(!rejected(bc))
        bc.mips = 0
        #expect(rejected(bc))
    }

    @Test func virtualExtentTrimsPaddedMipTailsWithoutLosingLayers() {
        let size = GpuExtent3D(width: 12, height: 8, depthOrArrayLayers: 6)
        let block = GpuExtent3D(width: 4, height: 4, depthOrArrayLayers: 3)
        let edge = Check.clampCopySizeToMipVirtual(textureSize: size, mip: 1, origin: .init(x: 4), size: block)
        #expect(edge == .init(width: 2, height: 4, depthOrArrayLayers: 3))
        let tail = Check.clampCopySizeToMipVirtual(textureSize: size, mip: 3, origin: .zero, size: block)
        #expect(tail == .init(width: 1, height: 1, depthOrArrayLayers: 3))
        let past = Check.clampCopySizeToMipVirtual(textureSize: size, mip: .max, origin: .init(x: .max, y: 3), size: block)
        #expect(past.width == 0 && past.height == 0)
        let target = Check.Target(format: .bc1RgbaUnorm, size: size, mips: 4)
        #expect(Check.isFullMip(target: target, mip: 2, origin: .zero, size: block))
        #expect(!Check.isFullMip(target: target, mip: 2, origin: .init(x: 1), size: block))
        #expect(!Check.isFullMip(target: target, mip: 1, origin: .zero, size: block))
    }

    @Test func blockRowPackingUsesValidatedSpansAndSkipsNoOps() throws {
        let size = GpuExtent3D(width: 8, height: 8, depthOrArrayLayers: 2)
        let target = Check.Target(format: .bc1RgbaUnorm, size: size)
        let place = Check.Place(target: target, usage: .copyDst)
        let bytes = Array(UInt8(0)..<UInt8(96))
        let layout = GpuTexelCopyLayout(offset: 3, bytesPerRow: 17, rowsPerImage: 3)
        let packed = try #require(try Check.prepareWrite(place: place, size: size, layout: layout, data: bytes))
        let expected: [UInt8] = [3, 20, 54, 71].flatMap { Array(bytes[$0..<($0 + 16)]) }
        #expect(packed.fullMip)
        #expect(packed.data == expected)
        #expect(packed.span == .packed(len: 64, row: 16, image: 32))
        let straight = try #require(try Check.prepareWrite(place: place, size: size,
                                                       layout: .init(offset: 7, bytesPerRow: 16, rowsPerImage: 2),
                                                       data: bytes))
        #expect(straight.data == bytes)
        #expect(straight.span.bytes == 7..<71)
        #expect(Check.packBlockRows(bytes, format: .rgba8Unorm, size: size, rowStride: 17, imageStride: 34) == nil)
        #expect(Check.packBlockRows(bytes, format: .bc1RgbaUnorm, size: size, rowStride: 16, imageStride: 32) == nil)
        #expect(Check.packBlockRows(bytes, format: .bc1RgbaUnorm, size: size, rowStride: 17, imageStride: 88) == nil)
        #expect(Check.packBlockRows(bytes, format: .bc1RgbaUnorm, size: size, rowStride: .max, imageStride: .max) == nil)
        #expect(throws: Check.WriteError.dataTooShort) {
            _ = try Check.prepareWrite(place: place, size: size, layout: layout, data: Array(bytes.prefix(86)))
        }
        let rows = try #require(GpuStagingMath.validateTextureRows(
            format: .bc1RgbaUnorm, textureWidth: 8, textureHeight: 8, y: 0, dataLength: 32))
        #expect(rows.rowBytes == 16 && rows.rowCount == 8 && rows.byteLength == 32)
    }

    @Test func singleRowUsesTightStrideAndSingleSliceTailsAreVirtual() throws {
        let target = Check.Target(format: .astc10x8Unorm, size: .init(width: 20, height: 16), mips: 5)
        let size = GpuExtent3D(width: 10, height: 8)
        let bytes = Array(UInt8(0)..<UInt8(24))
        let place = Check.Place(target: target, usage: .copyDst, mip: 3)
        let write = try #require(try Check.prepareWrite(place: place, size: size,
                                                    layout: .init(offset: 3, bytesPerRow: 17), data: bytes))
        #expect(write.size == .init(width: 2, height: 2))
        #expect(write.fullMip && write.data == bytes)
        #expect(write.span.bytes == 3..<19)
        #expect(write.span.row == 16 && write.span.image == 16)
        #expect(Check.packBlockRows(bytes, format: target.format, size: size, rowStride: 17, imageStride: 17) == nil)
        let many = GpuExtent3D(width: 4, height: 4, depthOrArrayLayers: 2)
        let packed = try #require(Check.packBlockRows(bytes, format: .bc1RgbaUnorm, size: many,
                                                     rowStride: 9, imageStride: 9))
        #expect(packed.packed == Array(bytes[0..<8]) + Array(bytes[9..<17]))
    }

    @Test func queueBufferChecksUsageBeforeAlignmentThenBounds() throws {
        let valid = Check.BufferSide(size: 12, usage: .copyDst)
        let readonly = Check.BufferSide(size: 12, usage: .copySrc)
        try Check.checkWriteBuffer(buffer: valid, offset: 4, len: 8).get()
        try Check.checkWriteBuffer(buffer: valid, offset: 12, len: 0).get()
        #expect(throws: Check.WriteError.usage) { try Check.checkWriteBuffer(buffer: readonly, offset: 1, len: 14).get() }
        #expect(throws: Check.WriteError.unalignedBuffer) { try Check.checkWriteBuffer(buffer: valid, offset: 1, len: 12).get() }
        #expect(throws: Check.WriteError.unalignedBuffer) { try Check.checkWriteBuffer(buffer: valid, offset: 0, len: 13).get() }
        #expect(throws: Check.WriteError.outOfBounds) { try Check.checkWriteBuffer(buffer: valid, offset: 8, len: 8).get() }
        #expect(throws: Check.WriteError.outOfBounds) {
            try Check.checkWriteBuffer(buffer: .init(size: .max, usage: .copyDst), offset: UInt64.max - 3, len: 4).get()
        }
    }

    #if canImport(Metal)
    @Test func directLayerUploadsOnlyTouchRequestedSlices() throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory else { return }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: 4, height: 2, mipmapped: false)
        descriptor.textureType = .type2DArray
        descriptor.arrayLength = 3
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        let data = Array(UInt8(0)..<UInt8(40))
        try MetalDeviceCapabilities.writeTexture(texture, format: .r8Unorm, usage: .copyDst,
                                                origin: .init(z: 1), size: .init(width: 4, height: 2, depthOrArrayLayers: 2),
                                                layout: .init(offset: 3, bytesPerRow: 5, rowsPerImage: 3), data: data)
        for slice in 1...2 {
            var read = Array(repeating: UInt8(0), count: 8)
            read.withUnsafeMutableBytes { bytes in
                texture.getBytes(bytes.baseAddress!, bytesPerRow: 4, bytesPerImage: 0,
                                 from: MTLRegionMake2D(0, 0, 4, 2), mipmapLevel: 0, slice: slice)
            }
            let offset = 3 + (slice - 1) * 15
            #expect(read == Array(data[offset..<(offset + 4)]) + Array(data[(offset + 5)..<(offset + 9)]))
        }
    }
    #endif
}
