/// A reusable drag action. The mutable event carries application data across
/// down, move, repeat and up samples. A read-only callback remains supported.
public final class DragHandler {
    public typealias Erased = (inout StateAccess, inout Drag, inout Tx) -> Void
    private let typed: Any?
    private let erased: Erased

    private init(typed: Any?, erased: @escaping Erased) {
        self.typed = typed
        self.erased = erased
    }

    public convenience init<S>(_ body: @escaping (inout S, inout Drag, inout Tx) -> Void) {
        self.init(typed: body) { access, drag, tx in
            access.downcast(S.self) { body(&$0, &drag, &tx) }
        }
    }

    @_disfavoredOverload
    public convenience init<S>(_ body: @escaping (inout S, Drag, inout Tx) -> Void) {
        self.init { (s: inout S, drag: inout Drag, tx: inout Tx) in body(&s, drag, &tx) }
    }

    public static func new<S>(_ body: @escaping (inout S, inout Drag, inout Tx) -> Void) -> DragHandler {
        DragHandler(body)
    }

    @_disfavoredOverload
    public static func new<S>(_ body: @escaping (inout S, Drag, inout Tx) -> Void) -> DragHandler {
        DragHandler(body)
    }

    public static func any(_ body: @escaping (inout Drag, inout Tx) -> Void) -> DragHandler {
        DragHandler(typed: body) { _, drag, tx in body(&drag, &tx) }
    }

    @_disfavoredOverload
    public static func any(_ body: @escaping (Drag, inout Tx) -> Void) -> DragHandler {
        DragHandler(typed: nil) { _, drag, tx in body(drag, &tx) }
    }

    public static func fromErased(_ body: @escaping Erased) -> DragHandler {
        DragHandler(typed: nil, erased: body)
    }

    public func call(_ access: inout StateAccess, _ drag: inout Drag, _ tx: inout Tx) {
        erased(&access, &drag, &tx)
    }

    public func call<S>(_ state: inout S, _ drag: inout Drag, _ tx: inout Tx) {
        if let callback = typed as? (inout S, inout Drag, inout Tx) -> Void {
            return callback(&state, &drag, &tx)
        }
        if let callback = typed as? (inout Drag, inout Tx) -> Void {
            return callback(&drag, &tx)
        }
        StateAccess.one(&state) { erased(&$0, &drag, &tx) }
    }

    public func call<S>(_ state: inout S, _ value: Drag, _ tx: inout Tx) {
        var drag = value
        call(&state, &drag, &tx)
    }

    public func ptrEq(_ other: DragHandler) -> Bool { self === other }

    internal func action<S>() -> (inout S, inout Drag, inout Tx) -> Void {
        if let callback = typed as? (inout S, inout Drag, inout Tx) -> Void { return callback }
        return call
    }
}

public extension El {
    /// The mutable form enables the drag's per-gesture data fields. Existing
    /// Swift callbacks taking a read-only Drag continue to use the value form.
    @_disfavoredOverload
    func onDrag(_ body: @escaping (inout State, inout Drag, inout Tx) -> Void) -> Self {
        onDragMut(body)
    }

    func onDragMut(_ body: @escaping (inout State, inout Drag, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onDrag = { state, value, tx in
            var event = value
            body(&state, &event, &tx)
        }
        copy.handlers.mutableDrag = body
        return copy
    }
}

internal extension ElementHandlers {
    func invokeDrag(_ state: inout State, _ drag: inout Drag, _ tx: inout Tx) {
        if let mutableDrag { mutableDrag(&state, &drag, &tx) }
        else { onDrag?(&state, drag, &tx) }
    }
}
