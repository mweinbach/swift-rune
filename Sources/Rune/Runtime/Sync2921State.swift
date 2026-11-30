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

/// Pure state machine matching `crates/rune/src/runtime/input/pointer_lock.rs`.
public struct PointerLockMachine: Sendable, Equatable {
    public private(set) var phase: PointerLockPhase = .off
    public var supported: Bool = true
    /// Desktop hosts grant immediately on press; async hosts (web) enter `.pending` until `granted`.
    public var asyncGrant: Bool = false
    private var pendingEffect: PointerLockEffect? = nil

    public init(supported: Bool = true, asyncGrant: Bool = false) {
        self.supported = supported
        self.asyncGrant = asyncGrant
    }

    public var isLocked: Bool { phase == .locked }
    public var isOff: Bool { phase == .off }
    public var isPending: Bool { phase == .pending }

    /// Advances the state machine; returns `true` when `isLocked` flipped.
    @discardableResult
    public mutating func step(_ event: PointerLockEvent) -> Bool {
        let wasLocked = isLocked
        switch (phase, event) {
        case (_, .asked(false)):
            if phase == .locked || phase == .pending {
                pendingEffect = .ungrab
            }
            phase = .off
        case (.off, .asked(true)):
            if supported {
                phase = .waiting
            }
        case (.waiting, .pressed):
            guard supported else { break }
            pendingEffect = .grab
            phase = asyncGrant ? .pending : .locked
        case (.pending, .granted):
            phase = .locked
        case (.pending, .released), (.pending, .platformReleased):
            pendingEffect = (event == .released) ? .ungrab : nil
            phase = .waiting
        case (.locked, .released):
            pendingEffect = .ungrab
            phase = .waiting
        case (.locked, .platformReleased):
            pendingEffect = nil
            phase = .waiting
        default:
            break
        }
        return isLocked != wasLocked
    }

    public mutating func takeEffect() -> PointerLockEffect? {
        defer { pendingEffect = nil }
        return pendingEffect
    }
}

// MARK: - Edge Drag Capture (`crates/rune/src/runtime/input/edge_drag.rs`)

internal struct ActiveEdgeDragCapture<State> {
    var path: String
    var edge: SwipeEdge
    var touchId: UInt64?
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
    case twoFinger(
        idA: UInt64,
        idB: UInt64,
        lastMid: Vec2,
        lastDist: Float,
        lastAngle: Float,
        magnifyOwner: String?,
        wheelOwner: String?,
        rotateOwner: String?
    )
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
    var targetPath: String
    var context: FieldMenuContext
    var menu: PopupMenu
    var windowPos: Vec2
    var wordRange: Range<Int>?
    var word: String?
    var suggestions: [String]
    var spellToggleEnabled: Bool?
    var capturedLanguages: [String]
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
    var pendingHaptics: [Haptic] = []
    var pendingPathRequests: [PathRequest] = []
    var pendingResizeAction: ResizeEdge? = nil
    var pendingWindowSizeLimits: (min: (Float, Float)?, max: (Float, Float)?)? = nil
    var pendingWindowAspectRatio: (Float, Float)?? = nil
    var pendingColorScheme: ColorScheme? = nil
    var pendingWindowBackdrop: WindowBackdrop? = nil
    var pendingResizeAnchor: ResizeAnchor? = nil
    var pendingSetFullScreen: Bool? = nil
    var pendingDocumentEdited: Bool? = nil
    var pendingRepresentedFile: URL?? = nil
    var pendingHoldFrameMaxSeconds: Double? = nil
    var pendingUrgentFrame: Bool = false
    var queuedOpenUrlThen: [(id: UInt64, url: String, sameTab: Bool)] = []
    var inFlightOpenUrlThen: [UInt64: TxOpenUrlThenRequest] = [:]
    var nextOpenUrlThenId: UInt64 = 1
    var queuedOpenFiles: [(id: UInt64, options: FileDialogOptions)] = []
    var inFlightOpenFiles: [UInt64: TxOpenFilesRequest] = [:]
    var nextOpenFilesId: UInt64 = 1
    var pendingPollRequested: Bool = false
    var pendingAddedFonts: [Data] = []
    var pendingEmojiFamily: String?? = nil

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
    var hoveredLinkPath: String? = nil
    var hoveredLinkId: String? = nil
    var hoveredLinkRect: [Float]? = nil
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
    var caretBrowse: CaretBrowsePosition? = nil

    // Multi-touch gesture state
    var activeTouches: [UInt64: TouchPoint] = [:]
    var touchMultiPhase: TouchMultiPhase = .idle

    // Rest-time heap trimming & settle-ready flags
    var trimHeapAtRest: Bool = false
    var trimCHeapAtRest: Bool = false
    var settleReady: Bool = false

    // LayoutSeed startup seeding
    var layoutSeedStatus: LayoutSeedStatus = .none
    var offeredSeedRects: [String: [Float]?]? = nil
    var firstLayoutSeed: LayoutSeed? = nil

    // Media keys opt-in & dead-key state
    var mediaKeysEnabled: Bool = false
    var deadKeyMachine = DeadKeyMachine()

    // Wheel line / glide per-runtime overrides
    var wheelLinePoints: Float? = nil
    var wheelGlideOverride: Bool? = nil

    // Last key event direction for `Tx.keyDirection`
    var activeKeyDirection: Direction = .ltr

    // Nesting stack for thread-local `anchoredIn` boundary rects during paint
    var anchorBoundaryPushFlags: [Bool] = []
}
