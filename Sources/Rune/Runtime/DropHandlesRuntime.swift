import Foundation
import RuneMotion

// MARK: - Handle drag/drop routing (`runtime/input/drop/handles.rs`, bf28c3b5a)
//
// `drag_file_handles` / `drop_file_handles` and their `_with` forms: an opaque handle drag (the
// browser's `dragenter` / `dragover`, whose file names stay hidden until `drop`) hovers the
// innermost `El.onDropFileHandles` target, which optimistically accepts; a handle drop hit-tests
// the targets that take handles (or claim handle rejects), splits the handles by the target's
// `acceptsFiles` / `acceptsExtensions`, and reports whether a target claimed it
// (`take_last_drop_claimed`) so the web host falls back to focused text-field file paste
// only when none did. Both share the window's file drag session (`FileDragSession.swift`): the
// same `FileDragId`, `onFileDrag` notifications, hover state (`dropHoverPath`), and
// `El.onDropHoverWithin` observers.

extension Runtime {
    /// An opaque handle-based file drag (such as a browser `dragenter` / `dragover` where file
    /// names are hidden until `drop`) entered the window at `point`. The innermost
    /// `El.onDropFileHandles` under `point` hears `onDropHover(true)` (`drag_file_handles` /
    /// `drag_file_handles_with`).
    public func dragFileHandles(at point: Vec2?, mods: Mods = .none, allowed: DragOperations = .copy, at now: Double = 0.0) {
        _ = dragHandlePayload(at: point, meta: FileDragMeta(mods: mods, allowed: allowed), at: now)
    }

    /// Cross-target `handles` dropped at `point` (window points, or `nil` when the platform
    /// doesn't say), with modifier keys, source-allowed operations, and an optional
    /// host-committed operation (`drop_file_handles` / `drop_file_handles_with`).
    public func dropFileHandles(
        _ handles: [RuneFileHandle],
        at point: Vec2?,
        mods: Mods = .none,
        allowed: DragOperations = .copy,
        operation: DragOperation? = nil,
        at now: Double = 0.0
    ) {
        let meta = FileDragMeta(mods: mods, allowed: allowed)
        if !liveVisible || holdsFileStep(aims: true) || !fileDragSession.heldHandleSteps.isEmpty {
            fileDragSession.heldHandleSteps.append(.drop(handles: handles, point: point, meta: meta, operation: operation, at: now))
            return
        }
        performDropFileHandles(handles, at: point, meta: meta, operation: operation, at: now)
    }

    internal func dragHandlePayload(at point: Vec2?, meta: FileDragMeta, at now: Double) -> Bool {
        if !liveVisible || holdsFileStep(aims: true) || !fileDragSession.heldHandleSteps.isEmpty {
            fileDragSession.heldHandleSteps.append(.drag(point: point, meta: meta, at: now))
            return true
        }
        return performDragHandlePayload(at: point, meta: meta, at: now)
    }

    // MARK: Hover (`drag_payload_with` + `hover_files` for `DragPayload::OpaqueHandles`)

    /// Returns whether anything this step aims at changed (a new target, observers within, the
    /// point, modifiers, or the operation the target's feedback resolves).
    @discardableResult
    internal func performDragHandlePayload(at point: Vec2?, meta: FileDragMeta, at now: Double) -> Bool {
        currentTime = now
        let previousPoint = draggedFilesPoint
        let previousMeta = fileDragSession.meta
        let previousOp = sync2921.activeDropOperation
        let id = fileDragSession.currentOrAllocId()
        let entering = fileDragSession.payload != .opaqueHandles
        fileDragSession.payload = .opaqueHandles
        fileDragSession.endingId = nil
        fileDragSession.meta = meta
        draggedFilesPoint = point
        sync2921.activeDragPaths = []
        sync2921.activeDragMods = meta.mods
        sync2921.activeDragOperations = meta.allowed

        var changed = notifyFileDragEnter(id: id, payload: .opaqueHandles, meta: meta, at: now) || entering
        let target = point.flatMap { handleHoverTarget(at: $0) }
        let feedback = evaluateHandleFeedback(target: target, id: id, at: point, meta: meta)
        sync2921.activeDropOperation = feedback.operation
        let context = HandleDragContext(id: id, point: point, meta: meta, operation: feedback.operation)

        if target?.path != dropHoverPath || (target != nil && !dropHoverAccepted) {
            endFileDropHover(at: now)
            if let target {
                dropHoverPath = target.path
                dropHoverKey = target.key
                dropHoverAccepted = true
                let onHover = target.drop?.onDropHover
                activeDropHoverEnd = onHover.map { cb in { state, tx in cb(&state, false, &tx) } }
                fileDragSession.hoverOperationOverride = nil
                if let onHover {
                    var tx = handleDragTx(context, rect: target.rect, at: now)
                    onHover(&state, true, &tx)
                    recordHandleHoverOverride(tx, path: target.path, meta: meta)
                    applyTx(tx, at: now)
                    if !tx.liveOnlyRequested { dirtyCommit(at: now, why: CommitWhy.input) }
                }
            }
            changed = true
        }

        changed = updateHandleHoverWithin(at: point, context: context, at: now) || changed

        let moved = previousPoint != point
        let metaChanged = previousMeta != meta
        if let target, let point, moved || metaChanged || changed, let onMove = target.drop?.onDropMove {
            var tx = handleDragTx(context, rect: target.rect, at: now)
            tx.dropPoint = fileDropPoint(windowPos: point, rect: target.rect)
            onMove(&state, [], &tx)
            recordHandleHoverOverride(tx, path: target.path, meta: meta)
            applyTx(tx, at: now)
            if !tx.liveOnlyRequested { dirtyCommit(at: now, why: CommitWhy.input) }
        }
        if let point, moved || metaChanged {
            for path in handleMoveWithinChain(at: point) {
                guard let idx = nodeByPath[path], let onMoveWithin = flatNodes[idx].el.handlers.drop?.onDropMoveWithin else { continue }
                let rect = presentedRectByPath[path] ?? flatNodes[idx].targetRect
                var tx = handleDragTx(context, rect: rect, at: now)
                onMoveWithin(&state, fileDropPointerEvent(windowPos: point, rect: rect), &tx)
                applyTx(tx, at: now)
                if !tx.liveOnlyRequested { dirtyCommit(at: now, why: CommitWhy.input) }
            }
        }
        pendingDropHoverChanged = pendingDropHoverChanged || changed
        return changed || moved || metaChanged || previousOp != feedback.operation
            || target.map { $0.drop?.dropFeedback != nil } == true
    }

    // MARK: Drop (`run_drop_handles`)

    internal func performDropFileHandles(_ handles: [RuneFileHandle], at point: Vec2?, meta: FileDragMeta, operation: DragOperation?, at now: Double) {
        let inputMark = beginInputDispatch(at: now, routed: true)
        defer { endInputDispatch(inputMark) }
        currentTime = now
        let id = fileDragSession.currentOrAllocId()
        let previousOverride = fileDragSession.hoverOperationOverride
        fileDragSession.hoverOperationOverride = nil
        fileDragSession.overId = nil
        fileDragSession.payload = nil
        fileDragSession.endingId = id
        draggedFilesPoint = nil

        let target = point.flatMap { handleDropTarget(at: $0, handles: handles) }
        let baseFeedback = evaluateHandleFeedback(target: target, id: id, at: point, meta: meta)
        endFileDropHover(at: now)
        endOpaqueHandleHoverWithin(at: now)

        var claimed = false
        if let target, let spec = target.handles {
            var resolvedOp = operation ?? baseFeedback.operation
            var hadOverride = target.drop?.dropFeedback != nil
            if operation == nil, let previousOverride, previousOverride.path == target.path {
                resolvedOp = previousOverride.operation.flatMap { meta.allowed.contains($0) ? $0 : nil }
                hadOverride = true
            }
            let refusedByFeedback = operation == nil && hadOverride && resolvedOp == nil
            var tx = makeTx(at: now)
            tx.setFileDragContext(
                id: id,
                point: point.map { fileDropPoint(windowPos: $0, rect: target.rect) },
                paths: [],
                mods: meta.mods,
                allowed: meta.allowed,
                operation: resolvedOp
            )
            var ran = false
            if !target.accepted.isEmpty, !refusedByFeedback, let onDrop = spec.onDropFileHandles {
                onDrop(&state, target.accepted, &tx)
                ran = true
                claimed = true
            }
            if !target.rejected.isEmpty {
                if let onReject = spec.onDropRejectedFileHandles {
                    onReject(&state, target.rejected, &tx)
                    ran = true
                    claimed = true
                } else if spec.claimsRejectsHandles(target.drop), !refusedByFeedback {
                    claimed = true
                }
            }
            if ran {
                tx.clearFileDragContext()
                applyTx(tx, at: now)
                if !tx.liveOnlyRequested { dirtyCommit(at: now, why: CommitWhy.input) }
            }
        }
        fileDragSession.lastDropClaimed = claimed
        sync2921.activeDropOperation = nil
        resetFileDragMeta()
        notifyFileDragLeave(at: now)
    }

    // MARK: Targets & feedback

    internal struct HandleDropTarget {
        var path: String
        var key: String?
        var rect: MotionRect
        var drop: DropSpec<State>?
        var handles: DropFileHandlesSpec<State>?
        var accepted: [RuneFileHandle]
        var rejected: [RuneFileHandle]
        /// An opaque hover accepts before the names are known (`Target::opaque`).
        var opaque: Bool

        var takesSome: Bool { opaque || !accepted.isEmpty }
    }

    internal struct HandleDragContext {
        var id: FileDragId
        var point: Vec2?
        var meta: FileDragMeta
        var operation: DragOperation?
    }

    /// `drop_target_in_chain` for `DragPayload::OpaqueHandles`: the innermost element that takes
    /// handle drops.
    internal func handleHoverTarget(at point: Vec2) -> HandleDropTarget? {
        guard let hit = hitTestDetailed(at: point, canRepaintDuringQuery: true, predicate: { node in
            node.el.handlers.dropFileHandles?.takesHandleDrop == true
        }) else { return nil }
        let el = hit.node.el
        return HandleDropTarget(
            path: hit.node.path, key: hit.node.key, rect: hit.rect,
            drop: el.handlers.drop, handles: el.handlers.dropFileHandles,
            accepted: [], rejected: [], opaque: true
        )
    }

    /// `drop_handle_target_in_chain`: the innermost element that takes some of `handles`, or
    /// that claims handle rejects.
    internal func handleDropTarget(at point: Vec2, handles: [RuneFileHandle]) -> HandleDropTarget? {
        func split(_ node: FlatNode) -> (accepted: [RuneFileHandle], rejected: [RuneFileHandle], claims: Bool)? {
            guard let spec = node.el.handlers.dropFileHandles else { return nil }
            let claims = spec.claimsRejectsHandles(node.el.handlers.drop)
            guard spec.takesHandleDrop || claims else { return nil }
            let (accepted, rejected) = spec.splitHandles(handles, accepts: node.el.handlers.drop?.accepts)
            return (accepted, rejected, claims)
        }
        guard let hit = hitTestDetailed(at: point, canRepaintDuringQuery: true, predicate: { node in
            guard let s = split(node) else { return false }
            return !s.accepted.isEmpty || (!s.rejected.isEmpty && s.claims)
        }), let s = split(hit.node) else { return nil }
        let el = hit.node.el
        return HandleDropTarget(
            path: hit.node.path, key: hit.node.key, rect: hit.rect,
            drop: el.handlers.drop, handles: el.handlers.dropFileHandles,
            accepted: s.accepted, rejected: s.rejected, opaque: false
        )
    }

    /// `evaluate_handle_feedback` / `evaluate_target_feedback`: the target's `El.dropFeedback`,
    /// constrained to what the source allows, or a copy when it takes the drag.
    internal func evaluateHandleFeedback(target: HandleDropTarget?, id: FileDragId, at point: Vec2?, meta: FileDragMeta) -> DropFeedback {
        guard let target else { return .none() }
        if let feedback = target.drop?.dropFeedback {
            let info = DropInfo(
                paths: [],
                point: point.map { fileDropPointerEvent(windowPos: $0, rect: target.rect) },
                mods: meta.mods,
                allowed: meta.allowed,
                dragId: id
            )
            var result = feedback(state, info)
            if let op = result.operation, !meta.allowed.contains(op) { result.operation = nil }
            return result
        }
        let rejectsTaken = !target.rejected.isEmpty
            && (target.drop?.onDropRejected != nil || target.handles?.onDropRejectedFileHandles != nil)
        let acceptsDrop = target.takesSome || rejectsTaken
        return DropFeedback(operation: acceptsDrop && meta.allowed.contains(.copy) ? .copy : nil)
    }

    // MARK: Observers within (`set_drop_hover_within` / `on_drop_move_within`)

    private func handleHoverWithinChain(at point: Vec2?) -> [String] {
        guard let point, let top = hitTestDetailed(at: point, predicate: { _ in true }) else { return [] }
        var paths: [String] = []
        var cur: Int? = top.node.index
        while let i = cur, flatNodes.indices.contains(i) {
            let node = flatNodes[i]
            if !node.effectiveInert, node.el.handlers.drop?.onDropHoverWithin != nil { paths.append(node.path) }
            cur = node.parentIndex
        }
        return paths
    }

    private func handleMoveWithinChain(at point: Vec2) -> [String] {
        guard let top = hitTestDetailed(at: point, predicate: { _ in true }) else { return [] }
        var paths: [String] = []
        var cur: Int? = top.node.index
        while let i = cur, flatNodes.indices.contains(i) {
            let node = flatNodes[i]
            if !node.effectiveInert, node.el.handlers.drop?.onDropMoveWithin != nil { paths.append(node.path) }
            cur = node.parentIndex
        }
        return paths
    }

    /// Moves the `El.onDropHoverWithin` observers to those around `point`: `false` (with the drag
    /// cleared) for the ones left, `true` (with the drag) for the ones entered.
    private func updateHandleHoverWithin(at point: Vec2?, context: HandleDragContext?, at now: Double) -> Bool {
        let next = handleHoverWithinChain(at: point)
        let previous = sync2921.activeDropHoverWithinPaths
        sync2921.activeDropHoverWithinPaths = Set(next)
        var ran = false
        for path in previous.sorted() where !next.contains(path) {
            guard let idx = nodeByPath[path], let onWithin = flatNodes[idx].el.handlers.drop?.onDropHoverWithin else { continue }
            var tx = makeTx(at: now)
            tx.clearFileDragContext()
            onWithin(&state, false, &tx)
            applyTx(tx, at: now)
            if !tx.liveOnlyRequested { dirtyCommit(at: now, why: CommitWhy.input) }
            ran = true
        }
        for path in next where !previous.contains(path) {
            guard let idx = nodeByPath[path], let onWithin = flatNodes[idx].el.handlers.drop?.onDropHoverWithin else { continue }
            let rect = presentedRectByPath[path] ?? flatNodes[idx].targetRect
            var tx: Tx
            if let context { tx = handleDragTx(context, rect: rect, at: now) } else { tx = makeTx(at: now); tx.clearFileDragContext() }
            onWithin(&state, true, &tx)
            applyTx(tx, at: now)
            if !tx.liveOnlyRequested { dirtyCommit(at: now, why: CommitWhy.input) }
            ran = true
        }
        return ran
    }

    /// Ends the observers within of an opaque handle drag that left or dropped.
    internal func endOpaqueHandleHoverWithin(at now: Double) {
        guard !sync2921.activeDropHoverWithinPaths.isEmpty else { return }
        _ = updateHandleHoverWithin(at: nil, context: nil, at: now)
    }

    // MARK: Drag context helpers

    /// `set_tx_drag(tx, Some(id), drop_point, payload.tx_paths(), meta, op)` for an opaque drag.
    private func handleDragTx(_ context: HandleDragContext, rect: MotionRect, at now: Double) -> Tx {
        var tx = makeTx(at: now)
        tx.setFileDragContext(
            id: context.id,
            point: context.point.map { fileDropPoint(windowPos: $0, rect: rect) },
            paths: [],
            mods: context.meta.mods,
            allowed: context.meta.allowed,
            operation: context.operation
        )
        return tx
    }

    /// `Over::tx_op_override`: the operation a hover callback set (`Tx.setDropOperation`), for
    /// the drop on the same target.
    private func recordHandleHoverOverride(_ tx: Tx, path: String, meta: FileDragMeta) {
        guard let override = tx.dropOperationOverride else { return }
        fileDragSession.hoverOperationOverride = (path, override.flatMap { meta.allowed.contains($0) ? $0 : nil })
    }

    internal func fileDropPoint(windowPos: Vec2, rect: MotionRect) -> PointerPress {
        PointerPress(
            window: windowPos,
            local: Vec2(windowPos.x - rect.left, windowPos.y - rect.top),
            elementSize: Vec2(rect.width, rect.height),
            button: .primary,
            mods: .none,
            clicks: 0
        )
    }

    internal func fileDropPointerEvent(windowPos: Vec2, rect: MotionRect) -> PointerEvent {
        PointerEvent(
            x: windowPos.x - rect.left,
            y: windowPos.y - rect.top,
            windowX: windowPos.x,
            windowY: windowPos.y,
            w: rect.width,
            h: rect.height,
            pressing: false
        )
    }

    /// The hover end a file step runs when its target changes or the drag goes (the shared
    /// `dropHoverPath` state's `endDropHover`): `false` to the hovered target, with the drag
    /// cleared.
    internal func endFileDropHover(at now: Double, why: UInt16 = CommitWhy.input) {
        guard dropHoverPath != nil else { return }
        let endFn = activeDropHoverEnd
        dropHoverPath = nil
        dropHoverKey = nil
        dropHoverAccepted = false
        activeDropHoverEnd = nil
        pendingDropMovePoint = nil
        lastEmittedDropMovePoint = nil
        guard let endFn else { return }
        var tx = makeTx(at: now)
        tx.clearFileDragContext()
        endFn(&state, &tx)
        applyTx(tx, at: now, why: why)
        if !tx.liveOnlyRequested { dirtyCommit(at: now, why: why) }
    }
}
