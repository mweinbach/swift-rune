import RuneMotion

public struct PopupId: Hashable, Sendable, CustomStringConvertible {
    public let raw: UInt64
    public init(raw: UInt64) { self.raw = raw }
    public var description: String { "popup-\(raw)" }
}

public enum PopupInputKind: Sendable, Equatable { case pointer, touch, keyboard }
public enum PopupGrabPolicy: Sendable, Equatable { case none, preferGrab, requireGrab }

/// A seat's input serial is valid only for the lifetime of the parent connection.
/// Serial zero is a valid value after the compositor's sequence wraps.
public struct PopupSerial: Sendable, Equatable {
    public let seat: UInt32
    public let serial: UInt32
    public let generation: UInt64
    public let kind: PopupInputKind

    public init(seat: UInt32, serial: UInt32, generation: UInt64, kind: PopupInputKind) {
        self.seat = seat
        self.serial = serial
        self.generation = generation
        self.kind = kind
    }
}

public enum SerialValidation: Sendable, Equatable { case valid, stale }
public typealias SerialTracker = PopupSerialTracker

public struct PopupSerialTracker: Sendable {
    public private(set) var generation: UInt64 = 1
    private var last: PopupSerial?
    private var rejected: [SIMD2<UInt32>] = []
    public init() {}

    @discardableResult
    public mutating func record(seat: UInt32, serial: UInt32, kind: PopupInputKind) -> PopupSerial {
        rejected.removeAll { $0 == SIMD2(seat, serial) }
        let event = PopupSerial(seat: seat, serial: serial, generation: generation, kind: kind)
        last = event
        return event
    }

    public func validate(_ serial: PopupSerial) -> SerialValidation { isValid(serial) ? .valid : .stale }

    public func isValid(_ serial: PopupSerial) -> Bool {
        serial.generation == generation && !rejected.contains(SIMD2(serial.seat, serial.serial))
    }

    public var latest: PopupSerial? {
        guard let last, isValid(last) else { return nil }
        return last
    }

    public mutating func reject(_ serial: PopupSerial) {
        let pair = SIMD2(serial.seat, serial.serial)
        if !rejected.contains(pair) {
            if rejected.count == 16 { rejected.removeFirst() }
            rejected.append(pair)
        }
        if last?.seat == serial.seat && last?.serial == serial.serial { last = nil }
    }

    public mutating func invalidateAll() { invalidate() }

    public mutating func invalidate() {
        generation = max(1, generation &+ 1)
        last = nil
    }

    /// Losing a seat invalidates even explicitly captured triggers. The
    /// compositor may reuse the same numeric seat name after reconnection.
    public mutating func invalidateSeat(_ seat: UInt32) {
        if last?.seat == seat { last = nil }
        generation = max(1, generation &+ 1)
    }

    func resolve(_ spec: PopupSpec, parentGrabbed: Bool, topmost: PopupId?) throws -> PopupSerial? {
        if spec.grab == .none { return nil }
        let required = spec.grab == .requireGrab
        guard parentGrabbed else {
            if required { throw PopupFallbackReason.parentNotGrabbed }
            return nil
        }
        guard topmost == nil || topmost == spec.parent else {
            if required { throw PopupFallbackReason.grabNotTopmost }
            return nil
        }
        if let serial = spec.triggerSerial {
            if isValid(serial) { return serial }
            if required { throw PopupFallbackReason.staleSerial }
            return nil
        }
        if let latest { return latest }
        if required { throw PopupFallbackReason.missingSerial }
        return nil
    }
}

/// Retained Rune content displayed outside its immediate parent. Native system menus
/// continue to use `Tx.popupMenu` and the system menu presenter.
public struct PopupSpec: Sendable, Equatable {
    public var placement: PopupPlacement
    public var parent: PopupId?
    public var grab: PopupGrabPolicy = .none
    public var triggerSerial: PopupSerial?
    public var passive = false
    public var returnFocusOnDismiss = true
    public var dismissOnOutsideClick = true
    public var dismissOnEscape = true
    public var dismissOnParentDeactivate = true
    /// Parent-local usable area for hosts without a native work-area query.
    public var usableArea: MotionRect?

    public init(_ placement: PopupPlacement, parent: PopupId? = nil) {
        self.placement = placement
        self.parent = parent
    }
}

public enum PopupDismissReason: Sendable, Equatable {
    case programmatic, outsideClick, escape, parentPopupDismissed, parentDeactivated
    case parentMoved, parentResized, parentClosed, compositorDone, grabRejected
    case surfaceFailed, hostShutdown

    public var shouldRestoreParentFocus: Bool {
        self != .parentDeactivated && self != .parentClosed && self != .hostShutdown
    }
}

public enum PopupFallbackReason: Error, Equatable, Sendable {
    case unsupportedPlatform, unsupportedBackend, missingCompositorProtocol
    case parentWindowUnavailable, parentPopupNotMapped, parentNotGrabbed
    case missingSerial, staleSerial, invalidPlacement, nestingLimitExceeded, popupLimitExceeded
    case repositionUnsupported, noSurfaceRenderer, unsupportedFractionalScale, surfaceFailed
    case grabNotTopmost, backendError
}

public struct PopupHandle: Equatable, Sendable {
    public let id: PopupId
    public let parent: PopupId?
    public let grabAttached: Bool
    public let scaleFactor: Float
}

public enum PopupOutcome: Sendable, Equatable {
    case native(PopupHandle)
    case fallbackInWindow(PopupFallbackReason)

    public var handle: PopupHandle? {
        guard case .native(let handle) = self else { return nil }
        return handle
    }

    public var fallbackReason: PopupFallbackReason? {
        guard case .fallbackInWindow(let reason) = self else { return nil }
        return reason
    }
}

public enum PopupNotification: Sendable, Equatable {
    case placed(id: PopupId, rect: MotionRect, scaleFactor: Float, configureSerial: UInt32)
    case repositioned(id: PopupId, token: UInt32, rect: MotionRect, scaleFactor: Float, configureSerial: UInt32)
    case repositionUnsupported(id: PopupId)
    case fallbackRequired(id: PopupId, reason: PopupFallbackReason)
    case dismissed(id: PopupId, reason: PopupDismissReason)
    case keyboardFocusChanged(id: PopupId, focused: Bool)
    case restoreParentFocus
    case serialInvalidated(PopupSerial)
    case pointerButtonOnPopup(id: PopupId, seat: UInt32, serial: UInt32, pressed: Bool, point: Vec2)

    var evictable: Bool {
        switch self {
        case .placed, .keyboardFocusChanged, .pointerButtonOnPopup: true
        default: false
        }
    }
}

/// Native configure and commit are separate. A reactive Wayland configure
/// can arrive while a newer reposition is waiting for its token.
public struct PopupState: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        case closed, pendingConfigure, pendingCommit, mapped, repositioning
        case dismissing(PopupDismissReason, children: Int), dismissed(PopupDismissReason)
    }

    public let id: PopupId
    public private(set) var parent: PopupId?
    public private(set) var phase: Phase = .closed
    public private(set) var rect: MotionRect?
    public private(set) var scaleFactor: Float = 1
    public private(set) var configureSerial: UInt32?
    public internal(set) var grabAttached = false
    public internal(set) var holdsKeyboardFocus = false
    public private(set) var triggerSerial: PopupSerial?
    public private(set) var returnFocusOnDismiss = true
    public private(set) var requested: PopupPlacement?
    public private(set) var repositionPhase: RepositionPhase?
    public private(set) var priorReposition: PriorReposition = .none
    public private(set) var commitOrigin: CommitOrigin?
    public private(set) var pendingRect: MotionRect?
    public private(set) var pendingConfigureSerial: UInt32?
    private var activeToken: UInt32?
    private var restoreParentFocus = false

    /// A standalone backend may choose its own identifier. The host assigns
    /// identifiers beginning at one to popups it manages.
    public init(id: PopupId = PopupId(raw: 0)) {
        self.id = id
    }

    public init(id: PopupId, parent: PopupId?, scale: Float, grab: PopupSerial?,
                placement: PopupPlacement? = nil, returnFocusOnDismiss: Bool = true) {
        self.init(id: id)
        phase = .pendingConfigure
        self.parent = parent
        self.returnFocusOnDismiss = returnFocusOnDismiss
        requested = placement
        scaleFactor = Popup.sanitizeScaleFactor(scale)
        grabAttached = grab != nil
        triggerSerial = grab
    }

    public static var closed: Self { Self() }

    public var isOpen: Bool {
        switch phase {
        case .closed, .dismissing, .dismissed: false
        default: true
        }
    }
    public var isMapped: Bool { isOpen && rect != nil }
    public var isDismissing: Bool { dismissPhase != nil }
    public var isDismissed: Bool {
        if case .dismissed = phase { return true }
        return false
    }
    public var popupParent: PopupParent? {
        guard isOpen || isDismissing else { return nil }
        return parent.map(PopupParent.popup) ?? .rootWindow
    }
    public var dismissPhase: DismissPhase? {
        guard case .dismissing(_, let count) = phase else { return nil }
        return count == 0 ? .destroyingNative : .awaitingChildren(remaining: count)
    }
    public var repositionToken: UInt32? { commitOrigin?.token ?? activeToken }

    /// Consume one backend event. Invalid, stale and duplicate events are inert.
    public mutating func step(_ event: PopupEvent) -> PopupEffects {
        switch event {
        case .open(let owner, let placement, let scale, let attached, let trigger, let restore):
            guard phase == .closed else { return .none }
            if case .popup(let id) = owner { parent = id }
            phase = .pendingConfigure
            requested = placement
            scaleFactor = Popup.sanitizeScaleFactor(scale)
            grabAttached = attached
            triggerSerial = trigger
            returnFocusOnDismiss = restore
        case .configured(let rect, let serial, let scale):
            return acceptConfigure(rect, serial: serial, scale: scale)
        case .frameCommitted(let serial):
            return completeConfigure(serial)
        case .surfaceFailed(let children):
            return dismiss(.surfaceFailed, children: children)
        case .repositionRequested(let placement, let token):
            guard placement.isValid, isMapped else { return .none }
            if let origin = commitOrigin {
                guard let next = origin.requesting(placement, token: token) else { return .none }
                commitOrigin = next
            } else {
                if let old = activeToken, let requested, let repositionPhase {
                    priorReposition = .inFlight(token: old, requested: requested, phase: repositionPhase)
                }
                setReposition(placement, token: token, phase: .awaitingToken)
            }
            return .one(.sendReposition(placement: placement, token: token))
        case .repositioned(let token):
            if activeToken == token {
                repositionPhase = .tokenAcked
                priorReposition = .none
            } else {
                commitOrigin = commitOrigin?.acknowledging(token)
            }
        case .repositionRejected:
            if let origin = commitOrigin {
                commitOrigin = origin.rejecting()
            } else if case .inFlight(let token, let placement, let priorPhase) = priorReposition {
                priorReposition = .none
                setReposition(placement, token: token, phase: priorPhase)
            } else if repositionPhase == .awaitingToken {
                clearReposition()
                phase = .mapped
            }
        case .scaleChanged(let scale):
            let next = Popup.sanitizeScaleFactor(scale)
            guard isOpen, abs(next - scaleFactor) > Float.ulpOfOne else { return .none }
            scaleFactor = next
            return .one(.updateBufferScale(scaleFactor: next))
        case .keyboardFocusChanged(let focused):
            if isOpen { holdsKeyboardFocus = focused }
        case .dismissRequested(let reason, let children):
            return dismiss(reason, children: children)
        case .compositorPopupDone(let children):
            let rejected = grabAttached && !isMapped
            return dismiss(rejected ? .grabRejected : .compositorDone, children: children,
                           invalidating: rejected ? triggerSerial : nil)
        case .childDismissed:
            guard case .dismissing(let reason, let count) = phase, count > 0 else { return .none }
            phase = .dismissing(reason, children: count - 1)
            if count == 1 { return .one(.destroyNativePopup) }
        case .nativeDestroyed:
            guard case .dismissing(let reason, 0) = phase else { return .none }
            phase = .dismissed(reason)
            if restoreParentFocus && parent == nil {
                return .two(.notifyDismissed(reason: reason), .restoreParentKeyboardFocus)
            }
            return .one(.notifyDismissed(reason: reason))
        }
        return .none
    }

    private mutating func setReposition(_ placement: PopupPlacement, token: UInt32, phase: RepositionPhase) {
        self.phase = .repositioning
        activeToken = token
        requested = placement
        repositionPhase = phase
    }

    private mutating func clearReposition() {
        activeToken = nil
        requested = nil
        repositionPhase = nil
        priorReposition = .none
    }

    private mutating func acceptConfigure(_ proposed: MotionRect, serial: UInt32, scale: Float?) -> PopupEffects {
        guard isOpen, proposed.left.isFinite, proposed.top.isFinite,
              proposed.width.isFinite, proposed.height.isFinite,
              proposed.right >= proposed.left, proposed.bottom >= proposed.top else { return .none }
        let geometry = MotionRect.fromXYWH(proposed.left, proposed.top, max(1, proposed.width), max(1, proposed.height))
        if let origin = commitOrigin {
            commitOrigin = origin.configuredAgain()
        } else if let rect {
            if let token = activeToken, let requested {
                commitOrigin = repositionPhase == .tokenAcked
                    ? .reposition(token: token, previousRect: rect)
                    : .repositionReactive(token: token, requested: requested, previousRect: rect)
            } else {
                commitOrigin = .reconfigure(previousRect: rect)
            }
        } else {
            commitOrigin = .initialMap
        }
        clearReposition()
        pendingRect = geometry
        pendingConfigureSerial = serial
        if let scale { scaleFactor = Popup.sanitizeScaleFactor(scale) }
        phase = .pendingCommit
        var effects = PopupEffects.two(.ackConfigure(serial: serial),
            .commitWindowGeometry(width: geometry.width, height: geometry.height))
        effects.push(.presentFrame(rect: geometry, scaleFactor: scaleFactor, configureSerial: serial))
        return effects
    }

    private mutating func completeConfigure(_ serial: UInt32) -> PopupEffects {
        guard pendingConfigureSerial == serial, let next = pendingRect, let origin = commitOrigin else { return .none }
        pendingRect = nil
        pendingConfigureSerial = nil
        commitOrigin = nil
        configureSerial = serial
        rect = next
        triggerSerial = nil
        phase = .mapped
        switch origin {
        case .initialMap, .reconfigure:
            break
        case .reposition(let token, _):
            return .one(.notifyRepositioned(token: token, rect: next, scaleFactor: scaleFactor, configureSerial: serial))
        case .repositionReactive(let token, let placement, _),
             .repositionSuperseding(let token, let placement, _, _):
            setReposition(placement, token: token, phase: .awaitingToken)
        case .repositionReactiveAcked(let token, let placement, _):
            setReposition(placement, token: token, phase: .tokenAcked)
        }
        return .one(.notifyPlaced(rect: next, scaleFactor: scaleFactor, configureSerial: serial))
    }

    private mutating func dismiss(_ reason: PopupDismissReason, children: Int,
                                  invalidating serial: PopupSerial? = nil) -> PopupEffects {
        guard isOpen else { return .none }
        restoreParentFocus = returnFocusOnDismiss && (holdsKeyboardFocus || grabAttached)
            && reason.shouldRestoreParentFocus
        phase = .dismissing(reason, children: max(0, children))
        grabAttached = false
        holdsKeyboardFocus = false
        pendingRect = nil
        pendingConfigureSerial = nil
        commitOrigin = nil
        clearReposition()
        rect = nil
        var effects = PopupEffects.none
        if let serial { effects.push(.invalidateSerial(serial: serial)) }
        effects.push(children > 0 ? .cascadeDismissChildren(reason: .parentPopupDismissed) : .destroyNativePopup)
        return effects
    }

    // PopupHost owns the native calls and child traversal. It uses the same
    // transitions as a backend driving Popup.step directly.
    mutating func requestReposition(token: UInt32, placement: PopupPlacement? = nil) {
        guard let rect else { return }
        let target = placement ?? PopupPlacement(rect, size: Vec2(rect.width, rect.height))
        _ = step(.repositionRequested(placement: target, token: token))
    }

    mutating func rejectReposition() { _ = step(.repositionRejected) }
    mutating func acknowledge(token: UInt32) { _ = step(.repositioned(token: token)) }
    mutating func configure(rect: MotionRect, scale: Float, serial: UInt32) {
        _ = step(.configured(rect: rect, serial: serial, scaleFactor: scale))
    }

    mutating func commit(serial: UInt32) -> PopupNotification? {
        for effect in step(.frameCommitted(configureSerial: serial)) {
            switch effect {
            case .notifyPlaced(let rect, let scale, let serial):
                return .placed(id: id, rect: rect, scaleFactor: scale, configureSerial: serial)
            case .notifyRepositioned(let token, let rect, let scale, let serial):
                return .repositioned(id: id, token: token, rect: rect, scaleFactor: scale, configureSerial: serial)
            default: break
            }
        }
        return nil
    }

    mutating func beginDismiss(_ reason: PopupDismissReason, children: Int) {
        _ = step(reason == .compositorDone ? .compositorPopupDone(liveChildren: children)
            : .dismissRequested(reason: reason, liveChildren: children))
    }

    mutating func childDismissed() { _ = step(.childDismissed) }

    mutating func destroyed() -> PopupDismissReason? {
        for effect in step(.nativeDestroyed) {
            if case .notifyDismissed(let reason) = effect { return reason }
        }
        return nil
    }
}

public typealias FrameRetryState = PopupFrameRetry

public enum PopupFrameRetry: Sendable, Equatable {
    public static let initialFrameRetrySecs = 0.008
    public static let maxFrameRetrySecs = 0.25
    public static let maxFrameRetryAttempts = 8
    public var due: Double? {
        if case .scheduled(_, let deadline) = self { return deadline }
        return nil
    }
    public var attempt: Int? {
        if case .scheduled(let count, _) = self { return count }
        return nil
    }

    case idle, scheduled(attempt: Int, due: Double), exhausted

    /// Only use a timer after an acquire miss without a compositor frame callback.
    /// A successful frame, a callback, or new input resets the retry budget.
    public mutating func deadline(at now: Double, retryable: Bool) -> Double? {
        if !retryable { self = .idle; return nil }
        guard now.isFinite && now >= 0 else { return nil }
        let previous: Int
        switch self {
        case .idle: previous = 0
        case .scheduled(let attempt, let due):
            if now < due { return due }
            if attempt >= Self.maxFrameRetryAttempts { self = .exhausted; return nil }
            previous = max(0, attempt)
        case .exhausted: return nil
        }
        let due = now + min(Self.maxFrameRetrySecs, Self.initialFrameRetrySecs * Double(1 << previous))
        self = .scheduled(attempt: previous + 1, due: due)
        return due
    }
}
