/// A missing JSON key keeps the old value. An explicit null clears it.
public enum PropChange<Value: Sendable & Equatable & Codable>: Equatable, Sendable, Codable {
    case keep
    case clear
    case set(Value)

    public var isKeep: Bool {
        if case .keep = self { return true }
        return false
    }

    @discardableResult
    public func apply(to slot: inout Value?) -> Bool {
        let old = slot
        switch self {
        case .keep: return false
        case .clear: slot = nil
        case .set(let value): slot = value
        }
        return slot != old
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        self = c.decodeNil() ? .clear : try .set(c.decode(Value.self))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .clear, .keep: try c.encodeNil()
        case .set(let value): try c.encode(value)
        }
    }
}

// Keep the public API Bool while defaulting omitted wire fields to false.
@propertyWrapper
public struct DefaultFalse: Sendable, Equatable, Codable {
    public var wrappedValue: Bool
    public init(wrappedValue: Bool) { self.wrappedValue = wrappedValue }

    public init(from decoder: Decoder) throws {
        wrappedValue = try decoder.singleValueContainer().decode(Bool.self)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(wrappedValue)
    }
}

extension KeyedDecodingContainer {
    func decode(_ type: DefaultFalse.Type, forKey key: Key) throws -> DefaultFalse {
        try DefaultFalse(wrappedValue: contains(key) && decode(Bool.self, forKey: key))
    }
    func decode<T>(_ type: PropChange<T>.Type, forKey key: Key) throws -> PropChange<T> {
        guard contains(key) else { return .keep }
        guard let value = try decodeIfPresent(T.self, forKey: key) else { return .clear }
        return .set(value)
    }
}

extension KeyedEncodingContainer {
    mutating func encode<T>(_ change: PropChange<T>, forKey key: Key) throws {
        switch change {
        case .keep: break
        case .clear: try encodeNil(forKey: key)
        case .set(let value): try encode(value, forKey: key)
        }
    }
}
