// rune-psychoscript/src/data.rs
import Foundation

/// An owned, transferable snapshot. No VM references or executable values
/// cross the host boundary. Binary data stays binary until encoded as JSON.
public enum ScriptData: Equatable, Sendable, Codable {
    case `nil`
    case bool(Bool)
    case integer(Int64)
    case number(Double)
    case string(String)
    case bytes([UInt8])
    case list([ScriptData])
    case map([String: ScriptData])

    public static let maxDepth = 64
    public static let maxValues = 65_536

    public var asBool: Bool? { if case .bool(let b) = self { return b }; return nil }
    public var asI64: Int64? { if case .integer(let i) = self { return i }; return nil }
    public var asF64: Double? {
        switch self {
        case .integer(let i): Double(i)
        case .number(let d): d
        default: nil
        }
    }
    public var asStr: String? { if case .string(let s) = self { return s }; return nil }
    public var asBytes: [UInt8]? { if case .bytes(let b) = self { return b }; return nil }
    public func get(_ key: String) -> Self {
        if case .map(let values) = self { return values[key] ?? .nil }
        return .nil
    }
    public subscript(key: String) -> Self { self.get(key) }

    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer()
        if raw.decodeNil() { self = .nil }
        else if let b = try? raw.decode(Bool.self) { self = .bool(b) }
        else if let n = try? raw.decode(Int64.self) { self = .integer(n) }
        else if let n = try? raw.decode(Double.self) { self = .number(n) }
        else if let s = try? raw.decode(String.self) { self = .string(s) }
        else if let a = try? raw.decode([Self].self) { self = .list(a) }
        else { self = .map(try raw.decode([String: Self].self)) }
    }
    public func encode(to encoder: any Encoder) throws {
        var raw = encoder.singleValueContainer()
        switch self {
        case .nil: try raw.encodeNil()
        case .bool(let v): try raw.encode(v)
        case .integer(let v): try raw.encode(v)
        case .number(let v): if v.isFinite { try raw.encode(v) } else { try raw.encodeNil() }
        case .string(let v): try raw.encode(v)
        case .bytes(let v): try raw.encode(v)
        case .list(let v): try raw.encode(v)
        case .map(let v): try raw.encode(v)
        }
    }
    public func decode<T: Decodable>(_ type: T.Type = T.self) throws -> T {
        try JSONDecoder().decode(type, from: JSONEncoder().encode(self))
    }
    public func toJSON() throws -> Data { try JSONEncoder().encode(self) }
    public static func fromJSON(_ data: Data) throws -> Self { try JSONDecoder().decode(Self.self, from: data) }

    /// A value that contains an empty binary payload still consumes one
    /// completion slot. Use an explicit stack for deeply nested host values.
    var binaryPayload: Int? {
        var work = [self]
        var bytes: Int?
        while let value = work.popLast() {
            switch value {
            case .bytes(let b): bytes = min(bytes ?? 0, Int.max - b.count) + b.count
            case .list(let list): work.append(contentsOf: list)
            case .map(let map): work.append(contentsOf: map.values)
            default: break
            }
        }
        return bytes
    }

    struct Budget {
        var remaining = maxValues
        // Reusing a large typed array in thousands of fields must not turn
        // a small JS heap into unbounded allocations on the Swift side.
        var bytes = 64 << 20
        var ancestors: Set<UInt64> = []

        mutating func charge(_ count: Int) -> Bool {
            guard bytes >= count else { remaining = 0; return false }
            bytes -= count
            return true
        }
    }

    public static func fromVal(_ ctx: HostCtx, _ value: Val) -> Self {
        var budget = Budget()
        return read(ctx, value, &budget)
    }
    public static func fromValBudget(_ ctx: HostCtx, _ value: Val, _ remaining: inout Int) -> Self {
        var budget = Budget(remaining: remaining)
        defer { remaining = budget.remaining }
        return read(ctx, value, &budget)
    }
    static func read(_ ctx: HostCtx, _ value: Val, _ budget: inout Budget) -> Self {
        guard budget.remaining > 0 else { return .nil }
        budget.remaining -= 1
        if value.isNullish { return .nil }
        if let b = value.asBool { return .bool(b) }
        if let i = value.asI64 { return .integer(i) }
        if let n = value.asF64 { return .number(n) }
        if let s = ctx.asStr(value) { return budget.charge(s.utf8.count) ? .string(s) : .nil }
        if let b = ctx.asBytes(value) { return budget.charge(b.count) ? .bytes(b) : .nil }
        guard budget.ancestors.count < maxDepth, ctx.isObject(value),
              let id = ctx.objId(value), budget.ancestors.insert(id).inserted else { return .nil }
        defer { budget.ancestors.remove(id) }
        if let length = ctx.arrayLen(value) {
            var list: [Self] = []
            list.reserveCapacity(min(length, budget.remaining, 1024))
            for index in 0..<length {
                guard budget.remaining > 0, !ctx.isFatal else { break }
                let element = ctx.arrayGet(value, index) ?? .undefined
                list.append(read(ctx, element, &budget))
            }
            return .list(list)
        }
        var fields: [String: Self] = [:]
        ctx.objForEach(value) { key, child in
            guard budget.remaining > 0, !child.isUndefined, !ctx.isFn(child),
                  budget.charge(key.utf8.count) else { return }
            fields[key] = read(ctx, child, &budget)
        }
        return .map(fields)
    }

    public func toVal(_ ctx: HostCtx) -> Val { write(ctx, depth: 0) }
    private func write(_ ctx: HostCtx, depth: Int) -> Val {
        switch self {
        case .nil: return .null
        case .bool(let b): return .bool(b)
        case .integer(let n): return .num(Double(n))
        case .number(let n): return .num(n)
        case .string(let s): return ctx.newStr(s)
        case .bytes(let b): return ctx.newBytes(b)
        case .list(let list):
            guard depth < Self.maxDepth else { return .null }
            let output = ctx.newArray(list.count)
            for (i, item) in list.enumerated() {
                if ctx.isFatal { break }
                ctx.arraySet(output, i, item.write(ctx, depth: depth + 1))
            }
            return output
        case .map(let map):
            guard depth < Self.maxDepth else { return .null }
            let output = ctx.newObject(map.count)
            for key in map.keys.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) {
                if ctx.isFatal { break }
                if let item = map[key] { ctx.objSetStr(output, key, item.write(ctx, depth: depth + 1)) }
            }
            return output
        }
    }
}

extension ScriptData: ExpressibleByBooleanLiteral, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral,
                      ExpressibleByFloatLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int64) { self = .integer(value) }
    public init(floatLiteral value: Double) { self = .number(value) }
    public init(arrayLiteral elements: ScriptData...) { self = .list(elements) }
    public init(dictionaryLiteral elements: (String, ScriptData)...) {
        self = .map(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
}
