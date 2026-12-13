import Foundation

/// Sequential GIF89a decoder for bounded playback. The active canvas and one decoded
/// index plane suffice even when a long animation would exceed the eager cache budget.
internal final class AnimatedGIF: RasterAnimationCursor {
    private let bytes: [UInt8]
    private let width: Int
    private let height: Int
    let maxDimension: Int?
    private let palette: Range<Int>
    private var canvas: Data
    private var pos: Int
    private var control = Control()
    private(set) var loopCount = 1
    var retainedBytes: Int { bytes.count + canvas.count * 2 }

    private struct Control {
        var dispose: UInt8 = 0
        var transparent: UInt8?
        var delay: Double = 0.1
    }

    init(_ data: Data, maxDimension: Int?, limits: ImageLimits) throws {
        let input = Array(data)
        guard input.count >= 13, input.starts(with: "GIF87a".utf8) || input.starts(with: "GIF89a".utf8) else {
            throw ImageError("Invalid GIF header")
        }
        bytes = input
        width = Int(input[6]) | Int(input[7]) << 8
        height = Int(input[8]) | Int(input[9]) << 8
        let sourceLimits = maxDimension != nil ? limits.forSourceDecode : limits
        guard sourceLimits.fits(width: UInt32(width), height: UInt32(height)),
              width <= (Int.max - bytes.count) / 8 / max(1, height) else {
            throw ImageError("GIF canvas exceeds the image limit")
        }
        self.maxDimension = maxDimension
        let output = ImageThumbnail.size(width: width, height: height, maxDimension: maxDimension)
        guard limits.fits(width: UInt32(output.0), height: UInt32(output.1)) else {
            throw ImageError("GIF thumbnail exceeds the image limit")
        }
        let end = 13 + Self.tableSize(input[10])
        guard end <= input.count else { throw ImageError("Truncated GIF color table") }
        palette = 13..<end
        pos = end
        canvas = Data(count: width * height * 4)
    }

    private static func tableSize(_ packed: UInt8) -> Int {
        packed & 0x80 == 0 ? 0 : 3 << (Int(packed & 7) + 1)
    }

    private func read16(_ offset: Int) -> Int {
        Int(bytes[offset]) | Int(bytes[offset + 1]) << 8
    }

    private func readBlocks() throws -> Range<Int> {
        let start = pos
        while pos < bytes.count {
            let count = Int(bytes[pos])
            pos += 1
            if count == 0 { return start..<pos }
            guard count <= bytes.count - pos else { break }
            pos += count
        }
        throw ImageError("Truncated GIF sub-block")
    }

    private func readExtension() throws {
        guard pos < bytes.count else { throw ImageError("Truncated GIF extension") }
        let label = bytes[pos]
        pos += 1
        let blocks = try readBlocks()
        let start = blocks.lowerBound
        switch label {
        case 0xf9:
            guard blocks.count == 6, bytes[start] == 4 else { throw ImageError("Invalid GIF graphics control") }
            let packed = bytes[start + 1]
            control.dispose = (packed >> 2) & 7
            control.transparent = packed & 1 != 0 ? bytes[start + 4] : nil
            control.delay = AnimationScanner.frameDurationSeconds(ms: Double(read16(start + 2)) * 10)
        case 0xff:
            guard blocks.count >= 17, bytes[start] == 11, bytes[start + 12] == 3, bytes[start + 13] == 1 else { return }
            let name = bytes[(start + 1)..<(start + 12)]
            if name.elementsEqual("NETSCAPE2.0".utf8) || name.elementsEqual("ANIMEXTS1.0".utf8) {
                let repeats = read16(start + 14)
                loopCount = repeats == 0 ? 0 : repeats + 1
            }
        case 1:
            // A plain-text block consumes the preceding graphics control extension.
            control = Control()
        default: break
        }
    }

    func nextRawFrame() throws -> AnimatedImageFrame? {
        while pos < bytes.count {
            let tag = bytes[pos]
            pos += 1
            switch tag {
            case 0x21: try readExtension()
            case 0x2c: return try readImage()
            case 0x3b:
                pos = bytes.count
                return nil
            default: throw ImageError("Invalid GIF block")
            }
        }
        return nil
    }

    private func readImage() throws -> AnimatedImageFrame {
        guard bytes.count - pos >= 9 else { throw ImageError("Truncated GIF image descriptor") }
        let x = read16(pos), y = read16(pos + 2)
        let w = read16(pos + 4), h = read16(pos + 6)
        let packed = bytes[pos + 8]
        pos += 9
        guard w > 0, h > 0, x + w <= width, y + h <= height else {
            throw ImageError("GIF frame extends outside the canvas")
        }
        let local = Self.tableSize(packed)
        guard bytes.count - pos > local else { throw ImageError("Truncated GIF color table") }
        let colors = local > 0 ? pos..<(pos + local) : palette
        guard !colors.isEmpty else { throw ImageError("GIF frame has no color table") }
        pos += local
        let codeSize = Int(bytes[pos])
        pos += 1
        let blocks = try readBlocks()
        let indices = try expandLZW(blocks, bits: codeSize, count: w * h)
        let previous = control.dispose == 3 ? canvas : nil
        let stride = width * 4
        let tableCount = colors.count / 3
        let transparent = control.transparent
        try canvas.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
            var index = 0
            let passes = packed & 0x40 == 0 ? [(0, 1)] : [(0, 8), (4, 8), (2, 4), (1, 2)]
            for (start, step) in passes {
                for row in Swift.stride(from: start, to: h, by: step) {
                    var offset = (y + row) * stride + x * 4
                    for _ in 0..<w {
                        let color = indices[index]
                        if color != transparent {
                            guard Int(color) < tableCount else { throw ImageError("GIF color index out of range") }
                            let source = colors.lowerBound + Int(color) * 3
                            dst[offset] = bytes[source]
                            dst[offset + 1] = bytes[source + 1]
                            dst[offset + 2] = bytes[source + 2]
                            dst[offset + 3] = 255
                        }
                        index += 1
                        offset += 4
                    }
                }
            }
        }
        let frame = AnimatedImageFrame(
            decodedWidth: UInt32(width), height: UInt32(height),
            rgba: canvas,
            durationSeconds: control.delay
        )
        if let previous {
            canvas = previous
        } else if control.dispose == 2 {
            for row in y..<(y + h) {
                let offset = row * stride + x * 4
                canvas.resetBytes(in: offset..<(offset + w * 4))
            }
        }
        control = Control()
        return frame
    }

    /// GIF codes are LSB-first, can cross sub-blocks and grow from their minimum to twelve
    /// bits. Prefix entries are strictly older dictionary entries. Never expand past the
    /// declared patch size, even for a malicious chain or a missing end code.
    private func expandLZW(_ blocks: Range<Int>, bits: Int, count: Int) throws -> [UInt8] {
        let invalid = ImageError("Invalid GIF LZW data")
        guard (1...8).contains(bits) else { throw invalid }
        let clear = 1 << bits, stop = clear + 1
        var size = bits + 1, next = stop + 1
        var prefix = [UInt16](repeating: 0, count: 4096)
        var suffix = [UInt8](repeating: 0, count: 4096)
        var stack: [UInt8] = []
        stack.reserveCapacity(4096)
        var output: [UInt8] = []
        output.reserveCapacity(count)
        var old: Int?
        var startByte: UInt8 = 0
        var cursor = blocks.lowerBound, remaining = 0, held = 0, available = 0
        while output.count < count {
            while available < size {
                guard cursor < blocks.upperBound else { throw invalid }
                if remaining == 0 {
                    remaining = Int(bytes[cursor])
                    cursor += 1
                    guard remaining > 0, cursor < blocks.upperBound else { throw invalid }
                }
                held |= Int(bytes[cursor]) << available
                available += 8
                cursor += 1
                remaining -= 1
            }
            let code = held & ((1 << size) - 1)
            held >>= size
            available -= size
            if code == clear {
                size = bits + 1
                next = stop + 1
                old = nil
                continue
            }
            guard code != stop, code <= next else { throw invalid }
            var entry = code
            stack.removeAll(keepingCapacity: true)
            if entry == next {
                guard let old else { throw invalid }
                stack.append(startByte)
                entry = old
            }
            while entry > stop {
                guard entry < next, stack.count < 4096 else { throw invalid }
                stack.append(suffix[entry])
                entry = Int(prefix[entry])
            }
            guard entry < clear, stack.count < count - output.count else { throw invalid }
            startByte = UInt8(entry)
            output.append(startByte)
            output.append(contentsOf: stack.reversed())
            if let old, next < 4096 {
                prefix[next] = UInt16(old)
                suffix[next] = startByte
                next += 1
                if next == 1 << size, size < 12 { size += 1 }
            }
            old = code
        }
        return output
    }
}
