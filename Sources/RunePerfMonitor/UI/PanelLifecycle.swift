import struct Rune.Effects

/// The display updates frequently until both data sources are ready. Steady
/// updates consume already scheduled polls and never start a refresh loop.
public let warmupInterval: Duration = .milliseconds(250)
public let publishInterval: Duration = .seconds(1)

public struct LifecycleCounters: Equatable, Sendable {
    public var lastCapture: Capture
    public var lastRawGen: UInt64
    public var lastProcRev: UInt64
    public var winRev: UInt64
    public var pubRev: UInt64

    public init(lastCapture: Capture = .live, lastRawGen: UInt64 = 0, lastProcRev: UInt64 = .max,
                winRev: UInt64 = 0, pubRev: UInt64 = 0) {
        self.lastCapture = lastCapture
        self.lastRawGen = lastRawGen
        self.lastProcRev = lastProcRev
        self.winRev = winRev
        self.pubRev = pubRev
    }
}

public enum ControlSync: Equatable, Sendable { case clean, activityOnly, needsPublish }

public enum IdleTimer: Equatable, Sendable {
    case quiet, trailingFlush(dueClock: Double), idleSettle(dueClock: Double)

    var dueClock: Double? {
        switch self {
        case .quiet: nil
        case .trailingFlush(let due), .idleSettle(let due): due
        }
    }

    fileprivate var isTrailing: Bool {
        if case .trailingFlush = self { return true }
        return false
    }
}

public enum CaptureLease: Sendable {
    case live
    indirect case frozen(retainedProcess: ProcessMetrics, retainedHistory: ProcessHistory?)

    var isLive: Bool {
        if case .live = self { return true }
        return false
    }

    var retainedProcess: ProcessMetrics? {
        if case .frozen(let process, _) = self { return process }
        return nil
    }

    var retainedHistory: ProcessHistory? {
        if case .frozen(_, let history) = self { return history }
        return nil
    }

    fileprivate mutating func sync(_ capture: Capture, published: PublishedPhase, fallback: ProcessMetrics?,
                                   history: ProcessHistory?, effects: inout Effects<PanelEffect>) {
        if capture == .frozen && isLive {
            let retained = published.frozenProcess(fallback)
            self = .frozen(retainedProcess: retained, retainedHistory: history)
            effects.push(.dropLease)
        } else if capture != .frozen && !isLive {
            self = .live
            effects.push(.acquireLease)
        }
    }
}

public enum PublishedPhase: Sendable {
    case initial
    indirect case warming(snapshot: PanelSnapshot, at: Double, atClock: Double)
    indirect case steady(snapshot: PanelSnapshot, at: Double, atClock: Double)

    public var snapshot: PanelSnapshot? {
        switch self {
        case .initial: nil
        case let .warming(snapshot, _, _), let .steady(snapshot, _, _): snapshot
        }
    }

    /// A trigger may arrive after the last publication. A newer real
    /// sample wins, but a waiting status must not discard a prior reading.
    func frozenProcess(_ fallback: ProcessMetrics?) -> ProcessMetrics {
        if let previous = snapshot?.process, let fallback, fallback.revision > previous.revision,
           fallback.status != .waiting || previous.status == .waiting {
            return fallback
        }
        return snapshot?.process ?? fallback ?? .init()
    }

    fileprivate var publishedClock: Double {
        switch self {
        case .initial: 0
        case .warming(_, _, let clock), .steady(_, _, let clock): clock
        }
    }

    public var isSteady: Bool {
        if case .steady = self { return true }
        return false
    }
    public var isWarming: Bool { !isSteady }

    fileprivate static func from(_ snapshot: PanelSnapshot, at: Double, clock: Double) -> Self {
        if !snapshot.window.hasFrames || snapshot.process.status == .waiting {
            return .warming(snapshot: snapshot, at: at, atClock: clock)
        }
        return .steady(snapshot: snapshot, at: at, atClock: clock)
    }

    fileprivate func intervalElapsed(at now: Double) -> Bool {
        switch self {
        case .initial: true
        case .warming(_, let at, _): elapsedNanos(at, now) >= warmupInterval.monitorNanoseconds
        case .steady(_, let at, _): elapsedNanos(at, now) >= publishInterval.monitorNanoseconds
        }
    }

    fileprivate func trailingDue(at clock: Double) -> Double {
        switch self {
        case .initial: clock + warmupInterval.monitorSeconds
        case .warming(_, _, let atClock): max(atClock + warmupInterval.monitorSeconds, clock + 1e-3)
        case .steady(_, _, let atClock): max(atClock + publishInterval.monitorSeconds, clock + 1e-3)
        }
    }
}

public enum PanelLifecycle: Sendable {
    indirect case hidden(retained: PanelSnapshot?, retainedHistory: ProcessHistory?, counters: LifecycleCounters)
    case visible(captureLease: CaptureLease, timer: IdleTimer, published: PublishedPhase,
                 controlSync: ControlSync, counters: LifecycleCounters)
    indirect case seeded(snapshot: PanelSnapshot, pubRev: UInt64)

    public init() { self = .hidden(retained: nil, retainedHistory: nil, counters: .init()) }

    var publication: UInt64 {
        switch self {
        case let .hidden(_, _, counters), let .visible(_, _, _, _, counters): counters.pubRev
        case .seeded(_, let rev): rev
        }
    }
}

public enum PanelEvent: Sendable {
    case hide(fallbackHistory: ProcessHistory? = nil)
    case close, rest
    case controlApplied(captureAfter: Capture, fallbackProcess: ProcessMetrics? = nil,
                        fallbackHistory: ProcessHistory? = nil)
    case poll(displayed: Bool, appChanged: Bool, clock: Double, now: Double, capture: Capture,
              rawGen: UInt64, ceilMs: Float, procRev: UInt64,
              fallbackProcess: ProcessMetrics? = nil, fallbackHistory: ProcessHistory? = nil)
    case published(snapshot: PanelSnapshot, now: Double, clock: Double, rawGen: UInt64, winRev: UInt64,
                   hasNewWin: Bool, settleDue: Bool, selfOnlyDraw: Bool)
    case settleNoChange
    case installSeeded(PanelSnapshot)
}

public enum PanelEffect: Equatable, Sendable {
    case setGateVisible(Bool), acquireLease, dropLease, noteRest
    case publish(nextWinRev: UInt64, hasNewWin: Bool, settleDue: Bool, onlySettle: Bool, selfOnlyDraw: Bool)
    case wakeAt(Double), cancelWake, suppressNextSelfDraw
}

/// Pure state reducer. The caller interprets publication requests and supplies a
/// `published` event once the window and process views have been sampled.
public func stepLifecycle(_ state: inout PanelLifecycle, _ event: PanelEvent) -> Effects<PanelEffect> {
    stepLifecycle(&state, event, frozenSnapshot: nil, at: 0, rawGen: 0)
}

/// Pass a fully materialized snapshot with a freeze event. Keep the original
/// two-argument reducer and event cases available to existing Swift hosts.
public func stepLifecycle(_ state: inout PanelLifecycle, _ event: PanelEvent,
                          frozenSnapshot: PanelSnapshot?, at: Double, rawGen: UInt64) -> Effects<PanelEffect> {
    var effects = Effects<PanelEffect>.none
    if case .installSeeded(let snapshot) = event {
        if case .visible(_, let timer, _, _, _) = state {
            effects.push(.setGateVisible(false))
            effects.push(.dropLease)
            if timer != .quiet { effects.push(.cancelWake) }
        }
        state = .seeded(snapshot: snapshot, pubRev: max(1, state.publication &+ 1))
        return effects
    }
    switch state {
    case .seeded:
        switch event {
        case .hide, .close: state = .init()
        default: break
        }
    case .hidden(let retained, let history, var counters):
        switch event {
        case .close:
            state = .hidden(retained: retained, retainedHistory: nil, counters: counters)
        case .controlApplied(let capture, _, _):
            counters.lastCapture = capture
            state = .hidden(retained: retained, retainedHistory: capture == .frozen ? history : nil, counters: counters)
        case let .poll(true, _, _, _, capture, _, _, _, fallback, fallbackHistory):
            effects.push(.setGateVisible(true))
            counters.lastCapture = capture
            let lease: CaptureLease
            if capture == .frozen {
                lease = .frozen(retainedProcess: retained?.process ?? fallback ?? .init(),
                                retainedHistory: history ?? fallbackHistory)
            } else {
                effects.push(.acquireLease)
                lease = .live
            }
            effects.push(.publish(nextWinRev: counters.winRev &+ 1, hasNewWin: true,
                                  settleDue: false, onlySettle: false, selfOnlyDraw: false))
            state = .visible(captureLease: lease, timer: .quiet, published: .initial,
                             controlSync: .clean, counters: counters)
        default: break
        }
    case .visible(var lease, var timer, var published, var control, var counters):
        switch event {
        case .hide, .close, .poll(false, _, _, _, _, _, _, _, _, _):
            effects.push(.setGateVisible(false))
            effects.push(.dropLease)
            if timer != .quiet { effects.push(.cancelWake) }
            let history: ProcessHistory?
            switch event {
            case .hide(let fallback), .poll(_, _, _, _, _, _, _, _, _, let fallback):
                history = lease.isLive ? nil : lease.retainedHistory ?? fallback
            default: history = nil
            }
            state = .hidden(retained: published.snapshot, retainedHistory: history, counters: counters)
            return effects
        case .rest:
            guard lease.isLive else { return effects }
            effects.push(.noteRest)
            if timer != .quiet { effects.push(.cancelWake) }
            timer = .quiet
            if control != .needsPublish { control = .activityOnly }
        case let .controlApplied(capture, process, history):
            counters.lastCapture = capture
            lease.sync(capture, published: published, fallback: process, history: history, effects: &effects)
            if capture == .frozen && timer != .quiet {
                effects.push(.cancelWake)
                timer = .quiet
            }
            if capture == .frozen, let snapshot = frozenSnapshot {
                counters.winRev = snapshot.window.revision
                counters.pubRev &+= 1
                counters.lastRawGen = rawGen
                counters.lastProcRev = snapshot.process.revision
                published = .from(snapshot, at: at, clock: published.publishedClock)
                control = .clean
            } else {
                control = .needsPublish
            }
        case let .poll(_, appChanged, clock, now, capture, rawGen, ceilMs, procRev, process, history):
            let fired = counters.lastCapture == .armedTrigger && capture == .frozen
            counters.lastCapture = capture
            lease.sync(capture, published: published, fallback: process, history: history, effects: &effects)
            let newWin = rawGen != counters.lastRawGen
            let newProc = (lease.retainedProcess?.revision ?? procRev) != counters.lastProcRev
            let intervalOK = published.intervalElapsed(at: now)
            let rose = published.snapshot?.window.ceilMs.map { ceilMs.isFinite && ceilMs > $0 } ?? false
            let due = timer.dueClock.map { clock + 1e-6 >= $0 } ?? false
            let settleDue = due && !timer.isTrailing
            let immediate = published.snapshot == nil || control == .needsPublish || fired || rose
            let activityDirty = control == .activityOnly
            // One second is a publication ceiling, not an entitlement to a
            // recurring wake. A sample shared by another window can wait
            // until this window does work or its host returns from rest.
            let quiet = timer == .quiet
            if quiet && !newWin && !appChanged && !immediate && !activityDirty { break }
            if immediate || activityDirty || (quiet && newProc) || ((newWin || newProc) && intervalOK) || due {
                let rev = immediate || newWin ? counters.winRev &+ 1 : counters.winRev
                effects.push(.publish(nextWinRev: rev, hasNewWin: newWin, settleDue: settleDue,
                                      onlySettle: due && !immediate && !activityDirty && !newWin && !newProc,
                                      selfOnlyDraw: !appChanged))
            } else if (newWin || (newProc && published.isWarming)) && !intervalOK &&
                        capture != .frozen && !timer.isTrailing {
                let clock = published.trailingDue(at: clock)
                effects.push(.wakeAt(clock))
                timer = .trailingFlush(dueClock: clock)
            }
        case let .published(snapshot, now, clock, rawGen, winRev, newWin, settleDue, selfOnlyDraw):
            counters.winRev = winRev
            counters.lastRawGen = rawGen
            counters.lastProcRev = snapshot.process.revision
            counters.pubRev &+= 1
            let active: Bool = switch snapshot.window.activity {
            case .active, .phantomWake: true
            case .unknown: snapshot.window.hasFrames || newWin
            case .rest: !settleDue
            case .idle: false
            }
            if active && snapshot.window.capture != .frozen {
                if case .idleSettle(let due) = timer, due > clock + 1e-6 {
                    // Preserve the earliest settle wake during continuous activity.
                } else {
                    let due = clock + 2.15
                    effects.push(.wakeAt(due))
                    timer = .idleSettle(dueClock: due)
                }
            } else {
                if timer != .quiet { effects.push(.cancelWake) }
                timer = .quiet
            }
            if selfOnlyDraw { effects.push(.suppressNextSelfDraw) }
            published = .from(snapshot, at: now, clock: clock)
            control = .clean
        case .settleNoChange:
            if timer != .quiet { effects.push(.cancelWake) }
            timer = .quiet
        case .installSeeded: break
        }
        state = .visible(captureLease: lease, timer: timer, published: published,
                         controlSync: control, counters: counters)
    }
    return effects
}
