// rune-psychoscript/src/ui/mod.rs and ui/host.rs
import Rune

/// The identity of a frozen object can only be reused while pinned. Cache
/// nodes without event closures and invalidate when their resolved colors
/// or view preferences change. One JS VM may render several Swift state types.
final class ScriptTemplates {
    struct Key: Hashable {
        let id: UInt64
        let kind: String
        let state: ObjectIdentifier
    }
    struct Template<State> {
        let under: El<State>
        let props: ScriptProps
        let whole: El<State>
    }
    private struct Entry {
        let pinned: JsVal
        let dark: Bool
        let reduced: Bool
        let colors: [String: Color]
        let template: Any
        let size: Int
    }
    private var nodes = [Key: Entry]()
    private var lastDark = false
    private var lastReduced = false

    func get<State>(_ key: Key, _ env: ScriptEnvironment) -> Template<State>? {
        guard let entry = nodes[key], entry.dark == env.dark, entry.reduced == env.reducedMotion,
              entry.colors.allSatisfy({ (try? env.resolve($0.key)) == $0.value }) else { return nil }
        lastDark = env.dark
        lastReduced = env.reducedMotion
        return entry.template as? Template<State>
    }
    func put<State>(_ key: Key, _ style: Val, _ ctx: HostCtx, _ env: ScriptEnvironment,
                    colors: [String: Color], template: Template<State>) {
        guard let pinned = JsVal.pin(ctx, style) else { return }
        if nodes.count >= 1024 && nodes[key] == nil { nodes.removeAll(keepingCapacity: true) }
        lastDark = env.dark
        lastReduced = env.reducedMotion
        nodes[key] = Entry(pinned: pinned, dark: env.dark, reduced: env.reducedMotion,
                           colors: colors, template: template, size: MemoryLayout<Template<State>>.stride)
    }
    func clear() { nodes = [:] }
    func trim() {
        nodes = nodes.filter { $0.value.dark == lastDark && $0.value.reduced == lastReduced }
    }
    var retainedBytes: Int {
        var bytes = nodes.capacity * MemoryLayout<(Key, Entry)>.stride
        for entry in nodes.values {
            bytes += entry.size + entry.colors.capacity * MemoryLayout<(String, Color)>.stride
            for key in entry.colors.keys { bytes += key.utf8.count }
        }
        return bytes
    }
}

extension UIFrame {
    func apply(_ style: Val, to node: inout El<State>, props: inout ScriptProps, isText: Bool) throws {
        try ctx.objForEach(style) { name, raw in
            guard let atom = ScriptProp(rawValue: name) else { return try env.unknown(name) }
            try props.decode(atom, raw, on: &node, frame: self, isText: isText)
        }
    }

    func build(_ kind: String, style: Val?, overrides: Val?, content: String?,
               rich: ScriptRich? = nil, children: Val? = nil) throws -> Val {
        let isText = content != nil
        let key: ScriptTemplates.Key? = style.flatMap { value in
            guard ctx.objIsFrozen(value), let id = ctx.objId(value) else { return nil }
            return .init(id: id, kind: isText ? "text" : kind, state: ObjectIdentifier(State.self))
        }
        var node: El<State>
        var props: ScriptProps
        if let key, let t: ScriptTemplates.Template<State> = bindings.templates.get(key, env) {
            if overrides == nil && rich == nil {
                node = t.whole
                if let content { node = node.setContent(content) }
                if let children { node = try node.children(self.children(children)) }
                return try put(node)
            }
            node = t.under
            props = t.props
        } else {
            switch kind {
            case "row": node = row()
            case "col": node = col()
            case "spacer": node = spacer()
            case "text", "rich": node = text("").dir(.auto)
            default: node = el()
            }
            props = ScriptProps(env)
            if let style {
                let previous = env.recording
                if key != nil { env.recording = [:] }
                defer { env.recording = previous }
                try apply(style, to: &node, props: &props, isText: isText)
                if let key, props.cacheable, props.events.isEmpty {
                    let whole = props.finish(node, env, isText: isText)
                    bindings.templates.put(key, style, ctx, env, colors: env.recording ?? [:],
                                           template: .init(under: node, props: props, whole: whole))
                }
            }
        }
        if let content { node = node.setContent(content) }
        if let overrides { try apply(overrides, to: &node, props: &props, isText: isText) }
        if let children { node = try node.children(self.children(children)) }
        node = props.finish(node, env, isText: isText)
        if let rich { node = rich.apply(node, defaultColor: props.color ?? env.textColor) }
        return try put(node)
    }
}
