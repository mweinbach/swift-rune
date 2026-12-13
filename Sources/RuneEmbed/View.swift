import Rune

public func embedView(_ state: EmbedState, _ cx: inout Cx<EmbedState>) -> El<EmbedState> {
    guard let root = state.store.root else { return el().key("embed:empty") }
    return state.store.element(root, depth: 0)
}

extension TreeStore {
    fileprivate func element(_ id: NodeID, depth: Int) -> El<EmbedState> {
        guard depth <= limits.maxDepth, let node = nodes[id] else { return el().key(id.elementKey) }
        // A field's text may have changed in the live editor since its last host patch.
        if node.inputCount != 0 { return build(id, node, depth: depth) }
        return memoWithHash(id.elementKey, node.version) { build(id, node, depth: depth) }
    }

    private func build(_ id: NodeID, _ node: RetainedNode, depth: Int) -> El<EmbedState> {
        let p = node.props
        var view: El<EmbedState>
        switch node.kind {
        case .box: view = el()
        case .row: view = row()
        case .col: view = col()
        case .spacer: view = spacer()
        case .text: view = p.applyText(text(p.text ?? ""), isInput: false)
        case .textInput:
            let binding: EditAccessor<EmbedState> = editAccess(
                get: { $0.store.inputs[id]?.edit ?? TextEdit("") },
                set: { $0.store.inputs[id]?.edit = $1 }
            )
            view = p.applyText(textInput(key: id.elementKey, binding), isInput: true)
                .onInputChange { state, _ in
                    if let event = state.store.recordChange(id) { state.events.push(event) }
                }
            if p.onSubmit {
                view = view.onSubmit { state, _, tx in
                    if let input = state.store.inputs[id] {
                        state.events.push(.submit(id: id, key: state.store.nodeKey(id), value: input.edit.text, seq: input.seq))
                    }
                    tx.liveOnly()
                }
            }
        }
        view = p.applyVisual(p.applyLayout(view.key(id.elementKey)))
        if p.onPress {
            view = view.onClick { state, tx in
                state.events.push(.press(id: id, key: state.store.nodeKey(id)))
                tx.liveOnly()
            }
        }
        if p.onDoublePress {
            view = view.onDoubleClick { state, tx in
                state.events.push(.doublePress(id: id, key: state.store.nodeKey(id)))
                tx.liveOnly()
            }
        }
        if p.onFocus {
            let isInput = node.kind == .textInput
            view = view.onFocusChange { state, focused, tx in
                state.events.push(.focus(id: id, key: state.store.nodeKey(id), focused: focused))
                if !isInput { tx.liveOnly() }
            }
        }
        if p.onHover {
            view = view.onHoverChange { state, hovered, tx in
                state.events.push(.hover(id: id, key: state.store.nodeKey(id), hovered: hovered))
                tx.liveOnly()
            }
        }
        if wantsRect(id) {
            view = view.onLayoutTx { state, rect, tx in
                state.events.push(.layoutRect(id: id, key: state.store.nodeKey(id), rect: SIMD4<Float>(rect), scale: tx.scale()))
                tx.liveOnly()
            }
        }
        if let focusable = p.focusable { view = view.focusable(focusable) }
        if p.disabled { view = view.disabled(true) }
        if let label = p.label { view = view.label(label) }
        if let role = p.role { view = view.role(role.roleName) }
        if let testId = p.testId { view = view.testId(testId) }
        if !node.children.isEmpty {
            view = view.children(node.children.map { element($0, depth: depth + 1) })
        }
        return view
    }
}

private extension NodeProps {
    func applyText<S>(_ view: El<S>, isInput: Bool) -> El<S> {
        let size = fontSize.flatMap { $0 > 0 ? $0 : nil } ?? 14
        let weight = fontWeight.flatMap { $0 > 0 ? $0 : nil } ?? 400
        var v = view.size(size).weight(weight)
        if mono { v = v.mono() }
        if italic { v = v.italic() }
        if let lineHeight, lineHeight > 0 { v = v.lineHeight(lineHeight) }
        if let tracking { v = v.tracking(tracking) }
        if let ink = try? color?.toColor() { v = v.color(ink) }
        switch textAlign {
        case .start: v = v.textAlign(.leading)
        case .center: v = v.textAlign(.center)
        case .end: v = v.textAlign(.trailing)
        case nil: break
        }
        if !isInput {
            if wrapText { v = v.wrap(.wrap) }
            if truncate { v = v.truncate() }
            if let maxLines { v = v.maxLines(Int(clamping: maxLines)) }
            if selectable { v = v.selectable() }
            return v
        }
        if let placeholder {
            let fallback = ((try? color?.toColor()) ?? Color.white).alpha(0.4)
            v = v.placeholder(placeholder, color: (try? placeholderColor?.toColor()) ?? fallback)
        }
        if let c = try? caretColor?.toColor() { v = v.caretColor(c) }
        if let c = try? selectionColor?.toColor() { v = v.selectionColor(c) }
        if singleLine { v = v.singleLine(true) }
        if secure { v = v.secure() }
        if readOnly { v = v.readOnly(true) }
        if let maxLen { v = v.maxLen(Int(clamping: maxLen)) }
        if let inputMode, let mode = InputMode(rawValue: inputMode.rawValue) { v = v.inputMode(mode) }
        return v
    }

    func applyLayout<S>(_ view: El<S>) -> El<S> {
        var v = view
        if wFull { v = v.wFull() }
        else if wFit { v = v.wFit() }
        else if let wFrac { v = v.wFrac(wFrac) }
        else if let w { v = v.w(w) }
        if hFull { v = v.hFull() }
        else if hFit { v = v.hFit() }
        else if let hFrac { v = v.hFrac(hFrac) }
        else if let h { v = v.h(h) }
        if let minW { v = v.minW(minW) }
        if let maxW { v = v.maxW(maxW) }
        if let minH { v = v.minH(minH) }
        if let maxH { v = v.maxH(maxH) }
        if let grow { v = v.grow(grow) }
        if let shrink { v = v.shrink(shrink) }
        if let aspectRatio { v = v.aspectRatio(aspectRatio) }
        if let pad { v = v.p(pad) }
        if let px { v = v.px(px) }
        if let py { v = v.py(py) }
        if let pt { v = v.pt(pt) }
        if let pb { v = v.pb(pb) }
        if let pl { v = v.pl(pl) }
        if let pr { v = v.pr(pr) }
        if let mt { v = v.mt(mt) }
        if let mr { v = v.mr(mr) }
        if let mb { v = v.mb(mb) }
        if let ml { v = v.ml(ml) }
        if let gap { v = v.gap(gap) }
        if flexWrap { v = v.flexWrap() }
        switch alignItems {
        case .start: v = v.itemsStart()
        case .baseline: v = v.itemsBaseline()
        case .center: v = v.itemsCenter()
        case .end: v = v.itemsEnd()
        case .stretch: v = v.itemsStretch()
        case nil: break
        }
        switch justify {
        case .start: v = v.justifyStart()
        case .center: v = v.justifyCenter()
        case .end: v = v.justifyEnd()
        case .between: v = v.justifyBetween()
        case .around: v = v.justifyAround()
        case .evenly: v = v.justifyEvenly()
        case nil: break
        }
        if let absolute { v = v.absolute(x: absolute.x, y: absolute.y) }
        switch scroll {
        case .vertical, .verticalStickBottom: v = v.scroll(ScrollSpec(stickBottom: scroll == .verticalStickBottom))
        case .horizontal: v = v.scrollX()
        case .both: v = v.scrollXY()
        case nil: break
        }
        return v
    }

    func applyVisual<S>(_ view: El<S>) -> El<S> {
        var v = view
        if let c = try? fill?.toColor() { v = v.bg(c) }
        if let c = corners { v = v.corners(c.x, c.y, c.z, c.w) }
        else if let radius { v = v.rounded(radius) }
        if let borderWidth, borderWidth > 0, let c = try? borderColor?.toColor() { v = v.border(borderWidth, c) }
        if let opacity { v = v.opacity(opacity) }
        switch clip {
        case .rounded(let r): v = v.clipRounded(r)
        case .soft(let fade): v = v.clipSoft(fade)
        case .x: v = v.clipX()
        case .y: v = v.clipY()
        case nil: break
        }
        if let cursor { v = v.cursor(cursor.runeCursor) }
        return v
    }
}

private extension CursorKind {
    var runeCursor: Cursor {
        switch self {
        case .default: .default
        case .pointer: .pointer
        case .text: .text
        case .grab: .grab
        case .grabbing: .grabbing
        case .notAllowed: .notAllowed
        case .move: .move
        case .allScroll: .allScroll
        case .resizeColumn: .resizeColumn
        case .resizeRow: .resizeRow
        case .resizeEw: .resizeEw
        case .resizeNs: .resizeNs
        }
    }
}
