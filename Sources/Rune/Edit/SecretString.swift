#if os(Linux) && canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// Wipe the entire owned allocation, including unused capacity. The portable
/// fallback is kept out of optimizer passes that eliminate dead stores.
@inline(never)
@_optimize(none)
func wipeSecret(_ pointer: UnsafeMutablePointer<UInt8>, _ count: Int) {
    #if os(Linux) && canImport(Glibc)
    explicit_bzero(pointer, count)
    #elseif canImport(Darwin)
    _ = memset_s(pointer, count, 0, count)
    #else
    for i in 0..<count { pointer[i] = 0 }
    #endif
}

/// No early return on a differing byte. The amount of work depends on the
/// shorter input's byte length.
@inline(never)
@_optimize(none)
func equalSecrets(_ lhs: UnsafeBufferPointer<UInt8>, _ rhs: UnsafeBufferPointer<UInt8>) -> Bool {
    var difference = lhs.count ^ rhs.count
    for i in 0..<min(lhs.count, rhs.count) {
        difference |= Int(lhs[i] ^ rhs[i])
    }
    return difference == 0
}

/// A single owner for mutable UTF-8 storage. References share the same
/// allocation. Use take() to transfer it and empty the previous owner.
///
/// All owned bytes are wiped before reuse and release. Swift strings passed
/// in by callers, or retained inside an exposure closure, have their own
/// lifetimes. Use withUTF8 to inspect the bytes without creating a string.
public final class SecretString: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable, Equatable {
    private var pointer: UnsafeMutablePointer<UInt8>?
    private var borrows = 0
    public private(set) var len = 0
    public private(set) var capacity = 0
    public var isEmpty: Bool { len == 0 }
    public var charCount: Int {
        withUTF8 { bytes in bytes.reduce(0) { $0 + ($1 & 0xC0 == 0x80 ? 0 : 1) } }
    }
    public var description: String { "Secret(***)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:], displayStyle: .class) }

    public init(_ value: String = "") { replaceStr(value) }

    public init(capacity: Int) {
        precondition(capacity >= 0)
        if capacity > 0 {
            self.capacity = capacity
            pointer = .allocate(capacity: capacity)
            pointer?.initialize(repeating: 0, count: capacity)
        }
    }

    deinit { clearAndShrink() }

    public static func empty() -> SecretString { SecretString() }
    public static func withCapacity(_ capacity: Int) -> SecretString { SecretString(capacity: capacity) }

    /// The buffer is valid only during the call. Avoid mutating the secret
    /// or escaping this view while it is borrowed.
    public func withUTF8<R>(_ body: (UnsafeBufferPointer<UInt8>) throws -> R) rethrows -> R {
        borrows += 1
        defer { borrows -= 1 }
        return try body(UnsafeBufferPointer(start: pointer, count: len))
    }

    public func exposeSecret<R>(_ body: (String) throws -> R) rethrows -> R {
        let value = withUTF8 { String(decoding: $0, as: UTF8.self) }
        return try body(value)
    }

    public func ctEq(_ other: SecretString) -> Bool {
        withUTF8 { lhs in other.withUTF8 { equalSecrets(lhs, $0) } }
    }

    public func ctEqStr(_ other: String) -> Bool {
        var other = other
        return other.withUTF8 { rhs in withUTF8 { equalSecrets($0, rhs) } }
    }

    public static func == (lhs: SecretString, rhs: SecretString) -> Bool { lhs.ctEq(rhs) }

    public func reserve(_ additional: Int) {
        precondition(borrows == 0, "Cannot mutate borrowed secret storage")
        precondition(additional >= 0)
        let required = len + additional
        guard required > capacity else { return }
        let newCapacity = max(required, capacity > Int.max / 2 ? required : 2 * capacity)
        let next = UnsafeMutablePointer<UInt8>.allocate(capacity: newCapacity)
        next.initialize(repeating: 0, count: newCapacity)
        if let pointer {
            next.update(from: pointer, count: len)
            wipeSecret(pointer, capacity)
            pointer.deallocate()
        }
        pointer = next
        capacity = newCapacity
    }

    public func replace(_ value: String) { replaceStr(value) }

    /// Move the caller's value into this secret, clearing its variable.
    public func replaceFrom(_ source: inout String) {
        replaceStr(source)
        source = ""
    }

    public func replaceStr(_ value: String) {
        clear()
        pushStr(value)
    }

    private func isBoundary(_ index: Int) -> Bool {
        index == len || (index >= 0 && index < len && pointer![index] & 0xC0 != 0x80)
    }

    /// Replace a half-open range of UTF-8 bytes, at Unicode scalar boundaries.
    public func replaceRange(_ range: Range<Int>, with replacement: String) {
        precondition(isBoundary(range.lowerBound) && isBoundary(range.upperBound), "Invalid UTF-8 range")
        guard !range.isEmpty || !replacement.isEmpty else { return }
        let newLength = (len - range.count) + replacement.utf8.count
        let next = SecretString(capacity: newLength)
        if let pointer, let start = next.pointer {
            start.update(from: pointer, count: range.lowerBound)
            next.len = range.lowerBound
        }
        next.pushStr(replacement)
        if let pointer, let start = next.pointer {
            (start + next.len).update(from: pointer + range.upperBound, count: len - range.upperBound)
        }
        next.len = newLength
        swapStorage(with: next)
    }

    public func pushStr(_ value: String) {
        guard !value.isEmpty else { return }
        var value = value
        value.withUTF8 { bytes in
            reserve(bytes.count)
            (pointer! + len).update(from: bytes.baseAddress!, count: bytes.count)
            len += bytes.count
        }
    }

    public func push(_ character: Character) { pushStr(String(character)) }

    public func truncate(_ byte: Int) {
        precondition(byte >= 0)
        if byte < len { replaceRange(byte..<len, with: "") }
    }

    public func clear() {
        precondition(borrows == 0, "Cannot mutate borrowed secret storage")
        if let pointer { wipeSecret(pointer, capacity) }
        len = 0
    }

    public func clearAndShrink() {
        clear()
        pointer?.deallocate()
        pointer = nil
        capacity = 0
    }

    private func swapStorage(with other: SecretString) {
        precondition(borrows == 0 && other.borrows == 0, "Cannot move borrowed secret storage")
        swap(&pointer, &other.pointer)
        swap(&len, &other.len)
        swap(&capacity, &other.capacity)
    }

    public func take() -> SecretString {
        let other = SecretString()
        swapStorage(with: other)
        return other
    }
}
