// OpenType and TrueType collection assembly for rune-text/src/fonts/woff2/sfnt.rs.
extension WOFF2 {
    static func checksum(_ bytes: Bytes) -> UInt32 {
        var result: UInt32 = 0
        let start = bytes.startIndex, end = bytes.endIndex
        var i = start
        while end - i >= 4 {
            let high = UInt32(bytes[i]) << 24 | UInt32(bytes[i + 1]) << 16
            let low = UInt32(bytes[i + 2]) << 8 | UInt32(bytes[i + 3])
            result &+= high | low
            i += 4
        }
        while i < end {
            result &+= UInt32(bytes[i]) << (24 - ((i - start) & 3) * 8)
            i += 1
        }
        return result
    }

    private struct OutlineKey: Hashable {
        let g: Int
        let l: Int
    }

    /// The same transformed hmtx entry can yield different bytes for two
    /// faces when either the outlines or their dependent metrics differ.
    private enum Key: Hashable {
        case entry(Int)
        case outlines(OutlineKey)
        case locations(OutlineKey)
        case metrics(Int, Int, Int, OutlineKey, Int?)
        case header(Int, Int?)
    }

    private struct Payload {
        let offset: Int
        let sum: UInt32
        let bytes: Bytes
    }

    /// Count padded storage once for each shared payload. Reserve all raw
    /// payloads up front so reconstruction cannot use their output budget.
    private struct Store {
        let entries: [Entry]
        let raw: [Bytes]
        let limit: Int
        var remaining: Int
        var nextOffset: Int
        var tables = [Payload]()
        var indices = [Key: Int]()
        var glyphs = [OutlineKey: GlyphTables]()

        mutating func charge(_ length: Int) throws {
            let cost = padded(length)
            guard cost <= remaining else { throw Failure.sizeLimitExceeded(limit: limit) }
            remaining -= cost
        }

        mutating func insert(_ bytes: Bytes, key: Key) throws -> Int {
            let step = padded(bytes.count)
            guard step <= limit - nextOffset else { throw Failure.sizeLimitExceeded(limit: limit) }
            let idx = tables.count
            tables.append(Payload(offset: nextOffset, sum: checksum(bytes), bytes: bytes))
            nextOffset += step
            indices[key] = idx
            return idx
        }

        mutating func materialize(_ face: Face) throws -> [(UInt32, Int)] {
            let tags = Dictionary(uniqueKeysWithValues: face.indices.map { (entries[$0].tag, $0) })
            let g = tags[glyf], l = tags[loca]
            let transformed = g.map { entries[$0].transformed } ?? false
            guard transformed == (l.map { entries[$0].transformed } ?? false) else {
                throw Failure.invalidTransform("glyf and loca transform flags must match")
            }
            var cached: GlyphTables?
            var keys = [UInt32: Key]()
            if transformed, let g, let l {
                let key = OutlineKey(g: g, l: l)
                if let hit = glyphs[key] {
                    cached = hit
                } else {
                    let tables = try reconstructGlyphs(raw[g], locaLength: entries[l].origLen, limit: remaining)
                    try charge(tables.outlines.count)
                    try charge(tables.locations.count)
                    glyphs[key] = tables
                    cached = tables
                }
                keys[glyf] = .outlines(key)
                keys[loca] = .locations(key)
            }

            var metrics: [UInt8]?
            if let h = tags[hmtx], entries[h].transformed {
                guard let a = tags[hhea] else { throw Failure.invalidTransform("transformed hmtx requires hhea") }
                guard let m = tags[maxp] else { throw Failure.invalidTransform("transformed hmtx requires maxp") }
                guard let g else { throw Failure.invalidTransform("transformed hmtx requires glyf") }
                guard let l else { throw Failure.invalidTransform("transformed hmtx requires loca") }
                let header = cached == nil ? tags[head] : nil
                let key = Key.metrics(h, a, m, OutlineKey(g: g, l: l), header)
                keys[hmtx] = key
                if indices[key] == nil {
                    let xMins: [Int16]
                    if let cached { xMins = cached.xMins }
                    else if let header {
                        xMins = try untransformedXMins(glyf: raw[g], loca: raw[l], head: raw[header], maxp: raw[m])
                    } else {
                        throw Failure.invalidTransform("transformed hmtx requires head")
                    }
                    let bytes = try reconstructHmtx(raw[h], hhea: raw[a], maxp: raw[m], xMins: xMins, limit: remaining)
                    try charge(bytes.count)
                    metrics = bytes
                }
            }

            if let h = tags[head] { keys[head] = .header(h, cached?.indexFormat) }
            var directory: [(UInt32, Int)] = []
            directory.reserveCapacity(tags.count)
            for (tag, idx) in tags.sorted(by: { $0.key < $1.key }) {
                let key = keys[tag] ?? .entry(idx)
                if let hit = indices[key] {
                    directory.append((tag, hit))
                    continue
                }
                let bytes: Bytes
                switch key {
                case .entry: bytes = raw[idx]
                case .outlines:
                    guard let cached else { throw Failure.invalidTransform("missing reconstructed glyf") }
                    bytes = cached.outlines[...]
                case .locations:
                    guard let cached else { throw Failure.invalidTransform("missing reconstructed loca") }
                    bytes = cached.locations[...]
                case .metrics:
                    guard let metrics else { throw Failure.invalidTransform("missing reconstructed hmtx") }
                    bytes = metrics[...]
                case .header(_, let format):
                    guard raw[idx].count >= 54 else { throw Failure.invalidHeader("head table shorter than 54 bytes") }
                    try charge(raw[idx].count)
                    var table = Array(raw[idx])
                    for i in 8..<12 { table[i] = 0 }
                    if let format {
                        table[50] = 0
                        table[51] = UInt8(format)
                    }
                    bytes = table[...]
                }
                directory.append((tag, try insert(bytes, key: key)))
            }
            return directory
        }
    }

    static func assemble(
        _ faces: [Face], version: UInt32?, entries: [Entry], raw: [Bytes], limit: Int
    ) throws -> [UInt8] {
        let collectionHeader = 12 + 4 * faces.count + (version == ttVersion2 ? 12 : 0)
        var header = version == nil ? 0 : collectionHeader
        var faceOffsets = [Int]()
        for face in faces {
            faceOffsets.append(header)
            header += 12 + 16 * face.indices.count
        }
        guard header <= limit else { throw Failure.sizeLimitExceeded(limit: limit) }
        var cache = Store(entries: entries, raw: raw, limit: limit, remaining: limit - header, nextOffset: header)
        var charged = Set<Int>()
        for face in faces {
            for idx in face.indices where !entries[idx].transformed && entries[idx].tag != head {
                if charged.insert(idx).inserted { try cache.charge(raw[idx].count) }
            }
        }
        var directories = [[(UInt32, Int)]]()
        do {
            for face in faces { directories.append(try cache.materialize(face)) }
        } catch Failure.sizeLimitExceeded {
            // Internal table decoders see a shrinking budget. Report the
            // caller's original limit, independent of reconstruction order.
            throw Failure.sizeLimitExceeded(limit: limit)
        }

        var out = [UInt8]()
        out.reserveCapacity(cache.nextOffset)
        if let version {
            out.woffLong(collection)
            out.woffLong(version)
            out.woffLong(UInt32(faces.count))
            for offset in faceOffsets { out.woffLong(UInt32(offset)) }
            if version == ttVersion2 { out.append(contentsOf: repeatElement(0, count: 12)) }
        }
        var headOffset: Int?
        for (face, directory) in zip(faces, directories) {
            let n = directory.count
            let selector = Int.bitWidth - 1 - n.leadingZeroBitCount
            let search = 16 << selector
            out.woffLong(face.flavor)
            out.woffWord(n)
            out.woffWord(search)
            out.woffWord(selector)
            out.woffWord(n * 16 - search)
            for (tag, index) in directory {
                let payload = cache.tables[index]
                if tag == head { headOffset = payload.offset }
                out.woffLong(tag)
                out.woffLong(payload.sum)
                out.woffLong(UInt32(payload.offset))
                out.woffLong(UInt32(payload.bytes.count))
            }
        }
        for table in cache.tables {
            out.append(contentsOf: table.bytes)
            while out.count & 3 != 0 { out.append(0) }
        }
        if version == nil, let offset = headOffset {
            let adjustment = 0xB1B0_AFBA &- checksum(out[...])
            for i in 0..<4 { out[offset + 8 + i] = UInt8(truncatingIfNeeded: adjustment >> (24 - i * 8)) }
        }
        return out
    }
}
