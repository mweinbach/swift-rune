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
// Swift delivers host steps immediately unless the window is covered or the live tree
// needs rebuilding. All payloads share one queue, one identifier and one hover session,
// preserving order across changes in data format and window visibility.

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
    var selected: DragOperation?

    func reportedOperation(_ feedback: DropFeedback) -> DragOperation? {
        let accepted = feedback.acceptedOperations
        guard !accepted.isEmpty else { return nil }
        if let selected, accepted.contains(selected) { return selected }
        return feedback.resolvedOperation(mods)
    }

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
    /// A plain text drag. Its contents arrive at drop time only.
    case text
    /// Prefer the file representation whenever the hit chain has a matching file target.
    case pathsAndText([URL])

    var isEmpty: Bool {
        if case .paths(let paths) = self { return paths.isEmpty }
        return false
    }

    var isFileDrag: Bool { self == .opaqueHandles || !txPaths.isEmpty }

    var txPaths: [URL] {
        switch self {
        case .paths(let paths), .pathsAndText(let paths): return paths
        case .opaqueHandles, .text: return []
        }
    }

    var isOpaque: Bool { self == .opaqueHandles || self == .text }
}

/// The contents of an external drop. Keeping separate hover and drop payloads ensures
/// that neither filenames nor text need to be read before the user confirms the drop.
internal enum ExternalDropContent {
    case paths([URL])
    case handles([RuneFileHandle])
    case text(String)
    case pathsAndText([URL], String)

    var payload: FileDragPayload {
        switch self {
        case .paths(let paths): return .paths(paths)
        case .handles: return .opaqueHandles
        case .text: return .text
        case .pathsAndText(let paths, _): return .pathsAndText(paths)
        }
    }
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
    /// Drag id for which `onFileDrag(true)` ran and `false` has not yet run (`notified_id`).
    var notifiedId: FileDragId? = nil
    /// What the drag over the window carries (`Over::payload`), for handle drags.
    var payload: FileDragPayload? = nil
    /// Modifier keys and source-allowed operations of the drag (`Over::meta`).
    var meta: FileDragMeta = .copyDefault
    /// Whether the most recent file drop was claimed by a Rune drop target (`last_drop_claimed`).
    var lastDropClaimed: Bool = false
    /// Feedback and overrides belong to the current target and are cleared on retarget.
    var feedback: DropFeedback?
    var feedbackPoint: Vec2?
    var feedbackMeta: FileDragMeta?
    var feedbackCommit: UInt64?
    var hoverOperationOverride: DragOperation??
    var hoverDescriptionOverride: DropDescription??
    var pendingAskId: FileDragId?
    var pendingDropFinishes: [(FileDragId, DragOperation?)] = []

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

    /// The destination's feedback for an active drag. Nil means no drag is active.
    public var dropFeedback: DropFeedback? { fileDragSession.feedback }

    /// A text-only drag has no path or handle representation.
    public var draggingText: Bool { fileDragSession.payload == .text }

    /// An Ask drop stays pending until the application resolves that drag or a new drop
    /// supersedes it. Hosts drain completed actions after applying the frame's transactions.
    internal func hasPendingDropFinish() -> Bool {
        fileDragSession.pendingAskId != nil || !fileDragSession.pendingDropFinishes.isEmpty
    }

    internal func takeDropFinishes() -> [(FileDragId, DragOperation?)] {
        defer { fileDragSession.pendingDropFinishes.removeAll() }
        return fileDragSession.pendingDropFinishes
    }

    internal func cancelPendingAsk() {
        if let id = fileDragSession.pendingAskId {
            fileDragSession.pendingAskId = nil
            fileDragSession.pendingDropFinishes.append((id, nil))
        }
    }

    internal func latchDropFinishes(_ tx: Tx) {
        for (id, action) in tx.dropFinishes where fileDragSession.pendingAskId == id {
            fileDragSession.pendingAskId = nil
            fileDragSession.pendingDropFinishes.append((id, action))
        }
    }

    /// Whether any element or the window hook takes file drags (`RuntimeCore::has_drop_targets`):
    /// the window's `onFileDrag`, or a live element with `El.onDropFiles` /
    /// `El.onDropFileHandles`, one that claims rejects, or one that observes drags within it.
    internal func hasDropTargets() -> Bool {
        if fileDragSession.onFileDrag != nil { return true }
        for i in flatNodes.indices {
            let node = flatNodes[i]
            guard hoverAllowed(node), !subtreeExiting(i) else { continue }
            let handles = node.el.handlers.dropFileHandles
            if handles?.takesHandleDrop == true || handles?.onDropRejectedFileHandles != nil { return true }
            if node.el.hasEditLens && canDropTextIntoInput(i) { return true }
            guard let drop = node.el.handlers.drop else { continue }
            if drop.onDropFiles != nil || drop.onDropText != nil || drop.claimsRejects || drop.onDropHoverWithin != nil || drop.onDropMoveWithin != nil {
                return true
            }
        }
        return false
    }

    /// A source-only window also needs a Wayland data device. Ignore
    /// handlers that cannot currently be reached because of a modal or exit.
    internal func hasDragOut() -> Bool {
        guard osDragSupported else { return false }
        for i in flatNodes.indices {
            let node = flatNodes[i]
            let editableSource = node.el.hasEditLens && node.el._cold?.dragSelectionEnabled != false
                && !node.el.isSecure && !node.el.inheritsSecureText && !isNodeDisabled(i)
                && node.el.handlers.activeEditLens(in: state)?.get(state).isSecure == false
            guard editableSource || node.el.handlers.dragOut != nil || node.el.attachedDragOutItem != nil else { continue }
            if hoverAllowed(node), !subtreeExiting(i) { return true }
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

    public func dragFiles(_ urls: [URL], at point: Vec2?, mods: Mods, allowed: DragOperations, at now: Double = 0.0) {
        dragPayload(.paths(urls), at: point, meta: FileDragMeta(mods: mods, allowed: allowed), at: now)
    }

    @discardableResult
    public func dragFilesTo(_ point: Vec2, mods: Mods, allowed: DragOperations, at now: Double = 0.0) -> Bool {
        dragFilesTo(Optional(point), mods: mods, allowed: allowed, at: now)
    }

    /// Update the location and available operations while retaining the
    /// source's selected operation. A missing point pauses target feedback.
    @discardableResult
    public func dragFilesTo(_ point: Vec2?, mods: Mods, allowed: DragOperations, at now: Double = 0.0) -> Bool {
        let meta = FileDragMeta(mods: mods, allowed: allowed, selected: pendingOrActiveDragMeta?.selected)
        return dragPayloadTo(point, meta: meta, at: now)
    }

    /// An enter deferred until the next layout has priority over the previous
    /// session. A plain position update inherits its preceding metadata.
    internal var pendingOrActiveDragMeta: FileDragMeta? {
        for (step, _) in pendingHiddenDrops.reversed() {
            switch step {
            case .hover(_, _, let meta, _): return meta
            case .dragTo(_, let meta, _):
                if let meta { return meta }
            case .leave, .drop: return nil
            }
        }
        return fileDragSession.payload == nil ? nil : fileDragSession.meta
    }

    @discardableResult
    public func dropFiles(
        _ urls: [URL],
        at point: Vec2?,
        mods: Mods,
        allowed: DragOperations,
        operation: DragOperation?,
        at now: Double = 0.0
    ) -> Bool {
        dropPayload(.paths(urls), at: point, meta: FileDragMeta(mods: mods, allowed: allowed, selected: operation), at: now)
    }

    /// Update only modifiers, preserving the host's selected operation, position and payload.
    @discardableResult
    internal func updateDragMods(_ mods: Mods, at now: Double) -> Bool {
        var meta = fileDragSession.meta
        guard let payload = fileDragSession.payload, meta.mods != mods else { return false }
        meta.mods = mods
        return dragPayload(payload, at: draggedFilesPoint, meta: meta, at: now)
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

    internal func endFileDragSession() {
        setExternalTextCaret(nil)
        fileDragSession.overId = nil
        fileDragSession.payload = nil
        fileDragSession.feedback = nil
        fileDragSession.hoverOperationOverride = nil
        fileDragSession.hoverDescriptionOverride = nil
        draggedFilesPoint = nil
        pendingDropHoverChanged = false
        sync2921.activeDropOperation = nil
        resetFileDragMeta()
    }

    /// `notify_file_drag_enter`.
    @discardableResult
    internal func notifyFileDragEnter(id: FileDragId, payload: FileDragPayload, meta: FileDragMeta, at now: Double) -> Bool {
        guard payload.isFileDrag else { return notifyFileDragLeave(at: now) }
        if fileDragSession.notifiedId == id { return false }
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
        invokeInputHandler(&tx) { state, tx in hook(&state, active, &tx) }
        applyTx(tx, at: now)
        if !tx.liveOnlyRequested { dirtyCommit(at: now, why: CommitWhy.input) }
    }

    private func traceFileDragEvent(_ event: String) {
        guard traceChannels != nil || isTracing else { return }
        flightRecorder.record(kind: event, at: currentTime)
    }

}
