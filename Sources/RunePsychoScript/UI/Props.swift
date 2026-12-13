// rune-psychoscript/src/ui/props.rs
import Rune

extension ScriptProp {
    var isEvent: Bool {
        switch self {
        case .onPress, .onHover, .onMiddlePress, .onDrag, .onLink, .onScroll: true
        default: false
        }
    }
}

/// Properties like padding, borders, motion and selection have to combine
/// across the base style and its overrides before they can be applied.
struct ScriptProps {
    private enum Clip { case none, soft, rounded(Float) }
    var key: String?
    var events = [ScriptProp: Handler]()
    var scrollX = false
    var scrollY = false
    var disabled = false
    var color: Color?
    var cacheable = true
    private var text: TextStyle
    private var role: String?
    private var pad: Float?
    private var sides: UInt8 = 0
    private var center = false
    private var radius: Float?
    private var corners: Corners?
    private var selected = false
    private var menuTrigger = false
    private var truncate = false
    private var fadeOut = false
    private var singleLine = false
    private var wrap = false
    private var selectable = false
    private var maxLines: Int?
    private var textAlign: TextAlign?
    private var borderWidth: Float?
    private var border: Color?
    private var outlineWidth: Float?
    private var outline: Color?
    private var raise = false
    private var clip: Clip = .none
    private var stickBottom = false
    private var matchedCrop = false
    private var layout = false
    private var enter: ScriptPresence?
    private var exit: ScriptPresence?
    private var gradient = ScriptGradient()

    init(_ env: ScriptEnvironment) { text = env.text }

    mutating func decode<State>(_ atom: ScriptProp, _ raw: Val, on e: inout El<State>,
                                frame: UIFrame<State>, isText: Bool = false) throws {
        guard !raw.isNullish else { return }
        let ctx = frame.ctx, env = frame.env
        let value = ScriptValue(ctx, atom.rawValue, raw)
        switch atom {
        case .key:
            guard let s = ctx.stringOrNumber(raw) else { throw value.expected("a string") }
            key = s
        case .w, .h: e = try value.size(e, horizontal: atom == .w)
        case .minW: e = try e.minW(value.number())
        case .minH: e = try e.minH(value.number())
        case .maxW: e = try e.maxW(value.number())
        case .maxH: e = try e.maxH(value.number())
        case .grow: e = try e.grow(value.number())
        case .shrink: if try value.flag() { e = e.shrink() }
        case .pad: pad = try value.number()
        case .pt: e = try e.pt(value.number()); sides |= 1
        case .pr: e = try e.pr(value.number()); sides |= 2
        case .pb: e = try e.pb(value.number()); sides |= 4
        case .pl: e = try e.pl(value.number()); sides |= 8
        case .px: e = try e.px(value.number()); sides |= 10
        case .py: e = try e.py(value.number()); sides |= 5
        case .m: e = try e.m(value.number())
        case .mx: e = try e.mx(value.number())
        case .my: e = try e.my(value.number())
        case .mt: e = try e.mt(value.number())
        case .mr: e = try e.mr(value.number())
        case .mb: e = try e.mb(value.number())
        case .ml: e = try e.ml(value.number())
        case .opacity: e = try e.opacity(value.number())
        case .role:
            let role = try value.string()
            guard let name = AccessibilityRoleRules.internRole(role) else {
                throw JsError.runtime("unknown role \(role)")
            }
            self.role = name
        case .label: e = try e.label(value.string())
        case .help: e = try e.help(value.string())
        case .gap: e = try e.gap(value.number())
        case .align:
            switch ctx.asStr(raw) {
            case "start": e = e.itemsStart()
            case "center": e = e.itemsCenter()
            case "end": e = e.itemsEnd()
            case "stretch": e = e.itemsStretch()
            default: throw value.expected("start, center, end or stretch")
            }
        case .justify:
            switch ctx.asStr(raw) {
            case "start": e = e.justifyStart()
            case "center": e = e.justifyCenter()
            case "end": e = e.justifyEnd()
            case "between": e = e.justifyBetween()
            default: throw value.expected("start, center, end or between")
            }
        case .center: center = try value.flag()
        case .wrap:
            if isText { wrap = try value.flag() }
            else if try value.flag() { e = e.flexWrap() }
        case .fill: e = try e.bg(value.color(env))
        case .hover: e = try e.hover(value.color(env))
        case .press: e = try e.press(value.color(env))
        case .border: border = try value.color(env)
        case .borderWidth: borderWidth = try value.number()
        case .radius:
            let r = try value.number()
            radius = r
            e = e.rounded(r)
        case .clip:
            if let b = raw.asBool { clip = b ? .soft : .none }
            else if let n = raw.asF64 {
                guard n >= 0, Float(n).isFinite else {
                    throw JsError.runtime("clip radius must be a non-negative finite number, got \(scriptNumber(n))")
                }
                clip = .rounded(Float(n))
            } else { throw value.expected("a boolean or number") }
        case .scrollX: if try value.flag() { scrollX = true }
        case .scrollY: if try value.flag() { scrollY = true }
        case .stickBottom: stickBottom = try value.flag()
        case .color: color = try value.color(env)
        case .size: text.size = try value.number()
        case .weight: text.weight = try value.weight(env.weights)
        case .lineHeight: text = try text.lh(value.number())
        case .tracking: text = try text.letterSpacing(value.number())
        case .mono: if try value.flag() { text = text.mono() }
        case .tabular: if try value.flag() { text = text.features("'tnum' 1") }
        case .noWrap: if try value.flag() { wrap = false; singleLine = true }
        case .truncate: truncate = try value.flag()
        case .selectable: selectable = try value.flag()
        case .textAlign:
            switch ctx.asStr(raw) {
            case "start": textAlign = .leading
            case "center": textAlign = .center
            case "end": textAlign = .trailing
            default: throw value.expected("start, center or end")
            }
        case .hoverGroup: if try value.flag() { e = e.hoverGroup() }
        case .hoverGroupColor: e = try e.groupColor(value.color(env))
        case .hoverTransition:
            if let anim = try value.hoverAnimation() { e = e.hoverMotion(anim, anim) }
        case .revealOnHover: if try value.flag() { e = e.groupOpacity(0, 1) }
        case .corners:
            guard ctx.isArray(raw) else { throw value.expected("an object or array") }
            func corner(_ index: Int) throws -> Float {
                try value.component(ctx.tryArrayGet(raw, index)) ?? 0
            }
            corners = try Corners(corner(0), corner(1), corner(2), corner(3))
        case .pin:
            guard ctx.isPlainObject(raw) else { throw value.expected("an object or array") }
            func edge(_ name: String) throws -> Float? { try value.component(ctx.objGetStr(raw, name)) }
            e = try e.pin(top: edge("top"), right: edge("right"), bottom: edge("bottom"), left: edge("left"))
        case .shadow:
            guard let s = ctx.asStr(raw) else { throw value.expected("an elevation name") }
            cacheable = false
            if let shadows = env.shadows?(s, env.dark) { e = e.shadows(shadows) }
        case .selected: selected = try value.flag()
        case .disabled: disabled = try value.flag()
        case .menuTrigger: menuTrigger = try value.flag()
        case .focusable: if try value.flag() { e = e.focusable() }
        case .helpOpen: if try value.flag() { e = e.helpOpen(true) }
        case .helpSide:
            if let s = ctx.asStr(raw), let side = Side(rawValue: s), side != .bottom { e = e.helpSide(side) }
        case .fadeOut: fadeOut = try value.flag()
        case .dir:
            switch try value.string() {
            case "ltr": e = e.dir(.ltr)
            case "rtl": e = e.dir(.rtl)
            case "auto": e = e.dir(.auto)
            case let s: throw JsError.runtime("unknown dir \(s)")
            }
        case .cursor: e = try e.cursor(value.cursor())
        case .maxLines: maxLines = try value.integer()
        case .matched:
            let s = try value.string()
            guard !s.isEmpty else { throw JsError.runtime("matched must be a non-empty string") }
            e = e.matched(s)
        case .matchedCrop: matchedCrop = try value.flag()
        case .scale: e = try e.scale(value.number(nonNegative: true))
        case .pressScale: e = try e.pressScale(value.number(positive: true))
        case .rotate: e = try e.rotate(value.number() * .pi / 180)
        case .origin:
            let p = try value.pair(default: 0.5)
            e = e.origin(p.x, p.y)
        case .offset, .pressOffset:
            let p = try value.pair(default: 0)
            e = atom == .offset ? e.offset(p.x, p.y) : e.pressOffset(p.x, p.y)
        case .outline: outline = try value.color(env)
        case .outlineWidth: outlineWidth = try value.number(nonNegative: true)
        case .raise: raise = try value.flag()
        case .cols: e = try e.equalColumns(value.integer(positive: true))
        case .aspect: e = try e.aspectRatio(value.number(positive: true))
        case .enter: enter = try .parse(value.string(), exit: false)
        case .exit: exit = try .parse(value.string(), exit: true)
        case .layout: layout = try value.flag()
        case .dragAxis:
            guard let s = ctx.asStr(raw), s == "x" || s == "y" else {
                let bad = ctx.asStr(raw).map { String(reflecting: $0) } ?? value.kind
                throw JsError.runtime("dragAxis must be \"x\" or \"y\", got \(bad)")
            }
            e = e.touchDragAxis(s == "x")
        case .bounce: if let s = try value.bounce() { e = e.scaleMotion(s) }
        case .loop: e = try e.looping(value.loop())
        case .gradient: try gradient.read(value, env)
        case .angle: gradient.angle = try value.number()
        case .radial: gradient.radial = try value.number(positive: true)
        case .cx: gradient.center.x = try value.number()
        case .cy: gradient.center.y = try value.number()
        case .onPress, .onHover, .onMiddlePress, .onDrag, .onLink, .onScroll:
            guard let handler = frame.handler(raw) else { throw value.expected("a function") }
            events[atom] = handler
        case .count, .estimatedRowHeight, .version, .renderRow, .rowKey, .rowVersions,
             .onVisibleRows, .scrollToIndex:
            try env.unknown(atom.rawValue)
        }
    }

    func finish<State>(_ base: El<State>, _ env: ScriptEnvironment, isText: Bool = false) -> El<State> {
        var e = base
        let key = self.key
        if !disabled {
            if let handler = events[.onPress] {
                e = Press(handler: handler, key: key).attach(e)
                if menuTrigger { e = e.pressOnDown() }
            }
            if let h = events[.onMiddlePress] {
                e = e.onMiddlePress { state, tx in h.send(&state, &tx, "middle-press", key) }
            }
            if let h = events[.onDrag] { e = h.drag(e, key) }
            if let h = events[.onLink] {
                e = e.onLink { state, href, tx in h.send(&state, &tx, "link", key, ["href": .string(href)]) }
            }
        }
        if let h = events[.onHover] { e = h.hover(e, key) }
        if let pad {
            if sides == 0 { e = e.p(pad) }
            else {
                if sides & 1 == 0 { e = e.pt(pad) }
                if sides & 2 == 0 { e = e.pr(pad) }
                if sides & 4 == 0 { e = e.pb(pad) }
                if sides & 8 == 0 { e = e.pl(pad) }
            }
        }
        if let role { e = e.role(role) }
        if center { e = e.center() }
        if let c = corners { e = e.corners(c.topLeft, c.topRight, c.bottomRight, c.bottomLeft) }
        if selected {
            if let c = env.lookup("selected") { e = e.bg(c) }
            e = e.focusSelected()
        }
        if disabled { e = e.disabled() }
        if isText {
            e = e.font(text).color(color ?? env.textColor)
            if truncate { e = e.truncate() }
            if fadeOut { e = e.truncateFade() }
            if singleLine { e = e.singleLine() }
            if wrap { e = e.wrapText() }
            if let maxLines { e = e.maxLines(maxLines) }
            if selectable { e = e.selectable(true) }
            if let textAlign { e = e.textAlign(textAlign) }
        } else if let color { e = e.color(color) }
        if matchedCrop { e = e.matchedCrop() }
        if borderWidth != nil || border != nil {
            e = e.border(borderWidth ?? 1, border ?? env.lookup("separator") ?? .transparent)
        }
        if outlineWidth != nil || outline != nil {
            e = e.outline(width: outlineWidth ?? 1, offset: 0, color: outline ?? env.lookup("separator") ?? .transparent)
        }
        e = gradient.apply(e)
        if raise { e = e.raise() }
        e = ScriptPresence.apply(e, enter: enter, exit: exit, reduced: env.reducedMotion)
        if layout && !env.reducedMotion { e = e.animateLayout() }
        switch clip {
        case .none: break
        case .rounded(let r): e = e.clipRounded(r)
        case .soft:
            if let c = corners {
                if max(c.topLeft, c.topRight, c.bottomRight, c.bottomLeft) > 0 { e = e.clipCorners(c) }
                else { e = e.clipSoft(0) }
            } else if let radius, radius > 0 { e = e.clipRounded(radius) }
            else { e = e.clipSoft(0) }
        }
        if scrollX && scrollY { e = e.scrollXY() }
        else if scrollX { e = e.scrollX() }
        else if scrollY { e = e.scroll(stickBottom: stickBottom) }
        if scrollX || scrollY, let h = events[.onScroll] { e = h.scroll(e, key) }
        if let key { e = e.key(key) }
        return e
    }
}
