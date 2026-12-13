// WOFF2 decoding for in-memory, bundled, and file-backed OpenType fonts.
// See rune-text/src/fonts/woff2/mod.rs and the W3C WOFF File Format 2.0.
import Foundation
#if canImport(CRuneBrotli)
import CRuneBrotli
#endif

public let WOFF2_SIGNATURE: UInt32 = 0x774F_4632
public let MAX_WOFF2_DECOMPRESSED_BYTES = 64 * 1024 * 1024

public enum WOFF2Error: Error, Equatable, Sendable, CustomStringConvertible {
    case invalidSignature
    case invalidHeader(String)
    case sizeLimitExceeded(limit: Int)
    case truncatedInput
    case invalidTableDirectory(String)
    case brotliDecompressFailed
    case decompressedSizeMismatch(expected: Int, actual: Int)
    case invalidTransform(String)
    case invalidCollection(String)
    case unsupported

    public var description: String {
        switch self {
        case .invalidSignature: return "Missing wOF2 signature"
        case .invalidHeader(let reason): return "Invalid WOFF2 header (\(reason))"
        case .sizeLimitExceeded(let limit): return "WOFF2 font exceeds maximum allowed size of \(limit) bytes"
        case .truncatedInput: return "Unexpected end of WOFF2 input"
        case .invalidTableDirectory(let reason): return "Invalid WOFF2 table directory (\(reason))"
        case .brotliDecompressFailed: return "WOFF2 Brotli decompression failed"
        case .decompressedSizeMismatch(let expected, let actual):
            return "WOFF2 decompressed size mismatch (expected \(expected), got \(actual))"
        case .invalidTransform(let reason): return "Invalid WOFF2 table transform (\(reason))"
        case .invalidCollection(let reason): return "Invalid WOFF2 collection directory (\(reason))"
        case .unsupported: return "WOFF2 decoding requires CRuneBrotli"
        }
    }
}

public typealias Woff2Error = WOFF2Error

public func isWOFF2<B: Collection>(_ bytes: B) -> Bool where B.Element == UInt8 {
    bytes.starts(with: "wOF2".utf8)
}

/// Expand one WOFF2 font or collection to OpenType bytes. The size limit
/// applies independently to the input, Brotli data, and reconstructed font.
public func decodeWOFF2(
    _ bytes: [UInt8], maxBytes: Int = MAX_WOFF2_DECOMPRESSED_BYTES
) throws -> [UInt8] {
    guard isWOFF2(bytes) else { throw WOFF2Error.invalidSignature }
    #if canImport(CRuneBrotli)
    return try WOFF2.decode(bytes, maxBytes: maxBytes)
    #else
    throw WOFF2Error.unsupported
    #endif
}

public func decodeWOFF2WithLimit(_ bytes: [UInt8], maxBytes: Int) throws -> [UInt8] {
    try decodeWOFF2(bytes, maxBytes: maxBytes)
}

public func decodeWOFF2(
    _ data: Data, maxBytes: Int = MAX_WOFF2_DECOMPRESSED_BYTES
) throws -> Data {
    guard isWOFF2(data) else { throw WOFF2Error.invalidSignature }
    guard data.count <= maxBytes else { throw WOFF2Error.sizeLimitExceeded(limit: maxBytes) }
    return try Data(decodeWOFF2(Array(data), maxBytes: maxBytes))
}

/// Leave SFNT/TTC storage shared. Reject malformed compressed input before
/// letting it reach any native font engine.
func decodeIfWOFF2(_ bytes: Data, maxBytes: Int = MAX_WOFF2_DECOMPRESSED_BYTES) -> Data? {
    guard !bytes.isEmpty, bytes.count <= maxBytes else { return nil }
    return isWOFF2(bytes) ? try? decodeWOFF2(bytes, maxBytes: maxBytes) : bytes
}

enum WOFF2 {
    typealias Bytes = ArraySlice<UInt8>
    typealias Failure = WOFF2Error
    static let collection: UInt32 = 0x7474_6366
    static let ttVersion2: UInt32 = 0x0002_0000
    static let tags: [UInt32] = [
        "cmap", "head", "hhea", "hmtx", "maxp", "name", "OS/2", "post",
        "cvt ", "fpgm", "glyf", "loca", "prep", "CFF ", "VORG", "EBDT",
        "EBLC", "gasp", "hdmx", "kern", "LTSH", "PCLT", "VDMX", "vhea",
        "vmtx", "BASE", "GDEF", "GPOS", "GSUB", "EBSC", "JSTF", "MATH",
        "CBDT", "CBLC", "COLR", "CPAL", "SVG ", "sbix", "acnt", "avar",
        "bdat", "bloc", "bsln", "cvar", "fdsc", "feat", "fmtx", "fvar",
        "gvar", "hsty", "just", "lcar", "mort", "morx", "opbd", "prop",
        "trak", "Zapf", "Silf", "Glat", "Gloc", "Feat", "Sill",
    ].map { $0.utf8.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) } }

    static let head = tags[1], hhea = tags[2], hmtx = tags[3], maxp = tags[4]
    static let glyf = tags[10], loca = tags[11]

    static func isSingle(_ flavor: UInt32) -> Bool {
        flavor == 0x0001_0000 || flavor == 0x4F54_544F || flavor == 0x7472_7565
    }

    static func padded(_ length: Int) -> Int { (length + 3) & ~3 }

    struct Entry {
        let tag: UInt32
        let origLen: Int
        let transformLen: Int
        let transformed: Bool
    }

    struct Face {
        let flavor: UInt32
        let indices: [Int]
    }

    /// All cursors borrow slices of one contiguous buffer. Indices remain
    /// absolute, including in the seven independent transformed glyph streams.
    struct Cursor {
        let bytes: Bytes
        var pos: Int
        var remaining: Int { bytes.endIndex - pos }

        init(_ bytes: Bytes) {
            self.bytes = bytes
            pos = bytes.startIndex
        }

        mutating func read(_ length: Int) throws -> Bytes {
            guard length >= 0, length <= remaining else { throw Failure.truncatedInput }
            defer { pos += length }
            return bytes[pos..<(pos + length)]
        }

        mutating func byte() throws -> UInt8 {
            guard pos < bytes.endIndex else { throw Failure.truncatedInput }
            defer { pos += 1 }
            return bytes[pos]
        }

        mutating func u16() throws -> Int {
            try Int(byte()) << 8 | Int(byte())
        }

        mutating func i16() throws -> Int {
            Int(Int16(truncatingIfNeeded: try u16()))
        }

        mutating func u32() throws -> UInt32 {
            try UInt32(u16()) << 16 | UInt32(u16())
        }

        mutating func base128(limit: Int) throws -> Int {
            var acc: UInt32 = 0
            for i in 0..<5 {
                let b = try byte()
                guard i != 0 || b != 0x80 else {
                    throw Failure.invalidTableDirectory("leading zero in UIntBase128")
                }
                guard acc & 0xFE00_0000 == 0 else {
                    throw Failure.invalidTableDirectory("UIntBase128 overflow")
                }
                acc = (acc << 7) | UInt32(b & 127)
                if b < 128 {
                    guard acc <= limit else { throw Failure.sizeLimitExceeded(limit: limit) }
                    return Int(acc)
                }
            }
            throw Failure.invalidTableDirectory("UIntBase128 exceeds 5 bytes")
        }

        mutating func uint255() throws -> Int {
            let code = try byte()
            switch code {
            case 253: return try u16()
            case 254: return try 506 + Int(byte())
            case 255: return try 253 + Int(byte())
            default: return Int(code)
            }
        }

        mutating func entry(limit: Int) throws -> Entry {
            let flags = try byte()
            let index = Int(flags & 63)
            let version = flags >> 6
            let tag = index == 63 ? try u32() : tags[index]
            let origLen = try base128(limit: limit)
            let transformed: Bool
            switch tag {
            case glyf, loca:
                guard version == 0 || version == 3 else {
                    throw Failure.invalidTableDirectory("invalid glyf/loca transform version")
                }
                transformed = version == 0
            case hmtx:
                guard version <= 1 else {
                    throw Failure.invalidTableDirectory("invalid hmtx transform version")
                }
                transformed = version == 1
            default:
                guard version == 0 else {
                    throw Failure.invalidTableDirectory("unsupported table transform version")
                }
                transformed = false
            }
            let length = transformed ? try base128(limit: limit) : origLen
            guard tag != loca || !transformed || length == 0 else {
                throw Failure.invalidTableDirectory("transformed loca must have zero transformLength")
            }
            return Entry(tag: tag, origLen: origLen, transformLen: length, transformed: transformed)
        }

        mutating func collectionFaces(_ entries: [Entry]) throws -> [Face] {
            let count = try uint255()
            guard (1...256).contains(count) else { throw Failure.invalidCollection("invalid collection numFonts") }
            return try (0..<count).map { _ in
                let n = try uint255()
                guard (1...512).contains(n) else {
                    throw Failure.invalidCollection("invalid collection font numTables")
                }
                let flavor = try u32()
                guard isSingle(flavor) else { throw Failure.invalidCollection("unsupported collection font flavor") }
                var seen = Set<UInt32>()
                let indices = try (0..<n).map { _ -> Int in
                    let idx = try uint255()
                    guard idx < entries.count else { throw Failure.invalidCollection("table index out of bounds") }
                    guard seen.insert(entries[idx].tag).inserted else {
                        throw Failure.invalidCollection("duplicate table tag in collection font")
                    }
                    return idx
                }
                return Face(flavor: flavor, indices: indices)
            }
        }
    }

    #if canImport(CRuneBrotli)
    static func decode(_ input: [UInt8], maxBytes: Int) throws -> [UInt8] {
        // Leave headroom for alignment, even on 32-bit WASI. SFNT offsets
        // and lengths are unsigned 32-bit values irrespective of host width.
        let limit = min(maxBytes, Int.max - 4, Int(clamping: UInt32.max))
        guard input.count <= limit else { throw Failure.sizeLimitExceeded(limit: maxBytes) }
        guard input.count >= 48 else { throw Failure.truncatedInput }
        var cur = Cursor(input[...])
        _ = try cur.u32()
        let flavor = try cur.u32()
        guard isSingle(flavor) || flavor == collection else { throw Failure.invalidHeader("unsupported sfnt flavor") }
        guard try cur.u32() == input.count else { throw Failure.invalidHeader("length field does not match input size") }
        let count = try cur.u16()
        guard (1...512).contains(count) else { throw Failure.invalidHeader("invalid numTables") }
        guard try cur.u16() == 0 else { throw Failure.invalidHeader("reserved field must be zero") }
        let sfntSize = try cur.u32()
        guard sfntSize >= 12 else { throw Failure.invalidHeader("totalSfntSize too small") }
        guard sfntSize <= limit else { throw Failure.sizeLimitExceeded(limit: maxBytes) }
        let compressed = try cur.u32()
        guard compressed > 0 && compressed <= input.count else { throw Failure.invalidHeader("invalid totalCompressedSize") }
        _ = try cur.u32()
        let metaOffset = try cur.u32(), metaLength = try cur.u32()
        _ = try cur.u32()
        let privOffset = try cur.u32(), privLength = try cur.u32()
        let entries = try (0..<count).map { _ in try cur.entry(limit: limit) }
        let faces: [Face], version: UInt32?
        if flavor == collection {
            version = try cur.u32()
            guard version == 0x0001_0000 || version == ttVersion2 else {
                throw Failure.invalidCollection("unsupported TTC version")
            }
            faces = try cur.collectionFaces(entries)
        } else {
            guard Set(entries.map(\.tag)).count == count else {
                throw Failure.invalidTableDirectory("duplicate table tag")
            }
            faces = [Face(flavor: flavor, indices: Array(entries.indices))]
            version = nil
        }
        let packed = try cur.read(Int(compressed))
        let end = padded(cur.pos)
        guard end <= input.count else { throw Failure.invalidHeader("compressed stream exceeds file length") }
        func inBounds(_ offset: UInt32, _ length: UInt32) -> Bool {
            length == 0 || (offset >= end && UInt64(offset) + UInt64(length) <= input.count)
        }
        guard inBounds(metaOffset, metaLength) else { throw Failure.invalidHeader("metadata block out of bounds") }
        guard inBounds(privOffset, privLength) else { throw Failure.invalidHeader("private block out of bounds") }

        var expected = 0
        for entry in entries {
            guard entry.transformLen <= limit - expected else { throw Failure.sizeLimitExceeded(limit: maxBytes) }
            expected += entry.transformLen
        }
        // The decoder writes directly into bounded storage. A short result,
        // extra output, truncated stream, or trailing compressed bytes fail.
        let decoded = try [UInt8](unsafeUninitializedCapacity: expected) { buffer, initialized in
            var written = 0
            let status = packed.withUnsafeBufferPointer { bytes in
                rune_brotli_decode_sized(bytes.baseAddress, bytes.count, buffer.baseAddress, expected, &written)
            }
            if status == 2 {
                guard written <= limit else { throw Failure.sizeLimitExceeded(limit: maxBytes) }
                throw Failure.decompressedSizeMismatch(expected: expected, actual: written)
            }
            guard status == 1, written == expected else { throw Failure.brotliDecompressFailed }
            initialized = written
        }
        var payload = Cursor(decoded[...])
        let raw = try entries.map { try payload.read($0.transformLen) }
        return try assemble(faces, version: version, entries: entries, raw: raw, limit: limit)
    }
    #endif
}
