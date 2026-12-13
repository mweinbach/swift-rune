#if !os(WASI)
import Foundation

@inline(never)
func perfRecordOverLimit(_ reason: String) -> PerfRecorderError { .io(reason) }

/// Stream an incident or snapshot into a small reusable buffer. The limit
/// applies to the escaped UTF-8 bytes, before a chunk reaches the file.
struct BoundedJSONWriter {
    private let handle: FileHandle
    private let limit: Int
    private var written = 0
    private var buffer = Data()
    private static let chunk = 8 * 1024
    private static let hex = Array("0123456789abcdef".utf8)

    init(handle: FileHandle, limit: Int) {
        self.handle = handle
        self.limit = max(0, limit)
        buffer.reserveCapacity(min(self.limit, Self.chunk))
    }

    mutating func write(_ object: [String: Any]) throws {
        try value(object, depth: 0)
        try flush()
    }

    private mutating func flush() throws {
        if !buffer.isEmpty {
            try handle.write(contentsOf: buffer)
            buffer.removeAll(keepingCapacity: true)
        }
    }

    private mutating func byte(_ byte: UInt8) throws {
        guard written < limit else { throw perfRecordOverLimit("performance record exceeds byte cap") }
        buffer.append(byte)
        written += 1
        if buffer.count == Self.chunk { try flush() }
    }

    private mutating func text(_ string: String) throws {
        try byte(0x22)
        for b in string.utf8 {
            switch b {
            case 0x22, 0x5c, 0x2f:
                try byte(0x5c)
                try byte(b)
            case 0x08: try byte(0x5c); try byte(0x62)
            case 0x09: try byte(0x5c); try byte(0x74)
            case 0x0a: try byte(0x5c); try byte(0x6e)
            case 0x0c: try byte(0x5c); try byte(0x66)
            case 0x0d: try byte(0x5c); try byte(0x72)
            case 0..<0x20:
                for c in "\\u00".utf8 { try byte(c) }
                try byte(Self.hex[Int(b >> 4)])
                try byte(Self.hex[Int(b & 15)])
            default:
                try byte(b)
            }
        }
        try byte(0x22)
    }

    private mutating func value(_ item: Any, depth: Int) throws {
        guard depth < 512 else { throw PerfRecorderError.io("performance record exceeds nesting limit") }
        switch item {
        case let string as String:
            try text(string)
        case let object as [String: Any]:
            try byte(0x7b)
            for (index, key) in object.keys.sorted().enumerated() {
                if index > 0 { try byte(0x2c) }
                try text(key)
                try byte(0x3a)
                try value(object[key]!, depth: depth + 1)
            }
            try byte(0x7d)
        case let items as [Any]:
            try byte(0x5b)
            for (index, entry) in items.enumerated() {
                if index > 0 { try byte(0x2c) }
                try value(entry, depth: depth + 1)
            }
            try byte(0x5d)
        case is NSNull:
            for c in "null".utf8 { try byte(c) }
        case let number as NSNumber:
            // Preserve Foundation's Bool, floating point and signed/unsigned
            // integer handling, including rejection of non-finite numbers.
            let scalar = try JSONSerialization.data(withJSONObject: number, options: .fragmentsAllowed)
            for c in scalar { try byte(c) }
        default:
            throw PerfRecorderError.io("unsupported performance record value")
        }
    }
}
#endif
