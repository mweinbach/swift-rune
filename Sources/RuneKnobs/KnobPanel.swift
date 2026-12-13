import Foundation
import Rune
import RuneMotion

/// An action button rendered by `RuneKnobs.actions`.
public struct KnobAction<State> {
    public var cap: String
    public var label: String
    public var run: (inout State, inout Tx) -> Void

    public init(cap: String, label: String, run: @escaping (inout State, inout Tx) -> Void) {
        self.cap = cap
        self.label = label
        self.run = run
    }
}

enum PanelTypography {
    static let numberKeys = ["1", "2", "3", "4", "5", "6", "7", "8", "9"]
    static let label = TextStyle(size: 12.0, weight: 450.0).lh(16.0)
    static let value = TextStyle(size: 11.5, weight: 450.0).lh(16.0).features("'tnum' 1")
    static let group = TextStyle(size: 12, weight: 550).lh(16)
    static let page = TextStyle(size: 13, weight: 600).lh(18)
    static let sectionCaption = TextStyle(size: 11, weight: 600).lh(14).letterSpacing(0.3)
    static let title = TextStyle(size: 13.0, weight: 600.0).lh(18.0).letterSpacing(-0.13)
    static let chip = TextStyle(size: 12.0, weight: 500.0).lh(16.0)
    static let chipOn = TextStyle(size: 12.0, weight: 600.0).lh(16.0)
    static let caption = TextStyle(size: 11.0, weight: 500.0).lh(14.0)
    static let digit = TextStyle(size: 8.5, weight: 600.0).lh(10.0)

    static func textWidth(_ text: String, style: TextStyle) -> Float {
        TextMeasure.measure(text, style: style).x
    }
}

/// Responsive layout mode for a choice knob at a card width (`rows.rs:247`).
public enum ChoiceShape: Equatable, Sendable {
    case inline
    case grid(cols: Int)
    case long(cols: Int)
}

public extension RuneKnobs {
    /// Compute choice row layout shape for a knob and card width (`rows.rs:269`).
    static func choiceShape(_ knob: Knob, cardWidth: Float, showSettledDot: Bool = false) -> ChoiceShape {
        let pad: Float = 10
        let optPad: Float = 7
        let optGap: Float = 2
        let well: Float = 2
        let longThreshold = 10
        let n = knob.labels.count
        guard n > 0 else { return .inline }
        let dotW: Float = showSettledDot ? 9 : 0
        let inlineOptions = knob.labels.reduce(Float(0)) { acc, l in
            acc + PanelTypography.textWidth(l, style: PanelTypography.chip) + 2 * optPad
        }
        let inlineNeed = inlineOptions + optGap * Float(max(0, n - 1)) + 2 * well + dotW
        let labelNeed = PanelTypography.textWidth(knob.title, style: PanelTypography.label) + (2 * pad - 4) + 16
        if inlineNeed + labelNeed <= cardWidth {
            return .inline
        }
        let cellW = (knob.labels.map { PanelTypography.textWidth($0, style: PanelTypography.chip) }.max() ?? 24)
            + 2 * optPad + dotW
        let room = max(40, cardWidth - 2 * (pad - 6))
        let fit = max(1, min(n, Int(floor((room - 2 * well + optGap) / (cellW + optGap)))))
        let rows = (n + fit - 1) / fit
        let cols = (n + max(1, rows) - 1) / max(1, rows)
        return n > longThreshold ? .long(cols: cols) : .grid(cols: cols)
    }
    /// Floating overlay knobs panel (`rune_knobs::layer`). Returns an empty element when `knobs.open == false`.
    static func layer<State>(
        knobs: Knobs,
        groups: [KnobGroup],
        style: KnobStyle = .dark(),
        keyPath: WritableKeyPath<State, Knobs>
    ) -> El<State> {
        // Keep the overlay in window space while closed as well. Otherwise
        // reopening animates it from the host's former in-flow position.
        var root = El<State>(direction: .row).key("knobs-layer")
            .absolute(x: 0, y: 0).wFull().hFull().unmirrored().dir(.ltr)
            .hoverMotionWithin(.instant, .instant)
        guard knobs.open else { return root }

        let layer = windowLayoutWith("knobs-layer") { Vec2($0[2], $0[3]) }
        let size = windowLayoutWith("knobs-floating-panel") { Vec2($0[2], $0[3]) }
        let bounds = layer.flatMap { window in size.map { KnobPanelBounds(layer: window, panel: $0) } }
        let pin = KnobPanelBounds.clamped(knobs.storedPanelOffset, to: bounds)
        knobs.panelDrag.syncLayout(pin: pin, bounds: bounds)
        let current = knobs.current(in: groups)
        var panel: El<State> = col()
            .key("knobs-floating-panel")
            .pin(top: KnobPanelBounds.margin + pin.y, right: KnobPanelBounds.margin - pin.x)
            .w(300).pb(10)
            .liveOffset(knobs.panelDrag.live.binding)
            .bg(style.bg).border(1, style.border).rounded(12)
            .shadows([Shadow(x: 0, y: 12, blur: 32, spread: 0, color: style.shadow)])
            .focusable(true).focusOnPress().noFocusRing()
            .onClick { state, tx in
                tx.instant()
                state[keyPath: keyPath].kbd = true
            }
            .onKey { state, event, tx in
                if RuneKnobs.keyGroups(&state[keyPath: keyPath], groups: groups, event: event, tx: &tx) {
                    return true
                }
                let consumed = state[keyPath: keyPath].panelKeyWithFocus(groups: groups, event: event, tx: &tx)
                if consumed { tx.instant() }
                return consumed
            }
        if knobs.picking {
            panel = panel.onHoverChange { state, inside, tx in
                if inside && state[keyPath: keyPath].hoverGroup != nil {
                    state[keyPath: keyPath].hoverGroup = nil
                    tx.instant()
                } else {
                    tx.liveOnly()
                }
            }
        }
        let header = headerBar(knobs: knobs, groups: groups, current: current, style: style, keyPath: keyPath,
                               pin: pin, bounds: bounds)
        var content: El<State> = col().key("knobs-content").wFull().px(10).pt(4).gap(8)
        let quickTabs = (2...3).contains(groups.count)
        if groups.count > 1 {
            content = content.child(groupPicker(knobs: knobs, groups: groups, style: style, steppers: true, keyPath: keyPath))
            // Preserve Swift's direct tabs for small collections. Larger collections
            // use the searchable selector without overflowing the panel.
            if quickTabs {
                content = content.child(groupTabs(knobs: knobs, groups: groups, current: current, style: style, keyPath: keyPath))
            }
        }
        if let group = current {
            let gi = groups.firstIndex(where: { $0.name == group.name }) ?? 0
            let chrome: Float = 76 + (groups.count > 1 ? 36 : 0) + (quickTabs ? 36 : 0)
            let bodyHeight = min(520, max(36, (layer?.y ?? (520 + chrome)) - chrome))
            var body: El<State> = col().key("knobs-body").wFull().maxH(bodyHeight).gap(8).scroll()
                .child(presetTray(knobs: knobs, group: group, style: style, keyPath: keyPath))
                .child(knobCard(
                    knobs: knobs, group: group, groupIndex: gi,
                    knobIndices: Array(group.knobs.indices), markedIndex: knobs.kbd ? knobs.cursor : nil,
                    cardWidth: 280, style: style, keyPath: keyPath
                ))
            if let hotName = knobs.hot, let hot = group.knobs.first(where: { $0.name == hotName }),
               !hot.describe.isEmpty {
                body = body.child(text(hot.describe).font(PanelTypography.caption).color(style.fg3).px(4))
            }
            content = content.child(body)
        } else if knobs.picking {
            content = content.child(
                row().key("knobs-hint").wFull().p(12).rounded(8).bg(style.inset).center()
                    .child(text("Click a region in the window to inspect its knobs").font(PanelTypography.label).color(style.fg2))
            )
        }
        panel = panel.child(col().key("knobs-panel").wFull().child(header).child(content))
        root = root.child(panel.z(KnobMenuHost.floatingPanelZ))
        root = appendOverlayChildren(to: root, knobs: knobs, groups: groups, style: style,
                                     keyPath: keyPath, containerKey: "knobs-layer")
        return menuOverlays(root, knobs: knobs, groups: groups, style: style, keyPath: keyPath, host: .layer)
    }

    private static func dragHandle<State>(
        _ knobs: Knobs, pin: Vec2, bounds: KnobPanelBounds?, keyPath: WritableKeyPath<State, Knobs>
    ) -> El<State> {
        let controller = knobs.panelDrag
        let before = knobs.storedPanelOffset
        let menuOpen = knobs.menuOpen
        return el().key("knobs-head-drag").role(.presentation).a11yHidden().focusable(false)
            .pin(top: 0, right: 0, bottom: 0, left: 0)
            .cursor(knobs.isDraggingPanel ? .grabbing : .grab)
            .help("Drag to move. Double-click to reset position.")
            .onDrag { state, drag, tx in
                let event: KnobPanelDragEvent = switch drag.phase {
                case .down: .down(clamped: pin, before: before, bounds: bounds, menuOpen: menuOpen)
                case .move: .move(delta: drag.delta, pin: pin, bounds: bounds)
                case .up: .up(delta: drag.delta, bounds: bounds, cancelled: drag.isCancelled)
                }
                switch controller.step(event) {
                case .liveOnly: tx.liveOnly()
                case .promote:
                    if state[keyPath: keyPath].menuOpen { state[keyPath: keyPath].closeMenu() }
                    tx.instant()
                case .commit(let offset):
                    state[keyPath: keyPath].storedPanelOffset = offset
                    tx.instant()
                }
            }
            .onDoubleClick { state, tx in
                let stored: Vec2
                if case .idle(.some(let value)) = controller.state { stored = value }
                else { stored = before }
                guard stored != .zero else { tx.liveOnly(); return }
                if state[keyPath: keyPath].storedPanelOffset != .zero {
                    tx.motion(state[keyPath: keyPath].slide())
                    state[keyPath: keyPath].resetPanelOffset()
                } else {
                    controller.reset()
                    tx.liveOnly()
                }
            }
    }

    private static func regionAt(_ rects: [(String, [Float])], x: Float, y: Float) -> String? {
        rects
            .filter { _, r in x >= r[0] && x < r[0] + r[2] && y >= r[1] && y < r[1] + r[3] }
            .min { ($0.1[2] * $0.1[3]) < ($1.1[2] * $1.1[3]) }?
            .0
    }

    private static func appendOverlayChildren<State>(
        to container: El<State>,
        knobs: Knobs,
        groups: [KnobGroup],
        style: KnobStyle,
        keyPath: WritableKeyPath<State, Knobs>,
        containerKey: String
    ) -> El<State> {
        guard knobs.open else { return container }
        var out = container
        let origin = windowLayoutWith(containerKey) { Vec2($0[0], $0[1]) } ?? .zero
        // Where the regions are in the window follows every scroll, so read only the ones in use:
        // all of them while picking (the pointer is tested against each), else the outlined one.
        let picking = knobs.picking
        let rects: [(String, [Float])]
        if picking {
            rects = groups.compactMap { g in
                guard !g.region.isEmpty, let r = windowLayout(g.region) else { return nil }
                return (g.name, r)
            }
        } else if let hovered = knobs.hoverGroup {
            var found: [(String, [Float])] = []
            for g in groups where g.name == hovered && !g.region.isEmpty {
                if let r = windowLayout(g.region) {
                    found = [(g.name, r)]
                    break
                }
            }
            rects = found
        } else {
            rects = []
        }
        if picking {
            out = out.child(
                el()
                    .key("knobs-pick")
                    .label("Pick a part")
                    .absolute(x: 0, y: 0)
                    .wFull()
                    .hFull()
                    .onPointerMove { state, press, tx in
                        let hit = regionAt(rects, x: press.window.x, y: press.window.y)
                        if state[keyPath: keyPath].hoverGroup != hit {
                            tx.instant()
                            state[keyPath: keyPath].hoverGroup = hit
                        } else {
                            // Still over the outlined region: nothing the view shows moves.
                            tx.liveOnly()
                        }
                    }
                    .onHover { state, inside, tx in
                        if !inside {
                            tx.instant()
                            state[keyPath: keyPath].hoverGroup = nil
                        } else {
                            tx.liveOnly()
                        }
                    }
                    .onClick { state, tx in
                        tx.instant()
                        if let hovered = state[keyPath: keyPath].hoverGroup {
                            state[keyPath: keyPath].pick(hovered)
                        }
                    }
            )
        }
        if let outlined = knobs.hoverGroup,
           let (name, r) = rects.first(where: { $0.0 == outlined }) {
            var outline: El<State> = el()
                .key("knobs-outline")
                .absolute(x: r[0] - origin.x, y: r[1] - origin.y)
                .w(r[2])
                .h(r[3])
                .rounded(6)
                .border(1, style.outline)
                .inert(true)
            if picking {
                outline = outline.child(
                    row()
                        .key("knobs-tag")
                        .absolute(x: 6, y: 6)
                        .h(20)
                        .px(7)
                        .center()
                        .rounded(5)
                        .bg(style.bg)
                        .child(text(name).font(PanelTypography.caption).color(style.fg))
                )
            }
            out = out.child(outline)
        }
        return out
    }

    /// The groups whose part of the window shows now: their region is laid out and overlaps the
    /// page beside the panel. Each region is read only for whether it overlaps, so a scroll that
    /// moves the regions builds the panel again only when one comes into view or leaves it.
    static func seen(knobs: Knobs, groups: [KnobGroup]) -> Set<Int> {
        guard knobs.open else { return [] }
        guard let page = windowLayout("knobs-page"), page.count >= 4 else { return [] }
        let pageLeft = page[0]
        let pageTop = page[1]
        let pageRight = page[0] + page[2]
        let pageBottom = page[1] + page[3]
        var result: Set<Int> = []
        for g in groups.indices {
            let region = groups[g].region
            guard !region.isEmpty else { continue }
            let overlaps = windowLayoutWith(region) { r in
                r.count >= 4
                    && r[2] > 0.0 && r[3] > 0.0
                    && r[0] < pageRight && r[0] + r[2] > pageLeft
                    && r[1] < pageBottom && r[1] + r[3] > pageTop
            }
            if overlaps == true {
                result.insert(g)
            }
        }
        return result
    }

    /// Right-hand side panel wrapping `page` (`rune_knobs::side`).
    static func side<State>(
        page: El<State>,
        knobs: Knobs,
        groups: [KnobGroup],
        style: KnobStyle = .dark(),
        seen: Set<Int>? = nil,
        keyPath: WritableKeyPath<State, Knobs>,
        filterEditKeyPath: WritableKeyPath<State, TextEdit>? = nil
    ) -> El<State> {
        let w = knobs.sideW()
        let slide = knobs.slide()
        var pageBox: El<State> = col()
            .key("knobs-page")
            .grow(1)
            .shrink(1)
            .minW(0)
            .hFull()
            .minH(0)
            .child(page)
        var over: El<State> = el().key("knobs-over").absolute(x: 0, y: 0).wFull().hFull()
        if knobs.open {
            over = appendOverlayChildren(
                to: over,
                knobs: knobs,
                groups: groups,
                style: style,
                keyPath: keyPath,
                containerKey: "knobs-over"
            )
        }
        pageBox = pageBox.child(over)

        var sideBox: El<State> = el()
            .key("knobs-side")
            .w(knobs.open ? w : 0)
            .hFull()
            .clip(true)
            .clipSoft(0.0)
            .hoverMotionWithin(.instant, .instant)
            .motion(slide)

        if knobs.open {
            let resolvedSeen = seen ?? RuneKnobs.seen(knobs: knobs, groups: groups)
            let out = Transition.identity.springs(
                SpringPair(enter: slide, exit: Spring(duration: slide.duration * 1.4, bounce: 0.0))
            )
            let sidePanel = sidePanelContent(
                knobs: knobs,
                groups: groups,
                style: style,
                seen: resolvedSeen,
                keyPath: keyPath,
                filterEditKeyPath: filterEditKeyPath
            )
            .transition(out)
            let edge: El<State> = el()
                .key("knobs-edge")
                .absolute(x: 0, y: 0)
                .w(6)
                .hFull()
                .cursor(.resizeColumn)
                .help("Drag to resize; double-click for the default width")
                .onDrag { state, drag, tx in
                    tx.instant()
                    switch drag.phase {
                    case .down:
                        // The gesture keeps the width it started from; the view reads nothing new.
                        state[keyPath: keyPath].resizeStartWidth = state[keyPath: keyPath].sideW()
                        tx.liveOnly()
                    case .move:
                        let base = state[keyPath: keyPath].resizeStartWidth > 0
                            ? state[keyPath: keyPath].resizeStartWidth
                            : state[keyPath: keyPath].sideW()
                        let resized = (base - drag.delta.x)
                            .clamped(to: RuneKnobsDefaults.sideMin...RuneKnobsDefaults.sideMax)
                            .rounded()
                        state[keyPath: keyPath].width = resized
                    case .up:
                        if drag.isCancelled {
                            state[keyPath: keyPath].width = state[keyPath: keyPath].resizeStartWidth
                        } else {
                            tx.liveOnly()
                        }
                        state[keyPath: keyPath].resizeStartWidth = 0
                    }
                }
                .onDoubleClick { state, tx in
                    tx.instant()
                    state[keyPath: keyPath].width = 0
                }
            sideBox = sideBox.child(sidePanel).child(edge)
        }

        let shell = El<State>(direction: .row)
            .key("knobs-side-shell").traceKey("knobs-frame")
            .wFull()
            .hFull()
            .minH(0)
            .child(pageBox)
            .child(sideBox)
        guard knobs.open, knobs.menuOpen else { return shell }
        let visible = seen ?? RuneKnobs.seen(knobs: knobs, groups: groups)
        let plan = KnobTree.plan(knobs: knobs, groups: groups, seen: visible)
        return menuOverlays(shell, knobs: knobs, groups: groups, style: style, keyPath: keyPath, host: .side(plan))
    }

    /// Inline panel suitable for embedding inside a playground column (`rune_knobs::inline`).
    static func inline<State>(
        knobs: Knobs,
        groups: [KnobGroup],
        style: KnobStyle = .dark(),
        showHeader: Bool = true,
        keyPath: WritableKeyPath<State, Knobs>
    ) -> El<State> {
        let current = knobs.current(in: groups)
        var root: El<State> = col()
            .key("knobs-panel")
            .wFull()
            .bg(style.bg)
            .border(1, style.border)
            .rounded(10)
            .p(10)
            .gap(8)
        if showHeader {
            root = root.child(headerBar(knobs: knobs, groups: groups, current: current, style: style, keyPath: keyPath))
        }
        if groups.count > 1 {
            root = root.child(groupPicker(knobs: knobs, groups: groups, style: style, steppers: false, keyPath: keyPath))
        }
        if let group = current {
            let gi = groups.firstIndex(where: { $0.name == group.name }) ?? 0
            root = root
                .child(presetTray(knobs: knobs, group: group, style: style, keyPath: keyPath))
                .child(knobCard(
                    knobs: knobs,
                    group: group,
                    groupIndex: gi,
                    knobIndices: Array(0..<group.knobs.count),
                    markedIndex: knobs.kbd ? knobs.cursor : nil,
                    cardWidth: 220,
                    inline: true,
                    style: style,
                    keyPath: keyPath
                ))
        }
        return menuOverlays(root, knobs: knobs, groups: groups, style: style, keyPath: keyPath, host: .inline)
    }

    /// Action pill bar (`rune_knobs::actions`).
    static func actions<State>(style: KnobStyle = .dark(), _ items: [KnobAction<State>]) -> El<State> {
        var bar: El<State> = row().key("knobs-actions").gap(6)
        for (idx, item) in items.enumerated() {
            bar = bar.child(
                El<State>(direction: .row)
                    .key("knobs-action-\(idx)")
                    .role(.button)
                    .label(item.label)
                    .px(8)
                    .py(4)
                    .gap(6)
                    .rounded(6)
                    .bg(style.fill)
                    .hover(style.fillHover)
                    .center()
                    .onClick { state, tx in item.run(&state, &tx) }
                    .child(text(item.cap).font(PanelTypography.caption).color(style.fg3))
                    .child(text(item.label).font(PanelTypography.chip).color(style.fg))
            )
        }
        return bar
    }

    // MARK: - Side Panel Builder

    private static var sideInset: Float { 12 }
    private static var sidePad: Float { 10 }

    private static func revealSideRow(_ knobs: Knobs, plan: KnobTreePlan, tx: inout Tx) {
        guard knobs.open, let row = knobs.treeAt else { return }
        // A knob's index is local to its group. Include the section in the selector
        // so scrolling to the second group's first control never finds the first group.
        let key: String
        switch row {
        case .page(let name):
            guard let i = plan.sections.firstIndex(where: { $0.head == .page(name) }) else { return }
            key = "knobs-sec-page-\(i)"
        case .group(let group):
            key = "knobs-sub-head-\(group)"
        case .knob(let group, let knob):
            key = "knobs-sec-\(group)/body/knobs-card/knobs-knob-\(knob)"
        }
        tx.scrollIntoViewIn("knobs-scroll", key)
    }

    private static func sidePanelContent<State>(
        knobs: Knobs,
        groups: [KnobGroup],
        style: KnobStyle,
        seen: Set<Int>,
        keyPath: WritableKeyPath<State, Knobs>,
        filterEditKeyPath: WritableKeyPath<State, TextEdit>?
    ) -> El<State> {
        let plan = KnobTree.plan(knobs: knobs, groups: groups, seen: seen)
        let w = knobs.sideW()

        let effectiveEditKP = filterEditKeyPath ?? keyPath.appending(path: \.edit)

        let panel: El<State> = col()
            .key("knobs-side-panel").traceKey("knobs-panel")
            .absolute(x: 0, y: 0)
            .w(w)
            .hFull()
            .minH(0)
            .bg(style.bg)
            .focusable(true)
            .noFocusRing()
            .onKey { state, ev, tx in
                guard state[keyPath: keyPath].open else { return false }
                state[keyPath: keyPath].pruneMenu(groups, allowGroups: false, plan: plan)
                if state[keyPath: keyPath].menuOpen {
                    return state[keyPath: keyPath].handleMenuKey(groups, event: ev, tx: &tx)
                }
                if ev.key != .escape,
                   RuneKnobs.keyGroups(&state[keyPath: keyPath], groups: groups, event: ev, tx: &tx) {
                    return true
                }
                if ev.mods.cmd || ev.mods.alt || ev.mods.ctrl {
                    return false
                }
                if state[keyPath: keyPath].filtering && tx.focused() != "knobs-filter-input" {
                    state[keyPath: keyPath].stopFilter()
                }
                let wasFiltering = state[keyPath: keyPath].filtering
                let folded = state[keyPath: keyPath].folded
                let unfolded = state[keyPath: keyPath].unfolded
                if KnobTree.handleKey(&state[keyPath: keyPath], groups: groups, seen: seen, event: ev) {
                    if !wasFiltering && state[keyPath: keyPath].filtering {
                        if let customKP = filterEditKeyPath {
                            state[keyPath: customKP].setText(state[keyPath: keyPath].query)
                            state[keyPath: customKP].selectAll()
                        }
                        tx.focus("knobs-filter-input")
                        tx.instant()
                    } else if !state[keyPath: keyPath].open {
                        tx.motion(state[keyPath: keyPath].slide())
                    } else if folded != state[keyPath: keyPath].folded || unfolded != state[keyPath: keyPath].unfolded {
                        tx.motion(state[keyPath: keyPath].foldSpring())
                    } else {
                        tx.instant()
                    }
                    revealSideRow(state[keyPath: keyPath], plan: plan, tx: &tx)
                    return true
                }
                return false
            }
            .onPointerMove { state, _, tx in
                if state[keyPath: keyPath].kbd && state[keyPath: keyPath].drag == nil {
                    state[keyPath: keyPath].kbd = false
                    tx.instant()
                } else {
                    tx.liveOnly()
                }
            }

        let current = knobs.current(in: groups)
        var top: El<State> = col()
            .key("knobs-top").wFull().px(sideInset).pt(sideInset).pb(8).gap(sidePad)
            .child(headerBar(knobs: knobs, groups: groups, current: current, style: style,
                             keyPath: keyPath, side: true).pl(sidePad))
        if let current {
            top = top.child(presetTray(knobs: knobs, group: current, style: style, keyPath: keyPath))
        } else {
            top = top.child(text("Click a part of the window to tune it.").key("knobs-hint")
                .font(PanelTypography.label).color(style.fg3).px(sidePad).h(28))
        }
        top = top.child(sideFilterBar(knobs: knobs, groups: groups, plan: plan, style: style,
                                     keyPath: keyPath, effectiveEditKP: effectiveEditKP, customEditKP: filterEditKeyPath))
        if !plan.tabs.isEmpty && knobs.query.isEmpty {
            top = top.child(sideTabsBar(plan: plan, style: style, keyPath: keyPath))
        }

        let sections = sideSections(knobs: knobs, groups: groups, plan: plan,
                                    cardWidth: max(120, w - 2 * sideInset), style: style, keyPath: keyPath)
        var list: El<State> = col().key("knobs-sections").wFull().px(sideInset).pb(sideInset)
        for section in sections { list = list.child(section) }
        if plan.sections.allSatisfy({ $0.subs.isEmpty }) {
            list = list.child(text("Nothing matches").key("knobs-none")
                .font(PanelTypography.group).color(style.fg3).px(sidePad).h(30))
        }
        let scroll: El<State> = col().key("knobs-scroll").wFull().grow(1).minH(0)
            .scroll().scrollEdgeFade(24).child(list)

        return panel
            .child(el().key("knobs-rim").absolute(x: 0, y: 0).w(0.5).hFull().bg(style.border))
            .child(top)
            .child(scroll)
            .child(sideAboutFooter(knobs: knobs, groups: groups, style: style))
    }

    private static func sideFilterBar<State>(
        knobs: Knobs,
        groups: [KnobGroup],
        plan: KnobTreePlan,
        style: KnobStyle,
        keyPath: WritableKeyPath<State, Knobs>,
        effectiveEditKP: WritableKeyPath<State, TextEdit>,
        customEditKP: WritableKeyPath<State, TextEdit>?
    ) -> El<State> {
        var countLabel: String {
            let matchCount = plan.sections.reduce(0) { acc, s in
                acc + s.subs.reduce(0) { $0 + $1.knobs.count }
            }
            return matchCount == 1 ? "1 knob" : "\(matchCount) knobs"
        }

        if knobs.filtering {
            var r: El<State> = El<State>(direction: .row)
                .key("knobs-filter-row").traceKey("knobs-filter")
                .wFull()
                .h(28)
                .px(sidePad)
                .gap(8)
                .rounded(7)
                .bg(style.inset)
                .centerY()
                .child(
                    el()
                        .key("knobs-filter-field")
                        .grow(1)
                        .minW(0)
                        .hFull()
                        .centerY()
                        .focusReturn("knobs-side-panel")
                        .child(
                            textInput(key: "knobs-filter-input", effectiveEditKP)
                                .label("Filter knobs")
                                .grow(1)
                                .minW(0)
                                .font(PanelTypography.label)
                                .singleLine()
                                .color(style.fg)
                                .caret(style.fg2, selection: style.fg.alpha(0.22))
                                .onInputKey { state, ev, tx in
                                    if KnobTree.filterKey(&state[keyPath: keyPath], groups: groups, plan: plan, event: ev) {
                                        revealSideRow(state[keyPath: keyPath], plan: plan, tx: &tx)
                                        tx.instant()
                                        return true
                                    }
                                    return false
                                }
                                .onChange { state, newText, tx in
                                    tx.instant()
                                    state[keyPath: keyPath].query = newText
                                    if customEditKP != nil {
                                        state[keyPath: keyPath].syncEdit()
                                    }
                                    state[keyPath: keyPath].kbd = true
                                    KnobTree.refilter(&state[keyPath: keyPath], groups: groups, before: plan)
                                }
                        )
                )
            if !knobs.query.isEmpty {
                r = r.child(text(countLabel).font(PanelTypography.value).color(style.fg3))
            }
            return r
        }
        var pill: El<State> = El<State>(direction: .row)
            .key("knobs-filter-pill").traceKey("knobs-filter")
            .wFull()
            .h(28)
            .px(sidePad)
            .gap(8)
            .rounded(7)
            .bg(style.inset)
            .centerY()
            .onClick { state, tx in
                tx.instant()
                state[keyPath: keyPath].kbd = true
                state[keyPath: keyPath].startFilter()
                if let customKP = customEditKP {
                    state[keyPath: customKP].setText(state[keyPath: keyPath].query)
                    state[keyPath: customKP].selectAll()
                }
                tx.focus("knobs-filter-input")
            }
            .child(text(knobs.query.isEmpty ? "Press / to filter" : knobs.query)
                .font(PanelTypography.label).color(knobs.query.isEmpty ? style.fg3 : style.fg)
                .truncateFade().shrink(1))
        if !knobs.query.isEmpty {
            pill = pill.child(spacer()).child(text(countLabel).font(PanelTypography.value).color(style.fg3))
        }
        return pill
    }

    private static func sideTabsBar<State>(
        plan: KnobTreePlan,
        style: KnobStyle,
        keyPath: WritableKeyPath<State, Knobs>
    ) -> El<State> {
        var tabRow: El<State> = row().key("knobs-side-tabs").traceKey("knobs-tabs").wFull().flexWrap().gap(14).px(sidePad)
        for (i, (tabName, isOnScreen)) in plan.tabs.enumerated() {
            let selected = plan.tab == tabName
            let color = selected ? style.fg : (isOnScreen ? style.fg2 : style.fg3)
            let tab: El<State> = col()
                .key("knobs-side-tab-\(i)").traceKey("knobs-tab-\(i)").role(.tab).label(tabName).itemSelected(selected)
                .h(26)
                .onClick { state, tx in
                    tx.instant()
                    state[keyPath: keyPath].tab = tabName
                    state[keyPath: keyPath].treeAt = nil
                }
                .child(spacer())
                .child(text(tabName).font(PanelTypography.chip).color(color))
                .child(spacer())
                .child(el().key("bar").wFull().h(1.5).rounded(1).bg(selected ? style.handle : .transparent))
            tabRow = tabRow.child(tab)
        }
        return tabRow
    }

    private static func sideSections<State>(
        knobs: Knobs,
        groups: [KnobGroup],
        plan: KnobTreePlan,
        cardWidth: Float,
        style: KnobStyle,
        keyPath: WritableKeyPath<State, Knobs>
    ) -> [El<State>] {
        var out: [El<State>] = []
        for (si, sec) in plan.sections.enumerated() {
            // Keep the complete subtree mounted under the clip as it rolls shut.
            func groupsColumn(_ column: El<State>, sticky: Float) -> El<State> {
                var box = column
                for sub in sec.subs {
                    box = box.child(sideGroupSection(knobs: knobs, groups: groups, sub: sub,
                        sticky: sticky, cardWidth: cardWidth, style: style, keyPath: keyPath))
                }
                return box
            }
            switch sec.head {
            case .page(let pageName):
                let on = knobs.kbd && knobs.treeAt == .page(pageName)
                let count = sec.subs.reduce(0) { $0 + groups[$1.groupIndex].knobs.count }
                var header: El<State> = row()
                    .key("knobs-sec-page-\(si)").role(.button).label(pageName).expanded(sec.open)
                    .wFull().h(34).px(sidePad).gap(7).centerY()
                    .rounded(7).bg(on ? style.fillHover : style.bg).stickyTop()
                    .onClick { state, tx in
                        tx.motion(state[keyPath: keyPath].foldSpring())
                        state[keyPath: keyPath].setFolded(pageName, sec.open)
                        state[keyPath: keyPath].treeAt = .page(pageName)
                        state[keyPath: keyPath].kbd = true
                    }
                    .child(text(pageName).font(PanelTypography.page).color(sec.seen ? style.fg : style.fg2)
                        .truncateFade().shrink(1))
                if sec.seen { header = header.child(sideSeenMark(style)) }
                header = header.child(spacer())
                    .child(text(String(count)).font(PanelTypography.value).color(sec.open ? style.fg3 : style.fg2))
                var body: El<State> = col().key("body").wFull().clipSoft(0)
                if !sec.open { body = body.h(0) }
                let index = groups.firstIndex { $0.page == pageName } ?? si
                out.append(col().key("knobs-page-\(index)").wFull()
                    .child(header).child(groupsColumn(body, sticky: 34)))
            case .caption(let cap):
                let title: El<State> = row().key("cap").wFull().h(28).px(sidePad).itemsEnd().pb(6)
                    .child(text(cap.uppercased()).font(PanelTypography.sectionCaption).color(style.fg3))
                out.append(groupsColumn(col().key("knobs-cap-\(cap)").wFull().child(title), sticky: 0))
            case .bare:
                out.append(groupsColumn(col().key("knobs-bare").wFull(), sticky: 0))
            }
        }
        return out
    }

    private static func sideSeenMark<State>(_ style: KnobStyle) -> El<State> {
        el().key("seen").size(5, 5).rounded(2.5).bg(style.fg3)
    }

    private static func sideGroupSection<State>(
        knobs: Knobs,
        groups: [KnobGroup],
        sub: KnobTreeSub,
        sticky: Float,
        cardWidth: Float,
        style: KnobStyle,
        keyPath: WritableKeyPath<State, Knobs>
    ) -> El<State> {
        let g = groups[sub.groupIndex]
        let gi = sub.groupIndex
        let titleText = sub.full && !g.under.isEmpty ? "\(g.under) · \(g.name)" : g.name
        let hovered = knobs.hoverGroup == g.name
        let lit = hovered || knobs.group == g.name
        let mark: Int? = if knobs.kbd, case .knob(let atG, let atI) = knobs.treeAt, atG == gi { atI } else { nil }

        var header: El<State> = El<State>(direction: .row)
            .key("knobs-sub-head-\(gi)").traceKey("head")
            .role(.button)
            .label(titleText).expanded(sub.open)
            .wFull()
            .h(30)
            .pl(sidePad + (sticky > 0 ? 12 : 0)).pr(sidePad)
            .gap(7)
            .centerY()
            .rounded(7)
            .bg(knobs.kbd && knobs.treeAt == .group(gi) ? style.fillHover : style.bg)
            .stickyTop(sticky)
            .onHover { state, inside, tx in
                tx.instant()
                if inside {
                    state[keyPath: keyPath].hoverGroup = g.name
                } else if state[keyPath: keyPath].hoverGroup == g.name {
                    state[keyPath: keyPath].hoverGroup = nil
                }
            }
            .onClick { state, tx in
                tx.motion(state[keyPath: keyPath].foldSpring())
                state[keyPath: keyPath].setFolded(g.name, sub.open)
                state[keyPath: keyPath].treeAt = .group(gi)
                state[keyPath: keyPath].kbd = true
                if !sub.open {
                    state[keyPath: keyPath].group = g.name
                }
            }
            .onSecondaryClick { state, _, tx in
                tx.instant()
                state[keyPath: keyPath].reset(g)
            }
            .child(text(titleText).font(PanelTypography.group).color(lit ? style.fg : style.fg2)
                .truncateFade().shrink(1))
        if sub.seen && !sub.full { header = header.child(sideSeenMark(style)) }
        header = header.child(spacer())

        if hovered {
            header = header.gap(2).pr(sidePad - 6)
                .child(
                    iconButton(
                        key: "knobs-sec-\(gi)-random",
                        label: "Random", svg: KnobIcons.random,
                        style: style
                    ) { state, tx in
                        tx.instant()
                        state[keyPath: keyPath].random(g)
                    }
                )
                .child(
                    iconButton(
                        key: "knobs-sec-\(gi)-reset",
                        label: "Reset", svg: KnobIcons.reset,
                        enabled: knobs.canReset(g),
                        style: style
                    ) { state, tx in
                        tx.instant()
                        state[keyPath: keyPath].reset(g)
                    }
                )
        } else {
            header = header.child(
                text("\(sub.knobs.count)")
                    .font(PanelTypography.value)
                    .color(sub.open ? style.fg3 : style.fg2)
            )
        }

        var body: El<State> = col()
            .key("knobs-sec-\(gi)-body").traceKey("body")
            .wFull()
            .clipSoft(0)
            .child(
                knobCard(
                    knobs: knobs,
                    group: g,
                    groupIndex: gi,
                    knobIndices: sub.knobs,
                    markedIndex: mark,
                    cardWidth: cardWidth,
                    style: style,
                    keyPath: keyPath
                ).mb(sideInset)
            )
        if !sub.open {
            body = body.h(0)
        }

        return col()
            .key("knobs-sec-\(gi)")
            .wFull()
            .child(header)
            .child(body)
    }

    private static func describedKnob(knobs: Knobs, groups: [KnobGroup]) -> Knob? {
        if let hot = knobs.hot {
            for g in groups {
                if let match = g.knobs.first(where: { $0.name == hot }) {
                    return match
                }
            }
        }
        if knobs.kbd, case .knob(let gi, let ki) = knobs.treeAt,
           groups.indices.contains(gi), groups[gi].knobs.indices.contains(ki) {
            return groups[gi].knobs[ki]
        }
        return nil
    }

    private static func sideAboutFooter<State>(
        knobs: Knobs,
        groups: [KnobGroup],
        style: KnobStyle
    ) -> El<State> {
        var box: El<State> = col()
            .key("knobs-about")
            .wFull()
            .h(64)
            .px(sideInset + sidePad)
            .pt(8)
            .gap(2)

        guard let d = describedKnob(knobs: knobs, groups: groups) else {
            return box.child(
                text("↑↓ move   ←→ fold, open or change   1–9 pick   / filter")
                    .font(PanelTypography.label).wrap()
                    .color(style.fg3)
            )
        }

        box = box.child(text(d.title).font(PanelTypography.chipOn).color(style.fg2).truncateFade())
        if !d.describe.isEmpty {
            box = box.child(
                text(d.describe)
                    .key("knobs-about-line")
                    .font(PanelTypography.label).wrap()
                    .color(style.fg3)
            )
        }
        let optIdx: Int? = if let ho = knobs.hotOpt, ho.0 == d.name {
            ho.1
        } else if !d.labels.isEmpty {
            Int(knobs.get(d).rounded())
        } else {
            nil
        }
        if let j = optIdx, d.labels.indices.contains(j) {
            let hint = d.hint(at: j)
            if !hint.isEmpty {
                box = box.child(
                    text("\(d.labels[j]): \(hint)")
                        .key("knobs-about-option")
                        .font(PanelTypography.label)
                        .color(style.fg2)
                        .truncateFade()
                )
            }
        }
        return box
    }

    // MARK: - Header, Group Tabs, Presets, Knob Rows

    private static func headerBar<State>(
        knobs: Knobs,
        groups: [KnobGroup],
        current: KnobGroup?,
        style: KnobStyle,
        keyPath: WritableKeyPath<State, Knobs>,
        pin: Vec2? = nil,
        bounds: KnobPanelBounds? = nil,
        side: Bool = false
    ) -> El<State> {
        let canUndo = knobs.canUndo
        let canReset = current.map { knobs.canReset($0) } ?? false
        var bar: El<State> = row().key("knobs-header").traceKey("knobs-head").wFull().h(22).gap(2).centerY()
        if let pin {
            bar = bar.h(KnobPanelBounds.headerHeight).pt(10).pb(4).pl(12).pr(10).gap(2)
                .child(dragHandle(knobs, pin: pin, bounds: bounds, keyPath: keyPath))
        }
        let title = pin != nil && groups.count != 1 ? "Knobs" : (current?.name ?? (side ? "Pick a part" : "Knobs"))
        bar = bar.child(text(title).font(PanelTypography.title).color(style.fg).truncateFade().shrink(1).minW(0))
            .child(spacer())

        if side || groups.count > 1 {
            bar = bar.child(iconButton(
                key: "knobs-btn-target", traceKey: "knobs-repick",
                label: "Pick a part", svg: KnobIcons.target,
                highlighted: knobs.picking,
                style: style
            ) { state, tx in
                tx.settle()
                if state[keyPath: keyPath].picking {
                    state[keyPath: keyPath].picking = false
                } else {
                    state[keyPath: keyPath].pickRegion()
                }
            })
        }

        if let g = current {
            bar = bar
                .child(iconButton(key: "knobs-btn-random", traceKey: "knobs-random", label: "Random", svg: KnobIcons.random, style: style) { state, tx in
                    tx.instant()
                    state[keyPath: keyPath].random(g)
                })
                .child(iconButton(key: "knobs-btn-reset", traceKey: "knobs-reset", label: "Reset", svg: KnobIcons.reset, enabled: canReset, style: style) { state, tx in
                    guard state[keyPath: keyPath].canReset(g) else { return }
                    tx.instant()
                    state[keyPath: keyPath].reset(g)
                })
        }

        bar = bar.child(iconButton(
            key: "knobs-btn-undo", traceKey: "knobs-undo",
            label: "Undo", svg: KnobIcons.undo,
            enabled: canUndo,
            style: style
        ) { state, tx in
            guard state[keyPath: keyPath].canUndo else { return }
            tx.instant()
            state[keyPath: keyPath].undo()
        })

        bar = bar.child(iconButton(key: "knobs-btn-copy", traceKey: "knobs-copy", label: "Copy values", svg: KnobIcons.copy, style: style) { state, tx in
            let k = state[keyPath: keyPath]
            let selected = k.current(in: groups).map { [$0] } ?? groups
            tx.copyText(selected.map { k.code($0) }.joined(separator: "\n"))
        })

        if let diskURL = knobs.diskURL {
            bar = bar
                .child(
                    row()
                        .key("knobs-btn-save-disk")
                        .role(.button)
                        .px(6)
                        .h(22)
                        .rounded(5)
                        .center()
                        .bg(style.inset)
                        .hover(style.fillHover)
                        .onClick { state, tx in
                            tx.instant()
                            try? state[keyPath: keyPath].save(to: diskURL)
                        }
                        .child(text("Save").font(PanelTypography.chip).color(style.fg2))
                )
                .child(
                    row()
                        .key("knobs-btn-load-disk")
                        .role(.button)
                        .px(6)
                        .h(22)
                        .rounded(5)
                        .center()
                        .bg(style.inset)
                        .hover(style.fillHover)
                        .onClick { state, tx in
                            tx.instant()
                            try? state[keyPath: keyPath].load(from: diskURL)
                        }
                        .child(text("Load").font(PanelTypography.chip).color(style.fg2))
                )
        }

        return bar
    }

    private static func groupTabs<State>(
        knobs: Knobs,
        groups: [KnobGroup],
        current: KnobGroup?,
        style: KnobStyle,
        keyPath: WritableKeyPath<State, Knobs>
    ) -> El<State> {
        guard groups.count > 1 else { return El<State>(direction: .row).key("knobs-tabs-empty") }
        var strip: El<State> = row()
            .key("knobs-group-tabs")
            .wFull()
            .gap(2)
            .p(2)
            .rounded(8)
            .bg(style.inset)
        for (i, g) in groups.enumerated() {
            let selected = current?.name == g.name
            strip = strip.child(
                El<State>(direction: .row)
                    .key("knobs-group-tab-\(i)")
                    .role(.tab)
                    .label(g.name).itemSelected(selected)
                    .grow(1)
                    .h(24)
                    .px(8)
                    .rounded(6)
                    .bg(selected ? style.raised : .transparent)
                    .hover(style.fillHover)
                    .center()
                    .onHover { state, inside, tx in
                        tx.settle()
                        state[keyPath: keyPath].hoverGroup = inside ? g.name : nil
                    }
                    .onClick { state, tx in
                        tx.settle()
                        state[keyPath: keyPath].pick(g.name)
                    }
                    .child(text(g.name).font(selected ? PanelTypography.chipOn : PanelTypography.chip).color(selected ? style.fg : style.fg3))
            )
        }
        return strip
    }

    private static func presetTray<State>(
        knobs: Knobs,
        group: KnobGroup,
        style: KnobStyle,
        keyPath: WritableKeyPath<State, Knobs>
    ) -> El<State> {
        let activeName = knobs.activePreset(group)
        var entries: [(name: String, saved: Bool)] = [(RuneKnobsDefaults.defaultPresetName, false)]
        entries.append(contentsOf: group.presets.map { ($0.name, false) })
        if let savedList = knobs.saved[group.name] {
            entries.append(contentsOf: savedList.map { ($0.name, true) })
        }

        var tray: El<State> = row()
            .key("knobs-presets")
            .wFull()
            .flexWrap()
            .gap(2)
            .p(2)
            .rounded(8)
            .bg(style.inset)

        for (i, entry) in entries.enumerated() {
            let on = entry.name == activeName
            let drifted = on && knobs.drifted(group, name: entry.name)
            let shown = (entry.name == RuneKnobsDefaults.defaultPresetName) ? group.defaultLabel : entry.name
            var chip: El<State> = row()
                .key("knobs-preset-\(i)")
                .role(.button)
                .label(shown)
                .grow(1)
                .minW(52)
                .h(24)
                .px(8)
                .gap(5)
                .center()
                .rounded(6)
                .bg(on ? style.raised : .transparent)
                .hover(style.fillHover)
                .onClick { state, tx in
                    tx.settle()
                    state[keyPath: keyPath].apply(group, name: entry.name)
                }
                .child(text(shown).font(PanelTypography.chip).color(on ? style.fg : style.fg2))
            if drifted {
                chip = chip.child(el().key("drift").size(4, 4).rounded(2).bg(style.fg3))
            }
            if entry.saved {
                chip = chip.help("Right-click to delete").onSecondaryClick { state, _, tx in
                    tx.settle()
                    state[keyPath: keyPath].deletePreset(group, name: entry.name)
                }
            }
            tray = tray.child(chip)
        }

        tray = tray.child(
            El<State>(direction: .row)
                .key("knobs-save")
                .role(.button)
                .label("Save preset").help("Save preset")
                .w(28)
                .h(24)
                .center()
                .rounded(6)
                .hover(style.fillHover)
                .onClick { state, tx in
                    tx.settle()
                    state[keyPath: keyPath].savePreset(group)
                }
                .child(text("+").font(PanelTypography.title).color(style.fg3))
        )
        return tray
    }

    private static func knobCard<State>(
        knobs: Knobs,
        group: KnobGroup,
        groupIndex: Int,
        knobIndices: [Int],
        markedIndex: Int?,
        cardWidth: Float = 280,
        inline: Bool = false,
        style: KnobStyle,
        keyPath: WritableKeyPath<State, Knobs>
    ) -> El<State> {
        let measuredCardW = Rune.layoutWith("knobs-card") { $0[2].rounded() } ?? cardWidth
        var card: El<State> = col()
            .key("knobs-card")
            .wFull()
            .rounded(8)
            .bg(style.fill)
            .clip(true)

        for (n, idx) in knobIndices.enumerated() {
            let d = group.knobs[idx]
            var r: El<State> = switch d.kind {
            case .bool:
                boolRow(knobs: knobs, group: group, groupIndex: groupIndex, index: idx, knob: d, style: style, keyPath: keyPath)
            case .select:
                choiceRow(knobs: knobs, group: group, groupIndex: groupIndex, index: idx, knob: d, cardWidth: measuredCardW, inline: inline, style: style, keyPath: keyPath)
            case .color:
                colorRow(knobs: knobs, group: group, groupIndex: groupIndex, index: idx, knob: d, style: style, keyPath: keyPath)
            case .text:
                textRow(knobs: knobs, group: group, groupIndex: groupIndex, index: idx, knob: d, style: style, keyPath: keyPath)
            case .vec2:
                vec2Row(knobs: knobs, group: group, groupIndex: groupIndex, index: idx, knob: d, style: style, keyPath: keyPath)
            case .spring:
                springRow(knobs: knobs, group: group, groupIndex: groupIndex, index: idx, knob: d, style: style, keyPath: keyPath)
            case .float, .int:
                sliderRow(knobs: knobs, group: group, groupIndex: groupIndex, index: idx, knob: d, style: style, keyPath: keyPath)
            }

            if markedIndex == idx {
                r = r.bg(style.fillHover)
            }
            if n > 0 {
                r = r.child(el().key("rule-\(n)").traceKey("rule").absolute(x: 0, y: 0).wFull().h(0.5).bg(style.rule))
            }
            // One control, with its Swift name and the portable per-group index.
            card = card.child(r.traceKey("knobs-knob-\(idx)"))
        }
        return card
    }

    // MARK: - Individual Knob Row Builders

    private static func sliderRow<State>(
        knobs: Knobs,
        group: KnobGroup,
        groupIndex: Int,
        index: Int,
        knob: Knob,
        style: KnobStyle,
        keyPath: WritableKeyPath<State, Knobs>
    ) -> El<State> {
        let val = knobs.get(knob)
        let rawSpan = knob.max - knob.min
        let frac: Float
        if rawSpan > 0 && rawSpan.isFinite && val.isFinite && knob.min.isFinite {
            let rawFrac = (val - knob.min) / max(1e-5, rawSpan)
            frac = rawFrac.isFinite ? min(max(rawFrac, 0), 1) : 0
        } else {
            frac = 0
        }
        let isDragging = knobs.drag == knob.name
        let isHot = knobs.hot == knob.name
        let changed = abs(val - knob.default) > 1e-4
        let trackFill = isDragging ? style.sliderActive : (isHot ? style.sliderHover : style.slider)
        let formatted = knob.kind == .int ? "\(Int(val.rounded()))" : trimFloat(val)

        var slider: El<State> = el()
            .key("knob-\(knob.name)")
            .role(.slider)
            .label(knob.title).a11yValue(formatted)
        if knob.min.isFinite, knob.max.isFinite, knob.min <= knob.max, val.isFinite {
            slider = slider.rangeValue(val, min: knob.min, max: knob.max)
            if knob.step.isFinite, knob.step > 0 { slider = slider.rangeStep(knob.step) }
        }
        return slider
            .wFull()
            .h(32)
            .bg(isHot || isDragging ? style.fillHover : .transparent)
            .onHover { state, inside, tx in
                tx.instant()
                if inside {
                    state[keyPath: keyPath].hot = knob.name
                } else if state[keyPath: keyPath].hot == knob.name {
                    state[keyPath: keyPath].hot = nil
                }
            }
            .onSecondaryClick { state, _, tx in
                tx.instant()
                state[keyPath: keyPath].touch(group: group.name, groupIndex: groupIndex, knobIndex: index)
                state[keyPath: keyPath].resetKnob(knob)
            }
            .onDrag { state, drag, tx in
                tx.instant()
                let w = max(1, drag.size.x)
                let t = min(max(drag.local.x / w, 0), 1)
                let nextVal = knob.min + t * (knob.max - knob.min)
                if state[keyPath: keyPath].drag != knob.name {
                    state[keyPath: keyPath].checkpoint()
                    state[keyPath: keyPath].touch(group: group.name, groupIndex: groupIndex, knobIndex: index)
                    state[keyPath: keyPath].drag = knob.name
                }
                state[keyPath: keyPath].set(knob, nextVal)
            }
            .onDragEnd { state, _, tx in
                tx.instant()
                if state[keyPath: keyPath].drag == knob.name {
                    state[keyPath: keyPath].drag = nil
                }
            }
            .child(
                El<State>(direction: .row)
                    .key("fill")
                    .absolute(x: 0, y: 0)
                    .wFrac(frac)
                    .h(32)
                    .bg(trackFill)
                    .child(spacer())
                    .child(
                        el()
                            .key("handle")
                            .w(3)
                            .minW(3)
                            .h(20)
                            .mt(6)
                            .rounded(1.5)
                            .bg(style.handle)
                            .opacity(isDragging ? 0.95 : (isHot ? 0.65 : 0))
                    )
            )
            .child(
                El<State>(direction: .row)
                    .key("text")
                    .absolute(x: 0, y: 0)
                    .wFull()
                    .h(32)
                    .px(10)
                    .gap(8)
                    .center()
                    .child(text(knob.title).font(PanelTypography.label).color(style.fg2).truncateFade().shrink(1))
                    .child(spacer())
                    .child(text(formatted).font(PanelTypography.value).color(isHot || isDragging || changed ? style.fg : style.fg2))
            )
    }

    private static func choiceOptionCell<State>(
        knobs: Knobs,
        group: KnobGroup,
        groupIndex: Int,
        index: Int,
        knob: Knob,
        optIdx: Int,
        optLabel: String,
        cellWidth: Float?,
        keyed: Bool,
        settledIdx: Int?,
        selectedIdx: Int,
        style: KnobStyle,
        keyPath: WritableKeyPath<State, Knobs>
    ) -> El<State> {
        let on = optIdx == selectedIdx
        var opt: El<State> = El<State>(direction: .row)
            .key("knob-\(knob.name)-opt-\(optIdx)").traceKey("opt-\(optIdx)")
            .role(.button)
            .label(optLabel).itemSelected(on)
            .h(22)
            .px(7)
            .gap(5)
            .center()
            .rounded(5)
            .bg(on ? style.raised : .transparent)
            .hover(style.fillHover)
            .onHover { state, inside, tx in
                tx.instant()
                if inside {
                    state[keyPath: keyPath].hot = knob.name
                    state[keyPath: keyPath].hotOpt = (knob.name, optIdx)
                } else if state[keyPath: keyPath].hotOpt?.0 == knob.name && state[keyPath: keyPath].hotOpt?.1 == optIdx {
                    state[keyPath: keyPath].hotOpt = nil
                }
            }
            .onClick { state, tx in
                tx.instant()
                state[keyPath: keyPath].touch(group: group.name, groupIndex: groupIndex, knobIndex: index)
                state[keyPath: keyPath].change(knob, Float(optIdx))
            }
            .child(text(optLabel).font(PanelTypography.chip).color(on ? style.fg : style.fg2)
                .truncateFade().shrink(1))
        if settledIdx == optIdx {
            opt = opt.child(el().key("current").size(4, 4).rounded(2).bg(style.fg3))
        }
        if keyed && PanelTypography.numberKeys.indices.contains(optIdx) {
            opt = opt.child(
                text(PanelTypography.numberKeys[optIdx])
                    .key("digit")
                    .font(PanelTypography.digit)
                    .color(style.fg3)
                    .absolute(x: 1.5, y: 1.5)
            )
        }
        if let cw = cellWidth {
            opt = opt.w(cw)
        }
        return opt
    }

    private static func choiceRow<State>(
        knobs: Knobs,
        group: KnobGroup,
        groupIndex: Int,
        index: Int,
        knob: Knob,
        cardWidth: Float,
        inline: Bool,
        style: KnobStyle,
        keyPath: WritableKeyPath<State, Knobs>
    ) -> El<State> {
        let selectedIdx = Int(knobs.get(knob).rounded())
        let settledIdx = knobs.settled?[knob.name].map { Int(knob.clamp($0).rounded()) }
        let shape = RuneKnobs.choiceShape(knob, cardWidth: cardWidth, showSettledDot: settledIdx != nil)
        let menuOpen = knobs.choiceOpen(group: group.name, knob: knob.name)
        let trigger = choiceTrigger(knobs: knobs, group: group, groupIndex: groupIndex, index: index, knob: knob,
                                    cardWidth: cardWidth, selected: selectedIdx, settled: settledIdx, style: style,
                                    keyPath: keyPath)
        let dropdown = (shape != .inline || knob.labels.count > 4) && !inline
        let keyed: Bool = if case .knob(let atG, let atI) = knobs.treeAt, atG == groupIndex, atI == index { true } else { false }

        func buildGrid(cols: Int) -> El<State> {
            let optGap: Float = 2
            let well: Float = 2
            let pad: Float = 10
            let room = max(40, cardWidth - 2 * (pad - 6) - 2 * well)
            let cw = max(20, (room - optGap * Float(max(0, cols - 1))) / Float(max(1, cols)))
            var grid: El<State> = col().key("seg").wFull().p(well).gap(optGap).rounded(7).bg(style.inset)
            var r = 0
            while r * cols < knob.labels.count {
                var line: El<State> = row().key("line-\(r)").gap(optGap)
                for c in 0..<cols {
                    let j = r * cols + c
                    if j < knob.labels.count {
                        line = line.child(
                            choiceOptionCell(
                                knobs: knobs, group: group, groupIndex: groupIndex, index: index,
                                knob: knob, optIdx: j, optLabel: knob.labels[j], cellWidth: cw,
                                keyed: keyed, settledIdx: settledIdx, selectedIdx: selectedIdx,
                                style: style, keyPath: keyPath
                            )
                        )
                    }
                }
                grid = grid.child(line)
                r += 1
            }
            return grid
        }

        let inner: El<State>
        if dropdown {
            inner = row().key("knob-\(knob.name)").wFull().h(36).pl(10).pr(6).gap(8).centerY()
                .child(text(knob.title).font(PanelTypography.label).color(style.fg2).truncateFade().shrink(1).minW(0))
                .child(spacer()).child(trigger)
        } else {
            inner = switch shape {
            case .inline:
                {
                    let anchor = menuOpen ? choiceAnchor(groupIndex, index) : "seg"
                    var seg: El<State> = row().key(anchor).h(26).p(2).gap(2).rounded(7).bg(style.inset)
                    for (optIdx, optLabel) in knob.labels.enumerated() {
                        seg = seg.child(
                            choiceOptionCell(
                                knobs: knobs, group: group, groupIndex: groupIndex, index: index,
                                knob: knob, optIdx: optIdx, optLabel: optLabel, cellWidth: nil,
                                keyed: keyed, settledIdx: settledIdx, selectedIdx: selectedIdx,
                                style: style, keyPath: keyPath
                            )
                        )
                    }
                    return El<State>(direction: .row)
                        .key("knob-\(knob.name)")
                        .wFull()
                        .h(36)
                        .pl(10)
                        .pr(6)
                        .gap(8)
                        .centerY()
                        .child(text(knob.title).font(PanelTypography.label).color(style.fg2)
                            .truncateFade().shrink(1).minW(0))
                        .child(spacer())
                        .child(seg)
                }()
            case .grid(let cols):
                col()
                    .key("knob-\(knob.name)")
                    .wFull()
                    .px(4)
                    .pb(6)
                    .child(
                        El<State>(direction: .row)
                            .key("head")
                            .wFull()
                            .h(30)
                            .px(6)
                            .center()
                            .child(text(knob.title).font(PanelTypography.label).color(style.fg2).truncateFade().shrink(1).minW(0))
                            .child(spacer()).child(trigger)
                    )
                    .child(buildGrid(cols: cols))
            case .long(let cols):
                {
                    let open = knobs.expanded == knob.name
                    let n = max(1, knob.labels.count)
                    let curLabel = knob.labels.indices.contains(selectedIdx) ? knob.labels[selectedIdx] : ""
                    let stepper: El<State> = row()
                        .key("stepper")
                        .h(26)
                        .p(2)
                        .gap(2)
                        .center()
                        .rounded(7)
                        .bg(style.inset)
                        .child(
                            El<State>(direction: .row)
                                .key("prev")
                                .role(.button)
                                .label("Previous \(knob.title)")
                                .size(22, 22)
                                .center()
                                .rounded(5)
                                .hover(style.fillHover)
                                .onClick { state, tx in
                                    tx.instant()
                                    state[keyPath: keyPath].touch(group: group.name, groupIndex: groupIndex, knobIndex: index)
                                    let cur = Int(state[keyPath: keyPath].get(knob).rounded())
                                    let next = ((cur - 1) % n + n) % n
                                    state[keyPath: keyPath].change(knob, Float(next))
                                }
                                .child(text("‹").font(PanelTypography.chip).color(style.fg2))
                        )
                        .child(
                            El<State>(direction: .row)
                                .key(choiceAnchor(groupIndex, index))
                                .role(.button)
                                .label("\(knob.title): \(curLabel)").expanded(open)
                                .h(22)
                                .px(8)
                                .gap(6)
                                .center()
                                .rounded(5)
                                .bg(menuOpen || open ? style.raised : .transparent)
                                .hover(style.fillHover)
                                .onClick { state, tx in
                                    tx.instant()
                                    state[keyPath: keyPath].touch(group: group.name, groupIndex: groupIndex, knobIndex: index)
                                    state[keyPath: keyPath].toggleChoice(group: group.name, knob: knob)
                                }
                                .child(text(curLabel).font(PanelTypography.chip).color(style.fg))
                                .child(text("\(selectedIdx + 1)/\(n)").font(PanelTypography.value).color(style.fg3))
                        )
                        .child(
                            El<State>(direction: .row)
                                .key("next")
                                .role(.button)
                                .label("Next \(knob.title)")
                                .size(22, 22)
                                .center()
                                .rounded(5)
                                .hover(style.fillHover)
                                .onClick { state, tx in
                                    tx.instant()
                                    state[keyPath: keyPath].touch(group: group.name, groupIndex: groupIndex, knobIndex: index)
                                    let cur = Int(state[keyPath: keyPath].get(knob).rounded())
                                    let next = (cur + 1) % n
                                    state[keyPath: keyPath].change(knob, Float(next))
                                }
                                .child(text("›").font(PanelTypography.chip).color(style.fg2))
                        )
                    let head: El<State> = El<State>(direction: .row)
                        .key("head")
                        .wFull()
                        .h(36)
                        .pl(6)
                        .gap(8)
                        .center()
                        .child(text(knob.title).font(PanelTypography.label).color(style.fg2))
                        .child(spacer())
                        .child(stepper)
                    var box: El<State> = col().key("knob-\(knob.name)").wFull().px(4).child(head)
                    if open {
                        box = box.pb(6).child(buildGrid(cols: cols))
                    }
                    return box
                }()
            }
        }
        return inner
            .onClick { state, tx in
                tx.instant()
                state[keyPath: keyPath].touch(group: group.name, groupIndex: groupIndex, knobIndex: index)
            }
            .onHover { state, inside, tx in
                tx.instant()
                if inside {
                    state[keyPath: keyPath].hot = knob.name
                } else if state[keyPath: keyPath].hot == knob.name {
                    state[keyPath: keyPath].hot = nil
                }
            }
            .onSecondaryClick { state, _, tx in
                tx.instant()
                state[keyPath: keyPath].touch(group: group.name, groupIndex: groupIndex, knobIndex: index)
                state[keyPath: keyPath].resetKnob(knob)
            }
            .onClick { state, tx in
                tx.instant()
                state[keyPath: keyPath].touch(group: group.name, groupIndex: groupIndex, knobIndex: index)
            }
    }

    private static func boolRow<State>(
        knobs: Knobs,
        group: KnobGroup,
        groupIndex: Int,
        index: Int,
        knob: Knob,
        style: KnobStyle,
        keyPath: WritableKeyPath<State, Knobs>
    ) -> El<State> {
        let on = knobs.getBool(knob)
        return El<State>(direction: .row)
            .key("knob-\(knob.name)")
            .role(.checkbox)
            .label(knob.title).checked(on)
            .wFull()
            .h(32)
            .px(10)
            .gap(8)
            .center()
            .onHover { state, inside, tx in
                tx.instant()
                if inside { state[keyPath: keyPath].hot = knob.name }
                else if state[keyPath: keyPath].hot == knob.name { state[keyPath: keyPath].hot = nil }
            }
            .onClick { state, tx in
                tx.settle()
                state[keyPath: keyPath].checkpoint()
                state[keyPath: keyPath].setBool(knob, !on)
                state[keyPath: keyPath].touch(group: group.name, groupIndex: groupIndex, knobIndex: index)
            }
            .onSecondaryClick { state, _, tx in
                tx.instant()
                state[keyPath: keyPath].touch(group: group.name, groupIndex: groupIndex, knobIndex: index)
                state[keyPath: keyPath].resetKnob(knob)
            }
            .child(text(knob.title).font(PanelTypography.label).color(style.fg2))
            .child(spacer())
            .child(
                row()
                    .w(34)
                    .h(18)
                    .p(2)
                    .rounded(9)
                    .bg(on ? style.sliderActive : style.inset)
                    .child(
                        el()
                            .size(14, 14)
                            .rounded(7)
                            .bg(style.handle)
                            .offset(on ? 16 : 0, 0)
                    )
            )
    }

    private static func colorRow<State>(
        knobs: Knobs,
        group: KnobGroup,
        groupIndex: Int,
        index: Int,
        knob: Knob,
        style: KnobStyle,
        keyPath: WritableKeyPath<State, Knobs>
    ) -> El<State> {
        let c = knobs.getColor(knob)
        let isOpen = knobs.expandedColor == knob.name

        let header = El<State>(direction: .row)
            .key("knob-\(knob.name)")
            .role(.button).label(knob.title).a11yValue(c.hexString()).expanded(isOpen)
            .wFull()
            .h(32)
            .px(10)
            .gap(8)
            .center()
            .onHover { state, inside, tx in
                tx.instant()
                if inside { state[keyPath: keyPath].hot = knob.name }
                else if state[keyPath: keyPath].hot == knob.name { state[keyPath: keyPath].hot = nil }
            }
            .onClick { state, tx in
                tx.instant()
                state[keyPath: keyPath].expandedColor = (state[keyPath: keyPath].expandedColor == knob.name) ? nil : knob.name
            }
            .onSecondaryClick { state, _, tx in
                tx.instant()
                state[keyPath: keyPath].touch(group: group.name, groupIndex: groupIndex, knobIndex: index)
                state[keyPath: keyPath].resetKnob(knob)
            }
            .child(text(knob.title).font(PanelTypography.label).color(style.fg2))
            .child(spacer())
            .child(text(c.hexString()).font(PanelTypography.value).color(style.fg3))
            .child(el().size(18, 18).rounded(4).bg(c).border(1, style.border))

        guard isOpen else { return header }

        let presets: [Color] = [
            Color.srgb(0.95, 0.32, 0.30), Color.srgb(0.98, 0.62, 0.22),
            Color.srgb(0.95, 0.82, 0.25), Color.srgb(0.26, 0.78, 0.45),
            Color.srgb(0.22, 0.60, 0.98), Color.srgb(0.62, 0.42, 0.96),
            Color.srgb(0.94, 0.94, 0.96), Color.srgb(0.12, 0.13, 0.16),
        ]
        var swatchBar: El<State> = row().wFull().gap(4).centerY()
        for (pi, preset) in presets.enumerated() {
            swatchBar = swatchBar.child(
                el()
                    .key("knob-\(knob.name)-preset-\(pi)")
                    .role(.button).label("\(knob.title) \(preset.hexString())")
                    .size(16, 16)
                    .rounded(3)
                    .bg(preset)
                    .border(1, style.border)
                    .onClick { state, tx in
                        tx.instant()
                        state[keyPath: keyPath].touch(group: group.name, groupIndex: groupIndex, knobIndex: index)
                        state[keyPath: keyPath].checkpoint()
                        state[keyPath: keyPath].setColor(knob, preset)
                    }
            )
        }

        func channelSlider(_ chLabel: String, channelIndex: Int, value: Float, tint: Color) -> El<State> {
            let trackW: Float = 110
            let pct = min(max(value, 0), 1)
            return row()
                .key("knob-\(knob.name)-ch-\(chLabel)")
                .wFull()
                .h(20)
                .gap(6)
                .centerY()
                .child(text(chLabel).font(PanelTypography.value).color(style.fg3).w(14))
                .child(
                    row()
                        .key("knob-\(knob.name)-track-\(chLabel)")
                        .role(.slider).label("\(knob.title) \(chLabel)")
                        .rangeValue(pct, min: 0, max: 1)
                        .w(trackW)
                        .h(8)
                        .rounded(4)
                        .bg(style.inset)
                        .onDrag { state, drag, tx in
                            tx.instant()
                            let base = state[keyPath: keyPath].getColor(knob)
                            let cur: Float = switch channelIndex {
                            case 0: base.r
                            case 1: base.g
                            case 2: base.b
                            default: base.a
                            }
                            let nextVal = min(max(cur + drag.delta.x / trackW, 0), 1)
                            let updated = Color(
                                r: channelIndex == 0 ? nextVal : base.r,
                                g: channelIndex == 1 ? nextVal : base.g,
                                b: channelIndex == 2 ? nextVal : base.b,
                                a: channelIndex == 3 ? nextVal : base.a
                            )
                            state[keyPath: keyPath].setColor(knob, updated)
                        }
                        .child(el().w(max(2, trackW * pct)).h(8).rounded(4).bg(tint))
                )
                .child(text("\(Int((pct * 255).rounded()))").font(PanelTypography.value).color(style.fg3))
        }

        return col()
            .key("knob-\(knob.name)-wrap")
            .wFull()
            .child(header)
            .child(
                col()
                    .wFull()
                    .px(12)
                    .pb(8)
                    .gap(4)
                    .bg(style.inset.alpha(0.5))
                    .child(swatchBar)
                    .child(channelSlider("R", channelIndex: 0, value: c.r, tint: Color.srgb(0.92, 0.32, 0.32)))
                    .child(channelSlider("G", channelIndex: 1, value: c.g, tint: Color.srgb(0.28, 0.80, 0.45)))
                    .child(channelSlider("B", channelIndex: 2, value: c.b, tint: Color.srgb(0.30, 0.58, 0.96)))
                    .child(channelSlider("A", channelIndex: 3, value: c.a, tint: style.fg2))
            )
    }

    private static func textRow<State>(
        knobs: Knobs,
        group: KnobGroup,
        groupIndex: Int,
        index: Int,
        knob: Knob,
        style: KnobStyle,
        keyPath: WritableKeyPath<State, Knobs>
    ) -> El<State> {
        let knobName = knob.name
        let editAccess = EditAccessor<State>(
            get: { state in
                if let existing = state[keyPath: keyPath].textEdits[knobName],
                   existing.text == state[keyPath: keyPath].getText(knob) {
                    return existing
                }
                return TextEdit(state[keyPath: keyPath].getText(knob))
            },
            set: { state, next in
                state[keyPath: keyPath].textEdits[knobName] = next
                state[keyPath: keyPath].setText(knob, next.text)
            }
        )
        return El<State>(direction: .row)
            .key("knob-\(knob.name)")
            .wFull()
            .h(32)
            .px(10)
            .gap(8)
            .center()
            .onHover { state, inside, tx in
                tx.instant()
                if inside { state[keyPath: keyPath].hot = knob.name }
                else if state[keyPath: keyPath].hot == knob.name { state[keyPath: keyPath].hot = nil }
            }
            .onSecondaryClick { state, _, tx in
                tx.instant()
                state[keyPath: keyPath].touch(group: group.name, groupIndex: groupIndex, knobIndex: index)
                state[keyPath: keyPath].resetKnob(knob)
                state[keyPath: keyPath].textEdits[knobName] = TextEdit(state[keyPath: keyPath].getText(knob))
            }
            .child(text(knob.title).font(PanelTypography.label).color(style.fg2))
            .child(spacer())
            .child(
                textInput(key: "knob-\(knob.name)-input", editAccess)
                    .label(knob.title)
                    .w(120)
                    .h(24)
                    .px(6)
                    .centerY()
                    .rounded(5)
                    .bg(style.inset)
                    .border(1, style.border)
                    .font(PanelTypography.value)
                    .color(style.fg)
            )
    }

    private static func vec2Row<State>(
        knobs: Knobs,
        group: KnobGroup,
        groupIndex: Int,
        index: Int,
        knob: Knob,
        style: KnobStyle,
        keyPath: WritableKeyPath<State, Knobs>
    ) -> El<State> {
        let v = knobs.getVec2(knob)
        let lo = knob.min
        let hi = knob.max > knob.min ? knob.max : (knob.min + 100)
        let span = max(0.001, hi - lo)
        let padSize: Float = 44
        let nx = min(max((v.x - lo) / span, 0), 1)
        let ny = min(max((v.y - lo) / span, 0), 1)

        let dragPad: El<State> = el()
            .key("knob-\(knob.name)-pad")
            .label(knob.title).a11yValue("(\(trimFloat(v.x)), \(trimFloat(v.y)))")
            .size(padSize, padSize)
            .rounded(6)
            .bg(style.inset)
            .border(1, style.border)
            .onDrag { state, drag, tx in
                tx.instant()
                let cur = state[keyPath: keyPath].getVec2(knob)
                let nextX = min(max(cur.x + (drag.delta.x / padSize) * span, lo), hi)
                let nextY = min(max(cur.y + (drag.delta.y / padSize) * span, lo), hi)
                state[keyPath: keyPath].setVec2(knob, Vec2(nextX, nextY))
            }
            .child(
                el()
                    .absolute(x: max(2, min(padSize - 8, nx * (padSize - 8))),
                              y: max(2, min(padSize - 8, ny * (padSize - 8))))
                    .size(6, 6)
                    .rounded(3)
                    .bg(style.fg)
            )

        return El<State>(direction: .row)
            .key("knob-\(knob.name)")
            .wFull()
            .py(6)
            .px(10)
            .gap(8)
            .centerY()
            .onHover { state, inside, tx in
                tx.instant()
                if inside { state[keyPath: keyPath].hot = knob.name }
                else if state[keyPath: keyPath].hot == knob.name { state[keyPath: keyPath].hot = nil }
            }
            .onSecondaryClick { state, _, tx in
                tx.instant()
                state[keyPath: keyPath].touch(group: group.name, groupIndex: groupIndex, knobIndex: index)
                state[keyPath: keyPath].resetKnob(knob)
            }
            .child(
                col()
                    .gap(2)
                    .child(text(knob.title).font(PanelTypography.label).color(style.fg2))
                    .child(text("(\(trimFloat(v.x)), \(trimFloat(v.y)))").font(PanelTypography.value).color(style.fg3))
            )
            .child(spacer())
            .child(dragPad)
    }

    private static func springRow<State>(
        knobs: Knobs,
        group: KnobGroup,
        groupIndex: Int,
        index: Int,
        knob: Knob,
        style: KnobStyle,
        keyPath: WritableKeyPath<State, Knobs>
    ) -> El<State> {
        let s = knobs.getSpring(knob)
        let trackW: Float = 100
        let durPct = min(max((s.duration - 0.05) / 1.45, 0), 1)
        let bouncePct = min(max((s.bounce + 0.5) / 1.4, 0), 1)

        let presets: [(String, Float, Float)] = [
            ("Snap", 0.22, 0.0),
            ("Soft", 0.45, 0.0),
            ("Bouncy", 0.38, 0.35),
        ]
        var presetRow: El<State> = row().gap(4)
        for (label, d, b) in presets {
            presetRow = presetRow.child(
                row()
                    .key("knob-\(knob.name)-sp-\(label)")
                    .role(.button).label("\(knob.title) \(label)")
                    .px(6)
                    .py(2)
                    .rounded(4)
                    .bg(style.inset)
                    .hover(style.fillHover)
                    .onClick { state, tx in
                        tx.instant()
                        state[keyPath: keyPath].touch(group: group.name, groupIndex: groupIndex, knobIndex: index)
                        state[keyPath: keyPath].checkpoint()
                        state[keyPath: keyPath].setSpring(knob, Spring(duration: d, bounce: b))
                    }
                    .child(text(label).font(PanelTypography.value).color(style.fg2))
            )
        }

        return El<State>(direction: .column)
            .key("knob-\(knob.name)")
            .wFull()
            .px(10)
            .py(6)
            .gap(4)
            .onHover { state, inside, tx in
                tx.instant()
                if inside { state[keyPath: keyPath].hot = knob.name }
                else if state[keyPath: keyPath].hot == knob.name { state[keyPath: keyPath].hot = nil }
            }
            .onSecondaryClick { state, _, tx in
                tx.instant()
                state[keyPath: keyPath].touch(group: group.name, groupIndex: groupIndex, knobIndex: index)
                state[keyPath: keyPath].resetKnob(knob)
            }
            .child(
                row()
                    .wFull()
                    .centerY()
                    .child(text(knob.title).font(PanelTypography.label).color(style.fg2))
                    .child(spacer())
                    .child(text("\(trimFloat(s.duration))s · \(trimFloat(s.bounce))").font(PanelTypography.value).color(style.fg3))
            )
            .child(
                row()
                    .wFull()
                    .gap(6)
                    .centerY()
                    .child(text("dur").font(PanelTypography.value).color(style.fg3).w(26))
                    .child(
                        row()
                            .key("knob-\(knob.name)-dur")
                            .role(.slider).label("\(knob.title) duration")
                            .rangeValue(s.duration, min: 0.05, max: 1.5)
                            .w(trackW)
                            .h(8)
                            .rounded(4)
                            .bg(style.inset)
                            .onDrag { state, drag, tx in
                                tx.instant()
                                let cur = state[keyPath: keyPath].getSpring(knob)
                                let nextD = min(max(cur.duration + (drag.delta.x / trackW) * 1.45, 0.05), 1.5)
                                state[keyPath: keyPath].setSpring(knob, Spring(duration: nextD, bounce: cur.bounce))
                            }
                            .child(el().w(max(2, trackW * durPct)).h(8).rounded(4).bg(style.fg2))
                    )
            )
            .child(
                row()
                    .wFull()
                    .gap(6)
                    .centerY()
                    .child(text("bnc").font(PanelTypography.value).color(style.fg3).w(26))
                    .child(
                        row()
                            .key("knob-\(knob.name)-bnc")
                            .role(.slider).label("\(knob.title) bounce")
                            .rangeValue(s.bounce, min: -0.5, max: 0.9)
                            .w(trackW)
                            .h(8)
                            .rounded(4)
                            .bg(style.inset)
                            .onDrag { state, drag, tx in
                                tx.instant()
                                let cur = state[keyPath: keyPath].getSpring(knob)
                                let nextB = min(max(cur.bounce + (drag.delta.x / trackW) * 1.4, -0.5), 0.9)
                                state[keyPath: keyPath].setSpring(knob, Spring(duration: cur.duration, bounce: nextB))
                            }
                            .child(el().w(max(2, trackW * bouncePct)).h(8).rounded(4).bg(style.fg2))
                    )
            )
            .child(presetRow)
    }

    private static func iconButton<State>(
        key: String,
        traceKey: String? = nil,
        label: String,
        svg: SVGIcon,
        enabled: Bool = true,
        highlighted: Bool = false,
        style: KnobStyle,
        action: @escaping (inout State, inout Tx) -> Void
    ) -> El<State> {
        let active = enabled && highlighted
        var tool: El<State> = row()
            .key(key)
            .role(.button)
            .label(label)
            .help(label)
            .ariaDisabled(!enabled)
            .hit()
            .size(22, 22)
            .rounded(6)
            .center()
            .opacity(enabled ? 1 : 0.3)
            .bg(active ? style.fill : .transparent)
            .child(icon(svg, size: 14).color(active ? style.fg : style.fg2))
        if let traceKey { tool = tool.traceKey(traceKey) }
        // Consume hits on disabled tools so presses never reach the drag handle.
        return enabled ? tool.hover(style.fillHover).onClick(action) : tool
    }
}
