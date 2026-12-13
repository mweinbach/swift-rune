// rune-psychoscript/src/ui/rows.rs
import Rune

/// The row factories outlive the originating render. Keep the callbacks
/// pinned and the script weak. Keys and row content share a bounded cache.
private final class ScriptRows {
    let count: Int
    let render: Handler
    let key: Handler?
    let id: String
    let dark: Bool
    let reduced: Bool
    let version: UInt64
    let versions: [UInt64]
    private var keys = [Int: String]()

    init(count: Int, render: Handler, key: Handler?, id: String,
         version: UInt64, versions: [UInt64], env: ScriptEnvironment) {
        self.count = count
        self.render = render
        self.key = key
        self.id = id
        self.version = version
        self.versions = versions
        dark = env.dark
        reduced = env.reducedMotion
    }

    func cachedKey<State>(_ i: Int, state: State, insideRead: Bool = false) -> String {
        if let result = keys[i] { return result }
        guard let key, let script = key.script, script.vmId == key.function.vmId,
              (0..<count).contains(i) else { return String(i) }
        let start = i / 64 * 64
        let end = min(count, start + 64)
        func batch() -> [String] { script.rowKeys(key.function, start..<end) }
        guard let batch = insideRead ? batch() : script.aroundRead(state, batch) else { return String(i) }
        var result: String?
        for (offset, k) in batch.enumerated() {
            let index = start + offset
            if index == i { result = k }
            if keys.count < 65_536 { keys[index] = k }
            else if result != nil { break }
        }
        return result ?? String(i)
    }

    func row<State>(_ state: State, _ i: Int) -> El<State> {
        guard let script = render.script, let machine = script.vm,
              machine.id == render.function.vmId else { return el() }
        return script.aroundRead(state) {
            let key = self.id + "/" + self.cachedKey(i, state: state, insideRead: true)
            let hash = self.versions.indices.contains(i) ? self.versions[i] : self.version
            return Rune.memoWithHash(key, hash) {
                do {
                    let built: El<State>? = try script.runRender(machine, surface: self.id, dark: self.dark,
                                                                reduced: self.reduced, tag: self.render.tag,
                                                                row: true) { ctx, _ in
                        try ctx.callFnVal(self.render.function.val(ctx), args: [.num(Double(i))])
                    }
                    return (built ?? el()).key(key)
                } catch {
                    return text(ScriptError.from(error).summary)
                        .font(TextStyle(size: 11, weight: 400).mono())
                        .color(Rune.hex("#e5484d") ?? .white).truncate().wFull().key(key)
                }
            }
        } ?? el()
    }
}

extension Script {
    fileprivate func rowKeys(_ fn: JsFn, _ range: Range<Int>) -> [String] {
        guard let vm, !vm.entered, vm.id == fn.vmId else { return range.map(String.init) }
        defer { noteSchedule(vm) }
        return timed(vm) {
            let ctx = vm.ctx, key = fn.val(vm.ctx)
            return range.map { i in
                let value = try? ctx.callFnVal(key, args: [.num(Double(i))])
                return value.flatMap(ctx.stringOrNumber) ?? String(i)
            }
        }
    }
}

extension UIFrame {
    func virtualList(_ args: DirectArgs) throws -> Val {
        let object = args[0]
        guard ctx.isObject(object) else { throw JsError.runtime("ui.virtualList needs a props object") }
        var list: El<State> = col().wFull()
        var props = ScriptProps(env)
        var count = 0, estimate: Float = 32, gap: Float = 0, own = true
        var listKey: String?, scrollTo: Double?, version: UInt64?, versions: Val?
        var render: Handler?, rowKey: Handler?, visible: Handler?
        try ctx.objForEach(object) { name, v in
            guard let atom = ScriptProp(rawValue: name) else {
                return try env.unknown(name, node: "virtualList")
            }
            switch atom {
            case .version: version = try VersionHasher.hash(ctx, v)
            case .rowVersions where ctx.isArray(v): versions = v
            case .scrollY where v.asBool != nil: own = v.asBool == true
            case .key where ctx.stringOrNumber(v) != nil: listKey = ctx.stringOrNumber(v)
            case .count where v.asF64 != nil:
                guard let n = v.asF64, (0...1_000_000).contains(n) else {
                    throw JsError.runtime("ui.virtualList count must be 0..1000000")
                }
                count = Int(n)
            case .estimatedRowHeight where v.asF64 != nil:
                guard let n = v.asF64, (1...100_000).contains(n) else {
                    throw JsError.runtime("ui.virtualList estimatedRowHeight must be 1..100000")
                }
                estimate = Float(n)
            case .gap where v.asF64 != nil:
                guard let n = v.asF64, (0...100_000).contains(n) else {
                    throw JsError.runtime("ui.virtualList gap must be 0..100000")
                }
                gap = Float(n)
            case .onPress: try env.unknown(name, node: "virtualList")
            case .renderRow where ctx.isFn(v): render = handler(v)
            case .rowKey where ctx.isFn(v): rowKey = handler(v)
            case .onVisibleRows where ctx.isFn(v): visible = handler(v)
            case .scrollToIndex:
                if v.isNullish { break }
                guard let n = v.asF64, n.isFinite else {
                    throw JsError.runtime("ui.virtualList scrollToIndex must be a number")
                }
                scrollTo = n.rounded(.towardZero)
            case .count, .estimatedRowHeight, .gap, .rowVersions, .renderRow, .rowKey, .onVisibleRows:
                if v.isNullish && [.rowVersions, .rowKey, .onVisibleRows].contains(atom) { break }
                let property = name.prefix(1).uppercased() + name.dropFirst()
                throw JsError.runtime("ui.virtualList \(property) can't be a \(ctx.valueName(v))")
            default:
                if atom.isEvent && atom != .onScroll { try env.unknown(name) }
                else { try props.decode(atom, v, on: &list, frame: self) }
            }
        }
        let versionHash = scriptMix(version ?? env.version, env.salt)
        let rowVersions = try readVersions(versions, count: count, hash: versionHash)
        guard let render else { throw JsError.runtime("ui.virtualList needs renderRow") }
        let key = listKey ?? "\(env.surface):list:\(listSeq)"
        listSeq &+= 1
        if let index = scrollTo, index >= 0, count > 0 {
            let i = Int(min(index, Double(count - 1)))
            if script.scroll.lastTarget[key] != i {
                var target = String(i)
                if let f = rowKey?.function, let result = try? ctx.callFnVal(f.val(ctx), args: [.num(Double(i))]) {
                    target = ctx.stringOrNumber(result) ?? target
                }
                script.queueScrollTo(key, target, i, inline: !own)
            }
        } else { script.scroll.lastTarget[key] = nil }

        let keys = rowKey == nil ? UInt64(count) : scriptMix(version ?? env.version, UInt64(count))
        let rows = ScriptRows(count: count, render: render, key: rowKey, id: tagged(env.prefix + key, env.tag),
                              version: versionHash, versions: rowVersions, env: env)
        if own { props.scrollX = false; props.scrollY = true }
        props.key = key
        list = props.finish(list, env)
        var stack: El<State> = own ? col().key("rows").wFull() : list
        stack = stack.gap(gap).growth().virtualRows(
            count: count, estimatedRowHeight: estimate, byteExactKeys: true,
            key: { state, i in rows.cachedKey(i, state: state) },
            build: { state, i in rows.row(state, i) }
        ).virtualRowsVersion(scriptMix(keys, script.salt))
        if let visible {
            stack = stack.onVisibleRows { state, range in
                guard let script = visible.script else { return false }
                var tx: Tx?
                script.aroundWriteOptional(&state, &tx) { tx in
                    visible.handle("visible-rows", nil, fields: [
                        "first": .integer(Int64(range.lowerBound)), "last": .integer(Int64(range.upperBound))
                    ], tx: &tx)
                }
                return true
            }
        }
        return try put(own ? list.child(stack) : stack)
    }

    private func readVersions(_ array: Val?, count: Int, hash: UInt64) throws -> [UInt64] {
        guard let array, let length = ctx.arrayLen(array) else { return [] }
        guard length <= 1_000_000 else {
            throw JsError.runtime("ui.virtualList rowVersions length must be 0..=1000000, got \(length)")
        }
        var result: [UInt64] = []
        var budget = VersionHasher.listLimit
        for i in 0..<min(count, length) {
            do {
                let item = try ctx.tryArrayGet(array, i)
                let version = try VersionHasher.hash(ctx, item, budget: &budget)
                result.append(scriptMix(version, hash))
            } catch { throw JsError.runtime("ui.virtualList rowVersions[\(i)]: \(error)") }
        }
        return result
    }
}
