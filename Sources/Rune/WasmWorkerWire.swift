/// Binary protocol for a zero-import guest WebAssembly module.
/// The 16-byte RW01 header is little endian on every platform.
public enum WasmWorkerWire {
    public static let magic: [UInt8] = Array("RW01".utf8)
    public static let version: UInt8 = 1
    public static let headerBytes = 16

    public enum Kind: UInt8, Sendable, Equatable {
        case request = 1, replyOK = 2, replyError = 3
    }

    public struct Frame: Sendable, Equatable {
        public let kind: Kind
        public let requestID: UInt32
        public let payload: [UInt8]
    }

    public enum Error: Swift.Error, Sendable, Equatable, CustomStringConvertible {
        case tooShort, badMagic, unsupportedVersion(UInt8), invalidKind(UInt8)
        case nonZeroReserved(UInt16), zeroRequestID
        case lengthMismatch(declared: UInt32, actual: Int)
        case inputTooLarge(length: UInt32, max: Int)
        case outputTooLarge(length: UInt32, max: Int)

        public var description: String {
            switch self {
            case .tooShort: return "wire frame shorter than 16-byte header"
            case .badMagic: return "wire frame magic mismatch"
            case .unsupportedVersion(let version): return "unsupported wire version \(version)"
            case .invalidKind(let kind): return "invalid wire message kind \(kind)"
            case .nonZeroReserved(let flags):
                let hex = String(flags, radix: 16)
                return "non-zero reserved wire flags 0x" + String(repeating: "0", count: 4 - hex.count) + hex
            case .zeroRequestID: return "wire request id must be non-zero"
            case .lengthMismatch(let declared, let actual):
                return "wire payload length mismatch: declared \(declared), actual \(actual)"
            case .inputTooLarge(let count, let max):
                return "request payload \(count) B exceeds max input cap \(max) B"
            case .outputTooLarge(let count, let max):
                return "reply payload \(count) B exceeds max output cap \(max) B"
            }
        }
    }

    struct Header {
        let kind: Kind
        let requestID: UInt32
        let length: UInt32
    }

    static func header(_ bytes: [UInt8]) throws(Error) -> Header {
        guard bytes.count >= headerBytes else { throw .tooShort }
        guard bytes.starts(with: magic) else { throw .badMagic }
        guard bytes[4] == version else { throw .unsupportedVersion(bytes[4]) }
        guard let kind = Kind(rawValue: bytes[5]) else { throw .invalidKind(bytes[5]) }
        let flags = UInt16(bytes[6]) | (UInt16(bytes[7]) << 8)
        guard flags == 0 else { throw .nonZeroReserved(flags) }
        let id = word(bytes, 8)
        guard id != 0 else { throw .zeroRequestID }
        return Header(kind: kind, requestID: id, length: word(bytes, 12))
    }

    static func word(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        bytes.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }

    static func validate(_ length: UInt32, request: Bool, limit: Int) throws(Error) {
        if length > limit {
            if request { throw .inputTooLarge(length: length, max: limit) }
            throw .outputTooLarge(length: length, max: limit)
        }
    }

    private static func encode(
        id: UInt32, kind: Kind, payload: [UInt8], limit: Int
    ) throws(Error) -> [UInt8] {
        guard let length = UInt32(exactly: payload.count), payload.count <= Int.max - headerBytes else {
            throw .lengthMismatch(declared: .max, actual: payload.count)
        }
        try validate(length, request: kind == .request, limit: limit)
        guard id != 0 else { throw .zeroRequestID }
        var bytes = magic
        bytes.reserveCapacity(headerBytes + payload.count)
        bytes.append(contentsOf: [version, kind.rawValue, 0, 0])
        withUnsafeBytes(of: id.littleEndian) { bytes.append(contentsOf: $0) }
        withUnsafeBytes(of: length.littleEndian) { bytes.append(contentsOf: $0) }
        bytes.append(contentsOf: payload)
        return bytes
    }

    public static func encodeRequestFrame(
        requestID: UInt32, payload: [UInt8], maxInputBytes: Int
    ) throws(Error) -> [UInt8] {
        try encode(id: requestID, kind: .request, payload: payload, limit: maxInputBytes)
    }

    public static func encodeReplyFrame(
        requestID: UInt32, ok: Bool, payload: [UInt8], maxOutputBytes: Int
    ) throws(Error) -> [UInt8] {
        try encode(id: requestID, kind: ok ? .replyOK : .replyError, payload: payload, limit: maxOutputBytes)
    }

    static func decode(_ bytes: [UInt8], _ header: Header, request: Bool, limit: Int) throws(Error) -> Frame {
        guard (header.kind == .request) == request else { throw .invalidKind(header.kind.rawValue) }
        try validate(header.length, request: request, limit: limit)
        let actual = bytes.count - headerBytes
        guard header.length == actual else { throw .lengthMismatch(declared: header.length, actual: actual) }
        return Frame(kind: header.kind, requestID: header.requestID, payload: Array(bytes.dropFirst(headerBytes)))
    }

    public static func decodeRequestFrame(_ frame: [UInt8], maxInputBytes: Int) throws(Error) -> Frame {
        try decode(frame, header(frame), request: true, limit: maxInputBytes)
    }

    public static func decodeReplyFrame(_ frame: [UInt8], maxOutputBytes: Int) throws(Error) -> Frame {
        try decode(frame, header(frame), request: false, limit: maxOutputBytes)
    }
}
