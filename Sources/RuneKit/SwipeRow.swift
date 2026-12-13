#if !RuneKitCoreOnly || RuneKitSwipeRow
import Rune
import RuneMotion

public enum SwipeActionTone: Hashable, Sendable {
    case neutral, accent, info, success, warning, danger

    fileprivate func colors(_ k: Kit) -> (Color, Color) {
        switch self {
        case .neutral: (k.c.bgButtonNeutral, k.c.textBase)
        case .accent: (k.c.bgAccent, k.c.submitFg)
        case .info: (k.c.info.bg, k.c.info.fg)
        case .success: (k.c.success.bg, k.c.success.fg)
        case .warning: (k.c.warning.bg, k.c.warning.fg)
        case .danger: (k.c.danger.bg, k.c.danger.fg)
        }
    }
}

public struct SwipeAction {
    public let id: String
    public let label: String
    public private(set) var iconRef: SVGIcon?
    public private(set) var actionTone: SwipeActionTone = .neutral
    public private(set) var shortcutRef: String?
    public private(set) var isDisabled = false
    public var isEnabled: Bool { !isDisabled }
    fileprivate var handler: TxHandler?
    fileprivate var menuHandler: TxHandler?

    public init(_ id: String, _ label: String) {
        self.id = id
        self.label = label
    }

    public init(_ id: String, label: String) { self.init(id, label) }

    private func with(_ update: (inout Self) -> Void) -> Self {
        var copy = self
        update(&copy)
        return copy
    }

    public func icon(_ icon: SVGIcon) -> Self { with { $0.iconRef = icon } }
    public func tone(_ tone: SwipeActionTone) -> Self { with { $0.actionTone = tone } }
    public func danger() -> Self { tone(.danger) }
    public func shortcut(_ text: String) -> Self { with { $0.shortcutRef = kitNonblank(text) } }
    public func disabled(_ disabled: Bool = true) -> Self { with { $0.isDisabled = disabled } }

    public func onTrigger<State>(_ handler: @escaping (inout State) -> Void) -> Self {
        onTriggerTx { (state: inout State, _: inout Tx) in handler(&state) }
    }

    public func onTriggerTx<State>(_ handler: @escaping (inout State, inout Tx) -> Void) -> Self {
        with {
            $0.handler = TxHandler.tryNew(handler)
            $0.menuHandler = $0.handler
        }
    }

    /// A prebuilt row handler can refer to a secondary mounted state slot.
    /// The companion menu runs only handlers registered for typed app state.
    public func onTriggerHandler(_ handler: TxHandler) -> Self {
        with {
            $0.handler = handler
            $0.menuHandler = nil
        }
    }

    fileprivate func menuItem<State, ID: Equatable>(_ lens: Headless.Lens<SwipeState<ID>>) -> MenuItem<State> {
        var item = MenuItem<State>(label).key(id).danger(actionTone == .danger).disabled(isDisabled)
        if let iconRef { item = item.icon(iconRef) }
        if let shortcutRef { item = item.shortcut(shortcutRef) }
        guard isEnabled else { return item }
        return item.onSelectTx { [menuHandler] state, tx in
            lens.update(&state) { $0.closeContextMenu() }
            menuHandler?.call(&state, &tx)
        }
    }

    fileprivate func closing<ID: Equatable>(_ id: ID, _ lens: Headless.Lens<SwipeState<ID>>?) -> TxHandler {
        TxHandler.fromErased { [handler] state, tx in
            lens?.call(&state) { $0.closeRow(id) }
            handler?.call(&state, &tx)
        }
    }
}

public struct SwipeActions {
    public var leading: [SwipeAction]
    public var trailing: [SwipeAction]
    public var isEmpty: Bool { leading.isEmpty && trailing.isEmpty }

    public init(leading: [SwipeAction] = [], trailing: [SwipeAction] = []) {
        self.leading = leading
        self.trailing = trailing
    }

    public func leading(_ action: SwipeAction) -> Self {
        var copy = self
        copy.leading.append(action)
        return copy
    }

    public func trailing(_ action: SwipeAction) -> Self {
        var copy = self
        copy.trailing.append(action)
        return copy
    }
}

private final class LiveSwipeSlot: KitGestureSlot {
    let offset = Live(Vec2.zero)
    var rect: [Float] = [0, 0, 0, 0]
    var dragging = false

    func rest(_ x: Float, reduced: Bool) {
        dragging = false
        if reduced { offset.snap(Vec2(x, 0)) }
        else { offset.set(Vec2(x, 0)) }
    }
}

/// A touch-only swipe surface. Share a single SwipeState among the rows of
/// a list and let the child handle its own ordinary presses.
public struct SwipeRow<State, ID: Equatable> {
    private let key: String
    private let id: ID
    private let state: SwipeState<ID>
    private let child: El<State>
    private var actions = SwipeActions()
    private var leadingFull: Bool?
    private var trailingFull: Bool?
    private var width: Float?
    private var direction: Direction = .ltr
    private var reduced = false
    private var label: String?
    private var role: String?
    private var fill: Color?
    private var context = true
    private var spring: Spring?
    private var lens: Headless.Lens<SwipeState<ID>>?

    public init(_ key: String, id: ID, state: SwipeState<ID>, child: El<State>) {
        self.key = key
        self.id = id
        self.state = state
        self.child = child
    }

    public init(_ key: String, _ id: ID, _ state: SwipeState<ID>, _ child: El<State>) {
        self.init(key, id: id, state: state, child: child)
    }

    private func with(_ update: (inout Self) -> Void) -> Self {
        var copy = self
        update(&copy)
        return copy
    }

    public func withCx(_ cx: Cx<State>) -> Self { reducedMotion(cx.isReducedMotion()) }

    public func actions(_ actions: SwipeActions) -> Self {
        with {
            $0.actions.leading += actions.leading
            $0.actions.trailing += actions.trailing
        }
    }

    public func leading(_ action: SwipeAction) -> Self { with { $0.actions.leading.append(action) } }
    public func trailing(_ action: SwipeAction) -> Self { with { $0.actions.trailing.append(action) } }
    public func leadingActions(_ items: some Sequence<SwipeAction>) -> Self {
        with { $0.actions.leading.append(contentsOf: items) }
    }
    public func trailingActions(_ items: some Sequence<SwipeAction>) -> Self {
        with { $0.actions.trailing.append(contentsOf: items) }
    }
    public func leadingFullSwipe(_ enabled: Bool) -> Self { with { $0.leadingFull = enabled } }
    public func trailingFullSwipe(_ enabled: Bool) -> Self { with { $0.trailingFull = enabled } }
    public func actionWidth(_ width: Float) -> Self {
        guard width.isFinite && width > 0 else { return self }
        return with { $0.width = width }
    }
    public func direction(_ direction: Direction) -> Self { with { $0.direction = direction } }
    public func reducedMotion(_ reduced: Bool = true) -> Self { with { $0.reduced = reduced } }
    public func label(_ label: String) -> Self { with { $0.label = kitNonblank(label) } }
    public func role(_ role: String) -> Self { with { $0.role = role } }
    public func surfaceFill(_ fill: Color) -> Self { with { $0.fill = fill } }
    public func contextMenu(_ enabled: Bool) -> Self { with { $0.context = enabled } }
    public func motion(_ spring: Spring) -> Self { with { $0.spring = spring } }
    public func bind(_ path: WritableKeyPath<State, SwipeState<ID>>) -> Self { bind(Headless.Lens(path)) }
    public func bind(_ lens: Headless.Lens<SwipeState<ID>>) -> Self { with { $0.lens = lens } }
    public func bind(get: @escaping (State) -> SwipeState<ID>, set: @escaping (inout State, SwipeState<ID>) -> Void) -> Self {
        bind(.init(get: get, set: set))
    }

    public func build(kit k: Kit) -> El<State> {
        let rtl = direction == .rtl
        let reduced = reduced || state.reducedMotion
        let cfg = state.config
        let width = width ?? cfg.actionWidth
        let openSide = state.isOpen(id) ? state.openRow?.side : nil
        let animation: Anim<Float> = reduced ? .instant : .spring(spring ?? k.motion.control)
        let slot = LiveSwipeSlot.current(key, retainedLimit: 256)
        if !state.isDragging(id) { slot.rest(state.physicalOffsetFor(id, rtl: rtl), reduced: reduced) }

        var root: El<State> = el().key(key).wFull().minW(0).clipSoft(0)
        if let role { root = root.role(role) }
        if let label { root = root.label(label) }
        root = root.onLayoutAny { rect, tx in
            // Newly mounted overscan rows only update the gesture hit rectangle.
            slot.rect = rect
            tx.liveOnly()
        }
        for action in actions.leading + actions.trailing where action.isEnabled {
            root = root.a11yActionHandler(action.id, label: action.label, action.closing(id, lens))
        }
        if !actions.leading.isEmpty {
            root = root.child(tray(k, .leading, width: width, pinLeft: !rtl, visible: openSide == .leading))
        }
        if !actions.trailing.isEmpty {
            root = root.child(tray(k, .trailing, width: width, pinLeft: rtl, visible: openSide == .trailing))
        }

        var content: El<State> = el().key(swipeContentKey(key)).wFull().minW(0)
            .bg(fill ?? k.c.bgBase).liveOffset(slot.offset.smoothWith(animation)).child(child)
        if !actions.isEmpty, let lens {
            let leading = actions.leading.first.flatMap { $0.isEnabled ? $0 : nil }
            let trailing = actions.trailing.first.flatMap { $0.isEnabled ? $0 : nil }
            let interaction = SwipeInteraction<State, ID>(
                slot: slot, lens: lens, id: id, rtl: rtl, reduced: reduced,
                leadingWidth: Float(actions.leading.count) * width,
                trailingWidth: Float(actions.trailing.count) * width,
                leadingFull: (leadingFull ?? cfg.leadingFullSwipe) && leading != nil,
                trailingFull: (trailingFull ?? cfg.trailingFullSwipe) && trailing != nil,
                leadingCommit: leading?.handler, trailingCommit: trailing?.handler)
            content = content.touchDragAxis(true).claimsDragAxis(true).dragThreshold(.infinity)
                .onDrag(interaction.drag)
            if context {
                content = content.onSecondaryPressLocal(interaction.contextPress)
                root = root.onKey(interaction.key)
            }
        }
        return root.child(content)
    }

    private func tray(_ k: Kit, _ side: SwipeSide, width: Float, pinLeft: Bool, visible: Bool) -> El<State> {
        let items = side == .leading ? actions.leading : actions.trailing
        let name = side == .leading ? "leading" : "trailing"
        var tray: El<State> = row().key("\(key)-\(name)-tray").hFull()
            .pin(top: 0, right: pinLeft ? nil : 0, bottom: 0, left: pinLeft ? 0 : nil)
        for action in items {
            let (bg, fg) = action.actionTone.colors(k)
            var inner: El<State> = col().center().gap(2).px(6)
            if let image = action.iconRef {
                inner = inner.child(icon(image, size: k.textSize(16)).color(fg).a11yHidden())
            }
            inner = inner.child(text(action.label).font(k.ty.smallMedium).color(fg).truncate())
            var button: El<State> = el().key(swipeActionKey(key, action.id))
                .w(width).hFull().center().bg(bg).role(.button).label(action.label)
                .focusable(visible && action.isEnabled).disabled(action.isDisabled).child(inner)
            if visible && action.isEnabled { button = button.onPress(action.closing(id, lens)) }
            tray = tray.child(button)
        }
        return visible ? tray : tray.a11yHidden()
    }
}

private struct SwipeInteraction<State, ID: Equatable> {
    let slot: LiveSwipeSlot
    let lens: Headless.Lens<SwipeState<ID>>
    let id: ID
    let rtl: Bool
    let reduced: Bool
    let leadingWidth: Float
    let trailingWidth: Float
    let leadingFull: Bool
    let trailingFull: Bool
    let leadingCommit: TxHandler?
    let trailingCommit: TxHandler?

    func drag(_ state: inout State, _ drag: Drag, _ tx: inout Tx) {
        guard drag.touch else { tx.liveOnly(); return }
        let rowRTL = rtl || drag.direction == .rtl
        let rowWidth = slot.rect[2] > 0 ? slot.rect[2] : max(0, drag.size.x)
        let bounds = SwipeRowBounds(rowWidth: rowWidth,
                                    leadingWidth: min(rowWidth, leadingWidth),
                                    trailingWidth: min(rowWidth, trailingWidth),
                                    leadingFullSwipe: leadingFull && rowWidth > 0,
                                    trailingFullSwipe: trailingFull && rowWidth > 0)
        let dx = rowRTL ? -drag.delta.x : drag.delta.x
        let now = tx.clock
        var committed: SwipeSide?
        lens.update(&state) { swipe in
            switch drag.phase {
            case .down:
                let effects = swipe.step(.dragStart(id: id, bounds: bounds, now: now))
                slot.dragging = true
                slot.offset.snap(Vec2(swipe.physicalOffsetFor(id, rtl: rowRTL), 0))
                if effects.isEmpty { tx.liveOnly() }
            case .move:
                guard swipe.isDragging(id) else { tx.liveOnly(); return }
                for effect in swipe.step(.dragMove(id: id, logicalDX: dx, bounds: bounds, now: now)) {
                    if case .fullSwipeArmed = effect { tx.haptic(.impact(.medium)) }
                }
                slot.offset.snap(Vec2(swipe.physicalOffsetFor(id, rtl: rowRTL), 0))
                tx.liveOnly()
            case .up:
                if drag.isCancelled {
                    swipe.step(.dragCancel(id: id))
                } else {
                    for effect in swipe.step(.dragEnd(id: id, logicalDX: dx, bounds: bounds, now: now)) {
                        switch effect {
                        case .fullSwipeArmed: tx.haptic(.impact(.medium))
                        case .committed(_, let side): committed = side
                        default: break
                        }
                    }
                }
                slot.rest(swipe.physicalOffsetFor(id, rtl: rowRTL), reduced: reduced)
            }
        }
        if let committed {
            let handler = committed == .leading ? leadingCommit : trailingCommit
            handler?.call(&state, &tx)
        }
    }

    func contextPress(_ state: inout State, _ press: PointerPress, _ tx: inout Tx) {
        lens.update(&state) { $0.openContextMenu(id: id, point: press.window) }
    }

    func key(_ state: inout State, _ event: KeyEvent, _ tx: inout Tx) -> Bool {
        let mods = event.mods
        let plain = !mods.cmd && !mods.ctrl && !mods.alt
        if plain && ((event.key == .contextMenu && !mods.shift) || (event.key == .f(10) && mods.shift)) {
            let r = slot.rect
            let point = Vec2(r[0] + min(48, r[2] * 0.5), r[1] + r[3] * 0.5)
            lens.update(&state) { $0.openContextMenu(id: id, point: point) }
            return true
        }
        if event.key == .escape && lens.value(state).isOpen(id) {
            lens.update(&state) { $0.closeRow(id) }
            return true
        }
        return false
    }
}

/// Place once beside the list so the menu survives virtualization of the row.
public func swipeContextMenu<ID: Equatable, State>(
    _ key: String, state: SwipeState<ID>, lens: Headless.Lens<SwipeState<ID>>,
    actionsFor: (ID) -> SwipeActions, kit k: Kit, layer: inout [El<State>]
) {
    guard let anchor = state.contextMenu else { return }
    let actions = actionsFor(anchor.id)
    guard !actions.isEmpty else { return }
    var menu = Menu<State>(swipeMenuKey(key)).open(true).at(anchor.point.x, anchor.point.y)
        .onClose { state in lens.update(&state) { $0.closeContextMenu() } }
    for item in actions.leading { menu = menu.item(item.menuItem(lens)) }
    if !actions.leading.isEmpty && !actions.trailing.isEmpty { menu = menu.separator() }
    for item in actions.trailing { menu = menu.item(item.menuItem(lens)) }
    menu.buildOverlay(kit: k, layer: &layer)
}

public func swipeContextMenu<ID: Equatable, State>(
    _ key: String, state: SwipeState<ID>, lens: WritableKeyPath<State, SwipeState<ID>>,
    actionsFor: (ID) -> SwipeActions, kit k: Kit, layer: inout [El<State>]
) {
    swipeContextMenu(key, state: state, lens: .init(lens), actionsFor: actionsFor, kit: k, layer: &layer)
}
#endif
