import Foundation
import RuneMotion

// MARK: - Runtime + Platform Input State Machines
// Implements per-element file drops (`runtime/input/drop.rs`), popup menu queueing
// (`runtime/input/popup.rs`), async file dialogs (`runtime/input/file_dialog.rs`),
// and outbound drag-out arming (`runtime/input/pointer.rs`).

/// A host can report the outcome of an older drag after the next one has started,
/// even when both use the same source path. Keep a distinct owner per request.
final class DragOutSession<State> {
    let path: String
    let key: String?
    let activation: PressActivation?
    var onStart: ((inout State, inout Tx) -> Void)?
    let onEnd: ((inout State, DragOutcome, inout Tx) -> Void)?
    var request: DragOutStart?
    var pendingTextMove: TransferredTextMove?
    var startPending = true
    var cancelled = false
    var allowNextFrame: Bool

    init(_ request: DragOutStart, activation: PressActivation?, allowNextFrame: Bool,
         onStart: ((inout State, inout Tx) -> Void)?,
         onEnd: ((inout State, DragOutcome, inout Tx) -> Void)?) {
        self.path = request.path
        self.key = request.key
        self.request = request
        self.activation = activation
        self.allowNextFrame = allowNextFrame
        self.onStart = onStart
        self.onEnd = onEnd
    }
}

extension Runtime {

    // MARK: - State Mutation Bridge

    /// Runs `body` on the state as a handler would, for the platform answers that reach it
    /// (file dialog answers, popup picks, drag-out ends). Upstream queues each as an action whose
    /// `Queued::input` is true (`ActionQueue::push`, action.rs:87-90), so its change commits for
    /// `INPUT` (frame.rs: `why |= if input { INPUT } else { DIRTY }`).
    internal func withErasedState(_ body: (inout Any, inout Tx) -> Void, at now: Double, why: UInt16 = CommitWhy.input) {
        enterWindowTurn()
        defer { leaveWindowTurn() }
        if playgroundWithErasedState(body, at: now, why: why) {
            return
        }
        var tx = makeTx(at: now)
        var boxed: Any = state
        withPanicScope { body(&boxed, &tx) }
        if absorbPanic(&tx, phase: .handler, at: now) { return }
        if let updated = boxed as? State {
            state = updated
        }
        applyTx(tx, at: now, why: why)
        if !tx.liveOnlyRequested {
            dirtyCommit(at: now, why: why)
        }
    }

    // MARK: - Per-Frame Flush & Reconciliation

    internal func flushPlatformFrameWork(at now: Double) {
        pendingDropHoverChanged = false

        // 0. If no commit is pending, replay any hidden drop steps on the current tree
        if !needsCommit {
            flushPendingKitWindowFocus(at: now)
            flushHiddenDropSteps(at: now)
        }
        flushDragOuts(at: now)
        flushUserPresenceAnswers(at: now)
        flushShareAnswers(at: now)

        // 1. Deliver queued file dialog results on frame (`file_dialog.rs`)
        if !pendingFileDialogAnswers.isEmpty {
            let answers = pendingFileDialogAnswers
            pendingFileDialogAnswers.removeAll()
            for (onAnswer, result) in answers {
                withErasedState({ anyState, tx in
                    onAnswer(&anyState, result, &tx)
                }, at: now)
            }
        }

        // 2. Coalesce `onDropMove` to at most once per frame (`drop.rs` / `drop_tests.rs`)
        flushDropMove(at: now)
    }

    internal func reconcileDropHoverAfterCommit(at now: Double) {
        guard let path = dropHoverPath else { return }
        if !dropTargetStillActive(path: path) {
            endFileDropHover(at: now, why: CommitWhy.dirty)
        }
    }

    // MARK: - Per-Element OS File Drop (`runtime/input/drop.rs`)

    public var isDraggingFiles: Bool {
        draggedFiles != nil
    }

    public var dropHovered: String? {
        dropHoverKey ?? dropHoverPath
    }

    public var dropHoveredAccepted: Bool {
        dropHoverPath != nil && dropHoverAccepted
    }

    public var dropRejectedHovered: Bool {
        dropHoverPath != nil && !dropHoverAccepted
    }

    /// Coalesce duplicate destination moves. A synchronous drop flushes the outstanding move
    /// before ending hover, so handlers always see the final position ahead of the payload.
    internal func flushDropMove(at now: Double) {
        guard let point = pendingDropMovePoint else { return }
        pendingDropMovePoint = nil
        guard let path = dropHoverPath, dropHoverAccepted, !filesHeld,
              let id = fileDragId, let payload = fileDragSession.payload,
              let hit = dropTarget(byPath: path), let onMove = hit.spec.onDropMove else { return }
        lastEmittedDropMovePoint = point
        let meta = fileDragSession.meta
        let paths = payload.txPaths
        var tx = makeTx(at: now, sourcePath: path)
        tx.setFileDragContext(
            id: id, point: fileDropPoint(windowPos: point, rect: hit.rect), paths: paths,
            mods: meta.mods, allowed: meta.allowed, operation: sync2921.activeDropOperation
        )
        invokeInputHandler(&tx) { state, tx in onMove(&state, paths, &tx) }
        recordDropOverrides(tx, meta: meta)
        applyTx(tx, at: now)
        if !tx.liveOnlyRequested { dirtyCommit(at: now, why: CommitWhy.input) }
    }

    internal func flushHiddenDropSteps(at now: Double) {
        guard !pendingHiddenDrops.isEmpty else { return }
        let frameTime = currentTime
        defer { currentTime = frameTime }
        let steps = pendingHiddenDrops
        pendingHiddenDrops.removeAll()
        for (step, modifiers) in steps {
            let live = inputMachines.queuedModifiers
            inputMachines.queuedModifiers = modifiers
            defer { inputMachines.queuedModifiers = live }
            switch step {
            case .hover(let payload, let point, let meta, let t):
                performDragPayload(payload, at: point, meta: meta, at: t)
            case .dragTo(let point, let meta, let t):
                if let payload = fileDragSession.payload {
                    performDragPayload(payload, at: point, meta: meta ?? fileDragSession.meta, at: t)
                }
            case .leave(let t):
                performDragFilesLeave(at: t)
            case .drop(let content, let point, let meta, let t):
                performDropPayload(content, at: point, meta: meta, at: t)
            }
        }
    }

    /// Updates active drop hover/move state for `urls` dragged at `point` in window coordinates.
    public func dragFiles(_ urls: [URL], at point: Vec2?, at now: Double = 0.0) {
        dragPayload(.paths(urls), at: point, meta: .copyDefault, at: now)
    }

    @discardableResult
    internal func dragPayload(_ payload: FileDragPayload, at point: Vec2?, meta: FileDragMeta, at now: Double) -> Bool {
        if payload.isEmpty {
            let wasActive = fileDragId != nil || fileStepsHeld
            dragFilesLeave(at: now)
            return wasActive
        }
        if !liveVisible || holdsFileStep(aims: true) {
            pendingHiddenDrops.append((.hover(payload, point: point, meta: meta, at: now), inputMachines.queuedModifiers))
            return true
        }
        noteUnstampedInput()
        return performDragPayload(payload, at: point, meta: meta, at: now)
    }

    /// Move the active drag (file, handle, text, or dual) without changing its representation.
    @discardableResult
    public func dragFilesTo(_ point: Vec2, at now: Double = 0.0) -> Bool {
        dragPayloadTo(point, meta: nil, at: now)
    }

    /// A host can lose the projected location without ending the drag. Passing
    /// nil clears the current hover and preserves the payload and session ID.
    @discardableResult
    public func dragFilesTo(_ point: Vec2?, at now: Double = 0.0) -> Bool {
        dragPayloadTo(point, meta: nil, at: now)
    }

    internal func dragPayloadTo(_ point: Vec2?, meta: FileDragMeta?, at now: Double) -> Bool {
        if !liveVisible || holdsFileStep(aims: true) {
            // Waiting for a commit does not start a drag. Resolve the metadata
            // here so a second deferred move only consults the last queued step.
            guard let previous = pendingOrActiveDragMeta else { return false }
            pendingHiddenDrops.append((.dragTo(point: point, meta: meta ?? previous, at: now), inputMachines.queuedModifiers))
            return true
        }
        guard let payload = fileDragSession.payload else { return false }
        let queued = performDragPayload(payload, at: point, meta: meta ?? fileDragSession.meta, at: now)
        if queued { noteUnstampedInput() }
        return queued
    }

    /// Clears active drag hover state when a drag exits the window or is cancelled.
    public func dragFilesLeave(at now: Double = 0.0) {
        if !liveVisible || holdsFileStep(aims: false) {
            pendingHiddenDrops.append((.leave(at: now), inputMachines.queuedModifiers))
            return
        }
        if fileDragId != nil { noteUnstampedInput() }
        performDragFilesLeave(at: now)
    }

    private func performDragFilesLeave(at now: Double) {
        currentTime = now
        endFileDragSession()
        endFileDropHover(at: now)
        endDropHoverWithin(at: now)
        notifyFileDragLeave(at: now)
    }

    /// Pauses live drop hover while another window covers this view (`platform/macos/drop.rs`).
    public func holdFiles(at now: Double = 0.0) {
        guard !filesHeld else { return }
        filesHeld = true
        setExternalTextCaret(nil)
        endFileDropHover(at: now)
        endDropHoverWithin(at: now)
    }

    /// Resumes hover if a drag is still over this view.
    public func releaseFiles(at now: Double = 0.0) {
        guard filesHeld else { return }
        filesHeld = false
        if let payload = fileDragSession.payload {
            dragPayload(payload, at: draggedFilesPoint, meta: fileDragSession.meta, at: now)
        }
    }

    /// Routes a path-backed drop to the innermost destination. Unhandled files fall back
    /// to the Swift app's window-wide file handler.
    @discardableResult
    public func dropFiles(_ urls: [URL], at point: Vec2? = nil, at now: Double = 0.0) -> Bool {
        dropPayload(.paths(urls), at: point, meta: .copyDefault, at: now)
    }

    @discardableResult
    internal func dropPayload(_ content: ExternalDropContent, at point: Vec2?, meta: FileDragMeta, at now: Double) -> Bool {
        fileDragSession.lastDropClaimed = false
        if !liveVisible || holdsFileStep(aims: true) {
            pendingHiddenDrops.append((.drop(content, point: point, meta: meta, at: now), inputMachines.queuedModifiers))
            return false
        }
        return performDropPayload(content, at: point, meta: meta, at: now)
    }

    /// Whether the destination accepts any of `urls` (for NSDraggingDestination cursor feedback).
    public func acceptsDrop(_ urls: [URL], at point: Vec2) -> Bool {
        if let hit = dropTargetHitTest(at: point, for: urls) {
            guard !hit.spec.split(urls).accepted.isEmpty else { return false }
            let info = DropInfo(paths: urls, point: fileDropPointerEvent(windowPos: point, rect: hit.rect),
                                mods: fileDragSession.meta.mods, allowed: fileDragSession.meta.allowed, dragId: fileDragId)
            guard let feedback = hit.spec.dropFeedback else { return true }
            return !withTurnRead { feedback($0, info) }.constrained(to: info.allowed).acceptedOperations.isEmpty
        }
        return onAppFileDrop != nil || onFileDrop != nil
    }

    internal func routeFileDropPhase(_ phase: FileDropPhase, meta: FileDragMeta, text: String?, at now: Double) -> Bool {
        switch phase {
        case .entered(let files, let pt):
            let paths = files.map(\.url)
            dragPayload(text == nil ? .paths(paths) : .pathsAndText(paths), at: pt, meta: meta, at: now)
            return !files.isEmpty && (sync2921.activeDropOperation != nil || onAppFileDrop != nil)
        case .hovered(let pt):
            _ = dragPayloadTo(pt, meta: meta, at: now)
            return !(draggedFiles?.isEmpty ?? true) && (sync2921.activeDropOperation != nil || onAppFileDrop != nil)
        case .exited:
            dragFilesLeave(at: now)
            return false
        case .dropped(let files, let pt):
            let paths = files.map(\.url)
            let content: ExternalDropContent
            if let text, !text.isEmpty { content = .pathsAndText(paths, text) }
            else { content = .paths(paths) }
            return dropPayload(content, at: pt, meta: meta, at: now)
        }
    }

    // MARK: - Popup Menu Queue (`runtime/input/popup.rs`)

    public var popupMenu: PopupMenu? {
        popupQueue.front?.menu
    }

    public var popupIsOpen: Bool {
        popupQueue.isShowing
    }

    public var hasPopup: Bool {
        !popupQueue.isEmpty
    }

    public var popupWaitsForLayout: Bool {
        guard !popupQueue.isShowing, let request = popupQueue.front else { return false }
        switch request.anchor {
        case .point:
            // A local point can be used immediately. In-canvas child
            // windows first need the parent's committed translation.
            return canvasParentOwned && popupNeedsLayout
        case .key:
            return popupNeedsLayout || needsCommit || pendingResizeRelayout
        }
    }

    internal func enqueuePopupRequest(_ req: ErasedPopupRequest, needsLayout: Bool = true) {
        if OffscreenScope.dialogsSuppressed {
            offscreenRequests.popups.append(req)
            return
        }
        if needsLayout { popupNeedsLayout = true }
        switch popupQueue {
        case .closed:
            popupQueue = .queued([req])
        case .queued(var list):
            list.append(req)
            popupQueue = .queued(list)
        case .showing(let head, var rest):
            rest.append(req)
            popupQueue = .showing(head: head, rest: rest)
        }
        waker.wake()
    }

    /// Takes the next queued popup menu for native presentation (`nil` if none or waiting on layout).
    /// Returns `.failure` when the front request failed validation or its anchor key is missing
    /// (after answering its callback with `nil`), mirroring `open_popup_headless` / host loop.
    public func takePopup() -> Result<PopupShow, PopupMenuError>? {
        takePopupForPresentation(fallback: false)
    }

    func takePopupForPresentation(fallback: Bool) -> Result<PopupShow, PopupMenuError>? {
        // Host loops consult popupWaitsForLayout before a pending view
        // change. Direct and headless callers may consume a committed
        // anchor even while hover cleanup has requested another paint.
        guard !OffscreenScope.dialogsSuppressed else { return nil }
        if (popupNeedsLayout || pendingResizeRelayout) && popupWaitsForLayout { return nil }
        guard case .queued(var list) = popupQueue, !list.isEmpty else {
            return nil
        }

        let head = list[0]
        do {
            try head.menu.validate()
        } catch let err as PopupMenuError {
            _ = popFrontAndAnswerNil(from: &list)
            return .failure(err)
        } catch {
            _ = popFrontAndAnswerNil(from: &list)
            return .failure(.unsupported)
        }

        let showAnchor: PopupShowAnchor
        switch head.anchor {
        case .point(let x, let y):
            showAnchor = .point(x, y)
        case .key(let key):
            guard let rect = anchorRect(forKey: key) else {
                _ = popFrontAndAnswerNil(from: &list)
                return .failure(.unsupported)
            }
            showAnchor = .rect(rect)
        }

        let rest = Array(list.dropFirst())
        popupQueue = .showing(head: head, rest: rest)
        if !fallback { releasePointerForPopup(at: currentTime) }
        return .success(PopupShow(menu: head.menu, anchor: showAnchor.scaled(by: zoom())))
    }

    /// Headless stand-in for host opening: opens next valid popup menu while automatically
    /// dismissing any invalid or missing-anchor head requests with `nil`.
    @discardableResult
    public func openPopupHeadless() -> PopupShow? {
        while let res = takePopup() {
            switch res {
            case .success(let show):
                return show
            case .failure:
                continue
            }
        }
        return nil
    }

    /// Answers the front popup menu (showing or queued) with `pickedId` or `nil` (dismissed).
    public func resolvePopup(_ pickedId: String?) throws {
        guard let front = popupQueue.front else {
            throw PopupMenuError.notOpen
        }
        if let id = pickedId {
            try front.menu.checkSelectable(id: id)
        }
        let popped: ErasedPopupRequest
        switch popupQueue {
        case .closed:
            throw PopupMenuError.notOpen
        case .queued(var list):
            popped = list.removeFirst()
            popupQueue = list.isEmpty ? .closed : .queued(list)
        case .showing(let head, let rest):
            popped = head
            popupQueue = rest.isEmpty ? .closed : .queued(rest)
        }

        clearPopupFallback()
        if popped.isFieldMenu {
            if let pickedId {
                // Field handlers edit the current lens directly. Reapplying a
                // stale erased copy here would undo a cut, paste or callback.
                enterWindowTurn()
                defer { leaveWindowTurn() }
                var tx = makeTx(at: currentTime, sourcePath: popped.fieldPath)
                var value: Any = state
                popped.onPick(&value, pickedId, &tx)
                applyTx(tx, at: currentTime, why: CommitWhy.input)
            }
            return
        }

        withErasedState({ anyState, tx in
            popped.onPick(&anyState, pickedId, &tx)
        }, at: currentTime)
    }

    /// Dismisses open & queued popup menus with `nil` up to 64 iterations when a window goes away.
    public func cancelPopups() {
        clearPopupFallback()
        if !offscreenRequests.popups.isEmpty {
            refuseOffscreenRequests(includeWaitingFileDialog: false)
        }
        for _ in 0..<64 {
            if (try? resolvePopup(nil)) == nil {
                return
            }
        }
        popupQueue = .closed
    }

    internal func popupJSONObject() -> [String: Any]? {
        guard let req = popupQueue.front else { return nil }
        var obj = req.menu.toJSONObject()
        obj["open"] = popupQueue.isShowing
        switch req.anchor {
        case .key(let k):
            obj["anchor"] = ["key": k]
        case .point(let x, let y):
            obj["anchor"] = ["x": x, "y": y]
        }
        obj["queued"] = max(0, popupQueue.count - 1)
        return obj
    }

    // MARK: - Async File Dialog State Machine (`runtime/input/file_dialog.rs`)

    public var fileDialog: FileDialogPending? {
        runtimeFileDialogState.entry?.pending
    }

    public var fileDialogIsShowing: Bool {
        runtimeFileDialogState.isShowing
    }

    internal func requestFileDialog(_ req: ErasedFileDialogRequest, at now: Double) {
        if OffscreenScope.dialogsSuppressed {
            offscreenRequests.files.append(req.onAnswer)
            return
        }
        if runtimeFileDialogState.isOpen {
            pendingFileDialogAnswers.append((req.onAnswer, .failure(FileDialogError("a file dialog is already open"))))
            waker.wake()
            return
        }
        let id = nextFileDialogId
        nextFileDialogId += 1
        let pending = FileDialogPending(
            id: id, kind: req.kind, options: req.options, handles: req.handles, photos: req.photos
        )
        runtimeFileDialogState = .requested(ErasedFileDialogPendingEntry(pending: pending, onAnswer: req.onAnswer))
        waker.wake()
        _ = now
    }

    /// Takes a newly requested file dialog for the native host to present (transitions `.requested` -> `.showing`).
    public func takeFileDialog() -> FileDialogPending? {
        guard !OffscreenScope.dialogsSuppressed,
              case .requested(let entry) = runtimeFileDialogState, entry.pending.photos == nil else {
            return nil
        }
        runtimeFileDialogState = .showing(entry)
        return entry.pending
    }

    /// Answers a taken (or requested) file dialog by ID; stale IDs are ignored.
    public func answerFileDialog(_ id: UInt64, _ result: FileDialogResult) {
        finishFileDialog(id, result.map { .urls($0.map { [$0] }) })
    }

    internal func finishFileDialog(_ id: UInt64, _ result: RuntimeFileDialogResult) {
        guard let entry = runtimeFileDialogState.entry, entry.pending.id == id else {
            return
        }
        runtimeFileDialogState = .closed
        pendingFileDialogAnswers.append((entry.onAnswer, result))
        waker.wake()
    }

    /// Headless convenience resolving whichever dialog is currently requested or showing.
    public func resolveFileDialog(_ url: URL?) throws {
        guard let entry = runtimeFileDialogState.entry else {
            throw FileDialogError("no file dialog is open")
        }
        answerFileDialog(entry.pending.id, .success(url))
    }

    /// Cancels any open file dialog on window hide/close, bounded to 64 chained re-requests.
    public func cancelFileDialogs(at now: Double = 0.0) {
        endFileDialogs(error: nil, at: now)
    }

    /// Distinguish host refusal from a user cancelling a working picker.
    internal func refuseFileDialog(_ reason: String, at now: Double) {
        endFileDialogs(error: FileDialogError(reason), at: now)
    }

    private func endFileDialogs(error: FileDialogError?, at now: Double) {
        let single: FileDialogResult = error.map { .failure($0) } ?? .success(nil)
        let multiple: FileDialogFilesResult = error.map { .failure($0) } ?? .success(nil)
        for _ in 0..<64 {
            if let entry = runtimeFileDialogState.entry {
                if error != nil && entry.pending.photos != nil {
                    finishFileDialog(entry.pending.id, .success(.unsupported))
                } else {
                    answerFileDialog(entry.pending.id, single)
                }
            }
            let openFiles = sync2921.inFlightOpenFiles.keys.sorted()
            guard !pendingFileDialogAnswers.isEmpty || !openFiles.isEmpty else { return }
            let batch = pendingFileDialogAnswers
            pendingFileDialogAnswers.removeAll()
            for id in openFiles { resolveOpenFiles(id, result: multiple, at: now) }
            for (onAnswer, res) in batch {
                withErasedState({ anyState, tx in
                    onAnswer(&anyState, res, &tx)
                }, at: now)
            }
        }
        runtimeFileDialogState = .closed
        pendingFileDialogAnswers.removeAll()
        sync2921.queuedOpenFiles.removeAll()
        sync2921.inFlightOpenFiles.removeAll()
    }

    internal func fileDialogJSONObject() -> [String: Any]? {
        if let pending = runtimeFileDialogState.entry?.pending { return pending.toJSONObject() }
        // Taking a legacy multi-file request drains the queue, but the
        // chooser remains inspectable until the host delivers its answer.
        guard let id = sync2921.queuedOpenFiles.first?.id ?? sync2921.inFlightOpenFiles.keys.min(),
              var options = sync2921.inFlightOpenFiles[id]?.options else { return nil }
        options.allowsMultipleSelection = true
        return FileDialogPending(id: id, kind: .open, options: options).toJSONObject()
    }

    // MARK: - Outbound Drag-Out (`runtime/input/pointer.rs`)

    public var isDraggingOut: Bool { activeDragOut != nil }

    /// Take the request during the move that produced it. The host can capture the
    /// picture in window points before `onDragStart` changes the view on the next
    /// frame. Report the result through `dragEndSink()` or `queueDragEnd(path:_:)`.
    public func takeDragOut() -> DragOutStart? {
        takeDragOut(synchronous: false)
    }

    /// Swift hosts that expect to observe `onDragStart` immediately can still take
    /// and start the session in one call.
    public func takeDragOutStart() -> DragOutStart? {
        takeDragOut(synchronous: true)
    }

    private func takeDragOut(synchronous: Bool) -> DragOutStart? {
        guard let session = dragOutSessions.first(where: { $0.request != nil && !$0.cancelled }) else {
            // A bare Tx.dragOut has no element callbacks.
            defer { pendingDragOutStart = nil }
            return pendingDragOutStart?.zoomed(zoom())
        }
        let request = session.request?.zoomed(zoom())
        session.request = nil
        if synchronous {
            flushQueuedDragEnds(at: currentTime)
            startDragOuts(through: session, at: currentTime)
        } else if session.startPending {
            waker.wake()
        }
        return request
    }

    internal func checkArmedDragOutMove(to pos: Vec2, at now: Double) -> Bool {
        guard let armed = armedDragOut else { return false }
        guard DragItem.pastThreshold(from: armed.startWindow, to: pos, threshold: armed.threshold) else {
            return false
        }
        armedDragOut = nil
        return startDragOut(path: armed.path, at: armed.startWindow, fallbackBounds: armed.bounds, fallbackKey: armed.key, now: now, deferred: true)
    }

    /// Starts a drag-out from the element at `path`; `pos` is where the pointer went down
    /// (`start_drag_out`'s `press`, `held.at`), in view points.
    @discardableResult
    internal func startDragOut(
        path: String,
        at pos: Vec2,
        fallbackBounds: MotionRect? = nil,
        fallbackKey: String? = nil,
        now: Double,
        deferred: Bool = false
    ) -> Bool {
        guard let nodeInfo = dragSourceNode(byPath: path) else { return false }
        let item = withTurnRead { nodeInfo.dragOut?($0) } ?? nodeInfo.attachedItem
        guard let item, !item.isEmpty else { return false }

        let bounds = nodeInfo.rect ?? fallbackBounds ?? .zero
        let key = nodeInfo.key ?? fallbackKey
        let rect = Self.dragOutVisibleRect(bounds: bounds, clip: dragOutParentClip(path: path))
        let start = DragOutStart(item: item, rect: rect, bounds: bounds, press: pos, key: key)
        return beginDragOut(start, path: path, now: now, onStart: nodeInfo.onStart, onEnd: nodeInfo.onEnd, deferred: deferred)
    }

    /// Shared host request queue for ordinary drag-outs and typed payload handoffs.
    @discardableResult
    internal func beginDragOut(
        _ start: DragOutStart, path: String, now: Double,
        onStart: ((inout State, inout Tx) -> Void)?,
        onEnd: ((inout State, DragOutcome, inout Tx) -> Void)?,
        deferred: Bool = false
    ) -> Bool {
        if deferred {
            // A second pointer handoff supersedes any request no host claimed.
            // Its cancellation must remain between the two start callbacks.
            cancelUntakenDragOuts()
        } else {
            // Explicit Swift and in-app handoffs can start outside the move event.
            flushQueuedDragEnds(at: now)
        }
        var request = start
        request.path = path
        let session = DragOutSession(
            request, activation: pressActivations.held(.primary), allowNextFrame: !deferred || takesDragOutAfterFrame,
            onStart: onStart, onEnd: onEnd
        )
        inputMachines.nextDragOutId &+= 1
        dragOutSessions.append(session)
        activeDragOut = (path: path, key: start.key, onEnd: onEnd)
        fileDropState.recordOutboundDrag(request.item)
        logInputEvent("drag-out \(path)")
        releasePointerForDragOut(at: now)
        if !deferred { startDragOuts(through: session, at: now) }
        return true
    }

    func cancelUntakenDragOuts() {
        for session in dragOutSessions where session.request != nil {
            session.cancelled = true
            session.request = nil
        }
    }

    private func flushDragOuts(at now: Double) {
        // Pair host outcomes with their oldest open sessions. Deliver each end
        // after its own start and before the next queued start (order_drag_ends).
        flushQueuedDragEnds(at: now)
        for session in dragOutSessions {
            if session.request != nil {
                if session.allowNextFrame {
                    session.allowNextFrame = false
                    continue
                }
                session.cancelled = true
            }
            emitDragOutStart(session, at: now)
            if session.cancelled { endDragOut(session, outcome: .cancelled, at: now) }
        }
    }

    private func flushQueuedDragEnds(at now: Double) {
        guard !inputMachines.dragEndSink.isEmpty else { return }
        for item in inputMachines.dragEndSink.drain() {
            consumeDragOutEnd(path: item.path, outcome: item.outcome, at: now)
        }
    }

    /// Complete the oldest open session, including an immediate rejection
    /// by a host before it has taken the request.
    public func finishDragOut(_ outcome: DragOutcome, at now: Double = 0.0) {
        consumeDragOutEnd(path: nil, outcome: outcome, at: now)
    }

    /// A stale named completion must not finish a different active session.
    public func finishDragOut(path: String, outcome: DragOutcome, at now: Double = 0.0) {
        consumeDragOutEnd(path: path, outcome: outcome, at: now)
    }

    private func consumeDragOutEnd(path: String?, outcome: DragOutcome, at now: Double) {
        func matches(_ session: DragOutSession<State>) -> Bool {
            !session.cancelled && (path == nil || session.path == path)
        }
        guard let session = dragOutSessions.first(where: { $0.request == nil && matches($0) })
                ?? dragOutSessions.first(where: matches) else { return }
        currentTime = now
        startDragOuts(through: session, at: now)
        endDragOut(session, outcome: outcome, at: now)
    }

    private func startDragOuts(through target: DragOutSession<State>, at now: Double) {
        for session in dragOutSessions {
            emitDragOutStart(session, at: now)
            if session === target { return }
            if session.cancelled { endDragOut(session, outcome: .cancelled, at: now) }
        }
    }

    private func emitDragOutStart(_ session: DragOutSession<State>, at now: Double) {
        guard session.startPending else { return }
        session.startPending = false
        let handler = dragSourceNode(byPath: session.path)?.onStart ?? session.onStart
        session.onStart = nil
        guard let handler else { return }
        enterWindowTurn()
        defer { leaveWindowTurn() }
        var tx = makeTx(at: now, sourcePath: session.path)
        tx.pressActivationValue = session.activation
        let traceTiming = beginInteraction("on_drag_start", 2, session.path)
        defer { endInteraction(traceTiming) }
        invokeInputHandler(&tx, handler)
        applyTx(tx, at: now, liveOnlyLabel: "onDragStart")
    }

    private func endDragOut(_ session: DragOutSession<State>, outcome: DragOutcome, at now: Double) {
        // Retire before calling out so a callback can start another session.
        guard let index = dragOutSessions.firstIndex(where: { $0 === session }) else { return }
        dragOutSessions.remove(at: index)
        activeDragOut = dragOutSessions.last(where: { !$0.cancelled }).map { ($0.path, $0.key, $0.onEnd) }
        let path = session.path
        let name = String(describing: outcome)
        logInputEvent("drag-end \(name.prefix(1).uppercased())\(name.dropFirst()) \(path)")
        if let pending = session.pendingTextMove, outcome == .moved {
            enterWindowTurn()
            finishTransferredText(pending, path: path, at: now)
            leaveWindowTurn()
        }
        guard let handler = dragOutEndHandler(byPath: path) ?? session.onEnd else { return }
        enterWindowTurn()
        defer { leaveWindowTurn() }
        var tx = makeTx(at: now, sourcePath: path)
        let traceTiming = beginInteraction("on_drag_end", 2, path)
        defer { endInteraction(traceTiming) }
        invokeInputHandler(&tx) { state, tx in handler(&state, outcome, &tx) }
        applyTx(tx, at: now, liveOnlyLabel: "onDragOutEnd")
    }

    // MARK: - Private Helpers

    private func popFrontAndAnswerNil(from list: inout [ErasedPopupRequest]) -> ErasedPopupRequest {
        let head = list.removeFirst()
        let prevCount = list.count
        popupQueue = list.isEmpty ? .closed : .queued(list)
        let prevNeedsLayout = popupNeedsLayout
        withErasedState({ anyState, tx in
            head.onPick(&anyState, nil, &tx)
        }, at: currentTime)
        if popupQueue.count == prevCount {
            popupNeedsLayout = prevNeedsLayout
        }
        return head
    }
}

extension PopupShow {
    /// Window-space origin (`at`) and minimum width computed like `popup_menu/mod.rs`.
    public func placement(isRTL: Bool = false) -> (at: Vec2, positionedId: String?, minWidth: Float) {
        switch anchor {
        case .point(let x, let y):
            return (Vec2(x, y), menu.selectedId, 0)
        case .rect(let r):
            let posId = menu.selectedId
            let x = isRTL ? r.right : r.left
            let y = (posId != nil) ? r.top : r.bottom
            return (Vec2(x, y), posId, r.width)
        }
    }
}

// MARK: - Rich HTML Selection Copy (`runtime/selection/copy_html.rs`, #832)

/// Rich text selection slice passed to `ClipboardHTMLBuilder.render`.
public struct SelectionHTMLSlice: Sendable, Equatable {
    public var role: ElementRole
    public var blockTag: String?
    public var headingLevel: Int?
    public var isHidden: Bool
    public var isOrderedListItem: Bool
    public var groupId: String
    public var rowId: String
    public var isHeaderCell: Bool
    public var isMonospaceBlock: Bool
    public var text: String
    public var baseWeight: Float
    public var baseItalic: Bool
    public var spans: [TextSpan]
    public var links: [(utf8Range: Range<Int>, url: String)]
    public var strikes: [Range<Int>]
    public var utf8Range: Range<Int>
    public var besidePrevious: Bool

    public init(
        role: ElementRole = .text,
        blockTag: String? = nil,
        headingLevel: Int? = nil,
        isHidden: Bool = false,
        isOrderedListItem: Bool = false,
        groupId: String = "",
        rowId: String = "",
        isHeaderCell: Bool = false,
        isMonospaceBlock: Bool = false,
        text: String,
        baseWeight: Float = 400,
        baseItalic: Bool = false,
        spans: [TextSpan] = [],
        links: [(utf8Range: Range<Int>, url: String)] = [],
        strikes: [Range<Int>] = [],
        utf8Range: Range<Int>? = nil,
        besidePrevious: Bool = false
    ) {
        self.role = role
        self.blockTag = blockTag
        self.headingLevel = headingLevel
        self.isHidden = isHidden
        self.isOrderedListItem = isOrderedListItem
        self.groupId = groupId
        self.rowId = rowId
        self.isHeaderCell = isHeaderCell
        self.isMonospaceBlock = isMonospaceBlock
        self.text = text
        self.baseWeight = baseWeight
        self.baseItalic = baseItalic
        self.spans = spans
        self.links = links
        self.strikes = strikes
        self.utf8Range = utf8Range ?? (0..<text.utf8.count)
        self.besidePrevious = besidePrevious
    }

    public static func == (lhs: SelectionHTMLSlice, rhs: SelectionHTMLSlice) -> Bool {
        lhs.role == rhs.role &&
            lhs.blockTag == rhs.blockTag &&
            lhs.headingLevel == rhs.headingLevel &&
            lhs.isHidden == rhs.isHidden &&
            lhs.isOrderedListItem == rhs.isOrderedListItem &&
            lhs.groupId == rhs.groupId &&
            lhs.rowId == rhs.rowId &&
            lhs.isHeaderCell == rhs.isHeaderCell &&
            lhs.isMonospaceBlock == rhs.isMonospaceBlock &&
            lhs.text == rhs.text &&
            lhs.baseWeight == rhs.baseWeight &&
            lhs.baseItalic == rhs.baseItalic &&
            lhs.spans == rhs.spans &&
            lhs.strikes == rhs.strikes &&
            lhs.utf8Range == rhs.utf8Range &&
            lhs.besidePrevious == rhs.besidePrevious &&
            lhs.links.count == rhs.links.count &&
            zip(lhs.links, rhs.links).allSatisfy { $0.utf8Range == $1.utf8Range && $0.url == $1.url }
    }
}

/// Converts selected styled text blocks into HTML (`<h1>..<h6>`, `<ul>`/`<ol>`, `<table>`, `<pre><code>`, `<p>`, inline formatting & links) matching upstream `copy_html.rs` (#832).
public enum ClipboardHTMLBuilder {
    private enum Block: Equatable {
        case heading(id: String, level: Int)
        case item(listId: String, itemId: String, ordered: Bool)
        case cell(tableId: String, rowId: String, cellId: String, head: Bool)
        case code(id: String)
        case paragraph(id: String)
    }

    public static func render(_ slices: [SelectionHTMLSlice]) -> String? {
        guard !slices.isEmpty else { return nil }
        var out = ""
        var prev: Block? = nil
        var openLists: [(listId: String, itemId: String, ordered: Bool)] = []

        func closeLists(keep: Int) {
            while openLists.count > keep {
                let top = openLists.removeLast()
                out += top.ordered ? "</li></ol>" : "</li></ul>"
            }
        }

        for (index, slice) in slices.enumerated() {
            let block = classify(slice, index: index)
            if slice.isHidden, case .item = block {
                continue
            }
            let inline = renderInline(slice)
            if inline.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                continue
            }

            if let prevBlock = prev, prevBlock == block {
                if slice.besidePrevious && !out.hasSuffix(" ") && !inline.hasPrefix(" ") {
                    out += " "
                } else if !slice.besidePrevious {
                    out += "<br>"
                }
            } else {
                if let prevBlock = prev {
                    if case .item = prevBlock {} else {
                        close(prevBlock, next: block, into: &out)
                    }
                }
                switch block {
                case let .item(listId, itemId, ordered):
                    let keep = openLists.lastIndex(where: { $0.listId == listId }).map { $0 + 1 } ?? 0
                    closeLists(keep: keep)
                    if let last = openLists.last, last.listId == listId {
                        out += "</li><li>"
                        openLists[openLists.count - 1].itemId = itemId
                    } else {
                        out += ordered ? "<ol><li>" : "<ul><li>"
                        openLists.append((listId: listId, itemId: itemId, ordered: ordered))
                    }
                default:
                    closeLists(keep: 0)
                    open(block, prev: prev, into: &out)
                }
            }

            out += inline
            prev = block
        }

        guard let finalPrev = prev else { return nil }
        if case .item = finalPrev {} else {
            close(finalPrev, next: nil, into: &out)
        }
        closeLists(keep: 0)
        return out
    }

    private static func classify(_ s: SelectionHTMLSlice, index: Int) -> Block {
        let tag = s.blockTag?.lowercased()
        if s.role == .heading || tag == "heading" || s.headingLevel != nil {
            let level = min(6, max(1, s.headingLevel ?? 2))
            return .heading(id: s.groupId.isEmpty ? "h-\(index)" : s.groupId, level: level)
        }
        if s.role == .listItem || tag == "listitem" {
            let listId = s.groupId.isEmpty ? "list-0" : s.groupId
            let itemId = s.rowId.isEmpty ? "item-\(index)" : s.rowId
            return .item(listId: listId, itemId: itemId, ordered: s.isOrderedListItem)
        }
        if tag == "cell" || tag == "columnheader" || tag == "rowheader" || tag == "td" || tag == "th" || s.isHeaderCell {
            let tableId = s.groupId.isEmpty ? "table-0" : s.groupId
            let rowId = s.rowId.isEmpty ? "row-0" : s.rowId
            return .cell(tableId: tableId, rowId: rowId, cellId: "cell-\(index)", head: s.isHeaderCell || (tag != "cell" && tag != "td"))
        }
        if s.isMonospaceBlock || tag == "code" {
            return .code(id: s.groupId.isEmpty ? "code-0" : s.groupId)
        }
        return .paragraph(id: s.groupId.isEmpty ? "p-\(index)" : s.groupId)
    }

    private static func open(_ block: Block, prev: Block?, into out: inout String) {
        switch block {
        case let .heading(_, level):
            out += "<h\(level)>"
        case .item:
            break
        case let .cell(tableId, rowId, _, head):
            let sameTable: Bool
            let sameRow: Bool
            if case let .cell(pt, pr, _, _) = prev {
                sameTable = (pt == tableId)
                sameRow = (pt == tableId && pr == rowId)
            } else {
                sameTable = false
                sameRow = false
            }
            if !sameTable { out += "<table>" }
            if !sameRow { out += "<tr>" }
            out += head ? "<th>" : "<td>"
        case .code:
            out += "<pre><code>"
        case .paragraph:
            out += "<p>"
        }
    }

    private static func close(_ block: Block, next: Block?, into out: inout String) {
        switch block {
        case let .heading(_, level):
            out += "</h\(level)>"
        case .item:
            break
        case let .cell(tableId, rowId, _, head):
            out += head ? "</th>" : "</td>"
            let sameTable: Bool
            let sameRow: Bool
            if case let .cell(nt, nr, _, _) = next {
                sameTable = (nt == tableId)
                sameRow = (nt == tableId && nr == rowId)
            } else {
                sameTable = false
                sameRow = false
            }
            if !sameRow { out += "</tr>" }
            if !sameTable { out += "</table>" }
        case .code:
            out += "</code></pre>"
        case .paragraph:
            out += "</p>"
        }
    }

    private static func renderInline(_ slice: SelectionHTMLSlice) -> String {
        let utf8 = Array(slice.text.utf8)
        let len = utf8.count
        let start = min(max(0, slice.utf8Range.lowerBound), len)
        let end = min(max(start, slice.utf8Range.upperBound), len)
        guard start < end else { return "" }

        var spanRanges: [(range: Range<Int>, span: TextSpan)] = []
        if !slice.spans.isEmpty {
            var cursor = 0
            for sp in slice.spans {
                let spLen = sp.text.utf8.count
                let spRange = cursor..<(cursor + spLen)
                spanRanges.append((spRange, sp))
                cursor += spLen
            }
        }

        var cuts: Set<Int> = [start, end]
        for (r, _) in spanRanges {
            if r.lowerBound >= start && r.lowerBound <= end { cuts.insert(r.lowerBound) }
            if r.upperBound >= start && r.upperBound <= end { cuts.insert(r.upperBound) }
        }
        for (r, _) in slice.links {
            if r.lowerBound >= start && r.lowerBound <= end { cuts.insert(r.lowerBound) }
            if r.upperBound >= start && r.upperBound <= end { cuts.insert(r.upperBound) }
        }
        for r in slice.strikes {
            if r.lowerBound >= start && r.lowerBound <= end { cuts.insert(r.lowerBound) }
            if r.upperBound >= start && r.upperBound <= end { cuts.insert(r.upperBound) }
        }
        let sortedCuts = cuts.sorted()
        var out = ""
        var activeHref: String? = nil

        for idx in 0..<(sortedCuts.count - 1) {
            let s = sortedCuts[idx]
            let e = sortedCuts[idx + 1]
            guard s < e else { continue }
            guard let textPiece = String(bytes: utf8[s..<e], encoding: .utf8), !textPiece.isEmpty else { continue }

            let spanMatches = spanRanges.filter { $0.range.lowerBound <= s && e <= $0.range.upperBound }.map(\.span)
            let isBold = (spanMatches.contains { ($0.weight ?? 0) >= 600 } || slice.baseWeight >= 600)
            let isItalic = (spanMatches.contains { $0.italic }) && !slice.baseItalic
            let isCode = spanMatches.contains { $0.monospace }
            let isStruck = spanMatches.contains { $0.strikethrough } || slice.strikes.contains { $0.lowerBound <= s && e <= $0.upperBound }
            let href = slice.links.first {
                $0.utf8Range.lowerBound <= s && e <= $0.utf8Range.upperBound &&
                    ($0.url.contains("://") || $0.url.hasPrefix("mailto:"))
            }?.url

            if activeHref != href {
                if activeHref != nil { out += "</a>" }
                if let h = href { out += "<a href=\"\(escapeHTML(h))\">" }
                activeHref = href
            }

            var piece = escapeHTML(textPiece).replacingOccurrences(of: "\n", with: "<br>")
            if isCode { piece = "<code>\(piece)</code>" }
            if isStruck { piece = "<s>\(piece)</s>" }
            if isItalic { piece = "<em>\(piece)</em>" }
            if isBold && slice.baseWeight < 600 { piece = "<strong>\(piece)</strong>" }
            out += piece
        }
        if activeHref != nil { out += "</a>" }
        return out
    }

    public static func escapeHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
