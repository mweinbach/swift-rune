import Foundation

/// A prebuilt transaction callback shared by controls and element builders.
/// A typed call goes straight to the user's closure. Erased calls can address
/// either slot of a StateAccess, including a secondary component state.
public final class EventHandler<Event, Result> {
    public typealias Erased = (inout StateAccess, Event, inout Tx) -> Result
    private let typed: Any?
    private let erased: Erased

    private init(typed: Any?, erased: @escaping Erased) {
        self.typed = typed
        self.erased = erased
    }

    public convenience init<S>(_ body: @escaping (inout S, Event, inout Tx) -> Result) {
        self.init(typed: body) { access, event, tx in
            access.downcast(S.self) { body(&$0, event, &tx) }
        }
    }

    public static func new<S>(_ body: @escaping (inout S, Event, inout Tx) -> Result) -> EventHandler {
        EventHandler(body)
    }

    public static func any(_ body: @escaping (Event, inout Tx) -> Result) -> EventHandler {
        EventHandler(typed: body) { _, value, tx in body(value, &tx) }
    }

    public static func fromErased(_ body: @escaping Erased) -> EventHandler {
        EventHandler(typed: nil, erased: body)
    }

    public func call(_ access: inout StateAccess, _ value: Event, _ tx: inout Tx) -> Result {
        erased(&access, value, &tx)
    }

    public func call<S>(_ state: inout S, _ value: Event, _ tx: inout Tx) -> Result {
        if let body = typed as? (inout S, Event, inout Tx) -> Result {
            return body(&state, value, &tx)
        }
        if let body = typed as? (Event, inout Tx) -> Result {
            return body(value, &tx)
        }
        return StateAccess.one(&state) { erased(&$0, value, &tx) }
    }

    public func ptrEq(_ other: EventHandler) -> Bool { self === other }

    internal func action<S>() -> (inout S, Event, inout Tx) -> Result {
        if let body = typed as? (inout S, Event, inout Tx) -> Result { return body }
        return call
    }
}

/// A transaction callback carrying two event arguments, e.g. a pill ID and press.
public final class PairEventHandler<A, B, Result> {
    public typealias Erased = (inout StateAccess, A, B, inout Tx) -> Result
    private let inner: EventHandler<(A, B), Result>

    private init(_ inner: EventHandler<(A, B), Result>) { self.inner = inner }

    public convenience init<S>(_ body: @escaping (inout S, A, B, inout Tx) -> Result) {
        self.init(EventHandler { (state: inout S, pair: (A, B), tx: inout Tx) in
            body(&state, pair.0, pair.1, &tx)
        })
    }

    public static func new<S>(_ body: @escaping (inout S, A, B, inout Tx) -> Result) -> PairEventHandler {
        PairEventHandler(body)
    }

    public static func any(_ body: @escaping (A, B, inout Tx) -> Result) -> PairEventHandler {
        PairEventHandler(.any { value, tx in body(value.0, value.1, &tx) })
    }

    public static func fromErased(_ body: @escaping Erased) -> PairEventHandler {
        PairEventHandler(.fromErased { access, pair, tx in body(&access, pair.0, pair.1, &tx) })
    }

    public func call(_ access: inout StateAccess, _ a: A, _ b: B, _ tx: inout Tx) -> Result {
        inner.call(&access, (a, b), &tx)
    }

    public func call<S>(_ state: inout S, _ a: A, _ b: B, _ tx: inout Tx) -> Result {
        inner.call(&state, (a, b), &tx)
    }

    public func ptrEq(_ other: PairEventHandler) -> Bool { self === other }
}

/// A state observer or query without a transaction.
public final class StateHandler<Value, Result> {
    public typealias Erased = (inout StateAccess, Value) -> Result
    private let erased: Erased

    private init(erased: @escaping Erased) { self.erased = erased }

    public convenience init<S>(_ body: @escaping (inout S, Value) -> Result) {
        self.init(erased: { access, value in access.downcast(S.self) { body(&$0, value) } })
    }

    public static func new<S>(_ body: @escaping (inout S, Value) -> Result) -> StateHandler {
        StateHandler(body)
    }

    public static func any(_ body: @escaping (Value) -> Result) -> StateHandler {
        StateHandler(erased: { _, value in body(value) })
    }

    public static func fromErased(_ body: @escaping Erased) -> StateHandler {
        StateHandler(erased: body)
    }

    public func call(_ access: inout StateAccess, _ value: Value) -> Result { erased(&access, value) }
    public func call<S>(_ state: inout S, _ value: Value) -> Result {
        StateAccess.one(&state) { erased(&$0, value) }
    }

    public func ptrEq(_ other: StateHandler) -> Bool { self === other }
}

public typealias BoolHandler = EventHandler<Bool, Void>
public typealias KeyHandler = EventHandler<KeyEvent, Bool>
public typealias A11yActionHandler = PairEventHandler<String, AccessibilityAction, Bool>
public typealias LayoutHandler = EventHandler<[Float], Void>
public typealias StepHandler = EventHandler<Int, Void>
public typealias ValueHandler = EventHandler<Double, Void>
public typealias PointerHandler = EventHandler<PointerEvent, Void>
public typealias WheelHandler = EventHandler<WheelEvent, Bool>
public typealias MagnifyHandler = EventHandler<MagnifyEvent, Bool>
public typealias RotateHandler = EventHandler<RotateEvent, Bool>
public typealias SmartMagnifyHandler = PairEventHandler<Float, Float, Bool>
public typealias SelectionChangeHandler = EventHandler<SelectionChange, Void>
public typealias AnyPressHandler = PairEventHandler<PointerButton, PointerEvent, Void>
public typealias ButtonHandler = EventHandler<PointerButton, Bool>
public typealias DragEndHandler = EventHandler<DragOutcome, Void>
public typealias DropFilesHandler = EventHandler<[URL], Void>
public typealias DropTextHandler = EventHandler<String, Void>
public typealias InputPressHandler = EventHandler<InputPress, Bool>
public typealias LinkHandler = EventHandler<String, Void>
public typealias LinkSecondaryHandler = PairEventHandler<String, PointerPress, Void>
public typealias LinkHoverHandler = PairEventHandler<String?, [Float]?, Void>
public typealias LinkFocusHandler = PairEventHandler<String?, [Float]?, Void>
public typealias InputPasteHandler = EventHandler<ClipboardContent, Bool>
public typealias InputCopyHandler = EventHandler<Bool, ClipboardContent?>
public typealias PasteHandler = EventHandler<String, Void>
public typealias PasteContentHandler = EventHandler<ClipboardContent, Void>
public typealias PillPressHandler = PairEventHandler<String, PointerPress, Bool>
public typealias FieldMenuPickHandler = PairEventHandler<String, FieldMenuContext, Void>
public typealias SpellcheckLanguagesHandler = EventHandler<[String], Void>
public typealias VisibleRowsHandler = StateHandler<Range<Int>, Bool>
public typealias ScrollBoolHandler = StateHandler<Bool, Bool>
public typealias ScrollSnapHandler = StateHandler<String?, Bool>

public final class FieldMenuBuildHandler {
    public typealias Erased = (inout StateAccess, FieldMenuContext, PopupMenu) -> PopupMenu
    private let erased: Erased

    private init(erased: @escaping Erased) { self.erased = erased }

    public convenience init<S>(_ body: @escaping (inout S, FieldMenuContext, PopupMenu) -> PopupMenu) {
        self.init(erased: { access, ctx, menu in access.downcast(S.self) { body(&$0, ctx, menu) } })
    }

    public static func new<S>(_ body: @escaping (inout S, FieldMenuContext, PopupMenu) -> PopupMenu) -> FieldMenuBuildHandler {
        FieldMenuBuildHandler(body)
    }

    public static func any(_ body: @escaping (FieldMenuContext, PopupMenu) -> PopupMenu) -> FieldMenuBuildHandler {
        FieldMenuBuildHandler(erased: { _, ctx, menu in body(ctx, menu) })
    }

    public static func fromErased(_ body: @escaping Erased) -> FieldMenuBuildHandler {
        FieldMenuBuildHandler(erased: body)
    }

    public func call(_ access: inout StateAccess, _ ctx: FieldMenuContext, _ menu: PopupMenu) -> PopupMenu {
        erased(&access, ctx, menu)
    }

    public func call<S>(_ state: inout S, _ ctx: FieldMenuContext, _ menu: PopupMenu) -> PopupMenu {
        StateAccess.one(&state) { erased(&$0, ctx, menu) }
    }

    public func ptrEq(_ other: FieldMenuBuildHandler) -> Bool { self === other }
}

/// Physical inputs can be offered to multiple scopes. A handler whose state is
/// absent declines the event so it can continue through the input hierarchy.
public final class PhysicalInputHandler {
    public typealias Erased = EventHandler<PhysicalInput, Bool>.Erased
    private let inner: EventHandler<PhysicalInput, Bool>

    private init(_ inner: EventHandler<PhysicalInput, Bool>) { self.inner = inner }

    public convenience init<S>(_ body: @escaping (inout S, PhysicalInput, inout Tx) -> Bool) {
        self.init(.fromErased { state, event, tx in
            state.cast(S.self) { body(&$0, event, &tx) } ?? false
        })
    }

    public static func new<S>(_ body: @escaping (inout S, PhysicalInput, inout Tx) -> Bool) -> PhysicalInputHandler {
        PhysicalInputHandler(body)
    }

    public static func any(_ body: @escaping (PhysicalInput, inout Tx) -> Bool) -> PhysicalInputHandler {
        PhysicalInputHandler(.any(body))
    }

    public static func fromErased(_ body: @escaping Erased) -> PhysicalInputHandler {
        PhysicalInputHandler(.fromErased(body))
    }

    public func call(_ state: inout StateAccess, _ event: PhysicalInput, _ tx: inout Tx) -> Bool {
        inner.call(&state, event, &tx)
    }

    public func call<S>(_ state: inout S, _ event: PhysicalInput, _ tx: inout Tx) -> Bool {
        inner.call(&state, event, &tx)
    }

    public func ptrEq(_ other: PhysicalInputHandler) -> Bool { self === other }
}
