// Private OpenType registration for TextSystem-local font collections.
import Foundation
import RuneRef
#if canImport(CoreText) && canImport(CoreGraphics)
import CoreText
import CoreGraphics
#elseif canImport(CRuneDesktopText)
import CRuneDesktopText
#endif

/// Native text engines address fonts through a process-wide name space.
/// Rebind each locally supplied face to a stable, content-specific family so
/// two windows can use different files with the same original family name.
/// Keep original names in the owning TextSystem's private alias table only.
enum LocalFontFaces {
    struct Face: Sendable {
        let name: String
        let nativeName: String
        let weight: Float
        let italic: Bool
        let variable: Bool
        let fixedPitch: Bool
        let color: Bool
        var coversCJK = false
        var faceIndex = 0
        // Set only by a collection that owns the source. The global
        // native registration table must not pin discarded font buffers.
        var source: InstalledFontFace?
    }

    static func faceBytes(_ faces: [Face]) -> Int {
        faces.reduce(TextMemory.arrayBytes(faces)) { bytes, face in
            let names = TextMemory.stringBytes(face.name) + TextMemory.stringBytes(face.nativeName)
            return bytes + names + (face.source?.tableBytes ?? 0)
        }
    }

    private final class Registration: @unchecked Sendable {
        let lock = NSLock()
        var seen = [[UInt8]: [Face]]()
        private let lease = TextMemory.fonts.track(0)
        private var payload = 0

        func insert(_ faces: [Face], for hash: [UInt8]) {
            seen[hash] = faces
            payload += TextMemory.arrayBytes(hash) + LocalFontFaces.faceBytes(faces)
            lease.set(Int64(TextLayoutLease.mapBytes(seen) + payload))
        }
    }
    private static let registration = Registration()

    static func register(_ data: Data) -> [Face] {
        guard !data.isEmpty, data.count <= MAX_WOFF2_DECOMPRESSED_BYTES else { return [] }
        let bytes = Array(data)
        let hash = Blake3.hash(bytes)
        return registration.lock.withLock {
            if let cached = registration.seen[hash] { return cached }
            let family = "RuneL" + hash.prefix(10).map { String(format: "%02x", $0) }.joined()
            guard let faces = try? load(data, bytes: bytes, family: family), !faces.isEmpty else { return [] }
            registration.insert(faces, for: hash)
            return faces
        }
    }

    private static func load(_ data: Data, bytes: [UInt8], family: String) throws -> [Face] {
        var file = WOFF2.Cursor(bytes[...])
        let flavor = try file.u32()
        let offsets: [Int]
        if flavor == WOFF2.collection {
            _ = try file.u32()
            let count = try file.u32()
            guard count > 0, count <= 256 else { return [] }
            offsets = try (0..<Int(count)).map { _ in Int(clamping: try file.u32()) }
        } else {
            offsets = [0]
        }
        var faces = [Face]()
        var remaining = MAX_WOFF2_DECOMPRESSED_BYTES
        for (i, offset) in offsets.enumerated() {
            guard offset <= bytes.count, let name = FamilyAliases.canonicalFamily(in: data, index: i) else { continue }
            let native = family + "-" + String(i)
            guard let (face, font) = try? makeFace(bytes, offset: offset, name: name, native: native, limit: remaining)
            else { continue }
            remaining -= font.count
            if install(font) {
                var loaded = face
                loaded.faceIndex = i
                let probes = SystemFontFallbackRules.cjkProbeScalars
                loaded.coversCJK = (InstalledFontFace(data, index: i)?.countMapped(probes) ?? 0) > 0
                faces.append(loaded)
            }
        }
        return faces
    }

    private static func makeFace(
        _ bytes: [UInt8], offset: Int, name: String, native: String, limit: Int
    ) throws -> (Face, [UInt8]) {
        var dir = WOFF2.Cursor(bytes.dropFirst(offset))
        let flavor = try dir.u32()
        let count = try dir.u16()
        guard WOFF2.isSingle(flavor), count > 0, count <= 512 else { throw WOFF2Error.invalidSignature }
        _ = try dir.read(6)
        var tags = Set<UInt32>(), raw = [WOFF2.Bytes](), entries = [WOFF2.Entry]()
        var weight: Float = 400, italic = false, variable = false
        var fixedPitch = false, color = false
        for _ in 0..<count {
            let tag = try dir.u32()
            _ = try dir.u32()
            let offset = Int(clamping: try dir.u32()), size = Int(clamping: try dir.u32())
            guard offset <= bytes.count, size <= bytes.count - offset, tags.insert(tag).inserted else {
                throw WOFF2Error.invalidTableDirectory("invalid private table range or duplicate tag")
            }
            if tag == 0x4453_4947 { continue } // A DSIG no longer signs the renamed face.
            var table = bytes[offset..<(offset + size)]
            switch tag {
            case 0x6e61_6d65:
                table = try rename(table, to: native)[...]
            case 0x706f_7374: // post.isFixedPitch
                if size >= 16 && bytes[(offset + 12)..<(offset + 16)].contains(where: { $0 != 0 }) {
                    fixedPitch = true
                }
            case 0x434f_4c52, 0x4342_4454, 0x7362_6978, 0x5356_4720:
                color = size > 0 || color
            case 0x4f53_2f32:
                if size >= 42 && bytes[offset + 32] == 2 && bytes[offset + 35] == 9 { fixedPitch = true }
                if size >= 6 {
                    let css = Int(bytes[offset + 4]) << 8 | Int(bytes[offset + 5])
                    if (1...1000).contains(css) { weight = Float(css) }
                }
                if size >= 64 { italic = bytes[offset + 63] & 1 != 0 }
            case 0x6676_6172:
                variable = true
            default:
                break
            }
            entries.append(.init(tag: tag, origLen: table.count, transformLen: table.count, transformed: false))
            raw.append(table)
        }
        guard tags.contains(0x6e61_6d65), tags.contains(WOFF2.head), tags.contains(WOFF2.maxp),
              tags.contains(0x636d_6170) else { throw WOFF2Error.invalidTableDirectory("missing font table") }
        let face = WOFF2.Face(flavor: flavor, indices: Array(entries.indices))
        let font = try WOFF2.assemble([face], version: nil, entries: entries, raw: raw, limit: limit)
        let metadata = Face(name: name, nativeName: native, weight: weight, italic: italic,
                            variable: variable, fixedPitch: fixedPitch, color: color)
        return (metadata, font)
    }

    private static func rename(_ original: WOFF2.Bytes, to alias: String) throws -> [UInt8] {
        var header = WOFF2.Cursor(original)
        let version = try header.u16(), count = try header.u16(), storage = try header.u16()
        guard version <= 1, 6 + count * 12 <= storage, storage <= original.count else {
            throw WOFF2Error.invalidTableDirectory("invalid name table")
        }
        let offset = original.count - storage
        let utf16 = alias.utf8.flatMap { [UInt8(0), $0] }
        guard offset + utf16.count + alias.utf8.count <= Int(UInt16.max) else {
            throw WOFF2Error.invalidTableDirectory("local face name too long")
        }
        var table = Array(original)
        table.append(contentsOf: utf16)
        table.append(contentsOf: alias.utf8)
        func word(_ pos: Int, _ n: Int) {
            table[pos] = UInt8(n >> 8)
            table[pos + 1] = UInt8(truncatingIfNeeded: n)
        }
        for i in 0..<count {
            let index = 6 + 12 * i
            let id = Int(table[index + 6]) << 8 | Int(table[index + 7])
            switch id {
            case 1, 3, 4, 6, 16, 21, 25:
                let mac = table[index] == 0 && table[index + 1] == 1
                word(index + 8, mac ? alias.utf8.count : utf16.count)
                word(index + 10, offset + (mac ? utf16.count : 0))
            default:
                break
            }
        }
        return table
    }

    private static func install(_ bytes: [UInt8]) -> Bool {
        #if canImport(CoreText) && canImport(CoreGraphics)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData), let face = CGFont(provider) else {
            return false
        }
        return CTFontManagerRegisterGraphicsFont(face, nil)
        #elseif canImport(CRuneDesktopText)
        return bytes.withUnsafeBufferPointer {
            rune_desktop_register_font_bytes($0.baseAddress, UInt32($0.count)) != 0
        }
        #else
        // Portable fallback can still index family names without a native shaper.
        return true
        #endif
    }
}
