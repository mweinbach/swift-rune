import Foundation
import RuneMotion
import RuneRef
#if canImport(simd)
import simd
#endif

/// Mouse / pointer button (`rune::PointerButton`).
public enum PointerButton: RawRepresentable, Sendable, Hashable, Codable {
    case primary
    case secondary
    case middle
    case back
    case forward
    /// A button outside the standard five, identified by its platform number.
    case other(UInt16)

    /// Existing traces and web messages store the five standard buttons as strings.
    public init?(rawValue: String) {
        switch rawValue {
        case "primary": self = .primary
        case "secondary": self = .secondary
        case "middle": self = .middle
        case "back": self = .back
        case "forward": self = .forward
        default:
            guard rawValue.hasPrefix("other:"), let number = UInt16(rawValue.dropFirst(6)) else { return nil }
            self = .other(number)
        }
    }

    public var rawValue: String {
        switch self {
        case .primary: "primary"
        case .secondary: "secondary"
        case .middle: "middle"
        case .back: "back"
        case .forward: "forward"
        case .other(let n): "other:\(n)"
        }
    }

    // As in Rune's CanvasInput, all platform-specific buttons share an opt-in.
    var bit: UInt8 {
        switch self {
        case .primary: 0
        case .middle: 1
        case .back: 2
        case .forward: 4
        case .other: 8
        case .secondary: 16
        }
    }
}

extension Set where Element == PointerButton {
    func accepts(_ button: PointerButton) -> Bool {
        if case .other = button { return contains { $0.bit == button.bit } }
        return contains(button)
    }
}

/// Gesture phase (`rune::Phase`).
public enum GesturePhase: String, Sendable, Hashable, Codable {
    case began
    case changed
    case ended
    case cancelled
}

/// Pointer press coordinates in window and element-local space (`rune::PointerPress`).
public struct PointerPress: Sendable, Equatable {
    public var window: Vec2
    public var local: Vec2
    public var elementSize: Vec2
    public var button: PointerButton
    public var mods: Mods
    public var clicks: Int
    internal var telemetry = PointerTelemetry.mouse

    public init(
        window: Vec2,
        local: Vec2,
        elementSize: Vec2,
        button: PointerButton = .primary,
        mods: Mods = .none,
        clicks: Int = 1
    ) {
        self.window = window
        self.local = local
        self.elementSize = elementSize
        self.button = button
        self.mods = mods
        self.clicks = clicks
    }
}

/// Element-local pointer coordinates for `onPointerMoveLocal` / `onSecondaryPressLocal` (`rune::PointerEvent`).
public struct PointerEvent: Sendable, Equatable {
    public var x: Float
    public var y: Float
    public var windowX: Float
    public var windowY: Float
    public var w: Float
    public var h: Float
    public var pressing: Bool
    internal var telemetry: PointerTelemetry
    public var touch: Bool {
        get { telemetry.kind == .touch }
        set { telemetry = telemetry.withTouch(newValue) }
    }

    public init(
        x: Float = 0,
        y: Float = 0,
        windowX: Float = 0,
        windowY: Float = 0,
        w: Float = 0,
        h: Float = 0,
        pressing: Bool = false,
        touch: Bool = false,
        pointerKind: PointerKind = .mouse,
        pointerId: UInt64 = 0,
        metrics: PointerMetrics? = nil
    ) {
        self.x = x
        self.y = y
        self.windowX = windowX
        self.windowY = windowY
        self.w = w
        self.h = h
        self.pressing = pressing
        self.telemetry = PointerTelemetry(kind: touch ? .touch : pointerKind, id: pointerId, metrics: metrics)
    }

    /// Window-space coordinates matching `PointerPress` (`PointerEvent::window`).
    public func window() -> PointerPress {
        PointerPress(
            window: Vec2(windowX, windowY),
            local: Vec2(x, y),
            elementSize: Vec2(w, h)
        ).withTelemetry(telemetry)
    }
}

/// Phase of a pointer drag gesture (`crates/rune/src/el/mod.rs` `Phase`).
public enum DragPhase: String, Sendable, Equatable, Hashable {
    case down
    case move
    case up
}

/// Drag event payload delivered to `onDrag` (`rune::Drag`).
public struct Drag: Sendable, Equatable {
    /// Current pointer position in window points.
    public var window: Vec2
    /// Current pointer position relative to the dragged element's top-left origin.
    public var local: Vec2
    /// Total displacement `(window - startWindow)` since pointer-down.
    public var delta: Vec2
    /// Initial pointer-down position relative to element origin.
    public var startLocal: Vec2
    /// Dragged element's `(width, height)`.
    public var size: Vec2
    /// Click count on press (`1` = normal drag, `2` = double-click-and-drag word selection).
    public var clicks: Int
    public var mods: Mods
    internal var pressModifiers: Mods

    /// Modifiers at the original press, including when an ancestor claims
    /// the gesture later. The live modifier values are in `mods` and `Tx.mods`.
    public func pressMods() -> Mods { pressModifiers }

    /// Phase of this drag callback (`.down`, `.move`, `.up`).
    public var phase: DragPhase
    /// Whether the gesture ended cancelled (Escape / focus loss / taken away, `Drag::cancelled`).
    public var isCancelled: Bool
    /// Whether Escape cancelled the gesture (`Drag::escaped`, eab1bc147). `isCancelled` is true as well.
    public var isEscaped: Bool
    /// Velocity in logical window points per second. Cancelled samples have zero velocity.
    public var velocity: Vec2 = .zero
    public var time: Double = 0
    /// Application scratch values persist from the drag's down through its terminal up.
    public var data: Float = 0
    public var dataXY: Vec2 = .zero
    public var dataRect: SIMD4<Float> = .zero

    /// Pointer in desktop pixels when hosted in a native window (`Drag::screen_point`).
    public var screen: (Int32, Int32)?
    /// Edge that started an `onEdgeDrag` gesture, if any (`Drag::edge`).
    public var edge: SwipeEdge?
    /// Resolved reading direction of the element handling this drag (`Drag::direction`).
    public var direction: Direction
    internal var telemetry = PointerTelemetry.mouse

    public init(
        window: Vec2,
        local: Vec2,
        delta: Vec2,
        startLocal: Vec2,
        size: Vec2,
        clicks: Int = 1,
        mods: Mods = .none,
        phase: DragPhase = .move,
        isCancelled: Bool = false,
        isEscaped: Bool = false,
        screen: (Int32, Int32)? = nil,
        edge: SwipeEdge? = nil,
        direction: Direction = .ltr
    ) {
        self.window = window
        self.local = local
        self.delta = delta
        self.startLocal = startLocal
        self.size = size
        self.clicks = clicks
        self.mods = mods
        self.pressModifiers = mods
        self.phase = phase
        self.isCancelled = isCancelled
        self.isEscaped = isEscaped
        self.screen = screen
        self.edge = edge
        self.direction = direction
    }

    public static func == (lhs: Drag, rhs: Drag) -> Bool {
        lhs.window == rhs.window
            && lhs.local == rhs.local
            && lhs.delta == rhs.delta
            && lhs.startLocal == rhs.startLocal
            && lhs.size == rhs.size
            && lhs.clicks == rhs.clicks
            && lhs.mods == rhs.mods
            && lhs.pressModifiers == rhs.pressModifiers
            && lhs.phase == rhs.phase
            && lhs.isCancelled == rhs.isCancelled
            && lhs.isEscaped == rhs.isEscaped
            && lhs.velocity == rhs.velocity
            && lhs.time == rhs.time
            && lhs.data == rhs.data
            && lhs.dataXY == rhs.dataXY
            && lhs.dataRect == rhs.dataRect
            && lhs.screen?.0 == rhs.screen?.0
            && lhs.screen?.1 == rhs.screen?.1
            && lhs.edge == rhs.edge
            && lhs.direction == rhs.direction
            && lhs.telemetry == rhs.telemetry
    }

    /// True on gesture termination when aborted without a drop (`Drag::cancelled`).
    public func cancelled() -> Bool {
        isCancelled
    }

    /// On `.up`: Escape cancelled the gesture; `cancelled()` is true as well. A gesture cancelled any
    /// other way (focus loss, lost or cancelled touch, a modal, a second press, a scroll or drag-axis
    /// claim, `cancelPointer`) is not escaped (`Drag::escaped`, eab1bc147).
    public func escaped() -> Bool {
        isEscaped
    }

    /// Pointer coordinates from the window's top-left (`Drag::window_point`).
    public func windowPoint() -> [Float] {
        [window.x, window.y]
    }

    /// Pointer in physical desktop pixels when hosted natively (`Drag::screen_point`).
    public func screenPoint() -> (Int32, Int32)? {
        screen
    }
}

/// Wheel / trackpad scroll event (`rune::WheelEvent`).
public struct WheelEvent: Sendable, Equatable {
    public var dx: Float
    public var dy: Float
    public var precise: Bool
    /// Whole notches of a mouse wheel on a platform whose browsers ease them (Windows/Linux):
    /// unclaimed deltas ease on Chromium's wheel curve (`Runtime.setWheelGlide`, `#1150`).
    public var notch: Bool
    public var phase: GesturePhase
    /// A cancelled stream still has an ending phase. Swift also accepts
    /// the existing .cancelled phase when adapting older native callers.
    private var terminalCancellation: Bool
    public var cancelled: Bool {
        get { terminalCancellation || phase == .cancelled }
        set {
            if !newValue, phase == .cancelled { phase = .ended }
            terminalCancellation = newValue && phase != .cancelled
        }
    }
    public var mods: Mods
    public var momentum: Bool
    public var x: Float
    public var y: Float
    /// True when produced by a touch-screen scroll gesture (`WheelEvent::touch`).
    public var touch: Bool
    /// Steady-clock seconds. Dispatch fills in a missing or non-finite timestamp.
    public var time: Double?
    /// Vertical line notches or pages before OS scaling and Shift routing.
    public var ticks: Float?
    /// Original vertical distance in view points if Shift turned the wheel horizontally.
    public var unroutedDy: Float?
    /// True for page-granularity wheel events.
    public var page: Bool

    public init(
        dx: Float = 0,
        dy: Float = 0,
        precise: Bool = true,
        notch: Bool = false,
        phase: GesturePhase = .changed,
        mods: Mods = .none,
        momentum: Bool = false,
        x: Float = 0,
        y: Float = 0,
        touch: Bool = false,
        time: Double? = nil,
        ticks: Float? = nil,
        unroutedDy: Float? = nil,
        page: Bool = false,
        cancelled: Bool = false
    ) {
        self.terminalCancellation = cancelled && phase != .cancelled
        self.dx = dx
        self.dy = dy
        self.precise = precise
        self.notch = notch
        self.phase = phase
        self.mods = mods
        self.momentum = momentum
        self.x = x
        self.y = y
        self.touch = touch
        self.time = time
        self.ticks = ticks
        self.unroutedDy = unroutedDy
        self.page = page
    }

    public func notch(_ value: Bool) -> WheelEvent {
        var copy = self
        copy.notch = value
        return copy
    }
}

/// Trackpad pinch magnification event (`rune::MagnifyEvent`).
public struct MagnifyEvent: Sendable, Equatable {
    /// Change in magnification (`scale = 1.0 + delta`); positive zooms in.
    public var delta: Float
    /// Pointer x in element-local layout points (before `liveScale` transforms).
    public var x: Float
    /// Pointer y in element-local layout points.
    public var y: Float
    public var phase: GesturePhase
    /// A cancelled stream still has an ending phase. Swift also accepts
    /// the existing .cancelled phase when adapting older native callers.
    private var terminalCancellation: Bool
    public var cancelled: Bool {
        get { terminalCancellation || phase == .cancelled }
        set {
            if !newValue, phase == .cancelled { phase = .ended }
            terminalCancellation = newValue && phase != .cancelled
        }
    }
    /// A synthetic ctrl-wheel pinch is unphased and never steals a touch owner.
    public var wheel: Bool

    public init(delta: Float = 0, x: Float = 0, y: Float = 0, phase: GesturePhase = .changed,
                cancelled: Bool = false, wheel: Bool = false) {
        self.terminalCancellation = cancelled && phase != .cancelled
        self.wheel = wheel
        self.delta = delta
        self.x = x
        self.y = y
        self.phase = phase
    }
}

/// Two-finger trackpad rotation event (`rune::RotateEvent`).
public struct RotateEvent: Sendable, Equatable {
    /// Degrees turned since last event (positive counterclockwise).
    public var degrees: Float
    public var x: Float
    public var y: Float
    public var phase: GesturePhase
    /// A cancelled stream still has an ending phase. Swift also accepts
    /// the existing .cancelled phase when adapting older native callers.
    private var terminalCancellation: Bool
    public var cancelled: Bool {
        get { terminalCancellation || phase == .cancelled }
        set {
            if !newValue, phase == .cancelled { phase = .ended }
            terminalCancellation = newValue && phase != .cancelled
        }
    }

    public init(degrees: Float = 0, x: Float = 0, y: Float = 0, phase: GesturePhase = .changed,
                cancelled: Bool = false) {
        self.terminalCancellation = cancelled && phase != .cancelled
        self.degrees = degrees
        self.x = x
        self.y = y
        self.phase = phase
    }
}

internal struct TxPickRead {
    let within: String?
    let x: Float
    let y: Float
    let pick: Pick
    let invoke: (_ stateBox: inout Any, _ picked: Picked?, _ tx: inout Tx) -> Bool
}

internal struct TxMultiPickRead {
    let within: String?
    let x: Float
    let y: Float
    let pick: Pick
    let invoke: (_ stateBox: inout Any, _ picked: [Picked], _ tx: inout Tx) -> Bool
}

internal enum TxElementsRead {
    case elements((inout Any, [ElementInfo], inout Tx) -> Bool)
    case damage((inout Any, FrameDamageInfo, inout Tx) -> Bool)
}

internal struct TxLayoutRead {
    let key: String
    let invoke: (_ stateBox: inout Any, _ rect: [Float]?, _ tx: inout Tx) -> Bool
}

internal struct TxPresentedRead {
    let key: String
    let invoke: (_ stateBox: inout Any, _ presented: (rect: [Float], opacity: Float)?, _ tx: inout Tx) -> Bool
}

internal struct TxTextOffsetRead {
    let key: String
    let x: Float
    let y: Float
    let invoke: (_ stateBox: inout Any, _ offset: Int?, _ tx: inout Tx) -> Bool
}

internal struct TxTextLineRead {
    let key: String
    let byteOffset: Int
    let invoke: (_ stateBox: inout Any, _ line: TextLine?, _ tx: inout Tx) -> Bool
}

/// Tx can be copied during event routing. Each copy refers to the same one-shot answer.
internal final class TxOpenUrlThenRequest {
    typealias Reply = (_ stateBox: inout Any, _ result: Result<Void, OpenUrlError>, _ tx: inout Tx) -> Bool
    let link: OpenUrlRequest
    let expectsReply: Bool
    var url: String { link.url }
    var sameTab: Bool { link.sameTab }
    private var reply: Reply?

    init(link: OpenUrlRequest, reply: Reply? = nil) {
        self.link = link
        self.expectsReply = reply != nil
        self.reply = reply
    }

    func invoke(_ stateBox: inout Any, _ result: Result<Void, OpenUrlError>, _ tx: inout Tx) -> Bool {
        guard let answer = reply else { return false }
        // Reentrant callbacks and copied transactions share a single answer.
        // A playground chrome probe can try the wrong state type first. Only
        // a successful downcast consumes the reply.
        reply = nil
        guard answer(&stateBox, result, &tx) else {
            reply = answer
            return false
        }
        return true
    }
}

internal struct TxOpenFilesRequest {
    let options: FileDialogOptions
    let invoke: (_ stateBox: inout Any, _ result: FileDialogFilesResult, _ tx: inout Tx) -> Bool
}

/// Transaction handle passed into every event handler (`rune::Tx`).
public struct Tx {
    // Keep related request flags together so frequent input transactions
    // stay compact without allocating an auxiliary object on each event.
    internal var retainedInvalidations: [RegionToken] = []
    internal var preparationWindowID: UInt64?
    internal weak var unboundPreparation: AnyObject?
    internal var retainedOnlyRequested = false
    public internal(set) var liveOnlyRequested: Bool = false
    public internal(set) var localOnlyRequested: Bool = false
    public internal(set) var commitKind: TxCommit = .animate
    public internal(set) var followEdgeRequested: Bool = false
    public internal(set) var askedMotion: Bool = false
    public internal(set) var unprompted: Bool = false
    public internal(set) var motionSource: MotionSource? = nil
    internal var liveTail = LiveTailRequests()
    public internal(set) var colorMotionSpring: Spring? = nil
    public internal(set) var clock: Double = 0.0
    internal var scaledAnimationTime: Double = 0.0
    internal var wallSample: Duration?

    /// The scaled animation time in seconds seen by the current handler or poll.
    /// Pauses and stage stepping affect this value while the logical clock keeps running.
    public func t() -> Double { scaledAnimationTime }
    public internal(set) var button: PointerButton = .primary
    internal var pressWasTouchTap = false
    public internal(set) var mods: Mods = .none
    public internal(set) var physicalKeyCode: PhysicalKeyCode? = nil
    public internal(set) var isKeyRepeat: Bool = false
    /// `Tx.keyInferred()` (`e410b2f23`).
    internal var keyInferredValue: Bool = false
    /// `Tx.keyModifierState()` (`39ebfbf6f`).
    internal var keyModifierStateValue = KeyModifierState()
    internal var keyPlatformValue: KeyPlatform?
    internal var keyFallbackValue: KeyFallback?
    internal var keymapSnapshot: KeymapSnapshot?
    internal var keymapOperation: KeymapOperation?
    internal var cancelChordRequested = false
    internal var dispatchedActions: [String] = []

    /// The keyboard conventions in use by the runtime delivering this event.
    public func keyPlatform() -> KeyPlatform { keyPlatformValue ?? .current }
    public internal(set) var focusedElementKey: String? = nil
    var focusedPathValue: String?

    /// Physical key that produced this key event, if any (`Tx::physical_key`).
    public func physicalKey() -> PhysicalKeyCode? { physicalKeyCode ?? physicalKeyValue }

    /// True while a held key auto-repeats (`Tx::key_repeat`).
    public func keyRepeat() -> Bool { isKeyRepeat || keyRepeatValue }

    /// Whether a touch tap activated this press handler (`Tx::touch_tap`).
    /// Mouse, keyboard, and accessibility activations return false. The native Windows host
    /// handles pen contact as touch, while browsers deliver pen input as a pointer.
    public func touchTap() -> Bool { pressWasTouchTap }

    /// The currently focused element's key (or `"#<index>"` if unkeyed), if any (`Tx::focused`).
    public func focused() -> String? { focusedElementKey }

    /// Whether an enabled, editable text field holds focus when this handler begins.
    /// A focus-change handler observes the new focus, including after blur.
    public func textFocused() -> Bool { textFocusedValue }

    public internal(set) var settleRequested: Bool {
        get { commitKind.snaps }
        set { commitKind = newValue ? .settle : .animate }
    }

    public internal(set) var requestedFocusScope: String? = nil
    public internal(set) var requestedFocusKey: String? = nil
    public internal(set) var requestedFocusVisible: Bool = true
    public internal(set) var focusAskedByReturn: Bool = false
    /// The focus ask is `Tx.focusWhenShown` (`FocusAsk::WhenShown`): it waits for its element.
    public internal(set) var focusAskedWhenShown: Bool = false
    public internal(set) var blurFocusRequested: Bool = false
    /// Editable text focus at handler entry.
    public internal(set) var textFocusedValue: Bool = false
    // A single transaction can issue several independent clipboard reads.
    internal var pasteRequestCount: UInt8 = 0
    public var pasteRequested: Bool { pasteRequestCount != 0 }
    /// `Tx.offerPrimarySelection` (`#3038`): lazy primary-selection provider supplied by the app.
    internal var primarySelectionProvider: ((Any) -> String?)? = nil
    public internal(set) var clipboardWrite: ClipboardContent? = nil
    public var scrollToRequests: [(key: String, offset: Vec2, animated: Bool)] {
        scrollOffsetRequests.compactMap { req in
            guard !req.anchor, let x = req.x, let y = req.y else { return nil }
            return (req.key, Vec2(x, y), req.glide != nil)
        }
    }
    public internal(set) var scrollRevealRequests: [ScrollRevealRequest] = []
    public internal(set) var scrollBottomRequests: [(key: String, animated: Bool)] = []
    public internal(set) var scrollPageRequests: [(key: String, pages: Int)] = []
    public internal(set) var scrollOffsetRequests: [ScrollOffsetRequest] = []
    public internal(set) var keepOnScreenKeys: [String] = []
    public internal(set) var invalidateMemoPrefixes: [String] = []
    public internal(set) var windowTitle: String? = nil
    public internal(set) var quitRequested: Bool = false
    public internal(set) var toggleMaximizedRequested: Bool = false
    public internal(set) var toggleFullScreenRequested: Bool = false
    public internal(set) var documentEditedRequest: Bool? = nil
    internal var confirmLeaveRequest: Bool?
    public internal(set) var setFullScreenRequest: Bool? = nil
    public internal(set) var dragResizeWindowEdge: ResizeEdge? = nil
    public internal(set) var textFlights: [(source: String, destination: String)] = []
    public internal(set) var launches: [(source: String, destination: String)] = []
    public internal(set) var unclippedFlightsRequested: Bool = false
    public internal(set) var focusVisibleAtEvent: Bool = false
    public internal(set) var byKeysAtEvent: Bool = false
    public internal(set) var assistiveTechnologyActive: Bool = false
    public internal(set) var pressingValue: Bool = false
    public internal(set) var eventInputTime: Double? = nil
    /// `Tx.inputWaiting` (`Tx::input_waiting`): set only on the poll transaction.
    internal var isInputWaiting: Bool = false
    public internal(set) var sentKeys: [KeyEvent] = []
    public internal(set) var announcement: (text: String, politeness: LiveRegionPoliteness)? = nil
    public internal(set) var shortcutActivationToken: String? = nil
    internal var minimizeOrder: UInt64? = nil
    internal var queuedReads: [OrderedPickRead] = []
    /// `Tx.readClipboard` callbacks (`Tx::clipboard_reads`).
    internal var clipboardReads: [TxClipboardRead] = []
    internal var openUrlThenRequests: [TxOpenUrlThenRequest] = []
    internal var historyRequests: [HistoryRequest] = []
    internal var openFilesRequests: [TxOpenFilesRequest] = []
    internal var copyImageRequests: [TxCopyImageRequest] = []

    // Read-only handler context fields populated by Runtime (Wave 1A/1B)
    public internal(set) var linkRectValue: [Float]? = nil
    public internal(set) var pressPointValue: PointerEvent? = nil
    internal var pressActivationValue: PressActivation?
    internal var hoverSnapshotValue: HoverSnapshot?
    public internal(set) var hoveredKeyPath: String? = nil
    public internal(set) var hoveredPathChain: [String] = []
    public internal(set) var focusPathChain: [String] = []
    public internal(set) var scaleValue: Float = 1.0
    public internal(set) var windowVisibleValue: Bool = true
    public internal(set) var windowMaximizedValue: Bool = false
    public internal(set) var pointerModeValue: PointerMode = .free
    public internal(set) var pointerModeSet: PointerMode? = nil
    internal var rawPointerBuffer: RawPointerInputBuffer? = nil
    public internal(set) var dragPathsValue: [URL] = []
    public internal(set) var dragModsValue: Mods = .none
    public internal(set) var dragOperationsValue: DragOperations = []
    public internal(set) var dropOperationValue: DragOperation? = nil
    /// `Tx.dragId()` (`Tx::drag_id`, upstream 08dee131e).
    public internal(set) var dragIdValue: FileDragId? = nil
    /// A desktop drop callback ran (`last_drop_claimed`, upstream bf28c3b5a).
    internal var fileDropClaimedMark: Bool = false
    public internal(set) var keyDirectionValue: Direction = .ltr

    // Mutation request fields (merged in Tx.merge)
    public internal(set) var cancelPointerRequested: Bool = false
    public internal(set) var stopScrollKeys: [String] = []
    public internal(set) var fieldMenuResolution: (resolved: Bool, picked: String?)? = nil
    internal var dropFinishes: [(FileDragId, DragOperation?)] = []
    public internal(set) var dropOperationOverride: DragOperation?? = nil
    public internal(set) var dropDescriptionOverride: DropDescription?? = nil
    public internal(set) var requestPollRequested: Bool = false
    public internal(set) var requestUrgentFrameRequested: Bool = false
    public internal(set) var holdFrameMaxSeconds: Double? = nil
    public internal(set) var hapticRequests: [Haptic] = []
    public internal(set) var pathRequests: [PathRequest] = []
    public internal(set) var addedFonts: [Data] = []
    public internal(set) var emojiFamilyOverride: String?? = nil
    public internal(set) var colorSchemeRequest: ColorScheme? = nil
    public internal(set) var windowBackdropRequest: WindowBackdrop? = nil
    public internal(set) var resizeAnchorRequest: ResizeAnchor? = nil
    public internal(set) var windowSizeLimitsRequest: (min: (Float, Float)?, max: (Float, Float)?)? = nil
    public internal(set) var windowAspectRatioRequest: (Float, Float)?? = nil
    public internal(set) var representedFileRequest: URL?? = nil

    internal var runtimeActions: [String: Any] = [:]

    public init() {}

    /// Declares that this handler only updated `Live<T>` sources and does NOT need a view rebuild
    /// or layout pass on this frame!
    public mutating func liveOnly() {
        liveOnlyRequested = true
    }

    /// Retracts both local and live-only flags when a handler declines an event (`Tx::took`).
    @discardableResult
    public static func took(_ taken: Bool, _ tx: inout Tx) -> Bool {
        if !taken {
            tx.liveOnlyRequested = false
            tx.localOnlyRequested = false
        }
        return taken
    }

    /// Applies this change at once (snaps its own layout) while leaving other running tracks alone.
    public mutating func instant() {
        commitKind = commitKind.instant()
    }

    /// Animates this change even where the runtime would otherwise snap, preserving any `settle()` land flag.
    public mutating func animated() {
        commitKind = commitKind.animated()
        askedMotion = true
    }

    /// Cuts all animations created by this state commit and lands every running track.
    public mutating func settle() {
        commitKind = .settle
    }

    /// Lands motion immediately while preserving the position of a reader
    /// who has scrolled up in a stick-to-bottom viewport.
    public mutating func settleKeepScroll() {
        commitKind = .settleKeepScroll
    }

    /// Lands every running track while allowing this change's own layout to animate.
    public mutating func settleAnimated() {
        commitKind = .settleAnimated
    }

    /// Animates this change's layout using `spring`.
    public mutating func motion(_ spring: Spring) {
        motionSource = .spring(spring)
    }

    /// Animates this change's layout using `anim` (spring or eased tween).
    public mutating func motionCurve(_ anim: Anim<Float>) {
        motionSource = .fromAnim(anim)
    }

    /// Animates this change's layout using `curve`.
    public mutating func motionCurve(_ curve: Curve, delay: Float = 0) {
        motionSource = .fromAnim(Anim<Float>(curve: curve, delay: delay))
    }

    /// Rows pinned to a `stickBottom` viewport's bottom ride its edge through this change (`Tx::follow_edge`).
    public mutating func followEdge() {
        followEdgeRequested = true
    }

    /// Animates this change's color transitions with `spring`.
    public mutating func colorMotion(_ spring: Spring) {
        colorMotionSpring = spring
    }

    /// Maximum wake delay clamped for enormous finite deadlines (1 year, `2d480018f`).
    public static let maxWakeDelaySeconds: Double = 31_536_000.0

    /// Converts an absolute deadline `due` relative to `clock` into a bounded wake delay:
    /// returns `nil` for NaN/Inf deadlines (never wakes) and caps huge finite waits at 1 year (`Tx::wake_delay`, `2d480018f`).
    public static func wakeDelay(due: Double, clock: Double) -> Double? {
        guard due.isFinite, clock.isFinite else { return nil }
        let delta = due - clock
        if !delta.isFinite {
            return delta > 0 ? maxWakeDelaySeconds : 0.0
        }
        return min(max(0.0, delta), maxWakeDelaySeconds)
    }

    /// Requests a wake deadline `seconds` from now (`Tx::wake_after`).
    public mutating func wakeAfter(_ seconds: Double, file: StaticString = #fileID, line: UInt = #line) {
        guard seconds.isFinite else { return }
        let clamped = min(max(0.0, seconds), Self.maxWakeDelaySeconds)
        LiveFrameLog.current?.waker(wait: clamped, file: file, line: line)
        if let existing = runtimeActions["wakeAfter"] as? Double {
            runtimeActions["wakeAfter"] = min(existing, clamped)
        } else {
            runtimeActions["wakeAfter"] = clamped
        }
        var list = (runtimeActions["wakeAfterList"] as? [Double]) ?? []
        list.append(clamped)
        runtimeActions["wakeAfterList"] = list
    }

    internal var physicalKeyValue: PhysicalKeyCode? = nil
    internal var keyBaseValue: Character? = nil
    internal var keyRepeatValue: Bool = false
    internal var tracingEnabled: Bool = false
    internal var traceEvents: [String] = []
    internal var traceChannels: [(name: String, kind: TraceChannels.Kind, value: Float)] = []

    /// Unmodified base character for the current key/key-up handler (`Tx::key_base`).
    public func keyBase() -> Character? { keyBaseValue }

    /// Whether this runtime has an attached motion or tooling trace (`Tx::tracing`).
    public var tracing: Bool { tracingEnabled }

    /// Appends a trace event marker on the next traced frame (`Tx::trace_event`).
    public mutating func traceEvent(_ event: @autoclosure () -> String) {
        guard tracingEnabled else { return }
        traceEvents.append(event())
    }

    /// Records a sample-and-hold scalar trace channel (`Tx::trace_channel`).
    public mutating func traceChannel(_ name: String, kind: TraceChannels.Kind, value: Float) {
        guard tracingEnabled else { return }
        traceChannels.append((name, kind, value))
    }

    /// String-kind convenience overload matching Rust `"position"`, `"level"`, `"phase"`.
    public mutating func traceChannel(_ name: String, kind: String, value: Float) {
        guard tracingEnabled, let parsed = TraceChannels.Kind(rawValue: kind) else { return }
        traceChannels.append((name, parsed, value))
    }

    /// Positional convenience overload for `traceChannel(_:kind:value:)`.
    public mutating func traceChannel(_ name: String, _ kind: String, _ value: Float) {
        traceChannel(name, kind: kind, value: value)
    }

    /// Requests a wake once the logical `clock` reaches `due` (`Tx::wake_at`).
    /// Non-finite (`NaN`/`Inf`) deadlines never wake; enormous finite deadlines clamp to 1 year.
    public mutating func wakeAt(_ due: Double, file: StaticString = #fileID, line: UInt = #line) {
        guard let delay = Self.wakeDelay(due: due, clock: clock) else { return }
        wakeAfter(delay, file: file, line: line)
    }

    /// Evicts memoized subtrees whose keys begin with `prefix` (`Tx::invalidate_memos_by_prefix`).
    public mutating func invalidateMemosByPrefix(_ prefix: String) {
        invalidateMemoPrefixes.append(prefix)
    }

    /// Moves keyboard focus to the element with `.key(targetKey)`.
    public mutating func focus(_ targetKey: String) {
        requestedFocusScope = nil
        requestedFocusKey = targetKey
        requestedFocusVisible = true
        focusAskedByReturn = false
        focusAskedWhenShown = false
    }

    /// Request a blur. A separate explicit destination in this transaction
    /// still wins, and a return request cannot override this blur.
    public mutating func blur() {
        blurFocusRequested = true
    }

    /// Copies text to the system / headless clipboard.
    public mutating func copyText(_ text: String) {
        supersedeCopy()
        clipboardWrite = ClipboardContent(text)
    }

    /// Requests a paste delivery into the focused editor or `onPaste`/`onPasteContent` handler (`Tx::request_paste`).
    public mutating func requestPaste() {
        if pasteRequestCount < .max { pasteRequestCount += 1 }
    }

    /// Scrolls the scroll container `.key(key)` to `offset`.
    public mutating func scrollTo(_ key: String, offset: Vec2, animated: Bool = true) {
        scrollOffsetRequests.append(
            ScrollOffsetRequest(
                key: key,
                x: offset.x,
                y: offset.y,
                glide: animated ? MotionTokens.GLIDE : nil,
                anchor: false
            )
        )
    }

    /// Reveals a keyed element (including an unrealized virtual row) in its scroll viewports.
    public mutating func scrollIntoView(_ key: String) {
        scrollRevealRequests.append(.intoView(scope: nil, key: key))
    }

    /// Reveals `key` inside `scope` only.
    public mutating func scrollIntoViewIn(_ scope: String, _ key: String) {
        scrollRevealRequests.append(.intoView(scope: scope, key: key))
    }

    /// Reveals and vertically centers a keyed element or highlight.
    public mutating func scrollCenter(_ key: String) {
        scrollRevealRequests.append(.center(scope: nil, key: key, animated: true))
    }

    /// Vertically centers `key` inside `scope` only.
    public mutating func scrollCenterIn(_ scope: String, _ key: String) {
        scrollRevealRequests.append(.center(scope: scope, key: key, animated: true))
    }

    /// Instantly centers `key` inside `scope` only.
    public mutating func scrollCenterInInstant(_ scope: String, _ key: String) {
        scrollRevealRequests.append(.center(scope: scope, key: key, animated: false))
    }

    /// Glides the scroll viewport `key` (or nearest enclosing one) to its bottom.
    public mutating func scrollToBottom(_ key: String) {
        scrollBottomRequests.append((key, true))
    }

    /// Instantly jumps the scroll viewport `key` (or nearest enclosing one) to its bottom.
    public mutating func scrollToBottomInstant(_ key: String) {
        scrollBottomRequests.append((key, false))
    }

    /// Pages the scroll viewport `key` by `pages` pages (90% of viewport height per page).
    public mutating func scrollPage(_ key: String, _ pages: Int) {
        scrollPageRequests.append((key, pages))
    }

    /// Instantly moves the horizontal scroll viewport `key` to `x`.
    public mutating func scrollToX(_ key: String, _ x: Float) {
        scrollOffsetRequests.append(ScrollOffsetRequest(key: key, x: x, y: nil, glide: nil, anchor: false))
    }

    /// Instantly moves the vertical scroll viewport `key` to `y`.
    public mutating func scrollToY(_ key: String, _ y: Float) {
        scrollOffsetRequests.append(ScrollOffsetRequest(key: key, x: nil, y: y, glide: nil, anchor: false))
    }

    /// Glides the scroll viewport `key` to `(x, y)` using `MotionTokens.GLIDE`.
    public mutating func scrollTo(_ key: String, x: Float, y: Float) {
        scrollOffsetRequests.append(ScrollOffsetRequest(key: key, x: x, y: y, glide: MotionTokens.GLIDE, anchor: false))
    }

    /// Glides the scroll viewport `key` to `(x, y)` using `spring`.
    public mutating func scrollToWith(_ key: String, x: Float, y: Float, spring: Spring) {
        scrollOffsetRequests.append(ScrollOffsetRequest(key: key, x: x, y: y, glide: spring, anchor: false))
    }

    /// Instantly moves the scroll viewport `key` to `(x, y)`.
    public mutating func scrollToInstant(_ key: String, x: Float, y: Float) {
        scrollOffsetRequests.append(ScrollOffsetRequest(key: key, x: x, y: y, glide: nil, anchor: false))
    }

    /// Moves the vertical scroll viewport around `key` so its top sits `at` points below the viewport top.
    /// Instant; any momentum or glide stops. A virtual row that isn't mounted lands too: the jump
    /// goes where its list's estimates put it, which mounts it, and is placed again from its layout
    /// before the frame draws, the rows it mounts there showing at once.
    /// Pass `"row/mark"` to land a descendant element or text highlight, including one in an unmounted virtual row.
    public mutating func scrollKeyTo(_ key: String, at: Float) {
        scrollOffsetRequests.append(ScrollOffsetRequest(key: key, x: nil, y: at, glide: nil, anchor: true))
    }

    /// Holds the top edge of `key` in its drawn screen position across this commit.
    public mutating func keepOnScreen(_ key: String) {
        keepOnScreenKeys.append(key)
    }

    /// Merges another handler's transaction intent into `self` (`runtime/input/action.rs::merge`).
    public mutating func merge(_ one: Tx) {
        retainedInvalidations.append(contentsOf: one.retainedInvalidations)
        scrollRevealRequests.append(contentsOf: one.scrollRevealRequests)
        scrollBottomRequests.append(contentsOf: one.scrollBottomRequests)
        scrollPageRequests.append(contentsOf: one.scrollPageRequests)
        scrollOffsetRequests.append(contentsOf: one.scrollOffsetRequests)
        keepOnScreenKeys.append(contentsOf: one.keepOnScreenKeys)
        invalidateMemoPrefixes.append(contentsOf: one.invalidateMemoPrefixes)
        textFlights.append(contentsOf: one.textFlights)
        mergeLaunchGates(one)
        launches.append(contentsOf: one.launches)
        unclippedFlightsRequested = unclippedFlightsRequested || one.unclippedFlightsRequested
        if one.runtimeActions["clearSecretClipboard"] as? Bool == true { clearSecretClipboard() }
        if one.hasPendingCopy { supersedeCopy() }
        if let cb = one.clipboardWrite {
            clipboardWrite = cb
            runtimeActions[txSecretCopyKey] = nil
        }
        if one.runtimeActions[txSecretCopyKey] != nil {
            clipboardWrite = nil
            runtimeActions["richClipboardWrite"] = nil
        }
        pasteRequestCount = UInt8(clamping: Int(pasteRequestCount) + Int(one.pasteRequestCount))
        if let title = one.windowTitle { windowTitle = title }
        quitRequested = quitRequested || one.quitRequested
        blurFocusRequested = blurFocusRequested || one.blurFocusRequested
        if let fk = one.requestedFocusKey {
            if !one.focusAskedByReturn || requestedFocusKey == nil || focusAskedByReturn {
                requestedFocusScope = one.requestedFocusScope
                requestedFocusKey = fk
                requestedFocusVisible = one.requestedFocusVisible
                focusAskedByReturn = one.focusAskedByReturn
                focusAskedWhenShown = one.focusAskedWhenShown
            }
        }
        sentKeys.append(contentsOf: one.sentKeys)
        toggleMaximizedRequested = toggleMaximizedRequested || one.toggleMaximizedRequested
        if one.toggleFullScreenRequested { toggleFullScreen() }
        if let otherMinimizeOrder = one.minimizeOrder {
            minimizeOrder = max(minimizeOrder ?? 0, otherMinimizeOrder)
        }
        queuedReads.append(contentsOf: one.queuedReads)
        clipboardReads.append(contentsOf: one.clipboardReads)
        openUrlThenRequests.append(contentsOf: one.openUrlThenRequests)
        historyRequests.append(contentsOf: one.historyRequests)
        if let enabled = one.confirmLeaveRequest { confirmLeaveRequest = enabled }
        openFilesRequests.append(contentsOf: one.openFilesRequests)
        copyImageRequests.append(contentsOf: one.copyImageRequests)
        cancelPointerRequested = cancelPointerRequested || one.cancelPointerRequested
        stopScrollKeys.append(contentsOf: one.stopScrollKeys)
        if one.runtimeActions["fieldMenu.opened"] as? Bool == true || one.fieldMenuResolution != nil {
            fieldMenuResolution = one.fieldMenuResolution
        }
        if !one.dropFinishes.isEmpty { dropFinishes.append(contentsOf: one.dropFinishes) }
        if let dOp = one.dropOperationOverride { dropOperationOverride = dOp }
        if let dDesc = one.dropDescriptionOverride { dropDescriptionOverride = dDesc }
        requestPollRequested = requestPollRequested || one.requestPollRequested
        requestUrgentFrameRequested = requestUrgentFrameRequested || one.requestUrgentFrameRequested
        if let hold = one.holdFrameMaxSeconds {
            holdFrameMaxSeconds = mergeHoldDuration(current: holdFrameMaxSeconds, asked: hold)
        }
        hapticRequests.append(contentsOf: one.hapticRequests)
        pathRequests.append(contentsOf: one.pathRequests)
        addedFonts.append(contentsOf: one.addedFonts)
        if let op = one.keymapOperation { keymapOperation = op }
        cancelChordRequested = cancelChordRequested || one.cancelChordRequested
        dispatchedActions.append(contentsOf: one.dispatchedActions)
        if let emoji = one.emojiFamilyOverride { emojiFamilyOverride = emoji }
        if let scheme = one.colorSchemeRequest { colorSchemeRequest = scheme }
        if let backdrop = one.windowBackdropRequest { windowBackdropRequest = backdrop }
        if let anchor = one.resizeAnchorRequest { resizeAnchorRequest = anchor }
        if let limits = one.windowSizeLimitsRequest { windowSizeLimitsRequest = limits }
        if let ratio = one.windowAspectRatioRequest { windowAspectRatioRequest = ratio }
        if let edge = one.dragResizeWindowEdge { dragResizeWindowEdge = edge }
        if let fs = one.setFullScreenRequest { setFullScreen(fs) }
        if let edited = one.documentEditedRequest { documentEditedRequest = edited }
        if let file = one.representedFileRequest { representedFileRequest = file }
        if let mode = one.pointerModeSet { pointerModeSet = mode }
        if let provider = one.primarySelectionProvider { primarySelectionProvider = provider }
        traceEvents.append(contentsOf: one.traceEvents)
        traceChannels.append(contentsOf: one.traceChannels)
        let announcements = one.announcementRequests
        if !announcements.isEmpty { announcementRequests.append(contentsOf: announcements) }
        if let wakeList = one.runtimeActions["wakeAfterList"] as? [Double] {
            for wake in wakeList {
                wakeAfter(wake)
            }
        } else if let wake = one.runtimeActions["wakeAfter"] as? Double {
            wakeAfter(wake)
        }
        for (k, v) in one.runtimeActions where k != "wakeAfter" && k != "wakeAfterList" && k != "launchGates" {
            switch k {
            case Tx.familyFeatureKey:
                if let updates = v as? [Tx.FamilyFeatureUpdate] {
                    familyFeatureUpdates.append(contentsOf: updates)
                }
            case Tx.announcementsKey:
                break // Merged above, including the legacy single-announcement field.
            case "erasedActions":
                // Sheets, pickers and popups must survive a transaction merge in request order.
                if let added = v as? [ErasedRuntimeAction] {
                    var actions = runtimeActions[k] as? [ErasedRuntimeAction] ?? []
                    actions.append(contentsOf: added)
                    runtimeActions[k] = actions
                }
            case Tx.userPresenceKey:
                userPresenceCalls.append(contentsOf: one.userPresenceCalls)
            case Tx.wallWakesKey:
                wallWakes.append(contentsOf: one.wallWakes)
            case Tx.keyedWakesKey:
                for request in one.keyedWakes { keyedWakes.record(request) }
            case Tx.heldDragRecheckKey:
                heldDragRechecks.append(contentsOf: one.heldDragRechecks)
            case Tx.highlightReadsKey:
                if let added = v as? [HighlightRead] { highlightReads.append(contentsOf: added) }
            case Tx.animationCompletionsKey:
                if let added = v as? [AnimationCompletionRequest] { animationCompletions.append(contentsOf: added) }
            case CaptureRegistry.orphanKey:
                var existing = (runtimeActions[k] as? [CaptureRegistry.Slot]) ?? []
                if let added = v as? [CaptureRegistry.Slot] { existing.append(contentsOf: added) }
                runtimeActions[k] = existing
            case AfterPresentedRequest.key:
                var existing = (runtimeActions[k] as? [AfterPresentedRequest]) ?? []
                if let added = v as? [AfterPresentedRequest] { existing.append(contentsOf: added) }
                runtimeActions[k] = existing
            case Tx.prewarmKey:
                if let specs = v as? [ShaderSpec] { prewarmShaders(specs) }
            case Tx.gpuReadsKey:
                if let added = v as? [GpuResourcesRead] { gpuResourceReads.append(contentsOf: added) }
            case Tx.sentKeysKey:
                var existing = (runtimeActions[k] as? [KeyEvent]) ?? []
                if let added = v as? [KeyEvent] {
                    existing.append(contentsOf: added)
                }
                runtimeActions[k] = existing
            case Tx.scrollBarPagesKey:
                let base = scrollPageRequests.count - one.scrollPageRequests.count
                directScrollPages.formUnion(one.directScrollPages.map { base + $0 })
            case Tx.traceEventsKey, Tx.scrollReleaseKey:
                var existing = (runtimeActions[k] as? [String]) ?? []
                if let added = v as? [String] {
                    existing.append(contentsOf: added)
                }
                runtimeActions[k] = existing
            case Tx.traceChannelsKey:
                var existing = (runtimeActions[k] as? [TraceChannelRecord]) ?? []
                if let added = v as? [TraceChannelRecord] {
                    existing.append(contentsOf: added)
                }
                runtimeActions[k] = existing
            case Tx.shellKey:
                if let incoming = v as? Shell {
                    if let cur = runtimeActions[k] as? Shell, cur > incoming {
                        break
                    }
                    runtimeActions[k] = incoming
                }
            default:
                runtimeActions[k] = v
            }
        }
        commitKind = commitKind.merge(one.commitKind)
        followEdgeRequested = followEdgeRequested || one.followEdgeRequested
        liveTail.merge(one.liveTail)
        askedMotion = askedMotion || one.askedMotion
        if let m = one.motionSource { motionSource = m }
        if let cm = one.colorMotionSpring { colorMotionSpring = cm }
    }

    public mutating func setTitle(_ title: String) {
        windowTitle = title
    }

    public mutating func quit() {
        quitRequested = true
    }

    public mutating func flyText(_ source: String, to destination: String) {
        textFlights.append((source, destination))
    }

    public mutating func launch(_ source: String, to destination: String) {
        launches.append((source, destination))
    }

    public mutating func unclippedFlights() {
        unclippedFlightsRequested = true
    }

    /// Returns focus to `targetKey` (showing ring when `visible` is true) unless an explicit `.focus(...)` won this turn.
    public mutating func returnFocus(_ targetKey: String, visible: Bool = true) {
        if !blurFocusRequested && (requestedFocusKey == nil || focusAskedByReturn) {
            requestedFocusScope = nil
            requestedFocusKey = targetKey
            requestedFocusVisible = visible
            focusAskedByReturn = true
            focusAskedWhenShown = false
            blurFocusRequested = false
        }
    }

    /// Whether keyboard focus was showing its ring (`:focus-visible`) when this event arrived.
    public func focusVisible() -> Bool { focusVisibleAtEvent }

    /// Whether assistive technology (e.g. VoiceOver) is active (`Tx::assistive_technology`).
    public func assistiveTechnology() -> Bool { assistiveTechnologyActive }

    /// Event input timestamp in seconds (`Tx::input_time`).
    public func inputTime() -> Double? { eventInputTime }

    /// Whether this drag callback is a scheduled `dragRepeatAfter` tick (`Tx::drag_repeat`).
    public func dragRepeat() -> Bool { isDragRepeat }

    /// Dispatches a synthetic `KeyEvent` after the current handler completes (`Tx::send_key`).
    public mutating func sendKey(_ ev: KeyEvent) {
        sentKeys.append(ev)
    }

    /// Requests toggling the window's maximized/zoomed state (`Tx::toggle_maximized`).
    public mutating func toggleMaximized() {
        toggleMaximizedRequested = true
    }

    /// Requests toggling the window's native full-screen state (`Tx::toggle_full_screen`).
    public mutating func toggleFullScreen() {
        setFullScreenRequest = nil
        toggleFullScreenRequested = true
    }

    /// Posts an accessibility live-region announcement (`Tx::announce`).
    public mutating func announce(_ text: String, _ politeness: LiveRegionPoliteness = .polite) {
        guard text.unicodeScalars.contains(where: { !$0.properties.isWhitespace }) else { return }
        announcementRequests.append((text, politeness))
    }

    /// Requests opening `url` in the system browser (`Tx::open_url` Swift-case alias).
    public mutating func openURL(_ url: String) throws {
        try openUrl(url, sameTab: false)
    }

    /// Requests opening `url` in the same web tab (`Tx::open_url_same_tab` Swift-case alias).
    public mutating func openURLSameTab(_ url: String) throws {
        try openUrlSameTab(url)
    }

    /// Activation token provided by the desktop portal (e.g. Wayland) during a global shortcut callback (`Tx::activation_token`).
    public func activationToken() -> String? {
        shortcutActivationToken
    }

    /// Reads the topmost element at window point `(x, y)` after this handler completes (`Tx::element_at`).
    public mutating func elementAt<S>(
        _ x: Float,
        _ y: Float,
        _ body: @escaping (_ state: inout S, _ picked: Picked?, _ tx: inout Tx) -> Void
    ) {
        elementAtWith(x, y, pick: .default, body)
    }

    /// Reads the topmost element at `(x, y)` with `Pick` options (`Tx::element_at_with`).
    public mutating func elementAtWith<S>(
        _ x: Float,
        _ y: Float,
        pick: Pick,
        _ body: @escaping (_ state: inout S, _ picked: Picked?, _ tx: inout Tx) -> Void
    ) {
        enqueuePickRead(within: nil, x: x, y: y, pick: pick, body)
    }

    /// Reads the topmost element at `(x, y)` restricted to `within` (`Tx::element_at_in`).
    public mutating func elementAtIn<S>(
        _ within: String,
        x: Float,
        y: Float,
        _ body: @escaping (_ state: inout S, _ picked: Picked?, _ tx: inout Tx) -> Void
    ) {
        elementAtInWith(within, x: x, y: y, pick: .default, body)
    }

    /// Reads the topmost element at `(x, y)` restricted to `within` with `Pick` options (`Tx::element_at_in_with`).
    public mutating func elementAtInWith<S>(
        _ within: String,
        x: Float,
        y: Float,
        pick: Pick,
        _ body: @escaping (_ state: inout S, _ picked: Picked?, _ tx: inout Tx) -> Void
    ) {
        enqueuePickRead(within: within, x: x, y: y, pick: pick, body)
    }

    private mutating func enqueuePickRead<S>(
        within: String?,
        x: Float,
        y: Float,
        pick: Pick,
        _ body: @escaping (_ state: inout S, _ picked: Picked?, _ tx: inout Tx) -> Void
    ) {
        enqueueRead(TxPickRead(within: within, x: x, y: y, pick: pick) { stateBox, picked, tx in
            guard var typed = stateBox as? S else { return false }
            body(&typed, picked, &tx)
            stateBox = typed
            return true
        })
    }
}

/// Interaction tracks repaint without a view build. A view which reads an
/// interaction explicitly depends only on changes to that input.
internal final class PointerViewReads {
    let focus = ViewReadDependency()
    let hover = ViewReadDependency()
    let press = ViewReadDependency()
}

/// Read-only view-building context (`rune::Cx`).
public struct Cx<State> {
    private var _viewport: Vec2
    /// Passing the environment to another view is not a dependency on its size.
    internal var untrackedViewport: Vec2 { _viewport }
    public internal(set) var viewport: Vec2 {
        get {
            layoutCollector.viewportRead = true
            return _viewport
        }
        set {
            _viewport = newValue
        }
    }
    public internal(set) var pixelScale: Float
    public internal(set) var systemDark: Bool
    public internal(set) var reducedMotion: Bool
    public let windowFocused: Bool
    internal let snapshotFocusedKey: String?
    public var focusedKey: String? {
        pointerReads?.focus.record()
        return snapshotFocusedKey
    }
    internal let snapshotHoveredKey: String?
    internal var pointerReads: PointerViewReads?
    public var hoveredKey: String? {
        pointerReads?.hover.record()
        return snapshotHoveredKey
    }
    internal let snapshotPressedKey: String?
    public var pressedKey: String? {
        pointerReads?.press.record()
        return snapshotPressedKey
    }
    public let waker: Waker
    public var helpLook: HelpLook?
    internal let scrollLookup: (String) -> Vec2
    internal let scrollMaxLookup: (String) -> Vec2
    internal let viewportSizeLookup: (String) -> Vec2
    internal let contentSizeLookup: (String) -> Vec2
    internal let layoutRectLookup: (String) -> MotionRect?
    internal var envState = CxEnvironmentState()
    internal var providedScope: ProvidedScope?
    internal let layoutCollector: LayoutReadCollector
    /// Opt-in `Cx.tabIntoView()` (`f4853698b`, default `false`).
    internal var tabIntoViewEnabled: Bool = false
    /// Opt-in `Cx.focusIntoPopovers()` (`f4853698b`, default `false`).
    internal var focusIntoPopoversEnabled: Bool = false
    /// Opt-in `Cx.optionTab()` (`6e24c0447`, default `false`).
    internal var optionTabEnabled: Bool = false

    public init(
        viewport: Vec2,
        pixelScale: Float = 2.0,
        systemDark: Bool = true,
        reducedMotion: Bool = false,
        windowFocused: Bool = true,
        focusedKey: String? = nil,
        hoveredKey: String? = nil,
        pressedKey: String? = nil,
        waker: Waker = Waker(),
        helpLook: HelpLook? = nil,
        scrollLookup: @escaping (String) -> Vec2 = { _ in .zero },
        scrollMaxLookup: @escaping (String) -> Vec2 = { _ in .zero },
        viewportSizeLookup: @escaping (String) -> Vec2 = { _ in .zero },
        contentSizeLookup: @escaping (String) -> Vec2 = { _ in .zero },
        layoutRectLookup: @escaping (String) -> MotionRect? = { _ in nil }
    ) {
        self._viewport = viewport
        self.pixelScale = pixelScale
        self.systemDark = systemDark
        self.reducedMotion = reducedMotion
        self.windowFocused = windowFocused
        self.snapshotFocusedKey = focusedKey
        self.snapshotHoveredKey = hoveredKey
        self.snapshotPressedKey = pressedKey
        self.waker = waker
        self.helpLook = helpLook
        self.scrollLookup = scrollLookup
        self.scrollMaxLookup = scrollMaxLookup
        self.viewportSizeLookup = viewportSizeLookup
        self.contentSizeLookup = contentSizeLookup
        self.layoutRectLookup = layoutRectLookup
        self.layoutCollector = LayoutReadCollector()
    }

    internal init(
        viewport: Vec2,
        pixelScale: Float,
        systemDark: Bool,
        reducedMotion: Bool,
        windowFocused: Bool,
        focusedKey: String?,
        hoveredKey: String?,
        pressedKey: String?,
        waker: Waker,
        helpLook: HelpLook? = nil,
        scrollLookup: @escaping (String) -> Vec2,
        scrollMaxLookup: @escaping (String) -> Vec2 = { _ in .zero },
        viewportSizeLookup: @escaping (String) -> Vec2 = { _ in .zero },
        contentSizeLookup: @escaping (String) -> Vec2 = { _ in .zero },
        layoutRectLookup: @escaping (String) -> MotionRect? = { _ in nil },
        layoutCollector: LayoutReadCollector
    ) {
        self._viewport = viewport
        self.pixelScale = pixelScale
        self.systemDark = systemDark
        self.reducedMotion = reducedMotion
        self.windowFocused = windowFocused
        self.snapshotFocusedKey = focusedKey
        self.snapshotHoveredKey = hoveredKey
        self.snapshotPressedKey = pressedKey
        self.waker = waker
        self.helpLook = helpLook
        self.scrollLookup = scrollLookup
        self.scrollMaxLookup = scrollMaxLookup
        self.viewportSizeLookup = viewportSizeLookup
        self.contentSizeLookup = contentSizeLookup
        self.layoutRectLookup = layoutRectLookup
        self.layoutCollector = layoutCollector
    }

    public func isFocused(_ key: String) -> Bool {
        matchesAuthoredKey(focusedKey, key)
    }

    public func isHovered(_ key: String) -> Bool {
        matchesAuthoredKey(hoveredKey, key)
    }

    public func isPressed(_ key: String) -> Bool {
        matchesAuthoredKey(pressedKey, key)
    }

    public func scrollOffset(of key: String) -> Vec2 {
        scrollLookup(key)
    }
    public func scrollMax(of key: String) -> Vec2 {
        scrollMaxLookup(key)
    }

    public func viewportSize(of key: String) -> Vec2 {
        viewportSizeLookup(key)
    }

    public func contentSize(of key: String) -> Vec2 {
        contentSizeLookup(key)
    }

    public func layoutRect(of key: String) -> MotionRect? {
        layoutRectLookup(key)
    }

    public func layoutSize(of key: String) -> Vec2? {
        guard let r = layoutRectLookup(key) else { return nil }
        return Vec2(r.width, r.height)
    }

    public mutating func setHelpLook(_ look: HelpLook) {
        helpLook = look
        envState.defaults.help = look
    }
}

/// Accessibility / semantic role tag (`rune::RoleTag`).
public enum ElementRole: String, Sendable, Hashable, Codable {
    /// A layout-only container. Its accessible children belong to the nearest semantic parent.
    case presentation = "none"
    case group = "group"
    case scrollView = "scroll-view"
    case text = "text"
    case button = "button"
    case checkbox = "checkbox"
    case switchControl = "switch"
    case radio = "radio"
    case tab = "tab"
    case textInput = "textbox"
    case slider = "slider"
    case progress = "progressbar"
    case listItem = "listitem"
    case note = "note"
    case descriptionList = "description-list"
    case term = "term"
    case definition = "definition"
    case heading = "heading"
    case dialog = "dialog"
    case alertDialog = "alertdialog"
    case menuBar = "menubar"
    case menu = "menu"
    case menuItem = "menuitem"
    case image = "img"
    case figure = "figure"
    case icon = "icon"
    case separator = "separator"
    case combobox = "combobox"
    case listbox = "listbox"
    case option = "option"
    case tree = "tree"
    case treeItem = "treeitem"
    case grid = "grid"
    case treeGrid = "treegrid"
    case row = "row"
    case gridCell = "gridcell"
    case cell = "cell"
    case rowHeader = "rowheader"
    case columnHeader = "columnheader"
    case radiogroup = "radiogroup"
    case tabList = "tablist"
    case tooltip = "tooltip"
    case alert = "alert"
    case region = "region"
    case main = "main"
    case navigation, banner, complementary, form, search
    case contentInfo = "contentinfo"
    case link = "link"
    case toolbar = "toolbar"
    case splitter = "splitter"
    case status = "status"
    case list = "list"
    case menuItemCheckbox = "menu-item-check-box"
    case menuItemRadio = "menu-item-radio"
    case passwordInput = "password-input"
    case multilineTextInput = "multiline-text-input"
    case mark = "mark"
    case code = "code"
    case blockquote = "blockquote"
    case table = "table"
    case searchbox = "searchbox"
    case spinbutton = "spinbutton"
    case article = "article"
    case terminal = "terminal"
    case document = "document"
    case window = "window"
    case canvas = "canvas"
    case tabPanel = "tabpanel"
    case rowGroup = "rowgroup"
    case timer = "timer"
    case meter = "meter"
}

/// Live property binding entry attached to an `El`.
struct BoundLiveProperty: Sendable {
    enum Target: Sendable, Hashable {
        case opacity
        case scale
        case rotation
        case rotateY
        case rotateX
        case motionBlur
        case motionBlurAffine
        case width
        case height
        case widthFrac
        case heightFrac
        case blur
        case offset
        case fill
        case rect
        case trim
        case textColor
        case borderColor
        case shadowColor
        case gradientTop
        case gradientBottom
        case conicAngle
        case dashPhase
        case iconProgress

        /// Match the destination of each live property before constructing
        /// the track, so a spring never heads past a clamped endpoint.
        func destination(_ lanes: MotionLanes) -> MotionLanes {
            switch self {
            case .opacity, .iconProgress: MotionLanes(min(1, max(0, lanes.l0)))
            case .blur, .scale, .widthFrac, .heightFrac: MotionLanes(max(0, lanes.l0))
            case .rotateY, .rotateX, .conicAngle, .dashPhase: MotionLanes(lanes.l0.isFinite ? lanes.l0 : 0)
            default: lanes
            }
        }
    }

    var target: Target
    var source: LiveSource
    var enter: Anim<Float>?
    var leave: Anim<Float>?

    func peekF32() -> Float? {
        source.peekF32()
    }
}

/// Type-erased event handlers parameterized on app `State`.
public struct ElementHandlers<State> {
    #if DEBUG
    internal var registrationSites: [PerfRegistration.Handler: PerfRegistration] = [:]
    #endif
    public var onAnimComplete: ((inout State, UInt64, Bool, inout Tx) -> Void)?
    public var onPress: TxHandler?
    var modifiedPresses: [ModifiedPress] = []
    public var onPressingChange: ((inout State, Bool, inout Tx) -> Void)?
    /// Swift's click spelling shares the primary press slot with erased handlers.
    public var onClick: ((inout State, inout Tx) -> Void)? {
        get { onPress?.action() }
        set { onPress = newValue.map(TxHandler.init) }
    }
    public var onClickPress: ((inout State, PointerPress, inout Tx) -> Void)?
    public var onDoubleClick: ((inout State, inout Tx) -> Void)?
    public var onSecondaryClick: ((inout State, PointerPress, inout Tx) -> Void)?
    internal var systemContextMenu: SystemContextMenuSpec?
    public var onMiddlePress: ((inout State, inout Tx) -> Void)?
    public var onPointerDown: ((inout State, PointerPress, inout Tx) -> Void)?
    public var onPointerUp: ((inout State, PointerPress, inout Tx) -> Void)?
    public var onPointerMove: ((inout State, PointerPress, inout Tx) -> Void)?
    public var onHover: ((inout State, Bool, inout Tx) -> Void)?
    public var onHoverChange: ((inout State, Bool, inout Tx) -> Void)?
    public var hoverDelay: (enter: Float, leave: Float) = (0, 0)
    public var onDrag: ((inout State, Drag, inout Tx) -> Void)? {
        didSet { mutableDrag = nil }
    }
    internal var mutableDrag: ((inout State, inout Drag, inout Tx) -> Void)?
    public var onDragEnd: ((inout State, Bool, inout Tx) -> Void)?
    public var drop: DropSpec<State>?
    /// `El.onDropFileHandles` / `El.onDropRejectedFileHandles` (upstream bf28c3b5a).
    public var dropFileHandles: DropFileHandlesSpec<State>? = nil
    public var dragOut: ((State) -> DragItem?)?
    public var dragThreshold: Float?
    /// `El.touchDragsAtOnce` (`Handlers::touch_at_once`).
    public var touchAtOnce: Bool = false
    public var pressOnDown: Bool = false
    public var controlClickPresses: Bool = false
    public var onDragStart: ((inout State, inout Tx) -> Void)?
    public var onDragOutEnd: ((inout State, DragOutcome, inout Tx) -> Void)?
    public var onKey: ((inout State, KeyEvent, inout Tx) -> Bool)?
    var keymap: ElementKeymap?
    public var onKeyUp: ((inout State, KeyEvent, inout Tx) -> Bool)?
    public var onPhysicalInput: ((inout State, PhysicalInput, inout Tx) -> Bool)?
    internal var gestureArenaSetup: ((GestureArena) -> Void)?
    internal var onGestureArena: ((inout State, ArenaOutput, inout Tx) -> Void)?
    public var onTouch: ((inout State, TouchContact, inout Tx) -> Bool)?
    public var onLongPress: ((inout State, PointerEvent, inout Tx) -> Void)?
    public var onLongPressDrag: ((inout State, inout Drag, inout Tx) -> Void)?
    public var longPressDelay: Double?
    public var clickSlop: Float?
    internal var hasLongPress: Bool { onLongPress != nil || onLongPressDrag != nil }
    public var onWheel: ((inout State, WheelEvent, inout Tx) -> Bool)?
    public var onMagnify: ((inout State, MagnifyEvent, inout Tx) -> Bool)?
    public var onRotate: ((inout State, RotateEvent, inout Tx) -> Bool)?
    public var onSmartMagnify: ((inout State, Float, Float, inout Tx) -> Bool)?
    public var onButton: ((inout State, PointerButton, inout Tx) -> Bool)?
    public var pointerButtons: Set<PointerButton>?

    /// The mounted view may supply limits and Return behavior without changing
    /// the underlying editor. An optional lens can disappear between callbacks.
    public typealias EditLens = (get: (State) -> TextEdit, set: (inout State, TextEdit) -> Void)
    public var editLens: EditLens? {
        get { boundEditLens }
        set {
            modelEditLens = newValue
            editReadsStoredValue = false
            editIsAvailable = nil
            bindEditReader()
        }
    }
    internal private(set) var modelEditLens: EditLens?
    /// Only a direct stored key path can be sampled outside a semantic
    /// projection. A custom getter may call back into the runtime.
    internal fileprivate(set) var editReadsStoredValue = false
    internal var editIsAvailable: ((State) -> Bool)?
    private var boundEditLens: EditLens?
    fileprivate var fieldSingleLine: Bool? {
        didSet { if fieldSingleLine != oldValue { bindEditReader() } }
    }
    internal var fieldSubstitutionSource: FieldSubstitutionSource? {
        didSet { if fieldSubstitutionSource != oldValue { bindEditReader() } }
    }
    internal var fieldInputBudget: InputBudget? {
        didSet { if fieldInputBudget != oldValue { bindEditReader() } }
    }
    internal var fieldReturnInsertsNewline: Bool? {
        didSet { if fieldReturnInsertsNewline != oldValue { bindEditReader() } }
    }

    internal func activeEditLens(in state: State) -> EditLens? {
        editIsAvailable?(state) == false ? nil : boundEditLens
    }

    private mutating func bindEditReader() {
        guard let model = modelEditLens else { boundEditLens = nil; return }
        let singleLine = fieldSingleLine
        let limit = fieldInputBudget
        let newlines = fieldReturnInsertsNewline
        let substitutions = fieldSubstitutionSource
        boundEditLens = (get: { state in
            var edit = model.get(state)
            edit.applyFieldLineMode(singleLine: singleLine)
            if let limit { edit.inputBudget = limit }
            if let newlines { edit.returnInsertsNewline = newlines }
            edit.fieldSubstitutionSource = substitutions ?? .inherited
            return edit
        }, set: { state, updated in
            var edit = updated
            edit.fieldSubstitutionSource = nil
            if limit != nil || newlines != nil {
                let original = model.get(state)
                if limit != nil { edit.inputBudget = original.inputBudget }
                if newlines != nil { edit.returnInsertsNewline = original.returnInsertsNewline }
            }
            model.set(&state, edit)
        })
    }

    /// Temporarily mount input options for a callback that receives the application
    /// model directly, including callbacks that remove the optional editor.
    internal func withEditOverrides<Result>(
        in state: inout State,
        _ body: (inout State) throws -> Result
    ) rethrows -> Result {
        let changeBudget = fieldInputBudget != nil
        let changeReturn = fieldReturnInsertsNewline != nil
        guard let model = modelEditLens,
              let active = activeEditLens(in: state) else { return try body(&state) }
        let original = model.get(state)
        guard changeBudget || changeReturn || fieldSubstitutionSource != nil || original.automaticSubstitutions.any() else { return try body(&state) }
        model.set(&state, active.get(state))
        defer {
            if editIsAvailable?(state) != false {
                var current = model.get(state)
                if changeBudget { current.inputBudget = original.inputBudget }
                if changeReturn { current.returnInsertsNewline = original.returnInsertsNewline }
                current.fieldSubstitutionSource = original.fieldSubstitutionSource
                model.set(&state, current)
            }
        }
        return try body(&state)
    }

    /// Looking up a focused field runs on every commit. Only request a model
    /// write when focus or line mode changes, preserving window-local edits.
    internal func syncEditLineMode(
        in state: State, secure: Bool, identity: inout EditorFocusIdentity?,
        write: (TextEdit, EditLens) -> Void
    ) -> (count: Int, multiline: Bool)? {
        guard let model = modelEditLens, editIsAvailable?(state) != false else { return nil }
        var edit = model.get(state)
        let previousMode = edit.multiline
        edit.applyFieldLineMode(singleLine: fieldSingleLine)
        var changed = edit.multiline != previousMode
        if !edit.focused {
            edit.focused = true
            edit.breakHistoryGroup()
            changed = true
        }
        identity = edit.focusIdentity
        if changed { write(edit, model) }
        return secure || edit.isSecure ? (edit.text.count, edit.multiline) : nil
    }

    public var onInputPress: ((inout State, InputPress, inout Tx) -> Bool)?
    public var onInputKey: ((inout State, KeyEvent, inout Tx) -> Bool)?
    public var onTextChange: ((inout State, String, inout Tx) -> Void)?
    public var onTextSubmit: ((inout State, String, inout Tx) -> Void)?
    public var onLink: ((inout State, String, inout Tx) -> Void)?
    public var onLinkSecondary: ((inout State, String, PointerPress, inout Tx) -> Void)?
    public var onPillSecondary: ((inout State, String, PointerPress, inout Tx) -> Bool)?
    public var modalDismiss: ((inout State, inout Tx) -> Void)?
    /// `El.onEscape` (`#2984`): closes this open surface (e.g. a popover) on unmodified Escape.
    public var onEscape: ((inout State, inout Tx) -> Void)?
    public var onBackGesture: BackGestureHandler<State>?
    public var onMagicTap: MagicTapHandler<State>?
    /// `El.keyLayer` / `El.keyLayerUp` (`1e4bd1e79`): popup key routing while focus stays elsewhere.
    public var keyLayer: ((inout State, KeyEvent, inout Tx) -> Bool)?
    public var keyLayerUp: ((inout State, KeyEvent, inout Tx) -> Bool)?
    // Sparse, copy-on-write storage for the three window menu routes.
    internal var menuKeys: [MenuKeyRoute: KeyHandler] = [:]
    public var onStep: ((inout State, Int, inout Tx) -> Void)?
    public var onStepLimit: ((inout State, Bool, inout Tx) -> Void)?

    internal var atBottomReport: ((inout State, Bool) -> Bool)?
    internal var farFromBottomReport: (min: Float, frameKey: String?, handler: (inout State, Bool) -> Bool)?

    internal var nearTopReport: (threshold: Float, handler: (inout State, Bool) -> Bool)?

    public var onNearTop: (threshold: Float, handler: (inout State, Bool) -> Void)? {
        get { nearTopReport.map { spec in
            (spec.threshold, { state, near in _ = spec.handler(&state, near) })
        } }
        set { nearTopReport = newValue.map { spec in
            (max(0, spec.threshold), { state, near in spec.handler(&state, near); return true })
        } }
    }

    public var onAtBottom: ((inout State, Bool) -> Void)? {
        get { atBottomReport.map { report in { state, at in _ = report(&state, at) } } }
        set { atBottomReport = newValue.map { handler in { state, at in handler(&state, at); return true } } }
    }

    public var onFarFromBottom: (min: Float, frameKey: String?, handler: (inout State, Bool) -> Void)? {
        get { farFromBottomReport.map { spec in
            (spec.min, spec.frameKey, { state, far in _ = spec.handler(&state, far) })
        } }
        set { farFromBottomReport = newValue.map { spec in
            (spec.min, spec.frameKey, { state, far in spec.handler(&state, far); return true })
        } }
    }
    public var onScrollOffset: ((ScrollPos) -> Void)?
    internal var scrollChrome: (any ScrollChromeDriver)?
    public var onScroll: ((inout State, ScrollPos, inout Tx) -> Void)?
    public var onScrollOffsetToken: UInt64 = 0
    public var onVisibleRows: ((inout State, Range<Int>) -> Bool)?
    public var onFullyVisibleRows: ((inout State, Range<Int>) -> Bool)?
    public var onVisibleRowsDetail: ((inout State, VisibleRows) -> Bool)?
    public var onDrawnLayout: ((inout State, [Float], inout Tx) -> Void)?
    public var onVisible: ((inout State, Bool, inout Tx) -> Void)?
    internal var onIntersection: IntersectionObserver<State>?
    public var onPaste: ((inout State, String, inout Tx) -> Void)?
    public var onPasteContent: ((inout State, ClipboardContent, inout Tx) -> Void)?
    public var onInputPaste: ((inout State, ClipboardContent, inout Tx) -> Bool)?
    public var onLayout: ((inout State, [Float], inout Tx) -> Void)?
    internal var onLayoutExact = false
    public var onScreenLayout: ((inout State, [Float], inout Tx) -> Void)?
    internal var drawnRectSink: DrawnRectSink?
    public var drawnRectUpdate: ((MotionRect) -> Bool)? {
        // An arbitrary callback cannot be replayed without a full frame.
        didSet { drawnRectSink = nil }
    }
    public var onBackgroundPress: ((inout State, PointerPress, inout Tx) -> Void)?
    internal var hasPress: Bool { onClick != nil || onClickPress != nil || onBackgroundPress != nil }
    public var onInputChange: ((inout State, String, inout Tx) -> Bool)?
    public var onSpellcheckEnabled: Bool? = nil
    public var onSpellcheck: ((inout State, Bool, inout Tx) -> Void)?
    public var onSpellcheckLanguages: ((inout State, [String], inout Tx) -> Void)?

    // Wave 1A/1B handler slots
    public var onFocusLost: ((inout State, inout Tx) -> Void)?
    public var onFocusChange: ((inout State, Bool, inout Tx) -> Void)?
    public var onFocusWithinChange: ((inout State, Bool, inout Tx) -> Void)?
    public var onKeyPreview: ((inout State, KeyEvent, inout Tx) -> Bool)?
    public var onAnyPress: ((inout State, PointerButton, PointerEvent, inout Tx) -> Void)?
    public var edgeDrags: [SwipeEdge: (width: Float, handler: (inout State, inout Drag, inout Tx) -> Void)] = [:]
    public var onMount: ((inout State, inout Tx) -> Void)?
    public var onSetValue: ((inout State, Double, inout Tx) -> Void)?
    public var onInputCopy: ((inout State, Bool, inout Tx) -> ClipboardContent?)?
    public var onInputSelection: ((inout State, inout Tx) -> Void)?
    public var onPillPress: ((inout State, String, PointerPress, inout Tx) -> Bool)?
    public var onLinkHover: ((inout State, String?, [Float]?, inout Tx) -> Void)?
    public var onLinkFocus: ((inout State, String?, [Float]?, inout Tx) -> Void)?
    public var onFieldMenu: (
        build: (inout State, FieldMenuContext, PopupMenu) -> PopupMenu,
        onPick: (inout State, String, FieldMenuContext, inout Tx) -> Void
    )?
    public var onA11yActions: [(name: String, label: String, handler: (inout State, inout Tx) -> Void)] = []
    public var pointerLockHandler: ((inout State, Vec2, inout Tx) -> Void)?
    public var onPathBind: ((String, inout PathBind<State>) -> Void)?

    public init() {}
}

/// What `El.bindPath` can attach once an element's resolved tree path is known: chained
/// pointer, hover, and scroll-offset handlers, plus overlay children (`rune::PathBind`).
public final class PathBind<State> {
    #if DEBUG
    internal var hoverSite: PerfRegistration?
    #endif
    public var onPointerMove: ((PointerEvent, inout Tx) -> Void)?
    public var onHoverChange: ((Bool, inout Tx) -> Void)?
    public var onScrollOffset: ((ScrollPos) -> Void)?
    internal var scrollChrome: (any ScrollChromeDriver)?
    public var children: [El<State>]

    public init(
        onPointerMove: ((PointerEvent, inout Tx) -> Void)? = nil,
        onHoverChange: ((Bool, inout Tx) -> Void)? = nil,
        onScrollOffset: ((ScrollPos) -> Void)? = nil,
        children: [El<State>] = []
    ) {
        self.onPointerMove = onPointerMove
        self.onHoverChange = onHoverChange
        self.onScrollOffset = onScrollOffset
        self.children = children
    }

    /// Chains a state-agnostic pointer-move observer (`PathBind::on_pointer_move_any`).
    @discardableResult
    public func onPointerMoveAny(_ handler: @escaping (PointerEvent, inout Tx) -> Void) -> Self {
        if let prev = onPointerMove {
            onPointerMove = { event, tx in
                prev(event, &tx)
                let previous = tx.takeChainFlags()
                handler(event, &tx)
                tx.mergeChainFlags(previous)
            }
        } else {
            onPointerMove = handler
        }
        return self
    }

    /// Chains a state-agnostic hover-change observer (`PathBind::on_hover_change_any`).
    @discardableResult
    public func onHoverChangeAny(_ handler: @escaping (Bool, inout Tx) -> Void,
                                 file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> Self {
        #if DEBUG
        if hoverSite == nil { hoverSite = .init(file: file, line: line, column: column) }
        #endif
        if let prev = onHoverChange {
            onHoverChange = { inside, tx in
                prev(inside, &tx)
                let previous = tx.takeChainFlags()
                handler(inside, &tx)
                tx.mergeChainFlags(previous)
            }
        } else {
            onHoverChange = handler
        }
        return self
    }

    /// Chains a scroll-offset observer (`PathBind::on_scroll_offset`).
    @discardableResult
    public func onScrollOffset(_ handler: @escaping (ScrollPos) -> Void) -> Self {
        if let prev = onScrollOffset {
            onScrollOffset = { pos in
                prev(pos)
                handler(pos)
            }
        } else {
            onScrollOffset = handler
        }
        return self
    }

    /// Appends an overlay child to the bound node (`PathBind::child`).
    @discardableResult
    public func child(_ child: El<State>) -> Self {
        children.append(child)
        return self
    }

    /// Merges chained pointer, hover, and scroll-offset handlers into `handlers` (`merge_path_handlers`).
    public func mergeInto(_ handlers: inout ElementHandlers<State>) {
        if let next = onPointerMove {
            onPointerMove = nil
            if let prev = handlers.onPointerMove {
                handlers.onPointerMove = { state, press, tx in
                    prev(&state, press, &tx)
                    let previous = tx.takeChainFlags()
                    let ev = press.event(pressing: tx.pressing())
                    next(ev, &tx)
                    tx.mergeChainFlags(previous)
                }
            } else {
                handlers.onPointerMove = { _, press, tx in
                    let ev = press.event(pressing: tx.pressing())
                    next(ev, &tx)
                }
            }
        }
        if let next = onHoverChange {
            onHoverChange = nil
            #if DEBUG
            if handlers.registrationSites[.hoverChange] == nil {
                handlers.registrationSites[.hoverChange] = hoverSite
            }
            #endif
            if let prev = handlers.onHoverChange {
                handlers.onHoverChange = { state, inside, tx in
                    prev(&state, inside, &tx)
                    let previous = tx.takeChainFlags()
                    next(inside, &tx)
                    tx.mergeChainFlags(previous)
                }
            } else {
                handlers.onHoverChange = { _, inside, tx in
                    next(inside, &tx)
                }
            }
        }
        if let next = scrollChrome {
            scrollChrome = nil
            if let existing = handlers.scrollChrome {
                handlers.scrollChrome = nil
                nativeScrollChrome(existing).nativeScrollChrome(next)
            } else {
                handlers.scrollChrome = next
            }
        }
        if let next = onScrollOffset {
            onScrollOffset = nil
            if let prev = handlers.onScrollOffset {
                handlers.onScrollOffset = { pos in
                    prev(pos)
                    next(pos)
                }
            } else {
                handlers.onScrollOffset = next
            }
            handlers.onScrollOffsetToken = allocateScrollOffsetHandlerToken()
        }
    }
}

/// The child buffer produced by one memo build. A caller may modify the returned root or
/// its children. Swift's value semantics detach the child buffer on the first child edit.
final class MemoLayoutChildren<State> {
    struct Traits: OptionSet {
        let rawValue: UInt16
        static var virtual: Self { Self(rawValue: 1) }
        static var growth: Self { Self(rawValue: 2) }
        static var inputPills: Self { Self(rawValue: 4) }
        static var mutableLayout: Self { Self(rawValue: 8) }
        static var duplicateKeys: Self { Self(rawValue: 16) }
        static var mutableRowGeometry: Self { Self(rawValue: 32) }
        static var portal: Self { Self(rawValue: 64) }
        static var retainedRegion: Self { Self(rawValue: 128) }
        static var overlayTarget: Self { Self(rawValue: 256) }
        static var pixels: Self { Self(rawValue: 512) }
        static var surface: Self { Self(rawValue: 1024) }
        static var pathBinding: Self { Self(rawValue: 2048) }
        static var editLens: Self { Self(rawValue: 4096) }
        static var prepareText: Self { Self(rawValue: 8192) }
        /// Direct mutable access to Swift's public child array can replace arbitrary descendants.
        static var uncheckedChildren: Self { Self(rawValue: 32768) }
    }

    let children: [El<State>]
    let traits: Traits
    let duplicateSiblings: Bool
    let footprint: MemoFootprint

    /// Preorder indices are local to this child buffer. Nested owners retain
    /// their own keys and contribute only their descendant count.
    let labels: [Int: TextShapeKey]
    let descendantCount: Int
    let retainedSiblings: RetainedSiblingPlan?

    convenience init(_ children: [El<State>]) {
        var view = children
        self.init(scanning: &view, compact: false)
    }

    init(scanning children: inout [El<State>], compact: Bool, rootData: ElColdData<State>? = nil) {
        if compact { children.trimMemoCapacity() }
        duplicateSiblings = !KeyDiagnostics.uniqueSiblings(children)
        var traits: Traits = []
        var footprint = MemoFootprint(own: children.capacity * MemoryLayout<El<State>>.stride)
        // The owning memo charges its root separately. Seed this walk with
        // those identities so a reusable handler on a child is counted once.
        var handlerHeap = HandlerHeap()
        if let rootData { handlerHeap.include(rootData) }
        let rootHandlerBytes = handlerHeap.bytes
        var labels = [Int: TextShapeKey]()
        var count = 0
        let scale = MemoScope.current?.geometry.pixelScale ?? 1

        func inspect(_ child: borrowing El<State>) -> Bool {
            let ordinal = count
            count += 1
            footprint.charge(child)
            if let data = child._cold { handlerHeap.include(data) }
            if compact, child._cold?.memoLabelKey == nil, let key = child.staticMemoLabel(scale: scale) {
                labels[ordinal] = key
            }
            if child.virtualEstimate != nil || child.virtualRowsSource != nil || child._cold?.virtualItemsSource != nil {
                traits.insert(.virtual)
            }
            if child.growthSpec != nil || child.foldGlideSpec != nil { traits.insert(.growth) }
            if child._cold?.portalData?.entries.isEmpty == false { traits.insert(.portal) }
            if child._cold?.portalData?.overlayTarget != nil { traits.insert(.overlayTarget) }
            if child.hasEditLens {
                traits.insert(.mutableLayout)
                if child.hasAutoLineWidgets { traits.insert(.mutableRowGeometry) }
                if child.hasPillPresentation {
                    traits.insert(.inputPills)
                }
            }
            // An editor may become secure without replacing its lens.
            // Later modifiers may also disqualify an otherwise live label.
            if child.hasEditLens || child.isSecure || (child.liveText != nil && child.liveTextConflict != nil) {
                traits.insert(.prepareText)
            }
            let fitsContent = child.anchor?.fit == true || child.layout.aspectFit != nil
            let hasPixels = child.pixelsPayload != nil
            if fitsContent || hasPixels { traits.insert(.mutableRowGeometry) }
            if child.liveText != nil || child.hasLiveSize || child._cold?.inlineBoxes != nil || child.isSecure || fitsContent || (hasPixels && child.layout.aspectRatio == nil &&
                    ((child.layout.width == .auto) != (child.layout.height == .auto))) {
                traits.insert(.mutableLayout)
            }
            if let nested = child.memoLayoutChildren, nested.matches(child.children) {
                traits.formUnion(nested.traits)
                footprint.includeShared(nested.footprint)
                if child.virtualEstimate == nil && nested.duplicateSiblings { traits.insert(.duplicateKeys) }
                count += nested.descendantCount
                return false
            }
            if child.virtualEstimate == nil && !KeyDiagnostics.uniqueSiblings(child.children) {
                traits.insert(.duplicateKeys)
            }
            return !child.children.isEmpty
        }

        // Move each child buffer out of its parent until its visit ends.
        // This preserves unique storage during compaction without adding a
        // recursion limit to deep declarative trees.
        var stack: [(siblings: [El<State>], next: Int)] = []
        var siblings: [El<State>] = []
        swap(&siblings, &children)
        var index = 0
        while true {
            if index == siblings.count {
                guard var parent = stack.popLast() else { break }
                if compact { swap(&siblings, &parent.siblings[parent.next - 1].children) }
                siblings = parent.siblings
                index = parent.next
                continue
            }
            if compact, siblings[index]._cold?.richSpans != nil || siblings[index]._cold?.portalData?.entries.isEmpty == false {
                siblings[index].trimMemoText()
            }
            let descend = inspect(siblings[index])
            index += 1
            guard descend else { continue }
            var nested: [El<State>] = []
            if compact {
                swap(&nested, &siblings[index - 1].children)
                nested.trimMemoCapacity()
            } else {
                nested = siblings[index - 1].children
            }
            footprint.own += nested.capacity * MemoryLayout<El<State>>.stride
            stack.append((siblings, index))
            siblings = nested
            index = 0
        }
        swap(&children, &siblings)
        self.children = children
        self.labels = labels
        descendantCount = count
        footprint.own += labels.capacity * (MemoryLayout<Int>.stride + MemoryLayout<TextShapeKey>.stride)
        if footprint.hasPathBinding { traits.insert(.pathBinding) }
        if footprint.hasSurface { traits.insert(.surface) }
        if footprint.hasPixels { traits.insert(.pixels) }
        if footprint.hasRetained { traits.insert(.retainedRegion) }
        if footprint.hasEditor { traits.insert(.editLens) }
        footprint.handlerBytes += handlerHeap.bytes - rootHandlerBytes
        self.footprint = footprint
        self.traits = traits
        retainedSiblings = footprint.hasRetained && !duplicateSiblings && !traits.contains(.duplicateKeys)
            ? RetainedSiblingPlan(children) : nil
    }

    func matches(_ current: [El<State>]) -> Bool {
        guard current.count == children.count else { return false }
        return children.withUnsafeBufferPointer { original in
            current.withUnsafeBufferPointer { $0.baseAddress == original.baseAddress }
        }
    }
}

// Large optional values stay shared when an unrelated cold property changes.
private final class ElColdValue<Value> {
    let value: Value
    init(_ value: Value) { self.value = value }
}

@propertyWrapper
struct ElColdOptional<Value> {
    private var storage: ElColdValue<Value>?

    init(wrappedValue: Value?) {
        storage = wrappedValue.map(ElColdValue.init)
    }

    var wrappedValue: Value? {
        get { storage?.value }
        set { storage = newValue.map(ElColdValue.init) }
    }
}

package enum FixedUnifiedLineKind: Hashable, Sendable {
    case context, deletion, addition
}

/// A component can have an implementation key in Swift but be identified
/// solely by its sibling position in the portable inspection tree.
struct TraceIdentity: Sendable {
    var key: String?
}

final class ElColdData<State> {
    var overscrollY: OverscrollBehavior = .auto
    var overscrollX: OverscrollBehavior = .auto
    var virtualVisibleInset: Vec2?
    var keyboardDismissMode: KeyboardDismissMode = .none
    var dragSelectionEnabled = true
    var spellcheckSkippedRanges: [Range<Int>] = []
    var fieldSubstitutions: FieldSubstitutionSource?
    @ElColdOptional var portalData: ElementPortal<State>? = nil
    var retainedPathBinding = false
    var retainedChildIndex: Int?
    var retainedRegion: RetainedSpec<State>?
    var freezeWhileSelected: Bool? = nil
    @ElColdOptional var liveTextLayout: LiveTextLayout? = nil
    var caretRowStops = false
    var tabAlways = false
    var focusRingExclusions: [String] = []
    var focusRingAlways = false
    var scrollXWheelEnabled = false
    var clipFadeOnlyWhileMoving = false
    var memoShared: MemoSharedBuffers = []
    var nativeView: NativeView?
    @ElColdOptional var retainedLayerSpec: RetainedLayerSpec? = nil
    @ElColdOptional var memoInspection: ElementMemo? = nil
    var groupScale: Float? = nil
    var hoverScale: Float? = nil
    var groupRadius: Float? = nil
    var hoverRadius: Float? = nil
    var groupBorder: Color? = nil
    var groupFill: Color? = nil
    var fieldMenuDisabled = false
    @ElColdOptional var caretStyle: CaretStyle? = nil
    var trailingSpaceOnDoubleClick: Bool? = nil
    var fieldReturnInsertsNewline: Bool? = nil
    @ElColdOptional var fieldInputBudget: InputBudget? = nil
    var clipAxes: ClipAxes = .both
    var textDecorations: [TextDecoration] = []
    @ElColdOptional var mask: LinearMask? = nil
    @ElColdOptional var motionBlur: MotionBlur? = nil
    var blendMode: BlendMode = .normal
    @ElColdOptional var backdropColorMatrix: ColorMatrix? = nil
    @ElColdOptional var colorMatrix: ColorMatrix? = nil
    var ignoresInvertColors: Bool?
    var shadowOutside = false
    var screenUnits = ScreenUnitOverride()
    @ElColdOptional var childExitOpacityMotionAnim: Anim<Float>? = nil
    @ElColdOptional var childExitMotionAnim: Anim<Float>? = nil
    @ElColdOptional var transitionOpacityMotionAnims: (enter: Anim<Float>, exit: Anim<Float>)? = nil
    var exitDelay: Float = 0
    var slant: Float = 0
    var perspective: Float = 1000
    @ElColdOptional var rotateYMotionAnim: Anim<Float>? = nil
    @ElColdOptional var rotateXMotionAnim: Anim<Float>? = nil
    var rotateY: Float = 0
    var rotateX: Float = 0
    @ElColdOptional var transform3D: SubtreeTransform3D? = nil
    @ElColdOptional var affine: SubtreeTransform? = nil
    var fixedUnifiedLineKind: FixedUnifiedLineKind?
    var memoLayoutChildren: MemoLayoutChildren<State>?
    var inheritsSecureText = false
    var pixelSnapEnabled: Bool = true
    var pixelSnapOffsetEnabled: Bool = true
    var clipRadius: Float? = nil
    var clipCorners: Corners? = nil
    var clipFade: SIMD4<Float>? = nil
    var scrollEdgeFadeWidth: Float = 0
    var scrollFadeStyle: ScrollFadeStyle = .smooth
    var scrollMarginPts: Float = 0
    var scrollAnchorEnabled: Bool = false
    /// `El::wheel_scrolls`: viewport key scrolled by a wheel over this element (`#1214`).
    var wheelScrollsTarget: String? = nil
    var stickyConfig: StickyConfig? = nil
    @ElColdOptional var growthSpec: GrowthSpec? = nil
    var isStreaming: Bool = false
    var isArrivesWhole: Bool = false
    var joinedRowFaceKey: String?
    @ElColdOptional var growthReveal: GrowthReveal?
    var textReveal: Float = -1.0
    var foldGlideSpec: FoldGlide? = nil
    var virtualEstimate: Float? = nil
    var virtualRowsSource: VirtualRowSource<State>? = nil
    var authoredByteExactKey: String? = nil
    var virtualRowsVersion: UInt64? = nil
    var focusSelected: Bool = false
    var revealSelected: Bool = false

    var pressColor: Color? = nil
    var pressScaleFactor: Float? = nil
    var isHoverGroup: Bool = false
    var hoverGroupShare: String? = nil
    var isHoverAlone: Bool = false
    @ElColdOptional var hoverMotion: (enter: Anim<Float>, exit: Anim<Float>)? = nil
    @ElColdOptional var hoverWithin: (enter: Anim<Float>, exit: Anim<Float>)? = nil
    var groupOpacity: (rest: Float, hovered: Float)? = nil
    var groupColor: Color? = nil
    var isDissolve: Bool = false
    var drawnRectLive: Live<MotionRect>? = nil
    var focusRingColor: Color? = nil
    var focusRingWidth: Float = 2.0
    var focusRingOffset: Float = 2.0
    var focusReturnKey: String? = nil
    var modalClickOutside: Bool = false
    var tabIndex: Int? = nil
    var isDefaultButton: Bool = false
    var noFocusRing: Bool = false
    var focusRequested: Bool = false
    var focusHighlightColor: Color? = nil
    @ElColdOptional var focusWithinRing: (width: Float, offset: Float, color: Color)? = nil
    var focusWithinKeyboard: Bool = false
    var focusWithinFlat: Bool = false
    var focusFollows: Bool = false

    var a11yLabelStorage: CowText? = nil
    var a11yHelp: String? = nil
    var helpWhenTruncated: Bool = false
    var helpSide: Side? = nil
    var helpOpen: Bool = false
    var a11ySelected: String? = nil
    @ElColdOptional var a11yProxy: AccessibilityProxy? = nil
    var a11yExpanded: Bool? = nil
    var a11yLevel: Int? = nil
    var itemSelected: Bool = false
    var a11yDescriptionStorage: CowText? = nil
    var a11yValue: String? = nil
    @ElColdOptional var largeContent: LargeContentSpec? = nil
    @ElColdOptional var a11yRange: A11yRange? = nil
    var a11yChecked: A11yChecked? = nil
    var a11yDisabled: Bool = false
    var isA11yHidden: Bool = false
    var a11yActiveDescendant: String? = nil
    var a11yLabelledByStorage: CowText? = nil
    var a11yDescribedByStorage: CowText? = nil
    var a11yBusy: Bool = false
    var a11yInvalid: Bool = false
    var a11yReadOnly: Bool = false
    var a11ySorted: Bool? = nil
    var a11yLive: LiveRegionPoliteness? = nil
    var a11yPosInSet: (position: Int, size: Int)? = nil
    var a11yShortcutHint: String? = nil
    var a11yHref: String? = nil

    var richSpans: [TextSpan]? = nil { didSet { memoShared.remove(.spans) } }
    var textHighlights: [TextHighlight]? = nil
    var textLinks: [TextLink]? = nil
    var liveText: LiveText? = nil
    var placeholder: String? = nil
    var placeholderColor: Color? = nil
    var placeholderFontBox: AnyObject? = nil
    var outsideListDiscFontBox: AnyObject? = nil
    var wrapGreedy: Bool = false
    var byLine: Bool = false
    var caretColor: Color? = nil
    var selectionColor: Color? = nil
    var iconPayload: (SVGIcon, Float)? = nil
    var imagePayload: RGBA8Atlas? = nil
    var pixelsPayload: Pixels? = nil
    var pixelsFitMode: SurfaceFit? = nil
    var surfacePayload: (surface: NativeSurface, fit: SurfaceFit)? = nil
    var surfacePlace: SurfacePlace = .centered
    @ElColdOptional var gradient: Gradient? = nil
    var borderSides: Sides? = nil
    var dashedBorder: (dash: Float, gap: Float, phase: Float)? = nil
    var pendingDashPhase: Float = 0

    var anchor: Anchor? = nil
    var layoutAnim: LayoutAnim? = nil
    var styleSpring: Spring? = nil
    var transition: Transition? = nil
    var enterDelay: Float = 0
    var hasInstantChanges: Bool = false
    var hasAnimatedChanges: Bool = false
    @ElColdOptional var loopingSpec: LoopSpec? = nil
    var flightId: String? = nil
    var flightCrop: Bool = false
    var flightSpring: Spring? = nil
    @ElColdOptional var terminalGridPayload: TerminalGrid? = nil
    var explicitDir: Direction? = nil
    var isUnmirrored: Bool = false
    var mirrorInRtl: Bool = false
    var textDirByParagraph: Bool = false
    var focusFillColor: Color? = nil
    var pressFocusesBelow: Bool = false
    var noWindowDrag: Bool = false
    var isImeCursor: Bool = false
    var imePurpose: ImePurpose = .normal
    var spellcheck: Bool = false
    @ElColdOptional var richStyle: RichStyle? = nil
    @ElColdOptional var pillColors: (bg: Color, fg: Color?)? = nil
    var pillIconLookup: ((String) -> SVGIcon?)? = nil
    var pillStyleLookup: ((String) -> PillStyle)? = nil
    var fieldSingleLine: Bool?
    var editAccessWithheld: Bool = false
    var animateEditLayoutEnabled: Bool = false
    var isIconOneColor: Bool = false
    var iconRotation: Float = 0.0
    var isWidthLeads: Bool = false
    var holdLandingWidthEnabled: Bool = false
    var paintContain: Vec2? = nil
    var motionSnapsEnabled: Bool = false
    var isRaised: Bool = false
    @ElColdOptional var offsetMotionAnim: Anim<Vec2>? = nil
    @ElColdOptional var opacityMotionAnim: Anim<Float>? = nil
    @ElColdOptional var scaleMotionAnim: Anim<Vec2>? = nil
    @ElColdOptional var rotateMotionAnim: Anim<Float>? = nil
    var blurMotionOverride: BlurMotion?
    var textCaseValue: TextCase? = nil
    var spanRings: [(range: Range<Int>, color: Color, width: Float)]? = nil
    @ElColdOptional var advanceInRun: (run: TextRun, byteOffset: Int)? = nil
    var isTruncateFadeEnabled: Bool = false
    var truncateFadeEm: Float = 1.5
    var isolates: [(range: Range<Int>, dir: Direction)]? = nil
    var liveBindings: [BoundLiveProperty]? = nil
    var kitFilterKeys: [String]? = nil
    var drawMark: UInt32?

    // Wave 1A/1B stored fields (all cloned in copy*Fields)
    // Paint / visual / icon / image / scroll / virtual
    var cutoutCircles: [(center: Vec2, inner: Float, outer: Float)]? = nil
    var iconStrokeScale: Float? = nil
    var effectAppliesOpacity: Bool = false
    var lineFills: [LineFill]? = nil
    var inlineBoxes: [(offset: Int, slot: InlineBox, child: El<State>)]? = nil
    var spanBoxes: [(range: Range<Int>, style: SpanBox)]? = nil
    var textIndent: Float = 0
    var textAlignY: Align? = nil
    var linkCursor: Cursor? = nil
    var linkMenuEnabled: Bool = true
    var selectionEnabled: Bool? = nil
    var pixelsTint: Color? = nil
    // A nil override inherits the source sampler on NativeSurface. Ordinary
    // image, pixels and web paths continue to default to linear sampling.
    var imageFilter: ImageFilter?
    var pixelsWrap: (rect: [Float], mode: PixelsWrap)? = nil
    var webImageUrl: String? = nil
    var imageMenu: ImageMenu? = nil
    var hoverFill: Color? = nil
    var pressFill: Color? = nil
    var hoverBorder: Color? = nil
    var pressBorder: Color? = nil
    var hoverTracksBounds: Bool = false
    var hoverGroupPointer: Bool = false
    var noScrollAnchor: Bool = false
    var virtualOverscan: (overscan: Float, edge: Float)? = nil
    var virtualRowsAppendOnly: Bool = false
    // Outer nil means that the builder was never called. Inner nil is an
    // explicit lack of selection and clears the previous reveal target.
    var virtualSelectedRow: String?? = nil
    var virtualItemsSource: AnyVirtualItems<State>? = nil
    @ElColdOptional var positionedTextPayload: PositionedText? = nil
    var shapeBuilder: ShapeBuilder? = nil
    var isHairline: Bool = false
    @ElColdOptional var systemMaterialParams: MaterialParams? = nil
    var windowResizeEdge: ResizeEdge? = nil
    var optionAsAltMode: OptionAsAlt = .none
    var userData: (any Sendable)? = nil
    var rideBottomMinTop: Float? = nil

    // Motion
    var liveRotationBinding: Binding<Float>? = nil
    var liveRangeValueBinding: Binding<Float>? = nil
    var pressOffset: Vec2? = nil
    var loopTimesCount: UInt32? = nil
    @ElColdOptional var frameMotionAnim: Anim<Float>? = nil
    @ElColdOptional var transitionMotionAnims: (enter: Anim<Float>, exit: Anim<Float>)? = nil
    @ElColdOptional var matchedMotionAnim: Anim<Float>? = nil
    @ElColdOptional var pressMotionAnims: (down: Anim<Float>, up: Anim<Float>)? = nil
    var pressMotionIsDefault: Bool = false
    @ElColdOptional var groupMotionAnims: (enter: Anim<Float>, exit: Anim<Float>)? = nil
    var groupFocusKey: String? = nil
    var hoverMotionIsDefault: Bool = false
    var enterInInstant: Bool = false
    var matchedInPlace: Bool = false

    // Input / focus / touch / tooltip / modal
    var directionalFocus: Bool = false
    @ElColdOptional var focusRingFor: (key: String, width: Float, offset: Float, color: Color)? = nil
    var focusRingRadius: Float? = nil
    // nil inherits the window default. false explicitly opts into pointer focus.
    var keyboardFocusOnly: Bool? = nil
    var focusBorderColor: Color? = nil
    var pressOnReturn: Bool = false
    var hoverPassesBelow: Bool = false
    var wheelDismissBelow: Bool = false
    var touchDragHorizontal: Bool? = nil
    var claimsDragAxis: Bool? = nil
    var caretBrowsing: Bool? = nil
    var modalWheelOutside: Bool = false
    var modalSecondaryRepost: Bool?
    var modalTrap: Bool = false
    var helpDelaySeconds: Double? = nil
    var helpKeyChips: [HelpKey]? = nil
    var revealCaretOnFocus: Bool = true
    var lineHomeEnd: Bool? = nil
    var inputMode: InputMode? = nil
    var enterKeyHint: EnterKeyHint? = nil
    var autofill: Autofill? = nil
    var pillImageLookup: ((String) -> Pixels?)? = nil
    var pillInlineImageLookup: ((String) -> InlineImage?)? = nil
    var pillCopyTextLookup: ((String) -> String?)? = nil

    // ARIA / A11y
    var a11yRoleDescriptionStorage: CowText? = nil
    var a11yAriaDisabled: Bool = false
    var a11yMultiselectable: Bool = false
    var a11yRequired: Bool = false
    var a11yHasPopup: HasPopup? = nil
    var a11yOrientation: Orientation? = nil
    var a11yAutoComplete: AutoComplete? = nil
    var a11yCurrent: Current? = nil
    var a11yControls: String? = nil
    var a11yOwns: String? = nil
    var a11yListStart: UInt64? = nil
    /// Test selector identifier (`El.testId`, upstream `A11yMore::test_id`, 320e59160).
    var a11yTestId: String? = nil
    var a11yRowCount: Int? = nil
    var a11yColumnCount: Int? = nil
    var a11yRowIndex: Int? = nil
    var a11yColumnIndex: Int? = nil
    var a11yUnselectable: Bool = false

    // Sync 3086 stored fields (cloned in copyWave1AFields)
    var caretBlinkEnabled: Bool = true
    var hasInstantEntrances: Bool = false
    var helpAnchorKey: String? = nil
    var textGeometryLines: [TextGeometryLine]? = nil
    var trailingLastLine: TrailingLastLineSpec? = nil

    var handlersBox: ElHandlersBox<State>? = nil
    fileprivate var _runtimeExtras: [String: Any]? = nil
    var runtimeExtras: [String: Any] {
        get { _runtimeExtras ?? [:] }
        set {
            memoShared.remove(.extras)
            _runtimeExtras = newValue.isEmpty ? nil : newValue
        }
        _modify {
            memoShared.remove(.extras)
            var dict = _runtimeExtras ?? [:]
            _runtimeExtras = nil
            defer { _runtimeExtras = dict.isEmpty ? nil : dict }
            yield &dict
        }
    }

    private var dotCycleStorage: DotCycleStorage?
    var dotCycleSpec: DotCycle? {
        get { dotCycleStorage?.spec }
        set { dotCycleStorage = newValue.map(DotCycleStorage.init) }
    }

    var spanYOfKey: String?
    #if DEBUG
    var scrollRegistration: PerfRegistration?
    #endif
    var clipInScrollEnabled = false
    var followsHandScrollForSelection = false

    // The Swift-only flightId builder keeps its original destination clip.
    // The portable matched builder interpolates the two parent clips.
    var interpolateMatchedClip = false
    // Rune's entry-only callback belongs to the target. Swift's Boolean
    // callback observes the path through its descendants as well.
    var hoverTargetOnly = false

    @ElColdOptional var memoLabelKey: TextShapeKey? = nil
    var expandedSiblingSource: MemoLayoutChildren<State>?
    var traceIdentity: TraceIdentity?
    // Swift clips an edit control's own paint by default. This is distinct
    // from an authored clip on the control's children.
    var implicitFieldClip = false

    func clone() -> ElColdData<State> {
        let c = ElColdData<State>()
        c.overscrollY = overscrollY
        c.overscrollX = overscrollX
        c.virtualVisibleInset = virtualVisibleInset
        c.keyboardDismissMode = keyboardDismissMode
        c.dragSelectionEnabled = dragSelectionEnabled
        c.spellcheckSkippedRanges = spellcheckSkippedRanges
        c.fieldSubstitutions = fieldSubstitutions
        c._portalData = _portalData
        c.retainedPathBinding = retainedPathBinding
        c.retainedChildIndex = retainedChildIndex
        c.retainedRegion = retainedRegion
        c.freezeWhileSelected = freezeWhileSelected
        c._liveTextLayout = _liveTextLayout
        c.caretRowStops = caretRowStops
        c.tabAlways = tabAlways
        c.focusRingExclusions = focusRingExclusions
        c.focusRingAlways = focusRingAlways
        c.scrollXWheelEnabled = scrollXWheelEnabled
        c.clipFadeOnlyWhileMoving = clipFadeOnlyWhileMoving
        c.nativeView = nativeView
        c._retainedLayerSpec = _retainedLayerSpec
        c._memoInspection = _memoInspection
        c._memoLabelKey = _memoLabelKey
        c.expandedSiblingSource = expandedSiblingSource
        c.groupScale = groupScale
        c.hoverScale = hoverScale
        c.groupRadius = groupRadius
        c.hoverRadius = hoverRadius
        c.groupBorder = groupBorder
        c.groupFill = groupFill
        c.fieldMenuDisabled = fieldMenuDisabled
        c._caretStyle = _caretStyle
        c.trailingSpaceOnDoubleClick = trailingSpaceOnDoubleClick
        c.fieldReturnInsertsNewline = fieldReturnInsertsNewline
        c._fieldInputBudget = _fieldInputBudget
        c.clipAxes = clipAxes
        c.textDecorations = textDecorations
        c._mask = _mask
        c._motionBlur = _motionBlur
        c.blendMode = blendMode
        c._backdropColorMatrix = _backdropColorMatrix
        c._colorMatrix = _colorMatrix
        c.ignoresInvertColors = ignoresInvertColors
        c.shadowOutside = shadowOutside
        c.screenUnits = screenUnits
        c._childExitOpacityMotionAnim = _childExitOpacityMotionAnim
        c._childExitMotionAnim = _childExitMotionAnim
        c._transitionOpacityMotionAnims = _transitionOpacityMotionAnims
        c.exitDelay = exitDelay
        c.slant = slant
        c.perspective = perspective
        c._rotateYMotionAnim = _rotateYMotionAnim
        c._rotateXMotionAnim = _rotateXMotionAnim
        c.rotateY = rotateY
        c.rotateX = rotateX
        c._transform3D = _transform3D
        c._affine = _affine
        copyPaintAndMotionFields(to: c)
        copyFocusAndA11yFields(to: c)
        copyTextAndMediaFields(to: c)
        copyStyleAndHandlerFields(to: c)
        copyWave1AFields(to: c)
        c.memoShared = memoShared
        return c
    }

    @inline(never)
    private func copyWave1AFields(to c: ElColdData<State>) {
        c.cutoutCircles = cutoutCircles
        c.iconStrokeScale = iconStrokeScale
        c.effectAppliesOpacity = effectAppliesOpacity
        c.lineFills = lineFills
        c.inlineBoxes = inlineBoxes
        c.spanBoxes = spanBoxes
        c.textIndent = textIndent
        c.textAlignY = textAlignY
        c.linkCursor = linkCursor
        c.linkMenuEnabled = linkMenuEnabled
        c.selectionEnabled = selectionEnabled
        c.pixelsTint = pixelsTint
        c.imageFilter = imageFilter
        c.pixelsWrap = pixelsWrap
        c.webImageUrl = webImageUrl
        c.imageMenu = imageMenu
        c.hoverFill = hoverFill
        c.pressFill = pressFill
        c.hoverBorder = hoverBorder
        c.pressBorder = pressBorder
        c.hoverTracksBounds = hoverTracksBounds
        c.hoverTargetOnly = hoverTargetOnly
        c.hoverGroupPointer = hoverGroupPointer
        c.noScrollAnchor = noScrollAnchor
        c.virtualOverscan = virtualOverscan
        c.virtualRowsAppendOnly = virtualRowsAppendOnly
        c.virtualSelectedRow = virtualSelectedRow
        c.virtualItemsSource = virtualItemsSource
        c._positionedTextPayload = _positionedTextPayload
        c.shapeBuilder = shapeBuilder
        c.isHairline = isHairline
        c._systemMaterialParams = _systemMaterialParams
        c.windowResizeEdge = windowResizeEdge
        c.optionAsAltMode = optionAsAltMode
        c.userData = userData
        c.rideBottomMinTop = rideBottomMinTop
        c.liveRotationBinding = liveRotationBinding
        c.liveRangeValueBinding = liveRangeValueBinding
        c.pressOffset = pressOffset
        c.loopTimesCount = loopTimesCount
        c._frameMotionAnim = _frameMotionAnim
        c._transitionMotionAnims = _transitionMotionAnims
        c._matchedMotionAnim = _matchedMotionAnim
        c._pressMotionAnims = _pressMotionAnims
        c.pressMotionIsDefault = pressMotionIsDefault
        c._groupMotionAnims = _groupMotionAnims
        c.groupFocusKey = groupFocusKey
        c.hoverMotionIsDefault = hoverMotionIsDefault
        c.enterInInstant = enterInInstant
        c.matchedInPlace = matchedInPlace
        c.interpolateMatchedClip = interpolateMatchedClip
        c.directionalFocus = directionalFocus
        c._focusRingFor = _focusRingFor
        c.focusRingRadius = focusRingRadius
        c.keyboardFocusOnly = keyboardFocusOnly
        c.focusBorderColor = focusBorderColor
        c.pressOnReturn = pressOnReturn
        c.hoverPassesBelow = hoverPassesBelow
        c.wheelDismissBelow = wheelDismissBelow
        c.touchDragHorizontal = touchDragHorizontal
        c.claimsDragAxis = claimsDragAxis
        c.caretBrowsing = caretBrowsing
        c.modalWheelOutside = modalWheelOutside
        c.modalSecondaryRepost = modalSecondaryRepost
        c.modalTrap = modalTrap
        c.helpDelaySeconds = helpDelaySeconds
        c.helpKeyChips = helpKeyChips
        c.revealCaretOnFocus = revealCaretOnFocus
        c.lineHomeEnd = lineHomeEnd
        c.inputMode = inputMode
        c.enterKeyHint = enterKeyHint
        c.autofill = autofill
        c.pillImageLookup = pillImageLookup
        c.pillInlineImageLookup = pillInlineImageLookup
        c.pillCopyTextLookup = pillCopyTextLookup
        c.a11yRoleDescriptionStorage = a11yRoleDescriptionStorage
        c.a11yAriaDisabled = a11yAriaDisabled
        c.a11yMultiselectable = a11yMultiselectable
        c.a11yRequired = a11yRequired
        c.a11yHasPopup = a11yHasPopup
        c.a11yOrientation = a11yOrientation
        c.a11yAutoComplete = a11yAutoComplete
        c.a11yCurrent = a11yCurrent
        c.a11yControls = a11yControls
        c.a11yOwns = a11yOwns
        c.a11yListStart = a11yListStart
        c.a11yTestId = a11yTestId
        c.a11yRowCount = a11yRowCount
        c.a11yColumnCount = a11yColumnCount
        c.a11yRowIndex = a11yRowIndex
        c.a11yColumnIndex = a11yColumnIndex
        c.a11yUnselectable = a11yUnselectable
        c.caretBlinkEnabled = caretBlinkEnabled
        c.hasInstantEntrances = hasInstantEntrances
        c.helpAnchorKey = helpAnchorKey
        c.textGeometryLines = textGeometryLines
        c.trailingLastLine = trailingLastLine
    }

    @inline(never)
    private func copyPaintAndMotionFields(to c: ElColdData<State>) {
        c.dotCycleStorage = dotCycleStorage
        c.pixelSnapEnabled = pixelSnapEnabled
        c.pixelSnapOffsetEnabled = pixelSnapOffsetEnabled
        c.clipRadius = clipRadius
        c.clipCorners = clipCorners
        c.spanYOfKey = spanYOfKey
        #if DEBUG
        c.scrollRegistration = scrollRegistration
        #endif
        c.clipInScrollEnabled = clipInScrollEnabled
        c.followsHandScrollForSelection = followsHandScrollForSelection
        c.clipFade = clipFade
        c.scrollEdgeFadeWidth = scrollEdgeFadeWidth
        c.scrollFadeStyle = scrollFadeStyle
        c.scrollMarginPts = scrollMarginPts
        c.scrollAnchorEnabled = scrollAnchorEnabled
        c.wheelScrollsTarget = wheelScrollsTarget
        c.stickyConfig = stickyConfig
        c._growthSpec = _growthSpec
        c.isStreaming = isStreaming
        c.isArrivesWhole = isArrivesWhole
        c.joinedRowFaceKey = joinedRowFaceKey
        c._growthReveal = _growthReveal
        c.foldGlideSpec = foldGlideSpec
        c.virtualEstimate = virtualEstimate
        c.virtualRowsSource = virtualRowsSource
        c.authoredByteExactKey = authoredByteExactKey
        c.traceIdentity = traceIdentity
        c.implicitFieldClip = implicitFieldClip
        c.virtualRowsVersion = virtualRowsVersion
        c.focusSelected = focusSelected
        c.revealSelected = revealSelected
        c.pressColor = pressColor
        c.pressScaleFactor = pressScaleFactor
        c.isHoverGroup = isHoverGroup
        c.hoverGroupShare = hoverGroupShare
        c.isHoverAlone = isHoverAlone
        c._hoverMotion = _hoverMotion
        c._hoverWithin = _hoverWithin
        c.groupOpacity = groupOpacity
        c.groupColor = groupColor
        c.isDissolve = isDissolve
        c.drawnRectLive = drawnRectLive
    }

    @inline(never)
    private func copyFocusAndA11yFields(to c: ElColdData<State>) {
        c.focusRingColor = focusRingColor
        c.focusRingWidth = focusRingWidth
        c.focusRingOffset = focusRingOffset
        c.focusReturnKey = focusReturnKey
        c.modalClickOutside = modalClickOutside
        c.tabIndex = tabIndex
        c.isDefaultButton = isDefaultButton
        c.noFocusRing = noFocusRing
        c.focusRequested = focusRequested
        c.focusHighlightColor = focusHighlightColor
        c._focusWithinRing = _focusWithinRing
        c.focusWithinKeyboard = focusWithinKeyboard
        c.focusWithinFlat = focusWithinFlat
        c.focusFollows = focusFollows
        c.a11yLabelStorage = a11yLabelStorage
        c.a11yHelp = a11yHelp
        c.helpWhenTruncated = helpWhenTruncated
        c.helpSide = helpSide
        c.helpOpen = helpOpen
        c.a11ySelected = a11ySelected
        c._a11yProxy = _a11yProxy
        c.a11yExpanded = a11yExpanded
        c.a11yLevel = a11yLevel
        c.itemSelected = itemSelected
        c.a11yDescriptionStorage = a11yDescriptionStorage
        c.a11yValue = a11yValue
        c._largeContent = _largeContent
        c._a11yRange = _a11yRange
        c.a11yChecked = a11yChecked
        c.a11yDisabled = a11yDisabled
        c.isA11yHidden = isA11yHidden
        c.a11yActiveDescendant = a11yActiveDescendant
        c.a11yLabelledByStorage = a11yLabelledByStorage
        c.a11yDescribedByStorage = a11yDescribedByStorage
        c.a11yBusy = a11yBusy
        c.a11yInvalid = a11yInvalid
        c.a11yReadOnly = a11yReadOnly
        c.a11ySorted = a11ySorted
        c.a11yLive = a11yLive
        c.a11yPosInSet = a11yPosInSet
        c.a11yShortcutHint = a11yShortcutHint
        c.a11yHref = a11yHref
    }

    @inline(never)
    private func copyTextAndMediaFields(to c: ElColdData<State>) {
        c.richSpans = richSpans
        c.textReveal = textReveal
        c.textHighlights = textHighlights
        c.textLinks = textLinks
        c.liveText = liveText
        c.placeholder = placeholder
        c.placeholderColor = placeholderColor
        c.placeholderFontBox = placeholderFontBox
        c.outsideListDiscFontBox = outsideListDiscFontBox
        c.wrapGreedy = wrapGreedy
        c.byLine = byLine
        c.caretColor = caretColor
        c.selectionColor = selectionColor
        c.iconPayload = iconPayload
        c.imagePayload = imagePayload
        c.pixelsPayload = pixelsPayload
        c.pixelsFitMode = pixelsFitMode
        c.surfacePayload = surfacePayload
        c.surfacePlace = surfacePlace
        c._gradient = _gradient
        c.borderSides = borderSides
        c.dashedBorder = dashedBorder
        c.pendingDashPhase = pendingDashPhase
        c.anchor = anchor
        c.layoutAnim = layoutAnim
        c.styleSpring = styleSpring
        c.transition = transition
        c.enterDelay = enterDelay
        c.hasInstantChanges = hasInstantChanges
        c.hasAnimatedChanges = hasAnimatedChanges
        c._loopingSpec = _loopingSpec
        c.flightId = flightId
        c.flightCrop = flightCrop
        c.flightSpring = flightSpring
        c._terminalGridPayload = _terminalGridPayload
        c.explicitDir = explicitDir
        c.isUnmirrored = isUnmirrored
        c.mirrorInRtl = mirrorInRtl
        c.textDirByParagraph = textDirByParagraph
    }

    @inline(never)
    private func copyStyleAndHandlerFields(to c: ElColdData<State>) {
        c.focusFillColor = focusFillColor
        c.pressFocusesBelow = pressFocusesBelow
        c.noWindowDrag = noWindowDrag
        c.isImeCursor = isImeCursor
        c.imePurpose = imePurpose
        c.spellcheck = spellcheck
        c._richStyle = _richStyle
        c._pillColors = _pillColors
        c.pillIconLookup = pillIconLookup
        c.pillStyleLookup = pillStyleLookup
        c.fieldSingleLine = fieldSingleLine
        c.editAccessWithheld = editAccessWithheld
        c.animateEditLayoutEnabled = animateEditLayoutEnabled
        c.isIconOneColor = isIconOneColor
        c.iconRotation = iconRotation
        c.isWidthLeads = isWidthLeads
        c.holdLandingWidthEnabled = holdLandingWidthEnabled
        c.paintContain = paintContain
        c.motionSnapsEnabled = motionSnapsEnabled
        c.isRaised = isRaised
        c._offsetMotionAnim = _offsetMotionAnim
        c._opacityMotionAnim = _opacityMotionAnim
        c._scaleMotionAnim = _scaleMotionAnim
        c._rotateMotionAnim = _rotateMotionAnim
        c.blurMotionOverride = blurMotionOverride
        c.textCaseValue = textCaseValue
        c.spanRings = spanRings
        c._advanceInRun = _advanceInRun
        c.isTruncateFadeEnabled = isTruncateFadeEnabled
        c.truncateFadeEm = truncateFadeEm
        c.isolates = isolates
        c.liveBindings = liveBindings
        c.drawMark = drawMark
        c.handlersBox = handlersBox
        c.kitFilterKeys = kitFilterKeys
        c._runtimeExtras = _runtimeExtras
        c.fixedUnifiedLineKind = fixedUnifiedLineKind
        c.memoLayoutChildren = memoLayoutChildren
        c.inheritsSecureText = inheritsSecureText
    }
}

final class ElHandlersBox<State> {
    var value: ElementHandlers<State>
    var hasEditLens: Bool { value.editLens != nil }
    var hasPointerHandlers: Bool {
        value.onPress != nil || value.onClickPress != nil || value.onDoubleClick != nil || !value.modifiedPresses.isEmpty
            || value.onPointerDown != nil || value.onTouch != nil || value.onGestureArena != nil || value.hasLongPress || value.onDrag != nil || value.onHover != nil || value.editLens != nil
    }
    init(_ value: ElementHandlers<State>) {
        self.value = value
    }
}

// A keyed element can record its author without allocating cold state for diagnostics.
@usableFromInline
indirect enum ElementKeyOrigin: Equatable {
    case text(String)
    case source(file: String, line: UInt, column: UInt)
}

/// Declarative UI element returned from pure view functions `(State, inout Cx<State>) -> El<State>`.
public struct El<State> {
    internal var _cold: ElColdData<State>? = nil

    internal mutating func ensureCold() -> ElColdData<State> {
        if _cold == nil {
            _cold = ElColdData<State>()
        } else if !isKnownUniquelyReferenced(&_cold) {
            _cold = _cold!.clone()
        }
        return _cold!
    }

    /// The selection side of a code comparison is determined by the exact
    /// text under the pointer, even mid-wheel. Ordinary hover waits for rest.
    package consuming func followsScrollForSelection() -> Self {
        ensureCold().followsHandScrollForSelection = true
        return self
    }

    internal var storageKeyId: String? = nil
    public var keyId: String? {
        get { authoredByteExactKey ?? storageKeyId }
        set {
            let encoded = newValue.flatMap { VirtualRowKeyEncoding.encodedKey($0, byteExact: false) }
            assignStoredKey(encoded ?? newValue, authored: encoded == nil ? nil : newValue)
        }
    }

    internal mutating func assignStoredKey(_ stored: String?, authored: String?) {
        storageKeyId = stored
        if let authored { authoredByteExactKey = authored }
        else if authoredByteExactKey != nil { authoredByteExactKey = nil }
    }
    public var role: ElementRole = .group
    /// Internal layout certificate for the fixed gutter and single stretched code leaf
    /// authored by RuneKit's unwrapped unified diff.
    package var fixedUnifiedLineKind: FixedUnifiedLineKind? {
        get { _cold?.fixedUnifiedLineKind }
        set { ensureCold().fixedUnifiedLineKind = newValue }
    }

    internal var memoLayoutChildren: MemoLayoutChildren<State>? {
        get { _cold?.memoLayoutChildren }
        set {
            ensureCold().memoLayoutChildren = newValue
            if let newValue, newValue.matches(childStorage) {
                childTraits = newValue.traits
            }
        }
    }
    internal var memoRegionReused: Bool = false
    private var childTraits: MemoLayoutChildren<State>.Traits = []
    internal var memoRegionEnvHash: UInt64 = 0
    public var layout: LayoutStyle
    private var childStorage: [El<State>] = []
    public var children: [El<State>] {
        _read { yield childStorage }
        set {
            childStorage = newValue
            refreshChildTraits()
        }
        _modify {
            // A client may write directly through children[i]. Do not publish
            // stale negative results. The next memo seal restores exact flags.
            defer { childTraits = childStorage.isEmpty ? [] : .uncheckedChildren }
            yield &childStorage
        }
    }

    /// These facts travel with a copied or moved value, independently of
    /// which window or build pass authored it. Portal attachments are separate
    /// trees; their descendants expand after relocation to the target host.
    internal var subtreeTraits: MemoLayoutChildren<State>.Traits {
        var traits = childTraits
        guard let cold = _cold else { return traits }
        if cold.virtualEstimate != nil || cold.virtualRowsSource != nil || cold.virtualItemsSource != nil {
            traits.insert(.virtual)
        }
        if cold.retainedRegion != nil && cold.retainedChildIndex == nil { traits.insert(.retainedRegion) }
        if cold.portalData?.entries.isEmpty == false { traits.insert(.portal) }
        if cold.handlersBox?.value.onPathBind != nil { traits.insert(.pathBinding) }
        return traits
    }

    internal mutating func refreshChildTraits() {
        childTraits = []
        for child in childStorage { childTraits.formUnion(child.subtreeTraits) }
    }

    // Hot content & visual styling
    private var textStorage: TextStr?

    /// The original Swift String API. Reading a secure value explicitly
    /// materializes a caller-owned copy, like SecretString.exposeSecret.
    public var plainText: String? {
        get { textStorage?.asStr }
        set { textContent = newValue.map(TextStr.native) }
    }

    /// The backing text, with shared ownership and exact UTF-8 access.
    public var textContent: TextStr? {
        get { textStorage }
        set {
            if _cold?.memoShared.contains(.label) == true { ensureCold().memoShared.remove(.label) }
            textStorage = newValue
            if isSecure { textStorage?.materializeOwned() }
        }
    }

    internal var textStyleRef = TextStyleRef()
    public var textStyle: TextStyle {
        get { textStyleRef.value }
        set { textStyleRef = TextStyleRef(newValue) }
    }
    public var textColor: Color? = nil
    public var shapes: [Shape] = []
    var visual = ElVisual()
    public var background: Color { get { visual.fill } set { visual.fill = newValue } }
    public var borderColor: Color { get { visual.borderColor } set { visual.borderColor = newValue } }
    public var borderWidth: Float { get { visual.borderWidth } set { visual.borderWidth = newValue } }
    public var corners: Corners { get { visual.corners } set { visual.corners = newValue } }
    public var shadows: [Shadow] = []
    public var opacity: Float { get { visual.opacity } set { visual.opacity = newValue } }
    public var scale: Vec2 = Vec2(1, 1)
    public var rotate: Float = 0
    public var origin: Vec2 = Vec2(0.5, 0.5)
    public var offset: Vec2 = .zero
    public var blur: Float = 0
    public var backdropBlur: Float = 0
    public var zIndex: Int = 0
    public var isolatedLayer: Bool = false
    private enum FocusSource: UInt8 {
        case none, press, explicit
    }
    private var focusSource = FocusSource.none
    public var focusable: Bool {
        get { focusSource != .none }
        set { focusSource = newValue ? .explicit : .none }
    }
    internal var explicitlyFocusable: Bool { focusSource == .explicit }
    /// State mapping must preserve whether a press handler supplied implicit focus.
    internal mutating func copyFocusSource<Other>(from source: El<Other>) {
        focusSource = source.explicitlyFocusable ? .explicit : (source.focusable ? .press : .none)
    }
    public var focusOptOut: Bool = false
    public var autofocus: Bool = false
    public var focusGroup: Bool = false
    public var isModal: Bool = false
    public var isInert: Bool = false
    public var isHit: Bool = false
    public var explicitHit: Bool { get { isHit } set { isHit = newValue } }
    /// Confidentiality inherited from a mounted ancestor. Unlike `secure`
    /// on the leaf, this must not mask the live display or change edit state.
    internal var inheritsSecureText: Bool {
        get { _cold?.inheritsSecureText == true }
        set { ensureCold().inheritsSecureText = newValue }
    }

    public var isSecure: Bool = false {
        didSet {
            if isSecure { textStorage?.materializeOwned() }
            if oldValue != isSecure, hasEditLens {
                let source = _cold?.substitutionsForField(secure: isSecure)
                handlers.fieldSubstitutionSource = source
            }
        }
    }
    public var revealedOverride: Bool? = nil
    public var isRevealed: Bool {
        get { revealedOverride ?? false }
        set { revealedOverride = newValue }
    }

    // Cold / CoW properties (keeps `El<State>` compact on worker thread stacks)
    public var richSpans: [TextSpan]? {
        get { _cold?.richSpans }
        set {
            let cold = ensureCold()
            cold.richSpans = newValue
            cold.runtimeExtras.removeValue(forKey: "compactColorSpans")
            if cold.runtimeExtras["paragraphSpanProof"] != nil {
                cold.runtimeExtras.removeValue(forKey: "paragraphSpanProof")
            }
        }
    }
    public var textHighlights: [TextHighlight]? { get { _cold?.textHighlights } set { ensureCold().textHighlights = newValue } }
    public var textLinks: [TextLink] {
        get { _cold?.textLinks ?? [] }
        set { ensureCold().textLinks = newValue.isEmpty ? nil : newValue }
    }
    public var liveText: LiveText? { get { _cold?.liveText } set { ensureCold().liveText = newValue } }
    public var placeholder: String? { get { _cold?.placeholder } set { ensureCold().placeholder = newValue } }
    public var placeholderColor: Color? { get { _cold?.placeholderColor } set { ensureCold().placeholderColor = newValue } }
    private final class FontStyleBox: @unchecked Sendable {
        let style: TextStyle
        init(_ style: TextStyle) { self.style = style }
    }
    public var placeholderFont: TextStyle? {
        get { (_cold?.placeholderFontBox as? FontStyleBox)?.style }
        set { ensureCold().placeholderFontBox = newValue.map(FontStyleBox.init) }
    }
    internal var outsideListDiscFont: TextStyle? {
        get { (_cold?.outsideListDiscFontBox as? FontStyleBox)?.style }
        set { ensureCold().outsideListDiscFontBox = newValue.map(FontStyleBox.init) }
    }
    public var isWrapGreedy: Bool { get { _cold?.wrapGreedy ?? false } set { ensureCold().wrapGreedy = newValue } }
    /// Shapes each newline-delimited line independently so streaming code blocks reuse unchanged lines (`El::by_line`, `#1133`).
    public var isByLine: Bool { get { _cold?.byLine ?? false } set { ensureCold().byLine = newValue } }
    public var caretColor: Color? { get { _cold?.caretColor } set { ensureCold().caretColor = newValue } }
    public var selectionColor: Color? { get { _cold?.selectionColor } set { ensureCold().selectionColor = newValue } }
    public var iconPayload: (SVGIcon, Float)? { get { _cold?.iconPayload } set { ensureCold().iconPayload = newValue } }
    public var imagePayload: RGBA8Atlas? { get { _cold?.imagePayload } set { ensureCold().imagePayload = newValue } }
    public var pixelsPayload: Pixels? { get { _cold?.pixelsPayload } set { ensureCold().pixelsPayload = newValue } }
    public var pixelsFitMode: SurfaceFit? { get { _cold?.pixelsFitMode } set { ensureCold().pixelsFitMode = newValue } }
    public var surfacePayload: (surface: NativeSurface, fit: SurfaceFit)? { get { _cold?.surfacePayload } set { ensureCold().surfacePayload = newValue } }
    public var surfacePlace: SurfacePlace { get { _cold?.surfacePlace ?? .centered } set { ensureCold().surfacePlace = newValue } }
    public var gradient: Gradient? { get { _cold?.gradient } set { ensureCold().gradient = newValue } }
    public var borderSides: Sides? { get { _cold?.borderSides } set { ensureCold().borderSides = newValue } }
    public var dashedBorder: (dash: Float, gap: Float, phase: Float)? { get { _cold?.dashedBorder } set { ensureCold().dashedBorder = newValue } }
    public var pixelSnapOffsetEnabled: Bool {
        get { _cold?.pixelSnapOffsetEnabled ?? true }
        set { if !newValue || _cold != nil { ensureCold().pixelSnapOffsetEnabled = newValue } }
    }

    public var pixelSnapEnabled: Bool { get { _cold?.pixelSnapEnabled ?? true } set { ensureCold().pixelSnapEnabled = newValue } }
    public var clipRadius: Float? { get { _cold?.clipRadius } set { ensureCold().clipRadius = newValue } }
    public var clipCorners: Corners? { get { _cold?.clipCorners } set { ensureCold().clipCorners = newValue } }
    public var clipFade: SIMD4<Float>? { get { _cold?.clipFade } set { ensureCold().clipFade = newValue } }
    public var scrollEdgeFadeWidth: Float { get { _cold?.scrollEdgeFadeWidth ?? 0 } set { ensureCold().scrollEdgeFadeWidth = newValue } }
    public var scrollFadeStyle: ScrollFadeStyle { get { _cold?.scrollFadeStyle ?? .smooth } set { ensureCold().scrollFadeStyle = newValue } }
    public var scrollMarginPts: Float { get { _cold?.scrollMarginPts ?? 0 } set { ensureCold().scrollMarginPts = newValue } }
    public var scrollAnchorEnabled: Bool {
        get { _cold?.scrollAnchorEnabled ?? false }
        set {
            guard newValue || _cold != nil else { return }
            let cold = ensureCold()
            cold.scrollAnchorEnabled = newValue
            if newValue { cold.noScrollAnchor = false }
        }
    }
    /// Viewport key scrolled by a wheel over this element (`El::wheel_scrolls`, `#1214`).
    public var wheelScrollsTarget: String? { get { _cold?.wheelScrollsTarget } set { ensureCold().wheelScrollsTarget = newValue } }
    internal var stickyConfig: StickyConfig? { get { _cold?.stickyConfig } set { ensureCold().stickyConfig = newValue } }
    public var growthSpec: GrowthSpec? { get { _cold?.growthSpec } set { ensureCold().growthSpec = newValue } }
    public var isStreaming: Bool { get { _cold?.isStreaming ?? false } set { ensureCold().isStreaming = newValue } }
    internal var joinedRowFaceKey: String? { get { _cold?.joinedRowFaceKey } set { ensureCold().joinedRowFaceKey = newValue } }
    internal var growthReveal: GrowthReveal? { get { _cold?.growthReveal } set { ensureCold().growthReveal = newValue } }
    public var isArrivesWhole: Bool { get { _cold?.isArrivesWhole ?? false } set { ensureCold().isArrivesWhole = newValue } }
    public var explicitDir: Direction? { get { _cold?.explicitDir } set { ensureCold().explicitDir = newValue } }
    public var isUnmirrored: Bool { get { _cold?.isUnmirrored ?? false } set { ensureCold().isUnmirrored = newValue } }
    public var mirrorInRtl: Bool { get { _cold?.mirrorInRtl ?? false } set { ensureCold().mirrorInRtl = newValue } }
    public var textDirByParagraph: Bool { get { _cold?.textDirByParagraph ?? false } set { ensureCold().textDirByParagraph = newValue } }
    public var focusFillColor: Color? { get { _cold?.focusFillColor } set { ensureCold().focusFillColor = newValue } }
    public var pressFocusesBelow: Bool { get { _cold?.pressFocusesBelow ?? false } set { ensureCold().pressFocusesBelow = newValue } }
    public var noWindowDrag: Bool { get { _cold?.noWindowDrag ?? false } set { ensureCold().noWindowDrag = newValue } }
    public var isImeCursor: Bool { get { _cold?.isImeCursor ?? false } set { ensureCold().isImeCursor = newValue } }
    public var isImeOptionAsAlt: Bool {
        get { (_cold?.optionAsAltMode ?? .none) != .none }
        set { ensureCold().optionAsAltMode = newValue ? .both : .none }
    }
    public var imePurposeValue: ImePurpose {
        get { _cold?.imePurpose ?? .normal }
        set {
            if newValue != .normal || _cold != nil {
                ensureCold().imePurpose = newValue
            }
        }
    }
    public var isSpellcheck: Bool { get { _cold?.spellcheck ?? false } set { ensureCold().spellcheck = newValue } }
    public var textReveal: Float { get { _cold?.textReveal ?? -1.0 } set { ensureCold().textReveal = newValue } }
    public var foldGlideSpec: FoldGlide? { get { _cold?.foldGlideSpec } set { ensureCold().foldGlideSpec = newValue } }
    public var virtualEstimate: Float? { get { _cold?.virtualEstimate } set { ensureCold().virtualEstimate = newValue } }
    internal var virtualizeSite: String? {
        get { _cold?.runtimeExtras["virtualizeSite"] as? String }
        set { ensureCold().runtimeExtras["virtualizeSite"] = newValue }
    }
    public var traceNameValue: String? {
        get { _cold?.runtimeExtras["traceName"] as? String }
        set {
            let cold = ensureCold()
            cold.runtimeExtras["traceName"] = newValue
            cold.runtimeExtras.removeValue(forKey: "staticTraceName")
        }
    }
    /// Only literals and StaticString values survive strict diagnostic capture.
    internal var staticTraceNameValue: String? {
        guard _cold?.runtimeExtras["staticTraceName"] as? Bool == true else { return nil }
        return traceNameValue
    }
    public var traceNamespaceValue: (className: String, host: String)? {
        get { _cold?.runtimeExtras["traceNamespace"] as? (className: String, host: String) }
        set { ensureCold().runtimeExtras["traceNamespace"] = newValue }
    }
    internal var virtualRowsSource: VirtualRowSource<State>? { get { _cold?.virtualRowsSource } set { ensureCold().virtualRowsSource = newValue } }
    internal var authoredByteExactKey: String? { get { _cold?.authoredByteExactKey } set { ensureCold().authoredByteExactKey = newValue } }
    internal var virtualRowsVersionHash: UInt64? { get { _cold?.virtualRowsVersion } set { ensureCold().virtualRowsVersion = newValue } }
    public var isFocusSelected: Bool { get { _cold?.focusSelected ?? false } set { ensureCold().focusSelected = newValue } }
    public var isRevealSelected: Bool { get { _cold?.revealSelected ?? false } set { ensureCold().revealSelected = newValue } }
    public var hoverBg: Color? { get { visual.hover } set { visual.hover = newValue } }
    public var pressBg: Color? { get { visual.press } set { visual.press = newValue } }
    public var pressColor: Color? { get { _cold?.pressColor } set { ensureCold().pressColor = newValue } }
    public var pressScaleFactor: Float? { get { _cold?.pressScaleFactor } set { ensureCold().pressScaleFactor = newValue } }
    public var isHoverGroup: Bool { get { _cold?.isHoverGroup ?? false } set { ensureCold().isHoverGroup = newValue } }
    public var hoverGroupShare: String? { get { _cold?.hoverGroupShare } set { ensureCold().hoverGroupShare = newValue } }
    public var isHoverAlone: Bool { get { _cold?.isHoverAlone ?? false } set { ensureCold().isHoverAlone = newValue } }
    public var hoverMotionSpec: (enter: Anim<Float>, exit: Anim<Float>)? {
        get { _cold?.hoverMotion }
        set {
            let cold = ensureCold()
            cold.hoverMotion = newValue
            cold.hoverMotionIsDefault = false
        }
    }
    public var hoverWithinSpec: (enter: Anim<Float>, exit: Anim<Float>)? { get { _cold?.hoverWithin } set { ensureCold().hoverWithin = newValue } }
    public var groupOpacity: (rest: Float, hovered: Float)? { get { _cold?.groupOpacity } set { ensureCold().groupOpacity = newValue } }
    public var groupColor: Color? { get { _cold?.groupColor } set { ensureCold().groupColor = newValue } }
    public var isDissolve: Bool { get { _cold?.isDissolve ?? false } set { ensureCold().isDissolve = newValue } }
    public var drawnRectLive: Live<MotionRect>? { get { _cold?.drawnRectLive } set { ensureCold().drawnRectLive = newValue } }
    public var focusRingColor: Color? { get { _cold?.focusRingColor } set { ensureCold().focusRingColor = newValue } }
    public var focusRingWidth: Float { get { _cold?.focusRingWidth ?? 2.0 } set { ensureCold().focusRingWidth = newValue } }
    public var focusRingOffset: Float { get { _cold?.focusRingOffset ?? 2.0 } set { ensureCold().focusRingOffset = newValue } }
    public var focusReturnKey: String? { get { _cold?.focusReturnKey } set { ensureCold().focusReturnKey = newValue } }
    public var modalClickOutside: Bool { get { _cold?.modalClickOutside ?? false } set { ensureCold().modalClickOutside = newValue } }
    public var tabIndex: Int? { get { _cold?.tabIndex } set { ensureCold().tabIndex = newValue } }
    public var isDefaultButton: Bool { get { _cold?.isDefaultButton ?? false } set { ensureCold().isDefaultButton = newValue } }
    public var noFocusRing: Bool { get { _cold?.noFocusRing ?? false } set { ensureCold().noFocusRing = newValue } }
    public var isFocusRequested: Bool { get { _cold?.focusRequested ?? false } set { ensureCold().focusRequested = newValue } }
    public var focusHighlightColor: Color? { get { _cold?.focusHighlightColor } set { ensureCold().focusHighlightColor = newValue } }
    public var focusWithinRing: (width: Float, offset: Float, color: Color)? {
        get { _cold?.focusWithinRing }
        set { ensureCold().focusWithinRing = newValue }
    }
    /// Whether `focusWithinRing` shows only when the keyboard put focus on this element or inside
    /// it (`FocusSpec::within_keyboard`, #1297).
    public var focusWithinKeyboard: Bool {
        get { _cold?.focusWithinKeyboard ?? false }
        set { ensureCold().focusWithinKeyboard = newValue }
    }
    public var focusWithinFlat: Bool { get { _cold?.focusWithinFlat ?? false } set { ensureCold().focusWithinFlat = newValue } }
    public var isFocusFollowsSelection: Bool { get { _cold?.focusFollows ?? false } set { ensureCold().focusFollows = newValue } }

    public var a11yLabel: String? {
        get { _cold?.a11yLabelStorage?.stringValue }
        set { ensureCold().a11yLabelStorage = newValue.map(CowText.owned) }
    }
    internal var a11yLabelCow: CowText? {
        get { _cold?.a11yLabelStorage }
        set { ensureCold().a11yLabelStorage = newValue }
    }
    public var a11yHelp: String? { get { _cold?.a11yHelp } set { ensureCold().a11yHelp = newValue } }
    public var isHelpWhenTruncated: Bool { get { _cold?.helpWhenTruncated ?? false } set { ensureCold().helpWhenTruncated = newValue } }
    public var helpSide: Side? { get { _cold?.helpSide } set { ensureCold().helpSide = newValue } }
    /// Whether this element's tooltip is held open regardless of pointer position (`El::help_open`, #1300).
    public var isHelpOpen: Bool { get { _cold?.helpOpen ?? false } set { ensureCold().helpOpen = newValue } }
    public var a11ySelected: String? { get { _cold?.a11ySelected } set { ensureCold().a11ySelected = newValue } }
    public var a11yExpanded: Bool? { get { _cold?.a11yExpanded } set { ensureCold().a11yExpanded = newValue } }
    public var a11yLevel: Int? { get { _cold?.a11yLevel } set { ensureCold().a11yLevel = newValue } }
    public var itemSelected: Bool { get { _cold?.itemSelected ?? false } set { ensureCold().itemSelected = newValue } }
    public var a11yDescription: String? {
        get { _cold?.a11yDescriptionStorage?.stringValue }
        set { ensureCold().a11yDescriptionStorage = newValue.map(CowText.owned) }
    }
    internal var a11yDescriptionCow: CowText? {
        get { _cold?.a11yDescriptionStorage }
        set { ensureCold().a11yDescriptionStorage = newValue }
    }
    public var a11yValue: String? { get { _cold?.a11yValue } set { ensureCold().a11yValue = newValue } }
    public var a11yRange: A11yRange? { get { _cold?.a11yRange } set { ensureCold().a11yRange = newValue } }
    public var a11yChecked: A11yChecked? { get { _cold?.a11yChecked } set { ensureCold().a11yChecked = newValue } }
    public var a11yDisabled: Bool { get { _cold?.a11yDisabled ?? false } set { ensureCold().a11yDisabled = newValue } }
    public var isA11yHidden: Bool { get { _cold?.isA11yHidden ?? false } set { ensureCold().isA11yHidden = newValue } }
    public var a11yActiveDescendant: String? { get { _cold?.a11yActiveDescendant } set { ensureCold().a11yActiveDescendant = newValue } }
    public var a11yLabelledBy: String? {
        get { _cold?.a11yLabelledByStorage?.stringValue }
        set { ensureCold().a11yLabelledByStorage = newValue.map(CowText.owned) }
    }
    public var a11yDescribedBy: String? {
        get { _cold?.a11yDescribedByStorage?.stringValue }
        set { ensureCold().a11yDescribedByStorage = newValue.map(CowText.owned) }
    }
    public var a11yBusy: Bool { get { _cold?.a11yBusy ?? false } set { ensureCold().a11yBusy = newValue } }
    public var a11yInvalid: Bool { get { _cold?.a11yInvalid ?? false } set { ensureCold().a11yInvalid = newValue } }
    public var a11yReadOnly: Bool { get { _cold?.a11yReadOnly ?? false } set { ensureCold().a11yReadOnly = newValue } }
    public var a11ySorted: Bool? { get { _cold?.a11ySorted } set { ensureCold().a11ySorted = newValue } }
    public var a11yLive: LiveRegionPoliteness? { get { _cold?.a11yLive } set { ensureCold().a11yLive = newValue } }
    public var a11yPosInSet: (position: Int, size: Int)? { get { _cold?.a11yPosInSet } set { ensureCold().a11yPosInSet = newValue } }
    public var a11yShortcutHint: String? { get { _cold?.a11yShortcutHint } set { ensureCold().a11yShortcutHint = newValue } }
    public var a11yHref: String? { get { _cold?.a11yHref } set { ensureCold().a11yHref = newValue } }

    public var anchor: Anchor? { get { _cold?.anchor } set { ensureCold().anchor = newValue } }
    public var layoutAnim: LayoutAnim? { get { _cold?.layoutAnim } set { ensureCold().layoutAnim = newValue } }
    public var styleSpring: Spring? { get { _cold?.styleSpring } set { ensureCold().styleSpring = newValue } }
    public var transition: Transition? { get { _cold?.transition } set { ensureCold().transition = newValue } }
    public var enterDelay: Float { get { _cold?.enterDelay ?? 0 } set { ensureCold().enterDelay = newValue } }
    public var hasInstantChanges: Bool { get { _cold?.hasInstantChanges ?? false } set { ensureCold().hasInstantChanges = newValue } }
    public var hasAnimatedChanges: Bool { get { _cold?.hasAnimatedChanges ?? false } set { ensureCold().hasAnimatedChanges = newValue } }
    public var loopingSpec: LoopSpec? { get { _cold?.loopingSpec } set { ensureCold().loopingSpec = newValue } }
    public var flightId: String? { get { _cold?.flightId } set { ensureCold().flightId = newValue } }
    public var isMatchedCrop: Bool { get { _cold?.flightCrop ?? false } set { ensureCold().flightCrop = newValue } }
    public var flightSpring: Spring? { get { _cold?.flightSpring } set { ensureCold().flightSpring = newValue } }
    public var terminalGridPayload: TerminalGrid? { get { _cold?.terminalGridPayload } set { ensureCold().terminalGridPayload = newValue } }
    public var spellcheck: Bool { get { _cold?.spellcheck ?? false } set { ensureCold().spellcheck = newValue } }
    public var richStyleSpec: RichStyle? { get { _cold?.richStyle } set { ensureCold().richStyle = newValue } }
    internal var hasPillPresentation: Bool {
        guard let cold = _cold else { return false }
        return cold.pillColors != nil || cold.pillIconLookup != nil || cold.pillStyleLookup != nil
            || cold.pillInlineImageLookup != nil || cold.pillImageLookup != nil
    }
    public var pillColorsSpec: (bg: Color, fg: Color?)? { get { _cold?.pillColors } set { ensureCold().pillColors = newValue } }
    public var pillIconLookup: ((String) -> SVGIcon?)? { get { _cold?.pillIconLookup } set { ensureCold().pillIconLookup = newValue } }
    public var pillStyleLookup: ((String) -> PillStyle)? { get { _cold?.pillStyleLookup } set { ensureCold().pillStyleLookup = newValue } }
    internal var fieldSingleLine: Bool? { _cold?.fieldSingleLine }
    public var isSingleLineInput: Bool {
        get { fieldSingleLine ?? false }
        set {
            ensureCold().fieldSingleLine = newValue
            if hasAuthoredHandlers { handlers.fieldSingleLine = newValue }
        }
    }
    /// The field shows its editor but takes no edits from it (upstream `Input::access == None`).
    public var editAccessWithheld: Bool { get { _cold?.editAccessWithheld ?? false } set { ensureCold().editAccessWithheld = newValue } }
    public var animateEditLayoutEnabled: Bool { get { _cold?.animateEditLayoutEnabled ?? false } set { ensureCold().animateEditLayoutEnabled = newValue } }
    public var isIconOneColor: Bool { get { _cold?.isIconOneColor ?? false } set { ensureCold().isIconOneColor = newValue } }
    public var iconRotation: Float { get { _cold?.iconRotation ?? 0.0 } set { ensureCold().iconRotation = newValue } }
    public var isWidthLeads: Bool { get { _cold?.isWidthLeads ?? false } set { ensureCold().isWidthLeads = newValue } }
    public var holdLandingWidthEnabled: Bool { get { _cold?.holdLandingWidthEnabled ?? false } set { ensureCold().holdLandingWidthEnabled = newValue } }
    public var paintContain: Vec2? { get { _cold?.paintContain } set { ensureCold().paintContain = newValue } }
    public var motionSnapsEnabled: Bool { get { _cold?.motionSnapsEnabled ?? false } set { ensureCold().motionSnapsEnabled = newValue } }
    public var isRaised: Bool { get { _cold?.isRaised ?? false } set { ensureCold().isRaised = newValue } }
    public var offsetMotionAnim: Anim<Vec2>? { get { _cold?.offsetMotionAnim } set { ensureCold().offsetMotionAnim = newValue } }
    public var opacityMotionAnim: Anim<Float>? { get { _cold?.opacityMotionAnim } set { ensureCold().opacityMotionAnim = newValue } }
    public var scaleMotionAnim: Anim<Vec2>? { get { _cold?.scaleMotionAnim } set { ensureCold().scaleMotionAnim = newValue } }
    public var rotateMotionAnim: Anim<Float>? { get { _cold?.rotateMotionAnim } set { ensureCold().rotateMotionAnim = newValue } }
    var blurMotionOverride: BlurMotion? { get { _cold?.blurMotionOverride } set { ensureCold().blurMotionOverride = newValue } }
    public var textCaseValue: TextCase? { get { _cold?.textCaseValue } set { ensureCold().textCaseValue = newValue } }
    public var spanRingsSpec: [(range: Range<Int>, color: Color, width: Float)] { get { _cold?.spanRings ?? [] } set { ensureCold().spanRings = newValue.isEmpty ? nil : newValue } }
    public var advanceInRun: (run: TextRun, byteOffset: Int)? { get { _cold?.advanceInRun } set { ensureCold().advanceInRun = newValue } }
    public var isTruncateFadeEnabled: Bool { get { _cold?.isTruncateFadeEnabled ?? false } set { ensureCold().isTruncateFadeEnabled = newValue } }
    public var truncateFadeEm: Float { get { _cold?.truncateFadeEm ?? 1.5 } set { ensureCold().truncateFadeEm = newValue } }
    public var isolatesSpec: [(range: Range<Int>, dir: Direction)] { get { _cold?.isolates ?? [] } set { ensureCold().isolates = newValue.isEmpty ? nil : newValue } }
    var liveBindings: [BoundLiveProperty] { get { _cold?.liveBindings ?? [] } set { ensureCold().liveBindings = newValue.isEmpty ? nil : newValue } }
    public var handlers: ElementHandlers<State> {
        get { _cold?.handlersBox?.value ?? ElementHandlers<State>() }
        set {
            let box = ensureCold()
            box.memoShared.remove(.handlers)
            var newValue = newValue
            newValue.fieldSingleLine = box.fieldSingleLine
            newValue.fieldInputBudget = box.fieldInputBudget
            newValue.fieldSubstitutionSource = box.substitutionsForField(secure: isSecure)
            newValue.fieldReturnInsertsNewline = box.fieldReturnInsertsNewline
            if isKnownUniquelyReferenced(&box.handlersBox) {
                box.handlersBox?.value = newValue
            } else {
                box.handlersBox = ElHandlersBox(newValue)
            }
        }
        _modify {
            let cold = ensureCold()
            cold.memoShared.remove(.handlers)
            if !isKnownUniquelyReferenced(&cold.handlersBox) {
                cold.handlersBox = ElHandlersBox(cold.handlersBox?.value ?? ElementHandlers())
            }
            let handlers = cold.handlersBox!
            let secure = isSecure
            defer {
                handlers.value.fieldSingleLine = cold.fieldSingleLine
                handlers.value.fieldInputBudget = cold.fieldInputBudget
                handlers.value.fieldSubstitutionSource = cold.substitutionsForField(secure: secure)
                handlers.value.fieldReturnInsertsNewline = cold.fieldReturnInsertsNewline
            }
            yield &handlers.value
        }
    }
    /// Inspect the stored callbacks without synthesizing an empty handler table for this element.
    internal func withAuthoredHandlers(_ body: (borrowing ElementHandlers<State>) -> Void) {
        if let box = _cold?.handlersBox { body(box.value) }
    }
    internal var hasEditLens: Bool { _cold?.handlersBox?.hasEditLens ?? false }
    internal var hasPointerHandlers: Bool { _cold?.handlersBox?.hasPointerHandlers ?? false }
    internal var kitFilterKeysValue: [String]? {
        get { _cold?.kitFilterKeys }
        set { ensureCold().kitFilterKeys = newValue }
    }
    internal var hasAuthoredHandlers: Bool { _cold?.handlersBox != nil }
    @inline(__always) internal func runtimeExtra(_ key: String) -> Any? { _cold?._runtimeExtras?[key] }
    internal var elMark: UInt32? {
        get { _cold?.drawMark }
        set { ensureCold().drawMark = newValue }
    }
    internal var runtimeExtraCount: Int {
        guard let cold = _cold else { return 0 }
        return (cold._runtimeExtras?.count ?? 0) + (cold.drawMark == nil ? 0 : 1)
    }

    internal var runtimeExtras: [String: Any] {
        get { _cold?.runtimeExtras ?? [:] }
        set { ensureCold().runtimeExtras = newValue }
        _modify {
            let box = ensureCold()
            yield &box.runtimeExtras
        }
    }
    private var keyOrigin: ElementKeyOrigin?

    /// Compare exact key bytes and the source site without formatting a location on every memo hit.
    internal func hasSameKeyIdentity(as other: Self) -> Bool {
        guard keyOrigin == other.keyOrigin else { return false }
        switch (storageKeyId, other.storageKeyId) {
        case (nil, nil): return true
        case let (lhs?, rhs?): return lhs.utf8.elementsEqual(rhs.utf8)
        default: return false
        }
    }

    /// A mapped element keeps the author's key location for duplicate-key diagnostics.
    internal mutating func copyKeyIdentity<Other>(from source: El<Other>) {
        assignStoredKey(source.storageKeyId, authored: source.authoredByteExactKey)
        keyOrigin = source.keyOrigin
    }

    public var keyLocation: String {
        get {
            switch keyOrigin {
            case let .source(file, line, column): "\(file):\(line):\(column)"
            case let .text(location): location
            case nil: ""
            }
        }
        set { keyOrigin = newValue.isEmpty ? nil : .text(newValue) }
    }

    public init(direction: FlexDirection = .row) {
        self.layout = LayoutStyle(direction: direction)
    }

    // MARK: - Identity & Hierarchy

    public consuming func key(_ k: String, file: String = #fileID, line: UInt = #line, column: UInt = #column) -> Self {
        setKey(k, file: file, line: line, column: column)
        return self
    }

    /// Replace the sibling key in place, recording the caller for duplicate-key diagnostics.
    public mutating func setKey(_ id: String, file: String = #fileID, line: UInt = #line, column: UInt = #column) {
        keyId = id
        keyOrigin = .source(file: file, line: line, column: column)
    }

    /// A portable selector for inspection and scripts. Keep the Swift key for
    /// state identity, focus, animation, and callers of `elements()`.
    package consuming func traceKey(_ id: String) -> Self {
        ensureCold().traceIdentity = TraceIdentity(key: id)
        return self
    }

    /// Keep a Swift-only key and report a positional path to portable tools.
    package consuming func traceByPosition() -> Self {
        ensureCold().traceIdentity = TraceIdentity(key: nil)
        return self
    }

    internal func reportedKey(_ native: String?) -> String? {
        guard let identity = _cold?.traceIdentity else { return native }
        return identity.key
    }

    /// Kit widgets address tree, table, and column IDs by their original UTF-8 bytes.
    package consuming func key(_ id: String, byteExact: Bool, file: String = #fileID, line: UInt = #line, column: UInt = #column) -> Self {
        let encoded = VirtualRowKeyEncoding.encodedKey(id, byteExact: byteExact)
        var copy = self
        copy.assignStoredKey(encoded ?? id, authored: encoded == nil ? nil : id)
        copy.keyOrigin = .source(file: file, line: line, column: column)
        return copy
    }

    public consuming func child(_ c: consuming El<State>) -> Self {
        pushChild(c)
        return self
    }

    /// Append a child to this element. A shared memo's child buffer stays
    /// unchanged, so the next layout sees a new child list.
    public mutating func pushChild(_ child: consuming El<State>) {
        childTraits.formUnion(child.subtreeTraits)
        childStorage.append(child)
    }

    public consuming func child(_ c: consuming El<State>?) -> Self {
        guard let c else { return self }
        return child(c)
    }

    public consuming func children<S: Sequence>(_ list: S) -> Self where S.Element == El<State> {
        extendChildren(list)
        return self
    }

    /// Append a sequence in iteration order without first materializing another array.
    public mutating func extendChildren<S: Sequence>(_ list: S) where S.Element == El<State> {
        let start = childStorage.count
        childStorage.append(contentsOf: list)
        for i in start..<childStorage.count { childTraits.formUnion(childStorage[i].subtreeTraits) }
    }

    // MARK: - Sizing & Flexbox Modifiers

    public consuming func w(_ v: Float) -> Self {
        var copy = self
        copy.layout.width = .points(v)
        return copy
    }

    public consuming func h(_ v: Float) -> Self {
        var copy = self
        copy.layout.height = .points(v)
        return copy
    }

    public consuming func size(_ w: Float, _ h: Float) -> Self {
        var copy = self
        copy.layout.width = .points(w)
        copy.layout.height = .points(h)
        return copy
    }

    public consuming func square(_ s: Float) -> Self {
        size(s, s)
    }

    public consuming func wFull() -> Self {
        var copy = self
        copy.layout.width = .fraction(1.0)
        return copy
    }

    public consuming func hFull() -> Self {
        var copy = self
        copy.layout.height = .fraction(1.0)
        return copy
    }

    public consuming func sizeFull() -> Self {
        wFull().hFull()
    }

    public consuming func wFrac(_ f: Float) -> Self {
        var copy = self
        copy.layout.width = .fraction(f)
        return copy
    }

    public consuming func hFrac(_ f: Float) -> Self {
        var copy = self
        copy.layout.height = .fraction(f)
        return copy
    }

    public consuming func wAuto() -> Self {
        var copy = self
        copy.layout.width = .auto
        return copy
    }

    public consuming func hAuto() -> Self {
        var copy = self
        copy.layout.height = .auto
        return copy
    }

    public consuming func sizeAuto() -> Self {
        wAuto().hAuto()
    }

    public mutating func setMinWFrac(_ fraction: Float) {
        layout.minWidth = .fraction(Self.nonnegativeLayoutValue(fraction))
    }

    /// Minimum width as a fraction of the containing block.
    public func minWFrac(_ fraction: Float) -> Self {
        var copy = self
        copy.setMinWFrac(fraction)
        return copy
    }

    public mutating func setMinHFrac(_ fraction: Float) {
        layout.minHeight = .fraction(Self.nonnegativeLayoutValue(fraction))
    }

    /// Minimum height as a fraction of the containing block.
    public func minHFrac(_ fraction: Float) -> Self {
        var copy = self
        copy.setMinHFrac(fraction)
        return copy
    }

    public mutating func setMaxWFrac(_ fraction: Float) {
        layout.maxWidth = .fraction(Self.nonnegativeLayoutValue(fraction))
    }

    /// Maximum width as a fraction of the containing block.
    public func maxWFrac(_ fraction: Float) -> Self {
        var copy = self
        copy.setMaxWFrac(fraction)
        return copy
    }

    public mutating func setMaxHFrac(_ fraction: Float) {
        layout.maxHeight = .fraction(Self.nonnegativeLayoutValue(fraction))
    }

    /// Maximum height as a fraction of the containing block.
    public func maxHFrac(_ fraction: Float) -> Self {
        var copy = self
        copy.setMaxHFrac(fraction)
        return copy
    }

    public consuming func minW(_ v: Float) -> Self {
        var copy = self
        copy.layout.minWidth = .points(v)
        return copy
    }

    public consuming func minH(_ v: Float) -> Self {
        var copy = self
        copy.layout.minHeight = .points(v)
        return copy
    }

    public consuming func maxW(_ v: Float) -> Self {
        var copy = self
        copy.layout.maxWidth = .points(v)
        return copy
    }

    public consuming func maxH(_ v: Float) -> Self {
        var copy = self
        copy.layout.maxHeight = .points(v)
        return copy
    }

    public consuming func grow(_ g: Float = 1.0) -> Self {
        var copy = self
        copy.layout.flexGrow = g
        copy.layout.flexShrink = 1.0
        if copy.layout.flexBasis == .auto {
            copy.layout.flexBasis = .points(0)
        }
        return copy
    }

    public consuming func shrink(_ s: Float) -> Self {
        var copy = self
        copy.layout.flexShrink = s
        return copy
    }

    private static func nonnegativeLayoutValue(_ value: Float) -> Float {
        value.isFinite && value > 0 ? value : 0
    }

    public mutating func setFlexBasis(_ points: Float) {
        layout.flexBasis = .points(Self.nonnegativeLayoutValue(points))
    }

    /// Initial size on the flex container's main axis, before growing or shrinking.
    public consuming func flexBasis(_ points: Float) -> Self {
        var copy = self
        copy.setFlexBasis(points)
        return copy
    }

    public consuming func basis(_ pt: Float) -> Self {
        flexBasis(pt)
    }

    public mutating func setFlexBasisFrac(_ fraction: Float) {
        layout.flexBasis = .fraction(Self.nonnegativeLayoutValue(fraction))
    }

    /// Initial size as a fraction of the flex container's inner main dimension.
    public consuming func flexBasisFrac(_ fraction: Float) -> Self {
        var copy = self
        copy.setFlexBasisFrac(fraction)
        return copy
    }

    public func aspectRatio(_ r: Float) -> Self {
        var copy = self
        copy.layout.aspectRatio = (r.isFinite && r > 0) ? r : nil
        return copy
    }

    public func aspectFit(_ r: Float) -> Self {
        var copy = self
        copy.layout.aspectFit = (r.isFinite && r > 0) ? r : nil
        return copy
    }

    public consuming func flexWrap(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.layout.wrap = enabled
        return copy
    }

    public consuming func gap(_ g: Float) -> Self {
        var copy = self
        copy.layout.rowGap = max(0, g)
        copy.layout.columnGap = max(0, g)
        return copy
    }

    public consuming func rowGap(_ g: Float) -> Self {
        var copy = self
        copy.layout.rowGap = max(0, g)
        return copy
    }

    public consuming func columnGap(_ g: Float) -> Self {
        var copy = self
        copy.layout.columnGap = max(0, g)
        return copy
    }

    // MARK: - Padding & Margin

    public consuming func p(_ all: Float) -> Self {
        var copy = self
        copy.layout.padding = .all(all)
        return copy
    }

    public consuming func px(_ h: Float) -> Self {
        var copy = self
        copy.layout.padding.left = h
        copy.layout.padding.right = h
        return copy
    }

    public consuming func py(_ v: Float) -> Self {
        var copy = self
        copy.layout.padding.top = v
        copy.layout.padding.bottom = v
        return copy
    }

    public consuming func pt(_ v: Float) -> Self { var c = self; c.layout.padding.top = v; return c }
    public consuming func pb(_ v: Float) -> Self { var c = self; c.layout.padding.bottom = v; return c }
    public consuming func pl(_ v: Float) -> Self { var c = self; c.layout.padding.left = v; return c }
    public consuming func pr(_ v: Float) -> Self { var c = self; c.layout.padding.right = v; return c }

    public consuming func m(_ all: Float) -> Self {
        var copy = self
        copy.layout.margin = .all(all)
        return copy
    }

    public consuming func mx(_ h: Float) -> Self { var c = self; c.layout.margin.left = h; c.layout.margin.right = h; return c }
    public consuming func my(_ v: Float) -> Self { var c = self; c.layout.margin.top = v; c.layout.margin.bottom = v; return c }
    public consuming func mt(_ v: Float) -> Self { var c = self; c.layout.margin.top = v; return c }
    public consuming func mb(_ v: Float) -> Self { var c = self; c.layout.margin.bottom = v; return c }
    public consuming func ml(_ v: Float) -> Self { var c = self; c.layout.margin.left = v; return c }
    public consuming func mr(_ v: Float) -> Self { var c = self; c.layout.margin.right = v; return c }

    // MARK: - Alignment & Positioning

    public consuming func itemsStart() -> Self { var c = self; c.layout.alignItems = .start; return c }
    public consuming func itemsCenter() -> Self { var c = self; c.layout.alignItems = .center; return c }
    public consuming func centerY() -> Self { itemsCenter() }
    public consuming func centerX() -> Self { justifyCenter() }
    public consuming func itemsEnd() -> Self { var c = self; c.layout.alignItems = .end; return c }
    public consuming func itemsStretch() -> Self { var c = self; c.layout.alignItems = .stretch; return c }
    public consuming func alignSelf(_ a: AlignItems) -> Self { var c = self; c.layout.alignSelf = a; return c }

    public consuming func justifyStart() -> Self { var c = self; c.layout.justifyContent = .start; return c }
    public consuming func justifyCenter() -> Self { var c = self; c.layout.justifyContent = .center; return c }
    public consuming func justifyEnd() -> Self { var c = self; c.layout.justifyContent = .end; return c }
    public consuming func justifyBetween() -> Self { var c = self; c.layout.justifyContent = .spaceBetween; return c }
    public consuming func justifyAround() -> Self { var c = self; c.layout.justifyContent = .spaceAround; return c }
    public consuming func justifyEvenly() -> Self { var c = self; c.layout.justifyContent = .spaceEvenly; return c }

    public consuming func center() -> Self {
        var copy = self
        copy.layout.alignItems = .center
        copy.layout.justifyContent = .center
        return copy
    }

    public consuming func absolute(x: Float, y: Float) -> Self {
        var copy = self
        copy.layout.isAbsolute = true
        copy.layout.pinLeft = x
        copy.layout.pinTop = y
        return copy
    }

    public consuming func pin(top: Float? = nil, right: Float? = nil, bottom: Float? = nil, left: Float? = nil) -> Self {
        var copy = self
        copy.layout.isAbsolute = true
        if let top { copy.layout.pinTop = top }
        if let right { copy.layout.pinRight = right }
        if let bottom { copy.layout.pinBottom = bottom }
        if let left { copy.layout.pinLeft = left }
        return copy
    }

    public consuming func z(_ order: Int) -> Self {
        var copy = self
        copy.zIndex = order
        return copy
    }

    // MARK: - Scrolling & Clipping

    public consuming func scroll(stickBottom: Bool = false, file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> Self {
        scroll(ScrollSpec(stickBottom: stickBottom), file: file, line: line, column: column)
    }

    public consuming func scroll(_ spec: ScrollSpec, file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> Self {
        var copy = self
        copy.setScroll(spec, file: file, line: line, column: column)
        return copy
    }

    public mutating func setScroll(_ spec: ScrollSpec, file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) {
        #if DEBUG
        ensureCold().scrollRegistration = PerfRegistration(file: file, line: line, column: column)
        #endif
        layout.scrollAxes = .vertical
        layout.stickBottom = spec.stickBottom
        layout.clipOverflow = true
    }

    public consuming func scrollY(stickBottom: Bool = false, file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> Self {
        scroll(stickBottom: stickBottom, file: file, line: line, column: column)
    }

    public consuming func scrollX(file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> Self {
        var copy = self
        copy.setScrollX(file: file, line: line, column: column)
        return copy
    }

    public mutating func setScrollX(file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) {
        #if DEBUG
        ensureCold().scrollRegistration = PerfRegistration(file: file, line: line, column: column)
        #endif
        layout.scrollAxes = .horizontal
        layout.stickBottom = false
        layout.clipOverflow = true
    }

    public consuming func scrollXY(file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> Self {
        var copy = self
        copy.setScrollXY(file: file, line: line, column: column)
        return copy
    }

    public mutating func setScrollXY(file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) {
        #if DEBUG
        ensureCold().scrollRegistration = PerfRegistration(file: file, line: line, column: column)
        #endif
        layout.scrollAxes = .both
        layout.clipOverflow = true
    }

    /// Routes wheel events over this element to the scroll viewport keyed `key` (or the nearest
    /// ancestor containing it), matching Chromium's scrollbar-to-scroller ownership (`El::wheel_scrolls`, `#1214`).
    public func wheelScrolls(_ key: String) -> Self {
        var copy = self
        copy.wheelScrollsTarget = key
        return copy
    }

    /// In-place variant of `wheelScrolls(_:)` (`El::set_wheel_scrolls`, `#1214`).
    public mutating func setWheelScrolls(_ key: String) {
        wheelScrollsTarget = key
    }

    public consuming func clip(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.layout.clipOverflow = enabled
        if copy._cold?.implicitFieldClip == true { copy.ensureCold().implicitFieldClip = false }
        if copy.clipAxes != .both {
            copy.ensureCold().clipAxes = .both
            copy.clipFade = nil
        }
        return copy
    }

    public func onAtBottom(_ handler: @escaping (inout State, Bool) -> Void) -> Self {
        onAtBottomIf { state, at in
            handler(&state, at)
            return true
        }
    }

    /// Receives the initial and subsequent changed bottom reports. Return true to rebuild the view.
    public func onAtBottomIf(_ report: @escaping (inout State, Bool) -> Bool) -> Self {
        var copy = self
        copy.handlers.atBottomReport = report
        return copy
    }

    /// Reports whether the vertical offset is strictly below the threshold
    /// in points, once after first layout and then only on crossing.
    public func onNearTop(_ threshold: Float, _ handler: @escaping (inout State, Bool) -> Void) -> Self {
        onNearTopIf(threshold) { state, near in
            handler(&state, near)
            return true
        }
    }

    /// Return false to record the report without rebuilding the view.
    /// Negative and NaN thresholds both mean zero.
    public func onNearTopIf(_ threshold: Float, _ report: @escaping (inout State, Bool) -> Bool) -> Self {
        var copy = self
        copy.handlers.nearTopReport = (max(0, threshold), report)
        return copy
    }

    public func onFarFromBottom(_ min: Float, _ handler: @escaping (inout State, Bool) -> Void) -> Self {
        onFarFromBottomIf(min) { state, far in
            handler(&state, far)
            return true
        }
    }

    public func onFarFromBottomUnder(_ min: Float, frame: String, _ handler: @escaping (inout State, Bool) -> Void) -> Self {
        onFarFromBottomIf(min, frame: frame) { state, far in
            handler(&state, far)
            return true
        }
    }

    public func onFarFromBottomIf(_ min: Float, frame: String? = nil, _ report: @escaping (inout State, Bool) -> Bool) -> Self {
        var copy = self
        copy.handlers.farFromBottomReport = (min, frame, report)
        if copy.fixedScrollTailGap { copy.runtimeExtras["scroll.fixedTailGap"] = nil }
        return copy
    }

    internal var fixedScrollTailGap: Bool {
        runtimeExtra("scroll.fixedTailGap") as? Bool == true
    }

    /// Report whether more than a fixed margin remains below the viewport.
    /// Shares the observer slot with onFarFromBottom. The last builder wins.
    public func onScrollTailGap(_ margin: Float, _ handler: @escaping (inout State, Bool) -> Void) -> Self {
        onScrollTailGapIf(margin) { state, far in
            handler(&state, far)
            return true
        }
    }

    /// Reports once on mount and on transitions. Return false to skip a rebuild.
    public func onScrollTailGapIf(_ margin: Float, _ report: @escaping (inout State, Bool) -> Bool) -> Self {
        var copy = self
        copy.handlers.farFromBottomReport = (max(0, margin), nil, report)
        copy.runtimeExtras["scroll.fixedTailGap"] = true
        return copy
    }

    public func onScrollTailGapHandler(_ margin: Float, _ handler: ScrollBoolHandler) -> Self {
        onScrollTailGapIf(margin, handler.call)
    }

    public func onScrollOffset(_ handler: @escaping (ScrollPos) -> Void) -> Self {
        var copy = self
        copy.handlers.onScrollOffset = handler
        copy.handlers.onScrollOffsetToken = allocateScrollOffsetHandlerToken()
        return copy
    }

    public func chainScrollOffset(_ handler: @escaping (ScrollPos) -> Void) -> Self {
        var copy = self
        if let prev = copy.handlers.onScrollOffset {
            copy.handlers.onScrollOffset = { pos in
                prev(pos)
                handler(pos)
            }
        } else {
            copy.handlers.onScrollOffset = handler
        }
        copy.handlers.onScrollOffsetToken = allocateScrollOffsetHandlerToken()
        return copy
    }

    public func onScroll(_ handler: @escaping (inout State, ScrollPos, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onScroll = handler
        return copy
    }

    public func scrollAnchor(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.scrollAnchorEnabled = enabled
        return copy
    }

    public func scrollFade(_ fade: ScrollFade) -> Self {
        var copy = self
        copy.scrollEdgeFadeWidth = fade.width
        copy.scrollFadeStyle = fade.style
        return copy
    }

    public consuming func stickyTop(_ offset: Float = 0) -> Self {
        var copy = self
        let clean = offset.isFinite ? offset : 0
        var cfg = copy.stickyConfig ?? StickyConfig()
        cfg.vertical = .top(clean)
        cfg.tail = false
        copy.stickyConfig = cfg
        copy.layout.sticky = .top(clean)
        return copy
    }

    public consuming func stickyTopShowing(_ show: Float) -> Self {
        var copy = stickyTop(show)
        var cfg = copy.stickyConfig ?? StickyConfig()
        cfg.tail = true
        copy.stickyConfig = cfg
        return copy
    }

    public consuming func stickyBottom(_ offset: Float = 0) -> Self {
        var copy = self
        let clean = offset.isFinite ? offset : 0
        var cfg = copy.stickyConfig ?? StickyConfig()
        cfg.vertical = .bottom(clean)
        cfg.tail = false
        copy.stickyConfig = cfg
        copy.layout.sticky = .bottom(clean)
        return copy
    }

    public consuming func stickyLeft(_ offset: Float = 0) -> Self {
        var copy = self
        let clean = offset.isFinite ? offset : 0
        var cfg = copy.stickyConfig ?? StickyConfig()
        cfg.horizontal = .left(clean)
        copy.stickyConfig = cfg
        copy.layout.sticky = cfg.edge
        return copy
    }

    /// Hold the trailing edge within the horizontal scroll viewport and the
    /// immediate parent. RTL mirrors the edge unless the element is unmirrored.
    public consuming func stickyRight(_ offset: Float = 0) -> Self {
        var copy = self
        var cfg = copy.stickyConfig ?? StickyConfig()
        cfg.horizontal = .right(offset.isFinite ? offset : 0)
        copy.stickyConfig = cfg
        copy.layout.sticky = cfg.edge
        return copy
    }

    public func stuckShadow(_ shadow: Shadow) -> Self {
        var copy = self
        var cfg = copy.stickyConfig ?? StickyConfig()
        cfg.shadows.append(shadow)
        copy.stickyConfig = cfg
        return copy
    }

    public func stuckFade(lead: Float, span: Float) -> Self {
        var copy = self
        var cfg = copy.stickyConfig ?? StickyConfig()
        cfg.fade = (lead, max(0, span))
        copy.stickyConfig = cfg
        return copy
    }

    public func stuckReveal(_ span: Float) -> Self {
        var copy = self
        var cfg = copy.stickyConfig ?? StickyConfig()
        cfg.reveal = max(1e-3, span)
        copy.stickyConfig = cfg
        return copy
    }

    // MARK: - Visual Styling

    public consuming func bg(_ color: Color) -> Self {
        var copy = self
        copy.background = color
        return copy
    }

    public func linearGradient(top: Color, bottom: Color, angleRadians: Float = .pi * 0.5) -> Self {
        var copy = self
        copy.gradient = .linear(top: top, bottom: bottom, angleRadians: angleRadians)
        return copy
    }

    public func radialGradient(inner: Color, outer: Color) -> Self {
        var copy = self
        copy.gradient = .radial(inner: inner, outer: outer)
        return copy
    }

    public consuming func rounded(_ r: Float) -> Self {
        var copy = self
        copy.corners = .all(r)
        return copy
    }

    /// Apple continuous squircle corners (`radii < 0` in shader).
    public consuming func continuousRounded(_ r: Float) -> Self {
        var copy = self
        copy.corners = .all(-abs(r))
        return copy
    }

    public consuming func corners(_ tl: Float, _ tr: Float, _ br: Float, _ bl: Float) -> Self {
        var copy = self
        copy.corners = Corners(tl, tr, br, bl)
        return copy
    }

    public consuming func pill() -> Self {
        rounded(9999)
    }

    public consuming func border(_ width: Float, _ color: Color) -> Self {
        var copy = self
        copy.borderWidth = max(0, width)
        copy.borderColor = color
        if copy.borderSides != nil { copy.borderSides = nil }
        if copy._cold?._runtimeExtras?[RenderExtrasKey.borderGradient] != nil {
            copy.runtimeExtras.removeValue(forKey: RenderExtrasKey.borderGradient)
        }
        return copy
    }

    public consuming func borderSides(top: Float = 0, right: Float = 0, bottom: Float = 0, left: Float = 0, color: Color) -> Self {
        func width(_ value: Float) -> Float { value.isFinite ? max(0, value) : 0 }
        let sides = Sides(top: width(top), right: width(right), bottom: width(bottom), left: width(left))
        let widest = max(sides.top, sides.right, sides.bottom, sides.left)
        var copy = border(widest, color)
        if sides != .all(widest) { copy.borderSides = sides }
        return copy
    }

    /// Dash and gap lengths in points. A nonpositive or nonfinite length
    /// leaves the existing border solid. Phase is independent of the pattern.
    public consuming func borderDash(_ dash: Float, _ gap: Float) -> Self {
        var copy = self
        let phase = copy.dashedBorder?.phase ?? copy._cold?.pendingDashPhase ?? 0
        copy.ensureCold().pendingDashPhase = phase
        copy.dashedBorder = dash.isFinite && gap.isFinite && dash > 0 && gap > 0
            ? (dash, gap, phase) : nil
        return copy
    }

    public consuming func borderDashPhase(_ phase: Float) -> Self {
        var copy = self
        let phase = phase.isFinite ? phase : 0
        copy.ensureCold().pendingDashPhase = phase
        copy.dashedBorder?.phase = phase
        return copy
    }

    public consuming func dashedBorder(_ width: Float, _ color: Color, dash: Float = 4, gap: Float = 4, phase: Float = 0) -> Self {
        var copy = self
        copy.borderWidth = max(0.5, width)
        copy.borderColor = color
        copy.dashedBorder = (dash, gap, phase)
        return copy
    }

    public consuming func shadow(_ s: Shadow) -> Self {
        var copy = self
        copy.shadows.append(s)
        return copy
    }

    public consuming func shadows(_ list: [Shadow]) -> Self {
        var copy = self
        copy.shadows.append(contentsOf: list)
        return copy
    }

    public consuming func opacity(_ a: Float) -> Self {
        var copy = self
        copy.opacity = a.clamped(to: 0...1)
        return copy
    }

    public consuming func scale(_ s: Float) -> Self {
        var copy = self
        let valid = s.isFinite && s >= 0 ? s : 1
        copy.scale = Vec2(valid, valid)
        return copy
    }

    public consuming func scale(_ x: Float, _ y: Float) -> Self {
        var copy = self
        copy.scale = Vec2(x, y)
        return copy
    }

    public consuming func rotate(_ radians: Float) -> Self {
        var copy = self
        copy.rotate = radians.isFinite ? radians : 0
        return copy
    }

    public consuming func origin(_ x: Float, _ y: Float) -> Self {
        var copy = self
        copy.origin = Vec2(x.isFinite ? x : 0.5, y.isFinite ? y : 0.5)
        return copy
    }

    public consuming func offset(_ x: Float, _ y: Float) -> Self {
        var copy = self
        copy.offset = Vec2(x.isFinite ? x : 0, y.isFinite ? y : 0)
        return copy
    }

    public consuming func blur(_ radius: Float) -> Self {
        var copy = self
        copy.blur = max(0, radius)
        return copy
    }

    public consuming func backdropBlur(_ radius: Float) -> Self {
        backdropBlur(BackdropBlur(radius))
    }

    /// Whether this element's own offset rounds independently at paint
    /// time. Turn this off when children carry an opposite layout offset
    /// so the two fractional translations cancel before text is snapped.
    public consuming func pixelSnapOffset(_ on: Bool = true) -> Self {
        var copy = self
        copy.pixelSnapOffsetEnabled = on
        return copy
    }

    public consuming func pixelSnap(_ on: Bool = true) -> Self {
        var copy = self
        copy.pixelSnapEnabled = on
        return copy
    }

    /// Snaps this element's children as Blink does inside a box with paint containment
    /// (`contain: paint`, `content` or `strict`) whose top-left is `origin`, in window points.
    public func paintContained(_ origin: Vec2) -> Self {
        var copy = self
        copy.paintContain = origin
        return copy
    }

    /// Convenience overload of ``paintContained(_:)`` taking separate `x` and `y` window points.
    public func paintContained(_ x: Float, _ y: Float) -> Self {
        paintContained(Vec2(x, y))
    }

    /// While it moves, this element and everything in its subtree snap to whole device pixels
    /// every frame (`El::motion_snaps`), stepping a pixel at a time instead of gliding.
    public func motionSnaps(_ on: Bool = true) -> Self {
        var copy = self
        copy.motionSnapsEnabled = on
        return copy
    }

    public func clipRounded(_ radius: Float) -> Self {
        var copy = self
        copy.applyParityClip { target in
            target.clipCorners = nil
            target.clipRadius = max(0, radius)
        }
        return copy
    }

    public func clipCorners(_ radii: Corners) -> Self {
        var copy = self
        let clamped = Corners(
            max(0, radii.topLeft),
            max(0, radii.topRight),
            max(0, radii.bottomRight),
            max(0, radii.bottomLeft)
        )
        copy.applyParityClip { target in
            target.clipCorners = clamped
            target.clipRadius = clamped.maxMagnitude
        }
        return copy
    }

    public func clipSoft(_ fade: Float) -> Self {
        let f = Self.fadeDistance(fade)
        var copy = self
        copy.applyParityClip { target in
            target.ensureCold().clipAxes = .both
            target.clipFade = SIMD4<Float>(f, f, f, f)
        }
        return copy
    }

    public func clipFade(left: Float = 0, top: Float = 0, right: Float = 0, bottom: Float = 0) -> Self {
        var copy = self
        copy.applyParityClip { target in
            target.ensureCold().clipAxes = .both
            target.clipFade = SIMD4(Self.fadeDistance(left), Self.fadeDistance(top),
                                    Self.fadeDistance(right), Self.fadeDistance(bottom))
        }
        return copy
    }

    public func clipFadeLinear(left: Float = 0, top: Float = 0, right: Float = 0, bottom: Float = 0) -> Self {
        var copy = self
        copy.applyParityClip { target in
            target.ensureCold().clipAxes = .both
            target.clipFade = SIMD4(Self.fadeDistance(left, linear: true), Self.fadeDistance(top, linear: true),
                                    Self.fadeDistance(right, linear: true), Self.fadeDistance(bottom, linear: true))
        }
        return copy
    }

    public consuming func hoverGroup() -> Self {
        var copy = self
        copy.isHoverGroup = true
        return copy
    }

    public func hoverGroupShared(_ key: String) -> Self {
        var copy = self
        copy.isHoverGroup = true
        copy.hoverGroupShare = key
        return copy
    }

    public func groupOpacity(_ rest: Float, _ hovered: Float) -> Self {
        var copy = self
        copy.groupOpacity = (rest.clamped(to: 0...1), hovered.clamped(to: 0...1))
        return copy
    }

    public func groupColor(_ color: Color) -> Self {
        var copy = self
        copy.groupColor = color
        return copy
    }

    public func hoverAlone() -> Self {
        var copy = self
        copy.isHoverAlone = true
        return copy
    }

    public func instantChanges() -> Self {
        var copy = self
        copy.hasInstantChanges = true
        return copy
    }

    public func animatedChanges() -> Self {
        var copy = self
        copy.hasAnimatedChanges = true
        return copy
    }

    public func enterDelay(_ seconds: Float) -> Self {
        var copy = self
        copy.enterDelay = seconds.isFinite ? max(0, seconds) : 0
        return copy
    }

    public func looping(_ spec: LoopSpec) -> Self {
        var copy = self
        copy.loopingSpec = spec
        return copy
    }

    public func cycle(_ c: Cycle) -> Self {
        looping(.cycle(c))
    }

    /// Animates opacity, scale, translation and rotation on the shared render clock.
    /// A one-shot holds its final pose unless it releases. Reduced motion and
    /// explicit settle land it immediately. A new key replays the sequence.
    public func sequence(_ frames: MotionSequence) -> Self {
        looping(.sequence(frames))
    }

    public func scrollEdgeFade(_ width: Float) -> Self {
        scrollFade(.strength(width))
    }

    public func scrollMargin(_ pts: Float) -> Self {
        var copy = self
        copy.scrollMarginPts = max(0, pts)
        return copy
    }

    public func above(_ key: String, gutter: Float = 0) -> Self {
        anchored(key, side: .top, align: .start, gap: gutter)
    }

    public func anchored(_ key: String, side: Side, align: Align = .start, gap: Float = 0) -> Self {
        var copy = self
        copy.layout.isAbsolute = true
        copy.anchor = Anchor(key: key, side: side, align: align, gap: gap)
        return copy
    }

    public func anchoredFit(_ key: String, side: Side, align: Align = .start, gap: Float = 0) -> Self {
        var copy = anchored(key, side: side, align: align, gap: gap)
        copy.anchor?.fit = true
        return copy
    }

    /// Associate an outside-press layer with its trigger's modal and paint
    /// ordering. Its origin is the window or anchoredIn boundary origin.
    public func anchoredBackdrop(_ key: String) -> Self {
        var copy = self
        copy.layout.isAbsolute = true
        copy.anchor = Anchor(key: key, side: .bottom, unscaled: true, backdrop: true)
        return copy
    }

    /// Distance in window points used for edge clamping, flipping and fitting.
    public func anchoredMargin(_ points: Float) -> Self {
        var copy = self
        copy.anchor?.margin = Anchor.sanitize(points)
        return copy
    }

    public func anchoredUnscaled() -> Self {
        var copy = self
        copy.anchor?.unscaled = true
        return copy
    }

    public func anchoredRound() -> Self {
        var copy = self
        copy.anchor?.round = true
        return copy
    }

    public func shape(_ s: Shape) -> Self {
        var copy = self
        copy.shapes.append(s)
        return copy
    }

    // MARK: - Typography Modifiers

    public consuming func font(_ style: TextStyle) -> Self {
        var copy = self
        // Per-element hanging indent, code-block style, span styles and byte order survive a
        // style swap, as upstream's `TextCold` / `TextSpec` fields do (`c49e2103e`, `19d4ccfee`,
        // `2bc25b066`, `17b7cc5ac`).
        let previous = copy.textStyle
        let keepLayout = previous.lineLayouts, keepIndent = previous.textIndent
        let keepMiddle = previous.middleTruncate
        let keepColumns = previous.textColumns
        let keepLines = previous.maxLines, keepWrap = previous.wrap
        let keepElide = previous.elide, keepAnywhere = previous.wrapAnywhere
        let keepAlign = previous.align
        let keepTypography = previous._ext.value
        let keepHang = previous.hangingIndent, keepCode = previous.codeBlockStyle
        let keepSpanStyles = previous.spanStyles, keepByteOrder = previous.isByteOrder
        var resolved = style
        if !style.suppliesAlignment && keepAlign != .leading { resolved.align = keepAlign }
        if !style.suppliesWrap {
            if keepWrap != .noWrap { resolved.wrap = keepWrap }
            if keepAnywhere { resolved.wrapAnywhere = true }
            if style.maxLines == 0 { resolved.maxLines = keepLines }
            if style.elide == .end { resolved.elide = keepElide }
        }
        if style.monoTabColumns == defaultMonoTabColumns && keepTypography.monoTabColumns != defaultMonoTabColumns {
            resolved.monoTabColumns = keepTypography.monoTabColumns
        }
        if style.lineHeightMode == .relative && keepTypography.lineHeightMode != .relative {
            resolved.lineHeightMode = keepTypography.lineHeightMode
        }
        if style.pretty == nil, let value = keepTypography.pretty { resolved.pretty = value }
        if copy.isSecure { resolved.lineLayouts = [] }
        else if style.lineLayouts.isEmpty { resolved.lineLayouts = keepLayout }
        if style.textIndent == 0 { resolved.textIndent = keepIndent }
        if style.hangingIndent.isNone { resolved.hangingIndent = keepHang }
        if keepColumns.isActive && !style.textColumns.isActive {
            resolved.textColumns = keepColumns
            resolved.wrap = keepWrap
            resolved.maxLines = keepLines
        }
        if let keepMiddle, style.middleTruncate == nil {
            resolved.middleTruncate = keepMiddle
            resolved.elide = .middle
            resolved.maxLines = keepLines
            resolved.wrap = keepWrap
        }
        if style.codeBlockStyle == .default { resolved.codeBlockStyle = keepCode }
        if style.spanStyles.isEmpty { resolved.spanStyles = keepSpanStyles }
        if keepByteOrder && !style.isByteOrder { resolved = resolved.byteOrder(true) }
        copy.textStyle = resolved
        return copy
    }

    public consuming func size(_ fontSize: Float) -> Self {
        var copy = self
        copy.textStyle.size = fontSize
        return copy
    }

    public consuming func weight(_ w: Float) -> Self {
        var copy = self
        copy.textStyle.weight = w
        return copy
    }

    public consuming func bold() -> Self { weight(700) }
    public consuming func semibold() -> Self { weight(600) }
    public consuming func medium() -> Self { weight(500) }
    public consuming func mono() -> Self { var c = self; c.textStyle.family = .monospace; return c }
    public consuming func italic(_ on: Bool = true) -> Self { var c = self; c.textStyle.italic = on; return c }
    public consuming func lineHeight(_ lh: Float) -> Self { var c = self; c.textStyle.lineHeight = lh; return c }
    public consuming func letterSpacing(_ spacing: Float) -> Self { var c = self; c.textStyle.letterSpacing = spacing; return c }
    public consuming func tracking(_ spacing: Float) -> Self { letterSpacing(spacing) }
    public consuming func textAlign(_ align: TextAlign) -> Self { var c = self; c.textStyle.align = align; return c }
    public consuming func noWrap() -> Self { var c = self; c.textStyle.wrap = .noWrap; return c }
    public consuming func wrapText() -> Self { var c = self; c.textStyle.wrap = .wrap; return c }
    public consuming func wrap(_ mode: TextWrap) -> Self { var c = self; c.textStyle.wrap = mode; return c }
    public consuming func ellipsis() -> Self {
        var c = self
        c.textStyle.wrap = .ellipsis
        c.allowLabelShrink()
        return c
    }

    /// Sets the element's resolving writing direction (`ltr`, `rtl`, or `auto` first-strong).
    public func dir(_ direction: Direction) -> Self {
        var copy = self
        copy.explicitDir = direction
        return copy
    }

    /// Keeps child order and horizontal padding/alignment unmirrored in RTL,
    /// resetting children back to LTR unless explicitly overridden.
    public func unmirrored() -> Self {
        var copy = self
        copy.isUnmirrored = true
        return copy
    }

    /// Mirrors this element horizontally in RTL, including directional icons, rotations and looped slides.
    public func mirrorInRtl(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.mirrorInRtl = enabled
        return copy
    }

    /// Resolve each paragraph from its own words, carrying the preceding
    /// paragraph's direction over blank and numeric lines. Fields stay intact.
    public func dirByParagraph() -> Self {
        resolvingParagraphDirections()
    }

    public consuming func color(_ c: Color) -> Self {
        var copy = self
        copy.textColor = c
        return copy
    }

    public func placeholder(_ p: String, color: Color? = nil) -> Self {
        var copy = self
        copy.placeholder = p
        if let color { copy.placeholderColor = color }
        return copy
    }

    /// Lays this field's placeholder out in `style` rather than the field's own (`El::placeholder_font`, `#896`).
    public func placeholderFont(_ style: TextStyle) -> Self {
        var copy = self
        copy.placeholderFont = style
        return copy
    }

    /// Breaks this text's lines greedily even when `TextSystem.setPrettyWrap(true)` is active (`El::wrap_greedy`, `#882`).
    public func wrapGreedy(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.isWrapGreedy = enabled
        return copy
    }

    /// Shapes each newline-delimited line as its own layout piece so streaming multi-line text
    /// (such as Markdown code blocks) reuses unchanged lines across commits (`El::by_line`, `#1133`).
    public func byLine(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.isByLine = enabled
        return copy
    }

    public func caret(_ color: Color, selection: Color? = nil) -> Self {
        var copy = self
        copy.caretColor = color
        if let selection { copy.selectionColor = selection }
        return copy
    }

    // MARK: - Motion & Live Modifiers

    public func animateLayout(_ spring: Spring = MotionTokens.SETTLE) -> Self {
        var copy = self
        copy.layoutAnim = LayoutAnim(spring: spring)
        return copy
    }

    public func animateLayout(_ spec: LayoutAnim) -> Self {
        var copy = self
        copy.layoutAnim = spec
        return copy
    }

    public func animate(_ spring: Spring = MotionTokens.SNAPPY) -> Self {
        var copy = self
        copy.styleSpring = spring
        return copy
    }

    public func transition(_ t: Transition) -> Self {
        var copy = self
        copy.transition = t
        return copy
    }

    public func liveOpacity(_ binding: Binding<Float>) -> Self {
        bindLive(.opacity, binding)
    }

    public func liveScale(_ binding: Binding<Float>) -> Self {
        bindLive(.scale, binding)
    }

    /// Overrides the authored conic start angle in clockwise radians.
    /// An angle loop adds its current turn to the binding.
    public func liveConicAngle(_ binding: Binding<Float>) -> Self {
        bindLive(.conicAngle, binding)
    }

    /// Overrides the authored border phase in logical points. A dash
    /// loop adds one dash-plus-gap length over each period.
    public func liveDashPhase(_ binding: Binding<Float>) -> Self {
        bindLive(.dashPhase, binding)
    }

    public func liveBlur(_ binding: Binding<Float>) -> Self {
        bindLive(.blur, binding)
    }

    public func liveOffset(_ binding: Binding<Vec2>) -> Self {
        bindLive(.offset, binding)
    }

    public func liveFill(_ binding: Binding<Color>) -> Self {
        bindLive(.fill, binding)
    }

    public func liveRect(_ binding: Binding<MotionRect>) -> Self {
        bindLive(.rect, binding)
    }

    public func liveTrim(_ binding: Binding<Vec2>) -> Self {
        bindLive(.trim, binding)
    }

    /// Binds this element's text color to a live `Color` source (`El::live_text_color`).
    public func liveTextColor(_ binding: Binding<Color>) -> Self {
        bindLive(.textColor, binding)
    }

    /// Binds this element's border color to a live `Color` source (`El::live_border`).
    public func liveBorder(_ binding: Binding<Color>) -> Self {
        bindLive(.borderColor, binding)
    }

    /// Binds this element's shadow color to a live `Color` source (`El::live_shadow`).
    public func liveShadow(_ binding: Binding<Color>) -> Self {
        bindLive(.shadowColor, binding)
    }

    /// Binds both stops of this element's vertical gradient to live `Color` sources (`El::live_gradient`).
    public func liveGradient(_ top: Binding<Color>, _ bottom: Binding<Color>) -> Self {
        bindLive(.gradientTop, top).bindLive(.gradientBottom, bottom)
    }

    /// Names this element explicitly in tooling traces (`El::trace_name`).
    public func traceName(_ name: StaticString) -> Self {
        var copy = self
        copy.traceNameValue = name.description
        copy.ensureCold().runtimeExtras["staticTraceName"] = true
        return copy
    }

    /// Dynamic Swift labels remain available to in-process tools. Strict
    /// captures exclude them just like dynamic element keys.
    @_disfavoredOverload
    public func traceName(_ name: String) -> Self {
        var copy = self
        copy.traceNameValue = name
        return copy
    }

    /// Assigns the `(class, host)` metadata namespace in tooling traces (`El::trace_namespace`).
    public func traceNamespace(_ className: String, _ host: String) -> Self {
        var copy = self
        copy.traceNamespaceValue = (className, host)
        return copy
    }

    internal func bindLive<T: LiveValue>(_ target: BoundLiveProperty.Target, _ b: Binding<T>) -> Self {
        var copy = self
        let entry = BoundLiveProperty(target: target, source: b.live.source, enter: b.enter, leave: b.leave)
        if let index = copy.liveBindings.firstIndex(where: { $0.target == target }) {
            copy.liveBindings[index] = entry
        } else {
            copy.liveBindings.append(entry)
        }
        return copy
    }

    // MARK: - Interaction, Focus & Accessibility

    public consuming func hover(_ bg: Color) -> Self {
        var copy = self
        copy.hoverBg = bg
        return copy
    }

    /// Curves used by this element's hover fill and `hoverGroup` transitions (`El::hover_motion`).
    public func hoverMotion(_ enter: Anim<Float>, _ exit: Anim<Float>) -> Self {
        var copy = self
        copy.hoverMotionSpec = (enter, exit)
        return copy
    }

    /// Curves used by this element's hover fill and `hoverGroup` transitions (`Spring` overload).
    public func hoverMotion(_ enter: Spring, _ exit: Spring) -> Self {
        hoverMotion(Anim(curve: .spring(enter)), Anim(curve: .spring(exit)))
    }

    /// Default hover curves for this element and descendants without their own `hoverMotion` (`El::hover_motion_within`).
    public func hoverMotionWithin(_ enter: Anim<Float>, _ exit: Anim<Float>) -> Self {
        var copy = self
        copy.hoverWithinSpec = (enter, exit)
        return copy
    }

    /// Default hover curves for this element and descendants (`Spring` overload).
    public func hoverMotionWithin(_ enter: Spring, _ exit: Spring) -> Self {
        hoverMotionWithin(Anim(curve: .spring(enter)), Anim(curve: .spring(exit)))
    }

    /// The `(enter, exit)` hover curves attached by `hoverMotionWithin` (`El::hover_within_curves`).
    public func hoverWithinCurves() -> (enter: Anim<Float>, exit: Anim<Float>)? {
        hoverWithinSpec
    }

    /// Adds children's premultiplied colors (`Blend::PlusLighter`) while a direct child has intermediate opacity (`El::dissolve`).
    public func dissolve() -> Self {
        var copy = self
        copy.isDissolve = true
        return copy
    }

    /// Displays `pixels` sized/stretched to fill this element's box (`El::pixels`).
    public func pixels(_ pixels: Pixels) -> Self {
        var copy = self
        copy.pixelsPayload = pixels
        copy.pixelsFitMode = nil
        copy.ensureCold().pixelsWrap = nil
        copy.ensureCold().webImageUrl = nil
        return copy
    }

    /// Displays `pixels` centered at its own aspect ratio (`SurfaceFit.fit` or `.fill`, `El::pixels_fit`).
    public func pixelsFit(_ pixels: Pixels, _ fit: SurfaceFit) -> Self {
        var copy = self
        copy.pixelsPayload = pixels
        copy.pixelsFitMode = fit
        copy.ensureCold().pixelsWrap = nil
        copy.ensureCold().webImageUrl = nil
        return copy
    }

    public consuming func press(_ bg: Color) -> Self {
        var copy = self
        copy.pressBg = bg
        return copy
    }

    /// Colors text, icons, and vector shapes in this element's subtree while pressed (`El::press_color`).
    public consuming func pressColor(_ color: Color) -> Self {
        var copy = self
        copy.pressColor = color
        return copy
    }

    public consuming func pressScale(_ factor: Float = 0.97) -> Self {
        var copy = self
        let value = factor.isFinite && factor > 0 && factor != 1 ? factor : nil
        if value != nil || copy._cold != nil { copy.pressScaleFactor = value }
        return copy
    }

    public consuming func focusRing(_ color: Color, offset: Float = 2.0) -> Self {
        var copy = self
        copy.focusRingColor = color
        copy.focusRingWidth = 2.0
        copy.focusRingOffset = offset
        copy.focusWithinRing = nil
        copy.ensureCold().focusRingFor = nil
        copy.focusWithinKeyboard = false
        copy.noFocusRing = false
        copy.focusable = true
        return copy
    }

    public consuming func focusRing(_ width: Float, offset: Float, _ color: Color) -> Self {
        var copy = self
        copy.focusRingColor = color
        copy.focusRingWidth = width
        copy.focusRingOffset = offset
        copy.focusWithinRing = nil
        copy.ensureCold().focusRingFor = nil
        copy.focusWithinKeyboard = false
        copy.noFocusRing = false
        return copy
    }

    public consuming func focusable(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.focusable = enabled
        copy.focusOptOut = !enabled
        return copy
    }

    public consuming func focused(_ requested: Bool = true) -> Self {
        var copy = self
        copy.isFocusRequested = requested
        return copy
    }

    public consuming func tabIndex(_ order: Int) -> Self {
        var copy = self
        copy.tabIndex = order
        return copy
    }

    public consuming func defaultButton(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.isDefaultButton = enabled
        return copy
    }

    public consuming func noFocusRing(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.noFocusRing = enabled
        return copy
    }

    public consuming func focusHighlight(_ color: Color) -> Self {
        var copy = self
        copy.focusHighlightColor = color
        return copy
    }

    /// Paint-only background highlight over UTF-8 byte ranges of text (`El::text_highlight`).
    public func textHighlight(_ highlight: TextHighlight) -> Self {
        guard !highlight.byteRange.isEmpty || highlight.isCaret else { return self }
        var copy = self
        var list = copy.textHighlights ?? []
        list.append(highlight)
        copy.textHighlights = list
        return copy
    }

    /// Attaches multiple paint-only text highlights (`El::text_highlights`).
    public func textHighlights(_ highlights: [TextHighlight]) -> Self {
        var copy = self
        var list = copy.textHighlights ?? []
        let previous = list.count
        list.append(contentsOf: highlights.lazy.filter { !$0.byteRange.isEmpty || $0.isCaret })
        guard list.count != previous else { return self }
        copy.textHighlights = list
        return copy
    }

    public func focusWithinRing(_ color: Color, width: Float = 2.0, offset: Float = 2.0) -> Self {
        var copy = self
        copy.focusWithinRing = (width, offset, color)
        copy.focusRingColor = nil
        copy.ensureCold().focusRingFor = nil
        copy.focusWithinKeyboard = false
        copy.noFocusRing = false
        return copy
    }

    /// `focusWithinRing` that shows only while the keyboard put focus on this element or inside
    /// it (Tab, an arrow in a group, `Tx.focus` with a ring): not for a click, a focus handed over
    /// without a ring, or the window coming back to the front with focus where it was
    /// (`El::focus_visible_within_ring`, #1297).
    public func focusVisibleWithinRing(_ color: Color, width: Float = 2.0, offset: Float = 2.0) -> Self {
        var copy = focusWithinRing(color, width: width, offset: offset)
        copy.focusWithinKeyboard = true
        return copy
    }

    /// Positional overload matching `focusRing(_ width:offset:_ color:)`.
    public func focusVisibleWithinRing(_ width: Float, offset: Float, _ color: Color) -> Self {
        focusVisibleWithinRing(color, width: width, offset: offset)
    }

    public func focusWithinFlat(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.focusWithinFlat = enabled
        return copy
    }

    public func focusFollows(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.isFocusFollowsSelection = enabled
        copy.ensureCold().runtimeExtras.removeValue(forKey: "manualActivation")
        return copy
    }

    public func autofocus(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.autofocus = enabled
        if enabled { copy.focusable = true }
        return copy
    }

    public func focusSelected(_ selected: Bool = true) -> Self {
        var copy = self
        copy.isFocusSelected = selected
        return copy
    }

    public func revealSelected(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.isRevealSelected = enabled
        return copy
    }

    // MARK: - Growth & Virtualization Modifiers

    public func growth(_ spec: GrowthSpec = .default) -> Self {
        var copy = self
        copy.growthSpec = spec
        return copy
    }

    /// Rounds each in-flow row's content or fixed height to the nearest logical point in a
    /// non-wrapping flex column. The solver rounds before distributing flex space and keeps
    /// padding, gaps, margins, percentage heights and aspect-ratio heights at their exact sizes.
    /// A virtual list on this column also rounds its estimate for unmeasured rows.
    public func wholeRows() -> Self {
        var copy = self
        copy.layout.wholeRows = true
        return copy
    }

    var effectiveVirtualEstimate: Float {
        let estimate = max(1, virtualEstimate ?? 40)
        return layout.isWholeRowsColumn ? LayoutStyle.wholeRowLength(estimate) : estimate
    }

    public func streaming(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.isStreaming = enabled
        return copy
    }

    public func reveal(_ wordFade: Float) -> Self {
        reveal(wordFade: max(0, wordFade))
    }

    public func arrivesWhole() -> Self {
        var copy = self
        copy.isArrivesWhole = true
        return copy
    }

    public func foldGlide(_ spring: Spring) -> Self {
        var copy = self
        copy.isArrivesWhole = true
        copy.foldGlideSpec = FoldGlide(spring: spring, feather: copy.foldGlideSpec?.feather)
        return copy
    }

    public func foldFeather(_ pt: Float) -> Self {
        var copy = self
        if var g = copy.foldGlideSpec {
            g.feather = max(0, pt)
            copy.foldGlideSpec = g
        }
        return copy
    }

    public func virtualize(_ estimatedRowHeight: Float = 32, file: String = #fileID, line: Int = #line) -> Self {
        var copy = self
        copy.virtualEstimate = max(1, estimatedRowHeight)
        if copy.virtualizeSite == nil {
            copy.virtualizeSite = "\(file):\(line)"
        }
        return copy
    }

    public func virtualRows(
        count: Int,
        estimatedRowHeight: Float,
        key: @escaping (State, Int) -> String,
        build: @escaping (State, Int) -> El<State>
    ) -> Self {
        virtualRows(count: count, estimatedRowHeight: estimatedRowHeight, byteExactKeys: false, key: key, build: build)
    }

    /// Set `byteExactKeys` when the original UTF-8 spelling is part of a row's identity,
    /// for example for file paths containing composed and decomposed names.
    public func virtualRows(
        count: Int,
        estimatedRowHeight: Float,
        byteExactKeys: Bool,
        key: @escaping (State, Int) -> String,
        build: @escaping (State, Int) -> El<State>
    ) -> Self {
        var copy = self
        copy.virtualRowsSource = VirtualRowSource(count: count, byteExactKeys: byteExactKeys, key: key, build: build)
        copy.virtualAxis = .vertical
        return copy.virtualize(estimatedRowHeight)
    }

    public func virtualRows(
        _ count: Int,
        _ estimatedRowHeight: Float,
        key: @escaping (State, Int) -> String,
        build: @escaping (State, Int) -> El<State>
    ) -> Self {
        virtualRows(count: count, estimatedRowHeight: estimatedRowHeight, byteExactKeys: false, key: key, build: build)
    }

    package func virtualRows(
        count: Int, estimatedRowHeight: Float, key: @escaping (State, Int) -> String,
        buildContent: @escaping (State, Int) -> VirtualRowContent<State>
    ) -> Self {
        var copy = self
        copy.virtualRowsSource = VirtualRowSource(count: count, byteExactKeys: false, key: key, buildContent: buildContent)
        copy.virtualAxis = .vertical
        return copy.virtualize(estimatedRowHeight)
    }

    public func virtualRowsVersion<H: Hashable>(_ version: H) -> Self {
        var copy = self
        var hasher = Hasher()
        hasher.combine(version)
        let signed = hasher.finalize()
        copy.virtualRowsVersionHash = UInt64(bitPattern: Int64(signed))
        return copy
    }

    public func onVisibleRows(_ handler: @escaping (inout State, Range<Int>) -> Bool,
                              file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> Self {
        var copy = self
        copy.handlers.registerSite(.visibleRows, file, line, column)
        copy.handlers.onVisibleRows = handler
        return copy
    }

    public func focusGroup(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.focusGroup = enabled
        return copy
    }

    public func modal(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.isModal = enabled
        return copy
    }

    public func modal(clickOutside: Bool, dismiss: @escaping (inout State) -> Void) -> Self {
        modalTx(clickOutside: clickOutside) { state, _ in dismiss(&state) }
    }

    public func modalTx(clickOutside: Bool, dismiss: @escaping (inout State, inout Tx) -> Void) -> Self {
        var copy = self
        if copy.isModal {
            let options = copy.ensureCold()
            options.modalTrap = false
            options.modalWheelOutside = false
            options.modalSecondaryRepost = nil
            options.runtimeExtras[ModalScopeExtras.host] = nil
        }
        copy.isModal = true
        copy.modalClickOutside = clickOutside
        copy.handlers.modalDismiss = dismiss
        return copy
    }

    public func modalClickOutside(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.modalClickOutside = enabled
        return copy
    }

    public func inert(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.isInert = enabled
        return copy
    }

    /// Marks the drawn, ancestor-clipped rectangle as an explicit native overlay input hit region (`El::hit`).
    public func hit(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.isHit = enabled
        return copy
    }

    public func secure(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.isSecure = enabled
        if enabled {
            if copy._cold?.lineFills != nil { copy.ensureCold().lineFills = nil }
            copy.clearRangeProjection()
            if !copy.textHelpRanges.isEmpty { copy.textHelpRanges = [] }
            copy.textStyle.lineLayouts = []
            if !copy.textLinks.isEmpty && !copy.hasEditLens && copy.role == .text {
                copy.focusable = false
            }
            copy.textLinks = []
            // Writing nil through handlers would give inert cycles an input table.
            if copy.hasAuthoredHandlers {
                copy.handlers.onLink = nil
                copy.handlers.onLinkSecondary = nil
            }
            copy.runtimeExtras[Self.selectableExtraKey] = false
            copy.dropLineWidgetChildren()
        }
        return copy
    }

    public func revealed(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.isRevealed = enabled
        return copy
    }

    public consuming func role(_ r: ElementRole) -> Self {
        var copy = self
        if copy._cold?.runtimeExtras[Self.rawRoleExtraKey] != nil {
            copy.runtimeExtras[Self.rawRoleExtraKey] = nil
            copy.runtimeExtras[Self.explicitGroupExtraKey] = nil
        }
        copy.role = r
        return copy
    }
    public consuming func label(_ l: String) -> Self { setLabel(l); return self }
    public mutating func setLabel(_ label: String) { a11yLabel = label }
    /// The explicit label, before deriving an accessible name from children.
    public func labelRef() -> String? { a11yLabel }
    /// Zero-copy `label` from a compile-time `StaticString` literal (`El::label_static`).
    public func labelStatic(_ label: StaticString) -> Self { var c = self; c.a11yLabelCow = .staticString(label); return c }
    public mutating func setHelp(_ help: String) {
        guard !help.isEmpty || _cold != nil else { return }
        a11yHelp = help.isEmpty ? nil : help
        isHelpWhenTruncated = false
        ensureCold().helpKeyChips = nil
        if descendantHelp != nil { ensureCold().runtimeExtras["descendantHelp"] = nil }
    }

    public func help(_ h: String) -> Self {
        var c = self
        c.setHelp(h)
        return c
    }
    public func helpWhenTruncated(_ h: String) -> Self {
        var c = help(h)
        if !h.isEmpty {
            c.isHelpWhenTruncated = true
        }
        return c
    }
    public func helpRow(_ text: String) -> Self {
        var c = self
        if let existing = c.a11yHelp, !existing.isEmpty {
            c.a11yHelp = existing + String(runeHelpRowSeparator) + text
        } else {
            return c.help(text)
        }
        return c
    }
    public func helpKeys(_ keys: [String]) -> Self {
        helpKeys(keys.map(HelpKey.text))
    }
    public func helpSide(_ side: Side) -> Self {
        var c = self
        c.helpSide = side
        return c
    }
    public func helpAbove() -> Self {
        helpSide(.top)
    }
    /// Keeps the tooltip showing whatever the pointer does while `open` is true, as a
    /// `Tooltip forceOpen` does (e.g. a Copy button's "Copied" after a press). Only one shows at
    /// a time; with several, the first drawn (`El::help_open`, #1300).
    public func helpOpen(_ open: Bool) -> Self {
        var c = self
        if open || c._cold != nil {
            c.isHelpOpen = open
        }
        return c
    }
    public func selected(_ val: String?) -> Self { var c = self; c.a11ySelected = val; return c }
    public func expanded(_ val: Bool?) -> Self { var c = self; c.a11yExpanded = val; return c }
    /// Outline or heading depth for accessibility (1-based ARIA `aria-level`, `El::level`).
    public func level(_ level: Int) -> Self { var c = self; c.a11yLevel = level; return c }
    public func headingLevel(_ l: Int) -> Self { var c = self; c.role = .heading; c.a11yLevel = l; return c }
    public func itemSelected(_ on: Bool = true) -> Self { var c = self; c.itemSelected = on; return c }
    public func focusReturn(_ trigger: String) -> Self { var c = self; c.focusReturnKey = trigger; return c }

    public func description(_ text: String) -> Self { var c = self; c.a11yDescription = text; return c }
    /// Zero-copy `description` from a compile-time `StaticString` literal (`El::description_static`).
    public func descriptionStatic(_ text: StaticString) -> Self { var c = self; c.a11yDescriptionCow = .staticString(text); return c }
    public func activeDescendant(_ key: String) -> Self { var c = self; c.a11yActiveDescendant = key; return c }
    public func a11yValue(_ text: String) -> Self { var c = self; c.a11yValue = text; return c }

    public func rangeValue(_ value: Double, min: Double, max: Double) -> Self {
        var c = self
        let step = c.a11yRange?.step
        c.a11yRange = A11yRange(value: value, min: min, max: max, step: step)
        return c
    }

    @_disfavoredOverload
    public func rangeValue(_ value: Float, min: Float, max: Float) -> Self {
        rangeValue(Double(value), min: Double(min), max: Double(max))
    }

    public func rangeStep(_ step: Double) -> Self {
        var c = self
        var r = c.a11yRange ?? A11yRange(value: 0, min: 0, max: 0)
        r.step = step
        c.a11yRange = r
        return c
    }

    @_disfavoredOverload
    public func rangeStep(_ step: Float) -> Self {
        rangeStep(Double(step))
    }

    public func checked(_ on: Bool) -> Self {
        var c = self
        c.a11yChecked = on ? .trueState : .falseState
        return c
    }

    public func checkedMixed() -> Self {
        var c = self
        c.a11yChecked = .mixed
        return c
    }

    /// Marks the control unavailable to assistive technology and removes it
    /// from keyboard focus. Leave off the press handler too when a pointer
    /// should have no effect. Use `ariaDisabled` to retain keyboard focus.
    public func disabled(_ on: Bool = true) -> Self {
        var c = self
        c.a11yDisabled = on
        if on {
            c.focusable = false
            c.focusOptOut = true
        }
        return c
    }

    public consuming func a11yHidden() -> Self {
        var c = self
        c.isA11yHidden = true
        return c
    }

    public func labelledBy(_ key: String) -> Self { var c = self; c.a11yLabelledBy = key; return c }
    public func describedBy(_ key: String) -> Self { var c = self; c.a11yDescribedBy = key; return c }
    public func busy(_ on: Bool = true) -> Self { var c = self; c.a11yBusy = on; return c }
    public func invalid(_ on: Bool = true) -> Self { var c = self; c.a11yInvalid = on; return c }
    public func readOnly(_ on: Bool = true) -> Self { var c = self; c.a11yReadOnly = on; return c }
    public func sorted(_ ascending: Bool?) -> Self { var c = self; c.a11ySorted = ascending; return c }
    public func liveRegion(_ live: LiveRegionPoliteness?) -> Self { var c = self; c.a11yLive = live; return c }
    public consuming func positionInSet(_ position: Int, size: Int) -> Self { var c = self; c.a11yPosInSet = (position, size); return c }
    public func shortcutHint(_ keys: String) -> Self { var c = self; c.a11yShortcutHint = keys; return c }

    /// The pointer shape shown while hovering or pressing this element (`el::layout::cursor`).
    public consuming func cursor(_ cursor: Cursor) -> Self {
        var c = self
        c.runtimeExtras["cursor"] = cursor
        return c
    }

    internal var attachedCursor: Cursor? {
        runtimeExtras["cursor"] as? Cursor
    }

    public func href(_ url: String) -> Self {
        var c = self
        c.a11yHref = url
        c.role = .link
        c.focusable = true
        c.handlers.onClick = { _, tx in
            if url.contains(":") { _ = try? tx.openUrl(url) }
        }
        return c
    }

    /// Reads the accessibility/link URL configured on this element (`El::link_url`).
    public var linkURL: String? { a11yHref }

    /// Configures a link destination URL (alias of `href(_:)` with pointer cursor).
    public func linkURL(_ url: String) -> Self {
        var copy = href(url)
        if copy.attachedCursor == nil {
            copy = copy.cursor(.pointer)
        }
        return copy
    }

    /// Solid fill applied while keyboard-focused (`El::focus_fill`).
    public func focusFill(_ color: Color) -> Self {
        var copy = self
        copy.focusFillColor = color
        return copy
    }

    /// Pressing this overlay forwards focus to the focusable element underneath it (`El::press_focuses_below`).
    public func pressFocusesBelow(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.pressFocusesBelow = enabled
        return copy
    }

    /// Marks this element as not initiating native window background drag (`El::no_window_drag`).
    public func noWindowDrag(_ enabled: Bool = true) -> Self {
        var copy = self
        if enabled {
            if copy.isWindowDrag { copy.runtimeExtras.removeValue(forKey: "windowDrag") }
            copy.ensureCold().windowResizeEdge = nil
        }
        copy.noWindowDrag = enabled
        return copy
    }

    /// Marks a custom editor's caret element so IME activates there when no `textInput` is focused (`El::ime_cursor`).
    public func imeCursor(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.isImeCursor = enabled
        return copy
    }

    /// With `imeCursor`: on macOS, while this caret holds the input method, Option is treated as Alt (`El::ime_option_as_alt`).
    public func imeOptionAsAlt(_ on: Bool = true) -> Self {
        var copy = self
        if on || copy._cold != nil {
            copy.isImeOptionAsAlt = on
        }
        return copy
    }

    /// With `imeCursor`: advertise the input method's content purpose while this caret holds the
    /// input method (`.normal`, `.password`, `.terminal`) (`El::ime_purpose`, `#2942`).
    public func imePurpose(_ purpose: ImePurpose) -> Self {
        var copy = self
        if purpose != .normal || copy._cold != nil {
            copy.imePurposeValue = purpose
        }
        return copy
    }

    /// Fires when pressing empty non-interactive background inside this element (`El::on_background_press`).
    public func onBackgroundPress(_ handler: @escaping (inout State) -> Void) -> Self {
        onBackgroundPress(TxHandler(handler))
    }

    /// Fires with transaction access when pressing background inside this element (`El::on_background_press_tx`).
    public func onBackgroundPressTx(_ handler: @escaping (inout State, inout Tx) -> Void) -> Self {
        onBackgroundPress(TxHandler(handler))
    }

    /// Fires with full press coordinates when pressing background inside this element.
    public func onBackgroundPress(_ handler: @escaping (inout State, PointerPress, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onBackgroundPress = handler
        copy.focusable = false
        copy.focusOptOut = true
        return copy
    }

    /// Handles secondary (right-click) press in element-local coordinates (`El::on_secondary_press_local`).
    public func onSecondaryPressLocal(_ handler: @escaping (inout State, PointerPress, inout Tx) -> Void) -> Self {
        onSecondaryClick(handler)
    }

    /// Handles secondary (right-click) press with `PointerEvent` coordinates (`El::on_secondary_press_local`).
    @_disfavoredOverload
    public func onSecondaryPressLocal(_ handler: @escaping (inout State, PointerEvent, inout Tx) -> Void) -> Self {
        onSecondaryClick { state, press, tx in
            let ev = press.event(pressing: tx.pressing())
            handler(&state, ev, &tx)
        }
    }

    /// Observes pointer movement in element-local coordinates (`El::on_pointer_move_local`).
    public func onPointerMoveLocal(_ handler: @escaping (inout State, PointerPress, inout Tx) -> Void,
                                   file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> Self {
        var copy = self
        copy.handlers.registerSite(.pointerMoveLocal, file, line, column)
        copy.handlers.onPointerMove = handler
        return copy
    }

    /// Observes pointer movement with `PointerEvent` coordinates (`El::on_pointer_move_local`).
    @_disfavoredOverload
    public func onPointerMoveLocal(_ handler: @escaping (inout State, PointerEvent, inout Tx) -> Void,
                                   file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> Self {
        onPointerMoveLocal({ state, press, tx in
            let ev = press.event(pressing: tx.pressing())
            handler(&state, ev, &tx)
        }, file: file, line: line, column: column)
    }

    /// Drag callback that does not read or mutate `State` (`El::on_drag_any`).
    public func onDragAny(_ handler: @escaping (Drag, inout Tx) -> Void) -> Self {
        onDrag { _, drag, tx in handler(drag, &tx) }
    }

    // MARK: - Event Handlers

    /// A primary mouse press activates the element on down. Touch, keyboard, and
    /// accessibility activation retain their ordinary click timing.
    public func pressOnDown() -> Self {
        var copy = self
        copy.handlers.pressOnDown = true
        return copy
    }

    public consuming func onClick(_ handler: @escaping (inout State) -> Void) -> Self {
        onPress(handler)
    }

    public consuming func onClick(_ handler: @escaping (inout State, inout Tx) -> Void) -> Self {
        onPress(handler)
    }

    internal mutating func installPrimaryPress(_ handler: TxHandler, promote: Bool) {
        if promote {
            if !a11yDisabled && !focusOptOut && !focusable { focusSource = .press }
            if role == .group { role = .button }
        }
        handlers.onPress = handler
    }

    public consuming func onClickPress(_ handler: @escaping (inout State, PointerPress, inout Tx) -> Void) -> Self {
        var copy = self
        if !copy.a11yDisabled && !copy.focusOptOut && !copy.focusable { copy.focusSource = .press }
        if copy.role == .group { copy.role = .button }
        copy.handlers.onClickPress = handler
        return copy
    }

    public func onDoubleClick(_ handler: @escaping (inout State, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onDoubleClick = handler
        return copy
    }

    public func onSecondaryClick(_ handler: @escaping (inout State, PointerPress, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onSecondaryClick = handler
        return copy
    }

    /// Handles a middle-button click (`El::on_middle_press`): fires on middle release inside when
    /// not handled by `pointerButtons` opt-in or a link, without changing focus or starting drags.
    public func onMiddlePress(_ handler: @escaping (inout State, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onMiddlePress = handler
        return copy
    }

    /// Makes `link.byteRange` of this text pressable (`crates/rune/src/el/text.rs:397`).
    /// Label links have their own tab stops. In editors links share the field's
    /// focus, so selection and double clicks still work across linked text.
    public func link(_ link: TextLink) -> Self {
        var copy = self
        guard !copy.isSecure else { return copy }
        guard copy.hasEditLens || copy.plainText != nil || copy.richSpans != nil || copy.liveText != nil || copy.role == .text else {
            return copy
        }
        var links = copy.textLinks
        links.append(link)
        copy.textLinks = links
        if !copy.hasEditLens { copy.focusable = true }
        return copy
    }

    /// Registers an activation handler invoked with the pressed/focused `TextLink.id` (`crates/rune/src/el/text.rs:409`).
    public func onLink(_ handler: @escaping (inout State, String, inout Tx) -> Void) -> Self {
        var copy = self
        guard !copy.isSecure else { return copy }
        guard copy.hasEditLens || copy.plainText != nil || copy.richSpans != nil || copy.liveText != nil || copy.role == .text else {
            return copy
        }
        copy.handlers.onLink = handler
        return copy
    }

    /// Convenience `onLink` overload when no `Tx` mutation is needed.
    public func onLink(_ handler: @escaping (inout State, String) -> Void) -> Self {
        onLink { state, id, _ in handler(&state, id) }
    }

    /// Registers a secondary-click handler invoked with the `TextLink.id` and press coordinates (`crates/rune/src/el/text.rs:419`).
    public func onLinkSecondary(_ handler: @escaping (inout State, String, PointerPress, inout Tx) -> Void) -> Self {
        var copy = self
        guard !copy.isSecure else { return copy }
        guard copy.hasEditLens || copy.plainText != nil || copy.richSpans != nil || copy.liveText != nil || copy.role == .text else {
            return copy
        }
        copy.handlers.onLinkSecondary = handler
        return copy
    }

    /// Secondary press (right-click or macOS control-click) on a `Mark.pill` inside this
    /// `textInput` (`El::on_pill_secondary`, #1293). Called with the pill's id and the press
    /// coordinates; return `true` to handle it (opening a pill-specific menu) or `false` to fall
    /// through to the field's standard context menu.
    public func onPillSecondary(_ handler: @escaping (inout State, String, PointerPress, inout Tx) -> Bool) -> Self {
        var copy = self
        guard copy.hasEditLens || copy.role == .textInput else { return copy }
        copy.handlers.onPillSecondary = handler
        return copy
    }

    public func onPointerDown(_ handler: @escaping (inout State, PointerPress, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onPointerDown = handler
        return copy
    }

    public func onPointerUp(_ handler: @escaping (inout State, PointerPress, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onPointerUp = handler
        return copy
    }

    /// Observes pointer movement over this element without creating a native overlay input region (`El::on_pointer_move`).
    public func onPointerMove(_ handler: @escaping (inout State, PointerPress, inout Tx) -> Void,
                              file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> Self {
        var copy = self
        copy.handlers.registerSite(.pointerMove, file, line, column)
        copy.handlers.onPointerMove = handler
        return copy
    }

    /// Observes pointer movement over this element without reading `State` (`El::on_pointer_move_any`).
    public func onPointerMoveAny(_ handler: @escaping (PointerPress, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onPointerMove = { _, press, tx in handler(press, &tx) }
        return copy
    }

    /// Observes pointer movement with `PointerEvent` without reading `State`.
    @_disfavoredOverload
    public func onPointerMoveAny(_ handler: @escaping (PointerEvent, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onPointerMove = { _, press, tx in
            let ev = press.event(pressing: tx.pressing())
            handler(ev, &tx)
        }
        return copy
    }

    public func onHover(_ handler: @escaping (inout State, Bool, inout Tx) -> Void,
                        file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> Self {
        var copy = self
        copy.handlers.registerSite(.hover, file, line, column)
        copy.handlers.onHover = handler
        copy.ensureCold().hoverTargetOnly = false
        return copy
    }

    /// Called with `true` when the pointer enters this element's visible rect and `false` when
    /// it leaves (descendants included). Never acts as a hit blocker (`El::on_hover_change`).
    public consuming func onHoverChange(_ handler: @escaping (inout State, Bool, inout Tx) -> Void,
                              file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> Self {
        var copy = self
        copy.handlers.registerSite(.hoverChange, file, line, column)
        copy.handlers.onHoverChange = handler
        return copy
    }

    /// `onHoverChange` without reading app `State` (`El::on_hover_change_any`).
    public func onHoverChangeAny(_ handler: @escaping (Bool, inout Tx) -> Void,
                                 file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> Self {
        var copy = self
        copy.handlers.registerSite(.hoverChange, file, line, column)
        copy.handlers.onHoverChange = { _, inside, tx in handler(inside, &tx) }
        return copy
    }

    /// Chains a state-agnostic `onHoverChange` handler after any existing `onHoverChange`,
    /// staying `liveOnly` only when both handlers request `liveOnly` (`El::chain_hover_change_any`).
    public func chainHoverChangeAny(_ handler: @escaping (Bool, inout Tx) -> Void,
                                    file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> Self {
        var copy = self
        if let prev = copy.handlers.onHoverChange {
            copy.handlers.onHoverChange = { state, inside, tx in
                prev(&state, inside, &tx)
                let previous = tx.takeChainFlags()
                handler(inside, &tx)
                tx.mergeChainFlags(previous)
            }
        } else {
            copy.handlers.registerSite(.hoverChange, file, line, column)
            copy.handlers.onHoverChange = { _, inside, tx in handler(inside, &tx) }
        }
        return copy
    }

    /// Delays `onHoverChange` enter/leave callbacks by `[enter, leave]` seconds.
    public func hoverDelays(enter: Float, leave: Float) -> Self {
        hoverDelays(Double(enter), Double(leave))
    }

    public func onDrag(_ handler: @escaping (inout State, Drag, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onDrag = handler
        return copy
    }

    /// Invoked when a drag gesture ends (`cancelled == true` if aborted via `Escape`).
    public func onDragEnd(_ handler: @escaping (inout State, Bool, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onDragEnd = handler
        return copy
    }

    // MARK: Outbound OS Drag-Out (`drag_out/mod.rs`)

    /// Marks this element as an OS drag source; `provider(state)` runs only when the pointer moves past the threshold.
    public func dragOut(_ provider: @escaping (State) -> DragItem?) -> Self {
        var copy = self
        copy.handlers.dragOut = provider
        return copy
    }

    /// Distance in points the pointer must travel after press before `dragOut` starts (defaults to `DragItem.defaultThreshold`).
    public func dragThreshold(_ points: Float) -> Self {
        var copy = self
        copy.handlers.dragThreshold = max(0, points)
        return copy
    }

    /// Called once when an outbound OS drag session begins for this element.
    public func onDragStart(_ handler: @escaping (inout State, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onDragStart = handler
        return copy
    }

    /// Called once when an outbound OS drag session ends (paired 1:1 with `onDragStart`).
    public func onDragOutEnd(_ handler: @escaping (inout State, DragOutcome, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onDragOutEnd = handler
        return copy
    }

    // MARK: Per-Element OS File Drop (`el/drop.rs`)

    private mutating func ensureDropSpec() {
        if handlers.drop == nil {
            handlers.drop = DropSpec<State>()
        }
    }

    /// Accepts OS files dropped onto this element.
    public func onDropFiles(_ handler: @escaping (inout State, [URL], inout Tx) -> Void) -> Self {
        var copy = self
        copy.ensureDropSpec()
        copy.setDesktopDropFiles(handler)
        return copy
    }

    /// Receives plain text dropped from another app. For a drag that offers both files
    /// and text, a file target anywhere under the pointer takes precedence.
    public func onDropText(_ handler: @escaping (inout State, String, inout Tx) -> Void) -> Self {
        var copy = self
        copy.ensureDropSpec()
        copy.handlers.drop?.onDropText = handler
        return copy
    }

    /// Restricts which dragged files this drop zone accepts.
    public func acceptsFiles(_ predicate: @escaping (URL) -> Bool) -> Self {
        var copy = self
        copy.ensureDropSpec()
        copy.handlers.drop?.accepts = predicate
        return copy
    }

    /// Restricts accepted dropped files by extension (case-insensitive, leading dot optional).
    public func acceptsExtensions(_ extensions: [String]) -> Self {
        acceptsFiles { url in
            DropSpec<State>.matchesExtension(extensions, url: url)
        }
    }

    /// Notifies when matching dragged files enter (`true`) or leave (`false`) this drop zone.
    public func onDropHover(_ handler: @escaping (inout State, Bool, inout Tx) -> Void) -> Self {
        var copy = self
        copy.ensureDropSpec()
        copy.handlers.drop?.onDropHover = handler
        return copy
    }

    /// Called once per frame while matching dragged files move inside this drop zone (`tx.dropPoint` holds coordinates).
    public func onDropMove(_ handler: @escaping (inout State, [URL], inout Tx) -> Void) -> Self {
        var copy = self
        copy.ensureDropSpec()
        copy.handlers.drop?.onDropMove = handler
        return copy
    }

    /// Reports a drag in element-local and window coordinates. The URL overload remains
    /// available to Swift callers that want to inspect a path-backed payload.
    @_disfavoredOverload
    public func onDropMove(_ handler: @escaping (inout State, PointerEvent, inout Tx) -> Void) -> Self {
        onDropMove { (state: inout State, _: [URL], tx: inout Tx) in
            guard let point = tx.dropPoint else { return }
            let event = PointerEvent(
                x: point.local.x, y: point.local.y,
                windowX: point.window.x, windowY: point.window.y,
                w: point.elementSize.x, h: point.elementSize.y, pressing: false
            )
            handler(&state, event, &tx)
        }
    }

    /// Called when files rejected by `acceptsFiles`/`acceptsExtensions` are dropped on this drop zone.
    public func onDropRejected(_ handler: @escaping (inout State, [URL], inout Tx) -> Void) -> Self {
        var copy = self
        copy.ensureDropSpec()
        copy.setDesktopDropRejected(handler)
        return copy
    }

    /// Notifies when dragged files with none matching enter (`true`) or leave (`false`) this drop zone.
    public func onDropRejectedHover(_ handler: @escaping (inout State, Bool, inout Tx) -> Void) -> Self {
        var copy = self
        copy.ensureDropSpec()
        copy.handlers.drop?.onDropRejectedHover = handler
        return copy
    }

    public func onKey(_ handler: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> Self {
        var copy = self
        copy.handlers.onKey = handler
        return copy
    }

    /// Handles logical key releases on the focused element, its ancestors, or root/modal (`El::on_key_up`).
    public func onKeyUp(_ handler: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> Self {
        var copy = self
        copy.handlers.onKeyUp = handler
        return copy
    }

    /// Handles a focused text field's key before `TextEdit` processes it; return `true` to consume (`El::on_input_key`).
    public func onInputKey(_ handler: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> Self {
        var copy = self
        copy.handlers.onInputKey = handler
        return copy
    }

    public func onPhysicalInput(_ handler: @escaping (inout State, PhysicalInput, inout Tx) -> Bool) -> Self {
        var copy = self
        copy.handlers.onPhysicalInput = handler
        return copy
    }

    public func onWheel(_ handler: @escaping (inout State, WheelEvent, inout Tx) -> Bool,
                        file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> Self {
        var copy = self
        copy.handlers.registerSite(.wheel, file, line, column)
        copy.handlers.onWheel = handler
        return copy
    }

    /// Handles trackpad pinch magnification gestures over this element (`El::on_magnify`).
    public func onMagnify(_ handler: @escaping (inout State, MagnifyEvent, inout Tx) -> Bool) -> Self {
        var copy = self
        copy.handlers.onMagnify = handler
        return copy
    }

    /// Handles two-finger trackpad rotation gestures over this element (`El::on_rotate`).
    public func onRotate(_ handler: @escaping (inout State, RotateEvent, inout Tx) -> Bool) -> Self {
        var copy = self
        copy.handlers.onRotate = handler
        return copy
    }

    /// Handles smart magnify (two-finger double tap) over this element (`El::on_smart_magnify`).
    public func onSmartMagnify(_ handler: @escaping (inout State, Float, Float, inout Tx) -> Bool) -> Self {
        var copy = self
        copy.handlers.onSmartMagnify = handler
        return copy
    }

    /// Opts additional mouse buttons (such as `.middle`) into `onPress` and `onDrag` (`El::pointer_buttons`).
    public func pointerButtons<S: Sequence>(_ buttons: S) -> Self where S.Element == PointerButton {
        var copy = self
        var set = copy.handlers.pointerButtons ?? [.primary]
        for b in buttons { set.insert(b) }
        copy.handlers.pointerButtons = set
        return copy
    }

    /// Slider/stepper keyboard increments while focused (`El::on_step`): Left/Down `-1`, Right/Up `+1`, PageDown `-10`, PageUp `+10`.
    public func onStep(_ handler: @escaping (inout State, Int, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onStep = handler
        copy.focusable = true
        if copy.role == .group { copy.role = .slider }
        return copy
    }

    /// Slider/stepper Home (`false`) and End (`true`) limit handler (`El::on_step_limit`).
    public func onStepLimit(_ handler: @escaping (inout State, Bool, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onStepLimit = handler
        return copy
    }

    /// Called with a `Tx` when this element's screen `[x, y, width, height]` moves (`El::on_screen_layout_tx`).
    public func onScreenLayoutTx(_ handler: @escaping (inout State, [Float], inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onScreenLayout = handler
        return copy
    }
    /// Handles paste text at root/modal level or on an element (`El::on_paste`).
    public func onPaste(_ handler: @escaping (inout State, String, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onPaste = handler
        return copy
    }

    /// Handles rich clipboard paste payloads (`El::on_paste_content`).
    public func onPasteContent(_ handler: @escaping (inout State, ClipboardContent, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onPasteContent = handler
        return copy
    }

    /// Inspects or consumes a clipboard paste targeted at this focused input (`El::on_input_paste`).
    /// Return `true` to consume the paste; return `false` to let `TextEdit` insert the text afterward.
    public func onInputPaste(_ handler: @escaping (inout State, ClipboardContent, inout Tx) -> Bool) -> Self {
        var copy = self
        copy.handlers.onInputPaste = handler
        return copy
    }

    public func onChange(_ handler: @escaping (inout State, String, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onTextChange = handler
        return copy
    }

    /// Intercepts or observes edits to this `textInput` before/as they commit (`El::on_input_change`).
    public func onInputChange(_ handler: @escaping (inout State, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onInputChange = { state, _, tx in
            handler(&state, &tx)
            return false
        }
        return copy
    }

    /// Inspects an incoming text-input edit (`newText`) and returns `true` to reject/consume it.
    public func onInputChange(_ handler: @escaping (inout State, String, inout Tx) -> Bool) -> Self {
        var copy = self
        copy.handlers.onInputChange = handler
        return copy
    }

    public func onSubmit(_ handler: @escaping (inout State, String, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onTextSubmit = handler
        return copy
    }

    /// Configures spellcheck state and listens for spellcheck toggles (`El::on_spellcheck`).
    public func onSpellcheck(_ enabled: Bool, _ handler: @escaping (inout State, Bool, inout Tx) -> Void) -> Self {
        var copy = self
        copy.isSpellcheck = enabled
        copy.handlers.onSpellcheckEnabled = enabled
        copy.handlers.onSpellcheck = handler
        return copy
    }

    /// Rebinds this `textInput` to a custom `(get, set)` accessor pair (`el::input::edit_access`).
    public func onEdit(
        get: @escaping (State) -> TextEdit,
        set: @escaping (inout State, TextEdit) -> Void
    ) -> Self {
        var copy = self
        copy.handlers.editLens = (get: get, set: set)
        return copy
    }

    /// Rebinds this `textInput` to a named `EditAccessor` (`el::input::edit_access`).
    public func onEdit(_ access: EditAccessor<State>) -> Self {
        onEdit(get: access.get, set: access.set)
    }

    /// Receives spellcheck dictionary language selection changes (`El::on_spellcheck_languages`).
    public func onSpellcheckLanguages(_ handler: @escaping (inout State, [String], inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onSpellcheckLanguages = handler
        return copy
    }

    /// Wraps this `textInput` in a bounded vertical auto-growing scroll container (`el::input::auto_grow`).
    public func autoGrow(minLines: Int = 1, maxLines: Int = 6) -> Self {
        Rune.autoGrow(self, minLines: minLines, maxLines: maxLines)
    }

    // MARK: - CSS Grid, Block, Flight & Spellcheck Modifiers

    public func block() -> Self {
        var copy = self
        copy.layout.displayMode = .block
        return copy
    }

    public func grid(
        columns: [GridTrack] = [],
        rows: [GridTrack] = [],
        autoFlow: GridAutoFlow = .row,
        justifyItems: AlignItems = .stretch
    ) -> Self {
        var copy = self
        copy.layout.displayMode = .grid
        var gs = copy.layout.grid ?? GridContainerStyle()
        if !columns.isEmpty {
            gs.templateColumns = columns
            gs.autoColumnsMode = nil
        }
        if !rows.isEmpty {
            gs.templateRows = rows
            gs.autoRowsMode = nil
        }
        gs.autoFlow = autoFlow
        gs.justifyItems = justifyItems
        copy.layout.grid = gs
        return copy
    }

    public func gridTemplateColumns(_ tracks: [GridTrack]) -> Self {
        var copy = self
        copy.layout.displayMode = .grid
        var gs = copy.layout.grid ?? GridContainerStyle()
        gs.templateColumns = tracks
        gs.autoColumnsMode = nil
        copy.layout.grid = gs
        return copy
    }

    public func gridTemplateRows(_ tracks: [GridTrack]) -> Self {
        var copy = self
        copy.layout.displayMode = .grid
        var gs = copy.layout.grid ?? GridContainerStyle()
        gs.templateRows = tracks
        gs.autoRowsMode = nil
        copy.layout.grid = gs
        return copy
    }

    public func gridAutoColumns(_ tracks: [GridTrack]) -> Self {
        var copy = self
        copy.layout.displayMode = .grid
        var gs = copy.layout.grid ?? GridContainerStyle()
        gs.autoColumns = tracks.isEmpty ? [.auto] : tracks
        copy.layout.grid = gs
        return copy
    }

    public func gridAutoRows(_ tracks: [GridTrack]) -> Self {
        var copy = self
        copy.layout.displayMode = .grid
        var gs = copy.layout.grid ?? GridContainerStyle()
        gs.autoRows = tracks.isEmpty ? [.auto] : tracks
        copy.layout.grid = gs
        return copy
    }

    public func gridAutoFlow(_ flow: GridAutoFlow) -> Self {
        var copy = self
        copy.layout.displayMode = .grid
        var gs = copy.layout.grid ?? GridContainerStyle()
        gs.autoFlow = flow
        copy.layout.grid = gs
        return copy
    }

    public func gridTemplateAreas(_ areas: [[String]]) -> Self {
        var copy = self
        copy.layout.displayMode = .grid
        var gs = copy.layout.grid ?? GridContainerStyle()
        gs.templateAreas = areas
        copy.layout.grid = gs
        return copy
    }

    public func justifyItems(_ align: AlignItems) -> Self {
        var copy = self
        var gs = copy.layout.grid ?? GridContainerStyle()
        gs.justifyItems = align
        copy.layout.grid = gs
        return copy
    }

    public func alignContent(_ justify: JustifyContent) -> Self {
        var copy = self
        var gs = copy.layout.grid ?? GridContainerStyle()
        gs.alignContent = justify
        copy.layout.alignContent = justify
        copy.layout.grid = gs
        return copy
    }

    public func equalColumns(_ count: Int) -> Self {
        gridTemplateColumns(GridTrack.repeatCount(max(1, count), .fr(1)))
    }

    public func gridCell(column: Int) -> Self {
        gridColumn(.line(column + 1), row: .line(1))
    }

    public func gridColumn(_ start: GridPlacement, end: GridPlacement? = nil, row: GridPlacement? = nil) -> Self {
        var copy = self
        var gi = copy.layout.gridItem ?? GridItemStyle()
        gi.column = start
        if let end { gi.columnEnd = end }
        if let row { gi.row = row }
        copy.layout.gridItem = gi
        return copy
    }

    public func gridRow(_ start: GridPlacement, end: GridPlacement? = nil) -> Self {
        var copy = self
        var gi = copy.layout.gridItem ?? GridItemStyle()
        gi.row = start
        if let end { gi.rowEnd = end }
        copy.layout.gridItem = gi
        return copy
    }

    public func gridArea(_ name: String) -> Self {
        var copy = self
        var gi = copy.layout.gridItem ?? GridItemStyle()
        gi.area = name
        copy.layout.gridItem = gi
        return copy
    }

    public func justifySelf(_ align: JustifySelf) -> Self {
        var copy = self
        var gi = copy.layout.gridItem ?? GridItemStyle()
        gi.justifySelf = align
        copy.layout.gridItem = gi
        return copy
    }

    public func flightId(_ id: String) -> Self {
        var copy = self
        copy.flightId = id
        copy.ensureCold().interpolateMatchedClip = false
        return copy
    }

    public func matched(_ id: String, spring: Spring? = nil) -> Self {
        var copy = self
        copy.flightId = id
        copy.ensureCold().interpolateMatchedClip = true
        copy.flightSpring = spring
        return copy
    }

    public func matchedCrop() -> Self {
        var copy = self
        copy.isMatchedCrop = true
        return copy
    }

    public func spellcheck(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.spellcheck = enabled
        return copy
    }
}

// MARK: - Top-Level Declarative Element Constructors (`row`, `col`, `el`, `text`, ...)

@inlinable
public func row<State>() -> El<State> {
    El<State>(direction: .row)
}

@inlinable
public func col<State>() -> El<State> {
    El<State>(direction: .column)
}

@inlinable
public func el<State>() -> El<State> {
    El<State>(direction: .row)
}

public func grid<State>(
    columns: [GridTrack] = [],
    rows: [GridTrack] = [],
    autoFlow: GridAutoFlow = .row
) -> El<State> {
    El<State>(direction: .row).grid(columns: columns, rows: rows, autoFlow: autoFlow)
}

public func block<State>() -> El<State> {
    El<State>(direction: .column).block()
}

/// A terminal grid. Use track arrays with the layout overload for a CSS grid.
public func grid<State>(
    columns: Int, cellWidth: Float, cellHeight: Float, rows: [GridRow]
) -> El<State> {
    terminalGrid(columns: columns, cellWidth: cellWidth, cellHeight: cellHeight, rows: rows)
}

public func terminalGrid<State>(
    columns: Int,
    cellWidth: Float,
    cellHeight: Float,
    rows: [TerminalGridRow]
) -> El<State> {
    var node = El<State>(direction: .row)
    node.terminalGridPayload = TerminalGrid(
        columns: columns,
        cellWidth: cellWidth,
        cellHeight: cellHeight,
        rows: rows
    )
    return node.role(.terminal)
}

extension El {
    /// Sets the terminal grid cursor cell (`column`, `row`) exposed as the grid's accessibility caret (`El::grid_caret`).
    public func gridCaret(_ column: Int, _ row: Int) -> Self {
        var copy = self
        guard var grid = copy.terminalGridPayload else { return copy }
        grid.caret = (column: column, row: row)
        copy.terminalGridPayload = grid
        return copy
    }
}

/// Zero-copy accessibility text storage distinguishing compile-time literals from owned `String` values (`#860`).
internal enum CowText: @unchecked Sendable, Equatable {
    case staticString(StaticString)
    case owned(String)

    var stringValue: String {
        switch self {
        case .staticString(let s):
            if s.hasPointerRepresentation {
                return s.withUTF8Buffer { String(decoding: $0, as: UTF8.self) }
            }
            return String(s.unicodeScalar)
        case .owned(let s):
            return s
        }
    }

    var isEmpty: Bool {
        switch self {
        case .staticString(let s):
            return s.hasPointerRepresentation ? (s.utf8CodeUnitCount == 0) : false
        case .owned(let s):
            return s.isEmpty
        }
    }

    static func == (lhs: CowText, rhs: CowText) -> Bool {
        switch (lhs, rhs) {
        case (.staticString(let a), .staticString(let b)):
            if a.hasPointerRepresentation && b.hasPointerRepresentation &&
                a.utf8Start == b.utf8Start && a.utf8CodeUnitCount == b.utf8CodeUnitCount {
                return true
            }
            return lhs.stringValue == rhs.stringValue
        case (.owned(let a), .owned(let b)):
            return a == b
        default:
            return lhs.stringValue == rhs.stringValue
        }
    }
}

@inlinable
public func spacer<State>() -> El<State> {
    El<State>(direction: .row).grow(1.0)
}

public func rule<State>(_ thickness: Float = 1.0, _ color: Color) -> El<State> {
    El<State>(direction: .row)
        .role(.separator)
        .wFull()
        .h(max(0.5, thickness))
        .bg(color)
}

public func text<State>(_ content: String) -> El<State> {
    var node = El<State>(direction: .row)
    node.role = .text
    node.plainText = content
    return node
}

public func liveText<State>(_ handle: LiveText) -> El<State> {
    var node = El<State>(direction: .row)
    node.role = .text
    node.liveText = handle
    node.plainText = handle.get()
    return node
}

public func text<State>(_ handle: LiveText) -> El<State> {
    liveText(handle)
}

public func rich<State>(_ spans: [TextSpan]) -> El<State> {
    var node = El<State>(direction: .row)
    node.role = .text
    node.richSpans = spans
    node.plainText = spans.map(\.text).joined()
    return node
}

public func icon<State>(_ svg: SVGIcon, size: Float = 16.0) -> El<State> {
    let size = IconSwapRegistry.resolvedSize(for: svg, requestedSize: size)
    var node = El<State>(direction: .row)
        .size(size, size)
        .shrink(0)
    node.role = .icon
    node.iconPayload = (svg, size)
    return node
}

public func image<State>(_ atlas: RGBA8Atlas) -> El<State> {
    var node = El<State>(direction: .row)
    node.role = .image
    node.imagePayload = atlas
    if atlas.width > 0 && atlas.height > 0 {
        node.layout.aspectRatio = Float(atlas.width) / Float(atlas.height)
    }
    return node
}

/// Element showing a `Pixels` buffer (`El::pixels` / `El::pixels_fit`).
public func pixels<State>(_ buffer: Pixels, fit: SurfaceFit? = nil) -> El<State> {
    var node = El<State>(direction: .row)
    node.role = .image
    node.pixelsPayload = buffer
    node.pixelsFitMode = fit
    return node
}

public func canvas<State>(_ shape: Shape) -> El<State> {
    var node = El<State>(direction: .row)
    node.role = .image
    node.shapes = [shape]
    return node
}

public func nativeSurface<State>(_ surface: NativeSurface, _ fit: SurfaceFit = .fit) -> El<State> {
    El<State>(direction: .row).nativeSurface(surface, fit)
}

public func video<State>(_ player: Player, _ fit: SurfaceFit = .fit) -> El<State> {
    El<State>(direction: .row).video(player, fit)
}

extension El {
    /// Paints the newest picture pushed into `surface` inside this element's box.
    public func nativeSurface(_ surface: NativeSurface, _ fit: SurfaceFit = .fit) -> Self {
        var copy = self
        copy.surfacePayload = (surface, fit)
        return copy
    }

    /// Plays `player` inside this element's box (`fit` letterboxes, `fill` crops).
    public func video(_ player: Player, _ fit: SurfaceFit = .fit) -> Self {
        nativeSurface(player.surface.retaining(player), fit)
    }

    /// Anchors a `nativeSurface` or `video` frame along `(horizontal, vertical)` inside its box.
    public func surfaceAnchor(_ horizontal: Align, _ vertical: Align) -> Self {
        var copy = self
        copy.surfacePlace.anchor = (horizontal, vertical)
        return copy
    }

    /// Round a cropped `Pixels` image's source origin after mip selection, as in
    /// the Rust renderer. The visible span can still be fractional.
    public func surfaceSnapCropOrigin(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.surfacePlace.snapCropOrigin = enabled
        return copy
    }

    /// Draws a `nativeSurface` or `video` at 1 texel per device pixel without fit scaling.
    public func surfaceUnscaled(_ unscaled: Bool = true) -> Self {
        var copy = self
        copy.surfacePlace.unscaled = unscaled
        return copy
    }
}

/// Value-typed text field configuration mirroring `el::input::InputSpec`.
public struct InputSpec: Sendable, Equatable {
    public var animateLayout: Bool
    public var placeholder: String
    fileprivate var authoredPlaceholder: Color?
    public var placeholderColor: Color {
        get { authoredPlaceholder ?? .white.alpha(0.4) }
        set { authoredPlaceholder = newValue }
    }
    public var placeholderStyle: TextStyle?
    fileprivate var authoredCaret: Color?
    public var caret: Color {
        get { authoredCaret ?? .white }
        set { authoredCaret = newValue }
    }
    fileprivate var authoredSelection: Color?
    public var selection: Color {
        get { authoredSelection ?? .white.alpha(0.2) }
        set { authoredSelection = newValue }
    }
    public var singleLine: Bool
    public var spellcheck: Bool
    public var readOnly: Bool
    public var revealCaretOnFocus: Bool
    public var lineHomeEnd: Bool
    public var inputMode: InputMode?
    public var enterKeyHint: EnterKeyHint?
    public var autofill: Autofill?
    public var nowrap: Bool
    /// Maximum Unicode scalar count enforced by the text field (`El::max_len`, `#2985`).
    public var maxLen: Int?
    public var inputBudget: InputBudget?
    public var textSubstitutions: TextSubstitutions?
    public var textReplacements: [UserTextReplacement]
    public var returnInsertsNewline: Bool?
    public var caretStyle: CaretStyle?
    public var lineLayouts: [LineLayout]
    /// Whether the insertion caret blinks while focused (`El::caret_blink`, `#3043`).
    public var caretBlink: Bool
    /// Custom app-laid-out text geometry lines (`El::text_geometry`, `#3004`).
    public var geometry: [TextGeometryLine]?

    public init(
        animateLayout: Bool = false,
        placeholder: String = "",
        placeholderColor: Color? = nil,
        placeholderStyle: TextStyle? = nil,
        caret: Color? = nil,
        selection: Color? = nil,
        singleLine: Bool = false,
        spellcheck: Bool = false,
        readOnly: Bool = false,
        revealCaretOnFocus: Bool = true,
        lineHomeEnd: Bool = false,
        inputMode: InputMode? = nil,
        enterKeyHint: EnterKeyHint? = nil,
        autofill: Autofill? = nil,
        nowrap: Bool = false,
        maxLen: Int? = nil,
        caretBlink: Bool = true,
        geometry: [TextGeometryLine]? = nil,
        inputBudget: InputBudget? = nil,
        textSubstitutions: TextSubstitutions? = nil,
        textReplacements: [UserTextReplacement] = [],
        returnInsertsNewline: Bool? = nil,
        caretStyle: CaretStyle? = nil,
        lineLayouts: [LineLayout] = []
    ) {
        self.animateLayout = animateLayout
        self.placeholder = placeholder
        self.authoredPlaceholder = placeholderColor
        self.placeholderStyle = placeholderStyle
        self.authoredCaret = caret
        self.authoredSelection = selection
        self.singleLine = singleLine
        self.spellcheck = spellcheck
        self.readOnly = readOnly
        self.revealCaretOnFocus = revealCaretOnFocus
        self.lineHomeEnd = lineHomeEnd
        self.inputMode = inputMode
        self.enterKeyHint = enterKeyHint
        self.autofill = autofill
        self.nowrap = nowrap
        self.maxLen = maxLen
        self.inputBudget = inputBudget
        self.textSubstitutions = textSubstitutions
        self.textReplacements = textReplacements
        self.returnInsertsNewline = returnInsertsNewline
        self.caretStyle = caretStyle
        self.lineLayouts = lineLayouts
        self.caretBlink = caretBlink
        self.geometry = geometry
    }
}

/// Custom `(get, set)` state lens for a `textInput` (`el::input::edit_access`).
public struct EditAccessor<State> {
    public let get: (State) -> TextEdit
    public let set: (inout State, TextEdit) -> Void

    public init(get: @escaping (State) -> TextEdit, set: @escaping (inout State, TextEdit) -> Void) {
        self.get = get
        self.set = set
    }
}

/// Wraps a state `TextEdit` accessor closure pair for `textInput` / `El.onEdit` (`el::input::edit_access`).
public func editAccess<State>(
    get: @escaping (State) -> TextEdit,
    set: @escaping (inout State, TextEdit) -> Void
) -> EditAccessor<State> {
    EditAccessor(get: get, set: set)
}

/// Interactive single-line or multiline text input bound via a Swift `WritableKeyPath<State, TextEdit>`.
public func textInput<State>(
    key: String,
    _ keyPath: WritableKeyPath<State, TextEdit>,
    spec: InputSpec? = nil
) -> El<State> {
    var field: El<State> = textInput(key: key, editAccess(get: { $0[keyPath: keyPath] }, set: { $0[keyPath: keyPath] = $1 }), spec: spec)
    field.handlers.editReadsStoredValue = MemoryLayout<State>.offset(of: keyPath) != nil
    return field
}

/// Interactive text input bound via an explicit `EditAccessor<State>` (`el::input::edit_access`).
public func textInput<State>(
    key: String,
    _ access: EditAccessor<State>,
    spec: InputSpec? = nil
) -> El<State> {
    var node = El<State>(direction: .row)
        .key(key)
        .role(.textInput)
        .focusable(true)
        .clip(true)
    node.ensureCold().implicitFieldClip = true
    node.textStyle.wrap = .wrap
    node.handlers.editLens = (get: access.get, set: access.set)
    if let spec {
        if !spec.placeholder.isEmpty {
            node = node.placeholder(spec.placeholder, color: spec.authoredPlaceholder)
        }
        if let placeholderStyle = spec.placeholderStyle {
            node = node.placeholderFont(placeholderStyle)
        }
        node.caretColor = spec.authoredCaret
        node.selectionColor = spec.authoredSelection
        if spec.singleLine { node = node.singleLine(true) }
        if spec.spellcheck { node = node.spellcheck(true) }
        if spec.animateLayout { node = node.animateEditLayout(true) }
        if spec.readOnly { node = node.readOnly(true) }
        if !spec.revealCaretOnFocus { node = node.revealCaretOnFocus(false) }
        if spec.lineHomeEnd { node = node.lineHomeEnd(true) }
        if let inputMode = spec.inputMode { node = node.inputMode(inputMode) }
        if let hint = spec.enterKeyHint { node = node.enterKeyHint(hint) }
        if let autofill = spec.autofill { node = node.autofill(autofill) }
        if spec.nowrap { node = node.nowrap() }
        if let budget = spec.inputBudget { node = node.inputBudget(budget) }
        else if let maxLen = spec.maxLen { node = node.maxLen(maxLen) }
        if let newlines = spec.returnInsertsNewline { node = node.returnInsertsNewline(newlines) }
        if let subs = spec.textSubstitutions { node = node.textSubstitutions(subs) }
        if !spec.textReplacements.isEmpty { node = node.textReplacements(spec.textReplacements) }
        if let style = spec.caretStyle { node = node.caretStyle(style) }
        if !spec.lineLayouts.isEmpty { node = node.lineLayouts(spec.lineLayouts) }
        if !spec.caretBlink { node = node.caretBlink(false) }
        if let geometry = spec.geometry { node = node.textGeometry(geometry) }
    }
    return node
}

/// Wraps a `textInput` field in a scroll container bounded between `minLines` and `maxLines` (`el::input::auto_grow`).
public func autoGrow<State>(_ field: El<State>, minLines: Int = 1, maxLines: Int = 6) -> El<State> {
    let line = field.textStyle.resolvedLineHeight
    let minL = max(1, minLines)
    let maxL = max(minL, maxLines)
    var adjusted = field
    adjusted.textStyle.wrap = .wrap
    return El<State>(direction: .column)
        .key("scroll")
        .wFull()
        .shrink(1)
        .minH(Float(minL) * line)
        .maxH(Float(maxL) * line)
        .scroll(stickBottom: false)
        .child(adjusted.animateEditLayout())
}
