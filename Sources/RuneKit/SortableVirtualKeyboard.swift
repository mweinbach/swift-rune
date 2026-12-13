#if !RuneKitCoreOnly || RuneKitSortable
import Rune

extension SortableState {
    mutating func liftVirtual(
        _ row: SortableVirtualItem, at index: Int, count: Int, labels: SortableLabels?
    ) -> String {
        drag = SortableDragTracking(ids: [row.id], targetNoop: true)
        let target = SortableTarget(group: nil, index: index, gap: index, onHeader: false)
        phase = .keyboardLifted(itemId: row.id, itemLabel: row.label, fromGroup: nil,
                                fromIndex: index, target: target)
        let message = SortableLabel.announceLift(
            item: row.label, group: nil, position: index + 1, total: max(1, count)
        ).resolve(labels)
        lastAnnouncement = message
        return message
    }

    mutating func stepVirtual(
        _ next: Int, count: Int, labels: SortableLabels?
    ) -> (SortableTarget, String)? {
        guard count > 0, case let .keyboardLifted(id, label, _, from, old) = phase else { return nil }
        let destination = min(max(0, next), count - 1)
        let gap = sortableDestinationIndexToGap(fromGroup: nil, fromIndex: from, toGroup: nil,
                                                 index: destination, groupLen: count)
        let target = SortableTarget(group: nil, index: destination, gap: gap, onHeader: false)
        guard target != old else { return nil }
        drag.targetNoop = destination == from
        phase = .keyboardLifted(itemId: id, itemLabel: label, fromGroup: nil, fromIndex: from, target: target)
        let message = SortableLabel.announceMovePreview(
            item: label, group: nil, position: destination + 1, total: count
        ).resolve(labels)
        lastAnnouncement = message
        return (target, message)
    }

    mutating func directVirtual(
        _ row: SortableVirtualItem, at index: Int, up: Bool, count: Int, labels: SortableLabels?
    ) -> (SortableMove, String)? {
        guard count > 0 else { return nil }
        let destination = up ? max(index - 1, 0) : min(index + 1, count - 1)
        guard index != destination else { return nil }
        drag = SortableDragTracking()
        phase = .idle
        let message = SortableLabel.announceDirectMove(
            item: row.label, group: nil, position: destination + 1, total: count
        ).resolve(labels)
        lastAnnouncement = message
        let move = SortableMove(itemId: row.id, fromGroup: nil, fromIndex: index, toGroup: nil, toIndex: destination)
        return (move, message)
    }

    mutating func finishVirtual(
        cancelled: Bool, count: Int, labels: SortableLabels?
    ) -> (id: String, move: SortableMove?, message: String)? {
        guard case let .keyboardLifted(id, label, group, from, target) = phase else { return nil }
        drag = SortableDragTracking()
        phase = .idle
        let move = SortableMove(itemId: id, fromGroup: group, fromIndex: from, toGroup: target.group,
                                toIndex: target.index)
        let announcement: SortableLabel
        if cancelled {
            guardState = SortableReleaseGuard()
            announcement = .announceCancelled(item: label)
        } else if move.isNoop {
            announcement = .announceKept(item: label, group: nil, position: target.index + 1, total: max(1, count))
        } else {
            announcement = .announceDrop(item: label, group: nil, position: target.index + 1, total: max(1, count))
        }
        let message = announcement.resolve(labels)
        lastAnnouncement = message
        return (id, cancelled || move.isNoop ? nil : move, message)
    }
}

extension SortableVirtualHandlers {
    private func revealAndFocus(_ id: String, focusKey: String?, tx: inout Tx) {
        let key = itemKey(core.listKey, id)
        tx.scrollIntoView(key)
        if let focusKey { tx.focusWhenShownIn(key, focusKey, ring: true) }
        else { tx.focusWhenShown(key, ring: true) }
    }

    private func direct(
        _ model: inout State, item: SortableVirtualItem, index: Int, up: Bool,
        focusKey: String?, tx: inout Tx
    ) {
        let result = sortableWithState(&model, core.access) {
            $0.directVirtual(item, at: index, up: up, count: vm.count, labels: core.labels)
        }
        if let (move, message) = result {
            core.emitMove(&model, move, &tx)
            revealAndFocus(item.id, focusKey: focusKey, tx: &tx)
            tx.announce(message)
        }
    }

    private func liftedKey(_ model: inout State, key: KeyEvent, tx: inout Tx) -> Bool {
        let state = sortableWithState(&model, core.access) { $0 }
        guard let current = state.target?.index, state.keyboardLiftedId != nil,
              let command = SortableLiftedKey(key, repeated: tx.keyRepeat()) else { return false }
        let last = max(0, vm.count - 1)
        let next: Int
        switch command {
        case .step(.up): next = max(0, current - 1)
        case .step(.down): next = min(last, current + 1)
        case .step(.start): next = 0
        case .step(.end): next = last
        case .pageUp, .pageDown:
            let distance = vm.pageStep(core.measure.viewportSnapshot().rect?.w)
            if case .pageUp = command {
                next = max(0, current - distance)
            } else {
                next = min(last, current + min(Int.max - current, distance))
            }
        case .commit, .cancel:
            let result = sortableWithState(&model, core.access) {
                $0.finishVirtual(cancelled: key.key == .escape, count: vm.count, labels: core.labels)
            }
            if let result {
                if let move = result.move { core.emitMove(&model, move, &tx) }
                revealAndFocus(result.id, focusKey: vm.takeLiftedFocusKey(result.id), tx: &tx)
                tx.announce(result.message)
            }
            return true
        }
        let result = sortableWithState(&model, core.access) {
            $0.stepVirtual(next, count: vm.count, labels: core.labels)
        }
        if let (target, message) = result {
            let id = spec.id(model, min(target.gap, last))
            tx.scrollIntoView(itemKey(core.listKey, id))
            tx.announce(message)
        }
        return true
    }

    /// While lifted, hand focus to the stable list. The source may leave the
    /// materialized range without ending the keyboard interaction.
    func container(_ list: El<State>, lifted: Bool, kit: Kit) -> El<State> {
        guard lifted, core.keyboardMode != .disabled else { return list }
        return kit.focusRing(list.focusable(), 2, -2)
            .onKey { model, event, tx in liftedKey(&model, key: event, tx: &tx) }
            .onFocusChange { model, focused, tx in
                guard !focused else { return }
                let result = sortableWithState(&model, core.access) {
                    $0.finishVirtual(cancelled: true, count: vm.count, labels: core.labels)
                }
                if let result {
                    vm.clearLiftedFocusKey()
                    tx.announce(result.message)
                }
            }
    }

    func keyboard(_ base: El<State>, item: SortableVirtualItem, focusKey: String?) -> El<State> {
        guard core.keyboardMode != .disabled else { return base }
        var slot = base.focusable().onKey { model, key, tx in
            if sortableWithState(&model, core.access, { $0.keyboardLiftedId == item.id }) {
                return liftedKey(&model, key: key, tx: &tx)
            }
            guard let index = liveIndex(model, item), draggable?(model, index) != false else { return false }
            if let step = sortableAltArrow(key) {
                direct(&model, item: item, index: index, up: step == .up, focusKey: focusKey, tx: &tx)
                return true
            }
            guard sortableLiftTrigger(key, mode: core.keyboardMode, repeated: tx.keyRepeat()) else { return false }
            let message = sortableWithState(&model, core.access) {
                $0.liftVirtual(item, at: index, count: vm.count, labels: core.labels)
            }
            vm.setLiftedFocusKey(item.id, key: focusKey)
            tx.focus(core.listKey, ring: true)
            tx.announce(message)
            return true
        }
        for (up, action, kind) in [(true, "move-up", SortableLabel.moveUp), (false, "move-down", .moveDown)] {
            guard up ? item.index > 0 : item.index + 1 < vm.count else { continue }
            slot = slot.a11yAction(action, label: kind.resolve(core.labels)) { model, tx in
                guard let index = liveIndex(model, item), draggable?(model, index) != false else { return }
                direct(&model, item: item, index: index, up: up, focusKey: focusKey, tx: &tx)
            }
        }
        return slot
    }
}
#endif
