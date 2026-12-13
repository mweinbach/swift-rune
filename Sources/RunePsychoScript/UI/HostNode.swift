// rune-psychoscript/src/ui/host.rs
import Rune

public struct HostNode {
    public let name: String
    let build: (NodeArgs) throws -> Any
    private(set) var known: ((String) -> Bool)?

    public init<State>(_ name: String, build: @escaping (NodeArgs) throws -> El<State>) {
        self.name = name
        self.build = build
    }
    /// Declare additional consumed properties, including conditional ones.
    public func props(_ known: @escaping (String) -> Bool) -> Self {
        var copy = self
        copy.known = known
        return copy
    }
}

public enum Prop {
    case bool(Bool), number(Double), string(String), data(ScriptData), function(Handler)
}

/// Host builders consume their own props. Remaining properties are applied by
/// the standard decoder, so the same style/event API works on custom nodes.
public final class NodeArgs {
    public let content: String?
    public let dark: Bool
    public let reducedMotion: Bool
    private let props: [String: Prop]
    private let childStorage: Any
    private let resolve: (String) -> Color?
    private let lookup: (String) -> Color?
    private(set) var used = Set<String>()

    init<State>(_ content: String?, _ props: [String: Prop], children: [El<State>],
                dark: Bool, reducedMotion: Bool, resolve: @escaping (String) -> Color?,
                lookup: @escaping (String) -> Color?) {
        self.content = content
        self.props = props
        childStorage = children
        self.dark = dark
        self.reducedMotion = reducedMotion
        self.resolve = resolve
        self.lookup = lookup
    }
    public func children<State>(_: State.Type = State.self) -> [El<State>] {
        childStorage as? [El<State>] ?? []
    }
    var key: String? { if case .string(let key) = props["key"] { key } else { nil } }
    public func get(_ name: String) -> Prop? {
        guard let p = props[name] else { return nil }
        used.insert(name)
        return p
    }
    public func number(_ name: String) -> Double? {
        if case .number(let n) = get(name) { n } else { nil }
    }
    public func string(_ name: String) -> String? {
        if case .string(let s) = get(name) { s } else { nil }
    }
    public func flag(_ name: String) -> Bool {
        if case .bool(true) = get(name) { true } else { false }
    }
    public func data(_ name: String) -> ScriptData? {
        switch get(name) {
        case .data(let d): d
        case .number(let n): .number(n)
        case .string(let s): .string(s)
        case .bool(let b): .bool(b)
        case .function, nil: nil
        }
    }
    public func color(_ name: String) -> Color? { string(name).flatMap(resolve) }
    public func palette(_ name: String) -> Color? { lookup(name) }
    public func handler(_ name: String) -> Handler? {
        if case .function(let h) = get(name) { h } else { nil }
    }
    public func pressLater(_ name: String) -> Press? {
        handler(name).map { Press(handler: $0, key: key) }
    }
    public func onPress<State>(_ el: El<State>, _ name: String) -> El<State> {
        let menu = flag("menuTrigger")
        guard let press = pressLater(name) else { return el }
        let attached = press.attach(el)
        return menu ? attached.pressOnDown() : attached
    }
    public func onPressWith<State>(_ el: El<State>, _ name: String,
                                   fields: [(String, ScriptData)]) -> El<State> {
        pressLater(name)?.attach(el, fields: fields) ?? el
    }
    public func onHover<State>(_ el: El<State>, _ name: String) -> El<State> {
        handler(name)?.hover(el, key) ?? el
    }
}
