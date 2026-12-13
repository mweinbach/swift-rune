// rune-psychoscript/src/ui/mod.rs and ui/nodes.rs
import Rune

/// Bind a view's callbacks, theme and row factories to the environment that
/// produced it, even when another surface renders before delivery.
final class ScriptEnvironment {
    weak var script: Script?
    let dark: Bool
    let reducedMotion: Bool
    let tag: UInt64?
    let prefix: String
    let surface: String
    let salt: UInt64
    let version: UInt64
    let strict: Bool
    let text: TextStyle
    let weights: [Float]
    let palette: Palette
    let shadows: Shadows?
    private var colors = [String: Color]()
    var recording: [String: Color]?

    init(_ script: Script, surface: String, dark: Bool, reduced: Bool, tag: UInt64?) {
        self.script = script
        self.surface = surface
        self.dark = dark
        reducedMotion = reduced
        self.tag = tag
        prefix = script.memoPrefix
        version = script.version
        salt = scriptSalt(script.salt, dark, reduced, tag)
        strict = script.options.strictProps
        text = script.options.baseTextStyle
        weights = script.options.weights
        palette = script.palette
        shadows = script.shadows
    }

    private func note(_ name: String, _ color: Color) -> Color {
        if name.utf8.count <= 128 && colors.count < 512 { colors[name] = color }
        recording?[name] = color
        return color
    }
    func lookup(_ name: String) -> Color? {
        guard let c = colors[name] ?? palette(name, dark) else { return nil }
        return note(name, c)
    }
    func resolve(_ name: String) throws -> Color {
        if let c = colors[name] { recording?[name] = c; return c }
        if name.hasPrefix("#") {
            guard [7, 9].contains(name.utf8.count), let color = Rune.hex(name) else {
                throw JsError.runtime("\(name) is not a #rrggbb or #rrggbbaa colour")
            }
            return note(name, color)
        }
        if let c = lookup(name) { return c }
        script?.warnOnce("unknown colour \(name)")
        return note(name, .transparent)
    }
    var textColor: Color { lookup("text") ?? (dark ? .white : .black) }
    func unknown(_ key: String, node: String? = nil) throws {
        let name = key.map { $0 == "\0" ? "\\0" : String($0) }.joined()
        let message = (node.map { "ui.\($0): " } ?? "") + "unknown prop `\(name)`"
        if strict { throw JsError.runtime(message) }
        script?.warnOnce(message + " (ignored)")
    }
}

protocol SlotPool: AnyObject {
    var retainedBytes: Int { get }
}
final class ScriptSlots<State>: SlotPool {
    var slots: [El<State>?] = []
    var retainedBytes: Int { slots.capacity * MemoryLayout<El<State>?>.stride }
}

final class UIFrame<State>: AnyScriptFrame {
    let script: Script
    let ctx: HostCtx
    let bindings: UIBindings
    let env: ScriptEnvironment
    let generation: UInt64
    private let pool: ScriptSlots<State>
    var memoFailed = false
    var eachSeq: UInt32 = 0
    var listSeq: UInt32 = 0

    init(script: Script, vm: ScriptVM, bindings: UIBindings, environment: ScriptEnvironment) {
        self.script = script
        ctx = vm.ctx
        self.bindings = bindings
        env = environment
        bindings.generation = (bindings.generation &+ 1) & 0x7FF_FFFF
        generation = bindings.generation
        pool = bindings.pool as? ScriptSlots<State> ?? ScriptSlots<State>()
        bindings.pool = nil
    }
    deinit {
        if pool.slots.capacity <= 1024 {
            pool.slots.removeAll(keepingCapacity: true)
            bindings.pool = pool
        }
    }

    // A 27-bit generation and 20-bit, one-based slot fit the 47 payload bits
    // of the opaque handle. User-supplied JS numbers cannot become handles.
    func put(_ node: El<State>) throws -> Val {
        guard pool.slots.count < 0xF_FFFF else {
            throw JsError.runtime("more than a million nodes in one render")
        }
        pool.slots.append(node)
        return .uiHandle(generation << 20 | UInt64(pool.slots.count))
    }
    func take(_ handle: UInt64) throws -> El<State> {
        guard handle >> 20 == generation else {
            throw JsError.runtime("a node from an earlier render can't be reused; build it again or use view.Memo")
        }
        let i = Int(handle & 0xF_FFFF) - 1
        guard pool.slots.indices.contains(i) else { throw JsError.runtime("not a ui node") }
        guard let value = pool.slots[i] else { throw JsError.runtime("a node can only be placed once") }
        pool.slots[i] = nil
        return value
    }

    func root(_ result: Val, _ what: String = "a render function") throws -> El<State>? {
        if result.isNullish { return nil }
        if let id = result.asUIHandle { return try take(id) }
        guard ctx.isArray(result) else {
            throw JsError.runtime("\(what) must return a ui node, not a \(ctx.typeName(result))")
        }
        let elements = try children(result)
        switch elements.count {
        case 0: return el()
        case 1: return elements[0]
        default: return col().children(elements)
        }
    }

    func children(_ list: Val) throws -> [El<State>] {
        if let id = list.asUIHandle { return [try take(id)] }
        var output = [El<State>]()
        var seen = 0
        func append(_ arr: Val, depth: Int) throws {
            guard depth <= 32 else { throw JsError.runtime("children arrays nested too deeply") }
            let count = ctx.arrayLen(arr) ?? 0
            guard count <= 1_000_000 else { throw JsError.runtime("too many children (\(count); max 1000000)") }
            for index in 0..<count {
                seen += 1
                guard seen <= 1_000_000 else { throw JsError.runtime("too many children (max 1000000)") }
                let v = try ctx.tryArrayGet(arr, index)
                if v.isNullish || v.asBool == false { continue }
                if let id = v.asUIHandle { output.append(try take(id)) }
                else if ctx.isArray(v) { try append(v, depth: depth + 1) }
                else if let s = ctx.stringOrNumber(v) { output.append(text(s).color(env.textColor)) }
                else { throw JsError.runtime("child \(index) is a \(ctx.valueName(v)), not a ui node") }
            }
        }
        try append(list, depth: 0)
        return output
    }
    func handler(_ v: Val) -> Handler? {
        JsFn.pin(ctx, v).map { Handler(script, $0, tag: env.tag) }
    }
}
