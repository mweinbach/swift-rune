import Foundation

// MARK: - In-App Payload Drag State Machine (`crates/rune/src/runtime/input/app_drag.rs`, upstream 08fd995bc)
//
// Lifecycle: `idle` -> `pending` (primary press on an app-drag source) -> `dragging` (pointer
// crossed `dragThreshold` and the source yielded a `DragPayload`) -> `idle` (dropped, cancelled,
// escaped, or completed remotely in another window).

/// Explicit lifecycle state machine for an in-app payload drag owned by one window (`AppDragPhase`).
internal enum AppDragPhase {
    /// No in-app drag is armed or active from this window.
    case idle
    /// Primary press landed on an app-drag source; waiting to cross `threshold`.
    case pending(path: String, origin: Vec2, threshold: Float)
    /// Threshold crossed; payload drag session `id` is published in the UI-thread session slot.
    case dragging(id: AppDragId, sourcePath: String, payload: DragPayload, sourceWindow: AppDragWindowId)

    var isIdle: Bool { if case .idle = self { return true } else { return false } }
    var isPending: Bool { if case .pending = self { return true } else { return false } }
}

/// Events driving `stepAppDrag` (`AppDragEvent`).
internal enum AppDragEvent {
    /// Primary press landed on an app-drag source at `origin`.
    case arm(path: String, origin: Vec2, threshold: Float)
    /// Pointer moved while armed.
    case move(at: Vec2)
    /// Source element returned a payload after crossing the threshold.
    case started(id: AppDragId, payload: DragPayload, sourceWindow: AppDragWindowId)
    /// Source element declined (`nil`) or unmounted before starting.
    case declined
    /// Primary button released in this window.
    case release
    /// A system drag has accepted the session.
    case handoff
    /// User pressed Escape.
    case escape
    /// Cancelled externally (new press, focus/modal cancel, `cancelPointer`, stage clear).
    case cancel
    /// Another window finished session `id` with `outcome`.
    case remoteFinished(id: AppDragId, outcome: PayloadDragOutcome)
}

/// Side effects emitted by `stepAppDrag` (`AppDragEffect`).
internal enum AppDragEffect {
    /// Ask the runtime to evaluate the source element's payload builder at `path`.
    case requestStart(path: String)
    /// Drag session started: notify `onPayloadDragStart`.
    case notifyStart(sourcePath: String, payload: DragPayload)
    /// Release arrived in this window while dragging: resolve the drop locally.
    case resolveLocalDrop(id: AppDragId, sourcePath: String, payload: DragPayload)
    /// Drag ended without a local drop (escaped, cancelled, or finished remotely).
    case finish(id: AppDragId, sourcePath: String, outcome: PayloadDragOutcome)
}

/// Pure transition function for an in-app payload drag owned by one window (`step_app_drag`).
internal func stepAppDrag(_ state: inout AppDragPhase, _ event: AppDragEvent) -> [AppDragEffect] {
    let prev = state
    state = .idle
    switch (prev, event) {
    case (.dragging(let id, let sourcePath, _, _), .arm(let path, let origin, let threshold)):
        state = .pending(path: path, origin: origin, threshold: threshold)
        return [.finish(id: id, sourcePath: sourcePath, outcome: .cancelled)]
    case (_, .arm(let path, let origin, let threshold)):
        state = .pending(path: path, origin: origin, threshold: threshold)
        return []
    case (.pending(let path, let origin, let threshold), .move(let at)):
        state = .pending(path: path, origin: origin, threshold: threshold)
        return DragItem.pastThreshold(from: origin, to: at, threshold: threshold) ? [.requestStart(path: path)] : []
    case (.pending(let path, _, _), .started(let id, let payload, let sourceWindow)):
        state = .dragging(id: id, sourcePath: path, payload: payload, sourceWindow: sourceWindow)
        return [.notifyStart(sourcePath: path, payload: payload)]
    case (.pending, .declined), (.pending, .release), (.pending, .escape), (.pending, .cancel), (.pending, .handoff):
        state = .idle
        return []
    case (.dragging(let id, let sourcePath, let payload, _), .release):
        state = .idle
        return [.resolveLocalDrop(id: id, sourcePath: sourcePath, payload: payload)]
    case (.dragging(let id, let sourcePath, _, _), .handoff):
        return [.finish(id: id, sourcePath: sourcePath, outcome: .handedOff)]
    case (.dragging(let id, let sourcePath, _, _), .escape):
        state = .idle
        return [.finish(id: id, sourcePath: sourcePath, outcome: .escaped)]
    case (.dragging(let id, let sourcePath, _, _), .cancel):
        state = .idle
        return [.finish(id: id, sourcePath: sourcePath, outcome: .cancelled)]
    case (.dragging(let id, let sourcePath, _, _), .remoteFinished(let doneId, let outcome)) where id == doneId:
        state = .idle
        return [.finish(id: id, sourcePath: sourcePath, outcome: outcome)]
    default:
        state = prev
        return []
    }
}

/// Queued in-app drag actions drained on the next frame (`AppDragAction`, `Action::AppDrag`).
internal enum AppDragAction {
    case start(path: String, payload: DragPayload)
    case hoverMove(id: AppDragId, payload: DragPayload, at: Vec2)
    case hoverLeave
    case drop(id: AppDragId, payload: DragPayload, at: Vec2, outside: Bool, screen: (Int32, Int32)?,
              sourceWindow: AppDragWindowId, sourcePath: String)
    case end(path: String, outcome: PayloadDragOutcome)

    var isHoverMove: Bool { if case .hoverMove = self { return true } else { return false } }
    var isHoverLeave: Bool { if case .hoverLeave = self { return true } else { return false } }
}

/// Per-window in-app drag state (`AppDragState`, owned by `capture::PointerState` upstream).
///
/// Releasing it (the `Runtime` deallocating, i.e. its window closing) clears a session this window
/// still owns and its undelivered cross-window outcomes (`impl Drop for AppDragState`).
internal final class AppDragState<State> {
    /// Currently hovered in-app drop target in this window, with a fallback handler so `.leave`
    /// still fires if the target unmounts mid-drag (`HoveredAppDrop`).
    struct Hovered {
        var path: String
        var id: AppDragId
        var payload: DragPayload
        var onHover: ((inout State, PayloadHover, inout Tx) -> Void)?
    }

    let windowId: AppDragWindowId
    /// The UI-thread session slot this window shares with the app's other windows.
    let store: AppDragSessionStore
    var phase: AppDragPhase = .idle
    var preview = DragPreviewState<State>()
    var handoff: AppDragHandoff<State>?
    var previewOccluders: [Occluder] = []
    var endHandler: ((inout State, PayloadDragOutcome, inout Tx) -> Void)?
    var hovered: Hovered?
    /// Actions queued for the next frame (this window's share of the frame queue).
    var queue: [AppDragAction] = []
    /// The modal this window last saw open; a newly opened one cancels a drag owned here.
    var observedModalPath: String?

    init(store: AppDragSessionStore = .current) {
        self.store = store
        self.windowId = AppDragSessionStore.allocWindowId()
    }

    private var observing = false

    func observe(_ waker: Waker) {
        if observing { return }
        observing = true
        store.observe(window: windowId, waker: waker)
    }

    deinit {
        if observing { store.close(window: windowId) }
        if let ids = phase.draggingIds {
            store.clear(ifOwner: ids.sourceWindow, id: ids.id)
        }
    }

    var isIdle: Bool { phase.isIdle }
    var isPending: Bool { phase.isPending }
    var hasHover: Bool { hovered != nil }

    /// `AppDragState::rebind_path`: the held press moved to `next`.
    func rebindPath(_ old: String, _ next: String) {
        if case .pending(let path, let origin, let threshold) = phase, path == old {
            phase = .pending(path: next, origin: origin, threshold: threshold)
        }
    }

    /// `AppDragState::clear_for_stage`.
    func clearForStage() {
        if let ids = phase.draggingIds {
            store.clear(ifOwner: ids.sourceWindow, id: ids.id)
        }
        store.clearPendingEnds(for: windowId)
        phase = .idle
        preview = DragPreviewState()
        handoff = nil
        previewOccluders.removeAll()
        endHandler = nil
        hovered = nil
        queue.removeAll()
    }
}

extension AppDragPhase {
    /// Session id and source window while `dragging`.
    var draggingIds: (id: AppDragId, sourceWindow: AppDragWindowId)? {
        if case .dragging(let id, _, _, let window) = self { return (id, window) }
        return nil
    }
}
