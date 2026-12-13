import Foundation
import Rune
import RuneMotion

/// Maps a colour token name to a `Color` for light or dark appearance.
public typealias Palette = @Sendable (_ name: String, _ dark: Bool) -> Color?

/// Maps an elevation name (`raised`, `floating`, `overlay`) to its shadows.
public typealias Shadows = @Sendable (_ name: String, _ dark: Bool) -> [Shadow]?

/// Rune's default `Tok.theme` colours under kebab-case names.
public func defaultPalette() -> Palette {
    let light = Tok.theme(dark: false)
    let dark = Tok.theme(dark: true)
    return { name, isDark in
        let t = isDark ? dark : light
        switch name {
        case "bg": return t.bg
        case "card": return t.card
        case "card-border": return t.cardBorder
        case "text": return t.text
        case "text-secondary": return t.textSecondary
        case "separator": return t.separator
        case "hover": return t.hover
        case "press": return t.press
        case "control-off": return t.controlOff
        case "control-track": return t.controlTrack
        case "indicator": return t.indicator
        default: return nil
        }
    }
}

/// One prop a host node received.
public enum Prop: @unchecked Sendable {
    case bool(Bool)
    case number(Double)
    case string(String)
    case data(LuauData)
    case function(Handler)
}

/// A script function a host node can run on press/hover.
/// Modifier key state delivered to `NodeArgs.onPress` / `NodeArgs.onPressWith` callbacks.
public struct Press: @unchecked Sendable, Equatable {
    public var key: String?
    public var shift: Bool
    public var alt: Bool
    public var mod: Bool
    private let handler: Handler?

    public init(key: String? = nil, shift: Bool = false, alt: Bool = false, mod: Bool = false) {
        self.key = key
        self.shift = shift
        self.alt = alt
        self.mod = mod
        self.handler = nil
    }

    internal init(handler: Handler, key: String?) {
        self.key = key
        self.shift = false
        self.alt = false
        self.mod = false
        self.handler = handler
    }

    public static func == (lhs: Press, rhs: Press) -> Bool {
        lhs.key == rhs.key && lhs.shift == rhs.shift && lhs.alt == rhs.alt && lhs.mod == rhs.mod
    }

    /// Delivers a press event with modifiers and extra fields. Mouse menu triggers fire on button down.
    public func attach<State>(_ el: El<State>, fields: [(String, LuauData)] = [], menuTrigger: Bool = false) -> El<State> {
        guard let handler else { return el }
        let scriptRef = handler.script
        let fallbackKey = self.key
        let button = menuTrigger ? el.pressOnDown() : el.onPointerUp { _, press, _ in
            scriptRef?.stashPressMods(press.mods)
        }
        return button.onClick { st, tx in
            guard let script = scriptRef else { return }
            let stashed = script.consumePressMods()
            let mods = (menuTrigger || stashed == Mods()) ? tx.mods : stashed
            Self.invokePress(state: &st, tx: &tx, handler: handler, key: fallbackKey, fields: fields, mods: mods)
        }
    }

    /// Runs the function now, as a `press` of the node with `fields` added to its event: for
    /// input the host node takes itself, such as a key its element handles (`El.onKey`), where
    /// there is no press to attach to (`Press::run`).
    public func run<State>(_ state: inout State, tx: inout Tx, fields: [(String, LuauData)] = []) {
        guard let handler else { return }
        Self.invokePress(state: &state, tx: &tx, handler: handler, key: self.key, fields: fields, mods: tx.mods)
    }

    private static func invokePress<State>(
        state: inout State,
        tx: inout Tx,
        handler: Handler,
        key: String?,
        fields: [(String, LuauData)],
        mods: Mods
    ) {
        guard let script = handler.script else { return }
        let m = script.pressEventMods(mods)
        let ev = LuauTable()
        ev.rawSet("kind", value: .string("press"))
        if let key { ev.rawSet("key", value: .string(key)) }
        ev.rawSet("shift", value: .bool(m.shift))
        ev.rawSet("alt", value: .bool(m.alt))
        ev.rawSet("mod", value: .bool(m.mod))
        for (fk, fv) in fields {
            ev.rawSet(fk, value: fv.toLuau())
        }
        let vmID = handler.vmID
        let fn = handler.fn
        script.aroundWrite(state: &state, tx: &tx) { innerTx in
            script.enter(tx: &innerTx) {
                try script.callHandlerIfCurrent(vmID: vmID, fn: fn, arg: .table(ev))
            }
        }
    }
}

public struct Handler: @unchecked Sendable {
    internal let fn: LuauValue
    internal let vmID: UInt64
    internal weak var script: Script?

    internal init(fn: LuauValue, vmID: UInt64, script: Script?) {
        self.fn = fn
        self.vmID = vmID
        self.script = script
    }
}

/// A host-provided UI node constructor (`ui.<name>`).
public final class HostNode: @unchecked Sendable {
    public let name: String
    internal let build: @Sendable (NodeArgs) throws -> Any
    /// The props the node has (`HostNode.props`): a key that is neither one of them nor a
    /// standard prop is unknown (`LuauUIBridge.unknownProp`).
    internal let known: (@Sendable (String) -> Bool)?

    public init<State>(
        name: String,
        build: @escaping @Sendable (NodeArgs) throws -> El<State>
    ) {
        self.name = name
        self.build = { args in try build(args) }
        self.known = nil
    }

    private init(
        name: String,
        build: @escaping @Sendable (NodeArgs) throws -> Any,
        known: (@Sendable (String) -> Bool)?
    ) {
        self.name = name
        self.build = build
        self.known = known
    }

    /// The props the node has, as its contract lists them (`HostNode::props`). With it, a script's
    /// prop that is neither one of these nor a standard prop is an error in debug builds and a
    /// warning (once per script) in release, instead of being dropped without a word.
    public func props(_ known: @escaping @Sendable (String) -> Bool) -> HostNode {
        HostNode(name: name, build: build, known: known)
    }
}

/// Arguments passed to a `HostNode` builder.
public final class NodeArgs: @unchecked Sendable {
    public let content: String?
    private let props: [(String, Prop)]
    internal let rawProps: [(String, LuauValue)]
    private let rawChildren: [Any]
    internal let env: UIRenderEnv
    private var usedKeys: Set<String> = []

    internal init(
        content: String?,
        props: [(String, Prop)],
        rawProps: [(String, LuauValue)] = [],
        children: [Any],
        env: UIRenderEnv
    ) {
        self.content = content
        self.props = props
        self.rawProps = rawProps
        self.rawChildren = children
        self.env = env
    }

    public func children<State>(_ type: State.Type = State.self) -> [El<State>] {
        rawChildren.compactMap { $0 as? El<State> }
    }

    public func get(_ name: String) -> Prop? {
        guard let pair = props.last(where: { $0.0 == name }) else { return nil }
        usedKeys.insert(name)
        return pair.1
    }

    public func number(_ name: String) -> Double? {
        if case .number(let n) = get(name) { return n }
        return nil
    }

    public func string(_ name: String) -> String? {
        if case .string(let s) = get(name) { return s }
        return nil
    }

    public func flag(_ name: String) -> Bool {
        if case .bool(let b) = get(name) { return b }
        return false
    }

    public func data(_ name: String) -> LuauData? {
        guard let p = get(name) else { return nil }
        switch p {
        case .data(let d): return d
        case .string(let s): return .string(s)
        case .number(let n): return .number(n)
        case .bool(let b): return .bool(b)
        case .function: return nil
        }
    }

    public func color(_ name: String) -> Color? {
        guard let s = string(name) else { return nil }
        return try? env.resolveColor(s)
    }

    public func palette(_ name: String) -> Color? {
        env.palette(name, env.dark)
    }

    public var dark: Bool { env.dark }

    /// Whether the render is under reduced motion (`Cx.isReducedMotion()` or `Script.setReducedMotion(true)`).
    public var reducedMotion: Bool { env.reducedMotion }

    public func handler(_ name: String) -> Handler? {
        if case .function(let h) = get(name) { return h }
        return nil
    }

    private func rawKey() -> String? {
        guard let pair = props.last(where: { $0.0 == "key" }) else { return nil }
        if case .string(let s) = pair.1 { return s }
        return nil
    }

    /// Builds an `El` click callback invoking a Luau `Handler` with press event details.
    public func onPress<State>(_ type: State.Type = State.self, handler: Handler) -> (@Sendable (inout State, inout Tx) -> Void) {
        onPressWith(type, handler: handler, key: rawKey())
    }

    /// Attaches the named callback and honors the host node’s `menuTrigger` prop.
    public func onPress<State>(_ el: El<State>, _ name: String) -> El<State> {
        guard let h = handler(name) else { return el }
        return Press(handler: h, key: rawKey()).attach(el, menuTrigger: flag("menuTrigger"))
    }

    /// Builds an `El` click callback invoking a Luau `Handler` with an explicit key and modifier state.
    public func onPressWith<State>(
        _ type: State.Type = State.self,
        handler: Handler,
        key: String? = nil,
        press: Press? = nil,
        fields: [(String, LuauData)] = []
    ) -> (@Sendable (inout State, inout Tx) -> Void) {
        let vmID = handler.vmID
        let fn = handler.fn
        let script = handler.script
        return { state, tx in
            guard let script else { return }
            let mods = script.consumePressMods()
            let m = script.pressEventMods(mods)
            let p = press ?? Press(key: key, shift: m.shift, alt: m.alt, mod: m.mod)
            let ev = LuauTable()
            ev.rawSet("kind", value: .string("press"))
            if let k = p.key ?? key { ev.rawSet("key", value: .string(k)) }
            ev.rawSet("shift", value: .bool(p.shift))
            ev.rawSet("alt", value: .bool(p.alt))
            ev.rawSet("mod", value: .bool(p.mod))
            for (fk, fv) in fields {
                ev.rawSet(fk, value: fv.toLuau())
            }
            script.aroundWrite(state: &state, tx: &tx) { tx in
                script.enter(tx: &tx) {
                    try script.callHandlerIfCurrent(vmID: vmID, fn: fn, arg: .table(ev))
                }
            }
        }
    }

    /// Captures a named press handler prop for later attachment via `Press.attach(_:fields:)`, without marking `"key"` as read.
    public func pressLater(_ name: String) -> Press? {
        let k = rawKey()
        return handler(name).map { Press(handler: $0, key: k) }
    }

    /// Invokes a Luau `Handler` asynchronously without an active `Tx`.
    public func pressLater(handler: Handler, press: Press = Press()) {
        guard let script = handler.script else { return }
        let ev = LuauTable()
        ev.rawSet("kind", value: .string("press"))
        if let k = press.key { ev.rawSet("key", value: .string(k)) }
        ev.rawSet("shift", value: .bool(press.shift))
        ev.rawSet("alt", value: .bool(press.alt))
        ev.rawSet("mod", value: .bool(press.mod))
        var dummyState: Any = ()
        script.aroundWriteOptional(state: &dummyState, tx: nil) { _ in
            script.enter {
                try script.callHandlerIfCurrent(vmID: handler.vmID, fn: handler.fn, arg: .table(ev))
            }
        }
    }

    /// Builds an `El` hover callback invoking a Luau `Handler`.
    public func onHover<State>(_ type: State.Type = State.self, handler: Handler) -> (@Sendable (inout State, Bool, inout Tx) -> Void) {
        let vmID = handler.vmID
        let fn = handler.fn
        let script = handler.script
        let capturedKey = rawKey()
        return { state, entered, tx in
            guard let script else { return }
            let ev = LuauTable()
            ev.rawSet("kind", value: .string("hover"))
            if let capturedKey { ev.rawSet("key", value: .string(capturedKey)) }
            ev.rawSet("entered", value: .bool(entered))
            script.aroundWrite(state: &state, tx: &tx) { tx in
                script.enter(tx: &tx) {
                    try script.callHandlerIfCurrent(vmID: vmID, fn: fn, arg: .table(ev))
                }
            }
        }
    }

    /// Attaches a named hover handler prop to `el` if present, without marking `"key"` as read.
    public func onHover<State>(_ el: El<State>, _ name: String) -> El<State> {
        guard let h = handler(name) else { return el }
        return el.onHover(onHover(State.self, handler: h))
    }

    internal func wasRead(_ name: String) -> Bool {
        usedKeys.contains(name)
    }
}

/// Active render environment for a `Script` render pass.
internal final class UIRenderEnv: @unchecked Sendable {
    private static let nextEpochLock = NSLock()
    nonisolated(unsafe) private static var nextEpoch: UInt64 = 1

    private static func allocEpoch() -> UInt64 {
        nextEpochLock.lock()
        defer { nextEpochLock.unlock() }
        let e = nextEpoch
        nextEpoch += 1
        return e
    }

    weak var script: Script?
    let vmID: UInt64
    let salt: UInt64
    let version: UInt64
    let dark: Bool
    let reducedMotion: Bool
    let viewport: Vec2
    let scrollLookup: ((String) -> Vec2)?
    let palette: Palette
    let shadows: Shadows?
    let baseTextStyle: TextStyle
    let weights: [Float]
    let prefix: String
    let renderEpoch: UInt64
    var memoFailed: Bool = false
    var trackedScrollKeys: [String] = []
    fileprivate struct PaletteValue: Equatable {
        let color: Color?
    }
    private var colorCache: [String: PaletteValue] = [:]
    private var recordedPalette: [String: PaletteValue]?

    init(
        script: Script?,
        vmID: UInt64,
        salt: UInt64,
        version: UInt64,
        dark: Bool,
        reducedMotion: Bool = false,
        viewport: Vec2 = .zero,
        scrollLookup: ((String) -> Vec2)? = nil,
        palette: @escaping Palette,
        shadows: Shadows?,
        baseTextStyle: TextStyle,
        weights: [Float],
        prefix: String
    ) {
        self.script = script
        self.vmID = vmID
        self.salt = salt
        self.version = version
        self.dark = dark
        self.reducedMotion = reducedMotion
        self.viewport = viewport
        self.scrollLookup = scrollLookup
        self.palette = palette
        self.shadows = shadows
        self.baseTextStyle = baseTextStyle
        self.weights = weights
        self.prefix = prefix
        self.renderEpoch = Self.allocEpoch()
    }

    /// Each deferred row is a new Luau UI frame with its own handles and palette reads,
    /// preserving the appearance and reduced-motion mode active when the list was built.
    func forRow(dark overrideDark: Bool? = nil, reducedMotion overrideReducedMotion: Bool? = nil) -> UIRenderEnv {
        UIRenderEnv(
            script: script,
            vmID: vmID,
            salt: salt,
            version: version,
            dark: overrideDark ?? dark,
            reducedMotion: overrideReducedMotion ?? reducedMotion,
            viewport: viewport,
            palette: palette,
            shadows: shadows,
            baseTextStyle: baseTextStyle,
            weights: weights,
            prefix: prefix
        )
    }

    func warnOnce(_ message: String) {
        script?.warnOnce(message)
    }

    func resolveColor(_ token: String) throws -> Color {
        if token.hasPrefix("#") {
            if let c = Color.hex(token) {
                return c
            }
            throw LuauRuntimeError(value: .string("\(token) is not a #rrggbb or #rrggbbaa colour"))
        }
        if let c = paletteColor(token) {
            return c
        }
        warnOnce("unknown colour \(token)")
        return .transparent
    }

    func paletteColor(_ name: String) -> Color? {
        let value: PaletteValue
        if let cached = colorCache[name] {
            value = cached
        } else {
            value = PaletteValue(color: palette(name, dark))
            colorCache[name] = value
        }
        recordedPalette?[name] = value
        return value.color
    }

    fileprivate func recordPalette<R>(_ body: () throws -> R) rethrows -> (R, [String: PaletteValue]) {
        let previous = recordedPalette
        recordedPalette = [:]
        defer { recordedPalette = previous }
        return (try body(), recordedPalette ?? [:])
    }

    var defaultTextColor: Color {
        paletteColor("text") ?? (dark ? .white : .black)
    }
}

/// Box stored inside a `LuauUserdata` representing a built `El<State>`.
internal final class LuauElBox<State>: @unchecked Sendable {
    let element: El<State>
    let renderEpoch: UInt64
    var used: Bool = false

    init(_ element: El<State>, renderEpoch: UInt64) {
        self.element = element
        self.renderEpoch = renderEpoch
    }
}

internal enum BuiltinNodeKind: Hashable {
    case row, col, box, spacer, text

    func element<State>(content: String) -> El<State> {
        switch self {
        case .row: Rune.row()
        case .col: Rune.col()
        case .box: Rune.el()
        case .spacer: Rune.spacer()
        case .text: Rune.text(content).dir(.auto)
        }
    }
}

internal protocol AnyUIRenderSession: AnyObject {
    var env: UIRenderEnv { get }
    func buildContainer(_ kind: BuiltinNodeKind, args: [LuauValue]) throws -> LuauValue
    func buildText(_ args: [LuauValue]) throws -> LuauValue
    func buildRich(_ args: [LuauValue]) throws -> LuauValue
    func buildEach(vm: LuauVM, args: [LuauValue]) throws -> LuauValue
    func buildVirtualList(vm: LuauVM, args: [LuauValue]) throws -> LuauValue
    func buildHostNode(_ node: HostNode, args: [LuauValue]) throws -> LuauValue
    func viewMemo(vm: LuauVM, args: [LuauValue]) throws -> LuauValue
}

internal final class LuauUIBridgeContext: @unchecked Sendable {
    var activeSession: (any AnyUIRenderSession)?
    let uiTable: LuauTable
    let viewTable: LuauTable
    fileprivate let templates = LuauUIBridge.Templates()

    init(uiTable: LuauTable, viewTable: LuauTable) {
        self.uiTable = uiTable
        self.viewTable = viewTable
    }
}

/// Per-spec `rowKey` cache (capped at `65_536`, matching `ui/rows.rs::KEY_CACHE_CAP`) so `rowKey(i)`
/// is invoked once per row per list build instead of once during key collection and again on render.
private final class LuauRowKeyCache: @unchecked Sendable {
    static let cap = 65_536
    private var map: [Int: String] = [:]

    func resolve(_ index: Int, compute: () -> String?) -> String {
        if let cached = map[index] {
            return cached
        }
        if let key = compute() {
            if map.count < Self.cap {
                map[index] = key
            }
            return key
        }
        return String(index)
    }
}

internal final class UIRenderSession<State>: AnyUIRenderSession {
    let env: UIRenderEnv
    private let templates: LuauUIBridge.Templates

    fileprivate init(env: UIRenderEnv, templates: LuauUIBridge.Templates) {
        self.env = env
        self.templates = templates
    }

    func buildContainer(_ kind: BuiltinNodeKind, args: [LuauValue]) throws -> LuauValue {
        let (layers, childrenVal) = LuauUIBridge.parseContainerArgs(args)
        var el: El<State> = try LuauUIBridge.buildBuiltin(kind, layers: layers, env: env, templates: templates)
        if let childrenVal {
            let kids = try LuauUIBridge.extractChildren(childrenVal, State.self, env: env)
            el = el.children(kids)
        }
        return .userdata(LuauUserdata(payload: LuauElBox(el, renderEpoch: env.renderEpoch), typeTag: "El"))
    }

    func buildText(_ args: [LuauValue]) throws -> LuauValue {
        guard let first = args.first else {
            throw LuauRuntimeError(value: .string("ui.text needs a string"))
        }
        let (layers, valueStartIdx) = LuauUIBridge.parseTextArgs(args)
        let template: String
        switch first {
        case .string(let s): template = s
        case .number(let n): template = LuauValue.formatNumber(n)
        default: throw LuauRuntimeError(value: .string("ui.text needs a string, got \(first.typeName)"))
        }
        let content = try LuauUIBridge.interpolateText(template, values: Array(args.dropFirst(valueStartIdx)))
        let el: El<State> = try LuauUIBridge.buildBuiltin(.text, content: content, layers: layers, env: env, templates: templates)
        return .userdata(LuauUserdata(payload: LuauElBox(el, renderEpoch: env.renderEpoch), typeTag: "El"))
    }

    /// `ui.rich(items, props?)` or `ui.rich(items, style, props?)` (`ui/rich.rs::ui_rich`).
    func buildRich(_ args: [LuauValue]) throws -> LuauValue {
        let first = args.first ?? .nil
        guard case .table(let items) = first else {
            throw LuauRuntimeError(value: .string("ui.rich needs a list of segments, got \(LuauUIBridge.readPropValue(first).typeName)"))
        }
        let a1 = args.count > 1 ? args[1] : .nil
        let a2 = args.count > 2 ? args[2] : .nil
        let layers: [LuauTable]
        switch (a1, a2) {
        case let (.table(style), .table(props)): layers = [style, props]
        case let (.table(style), _): layers = [style]
        case let (.nil, .table(props)): layers = [props]
        default: layers = []
        }
        // Decode the segments before any template colour recording begins.
        let rich = try LuauRich.readSegments(items, env: env)
        let el: El<State> = try LuauUIBridge.buildBuiltin(.text, content: rich.content, layers: layers, env: env, templates: templates, rich: rich)
        return .userdata(LuauUserdata(payload: LuauElBox(el, renderEpoch: env.renderEpoch), typeTag: "El"))
    }

    func buildEach(vm: LuauVM, args: [LuauValue]) throws -> LuauValue {
        guard args.count >= 4, case .table(let items) = args[0] else {
            throw LuauRuntimeError(value: .string("ui.each needs items, key, version, build"))
        }
        let keyBy = args[1]
        switch LuauUIBridge.readPropValue(keyBy) {
        case .str, .funcValue:
            break
        case let other:
            throw LuauRuntimeError(value: .string("ui.each: key must be a string or function, got \(other.typeName)"))
        }
        let versionBy = args[2]
        switch LuauUIBridge.readPropValue(versionBy) {
        case .str, .funcValue:
            break
        case let other:
            throw LuauRuntimeError(value: .string("ui.each: version must be a string or function, got \(other.typeName)"))
        }
        let buildFn = args[3]
        switch LuauUIBridge.readPropValue(buildFn) {
        case .funcValue:
            break
        case let other:
            throw LuauRuntimeError(value: .string("ui.each: build must be a function, got \(other.typeName)"))
        }
        let len = items.rawLength
        let out = LuauTable(arrayCapacity: len)
        let envSalt = LuauUIBridge.mixSalt(env.salt, dark: env.dark, reducedMotion: env.reducedMotion)

        for i in 1...max(1, len) {
            if i > len { break }
            let item = items.rawGet(i)
            let keyVal: LuauValue
            if case .str = LuauUIBridge.readPropValue(keyBy) {
                guard case .table(let it) = item else {
                    throw LuauRuntimeError(value: .string("ui.each: item \(i) is a \(item.typeName), not a table with fields"))
                }
                keyVal = it.rawGet(keyBy)
            } else {
                keyVal = try vm.call(value: keyBy, args: [item, .number(Double(i))]).first ?? .nil
            }
            let itemKey: String
            switch LuauUIBridge.readPropValue(keyVal) {
            case .str(let s):
                itemKey = s
            case .num(let n):
                itemKey = LuauValue.formatNumber(n)
            case let other:
                throw LuauRuntimeError(value: .string("ui.each: item \(i)'s key must be a string or a number, got \(other.typeName)"))
            }

            let verVal: LuauValue
            if case .str = LuauUIBridge.readPropValue(versionBy) {
                guard case .table(let it) = item else {
                    throw LuauRuntimeError(value: .string("ui.each: item \(i) is a \(item.typeName), not a table with fields"))
                }
                verVal = it.rawGet(versionBy)
            } else {
                verVal = try vm.call(value: versionBy, args: [item, .number(Double(i))]).first ?? .nil
            }
            let verHash: UInt64
            do {
                verHash = try LuauUIBridge.mixHash(LuauUIBridge.versionHash(verVal), envSalt)
            } catch let error as LuauRuntimeError {
                throw LuauRuntimeError(value: .string("ui.each: item \(i): \(error.value.displayString)"))
            }
            var capturedError: Error?
            let built = Rune.memo("\(env.prefix)\(itemKey)", deps: verHash) { () -> El<State> in
                do {
                    let res = try vm.call(value: buildFn, args: [item, .number(Double(i))]).first ?? .nil
                    let node = try LuauUIBridge.unwrapEl(res, State.self, expectedEpoch: env.renderEpoch)
                    return node.keyId == nil ? node.key(itemKey) : node
                } catch {
                    capturedError = error
                    env.memoFailed = true
                    return Rune.el() as El<State>
                }
            }
            if let capturedError {
                throw capturedError
            }
            out.array.append(.userdata(LuauUserdata(payload: LuauElBox(built, renderEpoch: env.renderEpoch), typeTag: "El")))
        }
        return .table(out)
    }

    func buildVirtualList(vm: LuauVM, args: [LuauValue]) throws -> LuauValue {
        guard case .table(let props) = args.first else {
            throw LuauRuntimeError(value: .string("ui.virtualList needs a props table"))
        }
        let countVal = props.rawGet("count")
        let count: Int
        switch countVal {
        case .nil:
            count = 0
        case .number(let value):
            guard value.isFinite && value >= 0.0 && value <= 1_000_000.0 else {
                throw LuauRuntimeError(value: .string("ui.virtualList count must be 0..1000000"))
            }
            count = Int(value)
        default:
            throw LuauRuntimeError(value: .string("ui.virtualList count must be a representable number"))
        }
        let estimateVal = props.rawGet("estimatedRowHeight")
        let estimate: Float
        switch estimateVal {
        case .nil:
            estimate = 32.0
        case .number(let n):
            guard n.isFinite && n >= 1.0 && n <= 100_000.0 else {
                throw LuauRuntimeError(value: .string("ui.virtualList estimatedRowHeight must be 1..100000"))
            }
            estimate = Float(n)
        default:
            throw LuauRuntimeError(value: .string("ui.virtualList estimatedRowHeight must be a number, got \(estimateVal.typeName)"))
        }
        let renderRow = props.rawGet("renderRow")
        switch renderRow {
        case .nil:
            throw LuauRuntimeError(value: .string("ui.virtualList needs renderRow"))
        case .closure, .nativeFunction:
            break
        default:
            throw LuauRuntimeError(value: .string("ui.virtualList renderRow must be a function, got \(renderRow.typeName)"))
        }
        let rowKeyFn = props.rawGet("rowKey")
        switch rowKeyFn {
        case .nil, .closure, .nativeFunction:
            break
        default:
            throw LuauRuntimeError(value: .string("ui.virtualList rowKey must be a function, got \(rowKeyFn.typeName)"))
        }
        let rowErrorFn = props.rawGet("rowError")
        switch rowErrorFn {
        case .nil, .closure, .nativeFunction:
            break
        default:
            throw LuauRuntimeError(value: .string("ui.virtualList rowError must be a function, got \(rowErrorFn.typeName)"))
        }
        let onVisibleRowsFn = props.rawGet("onVisibleRows")
        switch onVisibleRowsFn {
        case .nil, .closure, .nativeFunction:
            break
        default:
            throw LuauRuntimeError(value: .string("ui.virtualList onVisibleRows can't be a \(onVisibleRowsFn.typeName)"))
        }
        let onScrollFn = props.rawGet("onScroll")
        switch onScrollFn {
        case .nil, .closure, .nativeFunction:
            break
        default:
            throw LuauRuntimeError(value: .string("onScroll must be a function, got \(onScrollFn.typeName)"))
        }
        if !props.rawGet("onPress").isNil {
            try LuauUIBridge.unknownProp(env: env, node: "virtualList", name: "onPress")
        }
        let gapVal = props.rawGet("gap")
        let gap: Float
        switch gapVal {
        case .nil:
            gap = 0.0
        case .number(let n):
            guard n.isFinite && n >= 0.0 && n <= 100_000.0 else {
                throw LuauRuntimeError(value: .string("ui.virtualList gap must be 0..100000"))
            }
            gap = Float(n)
        default:
            throw LuauRuntimeError(value: .string("ui.virtualList gap must be a number, got \(gapVal.typeName)"))
        }
        let keyVal = props.rawGet("key")
        let keyStr: String
        switch LuauUIBridge.readPropValue(keyVal) {
        case .nil:
            keyStr = "list"
        case .str(let s):
            keyStr = s
        case .num(let n):
            keyStr = LuauValue.formatNumber(n)
        case let other:
            throw LuauRuntimeError(value: .string("key must be a string, got \(other.typeName)"))
        }
        let containerKey = "\(env.prefix)\(keyStr)"

        let listVersionVal = props.rawGet("version")
        let keysVersion = listVersionVal.isNil ? env.version : try LuauUIBridge.versionHash(listVersionVal)
        let envSalt = LuauUIBridge.mixSalt(env.salt, dark: env.dark, reducedMotion: env.reducedMotion)
        let listVersion = LuauUIBridge.mixHash(keysVersion, envSalt)
        let rowVersionsVal = props.rawGet("rowVersions")
        let rowVersionsTbl: LuauTable?
        switch rowVersionsVal {
        case .nil:
            rowVersionsTbl = nil
        case .table(let t):
            rowVersionsTbl = t
        default:
            throw LuauRuntimeError(value: .string("ui.virtualList rowVersions must be a table, got \(rowVersionsVal.typeName)"))
        }
        let versions: [UInt64]
        if let rowVersionsTbl {
            versions = try (0..<rowVersionsTbl.rawLength).map { i in
                do {
                    return try LuauUIBridge.mixHash(LuauUIBridge.versionHash(rowVersionsTbl.rawGet(i + 1)), listVersion)
                } catch let error as LuauRuntimeError {
                    throw LuauRuntimeError(value: .string("ui.virtualList rowVersions \(i + 1): \(error.value.displayString)"))
                }
            }
        } else {
            versions = []
        }
        let scrollYVal = props.rawGet("scrollY")
        let ownScroll: Bool
        switch scrollYVal {
        case .nil:
            ownScroll = true
        case .bool(let b):
            ownScroll = b
        default:
            throw LuauRuntimeError(value: .string("ui.virtualList scrollY must be a boolean, got \(scrollYVal.typeName)"))
        }

        let ownProps: Set<String> = [
            "count", "estimatedRowHeight", "renderRow", "rowKey", "rowError", "version",
            "rowVersions", "onVisibleRows", "onScroll", "onPress", "scrollY", "gap", "key",
        ]
        let rowDark = env.dark
        let rowReducedMotion = env.reducedMotion
        if MemoScope.activeCacheObject != nil {
            let base: El<State> = try LuauUIBridge.applyProps(
                [props],
                to: Rune.col().wFull(),
                isText: false,
                env: env,
                skipKeys: ownProps,
                allowHandlers: false,
                unknownPropNodeName: "virtualList",
                forcedScrollY: ownScroll,
                forcedOnScroll: onScrollFn.isNil ? nil : onScrollFn,
                forcedKey: keyStr
            )
            let keyCache = LuauRowKeyCache()
            func keyFor(_ state: State, _ i: Int) -> String {
                guard !rowKeyFn.isNil else { return String(i) }
                return keyCache.resolve(i) {
                    guard let script = env.script, script.vmId == env.vmID else { return nil }
                    return try? script.aroundReadOptional(state: state) {
                        try script.resolveRowKey(rowKeyFn, index: i)
                    }
                }
            }
            var stack: El<State> = ownScroll ? Rune.col().wFull().key("rows") : base
            stack = stack.gap(gap).growth().virtualRows(count: count, estimatedRowHeight: estimate, key: keyFor) {
                [weak vm] state, i in
                guard let vm, let script = self.env.script, script.vmId == self.env.vmID else { return Rune.el() }
                return (try? script.aroundReadOptional(state: state) {
                    let rowKey = rowKeyFn.isNil ? String(i) : keyCache.resolve(i) {
                        try? script.resolveRowKey(rowKeyFn, index: i)
                    }
                    let rowID = "\(containerKey)/\(rowKey)"
                    let rowVersion = i < versions.count ? versions[i] : listVersion
                    return Rune.memo(rowID, deps: rowVersion) {
                        let rowEnv = self.env.forRow(dark: rowDark, reducedMotion: rowReducedMotion)
                        let built: El<State> = LuauUIBridge.withSession(vm: vm, stateType: State.self, env: rowEnv) { _ in
                            script.runTimed {
                                self.renderRow(vm: vm, index: i, callback: renderRow, fallback: rowErrorFn, expectedEpoch: rowEnv.renderEpoch).key(rowID)
                            }
                        }
                        if rowEnv.memoFailed {
                            script.bumpSalt()
                        }
                        return built
                    }
                }) ?? Rune.el()
            }.virtualRowsVersion(rowKeyFn.isNil ? envSalt : listVersion)
            if !onVisibleRowsFn.isNil {
                stack = stack.onVisibleRows { state, range in
                    guard let script = self.env.script, script.vmId == self.env.vmID else { return false }
                    let event = Self.visibleEvent(first: range.lowerBound + 1, last: range.upperBound)
                    var scopedState: Any = state
                    script.aroundWriteOptional(state: &scopedState, tx: nil) { tx in
                        if let tx {
                            script.enter(tx: &tx.pointee) {
                                try script.callHandlerIfCurrent(vmID: self.env.vmID, fn: onVisibleRowsFn, arg: event)
                            }
                        } else {
                            script.enter {
                                try script.callHandlerIfCurrent(vmID: self.env.vmID, fn: onVisibleRowsFn, arg: event)
                            }
                        }
                    }
                    if let updated = scopedState as? State { state = updated }
                    return true
                }
            }
            let element = ownScroll ? base.child(stack) : stack
            return .userdata(LuauUserdata(payload: LuauElBox(element, renderEpoch: env.renderEpoch), typeTag: "El"))
        }

        // Detached renders expose the requested viewport immediately to Swift callers.
        env.trackedScrollKeys.append(containerKey)
        let liveScrollY = env.scrollLookup?(containerKey).y ?? 0
        let explicitH = props.rawGet("h").coercedNumber.map { Float($0) }
        let viewportHeight = max(1, explicitH ?? (env.viewport.y > 0 ? env.viewport.y : 600))

        let window = detachedListWindow(count: count, estimate: estimate, gap: gap, scrollY: liveScrollY, viewportHeight: viewportHeight)

        var container = El<State>(direction: .column)
            .gap(gap)
            .wFull()

        if window.beforeHeight > 0 {
            container = container.child(
                El<State>(direction: .row)
                    .key("\(containerKey)-before-spacer")
                    .wFull()
                    .h(window.beforeHeight)
                    .shrink(0)
            )
        }

        for idx in window.mountedRange {
            container = container.child(
                try buildVirtualRow(
                    vm: vm,
                    idx: idx,
                    containerKey: containerKey,
                    keysVersion: keysVersion,
                    rowKeyFn: rowKeyFn,
                    rowVersion: idx < versions.count ? versions[idx] : listVersion,
                    renderRow: renderRow,
                    rowErrorFn: rowErrorFn
                )
            )
        }

        if window.afterHeight > 0 {
            container = container.child(
                El<State>(direction: .row)
                    .key("\(containerKey)-after-spacer")
                    .wFull()
                    .h(window.afterHeight)
                    .shrink(0)
            )
        }

        let skipKeys: Set<String> = [
            "count", "estimatedRowHeight", "renderRow", "rowKey", "rowError",
            "version", "rowVersions", "onVisibleRows", "onScroll", "onPress", "scrollY", "gap", "key",
        ]
        container = try LuauUIBridge.applyProps(
            [props],
            to: container,
            isText: false,
            env: env,
            skipKeys: skipKeys,
            allowHandlers: false,
            unknownPropNodeName: "virtualList",
            forcedScrollY: ownScroll,
            forcedOnScroll: onScrollFn.isNil ? nil : onScrollFn,
            forcedKey: containerKey
        )

        if !onVisibleRowsFn.isNil {
            let visFirst = window.visibleRange.isEmpty ? 0 : window.visibleRange.lowerBound + 1
            let visLast = window.visibleRange.isEmpty ? 0 : window.visibleRange.upperBound
            if let script = env.script, script.recordVisibleRowsChange(for: containerKey, first: visFirst, last: visLast) {
                let event = Self.visibleEvent(first: visFirst, last: visLast)
                let vmID = env.vmID
                var dummyState: Any = ()
                script.aroundWriteOptional(state: &dummyState, tx: nil) { txPtr in
                    var tx = txPtr?.pointee ?? Tx()
                    script.enter(tx: &tx) {
                        try script.callHandlerIfCurrent(vmID: vmID, fn: onVisibleRowsFn, arg: event)
                    }
                    txPtr?.pointee = tx
                }
            }
        }

        return .userdata(LuauUserdata(payload: LuauElBox(container, renderEpoch: env.renderEpoch), typeTag: "El"))
    }

    private static func visibleEvent(first: Int, last: Int) -> LuauValue {
        let event = LuauTable()
        event.rawSet("kind", value: .string("visible-rows"))
        event.rawSet("first", value: .number(Double(first)))
        event.rawSet("last", value: .number(Double(last)))
        return .table(event)
    }

    private func renderRow(vm: LuauVM, index: Int, callback: LuauValue, fallback: LuauValue, expectedEpoch: UInt64? = nil) -> El<State> {
        let epoch = expectedEpoch ?? env.renderEpoch
        env.script?.incrementRowsMetric()
        defer { env.script?.noteSchedule() }
        do {
            let res = try vm.call(value: callback, args: [.number(Double(index + 1))]).first ?? .nil
            return try LuauUIBridge.unwrapEl(res, State.self, expectedEpoch: epoch)
        } catch {
            let message: String = switch error {
            case let rt as LuauRuntimeError: rt.toScriptError().message
            case let se as ScriptError: se.message
            default: error.localizedDescription
            }
            env.script?.logError(message)
            if !fallback.isNil,
               let result = try? vm.call(value: fallback, args: [.number(Double(index + 1)), .string(message)]).first,
               !result.isNil, let el = try? LuauUIBridge.unwrapEl(result, State.self, expectedEpoch: epoch) {
                return el
            }
            return LuauCard.rowError(message: message)
        }
    }

    @inline(never)
    private func buildVirtualRow(
        vm: LuauVM,
        idx: Int,
        containerKey: String,
        keysVersion: UInt64,
        rowKeyFn: LuauValue,
        rowVersion: UInt64,
        renderRow: LuauValue,
        rowErrorFn: LuauValue
    ) throws -> El<State> {
        let buildRow: () throws -> El<State> = {
            let resolvedRowKey: String
            if let cached = self.env.script?.cachedRowKey(for: containerKey, version: keysVersion, index: idx) {
                resolvedRowKey = cached
            } else if !rowKeyFn.isNil {
                let k = try vm.call(value: rowKeyFn, args: [.number(Double(idx + 1))]).first ?? .nil
                let s = k.isNil ? String(idx + 1) : k.displayString
                self.env.script?.storeRowKey(s, for: containerKey, version: keysVersion, index: idx)
                resolvedRowKey = s
            } else {
                resolvedRowKey = String(idx + 1)
            }

            let rowID = "\(containerKey)/\(resolvedRowKey)"
            return Rune.memo(rowID, deps: rowVersion) { () -> El<State> in
                let el = self.renderRow(vm: vm, index: idx, callback: renderRow, fallback: rowErrorFn)
                return el.keyId == nil ? el.key(rowID) : el
            }
        }
        if let script = env.script {
            return try script.aroundReadOptional(state: (), buildRow) ?? (Rune.el() as El<State>)
        }
        return try buildRow()
    }

    func buildHostNode(_ node: HostNode, args: [LuauValue]) throws -> LuauValue {
        let nodeArgs = try LuauUIBridge.buildHostNodeArgs(args, State.self, env: env)
        let rawBuilt: Any
        do {
            rawBuilt = try node.build(nodeArgs)
        } catch let err as LuauRuntimeError {
            throw LuauRuntimeError(
                value: .string("ui.\(node.name): \(err.value.displayString)"),
                traceback: err.traceback,
                isTimeout: err.isTimeout,
                isMemory: err.isMemory
            )
        } catch let err as ScriptError {
            throw ScriptError(kind: err.kind, message: "ui.\(node.name): \(err.message)")
        } catch {
            throw LuauRuntimeError(value: .string("ui.\(node.name): \(error.localizedDescription)"))
        }
        guard var built = rawBuilt as? El<State> else {
            throw LuauRuntimeError(value: .string("ui.\(node.name) returned wrong El<State> type"))
        }
        if !nodeArgs.rawProps.isEmpty {
            let unread = LuauTable()
            for (k, v) in nodeArgs.rawProps {
                let own = nodeArgs.wasRead(k)
                let isUnknown = !own && (node.known.map { !$0(k) } ?? false)
                switch k {
                case "onPress", "onHover", "onMiddlePress", "onDrag", "onLink", "onScroll":
                    if isUnknown {
                        try LuauUIBridge.unknownProp(env: env, node: node.name, name: k)
                    }
                default:
                    if LuauUIBridge.isStandardProp(k) {
                        if !own {
                            unread.rawSet(k, value: v)
                        }
                    } else if isUnknown {
                        try LuauUIBridge.unknownProp(env: env, node: node.name, name: k)
                    }
                }
            }
            if !unread.hash.isEmpty {
                built = try LuauUIBridge.applyProps(
                    [unread],
                    to: built,
                    isText: false,
                    env: env,
                    allowHandlers: false,
                    unknownPropNodeName: node.name
                )
            }
        }
        return .userdata(LuauUserdata(payload: LuauElBox(built, renderEpoch: env.renderEpoch), typeTag: "El"))
    }

    func viewMemo(vm: LuauVM, args: [LuauValue]) throws -> LuauValue {
        let keyArg = args.count > 1 ? args[1] : .nil
        let keyStr: String
        switch LuauUIBridge.readPropValue(keyArg) {
        case .str(let s):
            keyStr = s
        case .num(let n):
            keyStr = LuauValue.formatNumber(n)
        case let other:
            throw LuauRuntimeError(value: .string("view:Memo key must be a string or number, got \(other.typeName)"))
        }
        let verArg = args.count > 2 ? args[2] : .nil
        let envSalt = LuauUIBridge.mixSalt(env.salt, dark: env.dark, reducedMotion: env.reducedMotion)
        let ver = try LuauUIBridge.mixHash(LuauUIBridge.versionHash(verArg), envSalt)
        let buildFn = args.count > 3 ? args[3] : .nil
        guard case .funcValue = LuauUIBridge.readPropValue(buildFn) else {
            throw LuauRuntimeError(value: .string("view:Memo needs a build function"))
        }
        let memoID = "\(env.prefix)\(keyStr)"
        var capturedError: Error?
        let el = Rune.memo(memoID, deps: ver) { () -> El<State> in
            do {
                let res = try vm.call(value: buildFn, args: []).first ?? .nil
                let built = try LuauUIBridge.unwrapEl(res, State.self, expectedEpoch: env.renderEpoch)
                return built.key(memoID)
            } catch {
                capturedError = error
                env.memoFailed = true
                return Rune.el() as El<State>
            }
        }
        if let capturedError {
            throw capturedError
        }
        return .userdata(LuauUserdata(payload: LuauElBox(el, renderEpoch: env.renderEpoch), typeTag: "El"))
    }
}

/// Helper so `Script` and `UI` install `@rune/ui` once per VM and swap active typed render sessions per render pass.
internal enum LuauUIBridge {
    private static func requireSession(_ vm: LuauVM, _ name: String) throws -> any AnyUIRenderSession {
        guard let session = vm.getAppData(LuauUIBridgeContext.self)?.activeSession else {
            throw LuauRuntimeError(value: .string("\(name) can only be built while rendering"))
        }
        return session
    }

    @discardableResult
    static func installStatic(
        into vm: LuauVM,
        hostNodes: [HostNode]
    ) -> LuauUIBridgeContext {
        if let existing = vm.getAppData(LuauUIBridgeContext.self) {
            return existing
        }
        let ui = LuauTable()

        ui.rawSet("hex", value: .nativeFunction(LuauNativeFunction(name: "ui.hex") { _, _, args in
            guard case .string(let s) = args.first, s.hasPrefix("#"), (s.count == 7 || s.count == 9), Color.hex(s) != nil else {
                throw LuauRuntimeError(value: .string("ui.hex needs \"#RRGGBB\" or \"#RRGGBBAA\""))
            }
            return .values([.string(s)])
        }))

        func makeContainer(_ name: String, kind: BuiltinNodeKind) -> LuauValue {
            .nativeFunction(LuauNativeFunction(name: "ui.\(name)") { vm, _, args in
                let session = try LuauUIBridge.requireSession(vm, "ui nodes")
                return .values([try session.buildContainer(kind, args: args)])
            })
        }

        ui.rawSet("row", value: makeContainer("row", kind: .row))
        ui.rawSet("col", value: makeContainer("col", kind: .col))
        ui.rawSet("box", value: makeContainer("box", kind: .box))
        ui.rawSet("spacer", value: makeContainer("spacer", kind: .spacer))

        ui.rawSet("text", value: .nativeFunction(LuauNativeFunction(name: "ui.text") { vm, _, args in
            let session = try LuauUIBridge.requireSession(vm, "ui.text")
            return .values([try session.buildText(args)])
        }))

        ui.rawSet("rich", value: .nativeFunction(LuauNativeFunction(name: "ui.rich") { vm, _, args in
            let session = try LuauUIBridge.requireSession(vm, "ui.rich")
            return .values([try session.buildRich(args)])
        }))

        ui.rawSet("each", value: .nativeFunction(LuauNativeFunction(name: "ui.each") { vm, _, args in
            let session = try LuauUIBridge.requireSession(vm, "ui.each")
            return .values([try session.buildEach(vm: vm, args: args)])
        }))

        ui.rawSet("virtualList", value: .nativeFunction(LuauNativeFunction(name: "ui.virtualList") { vm, _, args in
            let session = try LuauUIBridge.requireSession(vm, "ui.virtualList")
            return .values([try session.buildVirtualList(vm: vm, args: args)])
        }))

        for node in hostNodes {
            ui.rawSet(node.name, value: .nativeFunction(LuauNativeFunction(name: "ui.\(node.name)") { vm, _, args in
                let session = try LuauUIBridge.requireSession(vm, "ui.\(node.name)")
                return .values([try session.buildHostNode(node, args: args)])
            }))
        }

        ui.isFrozen = true
        vm.registeredModules["@rune/ui"] = .table(ui)

        let view = LuauTable()
        view.rawSet("dark", value: .bool(false))
        view.rawSet("reducedMotion", value: .bool(false))
        view.rawSet("Memo", value: .nativeFunction(LuauNativeFunction(name: "view:Memo") { vm, _, args in
            guard let session = vm.getAppData(LuauUIBridgeContext.self)?.activeSession else {
                throw LuauRuntimeError(value: .string("view:Memo can only be called while rendering"))
            }
            return .values([try session.viewMemo(vm: vm, args: args)])
        }))
        view.rawSet("Handler", value: .nativeFunction(LuauNativeFunction(name: "view:Handler") { _, _, args in
            .values([args.count > 1 ? args[1] : .nil])
        }))

        let ctx = LuauUIBridgeContext(uiTable: ui, viewTable: view)
        vm.setAppData(ctx)
        return ctx
    }

    static func withSession<State, R>(
        vm: LuauVM,
        stateType: State.Type = State.self,
        env: UIRenderEnv,
        body: (LuauTable) throws -> R
    ) rethrows -> R {
        let ctx = vm.getAppData(LuauUIBridgeContext.self) ?? installStatic(into: vm, hostNodes: [])
        let prevSession = ctx.activeSession
        let prevDark = ctx.viewTable.rawGet("dark")
        let prevReducedMotion = ctx.viewTable.rawGet("reducedMotion")
        ctx.activeSession = UIRenderSession<State>(env: env, templates: ctx.templates)
        ctx.viewTable.rawSet("dark", value: .bool(env.dark))
        ctx.viewTable.rawSet("reducedMotion", value: .bool(env.reducedMotion))
        defer {
            ctx.activeSession = prevSession
            ctx.viewTable.rawSet("dark", value: prevDark)
            ctx.viewTable.rawSet("reducedMotion", value: prevReducedMotion)
        }
        return try body(ctx.viewTable)
    }

    static func unwrapEl<State>(_ val: LuauValue, _ type: State.Type, expectedEpoch: UInt64? = nil) throws -> El<State> {
        if val.isNil { return Rune.el() as El<State> }
        if case .userdata(let u) = val, let box = u.payload as? LuauElBox<State> {
            if let expectedEpoch, box.renderEpoch != expectedEpoch {
                throw LuauRuntimeError(value: .string("elements cannot be saved across renders"))
            }
            return box.element
        }
        throw LuauRuntimeError(value: .string("expected a ui node, got \(val.typeName)"))
    }

    // MARK: - Helpers

    private static func isKeyedTable(_ val: LuauValue) -> Bool {
        guard case .table(let t) = val else { return false }
        if t.rawLength > 0 {
            return false
        }
        return t.hashOrder.contains { hk in
            switch hk {
            case .string: return true
            case .number(let bits):
                let d = Double(bitPattern: bits)
                return !(d.isFinite && d >= 1.0 && d.rounded(.towardZero) == d)
            default: return true
            }
        }
    }

    fileprivate static func parseContainerArgs(_ args: [LuauValue]) -> ([LuauTable], LuauValue?) {
        let t0 = args.count > 0 ? args[0] : .nil
        let t1 = args.count > 1 ? args[1] : .nil
        let t2 = args.count > 2 ? args[2] : .nil

        if case .table(let p0) = t0 {
            if case .table(let p1) = t1 {
                if case .table = t2 {
                    return ([p0, p1], t2)
                }
                if isKeyedTable(t1) {
                    return ([p0, p1], nil)
                }
                return ([p0], t1)
            }
            if t1.isNil, case .table = t2 {
                return ([p0], t2)
            }
            if isKeyedTable(t0) {
                return ([p0], nil)
            }
            return ([], t0)
        }
        if t0.isNil, case .table = t1 {
            return ([], t1)
        }
        return ([], nil)
    }

    fileprivate static func parseTextArgs(_ args: [LuauValue]) -> ([LuauTable], Int) {
        let a1 = args.count > 1 ? args[1] : .nil
        let a2 = args.count > 2 ? args[2] : .nil
        if case .table(let t1) = a1 {
            if case .table(let t2) = a2 {
                return ([t1, t2], 3)
            }
            if a2.isNil {
                return ([t1], 3)
            }
            return ([t1], 2)
        }
        if a1.isNil, case .table(let t2) = a2 {
            return ([t2], 3)
        }
        if a1.isNil {
            return ([], 2)
        }
        return ([], 1)
    }

    fileprivate static func interpolateText(_ template: String, values: [LuauValue]) throws -> String {
        if values.isEmpty { return template }
        var out = ""
        out.reserveCapacity(template.utf8.count + 8 * values.count)
        var i = template.startIndex
        while i < template.endIndex {
            if template[i] == "{" {
                let after = template.index(after: i)
                var j = after
                while j < template.endIndex, let ascii = template[j].asciiValue, ascii >= 48 && ascii <= 57 {
                    j = template.index(after: j)
                }
                if j > after && j < template.endIndex && template[j] == "}" {
                    let written = template[after..<j]
                    guard let n = Int(written), n >= 1 && n <= values.count else {
                        throw LuauRuntimeError(value: .string("ui.text: {\(written)} has no value"))
                    }
                    switch readPropValue(values[n - 1]) {
                    case .str(let s):
                        out += s
                    case .num(let num):
                        out += LuauValue.formatNumber(num)
                    case let other:
                        throw LuauRuntimeError(value: .string("ui.text: {\(written)} must be a string or a number, got \(other.typeName)"))
                    }
                    i = template.index(after: j)
                    continue
                }
            }
            out.append(template[i])
            i = template.index(after: i)
        }
        return out
    }

    fileprivate static func extractChildren<State>(_ val: LuauValue, _ type: State.Type, env: UIRenderEnv) throws -> [El<State>] {
        guard case .table(let t) = val else { return [] }
        let len = t.rawLength
        var result: [El<State>] = []
        // Holes (`nil`, `false`) are rare; cap initial pre-allocation so huge sparse tables stay small.
        if len > 0 {
            result.reserveCapacity(min(len, 64))
        }
        var extra: [Int] = []
        for hk in t.hashOrder {
            if case .number(let bits) = hk {
                let d = Double(bitPattern: bits)
                if d.isFinite, d >= 1.0, d.rounded(.towardZero) == d, d <= Double(Int.max) {
                    let idx = Int(d)
                    if idx > len {
                        extra.append(idx)
                    }
                }
            }
        }
        func appendChild(_ item: LuauValue, index i: Int) throws {
            switch item {
            case .nil, .bool(false):
                return
            case .string(let s):
                result.append((Rune.text(s) as El<State>).dir(.auto).font(env.baseTextStyle).color(env.defaultTextColor))
            case .number(let n):
                result.append((Rune.text(LuauValue.formatNumber(n)) as El<State>).dir(.auto).font(env.baseTextStyle).color(env.defaultTextColor))
            case .userdata(let u):
                guard let box = u.payload as? LuauElBox<State> else {
                    throw LuauRuntimeError(value: .string("child \(i) is a userdata, not a ui node"))
                }
                if box.renderEpoch != env.renderEpoch {
                    throw LuauRuntimeError(value: .string("elements cannot be saved across renders"))
                }
                if box.used {
                    throw LuauRuntimeError(value: .string("each element can only be placed once"))
                }
                box.used = true
                result.append(box.element)
            default:
                throw LuauRuntimeError(value: .string("child \(i) is a \(item.typeName), not a ui node"))
            }
        }
        if len > 0 {
            for i in 1...len {
                try appendChild(t.rawGet(i), index: i)
            }
        }
        if !extra.isEmpty {
            extra.sort()
            for i in extra {
                try appendChild(t.rawGet(i), index: i)
            }
        }
        return result
    }

    fileprivate static func buildHostNodeArgs<State>(_ args: [LuauValue], _ type: State.Type, env: UIRenderEnv) throws -> NodeArgs {
        var idx = 0
        var content: String? = nil
        if idx < args.count, case .string(let s) = args[idx] {
            content = s
            idx += 1
        }
        var props: [(String, Prop)] = []
        var rawProps: [(String, LuauValue)] = []
        var budget = LuauData.maxValues
        func collectProps(_ tbl: LuauTable) {
            for hk in tbl.hashOrder {
                guard case .string(let k) = hk, let v = tbl.hash[hk], !v.isNil else { continue }
                rawProps.append((k, v))
                let prop: Prop? = switch v {
                case .bool(let b): .bool(b)
                case .number(let n): .number(n)
                case .string(let s): .string(s)
                case .table: .data(LuauData.fromLuau(v, depth: 0, budget: &budget))
                case .closure, .nativeFunction:
                    .function(Handler(fn: v, vmID: env.vmID, script: env.script))
                default: nil
                }
                if let prop { props.append((k, prop)) }
            }
        }
        if idx < args.count, case .table(let p1) = args[idx] {
            collectProps(p1)
            idx += 1
            if idx < args.count, case .table(let p2) = args[idx], isKeyedTable(.table(p2)) {
                collectProps(p2)
                idx += 1
            }
        }
        var kids: [Any] = []
        if idx < args.count {
            let cVal = args[idx]
            if case .userdata(let u) = cVal, let box = u.payload as? LuauElBox<State> {
                if box.renderEpoch != env.renderEpoch {
                    throw LuauRuntimeError(value: .string("elements cannot be saved across renders"))
                }
                if box.used {
                    throw LuauRuntimeError(value: .string("each element can only be placed once"))
                }
                box.used = true
                kids = [box.element]
            } else if case .table = cVal {
                kids = try extractChildren(cVal, State.self, env: env)
            }
        }
        return NodeArgs(content: content, props: props, rawProps: rawProps, children: kids, env: env)
    }

    private static let standardPropNames: Set<String> = Set(RuneLuauModule.propNames)

    internal static func isStandardProp(_ name: String) -> Bool {
        standardPropNames.contains(name)
    }

    /// A prop a node doesn't have: an error in debug builds and a warning once per script in release
    /// (`crates/rune-luau/src/ui/mod.rs::unknown_prop`).
    internal static func unknownProp(env: UIRenderEnv, node: String?, name: String) throws {
        let displayName = name.contains("\0") ? name.replacingOccurrences(of: "\0", with: "\\0") : name
        let message = node.map { "ui.\($0): unknown prop `\(displayName)`" } ?? "unknown prop `\(displayName)`"
        #if DEBUG
        throw LuauRuntimeError(value: .string(message))
        #else
        env.warnOnce("\(message) (ignored)")
        #endif
    }

    private enum LuauClip: Sendable, Equatable {
        case none
        case soft
        case rounded(Float)
    }

    private struct ApplyPropState {
        var keyStr: String? = nil
        var explicitMinW: Float? = nil
        var padAll: Float? = nil
        var padSides: UInt8 = 0
        var borderWidth: Float? = nil
        var borderColor: Color? = nil
        var outlineWidth: Float? = nil
        var outlineColor: Color? = nil
        var raise = false
        var clip: LuauClip = .none
        var textStyle: TextStyle
        var textColor: Color? = nil
        var scrollX = false
        var scrollY = false
        var stickBottom = false
        var onPressVal: LuauValue? = nil
        var menuTrigger: Bool = false
        var onMiddlePressVal: LuauValue? = nil
        var onDragVal: LuauValue? = nil
        var onLinkVal: LuauValue? = nil
        var onHoverVal: LuauValue? = nil
        var onScrollVal: LuauValue? = nil
        /// `gradient` with `angle`, `radial`, `cx` and `cy`, which may come in any order.
        var gradient: LuauEffects.Gradient? = nil
        var canCache = true
        var role: String?
        var center = false
        var corners: (Float, Float, Float, Float)?
        var selected = false
        var truncate = false
        var singleLine = false
        var wrap = false
        var maxLines: Int? = nil
        var matchedCrop = false
        var isDisabled = false
        var isSelectable = false
        var fadeOut = false
        var enter: LuauMotion.Presence? = nil
        var exit: LuauMotion.Presence? = nil
        var layout = false
    }

    /// Mirrors `crates/rune-luau/src/ui/values.rs::Value`.
    internal enum PropValue: Sendable, Equatable {
        case `nil`
        case bool(Bool)
        case num(Double)
        case str(String)
        case funcValue
        case other(String)

        var typeName: String {
            switch self {
            case .nil: return "nil"
            case .bool: return "boolean"
            case .num: return "number"
            case .str: return "string"
            case .funcValue: return "function"
            case .other(let t): return t
            }
        }
    }

    /// Mirrors `crates/rune-luau/src/ui/values.rs::read`.
    internal static func readPropValue(_ val: LuauValue) -> PropValue {
        switch val {
        case .nil:
            return .nil
        case .bool(let b):
            return .bool(b)
        case .number(let n):
            return .num(n)
        case .string(let s):
            return .str(s)
        case .byteString(let bytes):
            // Matches `std::str::from_utf8(...).unwrap_or("")` in upstream `values.rs::read`.
            return .str(String(bytes: bytes, encoding: .utf8) ?? "")
        case .closure, .nativeFunction:
            return .funcValue
        default:
            return .other(val.typeName)
        }
    }

    private static func propNum(_ v: LuauValue, _ name: String) throws -> Float {
        let value = readPropValue(v)
        guard case .num(let d) = value else {
            throw LuauRuntimeError(value: .string("\(name) must be a number, got \(value.typeName)"))
        }
        return Float(d)
    }

    private static func propFlag(_ v: LuauValue, _ name: String) throws -> Bool {
        switch readPropValue(v) {
        case .bool(let b): return b
        case .nil: return false
        case let other:
            throw LuauRuntimeError(value: .string("\(name) must be a boolean, got \(other.typeName)"))
        }
    }

    private static func propStr(_ v: LuauValue, _ name: String) throws -> String {
        let value = readPropValue(v)
        guard case .str(let s) = value else {
            throw LuauRuntimeError(value: .string("\(name) must be a string, got \(value.typeName)"))
        }
        return s
    }

    private static func propColor(_ v: LuauValue, _ name: String, env: UIRenderEnv) throws -> Color {
        let value = readPropValue(v)
        guard case .str(let s) = value else {
            throw LuauRuntimeError(value: .string("\(name) must be a color token or ui.hex(...), got \(value.typeName)"))
        }
        return try env.resolveColor(s)
    }

    @inline(never)
    private static func applySizeProp<State>(_ k: String, _ v: LuauValue, el: inout El<State>, state: inout ApplyPropState) throws -> Bool {
        switch k {
        case "w":
            switch try LuauUIValues.parseSize("w", readPropValue(v)) {
            case .points(let px): el = el.w(px)
            case .full: el = el.wFull()
            case .frac(let f): el = el.wFrac(f)
            }
        case "h":
            switch try LuauUIValues.parseSize("h", readPropValue(v)) {
            case .points(let px): el = el.h(px)
            case .full: el = el.hFull()
            case .frac(let f): el = el.hFrac(f)
            }
        case "minW":
            let n = try propNum(v, k)
            state.explicitMinW = n
            el = el.minW(n)
        case "maxW": el = el.maxW(try propNum(v, k))
        case "minH": el = el.minH(try propNum(v, k))
        case "maxH": el = el.maxH(try propNum(v, k))
        case "grow": el = el.grow(try propNum(v, k))
        case "shrink":
            if try propFlag(v, k) { el = el.shrink() }
        case "cols":
            el = el.equalColumns(try LuauUIValues.posInt(k, readPropValue(v)))
        case "aspect":
            el = el.aspectRatio(try LuauUIValues.positive(k, readPropValue(v)))
        default:
            return false
        }
        return true
    }

    @inline(never)
    private static func applySpacingLayoutProp<State>(_ k: String, _ v: LuauValue, el: inout El<State>, state: inout ApplyPropState, isText: Bool) throws -> Bool {
        switch k {
        case "pad": state.padAll = try propNum(v, k)
        case "px": el = el.px(try propNum(v, k)); state.padSides |= 0b1010
        case "py": el = el.py(try propNum(v, k)); state.padSides |= 0b0101
        case "pt": el = el.pt(try propNum(v, k)); state.padSides |= 0b0001
        case "pr": el = el.pr(try propNum(v, k)); state.padSides |= 0b0010
        case "pb": el = el.pb(try propNum(v, k)); state.padSides |= 0b0100
        case "pl": el = el.pl(try propNum(v, k)); state.padSides |= 0b1000
        case "m": el = el.m(try propNum(v, k))
        case "mx": el = el.mx(try propNum(v, k))
        case "my": el = el.my(try propNum(v, k))
        case "mt": el = el.mt(try propNum(v, k))
        case "mr": el = el.mr(try propNum(v, k))
        case "mb": el = el.mb(try propNum(v, k))
        case "ml": el = el.ml(try propNum(v, k))
        case "gap": el = el.gap(try propNum(v, k))
        case "align": el = try LuauUIValues.applyAlign(el, readPropValue(v))
        case "justify": el = try LuauUIValues.applyJustify(el, readPropValue(v))
        case "center":
            state.center = try propFlag(v, k)
        case "wrap":
            let b = try propFlag(v, k)
            if isText {
                state.wrap = b
            } else if b {
                el = el.flexWrap(true)
            }
        default:
            return false
        }
        return true
    }

    @inline(never)
    private static func applyVisualProp<State>(_ k: String, _ v: LuauValue, el: inout El<State>, state: inout ApplyPropState, env: UIRenderEnv) throws -> Bool {
        switch k {
        case "key":
            switch readPropValue(v) {
            case .str(let s): state.keyStr = s
            case .num(let n): state.keyStr = LuauValue.formatNumber(n)
            case let other:
                throw LuauRuntimeError(value: .string("key must be a string, got \(other.typeName)"))
            }
        case "opacity": el = el.opacity(try propNum(v, k))
        case "label": el = el.label(try propStr(v, k))
        case "help": el = el.help(try propStr(v, k))
        case "fill": el = el.bg(try propColor(v, k, env: env))
        case "hover": el = el.hover(try propColor(v, k, env: env))
        case "press": el = el.press(try propColor(v, k, env: env))
        case "border": state.borderColor = try propColor(v, k, env: env)
        case "borderWidth": state.borderWidth = try propNum(v, k)
        case "outline": state.outlineColor = try propColor(v, k, env: env)
        case "outlineWidth": state.outlineWidth = try LuauUIValues.nonNeg(k, readPropValue(v))
        case "raise": state.raise = try propFlag(v, k)
        case "radius": el = el.rounded(try propNum(v, k))
        case "corners":
            guard case .table(let ct) = v else {
                throw LuauRuntimeError(value: .string("corners must be a table, got \(v.typeName)"))
            }
            if !ct.isFrozen { state.canCache = false }
            state.corners = (
                Float(ct.rawGet(1).asNumber ?? 0), Float(ct.rawGet(2).asNumber ?? 0),
                Float(ct.rawGet(3).asNumber ?? 0), Float(ct.rawGet(4).asNumber ?? 0)
            )
        case "clip":
            switch readPropValue(v) {
            case .bool(true): state.clip = .soft
            case .bool(false), .nil: state.clip = .none
            case .num(let n) where n.isFinite && n >= 0.0: state.clip = .rounded(Float(n))
            case .num(let n):
                let formatted = n.isNaN ? "NaN" : (n.isInfinite ? (n > 0 ? "inf" : "-inf") : LuauValue.formatNumber(n))
                throw LuauRuntimeError(value: .string("clip radius must be a non-negative finite number, got \(formatted)"))
            case let other:
                throw LuauRuntimeError(value: .string("clip must be a boolean or number, got \(other.typeName)"))
            }
        case "scrollY":
            if try propFlag(v, k) { state.scrollY = true }
        case "scrollX":
            if try propFlag(v, k) { state.scrollX = true }
        case "stickBottom": state.stickBottom = try propFlag(v, k)
        case "pin":
            guard case .table(let pt) = v else {
                throw LuauRuntimeError(value: .string("pin must be a table, got \(v.typeName)"))
            }
            if !pt.isFrozen { state.canCache = false }
            el = el.pin(
                top: pt.rawGet("top").asNumber.map(Float.init),
                right: pt.rawGet("right").asNumber.map(Float.init),
                bottom: pt.rawGet("bottom").asNumber.map(Float.init),
                left: pt.rawGet("left").asNumber.map(Float.init)
            )
        case "origin":
            guard case .table(let ot) = v else {
                throw LuauRuntimeError(value: .string("origin must be a table, got \(v.typeName)"))
            }
            if !ot.isFrozen { state.canCache = false }
            let (x, y) = try LuauUIValues.xyPair(ot, prop: "origin", defaultValue: (0.5, 0.5))
            el = el.origin(x, y)
        case "offset":
            guard case .table(let ot) = v else {
                throw LuauRuntimeError(value: .string("offset must be a table, got \(v.typeName)"))
            }
            if !ot.isFrozen { state.canCache = false }
            let (x, y) = try LuauUIValues.xyPair(ot, prop: "offset", defaultValue: (0.0, 0.0))
            el = el.offset(x, y)
        case "pressOffset":
            guard case .table(let ot) = v else {
                throw LuauRuntimeError(value: .string("pressOffset must be a table, got \(v.typeName)"))
            }
            if !ot.isFrozen { state.canCache = false }
            let (x, y) = try LuauUIValues.xyPair(ot, prop: "pressOffset", defaultValue: (0.0, 0.0))
            el = el.pressOffset(x, y)
        case "gradient":
            guard case .table(let gt) = v else {
                throw LuauRuntimeError(value: .string("gradient must be a table, got \(v.typeName)"))
            }
            if !gt.isFrozen { state.canCache = false }
            var g = state.gradient ?? LuauEffects.Gradient()
            try g.readColors(gt, env: env)
            state.gradient = g
        case "angle":
            let deg = try LuauUIValues.finite(k, readPropValue(v))
            var g = state.gradient ?? LuauEffects.Gradient()
            g.setAngle(deg)
            state.gradient = g
        case "radial":
            let r = try LuauUIValues.positive(k, readPropValue(v))
            var g = state.gradient ?? LuauEffects.Gradient()
            g.setRadial(r)
            state.gradient = g
        case "cx":
            let x = try LuauUIValues.finite(k, readPropValue(v))
            var g = state.gradient ?? LuauEffects.Gradient()
            g.setCx(x)
            state.gradient = g
        case "cy":
            let y = try LuauUIValues.finite(k, readPropValue(v))
            var g = state.gradient ?? LuauEffects.Gradient()
            g.setCy(y)
            state.gradient = g
        case "bounce":
            if let spring = try LuauEffects.bounce(readPropValue(v)) {
                el = el.scaleMotion(spring)
            }
        case "loop":
            switch readPropValue(v) {
            case .str(let s): el = el.looping(try LuauEffects.parseLoop(s))
            case .nil: break
            case let other:
                throw LuauRuntimeError(value: .string("loop must be a string, got \(other.typeName)"))
            }
        case "pressScale":
            el = el.pressScale(try LuauUIValues.positive(k, readPropValue(v)))
        case "scale":
            el = el.scale(try LuauUIValues.nonNeg(k, readPropValue(v)))
        case "rotate":
            let deg = try LuauUIValues.finite(k, readPropValue(v))
            el = el.rotate(deg * (.pi / 180.0))
        case "matched":
            let s = try propStr(v, k)
            if s.isEmpty {
                throw LuauRuntimeError(value: .string("matched must be a non-empty string"))
            }
            el = el.matched(s)
        case "matchedCrop":
            state.matchedCrop = try propFlag(v, k)
        case "enter":
            state.enter = try LuauMotion.parse(try propStr(v, k), exit: false)
        case "exit":
            state.exit = try LuauMotion.parse(try propStr(v, k), exit: true)
        case "layout":
            state.layout = try propFlag(v, k)
        case "shadow":
            state.canCache = false
            let s = try propStr(v, k)
            if let list = env.shadows?(s, env.dark) {
                el = el.shadows(list.reversed())
            } else {
                env.warnOnce("unknown shadow \(s)")
            }
        default:
            return false
        }
        return true
    }

    @inline(never)
    private static func applyTextAndBehaviorProp<State>(
        _ k: String,
        _ v: LuauValue,
        el: inout El<State>,
        state: inout ApplyPropState,
        env: UIRenderEnv,
        allowHandlers: Bool
    ) throws -> Bool {
        switch k {
        case "color": state.textColor = try propColor(v, k, env: env)
        case "size": state.textStyle.size = try propNum(v, k)
        case "weight": state.textStyle.weight = try LuauUIValues.weight(env.weights, readPropValue(v))
        case "lineHeight": state.textStyle.lineHeight = try propNum(v, k)
        case "tracking": state.textStyle.letterSpacing = try propNum(v, k)
        case "mono":
            if try propFlag(v, k) { state.textStyle.family = .monospace }
        case "tabular":
            if try propFlag(v, k) { state.textStyle = state.textStyle.features("'tnum' 1") }
        case "selectable":
            state.isSelectable = try propFlag(v, k)
        case "noWrap":
            if try propFlag(v, k) {
                state.wrap = false
                state.singleLine = true
            }
        case "truncate":
            state.truncate = try propFlag(v, k)
        case "maxLines":
            state.maxLines = try LuauUIValues.nonNegInt(k, readPropValue(v))
        case "textAlign": state.textStyle.align = try LuauUIValues.textAlign(readPropValue(v))
        case "focusable":
            if try propFlag(v, k) { el = el.focusable(true) }
        case "disabled":
            state.isDisabled = try propFlag(v, k)
        case "selected":
            state.selected = try propFlag(v, k)
        case "fadeOut":
            state.fadeOut = try propFlag(v, k)
        case "dir":
            let s = try propStr(v, k)
            guard let d = LuauUIValues.dir(s) else {
                throw LuauRuntimeError(value: .string("unknown dir \(s)"))
            }
            el = el.dir(d)
            switch d {
            case .ltr: state.textStyle.direction = .ltr
            case .rtl: state.textStyle.direction = .rtl
            default: state.textStyle.direction = nil
            }
        case "cursor":
            let s = try propStr(v, k)
            guard let c = LuauUIValues.cursor(s) else {
                throw LuauRuntimeError(value: .string("unknown cursor \(s)"))
            }
            el = el.standaloneCursor(c)
        case "dragAxis":
            switch readPropValue(v) {
            case .str("x"): el = el.touchDragAxis(true)
            case .str("y"): el = el.touchDragAxis(false)
            case .nil: break
            case .str(let s):
                throw LuauRuntimeError(value: .string("dragAxis must be \"x\" or \"y\", got \"\(s)\""))
            case let other:
                throw LuauRuntimeError(value: .string("dragAxis must be \"x\" or \"y\", got \(other.typeName)"))
            }
        case "hoverTransition":
            switch readPropValue(v) {
            case .str("instant"): el = el.hoverMotion(Anim<Float>.instant, Anim<Float>.instant)
            case .str("default"), .nil: break
            case .num(let n):
                let anim = try LuauEffects.hoverSeconds(n)
                el = el.hoverMotion(anim, anim)
            case let other:
                throw LuauRuntimeError(value: .string("hoverTransition must be default, instant or seconds, got \(other.typeName)"))
            }
        case "hoverGroup":
            if try propFlag(v, k) { el = el.hoverGroup() }
        case "hoverGroupColor":
            el = el.groupColor(try propColor(v, k, env: env))
        case "revealOnHover":
            if try propFlag(v, k) { el = el.groupOpacity(0, 1) }
        case "helpSide":
            if let side = LuauUIValues.helpSide(readPropValue(v)) {
                el = el.helpSide(side)
            }
        case "helpOpen":
            if try propFlag(v, k) { el = el.helpOpen(true) }
        case "menuTrigger": state.menuTrigger = try propFlag(v, k)
        case "onPress":
            guard allowHandlers else {
                try unknownProp(env: env, node: nil, name: k)
                return true
            }
            switch readPropValue(v) {
            case .funcValue: state.onPressVal = v
            case .nil: break
            case let other:
                throw LuauRuntimeError(value: .string("onPress must be a function, got \(other.typeName)"))
            }
        case "onMiddlePress":
            guard allowHandlers else {
                try unknownProp(env: env, node: nil, name: k)
                return true
            }
            switch readPropValue(v) {
            case .funcValue: state.onMiddlePressVal = v
            case .nil: break
            case let other:
                throw LuauRuntimeError(value: .string("onMiddlePress must be a function, got \(other.typeName)"))
            }
        case "onDrag":
            guard allowHandlers else {
                try unknownProp(env: env, node: nil, name: k)
                return true
            }
            switch readPropValue(v) {
            case .funcValue: state.onDragVal = v
            case .nil: break
            case let other:
                throw LuauRuntimeError(value: .string("onDrag must be a function, got \(other.typeName)"))
            }
        case "onLink":
            guard allowHandlers else {
                try unknownProp(env: env, node: nil, name: k)
                return true
            }
            switch readPropValue(v) {
            case .funcValue: state.onLinkVal = v
            case .nil: break
            case let other:
                throw LuauRuntimeError(value: .string("onLink must be a function, got \(other.typeName)"))
            }
        case "onHover":
            guard allowHandlers else {
                try unknownProp(env: env, node: nil, name: k)
                return true
            }
            switch readPropValue(v) {
            case .funcValue: state.onHoverVal = v
            case .nil: break
            case let other:
                throw LuauRuntimeError(value: .string("onHover must be a function, got \(other.typeName)"))
            }
        case "onScroll":
            guard allowHandlers else {
                try unknownProp(env: env, node: nil, name: k)
                return true
            }
            switch readPropValue(v) {
            case .funcValue: state.onScrollVal = v
            case .nil: break
            case let other:
                throw LuauRuntimeError(value: .string("onScroll must be a function, got \(other.typeName)"))
            }
        case "count", "estimatedRowHeight", "version", "renderRow", "rowKey", "rowVersions", "onVisibleRows":
            try unknownProp(env: env, node: nil, name: k)
        case "role":
            let s = try propStr(v, k)
            guard let r = LuauUIValues.role(s) else {
                throw LuauRuntimeError(value: .string("unknown role \(s)"))
            }
            state.role = r
        default:
            return false
        }
        return true
    }

    /// `onDrag`: a pointer drag on the node (`El.onDrag`), as a `drag` event with `phase`, local
    /// `x`/`y`, clamped normalized `fx`/`fy`, window travel `dx`/`dy`, `cancelled`, and mods
    /// (`ui/mod.rs::drag`, upstream 89c85b2aa).
    private static func attachDrag<State>(_ el: El<State>, fn: LuauValue, key: String?, env: UIRenderEnv) -> El<State> {
        let scriptRef = env.script
        let vmID = env.vmID
        return el.onDrag { st, d, tx in
            guard let script = scriptRef else { return }
            let m = script.pressEventMods(tx.mods)
            let phase: String
            switch d.phase {
            case .down: phase = "down"
            case .move: phase = "move"
            case .up: phase = "up"
            }
            func norm(_ p: Float, _ size: Float) -> Float {
                size > 0.0 && p.isFinite ? min(max(p / size, 0.0), 1.0) : 0.0
            }
            let ev = LuauTable()
            ev.rawSet("kind", value: .string("drag"))
            if let key { ev.rawSet("key", value: .string(key)) }
            ev.rawSet("shift", value: .bool(m.shift))
            ev.rawSet("alt", value: .bool(m.alt))
            ev.rawSet("mod", value: .bool(m.mod))
            ev.rawSet("phase", value: .string(phase))
            ev.rawSet("x", value: .number(Double(d.local.x)))
            ev.rawSet("y", value: .number(Double(d.local.y)))
            ev.rawSet("fx", value: .number(Double(norm(d.local.x, d.size.x))))
            ev.rawSet("fy", value: .number(Double(norm(d.local.y, d.size.y))))
            ev.rawSet("dx", value: .number(Double(d.delta.x)))
            ev.rawSet("dy", value: .number(Double(d.delta.y)))
            ev.rawSet("cancelled", value: .bool(d.isCancelled))
            script.aroundWrite(state: &st, tx: &tx) { innerTx in
                script.enter(tx: &innerTx) {
                    try script.callHandlerIfCurrent(vmID: vmID, fn: fn, arg: .table(ev))
                }
            }
        }
    }

    /// `onLink`: an inline link activation (`El.onLink`), as a `link` event naming `href` and mods
    /// (`ui/mod.rs::link`, upstream 89c85b2aa).
    private static func attachLink<State>(_ el: El<State>, fn: LuauValue, key: String?, env: UIRenderEnv) -> El<State> {
        let scriptRef = env.script
        let vmID = env.vmID
        return el.onLink { st, href, tx in
            guard let script = scriptRef else { return }
            let m = script.pressEventMods(tx.mods)
            let ev = LuauTable()
            ev.rawSet("kind", value: .string("link"))
            if let key { ev.rawSet("key", value: .string(key)) }
            ev.rawSet("shift", value: .bool(m.shift))
            ev.rawSet("alt", value: .bool(m.alt))
            ev.rawSet("mod", value: .bool(m.mod))
            ev.rawSet("href", value: .string(href))
            script.aroundWrite(state: &st, tx: &tx) { innerTx in
                script.enter(tx: &innerTx) {
                    try script.callHandlerIfCurrent(vmID: vmID, fn: fn, arg: .table(ev))
                }
            }
        }
    }

    /// Applies the collected props in four out-of-line groups (same order as before). Each
    /// `el = el.modifier()` reserves its own `El`-sized slot in debug builds, so one function
    /// holding every group had an ~83 KB frame on the deep Luau row-build stack (it overflowed
    /// 512 KB swift-testing threads under a virtual list); now only one group's frame is live.
    @inline(never)
    private static func finalizeAppliedProps<State>(_ el: inout El<State>, state: ApplyPropState, isText: Bool, env: UIRenderEnv) {
        finalizeAppliedHandlers(&el, state: state, isText: isText, env: env)
        finalizeAppliedBox(&el, state: state, isText: isText, env: env)
        finalizeAppliedText(&el, state: state, isText: isText, env: env)
        finalizeAppliedVisuals(&el, state: state, isText: isText, env: env)
    }

    @inline(never)
    private static func finalizeAppliedHandlers<State>(_ el: inout El<State>, state: ApplyPropState, isText: Bool, env: UIRenderEnv) {
        if let callback = state.onPressVal, !state.isDisabled {
            let handler = Handler(fn: callback, vmID: env.vmID, script: env.script)
            el = Press(handler: handler, key: state.keyStr).attach(el, menuTrigger: state.menuTrigger)
        }
        if let onMiddlePressVal = state.onMiddlePressVal, !state.isDisabled {
            let capturedKey = state.keyStr
            let scriptRef = env.script
            let vmID = env.vmID
            el = el.onMiddlePress { st, tx in
                guard let script = scriptRef else { return }
                let m = script.pressEventMods(tx.mods)
                let ev = LuauTable()
                ev.rawSet("kind", value: .string("middle-press"))
                if let capturedKey { ev.rawSet("key", value: .string(capturedKey)) }
                ev.rawSet("shift", value: .bool(m.shift))
                ev.rawSet("alt", value: .bool(m.alt))
                ev.rawSet("mod", value: .bool(m.mod))
                script.aroundWrite(state: &st, tx: &tx) { innerTx in
                    script.enter(tx: &innerTx) {
                        try script.callHandlerIfCurrent(vmID: vmID, fn: onMiddlePressVal, arg: .table(ev))
                    }
                }
            }
        }
        if let onDragVal = state.onDragVal, !state.isDisabled {
            el = attachDrag(el, fn: onDragVal, key: state.keyStr, env: env)
        }
        if let onLinkVal = state.onLinkVal, !state.isDisabled {
            el = attachLink(el, fn: onLinkVal, key: state.keyStr, env: env)
        }
        if let onHoverVal = state.onHoverVal {
            let capturedKey = state.keyStr
            let scriptRef = env.script
            let vmID = env.vmID
            el = el.onHover { st, entered, tx in
                guard let script = scriptRef else { return }
                let ev = LuauTable()
                ev.rawSet("kind", value: .string("hover"))
                if let capturedKey { ev.rawSet("key", value: .string(capturedKey)) }
                ev.rawSet("entered", value: .bool(entered))
                script.aroundWrite(state: &st, tx: &tx) { innerTx in
                    script.enter(tx: &innerTx) {
                        try script.callHandlerIfCurrent(vmID: vmID, fn: onHoverVal, arg: .table(ev))
                    }
                }
            }
        }
    }

    @inline(never)
    private static func finalizeAppliedBox<State>(_ el: inout El<State>, state: ApplyPropState, isText: Bool, env: UIRenderEnv) {
        if let p = state.padAll {
            if state.padSides == 0 {
                el = el.p(p)
            } else {
                if (state.padSides & 0b0001) == 0 { el = el.pt(p) }
                if (state.padSides & 0b0010) == 0 { el = el.pr(p) }
                if (state.padSides & 0b0100) == 0 { el = el.pb(p) }
                if (state.padSides & 0b1000) == 0 { el = el.pl(p) }
            }
        }
        if let role = state.role { el = el.role(role) }
        if state.center { el = el.center() }
        if let (tl, tr, br, bl) = state.corners { el = el.corners(tl, tr, br, bl) }
        if state.selected {
            if let color = env.paletteColor("selected") { el = el.bg(color) }
            el = el.focusSelected(true)
        }
        if state.isDisabled { el = el.disabled(true) }
    }

    @inline(never)
    private static func finalizeAppliedText<State>(_ el: inout El<State>, state: ApplyPropState, isText: Bool, env: UIRenderEnv) {
        if isText {
            el = el.font(state.textStyle).color(state.textColor ?? env.defaultTextColor)
            if state.truncate {
                el = el.truncate()
                if let minW = state.explicitMinW { el = el.minW(minW) }
            }
            if state.fadeOut {
                el = el.truncateFade()
                if let minW = state.explicitMinW { el = el.minW(minW) }
            }
            if state.singleLine { el = el.singleLine() }
            if state.wrap { el = el.wrapText() }
            if let lines = state.maxLines { el = el.maxLines(lines) }
            if state.isSelectable {
                el = el.selectable(true)
            }
        } else {
            if let c = state.textColor {
                el = el.color(c)
            }
        }
    }

    @inline(never)
    private static func finalizeAppliedVisuals<State>(_ el: inout El<State>, state: ApplyPropState, isText: Bool, env: UIRenderEnv) {
        if state.matchedCrop {
            el = el.matchedCrop()
        }
        if state.borderWidth != nil || state.borderColor != nil {
            let c = state.borderColor ?? env.paletteColor("separator") ?? .transparent
            el = el.border(state.borderWidth ?? 1.0, c)
        }
        if state.outlineWidth != nil || state.outlineColor != nil {
            let c = state.outlineColor ?? env.paletteColor("separator") ?? .transparent
            el = el.outline(width: state.outlineWidth ?? 1.0, offset: 0.0, color: c)
        }
        if state.raise {
            el = el.raise()
        }
        el = LuauMotion.apply(el, enter: state.enter, exit: state.exit, reduced: env.reducedMotion)
        if state.layout && !env.reducedMotion {
            el = el.animateLayout()
        }
        if let g = state.gradient {
            el = g.apply(el)
        }
        switch state.clip {
        case .none: break
        case .soft: el = el.clipSoft(0)
        case .rounded(let r): el = el.clipRounded(r)
        }
        if state.scrollX && state.scrollY {
            el = el.scrollXY()
        } else if state.scrollX {
            el = el.scrollX()
        } else if state.scrollY {
            el = el.scrollY(stickBottom: state.stickBottom)
        }
        if let onScrollVal = state.onScrollVal, state.scrollX || state.scrollY {
            let capturedKey = state.keyStr
            let scriptRef = env.script
            let vmID = env.vmID
            // Allocate a fresh `onScrollOffsetToken` on every build so Rune re-fires the current
            // offset when a reloaded script attaches a fresh handler on an existing scroll path.
            el = el.onScrollOffset { _ in }.bindPath { path, bind in
                bind.onScrollOffset { pos in
                    scriptRef?.queueScroll(path: path, fn: onScrollVal, vmID: vmID, key: capturedKey, at: pos)
                }
            }
        }
        if let k = state.keyStr {
            el = el.key(k)
        }
    }

    fileprivate final class Templates {
        struct Key: Hashable {
            let table: ObjectIdentifier
            let kind: BuiltinNodeKind
            let stateType: ObjectIdentifier
        }

        // The VM can serve windows with different Swift state types.
        private var entries: [Key: AnyObject] = [:]

        subscript(key: Key) -> AnyObject? { entries[key] }

        func insert(_ template: AnyObject, for key: Key) {
            if entries.count >= 1_024 { entries.removeAll(keepingCapacity: true) }
            entries[key] = template
        }
    }

    private final class Template<State> {
        // Retain the frozen table for as long as its address is used as a cache key.
        let table: LuauTable
        let under: El<State>
        let props: ApplyPropState
        let finished: El<State>
        let dark: Bool
        let reducedMotion: Bool
        let colors: [String: UIRenderEnv.PaletteValue]
        var checkedEpoch: UInt64

        init(table: LuauTable, under: El<State>, props: ApplyPropState, finished: El<State>,
             env: UIRenderEnv, colors: [String: UIRenderEnv.PaletteValue]) {
            self.table = table
            self.under = under
            self.props = props
            self.finished = finished
            self.dark = env.dark
            self.reducedMotion = env.reducedMotion
            self.colors = colors
            self.checkedEpoch = env.renderEpoch
        }

        func isCurrent(in env: UIRenderEnv) -> Bool {
            if checkedEpoch == env.renderEpoch { return true }
            guard dark == env.dark,
                  reducedMotion == env.reducedMotion,
                  colors.allSatisfy({ env.paletteColor($0.key) == $0.value.color }) else { return false }
            checkedEpoch = env.renderEpoch
            return true
        }
    }

    fileprivate static func buildBuiltin<State>(
        _ kind: BuiltinNodeKind, content: String = "", layers: [LuauTable], env: UIRenderEnv, templates: Templates,
        rich: LuauRich? = nil
    ) throws -> El<State> {
        let isText = kind == .text
        guard let style = layers.first, style.isFrozen else {
            return try applyProps(layers, to: kind.element(content: content), isText: isText, env: env, rich: rich)
        }
        let key = Templates.Key(table: ObjectIdentifier(style), kind: kind, stateType: ObjectIdentifier(State.self))
        var el: El<State>
        var state: ApplyPropState
        if let cached = templates[key] as? Template<State>, cached.isCurrent(in: env) {
            // A `ui.rich` node always finishes under its own spans, so it never takes the whole template.
            if layers.count == 1 && rich == nil {
                el = cached.finished
                if isText { el.plainText = content }
                return el
            }
            el = cached.under
            state = cached.props
        } else {
            // Store the style without this node's children, string, or handlers.
            el = kind.element(content: "")
            state = ApplyPropState(textStyle: env.baseTextStyle)
            let (finished, colors) = try env.recordPalette { () throws -> El<State>? in
                try decodeProps(style, el: &el, state: &state, isText: isText, env: env)
                guard state.canCache,
                      state.onPressVal == nil,
                      state.onMiddlePressVal == nil,
                      state.onDragVal == nil,
                      state.onLinkVal == nil,
                      state.onHoverVal == nil,
                      state.onScrollVal == nil else { return nil }
                var finished = el
                finalizeAppliedProps(&finished, state: state, isText: isText, env: env)
                return finished
            }
            if var finished {
                templates.insert(Template(table: style, under: el, props: state, finished: finished, env: env, colors: colors), for: key)
                if layers.count == 1 && rich == nil {
                    if isText { finished.plainText = content }
                    return finished
                }
            }
        }
        if isText { el.plainText = content }
        for own in layers.dropFirst() {
            try decodeProps(own, el: &el, state: &state, isText: isText, env: env)
        }
        finalizeAppliedProps(&el, state: state, isText: isText, env: env)
        if let rich {
            el = rich.apply(el, defaultColor: state.textColor ?? env.defaultTextColor)
        }
        return el
    }

    private static func decodeProps<State>(
        _ table: LuauTable,
        el: inout El<State>,
        state: inout ApplyPropState,
        isText: Bool,
        env: UIRenderEnv,
        skipKeys: Set<String> = [],
        allowHandlers: Bool = true,
        unknownPropNodeName: String? = nil
    ) throws {
        for key in table.hashOrder {
            guard case .string(let k) = key, let v = table.hash[key], !v.isNil, !skipKeys.contains(k) else { continue }
            if try applySizeProp(k, v, el: &el, state: &state) { continue }
            if try applySpacingLayoutProp(k, v, el: &el, state: &state, isText: isText) { continue }
            if try applyVisualProp(k, v, el: &el, state: &state, env: env) { continue }
            if try applyTextAndBehaviorProp(k, v, el: &el, state: &state, env: env, allowHandlers: allowHandlers) { continue }
            try unknownProp(env: env, node: unknownPropNodeName, name: k)
        }
    }

    @inline(never)
    fileprivate static func applyProps<State>(
        _ tables: [LuauTable],
        to element: El<State>,
        isText: Bool,
        env: UIRenderEnv,
        skipKeys: Set<String> = [],
        allowHandlers: Bool = true,
        unknownPropNodeName: String? = nil,
        forcedScrollY: Bool = false,
        forcedOnScroll: LuauValue? = nil,
        forcedKey: String? = nil,
        rich: LuauRich? = nil
    ) throws -> El<State> {
        var el = element
        var state = ApplyPropState(textStyle: env.baseTextStyle)
        for tbl in tables {
            try decodeProps(
                tbl,
                el: &el,
                state: &state,
                isText: isText,
                env: env,
                skipKeys: skipKeys,
                allowHandlers: allowHandlers,
                unknownPropNodeName: unknownPropNodeName
            )
        }
        if forcedScrollY {
            state.scrollY = true
        }
        if let forcedOnScroll {
            state.onScrollVal = forcedOnScroll
        }
        if let forcedKey {
            state.keyStr = forcedKey
        }
        finalizeAppliedProps(&el, state: state, isText: isText, env: env)
        if let rich {
            el = rich.apply(el, defaultColor: state.textColor ?? env.defaultTextColor)
        }
        return el
    }

    internal static func versionHash(_ val: LuauValue) throws -> UInt64 {
        var h = Hasher()
        switch readPropValue(val) {
        case .nil:
            h.combine(UInt8(0))
        case .bool(let b):
            h.combine(UInt8(1))
            h.combine(b)
        case .num(let n):
            h.combine(UInt8(2))
            h.combine(n.bitPattern)
        case .str(let s):
            h.combine(UInt8(3))
            h.combine(s.utf8.count)
            for byte in s.utf8 { h.combine(byte) }
        case let other:
            throw LuauRuntimeError(value: .string("a memo version must be nil, a boolean, a number or a string, got \(other.typeName)"))
        }
        return UInt64(bitPattern: Int64(h.finalize()))
    }

    fileprivate static func mixHash(_ a: UInt64, _ b: UInt64) -> UInt64 {
        var h = Hasher()
        h.combine(a)
        h.combine(b)
        return UInt64(bitPattern: Int64(h.finalize()))
    }

    /// Mixes `salt` with the render's appearance and reduced-motion flags so memos and virtual
    /// lists invalidate on any theme or motion switch without bumping shared script state
    /// (`ui/view.rs::mix_salt`).
    internal static func mixSalt(_ salt: UInt64, dark: Bool, reducedMotion: Bool) -> UInt64 {
        let flags: UInt64 = (reducedMotion ? 1 : 0) | ((dark ? 1 : 0) << 1)
        return mixHash(salt, flags)
    }
}
