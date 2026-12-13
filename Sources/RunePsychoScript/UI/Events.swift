// rune-psychoscript/src/ui/mod.rs, options.rs and functions.rs
import Rune

public typealias EventRouter = (UInt64, RoutedEvent, inout Tx?) -> Bool

/// A route can run the event immediately or hold it until a later transaction.
/// Delivery consumes the event. Events from a replaced VM are always dropped.
public final class RoutedEvent {
    public let tag: UInt64
    private var handler: Handler?
    private let event: ScriptData

    init(_ handler: Handler, tag: UInt64, event: ScriptData) {
        self.handler = handler
        self.tag = tag
        self.event = event
    }
    @discardableResult public func run(_ tx: inout Tx?) -> Bool {
        guard let handler else { return false }
        self.handler = nil
        return handler.dispatch(event, &tx)
    }
    @discardableResult public func run() -> Bool {
        var tx: Tx?
        return run(&tx)
    }
}

typealias EventFields = [String: ScriptData]

func normalized(_ x: Float, _ extent: Float) -> ScriptData {
    .number(extent > 0 && x.isFinite ? Double(min(1, max(0, x / extent))) : 0)
}

public final class Handler {
    weak var script: Script?
    let function: JsFn
    let tag: UInt64?
    init(_ script: Script, _ function: JsFn, tag: UInt64?) {
        self.script = script
        self.function = function
        self.tag = tag
    }

    @discardableResult func handle(_ kind: String, _ key: String?, fields: EventFields,
                                   tx: inout Tx?) -> Bool {
        guard let script, script.vmId == function.vmId else { return false }
        var values: EventFields = ["kind": .string(kind)]
        if let key { values["key"] = .string(key) }
        values.merge(fields) { _, new in new }
        if let tag, let route = script.router {
            return route(tag, RoutedEvent(self, tag: tag, event: .map(values)), &tx)
        }
        return dispatch(.map(values), &tx)
    }

    fileprivate func dispatch(_ event: ScriptData, _ tx: inout Tx?) -> Bool {
        guard let script, !script.isEntered, script.vmId == function.vmId else { return false }
        // A JS exception was still a delivered event. Script.enter logged it.
        try? script.spawnFn(function, [event], tx: &tx)
        return true
    }

    func send<State>(_ state: inout State, _ tx: inout Tx, _ kind: String, _ key: String?,
                     _ fields: EventFields = [:], modifiers: Bool = true) {
        var params = fields
        if modifiers {
            params["shift"] = params["shift"] ?? .bool(tx.mods.shift)
            params["alt"] = params["alt"] ?? .bool(tx.mods.alt)
            params["mod"] = params["mod"] ?? .bool(tx.mods.cmd || tx.mods.primaryCommand)
        }
        script?.aroundWrite(&state, &tx) { transaction in
            self.handle(kind, key, fields: params, tx: &transaction)
        }
    }
    func hover<State>(_ el: El<State>, _ key: String?) -> El<State> {
        el.onHoverChange { state, entered, tx in
            self.send(&state, &tx, "hover", key, ["entered": .bool(entered)], modifiers: false)
        }
    }
    func drag<State>(_ el: El<State>, _ key: String?) -> El<State> {
        el.onDrag { state, d, tx in
            let fields: EventFields = [
                "phase": .string(d.phase.rawValue),
                "x": .number(Double(d.local.x)), "y": .number(Double(d.local.y)),
                "fx": normalized(d.local.x, d.size.x), "fy": normalized(d.local.y, d.size.y),
                "dx": .number(Double(d.delta.x)), "dy": .number(Double(d.delta.y)),
                "cancelled": .bool(d.isCancelled)
            ]
            self.send(&state, &tx, "drag", key, fields)
        }
    }
    func scroll<State>(_ el: El<State>, _ key: String?) -> El<State> {
        el.bindPath { path, patch in
            patch.onScrollOffset { pos in
                self.script?.queueScroll(path, self, key, pos)
            }
        }
    }
}

public struct Press {
    let handler: Handler
    let key: String?

    public func attach<State>(_ el: El<State>, fields: [(String, ScriptData)] = []) -> El<State> {
        el.onClick { state, tx in self.run(&state, &tx, fields: fields) }
    }
    public func run<State>(_ state: inout State, _ tx: inout Tx, fields: [(String, ScriptData)] = []) {
        handler.send(&state, &tx, "press", key, Dictionary(fields, uniquingKeysWith: { _, new in new }))
    }
}
