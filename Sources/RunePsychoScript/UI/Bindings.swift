// rune-psychoscript/src/ui/nodes.rs and ui/view.rs
import Rune

/// Rune elements carry the app state type. All JS factories dispatch to the
/// current typed render frame, so a handle can never be cast to another state.
protocol AnyScriptFrame: AnyObject {
    func make(_ name: String, _ args: DirectArgs) throws -> Val
    func hostNode(_ index: Int, _ args: DirectArgs) throws -> Val
}

final class UIBindings {
    private var active: (any AnyScriptFrame)?
    let nodes: [HostNode]
    var absent = AbsentCache()
    let templates = ScriptTemplates()
    var generation: UInt64 = 0
    var pool: (any SlotPool)?
    func invalidate() { absent = AbsentCache(); templates.clear() }
    func trim() { absent.trim(); templates.trim(); pool = nil }
    var retainedBytes: Int { absent.retainedBytes + templates.retainedBytes + (pool?.retainedBytes ?? 0) + nodes.capacity * MemoryLayout<HostNode>.stride }
    init(_ nodes: [HostNode]) { self.nodes = nodes }

    func withFrame<R>(_ frame: any AnyScriptFrame, _ body: () throws -> R) rethrows -> R {
        let previous = active
        active = frame
        defer { active = previous }
        return try body()
    }
    func install(_ ctx: HostCtx, _ ui: Val, _ lazy: Val) throws -> (view: Val, nodeState: Val) {
        ctx.setUserData(self)
        func factory(_ name: String) -> Val {
            ctx.newLocalFn(name) { [self] _, args in
                guard let active else { throw JsError.runtime("ui.\(name) can only be called while rendering") }
                return try active.make(name, args)
            }
        }
        for name in ["row", "col", "box", "spacer", "text", "rich", "virtualList", "each"] {
            ctx.objSetStr(ui, name, factory(name))
        }
        ctx.objSetStr(ui, "hex", ctx.newLocalFn("hex") { cx, args in
            guard let s = cx.asStr(args[0]), s.hasPrefix("#"), [7, 9].contains(s.utf8.count), Rune.hex(s) != nil
            else { throw JsError.runtime("ui.hex needs \"#RRGGBB\" or \"#RRGGBBAA\"") }
            return args[0]
        })
        let view = ctx.newObjectWith([
            ("Memo", factory("Memo")),
            ("Handler", ctx.newLocalFn("Handler") { _, args in args[0] }),
            ("dark", .bool(false)), ("reducedMotion", .bool(false))
        ])
        if nodes.isEmpty { return (view, .null) }
        let names = ctx.newArrayFrom(nodes.map { ctx.newStr($0.name) })
        let materialize = ctx.newLocalFn("__rune_ui_node") { [self] cx, args in
            if let index = args[0].asI64.flatMap({ Int(exactly: $0) }), nodes.indices.contains(index) {
                return cx.newLocalFn(nodes[index].name) { [self] _, args in
                    guard let active else { throw JsError.runtime("ui.\(nodes[index].name) can only be called while rendering") }
                    return try active.hostNode(index, args)
                }
            }
            if let name = cx.asStr(args[0]), let i = nodes.lastIndex(where: { $0.name == name }) {
                return .num(Double(i))
            }
            return .undefined
        }
        return (view, try ctx.callFnVal(lazy, args: [ui, names, materialize]))
    }
}
