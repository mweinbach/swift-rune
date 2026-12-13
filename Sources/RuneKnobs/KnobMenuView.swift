import Rune
import RuneMotion

enum KnobMenuHost {
    case layer
    case inline
    case side(KnobTreePlan)

    static let floatingPanelZ = 1

    var fullWindow: Bool {
        if case .inline = self { return false }
        return true
    }
}

extension RuneKnobs {
    static func groupPicker<State>(
        knobs: Knobs, groups: [KnobGroup], style: KnobStyle, steppers: Bool,
        keyPath: WritableKeyPath<State, Knobs>
    ) -> El<State> {
        let group = knobs.current(in: groups)
        let name = group?.name ?? "Pick a part"
        let open = knobs.groupsOpen
        var picker: El<State> = row()
            .key("knobs-group")
            .role(.button)
            .label("Group: \(name)")
            .expanded(open)
            .preserveFocusOnPress(!steppers)
            .h(28).pl(10).pr(8).gap(6).centerY()
            .rounded(7)
            .bg(open ? style.fillSelected : style.inset)
            .hover(style.fillHover)
            .onClick { state, tx in
                tx.instant()
                let focus = tx.textFocused() ? nil : tx.focused()
                state[keyPath: keyPath].toggleGroups(groups, returnTo: focus)
                if state[keyPath: keyPath].groupsOpen { tx.focus("knobs-group-input") }
            }
            .child(text(name).font(PanelTypography.chip).color(group == nil ? style.fg3 : style.fg)
                .truncateFade().shrink(1).minW(0))
        if let group, knobs.canReset(group) { picker = picker.child(menuDot(style)) }
        picker = picker.child(spacer())
        if let page = group?.under, !page.isEmpty, page != name {
            picker = picker.child(text(page).font(PanelTypography.caption).color(style.fg3).truncateFade().shrink(1).minW(0))
        }
        picker = picker.child(icon(KnobIcons.caretDown, size: 12).color(open ? style.fg : style.fg3))
        guard steppers else { return picker.wFull() }

        func stepper(_ back: Bool) -> El<State> {
            let label = back ? "Previous group" : "Next group"
            let binding = back ? prevGroupKeybind() : nextGroupKeybind()
            return row()
                .key(back ? "knobs-group-prev" : "knobs-group-next")
                .role(.button).label(label).help("\(label) (\(binding.label()))")
                .preserveFocusOnPress(true)
                .size(22, 28).rounded(6).center().hover(style.fillHover)
                .onClick { state, tx in
                    tx.instant()
                    state[keyPath: keyPath].stepGroup(groups, back: back)
                }
                .child(icon(back ? KnobIcons.caretLeft : KnobIcons.caretRight, size: 12).color(style.fg3))
        }
        return row().key("knobs-group-bar").wFull().gap(4).centerY()
            .child(picker.grow(1).shrink(1).minW(0))
            .child(row().gap(2).centerY().child(stepper(true)).child(stepper(false)))
    }

    static func choiceAnchor(_ group: Int, _ knob: Int) -> String {
        "knobs-choice-\(group)-\(knob)"
    }

    static func choiceTrigger<State>(
        knobs: Knobs, group: KnobGroup, groupIndex: Int, index: Int, knob: Knob, cardWidth: Float,
        selected: Int, settled: Int?, style: KnobStyle, keyPath: WritableKeyPath<State, Knobs>
    ) -> El<State> {
        let open = knobs.choiceOpen(group: group.name, knob: knob.name)
        let value = knob.labels.indices.contains(selected) ? knob.labels[selected] : ""
        let changed = abs(knobs.get(knob) - knob.default) > 0.0001
        let limit = min(max(88, cardWidth - 68), cardWidth * 0.64)
        var trigger: El<State> = row()
            .key(choiceAnchor(groupIndex, index)).role(.button).label("\(knob.title): \(value)").expanded(open)
            .h(26).maxW(limit).pl(9).pr(7).gap(6).centerY().rounded(7)
            .bg(open ? style.fillSelected : style.inset).hover(style.fillHover)
            .onHoverChange { state, inside, tx in
                tx.instant()
                if inside {
                    state[keyPath: keyPath].hover(knob.name, option: selected)
                } else if let previous = state[keyPath: keyPath].hotOpt,
                          previous.0 == knob.name, previous.1 == selected {
                    state[keyPath: keyPath].hotOpt = nil
                }
            }
            .onClick { state, tx in
                tx.instant()
                state[keyPath: keyPath].touch(group: group.name, groupIndex: groupIndex, knobIndex: index)
                state[keyPath: keyPath].toggleChoice(group: group.name, knob: knob)
            }
            .child(text(value).font(PanelTypography.chip).color(open || changed ? style.fg : style.fg2)
                .truncateFade().shrink(1).minW(0))
        if settled == selected { trigger = trigger.child(menuDot(style)) }
        return trigger.child(icon(KnobIcons.caretDown, size: 11).color(open ? style.fg : style.fg3))
    }

    static func menuOverlays<State>(
        _ root: El<State>, knobs: Knobs, groups: [KnobGroup], style: KnobStyle,
        keyPath: WritableKeyPath<State, Knobs>, host: KnobMenuHost
    ) -> El<State> {
        func appendMenu(_ backdrop: El<State>, _ menu: El<State>) -> El<State> {
            guard case .layer = host else { return root.child(backdrop).child(menu) }
            // The panel is raised over the region picker. Keep its menus at the
            // same level so later siblings paint and receive hits above it. A
            // playground stage can start away from the window origin.
            func withinLayer(_ node: El<State>) -> El<State> {
                node.anchoredIn("knobs-layer").z(KnobMenuHost.floatingPanelZ)
            }
            return root.child(withinLayer(backdrop)).child(withinLayer(menu))
        }

        switch knobs.menu {
        case .closed: return root
        case .groups(let cursor, let returnTo):
            if case .side = host { return root }
            guard groups.count > 1 else { return root }
            let backdrop = menuBackdrop(key: "knobs-group-backdrop", anchor: "knobs-group", host: host, keyPath: keyPath)
            let panel = groupsMenu(knobs: knobs, groups: groups, cursor: cursor, returnTo: returnTo,
                                   style: style, keyPath: keyPath)
            return appendMenu(backdrop, panel)
        case .choice(_, _, let cursor):
            guard let (gi, ki) = knobs.choiceLocation(groups) else { return root }
            if case let .side(plan) = host,
               !KnobTree.rows(in: plan).contains(.knob(groupIndex: gi, knobIndex: ki)) { return root }
            let anchor = choiceAnchor(gi, ki)
            let backdrop = menuBackdrop(key: "knobs-choice-backdrop", anchor: anchor, host: host, keyPath: keyPath)
            let panel = choicesMenu(knobs: knobs, groups: groups, groupIndex: gi, index: ki,
                                    cursor: cursor, anchor: anchor, style: style, keyPath: keyPath)
            return appendMenu(backdrop, panel)
        }
    }

    private static func menuDot<State>(_ style: KnobStyle) -> El<State> {
        el().key("current").size(4, 4).rounded(2).bg(style.fg3)
    }

    private static func menuBackdrop<State>(
        key: String, anchor: String, host: KnobMenuHost, keyPath: WritableKeyPath<State, Knobs>
    ) -> El<State> {
        let backdrop: El<State> = el().key(key).role(.presentation)
        let sized = host.fullWindow ? backdrop.wFull().hFull() : backdrop.size(16384, 16384)
        return sized.anchoredBackdrop(anchor).pressOnDown().wheelDismissBelow(true)
            .onClick { state, tx in
                tx.instant()
                state[keyPath: keyPath].closeMenu()
            }
            .onSecondaryClick { state, _, tx in
                tx.instant()
                state[keyPath: keyPath].closeMenu()
            }
    }

    private static func menuSurface<State>(
        _ name: String, anchor: String, trailing: Bool, groups: [KnobGroup], style: KnobStyle,
        keyPath: WritableKeyPath<State, Knobs>
    ) -> El<State> {
        col().key(name).preserveFocusOnPress(true)
            .rounded(10).bg(style.bg).border(0.5, style.border)
            .shadows([Shadow(x: 0, y: 8, blur: 24, spread: 0, color: style.shadow),
                      Shadow(x: 0, y: 1, blur: 3, spread: 0, color: style.shadow)])
            .clipRounded(10)
            .hoverMotionWithin(.instant, .instant)
            .anchoredFit(anchor, side: .bottom, align: trailing ? .end : .start, gap: 4)
            .anchoredRound()
            .keyLayer { state, event, tx in
                state[keyPath: keyPath].handleMenuKey(groups, event: event, tx: &tx)
            }
    }

    private static func groupsMenu<State>(
        knobs: Knobs, groups: [KnobGroup], cursor: Int, returnTo: String, style: KnobStyle,
        keyPath: WritableKeyPath<State, Knobs>
    ) -> El<State> {
        let hits = KnobTree.groupHits(groups, query: knobs.groupEdit.text)
        let current = min(max(0, cursor), hits.count - 1)
        let active = knobs.current(in: groups)?.name
        let input: El<State> = textInput(key: "knobs-group-input", keyPath.appending(path: \.groupEdit))
            .label("Filter groups or knobs")
            .placeholder("Filter groups or knobs…", color: style.fg3)
            .font(PanelTypography.label).color(style.fg)
            .caret(style.fg2, selection: style.fg.alpha(0.22)).grow(1).minW(0)
            .onInputKey { state, event, tx in
                state[keyPath: keyPath].handleMenuKey(groups, event: event, tx: &tx)
            }
            .onChange { state, _, tx in
                tx.instant()
                state[keyPath: keyPath].groupQueryEdited(groups)
            }
        let search: El<State> = row().key("knobs-group-search").wFull().h(30).px(8).gap(6).centerY()
            .focusReturn(returnTo)
            .child(icon(KnobIcons.search, size: 13).color(style.fg3))
            .child(input)
            .child(text(String(hits.count)).font(PanelTypography.value).color(style.fg3))
        var list: El<State> = col().key("knobs-group-list").wFull().shrink(1).minH(0).p(4).gap(1).scroll()
        if hits.isEmpty {
            list = list.child(row().key("knobs-group-empty").wFull().h(28).px(8).centerY()
                .child(text("No matching groups or knobs").font(PanelTypography.label).color(style.fg3)))
        }
        for (i, hit) in hits.enumerated() {
            let group = groups[hit.groupIndex]
            let title: String, detail: String, selected: Bool, dirty: Bool
            switch hit {
            case .group:
                title = group.name
                detail = group.under == group.name ? "" : group.under
                selected = group.name == active
                dirty = knobs.canReset(group)
            case .knob(_, let ki):
                title = group.knobs[ki].title
                detail = group.name
                selected = false
                dirty = false
            }
            let lit = i == current
            var item: El<State> = row().key("knobs-group-hit-\(i)").role(.option)
                .label(detail.isEmpty ? title : "\(detail) · \(title)").preserveFocusOnPress(true)
                .wFull().h(28).px(8).gap(6).centerY().rounded(6)
                .bg(lit ? style.fillHover : .transparent).hover(style.fillHover)
                .child(text(title).font(PanelTypography.chip).color(selected || lit ? style.fg : style.fg2)
                    .truncateFade().shrink(1).minW(0))
            if dirty { item = item.child(menuDot(style)) }
            item = item.child(spacer())
            if !detail.isEmpty {
                item = item.child(text(detail).font(PanelTypography.caption).color(style.fg3)
                    .truncateFade().shrink(1).minW(0))
            }
            if selected { item = item.child(icon(KnobIcons.check, size: 12).color(style.fg)) }
            item = item.onHoverChange { state, inside, tx in
                tx.instant()
                if inside {
                    state[keyPath: keyPath].menuHover(i)
                    state[keyPath: keyPath].hoverGroup = group.name
                } else if state[keyPath: keyPath].hoverGroup == group.name {
                    state[keyPath: keyPath].hoverGroup = nil
                }
            }.onClick { state, tx in
                tx.instant()
                if let target = state[keyPath: keyPath].pickHit(groups, hit: hit) { tx.scrollIntoView(target) }
            }
            list = list.child(item)
        }
        return menuSurface("knobs-group-menu", anchor: "knobs-group", trailing: false,
                           groups: groups, style: style, keyPath: keyPath)
            .w(280).maxH(304)
            .onHoverChange { state, inside, tx in
                if !inside { tx.instant(); state[keyPath: keyPath].hoverGroup = nil }
            }
            .child(search).child(el().key("rule").wFull().h(0.5).bg(style.border)).child(list)
    }

    private static func choicesMenu<State>(
        knobs: Knobs, groups: [KnobGroup], groupIndex: Int, index: Int, cursor: Int,
        anchor: String, style: KnobStyle, keyPath: WritableKeyPath<State, Knobs>
    ) -> El<State> {
        let group = groups[groupIndex], knob = group.knobs[index]
        let selected = Int(knobs.get(knob).rounded())
        let settled = knobs.settled?[knob.name].map { Int(knob.clamp($0).rounded()) }
        let current = min(max(0, cursor), knob.labels.count - 1)
        var list: El<State> = col().key("knobs-choice-list").wFull().shrink(1).minH(0).p(4).gap(1).scroll()
        var width: Float = 168
        for (i, label) in knob.labels.enumerated() {
            width = min(264, max(width, PanelTypography.textWidth(label, style: PanelTypography.chip) + 58))
            let lit = i == current, on = i == selected
            var item: El<State> = row().key("knobs-opt-\(i)").role(.option)
                .label(label).preserveFocusOnPress(true).wFull().h(28).px(8).gap(6).centerY().rounded(6)
                .bg(lit ? style.fillHover : .transparent).hover(style.fillHover)
                .onHoverChange { state, inside, tx in
                    tx.instant()
                    if inside {
                        state[keyPath: keyPath].menuHover(i)
                        state[keyPath: keyPath].hover(knob.name, option: i)
                    } else if let old = state[keyPath: keyPath].hotOpt, old.0 == knob.name, old.1 == i {
                        state[keyPath: keyPath].hotOpt = nil
                    }
                }
                .onClick { state, tx in
                    tx.instant()
                    state[keyPath: keyPath].change(knob, Float(i))
                    state[keyPath: keyPath].touch(group: group.name, groupIndex: groupIndex, knobIndex: index)
                    state[keyPath: keyPath].closeMenu()
                }
                .child(text(label).font(PanelTypography.chip).color(on || lit ? style.fg : style.fg2)
                    .truncateFade().shrink(1).minW(0))
                .child(spacer())
            if settled == i { item = item.child(menuDot(style)) }
            if on {
                item = item.child(row().w(14).center().child(icon(KnobIcons.check, size: 12).color(style.fg)))
            } else if PanelTypography.numberKeys.indices.contains(i) {
                item = item.child(row().w(14).child(text(PanelTypography.numberKeys[i]).font(PanelTypography.value).color(style.fg3)))
            }
            list = list.child(item)
        }
        return menuSurface("knobs-choice-menu", anchor: anchor, trailing: true,
                           groups: groups, style: style, keyPath: keyPath)
            .w(width).minW(168).maxW(264).maxH(260)
            .child(list)
    }
}
