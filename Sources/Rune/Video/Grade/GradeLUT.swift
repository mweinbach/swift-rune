/// The .cube row order is red-fastest, then green, then blue.
public let MIN_LUT_SIZE: UInt32 = 2
public let MAX_LUT_SIZE: UInt32 = 65
public let MAX_CUBE_BYTES = 32 * 1024 * 1024

public enum LUTInterpolation: Sendable, Hashable {
    case trilinear, tetrahedral
}

public enum LUTError: Error, Sendable, Equatable, CustomStringConvertible {
    case inputTooLarge(bytes: Int, limit: Int)
    case missingSize
    case duplicateSize
    case invalidSize(UInt32)
    case unsupported1DLUT
    case invalidDomain
    case malformedLine(line: Int)
    case nonFiniteValue(line: Int)
    case entryCountMismatch(expected: Int, actual: Int)

    public var description: String {
        switch self {
        case let .inputTooLarge(bytes, limit): ".cube input too large (\(bytes) bytes, max \(limit))"
        case .missingSize: "missing LUT_3D_SIZE header"
        case .duplicateSize: "duplicate LUT_3D_SIZE header"
        case let .invalidSize(n): "LUT_3D_SIZE \(n) outside supported range \(MIN_LUT_SIZE)...\(MAX_LUT_SIZE)"
        case .unsupported1DLUT: "1D .cube LUTs are not supported by LUT3D"
        case .invalidDomain: "invalid LUT domain (requires finite min < max)"
        case let .malformedLine(line): "malformed .cube line \(line)"
        case let .nonFiniteValue(line): "non-finite float on .cube line \(line)"
        case let .entryCountMismatch(expected, actual): "expected \(expected) LUT entries, found \(actual)"
        }
    }
}

/// Stable FNV-1a for GPU cache keys. Integer bytes are always little endian.
internal struct GradeHash {
    private(set) var value: UInt64 = 0xcbf2_9ce4_8422_2325

    mutating func append(_ byte: UInt8) { value = (value ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }

    mutating func append(_ word: UInt32) {
        append(UInt8(truncatingIfNeeded: word))
        append(UInt8(truncatingIfNeeded: word >> 8))
        append(UInt8(truncatingIfNeeded: word >> 16))
        append(UInt8(truncatingIfNeeded: word >> 24))
    }

    mutating func append(_ rgb: SIMD3<Float>) {
        for i in 0..<3 { append(rgb[i] == 0 ? UInt32(0) : rgb[i].bitPattern) }
    }

    mutating func append(_ string: String) {
        for byte in string.utf8 { append(byte) }
    }
}

/// Immutable red-fastest 3D color table. Domain endpoints are inclusive.
/// The display title is excluded from the stable content hash.
public struct LUT3D: Sendable, Equatable {
    public private(set) var title: String?
    public let size: UInt32
    public let domainMin: SIMD3<Float>
    public let domainMax: SIMD3<Float>
    public let data: [SIMD3<Float>]
    public let contentHash: UInt64

    private static func entryCount(_ size: UInt32) throws -> Int {
        guard (MIN_LUT_SIZE...MAX_LUT_SIZE).contains(size) else { throw LUTError.invalidSize(size) }
        let side = Int(size)
        return side * side * side
    }

    public init(size: UInt32, domainMin: SIMD3<Float> = .zero, domainMax: SIMD3<Float> = .one,
                data: [SIMD3<Float>]) throws {
        let expected = try Self.entryCount(size)
        for i in 0..<3 {
            guard domainMin[i].isFinite, domainMax[i].isFinite, domainMin[i] < domainMax[i] else {
                throw LUTError.invalidDomain
            }
        }
        guard data.count == expected else {
            throw LUTError.entryCountMismatch(expected: expected, actual: data.count)
        }
        var hash = GradeHash()
        hash.append(size)
        hash.append(domainMin)
        hash.append(domainMax)
        for (index, rgb) in data.enumerated() {
            guard rgb.x.isFinite && rgb.y.isFinite && rgb.z.isFinite else {
                throw LUTError.nonFiniteValue(line: index + 1)
            }
            hash.append(rgb)
        }
        self.size = size
        self.domainMin = domainMin
        self.domainMax = domainMax
        self.data = data
        contentHash = hash.value
    }

    public static func fromRGBData(size: UInt32, domainMin: SIMD3<Float>, domainMax: SIMD3<Float>,
                                   data: [SIMD3<Float>]) throws -> Self {
        try Self(size: size, domainMin: domainMin, domainMax: domainMax, data: data)
    }

    public static func identity(size: UInt32) throws -> Self {
        var rows = [SIMD3<Float>]()
        rows.reserveCapacity(try entryCount(size))
        let denominator = Float(size - 1)
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size { rows.append(SIMD3(Float(r), Float(g), Float(b)) / denominator) }
            }
        }
        return try Self(size: size, data: rows)
    }

    /// Read one line at a time. The byte limit also applies to comments and
    /// whitespace, with an independent entry cap even before the size header.
    public static func parseCube(_ text: String) throws -> Self {
        let bytes = text.utf8
        guard bytes.count <= MAX_CUBE_BYTES else {
            throw LUTError.inputTooLarge(bytes: bytes.count, limit: MAX_CUBE_BYTES)
        }
        let limit = try entryCount(MAX_LUT_SIZE)
        var title: String?
        var size: UInt32?
        var domainMin = SIMD3<Float>.zero, domainMax = SIMD3<Float>.one
        var rows = [SIMD3<Float>]()
        var line = 0
        var start = bytes.startIndex
        while start < bytes.endIndex {
            line += 1
            let end = bytes[start...].firstIndex(of: 10) ?? bytes.endIndex
            let raw = String(decoding: bytes[start..<end], as: UTF8.self)
            start = end == bytes.endIndex ? end : bytes.index(after: end)
            var text = raw.drop(while: \.isWhitespace)
            if text.isEmpty || text.first == "#" { continue }
            if text.hasPrefix("TITLE"), text.count == 5 || text.dropFirst(5).first?.isWhitespace == true {
                var value = text.dropFirst(5).drop(while: \.isWhitespace)
                while value.last?.isWhitespace == true { value.removeLast() }
                if value.count >= 2, value.first == "\"", value.last == "\"" {
                    value = value.dropFirst().dropLast()
                }
                title = String(value)
                continue
            }
            if let comment = text.firstIndex(of: "#") { text = text[..<comment] }
            let tokens = text.split(maxSplits: 4, whereSeparator: \.isWhitespace)
            guard let keyword = tokens.first else { continue }
            let malformed = LUTError.malformedLine(line: line)
            func triple(_ offset: Int) throws -> SIMD3<Float> {
                guard tokens.count == offset + 3, let r = Float(tokens[offset]),
                      let g = Float(tokens[offset + 1]), let b = Float(tokens[offset + 2]) else { throw malformed }
                guard r.isFinite, g.isFinite, b.isFinite else { throw LUTError.nonFiniteValue(line: line) }
                return SIMD3(r, g, b)
            }
            switch keyword {
            case "LUT_1D_SIZE", "LUT_1D_INPUT_RANGE": throw LUTError.unsupported1DLUT
            case "LUT_3D_SIZE":
                guard size == nil else { throw LUTError.duplicateSize }
                guard tokens.count == 2, let side = UInt32(tokens[1]) else { throw malformed }
                rows.reserveCapacity(try entryCount(side))
                size = side
            case "DOMAIN_MIN": domainMin = try triple(1)
            case "DOMAIN_MAX": domainMax = try triple(1)
            case "LUT_3D_INPUT_RANGE":
                guard tokens.count == 3, let lo = Float(tokens[1]), let hi = Float(tokens[2]) else { throw malformed }
                guard lo.isFinite, hi.isFinite, lo < hi else { throw LUTError.invalidDomain }
                domainMin = SIMD3(repeating: lo)
                domainMax = SIMD3(repeating: hi)
            default:
                let rgb = try triple(0)
                guard rows.count < limit else {
                    throw LUTError.entryCountMismatch(expected: try entryCount(size ?? MAX_LUT_SIZE),
                                                      actual: rows.count + 1)
                }
                rows.append(rgb)
            }
        }
        guard let size else { throw LUTError.missingSize }
        var result = try Self(size: size, domainMin: domainMin, domainMax: domainMax, data: rows)
        result.title = title
        return result
    }

    public func sample(_ rgb: SIMD3<Float>, mode: LUTInterpolation = .tetrahedral) -> SIMD3<Float> {
        let normalized = (rgb - domainMin) / (domainMax - domainMin)
        let n = Int(size)
        var lo = SIMD3<Int>.zero
        var hi = SIMD3<Int>.zero
        var f = SIMD3<Float>.zero
        for c in 0..<3 {
            if normalized[c].isNaN { return SIMD3(repeating: .nan) }
            let scaled = min(max(normalized[c], 0), 1) * Float(n - 1)
            lo[c] = Int(scaled)
            hi[c] = min(n - 1, lo[c] + 1)
            f[c] = scaled - Float(lo[c])
        }
        func at(_ r: Int, _ g: Int, _ b: Int) -> SIMD3<Float> { data[r + n * (g + n * b)] }
        let c000 = at(lo.x, lo.y, lo.z)
        let c111 = at(hi.x, hi.y, hi.z)
        switch mode {
        case .trilinear:
            func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> { a + (b - a) * t }
            let c00 = mix(c000, at(hi.x, lo.y, lo.z), f.x)
            let c10 = mix(at(lo.x, hi.y, lo.z), at(hi.x, hi.y, lo.z), f.x)
            let c01 = mix(at(lo.x, lo.y, hi.z), at(hi.x, lo.y, hi.z), f.x)
            let c11 = mix(at(lo.x, hi.y, hi.z), c111, f.x)
            return mix(mix(c00, c10, f.y), mix(c01, c11, f.y), f.z)
        case .tetrahedral:
            // Visit corners along the axes in descending fractional order.
            let order: (Int, Int, Int)
            if f.x >= f.y {
                order = f.y >= f.z ? (0, 1, 2) : f.x >= f.z ? (0, 2, 1) : (2, 0, 1)
            } else {
                order = f.z > f.y ? (2, 1, 0) : f.z > f.x ? (1, 2, 0) : (1, 0, 2)
            }
            var index = lo
            index[order.0] = hi[order.0]
            let c1 = at(index.x, index.y, index.z)
            index[order.1] = hi[order.1]
            let c2 = at(index.x, index.y, index.z)
            let a = c000 + (c1 - c000) * f[order.0]
            let b = a + (c2 - c1) * f[order.1]
            return b + (c111 - c2) * f[order.2]
        }
    }

    public func sampleTrilinear(_ rgb: SIMD3<Float>) -> SIMD3<Float> { sample(rgb, mode: .trilinear) }
    public func sampleTetrahedral(_ rgb: SIMD3<Float>) -> SIMD3<Float> { sample(rgb, mode: .tetrahedral) }

    public func packRGBA16F() -> [UInt8] {
        var bytes = [UInt8]()
        bytes.reserveCapacity(data.count * 8)
        for rgb in data {
            for c in 0..<3 {
                let value = f32ToF16Bits(min(65_504, max(-65_504, rgb[c])))
                bytes.append(UInt8(truncatingIfNeeded: value))
                bytes.append(UInt8(value >> 8))
            }
            bytes.append(0)
            bytes.append(0x3c)
        }
        return bytes
    }

    public func packRGBA8Unorm() -> [UInt8] {
        var bytes = [UInt8]()
        bytes.reserveCapacity(data.count * 4)
        for rgb in data {
            for c in 0..<3 { bytes.append(UInt8((min(1, max(0, rgb[c])) * 255).rounded())) }
            bytes.append(255)
        }
        return bytes
    }
}

public typealias Lut3d = LUT3D
public typealias LutError = LUTError
public typealias LutInterpolation = LUTInterpolation
