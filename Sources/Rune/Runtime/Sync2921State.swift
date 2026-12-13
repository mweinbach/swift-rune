import Foundation
import RuneMotion

// MARK: - Pointer Lock State Machine (`crates/rune/src/runtime/input/pointer_lock.rs`)

/// Host grab/ungrab instruction emitted by `Runtime.takePointerLockEffect()`.
public enum PointerLockEffect: Sendable, Equatable {
    case grab
    case ungrab
}

/// Phase of declarative pointer lock (`El.pointerLock`).
public enum PointerLockPhase: Sendable, Equatable {
    case off
    case waiting
    case pending
    case locked
}

/// Events driving `PointerLockMachine`.
public enum PointerLockEvent: Sendable, Equatable {
    case asked(Bool)
    case pressed
    case granted
    case released
    case platformReleased
}

/// Unified state machine for declarative `El.pointerLock` and programmatic per-window `PointerMode`
/// (`crates/rune/src/runtime/input/pointer_lock.rs`, `#2924`).
public struct PointerLockMachine: Sendable, Equatable {
    public private(set) var phase: PointerLockPhase = .off
    public var supported: Bool = true
    /// Desktop hosts grant immediately on press; async hosts (web) enter `.pending` until `granted`.
    public var asyncGrant: Bool = false
    private var pendingEffect: PointerLockEffect? = nil
    public private(set) var programmatic: ProgrammaticPointerState = .free
    public private(set) var windowFocused: Bool = true
    internal var rawBuffer: RawPointerInputBuffer? = nil

    public init(supported: Bool = true, asyncGrant: Bool = false) {
        self.supported = supported
        self.asyncGrant = asyncGrant
    }

    public static func == (lhs: PointerLockMachine, rhs: PointerLockMachine) -> Bool {
        lhs.phase == rhs.phase
            && lhs.supported == rhs.supported
            && lhs.asyncGrant == rhs.asyncGrant
            && lhs.pendingEffect == rhs.pendingEffect
            && lhs.programmatic == rhs.programmatic
            && lhs.windowFocused == rhs.windowFocused
    }

    public var policy: PointerLockPolicy {
        if !supported { return .unsupported }
        return asyncGrant ? .async : .immediate
    }

    public var isLocked: Bool { phase == .locked }
    public var isOff: Bool { phase == .off }
    public var isPending: Bool { phase == .pending }
    public var supportsProgrammatic: Bool { supported && !asyncGrant }
    public var requestedMode: PointerMode { programmatic.requested }
    public var appliedMode: PointerMode { programmatic.applied }
    public var isProgrammaticTaken: Bool { appliedMode.isTaken }

    /// Whether programmatic `.locked` mode is actively holding a grab (including X11 fallback to `.confined`).
    public var divertsPointerInput: Bool {
        appliedMode.grab != .none && requestedMode.grab == .locked
    }

    /// Whether the OS cursor should be hidden by either declarative lock or programmatic mode.
    public var hidesCursor: Bool {
        isLocked || appliedMode.hidden
    }

    /// Whether this window wants raw relative pointer motion deltas.
    public var wantsRawMotion: Bool {
        isLocked || isProgrammaticTaken
    }

    /// Sets the host grant policy; returns `true` when visible state (`isLocked` or `appliedMode`) flipped.
    @discardableResult
    public mutating func setPolicy(_ newPolicy: PointerLockPolicy) -> Bool {
        var flipped = false
        switch newPolicy {
        case .unsupported:
            flipped = step(.asked(false)) || flipped
            supported = false
            asyncGrant = false
        case .immediate:
            supported = true
            asyncGrant = false
        case .async:
            supported = true
            asyncGrant = true
        }
        if !supportsProgrammatic {
            let before = appliedMode
            _ = stepProgrammaticPointerMode(state: &programmatic, event: .unsupported)
            if appliedMode != before { flipped = true }
        }
        return flipped
    }

    /// Advances the declarative state machine; returns `true` when `isLocked` flipped.
    @discardableResult
    public mutating func step(_ event: PointerLockEvent) -> Bool {
        let wasLocked = isLocked
        if event == .platformReleased && pendingEffect == .grab {
            pendingEffect = nil
        }
        let emitted: PointerLockEffect?
        if !supported {
            let wasActive = phase == .locked || phase == .pending
            phase = .off
            emitted = wasActive ? .ungrab : nil
        } else {
            switch (phase, event) {
            case (_, .asked(false)):
                let wasActive = phase == .locked || phase == .pending
                phase = .off
                emitted = wasActive ? .ungrab : nil
            case (.off, .asked(true)):
                phase = .waiting
                emitted = nil
            case (.waiting, .pressed):
                phase = asyncGrant ? .pending : .locked
                emitted = .grab
            case (.pending, .granted):
                phase = .locked
                emitted = nil
            case (.pending, .released):
                phase = .waiting
                emitted = .ungrab
            case (.pending, .platformReleased):
                phase = .waiting
                emitted = nil
            case (.locked, .released):
                phase = .waiting
                emitted = .ungrab
            case (.locked, .platformReleased):
                phase = .waiting
                emitted = nil
            case (.off, .granted), (.waiting, .granted):
                emitted = .ungrab
            default:
                emitted = nil
            }
        }
        if let effect = emitted {
            switch (pendingEffect, effect) {
            case (.grab, .ungrab), (.ungrab, .grab):
                pendingEffect = nil
            default:
                pendingEffect = effect
            }
        }
        return isLocked != wasLocked
    }

    public mutating func takeEffect() -> PointerLockEffect? {
        defer { pendingEffect = nil }
        return pendingEffect
    }

    /// Updates programmatic pointer mode request (idempotent); returns `true` when `appliedMode` changed immediately.
    @discardableResult
    public mutating func setProgrammatic(_ mode: PointerMode) -> Bool {
        let before = appliedMode
        _ = stepProgrammaticPointerMode(
            state: &programmatic,
            event: .set(mode: mode, focused: windowFocused, supported: supportsProgrammatic)
        )
        return appliedMode != before
    }

    /// Updates window focus for programmatic pointer mode; returns `true` when `appliedMode` changed.
    @discardableResult
    public mutating func setWindowFocused(_ focused: Bool) -> Bool {
        guard windowFocused != focused else { return false }
        windowFocused = focused
        let before = appliedMode
        _ = stepProgrammaticPointerMode(
            state: &programmatic,
            event: .focus(focused: focused, supported: supportsProgrammatic)
        )
        return appliedMode != before
    }

    /// Records the OS-applied programmatic pointer mode confirmed by the desktop host.
    @discardableResult
    public mutating func reportApplied(_ applied: PointerMode) -> Bool {
        let before = appliedMode
        _ = stepProgrammaticPointerMode(state: &programmatic, event: .applied(applied))
        return appliedMode != before
    }

    /// Unified effective grab and active programmatic mode for desktop hosts.
    public func desire(focused: Bool) -> PointerDesire {
        guard focused, supported else {
            return PointerDesire(grab: .none, programmatic: nil)
        }
        let prog: PointerMode?
        if case .active(let requested, _) = programmatic, supportsProgrammatic {
            prog = requested
        } else {
            prog = nil
        }
        let grab: PointerGrab
        if isLocked || isPending {
            grab = .locked
        } else if let req = prog {
            grab = req.grab
        } else {
            grab = .none
        }
        return PointerDesire(grab: grab, programmatic: prog)
    }

    private mutating func ensureRawBuffer() -> RawPointerInputBuffer {
        if let existing = rawBuffer { return existing }
        let buf = RawPointerInputBuffer()
        rawBuffer = buf
        return buf
    }

    internal mutating func pushRawMotion(dx: Float, dy: Float) {
        ensureRawBuffer().pushMotion(dx: dx, dy: dy)
    }

    internal mutating func pushRawButton(_ button: PointerButton, pressed: Bool) {
        ensureRawBuffer().pushButton(button, pressed: pressed)
    }

    internal func shareRawIfNonEmpty() -> RawPointerInputBuffer? {
        guard let buf = rawBuffer, !buf.isEmpty else { return nil }
        return buf
    }

    internal mutating func takeRawMotion() -> Vec2 {
        rawBuffer?.takeMotion() ?? .zero
    }

    internal mutating func takeRawButtons() -> [PointerButtonEvent] {
        rawBuffer?.takeButtons() ?? []
    }
}

// MARK: - Edge Drag Capture (`crates/rune/src/runtime/input/edge_drag.rs`)

internal struct ActiveEdgeDragCapture<State> {
    /// Innermost capture on each physical edge at press time. This table is
    /// discarded as soon as the touch moves far enough to choose its axis.
    var candidates: [SwipeEdge: String] = [:]
    var history: DragSampleHistory?
    var path: String
    var edge: SwipeEdge
    var touchId: UInt64?
    var telemetry: PointerTelemetry
    var startWindow: Vec2
    var startLocal: Vec2
    var lastWindow: Vec2
    var scale: Float
    var nodeSize: Vec2
    var direction: Direction
    var mods: Mods
    var started: Bool
    var handler: (inout State, inout Drag, inout Tx) -> Void
}

// MARK: - Caret Browsing State (`crates/rune/src/runtime/selection/caret_browse/mod.rs`)

public struct CaretBrowsePosition: Sendable, Equatable {
    public var path: String
    public var byteOffset: Int
    public var affinity: TextAffinity = .downstream
    public var anchorPath: String
    public var anchorByteOffset: Int
    public var preferredX: Float?

    public init(
        path: String,
        byteOffset: Int,
        anchorPath: String? = nil,
        anchorByteOffset: Int? = nil,
        preferredX: Float? = nil
    ) {
        self.path = path
        self.byteOffset = byteOffset
        self.anchorPath = anchorPath ?? path
        self.anchorByteOffset = anchorByteOffset ?? byteOffset
        self.preferredX = preferredX
    }

    public var hasSelection: Bool {
        path != anchorPath || byteOffset != anchorByteOffset
    }
}

// MARK: - Multi-Touch Gesture State (`crates/rune/src/runtime/input/touch_machine.rs`)

internal struct TouchPoint {
    var id: UInt64
    var pos: Vec2
    var startPos: Vec2
    var time: Double
}

internal enum TouchMultiPhase: Equatable {
    case idle
    case oneFinger(id: UInt64, axisLocked: Bool?)
    case twoFinger(TwoFingerGesture)
    /// A finger remaining after a pinch can form another pair but cannot click.
    case postPinch(UInt64)
    /// The primary lifted before all non-captured secondary contacts.
    case draining
}

// MARK: - Layout Seed Status (`crates/rune/src/runtime/layout_seed.rs`)

internal enum LayoutSeedStatus {
    case none
    case offered(LayoutSeed)
    case given
    case checked
}

// MARK: - Pending Field Menu Intercept State (`crates/rune/src/runtime/input/field_menu.rs`)

internal struct PendingFieldMenuIntercept {
    let token = HostCallbackID.next()
    let request: ErasedPopupRequest
    var deferred: String?
}

// MARK: - VirtualItems Container State (`crates/rune/src/runtime/virtual_items/mod.rs`)

internal struct VirtualItemsWindowState {
    var firstIndex: Int = 0
    var lastIndex: Int = 0
    var measuredHeights: [String: Float] = [:]
    var estimatedHeight: Float = 40.0
    var focusedKey: String? = nil
}

// MARK: - Central Wave 1B Runtime Side-State Container

/// Consolidated Wave 1B state owned by `Runtime<State>` (`Sources/Rune/Runtime.swift`).
/// Grouping new stored fields into one struct keeps `Runtime.swift` lean while allowing
/// modular `extension Runtime` files to own each subsystem cleanly.
internal struct Sync2921RuntimeState<State> {
    // Window & service requests drained in `applyTxResolved` and exposed via `Runtime.take*`
    var pendingHaptics = HapticQueue()
    var pendingPathRequests: [PathRequest] = []
    var pendingResizeAction: ResizeEdge? = nil
    var pendingWindowSizeLimits: (min: (Float, Float)?, max: (Float, Float)?)? = nil
    var pendingWindowAspectRatio: (Float, Float)?? = nil
    var pendingColorScheme: ColorScheme? = nil
    var pendingWindowBackdrop: WindowBackdrop? = nil
    var pendingResizeAnchor: ResizeAnchor? = nil
    #if os(macOS)
    var hostedFullScreenState: MacOSFullScreenState?
    var windowDocument: WindowDocument?
    #endif
    var pendingSetFullScreen: Bool? = nil
    var documentEdited = WindowLatch<Bool>.unset
    var representedFile = WindowLatch<URL?>.unset
    var inputDispatch = NativeInputDispatch()
    var pendingHoldFrameMaxSeconds: Double? = nil
    var pendingUrgentFrame: Bool = false
    /// `HostState::keep_awake` / `window_keep_awake` (`38695c064`, Power/KeepAwakeAPI.swift).
    var keepAwake = KeepAwakeRuntimeState()
    var keepAwakeSink: ((Bool) -> Void)? = nil
    var queuedOpenUrlThen: [(id: UInt64, link: OpenUrlRequest)] = []
    var inFlightOpenUrlThen: [UInt64: TxOpenUrlThenRequest] = [:]
    var nextOpenUrlThenId: UInt64 = 1
    var queuedOpenFiles: [(id: UInt64, options: FileDialogOptions)] = []
    var inFlightOpenFiles: [UInt64: TxOpenFilesRequest] = [:]
    var nextOpenFilesId: UInt64 = 1
    var pendingPollRequested: Bool = false

    // Pointer lock (`El.pointerLock`)
    var pointerLock = PointerLockMachine()
    var pointerLockTargetPath: String? = nil
    var pendingPointerLockDelta: Vec2 = .zero

    // Edge drag (`El.onEdgeDrag`)
    var activeEdgeDrag: ActiveEdgeDragCapture<State>? = nil

    // Mount tracking (`El.onMount`)
    var mountedOnMountPaths: Set<String> = []

    // Focus tracking (`El.onFocusLost`, `onFocusChange`, `onFocusWithinChange`, `focusRingFor`)
    var lastFocusWithinPaths: Set<String> = []
    var lastWindowBlurredFocusPath: String? = nil

    // Link hover & link rect (`El.onLinkHover`, `Tx.linkRect`)
    var linkHover: HeldLinkHover<State>?
    var reportedLinkFocus: ReportedLinkFocus<State>?
    var pendingLinkHovers: [LinkHoverChange<State>] = []
    var activeLinkRectForTx: [Float]? = nil

    // Press point & pressing state for `Tx.pressing()` / `Tx.pressPoint()`
    var activePressPointForTx: PointerEvent? = nil

    // Active drag info for `Tx.dragPaths`, `dragMods`, `dragOperations`, `dropOperation`
    var activeDragPaths: [URL] = []
    var activeDragMods: Mods = .none
    var activeDragOperations: DragOperations = .copy
    var activeDropOperation: DragOperation? = nil
    var lastDropOperationOverride: DragOperation?? = nil
    var lastDropDescriptionOverride: DropDescription?? = nil
    var activeDropHoverWithinPaths: Set<String> = []

    // Field menu customization & `App.onFieldMenu` / `Tx.resolveFieldMenu`
    var forceFieldMenuFallback = false
    var fieldMenuInterceptor: ((inout State, FieldMenuRequest, inout Tx) -> Void)? = nil
    var activeFieldMenuIntercept: PendingFieldMenuIntercept? = nil

    // Matched-geometry handovers from `scene.takeHandovers()`
    var lastMatchedHandovers: [MatchedHandover] = []
    var pendingRawHandovers: [Handover] = []

    // Scroll source tracking per scroll path
    var scrollSources: [String: ScrollSource] = [:]

    // VirtualItems window state per container path
    var virtualItemsState: [String: VirtualItemsWindowState] = [:]

    // Caret browsing state (`El.caretBrowsing`)

    // Multi-touch gesture state
    var activeTouches: [UInt64: TouchPoint] = [:]
    var touchMultiPhase: TouchMultiPhase = .idle

    // Rest-time heap trimming & settle-ready flags
    var trimHeapAtRest: Bool = HeapTrimSettings.platformDefault
    var trimCHeapAtRest: Bool = false
    var settleReady: Bool = false

    // LayoutSeed startup seeding
    var layoutSeedStatus: LayoutSeedStatus = .none
    var layoutSeedKeeper: ((LayoutSeed) -> Void)?
    var firstLayoutSeed: LayoutSeed? = nil

    // Media keys opt-in & dead-key state
    var mediaKeysEnabled: Bool = false
    var deadKeyMachine = DeadKeyMachine()

    // Wheel line per-runtime override
    var wheelLinePoints: Float? = nil

    // Last key event direction for `Tx.keyDirection`
    var activeKeyDirection: Direction = .ltr
}
