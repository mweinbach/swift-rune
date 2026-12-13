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
        dragPayload(.opaqueHandles, at: point, meta: FileDragMeta(mods: mods, allowed: allowed), at: now)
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
        let meta = FileDragMeta(mods: mods, allowed: allowed, selected: operation)
        dropPayload(.handles(handles), at: point, meta: meta, at: now)
    }

    // MARK: Hover and feedback

    /// Resolves the target on every move. A dual drag can change representation when
    /// it enters another element, without changing its window-wide identifier.
    @discardableResult
    internal func performDragPayload(
        _ payload: FileDragPayload, at point: Vec2?, meta: FileDragMeta, at now: Double
    ) -> Bool {
        currentTime = now
        let moved = draggedFilesPoint != point
        let metaChanged = fileDragSession.meta != meta
        let entering = fileDragSession.payload != payload
        let previousFeedback = fileDragSession.feedback
        let id = fileDragSession.currentOrAllocId()
        fileDragSession.payload = payload
        setFileDragMeta(meta, paths: payload.txPaths)
        draggedFilesPoint = point
        let windowChanged = notifyFileDragEnter(id: id, payload: payload, meta: meta, at: now)
        guard !filesHeld else { return windowChanged }

        let target = externalDropTarget(payload, at: point, meta: meta, id: id)
        let feedback = evaluateDropFeedback(target: target, id: id, at: point, meta: meta)
        let caretMoved = externalTextCaret != target?.inputCaret
        setExternalTextCaret(target?.inputCaret)
        let accepted = target?.takesSome == true
        let changed = target?.path != dropHoverPath || accepted != dropHoverAccepted
        if changed {
            endFileDropHover(at: now)
            fileDragSession.hoverOperationOverride = nil
            fileDragSession.hoverDescriptionOverride = nil
        }
        fileDragSession.feedback = feedback
        fileDragSession.feedbackPoint = point
        fileDragSession.feedbackMeta = meta
        fileDragSession.feedbackCommit = commitCount
        sync2921.activeDropOperation = meta.reportedOperation(feedback)
        var context = DragContext(
            id: id, point: point, paths: payload.txPaths, meta: meta, operation: sync2921.activeDropOperation
        )
        if changed, let target {
            dropHoverPath = target.path
            dropHoverKey = target.key
            dropHoverAccepted = accepted
            let onHover = accepted ? target.drop?.onDropHover : target.drop?.onDropRejectedHover
            activeDropHoverEnd = onHover.map { cb in { state, tx in cb(&state, false, &tx) } }
            if let onHover {
                var tx = dragTx(context, path: target.path, rect: target.rect, at: now)
                invokeInputHandler(&tx) { state, tx in onHover(&state, true, &tx) }
                recordDropOverrides(tx, meta: meta)
                applyTx(tx, at: now)
                if !tx.liveOnlyRequested { dirtyCommit(at: now, why: CommitWhy.input) }
            }
        }
        applyDropOverrides(meta)
        context.operation = sync2921.activeDropOperation
        // Passive ancestors see text only when an element in the chain accepts text.
        let withinPoint = payload.isFileDrag || target != nil ? point : nil
        var withinChanged = updateDropHoverWithin(at: withinPoint, context: context, at: now)
        var scheduledMove = false
        if let point, accepted, target?.drop?.onDropMove != nil,
           changed || metaChanged || entering || moved {
            scheduledMove = pendingDropMovePoint == nil
            pendingDropMovePoint = point
        }
        if let withinPoint, moved || metaChanged || entering {
            for path in handleMoveWithinChain(at: withinPoint) {
                guard let idx = nodeByPath[path], let callback = flatNodes[idx].el.handlers.drop?.onDropMoveWithin else { continue }
                let rect = presentedRectByPath[path] ?? flatNodes[idx].targetRect
                var tx = dragTx(context, path: path, rect: rect, at: now)
                invokeInputHandler(&tx) { state, tx in
                    callback(&state, fileDropPointerEvent(windowPos: withinPoint, rect: rect), &tx)
                }
                applyTx(tx, at: now)
                if !tx.liveOnlyRequested { dirtyCommit(at: now, why: CommitWhy.input) }
                withinChanged = true
            }
        }
        let wake = entering || caretMoved || windowChanged || changed || withinChanged || scheduledMove || metaChanged
            || previousFeedback != fileDragSession.feedback || target?.drop?.dropFeedback != nil
        pendingDropHoverChanged = pendingDropHoverChanged || wake
        return wake
    }

    internal func recordDropOverrides(_ tx: Tx, meta: FileDragMeta) {
        if let op = tx.dropOperationOverride {
            fileDragSession.hoverOperationOverride = .some(op.flatMap { meta.allowed.contains($0) ? $0 : nil })
        }
        if let desc = tx.dropDescriptionOverride { fileDragSession.hoverDescriptionOverride = .some(desc) }
        applyDropOverrides(meta)
    }

    private func applyDropOverrides(_ meta: FileDragMeta) {
        guard var feedback = fileDragSession.feedback else { return }
        if let op = fileDragSession.hoverOperationOverride {
            feedback = feedback.withOperation(op).withAccepted(nil).constrained(to: meta.allowed)
        }
        if let desc = fileDragSession.hoverDescriptionOverride { feedback = feedback.withDescription(desc) }
        fileDragSession.feedback = feedback
        sync2921.activeDropOperation = meta.reportedOperation(feedback)
    }

    // MARK: Drop

    /// A feedback callback may refuse an uncommitted operation. An explicit operation
    /// committed by the host wins over a preference expressed while hovering.
    @discardableResult
    internal func performDropPayload(
        _ content: ExternalDropContent, at point: Vec2?, meta: FileDragMeta, at now: Double
    ) -> Bool {
        let inputMark = beginInputDispatch(at: now, routed: true)
        defer { endInputDispatch(inputMark) }
        currentTime = now
        flushDropMove(at: now)
        cancelPendingAsk()
        let id = fileDragSession.currentOrAllocId()
        let targetPoint: Vec2?
        if case .paths = content { targetPoint = point ?? draggedFilesPoint } else { targetPoint = point }
        let target: ExternalDropTarget?
        if case .handles(let handles) = content {
            target = handleDropTarget(at: targetPoint, handles: handles)
        } else {
            target = externalDropTarget(content.payload, at: targetPoint, meta: meta, id: id)
        }
        let feedback = evaluateDropFeedback(target: target, id: id, at: targetPoint, meta: meta)
        let traceTiming = beginInteraction("on_drop_files", 3, nil)
        defer { endInteraction(traceTiming) }
        let previousOverride = target?.path == dropHoverPath ? fileDragSession.hoverOperationOverride : nil
        endFileDragSession()
        endFileDropHover(at: now)
        endDropHoverWithin(at: now)

        var claimed = false
        var armedAsk = false
        if let target {
            var operation = meta.selected ?? feedback.resolvedOperation(meta.mods)
            var hadOverride = target.drop?.dropFeedback != nil
            if meta.selected == nil, let previousOverride {
                operation = previousOverride.flatMap { meta.allowed.contains($0) ? $0 : nil }
                hadOverride = true
            }
            let refused = meta.selected == nil && hadOverride && operation == nil
            let context = DragContext(
                id: id, point: targetPoint, paths: target.paths, meta: meta, operation: operation
            )
            var tx = dragTx(context, path: target.path, rect: target.rect, at: now)
            if operation == .ask && target.takesSome && !refused {
                fileDragSession.pendingAskId = id
                armedAsk = true
            }
            var ran = false
            switch (content, target.opaque) {
            case (.handles, _):
                if !target.accepted.isEmpty, !refused, let callback = target.handles?.onDropFileHandles {
                    invokeInputHandler(&tx) { state, tx in callback(&state, target.accepted, &tx) }
                    ran = true
                }
                if !target.rejected.isEmpty {
                    if let callback = target.handles?.onDropRejectedFileHandles {
                        invokeInputHandler(&tx) { state, tx in callback(&state, target.rejected, &tx) }
                        ran = true
                    } else if !refused && target.handles?.claimsRejectsHandles(target.drop) == true {
                        claimed = true
                    }
                }
            case (.text(let text), _), (.pathsAndText(_, let text), true):
                if !refused, let caret = target.inputCaret, operation != nil {
                    claimed = insertExternalText(text, at: caret, now: now)
                } else if !refused, let callback = target.drop?.onDropText {
                    invokeInputHandler(&tx) { state, tx in callback(&state, text, &tx) }
                    ran = true
                }
            case (.paths, _), (.pathsAndText, false):
                if !target.acceptedPaths.isEmpty, !refused, let callback = target.drop?.onDropFiles {
                    invokeInputHandler(&tx) { state, tx in callback(&state, target.acceptedPaths, &tx) }
                    ran = true
                }
                if !target.rejectedPaths.isEmpty {
                    if let callback = target.drop?.onDropRejected {
                        invokeInputHandler(&tx) { state, tx in callback(&state, target.rejectedPaths, &tx) }
                        ran = true
                    } else if !refused && target.drop?.claimsRejects == true {
                        claimed = true
                    }
                }
            }
            if ran {
                claimed = true
                tx.clearFileDragContext()
                applyTx(tx, at: now)
                if !tx.liveOnlyRequested { dirtyCommit(at: now, why: CommitWhy.input) }
            }
        }
        // Preserve the Swift-only window fallback for unclaimed path drops.
        let paths = content.payload.txPaths
        if target == nil, !paths.isEmpty, let appDrop = onAppFileDrop {
            var tx = makeTx(at: now)
            tx.setFileDragContext(
                id: id, point: targetPoint.map { PointerPress(window: $0, local: $0, elementSize: viewport) },
                paths: paths, mods: meta.mods, allowed: meta.allowed, operation: meta.selected
            )
            invokeInputHandler(&tx) { state, tx in appDrop(&state, paths, &tx) }
            applyTx(tx, at: now)
            if !tx.liveOnlyRequested { dirtyCommit(at: now, why: CommitWhy.input) }
            claimed = true
        }
        if !claimed && armedAsk {
            cancelPendingAsk()
        } else if !armedAsk && meta.selected == .ask {
            fileDragSession.pendingDropFinishes.append((id, nil))
        }
        fileDragSession.lastDropClaimed = claimed
        notifyFileDragLeave(at: now)
        return claimed
    }

    // MARK: Targets & feedback

    internal struct ExternalDropTarget {
        var path: String
        var key: String?
        var rect: MotionRect
        var drop: DropSpec<State>?
        var handles: DropFileHandlesSpec<State>?
        var accepted: [RuneFileHandle] = []
        var rejected: [RuneFileHandle] = []
        var paths: [URL] = []
        var acceptedPaths: [URL] = []
        var rejectedPaths: [URL] = []
        /// Opaque handle hovers and text drags have no path-based filters.
        var opaque: Bool
        var inputCaret: InputDropCaret? = nil

        var takesSome: Bool { opaque || !accepted.isEmpty || !acceptedPaths.isEmpty }
    }

    internal struct DragContext {
        var id: FileDragId
        var point: Vec2?
        var paths: [URL]
        var meta: FileDragMeta
        var operation: DragOperation?
    }

    /// A destination with an explicit file rejection handler also wins over text fallback.
    /// Query the operation for the current native drag without moving it,
    /// running enter/leave callbacks or publishing new hover state.
    public func evaluateDropOperation() -> DragOperation? {
        guard let id = fileDragSession.overId, let payload = fileDragSession.payload else { return nil }
        let point = draggedFilesPoint
        let meta = fileDragSession.meta
        if let feedback = fileDragSession.feedback,
           fileDragSession.feedbackCommit == commitCount, fileDragSession.feedbackPoint == point,
           fileDragSession.feedbackMeta == meta {
            return feedback.resolvedOperation(meta.mods)
        }
        let target = externalDropTarget(payload, at: point, meta: meta, id: id)
        return evaluateDropFeedback(target: target, id: id, at: point, meta: meta).resolvedOperation(meta.mods)
    }

    private func externalDropTarget(
        _ payload: FileDragPayload, at point: Vec2?, meta: FileDragMeta, id: FileDragId
    ) -> ExternalDropTarget? {
        let paths = payload.txPaths
        if !paths.isEmpty, let target = pathDropTarget(paths, at: point, id: id, meta: meta) { return target }
        if case .paths = payload { return nil }
        if payload != .opaqueHandles, let point,
           let top = hitTestDetailed(at: point, predicate: { [self] node in
               node.el.handlers.drop?.onDropText != nil || admitsNodeHit(node)
           }) {
            // Explicit text handlers win at the same level and within the
            // editor. A file destination has already had first refusal.
            var current: Int? = top.node.index
            while let i = current, flatNodes.indices.contains(i) {
                let node = flatNodes[i]
                if node.el.handlers.drop?.onDropText != nil { break }
                if let field = textboxInput(i) {
                    let input = flatNodes[field]
                    if input.el.handlers.drop?.onDropText != nil { break }
                    if let caret = inputDropCaret(field, at: point) {
                        return ExternalDropTarget(path: input.path, key: input.key,
                            rect: presentedRectByPath[input.path] ?? input.targetRect, drop: nil,
                            handles: nil, opaque: true, inputCaret: caret)
                    }
                }
                current = node.parentIndex
            }
        }
        let accepts: (FlatNode) -> Bool = { node in
            if payload == .opaqueHandles { return node.el.handlers.dropFileHandles?.takesHandleDrop == true }
            return node.el.handlers.drop?.onDropText != nil
        }
        guard let hit = externalDropHit(at: point, predicate: accepts) else { return nil }
        return ExternalDropTarget(
            path: hit.node.path, key: hit.node.key, rect: hit.rect, drop: hit.node.el.handlers.drop,
            handles: hit.node.el.handlers.dropFileHandles, opaque: true
        )
    }

    /// The active modal or app root receives drops whose host omitted the position.
    private func externalDropHit(
        at point: Vec2?, predicate: (FlatNode) -> Bool
    ) -> (node: FlatNode, rect: MotionRect)? {
        if let point {
            return withoutActuallyEscaping(predicate) { test in
                guard let hit = hitTestDetailed(at: point, canRepaintDuringQuery: true, predicate: test) else { return nil }
                return (hit.node, hit.rect)
            }
        }
        guard !flatNodes.isEmpty else { return nil }
        let root = activeModalPath.flatMap { currentNodeIndex($0) } ?? playgroundAppRootNodeIndex()
        guard flatNodes.indices.contains(root), !subtreeExiting(root) else { return nil }
        let node = flatNodes[root]
        guard !node.effectiveInert, predicate(node) else { return nil }
        return (node, presentedRectByPath[node.path] ?? node.targetRect)
    }

    internal func pathDropTarget(
        _ paths: [URL], at point: Vec2?, id: FileDragId?, meta: FileDragMeta
    ) -> ExternalDropTarget? {
        var split: (accepted: [URL], rejected: [URL]) = ([], [])
        guard let hit = externalDropHit(at: point, predicate: { node in
            guard let spec = node.el.handlers.drop else { return false }
            let rect = presentedRectByPath[node.path] ?? node.targetRect
            let info = DropInfo(paths: paths, point: point.map { fileDropPointerEvent(windowPos: $0, rect: rect) },
                                mods: meta.mods, allowed: meta.allowed, dragId: id)
            // Swift filters can trigger a repaint during a query, including a filter-only
            // overlay. Evaluate them before deciding whether this element consumes the files.
            if withTurnRead({ spec.acceptsDrag?($0, info) }) == false {
                split = ([], paths)
            } else {
                split = spec.split(paths)
                if spec.onDropFiles == nil { split = ([], paths) }
            }
            return !split.accepted.isEmpty || (!split.rejected.isEmpty && spec.claimsRejects)
        }) else { return nil }
        return ExternalDropTarget(
            path: hit.node.path, key: hit.node.key, rect: hit.rect, drop: hit.node.el.handlers.drop,
            handles: hit.node.el.handlers.dropFileHandles, paths: paths, acceptedPaths: split.accepted,
            rejectedPaths: split.rejected, opaque: false
        )
    }

    /// `drop_handle_target_in_chain`: the innermost element that takes some of `handles`, or
    /// that claims handle rejects.
    internal func handleDropTarget(at point: Vec2?, handles: [RuneFileHandle]) -> ExternalDropTarget? {
        func split(_ node: FlatNode) -> (accepted: [RuneFileHandle], rejected: [RuneFileHandle], claims: Bool)? {
            guard let spec = node.el.handlers.dropFileHandles else { return nil }
            let claims = spec.claimsRejectsHandles(node.el.handlers.drop)
            guard spec.takesHandleDrop || claims else { return nil }
            let (accepted, rejected) = spec.splitHandles(handles, accepts: node.el.handlers.drop?.accepts)
            return (accepted, rejected, claims)
        }
        guard let hit = externalDropHit(at: point, predicate: { node in
            guard let s = split(node) else { return false }
            return !s.accepted.isEmpty || (!s.rejected.isEmpty && s.claims)
        }), let s = split(hit.node) else { return nil }
        let el = hit.node.el
        return ExternalDropTarget(
            path: hit.node.path, key: hit.node.key, rect: hit.rect,
            drop: el.handlers.drop, handles: el.handlers.dropFileHandles,
            accepted: s.accepted, rejected: s.rejected, opaque: false
        )
    }

    /// `evaluate_handle_feedback` / `evaluate_target_feedback`: the target's `El.dropFeedback`,
    /// constrained to what the source allows, or a copy when it takes the drag.
    internal func evaluateDropFeedback(target: ExternalDropTarget?, id: FileDragId, at point: Vec2?, meta: FileDragMeta) -> DropFeedback {
        guard let target else { return .none() }
        if target.inputCaret != nil {
            let operation: DragOperation? = meta.allowed.contains(.copy) ? .copy :
                (meta.allowed.contains(.move) ? .move : nil)
            return DropFeedback(operation: operation)
        }
        if let feedback = target.drop?.dropFeedback {
            let info = DropInfo(
                paths: target.paths,
                point: point.map { fileDropPointerEvent(windowPos: $0, rect: target.rect) },
                mods: meta.mods,
                allowed: meta.allowed,
                dragId: id
            )
            return withTurnRead { feedback($0, info) }.constrained(to: meta.allowed)
        }
        let rejectsTaken = (!target.rejected.isEmpty || !target.rejectedPaths.isEmpty)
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
    private func updateDropHoverWithin(at point: Vec2?, context: DragContext?, at now: Double) -> Bool {
        let next = handleHoverWithinChain(at: point)
        let previous = sync2921.activeDropHoverWithinPaths
        sync2921.activeDropHoverWithinPaths = Set(next)
        var ran = false
        for path in previous.sorted() where !next.contains(path) {
            guard let idx = nodeByPath[path], let onWithin = flatNodes[idx].el.handlers.drop?.onDropHoverWithin else { continue }
            var tx = makeTx(at: now, source: idx)
            tx.clearFileDragContext()
            invokeInputHandler(&tx) { state, tx in onWithin(&state, false, &tx) }
            applyTx(tx, at: now)
            if !tx.liveOnlyRequested { dirtyCommit(at: now, why: CommitWhy.input) }
            ran = true
        }
        for path in next where !previous.contains(path) {
            guard let idx = nodeByPath[path], let onWithin = flatNodes[idx].el.handlers.drop?.onDropHoverWithin else { continue }
            let rect = presentedRectByPath[path] ?? flatNodes[idx].targetRect
            var tx: Tx
            if let context { tx = dragTx(context, path: path, rect: rect, at: now) } else { tx = makeTx(at: now, source: idx); tx.clearFileDragContext() }
            invokeInputHandler(&tx) { state, tx in onWithin(&state, true, &tx) }
            applyTx(tx, at: now)
            if !tx.liveOnlyRequested { dirtyCommit(at: now, why: CommitWhy.input) }
            ran = true
        }
        return ran
    }

    /// Ends the observers within of an external drag that left or dropped.
    internal func endDropHoverWithin(at now: Double) {
        guard !sync2921.activeDropHoverWithinPaths.isEmpty else { return }
        _ = updateDropHoverWithin(at: nil, context: nil, at: now)
    }

    // MARK: Drag context helpers

    /// `set_tx_drag(tx, Some(id), drop_point, payload.tx_paths(), meta, op)`.
    private func dragTx(_ context: DragContext, path: String, rect: MotionRect, at now: Double) -> Tx {
        var tx = makeTx(at: now, sourcePath: path)
        tx.setFileDragContext(
            id: context.id,
            point: context.point.map { fileDropPoint(windowPos: $0, rect: rect) },
            paths: context.paths,
            mods: context.meta.mods,
            allowed: context.meta.allowed,
            operation: context.operation
        )
        return tx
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
        guard let path = dropHoverPath else { return }
        let endFn = activeDropHoverEnd
        fileDragSession.hoverOperationOverride = nil
        fileDragSession.hoverDescriptionOverride = nil
        fileDragSession.feedback = nil
        fileDragSession.feedbackMeta = nil
        fileDragSession.feedbackPoint = nil
        fileDragSession.feedbackCommit = nil
        sync2921.activeDropOperation = nil
        dropHoverPath = nil
        dropHoverKey = nil
        dropHoverAccepted = false
        activeDropHoverEnd = nil
        pendingDropMovePoint = nil
        lastEmittedDropMovePoint = nil
        guard let endFn else { return }
        var tx = makeTx(at: now, sourcePath: path)
        tx.clearFileDragContext()
        invokeInputHandler(&tx, endFn)
        applyTx(tx, at: now, why: why)
        if !tx.liveOnlyRequested { dirtyCommit(at: now, why: why) }
    }
}
