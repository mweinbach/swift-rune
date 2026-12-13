// WOFF2 transformed glyph, location, and horizontal metrics tables.
// See rune-text/src/fonts/woff2/glyf.rs.
extension Array where Element == UInt8 {
    mutating func woffWord(_ value: Int) {
        append(UInt8(truncatingIfNeeded: value >> 8))
        append(UInt8(truncatingIfNeeded: value))
    }

    mutating func woffLong(_ value: UInt32) {
        woffWord(Int(value >> 16))
        woffWord(Int(value & 0xffff))
    }
}

extension WOFF2 {
    struct GlyphTables {
        let outlines: [UInt8]
        let locations: [UInt8]
        let indexFormat: Int
        let xMins: [Int16]
    }

    /// Decode one point as relative coordinates. The high bit of the flag
    /// is kept separate since it marks an off-curve control point.
    private static func triplet(_ flag: UInt8, _ stream: inout Cursor) throws -> (Int, Int) {
        let code = Int(flag & 0x7f)
        let b0 = Int(try stream.byte())
        if code < 20 {
            let mag = ((code % 10) >> 1) * 256 + b0
            let delta = code & 1 == 0 ? -mag : mag
            return code < 10 ? (0, delta) : (delta, 0)
        }
        let dx: Int, dy: Int
        switch code {
        case ..<84:
            let k = code - 20
            dx = 1 + (k & 0x30) + (b0 >> 4)
            dy = 1 + ((k & 0x0c) << 2) + (b0 & 0x0f)
        case ..<120:
            let group = (code - 84) >> 2
            dx = 1 + (group / 3) * 256 + b0
            dy = 1 + (group % 3) * 256 + Int(try stream.byte())
        case ..<124:
            let b1 = Int(try stream.byte())
            dx = (b0 << 4) | (b1 >> 4)
            dy = ((b1 & 0x0f) << 8) | Int(try stream.byte())
        default:
            dx = (b0 << 8) | Int(try stream.byte())
            dy = try stream.u16()
        }
        return (code & 1 == 0 ? -dx : dx, code & 2 == 0 ? -dy : dy)
    }

    /// Return the TrueType flags for the encoded axis, including SAME when
    /// a zero delta lets us omit the coordinate entirely.
    private static func emitDelta(
        _ delta: Int, short: UInt8, same: UInt8, into coords: inout [UInt8]
    ) throws -> UInt8 {
        if delta == 0 { return same }
        if abs(delta) <= 255 {
            coords.append(UInt8(abs(delta)))
            return delta > 0 ? short | same : short
        }
        guard Int16(exactly: delta) != nil else { throw Failure.invalidTransform("glyph delta outside i16 range") }
        coords.woffWord(delta)
        return 0
    }

    private static func encodeFlags(_ flags: [UInt8], into glyph: inout [UInt8]) {
        var start = 0
        while start < flags.count {
            let flag = flags[start]
            var end = start + 1
            while end < flags.count, end - start < 256, flags[end] == flag { end += 1 }
            if end - start >= 3 {
                glyph.append(flag | 0x08)
                glyph.append(UInt8(end - start - 1))
            } else {
                glyph.append(flag)
                if end - start == 2 { glyph.append(flag) }
            }
            start = end
        }
    }

    private static func copyComponents(_ stream: inout Cursor, into glyph: inout [UInt8]) throws -> Bool {
        var instructions = false
        for _ in 0..<4096 {
            let flags = try stream.u16()
            if flags & 0x0100 != 0 { instructions = true }
            let argBytes = flags & 0x0001 != 0 ? 4 : 2
            let scaleBytes: Int
            if flags & 0x0008 != 0 { scaleBytes = 2 }
            else if flags & 0x0040 != 0 { scaleBytes = 4 }
            else if flags & 0x0080 != 0 { scaleBytes = 8 }
            else { scaleBytes = 0 }
            glyph.woffWord(flags)
            glyph.append(contentsOf: try stream.read(2 + argBytes + scaleBytes))
            if flags & 0x0020 == 0 { return instructions }
        }
        throw Failure.invalidTransform("composite glyph exceeds component limit")
    }

    static func reconstructGlyphs(_ data: Bytes, locaLength: Int, limit: Int) throws -> GlyphTables {
        var stream = Cursor(data)
        guard try stream.u16() == 0 else {
            throw Failure.invalidTransform("non-zero reserved field in transformed glyf")
        }
        let options = try stream.u16()
        guard options <= 1 else { throw Failure.invalidTransform("unsupported optionFlags in transformed glyf") }
        let count = try stream.u16(), format = try stream.u16()
        guard count > 0 else { throw Failure.invalidTransform("transformed glyf has zero glyphs") }
        guard format <= 1 else { throw Failure.invalidTransform("invalid indexFormat in transformed glyf") }
        let align = format == 0 ? 2 : 4
        let expected = (count + 1) * align
        guard locaLength == 0 || locaLength == expected else {
            throw Failure.invalidTransform("loca origLength disagrees with glyf numGlyphs/indexFormat")
        }
        guard expected <= limit else { throw Failure.sizeLimitExceeded(limit: limit) }
        let sizes = try (0..<7).map { _ in Int(clamping: try stream.u32()) }
        var contours = Cursor(try stream.read(sizes[0]))
        var points = Cursor(try stream.read(sizes[1]))
        var flags = Cursor(try stream.read(sizes[2]))
        var glyphs = Cursor(try stream.read(sizes[3]))
        var components = Cursor(try stream.read(sizes[4]))
        var boxes = Cursor(try stream.read(sizes[5]))
        var instructions = Cursor(try stream.read(sizes[6]))
        let overlap: Bytes = options == 1 ? try stream.read((count + 7) / 8) : []
        let bitmapLength = ((count + 31) / 32) * 4
        guard boxes.remaining >= bitmapLength else {
            throw Failure.invalidTransform("bboxStream shorter than bboxBitmap")
        }
        let bboxMap = try boxes.read(bitmapLength)
        func bit(_ bits: Bytes, _ id: Int) -> Bool {
            bits[bits.startIndex + (id >> 3)] & (0x80 >> (id & 7)) != 0
        }

        var result = [UInt8](), offsets = [Int](), xMins = [Int16]()
        result.reserveCapacity(min(data.count, 256 * 1024, limit - expected))
        offsets.reserveCapacity(count + 1)
        xMins.reserveCapacity(count)
        // Reuse one scratch glyph across all outlines. Transcode deltas
        // directly to TrueType streams without retaining a second point list.
        var glyph = [UInt8](), endpoints = [Int](), ttFlags = [UInt8]()
        var xCoords = [UInt8](), yCoords = [UInt8]()
        for id in 0..<count {
            offsets.append(result.count)
            let n = try contours.i16()
            let hasBounds = bit(bboxMap, id)
            if n == 0 {
                guard !hasBounds else { throw Failure.invalidTransform("empty glyph must not have explicit bbox") }
                xMins.append(0)
                continue
            }
            guard n >= -1 else { throw Failure.invalidTransform("invalid negative contour count") }
            glyph.removeAll(keepingCapacity: true)
            glyph.woffWord(n)
            var xMin = Int.max, yMin = Int.max, xMax = Int.min, yMax = Int.min
            if n > 0 {
                endpoints.removeAll(keepingCapacity: true)
                var total = 0
                for _ in 0..<n {
                    let size = try points.uint255()
                    guard size != 0 else { throw Failure.invalidTransform("empty contour in simple glyph") }
                    total += size
                    guard total <= 65_535 else { throw Failure.invalidTransform("invalid simple glyph point count") }
                    endpoints.append(total - 1)
                }
                ttFlags.removeAll(keepingCapacity: true)
                xCoords.removeAll(keepingCapacity: true)
                yCoords.removeAll(keepingCapacity: true)
                var x = 0, y = 0
                for i in 0..<total {
                    let flag = try flags.byte()
                    let (dx, dy) = try triplet(flag, &glyphs)
                    x += dx
                    y += dy
                    guard Int16(exactly: x) != nil, Int16(exactly: y) != nil else {
                        throw Failure.invalidTransform("glyph coordinate outside i16 range")
                    }
                    xMin = min(xMin, x)
                    yMin = min(yMin, y)
                    xMax = max(xMax, x)
                    yMax = max(yMax, y)
                    var tt: UInt8 = flag & 0x80 == 0 ? 1 : 0
                    if i == 0, !overlap.isEmpty, bit(overlap, id) { tt |= 0x40 }
                    tt |= try emitDelta(dx, short: 2, same: 16, into: &xCoords)
                    tt |= try emitDelta(dy, short: 4, same: 32, into: &yCoords)
                    ttFlags.append(tt)
                }
            } else if !hasBounds {
                throw Failure.invalidTransform("composite glyph missing explicit bbox")
            }
            if hasBounds {
                xMin = try boxes.i16()
                yMin = try boxes.i16()
                xMax = try boxes.i16()
                yMax = try boxes.i16()
            }
            xMins.append(Int16(xMin))
            glyph.woffWord(xMin)
            glyph.woffWord(yMin)
            glyph.woffWord(xMax)
            glyph.woffWord(yMax)
            let hasInstructions: Bool
            if n > 0 {
                for end in endpoints { glyph.woffWord(end) }
                hasInstructions = true
            } else {
                hasInstructions = try copyComponents(&components, into: &glyph)
            }
            if hasInstructions {
                let len = try glyphs.uint255()
                glyph.woffWord(len)
                glyph.append(contentsOf: try instructions.read(len))
            }
            if n > 0 {
                encodeFlags(ttFlags, into: &glyph)
                glyph.append(contentsOf: xCoords)
                glyph.append(contentsOf: yCoords)
            }
            while glyph.count % align != 0 { glyph.append(0) }
            guard glyph.count <= limit - expected - result.count else {
                throw Failure.sizeLimitExceeded(limit: limit)
            }
            result.append(contentsOf: glyph)
        }
        offsets.append(result.count)
        // Re-encoding can increase a short loca's range. Promote both the
        // offset table and its head.indexToLocFormat in that case.
        let indexFormat = result.count > 65_535 * 2 ? 1 : format
        let size = offsets.count * (indexFormat == 0 ? 2 : 4)
        guard size <= limit - result.count else { throw Failure.sizeLimitExceeded(limit: limit) }
        var locations = [UInt8]()
        locations.reserveCapacity(size)
        for offset in offsets {
            if indexFormat == 0 { locations.woffWord(offset / 2) }
            else { locations.woffLong(UInt32(offset)) }
        }
        return GlyphTables(outlines: result, locations: locations, indexFormat: indexFormat, xMins: xMins)
    }

    static func untransformedXMins(
        glyf: Bytes, loca: Bytes, head: Bytes, maxp: Bytes
    ) throws -> [Int16] {
        guard head.count >= 54, maxp.count >= 6 else {
            throw Failure.invalidTransform("head or maxp too short for hmtx")
        }
        var countBytes = Cursor(maxp.dropFirst(4)), formatBytes = Cursor(head.dropFirst(50))
        let count = try countBytes.u16(), format = try formatBytes.u16()
        guard format <= 1 else { throw Failure.invalidTransform("invalid head.indexToLocFormat for hmtx") }
        guard loca.count >= (count + 1) * (format == 0 ? 2 : 4) else {
            throw Failure.invalidTransform("loca table too short for numGlyphs")
        }
        var offsets = Cursor(loca)
        func nextOffset() throws -> Int {
            format == 0 ? try offsets.u16() * 2 : Int(clamping: try offsets.u32())
        }
        var start = try nextOffset()
        return try (0..<count).map { _ in
            let end = try nextOffset()
            defer { start = end }
            guard start <= end && end <= glyf.count else {
                throw Failure.invalidTransform("loca offset out of glyf bounds")
            }
            if start == end { return 0 }
            guard end - start >= 10 else { throw Failure.invalidTransform("glyf entry shorter than 10-byte header") }
            var bbox = Cursor(glyf.dropFirst(start + 2))
            return Int16(try bbox.i16())
        }
    }

    static func reconstructHmtx(
        _ data: Bytes, hhea: Bytes, maxp: Bytes, xMins: [Int16], limit: Int
    ) throws -> [UInt8] {
        guard hhea.count >= 36 else { throw Failure.invalidTransform("hhea table shorter than 36 bytes") }
        guard maxp.count >= 6 else { throw Failure.invalidTransform("maxp table shorter than 6 bytes") }
        var h = Cursor(hhea.dropFirst(34)), m = Cursor(maxp.dropFirst(4))
        let metrics = try h.u16(), count = try m.u16()
        guard metrics > 0, metrics <= count else { throw Failure.invalidTransform("invalid hhea.numberOfHMetrics") }
        guard xMins.count == count else { throw Failure.invalidTransform("glyf numGlyphs disagrees with maxp.numGlyphs") }
        var cursor = Cursor(data)
        let flags = try cursor.byte()
        guard (1...3).contains(flags) else { throw Failure.invalidTransform("invalid transformed hmtx flags") }
        let length = 2 * (metrics + count)
        guard length <= limit else { throw Failure.sizeLimitExceeded(limit: limit) }
        var advances = Cursor(try cursor.read(metrics * 2)), result = [UInt8]()
        result.reserveCapacity(length)
        for i in 0..<count {
            if i < metrics { result.woffWord(try advances.u16()) }
            let fromXMin = flags & (i < metrics ? 1 : 2) != 0
            result.woffWord(fromXMin ? Int(xMins[i]) : try cursor.i16())
        }
        guard cursor.remaining == 0 else { throw Failure.invalidTransform("trailing bytes in transformed hmtx") }
        return result
    }
}
