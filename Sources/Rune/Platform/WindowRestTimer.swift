import Foundation

/// Frames move the rest deadline forward without replacing an already scheduled wake.
/// An earlier wake (for example under memory pressure) still takes precedence.
struct WindowRestTimer {
    enum Update: Equatable { case keep, cancel, arm(TimeInterval) }
    private var machine = WindowRestMachine()
    private var armed: TimeInterval?

    mutating func step(_ event: WindowRestMachine.Event) -> (WindowRestMachine.Effect?, Update) {
        if case .woke = event { armed = nil }
        // A display link can draw continuously between idle timer firings. Observe
        // an already-due soft trim here without resetting the coalesced timer.
        var active: WindowRestMachine.Effect?
        if case .drew(let now, _) = event, let due = machine.deadline, now < due,
           let soft = machine.softDeadline, now >= soft {
            active = machine.step(.woke(now: now)).first
        }
        let effect = machine.step(event).first ?? active
        if let due = machine.deadline {
            if let armed, armed <= due { return (effect, .keep) }
            armed = due
            return (effect, .arm(due))
        }
        guard armed != nil else { return (effect, .keep) }
        armed = nil
        return (effect, .cancel)
    }
}

#if canImport(AppKit) || canImport(UIKit)
@MainActor
final class AppleWindowRest {
    private var state = WindowRestTimer()
    private var timer: Timer?
    private var hiddenWake: Timer?
    private let giveBack: (Bool) -> Void
    private let activeTrim: (() -> Void)?

    convenience init(giveBack: @escaping (Bool) -> Void) {
        self.init(activeTrim: nil, giveBack: giveBack)
    }

    init(activeTrim: (() -> Void)?, giveBack: @escaping (Bool) -> Void) {
        self.activeTrim = activeTrim
        self.giveBack = giveBack
    }

    func step(_ event: WindowRestMachine.Event) {
        if case .drew = event { cancelHiddenWake() }
        let (effect, update) = state.step(event)
        switch update {
        case .keep: break
        case .cancel: cancel()
        case .arm(let due):
            timer?.invalidate()
            let delay = max(0, due - ProcessInfo.processInfo.systemUptime)
            let next = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.step(.woke(now: ProcessInfo.processInfo.systemUptime))
                }
            }
            timer = next
            RunLoop.main.add(next, forMode: .common)
        }
        switch effect {
        case .trimUnused: activeTrim?()
        case .giveBackAll: giveBack(true)
        case .giveBackUnused: giveBack(false)
        case nil: break
        }
    }

    /// An ordered-out window has no display link to service a rest hook's
    /// delayed poll. Keep just this one-shot deadline until the next draw.
    func scheduleHiddenWake(until deadline: Double?, now: Double, timeScale: Double,
                            poll: @escaping @MainActor () -> Void) {
        cancelHiddenWake()
        guard let deadline, deadline.isFinite, timeScale > 0 else { return }
        let next = Timer(timeInterval: max(0, (deadline - now) / timeScale), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.hiddenWake = nil
                poll()
            }
        }
        hiddenWake = next
        RunLoop.main.add(next, forMode: .common)
    }

    private func cancelHiddenWake() {
        hiddenWake?.invalidate()
        hiddenWake = nil
    }

    func cancel() {
        cancelHiddenWake()
        timer?.invalidate()
        timer = nil
        state = WindowRestTimer()
    }
}
#endif
