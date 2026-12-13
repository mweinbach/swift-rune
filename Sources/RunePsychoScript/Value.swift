// rune-psychoscript/src/bridge/val.rs
import CQuickJS

/// Scalar values are portable. A JavaScript object carries its owning VM and
/// cannot be interpreted as a reference in a different or reloaded session.
public struct Val {
    enum Storage {
        case undefined, null
        case bool(Bool), num(Double), token(UInt64)
        case ref(JSReference)
    }
    let storage: Storage
    init(_ storage: Storage) { self.storage = storage }

    public static var undefined: Val { Val(.undefined) }
    public static var null: Val { Val(.null) }
    public static func bool(_ b: Bool) -> Val { Val(.bool(b)) }
    public static func num(_ n: Double) -> Val { Val(.num(n)) }

    static let uiBit: UInt64 = 1 << 47
    public static let maxToken: UInt64 = uiBit - 1
    public static func token(_ value: UInt64) -> Val { Val(.token(value & maxToken)) }
    public static func tryToken(_ value: UInt64) -> Val? { value <= maxToken ? token(value) : nil }
    static func uiHandle(_ id: UInt64) -> Val { Val(.token(uiBit | (id & maxToken))) }
    var asUIHandle: UInt64? {
        if case .token(let bits) = storage, bits & Self.uiBit != 0 { return bits & Self.maxToken }
        return nil
    }

    public var isUndefined: Bool { if case .undefined = storage { return true }; return false }
    public var isNull: Bool { if case .null = storage { return true }; return false }
    public var isNullish: Bool { isNull || isUndefined }
    public var isToken: Bool { asToken != nil }
    public var isStr: Bool { reference.map { JS_IsString($0.value) } ?? false }
    public var isObjRef: Bool { reference.map { JS_IsObject($0.value) } ?? false }
    public var asBool: Bool? { if case .bool(let b) = storage { return b }; return nil }
    public var asF64: Double? { if case .num(let n) = storage { return n }; return nil }
    public var asToken: UInt64? {
        if case .token(let bits) = storage, bits & Self.uiBit == 0 { return bits }
        return nil
    }
    public var asI64: Int64? {
        guard let number = asF64, abs(number) <= 9_007_199_254_740_991 else { return nil }
        return Int64(exactly: number)
    }
    public var asU32: UInt32? { asF64.flatMap { UInt32(exactly: $0) } }
    public var asI32: Int32? { asF64.flatMap { Int32(exactly: $0) } }

    var reference: JSReference? {
        if case .ref(let value) = storage { return value }
        return nil
    }
    func belongs(to engine: Engine) -> Bool { reference.map { $0.engine === engine } ?? true }
    /// Return an owned value. The caller must give it to QuickJS or release it.
    func copyJS(_ engine: Engine) -> JSValue {
        switch storage {
        case .undefined: rjs_undefined()
        case .null: rjs_null()
        case .bool(let b): JS_NewBool(engine.ctx, b)
        case .num(let n): JS_NewNumber(engine.ctx, n)
        case .token(let bits): rjs_token(engine.state, bits)
        case .ref(let ref): ref.engine === engine ? JS_DupValue(engine.ctx, ref.value) : rjs_undefined()
        }
    }
}

/// One owned JSValue. ARC copies of a Val share this reference. A JSReference
/// retains the allocator, never the host, its scripts, callbacks or user data.
final class JSReference {
    let engine: Engine
    let value: JSValue
    init(_ value: JSValue, engine: Engine) {
        self.value = value
        self.engine = engine
    }
    deinit { JS_FreeValue(engine.ctx, value) }
}

public struct DirectArgs {
    public let this: Val
    public let values: [Val]
    public var len: Int { values.count }
    public var isEmpty: Bool { values.isEmpty }
    public func get(_ index: Int) -> Val { values.indices.contains(index) ? values[index] : .undefined }
    public subscript(index: Int) -> Val { self.get(index) }
}
