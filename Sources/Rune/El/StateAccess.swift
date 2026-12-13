/// The app and optional secondary state borrowed by an erased callback. The app
/// wins if both slots have the requested type. State is written back even if a
/// callback throws. Ordinary typed callbacks can bypass this adapter altogether.
public struct StateAccess: ~Copyable {
    private struct Slot {
        let type: ObjectIdentifier
        var value: Any

        init(erased state: Any) {
            type = ObjectIdentifier(Swift.type(of: state))
            value = state
        }

        init<S>(_ state: S) {
            type = ObjectIdentifier(S.self)
            value = state
        }

        mutating func withValue<S, Result>(_ body: (inout S) throws -> Result) rethrows -> Result {
            var typed = value as! S
            defer { value = typed }
            return try body(&typed)
        }
    }

    private var app: Slot
    private var extra: Slot?

    private init(_ app: Slot, _ extra: Slot? = nil) {
        self.app = app
        self.extra = extra
    }

    internal static func erased<Result>(
        _ app: inout Any, _ body: (inout StateAccess) throws -> Result
    ) rethrows -> Result {
        var access = StateAccess(Slot(erased: app))
        defer { app = access.app.value }
        return try body(&access)
    }

    public static func one<S, Result>(
        _ app: inout S, _ body: (inout StateAccess) throws -> Result
    ) rethrows -> Result {
        var access = StateAccess(Slot(app))
        defer { app = access.app.value as! S }
        return try body(&access)
    }

    public static func two<S, Extra, Result>(
        _ app: inout S, _ extra: inout Extra,
        _ body: (inout StateAccess) throws -> Result
    ) rethrows -> Result {
        var access = StateAccess(Slot(app), Slot(extra))
        defer {
            app = access.app.value as! S
            extra = access.extra!.value as! Extra
        }
        return try body(&access)
    }

    /// Pass the current slots to a read-only resolver without erasing their
    /// declared types. Value-type slots reflect mutations made up to this call.
    public borrowing func asStateRef() -> StateRef {
        StateRef(appSlot: (app.type, app.value), extraSlot: extra.map { ($0.type, $0.value) })
    }

    /// Lend these slots to a nested handler for the duration of one call.
    public mutating func reborrow<Result>(
        _ body: (inout StateAccess) throws -> Result
    ) rethrows -> Result {
        try body(&self)
    }

    /// Runs the callback if the exact requested state type is present.
    @discardableResult
    public mutating func cast<S, Result>(
        _ type: S.Type = S.self, _ body: (inout S) throws -> Result
    ) rethrows -> Result? {
        let requested = ObjectIdentifier(type)
        if app.type == requested { return try app.withValue(body) }
        guard extra?.type == requested else { return nil }
        return try extra!.withValue(body)
    }

    /// Requires a slot of type S to exist.
    @discardableResult
    public mutating func downcast<S, Result>(
        _ type: S.Type = S.self, _ body: (inout S) throws -> Result
    ) rethrows -> Result {
        guard let result = try cast(type, body) else {
            preconditionFailure("No state of type \(type) is available to this Rune handler")
        }
        return result
    }
}
