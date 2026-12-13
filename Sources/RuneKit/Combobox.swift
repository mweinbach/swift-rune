import Foundation
import Rune

public struct Combobox<State> {
    private let key: String
    private let get: (State) -> ComboboxState
    private let update: (inout State, (inout ComboboxState) -> Void) -> Void
    private let options: [ComboboxItem]
    private var chooseHandler: ((inout State, String, inout Tx) -> Void)?
    private var currentID: String?
    private var selection = ComboboxSelection()
    private var removeHandler: ((inout State, String, inout Tx) -> Void)?
    private var explicitLabel: String?
    private var searchChange: ((inout State, String, inout Tx) -> Void)?
    private var filterMode: ComboboxFilter = .builtIn
    private var fillsParent = false
    private var menu = MenuWidth()
    private var leading: ((ComboboxItem) -> El<State>?)?
    private var trailing: ((ComboboxItem, Bool) -> El<State>?)?
    private var renderOption: ((ComboboxItem, Bool) -> El<State>)?
    private var showCheck = true
    private var footer: El<State>?
    private var placeholderText: String = ""
    private var searchPlaceholderText: String? = nil
    private var searchLabelText: String? = nil
    private var emptyText: String = "No results"
    private var widthValue: Float = 280.0
    private var maxHeightValue: Float = 192.0
    private var boundaryKey = ""
    private var placementValue: Placement = .bottomStart
    private var triggerOverride: El<State>?
    private var isDisabled: Bool = false
    private var shouldAnimateFiltering: Bool = false
    private var a11yLabel: String?
    private var backdropBlurSigma: Float?
    private var surfaceFillColor: Color?
    private var modalWheelOutsideEnabled: Bool = false

    public init(
        _ key: String,
        state keyPath: WritableKeyPath<State, ComboboxState>,
        options: [ComboboxItem]
    ) {
        self.key = key
        self.get = { $0[keyPath: keyPath] }
        self.update = { s, body in body(&s[keyPath: keyPath]) }
        self.options = options
    }

    /// Closure-based initializer matching upstream `Combobox::new` (`#2376`).
    public init(
        _ key: String,
        options: [ComboboxItem],
        get: @escaping (State) -> ComboboxState,
        update: @escaping (inout State, (inout ComboboxState) -> Void) -> Void
    ) {
        self.key = key
        self.get = get
        self.update = update
        self.options = options
    }

    public func label(_ text: String) -> Combobox<State> {
        var copy = self
        copy.a11yLabel = text
        return copy
    }

    /// Display chips for a controlled selection and keep the search field open after a choice.
    public func multiple(_ enabled: Bool = true) -> Self { with { $0.selection.multiple = enabled } }

    /// Supply the selected IDs in display order. The first occurrence of each ID wins.
    public func selected(_ ids: some Sequence<String>) -> Self { with { $0.selection.setIDs(ids) } }

    public func selectedLabels(_ labels: some Sequence<String>) -> Self {
        with { $0.selection.labels = Array(labels) }
    }

    public func closeOnChoose(_ close: Bool) -> Self { with { $0.selection.closeOnChoose = close } }

    /// Removing a chip or hitting Backspace in an empty query calls this handler.
    /// The default is the same handler as choosing a row, for apps that toggle membership.
    public func onRemove(_ remove: @escaping (inout State, String, inout Tx) -> Void) -> Self {
        with { $0.removeHandler = remove }
    }

    public func current(_ id: String?) -> Combobox<State> {
        var copy = self
        copy.currentID = id
        return copy
    }

    public func placeholder(_ text: String) -> Combobox<State> {
        var copy = self
        copy.placeholderText = text
        return copy
    }

    public func searchPlaceholder(_ text: String) -> Combobox<State> {
        var copy = self
        copy.searchPlaceholderText = text
        return copy
    }

    /// Accessible name for the popover's search input (`aria-label`). Blank values fall back to
    /// the localized default (`Combobox::search_label`, `#1885`).
    public func searchLabel(_ text: String) -> Combobox<State> {
        var copy = self
        copy.searchLabelText = text
        return copy
    }

    public func emptyMessage(_ text: String) -> Combobox<State> {
        var copy = self
        copy.emptyText = text
        return copy
    }

    public func width(_ w: Float) -> Combobox<State> {
        var copy = self
        copy.widthValue = w
        return copy
    }

    public func maxHeight(_ h: Float) -> Combobox<State> {
        var copy = self
        copy.maxHeightValue = h
        return copy
    }

    public func placement(_ p: Placement) -> Combobox<State> {
        var copy = self
        copy.placementValue = p
        return copy
    }

    /// Confine the surface to a keyed pane. Clear with an empty key to use the window.
    public func boundary(_ key: String) -> Self {
        var copy = self
        copy.boundaryKey = key
        return copy
    }

    /// Blurs what the window draws behind the open popover surface (`Combobox::backdrop_blur`).
    public func backdropBlur(_ sigma: Float) -> Combobox<State> {
        var copy = self
        copy.backdropBlurSigma = overlayNonNeg(sigma)
        return copy
    }

    /// Replaces the open popover's surface fill color (`Combobox::surface_fill`).
    public func surfaceFill(_ fill: Color) -> Combobox<State> {
        var copy = self
        copy.surfaceFillColor = fill
        return copy
    }

    public func trigger(_ el: El<State>) -> Combobox<State> {
        var copy = self
        copy.triggerOverride = el
        return copy
    }

    public func disabled(_ on: Bool = true) -> Combobox<State> {
        var copy = self
        copy.isDisabled = on
        return copy
    }

    public func animateFiltering(_ on: Bool = true) -> Combobox<State> {
        var copy = self
        copy.shouldAnimateFiltering = on
        return copy
    }

    /// Dismisses the open combobox popover on a non-momentum wheel event outside its surface and
    /// forwards that wheel to what lies beneath (`Combobox::modal_wheel_outside`, `#2921`).
    public func modalWheelOutside(_ enabled: Bool) -> Combobox<State> {
        var copy = self
        copy.modalWheelOutsideEnabled = enabled
        return copy
    }

    public func onChoose(_ f: @escaping (inout State, String, inout Tx) -> Void) -> Combobox<State> {
        var copy = self
        copy.chooseHandler = f
        return copy
    }

    private func with(_ body: (inout Self) -> Void) -> Self {
        var copy = self
        body(&copy)
        return copy
    }

    public func currentLabel(_ value: String?) -> Self { with { $0.explicitLabel = value } }
    public func fill(_ flag: Bool = true) -> Self { with { $0.fillsParent = flag } }
    public func menuWidth(_ points: Float) -> Self { with { $0.menu.setFixed(points) } }
    public func menuMinWidth(_ points: Float) -> Self { with { $0.menu.setMinimum(points) } }
    public func matchTriggerWidth(_ flag: Bool = true) -> Self { with { $0.menu.matchTrigger = flag } }
    public func footer(_ node: El<State>) -> Self { with { $0.footer = node } }
    public func showCheck(_ flag: Bool) -> Self { with { $0.showCheck = flag } }
    public func renderOption(_ render: @escaping (ComboboxItem, Bool) -> El<State>) -> Self {
        with { $0.renderOption = render }
    }
    public func optionLeading(_ render: @escaping (ComboboxItem) -> El<State>?) -> Self {
        with { $0.leading = render }
    }
    public func optionTrailing(_ render: @escaping (ComboboxItem, Bool) -> El<State>?) -> Self {
        with { $0.trailing = render }
    }
    public func onSearchChange(_ change: @escaping (inout State, String, inout Tx) -> Void) -> Self {
        with { $0.searchChange = change }
    }
    public func externalFilter(_ flag: Bool = true) -> Self { filterMode(flag ? .external : .builtIn) }
    public func filter(_ include: @escaping (ComboboxItem, String) -> Bool) -> Self { filterMode(.predicate(include)) }
    public func filterWith(_ rank: @escaping ComboboxFilterFn) -> Self { filterMode(.custom(rank)) }
    public func filterMode(_ filter: ComboboxFilter) -> Self { with { $0.filterMode = filter } }

    public func build(_ s: State, kit k: Kit, layer: inout [El<State>], cx: Cx<State>? = nil) -> El<State> {
        buildInternal(get(s), kit: k, layer: &layer, cx: cx, renderTrigger: true, renderOverlay: true)
    }

    /// Stable anchor for a memoized trigger. This path does not rank or render rows.
    public func buildTrigger(_ s: State, kit k: Kit, cx: Cx<State>? = nil) -> El<State> {
        var layer: [El<State>] = []
        return buildInternal(get(s), kit: k, layer: &layer, cx: cx, renderTrigger: true, renderOverlay: false)
    }

    public func buildOverlay(_ s: State, kit k: Kit, layer: inout [El<State>], cx: Cx<State>? = nil) {
        let snapshot = get(s)
        guard snapshot.isOpen && !isDisabled else { return }
        _ = buildInternal(snapshot, kit: k, layer: &layer, cx: cx, renderTrigger: false, renderOverlay: true)
    }

    private func buildInternal(
        _ comboState: ComboboxState, kit k: Kit, layer: inout [El<State>], cx: Cx<State>?,
        renderTrigger: Bool, renderOverlay: Bool
    ) -> El<State> {
        let name = a11yLabel ?? placeholderText
        let defaultTriggerKey = "\(key)-value-trigger"
        let triggerKey = triggerOverride?.keyId ?? defaultTriggerKey
        let searchKey = "\(key)-search"
        let viewportKey = "\(key)-viewport"
        let open = comboState.isOpen && !isDisabled
        let maxH = maxHeightValue
        let rowHeight = k.popupRowMetrics().height
        let measuredVpH = cx?.layoutSize(viewportKey)?[1]
        let getter = get
        let upd = update
        let opts = options
        let multiple = selection.multiple
        let curID = multiple ? selection.ids.first : currentID
        let config = selection.config
        let filter = filterMode
        let change = searchChange

        func scrollToOption(state st: inout ComboboxState, id: String, choices: [Int], tx: inout Tx) {
            guard let pos = choices.firstIndex(where: { opts[$0].id == id }) else { return }
            let naturalH = min(Float(choices.count) * rowHeight, maxH)
            let vpH = (measuredVpH ?? 0) > 0 ? min(measuredVpH!, naturalH) : naturalH
            let rowTop = Float(pos) * rowHeight
            let rowBot = rowTop + rowHeight
            if rowTop < st.trackedScrollY {
                st.trackedScrollY = rowTop
            } else if rowBot > st.trackedScrollY + vpH {
                st.trackedScrollY = max(0, rowBot - vpH)
            }
            tx.scrollTo(viewportKey, offset: Vec2(0, st.trackedScrollY), animated: false)
        }

        func makeTrigger() -> El<State> {
            var triggerEl: El<State>
            if let custom = triggerOverride {
                triggerEl = custom
            } else if multiple {
                triggerEl = makeChipTrigger(kit: k, key: defaultTriggerKey, name: name, open: open)
            } else {
                triggerEl = Select<State>(key + "-value", options: [])
                    .currentLabel(resolveComboboxTriggerLabel(options, current: currentID, explicit: explicitLabel))
                    .placeholder(placeholderText)
                    .label(name)
                    .appearance(.field)
                    .width(widthValue)
                    .fill(fillsParent)
                    .disabled(isDisabled)
                    .trigger(kit: k)
                    .key(defaultTriggerKey)
            }

            if !isDisabled {
                func toggleFromTrigger(_ s: inout State, _ tx: inout Tx) {
                    var wasOpen = false
                    var cleared = false
                    upd(&s) { st in
                        wasOpen = st.isOpen
                        cleared = !wasOpen && !st.search.text.isEmpty
                        let effects = st.step(.toggle(current: curID))
                        guard !effects.isEmpty else { return }
                        let choices = filter.apply(opts, query: st.search.text)
                        for eff in effects {
                            if case .reveal(let id) = eff {
                                scrollToOption(state: &st, id: id, choices: choices, tx: &tx)
                            }
                        }
                    }
                    if cleared { change?(&s, "", &tx) }
                    if wasOpen {
                        tx.focus(triggerKey, focusVisible: tx.byKeys || tx.isFocusVisible)
                    } else {
                        tx.focus(searchKey, focusVisible: tx.byKeys || tx.isFocusVisible)
                    }
                }

                triggerEl = triggerEl
                    .onClick { s, tx in
                        toggleFromTrigger(&s, &tx)
                    }
                    .onKey { s, ev, tx in
                        switch ev.key {
                        case .enter, .space, .arrowDown, .arrowUp, .text(" "):
                            if tx.keyRepeat() { return true }
                            toggleFromTrigger(&s, &tx)
                            return true
                        default:
                            return false
                        }
                    }
            }
            return triggerEl.expanded(open)
        }

        let trigger = renderTrigger ? makeTrigger() : nil
        let anchor = anchorTrigger(RuneKit.triggerKey(key), trigger)
        // The wrapper follows the parent alignment. Its value control
        // measures its own width, even in a stretching column. A fixed
        // custom trigger can only be measured through the wrapper when
        // the overlay is built separately.
        let result: El<State>
        if fillsParent {
            result = anchor.wFull().shrink(1)
        } else if triggerOverride != nil, let trigger, case .points(let width) = trigger.layout.width {
            result = anchor.w(width)
        } else {
            result = anchor
        }
        guard open && renderOverlay else { return result }
        let menuWidth = menu.resolveFixed(
            primary: defaultTriggerKey, fallbackKey: RuneKit.triggerKey(key), fallback: widthValue
        )
        var popover = Popover<State>(key)
            .label(name)
            .placement(placementValue).boundary(boundaryKey)
            .padding(0.0)
            .width(menuWidth)
            .animate(shouldAnimateFiltering)
            .open(open)
            .modalWheelOutside(modalWheelOutsideEnabled)
            .onCloseTx { s, tx in
                upd(&s) { $0.close() }
                tx.focus(triggerKey, focusVisible: tx.byKeys || tx.isFocusVisible)
            }
        if let trigger { popover = popover.trigger(trigger) }
        if let sigma = backdropBlurSigma {
            popover = popover.backdropBlur(sigma)
        }
        if let fill = surfaceFillColor {
            popover = popover.surfaceFill(fill)
        }

        let choices = filter.apply(options, query: comboState.search.text)
        let active = comboState.activeIndex(in: options, filtered: choices)
        let activePos = active.flatMap { orig in choices.firstIndex(of: orig) }
        let page = KitListNav.pageSize(viewport: maxHeightValue, rowHeight: rowHeight)
        let chooseCb = chooseHandler
        let removeCb = removeHandler ?? chooseCb

        let resolvedSearchPlaceholder = searchPlaceholderText ?? RuneLabels.shared.label(for: .search(nil))
        let resolvedSearchLabel = comboboxSearchLabel(name, custom: searchLabelText)
        var field = TextInput<State>(comboState.search)
            .plain()
            .leadingIcon(k.glyph.search)
            .height(k.textSize(36))
            .width(nil)
            .placeholder(resolvedSearchPlaceholder)
            .label(resolvedSearchLabel)
            .autoComplete(.list)
            .animateEditLayout(shouldAnimateFiltering)
            .onEdit(editAccess(
                get: { getter($0).search },
                set: { s, edit in upd(&s) { $0.search = edit } }
            ))
            .onChange { s, _, tx in
                var query = ""
                upd(&s) { st in
                    st.step(.edited)
                    query = st.search.text
                    guard !filter.isExternal else { return }
                    let updated = filter.apply(opts, query: query)
                    if let first = updated.first(where: { !opts[$0].disabled }) {
                        scrollToOption(state: &st, id: opts[first].id, choices: updated, tx: &tx)
                    } else {
                        tx.scrollTo(viewportKey, offset: .zero, animated: false)
                    }
                }
                change?(&s, query, &tx)
            }
            .onKey { s, event, tx in
                var outcome = ComboboxSearchKeyOutcome.ignored
                var closed = false
                upd(&s) { combo in
                    outcome = applyComboboxSearchKey(
                        &combo, options: opts, filter: filter, page: page, event: event, tx: &tx,
                        config: config, reveal: scrollToOption
                    )
                    closed = !combo.isOpen
                }
                if closed { tx.focus(triggerKey, focusVisible: tx.byKeys || tx.isFocusVisible) }
                switch outcome {
                case .ignored: return false
                case .handled: return true
                case .removeLast(let id):
                    removeCb?(&s, id, &tx)
                    return true
                case .choose(let id):
                    chooseCb?(&s, id, &tx)
                    return true
                }
            }

        if let active, active < options.count {
            field = field.activeDescendant("\(key)-option-\(options[active].id)")
        }
        // Keep Swift's public editor key for focus, direct editing and automation.
        field.editActions.visual { $0.key(searchKey).traceKey("input").controls(viewportKey).autofocus(true) }

        let (checkGlyph, checkInk, checkSize) = (k.glyph.checkSmall, k.c.iconBase, k.textSize(14))
        let (leading, trailing, render, showCheck) = (leading, trailing, renderOption, showCheck)
        let selected = multiple ? Set(selection.ids) : []
        let lazyRows = LazyPopupRows<State>(
            count: choices.count,
            idAt: { opts[choices[$0]].id },
            disabledAt: { opts[choices[$0]].disabled },
            itemAt: { index in
                let option = opts[choices[index]]
                let chosen = multiple ? selected.contains(option.id) : curID == option.id
                var item = PopupItem<State>(option.id, option.label).disabled(option.disabled).selected(chosen)
                if let lead = leading?(option) { item = item.leading(lead) }
                if let render {
                    item = item.labelWith(render(option, chosen))
                } else {
                    item = item.description(option.detail)
                }
                var tail = trailing?(option, chosen)
                if showCheck {
                    let check: El<State> = icon(checkGlyph, size: checkSize).color(checkInk).opacity(chosen ? 1 : 0)
                    tail = tail.map { row().gap(6).itemsCenter().child($0).child(check) } ?? check
                }
                if let tail { item = item.trailing(tail) }
                return item
            }
        )

        let list = PopupList<State>(key, anchor: "")
            .label(name)
            .maxHeight(maxHeightValue)
            .lazyRows(lazyRows)
            .multiselectable(multiple)
            .active(activePos)
            .emptyMessage(emptyText)
            .animateFiltering(shouldAnimateFiltering)
            .onChoose { s, id, tx in
                if config.closeOnChoose {
                    upd(&s) { $0.close() }
                    tx.focus(triggerKey, focusVisible: tx.byKeys || tx.isFocusVisible)
                }
                chooseCb?(&s, id, &tx)
            }
            .buildList(kit: k, cx: cx)

        let dividerColor = k.c.borderWeak.a > 0 ? k.c.borderWeak : k.c.borderMuted
        let searchHeader: El<State> = row()
            .key("header")
            .wFull()
            .px(4.0)
            .child(field.build(k, cx: cx).key("search"))

        let results: El<State> = col()
            .key("results")
            .wFull()
            .p(4.0)
            .shrink(1.0)
            .minH(0.0)
            .child(list)

        var body: El<State> = col()
            .wFull()
            .shrink(1.0)
            .minH(0.0)
            .child(searchHeader)
            .child(el().key("divider").wFull().h(1.0).bg(dividerColor).a11yHidden())
            .child(results)

        if let footer {
            body = body.child(el().key("footer-divider").wFull().h(1).bg(dividerColor).a11yHidden())
                .child(col().key("footer").wFull().child(footer))
        }
        popover.child(body).buildOverlay(kit: k, layer: &layer, cx: cx)
        return result
    }
}

private extension Combobox {
    func makeChipTrigger(kit k: Kit, key triggerKey: String, name: String, open: Bool) -> El<State> {
        let c = k.c
        let metrics = k.selectMetrics()
        let remove = removeHandler ?? chooseHandler
        var chips: El<State> = row().key("chips").grow(1).shrink(1).minW(0).flexWrap().gap(4).itemsCenter()
        if selection.ids.isEmpty {
            chips = chips.child(text(placeholderText).key("placeholder").font(k.ty.uiCompact)
                .color(k.fieldPlaceholderColor()).truncate().a11yHidden())
        } else {
            let chipHeight = k.textSize(20)
            let buttonSize = k.textSize(16)
            let closeSize = k.textSize(10)
            for (id, label) in resolveComboboxSelectedLabels(
                options, selected: selection.ids, explicitLabels: selection.labels
            ) {
                var button: El<State> = el().key(comboboxChipRemoveKey(key, id)).size(buttonSize, buttonSize)
                    .center().rounded(k.radius.sm).role(.button).label("Remove \(label)")
                    .disabled(isDisabled).focusable(!isDisabled)
                    .child(icon(k.glyph.close, size: closeSize).color(c.iconMuted).a11yHidden())
                if !isDisabled {
                    // Consume the press even for a read-only selection so the parent trigger stays closed.
                    button = k.applyHoverMotion(button.hover(c.hover)).onPress { state, tx in
                        remove?(&state, id, &tx)
                    }
                }
                let caption: El<State> = text(label).key("label").font(k.ty.smallMedium)
                    .color(c.textBase).shrink(1).truncate().a11yHidden()
                let chip: El<State> = row().key(comboboxChipKey(key, id)).h(chipHeight).pl(6).pr(2)
                    .gap(2).itemsCenter().rounded(k.radius.sm).bg(c.layer02).border(1, c.borderBase)
                    .child(caption).child(button)
                chips = chips.child(chip)
            }
        }
        let glyph = open ? k.glyph.chevronUp : k.glyph.chevronDown
        let chevron: El<State> = el().size(metrics.chevronBox, metrics.chevronBox).center()
            .child(icon(glyph, size: metrics.chevron).key("chevron").color(c.iconMuted)).a11yHidden()
        let base: El<State> = row().itemsCenter()
        var trigger = (fillsParent ? base.wFull().shrink(1) : base.w(widthValue))
            .key(triggerKey).minH(k.textSize(28)).pl(selection.ids.isEmpty ? 8 : 4).pr(6).py(3)
            .gap(6).rounded(k.radius.md).bg(open ? kitOver(c.hover, c.bgBase) : c.bgBase)
            .role(.combobox).label(name).disabled(isDisabled).focusable(!isDisabled)
            .child(chips).child(chevron)
        if let value = resolveComboboxMultiTriggerValue(
            options, selected: selection.ids, explicitLabels: selection.labels, explicit: explicitLabel
        ) {
            trigger = trigger.a11yValue(value)
        }
        trigger = k.elevate(trigger, k.elevation.effectiveInput())
        if open || isDisabled {
            trigger = trigger.noFocusRing()
        } else {
            trigger = k.applyHoverMotion(
                trigger.focusWithinRing(c.borderFocus, width: 1, offset: -1).focusWithinFlat().hover(c.hover)
            )
        }
        return k.disabledDim(trigger, isDisabled)
    }
}
