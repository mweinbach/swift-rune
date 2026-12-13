/// Value operations observe the payload through the same read path as a view.
/// Evaluate user code after releasing each cell's lock, even for self-comparison.
extension Tracked: Equatable where T: Equatable {
    public static func == (lhs: Tracked, rhs: Tracked) -> Bool { lhs.value == rhs.value }
    public static func == (lhs: Tracked, rhs: T) -> Bool { lhs.value == rhs }
    public static func == (lhs: T, rhs: Tracked) -> Bool { lhs == rhs.value }
    public static func != (lhs: Tracked, rhs: T) -> Bool { !(lhs == rhs) }
    public static func != (lhs: T, rhs: Tracked) -> Bool { !(lhs == rhs) }
}

/// The hash follows the payload. Use the stable cell ID as the dictionary key
/// when the value may change while the key is stored.
extension Tracked: Hashable where T: Hashable {
    public func hash(into hasher: inout Hasher) { value.hash(into: &hasher) }
}

extension Tracked: CustomDebugStringConvertible {
    /// Diagnostic formatting must not subscribe the caller to changes.
    public var debugDescription: String { String(reflecting: untracked) }
}

extension Tracked: Encodable where T: Encodable {
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

extension Tracked: Decodable where T: Decodable {
    /// Only the payload crosses the wire. Give it a fresh identity and version.
    public convenience init(from decoder: any Decoder) throws {
        self.init(try decoder.singleValueContainer().decode(T.self))
    }
}

extension Tracked: Sequence where T: Sequence {
    public func makeIterator() -> T.Iterator { value.makeIterator() }
}

extension Tracked where T: RangeReplaceableCollection {
    public convenience init<S: Sequence>(collecting elements: S) where S.Element == T.Element {
        self.init(T(elements))
    }
}
