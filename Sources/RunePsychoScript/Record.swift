// rune-psychoscript/src/handle.rs
/// Fluent construction of an ordinary JS object in its owning session.
public final class Record {
    public let ctx: HostCtx
    private let object: Val

    private init(_ ctx: HostCtx, _ capacity: Int) {
        self.ctx = ctx
        object = ctx.newObject(capacity)
    }
    public static func build(_ ctx: HostCtx, _ capacity: Int = 0,
                             _ fill: (Record) throws -> Void) rethrows -> Val {
        let record = Record(ctx, capacity)
        try fill(record)
        return record.finish()
    }
    @discardableResult public func keyVal(_ key: Key, _ value: Val) -> Record {
        ctx.objSet(object, key, value)
        return self
    }
    @discardableResult public func val(_ name: String, _ value: Val) -> Record {
        ctx.objSetStr(object, name, value)
        return self
    }
    @discardableResult public func str(_ name: String, _ value: String) -> Record { val(name, ctx.newStr(value)) }
    @discardableResult public func optStr(_ name: String, _ value: String?) -> Record {
        if let value { str(name, value) }
        return self
    }
    @discardableResult public func num(_ name: String, _ value: Double) -> Record { val(name, .num(value)) }
    @discardableResult public func int(_ name: String, _ value: Int64) -> Record { num(name, Double(value)) }
    @discardableResult public func bool(_ name: String, _ value: Bool) -> Record { val(name, .bool(value)) }
    @discardableResult public func bytes(_ name: String, _ value: [UInt8]) -> Record { val(name, ctx.newBytes(value)) }
    @discardableResult public func data(_ name: String, _ value: ScriptData) -> Record { val(name, value.toVal(ctx)) }
    @discardableResult public func record(_ name: String, _ capacity: Int = 0,
                                          _ fill: (Record) throws -> Void) rethrows -> Record {
        val(name, try Self.build(ctx, capacity, fill))
    }
    @discardableResult public func array(_ name: String, _ capacity: Int = 0,
                                         _ fill: (HostCtx, Val) throws -> Void) rethrows -> Record {
        let array = ctx.newArray(capacity)
        try fill(ctx, array)
        return val(name, array)
    }
    public func finish() -> Val { object }
}
