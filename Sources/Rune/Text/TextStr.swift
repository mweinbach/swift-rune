/// An immutable UTF-8 value that many labels can share by identity.
public final class SharedText: Sendable {
    public let value: String
    public init(_ value: String) { self.value = value }
}

/// The short-string payload leaves one byte for the variant tag and one
/// for the byte count in a three-word TextStr.
public struct InlineTextStr: Sendable {
    #if _pointerBitWidth(_64)
    private var a: UInt64 = 0
    private var b: UInt64 = 0
    private var c: UInt32 = 0
    private var d: UInt16 = 0
    #else
    private var a: UInt32 = 0
    private var b: UInt32 = 0
    private var c: UInt16 = 0
    #endif
    private var length: UInt8 = 0

    fileprivate init() {}
    fileprivate init(_ buffer: UnsafeBufferPointer<UInt8>) {
        precondition(buffer.count <= TextStr.inlineCapacity)
        withUnsafeMutableBytes(of: &self) { bytes in
            bytes.copyBytes(from: UnsafeRawBufferPointer(buffer))
        }
        length = UInt8(buffer.count)
    }

    public var utf8Count: Int { Int(length) }
    public var asStr: String { withUTF8 { String(decoding: $0, as: UTF8.self) } }

    fileprivate func withUTF8<Result>(
        _ body: (UnsafeBufferPointer<UInt8>) throws -> Result
    ) rethrows -> Result {
        try withUnsafeBytes(of: self) { buffer in
            try body(UnsafeBufferPointer(start: buffer.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                         count: Int(length)))
        }
    }
}

/// Secure labels, editors and IME preedits get a private allocation, even when the caller
/// passed a literal, a shared label, or a short native String. The only
/// mutation after initialization is in deinit after all readers are gone.
internal final class SecureTextBytes: @unchecked Sendable {
    let count: Int
    private let data: UnsafeMutablePointer<UInt8>

    static func copy(_ text: String) -> SecureTextBytes? {
        guard !text.isEmpty else { return nil }
        var value = text
        return value.withUTF8 { SecureTextBytes($0) }
    }

    var string: String { withUTF8 { String(decoding: $0, as: UTF8.self) } }

    init(_ bytes: UnsafeBufferPointer<UInt8>) {
        precondition(!bytes.isEmpty)
        count = bytes.count
        data = .allocate(capacity: count)
        data.initialize(from: bytes.baseAddress!, count: count)
    }

    func withUTF8<Result>(_ body: (UnsafeBufferPointer<UInt8>) throws -> Result) rethrows -> Result {
        try body(UnsafeBufferPointer(start: data, count: count))
    }

    deinit {
        wipeSecret(data, count)
        data.deallocate()
    }
}

/// String storage for plain and rich text with byte-exact equality and
/// ordering. Use a StaticString for permanent labels or pass a SharedText
/// to reuse the same backing across many elements. A secure label wipes
/// its own storage on final release. External strings remain caller-owned.
public struct TextStr: Sendable, Hashable, Comparable, ExpressibleByStringLiteral,
    CustomStringConvertible, CustomDebugStringConvertible {
    public static let inlineCapacity = 3 * MemoryLayout<UInt>.size - 2
    public static let empty = Self(storage: .literal(""))
    public static let EMPTY = empty

    #if _pointerBitWidth(_64)
    private struct NativeText: Sendable {
        let value: String
        init(_ value: String) { self.value = value }
    }
    #else
    // A 32-bit Swift String already occupies three words. Keep room for
    // the variant tag by boxing only labels larger than our inline buffer.
    private typealias NativeText = SharedText
    #endif

    private enum Storage: Sendable {
        case literal(StaticString)
        case inline(InlineTextStr)
        case shared(SharedText)
        case native(NativeText)
        case secure(SecureTextBytes)
    }
    private var storage: Storage

    private init(storage: Storage) { self.storage = storage }

    public init() { self = .empty }

    public init(_ text: String) {
        if text.isEmpty {
            self = .empty
        } else if text.utf8.count <= Self.inlineCapacity {
            var contiguous = text
            storage = contiguous.withUTF8 { .inline(InlineTextStr($0)) }
        } else {
            storage = .native(NativeText(text))
        }
    }

    /// An existing Swift String already has a compact, reference-counted
    /// representation. Keep it on the common text(String) path so reading
    /// a 16–22 byte label never re-allocates a Swift String at each use.
    internal static func native(_ string: String) -> Self {
        #if _pointerBitWidth(_64)
        string.isEmpty ? .empty : Self(storage: .native(NativeText(string)))
        #else
        Self(string)
        #endif
    }

    public init(stringLiteral literal: StaticString) { self = Self.fromStatic(literal) }

    public static func fromStatic(_ text: StaticString) -> Self { Self(storage: .literal(text)) }

    public static func fromShared(_ text: SharedText) -> Self {
        text.value.isEmpty ? .empty : Self(storage: .shared(text))
    }

    public var isStatic: Bool { if case .literal = storage { true } else { false } }
    public var isShared: Bool { if case .shared = storage { true } else { false } }
    public var isInline: Bool {
        switch storage {
        case .inline: true
        case .native(let text):
            #if _pointerBitWidth(_64)
            text.value.utf8.count < MemoryLayout<String>.size
            #else
            false
            #endif
        default: false
        }
    }
    internal var isSecureStorage: Bool { if case .secure = storage { true } else { false } }

    public var asShared: SharedText? {
        if case .shared(let value) = storage { return value }
        return nil
    }
    public var utf8Count: Int {
        switch storage {
        case .literal(let value): value.utf8CodeUnitCount
        case .inline(let value): value.utf8Count
        case .shared(let value): value.value.utf8.count
        case .native(let value): value.value.utf8.count
        case .secure(let value): value.count
        }
    }
    public var isEmpty: Bool { utf8Count == 0 }

    public var asStr: String {
        switch storage {
        case .literal(let value): value.withUTF8Buffer { String(decoding: $0, as: UTF8.self) }
        case .inline(let value): value.asStr
        case .shared(let value): value.value
        case .native(let value): value.value
        case .secure(let value): value.string
        }
    }

    public consuming func intoString() -> String { asStr }
    public var description: String { isSecureStorage ? "<redacted>" : asStr }
    public var debugDescription: String { isSecureStorage ? "<redacted>" : asStr.debugDescription }

    /// The UTF-8 buffer is valid only during the call.
    public func withUTF8<Result>(_ body: (UnsafeBufferPointer<UInt8>) throws -> Result) rethrows -> Result {
        switch storage {
        case .literal(let value):
            if value.hasPointerRepresentation {
                return try body(UnsafeBufferPointer(start: value.utf8Start, count: value.utf8CodeUnitCount))
            }
            var scalar = String(value.unicodeScalar)
            return try scalar.withUTF8(body)
        case .inline(let value): return try value.withUTF8(body)
        case .shared(let value):
            var buffer = value.value
            return try buffer.withUTF8(body)
        case .native(let value):
            var buffer = value.value
            return try buffer.withUTF8(body)
        case .secure(let value): return try value.withUTF8(body)
        }
    }

    // Keep the temporary pattern-match reference and Swift's reference
    // count probe consistent across debug and optimized builds. This is
    // accounting only. Uniqueness never controls a mutation or a release.
    @inline(never)
    @_optimize(none)
    private func sharedOwners() -> Int {
        guard case .shared(let value) = storage else { return 0 }
        return max(1, Int(_getRetainCount(value)) - 2)
    }

    /// Estimates the UTF-8 bytes owned exclusively by this label. Swift
    /// copies can also share native String storage transparently.
    public var capacity: Int {
        switch storage {
        case .literal, .inline: return 0
        case .shared: return sharedOwners() == 1 ? utf8Count : 0
        case .native(let value): return isInline ? 0 : value.value.utf8.count
        case .secure(let value): return value.count
        }
    }

    public var heapBytes: Int {
        if isShared { return utf8Count / sharedOwners() }
        return capacity
    }

    /// Inline and static labels own no heap buffer. Shared buffers are
    /// counted only once per traversal, independent of external owners.
    internal func retainedBytes(seen: inout Set<ObjectIdentifier>) -> Int {
        switch storage {
        case .shared(let value):
            return seen.insert(ObjectIdentifier(value)).inserted
                ? 2 * MemoryLayout<UInt>.size + value.value.utf8.count : 0
        case .secure(let value):
            return seen.insert(ObjectIdentifier(value)).inserted ? value.count : 0
        default: return capacity
        }
    }

    public mutating func shrinkToFit() {
        guard case .native(let value) = storage else { return }
        self = Self(String(decoding: value.value.utf8, as: UTF8.self))
    }

    @inline(never)
    @_optimize(none)
    private mutating func overwriteSmallPayload() {
        // Overwrite the complete plain-value payload before switching to a
        // pointer-only variant. No reference-bearing enum tag is overwritten.
        storage = .inline(InlineTextStr())
    }

    internal mutating func materializeOwned() {
        if isSecureStorage || isEmpty { return }
        let owned = withUTF8 { SecureTextBytes($0) }
        overwriteSmallPayload()
        storage = .secure(owned)
    }

    public mutating func clear() {
        overwriteSmallPayload()
        self = .empty
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        if case .shared(let a) = lhs.storage, case .shared(let b) = rhs.storage, a === b { return true }
        if lhs.utf8Count != rhs.utf8Count { return false }
        return lhs.withUTF8 { left in
            rhs.withUTF8 { right in
                if lhs.isSecureStorage || rhs.isSecureStorage { return equalSecrets(left, right) }
                return left.elementsEqual(right)
            }
        }
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.withUTF8 { a in rhs.withUTF8 { b in a.lexicographicallyPrecedes(b) } }
    }
    public func hash(into hasher: inout Hasher) {
        withUTF8 { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
    }

    public static func == (lhs: Self, rhs: String) -> Bool { lhs == Self.native(rhs) }
    public static func == (lhs: String, rhs: Self) -> Bool { Self.native(lhs) == rhs }
}
