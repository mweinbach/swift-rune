import Foundation
import RuneMotion
import RuneRef

internal struct PlaygroundChromePopupTarget: Sendable {}

internal enum PlaygroundViewTokens {
    static func selectedFill(_ t: ThemeTokens, dark: Bool) -> Color {
        dark ? t.controlOff : t.controlTrack
    }

    static func tertiary(_ t: ThemeTokens) -> Color {
        t.textSecondary.mix(with: t.bg, t: 0.45)
    }

    static func focusedFill(_ accent: Color) -> Color {
        accent.alpha(0.2)
    }

    static func keycapsString(_ chord: Chord) -> String {
        #if os(macOS)
        return chord.keycaps(on: .mac).joined()
        #else
        return chord.keycaps(on: .linux).joined(separator: "+")
        #endif
    }

    static func triggerCap(_ key: Character) -> String {
        if key == " " { return "Space" }
        guard let byte = key.asciiValue, (97...122).contains(byte) else { return String(key) }
        return String(Unicode.Scalar(byte - 32))
    }

    static func formatDimension(_ value: Float) -> String {
        if value.rounded() == value {
            return String(Int(value))
        }
        return String(value)
    }

    static let pause = SVGIcon(
        viewBox: 16,
        body: #"<path d="M5.75 3.75V12.25M10.25 3.75V12.25" stroke="currentColor" stroke-width="1.5" fill="none" stroke-linecap="round"/>"#
    )
    static let play = SVGIcon(
        viewBox: 16,
        body: #"<path d="M5.25 3.75L12 8L5.25 12.25Z" stroke="currentColor" stroke-width="1.5" fill="none" stroke-linejoin="round"/>"#
    )
    static let step = SVGIcon(
        viewBox: 16,
        body: #"<path d="M4 4L9.25 8L4 12Z" stroke="currentColor" stroke-width="1.5" fill="none" stroke-linejoin="round"/><path d="M12 4V12" stroke="currentColor" stroke-width="1.5" fill="none" stroke-linecap="round"/>"#
    )

    static let chevronLeft = SVGIcon(
        viewBox: 16.0,
        body: #"<path d="M9.5 4L5.5 8L9.5 12" stroke="currentColor" stroke-width="1.5" fill="none" stroke-linecap="round" stroke-linejoin="round"/>"#
    )

    static let grid = SVGIcon(
        viewBox: 12.0,
        body: #"<rect x="1" y="1" width="4" height="4" rx="1" fill="currentColor"/><rect x="7" y="1" width="4" height="4" rx="1" fill="currentColor"/><rect x="1" y="7" width="4" height="4" rx="1" fill="currentColor"/><rect x="7" y="7" width="4" height="4" rx="1" fill="currentColor"/>"#
    )

    static let chevronRight = SVGIcon(
        viewBox: 16.0,
        body: #"<path d="M6.75 5L9.75 8L6.75 11" stroke="currentColor" stroke-width="1.5" fill="none" stroke-linecap="round" stroke-linejoin="round"/>"#
    )

    static let chevronDown = SVGIcon(
        viewBox: 16.0,
        body: #"<path d="M5 6.75L8 9.75L11 6.75" stroke="currentColor" stroke-width="1.5" fill="none" stroke-linecap="round" stroke-linejoin="round"/>"#
    )

    static let sun = SVGIcon(
        viewBox: 16.0,
        body: #"<circle cx="8" cy="8" r="2.75" stroke="currentColor" stroke-width="1.5" fill="none"/><path d="M8 1.75V3M8 13V14.25M1.75 8H3M13 8H14.25M3.6 3.6L4.45 4.45M11.55 11.55L12.4 12.4M3.6 12.4L4.45 11.55M11.55 4.45L12.4 3.6" stroke="currentColor" stroke-width="1.5" stroke-linecap="round"/>"#
    )

    static let moon = SVGIcon(
        viewBox: 16.0,
        body: #"<path d="M13.25 9.5A5.5 5.5 0 0 1 6.5 2.75A5.5 5.5 0 1 0 13.25 9.5Z" stroke="currentColor" stroke-width="1.5" fill="none" stroke-linejoin="round"/>"#
    )

    static let motion = SVGIcon(
        viewBox: 16.0,
        body: #"<circle cx="10" cy="8" r="3.25" stroke="currentColor" stroke-width="1.5" fill="none"/><path d="M1.75 5.5H4.5M1.25 8H4M1.75 10.5H4.5" stroke="currentColor" stroke-width="1.5" stroke-linecap="round"/>"#
    )
}

extension PlaygroundLive {
    // MARK: - Root Window View (`playground/view.rs`)

    internal func buildView(
        appState: State,
        appView: (State, inout Cx<State>) -> El<State>,
        cx: inout Cx<State>
    ) -> El<State> {
        let dark = isDark(appState: appState, systemDark: cx.getSystemDark())
        let t = Tok.theme(dark: dark)
        if !isOpen && !showBar {
            return appView(appState, &cx)
        }
        let viewport = cx.viewport
        if !isOpen {
            let root = appView(appState, &cx)
            return col()
                .key("playground-closed")
                .w(viewport.x)
                .h(viewport.y)
                .child(root.w(viewport.x).h(max(0.0, viewport.y - PlaygroundConst.bar)))
                .child(barView(t: t))
        }

        let (sidebarW, sideW) = widths(viewportW: viewport.x)
        let stageW = max(0.0, viewport.x - sidebarW - sideW - 2.0)
        cx.timeScale(time.storyScale)
        var stageEl = buildStage(
            appState: appState,
            appView: appView,
            cx: &cx,
            area: Vec2(stageW, viewport.y),
            dark: dark
        )
        if region == .stage {
            stageEl = stageEl.child(
                el()
                    .key("playground-stage-ring")
                    .pin(top: 0, right: 0, bottom: 0, left: 0)
                    .border(2.0, cx.focusColor())
                    .inert()
            )
        }
        let sideEl = buildSide(appState: appState, cx: &cx, t: t, dark: dark, sideW: sideW, height: viewport.y)
        time.setStoryScale(cx.envState.timeScale)
        cx.timeScale(time.composedScale)
        return row()
            .key("playground")
            .w(viewport.x)
            .h(viewport.y)
            .bg(t.bg)
            .child(buildSidebar(t: t, dark: dark, accent: cx.accent(), inset: cx.titlebarInset(), sidebarW: sidebarW, height: viewport.y))
            .child(el().w(1.0).h(viewport.y).bg(t.separator))
            .child(stageEl)
            .child(el().w(1.0).h(viewport.y).bg(t.separator))
            .child(sideEl)
            .child(buildSidebarEdge(sidebarW: sidebarW, viewport: viewport))
            .child(buildSideEdge(sideW: sideW, viewport: viewport))
    }

    private func barView(t: ThemeTokens) -> El<State> {
        let countText: String? = switch order.count {
        case 0: nil
        case 1: "1 story"
        case let n: "\(n) stories"
        }
        let hintText = shortcut.map(PlaygroundViewTokens.keycapsString)
        let summary = [countText, hintText].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")

        let openBtn: El<State> = row()
            .key("playground-open")
            .h(20.0)
            .ml(4.0)
            .px(6.0)
            .gap(6.0)
            .centerY()
            .rounded(Tok.Radius.sm - 1.0)
            .hover(t.hover)
            .press(t.press)
            .child(icon(PlaygroundViewTokens.grid, size: 12.0).color(t.textSecondary))
            .child(text("Playground").font(Tok.Typography.label).color(t.textSecondary))
            .role(.button)
            .label("Open the playground")
            .onPress { _, tx in
                tx.openPlayground()
            }

        return col()
            .wFull()
            .h(PlaygroundConst.bar)
            .bg(t.bg)
            .child(el().wFull().h(1.0).bg(t.separator))
            .child(
                row()
                    .wFull()
                    .h(PlaygroundConst.bar - 1.0)
                    .centerY()
                    .justifyBetween()
                    .child(openBtn)
                    .child(text(summary).font(Tok.Typography.label).color(t.textSecondary).pr(10.0))
            )
    }

    // MARK: - Sidebar (`playground/list.rs`)

    // List and stage toolbar buttons are reached by their column commands. The
    // filter is the first Tab stop, followed by the stage and side controls.
    private func buildSidebar(
        t: ThemeTokens,
        dark: Bool,
        accent: Color,
        inset: Float,
        sidebarW: Float,
        height: Float
    ) -> El<State> {
        let back: El<State> = row()
            .key("playground-back")
            .h(PlaygroundConst.control)
            .pl(4.0)
            .pr(8.0)
            .gap(2.0)
            .centerY()
            .rounded(Tok.Radius.sm)
            .hover(t.hover)
            .press(t.press)
            .child(icon(PlaygroundViewTokens.chevronLeft, size: 16.0).color(t.textSecondary))
            .child(text("Back").font(Tok.Typography.label).color(t.text))
            .role(.button).tabIndex(-1)
            .label("Back to the app")
            .onPress { _, tx in
                tx.closePlayground()
            }

        let band: Float = inset > 0.0 ? PlaygroundConst.band : 0.0
        let headerRow = row()
            .w(sidebarW)
            .h(PlaygroundConst.header)
            .pl(8.0)
            .centerY()
            .child(back)

        let onFill = (region == .list) ? PlaygroundViewTokens.focusedFill(accent) : PlaygroundViewTokens.selectedFill(t, dark: dark)

        var listContent: El<State> = col().key("playground-rows").wFull()
        let (currentRows, counts) = rowsWithCounts()
        for (idx, entry) in currentRows.enumerated() {
            switch entry {
            case .header(let group, let first, let depth):
                listContent = listContent.child(
                    buildHeaderRow(
                        t: t, onFill: onFill, group: group, count: counts[group] ?? 0,
                        first: first, depth: depth, isTopRow: idx == 0
                    )
                )
            case .story(let storyIdx, let depth):
                listContent = listContent.child(
                    buildStoryRow(t: t, onFill: onFill, index: storyIdx, depth: depth)
                )
            }
        }
        if currentRows.isEmpty {
            let empty = order.isEmpty ? "No stories" : "No matches"
            listContent = listContent.child(
                text(empty).font(Tok.Typography.body).color(t.textSecondary).px(8.0).pt(4.0)
            )
        }

        let listHeight = max(0.0, height - 2.0 * PlaygroundConst.header - PlaygroundConst.field - band)
        let scrollList = col()
            .key("playground-list")
            .w(sidebarW)
            .h(listHeight)
            .px(8.0)
            .pb(8.0)
            .scrollY()
            .child(listContent)

        var sidebarCol: El<State> = col().w(sidebarW).h(height)
        if band > 0.0 {
            sidebarCol = sidebarCol.child(el().w(sidebarW).h(band).windowDrag())
        }
        return sidebarCol
            .child(headerRow)
            .child(buildFilterField(t: t, sidebarW: sidebarW))
            .child(scrollList)
            .child(buildStageControls(t: t, windowDark: dark, sidebarW: sidebarW))
    }

    private func buildFilterField(t: ThemeTokens, sidebarW: Float) -> El<State> {
        var field = El<State>(direction: .row)
            .key(PlaygroundConst.filterKey)
            .role(.textInput)
            .focusable(true)
            .clip(true)
            .font(Tok.Typography.label)
            .singleLine()
            .noWrap()
            .color(t.text)
            .caret(t.text, selection: t.text.alpha(0.2))
            .placeholder("Filter", color: PlaygroundViewTokens.tertiary(t))
            .grow(1.0)
            .minW(0.0)
            .label("Filter stories")

        let ctrl = self.controls
        field.handlers.editLens = (
            get: { _ in ctrl.filter },
            set: { _, updated in ctrl.filter = updated }
        )

        return row()
            .w(sidebarW)
            .h(PlaygroundConst.field)
            .px(8.0)
            .pb(8.0)
            .child(
                row()
                    .wFull()
                    .h(PlaygroundConst.field - 8.0)
                    .px(8.0)
                    .centerY()
                    .rounded(Tok.Radius.md)
                    .bg(t.card)
                    .outline(width: 1, offset: 0, color: t.cardBorder)
                    .child(field)
            )
    }

    private func sidebarIndent(depth: Int) -> Float {
        8.0 + PlaygroundConst.indent * Float(depth)
    }

    private func buildStoryRow(t: ThemeTokens, onFill: Color, index i: Int, depth: Int) -> El<State> {
        let on = (i == selected && header == nil)
        let storyName = name(of: i)
        let titleEl: El<State> = text(storyName)
            .font(Tok.Typography.body)
            .ellipsis()
            .color((on || i == selected) ? t.text : t.textSecondary)

        var r = row()
            .key("playground-item-\(i)")
            .wFull()
            .h(PlaygroundConst.row)
            .pl(sidebarIndent(depth: depth))
            .pr(8.0)
            .centerY()
            .rounded(Tok.Radius.md)
            .bg(on ? onFill : .transparent)
            .hover(on ? onFill : t.hover)
            .child(titleEl)
            .role(.button).tabIndex(-1)
            .label(storyName)
            .onPress { [weak self] _, tx in
                self?.enqueue(.select(i))
                tx.commit()
            }

        if hasTriggers(i) {
            r = r
                .child(spacer())
                .child(
                    icon(PlaygroundViewTokens.motion, size: 12.0)
                        .key("playground-motion-\(i)")
                        .color(PlaygroundViewTokens.tertiary(t))
                        .ml(6.0)
                )
        }
        return r
    }

    private func buildHeaderRow(
        t: ThemeTokens,
        onFill: Color,
        group: String,
        count: Int,
        first: Int,
        depth: Int,
        isTopRow: Bool
    ) -> El<State> {
        let on = (header == group)
        let folded = isFolded(group)
        let displayName: String = {
            if let up = Self.parentGroup(of: group) {
                return String(group.dropFirst(up.count + 1))
            }
            return group
        }()
        let ink = (on || depth == 0) ? t.text : t.textSecondary
        let headerKey = PlaygroundTreeRow.headerKey(first: first, depth: depth)
        let countKey = PlaygroundTreeRow.countKey(first: first, depth: depth)

        let r: El<State> = row()
            .key(headerKey)
            .wFull()
            .h(24.0)
            .pl(sidebarIndent(depth: depth))
            .pr(8.0)
            .centerY()
            .rounded(Tok.Radius.md)
            .bg(on ? onFill : .transparent)
            .hover(on ? onFill : t.hover)
            .child(
                row()
                    .w(PlaygroundConst.indent)
                    .h(24.0)
                    .center()
                    .child(
                        icon(
                            folded ? PlaygroundViewTokens.chevronRight : PlaygroundViewTokens.chevronDown,
                            size: 12.0
                        )
                        .color(PlaygroundViewTokens.tertiary(t))
                    )
            )
            .child(text(displayName).font(Tok.Typography.section).ellipsis().color(ink))
            .child(spacer())
            .child(
                text(String(count))
                    .key(countKey)
                    .font(Tok.Typography.label)
                    .color(PlaygroundViewTokens.tertiary(t))
                    .ml(6.0)
            )
            .role(.button).tabIndex(-1)
            .label(folded ? "Show \(displayName)" : "Hide \(displayName)")
            .onPress { [weak self] _, tx in
                self?.enqueue([.header(group), .fold(group, nil)])
                tx.commit()
            }

        let above: Float = switch (isTopRow, depth) {
        case (true, _): 2.0
        case (_, 0): 10.0
        default: 4.0
        }
        return col().wFull().pt(above).pb(2.0).child(r)
    }

    // MARK: - Stage Controls Footer (`playground/view.rs`)

    private func playgroundIconButton(
        t: ThemeTokens,
        key: String,
        glyph: SVGIcon,
        label: String,
        on: Bool,
        dark: Bool,
        request: PlaygroundRequest
    ) -> El<State> {
        row()
            .key(key)
            .size(PlaygroundConst.control, PlaygroundConst.control)
            .center()
            .rounded(Tok.Radius.sm)
            .bg(on ? PlaygroundViewTokens.selectedFill(t, dark: dark) : .transparent)
            .hover(on ? PlaygroundViewTokens.selectedFill(t, dark: dark) : t.hover)
            .press(t.press)
            .child(icon(glyph, size: 16.0).color(on ? t.text : t.textSecondary))
            .role(.button).tabIndex(-1)
            .label(label)
            .help(label)
            .onPress { [weak self] _, tx in
                self?.enqueue(request)
                tx.commit()
            }
    }

    private func buildStageControls(t: ThemeTokens, windowDark: Bool, sidebarW: Float) -> El<State> {
        let effectiveDark = dark ?? windowDark
        let (glyph, appearanceLabel) = effectiveDark
            ? (PlaygroundViewTokens.moon, "Dark appearance")
            : (PlaygroundViewTokens.sun, "Light appearance")
        let themeBtn = playgroundIconButton(
            t: t,
            key: "playground-theme",
            glyph: glyph,
            label: appearanceLabel,
            on: false,
            dark: windowDark,
            request: .dark(!effectiveDark)
        )
        let reduceBtn = playgroundIconButton(
            t: t,
            key: "playground-reduce-motion",
            glyph: PlaygroundViewTokens.motion,
            label: "Reduce Motion",
            on: reduceMotion,
            dark: windowDark,
            request: .reduceMotion(!reduceMotion)
        )

        var footer: El<State> = row()
            .key("playground-stage-controls")
            // Inserting Step shifts Pause into a new slot while the story
            // clock is frozen. Its hit area must move on this commit.
            .instantChanges()
            .w(sidebarW)
            .h(PlaygroundConst.header)
            .px(8.0)
            .gap(2.0)
            .centerY()
        if !sizes.isEmpty {
            footer = footer.child(buildSizeMenu(t: t))
        }
        let paused = time.paused
        footer = footer.child(spacer()).child(playgroundIconButton(
            t: t, key: "playground-time-pause", glyph: paused ? PlaygroundViewTokens.play : PlaygroundViewTokens.pause,
            label: paused ? "Resume animations" : "Pause animations", on: paused, dark: windowDark,
            request: .paused(!paused)
        ))
        if paused {
            footer = footer.child(playgroundIconButton(
                t: t, key: "playground-time-step", glyph: PlaygroundViewTokens.step, label: "Step one frame (.)",
                on: false, dark: windowDark, request: .stepFrame
            ))
        }
        return footer
            .child(buildSpeedMenu(t: t, dark: windowDark))
            .child(reduceBtn)
            .child(themeBtn)
    }

    private func buildSpeedMenu(t: ThemeTokens, dark: Bool) -> El<State> {
        let index = time.scale
        let label = time.label
        let selected = PlaygroundViewTokens.selectedFill(t, dark: dark)
        let choices = PlaygroundStageTime.presets.enumerated().map { (String($0.offset), $0.element.title) }
        return row().key("playground-time-scale").minW(PlaygroundConst.control).h(PlaygroundConst.control)
            .px(5).center().rounded(Tok.Radius.sm)
            .bg(index == 0 ? .transparent : selected)
            .hover(index == 0 ? t.hover : selected).press(t.press)
            .child(text(label).key("playground-time-scale-label").font(Tok.Typography.label)
                .color(index == 0 ? t.textSecondary : t.text))
            .role(.button).tabIndex(-1).label("Animation speed").help("Animation speed (\(label))")
            .onPress { [weak self] _, tx in
                guard let self else { return }
                if !popupMenuSupported() {
                    self.enqueue(.timeScale((index + 1) % choices.count))
                    tx.commit()
                    return
                }
                var menu = PopupMenu.picker(choices, selected: String(index))
                if !self.time.isDefault {
                    menu = menu.separator().item(.init(id: "reset", title: "Reset to 1×"))
                }
                tx.popupMenu(menu, at: "playground-time-scale") { (_: inout PlaygroundChromePopupTarget, picked: String?, tx: inout Tx) in
                    guard let picked else { return }
                    if picked == "reset" { self.enqueue(.resetTime) }
                    else if let index = Int(picked) { self.enqueue(.timeScale(index)) }
                    tx.commit()
                }
            }
    }

    private func buildSizeMenu(t: ThemeTokens) -> El<State> {
        let currentName: String = (sizeIndex > 0 && sizeIndex - 1 < sizes.count) ? sizes[sizeIndex - 1].name : "Window"
        var options: [(String, String)] = [("0", "Window")]
        for (i, pair) in sizes.enumerated() {
            let wStr = PlaygroundViewTokens.formatDimension(pair.size.x)
            let hStr = PlaygroundViewTokens.formatDimension(pair.size.y)
            options.append((String(i + 1), "\(pair.name)  \(wStr)×\(hStr)"))
        }
        let curIndex = sizeIndex
        let totalCount = sizes.count + 1

        return row()
            .key("playground-size")
            .shrink()
            .h(PlaygroundConst.control)
            .pl(8.0)
            .pr(4.0)
            .gap(2.0)
            .centerY()
            .rounded(Tok.Radius.sm)
            .hover(t.hover)
            .press(t.press)
            .child(text(currentName).font(Tok.Typography.label).color(t.text).ellipsis().shrink())
            .child(icon(PlaygroundViewTokens.chevronDown, size: 16.0).color(t.textSecondary))
            .role(.button).tabIndex(-1)
            .label("Stage size")
            .onPress { [weak self] _, tx in
                guard let self else { return }
                if !popupMenuSupported() {
                    self.enqueue(.size((curIndex + 1) % totalCount))
                    tx.commit()
                    return
                }
                let menu = PopupMenu.picker(options, selected: String(curIndex))
                tx.popupMenu(menu, at: "playground-size") { (_: inout PlaygroundChromePopupTarget, picked: String?, pickTx: inout Tx) in
                    if let picked, let idx = Int(picked) {
                        self.enqueue(.size(idx))
                        pickTx.commit()
                    }
                }
            }
    }

    // MARK: - Side Column (`playground/view.rs`)

    private func buildSide(
        appState: State,
        cx: inout Cx<State>,
        t: ThemeTokens,
        dark: Bool,
        sideW: Float,
        height: Float
    ) -> El<State> {
        let i = selected
        var sideCol: El<State> = col()
            .key("playground-side")
            .w(sideW)
            .h(height)
            .px(12.0)
            .pb(12.0)
            .gap(12.0)

        let chrome = cx.chromeInsets()
        let underCaption: Float = chrome.trailing > 0.0 ? chrome.height : 0.0
        sideCol = sideCol.pt(12.0 + underCaption)

        if i < count {
            let groupTitle = group(of: i).replacingOccurrences(of: "/", with: " › ")
            let titleEl: El<State> = col()
                .key("playground-title")
                .px(4.0)
                .gap(2.0)
                .child(text(groupTitle).font(Tok.Typography.section).ellipsis().color(t.textSecondary))
                .child(text(name(of: i)).font(Tok.Typography.title).ellipsis().color(t.text))
            sideCol = sideCol.child(titleEl)
        }

        let slot = buildSideSlot(appState: appState, cx: &cx)
        if let slot {
            var wrappedSlot = el()
                .key("playground-slot-\(i)")
                .wFull()
                .child(slot)
            if hasSideKeysForSelected {
                wrappedSlot = wrappedSlot.focusable(true).noFocusRing()
            }
            sideCol = sideCol.child(wrappedSlot)
        }

        if !hostKnobs.isEmpty {
            sideCol = sideCol.child(buildHostKnobsCard(t: t, dark: dark))
        }

        sideCol = sideCol.child(buildWorkbenchBar(t: t, dark: dark))
        if visualDiff.isActive {
            sideCol = sideCol.child(buildVisualDiffCard(t: t, dark: dark))
        }
        if elementInspector.isOpen {
            sideCol = sideCol.child(buildElementInspectorCard(t: t, dark: dark))
        }
        if let report = qaReport {
            sideCol = sideCol.child(buildQAGatesCard(report: report, t: t, dark: dark))
        }

        let onFill = PlaygroundViewTokens.focusedFill(cx.accent())
        let variantList = variants()
        let at = variantIndex()

        if !variantList.isEmpty {
            var picker: El<State> = col()
                .key("playground-variants")
                .wFull()
                .p(4.0)
                .gap(2.0)
                .rounded(Tok.Radius.lg)
                .bg(t.card)
                .outline(width: 1, offset: 0, color: t.cardBorder)
            for (n, vName) in variantList.prefix(9).enumerated() {
                let on = (n == at)
                let vRow: El<State> = row()
                    .key("playground-variant-\(n)")
                    .wFull()
                    .h(PlaygroundConst.row)
                    .px(4.0)
                    .gap(8.0)
                    .centerY()
                    .rounded(Tok.Radius.md)
                    .bg(on ? PlaygroundViewTokens.selectedFill(t, dark: dark) : .transparent)
                    .focusable(true)
                    .focusHighlight(onFill)
                    .press(t.press)
                    .child(buildKeycap(t: t, label: String(n + 1)))
                    .child(text(vName).font(Tok.Typography.body).ellipsis().color(on ? t.text : t.textSecondary))
                    .role(.button)
                    .label(vName)
                    .onPress { [weak self] _, tx in
                        self?.enqueue(.variant(n))
                        tx.commit()
                    }
                picker = picker.child(vRow)
            }
            sideCol = sideCol.child(picker)
        }

        let triggerList = triggers()
        if !triggerList.isEmpty {
            var card: El<State> = col()
                .key("playground-triggers")
                .wFull()
                .p(4.0)
                .gap(2.0)
                .rounded(Tok.Radius.lg)
                .bg(t.card)
                .outline(width: 1, offset: 0, color: t.cardBorder)
            for (k, label) in triggerList {
                let lower = playgroundLetter(k)
                let req: PlaygroundRequest = (lower == "r") ? .replay : .trigger(lower)
                let tRow: El<State> = row()
                    .key("playground-trigger-\(k)")
                    .wFull()
                    .h(PlaygroundConst.row)
                    .px(4.0)
                    .gap(8.0)
                    .centerY()
                    .rounded(Tok.Radius.md)
                    .focusable(true)
                    .focusHighlight(onFill)
                    .press(t.press)
                    .child(buildKeycap(t: t, label: PlaygroundViewTokens.triggerCap(k)))
                    .child(text(label).font(Tok.Typography.body).ellipsis().color(t.text))
                    .role(.button)
                    .label(label)
                    .onPress { [weak self] _, tx in
                        self?.enqueue(req)
                        tx.commit()
                    }
                card = card.child(tRow)
            }
            sideCol = sideCol.child(card)
        }

        let hasControls = (slot != nil || !variantList.isEmpty || !triggerList.isEmpty)
        let hintString = buildHint(variantCount: variantList.count, hasControls: hasControls)
        return sideCol
            .child(spacer())
            .child(
                text(hintString)
                    .key("playground-hint")
                    .font(Tok.Typography.section)
                    .wrapText()
                    .color(t.textSecondary)
                    .px(4.0)
            )
    }

    private func buildKeycap(t: ThemeTokens, label: String) -> El<State> {
        row()
            .key("cap")
            .h(20.0)
            .minW(22.0)
            .px(6.0)
            .center()
            .rounded(Tok.Radius.sm - 2.0)
            .bg(t.controlTrack)
            .child(text(label).font(Tok.Typography.label).color(t.text))
    }

    private func buildHint(variantCount: Int, hasControls: Bool) -> String {
        let clampedVariants = min(variantCount, 9)
        let variantsPart: String? = switch clampedVariants {
        case 0: nil
        case 1: "1\u{a0}variant"
        default: "1–\(clampedVariants)\u{a0}variants"
        }
        let parts: [String?]
        switch region {
        case .list:
            parts = [
                "↑↓\u{a0}stories",
                "←→\u{a0}groups",
                "/\u{a0}filter",
                hasControls ? "Tab\u{a0}controls" : nil,
                "Esc\u{a0}back"
            ]
        case .side:
            parts = ["↑↓\u{a0}controls", variantsPart, "Esc\u{a0}stories"]
        case .stage:
            parts = ["Keys go to the story", "Esc\u{a0}stories"]
        }
        return parts.compactMap { $0 }.joined(separator: "\u{a0}· ")
    }

    private func buildSideSlot(appState: State, cx: inout Cx<State>) -> El<State>? {
        if case .scene = showing {
            guard let entry = sidesByStory.first(where: { $0.storyIndex == selected }) else {
                return nil
            }
            let capturedGen = generation
            var stageCx: Cx<State> = cx.retype()
            let raw: El<State>
            switch entry.side {
            case .stage(let view):
                guard case .scene(let s) = showing else { return nil }
                raw = view(s.state, &stageCx)
            case .real(let view):
                guard case .scene(let s) = showing else { return nil }
                raw = view(s.state, appState, &stageCx)
            case .keys(_, let view):
                guard case .scene(let s) = showing else { return nil }
                raw = view(s.state, sideActive, &stageCx)
            }
            cx.absorb(stageCx)
            return raw.liftHandlers(
                isValid: { [weak self] in
                    guard let self else { return false }
                    return self.generation == capturedGen && self.currentScene != nil
                },
                get: { [weak self] in
                    self?.currentScene?.state
                },
                set: { [weak self] updated in
                    guard let self, self.generation == capturedGen, var cur = self.currentScene else { return }
                    cur.state = updated
                    self.currentScene = cur
                }
            )
        }

        if let (own, box, _) = currentOwn {
            let capturedGen = generation
            return own.renderSide(
                box: box,
                active: sideActive,
                isValid: { [weak self] in
                    guard let self else { return false }
                    return self.generation == capturedGen
                },
                cx: &cx
            )
        }
        return nil
    }

    // MARK: - Stage (`playground/view.rs`)

    private func buildStage(
        appState: State,
        appView: (State, inout Cx<State>) -> El<State>,
        cx: inout Cx<State>,
        area: Vec2,
        dark: Bool
    ) -> El<State> {
        let stageDark = self.dark ?? dark
        let preset = (sizeIndex > 0 && sizeIndex - 1 < sizes.count) ? sizes[sizeIndex - 1].size : nil
        let frame = frameOfSelected()
        let layout = layoutOfSelected()
        let targetSize: Vec2 = (layout == .fill) ? area : (frame ?? preset ?? area)
        // `LiveCore::stage_size` (`61151c174`): what a story's `Cx.windowSize` reads.
        let stageSize: Vec2 = layout == .scroll
            ? Vec2(max(0.0, targetSize.x - 2.0 * PlaygroundConst.scrollMargin), targetSize.y)
            : targetSize
        let capturedGen = generation

        func runNested(_ body: (inout Cx<State>) -> El<State>) -> El<State> {
            var nestedCx: Cx<State> = cx.retype()
            nestedCx.systemDark = stageDark
            nestedCx.setWindowSize(stageSize)
            nestedCx.clearChrome()
            if reduceMotion {
                nestedCx.reducedMotion = true
            }
            let root = body(&nestedCx)
            cx.absorb(nestedCx)
            return root
        }

        var content: El<State>? = nil
        var isOverlay = false

        if case .scene(let scene) = showing {
            let page = currentPage
            let unlifted: El<State> = runNested { nestedCx in
                if let page, case .legacy(let legacy) = page.kind {
                    return legacy.view(scene.state, self.legacyControlsForStage(), &nestedCx)
                }
                return appView(scene.state, &nestedCx)
            }
            content = unlifted.liftHandlers(
                isValid: { [weak self] in
                    guard let self else { return false }
                    return self.generation == capturedGen && self.currentScene != nil
                },
                get: { [weak self] in
                    self?.currentScene?.state
                },
                set: { [weak self] updated in
                    guard let self, self.generation == capturedGen, var cur = self.currentScene else { return }
                    cur.state = updated
                    self.currentScene = cur
                }
            )
        } else if let page = currentPage {
            isOverlay = page.isOverlay
            switch page.kind {
            case .live(let pageView):
                content = runNested { nestedCx in
                    pageView(appState, &nestedCx)
                }
            case .own:
                if let (own, box, _) = currentOwn {
                    var nestedCx: Cx<State> = cx.retype()
                    nestedCx.systemDark = stageDark
                    nestedCx.setWindowSize(stageSize)
                    nestedCx.clearChrome()
                    if reduceMotion {
                        nestedCx.reducedMotion = true
                    }
                    content = own.renderView(
                        box: box,
                        isValid: { [weak self] in
                            guard let self else { return false }
                            return self.generation == capturedGen
                        },
                        cx: &nestedCx
                    )
                    cx.absorb(nestedCx)
                }
            case .legacy:
                break
            }
        }

        let inner = Tok.theme(dark: stageDark)
        let resolvedContent = content ?? col().center().child(
            text("Add scenes to AppSpec::scenes, or stories to the playground")
                .font(Tok.Typography.body)
                .color(inner.textSecondary)
        )

        let stageKey = "playground-stage-\(generation)"
        var stage: El<State>
        switch layout {
        case .scroll:
            let innerW = max(0.0, targetSize.x - 2.0 * PlaygroundConst.scrollMargin)
            let marginCol: El<State> = col()
                .key("playground-margin")
                .w(targetSize.x)
                .p(PlaygroundConst.scrollMargin)
                .child(resolvedContent.w(innerW))
            stage = El<State>(direction: .column)
                .key(stageKey)
                .w(targetSize.x)
                .h(targetSize.y)
                .scrollY()
                .child(marginCol)
        case .center, .fill:
            stage = el()
                .key(stageKey)
                .w(targetSize.x)
                .h(targetSize.y)
                .child(resolvedContent.w(targetSize.x).h(targetSize.y))
        }

        let t = Tok.theme(dark: dark)
        if showMatrixView && !matrixTiles.isEmpty {
            return buildMatrixStage(t: t, area: area)
        }
        if visualDiff.isActive, let composite = visualDiff.currentCompositeFrame() {
            return buildVisualDiffStage(composite: composite, t: t, area: area)
        }

        var presentedStage = stage
        if layout != .fill {
            if isOverlay {
                presentedStage = stage.dashedBorder(1.0, t.textSecondary.alpha(0.35), dash: 4.0, gap: 3.0)
            } else if frame != nil || preset != nil {
                presentedStage = stage.outline(width: 1, offset: 0, color: inner.separator)
            }
        }

        return col()
            .w(area.x)
            .h(area.y)
            .center()
            .bg(inner.bg)
            .clipRounded(0.0)
            .child(presentedStage)
    }

    private func buildMatrixStage(t: ThemeTokens, area: Vec2) -> El<State> {
        var grid: El<State> = row()
            .key("playground-matrix-grid")
            .wFull()
            .wrap(.wrap)
            .gap(12.0)

        for tile in matrixTiles {
            let statusColor: Color = tile.passed
                ? Color.srgb(0.24, 0.78, 0.48)
                : Color.srgb(0.92, 0.30, 0.38)
            var statusParts: [String] = [tile.badgeSummary]
            if tile.truncatedCount > 0 { statusParts.append("trunc:\(tile.truncatedCount)") }
            if tile.overflowCount > 0 { statusParts.append("ovf:\(tile.overflowCount)") }
            if tile.duplicateKeyCount > 0 { statusParts.append("dup:\(tile.duplicateKeyCount)") }
            if let diff = tile.diffReport {
                statusParts.append(String(format: "Δ%.2f%%", diff.diffPct))
            }

            let previewW: Float = min(220, max(120, tile.viewport.x * 0.35))
            let aspect = tile.viewport.x > 0 ? (tile.viewport.y / tile.viewport.x) : 0.75
            let previewH: Float = max(80, previewW * aspect)

            var card: El<State> = col()
                .key("pg-matrix-\(tile.id)")
                .w(previewW + 16)
                .p(8)
                .gap(6)
                .rounded(Tok.Radius.md)
                .bg(t.card)
                .border(1, tile.passed ? t.cardBorder : statusColor)
                .child(
                    row()
                        .wFull()
                        .justifyBetween()
                        .centerY()
                        .child(text(statusParts.joined(separator: " · ")).font(Tok.Typography.label).color(t.text).truncate())
                        .child(el().size(8, 8).rounded(4).bg(statusColor))
                )

            if let frame = tile.frame {
                let atlas = RGBA8Atlas(width: frame.width, height: frame.height, texels: frame.rgba)
                card = card.child(
                    image(atlas)
                        .w(previewW)
                        .h(previewH)
                        .rounded(4)
                        .border(1, t.separator)
                )
            }
            grid = grid.child(card)
        }

        return col()
            .key("playground-matrix-stage")
            .w(area.x)
            .h(area.y)
            .p(16)
            .bg(t.bg)
            .scrollY()
            .child(grid)
    }

    private func buildVisualDiffStage(composite: Frame, t: ThemeTokens, area: Vec2) -> El<State> {
        let atlas = RGBA8Atlas(width: composite.width, height: composite.height, texels: composite.rgba)
        let maxW = max(120, area.x - 32)
        let maxH = max(120, area.y - 64)
        let scale = min(maxW / Float(max(1, composite.width)), maxH / Float(max(1, composite.height)), 1.0)
        let dispW = Float(composite.width) * scale
        let dispH = Float(composite.height) * scale

        let summary: String
        if let r = visualDiff.lastResult?.report {
            summary = String(
                format: "%@ · diff %.2f%% (%d px) · PSNR %.1f dB · maxΔE %.3f",
                visualDiff.mode.rawValue, r.diffPct, r.differingPixels, r.psnr, r.maxDeltaE
            )
        } else {
            summary = "\(visualDiff.mode.rawValue) · Pin a baseline to compute pixel diff"
        }

        return col()
            .key("playground-diff-stage")
            .w(area.x)
            .h(area.y)
            .center()
            .gap(10)
            .p(16)
            .bg(t.bg)
            .child(text(summary).key("playground-diff-summary").font(Tok.Typography.label).color(t.textSecondary))
            .child(
                image(atlas)
                    .key("playground-diff-image")
                    .w(dispW)
                    .h(dispH)
                    .rounded(6)
                    .border(1, t.cardBorder)
            )
    }

    private func buildWorkbenchBar(t: ThemeTokens, dark: Bool) -> El<State> {
        func pill(_ key: String, _ title: String, active: Bool, action: @escaping (inout Tx) -> Void) -> El<State> {
            row()
                .key(key)
                .px(7)
                .py(4)
                .rounded(Tok.Radius.sm)
                .bg(active ? PlaygroundViewTokens.selectedFill(t, dark: dark) : t.hover)
                .role(.button)
                .label(title)
                .onClick { _, tx in
                    action(&tx)
                    tx.commit()
                }
                .child(text(title).font(Tok.Typography.label).color(active ? t.text : t.textSecondary))
        }

        return row()
            .key("playground-workbench-bar")
            .wFull()
            .wrap(.wrap)
            .gap(4)
            .child(pill("pg-wb-diff", "Diff", active: visualDiff.isActive) { [weak self] _ in
                self?.visualDiff.isActive.toggle()
            })
            .child(pill("pg-wb-matrix", "Matrix", active: showMatrixView) { [weak self] _ in
                guard let self else { return }
                if self.showMatrixView {
                    self.showMatrixView = false
                } else {
                    _ = self.evaluateMatrix(selectedStoryOnly: true)
                }
            })
            .child(pill("pg-wb-inspect", "Inspect", active: elementInspector.isOpen) { [weak self] tx in
                guard let self else { return }
                self.elementInspector.isOpen.toggle()
                if self.elementInspector.isOpen {
                    tx.readElements { (_: inout State, elements: [ElementInfo], _) in
                        self.elementInspector.capture(from: elements)
                    }
                }
            })
    }

    private func buildVisualDiffCard(t: ThemeTokens, dark: Bool) -> El<State> {
        var modeRow: El<State> = row().wFull().wrap(.wrap).gap(4)
        for mode in VisualDiffMode.allCases {
            let active = visualDiff.mode == mode
            modeRow = modeRow.child(
                row()
                    .key("pg-diff-mode-\(mode.rawValue)")
                    .px(6).py(3).rounded(4)
                    .bg(active ? PlaygroundViewTokens.selectedFill(t, dark: dark) : t.hover)
                    .role(.button)
                    .label(mode.rawValue)
                    .onClick { [weak self] _, tx in
                        self?.visualDiff.mode = mode
                        tx.commit()
                    }
                    .child(text(mode.rawValue).font(Tok.Typography.label).color(active ? t.text : t.textSecondary))
            )
        }

        var card: El<State> = col()
            .key("playground-diff-card")
            .wFull()
            .p(8)
            .gap(6)
            .rounded(Tok.Radius.lg)
            .bg(t.card)
            .border(1, t.cardBorder)
            .child(text("Visual Diff").font(Tok.Typography.section).color(t.textSecondary))
            .child(modeRow)

        if let r = visualDiff.lastResult?.report {
            let line = String(
                format: "%.2f%% diff · PSNR %.1f dB · maxΔE %.3f",
                r.diffPct, r.psnr, r.maxDeltaE
            )
            card = card.child(text(line).font(Tok.Typography.label).color(r.passed ? Color.srgb(0.24, 0.78, 0.48) : Color.srgb(0.92, 0.30, 0.38)))
        }
        if let blame = visualDiff.lastBlame {
            let target = blame.elementKey ?? blame.elementPath ?? "prim #\(blame.primitiveIndex ?? -1)"
            let bLine = String(format: "Blame (%d,%d): %@ (ΔE %.3f)", blame.x, blame.y, target, blame.deltaE)
            card = card.child(text(bLine).font(Tok.Typography.label).color(t.text).truncate())
        }
        return card
    }

    private func buildElementInspectorCard(t: ThemeTokens, dark: Bool) -> El<State> {
        let summary = "\(elementInspector.elements.count) els · \(elementInspector.borderedCount) border · \(elementInspector.clippedCount) clip · \(elementInspector.truncatedCount) cut"
        var card: El<State> = col()
            .key("playground-inspector-card")
            .wFull()
            .p(8)
            .gap(4)
            .rounded(Tok.Radius.lg)
            .bg(t.card)
            .border(1, t.cardBorder)
            .child(
                row()
                    .wFull()
                    .justifyBetween()
                    .centerY()
                    .child(text("Element Inspector").font(Tok.Typography.section).color(t.textSecondary))
                    .child(
                        row()
                            .key("pg-inspector-refresh")
                            .px(6).py(2).rounded(4).bg(t.hover)
                            .role(.button)
                            .label("Refresh Inspector")
                            .onClick { [weak self] _, tx in
                                guard let self else { return }
                                tx.readElements { (_: inout State, elements: [ElementInfo], _) in
                                    self.elementInspector.capture(from: elements)
                                }
                                tx.commit()
                            }
                            .child(text("Refresh").font(Tok.Typography.label).color(t.text))
                    )
            )
            .child(text(summary).font(Tok.Typography.label).color(t.textSecondary))

        for item in elementInspector.filteredElements().prefix(10) {
            let selected = elementInspector.selectedPath == item.path
            card = card.child(
                row()
                    .key("pg-insp-\(item.path)")
                    .wFull()
                    .gap(6)
                    .px(4).py(2)
                    .rounded(4)
                    .bg(selected ? PlaygroundViewTokens.selectedFill(t, dark: dark) : .transparent)
                    .centerY()
                    .onClick { [weak self] _, tx in
                        self?.elementInspector.selectedPath = item.path
                        tx.commit()
                    }
                    .child(el().size(10, 10).rounded(2).bg(item.fill).border(1, item.borderColor ?? t.cardBorder))
                    .child(text(item.displayName).font(Tok.Typography.label).color(t.text).truncate())
                    .child(text(item.detailSummary).font(Tok.Typography.label).color(t.textSecondary).truncate())
            )
        }
        return card
    }

    private func buildQAGatesCard(report: PlaygroundQAReport, t: ThemeTokens, dark: Bool) -> El<State> {
        let badgeColor: Color = report.passed ? Color.srgb(0.24, 0.78, 0.48) : Color.srgb(0.92, 0.30, 0.38)
        var card: El<State> = col()
            .key("playground-qa-card")
            .wFull()
            .p(8)
            .gap(4)
            .rounded(Tok.Radius.lg)
            .bg(t.card)
            .border(1, report.passed ? t.cardBorder : badgeColor)
            .child(
                row()
                    .wFull()
                    .justifyBetween()
                    .centerY()
                    .child(text("QA Gates").font(Tok.Typography.section).color(t.textSecondary))
                    .child(text(report.badgeText).font(Tok.Typography.label).color(badgeColor))
            )

        for (idx, f) in report.findings.prefix(8).enumerated() {
            let fColor: Color = switch f.severity {
            case .error: Color.srgb(0.92, 0.30, 0.38)
            case .warning: Color.srgb(0.95, 0.72, 0.24)
            case .info: t.textSecondary
            }
            card = card.child(
                row()
                    .key("pg-qa-finding-\(idx)")
                    .wFull()
                    .px(4).py(2).rounded(4)
                    .bg(dark ? t.hover.alpha(0.35) : t.hover.alpha(0.5))
                    .role(.button)
                    .label(f.description)
                    .onClick { [weak self] _, tx in
                        if let frame = f.frame {
                            self?.jumpToViolationFrame(frame)
                        }
                        tx.commit()
                    }
                    .child(text(f.description).font(Tok.Typography.label).color(fColor).truncate())
            )
        }

        if rewindScrubber.isOpen {
            card = card.child(
                text("Rewind frame #\(rewindScrubber.currentFrameIndex) / \(rewindScrubber.clip?.len ?? 0)")
                    .key("pg-qa-rewind-status")
                    .font(Tok.Typography.label)
                    .color(t.text)
            )
        }
        return card
    }

    private func legacyControlsForStage() -> PlaygroundControlValues {
        hostControlValues
    }

    private func buildHostKnobsCard(t: ThemeTokens, dark: Bool) -> El<State> {
        var card: El<State> = col()
            .key("playground-knobs")
            .wFull()
            .p(8.0)
            .gap(6.0)
            .rounded(Tok.Radius.lg)
            .bg(t.card)
            .border(1.0, t.cardBorder)
            .child(text("Knobs").font(Tok.Typography.section).color(t.textSecondary))

        for knob in hostKnobs {
            switch knob {
            case .toggle(let id, let label, let def):
                let on = hostControlValues.bool(id, default: def)
                card = card.child(
                    row()
                        .key("pg-knob-\(id)")
                        .wFull()
                        .h(26)
                        .centerY()
                        .justifyBetween()
                        .role(.button)
                        .label(label)
                        .onClick { [weak self] _, tx in
                            guard let self else { return }
                            let next = !self.hostControlValues.bool(id, default: def)
                            self.hostControlValues.bools[id] = next
                            self.boundHost?.controls.bools[id] = next
                            tx.commit()
                        }
                        .child(text(label).font(Tok.Typography.body).color(t.text))
                        .child(
                            row()
                                .px(8).py(2).rounded(10)
                                .bg(on ? Color.srgb(0.22, 0.56, 0.96) : t.hover)
                                .child(text(on ? "On" : "Off").font(Tok.Typography.label).color(on ? .white : t.textSecondary))
                        )
                )

            case .slider(let id, let label, let lo, let hi, let step, let def):
                let cur = hostControlValues.float(id, default: def)
                let span = max(0.0001, hi - lo)
                let pct = min(max((cur - lo) / span, 0), 1)
                let trackW: Float = 140
                card = card.child(
                    col()
                        .key("pg-knob-\(id)")
                        .wFull()
                        .gap(3)
                        .child(
                            row()
                                .wFull()
                                .justifyBetween()
                                .child(text(label).font(Tok.Typography.label).color(t.textSecondary))
                                .child(text(String(format: "%.2f", cur)).font(Tok.Typography.label).color(t.text))
                        )
                        .child(
                            row()
                                .key("pg-knob-slider-\(id)")
                                .w(trackW).h(8).rounded(4).bg(t.hover)
                                .onDrag { [weak self] _, drag, tx in
                                    guard let self else { return }
                                    let prev = self.hostControlValues.float(id, default: def)
                                    var next = min(max(prev + (drag.delta.x / trackW) * span, lo), hi)
                                    if step > 0 {
                                        next = (next / step).rounded() * step
                                        next = min(max(next, lo), hi)
                                    }
                                    self.hostControlValues.floats[id] = next
                                    self.boundHost?.controls.floats[id] = next
                                    tx.instant()
                                }
                                .child(el().w(max(2, trackW * pct)).h(8).rounded(4).bg(Color.srgb(0.28, 0.58, 0.96)))
                        )
                )

            case .choice(let id, let label, let options, let def):
                let active = hostControlValues.choiceIndex(id, default: def)
                var pills: El<State> = row().wFull().gap(4)
                for (optIdx, opt) in options.enumerated() {
                    let selected = optIdx == active
                    pills = pills.child(
                        row()
                            .key("pg-knob-\(id)-opt-\(optIdx)")
                            .px(6).py(3).rounded(5)
                            .bg(selected ? PlaygroundViewTokens.selectedFill(t, dark: dark) : t.hover)
                            .onClick { [weak self] _, tx in
                                guard let self else { return }
                                self.hostControlValues.choices[id] = optIdx
                                self.boundHost?.controls.choices[id] = optIdx
                                tx.commit()
                            }
                            .child(text(opt).font(Tok.Typography.label).color(selected ? t.text : t.textSecondary))
                    )
                }
                card = card.child(
                    col()
                        .key("pg-knob-\(id)")
                        .wFull()
                        .gap(3)
                        .child(text(label).font(Tok.Typography.label).color(t.textSecondary))
                        .child(pills)
                )

            case .text(let id, let label, let def):
                let access = EditAccessor<State>(
                    get: { [weak self] _ in
                        if let existing = self?.hostKnobTextEdits[id] { return existing }
                        return TextEdit(self?.hostControlValues.string(id, default: def) ?? def)
                    },
                    set: { [weak self] _, next in
                        guard let self else { return }
                        self.hostKnobTextEdits[id] = next
                        self.hostControlValues.texts[id] = next.text
                        self.boundHost?.controls.texts[id] = next.text
                    }
                )
                let field = textInput(key: "pg-knob-\(id)-field", access)
                    .label(label)
                    .wFull()
                    .h(24)
                    .px(6)
                    .centerY()
                    .rounded(5)
                    .bg(t.hover)
                    .border(1, t.cardBorder)
                    .font(Tok.Typography.label)
                    .color(t.text)
                let textCol: El<State> = col()
                    .key("pg-knob-\(id)")
                    .wFull()
                    .gap(3)
                    .child(text(label).font(Tok.Typography.label).color(t.textSecondary))
                    .child(field)
                card = card.child(textCol)
            }
        }
        return card
    }

    // MARK: - Resize Edges (`playground/widths.rs`)

    private func buildSidebarEdge(sidebarW: Float, viewport: Vec2) -> El<State> {
        let vw = viewport.x
        return el()
            .key("playground-sidebar-edge")
            .absolute(x: sidebarW - 3.0, y: 0.0)
            .w(7.0)
            .h(viewport.y)
            .cursor(.resizeColumn)
            .help("Drag to resize; double-click for the default width")
            .onDrag { [weak self] _, drag, tx in
                guard let self else { return }
                tx.instant()
                if !self.dragActiveSidebar {
                    self.dragActiveSidebar = true
                    self.dragStartSidebarW = PlaygroundControls.clampPair(
                        sidebar: self.controls.sidebarW,
                        side: self.controls.sideW,
                        viewportW: vw
                    ).0
                }
                let (_, clampedSide) = PlaygroundControls.clampPair(
                    sidebar: self.controls.sidebarW,
                    side: self.controls.sideW,
                    viewportW: vw
                )
                let maxW = min(PlaygroundConst.sidebarMax, max(PlaygroundConst.sidebarMin, vw - clampedSide - PlaygroundConst.stageMin - 2.0))
                self.controls.sidebarW = min(max(self.dragStartSidebarW + drag.delta.x, PlaygroundConst.sidebarMin), maxW).rounded()
            }
            .onDragEnd { [weak self] _, cancelled, tx in
                guard let self else { return }
                tx.instant()
                self.dragActiveSidebar = false
                if cancelled {
                    self.controls.sidebarW = self.dragStartSidebarW
                } else {
                    self.controls.saveWidths()
                }
            }
            .onDoubleClick { [weak self] _, tx in
                guard let self else { return }
                tx.instant()
                self.controls.sidebarW = PlaygroundConst.sidebar
                self.controls.saveWidths()
            }
    }

    private func buildSideEdge(sideW: Float, viewport: Vec2) -> El<State> {
        let vw = viewport.x
        return el()
            .key("playground-side-edge")
            .absolute(x: vw - sideW - 4.0, y: 0.0)
            .w(7.0)
            .h(viewport.y)
            .cursor(.resizeColumn)
            .help("Drag to resize; double-click for the default width")
            .onDrag { [weak self] _, drag, tx in
                guard let self else { return }
                tx.instant()
                if !self.dragActiveSide {
                    self.dragActiveSide = true
                    self.dragStartSideW = PlaygroundControls.clampPair(
                        sidebar: self.controls.sidebarW,
                        side: self.controls.sideW,
                        viewportW: vw
                    ).1
                }
                let (clampedSidebar, _) = PlaygroundControls.clampPair(
                    sidebar: self.controls.sidebarW,
                    side: self.controls.sideW,
                    viewportW: vw
                )
                let maxW = min(PlaygroundConst.sideMax, max(PlaygroundConst.sideMin, vw - clampedSidebar - PlaygroundConst.stageMin - 2.0))
                self.controls.sideW = min(max(self.dragStartSideW - drag.delta.x, PlaygroundConst.sideMin), maxW).rounded()
            }
            .onDragEnd { [weak self] _, cancelled, tx in
                guard let self else { return }
                tx.instant()
                self.dragActiveSide = false
                if cancelled {
                    self.controls.sideW = self.dragStartSideW
                } else {
                    self.controls.saveWidths()
                }
            }
            .onDoubleClick { [weak self] _, tx in
                guard let self else { return }
                tx.instant()
                self.controls.sideW = PlaygroundConst.side
                self.controls.saveWidths()
            }
    }
}
