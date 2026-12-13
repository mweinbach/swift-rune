import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("Native block images and bounded fallback")
struct BlockImageRendererTests {
    private func solid(_ rgba: SIMD4<UInt8>) -> [UInt8] {
        var result: [UInt8] = [0xfc, 0xfd, 255, 255, 255, 255, 255, 255]
        for i in 0..<4 { result += [rgba[i], rgba[i]] }
        return result
    }

    private func pyramid(srgb: Bool) -> Blocks {
        let base = solid([128, 80, 40, 255]), mip = solid([0, 255, 0, 255])
        return Blocks(format: .astc(w: 4, h: 4), size: [8, 4], levels: [base + base, mip],
                      gamut: .srgb, srgb: srgb, premultiplied: false)
    }

    @Test func footprintTransferAndAlignment() throws {
        for srgb in [true, false] {
            var formats: Set<GpuTextureFormat> = []
            for (w, h) in BlockFormat.astcFootprints {
                let item = try #require(blockGpuFormat(.astc(w: w, h: h), srgb: srgb))
                guard case .astc(let block, let channel)? = item.compression else {
                    Issue.record("expected ASTC format")
                    continue
                }
                #expect(block.dimensions.width == w && block.dimensions.height == h)
                #expect(channel == (srgb ? .unormSrgb : .unorm))
                formats.insert(item)
            }
            #expect(formats.count == 14)
            #expect(blockGpuFormat(.bc7, srgb: srgb) == (srgb ? .bc7RgbaUnormSrgb : .bc7RgbaUnorm))
            #expect(blockGpuFormat(.astc(w: 3, h: 7), srgb: srgb) == nil)
        }
        #expect(allMipBlockGridsMatch([7, 3], [8, 4], mipCount: 3, bw: 4, bh: 4))
        #expect(!allMipBlockGridsMatch([9, 4], [12, 4], mipCount: 2, bw: 4, bh: 4))
        #expect(!allMipBlockGridsMatch([9, 4], [12, 4], mipCount: 2, bw: 0, bh: 4))
        let b = solid([0, 255, 255, 255])
        let odd = try DecodedImage(id: "odd-chain", blocks: Blocks(format: .astc(w: 4, h: 4),
            size: [9, 4], levels: [b + b + b, b]))
        let input = ImageTextureInput.decoded(odd)
        let dense = try #require(ImageTexturePlan(input, limit: 64, features: .textureCompressionASTC))
        #expect(!dense.isBlockNative && dense.logicalBytes(input) == 176)
        for level in 0..<2 {
            let native = try #require(ImageTexturePlan(input, limit: 64,
                features: .textureCompressionASTC, selectedLevel: level))
            #expect(native.isBlockNative && native.levels == level..<(level + 1))
            #expect(native.logicalBytes(input) == (level == 0 ? 48 : 16))
        }
    }

    @Test func callerBudgetAppliesBeforeAllocatingAnyFallbackLevel() throws {
        let image = try DecodedImage(id: "bounded-chain", blocks: pyramid(srgb: false),
                                     limits: .new().withMaxAlloc(48))
        let input = ImageTextureInput.decoded(image)
        let native = try #require(ImageTexturePlan(input, limit: 8, features: .textureCompressionASTC))
        #expect(native.isBlockNative && native.logicalBytes(input) == 48)
        #expect(native.levels == 0..<2)
        #expect(ImageTexturePlan(input, limit: 8, features: [], selectedLevel: 0) == nil)
        let small = try #require(ImageTexturePlan(input, limit: 4, features: [], selectedLevel: 1))
        #expect(!small.isBlockNative && small.levels == 1..<2)
        #expect(small.format == .rgba8Unorm)
        #expect(small.logicalBytes(input) == 32)
        let decoded = input.withLevel(1, plan: small) { _, bytes in Array(bytes.prefix(4)) }
        #expect(decoded == [UInt8](arrayLiteral: 0, 255, 0, 255))
        #expect(ImageTexturePlan(input, limit: 3, features: .textureCompressionASTC) == nil)
    }

    private func instance(_ image: PlacedImage, x: Float) -> RenderInstance {
        var flags = IMAGE_FLAG_NEAREST | image.gamut.renderImageFlag
        if image.linear { flags |= IMAGE_FLAG_LINEAR }
        if image.premultiplied { flags |= IMAGE_FLAG_PREMULTIPLIED }
        return RenderInstance(rect: [x, 0, 8, 4], fill: SIMD4(repeating: 1),
                              params: [Float(image.page), KIND_IMAGE, Float(flags), 0],
                              uv: SIMD4<Float>(image.rect))
    }

    @Test @MainActor func mipViewsShareOneUploadAndPreserveColorAcrossTransferModes() throws {
        let renderer: OffscreenGPURenderer
        do { renderer = try OffscreenGPURenderer() }
        catch OffscreenRenderError.unavailable { return }
        for native in [true, false] {
            renderer.setDisabledCompressionFeatures(native ? [] : [.textureCompressionBC, .textureCompressionASTC])
            for srgb in [true, false] {
                let cache = ImageCache()
                let image = cache.blocks(.contentHash(Data("blocks-\(srgb)".utf8)), blocks: pyramid(srgb: srgb))
                var atlas = ImageAtlas()
                atlas.setBacking(.gpu)
                let bigPlacement = atlas.place(image.pixels, drawnSize: [8, 4])
                let big = try #require(bigPlacement)
                let smallPlacement = atlas.place(image.pixels, drawnSize: [4, 2])
                let small = try #require(smallPlacement)
                #expect(big.page != small.page)
                #expect(big.linear == !srgb && small.linear == !srgb)
                let upload = try renderer.uploadImagesRetainingCPU(&atlas)
                let compressed = native && renderer.compressionFeatures.contains(.textureCompressionASTC)
                #expect(upload.textureCount == 1)
                #expect(upload.textureBytes == (compressed ? 48 : 160))
                #expect(upload.uploadedBytes == upload.textureBytes)
                #expect(upload.regions == 2)
                for blend in [true, false] {
                    var frame = RenderFrame(width: 16, height: 4, srgbBlend: blend)
                    frame.instances = [instance(big, x: 0), instance(small, x: 8)]
                    let result = try renderer.renderOffscreen(frame, images: upload)
                    let expected: SIMD4<UInt8> = srgb ? [128, 80, 40, 255] : [188, 152, 110, 255]
                    let pixel = result.pixel(x: 4, y: 2)
                    for c in 0..<4 {
                        #expect(abs(Int(pixel[c]) - Int(expected[c])) <= 1,
                                "sample \(pixel), expected \(expected), native \(native), sRGB blend \(blend)")
                    }
                    #expect(result.pixel(x: 12, y: 2) == [0, 255, 0, 255])
                }
                let next = try renderer.uploadImages(&atlas)
                #expect(next.uploadedBytes == 0 && next.regions == 0)
                #expect(next.textureBytes == upload.textureBytes)
            }
        }
    }

    @Test @MainActor func independentWideGamutAndAlphaTransferSurviveBlockPlacement() throws {
        let renderer: OffscreenGPURenderer
        do { renderer = try OffscreenGPURenderer() }
        catch OffscreenRenderError.unavailable { return }
        let samples: [(rgba: SIMD4<UInt8>, gamut: ColorGamut, srgb: Bool, premul: Bool)] = [
            ([128, 80, 40, 255], .displayP3, false, false),
            ([128, 80, 40, 255], .bt2020, false, false),
            ([255, 255, 255, 128], .srgb, true, false),
            ([188, 188, 188, 128], .srgb, true, true),
            ([128, 128, 128, 128], .srgb, false, true)
        ]
        for native in [true, false] {
            let cache = ImageCache()
            var atlas = ImageAtlas()
            var quads: [RenderInstance] = []
            renderer.setDisabledCompressionFeatures(native ? [] : [.textureCompressionBC, .textureCompressionASTC])
            for (i, sample) in samples.enumerated() {
                let blocks = Blocks(format: .astc(w: 4, h: 4), size: [4, 4],
                    levels: [solid(sample.rgba)], gamut: sample.gamut,
                    srgb: sample.srgb, premultiplied: sample.premul)
                let image = cache.blocks(.contentHash(Data("wide-\(native)-\(i)".utf8)), blocks: blocks)
                let placed = atlas.place(image.pixels, drawnSize: [8, 4])
                let region = try #require(placed)
                #expect(region.gamut == sample.gamut)
                #expect(region.linear == !sample.srgb)
                #expect(region.premultiplied == sample.premul)
                quads.append(instance(region, x: Float(i * 8)))
            }
            let upload = try renderer.uploadImagesRetainingCPU(&atlas)
            for srgb in [true, false] {
                for background: Float in [0, 1] {
                    var frame = RenderFrame(width: samples.count * 8, height: 4, srgbBlend: srgb)
                    frame.clearColor = [background, background, background, 1]
                    frame.instances = quads
                    let output = try renderer.renderOffscreen(frame, images: upload)
                    let white: UInt8 = background == 1 ? 255 : (srgb ? 128 : 188)
                    let expected: [SIMD4<UInt8>] = [[195, 150, 104, 255], [209, 147, 103, 255],
                        [white, white, white, 255], [white, white, white, 255], [white, white, white, 255]]
                    for (i, want) in expected.enumerated() {
                        let got = output.pixel(x: i * 8 + 4, y: 2)
                        for c in 0..<4 {
                            #expect(abs(Int(got[c]) - Int(want[c])) <= 2,
                                    "sample \(i) got \(got), expected \(want), native \(native), sRGB blend \(srgb)")
                        }
                    }
                }
            }
        }
    }
}
