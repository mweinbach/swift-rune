import Foundation

extension OpenEXR {
    static func alpha(_ value: Float) -> UInt8 {
        guard value.isFinite else { return 0 }
        return UInt8((min(1, max(0, value)) * 255).rounded())
    }

    static func decode(
        _ data: Data, id: String, maxPx: UInt32?, limits: ImageLimits, alive: () -> Bool
    ) throws -> DecodedImage {
        #if ExrImages && !os(WASI)
        do {
            let bytes = Array(data)
            let budget = maxPx == nil ? limits : limits.forSourceDecode
            let info = try header(bytes, limits: budget)
            guard let index = info.preferred else { throw invalid("image has no flat RGB channels") }
            let part = info.parts[index]
            let (w, h) = info.dimensions
            let (tw, th) = LinearMipGenerator.scaledDimensions(width: w, height: h, maxPx: maxPx ?? 0)
            guard limits.fits(width: tw, height: th) else { throw overBudget }
            let directory = try ChunkTable(info, index: index, bytes: bytes)
            guard alive() else { throw ImageError("image decode cancelled") }
            var rgba = try directory.rgba(part: part, bytes: bytes, limits: budget, alive: alive)
            if (tw, th) != (w, h) {
                (_, _, rgba) = try LinearMipGenerator.downsampleRGBATo(
                    width: w, height: h, bytes: rgba, targetWidth: tw, targetHeight: th,
                    maxSourceSide: limits.maxSourceSide
                )
            }
            guard alive() else { throw ImageError("image decode cancelled") }
            let frame = AnimatedImageFrame(decodedWidth: tw, height: th, rgba: Data(rgba), durationSeconds: 0.1)
            return DecodedImage(id: id, width: tw, height: th, mips: [], frames: [frame],
                                gamut: .srgb, generateMips: limits.mips)
        } catch let error as ImageLoadError {
            throw ImageError(error.message)
        }
        #else
        throw ImageError("OpenEXR images need Rune's ExrImages trait")
        #endif
    }
}

#if ExrImages && !os(WASI)
extension OpenEXR {
    static func product(_ lhs: Int, _ rhs: Int) throws -> Int {
        let (result, overflow) = lhs.multipliedReportingOverflow(by: rhs)
        guard !overflow else { throw overBudget }
        return result
    }

    /// A tiled file may also carry reduced mip or rip levels. Validate their
    /// contribution to the directory while decoding just the main resolution.
    struct Grid {
        let blockWidth, blockHeight: Int
        let columns, rows, count: Int

        init(part: Part, maxEntries: Int) throws {
            guard let compression = part.compression, compression <= 9 else {
                throw invalid("missing or unsupported compression method")
            }
            guard let width = Int(exactly: part.data.width), let height = Int(exactly: part.data.height) else {
                throw overBudget
            }
            if part.tiled {
                guard let tile = part.tiles, let w = Int(exactly: tile.width), let h = Int(exactly: tile.height),
                      w > 0, h > 0, tile.flags & 0xec == 0, tile.flags & 3 != 3 else {
                    throw invalid("invalid tile dimensions or level mode")
                }
                blockWidth = w
                blockHeight = h
                columns = 1 + (width - 1) / w
                rows = 1 + (height - 1) / h
                func levels(_ size: Int) -> [Int] {
                    var result = [size]
                    if tile.flags & 3 != 0 {
                        while let last = result.last, last > 1 {
                            let roundUp = tile.flags & 0x10 != 0 && last % 2 != 0
                            result.append(last / 2 + (roundUp ? 1 : 0))
                        }
                    }
                    return result
                }
                var total = 0
                func add(_ x: Int, _ y: Int) throws {
                    let n = try product(1 + (x - 1) / w, 1 + (y - 1) / h)
                    guard n <= maxEntries - total else { throw invalid("truncated tile directory") }
                    total += n
                }
                let widths = levels(width), heights = levels(height)
                if tile.flags & 3 == 2 {
                    for y in heights { for x in widths { try add(x, y) } }
                } else {
                    for i in 0..<max(widths.count, heights.count) {
                        try add(i < widths.count ? widths[i] : 1, i < heights.count ? heights[i] : 1)
                    }
                }
                count = total
            } else {
                blockWidth = width
                blockHeight = [1, 1, 1, 16, 32, 16, 32, 32, 32, 256][Int(compression)]
                columns = 1
                rows = 1 + (height - 1) / blockHeight
                count = rows
            }
            guard count <= maxEntries, part.chunks == nil || part.chunks == UInt32(exactly: count) else {
                throw invalid("invalid chunk count")
            }
        }
    }

    struct ChunkTable {
        let grid: Grid
        let selected: Int?
        let start, end: Int

        init(_ header: Header, index: Int, bytes: [UInt8]) throws {
            var position = header.tableOffset
            var found: (Grid, Int)?
            for (i, part) in header.parts.enumerated() {
                let limit = (bytes.count - position) / 8
                let count: Int
                if part.deep {
                    guard let n = part.chunks, let declared = Int(exactly: n), declared > 0, declared <= limit else {
                        throw invalid("invalid deep data directory")
                    }
                    count = declared
                } else {
                    let grid = try Grid(part: part, maxEntries: limit)
                    if i == index { found = (grid, position) }
                    count = grid.count
                }
                position += 8 * count
            }
            guard let found else { throw invalid("missing selected part") }
            grid = found.0
            start = found.1
            end = position
            selected = header.multipart ? index : nil
        }

        func rgba(part: Part, bytes: [UInt8], limits: ImageLimits, alive: () -> Bool) throws -> [UInt8] {
            guard let method = part.compression,
                  part.channels.allSatisfy(\.fullSize),
                  Set(part.channels.map(\.name)).count == part.channels.count else {
                throw invalid("subsampled or duplicate channels")
            }
            let slots = grid.columns * grid.rows
            let width = Int(part.display.width), height = Int(part.display.height)
            let pixels = try product(width, height)
            let total = try product(pixels, 4)
            var offsets = Reader(bytes[start..<end])
            // Check the first pointer before allocating a large canvas.
            var peek = offsets
            guard (UInt64(end)..<UInt64(bytes.count)).contains(try peek.little(UInt64.self)) else {
                throw invalid("missing first image chunk")
            }
            var output = [UInt8](repeating: 0, count: total)
            if !part.hasAlpha {
                for i in stride(from: 3, to: total, by: 4) { output[i] = 255 }
            }
            var seen = [UInt8](repeating: 0, count: (slots + 7) / 8)
            let bytesPerPixel = part.channels.reduce(0) { $0 + $1.bytes }
            for _ in 0..<slots {
                guard alive() else { throw ImageError("image decode cancelled") }
                guard let offset = Int(exactly: try offsets.little(UInt64.self)), offset >= end,
                      offset < bytes.count else { throw invalid("invalid image chunk offset") }
                var chunk = Reader(bytes[offset...])
                if let selected, try chunk.count() != selected { throw invalid("wrong chunk part") }
                let col: Int, row: Int
                if part.tiled {
                    col = try chunk.count()
                    row = try chunk.count()
                    guard try chunk.count() == 0, try chunk.count() == 0 else { throw invalid("invalid base tile") }
                } else {
                    let y = Int64(try chunk.little(Int32.self)) - part.data.y
                    guard y >= 0, y < Int64(part.data.height), y % Int64(grid.blockHeight) == 0 else {
                        throw invalid("invalid scanline position")
                    }
                    col = 0
                    row = Int(y) / grid.blockHeight
                }
                guard col < grid.columns, row < grid.rows else { throw invalid("tile outside data window") }
                let slot = row * grid.columns + col
                let mask = UInt8(1) << (slot & 7)
                guard seen[slot >> 3] & mask == 0 else { throw invalid("duplicate image chunk") }
                seen[slot >> 3] |= mask
                let x = col * grid.blockWidth, y = row * grid.blockHeight
                let w = min(grid.blockWidth, Int(part.data.width) - x)
                let h = min(grid.blockHeight, Int(part.data.height) - y)
                let count = try product(try product(w, h), bytesPerPixel)
                // Additional channels must not turn one compressed section into an
                // unbounded scratch allocation. Uncompressed input is borrowed.
                let length = try chunk.count()
                let section = try chunk.take(length)
                let raw: ArraySlice<UInt8>
                if count == length {
                    raw = section
                } else {
                    guard UInt64(count) <= max(IMAGE_MAX_ALLOC, limits.effectiveMaxAlloc) else { throw overBudget }
                    raw = try unpack(method: method, bytes: section, width: w, height: h,
                                     channels: part.channels, expected: count)[...]
                }
                guard raw.count == count else { throw invalid("incorrect decoded chunk length") }
                store(raw, in: &output, x: x, y: y, width: w, height: h, part: part)
            }
            return output
        }

        private func store(
            _ raw: ArraySlice<UInt8>, in output: inout [UInt8], x: Int, y: Int,
            width: Int, height: Int, part: Part
        ) {
            let originX = Int64(x) + part.data.x - part.display.x
            let originY = Int64(y) + part.data.y - part.display.y
            let lo = max(Int64(0), -originX)
            let hi = min(Int64(width), Int64(part.display.width) - originX)
            guard lo < hi else { return }
            raw.withUnsafeBytes { source in
                var begin = 0
                for line in 0..<height {
                    let displayY = originY + Int64(line)
                    for channel in part.channels {
                        let size = channel.bytes
                        defer { begin += width * size }
                        guard let c = channel.component, displayY >= 0, displayY < Int64(part.display.height) else {
                            continue
                        }
                        var dst = 4 * (Int(displayY) * Int(part.display.width) + Int(originX + lo)) + c
                        for sx in Int(lo)..<Int(hi) {
                            let index = begin + sx * size
                            let sample: Float
                            if channel.type == 1 {
                                let value = source.loadUnaligned(fromByteOffset: index, as: UInt16.self)
                                sample = f16BitsToF32(UInt16(littleEndian: value))
                            } else {
                                let bits = UInt32(littleEndian: source.loadUnaligned(fromByteOffset: index, as: UInt32.self))
                                sample = channel.type == 0 ? Float(bits) : Float(bitPattern: bits)
                            }
                            output[dst] = c == 3 ? alpha(sample) : LinearMipGenerator.linearToSrgb(sample)
                            dst += 4
                        }
                    }
                }
            }
        }
    }
}
#endif
