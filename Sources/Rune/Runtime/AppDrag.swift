import Foundation

// MARK: - In-App Typed Drag & Drop (`crates/rune/src/app_drag.rs`, upstream 08fd995bc + a3a375c81)
//
// In-app drag and drop with typed non-file payloads, drop targets, hover tracking, and
// cross-window delivery within the same Rune process.
//
// Unlike `El.dragOut` (OS drags to external apps) and `El.onDropFiles` (OS file drops), in-app
// drags stay inside the process and carry any `Sendable` value in a `DragPayload`. Elements
// without in-app drag or drop handlers pay zero extra state or per-move cost.

/// Type-erased payload carried by an in-app drag session (`El.onDragPayload`, `El.draggable`,
/// `El.dragPayload`) to accepting drop targets (`El.acceptsPayload`, `El.onPayloadHover`,
/// `El.onPayloadDrop`) (`rune::DragPayload`).
///
/// Copying a `DragPayload` shares one reference-counted box (`Arc` clone upstream).
///
/// ```swift
/// struct TabId: Equatable, Sendable { var raw: UInt64 }
/// let payload = DragPayload(TabId(raw: 7)).withTag("app/tab")
/// payload.is(TabId.self)                 // true
/// payload.downcastRef(TabId.self)        // TabId(raw: 7)
/// payload.tag                            // "app/tab"
/// payload.downcastRef(String.self)       // nil
/// ```
public struct DragPayload: Sendable, CustomDebugStringConvertible {
    /// Shared storage; identity backs `ptrEq` (`Arc::ptr_eq`).
    internal final class Box: Sendable {
        let value: any Sendable
        init(_ value: any Sendable) { self.value = value }
    }

    internal let box: Box
    /// Identity of the inner value's concrete type (`DragPayload::type_id`).
    public let typeId: ObjectIdentifier
    /// Optional string tag or MIME label attached to this payload (`DragPayload::tag`).
    public private(set) var tag: String?

    /// Wraps `value` in a typed in-app drag payload (`DragPayload::new`).
    public init<T: Sendable>(_ value: T) {
        self.box = Box(value)
        self.typeId = ObjectIdentifier(T.self)
        self.tag = nil
    }

    /// Wraps `value` in a typed payload labelled with `tag`, for example a MIME type or domain
    /// tag (`DragPayload::tagged`).
    public static func tagged<T: Sendable>(_ tag: String, _ value: T) -> DragPayload {
        DragPayload(value).withTag(tag)
    }

    /// Attaches a string tag or MIME label to this payload (`DragPayload::with_tag`).
    public func withTag(_ tag: String) -> DragPayload {
        var copy = self
        copy.tag = tag
        return copy
    }

    /// The inner value if its concrete type is exactly `T` (`DragPayload::downcast_ref`).
    @inline(__always)
    public func downcastRef<T>(_ type: T.Type = T.self) -> T? {
        guard typeId == ObjectIdentifier(T.self) else { return nil }
        return box.value as? T
    }

    /// Whether the inner value has concrete type `T` (`DragPayload::is`).
    @inline(__always)
    public func `is`<T>(_ type: T.Type) -> Bool {
        typeId == ObjectIdentifier(T.self)
    }

    /// Whether both payloads share the same underlying allocation (`DragPayload::ptr_eq`).
    @inline(__always)
    public func ptrEq(_ other: DragPayload) -> Bool {
        box === other.box
    }

    public var debugDescription: String {
        "DragPayload(type: \(type(of: box.value)), tag: \(tag.map { "\"\($0)\"" } ?? "nil"))"
    }
}

/// Monotonic identifier for a single in-app payload drag session (`rune::AppDragId`).
public struct AppDragId: Hashable, Comparable, Sendable, CustomStringConvertible {
    /// Raw monotonic non-zero integer value of this drag identifier (`AppDragId::raw`).
    public let raw: UInt64

    internal init(raw: UInt64) {
        precondition(raw != 0, "app drag id exhausted")
        self.raw = raw
    }

    public static func < (lhs: AppDragId, rhs: AppDragId) -> Bool { lhs.raw < rhs.raw }
    public var description: String { "AppDragId(\(raw))" }
}

/// Optional preview metadata attached to an in-app drag source (`El.dragPreviewLabel`,
/// `El.dragGhostOffset`) (`rune::AppDragPreview`).
public struct AppDragPreview: Equatable, Sendable {
    internal var labelText: String?
    internal var ghost: Vec2

    /// An empty preview with no label and zero ghost offset (`AppDragPreview::new`).
    public init() {
        labelText = nil
        ghost = Vec2(0, 0)
    }

    /// Sets the preview label text (`AppDragPreview::label`).
    public func label(_ label: String) -> AppDragPreview {
        var copy = self
        copy.labelText = label
        return copy
    }

    /// Sets the ghost offset from the pointer in logical points (`AppDragPreview::ghost_offset`).
    public func ghostOffset(_ dx: Float, _ dy: Float) -> AppDragPreview {
        var copy = self
        copy.ghost = Vec2(dx, dy)
        return copy
    }

    /// Preview label text, if set (`AppDragPreview::text`).
    @inline(__always)
    public func text() -> String? { labelText }

    /// Ghost offset from the pointer in logical points (`AppDragPreview::offset`).
    @inline(__always)
    public func offset() -> Vec2 { ghost }
}

/// How an in-app payload drag ended, reported to `El.onPayloadDragEnd` (`rune::PayloadDragOutcome`).
public enum PayloadDragOutcome: Equatable, Hashable, Sendable {
    /// An accepting target received the drop via `El.onPayloadDrop`.
    case dropped
    /// The drag ended without an accepting drop target (released outside, rejected, or cancelled).
    case cancelled
    /// The user pressed Escape to cancel the drag.
    case escaped
}

/// Lifecycle phase of a dragged `DragPayload` hovering over an accepting drop target
/// (`rune::PayloadHoverPhase`).
public enum PayloadHoverPhase: Equatable, Hashable, Sendable {
    /// The drag entered this target.
    case enter
    /// The drag moved while remaining over this target.
    case over
    /// The drag left this target, was dropped, or was cancelled.
    case leave
}

/// Hover event passed to `El.onPayloadHover` (`rune::PayloadHover`).
public struct PayloadHover: Sendable {
    private let id: AppDragId
    private let hoverPhase: PayloadHoverPhase
    private let hoverPoint: PointerEvent?
    private let hoverPayload: DragPayload

    internal init(id: AppDragId, phase: PayloadHoverPhase, point: PointerEvent?, payload: DragPayload) {
        self.id = id
        self.hoverPhase = phase
        self.hoverPoint = point
        self.hoverPayload = payload
    }

    /// Monotonic identifier of the active in-app drag session (`PayloadHover::drag_id`).
    @inline(__always) public func dragId() -> AppDragId { id }

    /// Whether the drag entered, moved over, or left this target (`PayloadHover::phase`).
    @inline(__always) public func phase() -> PayloadHoverPhase { hoverPhase }

    /// `true` on `.enter` (`PayloadHover::entered`).
    @inline(__always) public func entered() -> Bool { hoverPhase == .enter }

    /// `true` while the drag is over this target, `.enter` or `.over` (`PayloadHover::over`).
    @inline(__always) public func over() -> Bool { hoverPhase == .enter || hoverPhase == .over }

    /// `true` on `.leave` (`PayloadHover::left`).
    @inline(__always) public func left() -> Bool { hoverPhase == .leave }

    /// Pointer coordinates local to this target and in window points (non-nil on `.enter` /
    /// `.over`, nil on `.leave`) (`PayloadHover::point`).
    @inline(__always) public func point() -> PointerEvent? { hoverPoint }

    /// The active dragged `DragPayload` (`PayloadHover::payload`).
    @inline(__always) public func payload() -> DragPayload { hoverPayload }

    /// Downcasts the active payload to `T` if it matches (`PayloadHover::downcast_ref`).
    @inline(__always) public func downcastRef<T>(_ type: T.Type = T.self) -> T? { hoverPayload.downcastRef(type) }
}

/// Read-only snapshot of the currently active in-app drag session, returned by
/// `Runtime.activeAppDrag()` (`rune::ActiveAppDragInfo`).
public struct ActiveAppDragInfo: Sendable {
    private let dragId: AppDragId
    private let dragPayload: DragPayload
    private let dragPreview: AppDragPreview
    private let source: String

    internal init(id: AppDragId, payload: DragPayload, preview: AppDragPreview, sourcePath: String) {
        self.dragId = id
        self.dragPayload = payload
        self.dragPreview = preview
        self.source = sourcePath
    }

    /// Monotonic identifier of the active drag session (`ActiveAppDragInfo::id`).
    @inline(__always) public func id() -> AppDragId { dragId }
    /// The dragged payload (`ActiveAppDragInfo::payload`).
    @inline(__always) public func payload() -> DragPayload { dragPayload }
    /// Preview metadata configured on the source element (`ActiveAppDragInfo::preview`).
    @inline(__always) public func preview() -> AppDragPreview { dragPreview }
    /// Preview label text configured on the source element, if any (`ActiveAppDragInfo::preview_label`).
    @inline(__always) public func previewLabel() -> String? { dragPreview.text() }
    /// Ghost offset configured on the source element, in logical points (`ActiveAppDragInfo::ghost_offset`).
    @inline(__always) public func ghostOffset() -> Vec2 { dragPreview.offset() }
    /// Tree path of the source element that started the drag (`ActiveAppDragInfo::source_path`).
    @inline(__always) public func sourcePath() -> String { source }
}

// MARK: - Internal handler specs (`app_drag.rs` `AppDragSourceSpec` / `AppDropSpec`)

/// Source configuration stored on the element's cold `runtimeExtras` (`Handlers::app_drag`).
internal struct AppDragSourceSpec<State> {
    static var extraKey: String { "rune.appDragSource" }

    var payload: ((State) -> DragPayload?)?
    var preview = AppDragPreview()
    var onStart: ((inout State, DragPayload, inout Tx) -> Void)?
    var onEnd: ((inout State, PayloadDragOutcome, inout Tx) -> Void)?
}

/// Target configuration stored on the element's cold `runtimeExtras` (`Handlers::app_drop`).
internal struct AppDropSpec<State> {
    static var extraKey: String { "rune.appDropTarget" }

    var requiredType: ObjectIdentifier?
    var accepts: ((State, DragPayload) -> Bool)?
    var onHover: ((inout State, PayloadHover, inout Tx) -> Void)?
    var onDrop: ((inout State, DragPayload, PointerEvent, inout Tx) -> Void)?

    /// `AppDropSpec::accepts_for_hover`.
    @inline(__always)
    func acceptsForHover(_ state: State, _ payload: DragPayload) -> Bool {
        (onDrop != nil || onHover != nil) && matches(state, payload)
    }

    /// `AppDropSpec::accepts_for_drop`.
    @inline(__always)
    func acceptsForDrop(_ state: State, _ payload: DragPayload) -> Bool {
        onDrop != nil && matches(state, payload)
    }

    @inline(__always)
    private func matches(_ state: State, _ payload: DragPayload) -> Bool {
        if let ty = requiredType, payload.typeId != ty { return false }
        return accepts.map { $0(state, payload) } ?? true
    }
}

// MARK: - UI-thread cross-window drag session (`app_drag.rs` thread-local `APP_DRAG`, a3a375c81)

/// Unique runtime-instance identifier used to route cross-window drag outcomes back to the
/// originating window and clean up on window close (`AppDragWindowId`).
internal struct AppDragWindowId: Hashable, Sendable {
    let raw: UInt64
}

/// The process's single active payload drag (`ActiveAppDrag`).
internal struct ActiveAppDrag: Sendable {
    var id: AppDragId
    var payload: DragPayload
    var preview: AppDragPreview
    var sourceWindow: AppDragWindowId
    var sourcePath: String

    func info() -> ActiveAppDragInfo {
        ActiveAppDragInfo(id: id, payload: payload, preview: preview, sourcePath: sourcePath)
    }
}

/// Session slot shared by every window of one UI thread (`GlobalAppDrag` behind
/// `thread_local! APP_DRAG`).
///
/// All windows of a Rune event loop share the UI thread, so one store per thread shares drags
/// across every window of the app while isolating runtimes driven on other threads (parallel
/// tests) completely (a3a375c81). Each `Runtime` captures its thread's store when its drag state
/// is created; the store is lock-guarded so a runtime released on another thread still cleans
/// up its own session safely.
internal final class AppDragSessionStore: @unchecked Sendable {
    private let lock = NSLock()
    private var active: ActiveAppDrag?
    private var pendingEnds: [(window: AppDragWindowId, id: AppDragId, outcome: PayloadDragOutcome)] = []

    // MARK: Per-thread lookup

    #if os(WASI)
    // A WASI Preview 1 instance receives all events on the same thread.
    nonisolated(unsafe) private static var wasiStore = AppDragSessionStore()
    /// This UI thread's session store.
    static var current: AppDragSessionStore { wasiStore }
    #else
    private static let threadKey = "rune.appDragSessionStore"
    /// This UI thread's session store.
    static var current: AppDragSessionStore {
        let dict = Thread.current.threadDictionary
        if let store = dict[threadKey] as? AppDragSessionStore { return store }
        let store = AppDragSessionStore()
        dict[threadKey] = store
        return store
    }
    #endif

    // MARK: Id allocation (`alloc_window_id`, `alloc_drag_id`)

    private static let counters = Counters()
    private final class Counters: @unchecked Sendable {
        let lock = NSLock()
        var nextWindow: UInt64 = 1
        var nextDrag: UInt64 = 1
    }

    static func allocWindowId() -> AppDragWindowId {
        counters.lock.lock()
        defer { counters.lock.unlock() }
        let raw = counters.nextWindow
        counters.nextWindow &+= 1
        precondition(raw != 0, "app drag window id exhausted")
        return AppDragWindowId(raw: raw)
    }

    static func allocDragId() -> AppDragId {
        counters.lock.lock()
        defer { counters.lock.unlock() }
        let raw = counters.nextDrag
        counters.nextDrag &+= 1
        return AppDragId(raw: raw)
    }

    // MARK: Session slot

    @inline(__always)
    private func locked<R>(_ body: () -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// Fast check used by pointer hot paths (`is_globally_active`).
    var isGloballyActive: Bool { locked { active != nil } }

    /// Cross-window end outcomes await delivery to their source window (`has_pending_ends`).
    var hasPendingEnds: Bool { locked { !pendingEnds.isEmpty } }

    func publish(_ drag: ActiveAppDrag) { locked { active = drag } }

    func peek() -> ActiveAppDrag? { locked { active } }

    func activeInfo() -> ActiveAppDragInfo? { peek()?.info() }

    func isActive(id: AppDragId) -> Bool { locked { active?.id == id } }

    func take() -> ActiveAppDrag? {
        locked {
            let prev = active
            active = nil
            return prev
        }
    }

    func take(ifId id: AppDragId) -> ActiveAppDrag? {
        locked {
            guard let cur = active, cur.id == id else { return nil }
            active = nil
            return cur
        }
    }

    @discardableResult
    func clear(ifOwner window: AppDragWindowId, id: AppDragId) -> Bool {
        locked {
            guard let cur = active, cur.sourceWindow == window, cur.id == id else { return false }
            active = nil
            return true
        }
    }

    func pushPendingEnd(window: AppDragWindowId, id: AppDragId, outcome: PayloadDragOutcome) {
        locked { pendingEnds.append((window, id, outcome)) }
    }

    func drainPendingEnds(for window: AppDragWindowId) -> [(id: AppDragId, outcome: PayloadDragOutcome)] {
        locked {
            var out: [(id: AppDragId, outcome: PayloadDragOutcome)] = []
            pendingEnds.removeAll { entry in
                guard entry.window == window else { return false }
                out.append((entry.id, entry.outcome))
                return true
            }
            return out
        }
    }

    func hasPendingEnds(for window: AppDragWindowId) -> Bool {
        locked { pendingEnds.contains { $0.window == window } }
    }

    func clearPendingEnds(for window: AppDragWindowId) {
        locked { pendingEnds.removeAll { $0.window == window } }
    }

    /// `reset_global_for_test`.
    func resetForTest() {
        locked {
            pendingEnds.removeAll()
            active = nil
        }
    }
}

extension AppDragSessionStore {
    /// Whether an in-app payload drag is active on the calling UI thread. Desktop hosts read
    /// this before forwarding a pointer event to the other windows of the app
    /// (`crate::app_drag::is_globally_active` in `window/handler.rs`).
    static var isActiveOnCurrentThread: Bool { current.isGloballyActive }

    /// Whether cross-window end outcomes await delivery on the calling UI thread
    /// (`crate::app_drag::has_pending_ends` in `window/handler.rs`).
    static var hasPendingEndsOnCurrentThread: Bool { current.hasPendingEnds }
}
