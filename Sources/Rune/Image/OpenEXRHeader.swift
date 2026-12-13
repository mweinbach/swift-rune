import Foundation

/// Cheap EXR inspection is available even without the optional decoder. Both
/// windows of every part must fit their float budget before any chunk is read.
internal enum OpenEXR {
    static let signature: [UInt8] = [0x76, 0x2f, 0x31, 0x01]
    static let maxHeaderBytes = 2 * 1024 * 1024
    static func invalid(_ detail: String) -> ImageLoadError { .init("OpenEXR: \(detail)") }
    static var overBudget: ImageLoadError { .init("OpenEXR image exceeds pixel budget") }

    struct Reader {
        private let bytes: ArraySlice<UInt8>
        private(set) var pos: Int
        var remaining: Int { bytes.endIndex - pos }
        var next: UInt8? { remaining > 0 ? bytes[pos] : nil }

        init(_ bytes: ArraySlice<UInt8>) {
            self.bytes = bytes
            pos = bytes.startIndex
        }

        mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
            guard count >= 0, count <= remaining else { throw invalid("truncated input") }
            defer { pos += count }
            return bytes[pos..<(pos + count)]
        }

        mutating func byte() throws -> UInt8 {
            guard let b = next else { throw invalid("truncated input") }
            pos += 1
            return b
        }

        mutating func little<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
            try take(MemoryLayout<T>.size).withUnsafeBytes { T(littleEndian: $0.loadUnaligned(as: T.self)) }
        }

        mutating func count() throws -> Int {
            guard let value = Int(exactly: try little(UInt32.self)) else { throw overBudget }
            return value
        }

        mutating func string(upTo maxLength: Int) throws -> String {
            guard let end = bytes[pos...].prefix(maxLength + 1).firstIndex(of: 0) else {
                throw invalid("unterminated or overlong header string")
            }
            guard end > pos else { throw invalid("empty header string") }
            defer { pos = end + 1 }
            return String(decoding: bytes[pos..<end], as: UTF8.self)
        }
    }

    struct Window {
        let x, y: Int64
        let width, height: UInt32

        init(_ bytes: ArraySlice<UInt8>) throws {
            guard bytes.count == 16 else { throw invalid("invalid box2i attribute length") }
            var r = Reader(bytes)
            x = Int64(try r.little(Int32.self))
            y = Int64(try r.little(Int32.self))
            let maxX = Int64(try r.little(Int32.self))
            let maxY = Int64(try r.little(Int32.self))
            guard maxX >= x, maxY >= y else { throw invalid("inverted box2i bounds") }
            guard let w = UInt32(exactly: maxX - x + 1), let h = UInt32(exactly: maxY - y + 1) else {
                throw overBudget
            }
            width = w
            height = h
        }
    }

    struct Channel {
        let name: String
        let component: Int?
        let type: UInt32  // UINT, HALF, FLOAT
        let linear: Bool
        let fullSize: Bool
        var bytes: Int { type == 1 ? 2 : 4 }
    }

    struct Tiles {
        let width, height: UInt32
        let flags: UInt8
    }

    struct Part {
        let display, data: Window
        let channels: [Channel]
        let deep: Bool
        let compression: UInt8?
        let tiled: Bool
        let tiles: Tiles?
        let chunks: UInt32?
        var hasAlpha: Bool { channels.contains { $0.component == 3 } }
        var hasRGB: Bool {
            (0...2).allSatisfy { i in channels.contains { $0.component == i } }
        }
    }

    struct Header {
        let parts: [Part]
        let multipart: Bool
        let tableOffset: Int
        var preferred: Int? { parts.firstIndex { !$0.deep && $0.hasRGB } }
        var dimensions: (UInt32, UInt32) {
            let window = parts[preferred ?? 0].display
            return (window.width, window.height)
        }
    }

    private static func channels(_ bytes: ArraySlice<UInt8>, names: Int) throws -> [Channel] {
        var reader = Reader(bytes)
        var list: [Channel] = []
        while let next = reader.next {
            if next == 0 {
                guard !list.isEmpty && reader.remaining == 1 else { throw invalid("malformed channel list") }
                return list
            }
            guard list.count < 256 else { throw invalid("channel list exceeds limit") }
            let name = try reader.string(upTo: names)
            let type = try reader.little(UInt32.self)
            guard type <= 2 else { throw invalid("unsupported channel pixel type") }
            let linear = try reader.byte() != 0
            _ = try reader.take(3)
            let x = try reader.little(Int32.self)
            let y = try reader.little(Int32.self)
            guard x > 0, y > 0 else { throw invalid("invalid channel sampling") }
            let component = ["R", "G", "B", "A"].firstIndex(of: name)
            list.append(Channel(name: name, component: component, type: type, linear: linear,
                                fullSize: x == 1 && y == 1))
        }
        throw invalid("unterminated channel list")
    }

    private static func part(
        _ reader: inout Reader, names: Int, fileDeep: Bool, tiled: Bool, limits: ImageLimits
    ) throws -> Part {
        var display: Window?, data: Window?
        var list: [Channel]?
        var deep = fileDeep
        var compression: UInt8?
        var usesTiles = tiled
        var tiles: Tiles?
        var chunks: UInt32?
        for _ in 0..<1024 {
            guard reader.pos <= maxHeaderBytes else { throw invalid("header exceeds scan limit") }
            if reader.next == 0 {
                _ = try reader.byte()
                guard let display else { throw invalid("missing displayWindow attribute") }
                guard let data else { throw invalid("missing dataWindow attribute") }
                guard let list else { throw invalid("missing channels attribute") }
                let part = Part(display: display, data: data, channels: list, deep: deep, compression: compression,
                                tiled: usesTiles, tiles: tiles, chunks: chunks)
                let bpp: UInt64 = part.hasAlpha ? 16 : 12
                for window in [display, data] {
                    guard limits.fits(width: window.width, height: window.height, bytesPerPixel: bpp) else {
                        throw overBudget
                    }
                }
                return part
            }
            let name = try reader.string(upTo: names)
            let kind = try reader.string(upTo: names)
            let length = try reader.little(Int32.self)
            guard length >= 0 else { throw invalid("negative attribute size") }
            guard length <= maxHeaderBytes - reader.pos else { throw invalid("oversized attribute value") }
            let body = try reader.take(Int(length))
            switch (name, kind) {
            case ("displayWindow", "box2i"): display = try Window(body)
            case ("dataWindow", "box2i"): data = try Window(body)
            case ("channels", "chlist"): list = try channels(body, names: names)
            case ("type", "string"):
                deep = body.elementsEqual("deepscanline".utf8) || body.elementsEqual("deeptile".utf8)
                usesTiles = tiled || body.elementsEqual("tiledimage".utf8) || body.elementsEqual("deeptile".utf8)
            case ("compression", "compression") where body.count == 1: compression = body.first
            case ("tiles", "tiledesc") where body.count == 9:
                var r = Reader(body)
                tiles = try Tiles(width: r.little(UInt32.self), height: r.little(UInt32.self), flags: r.byte())
            case ("chunkCount", "int") where body.count == 4:
                var r = Reader(body)
                chunks = try r.little(UInt32.self)
            default: break
            }
        }
        throw invalid("header exceeds attribute limit")
    }

    static func header(_ bytes: [UInt8], limits: ImageLimits) throws -> Header {
        guard bytes.starts(with: signature) else { throw invalid("missing OpenEXR magic") }
        var reader = Reader(bytes[signature.count...])
        let flags = try reader.little(UInt32.self)
        guard flags & 0xff == 2 else { throw invalid("unsupported OpenEXR version") }
        guard flags & 0x100 == 0, flags >> 13 == 0 else { throw invalid("unsupported OpenEXR feature flags") }
        let tiled = flags & 0x200 != 0
        let names = flags & 0x400 == 0 ? 31 : 255
        let deep = flags & 0x800 != 0
        let multipart = flags & 0x1000 != 0
        guard !tiled || !(deep || multipart) else { throw invalid("conflicting OpenEXR header flags") }
        if !multipart {
            let main = try part(&reader, names: names, fileDeep: deep, tiled: tiled, limits: limits)
            return Header(parts: [main], multipart: false, tableOffset: reader.pos)
        }
        var parts: [Part] = []
        for _ in 0..<64 {
            guard let next = reader.next else { throw invalid("truncated multipart header") }
            if next == 0 {
                guard !parts.isEmpty else { throw invalid("empty multipart header") }
                return Header(parts: parts, multipart: true, tableOffset: reader.pos + 1)
            }
            parts.append(try part(&reader, names: names, fileDeep: false, tiled: false, limits: limits))
        }
        throw invalid("multipart header exceeds part limit")
    }
}
