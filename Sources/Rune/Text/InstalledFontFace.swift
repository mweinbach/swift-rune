// SFNT coverage reader for rune-text/src/fonts/system_fonts/installed.rs.
import Foundation

/// A checked view into a font or collection. Offsets are relative to the
/// beginning of the file, including shared tables referenced by TTC faces.
internal struct InstalledFontFace {
    let data: Data
    let index: Int
    private let tables: [UInt32: Range<Int>]

    /// The SFNT directory owns the offsets. Its Data may map a complete TTC.
    var tableBytes: Int { TextLayoutLease.mapBytes(tables) }

    static func count(_ data: Data) -> Int {
        data.withUnsafeBytes { p in
            let bytes = p.bindMemory(to: UInt8.self)
            guard bytes.count >= 12 else { return 0 }
            guard bytes.long(0) == 0x74746366 else { return 1 }  // ttcf
            let count = Int(clamping: bytes.long(8))
            return count > 0 && count <= min((bytes.count - 12) / 4, 65535) ? count : 0
        }
    }

    init?(_ data: Data, index: Int) {
        guard index >= 0, index < Self.count(data) else { return nil }
        let records: [UInt32: Range<Int>]? = data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            let offset = bytes.long(0) == 0x74746366 ? Int(clamping: bytes.long(12 + 4 * index)) : 0
            guard offset <= bytes.count - 12 else { return nil }
            switch bytes.long(offset) {
            case 0x00010000, 0x4f54544f, 0x74727565, 0x74797031: break
            default: return nil
            }
            let count = bytes.word(offset + 4)
            guard count > 0, count <= (bytes.count - offset - 12) / 16 else { return nil }
            var tables: [UInt32: Range<Int>] = [:]
            tables.reserveCapacity(count)
            for i in 0..<count {
                let p = offset + 12 + i * 16
                let start = Int(clamping: bytes.long(p + 8))
                let length = Int(clamping: bytes.long(p + 12))
                guard start <= bytes.count, length <= bytes.count - start else { return nil }
                if length > 0 { tables[bytes.long(p)] = start..<(start + length) }
            }
            return tables
        }
        guard let records else { return nil }
        self.data = data
        self.index = index
        self.tables = records
    }

    func hiddenAxes(weight: Float) -> [(UInt32, Float)] {
        guard let table = tables[0x66766172] else { return [] } // fvar
        let start = data.startIndex + table.lowerBound
        return HiddenFontAxes.read(data[start..<(start + table.count)], weight: weight)
    }

    var tracking: Trak? {
        // Only faces with STAT opt in to automatic AAT tracking. Keep the
        // raw Trak.ofSFNT parser useful to callers inspecting older fonts.
        guard tables[0x53544154] != nil, tables[0x7472616B] != nil else { return nil }
        return Trak.ofSFNT(data, index: index)
    }

    var family: String? { FamilyAliases.canonicalFamily(in: data, index: index) }

    func matches(_ name: String) -> Bool {
        guard let family else { return false }
        if family.caseInsensitiveCompare(name) == .orderedSame { return true }
        var aliases = FamilyAliases()
        aliases.recordFaceNames(data: data, faceIndex: index, canonical: family)
        return aliases.resolveCanonical(name) != nil
    }

    struct Attributes: Equatable {
        var weight = 400
        var style = 0 // normal, oblique, italic
        var stretch = 5
        var monospace = false
        var weights: ClosedRange<Float>?
    }

    var attributes: Attributes {
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var result = Attributes()
            if let post = tables[0x706f7374], post.count >= 16 {
                result.monospace = bytes.long(post.lowerBound + 12) != 0
            }
            if let os2 = tables[0x4f532f32] {
                let p = os2.lowerBound
                if os2.count >= 8 {
                    let weight = bytes.word(p + 4)
                    let stretch = bytes.word(p + 6)
                    if (1...1000).contains(weight) { result.weight = weight }
                    if (1...9).contains(stretch) { result.stretch = stretch }
                }
                if os2.count >= 42, bytes[p + 32] == 2, bytes[p + 35] == 9 { result.monospace = true }
                if os2.count >= 64 {
                    let flags = bytes.word(p + 62)
                    result.style = flags & 1 != 0 ? 2 : flags & 0x200 != 0 ? 1 : 0
                }
            }
            if let fvar = tables[0x66766172], fvar.count >= 16 {
                let p = fvar.lowerBound
                let start = bytes.word(p + 4), count = bytes.word(p + 8), step = bytes.word(p + 10)
                if step >= 20 && start <= fvar.count && count <= (fvar.count - start) / step {
                    for i in 0..<count {
                        let axis = p + start + step * i
                        if bytes.long(axis) == 0x77676874 { // wght
                            let low = Float(Int32(bitPattern: bytes.long(axis + 4))) / 65536
                            let high = Float(Int32(bitPattern: bytes.long(axis + 12))) / 65536
                            if high > low { result.weights = low...high }
                            break
                        }
                    }
                }
            }
            return result
        }
    }

    /// A glyph zero (.notdef) is never counted, even if cmap explicitly maps
    /// that scalar. Count repeated scalars once per occurrence.
    func countMapped(_ chars: [Unicode.Scalar]) -> Int? {
        guard let table = tables[0x636d6170] else { return nil }
        return data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            return Self.countMapped(UnsafeBufferPointer(rebasing: bytes[table]), chars)
        }
    }

    /// Also works with a standalone cmap table from Core Text or DirectWrite.
    static func countMapped(_ bytes: UnsafeBufferPointer<UInt8>, _ chars: [Unicode.Scalar]) -> Int? {
        guard bytes.count >= 4, bytes.word(0) == 0 else { return nil }
        let count = bytes.word(2)
        guard count <= (bytes.count - 4) / 8 else { return nil }
        var best: (score: Int, map: CharacterMap, symbol: Bool)?
        for index in 0..<count {
            let p = 4 + index * 8
            let platform = bytes.word(p), encoding = bytes.word(p + 2)
            let symbol = platform == 3 && encoding == 0
            guard platform == 0 || symbol || platform == 3 && (encoding == 1 || encoding == 10) else { continue }
            let offset = Int(clamping: bytes.long(p + 4))
            guard offset < bytes.count,
                  let map = CharacterMap(UnsafeBufferPointer(rebasing: bytes[offset...])) else { continue }
            let score = symbol ? 1 : (map.format >= 10 ? 8 : 4) + (platform == 3 ? 1 : 0)
            if score > (best?.score ?? -1) { best = (score, map, symbol) }
        }
        guard let best else { return nil }
        var total = 0
        for char in chars {
            let c = char.value
            if best.map.hasGlyph(c) || (best.symbol && c <= 0xff && best.map.hasGlyph(0xf000 + c)) {
                total += 1
            }
        }
        return total
    }

    private struct CharacterMap {
        let bytes: UnsafeBufferPointer<UInt8>
        let format: Int
        let count: Int

        init?(_ table: UnsafeBufferPointer<UInt8>) {
            guard table.count >= 6 else { return nil }
            let format = table.word(0)
            if format >= 10 && table.count < 12 { return nil }
            let size = format >= 10 ? Int(clamping: table.long(4)) : table.word(2)
            guard size > 0, size <= table.count else { return nil }
            self.bytes = UnsafeBufferPointer(rebasing: table[..<size])
            self.format = format
            switch format {
            case 0:
                guard size >= 262 else { return nil }
                count = 256
            case 4:
                guard size >= 16, table.word(6).isMultiple(of: 2) else { return nil }
                count = table.word(6) / 2
                guard count > 0, count <= (size - 16) / 8 else { return nil }
            case 6:
                guard size >= 10 else { return nil }
                count = table.word(8)
                guard count <= (size - 10) / 2 else { return nil }
            case 10:
                guard size >= 20 else { return nil }
                count = Int(clamping: table.long(16))
                guard count <= (size - 20) / 2 else { return nil }
            case 12, 13:
                guard size >= 16 else { return nil }
                count = Int(clamping: table.long(12))
                guard count <= (size - 16) / 12 else { return nil }
            default: return nil
            }
        }

        func hasGlyph(_ scalar: UInt32) -> Bool {
            switch format {
            case 0: return scalar < 256 && bytes[6 + Int(scalar)] != 0
            case 4:
                guard scalar <= 0xffff else { return false }
                let c = Int(scalar)
                var lo = 0, hi = count
                while lo < hi {
                    let m = lo + (hi - lo) / 2
                    if bytes.word(14 + 2 * m) < c { lo = m + 1 } else { hi = m }
                }
                guard lo < count else { return false }
                let start = bytes.word(16 + 2 * (count + lo))
                guard start <= c else { return false }
                let delta = bytes.word(16 + 2 * (2 * count + lo))
                let p = 16 + 2 * (3 * count + lo)
                let offset = bytes.word(p)
                if offset == 0 { return (c + delta) & 0xffff != 0 }
                let address = p + offset + 2 * (c - start)
                guard address <= bytes.count - 2 else { return false }
                let glyph = bytes.word(address)
                return glyph != 0 && (glyph + delta) & 0xffff != 0
            case 6:
                let i = Int(scalar) - bytes.word(6)
                return i >= 0 && i < count && bytes.word(10 + 2 * i) != 0
            case 10:
                let i = scalar &- bytes.long(12)
                return i < UInt32(count) && bytes.word(20 + Int(i) * 2) != 0
            default:
                var lo = 0, hi = count
                while lo < hi {
                    let m = lo + (hi - lo) / 2
                    if bytes.long(20 + m * 12) < scalar { lo = m + 1 } else { hi = m }
                }
                guard lo < count else { return false }
                let p = 16 + lo * 12
                let first = bytes.long(p)
                guard first <= scalar else { return false }
                let glyph = bytes.long(p + 8)
                let mapped = format == 13 ? glyph : glyph &+ (scalar - first)
                return mapped != 0
            }
        }
    }
}

private extension UnsafeBufferPointer where Element == UInt8 {
    @inline(__always) func word(_ p: Int) -> Int {
        Int(self[p]) << 8 | Int(self[p + 1])
    }
    @inline(__always) func long(_ p: Int) -> UInt32 {
        UInt32(word(p)) << 16 | UInt32(word(p + 2))
    }
}

/// Variable fonts such as SF Mono select hidden design axes alongside
/// weight. Match the named instances at the default visible coordinates,
/// preferring the grade closest to the hidden defaults. Keep only the two
/// relevant row offsets rather than materializing the full coordinate grid.
enum HiddenFontAxes {
    private struct Point {
        var row: Int
        var weight: Float
        var distance: Float
    }

    static func read(_ fvar: Data, weight: Float) -> [(UInt32, Float)] {
        guard weight.isFinite, fvar.count >= 16 else { return [] }
        return fvar.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            let start = bytes.word(4), axes = bytes.word(8), axisStride = bytes.word(10)
            let rows = bytes.word(12), rowStride = bytes.word(14)
            guard bytes.word(0) == 1, start >= 16, start <= bytes.count, axisStride >= 20,
                  axes <= (bytes.count - start) / axisStride, rowStride >= 4 + axes * 4 else { return [] }
            let rowStart = start + axes * axisStride
            guard rows <= (bytes.count - rowStart) / rowStride else { return [] }
            func fixed(_ offset: Int) -> Float {
                Float(Int32(bitPattern: bytes.long(offset))) / 65536
            }
            var weightIndex: Int?
            var hidden = [(index: Int, tag: UInt32, normal: Float)]()
            var visible = [(index: Int, normal: Float)]()
            for i in 0..<axes {
                let at = start + i * axisStride
                let tag = bytes.long(at)
                if tag == 0x77676874 { weightIndex = i }
                else if bytes.word(at + 16) & 1 != 0 { hidden.append((i, tag, fixed(at + 8))) }
                else { visible.append((i, fixed(at + 8))) }
            }
            guard let weightIndex, !hidden.isEmpty else { return [] }
            var lower: Point?, upper: Point?
            var usingDefaults = false
            for row in 0..<rows {
                let at = rowStart + row * rowStride + 4
                let isDefault = visible.allSatisfy { abs(fixed(at + $0.index * 4) - $0.normal) < 1e-3 }
                if !isDefault && usingDefaults { continue }
                if isDefault && !usingDefaults {
                    usingDefaults = true
                    lower = nil
                    upper = nil
                }
                let value = fixed(at + 4 * weightIndex)
                let distance = hidden.reduce(Float(0)) { $0 + abs(fixed(at + $1.index * 4) - $1.normal) }
                let p = Point(row: at, weight: value, distance: distance)
                if value <= weight && (lower.map({ value > $0.weight || (value == $0.weight && distance < $0.distance) }) ?? true) {
                    lower = p
                }
                if value >= weight && (upper.map({ value < $0.weight || (value == $0.weight && distance < $0.distance) }) ?? true) {
                    upper = p
                }
            }
            guard let first = lower ?? upper, let last = upper ?? lower else { return [] }
            let fraction = first.weight == last.weight ? Float(0) : (weight - first.weight) / (last.weight - first.weight)
            var result = [(UInt32, Float)]()
            for axis in hidden {
                let a = fixed(first.row + 4 * axis.index), b = fixed(last.row + 4 * axis.index)
                let value = a + (b - a) * fraction
                if abs(value - axis.normal) >= 1e-3 { result.append((axis.tag, value)) }
            }
            return result
        }
    }
}
