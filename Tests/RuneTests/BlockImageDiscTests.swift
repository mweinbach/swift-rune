import Foundation
import RuneRef
import Testing
@testable import Rune

/// Small, deterministic ASTC LDR and BC7 mode-six inputs exercise compressed
/// edges. Transparent texels in a partial block are retained deliberately.
@Suite("Compressed disc coverage, gamut and native mip views")
struct BlockImageDiscTests {
    private typealias Pixel = SIMD4<Int>

    private struct Block {
        var bytes = [UInt8](repeating: 0, count: 16)
        var cursor = 0
        mutating func append(_ value: Int, bits: Int) {
            for bit in 0..<bits {
                bytes[cursor / 8] |= UInt8((value >> bit) & 1) << (cursor % 8)
                cursor += 1
            }
        }
    }

    private func error(_ a: Pixel, _ b: Pixel) -> Int {
        let d = a &- b
        return (d &* d).wrappedSum()
    }

    private func endpoints(_ pixels: [Pixel]) -> (Pixel, Pixel) {
        var low = pixels[0], high = low
        for p in pixels {
            if (p.w, p.x) < (low.w, low.x) { low = p }
            if (p.w, p.x) > (high.w, high.x) { high = p }
        }
        if high.w == 0 { return (.zero, .zero) }
        return (low, high)
    }

    private func astc(_ pixels: [Pixel]) -> [UInt8] {
        let (low, high) = endpoints(pixels)
        if low == high {
            var block: [UInt8] = [0xfc, 0xfd, 255, 255, 255, 255, 255, 255]
            for c in 0..<4 { block += [c == 3 ? UInt8(high[c]) : 128, UInt8(high[c])] }
            return block
        }
        var best = Int.max, scale = 0, near = low
        for i in 0...255 {
            var candidate = (high &* i) &>> 8
            candidate.w = low.w
            let e = error(candidate, low)
            if e < best { best = e; scale = i; near = candidate }
        }
        var block = Block()
        block.append(0x53, bits: 11)
        block.append(0, bits: 2)
        block.append(10, bits: 4)
        for value in [high.x, high.y, high.z, scale, low.w, high.w] { block.append(value, bits: 8) }
        let weights = [0, 9, 18, 27, 37, 46, 55, 64]
        for i in 0..<16 {
            var best = Int.max, choice = 0
            for (index, w) in weights.enumerated() {
                var candidate = Pixel.zero
                for c in 0..<4 {
                    let a = (near[c] << 8) | (c == 3 ? near[c] : 128)
                    let b = (high[c] << 8) | (c == 3 ? high[c] : 128)
                    let weighted = (a * (64 - w) + b * w + 32) >> 6
                    candidate[c] = c == 3 ? (weighted * 255 + 32768) >> 16 : weighted >> 8
                }
                let e = error(candidate, pixels[i])
                if e < best { choice = index; best = e }
            }
            for bit in 0..<3 {
                let j = 127 - i * 3 - bit
                block.bytes[j / 8] |= UInt8((choice >> bit) & 1) << (j % 8)
            }
        }
        return block.bytes
    }

    private func bc7(_ pixels: [Pixel]) -> [UInt8] {
        func quantize(_ p: Pixel) -> Pixel {
            var best = Int.max, value = Pixel.zero
            for parity in 0...1 {
                if (p.w == 0 || p.w == 255) && parity != p.w & 1 { continue }
                var candidate = Pixel.zero
                for c in 0..<4 { candidate[c] = min(127, (p[c] - parity + 1) / 2) * 2 + parity }
                let e = error(candidate, p)
                if e < best { best = e; value = candidate }
            }
            return value
        }
        let (a, b) = endpoints(pixels)
        var low = quantize(a), high = quantize(b)
        let weights = [0, 4, 9, 13, 17, 21, 26, 30, 34, 38, 43, 47, 51, 55, 60, 64]
        var indices = [Int](repeating: 0, count: 16)
        if low != high {
            for i in 0..<16 {
                var best = Int.max
                for (j, w) in weights.enumerated() {
                    let v = (low &* (64 - w)) &+ (high &* w)
                    let e = error((v &+ 32) &>> 6, pixels[i])
                    if e < best { best = e; indices[i] = j }
                }
            }
        }
        if indices[0] >= 8 {
            swap(&low, &high)
            indices = indices.map { 15 - $0 }
        }
        var block = Block()
        block.append(64, bits: 7)
        for c in 0..<4 {
            block.append(low[c] >> 1, bits: 7)
            block.append(high[c] >> 1, bits: 7)
        }
        block.append(low.w & 1, bits: 1)
        block.append(high.w & 1, bits: 1)
        for i in 0..<16 { block.append(indices[i], bits: i == 0 ? 3 : 4) }
        return block.bytes
    }

    private func encoded(_ rgba: [UInt8], side: Int, format: BlockFormat) -> [UInt8] {
        var out: [UInt8] = []
        for y in stride(from: 0, to: side, by: 4) {
            for x in stride(from: 0, to: side, by: 4) {
                var pixels = [Pixel](repeating: .zero, count: 16)
                for i in 0..<16 {
                    let px = min(side - 1, x + i % 4)
                    let py = min(side - 1, y + i / 4)
                    let j = (py * side + px) * 4
                    for c in 0..<4 { pixels[i][c] = Int(rgba[j + c]) }
                }
                out += format == .bc7 ? bc7(pixels) : astc(pixels)
            }
        }
        return out
    }

    private func disc() -> [UInt8] {
        var bytes: [UInt8] = []
        for y in 0..<64 {
            for x in 0..<64 {
                let d = hypotf(Float(x) - 31.5, Float(y) - 31.5)
                let alpha = max(0, min(1, (24.75 - d) / 1.5))
                bytes += [241, 121, 61, UInt8((alpha * 255).rounded())]
            }
        }
        return bytes
    }

    private func image(_ placement: PlacedImage, side: Int, x: Int, double: Bool = false) -> RenderInstance {
        var flags = placement.gamut.renderImageFlag
        if placement.premultiplied && !double { flags |= IMAGE_FLAG_PREMULTIPLIED }
        if placement.linear { flags |= IMAGE_FLAG_LINEAR }
        return RenderInstance(rect: [Float(x), 0, Float(side), Float(side)], fill: SIMD4(repeating: 1),
                              params: [Float(placement.page), KIND_IMAGE, Float(flags), 0],
                              uv: SIMD4<Float>(placement.rect))
    }

    @Test @MainActor func straightAndPremultipliedDiscsAcrossMipViews() throws {
        let renderer: OffscreenGPURenderer
        do { renderer = try OffscreenGPURenderer() }
        catch OffscreenRenderError.unavailable { return }
        let base = disc()
        let mips = LinearMipGenerator.generateChain(width: 64, height: 64, straightRGBA: Data(base))
        #expect(mips.count == 7)
        for format in [BlockFormat.astc(w: 4, h: 4), .bc7] {
            let levels = mips.map { encoded(Array($0.rgba), side: Int($0.width), format: format) }
            let straight = encoded(base, side: 64, format: format)
            for premul in [false, true] {
                let blocks = Blocks(format: format, size: [64, 64], levels: premul ? levels : [straight],
                                    premultiplied: premul)
                let chain = try BlockMipChain(blocks, limits: ImageLimits())
                for native in [true, false] {
                    renderer.setDisabledCompressionFeatures(native ? [] : [.textureCompressionBC, .textureCompressionASTC])
                    let cache = ImageCache()
                    let key = "\(format)-\(premul)-\(native)"
                    let input = cache.blocks(.contentHash(Data(key.utf8)), blocks: blocks)
                    var atlas = ImageAtlas()
                    atlas.setBacking(.gpu)
                    for level in 0..<(premul ? 3 : 1) {
                        let side = 64 >> level
                        let chosen = atlas.place(input.pixels, drawnSize: SIMD2(repeating: Float(side)))
                        let placement = try #require(chosen)
                        #expect(placement.premultiplied == premul)
                        let original = atlas.place(input.pixels, drawnSize: [64, 64])
                        let full = try #require(original)
                        let upload = try renderer.uploadImagesRetainingCPU(&atlas)
                        let dense = try #require(chain.decodeStraight(level, gamut: .srgb, convertToSRGB: true))
                        let channels = try chain.decodeRaw(level).bytes
                        let reference = RGBA8Atlas(width: side, height: side, texels: dense.rgba)
                        let identity = PlacedImage(rect: [0, 0, UInt32(side), UInt32(side)], page: 0, premultiplied: false)
                        for blend in [true, false] {
                            for bg: Float in [0, 1] {
                                let clear = SIMD4<Float>(bg, bg, bg, 1)
                                let columns = [image(placement, side: side, x: 0),
                                               image(placement, side: side, x: side, double: true),
                                               image(full, side: side, x: side * 2)]
                                let frame = RenderFrame(width: 3 * side, height: side, srgbBlend: blend,
                                                        clearColor: clear, instances: columns)
                                let output = try renderer.renderOffscreen(frame, images: upload)
                                let plain = RenderFrame(width: side, height: side, srgbBlend: blend, clearColor: clear,
                                                        images: reference, instances: [image(identity, side: side, x: 0)])
                                var target = CpuBootTarget(width: side, height: side)
                                _ = try CpuBoot.paint(CpuBootScene(frame: plain), into: &target, threads: 1)
                                let cpu = target.toRGBA8Tight()
                                var maxError = 0, maxDouble = 0, maxMip = 0, edges = 0
                                for y in 0..<side {
                                    for x in 0..<side {
                                        let i = (y * side + x) * 4
                                        let edge = channels[i + 3] != 0 && channels[i + 3] != 255
                                        if edge { edges += 1 }
                                        let a = output.pixel(x: x, y: y)
                                        let b = output.pixel(x: x + side, y: y)
                                        let c = output.pixel(x: x + side * 2, y: y)
                                        for k in 0..<3 {
                                            maxError = max(maxError, abs(Int(a[k]) - Int(cpu[i + k])))
                                            if edge { maxDouble = max(maxDouble, abs(Int(b[k]) - Int(cpu[i + k]))) }
                                            maxMip = max(maxMip, abs(Int(c[k]) - Int(a[k])))
                                        }
                                    }
                                }
                                let setup = "\(key), side \(side), sRGB \(blend), background \(bg)"
                                #expect(edges >= 32, "\(setup)")
                                #expect(maxError <= 2, "\(setup)")
                                if premul { #expect(maxDouble >= 10, "\(setup)") }
                                if level > 0 { #expect(maxMip >= 8, "\(setup)") }
                            }
                        }
                    }
                }
            }
        }
    }
}
