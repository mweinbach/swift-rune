// rune-psychoscript/src/ui/nodes.rs and ui/host.rs
import Rune

extension UIFrame {
    func make(_ name: String, _ args: DirectArgs) throws -> Val {
        switch name {
        case "Memo": return try memo(args)
        case "each": return try each(args)
        case "virtualList": return try virtualList(args)
        case "text", "rich":
            let a = args[1], b = args[2]
            let style = ctx.isPlainObject(a) ? a : nil
            let over = (style != nil || a.isNullish) && ctx.isPlainObject(b) ? b : nil
            if name == "rich" {
                let rich = try ScriptRich(ctx, args[0], env)
                return try build(name, style: style ?? over, overrides: style != nil ? over : nil,
                                 content: rich.content, rich: rich)
            }
            let start: Int
            if over != nil || (style != nil && b.isNullish && args.len > 3) { start = 3 }
            else if style != nil || (a.isNullish && args.len > 2) { start = 2 }
            else { start = 1 }
            let content = try words(args, start: start)
            return try build(name, style: style ?? over, overrides: style != nil ? over : nil,
                             content: content)
        default:
            let a = args[0], b = args[1], c = args[2]
            let style = ctx.isPlainObject(a) ? a : nil
            let over = style != nil && ctx.isPlainObject(b) ? b : nil
            let children: Val?
            if style != nil && (over != nil || b.isNullish) && ctx.isArray(c) { children = c }
            else if (style != nil || a.isNullish) && ctx.isArray(b) { children = b }
            else if ctx.isArray(a) { children = a }
            else { children = nil }
            return try build(name, style: style, overrides: over, content: nil, children: children)
        }
    }

    /// Values in text templates are one-based. Keep malformed placeholders
    /// literal and never interpolate an object's user-defined toString.
    private func words(_ args: DirectArgs, start: Int) throws -> String {
        if let n = args[0].asF64 { return scriptNumber(n) }
        guard let text = ctx.asStr(args[0]) else {
            throw JsError.runtime("ui.text needs a string, got \(ctx.valueName(args[0]))")
        }
        guard args.len > start else { return text }
        var remainder = text[...]
        var result = ""
        while let open = remainder.firstIndex(of: "{") {
            result.append(contentsOf: remainder[..<open])
            let after = remainder[remainder.index(after: open)...]
            let digits = after.prefix { $0.isASCII && $0.isNumber }
            guard !digits.isEmpty, digits.endIndex < after.endIndex, after[digits.endIndex] == "}" else {
                result.append("{")
                remainder = after
                continue
            }
            guard let index = Int(digits), index > 0, index <= args.len - start else {
                throw JsError.runtime("ui.text: {\(digits)} has no value")
            }
            let v = args[start + index - 1]
            guard let s = ctx.stringOrNumber(v) else {
                throw JsError.runtime("ui.text: {\(digits)} must be a string or a number, got \(ctx.valueName(v))")
            }
            guard result.utf8.count + s.utf8.count <= script.options.memoryLimit else { throw JsError.memory }
            result.append(s)
            remainder = after[after.index(after: digits.endIndex)...]
        }
        result.append(contentsOf: remainder)
        return result
    }

    func hostNode(_ index: Int, _ args: DirectArgs) throws -> Val {
        guard bindings.nodes.indices.contains(index) else { throw JsError.runtime("unknown host node") }
        let node = bindings.nodes[index]
        let content = ctx.asStr(args[0])
        let start = content == nil ? 0 : 1
        var entries = [(String, Val)]()
        var props = [String: Prop]()
        var budget = ScriptData.Budget()
        var childNodes = [El<State>]()
        for i in 0..<3 {
            let value = args[start + i]
            if value.isNullish { continue }
            if value.asUIHandle != nil || ctx.isArray(value) {
                childNodes = try children(value)
                break
            }
            guard i < 2 && ctx.isPlainObject(value) else { break }
            ctx.objForEach(value) { name, raw in
                entries.append((name, raw))
                if let b = raw.asBool { props[name] = .bool(b) }
                else if let n = raw.asF64 { props[name] = .number(n) }
                else if let s = ctx.asStr(raw) { props[name] = .string(s) }
                else if let callback = handler(raw) { props[name] = .function(callback) }
                else if !raw.isNullish { props[name] = .data(ScriptData.read(ctx, raw, &budget)) }
            }
        }
        let input = NodeArgs(content, props, children: childNodes, dark: env.dark,
                             reducedMotion: env.reducedMotion, resolve: { [env] in try? env.resolve($0) },
                             lookup: env.lookup)
        let built: Any
        do { built = try node.build(input) }
        catch { throw JsError.runtime("ui.\(node.name): \(error)") }
        guard var element = built as? El<State> else {
            throw JsError.runtime("ui.\(node.name): host node state does not match its surface")
        }
        var properties = ScriptProps(env)
        for (name, raw) in entries where !input.used.contains(name) {
            if let atom = ScriptProp(rawValue: name), !atom.isEvent {
                try properties.decode(atom, raw, on: &element, frame: self)
            } else if let known = node.known, !known(name) {
                try env.unknown(name, node: node.name)
            }
        }
        return try put(properties.finish(element, env))
    }
}
