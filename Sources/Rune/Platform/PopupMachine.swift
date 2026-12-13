// crates/rune/src/popup/machine.rs and machine/state.rs
import RuneMotion

public enum PopupParent: Sendable, Equatable {
    case rootWindow
    case popup(PopupId)
}

public enum RepositionPhase: Sendable, Equatable {
    case awaitingToken, tokenAcked
}

public enum PriorReposition: Sendable, Equatable {
    case none
    case inFlight(token: UInt32, requested: PopupPlacement, phase: RepositionPhase)
}

public enum PriorCommitOrigin: Sendable, Equatable {
    case reposition(token: UInt32)
    case repositionReactive(token: UInt32, requested: PopupPlacement)
    case repositionReactiveAcked(token: UInt32, requested: PopupPlacement)

    func origin(previousRect rect: PopupAnchorRect) -> CommitOrigin {
        switch self {
        case .reposition(let token):
            return .reposition(token: token, previousRect: rect)
        case .repositionReactive(let token, let request):
            return .repositionReactive(token: token, requested: request, previousRect: rect)
        case .repositionReactiveAcked(let token, let request):
            return .repositionReactiveAcked(token: token, requested: request, previousRect: rect)
        }
    }
}

/// Why a frame is awaiting submission. A compositor can configure independently
/// of the application's most recent positioning request.
public enum CommitOrigin: Sendable, Equatable {
    case initialMap
    case reconfigure(previousRect: PopupAnchorRect)
    case reposition(token: UInt32, previousRect: PopupAnchorRect)
    case repositionReactive(token: UInt32, requested: PopupPlacement, previousRect: PopupAnchorRect)
    case repositionReactiveAcked(token: UInt32, requested: PopupPlacement, previousRect: PopupAnchorRect)
    case repositionSuperseding(token: UInt32, requested: PopupPlacement, previousRect: PopupAnchorRect,
                               prior: PriorCommitOrigin)

    var token: UInt32? {
        switch self {
        case .initialMap, .reconfigure: nil
        case .reposition(let token, _), .repositionReactive(let token, _, _),
             .repositionReactiveAcked(let token, _, _), .repositionSuperseding(let token, _, _, _): token
        }
    }

    func requesting(_ placement: PopupPlacement, token: UInt32) -> Self? {
        let previous: PopupAnchorRect
        let prior: PriorCommitOrigin
        switch self {
        case .initialMap: return nil
        case .reconfigure(let rect):
            return .repositionReactive(token: token, requested: placement, previousRect: rect)
        case .reposition(let old, let rect):
            previous = rect
            prior = .reposition(token: old)
        case .repositionReactive(let old, let request, let rect),
             .repositionSuperseding(let old, let request, let rect, _):
            previous = rect
            prior = .repositionReactive(token: old, requested: request)
        case .repositionReactiveAcked(let old, let request, let rect):
            previous = rect
            prior = .repositionReactiveAcked(token: old, requested: request)
        }
        return .repositionSuperseding(token: token, requested: placement, previousRect: previous, prior: prior)
    }

    func rejecting() -> Self {
        switch self {
        case .repositionSuperseding(_, _, let rect, let prior): prior.origin(previousRect: rect)
        case .repositionReactive(_, _, let rect): .reconfigure(previousRect: rect)
        default: self
        }
    }

    func acknowledging(_ token: UInt32) -> Self {
        switch self {
        case .repositionReactive(let expected, let request, let rect),
             .repositionSuperseding(let expected, let request, let rect, _):
            guard expected == token else { return self }
            return .repositionReactiveAcked(token: token, requested: request, previousRect: rect)
        default: return self
        }
    }

    func configuredAgain() -> Self {
        switch self {
        case .repositionReactiveAcked(let token, _, let rect):
            .reposition(token: token, previousRect: rect)
        case .repositionSuperseding(let token, let request, let rect, _):
            .repositionReactive(token: token, requested: request, previousRect: rect)
        default: self
        }
    }
}

public enum DismissPhase: Sendable, Equatable {
    case awaitingChildren(remaining: Int)
    case destroyingNative
}

public enum PopupEvent: Sendable, Equatable {
    case open(parent: PopupParent, requested: PopupPlacement, scaleFactor: Float,
              grabAttached: Bool, triggerSerial: PopupSerial?, returnFocusOnDismiss: Bool)
    case configured(rect: PopupAnchorRect, serial: UInt32, scaleFactor: Float? = nil)
    case frameCommitted(configureSerial: UInt32)
    case surfaceFailed(liveChildren: Int)
    case repositionRequested(placement: PopupPlacement, token: UInt32)
    case repositioned(token: UInt32)
    case repositionRejected
    case scaleChanged(scaleFactor: Float)
    case keyboardFocusChanged(focused: Bool)
    case dismissRequested(reason: PopupDismissReason, liveChildren: Int)
    case compositorPopupDone(liveChildren: Int)
    case childDismissed
    case nativeDestroyed
}

/// Ordered work for a native popup backend. A frame becomes visible only after
/// the backend confirms the exact configure serial it presented.
public enum PopupEffect: Sendable, Equatable {
    case ackConfigure(serial: UInt32)
    case commitWindowGeometry(width: Float, height: Float)
    case presentFrame(rect: PopupAnchorRect, scaleFactor: Float, configureSerial: UInt32)
    case sendReposition(placement: PopupPlacement, token: UInt32)
    case updateBufferScale(scaleFactor: Float)
    case cascadeDismissChildren(reason: PopupDismissReason)
    case destroyNativePopup
    case notifyPlaced(rect: PopupAnchorRect, scaleFactor: Float, configureSerial: UInt32)
    case notifyRepositioned(token: UInt32, rect: PopupAnchorRect, scaleFactor: Float, configureSerial: UInt32)
    case notifyDismissed(reason: PopupDismissReason)
    case invalidateSerial(serial: PopupSerial)
    case restoreParentKeyboardFocus
}

public typealias PopupEffects = Effects<PopupEffect>

public enum Popup {
    public static func sanitizeScaleFactor(_ scale: Float) -> Float {
        scale.isFinite && scale > 0 ? scale : 1
    }

    public static func step(_ state: inout PopupState, _ event: PopupEvent) -> PopupEffects {
        state.step(event)
    }
}
