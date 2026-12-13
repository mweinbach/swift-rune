import Rune

final class LiveSheet: KitGestureSlot {
    let offset = Live<Vec2>(.zero)
    let opacity = Live<Float>(1)
    var dragging = false

    func snapRest() {
        offset.snap(.zero)
        opacity.snap(1)
    }

    func restore(reduced: Bool) {
        if reduced { snapRest() }
        else {
            offset.set(.zero)
            opacity.set(1)
        }
    }
}

struct SheetActions<State> {
    var lens: Headless.Lens<SheetState>?
    var onClose: TxHandler?
    var onDetent: ((inout State, SheetDetent, inout Tx) -> Void)?

    func closeHandler(_ slot: LiveSheet? = nil) -> TxHandler? {
        guard lens != nil || onClose != nil else { return nil }
        return TxHandler { (state: inout State, tx: inout Tx) in
            let notify = lens?.update(&state) { $0.close().contains(.dismissed) } ?? true
            slot?.dragging = false
            slot?.snapRest()
            if notify { onClose?.call(&state, &tx) }
        }
    }

    func detentHandler(_ target: SheetDetent? = nil) -> TxHandler? {
        guard let lens else { return nil }
        return TxHandler { (state: inout State, tx: inout Tx) in
            let effects = lens.update(&state) { sheet in
                if let target { return sheet.setDetent(target) }
                return sheet.toggleDetent()
            }
            for case let .detentChanged(detent) in effects {
                tx.haptic(.selection)
                onDetent?(&state, detent, &tx)
            }
        }
    }

    func dragHandler(
        metrics: SheetMetrics, config: SheetConfig, reduced: Bool, slot: LiveSheet
    ) -> DragHandler? {
        guard let lens else { return nil }
        return DragHandler { (state: inout State, drag: Drag, tx: inout Tx) in
            let now = tx.clock
            switch drag.phase {
            case .down:
                lens.update(&state) { sheet in
                    sheet.setConfig(config)
                    sheet.step(.dragStart(metrics: metrics, now: now))
                }
                slot.dragging = true
                slot.snapRest()
                tx.liveOnly()
            case .move:
                lens.update(&state) { sheet in
                    guard sheet.isDragging else { return }
                    sheet.step(.dragMove(dy: drag.delta.y, metrics: metrics, now: now))
                    slot.offset.snap(Vec2(0, sheet.visualDragDY(metrics)))
                    slot.opacity.snap(sheet.scrimOpacity(metrics))
                }
                tx.liveOnly()
            case .up:
                slot.dragging = false
                if drag.isCancelled {
                    lens.update(&state) { $0.step(.dragCancel) }
                    slot.restore(reduced: reduced)
                    return
                }
                let effects = lens.update(&state) { $0.step(.dragEnd(dy: drag.delta.y, metrics: metrics, now: now)) }
                for effect in effects {
                    switch effect {
                    case .dismissed:
                        slot.snapRest()
                        onClose?.call(&state, &tx)
                        return
                    case let .detentChanged(stop):
                        slot.snapRest()
                        tx.haptic(.impact(.light))
                        onDetent?(&state, stop, &tx)
                        return
                    case .opened, .snapped: break
                    }
                }
                slot.restore(reduced: reduced)
            }
        }
    }
}
