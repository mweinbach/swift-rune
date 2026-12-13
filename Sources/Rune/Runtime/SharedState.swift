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
    public internal(set) var mediaKeysEnabled: Bool = false
    public internal(set) var keyboardDispatch: KeyboardDispatch = .default
    public internal(set) var pointerDispatch: PointerDispatch = .default
    internal var onKeyCapture: ((inout State, KeyEvent, inout Tx) -> Bool)?
    internal var onFocus: ((inout State, Bool, inout Tx) -> Void)?
    internal var onMods: ((inout State, Mods, inout Tx) -> Void)?
    internal var onVisibility: ((inout State, Bool, inout Tx) -> Void)?
    internal var onNetworkChange: NetworkChangeHandler<State>?
    internal var onClockChange: ClockChangeHandler<State>?
    internal var onURLChange: UrlChangeHandler<State>?
    internal var confirmLeaveEnabled = false
    internal var onBackGesture: BackGestureHandler<State>?
    internal var onMagicTap: MagicTapHandler<State>?
    internal var onIme: ((inout State, Ime, inout Tx) -> Bool)?
    internal var onCloseRequest: ((inout State, inout Tx) -> CloseResponse)?
    internal var onClose: ((inout State, inout Tx) -> Void)?
    internal var onOpenFailed: ((inout State, String, inout Tx) -> Void)?
    public internal(set) var options: WindowOptions = WindowOptions()
    public internal(set) var macosWindow: MacWindowOptions = MacWindowOptions()
    public internal(set) var chrome: Chrome = .default
    public internal(set) var titlebar: Titlebar? = nil
    public internal(set) var srgbBlend: Bool? = nil
    public internal(set) var gpuLossPolicy: GpuLossPolicy?
    public internal(set) var prewarmShaderSpecs: [ShaderSpec]?
    public internal(set) var wideColorDepth: WideColorDepth = .float16
    public internal(set) var systemChrome = SystemChrome()
    public internal(set) var fontSmoothing: FontSmoothing? = nil
    public internal(set) var resizeAnchor: ResizeAnchor {
        get { options.resizeAnchor }
        set { options.resizeAnchor = newValue }
    }
    public internal(set) var aspectRatio: (Float, Float)? {
        get { sanitizeAspectRatio(options.aspectRatio) }
        set { options.aspectRatio = sanitizeAspectRatio(newValue) }
    }
    public internal(set) var fitsContentHeight: Bool = false
    public internal(set) var opensInactive: Bool = false
    public internal(set) var keepsRunning: Bool = false
    internal var onCreated: ((WindowHandle) -> Void)?
    internal var onReady: ((WindowHandle) -> Void)?
    internal var inWindowPopupMenusEnabled = false
    internal var onPopupMenu: ((inout State, PopupMenuRequest, inout Tx) -> Void)?
    internal var onFieldMenu: ((inout State, FieldMenuRequest, inout Tx) -> Void)?
    internal var onKeyUpCapture: ((inout State, KeyEvent, inout Tx) -> Bool)?
    internal var onWindowEvent: WindowEventHandler<State>?
    internal var pointerMap: PointerMap<State>?
    internal var initialKeymap: Keymap?
    internal var onEdrHeadroom: EdrHeadroomHandler<State>?
    internal var onActiveTrim: ((inout State, inout Tx) -> Bool)?
    internal var onPlacement: ((inout State, WindowPlacement, inout Tx) -> Bool)?
    internal var onWindowGeometryUpdate: ((inout State, WindowGeometry, inout Tx) -> Bool)?
    internal var onQuitRequestWithReason: ((inout State, QuitReason, inout Tx) -> QuitResponse)?
    internal var onQuitCleanupHook: QuitCleanupHook<State>?
    internal var keepVisibleDuringQuitCleanupEnabled = false
    internal var onFrameEncoded: ((FrameEncoded) -> Void)?
    internal var onFramePresented: ((FramePresented) -> Void)?
    internal var onFrameDrawn: ((Runtime<State>) -> Void)?
    internal var onFrameStage: ((FrameStageEvent) -> Void)?
    internal var onFrameStageGate: FrameGate?
    internal var onFrameObservationGate: FrameGate?
    internal var onFrameObservation: ((FrameObservation) -> Void)?
    internal var onFrameLanded: ((inout State, FrameLanded, inout Tx) -> Void)?
    internal var compositor: AnyCompositor<State>?
    public internal(set) var placementConfig = AppWindowPlacementConfig()
    public internal(set) var openAs: OpenAs = .normal
    public internal(set) var windowsWindow: WindowsWindowOptions = .default
    public internal(set) var transient = TransientSpec()
    public internal(set) var resizeEdges: ResizeEdges = .auto
    public internal(set) var resizeSync: ResizeSync = .default
    public internal(set) var colorScheme: ColorScheme = .default
    public internal(set) var windowBackdrop: WindowBackdrop = .default
    public internal(set) var vsync: Bool?
    public internal(set) var ambientFps: Float?
    public internal(set) var unfocusedFps: Float?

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
            $0.options = options.inheritingWindowConstraints(from: $0.options)
            $0.macosWindow = MacWindowOptions()
            $0.windowsWindow = .default
            $0.placementConfig.physicalPosition = options.position
            $0.placementConfig.overrideFromOptions(position: options.position)
        }
    }
    @_disfavoredOverload
    public func options(_ options: ConfiguredWindowOptions) -> Self { configuredOptions(options) }

    /// Sets portable plus platform-specific window creation options (`SharedWindowSpec::configured_options`).
    public func configuredOptions(_ options: ConfiguredWindowOptions) -> Self {
        with {
            $0.options = options.options.inheritingWindowConstraints(from: $0.options)
            $0.macosWindow = options.native
            $0.windowsWindow = options.windows
            $0.transient.merge(from: options.transient)
            if let edges = options.resizeEdgesOverride { $0.resizeEdges = edges }
            $0.placementConfig.physicalPosition = options.options.position
            $0.placementConfig.overrideFromOptions(position: options.options.position)
        }
    }
    public func macosWindow(_ options: MacWindowOptions) -> Self { with { $0.macosWindow = options } }
    public func windowsWindow(_ options: WindowsWindowOptions) -> Self { with { $0.windowsWindow = options } }
    public func resizeEdges(_ edges: ResizeEdges) -> Self { with { $0.resizeEdges = edges } }
    public func resizeSync(_ mode: ResizeSync) -> Self { with { $0.resizeSync = mode } }
    public func transientFor(_ parent: TransientParent) -> Self { with { $0.transient.parent = parent } }
    public func transientFor(_ parent: WindowHandle) -> Self { transientFor(.window(parent)) }
    public func modal(_ enabled: Bool) -> Self { with { $0.transient.modal = enabled } }
    public func colorScheme(_ scheme: ColorScheme) -> Self { with { $0.colorScheme = scheme } }
    public func windowBackdrop(_ backdrop: WindowBackdrop) -> Self { with { $0.windowBackdrop = backdrop } }
    public func vsync(_ enabled: Bool) -> Self { with { $0.vsync = enabled } }
    public func ambientFps(_ fps: Float) -> Self { with { $0.ambientFps = fps } }
    public func unfocusedFps(_ fps: Float) -> Self { with { $0.unfocusedFps = fps } }

    public func logicalPosition(_ position: (Double, Double)) -> Self {
        with {
            $0.options.position = nil
            $0.placementConfig.setLogicalPosition(position)
        }
    }

    public func centered() -> Self {
        with {
            $0.options.position = nil
            $0.placementConfig.setCentered()
        }
    }

    public func windowPlacement(_ placement: WindowPlacement) -> Self {
        with {
            $0.options.position = nil
            let size = placement.restore?.1 ?? placement.contentSize
            if size.0 > 0 && size.1 > 0 { $0.options.physicalSize = nil }
            $0.placementConfig.physicalPosition = nil
            $0.placementConfig.setWindowPlacement(placement)
            $0.openAs = OpenAs.normal.maximized(placement.maximized).fullScreen(placement.fullScreen)
        }
    }

    public func onPlacement(_ f: @escaping (inout State, WindowPlacement, inout Tx) -> Bool) -> Self {
        with { $0.onPlacement = f }
    }

    public func onWindowGeometry(_ f: @escaping (inout State, WindowGeometry, inout Tx) -> Bool) -> Self {
        with { $0.onWindowGeometryUpdate = f }
    }
    /// Configures this window's frame chrome, like `App.chrome` (`SharedWindowSpec::chrome`).
    public func chrome(_ chrome: Chrome) -> Self { with { $0.chrome = chrome } }
    /// Configures a custom titlebar for this window (`SharedWindowSpec::titlebar`).
    public func titlebar(_ titlebar: Titlebar) -> Self { with { $0.titlebar = titlebar } }
    /// Overrides sRGB vs linear blending for this window (`SharedWindowSpec::srgb_blend`).
    public func srgbBlend(_ enabled: Bool) -> Self { with { $0.srgbBlend = enabled } }
    public func gpuLossPolicy(_ policy: GpuLossPolicy) -> Self { with { $0.gpuLossPolicy = policy } }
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
    public func mediaKeys(_ enabled: Bool = true) -> Self { with { $0.mediaKeysEnabled = enabled } }
    public func keyboardDispatch(_ mode: KeyboardDispatch) -> Self { with { $0.keyboardDispatch = mode } }
    public func pointerDispatch(_ mode: PointerDispatch) -> Self { with { $0.pointerDispatch = mode } }
    public func onKeyCapture(_ f: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> Self { with { $0.onKeyCapture = f } }
    public func onWindowEvent(_ f: @escaping WindowEventHandler<State>) -> Self {
        with { $0.onWindowEvent = f }
    }

    /// Convert logical window points to view coordinates for pointer, wheel,
    /// and touch input. Return nil outside the presented surface. The map
    /// replaces the normal zoom conversion for positions, not wheel deltas.
    public func mapPointer(_ transform: @escaping PointerMap<State>) -> Self {
        with { $0.pointerMap = transform }
    }

    /// Runs on a headroom change immediately before the next native frame.
    public func onEdrHeadroom(_ f: @escaping EdrHeadroomHandler<State>) -> Self {
        with { $0.onEdrHeadroom = f }
    }
    public func inWindowPopupMenus(_ enabled: Bool = true) -> Self {
        with { $0.inWindowPopupMenusEnabled = enabled }
    }

    public func onPopupMenu(_ f: @escaping (inout State, PopupMenuRequest, inout Tx) -> Void) -> Self {
        with { $0.onPopupMenu = f }
    }

    public func onFieldMenu(_ f: @escaping (inout State, FieldMenuRequest, inout Tx) -> Void) -> Self {
        with { $0.onFieldMenu = f }
    }

    public func onKeyUpCapture(_ f: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> Self {
        with { $0.onKeyUpCapture = f }
    }
    public func onActiveTrim(_ f: @escaping (inout State, inout Tx) -> Bool) -> Self {
        with { $0.onActiveTrim = f }
    }
    public func clearOnActiveTrim() -> Self { with { $0.onActiveTrim = nil } }
    public func onQuitRequestWithReason(_ f: @escaping (inout State, QuitReason, inout Tx) -> QuitResponse) -> Self {
        with { $0.onQuitRequestWithReason = f }
    }
    public func onQuitCleanup(_ timeout: Duration, _ body: @escaping (inout State, QuitCleanup, inout Tx) -> Void) -> Self {
        with { $0.onQuitCleanupHook = QuitCleanupHook(timeout: max(.zero, timeout), f: body) }
    }
    public func keepVisibleDuringQuitCleanup(_ keep: Bool = true) -> Self {
        with { $0.keepVisibleDuringQuitCleanupEnabled = keep }
    }
    public func onFrameEncoded(_ f: @escaping (FrameEncoded) -> Void) -> Self { with { $0.onFrameEncoded = f } }
    public func onFramePresented(_ f: @escaping (FramePresented) -> Void) -> Self { with { $0.onFramePresented = f } }
    public func onFrameDrawn(_ f: @escaping (Runtime<State>) -> Void) -> Self { with { $0.onFrameDrawn = f } }
    public func onFrameStage(_ f: @escaping (FrameStageEvent) -> Void) -> Self {
        with {
            $0.onFrameStage = f
            $0.onFrameStageGate = nil
        }
    }

    /// Emit stage callbacks only for turns beginning with the gate enabled.
    public func onFrameStageWhen(_ gate: FrameGate, _ body: @escaping (FrameStageEvent) -> Void) -> Self {
        var copy = self
        copy.onFrameStage = body
        copy.onFrameStageGate = gate
        return copy
    }

    public func onFrameObservationWhen(_ gate: FrameGate, _ body: @escaping (FrameObservation) -> Void) -> Self {
        var copy = self
        copy.onFrameObservation = body
        copy.onFrameObservationGate = gate
        return copy
    }

    public func onFrameLanded(_ body: @escaping (inout State, FrameLanded, inout Tx) -> Void) -> Self {
        var copy = self
        copy.onFrameLanded = body
        return copy
    }

    public func compositor<C: Compositor>(_ compositor: C) -> Self where C.State == State {
        with { $0.compositor = AnyCompositor(compositor) }
    }

    /// Runs on this window's focus transitions (`SharedWindowSpec::on_focus`).
    public func onFocus(_ f: @escaping (inout State, Bool, inout Tx) -> Void) -> Self { with { $0.onFocus = f } }
    /// Runs when modifier keys change while this window has focus (`SharedWindowSpec::on_mods`).
    public func onMods(_ f: @escaping (inout State, Mods, inout Tx) -> Void) -> Self { with { $0.onMods = f } }
    /// Runs when this window becomes visible or hidden (`SharedWindowSpec::on_visibility`).
    public func onVisibility(_ f: @escaping (inout State, Bool, inout Tx) -> Void) -> Self { with { $0.onVisibility = f } }
    public func onURLChange(_ f: @escaping UrlChangeHandler<State>) -> Self { with { $0.onURLChange = f } }
    public func onUrlChange(_ f: @escaping UrlChangeHandler<State>) -> Self { onURLChange(f) }
    public func confirmLeave(_ enabled: Bool) -> Self { with { $0.confirmLeaveEnabled = enabled } }
    public func onNetworkChange(_ f: @escaping NetworkChangeHandler<State>) -> Self { with { $0.onNetworkChange = f } }
    public func onClockChange(_ f: @escaping ClockChangeHandler<State>) -> Self { with { $0.onClockChange = f } }
    public func onBackGesture(_ f: @escaping BackGestureHandler<State>) -> Self { with { $0.onBackGesture = f } }
    public func onMagicTap(_ f: @escaping MagicTapHandler<State>) -> Self { with { $0.onMagicTap = f } }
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
    var settings = SharedWindowSettings()
    var wheelGlide = true
    var wheelCurve: WheelCurve = .chromium
    var revealFps: Float = 0
    var wheelLine: Float?
    var trackpadMomentum: Bool?
    var emojiFamily: String?
    var recoverPanics = false
    var capturePanicLocation = false
    var srgbBlend: Bool = true
    var maxNativeMaterials: Int = MAX_NATIVE_MATERIALS
    var gpuLossPolicy: GpuLossPolicy = .default
    var fontSmoothing: FontSmoothing = .systemDefault
    var textDisplayPolicy: TextDisplayPolicy = .default
    var tabVisitsControls: Bool = false

    init() {}

    init<State>(runtime: Runtime<State>) {
        settings = runtime.sharedWindowSettings
        settings.familyFeatures = runtime.textSystem.familyFeaturesMap
        wheelGlide = runtime.wheelGlide
        wheelCurve = runtime.wheelCurve
        revealFps = runtime.revealFps
        wheelLine = runtime.wheelLine
        trackpadMomentum = runtime.trackpadMomentum
        emojiFamily = runtime.emojiFamily
        recoverPanics = runtime.panicRecovery.enabled
        capturePanicLocation = runtime.panicRecovery.captureLocation
        srgbBlend = runtime.srgbBlend
        maxNativeMaterials = runtime.maxNativeMaterials
        gpuLossPolicy = runtime.gpuLossPolicy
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
    private var startupOverrides: [SharedWindowOverrides<State>] = []
    var defaults: SharedWindowDefaults? {
        didSet {
            guard let defaults else { return }
            startupOverrides.removeAll { $0.entry == nil }
            for child in startupOverrides { child.apply(defaults) }
        }
    }

    func inheritSettings(_ entry: TypedHostedWindowEntry<State>, from spec: SharedWindowSpec<State>) {
        let child = SharedWindowOverrides(entry, spec)
        if state == nil { startupOverrides.append(child) }
        if let defaults { child.apply(defaults) }
    }
    var turnHooks: WindowTurnHooks<State>?
    /// Secondary windows `Tx.openSharedWindow` / `AppHandle.openSharedWindow` queued for the host.
    private let openLock = NSLock()
    private var handleOpens: [(SharedWindowSpec<State>, WindowHandle)] = []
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
        // A model can contain its own AppHandle. Break that cycle once the last
        // window is gone, so a subsequent launch initializes a fresh model.
        if peers.isEmpty {
            state = nil
            defaults = nil
            turnHooks = nil
        }
    }

    /// Always share the underlying app value. A transaction can defer waking
    /// peers until its handler has declared the scope of its changes.
    func publish(_ state: State, from origin: SharedStatePeer<State>, notify: Bool = true) {
        self.state = state
        for ref in peers {
            guard let peer = ref.peer, peer.id != origin.id else { continue }
            if let runtime = peer.runtime {
                peer.applying = true
                runtime.state = state
                peer.applying = false
            }
        }
        if notify { notifyOthers(from: origin) }
    }

    func notifyOthers(from origin: SharedStatePeer<State>) {
        revision &+= 1
        origin.seen = revision
        for ref in peers {
            guard let peer = ref.peer, peer.id != origin.id else { continue }
            if let runtime = peer.runtime, runtime.webRedraw != nil {
                if !runtime.syncSharedStateRevision() { continue }
            } else {
                peer.runtime?.markNeedsCommit()
            }
            peer.waker.wake()
        }
    }

    /// Queues a secondary window for the host to open at the end of the turn.
    func queueOpen(_ spec: AnyWindowSpec) {
        openLock.withLock { pendingOpens.append(spec) }
    }

    // A worker can request a window even before the primary state exists.
    // Delay construction of its host and access to defaults until the UI turn.
    func queueOpen(_ spec: SharedWindowSpec<State>, handle: WindowHandle) {
        openLock.withLock { handleOpens.append((spec, handle)) }
    }

    /// AppHandle requests may be queued before the parent has a model.
    /// Close them directly, without constructing a secondary from that state.
    func closeHandleOpens() {
        let dropped = openLock.withLock {
            defer { handleOpens = [] }
            return handleOpens
        }
        for (_, handle) in dropped { handle.markClosed("parent window is closed") }
    }

    var hasPendingOpens: Bool {
        openLock.withLock { !handleOpens.isEmpty || !pendingOpens.isEmpty }
    }

    func takePendingOpens() -> [AnyWindowSpec] {
        let (handles, pending) = openLock.withLock {
            defer { handleOpens = []; pendingOpens = [] }
            return (handleOpens, pendingOpens)
        }
        guard !handles.isEmpty else { return pending }
        return handles.map { AnyWindowSpec.sharedSecondary($0.0, shared: self, handle: $0.1) } + pending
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
    var localWrite = false
    var borrowed = false
    weak var currentMutation: SharedMutation<State>?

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
    private static let lock = NSLock()
    nonisolated(unsafe) private static var sharedHandles: [ObjectIdentifier: Weak] = [:]

    private struct Weak {
        weak var handle: WindowHandle?
    }

    static func slot<State>(for owner: AppShared<State>) -> SharedState<State> {
        owner.sharedWindowSlot(create: true)!
    }

    static func existingSlot<State>(for owner: AppShared<State>?) -> SharedState<State>? {
        owner?.sharedWindowSlot(create: false)
    }

    static func markShared(_ handle: WindowHandle) {
        lock.withLock {
            if sharedHandles.count > 128 { sharedHandles = sharedHandles.filter { $0.value.handle != nil } }
            sharedHandles[ObjectIdentifier(handle)] = Weak(handle: handle)
        }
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
        if shared.peerCount == 1 {
            shared.turnHooks = turnHooks
        } else {
            turnHooks = shared.turnHooks
        }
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
        guard !runningTurnHook,
              let peer = sharedStateLink as? SharedStatePeer<State>, !peer.applying else { return }
        let mutation = peer.currentMutation
        if !peer.localWrite { mutation?.wroteState = true }
        let notify = mutation == nil && !peer.localWrite
        // A caller borrowing a runtime may assign to state directly,
        // outside an update or input transaction. Keep the current tree
        // readable, then rebuild it for that window on its next frame.
        if notify && peer.borrowed && turnDepth == 0 { markNeedsCommit() }
        if turnDepth > 0 {
            turnNeedsNotification = turnNeedsNotification || notify
        } else {
            peer.shared.publish(state, from: peer, notify: notify)
        }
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
        if webSharedUpdateUnchanged() { return false }
        markNeedsCommit()
        return true
    }

    /// Promotes this window to shared state on demand and returns the slot
    /// (`HostRuntime::promote_to_shared`).
    internal func promoteToSharedState() -> SharedState<State> {
        if let shared = sharedState { return shared }
        if let owner = sharedWindowOwner ?? headlessLifecycle?.owner {
            let shared = SharedStateRegistry.slot(for: owner)
            linkSharedState(shared, waker: waker)
            return shared
        }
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
        sharedWindowOwner = owner
        guard let slot = SharedStateRegistry.existingSlot(for: owner) else { return }
        linkSharedState(slot, waker: waker)
    }
}

/// Native hosts erase the state type, so resolve late AppHandle requests
/// on the UI thread before reading the shared window queue.
protocol SharedWindowSource: AnyObject {
    func takeNativeSharedWindows() -> [AnyWindowSpec]
}

extension Runtime: SharedWindowSource {
    func takeNativeSharedWindows() -> [AnyWindowSpec] {
        if sharedState == nil, let owner = sharedWindowOwner {
            linkPrimarySharedState(owner: owner, waker: waker)
        }
        return takePendingSharedWindows()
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
        runtime.waker.wake()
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
        shared.queueSharedWindow(spec, handle: handle)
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
            onClockChange: spec.onClockChange,
            onKey: spec.onKey,
            view: spec.view
        )
        appSpec.sceneOrder = []
        appSpec.maxNativeMaterials = shared.defaults?.maxNativeMaterials ?? MAX_NATIVE_MATERIALS
        appSpec.gpuLossPolicy = spec.gpuLossPolicy ?? shared.defaults?.gpuLossPolicy ?? .default
        var window = AppWindowSpec<State>(key: spec.key, app: appSpec)
        window.options = spec.options
        window.macosWindow = spec.macosWindow
        window.windowsWindow = spec.windowsWindow
        window.transient = spec.transient
        window.resizeEdgesValue = spec.resizeEdges
        window.resizeSync = spec.resizeSync
        window.placementConfig = spec.placementConfig
        window.openAs = spec.openAs
        window.colorScheme = spec.colorScheme
        window.windowBackdrop = spec.windowBackdrop
        if let ratio = spec.aspectRatio { window = window.aspectRatio(ratio.0, ratio.1) }
        if let vsync = spec.vsync { window.vsync = vsync }
        window.ambientFpsValue = spec.ambientFps
        window.unfocusedFpsValue = spec.unfocusedFps
        window.wideColorDepth = spec.wideColorDepth
        window.systemChrome = spec.systemChrome
        window.appSpec.systemChrome = spec.systemChrome
        window.prewarmShaderSpecs = spec.prewarmShaderSpecs ?? shared.defaults?.settings.prewarmShaders ?? []
        window.onPlacement = spec.onPlacement
        window.onWindowGeometryUpdate = spec.onWindowGeometryUpdate
        window.onWindowEvent = spec.onWindowEvent
        window.pointerMap = spec.pointerMap
        window.mediaKeys = spec.mediaKeysEnabled
        window.keyboardDispatch = spec.keyboardDispatch
        window.pointerDispatch = spec.pointerDispatch
        window.onPopupMenu = spec.onPopupMenu
        window.onFieldMenu = spec.onFieldMenu
        window.inWindowPopupMenusEnabled = spec.inWindowPopupMenusEnabled
        window.initialKeymap = spec.initialKeymap
        window.onEdrHeadroom = spec.onEdrHeadroom
        window.onActiveTrim = spec.onActiveTrim
        window.onQuitRequestWithReason = spec.onQuitRequestWithReason
        window.onQuitCleanupHook = spec.onQuitCleanupHook
        window.keepVisibleDuringQuitCleanupEnabled = spec.keepVisibleDuringQuitCleanupEnabled
        window.onFrameEncoded = spec.onFrameEncoded
        window.onFramePresented = spec.onFramePresented
        window.onFrameDrawn = spec.onFrameDrawn
        window.onFrameStage = spec.onFrameStage
        window.onFrameStageGate = spec.onFrameStageGate
        window.onFrameObservationGate = spec.onFrameObservationGate
        window.onFrameObservation = spec.onFrameObservation
        window.onFrameLanded = spec.onFrameLanded
        window.compositor = spec.compositor
        window.chrome = spec.chrome
        window.titlebar = spec.titlebar
        window.fitContentHeight = spec.fitsContentHeight
        window.openInactive = spec.opensInactive
        window.keepRunning = spec.keepsRunning
        window.onCloseRequest = spec.onCloseRequest
        window.onCreated = spec.onCreated
        window.onReady = spec.onReady
        window.onOpenFailed = spec.onOpenFailed
        if let onClose = spec.onClose {
            window.onClose = { state, tx in onClose(&state, &tx); return true }
        }
        let onClose = spec.onClose
        window.configureRuntime = { object in
            guard let runtime = object as? Runtime<State> else { return }
            Self.configureShared(runtime, spec: spec, shared: shared, onClose: onClose)
        }
        SharedStateRegistry.markShared(handle)
        // Not `secondary`: closing a shared window drops it (`keep_running: spec.keep_running`)
        // rather than hiding it as an `App.window` child does.
        let erased = AnyWindowSpec(window, handle: handle, secondary: false)
        if let entry = erased.nativeHostEntry as? TypedHostedWindowEntry<State> {
            shared.inheritSettings(entry, from: spec)
        }
        return erased
    }

    private static func configureShared<State>(
        _ runtime: Runtime<State>,
        spec: SharedWindowSpec<State>,
        shared: SharedState<State>,
        onClose: ((inout State, inout Tx) -> Void)?
    ) {
        // Settings the primary window had when it joined (`SharedWindowDefaults`), unless overridden.
        runtime.srgbBlend = spec.srgbBlend ?? shared.defaults?.srgbBlend ?? runtime.srgbBlend
        runtime.gpuLossPolicy = spec.gpuLossPolicy ?? shared.defaults?.gpuLossPolicy ?? runtime.gpuLossPolicy
        if let defaults = shared.defaults { runtime.setMaxNativeMaterials(defaults.maxNativeMaterials) }
        if let fontSmoothing = spec.fontSmoothing ?? shared.defaults?.fontSmoothing {
            runtime.fontSmoothing = fontSmoothing
        }
        if let defaults = shared.defaults {
            runtime.textDisplayPolicy = defaults.textDisplayPolicy
            runtime.tabVisitsControls = defaults.tabVisitsControls
            runtime.setWheelGlide(defaults.wheelGlide)
            runtime.setWheelLine(defaults.wheelLine)
            runtime.setWheelCurve(defaults.wheelCurve)
            runtime.setRevealFps(defaults.revealFps)
            if let momentum = defaults.trackpadMomentum { runtime.setTrackpadMomentum(momentum) }
            if let family = defaults.emojiFamily { runtime.setEmojiFamily(family) }
            runtime.configureFamilyFeatures(defaults.settings.familyFeatures)
            if let sans = defaults.settings.families.first {
                runtime.setFontFamilies(sans, defaults.settings.families.dropFirst().first ?? runtime.fontFamilies.mono)
            }
            runtime.capturePanicLocation(defaults.capturePanicLocation)
            if defaults.recoverPanics { runtime.recoverPanics(true) }
        }
        runtime.setMediaKeys(spec.mediaKeysEnabled)
        if let onKeyCapture = spec.onKeyCapture { runtime.onKeyCapture = onKeyCapture }
        runtime.onKeyUpCapture = spec.onKeyUpCapture
        runtime.onWindowEvent = spec.onWindowEvent
        runtime.installPointerMap(spec.pointerMap)
        runtime.onPopupMenu = spec.onPopupMenu
        runtime.setConfiguredFieldMenu(spec.onFieldMenu)
        runtime.setInWindowPopupMenus(spec.inWindowPopupMenusEnabled)
        if let keymap = spec.initialKeymap { runtime.setKeymap(keymap) }
        runtime.onEdrHeadroom = spec.onEdrHeadroom
        runtime.onActiveTrim = spec.onActiveTrim
        if let onFocus = spec.onFocus { runtime.onFocus = onFocus }
        if let onMods = spec.onMods { runtime.onModifiers = onMods }
        if let onVisibility = spec.onVisibility { runtime.onVisibility = onVisibility }
        if let hook = spec.onNetworkChange { runtime.onNetworkChange = hook }
        if let hook = spec.onClockChange { runtime.setOnClockChange(hook) }
        if let hook = spec.onURLChange { runtime.onURLChange = hook }
        runtime.webPage.confirmLeave = spec.confirmLeaveEnabled
        if let hook = spec.onBackGesture { runtime.onBackGesture = hook }
        if let hook = spec.onMagicTap { runtime.onMagicTap = hook }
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
