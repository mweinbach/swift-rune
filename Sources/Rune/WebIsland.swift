// Web multi-canvas island specifications (`WebIsland`) and lifecycle handles (`IslandHandle`).
//
// Port of upstream `crates/rune/src/app/web_island.rs` plus the `App::web_island` /
// `App::web_island_with` (`app/web.rs`), `AppHandle::mount_web_island` (`app/handle.rs`), and
// `Shared::push_web_island` / `Shared::take_web_islands` (`app/requests.rs`) surface added by
// upstream 40eb4ae5b ("feat(web): support multi-canvas Rune islands on a single DOM page").
//
// Swift deviation: `App<State>` is a value type and `AppShared<State>` predates islands, so the
// queued-island storage lives in a lock-guarded side table (`WebIslandQueue`) keyed by the
// identity of the app's `AppShared` instance instead of in a field on `App` / `Shared`.

import Foundation

/// Process-wide island id allocator (`NEXT_ISLAND_ID`).
private final class IslandIdAllocator: @unchecked Sendable {
    static let shared = IslandIdAllocator()
    private let lock = NSLock()
    private var next: UInt64 = 1

    func allocate() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        let id = next
        next &+= 1
        return id
    }
}

/// Shared lifecycle flags between an `IslandHandle` and the browser host mounting the island
/// (`app::web_island::IslandControl`).
internal final class IslandControl: @unchecked Sendable {
    let id: UInt64
    let canvasId: String
    private let lock = NSLock()
    private var mounted = false
    private var failure: String?
    private var unmountRequestedFlag = false
    private var redrawRequestedFlag = false
    private var wake: (@Sendable () -> Void)?

    init(canvasId: String) {
        self.id = IslandIdAllocator.shared.allocate()
        self.canvasId = canvasId
    }

    /// Installs the host wake callback; wakes immediately when an unmount or redraw request is
    /// already pending (`IslandControl::connect`).
    func connect(_ wake: @escaping @Sendable () -> Void) {
        lock.lock()
        self.wake = wake
        let pending = unmountRequestedFlag || redrawRequestedFlag
        lock.unlock()
        if pending { notify() }
    }

    /// `connect` taking a `Waker` (`crate::Waker`).
    func connect(_ waker: Waker) {
        connect { [waker] in waker.wake() }
    }

    func markMounted(_ mounted: Bool) {
        lock.lock()
        if mounted { failure = nil }
        self.mounted = mounted
        lock.unlock()
    }

    func fail(_ reason: String) {
        lock.lock()
        failure = reason
        mounted = false
        lock.unlock()
    }

    var mountError: String? {
        lock.lock()
        defer { lock.unlock() }
        return failure
    }

    var isMounted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return mounted && !unmountRequestedFlag
    }

    var unmountRequested: Bool {
        lock.lock()
        defer { lock.unlock() }
        return unmountRequestedFlag
    }

    func takeRedrawRequested() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let was = redrawRequestedFlag
        redrawRequestedFlag = false
        return was
    }

    /// `IslandHandle::request_redraw`: no-op once unmount was requested.
    func requestRedraw() {
        lock.lock()
        if unmountRequestedFlag {
            lock.unlock()
            return
        }
        redrawRequestedFlag = true
        lock.unlock()
        notify()
    }

    /// `IslandHandle::unmount`: idempotent; only the first call wakes the host.
    func unmount() {
        lock.lock()
        mounted = false
        let first = !unmountRequestedFlag
        unmountRequestedFlag = true
        lock.unlock()
        if first { notify() }
    }

    func disconnect() {
        lock.lock()
        mounted = false
        wake = nil
        redrawRequestedFlag = false
        unmountRequestedFlag = true
        lock.unlock()
    }

    func notify() {
        lock.lock()
        let w = wake
        lock.unlock()
        w?()
    }
}

/// Handle to a web island mounted into a `<canvas>` element on the DOM page (`rune::IslandHandle`).
///
/// Returned by `App.webIsland`, `App.webIslandWith`, and `AppHandle.mountWebIsland`.
/// Calling `unmount()` tears down only this island—releasing its DOM listeners,
/// `ResizeObserver`, animation wakes, canvas surface, and `[data-rune-a11y]` mirror—without
/// affecting sibling islands mounted on the same page.
public struct IslandHandle: Sendable, Hashable, CustomDebugStringConvertible {
    internal let inner: IslandControl

    internal init(canvasId: String) {
        self.inner = IslandControl(canvasId: canvasId)
    }

    /// The HTML `id` of the `<canvas>` element this island mounts into.
    public var canvasId: String { inner.canvasId }

    /// Whether this island is currently mounted and has not been asked to unmount.
    public var isMounted: Bool { inner.isMounted }

    /// A startup or mount failure. A pending or normally unmounted island has no error.
    public var mountError: String? { inner.mountError }

    /// Schedules a redraw on this island's canvas without disturbing sibling islands.
    public func requestRedraw() { inner.requestRedraw() }

    /// Unmounts this island from its `<canvas>`, releasing its listeners, `ResizeObserver`,
    /// frame wakes, surface, and `[data-rune-a11y]` mirror while leaving sibling islands alive.
    /// Safe to call multiple times or before the island finishes mounting.
    public func unmount() { inner.unmount() }

    public var debugDescription: String {
        "IslandHandle { canvas_id: \(String(reflecting: canvasId)), mounted: \(isMounted) }"
    }

    public static func == (lhs: IslandHandle, rhs: IslandHandle) -> Bool { lhs.inner === rhs.inner }
    public func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(inner)) }
}

/// Configuration for an additional web canvas island that shares state `State` with its owning
/// `App<State>` (`rune::WebIsland<S>`).
///
/// Mutating `State` from any shared-state island (or through `AppHandle.update`) automatically
/// marks every sibling island sharing `State` dirty and schedules its redraw. Ignored on native
/// targets.
public struct WebIsland<State> {
    internal var webRedrawKey: ((State) -> Int)?
    public let canvasId: String
    public internal(set) var view: Runtime<State>.ViewFn
    /// Fallback logical size `(width, height)` in CSS points when CSS does not size the canvas.
    public internal(set) var fallbackSize: Vec2 = Vec2(640, 480)
    public internal(set) var isFitContentHeight: Bool = false
    public internal(set) var isTransparent: Bool = false
    public internal(set) var isClickThroughEmpty: Bool = false
    public internal(set) var preservesHostFocus: Bool = false
    internal var onFrameDrawnHandler: ((Runtime<State>) -> Void)?
    internal var onFocusExitHandler: ((inout State, FocusExit, inout Tx) -> Void)?
    public internal(set) var onKeyHandler: Runtime<State>.KeyHandlerFn? = nil
    public internal(set) var onFocusHandler: ((inout State, Bool, inout Tx) -> Void)? = nil
    public internal(set) var onReadyHandler: ((WindowHandle) -> Void)? = nil

    /// Creates an inline web island that renders `view` into `<canvas id="canvasId">` while
    /// sharing state `State` with its owning `App<State>`.
    public init(_ canvasId: String, view: @escaping Runtime<State>.ViewFn) {
        self.canvasId = canvasId
        self.view = view
    }

    /// Fallback logical size `(width, height)` in CSS points when CSS does not size the canvas.
    public func size(_ size: Vec2) -> WebIsland<State> {
        var copy = self
        copy.fallbackSize = size
        return copy
    }

    /// Size the island's `<canvas>` height to its content, like `App.fitContentHeight()`.
    public func fitContentHeight() -> WebIsland<State> {
        var copy = self
        copy.isFitContentHeight = true
        return copy
    }

    /// Composite the island's canvas transparently over the page.
    public func transparent(_ transparent: Bool) -> WebIsland<State> {
        var copy = self
        copy.isTransparent = transparent
        return copy
    }

    /// Pass clicks and wheel events through empty areas of this island to the host page.
    public func clickThroughEmpty(_ enabled: Bool = true) -> WebIsland<State> {
        var copy = self
        copy.isClickThroughEmpty = enabled
        return copy
    }

    /// Keep the surrounding page's keyboard focus until a control on this island needs it.
    public func preserveHostFocus(_ enabled: Bool = true) -> WebIsland<State> {
        var copy = self
        copy.preservesHostFocus = enabled
        return copy
    }

    /// Observes a keyboard exit under `preserveHostFocus()`. Requesting focus
    /// in the callback redirects the handoff to another control on this island.
    public func onFocusExit(_ handler: @escaping (inout State, FocusExit, inout Tx) -> Void) -> Self {
        var copy = self
        copy.onFocusExitHandler = handler
        return copy
    }

    /// Browser mounting configuration for this canvas, independent of sibling islands.
    public var webAppConfig: WebAppConfig {
        WebAppConfig(canvasId: canvasId, fitContentHeight: isFitContentHeight,
                     transparent: isTransparent, clickThroughEmpty: isClickThroughEmpty, preserveHostFocus: preservesHostFocus)
    }

    /// Unhandled key callback scoped to this island's canvas focus.
    public func onKey(_ f: @escaping Runtime<State>.KeyHandlerFn) -> WebIsland<State> {
        var copy = self
        copy.onKeyHandler = f
        return copy
    }

    /// Focus callback scoped to this island's canvas.
    public func onFocus(_ f: @escaping (inout State, Bool, inout Tx) -> Void) -> WebIsland<State> {
        var copy = self
        copy.onFocusHandler = f
        return copy
    }

    /// Inspect this canvas's retained tree and the shared state after drawing.
    /// The primary app and each sibling have independent inspectors.
    public func onFrameDrawn(_ f: @escaping (Runtime<State>) -> Void) -> Self {
        var copy = self
        copy.onFrameDrawnHandler = f
        return copy
    }

    /// Callback run once after this island presents its first frame.
    public func onReady(_ f: @escaping (WindowHandle) -> Void) -> WebIsland<State> {
        var copy = self
        copy.onReadyHandler = f
        return copy
    }
}

// MARK: - Queued islands (`App::web_islands` + `Shared::web_islands`)

/// A queued shared-state island awaiting a browser host (`(WebIsland<S>, IslandHandle)`).
internal struct QueuedWebIsland<State> {
    let island: WebIsland<State>
    let handle: IslandHandle
}

/// Lock-guarded side table holding `WebIsland`s queued through `App.webIsland*` and
/// `AppHandle.mountWebIsland`, keyed by the owning `AppShared` instance.
///
/// Entries hold the owner weakly so a dropped app never leaks its queued islands, and a
/// recycled `ObjectIdentifier` never inherits a dead app's queue.
internal final class WebIslandQueue: @unchecked Sendable {
    static let shared = WebIslandQueue()

    private struct Entry {
        weak var owner: AnyObject?
        var items: [Any]
    }

    private let lock = NSLock()
    private var entries: [ObjectIdentifier: Entry] = [:]

    func push<State>(_ item: QueuedWebIsland<State>, owner: AppShared<State>) {
        let key = ObjectIdentifier(owner)
        lock.lock()
        defer { lock.unlock() }
        if var entry = entries[key], entry.owner === owner {
            entry.items.append(item)
            entries[key] = entry
        } else {
            entries[key] = Entry(owner: owner, items: [item])
        }
        pruneLocked()
    }

    func take<State>(for owner: AppShared<State>) -> [QueuedWebIsland<State>] {
        let key = ObjectIdentifier(owner)
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries.removeValue(forKey: key), entry.owner === owner else { return [] }
        return entry.items.compactMap { $0 as? QueuedWebIsland<State> }
    }

    func count<State>(for owner: AppShared<State>) -> Int {
        let key = ObjectIdentifier(owner)
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[key], entry.owner === owner else { return 0 }
        return entry.items.count
    }

    private func pruneLocked() {
        entries = entries.filter { $0.value.owner != nil }
    }
}

/// Drains queued shared-state web islands for `shared` (`Shared::take_web_islands` plus the
/// startup `App::web_islands` list).
internal func takeWebIslands<State>(for shared: AppShared<State>) -> [QueuedWebIsland<State>] {
    WebIslandQueue.shared.take(for: shared)
}

extension App {
    /// Mount an additional inline web island into `<canvas id="canvasId">` that shares state
    /// `State` with this app (`App::web_island`).
    ///
    /// Mutating `State` in any island (or through `AppHandle.update`) automatically marks every
    /// sibling island sharing `State` dirty and schedules its redraw. Returns an `IslandHandle`
    /// whose `unmount()` tears down only this island without affecting siblings. Use
    /// `webIslandWith(_:)` to configure size, `fitContentHeight`, transparency, or per-island
    /// key, focus, frame, and ready hooks. Ignored on native.
    @discardableResult
    public mutating func webIsland(_ canvasId: String, view: @escaping Runtime<State>.ViewFn) -> IslandHandle {
        webIslandWith(WebIsland(canvasId, view: view))
    }

    /// Mount an additional configured web island (`WebIsland`) sharing state `State` with this
    /// app (`App::web_island_with`). Ignored on native.
    @discardableResult
    public mutating func webIslandWith(_ island: WebIsland<State>) -> IslandHandle {
        let handle = IslandHandle(canvasId: island.canvasId)
        WebIslandQueue.shared.push(QueuedWebIsland(island: island, handle: handle), owner: sharedHandle.shared)
        return handle
    }

    /// Drains the islands queued on this app and its handle (`App::web_islands` +
    /// `Shared::take_web_islands`).
    internal func takeWebIslands() -> [QueuedWebIsland<State>] {
        Rune.takeWebIslands(for: sharedHandle.shared)
    }
}

extension AppHandle {
    /// Dynamically mount an additional web island sharing this app's state `State` into
    /// `<canvas id="…">` while the app is running (or at startup if called before `App.run`)
    /// (`AppHandle::mount_web_island`).
    ///
    /// Mutating `State` in any island or via `update` schedules the affected sibling
    /// islands for redraw. Call `IslandHandle.unmount()` on the returned handle to tear
    /// down only that island. Ignored on native.
    @discardableResult
    public func mountWebIsland(_ island: WebIsland<State>) -> IslandHandle {
        let handle = IslandHandle(canvasId: island.canvasId)
        WebIslandQueue.shared.push(QueuedWebIsland(island: island, handle: handle), owner: shared)
        shared.wake()
        return handle
    }

    /// Drains islands queued through `mountWebIsland` (`Shared::take_web_islands`).
    internal func takeWebIslands() -> [QueuedWebIsland<State>] {
        Rune.takeWebIslands(for: shared)
    }
}
