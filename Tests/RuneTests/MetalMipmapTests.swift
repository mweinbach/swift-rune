#if canImport(Metal)
import Metal
import Testing
@testable import Rune

@Suite("Metal subresource generation and clears")
struct MetalMipmapTests {
    private func prepare(
        _ descriptor: MTLTextureDescriptor, device: MTLDevice
    ) throws -> MTLTexture {
        descriptor.storageMode = .shared
        descriptor.usage = [.shaderRead, .renderTarget]
        return try #require(device.makeTexture(descriptor: descriptor))
    }

    private func readHalf(_ texture: MTLTexture, level: Int, face: Int, z: Int = 0) -> [UInt16] {
        var pixel = [UInt16](repeating: .max, count: 4)
        pixel.withUnsafeMutableBytes { raw in
            texture.getBytes(raw.baseAddress!, bytesPerRow: 8, bytesPerImage: 8,
                             from: MTLRegionMake3D(0, 0, z, 1, 1, 1), mipmapLevel: level, slice: face)
        }
        return pixel
    }

    @Test func hdrCubemapLeavesOtherFacesAndMipsIntact() throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory,
              let queue = device.makeCommandQueue() else { return }
        let size = 8
        let desc = MTLTextureDescriptor.textureCubeDescriptor(pixelFormat: .rgba16Float, size: size, mipmapped: true)
        let cube = try prepare(desc, device: device)
        let tracker = LazyTextureInit.Tracker(mips: 4, layers: 6)
        var faces: [[UInt16]] = []
        for face in 0..<6 {
            let color = [f32ToF16Bits(Float(face + 1)), f32ToF16Bits(-0.5), f32ToF16Bits(0.75), f32ToF16Bits(1)]
            faces.append(color)
            let pixels = Array(repeating: color, count: size * size).flatMap { $0 }
            try MetalDeviceCapabilities.writeTexture(
                cube, format: .rgba16Float, usage: .copyDst, origin: .init(z: UInt32(face)),
                size: .init(width: 8, height: 8), layout: .init(bytesPerRow: 64),
                data: pixels.withUnsafeBytes { Array($0) })
            _ = tracker.step(.writeFull(.init(baseMip: 0, mips: 1, baseLayer: UInt32(face), layers: 1)))
        }
        let commands = try #require(queue.makeCommandBuffer())
        let generator = MipmapGenerator(device: device)
        try generator.generate(commands, texture: cube, initialization: tracker)
        #expect(generator.cachedPipelineCount == 0)
        #expect(!tracker.hasUninit)
        let clear = MetalTextureClearEncoder(device: device)
        try clear.clear(commands, texture: cube, format: .rgba16Float,
                        range: .init(baseMipLevel: 1, mipLevelCount: 2, baseArrayLayer: 2, arrayLayerCount: 2))
        commands.commit()
        commands.waitUntilCompleted()
        #expect(commands.status == .completed)
        for face in 0..<6 {
            for mip in 0..<4 {
                let changed = (2...3).contains(face) && (1...2).contains(mip)
                #expect(readHalf(cube, level: mip, face: face) == (changed ? [0, 0, 0, 0] : faces[face]))
            }
        }
    }

    @Test func volumeLazyBaseClearsBeforeReadingAndRejectsOutOfRangeSlices() throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory,
              let queue = device.makeCommandQueue() else { return }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 4, height: 4, mipmapped: true)
        desc.textureType = .type3D
        desc.depth = 4
        desc.storageMode = .shared
        desc.usage = .shaderRead
        let volume = try #require(device.makeTexture(descriptor: desc))
        let tracker = LazyTextureInit.Tracker(mips: 3, layers: 1)
        let pixels = [UInt16](repeating: f32ToF16Bits(1), count: 4 * 4 * 4 * 4)
        try MetalDeviceCapabilities.writeTexture(
            volume, format: .rgba16Float, usage: .copyDst, size: .init(width: 4, height: 4, depthOrArrayLayers: 4),
            layout: .init(bytesPerRow: 32, rowsPerImage: 4), data: pixels.withUnsafeBytes { Array($0) })
        // Treat the previously nonzero storage as newly acquired. The first
        // sampling operation must clear every z-plane before downsampling.
        let commands = try #require(queue.makeCommandBuffer())
        let generator = MipmapGenerator(device: device)
        #expect(throws: ClearTextureError.invalidLayerRange(layers: 1, base: 1, count: nil)) {
            try MetalDeviceCapabilities.clearTexture(commandBuffer: commands, texture: volume,
                                                       format: .rgba16Float, range: .init(baseArrayLayer: 1))
        }
        try generator.generate(commands, texture: volume, initialization: tracker)
        commands.commit()
        commands.waitUntilCompleted()
        #expect(commands.status == .completed)
        #expect(!tracker.hasUninit)
        for mip in 0..<3 {
            for z in 0..<(4 >> mip) { #expect(readHalf(volume, level: mip, face: 0, z: z) == [0, 0, 0, 0]) }
        }
    }
}
#endif
