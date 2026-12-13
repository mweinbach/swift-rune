/// A retained hidden panel refreshes at once after a quiet spell. Rapid
/// changes share one pending wake, measured from the last completed refresh.
public enum HiddenPace: Equatable, Sendable {
    public static let refresh: Double = 0.250
    case fresh
    case rendered(at: Double)
    case waiting(at: Double)

    public init() { self = .fresh }

    public func ready(_ now: Double) -> Bool {
        switch self {
        case .fresh: return true
        case .rendered(let at), .waiting(let at): return now >= at + Self.refresh
        }
    }

    public var deadline: Double? {
        if case .waiting(let at) = self { return at + Self.refresh }
        return nil
    }

    @discardableResult
    public mutating func changed(_ now: Double) -> Bool {
        if ready(now) {
            if case .waiting(let at) = self { self = .rendered(at: at) }
            return true
        }
        if case .rendered(let at) = self { self = .waiting(at: at) }
        return false
    }

    public mutating func takeDue(_ now: Double) -> Bool {
        guard case .waiting(let at) = self, now >= at + Self.refresh else { return false }
        self = .rendered(at: at)
        return true
    }

    public mutating func rendered(_ now: Double) { self = .rendered(at: now) }
    public mutating func reset() { self = .fresh }
}

protocol HiddenFrameSource: AnyObject {
    var hiddenFrameUrgent: Bool { get }
    var launcherFrameStale: Bool { get }
    func pollHidden() -> Bool
    func drainHiddenProducer(at now: Double, launcher: Bool) -> Bool
    func schedulePendingWakes(from base: Double)
}

extension WakeWork {
    /// Producer wakes poll a hidden window once, without acquiring a
    /// drawable. A hidden launcher also keeps the result for its cached
    /// reveal. A show in this turn already polled before becoming visible.
    static func forProducer(_ facts: WakeFacts, source: (any HiddenFrameSource)?, at now: Double,
                            minimized: () -> Bool) -> (work: WakeWork, polled: Bool) {
        var facts = facts
        let poll = facts.window && !facts.visible && !facts.wasShown && !facts.quiet && source != nil
        if poll, let source {
            let changed = source.drainHiddenProducer(at: now, launcher: facts.launcher)
            facts.changed = facts.changed || changed
        }
        return (of(facts, minimized: minimized), poll)
    }
}

extension Runtime: HiddenFrameSource {
    func drainHiddenProducer(at now: Double, launcher: Bool) -> Bool {
        cancelTimerFrame()
        let changed = launcher ? pollHidden(at: now) : hiddenWake(at: now)
        _ = takeHoldFrame()
        return changed
    }

    var launcherFrameStale: Bool { hasPendingCommit || hasPendingWindowFrame }
    var hiddenFrameUrgent: Bool {
        hasPendingInput || dragEndsPending || hasPendingGpuResourceReads || hasPendingWindowFrame
    }
}

#if os(macOS)
import Foundation
import QuartzCore

/// This wake belongs to a hidden launcher's retained frame. It must not
/// drive the display link or defer the application's poll and offscreen work.
@MainActor
final class HiddenFrameRefresh {
    private var pace = HiddenPace()
    private var timer: Timer?
    var pending: Bool { pace.deadline != nil }

    func reset() {
        timer?.invalidate()
        timer = nil
        pace.reset()
    }

    func admit(hidden: Bool, urgent: Bool, wake: @escaping @MainActor @Sendable () -> Void) -> Bool {
        guard hidden else { reset(); return true }
        let now = CACurrentMediaTime()
        if urgent || pace.changed(now) {
            timer?.invalidate()
            timer = nil
            return true
        }
        if timer == nil, let deadline = pace.deadline {
            let timer = Timer(timeInterval: max(0, deadline - now), repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.timer = nil
                    if self.pace.takeDue(CACurrentMediaTime()) {
                        wake()
                    } else if self.pace.deadline != nil {
                        if self.admit(hidden: true, urgent: false, wake: wake) { wake() }
                    }
                }
            }
            self.timer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        return false
    }

    func submitted(hidden: Bool) {
        if hidden { pace.rendered(CACurrentMediaTime()) }
        else { reset() }
    }
}
#endif
