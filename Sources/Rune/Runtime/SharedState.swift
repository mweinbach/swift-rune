import Foundation

// Secondary windows sharing app state `S` (upstream `b7c08e2ae`: `runtime/shared_state.rs`,
// `window/spec/shared.rs`, `el/tx/{cold,window}.rs`, `app.rs` `App::shared_window`,
// `app/handle.rs` `AppHandle::open_shared_window`).
//
// Swift's `Runtime<State>` owns its `state` value, so windows sharing `S` each keep a copy that a
// `SharedState<State>` keeps identical: any write to one window's `state` publishes the new value
// to the shared slot and into every other subscribed window, marks them dirty and wakes them
// (`SharedState::bump_and_wake_others`).

// MARK: - SharedWindowSpec (`window/spec/shared.rs`)

/// Description of a secondary native window that renders and mutates an existing app's shared
/// state `State` with its own view function, retained tree, focus, clocks, and accessibility tree
/// (`rune::SharedWindowSpec`).
///
/// Register at startup with `App.sharedWindow(_:)` or open while running with
/// `Tx.openSharedWindow(_:)` or `AppHandle.openSharedWindow(_:)`. Every window sharing `State`
/// stays live-synced: mutating it from a handler, `poll`, or `AppHandle.update` in any window marks
/// every other window sharing it dirty and wakes it for the next frame.
///
/// Closing a shared secondary window drops only that window without dropping `State` or closing
/// the primary window, so the same key can be opened again later. Opt into hide-on-close with
/// `keepRunning()`.
public struct SharedWindowSpec<State>: @unchecked Sendable {
    public internal(set) var key: String
    public internal(set) var title: String
    public internal(set) var size: Vec2
    public internal(set) var minSize: Vec2?
    internal var view: (State, inout Cx<State>) -> El<State>
    internal var poll: ((inout State, Double, inout Tx) -> Bool)?
    internal var onKey: ((inout State, KeyEvent, inout Tx) -> Bool)?
    internal var onKeyCapture: ((inout State, KeyEvent, inout Tx) -> Bool)?
    internal var onFocus: ((inout State, Bool, inout Tx) -> Void)?
    internal var onMods: ((inout State, Mods, inout Tx) -> Void)?
    internal var onVisibility: ((inout State, Bool, inout Tx) -> Void)?
    internal var onIme: ((inout State, Ime, inout Tx) -> Bool)?
    internal var onCloseRequest: ((inout State, inout Tx) -> CloseResponse)?
    internal var onClose: ((inout State, inout Tx) -> Void)?
    public internal(set) var options: WindowOptions = WindowOptions()
    public internal(set) var macosWindow: MacWindowOptions = MacWindowOptions()
    public internal(set) var chrome: Chrome = .standard
    public internal(set) var titlebar: Titlebar? = nil
    public internal(set) var srgbBlend: Bool? = nil
    public internal(set) var fontSmoothing: FontSmoothing? = nil
    public internal(set) var resizeAnchor: ResizeAnchor = .default
    public internal(set) var aspectRatio: (Float, Float)? = nil
    public internal(set) var fitsContentHeight: Bool = false
    public internal(set) var opensInactive: Bool = false
    public internal(set) var keepsRunning: Bool = false
    internal var onCreated: ((WindowHandle) -> Void)?
    internal var onReady: ((WindowHandle) -> Void)?

    /// Creates a shared secondary window keyed by `key` with `title`, initial logical `size`, and
    /// view function `view` (`SharedWindowSpec::new`).
    public init(_ key: String, title: String, size: Vec2, view: @escaping (State, inout Cx<State>) -> El<State>) {
        self.key = key
        self.title = title
        self.size = size
        self.view = view
    }

    private func with(_ edit: (inout Self) -> Void) -> Self {
        var copy = self
        edit(&copy)
        return copy
    }

    /// Replaces this window's initial title (`SharedWindowSpec::title`).
    public func title(_ title: String) -> Self { with { $0.title = title } }
    /// Replaces this window's initial logical content size (`SharedWindowSpec::size`).
    public func size(_ size: Vec2) -> Self { with { $0.size = size } }
    /// Sets this window's logical minimum content size (`SharedWindowSpec::min_size`).
    public func minSize(_ size: Vec2) -> Self { with { $0.minSize = size } }
    /// Sets portable window creation options (`SharedWindowSpec::options`).
    public func options(_ options: WindowOptions) -> Self {
        with {
            $0.options = options
            $0.macosWindow = MacWindowOptions()
        }
    }
    /// Sets portable plus platform-specific window creation options (`SharedWindowSpec::configured_options`).
    public func configuredOptions(_ options: ConfiguredWindowOptions) -> Self {
        with {
            $0.options = options.options
            $0.macosWindow = options.native
        }
    }
    /// Configures this window's frame chrome, like `App.chrome` (`SharedWindowSpec::chrome`).
    public func chrome(_ chrome: Chrome) -> Self { with { $0.chrome = chrome } }
    /// Configures a custom titlebar for this window (`SharedWindowSpec::titlebar`).
    public func titlebar(_ titlebar: Titlebar) -> Self { with { $0.titlebar = titlebar } }
    /// Overrides sRGB vs linear blending for this window (`SharedWindowSpec::srgb_blend`).
    public func srgbBlend(_ enabled: Bool) -> Self { with { $0.srgbBlend = enabled } }
    /// Overrides font smoothing for this window (`SharedWindowSpec::font_smoothing`).
    public func fontSmoothing(_ mode: FontSmoothing) -> Self { with { $0.fontSmoothing = mode } }
    /// Sets the anchor kept fixed during programmatic resizes (`SharedWindowSpec::resize_anchor`).
    public func resizeAnchor(_ anchor: ResizeAnchor) -> Self { with { $0.resizeAnchor = anchor } }
    /// Locks the content aspect ratio during resizes (`SharedWindowSpec::aspect_ratio`).
    public func aspectRatio(_ ratio: (Float, Float)) -> Self { with { $0.aspectRatio = ratio } }
    /// Sizes the window's height to fit its root content (`SharedWindowSpec::fit_content_height`).
    public func fitContentHeight() -> Self { with { $0.fitsContentHeight = true } }
    /// Leaves foreground focus where it is when this window first opens (`SharedWindowSpec::open_inactive`).
    public func openInactive() -> Self { with { $0.opensInactive = true } }
    /// Closing this window hides it instead of dropping it, so `WindowHandle.open()` re-shows the
    /// same retained tree; it still never keeps the app running alone (`SharedWindowSpec::keep_running`).
    public func keepRunning() -> Self { with { $0.keepsRunning = true } }
    /// Per-frame poll for this window; returning `true` rebuilds every window sharing the state.
    public func poll(_ f: @escaping (inout State, Double, inout Tx) -> Bool) -> Self { with { $0.poll = f } }
    /// Handles keys the focused control in this window does not consume (`SharedWindowSpec::on_key`).
    public func onKey(_ f: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> Self { with { $0.onKey = f } }
    /// Intercepts keys before the focused control in this window (`SharedWindowSpec::on_key_capture`).
    public func onKeyCapture(_ f: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> Self { with { $0.onKeyCapture = f } }
    /// Runs on this window's focus transitions (`SharedWindowSpec::on_focus`).
    public func onFocus(_ f: @escaping (inout State, Bool, inout Tx) -> Void) -> Self { with { $0.onFocus = f } }
    /// Runs when modifier keys change while this window has focus (`SharedWindowSpec::on_mods`).
    public func onMods(_ f: @escaping (inout State, Mods, inout Tx) -> Void) -> Self { with { $0.onMods = f } }
    /// Runs when this window becomes visible or hidden (`SharedWindowSpec::on_visibility`).
    public func onVisibility(_ f: @escaping (inout State, Bool, inout Tx) -> Void) -> Self { with { $0.onVisibility = f } }
    /// Handles IME events for a custom editor in this window (`SharedWindowSpec::on_ime`).
    public func onIme(_ f: @escaping (inout State, Ime, inout Tx) -> Bool) -> Self { with { $0.onIme = f } }
    /// Intercepts user-initiated close requests on this window (`SharedWindowSpec::on_close_request`).
    public func onCloseRequest(_ f: @escaping (inout State, inout Tx) -> CloseResponse) -> Self { with { $0.onCloseRequest = f } }
    /// Runs when this window closes (`SharedWindowSpec::on_close`).
    public func onClose(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { with { $0.onClose = f } }
    /// Runs after native window creation; not called in headless runs (`SharedWindowSpec::on_created`).
    public func onCreated(_ f: @escaping (WindowHandle) -> Void) -> Self { with { $0.onCreated = f } }
    /// Runs after this window's first frame (`SharedWindowSpec::on_ready`).
    public func onReady(_ f: @escaping (WindowHandle) -> Void) -> Self { with { $0.onReady = f } }
}

// MARK: - SharedState (`runtime/shared_state.rs`)

/// App-level defaults shared secondary windows inherit from the primary window
/// (`SharedWindowDefaults`).
internal struct SharedWindowDefaults {
    var srgbBlend: Bool = true
    var fontSmoothing: FontSmoothing = .systemDefault
    var textDisplayPolicy: TextDisplayPolicy = .default
    var tabVisitsControls: Bool = false

    init() {}

    init<State>(runtime: Runtime<State>) {
        srgbBlend = runtime.srgbBlend
        fontSmoothing = runtime.fontSmoothing
        textDisplayPolicy = runtime.textDisplayPolicy
        tabVisitsControls = runtime.tabVisitsControls
    }
}

/// Single-threaded UI-thread owner of `State` shared across a primary window and its shared
/// secondary windows (`SharedState<S>`).
internal final class SharedState<State> {
    private(set) var state: State?
    private(set) var revision: UInt64 = 0
    private var peers: [SharedStatePeer<State>.Ref] = []
    private var nextPeerId: UInt64 = 1
    var defaults: SharedWindowDefaults?
    /// Secondary windows `Tx.openSharedWindow` / `AppHandle.openSharedWindow` queued for the host.
    private var pendingOpens: [AnyWindowSpec] = []

    /// A late-bound slot the primary window fills (`SharedState::empty`), or a populated one
    /// (`SharedState::new`).
    init(state: State? = nil) {
        self.state = state
    }

    /// Installs the initialized primary state (`SharedState::install`).
    func install(_ state: State) {
        self.state = state
    }

    var peerCount: Int { peers.count }

    /// Registers `runtime` as a window over this state (`SharedState::subscribe`).
    func subscribe(_ runtime: Runtime<State>, waker: Waker) -> SharedStatePeer<State> {
        let peer = SharedStatePeer(id: nextPeerId, shared: self, runtime: runtime, waker: waker, seen: revision)
        nextPeerId += 1
        peers.append(.init(peer))
        return peer
    }

    func unsubscribe(_ id: UInt64) {
        peers.removeAll { $0.id == id || $0.peer == nil }
    }

    /// Stores `state` from the window `origin`, bumps the revision and pushes it into every other
    /// window, marking them dirty and waking them (`SharedState::bump_and_wake_others`).
    func publish(_ state: State, from origin: SharedStatePeer<State>) {
        self.state = state
        revision &+= 1
        origin.seen = revision
        for ref in peers {
            guard let peer = ref.peer, peer.id != origin.id else { continue }
            if let runtime = peer.runtime {
                peer.applying = true
                runtime.state = state
                peer.applying = false
                runtime.markNeedsCommit()
            }
            peer.waker.wake()
        }
    }

    /// Queues a secondary window for the host to open at the end of the turn.
    func queueOpen(_ spec: AnyWindowSpec) {
        pendingOpens.append(spec)
    }

    var hasPendingOpens: Bool { !pendingOpens.isEmpty }

    func takePendingOpens() -> [AnyWindowSpec] {
        let out = pendingOpens
        pendingOpens.removeAll()
        return out
    }
}

/// One window's subscription to a `SharedState` (`PeerSubscription` + `SharedRuntime`'s revision).
internal final class SharedStatePeer<State> {
    struct Ref {
        let id: UInt64
        weak var peer: SharedStatePeer<State>?
        init(_ peer: SharedStatePeer<State>) {
            id = peer.id
            self.peer = peer
        }
    }

    let id: UInt64
    let shared: SharedState<State>
    weak var runtime: Runtime<State>?
    var waker: Waker
    var seen: UInt64
    /// True while the slot writes this window's `state`, so the write is not published back.
    var applying = false

    init(id: UInt64, shared: SharedState<State>, runtime: Runtime<State>, waker: Waker, seen: UInt64) {
        self.id = id
        self.shared = shared
        self.runtime = runtime
        self.waker = waker
        self.seen = seen
    }

    deinit {
        shared.unsubscribe(id)
    }
}

/// Late-bound `SharedState` slots keyed by the primary app's `AppShared` (`App.shared_state`).
internal enum SharedStateRegistry {
    private final class Entry {
        weak var owner: AnyObject?
        let slot: AnyObject
        init(owner: AnyObject, slot: AnyObject) {
            self.owner = owner
            self.slot = slot
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var entries: [ObjectIdentifier: Entry] = [:]
    nonisolated(unsafe) private static var sharedHandles: [ObjectIdentifier: Weak] = [:]

    private struct Weak {
        weak var handle: WindowHandle?
    }

    /// The slot for `owner`, created on first use (`get_or_insert_with(SharedState::empty)`).
    static func slot<State>(for owner: AppShared<State>) -> SharedState<State> {
        lock.withLock {
            let id = ObjectIdentifier(owner)
            if let entry = entries[id], entry.owner === owner, let slot = entry.slot as? SharedState<State> {
                return slot
            }
            entries = entries.filter { $0.value.owner != nil }
            let slot = SharedState<State>()
            entries[id] = Entry(owner: owner, slot: slot)
            return slot
        }
    }

    /// The slot for `owner` if a shared window declared one.
    static func existingSlot<State>(for owner: AppShared<State>?) -> SharedState<State>? {
        guard let owner else { return nil }
        return lock.withLock {
            guard let entry = entries[ObjectIdentifier(owner)], entry.owner === owner else { return nil }
            return entry.slot as? SharedState<State>
        }
    }

    static func markShared(_ handle: WindowHandle) {
        lock.withLock { sharedHandles[ObjectIdentifier(handle)] = Weak(handle: handle) }
    }

    static func isShared(_ handle: WindowHandle) -> Bool {
        lock.withLock { sharedHandles[ObjectIdentifier(handle)]?.handle === handle }
    }
}

// MARK: - Runtime sharing (`HostRuntime::Shared`, `SharedRuntime`)

extension Runtime {
    /// Joins `shared`: an empty slot takes this window's state, a filled one replaces it
    /// (`HostRuntime::from_owned_with_shared` / `shared_runtime_for_spec`).
    internal func linkSharedState(_ shared: SharedState<State>, waker: Waker) {
        if let existing = sharedStateLink as? SharedStatePeer<State>, existing.shared === shared { return }
        let peer = shared.subscribe(self, waker: waker)
        if let value = shared.state {
            peer.applying = true
            state = value
            peer.applying = false
            markNeedsCommit()
        } else {
            shared.install(state)
            if shared.defaults == nil { shared.defaults = SharedWindowDefaults(runtime: self) }
        }
        sharedStateLink = peer
    }

    /// Leaves the shared state (`PeerSubscription::drop`).
    internal func unlinkSharedState() {
        sharedStateLink = nil
    }

    /// The `SharedState` this window joined, if any.
    internal var sharedState: SharedState<State>? {
        (sharedStateLink as? SharedStatePeer<State>)?.shared
    }

    /// Another window changed the shared state since this window's last frame
    /// (`SharedRuntime::is_shared_stale`).
    internal var isSharedStale: Bool {
        guard let peer = sharedStateLink as? SharedStatePeer<State> else { return false }
        return peer.seen != peer.shared.revision
    }

    /// Called from `state`'s `didSet`: publishes this window's write to every window sharing it.
    internal func sharedStateDidChange() {
        guard let peer = sharedStateLink as? SharedStatePeer<State>, !peer.applying else { return }
        peer.shared.publish(state, from: peer)
    }

    /// A frame starts: catch up with the shared revision (`SharedRuntime::sync_shared_revision`).
    @discardableResult
    internal func syncSharedStateRevision() -> Bool {
        guard let peer = sharedStateLink as? SharedStatePeer<State>, peer.seen != peer.shared.revision else { return false }
        peer.seen = peer.shared.revision
        if let value = peer.shared.state {
            peer.applying = true
            state = value
            peer.applying = false
        }
        markNeedsCommit()
        return true
    }

    /// Promotes this window to shared state on demand and returns the slot
    /// (`HostRuntime::promote_to_shared`).
    internal func promoteToSharedState() -> SharedState<State> {
        if let shared = sharedState { return shared }
        let shared = SharedState<State>(state: state)
        shared.defaults = SharedWindowDefaults(runtime: self)
        linkSharedState(shared, waker: waker)
        return shared
    }

    /// Windows `Tx.openSharedWindow` / `AppHandle.openSharedWindow` queued over this window's state
    /// (`HostRuntime::take_pending_shared_windows`).
    internal var hasPendingSharedWindows: Bool { sharedState?.hasPendingOpens ?? false }

    internal func takePendingSharedWindows() -> [AnyWindowSpec] {
        sharedState?.takePendingOpens() ?? []
    }

    /// Joins the slot a shared window declared for `owner` (the primary app), if any.
    internal func linkPrimarySharedState(owner: AppShared<State>?, waker: Waker) {
        guard let slot = SharedStateRegistry.existingSlot(for: owner) else { return }
        linkSharedState(slot, waker: waker)
    }
}

/// A queued `Tx.openSharedWindow` the runtime that applies the `Tx` promotes and opens
/// (`SharedWindowRequest`).
internal protocol SharedWindowPromotion: AnyObject {
    func promote(from runtime: AnyObject)
}

private final class SharedWindowRequest<State>: SharedWindowPromotion {
    private var spec: SharedWindowSpec<State>?
    private let handle: WindowHandle

    init(spec: SharedWindowSpec<State>, handle: WindowHandle) {
        self.spec = spec
        self.handle = handle
    }

    func promote(from runtime: AnyObject) {
        guard let spec else { return }
        self.spec = nil
        guard let runtime = runtime as? Runtime<State> else {
            #if DEBUG
            FileHandle.standardError.write(Data("rune: Tx.openSharedWindow state type mismatch (expected \(State.self))\n".utf8))
            #endif
            return
        }
        let shared = runtime.promoteToSharedState()
        shared.queueOpen(AnyWindowSpec.sharedSecondary(spec, shared: shared, handle: handle))
    }
}

extension Runtime {
    /// `applyTx`: opens the windows a handler asked for with `Tx.openSharedWindow`.
    internal func applySharedWindowRequests(_ requests: Any?) {
        guard let requests = requests as? [any SharedWindowPromotion] else { return }
        for request in requests { request.promote(from: self) }
    }
}

extension Tx {
    internal static let sharedWindowRequestsKey = "sharedWindowRequests"

    /// Opens a secondary native window sharing this window's app state, with its own view,
    /// retained tree, focus, clocks, and accessibility tree (`Tx::open_shared_window`).
    ///
    /// The window starts at the end of the turn. Mutating the state in either window marks the
    /// other dirty and wakes it for the next frame. Closing the secondary window drops only that
    /// window, so the same key can be opened again later. Its key must differ from every open
    /// window's key.
    @discardableResult
    public mutating func openSharedWindow<State>(_ spec: SharedWindowSpec<State>) -> WindowHandle {
        let handle = WindowHandle(key: spec.key)
        var requests = runtimeActions[Self.sharedWindowRequestsKey] as? [any SharedWindowPromotion] ?? []
        requests.append(SharedWindowRequest(spec: spec, handle: handle))
        runtimeActions[Self.sharedWindowRequestsKey] = requests
        return handle
    }
}

extension App {
    /// Adds a secondary native window that renders and mutates this app's own state with a
    /// separate view function, retained tree, focus, clocks, and accessibility tree
    /// (`App::shared_window`).
    ///
    /// Mutating the state in either window (a handler, `poll`, or `AppHandle.update`) marks every
    /// window sharing it dirty and wakes it. Closing the secondary window drops only that window,
    /// so `Tx.openSharedWindow` / `AppHandle.openSharedWindow` can open it again; opt into
    /// hide-on-close with `SharedWindowSpec.keepRunning()`. It never keeps the app running alone.
    @discardableResult
    public mutating func sharedWindow(_ spec: SharedWindowSpec<State>) -> WindowHandle {
        let slot = SharedStateRegistry.slot(for: sharedHandle.shared)
        let handle = WindowHandle(key: spec.key)
        childWindows.append(AnyWindowSpec.sharedSecondary(spec, shared: slot, handle: handle))
        return handle
    }
}

extension AppHandle {
    /// Opens a secondary window sharing the app's state from any thread, at the primary window's
    /// next turn (`AppHandle::open_shared_window`).
    @discardableResult
    public func openSharedWindow(_ spec: SharedWindowSpec<State>) -> WindowHandle {
        let handle = WindowHandle(key: spec.key)
        let slot = SharedStateRegistry.slot(for: shared)
        slot.queueOpen(AnyWindowSpec.sharedSecondary(spec, shared: slot, handle: handle))
        shared.wake()
        return handle
    }
}

extension AnyWindowSpec {
    /// This window renders another window's shared state (`AnyWindowSpec::is_shared`).
    public var isShared: Bool { SharedStateRegistry.isShared(handle) }

    /// A secondary window over `shared` (`AnyWindowSpec::shared_secondary`): an `AppWindowSpec`
    /// whose state comes from the slot and whose runtime joins it, so every host opens it.
    internal static func sharedSecondary<State>(
        _ spec: SharedWindowSpec<State>,
        shared: SharedState<State>,
        handle: WindowHandle
    ) -> AnyWindowSpec {
        var appSpec = AppSpec<State>(
            title: spec.title,
            size: spec.size,
            minSize: spec.minSize,
            srgbBlend: spec.srgbBlend ?? shared.defaults?.srgbBlend ?? true,
            state: {
                guard let state = shared.state else {
                    preconditionFailure("shared app state is not initialized: open the primary window first")
                }
                return state
            }(),
            poll: spec.poll,
            onKey: spec.onKey,
            view: spec.view
        )
        appSpec.sceneOrder = []
        var window = AppWindowSpec<State>(key: spec.key, app: appSpec)
        window.options = spec.options
        window.macosWindow = spec.macosWindow
        window.chrome = spec.chrome
        window.titlebar = spec.titlebar
        window.fitContentHeight = spec.fitsContentHeight
        window.openInactive = spec.opensInactive
        window.keepRunning = spec.keepsRunning
        window.resizeAnchorValue = spec.resizeAnchor
        window.onCloseRequest = spec.onCloseRequest
        window.onCreated = spec.onCreated
        window.onReady = spec.onReady
        let onClose = spec.onClose
        window.configureRuntime = { object in
            guard let runtime = object as? Runtime<State> else { return }
            Self.configureShared(runtime, spec: spec, shared: shared, onClose: onClose)
        }
        SharedStateRegistry.markShared(handle)
        // Not `secondary`: closing a shared window drops it (`keep_running: spec.keep_running`)
        // rather than hiding it as an `App.window` child does.
        return AnyWindowSpec(window, handle: handle, secondary: false)
    }

    private static func configureShared<State>(
        _ runtime: Runtime<State>,
        spec: SharedWindowSpec<State>,
        shared: SharedState<State>,
        onClose: ((inout State, inout Tx) -> Void)?
    ) {
        // Settings the primary window had when it joined (`SharedWindowDefaults`), unless overridden.
        runtime.srgbBlend = spec.srgbBlend ?? shared.defaults?.srgbBlend ?? runtime.srgbBlend
        if let fontSmoothing = spec.fontSmoothing ?? shared.defaults?.fontSmoothing {
            runtime.fontSmoothing = fontSmoothing
        }
        if let defaults = shared.defaults {
            runtime.textDisplayPolicy = defaults.textDisplayPolicy
            runtime.tabVisitsControls = defaults.tabVisitsControls
        }
        if let onKeyCapture = spec.onKeyCapture { runtime.onKeyCapture = onKeyCapture }
        if let onFocus = spec.onFocus { runtime.onFocus = onFocus }
        if let onMods = spec.onMods { runtime.onModifiers = onMods }
        if let onVisibility = spec.onVisibility { runtime.onVisibility = onVisibility }
        if let onIme = spec.onIme { runtime.onIme = onIme }
        if let onClose {
            runtime.onClose = { state, tx in
                onClose(&state, &tx)
                return true
            }
        }
        runtime.linkSharedState(shared, waker: runtime.waker)
    }
}
