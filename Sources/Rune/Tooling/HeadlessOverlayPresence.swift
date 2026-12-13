// crates/rune/src/overlay/headless.rs
import Foundation

/// The headless presenter owns a simulated clock, including the opacity
/// between frames. Input ends at the first hide request. The surface keeps
/// drawing until the fade has completed.
enum HeadlessOverlayPresence: Equatable {
    case hidden
    case fadingIn(start: Double, duration: Double, from: Float)
    case shown
    case fadingOut(start: Double, duration: Double, from: Float)

    enum Event { case show(Double), hide(Double), tick }
    enum Effect { case revealed, inputStopped, hidden }

    var drawing: Bool { self != .hidden }
    var acceptsInput: Bool {
        switch self {
        case .shown, .fadingIn: return true
        case .hidden, .fadingOut: return false
        }
    }
    var fading: Bool { self != .hidden && self != .shown }

    func alpha(at time: Double) -> Float {
        func fraction(_ start: Double, _ duration: Double) -> Float {
            guard duration.isFinite, duration > 0 else { return 1 }
            return Float(min(max((time - start) / duration, 0), 1))
        }
        switch self {
        case .hidden: return 0
        case .shown: return 1
        case let .fadingIn(start, duration, from):
            return min(max(from + (1 - from) * fraction(start, duration), 0), 1)
        case let .fadingOut(start, duration, from):
            return min(max(from * (1 - fraction(start, duration)), 0), 1)
        }
    }

    @discardableResult
    mutating func step(_ event: Event, at time: Double) -> [Effect] {
        switch event {
        case .show(let fade):
            let effects: [Effect] = acceptsInput ? [] : [.revealed]
            let from = alpha(at: time)
            self = fade.isFinite && fade > 0 && from < 1 - 1e-4
                ? .fadingIn(start: time, duration: fade, from: from) : .shown
            return effects
        case .hide(let fade):
            guard drawing else { return [] }
            var effects: [Effect] = acceptsInput ? [.inputStopped] : []
            let from = alpha(at: time)
            if fade.isFinite, fade > 0, from > 1e-4 {
                self = .fadingOut(start: time, duration: fade, from: from)
            } else {
                self = .hidden
                effects.append(.hidden)
            }
            return effects
        case .tick:
            switch self {
            case let .fadingIn(start, duration, _):
                if !duration.isFinite || duration <= 0 || time >= start + duration - 1e-9 {
                    self = .shown
                }
            case let .fadingOut(start, duration, _):
                if !duration.isFinite || duration <= 0 || time >= start + duration - 1e-9 {
                    self = .hidden
                    return [.hidden]
                }
            case .shown, .hidden: break
            }
            return []
        }
    }
}

struct HeadlessOverlayChanges {
    var front = false
    var keys = false
    var releaseKeys = false
    var placementDirty = false
    var reposition = false
}

/// UI-turn state of a pooled overlay. Access to the command slot is
/// serialized by the overlay handle's existing lock.
final class HeadlessOverlayState<State> {
    let configured: ConfiguredOverlay<State>
    var request: HeadlessOverlayPresence.Event?
    var presence = HeadlessOverlayPresence.hidden
    var virtualTime = 0.0
    var created = false
    var prepared = false

    init(_ configured: ConfiguredOverlay<State>) {
        self.configured = configured
    }
}
