import Foundation
import Testing
@testable import Rune

@Suite("WOFF2 transformed fonts and bounded reconstruction")
struct WOFF2Tests {
    private struct Table {
        let flags: UInt8
        let bytes: [UInt8]
        let origLength: Int
        let transformed: Bool
        let tag: [UInt8]

        init(_ flags: UInt8, _ bytes: [UInt8], length: Int? = nil, tag: [UInt8] = []) {
            self.flags = flags
            self.bytes = bytes
            self.origLength = length ?? bytes.count
            self.transformed = length != nil
            self.tag = tag
        }
    }

    private func uint(_ bytes: [UInt8], _ offset: Int, _ count: Int = 4) -> Int {
        bytes[offset..<(offset + count)].reduce(0) { ($0 << 8) | Int($1) }
    }

    private func storedBrotli(_ raw: [UInt8]) -> [UInt8] {
        // 16-bit window, uncompressed meta-blocks, then ISLASTEMPTY.
        if raw.isEmpty { return [6] }
        var result = [UInt8]()
        for offset in stride(from: 0, to: raw.count, by: 65_536) {
            let len = min(raw.count - offset, 65_536)
            let prefix = ((len - 1) | 0x10000) << (offset == 0 ? 4 : 3)
            for i in 0..<3 { result.append(UInt8(truncatingIfNeeded: prefix >> (i * 8))) }
            result.append(contentsOf: raw[offset..<(offset + len)])
        }
        result.append(3)
        return result
    }

    private func build(
        _ tables: [Table], faces: [[UInt8]] = [], v2: Bool = false,
        total: UInt32 = 512, compressed: [UInt8]? = nil
    ) -> [UInt8] {
        var directory = [UInt8]()
        func base128(_ value: Int, _ continuation: Bool = false) {
            if value >= 128 { base128(value >> 7, true) }
            directory.append(UInt8(value & 127) | (continuation ? 0x80 : 0))
        }
        for table in tables {
            directory.append(table.flags)
            directory.append(contentsOf: table.tag)
            base128(table.origLength)
            if table.transformed { base128(table.bytes.count) }
        }
        if !faces.isEmpty {
            directory.woffLong(v2 ? 0x20000 : 0x10000)
            directory.append(UInt8(faces.count))
            for face in faces {
                directory.append(UInt8(face.count))
                directory.woffLong(0x10000)
                directory.append(contentsOf: face)
            }
        }
        let compressed = compressed ?? storedBrotli(tables.flatMap(\.bytes))
        var file = Array("wOF2".utf8)
        file.woffLong(faces.isEmpty ? 0x10000 : 0x7474_6366)
        file.woffLong(UInt32((48 + directory.count + compressed.count + 3) & ~3))
        file.woffWord(tables.count)
        file.woffWord(0)
        file.woffLong(total)
        file.woffLong(UInt32(compressed.count))
        file.append(contentsOf: repeatElement(0, count: 24))
        file.append(contentsOf: directory)
        file.append(contentsOf: compressed)
        while file.count % 4 != 0 { file.append(0) }
        return file
    }

    private var head: Table {
        var data = [UInt8](repeating: 0, count: 54)
        data[1] = 1
        data[12..<16] = [0x5F, 0x0F, 0x3C, 0xF5]
        data[18..<20] = [3, 232]
        return Table(1, data)
    }

    private func triangles(_ count: Int = 2) -> [Table] {
        var hhea = [UInt8](repeating: 0, count: 36)
        hhea[1] = 1
        hhea[4..<8] = [3, 32, 255, 56]
        hhea[35] = 1
        var maxp: [UInt8] = [0, 0, 0x50, 0]
        maxp.woffWord(count)
        var data: [UInt8] = [0, 0, 0, 0]
        data.woffWord(count)
        data.woffWord(0)
        let n = count - 1
        let bitmap = ((count + 31) / 32) * 4
        for length in [count * 2, n, n * 3, n * 6, 0, bitmap, 0] { data.woffLong(UInt32(length)) }
        data.woffWord(0)
        for _ in 0..<n { data.woffWord(1) }
        data.append(contentsOf: repeatElement(3, count: n))
        for _ in 0..<n { data.append(contentsOf: [11, 11, 122]) }
        for _ in 0..<n { data.append(contentsOf: [100, 200, 6, 0x41, 0xF4, 0]) }
        data.append(contentsOf: repeatElement(0, count: bitmap))
        return [
            head, Table(2, hhea), Table(0x43, [3, 2, 88], length: 2 * count + 2), Table(4, maxp),
            Table(10, data, length: max(64, count * 24)), Table(11, [], length: (count + 1) * 2),
        ]
    }

    private func table(_ tag: String, at face: Int = 0, in bytes: [UInt8]) -> ArraySlice<UInt8> {
        for i in 0..<uint(bytes, face + 4, 2) {
            let row = face + 12 + i * 16
            if bytes[row..<(row + 4)].elementsEqual(tag.utf8) {
                let start = uint(bytes, row + 8)
                return bytes[start..<(start + uint(bytes, row + 12))]
            }
        }
        return []
    }

    @Test func transformedMetricsAndOutline() throws {
        let encoded = build(triangles())
        #expect(isWOFF2(encoded))
        let sfnt = try decodeWOFF2(encoded)
        #expect(!isWOFF2(sfnt))
        #expect(WOFF2.checksum(sfnt[...]) == 0xB1B0_AFBA)
        #expect(Array(table("hmtx", in: sfnt)) == [2, 88, 0, 0, 0, 100])
        #expect(Array(table("glyf", in: sfnt).prefix(10)) == [0, 1, 0, 100, 0, 0, 1, 44, 1, 244])
        #expect(Array(table("loca", in: sfnt)) == [0, 0, 0, 0, 0, 11])

        var plain = triangles()
        plain[4] = Table(0xCA, Array(table("glyf", in: sfnt)))
        plain[5] = Table(0xCB, Array(table("loca", in: sfnt)))
        #expect(try decodeWOFF2(build(plain)) == sfnt)
        plain[5] = Table(0xCB, [0, 0, 0, 0, 255, 255])
        #expect(throws: WOFF2Error.invalidTransform("loca offset out of glyf bounds")) {
            try decodeWOFF2(build(plain))
        }
    }

    @Test func collectionsDeduplicateByEntryAndTransformationDependencies() throws {
        let tables = triangles(250)
        for v2 in [false, true] {
            let packed = build(tables, faces: Array(repeating: [0, 1, 2, 3, 4, 5], count: 200), v2: v2)
            let ttc = try decodeWOFF2WithLimit(packed, maxBytes: 32 * 1024)
            #expect(ttc.starts(with: "ttcf".utf8))
            #expect(ttc.count <= 32 * 1024)
            #expect(uint(ttc, 4) == (v2 ? 0x20000 : 0x10000))
            #expect(uint(ttc, 8) == 200)
            let first = uint(ttc, 12), last = uint(ttc, 12 + 199 * 4)
            #expect(first != last)
            let firstMetrics = table("hmtx", at: first, in: ttc)
            let lastMetrics = table("hmtx", at: last, in: ttc)
            #expect(firstMetrics.count == 502)
            #expect(firstMetrics.startIndex == lastMetrics.startIndex)
            #expect(Array(lastMetrics.prefix(6)) == [2, 88, 0, 0, 0, 100])
            #expect(throws: WOFF2Error.sizeLimitExceeded(limit: ttc.count - 1)) {
                try decodeWOFF2(packed, maxBytes: ttc.count - 1)
            }
        }
        var distinct = [head, tables[3]]
        var faces = [[UInt8]]()
        for i in UInt8(0)..<4 {
            distinct.append(contentsOf: tables[4...5])
            faces.append([0, 1, 2 + i * 2, 3 + i * 2])
        }
        #expect(throws: WOFF2Error.sizeLimitExceeded(limit: 16_384)) {
            try decodeWOFF2(build(distinct, faces: faces), maxBytes: 16_384)
        }
        let two = try decodeWOFF2(build([head, head, tables[3]], faces: [[0, 2], [1, 2]]))
        let a = uint(two, 12), b = uint(two, 16)
        #expect(table("head", at: a, in: two).startIndex != table("head", at: b, in: two).startIndex)
        #expect(table("maxp", at: a, in: two).startIndex == table("maxp", at: b, in: two).startIndex)
    }

    @Test func rejectsHostileOrMalformedInput() throws {
        #expect(MAX_WOFF2_DECOMPRESSED_BYTES == 64 * 1024 * 1024)
        #expect(throws: WOFF2Error.invalidSignature) { try decodeWOFF2([]) }
        #expect(throws: WOFF2Error.invalidSignature) { try decodeWOFF2(Array("wOFF1234".utf8)) }
        #expect(throws: WOFF2Error.truncatedInput) { try decodeWOFF2(Array("wOF2short".utf8)) }
        let valid = build([head])
        #expect(throws: WOFF2Error.sizeLimitExceeded(limit: 64)) { try decodeWOFF2(valid, maxBytes: 64) }
        #expect(throws: WOFF2Error.invalidHeader("length field does not match input size")) {
            try decodeWOFF2(valid + [0])
        }
        var reserved = valid
        reserved[14] = 1
        #expect(throws: WOFF2Error.invalidHeader("reserved field must be zero")) { try decodeWOFF2(reserved) }
        #expect(throws: WOFF2Error.invalidTableDirectory("unsupported table transform version")) {
            try decodeWOFF2(build([Table(65, head.bytes)]))
        }
        #expect(throws: WOFF2Error.invalidTableDirectory("duplicate table tag")) {
            try decodeWOFF2(build([head, head]))
        }
        #expect(throws: WOFF2Error.invalidCollection("table index out of bounds")) {
            try decodeWOFF2(build([head], faces: [[1]]))
        }
        #expect(throws: WOFF2Error.brotliDecompressFailed) {
            try decodeWOFF2(build([head], compressed: [255, 255, 255, 255]))
        }
        #expect(throws: WOFF2Error.decompressedSizeMismatch(expected: 54, actual: 53)) {
            try decodeWOFF2(build([head], compressed: storedBrotli(Array(head.bytes.dropLast()))))
        }
        let bomb: [UInt8] = [155, 255, 255, 31, 248, 39, 0, 226, 177, 64, 32, 247, 254, 3]
        #expect(throws: WOFF2Error.decompressedSizeMismatch(expected: 54, actual: 55)) {
            try decodeWOFF2(build([head], compressed: bomb), maxBytes: 65_536)
        }
        #expect(throws: WOFF2Error.sizeLimitExceeded(limit: 65_536)) {
            try decodeWOFF2(build([head], total: 2_097_216, compressed: bomb), maxBytes: 65_536)
        }
        for i in 0..<valid.count { #expect(throws: WOFF2Error.self) { try decodeWOFF2(Array(valid.prefix(i))) } }
    }

    @Test func compositeOverlapAndInstructions() throws {
        // One outline point with the overlap flag followed by a component
        // referencing it. Both carry their own bytecode.
        var stream: [UInt8] = [0, 0, 0, 1, 0, 2, 0, 0]
        let parts: [[UInt8]] = [
            [0, 1, 255, 255], [1], [11], [10, 1, 2],
            [1, 2, 0, 0, 5, 8], [64, 0, 0, 0, 0, 15, 0, 8, 0, 15, 0, 8], [0x18, 0xB0, 0],
        ]
        for bytes in parts { stream.woffLong(UInt32(bytes.count)) }
        for bytes in parts { stream.append(contentsOf: bytes) }
        stream.append(128)
        let decoded = try WOFF2.reconstructGlyphs(stream[...], locaLength: 6, limit: 512)
        #expect(decoded.xMins == [10, 15])
        #expect(Array(decoded.outlines[14..<18]) == [0x18, 0x73, 10, 0])
        #expect(Array(decoded.outlines.suffix(4)) == [0, 2, 0xB0, 0])
        #expect(throws: WOFF2Error.invalidTransform("loca origLength disagrees with glyf numGlyphs/indexFormat")) {
            try WOFF2.reconstructGlyphs(stream[...], locaLength: 8, limit: 512)
        }
    }

    #if !os(WASI)
    @Test func bundledOpenTypeRoundTripAndRegistration() throws {
        let url = try #require(DefaultFonts.fontURL(named: "Inter-Regular"))
        let source = try Data(contentsOf: url)
        let bytes = Array(source)
        var tables = [Table]()
        for i in 0..<uint(bytes, 4, 2) {
            let row = 12 + i * 16
            let tag = Array(bytes[row..<(row + 4)])
            let name = String(decoding: tag, as: UTF8.self)
            let contents = Array(table(name, in: bytes))
            tables.append(Table(name == "glyf" || name == "loca" ? 255 : 63, contents, tag: tag))
        }
        let compressed = Data(build(tables, total: UInt32(bytes.count)))
        let decoded = try decodeWOFF2(compressed)
        #expect(decodeOwnedFace(compressed) == decoded)
        #expect(decodeOwnedFace(decoded) == decoded)
        let full = FullFaceRegistry()
        let batch = full.arrive([compressed, decoded, compressed])
        #expect(batch.added == 1 && batch.families == ["Inter"])
        #expect(full.data == [decoded])
        var aliases = FamilyAliases()
        #expect(aliases.recordFontData(compressed) == ["Inter"])
        #expect(WOFF2.checksum(Array(decoded)[...]) == 0xB1B0_AFBA)
        #expect(decodeIfWOFF2(source) == source)
        #expect(decodeIfWOFF2(compressed, maxBytes: 1024) == nil)
        let epoch = fontEpoch()
        withFonts([compressed], sans: "Inter", mono: "") {
            #expect(FontFamiliesRegistry.snapshot().fonts == [decoded])
            #expect(FontFamiliesRegistry.snapshot().aliases.resolveCanonical("Inter") == "Inter")
        }
        #expect(epoch == fontEpoch())
    }
    #endif
}
