import Rune

/// A top-level menu, with either a styled ghost button or a custom trigger.
public struct MenubarMenu<State> {
    fileprivate var title: String
    fileprivate var menu: Menu<State>
    fileprivate var customTrigger: El<State>?
    fileprivate var disabled = false
    fileprivate var helpText: String?
    fileprivate var name: String?
    fileprivate var accessKeyChar: Character?

    public init(_ label: String, menu: Menu<State>) {
        title = label
        self.menu = menu
    }

    public init(_ label: String, _ menu: Menu<State>) { self.init(label, menu: menu) }

    public static func placeholder(_ key: String, label: String) -> Self {
        Self(label, menu: Menu(key)).disabled()
    }

    private func with(_ update: (inout Self) -> Void) -> Self {
        var copy = self
        update(&copy)
        return copy
    }

    public func trigger(_ node: El<State>) -> Self { with { $0.customTrigger = node } }
    public func disabled(_ enabled: Bool = true) -> Self { with { $0.disabled = enabled } }
    public func help(_ text: String) -> Self { with { $0.helpText = kitNonblank(text) } }
    public func a11yLabel(_ text: String) -> Self { with { $0.name = kitNonblank(text) } }
    public func accessKey(_ key: Character) -> Self {
        with { $0.accessKeyChar = NativeMenuValidator.accessKey(key) }
    }

    fileprivate func button(_ kit: Kit, size: ControlSize, open: Bool, cues: Bool) -> El<State> {
        let node: El<State>
        if let custom = customTrigger ?? menu.triggerEl {
            node = helpText.map { custom.help($0) } ?? custom
        } else {
            var button = Button<State>(title).variant(.ghost)
                .controlSize(size).expanded(open).disabled(disabled)
            if cues, let key = accessKeyChar {
                let text = title
                button = button.labelWith { font, ink in
                    MenuAccessKey.label(text, key: key, show: true, font: font, ink: ink, truncate: false)
                }
            }
            if let helpText { button = button.help(helpText) }
            node = button.build(kit).key("\(menu.key)-button")
        }
        var trigger = Headless.MenuItem<State>(menu.key, name ?? title)
            .expanded(open).hasPopup(.menu).disabled(disabled).visual(node)
        if !disabled { trigger = trigger.controls("\(menu.key)-menu") }
        return trigger.buildMenuItemUnkeyed(active: false)
    }
}

/// A controlled in-window menu bar. Bind the current menu key with open
/// and onOpenChange. A nil key closes the menu.
public struct Menubar<State> {
    private let key: String
    private var title: String?
    private var slots: [MenubarMenu<State>] = []
    private var compact: El<State>?
    private var openKey: String?
    private var change: ((inout State, String?, inout Tx) -> Void)?
    private var gap: Float = 2
    private var controlSize: ControlSize = .regular
    private var nonBlocking = false
    private var dismissWheel = false
    private var activation = MenuAccessKey.defaultAltActivation
    private var cueOverride: Bool?
    private var returnTo: String?
    internal var shortcutEager: KeyHandler?
    internal var shortcutFallback: KeyHandler?

    public init(_ key: String) { self.key = key }

    private func with(_ update: (inout Self) -> Void) -> Self {
        var copy = self
        update(&copy)
        return copy
    }

    public func label(_ text: String) -> Self { with { $0.title = kitNonblank(text) } }
    /// Present one custom trigger for all top-level menus. Its key is preserved,
    /// and the shared popup anchor is the bar key followed by "-trigger".
    /// In a split build, pass the same configuration to the overlay builder.
    public func compactTrigger(_ trigger: El<State>) -> Self { with { $0.compact = trigger } }

    public func menu(_ slot: MenubarMenu<State>) -> Self { with { $0.slots.append(slot) } }
    public func menus(_ slots: [MenubarMenu<State>]) -> Self { with { $0.slots.append(contentsOf: slots) } }
    public func open(_ key: String?) -> Self { with { $0.openKey = key } }

    public func onOpenChange(_ action: @escaping (inout State, String?) -> Void) -> Self {
        onOpenChangeTx { state, key, _ in action(&state, key) }
    }
    public func onOpenChangeTx(_ action: @escaping (inout State, String?, inout Tx) -> Void) -> Self {
        with { $0.change = action }
    }

    public func gap(_ points: Float) -> Self { with { $0.gap = overlayNonNeg(points) } }
    public func controlSize(_ size: ControlSize) -> Self { with { $0.controlSize = size } }
    public func nonBlockingDismiss(_ enabled: Bool = true) -> Self { with { $0.nonBlocking = enabled } }
    public func wheelDismissOutside(_ enabled: Bool = true) -> Self { with { $0.dismissWheel = enabled } }
    public func altActivation(_ enabled: Bool = true) -> Self { with { $0.activation = enabled } }
    public func showAccessKeys(_ enabled: Bool = true) -> Self { with { $0.cueOverride = enabled } }

    /// A menu's own focus-return override takes precedence over the bar.
    /// A blank key restores the trigger as the default.
    public func focusReturn(_ key: String) -> Self { with { $0.returnTo = kitNonblank(key) } }

    /// Build the triggers inside a clipped title bar. Attach the corresponding
    /// overlay to the outer layer stack with the same menubar key.
    public func buildTriggers(kit: Kit) -> El<State> {
        triggers(kit: kit, plan: plan(overlay: false))
    }

    public func buildOverlay(kit: Kit, layer: inout [El<State>], cx: Cx<State>? = nil) {
        if openKey == nil {
            MenubarStore<State>.current.existing(key)?.sync(
                selected: nil, closers: [], returnTo: nil, overlay: true
            )
            return
        }
        overlay(kit: kit, layer: &layer, cx: cx, plan: plan(overlay: true))
    }

    public func build(kit: Kit, layer: inout [El<State>], cx: Cx<State>? = nil) -> El<State> {
        let plan = plan(overlay: true)
        let bar = triggers(kit: kit, plan: plan)
        overlay(kit: kit, layer: &layer, cx: cx, plan: plan)
        return bar
    }

    private func plan(overlay: Bool) -> MenubarPlan<State> {
        let compactAnchor = compact == nil ? nil : "\(key)-trigger"
        let enabled = slots.enumerated().compactMap { index, item in
            item.disabled ? nil : MenubarSlot(index, item, anchor: compactAnchor)
        }
        let active = enabled.firstIndex { $0.key == openKey }
        let selected = active.map { enabled[$0].index }
        var closers: [(inout State, inout Tx) -> Void] = []
        if let selected { collectOpenSubmenuClosers(slots[selected].menu.entries, out: &closers) }
        let shared = MenubarStore<State>.current.shared(key)
        let target = active.map { slots[enabled[$0].index].menu.focusReturnOverride ?? returnTo ?? enabled[$0].anchor }
        shared.sync(selected: selected, closers: closers, returnTo: target, overlay: overlay)
        let session = change.map { MenubarSession(key: key, slots: enabled, shared: shared, change: $0) }
        return MenubarPlan(enabled: enabled, active: active, closers: closers, session: session)
    }

    private func triggers(kit: Kit, plan: MenubarPlan<State>) -> El<State> {
        let enabled = plan.enabled
        let session = plan.session
        let cues = cueOverride ?? keyboardCuesVisible()
        var root = Headless.Listbox<State>(key).asMenubar().container(row().itemsCenter().gap(gap))
        if let title { root = root.label(title) }
        var bar = root.build()
        if let compact {
            let first = enabled.first
            let active = plan.active.map { enabled[$0] } ?? first
            var item = Headless.MenuItem<State>(key, "")
                .expanded(plan.active != nil).hasPopup(.menu).disabled(first == nil).visual(compact)
            if let active { item = item.controls(active.menu) }
            var trigger = item.buildMenuItemUnkeyed(active: false)
            if let first, let session {
                let target = slots[first.index].menu.focusReturnOverride ?? returnTo ?? first.anchor
                trigger = session.wire(trigger, slot: first, returnTo: target, compact: true)
            }
            bar = bar.child(row().key("\(key)-trigger").role("none").child(trigger))
        } else {
            var position = 0
            for (index, slot) in slots.enumerated() {
                let open = index == plan.selected
                var trigger = slot.button(kit, size: controlSize, open: open, cues: cues)
                if !slot.disabled {
                    if let session {
                        let info = enabled[position]
                        trigger = session.wire(trigger, slot: info,
                                               returnTo: slot.menu.focusReturnOverride ?? returnTo ?? info.anchor)
                    }
                    position += 1
                }
                bar = bar.child(row().key("\(slot.menu.key)-trigger").role("none").child(trigger))
            }
        }
        if activation, let session, !enabled.isEmpty {
            bar = bar.onMenuBarKey { state, event, tx in
                session.activate(&state, event, &tx, allowLoneAlt: true)
            }.onKey { state, event, tx in
                session.handleClosedKey(&state, event, &tx)
            }.onFocusWithinChange { _, within, tx in
                if !within, session.open == nil {
                    tx.setKeyboardCues(false)
                    tx.clearMenuReturnFocus()
                }
            }
        }

        if let shortcutEager { bar = bar.onMenuShortcutHandler(shortcutEager) }
        if let shortcutFallback { bar = bar.onMenuShortcutFallbackHandler(shortcutFallback) }
        return bar
    }

    private func overlay(kit: Kit, layer: inout [El<State>], cx: Cx<State>?, plan: MenubarPlan<State>) {
        guard let selected = plan.selected, let active = plan.active else { return }
        let slot = slots[selected]
        var menu = slot.menu
        let session = plan.session
        let anchor = plan.enabled[active].anchor
        let override = menu.focusReturnOverride ?? returnTo
        let target = override ?? anchor
        if menu.a11yLabelText == nil { menu = menu.label(slot.name ?? slot.title) }
        if menu.showAccessKeysOverride == nil, let cueOverride { menu = menu.showAccessKeys(cueOverride) }
        func shield(_ surface: El<State>) -> El<State> {
            surface.hit().onPress { _, tx in tx.liveOnly() }.focusable(false).preserveFocusOnPress()
        }
        var submenus: [El<State>] = []
        let surface = shield(menu.buildSurface(kit: kit, treeClosers: plan.closers, layer: &submenus, cx: cx))
        if let session, !nonBlocking {
            layer.append(session.scrim(anchor: anchor, returnTo: target, explicit: override != nil,
                                       dismissWheel: dismissWheel))
        }
        let anchored = PopoverAnchor.anchored(
            kit, surface, anchor: anchor, placement: menu.placementValue,
            gap: menu.gutterValue, window: cx?.viewport
        )
        var group: El<State> = el().key("\(key)-layer").role("none")
            .absolute(x: 0, y: 0).sizeFull().focusReturn(target)
            .child(anchored).children(submenus.map(shield))
        if let session {
            group = session.popup(group, active: active, returnTo: target,
                                  nonBlocking: nonBlocking, activation: activation)
        }
        layer.append(group)
    }
}

private struct MenubarPlan<State> {
    let enabled: [MenubarSlot]
    let active: Int?
    let closers: [(inout State, inout Tx) -> Void]
    let session: MenubarSession<State>?
    var selected: Int? { active.map { enabled[$0].index } }
}

/// A retained trigger can outlive the build that created its handlers.
/// The overlay updates the same session before the next input event.
private final class MenubarShared<State> {
    var open: Int?
    private(set) var returnTo: String?
    private var closers: [(inout State, inout Tx) -> Void] = []
    private var overlayCommit: UInt64?

    func sync(selected: Int?, closers: [(inout State, inout Tx) -> Void], returnTo: String?, overlay: Bool) {
        let commit = runtimeCommitGeneration()
        if !overlay && overlayCommit == commit { return }
        let replace = overlay || selected == nil || selected != open
        open = selected
        if replace || !closers.isEmpty { self.closers = closers }
        if replace || returnTo != nil { self.returnTo = returnTo }
        if overlay { overlayCommit = commit }
    }

    func closeAll(_ state: inout State, _ tx: inout Tx) {
        let current = closers
        closers = []
        for close in current { close(&state, &tx) }
    }

    func closeLast(_ state: inout State, _ tx: inout Tx) -> Bool {
        guard let close = closers.popLast() else { return false }
        close(&state, &tx)
        return true
    }
}

/// Hold weak references so a window with many bars keeps every live split
/// pair, without pinning closures from views which have disappeared.
private final class MenubarStore<State> {
    private struct Entry {
        weak var value: MenubarShared<State>?
    }

    private var bars: [String: Entry] = [:]
    private var pruneAt = 64

    static var current: MenubarStore<State> {
        runtimeSlot(MenubarStore.init, rest: { store, _ in store.prune() }).withValue { $0 }
    }

    func existing(_ key: String) -> MenubarShared<State>? { bars[key]?.value }

    func shared(_ key: String) -> MenubarShared<State> {
        if let shared = existing(key) { return shared }
        if bars.count >= pruneAt { prune() }
        let shared = MenubarShared<State>()
        bars[key] = Entry(value: shared)
        return shared
    }

    private func prune() {
        bars = bars.filter { $0.value.value != nil }
        pruneAt = max(64, bars.count * 2)
    }
}

/// Trigger handlers need a few keys, not a copy of every item in the menu.
private struct MenubarSlot {
    let index: Int
    let key: String
    let anchor: String
    let menu: String
    let accessKey: Character?
    let lastItem: String?

    init<State>(_ index: Int, _ slot: MenubarMenu<State>, anchor: String?) {
        self.index = index
        key = slot.menu.key
        self.anchor = anchor ?? "\(key)-trigger"
        menu = "\(key)-menu"
        accessKey = slot.accessKeyChar
        var last: String?
        for (i, entry) in slot.menu.entries.enumerated() {
            if case .item(let item) = entry, item.isEnabled {
                last = item.resolvedKey(key, index: i)
            }
        }
        lastItem = last
    }

    func focus(_ tx: inout Tx, ring: Bool, last: Bool = false) {
        if let lastItem {
            tx.focusWhenShown(last ? lastItem : menu, ring: ring)
        } else if ring || !tx.keyboardFocusOnly() {
            tx.focus(anchor, focusVisible: ring)
        } else {
            tx.blur()
        }
    }
}

/// Per-build bindings read the latest shared open state. A press and a
/// hover can both precede the next commit.
private final class MenubarSession<State> {
    let key: String
    let slots: [MenubarSlot]
    let shared: MenubarShared<State>
    var open: Int? {
        get { shared.open }
        set { shared.open = newValue }
    }
    let change: (inout State, String?, inout Tx) -> Void

    init(key: String, slots: [MenubarSlot], shared: MenubarShared<State>,
         change: @escaping (inout State, String?, inout Tx) -> Void) {
        self.key = key
        self.slots = slots
        self.shared = shared
        self.change = change
    }

    private func closeSubmenus(_ state: inout State, _ tx: inout Tx) {
        shared.closeAll(&state, &tx)
    }

    private func matching(_ key: Character, after index: Int?) -> MenubarSlot? {
        var first: MenubarSlot?
        var seen = false
        for slot in slots {
            guard let ch = slot.accessKey, MenuAccessKey.matches(ch, key) else { continue }
            if seen { return slot }
            if first == nil { first = slot }
            seen = index == slot.index
        }
        return first
    }

    func activate(_ state: inout State, _ event: KeyEvent, _ tx: inout Tx, allowLoneAlt: Bool) -> Bool {
        guard let first = slots.first else { return false }
        if (allowLoneAlt && MenuAccessKey.isLoneAltRelease(event)) || MenuAccessKey.isPlainF10(event) {
            guard !tx.keyRepeat() else { return true }
            if open != nil {
                open = nil
                closeSubmenus(&state, &tx)
                change(&state, nil, &tx)
                tx.setKeyboardCues(false)
                tx.restoreMenuReturnFocus()
            } else if tx.focusWithin(key) && tx.keyboardCuesLatched() {
                tx.setKeyboardCues(false)
                tx.restoreMenuReturnFocus()
            } else {
                if !tx.focusWithin(key) {
                    tx.saveMenuReturnFocus()
                    tx.focus(first.anchor, focusVisible: true)
                }
                tx.setKeyboardCues(true)
            }
            return true
        }
        guard MenuAccessKey.isAltChord(event, tx: tx),
              let ch = MenuAccessKey.character(event, base: tx.keyBase()),
              let slot = matching(ch, after: open) else { return false }
        guard !tx.keyRepeat() else { return true }
        if open == nil && !tx.focusWithin(key) { tx.saveMenuReturnFocus() }
        tx.setKeyboardCues(true)
        if open != slot.index {
            open = slot.index
            closeSubmenus(&state, &tx)
            change(&state, slot.key, &tx)
        }
        slot.focus(&tx, ring: true)
        return true
    }

    func handleClosedKey(_ state: inout State, _ event: KeyEvent, _ tx: inout Tx) -> Bool {
        guard open == nil else { return false }
        if event.key == .escape && event.mods == .none {
            if !tx.keyRepeat() {
                tx.setKeyboardCues(false)
                tx.restoreMenuReturnFocus()
            }
            return true
        }
        guard MenuAccessKey.isPlain(event, tx: tx),
              let ch = MenuAccessKey.character(event),
              let slot = matching(ch, after: nil) else { return false }
        guard !tx.keyRepeat() else { return true }
        tx.setKeyboardCues(true)
        open = slot.index
        change(&state, slot.key, &tx)
        slot.focus(&tx, ring: true)
        return true
    }

    func wire(
        _ node: El<State>, slot: MenubarSlot, returnTo: String, compact: Bool = false
    ) -> El<State> {
        let isOpen = open == slot.index
        var trigger = node.pressOnDown().preserveFocusOnPress().onPress { [self] state, tx in
            let ring = tx.byKeys
            if !ring {
                tx.setKeyboardCues(false)
                tx.clearMenuReturnFocus()
            }
            // The compact trigger toggles whichever menu is live, including
            // slot changes that arrived before the next commit.
            if compact ? open != nil : isOpen {
                guard open != nil else { tx.liveOnly(); return }
                open = nil
                closeSubmenus(&state, &tx)
                change(&state, nil, &tx)
                tx.returnFocus(shared.returnTo ?? returnTo, ring: ring)
            } else if open != slot.index {
                open = slot.index
                closeSubmenus(&state, &tx)
                change(&state, slot.key, &tx)
                slot.focus(&tx, ring: ring)
            } else {
                tx.liveOnly()
            }
        }
        if !compact {
            trigger = trigger.onHoverChange { [self] state, inside, tx in
                guard inside, open != nil, open != slot.index else { tx.liveOnly(); return }
                open = slot.index
                closeSubmenus(&state, &tx)
                change(&state, slot.key, &tx)
                slot.focus(&tx, ring: false)
            }
        }
        return trigger.onKey { [self] state, event, tx in
            guard event.mods == .none, compact ? open == nil : open != slot.index else { return false }
            switch event.key {
            case .enter, .arrowDown, .text(" "), .space, .arrowUp:
                open = slot.index
                closeSubmenus(&state, &tx)
                change(&state, slot.key, &tx)
                slot.focus(&tx, ring: true, last: event.key == .arrowUp)
                return true
            default:
                return false
            }
        }
    }

    private func dismiss(_ state: inout State, _ tx: inout Tx, explicit: Bool) {
        open = nil
        closeSubmenus(&state, &tx)
        change(&state, nil, &tx)
        tx.setKeyboardCues(false)
        tx.clearMenuReturnFocus()
        // A focusable control under a blocking scrim must not steal focus.
        // Explicit focus or blur in the application's callback still wins.
        if explicit, let target = shared.returnTo {
            tx.returnFocus(target, ring: false)
        } else if tx.keyboardFocusOnly() {
            tx.blur()
        }
    }

    private func escape(_ state: inout State, _ tx: inout Tx, anchor: String) {
        if !shared.closeLast(&state, &tx) {
            open = nil
            change(&state, nil, &tx)
            tx.returnFocus(anchor, ring: true)
        }
    }

    func scrim(anchor: String, returnTo: String, explicit: Bool, dismissWheel: Bool) -> El<State> {
        var node: El<State> = el().key("\(key)-scrim").role("none")
            .absolute(x: 0, y: 0).sizeFull().hoverPassesBelow().pressOnDown()
        if dismissWheel { node = node.wheelDismissBelow() }
        return node.onPress { [self] state, tx in
            guard let point = tx.pressPoint() else { dismiss(&state, &tx, explicit: explicit); return }
            tx.elementsAtIn(key, x: point.windowX, y: point.windowY) {
                [self] (state: inout State, stack: [Picked], tx: inout Tx) in
                for hit in stack {
                    guard let slot = slots.first(where: { $0.anchor == hit.key }) else { continue }
                    open = slot.anchor == anchor ? nil : slot.index
                    closeSubmenus(&state, &tx)
                    if slot.anchor == anchor {
                        change(&state, nil, &tx)
                        tx.returnFocus(returnTo, ring: false)
                    } else {
                        change(&state, slot.key, &tx)
                        slot.focus(&tx, ring: false)
                    }
                    return
                }
                dismiss(&state, &tx, explicit: explicit)
            }
        }.onSecondaryPress { [self] state, _, tx in
            dismiss(&state, &tx, explicit: explicit)
        }.onMiddlePress { [self] state, tx in
            dismiss(&state, &tx, explicit: explicit)
        }
    }

    func popup(
        _ group: El<State>, active: Int, returnTo: String, nonBlocking: Bool, activation: Bool
    ) -> El<State> {
        let anchor = returnTo
        let layer = "\(key)-layer"
        let popup = group.onEscape { [self] state, tx in
            escape(&state, &tx, anchor: anchor)
        }.keyLayer { [self] state, event, tx in
            if activation && activate(&state, event, &tx, allowLoneAlt: false) { return true }
            guard event.mods == .none else { return false }
            if event.key == .escape {
                if !tx.keyRepeat() { escape(&state, &tx, anchor: anchor) }
                return true
            }
            let forward: Key = tx.keyDirection() == .rtl ? .arrowLeft : .arrowRight
            if event.key == .arrowLeft || event.key == .arrowRight {
                guard slots.count > 1 else { return true }
                var roving = RovingFocus.horizontal().wrap(true).active(active)
                if let next = roving.step(event.key == forward ? .down : .up, len: slots.count,
                                          isDisabled: { _ in false }) {
                    let target = slots[next]
                    open = target.index
                    closeSubmenus(&state, &tx)
                    change(&state, target.key, &tx)
                    target.focus(&tx, ring: true)
                }
                return true
            }
            if (event.key == .arrowDown || event.key == .arrowUp) && !tx.focusWithin(layer) {
                slots[active].focus(&tx, ring: true, last: event.key == .arrowUp)
                return true
            }
            return false
        }
        guard nonBlocking else { return popup }
        let anchors = Set(slots.map(\.anchor))
        return popup.onAnyPress { [self] _, _, point, tx in
            tx.elementsAt(point.windowX, point.windowY) { [self] (state: inout State, stack: [Picked], tx: inout Tx) in
                let inside = stack.contains { hit in
                    if let key = hit.key, anchors.contains(key) { return true }
                    return hit.key != layer && hit.path.split(separator: "/").contains {
                        $0 == layer || $0 == "@" + layer
                    }
                }
                if !inside {
                    open = nil
                    closeSubmenus(&state, &tx)
                    change(&state, nil, &tx)
                    tx.setKeyboardCues(false)
                    tx.clearMenuReturnFocus()
                }
            }
        }
    }
}
