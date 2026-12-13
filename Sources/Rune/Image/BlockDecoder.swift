/// Each BC7 or ASTC block holds a little-endian stream of 128 bits.
/// Splitting the word keeps extraction and reversal available to 32-bit WASI.
struct TextureBlock {
    let low: UInt64
    let high: UInt64

    @inline(__always)
    func bits(_ start: Int, _ count: Int) -> Int {
        guard count > 0 else { return 0 }
        let value: UInt64
        if start >= 64 { value = high >> (start - 64) }
        else if start + count <= 64 { value = low >> start }
        else { value = (low >> start) | (high << (64 - start)) }
        return Int(value & ((1 << count) - 1))
    }

    var reversed: TextureBlock {
        func reverse(_ value: UInt64) -> UInt64 {
            var x = value.byteSwapped
            x = ((x & 0x5555_5555_5555_5555) << 1) | ((x >> 1) & 0x5555_5555_5555_5555)
            x = ((x & 0x3333_3333_3333_3333) << 2) | ((x >> 2) & 0x3333_3333_3333_3333)
            return ((x & 0x0f0f_0f0f_0f0f_0f0f) << 4) | ((x >> 4) & 0x0f0f_0f0f_0f0f_0f0f)
        }
        return TextureBlock(low: reverse(high), high: reverse(low))
    }
}

extension BlockFormat {
    /// Decode a single tightly packed level. The output has the original transfer function,
    /// gamut and premultiplication. Conversion to straight sRGB happens only at readback.
    public func decode(width: UInt32, height: UInt32, bytes: [UInt8],
                       srgb: Bool = true, maxAlloc: UInt64 = IMAGE_MAX_ALLOC) throws -> [UInt8] {
        guard width > 0 && height > 0 else { throw ImageError("block image has zero dimension") }
        guard let length = pixelsRGBAByteLen(width, height), UInt64(length) <= min(maxAlloc, IMAGE_MAX_ALLOC) else {
            throw ImageError("image exceeds pixel budget")
        }
        guard let expected = levelByteLen(width: width, height: height), bytes.count == expected else {
            throw ImageError("invalid block mip byte length")
        }
        let (w, h) = (Int(width), Int(height))
        let (bw, bh) = (Int(blockDimensions.width), Int(blockDimensions.height))
        var output = [UInt8](repeating: 0, count: length)
        // Reuse decode state for the whole image. Frame edges may crop a partial block.
        var bc7 = BC7Decoder()
        var astc = ASTCDecoder()
        var texels = [SIMD4<UInt8>](repeating: .zero, count: bw * bh)
        bytes.withUnsafeBytes { src in
            output.withUnsafeMutableBytes { dst in
                var offset = 0
                for y in stride(from: 0, to: h, by: bh) {
                    for x in stride(from: 0, to: w, by: bw) {
                        let block = TextureBlock(
                            low: UInt64(littleEndian: src.loadUnaligned(fromByteOffset: offset, as: UInt64.self)),
                            high: UInt64(littleEndian: src.loadUnaligned(fromByteOffset: offset + 8, as: UInt64.self)))
                        offset += 16
                        switch self {
                        case .bc7: bc7.decode(block, into: &texels)
                        case .astc: astc.decode(block, width: bw, height: bh, srgb: srgb, into: &texels)
                        }
                        let rowBytes = min(bw, w - x) * 4
                        texels.withUnsafeBytes { rgba in
                            for row in 0..<min(bh, h - y) {
                                dst.baseAddress!.advanced(by: ((y + row) * w + x) * 4)
                                    .copyMemory(from: rgba.baseAddress!.advanced(by: row * bw * 4), byteCount: rowBytes)
                            }
                        }
                    }
                }
            }
        }
        return output
    }
}
