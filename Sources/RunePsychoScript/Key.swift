// rune-psychoscript/src/bridge/mod.rs
import Foundation

public struct Key: Hashable, Sendable, ExpressibleByStringLiteral {
    public let name: String
    public init(_ name: String) { self.name = name }
    public init(stringLiteral value: String) { self.init(value) }
    public var asStr: String { name }
    public static let maxInternedKeys = 4096
    public static let maxInternedBytes = 1_048_576

    public static func lookup(_ name: String) -> Key? { pool.lookup(name, insert: false) }
    public static func tryIntern(_ name: String) -> Key? { pool.lookup(name, insert: true) }
    /// Swift keys own their strings, so a full table can return an uncached key.
    public static func intern(_ name: String) -> Key { tryIntern(name) ?? Key(name) }
    // JS property names are byte-exact, including canonically equivalent Unicode.
    public static func == (lhs: Key, rhs: Key) -> Bool { lhs.name.utf8.elementsEqual(rhs.name.utf8) }
    public func hash(into hasher: inout Hasher) { for byte in name.utf8 { hasher.combine(byte) } }

    fileprivate static let pool = KeyPool()
}

private final class KeyPool: @unchecked Sendable {
    private let lock = NSLock()
    private var keys: Set<Key> = []
    private var bytes = 0
    var retained: Int { lock.withLock { bytes + keys.capacity * (MemoryLayout<Key>.stride + 1) } }
    func lookup(_ name: String, insert: Bool) -> Key? {
        let count = name.utf8.count
        guard count <= Key.maxInternedBytes else { return nil }
        let key = Key(name)
        return lock.withLock {
            if let index = keys.firstIndex(of: key) { return keys[index] }
            guard insert, keys.count < Key.maxInternedKeys, count <= Key.maxInternedBytes - bytes else { return nil }
            bytes += count
            keys.insert(key)
            return key
        }
    }
}

public func keyPoolRetainedBytes() -> Int { Key.pool.retained }
