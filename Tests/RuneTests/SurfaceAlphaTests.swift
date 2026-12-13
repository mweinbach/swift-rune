import Foundation
import Testing
@testable import Rune

@Suite("Premultiplied composition and straight outputs")
struct SurfaceAlphaTests {
    @Test func conversionUsesTheAttachmentEncodingAndSkipsAnIncompletePixel() {
        var bytes: [UInt8] = [7, 11, 13, 0, 64, 32, 20, 128, 17, 18, 19, 255, 12, 14, 16]
        SurfaceAlpha.premulToStraightRGBA(&bytes, bgra: true, srgbTarget: false)
        #expect(bytes == [0, 0, 0, 0, 40, 64, 128, 128, 19, 18, 17, 255, 12, 14, 16])
        var linear: [UInt8] = [99, 137, 165, 128, 5, 11, 17, 0, 255, 180, 44, 255]
        SurfaceAlpha.straightAlpha(&linear)
        #expect(Array(linear[4...]) == [0, 0, 0, 0, 255, 180, 44, 255])
        #expect(abs(Int(linear[0]) - 137) <= 1)
        #expect(abs(Int(linear[1]) - 187) <= 1)
        #expect(abs(Int(linear[2]) - 224) <= 1)
        #expect(linear[3] == 128)
    }

    @Test func unormDivisionRoundsAndSaturatesAllChannelAndAlphaPairs() {
        var pixels: [UInt8] = []
        var reference: [UInt8] = []
        for alpha in 0...255 {
            for value in 0...255 {
                pixels += [UInt8(value), UInt8(value), UInt8(value), UInt8(alpha)]
                let expected: UInt8 = alpha == 0 ? 0 : UInt8(clamping: (value * 255 + alpha / 2) / alpha)
                reference += [expected, expected, expected, UInt8(alpha)]
            }
        }
        SurfaceAlpha.premulToStraightRGBA(&pixels, bgra: false, srgbTarget: false)
        #expect(pixels.elementsEqual(reference))
    }

    @Test func straightPassMatchesTheCPUAndRetainsSizedTargets() throws {
        guard let renderer = try? OffscreenGPURenderer() else { return }
        let device = try GpuFrameDevice(renderer)
        for format: GpuTextureFormat in [.rgba8Unorm, .rgba8UnormSrgb] {
            let surface = try AlphaSurface(device: device, format: format, size: (0, 0))
            #expect(surface.texture.width == 1 && surface.texture.height == 1)
            let initial = surface.texture
            try surface.resize((0, 1))
            #expect(surface.texture === initial)
            try surface.resize((4, 4))
            #expect(surface.texture !== initial)
            let target = try device.makeTexture(width: 4, height: 4, format: format, usage: [.copySrc, .renderAttachment])
            let inputs: [[UInt8]] = [[99, 137, 165, 128], [0, 0, 0, 0], [9, 27, 63, 0], [173, 203, 89, 255]]
            for pixel in inputs {
                let commands = try GpuFrameCommands(target)
                let bytes = Array(repeating: pixel, count: 16).flatMap { $0 }
                try commands.upload(bytes, into: surface.texture)
                #expect(throws: OffscreenRenderError.self) { try surface.draw(commands, into: surface.texture) }
                try surface.draw(commands)
                try commands.commit()
                try commands.complete(wait: true)
                #expect(throws: OffscreenRenderError.self) { try surface.draw(commands) }
                let result = try target.readRaw()
                var expected = bytes
                SurfaceAlpha.premulToStraightRGBA(&expected, bgra: false, srgbTarget: format == .rgba8UnormSrgb)
                #expect(result.count == expected.count)
                #expect(zip(result, expected).allSatisfy { abs(Int($0) - Int($1)) <= 1 })
            }
        }
    }
}
