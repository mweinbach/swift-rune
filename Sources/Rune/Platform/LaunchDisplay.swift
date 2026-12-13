/// Recovery for the first visible drawable. A covered window may discard
/// the launch frame, including one sent before the window is ordered in.
enum LaunchDisplay: Equatable, Sendable {
    case settled
    case awaitingDisplay(skipped: Bool, hasConfirmation: Bool)
    case redrawnAfterUncover

    var awaitingDisplay: Bool { self != .settled }
    var watchesSkip: Bool { self == .awaitingDisplay(skipped: false, hasConfirmation: true) }

    @discardableResult
    mutating func step(_ event: LaunchDisplayEvent) -> LaunchDisplayEffect? {
        switch (self, event) {
        case let (.settled, .launchFramePresented(confirmation)):
            self = .awaitingDisplay(skipped: false, hasConfirmation: confirmation)
        case (_, .drawableDisplayed), (_, .reset):
            self = .settled
        // An uncover can precede Metal's presentation callback. Wait for
        // that answer unless a skip is known or the hook was unavailable.
        case (.awaitingDisplay(skipped: true, hasConfirmation: _), .uncovered),
             (.awaitingDisplay(skipped: false, hasConfirmation: false), .uncovered),
             (.awaitingDisplay, .drawableSkipped(uncovered: true)):
            self = .redrawnAfterUncover
            return .redrawNow
        case let (.awaitingDisplay(skipped: false, hasConfirmation: confirmation), .drawableSkipped(uncovered: false)):
            self = .awaitingDisplay(skipped: true, hasConfirmation: confirmation)
        default:
            break
        }
        return nil
    }
}

enum LaunchDisplayEvent: Equatable, Sendable {
    case launchFramePresented(hasConfirmation: Bool)
    case drawableSkipped(uncovered: Bool)
    case drawableDisplayed
    case uncovered
    case reset
}

enum LaunchDisplayEffect: Equatable, Sendable {
    case redrawNow
}

func shouldAttachLaunchHook(hasPersistentLog: Bool, visible: Bool, isPanel: Bool,
                            onDisplayRecorded: Bool) -> Bool {
    !hasPersistentLog && ((visible && !isPanel) || !onDisplayRecorded)
}

func shouldDetachTemporaryHook(hasPersistentLog: Bool, hasShadow: Bool,
                               hasPendingAfterPresented: Bool, launchDisplay: LaunchDisplay,
                               displayed: Bool) -> Bool {
    !hasPersistentLog && !hasShadow && !hasPendingAfterPresented &&
        !launchDisplay.awaitingDisplay && displayed
}

/// Limit an opening window to one outstanding present until the first
/// settled frame. Continuous motion releases the cap after one second.
enum LaunchDrawables: Equatable, Sendable {
    case capped(steady: Int, since: Double?)
    case steady

    static func cap(_ latency: inout Int) -> LaunchDrawables {
        guard latency > 1 else { return .steady }
        let steady = latency
        latency = 1
        return .capped(steady: steady, since: nil)
    }

    var isCapped: Bool { self != .steady }

    mutating func step(_ event: LaunchDrawablesEvent) -> LaunchDrawablesEffect? {
        switch event {
        case .settle(let idle, let now):
            guard case let .capped(steady, since) = self else { return nil }
            let first = since ?? now
            guard idle || now - first >= 1 else {
                self = .capped(steady: steady, since: first)
                return nil
            }
            self = .steady
            return .configure(steady)
        case .displayTarget(let requested, let current):
            let target = min(2, max(1, requested))
            if case let .capped(_, since) = self, target > 1 {
                self = .capped(steady: target, since: since)
                return nil
            }
            self = .steady
            return current == target ? nil : .configure(target)
        }
    }

    mutating func settle(idle: Bool, now: Double) -> Int? {
        if case let .configure(latency) = step(.settle(idle: idle, now: now)) { return latency }
        return nil
    }

    mutating func syncTarget(_ target: Int, current: Int) -> Int? {
        if case let .configure(latency) = step(.displayTarget(target: target, current: current)) { return latency }
        return nil
    }
}

enum LaunchDrawablesEvent: Equatable, Sendable {
    case settle(idle: Bool, now: Double)
    case displayTarget(target: Int, current: Int)
}

enum LaunchDrawablesEffect: Equatable, Sendable {
    case configure(Int)
}
