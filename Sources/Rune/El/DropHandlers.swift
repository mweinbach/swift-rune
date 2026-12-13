import Foundation

public typealias DropFileHandlesHandler = EventHandler<[RuneFileHandle], Void>
public typealias PayloadDragStartHandler = EventHandler<DragPayload, Void>
public typealias PayloadDragEndHandler = EventHandler<PayloadDragOutcome, Void>
public typealias PayloadHoverHandler = EventHandler<PayloadHover, Void>
public typealias PayloadDropHandler = PairEventHandler<DragPayload, PointerEvent, Void>
public typealias AcceptsDragHandler = StateRefHandler<[URL], Bool>
public typealias AcceptsPayloadHandler = StateRefHandler<DragPayload, Bool>
public typealias DragPayloadHandler = StateRefHandler<Void, DragPayload?>

/// An erased query with read-only access to app and component state. Concrete
/// builders use the typed path and do not have to allocate a temporary state box.
public final class StateRefHandler<Value, Result> {
    public typealias Erased = (StateRef, Value) -> Result
    private let typed: Any?
    private let erased: Erased

    private init(typed: Any?, erased: @escaping Erased) {
        self.typed = typed
        self.erased = erased
    }

    public convenience init<S>(_ body: @escaping (S, Value) -> Result) {
        self.init(typed: body) { state, value in body(state.downcast(S.self), value) }
    }

    public static func new<S>(_ body: @escaping (S, Value) -> Result) -> StateRefHandler {
        StateRefHandler(body)
    }

    public static func any(_ body: @escaping (Value) -> Result) -> StateRefHandler {
        StateRefHandler(typed: body) { _, value in body(value) }
    }

    public static func fromErased(_ body: @escaping Erased) -> StateRefHandler {
        StateRefHandler(typed: nil, erased: body)
    }

    public func call(_ state: StateRef, _ value: Value) -> Result { erased(state, value) }

    public func call<S>(_ state: S, _ value: Value) -> Result {
        if let body = typed as? (S, Value) -> Result { return body(state, value) }
        if let body = typed as? (Value) -> Result { return body(value) }
        return erased(StateRef(state), value)
    }

    public func ptrEq(_ other: StateRefHandler) -> Bool { self === other }

    internal func action<S>() -> (S, Value) -> Result {
        if let body = typed as? (S, Value) -> Result { return body }
        return call
    }
}

public extension StateRefHandler where Value == Void {
    convenience init<S>(_ body: @escaping (S) -> Result) {
        self.init(typed: body) { state, _ in body(state.downcast(S.self)) }
    }

    static func new<S>(_ body: @escaping (S) -> Result) -> StateRefHandler { StateRefHandler(body) }
    static func any(_ body: @escaping () -> Result) -> StateRefHandler {
        StateRefHandler(typed: body) { _, _ in body() }
    }
    static func fromErased(_ body: @escaping (StateRef) -> Result) -> StateRefHandler {
        StateRefHandler(typed: nil) { state, _ in body(state) }
    }
    func call(_ state: StateRef) -> Result { erased(state, ()) }
    func call<S>(_ state: S) -> Result {
        if let body = typed as? (S) -> Result { return body(state) }
        if let body = typed as? () -> Result { return body() }
        return erased(StateRef(state), ())
    }
}

/// Drag previews are visual snapshots. State-erased previews use an inert
/// element tree so they can safely cross a window's generic state boundary.
public final class DragPreviewHandler {
    public typealias Erased = (StateRef) -> El<Void>
    private let typed: Any?
    private let erased: Erased

    private init(typed: Any?, erased: @escaping Erased) {
        self.typed = typed
        self.erased = erased
    }

    public convenience init<S>(_ build: @escaping (S) -> El<S>) {
        self.init(typed: build) { access in
            let state = access.downcast(S.self)
            return build(state).liftHandlers(isValid: { false }, get: { state }, set: { _ in }, visualOnly: true)
        }
    }

    public static func new<S>(_ body: @escaping (S) -> El<S>) -> DragPreviewHandler { DragPreviewHandler(body) }
    public static func any(_ body: @escaping () -> El<Void>) -> DragPreviewHandler {
        DragPreviewHandler(typed: nil) { _ in body() }
    }
    public static func fromErased(_ body: @escaping Erased) -> DragPreviewHandler {
        DragPreviewHandler(typed: nil, erased: body)
    }

    public func call(_ state: StateRef) -> El<Void> { erased(state) }
    public func call<S>(_ state: S) -> El<S> {
        if let build = typed as? (S) -> El<S> { return build(state) }
        return erased(StateRef(state)).liftHandlers(
            isValid: { false }, get: { () }, set: { _ in }, visualOnly: true
        )
    }

    public func ptrEq(_ other: DragPreviewHandler) -> Bool { self === other }
}

public extension El {
    func onDropFileHandlesHandler(_ handler: DropFileHandlesHandler) -> Self {
        onDropFileHandles(handler.action())
    }
    func onDropRejectedHandler(_ handler: DropFilesHandler) -> Self { onDropRejected(handler.action()) }
    func onDropRejectedFileHandlesHandler(_ handler: DropFileHandlesHandler) -> Self {
        onDropRejectedFileHandles(handler.action())
    }
    func acceptsDragHandler(_ handler: AcceptsDragHandler) -> Self {
        acceptsDrag { state, info in handler.call(state, info.paths) }
    }
    func onDragPayloadHandler(_ handler: DragPayloadHandler) -> Self { onDragPayload(handler.call) }
    func draggableHandler(_ handler: DragPayloadHandler) -> Self { onDragPayloadHandler(handler) }
    func dragPreviewHandler(_ handler: DragPreviewHandler) -> Self { dragPreview(handler.call) }
    func acceptsPayloadHandler(_ handler: AcceptsPayloadHandler) -> Self { acceptsPayload(handler.action()) }
    func onPayloadDragStartHandler(_ handler: PayloadDragStartHandler) -> Self {
        onPayloadDragStart(handler.action())
    }
    func onPayloadDragEndHandler(_ handler: PayloadDragEndHandler) -> Self { onPayloadDragEnd(handler.action()) }
    func onPayloadHoverHandler(_ handler: PayloadHoverHandler) -> Self { onPayloadHover(handler.action()) }
    func onPayloadDropHandler(_ handler: PayloadDropHandler) -> Self {
        withAppDropTarget { $0.drops.setUntyped(handler) }
    }
}
