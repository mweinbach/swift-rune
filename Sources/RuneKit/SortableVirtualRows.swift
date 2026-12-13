#if !RuneKitCoreOnly || RuneKitSortable
import Rune

struct SortableVirtualOptions<State> {
    var height: ((State, Int) -> Float?)?
    var overscan: (Float, Float)?
    var version: AnyHashable?
    var selected: ((State, Int) -> Bool)?
    var draggable: ((State, Int) -> Bool)?
    var reveal: Bool?
    var selectedRow: String??
    var visible: ((inout State, Range<Int>) -> Bool)?
    var decorate: ((El<State>) -> El<State>)?
}

struct SortableVirtualItem {
    let index: Int
    let id: String
    let label: String
    let selected: Bool
}

struct SortableVirtualHandlers<State> {
    let core: SortableDragHandlers<State>
    let vm: SortableVirtualMeasure<State>
    let spec: SortableVirtualSpec<State>
    let selected: ((State, Int) -> Bool)?
    let draggable: ((State, Int) -> Bool)?

    func liveIndex(_ model: State, _ item: SortableVirtualItem) -> Int? {
        if item.index < vm.count, spec.id(model, item.index) == item.id { return item.index }
        return (0..<vm.count).first { spec.id(model, $0) == item.id }
    }

    func observeDrag(_ base: El<State>, held: Bool, dragging: Bool, list: Bool = false) -> El<State> {
        var slot = base
        if held && !list {
            slot = slot.onPointerMoveLocal { (model: inout State, point: PointerPress, tx: inout Tx) in
                if core.guardRelease(&model, point, &tx) { vm.clearDrag() }
            }
        }
        if dragging {
            slot = slot.chainOnDrawnLayoutTx { model, rect, tx in
                if list { core.measure.refreshClampedGhost() }
                guard core.measure.takeScrollResync(list ? rect : nil) else { tx.liveOnly(); return }
                core.resyncOnScroll(&model, tx: &tx, source: SortableVirtualSource(vm, core.measure),
                                    virtual: true)
            }
        }
        return slot
    }

    func slot(
        _ base: El<State>, item: SortableVirtualItem, canDrag: Bool, focusKey: String? = nil
    ) -> El<State> {
        var slot = base
        guard canDrag else {
            return core.keyboardMode == .disabled || focusKey != nil ? slot : slot.focusable()
        }
        slot = slot.claimsDragAxis(false).dragThreshold(sortableDragSlop)
            .onDrag { (model: inout State, drag: Drag, tx: inout Tx) in
                handleDrag(&model, item: item, drag: drag, fromHandle: focusKey != nil, tx: &tx)
            }
        return keyboard(slot, item: item, focusKey: focusKey)
    }

    /// A full scan occurs only when starting a multi-row gesture. An explicit
    /// predicate lets the app include selected rows outside the mounted range.
    private func selectedIds(
        _ model: State, item: SortableVirtualItem, index: Int
    ) -> ([Int], [String])? {
        guard item.selected || selected?(model, index) == true else { return nil }
        guard let selected else {
            let result = vm.mountedSelection { draggable?(model, $0) != false }
            return result.1.count > 1 ? result : nil
        }
        var seen: Set<String> = []
        var indices: [Int] = []
        var ids: [String] = []
        for i in 0..<vm.count where selected(model, i) || (i == index && item.selected) {
            guard draggable?(model, i) != false else { continue }
            let id = spec.id(model, i)
            guard vm.draggable(i, id: id), seen.insert(id).inserted else { continue }
            indices.append(i)
            ids.append(id)
        }
        return ids.count > 1 ? (indices, ids) : nil
    }

    private func handleDrag(
        _ model: inout State, item: SortableVirtualItem, drag: Drag, fromHandle: Bool, tx: inout Tx
    ) {
        var source = SortableVirtualSource(vm, core.measure)
        let turn: SortableDragTurn
        switch drag.phase {
        case .down:
            guard let index = liveIndex(model, item), draggable?(model, index) != false else {
                tx.liveOnly()
                return
            }
            core.measure.setPointerDragging(false)
            let rect = vm.rect(index: index, id: item.id)
            let grab = sortableGrabOffset(drag, rect: rect, fromHandle: fromHandle)
            let multi = selectedIds(model, item: item, index: index)
            turn = sortableWithState(&model, core.access) { state in
                let held = state.isHeld
                state.beginPointerDown(itemId: item.id, itemLabel: item.label, group: nil, index: index,
                                       point: drag.window, grabOffset: grab,
                                       rect: rect, scrollOffset: source.scrollOffset)
                if let (indices, ids) = multi {
                    state.setPressedDragIds(ids)
                    vm.dragIndices = indices
                } else {
                    vm.dragIndices = []
                }
                return SortableDragTurn(changed: !held)
            }
        case .move:
            turn = core.stepMove(&model, point: drag.window, tx: &tx, source: source)
        case .up:
            let cancelled = drag.cancelled()
            core.refreshBeforeUp(&model, cancelled: cancelled, point: drag.window, source: source)
            let state = sortableWithState(&model, core.access) { $0 }
            if !cancelled, state.dropOntoTarget == nil, state.draggingIds.count > 1, let target = state.target {
                source.resolvedMove = multiMoveFromIds(count: vm.count, gap: target.gap, ids: state.draggingIds) {
                    spec.id(model, $0)
                }
            }
            let result = sortableWithState(&model, core.access) {
                $0.finishPointerUp(cancelled: cancelled, source: source)
            }
            vm.clearDrag()
            turn = SortableDragTurn(effects: result.effects, commit: result.commit)
        }
        if turn.started, core.presentation != .indicator, vm.preview?.id != item.id,
           let index = liveIndex(model, item) {
            let source = spec.build(model, index)
            if case .ghost = core.presentation {
                vm.preview = (item.id, source.ghostPayload(source.resolved(.init())))
            } else {
                vm.preview = (item.id, .init(content: source.resolved(.init()), isCustom: false))
            }
        }
        core.finish(&model, turn, &tx, virtual: true)
    }
}

struct SortableVirtualSpec<State> {
    let count: Int
    let estimate: Float
    let id: (State, Int) -> String
    let build: (State, Int) -> SortableItem<State>

    func buildList(
        _ list: El<State>, style: SortableItemStyle, measure: SortableMeasure,
        core: SortableDragHandlers<State>?, options: SortableVirtualOptions<State>,
        tree: Bool, defaultOnto: Bool, disableScrollAnchor: Bool, onLayout: LayoutHandler?
    ) -> (list: El<State>, ghost: El<State>?, pending: SortablePendingGhost<State>?) {
        let listKey = style.listKey
        let snapshot = style.snapshot
        let vm = SortableVirtualMeasure<State>.current(listKey)
        let generation = vm.begin(count: count, estimate: estimate, gap: style.gap, held: snapshot.isHeld)
        if snapshot.keyboardLiftedId == nil { vm.clearLiftedFocusKey() }
        let dragging = style.pointerId != nil && core != nil
        let pressed: String?
        let offscreenLift: Bool
        switch snapshot.phase {
        case .pressed(let id, _, _, _, _, _):
            pressed = id
            offscreenLift = false
        case .pointerDragging(let id, _, _, let index, _, _, _, _):
            pressed = id
            offscreenLift = style.presentation == .lift && !vm.visibleRow(index)
        default:
            pressed = nil
            offscreenLift = false
        }
        // A lifted row normally paints in place, but the viewport can unmount
        // that row while the pointer stays down. Keep its preview above the clip.
        var ghost: El<State>?
        var pending: SortablePendingGhost<State>?
        if let preview = vm.preview, preview.id == style.pointerId {
            let opacity: Float?
            switch style.presentation {
            case .ghost(let value, _): opacity = value
            case .lift where offscreenLift: opacity = 1
            default: opacity = nil
            }
            if let opacity {
                pending = .init(id: preview.id, payload: preview.payload, opacity: opacity)
                ghost = style.ghost(preview.payload.content, opacity: opacity, measure: measure,
                                    isCustom: preview.payload.isCustom)
            }
        }
        let handlers = core.map {
            SortableVirtualHandlers(core: $0, vm: vm, spec: self,
                                    selected: options.selected, draggable: options.draggable)
        }
        let keyboard = core != nil && core?.keyboardMode != .disabled
        var body: El<State> = col().key("\(listKey)-body").wFull().gap(style.gap).growth()
            .virtualRows(count: count, estimatedRowHeight: estimate, key: { model, i in
                itemKey(listKey, id(model, i))
            }, build: { model, i in
                var item = build(model, i)
                item.id = id(model, i)
                item.isSelected = item.isSelected || options.selected?(model, i) == true
                let accepts = item.dropOnto ?? defaultOnto
                let canDrag = item.isDraggable && options.draggable?(model, i) != false
                let rect = vm.register(generation, index: i, id: item.id, allowDropOnto: accepts,
                                       selected: item.isSelected, draggable: item.isDraggable,
                                       resync: dragging ? measure : nil)
                let ref = SortableVirtualItem(index: i, id: item.id, label: item.label,
                                              selected: item.isSelected)
                let handle: SortableHandle<State>
                if item.hasHandle, let handlers {
                    handle = SortableHandle { base in
                        let (target, key) = style.handleTarget(base, id: ref.id, label: ref.label,
                                                               focusRing: keyboard && canDrag)
                        return handlers.slot(target, item: ref, canDrag: canDrag, focusKey: key)
                    }
                } else { handle = SortableHandle() }
                item.content = item.resolved(handle)
                if style.presentation != .indicator, item.id == pressed {
                    if case .ghost = style.presentation {
                        vm.preview = (item.id, item.ghostPayload(item.content))
                    } else {
                        vm.preview = (item.id, item.defaultPreview(item.content))
                    }
                }
                let inner = style.inner(item, group: nil, index: i, acceptsDrop: accepts,
                                        hideInlineLift: offscreenLift)
                var slot = item.slot(el().key(itemKey(listKey, item.id)), tree: tree, index: i,
                                     count: count, keyboardFocusable: keyboard && !item.hasHandle, kit: style.kit)
                    .wFull().drawnRectInto(rect).child(inner)
                slot = style.withIndicator(slot, group: nil, index: i, count: count)
                if let handlers {
                    slot = handlers.observeDrag(slot, held: snapshot.isHeld, dragging: dragging)
                    if !item.hasHandle { slot = handlers.slot(slot, item: ref, canDrag: canDrag) }
                }
                return slot
            })
        if let height = options.height { body = body.virtualRowHeights(height) }
        if let (overscan, edge) = options.overscan { body = body.virtualOverscan(overscan, edge) }
        if let version = options.version { body = body.virtualRowsVersion(version) }
        if let reveal = options.reveal { body = body.revealSelected(reveal) }
        if let row = options.selectedRow { body = body.virtualSelectedRow(row.map { itemKey(listKey, $0) }) }
        if disableScrollAnchor { body = body.noScrollAnchor() }
        if let onLayout { body = body.chainOnLayoutHandler(onLayout) }
        if let decorate = options.decorate { body = decorate(body) }
        body = body.drawnRectInto(vm.bodyRect).onVisibleRows { model, range in
            vm.setVisible(range)
            return options.visible?(&model, range) ?? false
        }
        var result = list.child(body)
        if let handlers {
            result = handlers.observeDrag(result, held: false, dragging: dragging, list: true)
            result = handlers.container(result, lifted: snapshot.keyboardLiftedId != nil, kit: style.kit)
        }
        return (result, ghost, pending)
    }
}
#endif
