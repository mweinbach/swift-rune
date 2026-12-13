import Foundation

// MARK: - In-App Drag & Drop El Builders (`crates/rune/src/app_drag.rs` `impl El`, upstream 08fd995bc)

extension El {
    /// In-app drag source spec attached by `onDragPayload` & co (`Handlers::app_drag`).
    internal var appDragSource: AppDragSourceSpec<State>? {
        runtimeExtra(AppDragSourceSpec<State>.extraKey) as? AppDragSourceSpec<State>
    }

    /// In-app drop target spec attached by `onPayloadDrop` & co (`Handlers::app_drop`).
    internal var appDropTarget: AppDropSpec<State>? {
        runtimeExtra(AppDropSpec<State>.extraKey) as? AppDropSpec<State>
    }

    private func withAppDragSource(_ edit: (inout AppDragSourceSpec<State>) -> Void) -> Self {
        var copy = self
        var spec = copy.appDragSource ?? AppDragSourceSpec<State>()
        edit(&spec)
        copy.runtimeExtras[AppDragSourceSpec<State>.extraKey] = spec
        return copy
    }

    internal func withAppDropTarget(_ edit: (inout AppDropSpec<State>) -> Void) -> Self {
        var copy = self
        var spec = copy.appDropTarget ?? AppDropSpec<State>()
        edit(&spec)
        copy.runtimeExtras[AppDropSpec<State>.extraKey] = spec
        return copy
    }

    /// Makes this element an in-app drag source carrying a typed `DragPayload`
    /// (`El::on_drag_payload`).
    ///
    /// Once a primary press on this element travels past `dragThreshold` (default
    /// `DragItem.defaultThreshold`), `payload` reads the app state and returns a payload to begin an
    /// in-app drag session (or `nil` to leave the press as an ordinary press). Releasing before the
    /// threshold still fires `onClick`.
    ///
    /// Active sessions are shared across windows of the same Rune process, so dragging into
    /// another window delivers `onPayloadHover` and `onPayloadDrop` to its accepting targets.
    public func onDragPayload(_ payload: @escaping (State) -> DragPayload?) -> Self {
        withAppDragSource { $0.payload = payload }
    }

    /// Alias for `onDragPayload`: marks this element draggable with a state-derived
    /// `DragPayload` (`El::draggable`).
    public func draggable(_ payload: @escaping (State) -> DragPayload?) -> Self {
        onDragPayload(payload)
    }

    /// Marks this element draggable with a fixed typed payload `value` (`El::drag_payload`).
    ///
    /// Equivalent to `onDragPayload` returning `DragPayload(value)`, sharing the boxed payload
    /// each time a drag begins.
    public func dragPayload<T: Sendable>(_ value: T) -> Self {
        let payload = DragPayload(value)
        return withAppDragSource { $0.payload = { _ in payload } }
    }

    /// Draws a raised visual copy at the grab point, rebuilt when the source view commits.
    /// The returned element is inert. Its percent dimensions resolve against the source.
    public func dragPreview(_ build: @escaping (State) -> El<State>) -> Self {
        withAppDragSource { $0.previewBuilder = build }
    }

    /// Controls the entire preview layer. Zero hides it without cancelling the session.
    public func dragPreviewOpacity(_ alpha: Float) -> Self {
        guard alpha.isFinite else { return self }
        return withAppDragSource { $0.preview = $0.preview.opacity(alpha) }
    }

    /// Sets an optional preview label on this in-app drag source, exposed through
    /// `ActiveAppDragInfo.previewLabel()` (`El::drag_preview_label`).
    public func dragPreviewLabel(_ label: String) -> Self {
        withAppDragSource { $0.preview.labelText = label }
    }

    /// Sets an optional ghost offset (in logical points) on this in-app drag source, exposed
    /// through `ActiveAppDragInfo.ghostOffset()` (`El::drag_ghost_offset`).
    public func dragGhostOffset(_ dx: Float, _ dy: Float) -> Self {
        withAppDragSource { $0.preview.ghost = Vec2(dx, dy) }
    }

    /// Called once when an in-app drag from this source begins (after crossing
    /// `dragThreshold`). Every start is paired with exactly one `onPayloadDragEnd`
    /// (`El::on_payload_drag_start`).
    public func onPayloadDragStart(_ handler: @escaping (inout State, DragPayload, inout Tx) -> Void) -> Self {
        withAppDragSource { $0.onStart = handler }
    }

    /// Called once when an in-app drag started from this source finishes (dropped, cancelled, or
    /// escaped), including when the drop or Escape happened in another window or after this
    /// source element unmounted (`El::on_payload_drag_end`).
    public func onPayloadDragEnd(_ handler: @escaping (inout State, PayloadDragOutcome, inout Tx) -> Void) -> Self {
        withAppDragSource { $0.onEnd = handler }
    }

    /// Restricts which in-app `DragPayload`s this drop target accepts, inspecting both app
    /// state and the payload (`El::accepts_payload`).
    ///
    /// When `predicate` returns `false`, this element does not receive `onPayloadHover` or
    /// `onPayloadDrop` for that drag, and hit-testing continues to enclosing ancestor targets.
    public func acceptsPayload(_ predicate: @escaping (State, DragPayload) -> Bool) -> Self {
        withAppDropTarget { $0.accepts = predicate }
    }

    /// Observes an accepted in-app `DragPayload` entering, moving over, and leaving this target,
    /// with local pointer coordinates and the dragged payload in `PayloadHover`
    /// (`El::on_payload_hover`).
    public func onPayloadHover(_ handler: @escaping (inout State, PayloadHover, inout Tx) -> Void) -> Self {
        withAppDropTarget { $0.onHover = handler }
    }

    /// Accepts an in-app `DragPayload` dropped on this target, delivering the payload and the
    /// element-local drop `PointerEvent` (`El::on_payload_drop`).
    ///
    /// Drop targets take no ordinary pointer hits, so placing one around or over interactive
    /// elements leaves clicks, hover, and context menus untouched.
    public func onPayloadDrop(_ handler: @escaping (inout State, DragPayload, PointerEvent, inout Tx) -> Void) -> Self {
        onPayloadDropHandler(PayloadDropHandler(handler))
    }

    /// Register a handler for one concrete payload type. Different types compose.
    /// Registering the same type again replaces that callback. The shared
    /// acceptsPayload predicate runs only for a registered type.
    public func onPayloadDropAs<T>(
        _ type: T.Type,
        _ handler: @escaping (inout State, T, PointerEvent, inout Tx) -> Void
    ) -> Self {
        withAppDropTarget { spec in
            spec.drops.insert(ObjectIdentifier(T.self), PayloadDropHandler { (state: inout State, payload, point, tx) in
                if let typed = payload.downcastRef(T.self) {
                    handler(&state, typed, point, &tx)
                }
            })
        }
    }
}
