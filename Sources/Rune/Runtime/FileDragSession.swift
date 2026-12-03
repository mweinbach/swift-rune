import Foundation
import RuneMotion

// MARK: - File drag sessions (`el/drop.rs` `FileDragId`, `runtime/input/drop.rs` `FileDrag`)
//
// Upstream 08dee131e allocates a monotonic, non-zero `FileDragId` when a file drag enters a
// window (cleared when it leaves or drops), exposes it through `Tx::drag_id` /
// `DropInfo::drag_id`, and adds the window-level `App::on_file_drag` hook: `true` once when the
// drag enters (before element hover/move callbacks, with `Tx::drag_id`, `drag_paths`,
// `drag_mods` and `drag_operations` populated) and `false` once when it leaves or drops (after
// element hover-end and drop/reject callbacks, with those cleared), never duplicated.
//
// Swift dispatches a host's file step when it arrives rather than queueing it for the frame
// (see `Platform/FileStepHold.swift`). Every path a desktop drag takes — headless
// `dragFiles` / `dropFiles` / `dragFilesLeave`, hosts through `fileDrop(_:at:)`, replays of
// held steps, `releaseFiles` — goes through `draggedFiles`, so the session follows its
// transitions (`fileDragPayloadDidChange`): `nil` → files is the enter, which notifies the hook
// at once, ahead of the hover the same step runs; files → `nil` is the leave or drop, whose
// `false` waits for the end of the step's frame (`flushFileDragSession`), after the hover end
// and drop callbacks it ran, as upstream's `notify_file_drag_leave` runs after them in the same
// queued step. Cross-target handle drags (`El.onDropFileHandles`, bf28c3b5a) take the same
// session through `DropHandles.swift`.

/// Monotonic identifier for a single file-drag session over a window (`rune::FileDragId`).
///
/// Allocated when a file drag enters the window and cleared when it leaves or drops, so handlers
/// can distinguish sequential drags and correlate `App.onFileDrag` (`Runtime.onFileDrag`),
/// `El.dropFeedback`, hover/move observers, and `El.onDropFiles` belonging to the same drag.
/// Read from `Tx.dragId()`.
public struct FileDragId: Sendable, Hashable, Comparable, CustomStringConvertible {
    private let value: UInt64

    /// `FileDragId::from_non_zero`: `nil` for zero, like `NonZeroU64::new`.
    internal init?(nonZero raw: UInt64) {
        guard raw != 0 else { return nil }
        value = raw
    }

    /// Raw monotonic non-zero integer value of this drag identifier (`FileDragId::raw`).
    public func raw() -> UInt64 { value }

    public static func < (lhs: FileDragId, rhs: FileDragId) -> Bool { lhs.value < rhs.value }

    public var description: String { "FileDragId(\(value))" }
}

extension Tx {
    /// In `App.onFileDrag` (`true`), `El.onDropFiles`, `El.onDropFileHandles`, `El.onDropRejected`,
    /// `El.onDropMove`, `El.onDropMoveWithin`, and `true` calls of `El.onDropHover` /
    /// `El.onDropRejectedHover` / `El.onDropHoverWithin`: the monotonic `FileDragId` of the active
    /// file drag. `nil` when a hover or window drag ends (`false`) and in every other handler
    /// (`Tx::drag_id`).
    public func dragId() -> FileDragId? { dragIdValue }

    /// `set_tx_drag`: the drag context a file-drag callback runs under.
    internal mutating func setFileDragContext(
        id: FileDragId?,
        point: PointerPress?,
        paths: [URL],
        mods: Mods,
        allowed: DragOperations,
        operation: DragOperation?
    ) {
        dragIdValue = id
        dropPoint = point
        dragPathsValue = paths
        dragModsValue = mods
        dragOperationsValue = allowed
        dropOperationValue = operation
    }

    /// `clear_tx_drag`.
    internal mutating func clearFileDragContext() {
        setFileDragContext(id: nil, point: nil, paths: [], mods: .none, allowed: [], operation: nil)
    }
}

/// Modifier keys and source-allowed operations accompanying a file drag step (`DragMeta`).
internal struct FileDragMeta: Sendable, Equatable {
    var mods: Mods = .none
    var allowed: DragOperations = .copy

    /// `DragMeta::copy_default`.
    static let copyDefault = FileDragMeta()
}

/// What the active drag carries (`runtime/input/drop/handles.rs` `DragPayload`).
internal enum FileDragPayload: Sendable, Equatable {
    /// Desktop / path-backed drag with known filesystem paths.
    case paths([URL])
    /// Web / handle drag whose file names are hidden by the browser until the drop.
    /// `El.onDropFileHandles` targets optimistically accept during hover and filter on drop.
    case opaqueHandles

    var isEmpty: Bool {
        switch self {
        case .paths(let paths): return paths.isEmpty
        case .opaqueHandles: return false
        }
    }

    var txPaths: [URL] {
        switch self {
        case .paths(let paths): return paths
        case .opaqueHandles: return []
        }
    }

    var isOpaque: Bool { self == .opaqueHandles }
}

/// Per-window file drag session (`runtime/input/drop.rs` `FileDrag`'s `next_id`,
/// `has_window_hook`, `notified_id`, `last_drop_claimed`, and `Over`'s `id` / payload / meta).
internal struct FileDragSessionState<State> {
    /// Monotonic counter for allocating `FileDragId` on window drag enter.
    var nextId: UInt64 = 0
    /// `App.onFileDrag` / `WindowSpec.onFileDrag` (`RuntimeHooks::on_file_drag`).
    var onFileDrag: ((inout State, Bool, inout Tx) -> Void)? = nil
    /// The id of the drag over the window (`Over::id`).
    var overId: FileDragId? = nil
    /// The id of the drag whose leave or drop ran this frame, kept for the callbacks the step
    /// still runs after `draggedFiles` clears (`FileEvent::Drop { id, .. }`).
    var endingId: FileDragId? = nil
    /// Drag id for which `onFileDrag(true)` ran and `false` has not yet run (`notified_id`).
    var notifiedId: FileDragId? = nil
    /// The leave of `notifiedId` waits for the end of the step's frame.
    var leavePending: Bool = false
    /// What the drag over the window carries (`Over::payload`), for handle drags.
    var payload: FileDragPayload? = nil
    /// Modifier keys and source-allowed operations of the drag (`Over::meta`).
    var meta: FileDragMeta = .copyDefault
    /// Whether the most recent file drop was claimed by a Rune drop target (`last_drop_claimed`).
    var lastDropClaimed: Bool = false
    /// Handle steps arriving while file steps wait for a build (`hold.rs`'s `DropHandles`).
    var heldHandleSteps: [HeldHandleStep] = []
    /// `Over::tx_op_override` of an opaque handle hover: the target path and the operation its
    /// hover callback set, for a drop on the same target.
    var hoverOperationOverride: (path: String, operation: DragOperation?)? = nil
    /// An opaque handle drag left through `dragFilesLeave`: its observers within hear `false` at
    /// the end of the frame, after the target's hover end.
    var withinEndPending: Bool = false

    /// `FileDrag::alloc_id`.
    mutating func allocId() -> FileDragId {
        let (next, overflow) = nextId.addingReportingOverflow(1)
        precondition(!overflow, "file drag id exhausted")
        nextId = next
        return FileDragId(nonZero: next)!
    }

    /// The drag over the window, or a fresh id for a step arriving without one.
    mutating func currentOrAllocId() -> FileDragId {
        if let overId { return overId }
        let id = allocId()
        overId = id
        return id
    }
}

/// A handle drag step held for the frame's build.
internal enum HeldHandleStep {
    case drag(point: Vec2?, meta: FileDragMeta, at: Double)
    case drop(handles: [RuneFileHandle], point: Vec2?, meta: FileDragMeta, operation: DragOperation?, at: Double)
}

extension Runtime {
    /// Window-level file drag hook (`App::on_file_drag` / `WindowSpec::on_file_drag`): called once
    /// with `true` when a file drag from another app enters the window and once with `false`
    /// when that drag leaves the window or drops.
    ///
    /// Runs before element hover/move callbacks on enter (with `Tx.dragId()`, `Tx.dragPaths()`,
    /// `Tx.dragMods()`, and `Tx.dragOperations()` populated) and after element hover-end and
    /// drop/reject callbacks on leave or drop (with those drag fields cleared). Never fires
    /// duplicate `true` or `false` notifications for the same drag. A window with this hook
    /// counts as a drop target (`has_drop_targets`).
    public var onFileDrag: ((inout State, Bool, inout Tx) -> Void)? {
        get { fileDragSession.onFileDrag }
        set { fileDragSession.onFileDrag = newValue }
    }

    /// The `FileDragId` of the file drag over the window, if any.
    public var fileDragId: FileDragId? { fileDragSession.overId }

    /// The id a file-drag element callback runs under (`set_tx_drag(tx, Some(id), ..)`): the drag
    /// over the window, or the one whose leave or drop this step runs.
    internal var fileDragTxId: FileDragId? { fileDragSession.overId ?? fileDragSession.endingId }

    /// The id a drop runs under: the drag over the window, the one this step ended, or a fresh
    /// one for a drop that arrives without an enter (`drop_files_with`'s `alloc_id`).
    internal func fileDragIdForDrop() -> FileDragId {
        if let id = fileDragTxId { return id }
        let id = fileDragSession.allocId()
        fileDragSession.endingId = id
        return id
    }

    /// Whether any element or the window hook takes file drags (`RuntimeCore::has_drop_targets`):
    /// the window's `onFileDrag`, or a live element with `El.onDropFiles` /
    /// `El.onDropFileHandles`, one that claims rejects, or one that observes drags within it.
    internal func hasDropTargets() -> Bool {
        if fileDragSession.onFileDrag != nil { return true }
        for i in flatNodes.indices {
            let node = flatNodes[i]
            guard !node.effectiveInert, !subtreeExiting(i) else { continue }
            let handles = node.el.handlers.dropFileHandles
            if handles?.takesHandleDrop == true || handles?.onDropRejectedFileHandles != nil { return true }
            guard let drop = node.el.handlers.drop else { continue }
            if drop.onDropFiles != nil || drop.claimsRejects || drop.onDropHoverWithin != nil || drop.onDropMoveWithin != nil {
                return true
            }
        }
        return false
    }

    /// Whether the most recent file drop was claimed by a Rune drop target, clearing the flag
    /// (`RuntimeCore::take_last_drop_claimed`). The web host falls back to focused text-field
    /// file paste only when no drop target claimed the drop.
    internal func takeLastDropClaimed() -> Bool {
        defer { fileDragSession.lastDropClaimed = false }
        return fileDragSession.lastDropClaimed
    }

    // MARK: Desktop path drags with modifier keys and allowed operations

    /// `drag_files_with`: `urls` dragged at `point`, with the drag's modifier keys and the
    /// operations its source allows.
    public func dragFiles(_ urls: [URL], at point: Vec2?, mods: Mods, allowed: DragOperations, at now: Double = 0.0) {
        setFileDragMeta(FileDragMeta(mods: mods, allowed: allowed), paths: urls)
        dragFiles(urls, at: point, at: now)
    }

    /// `drag_files_to_with`: the drag moved to `point` (or its modifier keys / allowed operations
    /// changed). An opaque handle drag (`dragFileHandles`) hovers again at `point`.
    @discardableResult
    public func dragFilesTo(_ point: Vec2, mods: Mods, allowed: DragOperations, at now: Double = 0.0) -> Bool {
        if fileDragSession.payload == .opaqueHandles {
            return dragHandlePayload(at: point, meta: FileDragMeta(mods: mods, allowed: allowed), at: now)
        }
        guard let urls = draggedFiles else { return false }
        setFileDragMeta(FileDragMeta(mods: mods, allowed: allowed), paths: urls)
        return dragFilesTo(point, at: now)
    }

    /// `drop_files_with`: `urls` dropped at `point`, with modifier keys, source-allowed
    /// operations, and the operation the host committed (when it says).
    @discardableResult
    public func dropFiles(
        _ urls: [URL],
        at point: Vec2?,
        mods: Mods,
        allowed: DragOperations,
        operation: DragOperation?,
        at now: Double = 0.0
    ) -> Bool {
        setFileDragMeta(FileDragMeta(mods: mods, allowed: allowed), paths: urls)
        sync2921.activeDropOperation = operation
        defer {
            sync2921.activeDropOperation = nil
            if draggedFiles == nil { resetFileDragMeta() }
        }
        return dropFiles(urls, at: point, at: now)
    }

    internal func setFileDragMeta(_ meta: FileDragMeta, paths: [URL]) {
        fileDragSession.meta = meta
        sync2921.activeDragPaths = paths
        sync2921.activeDragMods = meta.mods
        sync2921.activeDragOperations = meta.allowed
    }

    internal func resetFileDragMeta() {
        fileDragSession.meta = .copyDefault
        sync2921.activeDragPaths = []
        sync2921.activeDragMods = .none
        sync2921.activeDragOperations = []
    }

    // MARK: Session transitions

    /// `draggedFiles` changed from `old`: a desktop drag entered (`nil` → files), left or dropped
    /// (files → `nil`), or a step cleared it with no desktop drag (`nil` → `nil`), which ends an
    /// opaque handle drag the same way.
    internal func fileDragPayloadDidChange(from old: [URL]?) {
        switch (old, draggedFiles) {
        case (nil, let urls?):
            let id = fileDragSession.currentOrAllocId()
            fileDragSession.payload = .paths(urls)
            fileDragSession.endingId = nil
            notifyFileDragEnter(id: id, payload: .paths(urls), meta: fileDragSession.meta, at: currentTime)
        case (_?, let urls?):
            fileDragSession.payload = .paths(urls)
        case (_?, nil):
            endFileDragSession()
        case (nil, nil):
            // A leave or drop step with no desktop drag over the window: it ends an opaque
            // handle drag, and a drop still starts a fresh claim.
            if fileDragSession.payload == .opaqueHandles {
                fileDragSession.withinEndPending = true
                fileDragSession.hoverOperationOverride = nil
                endFileDragSession()
            } else {
                fileDragSession.lastDropClaimed = false
            }
        }
    }

    /// The drag over the window left or dropped: its id stays readable for the rest of the step,
    /// and `onFileDrag(false)` waits for the end of the frame.
    internal func endFileDragSession() {
        if let id = fileDragSession.overId { fileDragSession.endingId = id }
        fileDragSession.overId = nil
        fileDragSession.payload = nil
        fileDragSession.lastDropClaimed = false
        fileDragSession.leavePending = fileDragSession.notifiedId != nil
    }

    /// `notify_file_drag_enter`.
    @discardableResult
    internal func notifyFileDragEnter(id: FileDragId, payload: FileDragPayload, meta: FileDragMeta, at now: Double) -> Bool {
        if fileDragSession.notifiedId == id { return false }
        fileDragSession.leavePending = false
        var ran = false
        let previous = fileDragSession.notifiedId
        fileDragSession.notifiedId = id
        if previous != nil, let hook = fileDragSession.onFileDrag {
            traceFileDragEvent("file-drag:false")
            runFileDragHook(hook, active: false, context: nil, at: now)
            ran = true
        }
        if let hook = fileDragSession.onFileDrag {
            traceFileDragEvent("file-drag:true")
            runFileDragHook(hook, active: true, context: (id, payload.txPaths, meta), at: now)
            ran = true
        }
        return ran
    }

    /// `notify_file_drag_leave`.
    @discardableResult
    internal func notifyFileDragLeave(at now: Double) -> Bool {
        fileDragSession.leavePending = false
        guard fileDragSession.notifiedId != nil else { return false }
        fileDragSession.notifiedId = nil
        guard let hook = fileDragSession.onFileDrag else { return false }
        traceFileDragEvent("file-drag:false")
        runFileDragHook(hook, active: false, context: nil, at: now)
        return true
    }

    private func runFileDragHook(
        _ hook: (inout State, Bool, inout Tx) -> Void,
        active: Bool,
        context: (FileDragId, [URL], FileDragMeta)?,
        at now: Double
    ) {
        var tx = makeTx(at: now)
        if let (id, paths, meta) = context {
            tx.setFileDragContext(id: id, point: nil, paths: paths, mods: meta.mods, allowed: meta.allowed, operation: nil)
        } else {
            tx.clearFileDragContext()
        }
        hook(&state, active, &tx)
        applyTx(tx, at: now)
        if !tx.liveOnlyRequested { dirtyCommit(at: now, why: CommitWhy.input) }
    }

    private func traceFileDragEvent(_ event: String) {
        guard traceChannels != nil || isTracing else { return }
        flightRecorder.record(kind: event, at: currentTime)
    }

    /// End of a frame's input: replays handle steps that waited for its build, then runs the
    /// `onFileDrag(false)` of a drag whose leave or drop ran (`notify_file_drag_leave` after the
    /// step's hover end and drop callbacks).
    internal func flushFileDragSession(at now: Double) {
        if !fileDragSession.heldHandleSteps.isEmpty, liveVisible, pendingHiddenDrops.isEmpty, !fileStepTreeStale {
            let steps = fileDragSession.heldHandleSteps
            fileDragSession.heldHandleSteps.removeAll()
            for step in steps {
                switch step {
                case .drag(let point, let meta, let t):
                    _ = performDragHandlePayload(at: point, meta: meta, at: t)
                case .drop(let handles, let point, let meta, let operation, let t):
                    performDropFileHandles(handles, at: point, meta: meta, operation: operation, at: t)
                }
            }
        }
        if fileDragSession.withinEndPending {
            fileDragSession.withinEndPending = false
            if fileDragSession.overId == nil { endOpaqueHandleHoverWithin(at: now) }
        }
        if fileDragSession.leavePending, fileDragSession.overId == nil {
            notifyFileDragLeave(at: now)
        }
        if fileDragSession.overId == nil {
            fileDragSession.endingId = nil
            if draggedFiles == nil, fileDragSession.payload == nil { fileDragSession.meta = .copyDefault }
        }
    }
}
