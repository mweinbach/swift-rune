/// The visible strip can fade while the viewport behind it is already
/// interactive. Delayed hover reveal uses a distinct hit target.
internal enum ScrollBarHitGate: Equatable, Sendable {
    case off
    case pending(since: Double)
    case ready

    func ready(after delay: Double, at now: Double) -> Bool {
        switch self {
        case .off: false
        case .pending(let since): now >= since + delay
        case .ready: true
        }
    }
}

extension KitScrollBarStyle {
    /// Reserves a strip next to the viewport, keeping content out from under it.
    public func gutter(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.gutter = enabled
        if enabled { copy.inside = false }
        return copy
    }

    /// Scroll reveals the overlay. Hover keeps a shown thumb visible while
    /// the pointer remains on it, without revealing a hidden bar.
    public func scrollOnly(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.scrollOnly = enabled
        return copy
    }

    internal var revealHitDelay: Float { enterAnim == .instant ? 0 : 0.14 }
}

extension ScrollBarHitGate {
    typealias Visibility = ScrollBarVisibilityMachine

    enum Action: Equatable {
        case clear
        case arm
        case pulse(Double)
        case waitForHover
        case keepHoverPress
    }

    /// A pointer entering the outer edge should still be able to click a
    /// button there. Scroll and always-visible bars arm immediately. A held
    /// hover drag keeps its original capture surface until release.
    mutating func step(
        previous: Visibility.BarState, next: Visibility.BarState,
        event: Visibility.Event, change: Visibility.OpacityEffect,
        now: Double, delay: Double, pressed: Bool
    ) -> Action {
        let wasReady: Bool
        switch previous {
        case .always:
            wasReady = true
        case .overlay(.pulsing(let until), _):
            wasReady = self == .ready && now < until - Visibility.fadeTail
        case .overlay(.held, _), .overlay(.heldScrolled, _):
            wasReady = ready(after: delay, at: now)
        case .overlay(.hidden, _), .noOverflow, .uninit:
            wasReady = false
        }
        switch next {
        case .uninit, .noOverflow, .overlay(.hidden, _):
            self = .off
            return .clear
        case .always:
            self = .ready
            return .arm
        case .overlay(.pulsing, _):
            guard case .pulse(let hold) = change, hold > 0 else {
                self = .off
                return .clear
            }
            if case .letGo = event, !wasReady {
                self = .off
                return .clear
            }
            self = .ready
            return .pulse(hold)
        case .overlay(.held, _), .overlay(.heldScrolled, _):
            let fromScroll: Bool
            if case .follow(let follow) = event {
                fromScroll = follow.scrolled && !follow.instant
            } else {
                fromScroll = false
            }
            if fromScroll || wasReady || pressed || delay <= 0 {
                let keepHover: Bool
                if case .pending = self { keepHover = pressed }
                else { keepHover = false }
                self = .ready
                return keepHover ? .keepHoverPress : .arm
            }
            if case .off = self { self = .pending(since: now) }
            return .waitForHover
        }
    }
}
