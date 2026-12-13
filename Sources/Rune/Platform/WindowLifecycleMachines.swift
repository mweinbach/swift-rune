import Foundation

// MARK: - Window Sight & Cover (`window/sight.rs`)

/// What says a shown window can no longer be seen (`window/sight.rs::Cover`).
public enum WindowCover: UInt8, Sendable {
    case system = 1
    case surface = 2
    case windows = 4
}

/// Whether a shown window is seen or covered by one or more reasons (`window/sight.rs::Sight`).
public enum WindowSight: Equatable, Sendable {
    case seen
    case covered(UInt8)

    public var isCovered: Bool {
        if case .covered = self { return true }
        return false
    }

    /// Returns whether `cover` is currently active in this sight state (`Sight::has`, `#2971`).
    public func has(_ cover: WindowCover) -> Bool {
        if case .covered(let raw) = self {
            return (raw & cover.rawValue) != 0
        }
        return false
    }

    /// Steps sight when `cover` starts (`on: true`) or stops (`on: false`) covering the window.
    /// System and OS-specific occlusion reports supersede a refused-drawable guess (`.surface`).
    public func step(_ cover: WindowCover, on: Bool) -> WindowSight {
        var bits: UInt8
        switch self {
        case .seen: bits = 0
        case .covered(let raw): bits = raw
        }
        if cover != .surface {
            bits &= ~WindowCover.surface.rawValue
        }
        if on {
            bits |= cover.rawValue
        } else {
            bits &= ~cover.rawValue
        }
        return bits == 0 ? .seen : .covered(bits)
    }
}

// MARK: - Window Life (`window/life.rs`)

/// A window's complete lifecycle (`window/life.rs::Life`).
public enum WindowLife: Equatable, Sendable {
    case unopened
    case shown(sight: WindowSight)
    case hidden(at: UInt64)
    case finished

    public var isShown: Bool {
        if case .shown = self { return true }
        return false
    }

    public var isUncovered: Bool {
        self == .shown(sight: .seen)
    }

    public var isCovered: Bool {
        if case .shown(let sight) = self {
            return sight.isCovered
        }
        return false
    }

    /// Shown, and `cover` says none of it shows (`Life::covered_by`, `#2971`).
    public func isCoveredBy(_ cover: WindowCover) -> Bool {
        if case .shown(let sight) = self {
            return sight.has(cover)
        }
        return false
    }

    public var isFinished: Bool {
        self == .finished
    }

    public var hiddenAt: UInt64? {
        if case .hidden(let at) = self { return at }
        return nil
    }

    @discardableResult
    public mutating func show() -> Bool {
        if isFinished { return false }
        self = .shown(sight: .seen)
        return true
    }

    /// An activation request cannot cancel an explicit compositor suspension.
    /// Speculative surface failures and stale platform visibility probes are
    /// discarded as they would be on a normal reveal.
    @discardableResult
    public mutating func showPreservingSystemCover() -> Bool {
        guard !isFinished else { return false }
        let suspended = isCoveredBy(.system)
        self = .shown(sight: suspended ? WindowSight.seen.step(.system, on: true) : .seen)
        return true
    }

    public mutating func hide(_ stamp: () -> UInt64) {
        if isShown {
            self = .hidden(at: stamp())
        }
    }

    /// Marks or clears a cover source on a shown window, returning whether it was previously covered.
    @discardableResult
    public mutating func cover(_ cover: WindowCover, on: Bool) -> Bool {
        guard case .shown(let sight) = self else { return false }
        let was = sight.isCovered
        self = .shown(sight: sight.step(cover, on: on))
        return was
    }

    public mutating func finish() {
        self = .finished
    }

    @discardableResult
    public mutating func failCreate(keepRunning: Bool, shown: Bool) -> Bool {
        guard !keepRunning, !shown else { return false }
        finish()
        return true
    }

    public func closes(keepRunning: Bool, exists: Bool) -> Bool {
        switch self {
        case .shown:
            return true
        case .hidden:
            return !keepRunning
        case .unopened:
            return exists && !keepRunning
        case .finished:
            return false
        }
    }
}

// MARK: - Window Reveal (`window/reveal.rs`)

public enum WindowReveal: Equatable, Sendable {
    case show
    case open
    case cached
}

public enum WindowFound: Equatable, Sendable {
    case missing
    case hidden(minimized: Bool)
    case shown(covered: Bool, minimized: Bool)
    case shownSuspended

    public static func forWindow(_ life: WindowLife, minimized: Bool, wayland: Bool) -> Self {
        guard case .shown(let sight) = life else { return .hidden(minimized: minimized) }
        if wayland && sight.has(.system) { return .shownSuspended }
        return .shown(covered: sight.isCovered, minimized: minimized)
    }
}

/// Whether first resume constructs a native surface. An initially hidden
/// Wayland window must wait until its first show or open to map a toplevel.
public enum WindowResumeAction: Equatable, Sendable {
    case launcher(reveal: Bool)
    case open
    case `defer`

    public static func resolve(launcher: Bool, openAtStart: Bool, visible: Bool, wayland: Bool) -> Self {
        if launcher { return .launcher(reveal: openAtStart && visible) }
        return openAtStart && (visible || !wayland) ? .open : .defer
    }

    public static func createVisible(launcher: Bool, started: Bool, optionVisible: Bool) -> Bool {
        !launcher && (started || optionVisible)
    }
}

public enum RevealEffect: Equatable, Sendable {
    case readSystem
    case build
    case applyFrame
    case place
    case create
    case orderIn(focus: Bool)
    case unminimize
    case settle
    case shown(live: Bool)
    case keepSystemCover
    case cancelTimerFrame
    case number
    case focus
    case redraw
    case redrawIfMoving
}

extension WindowReveal {
    public static var defaultIsMacOS: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    public func effects(found: WindowFound, isMacOS: Bool = Self.defaultIsMacOS) -> [RevealEffect] {
        var out: [RevealEffect] = []
        let hidden: Bool
        let covered: Bool
        let minimized: Bool
        switch found {
        case .missing:
            if self != .cached {
                out.append(contentsOf: [.readSystem, .create])
            }
            return out
        case .shownSuspended:
            if self == .cached {
                return [.orderIn(focus: true), .shown(live: true), .cancelTimerFrame, .number, .redrawIfMoving]
            }
            out = [.readSystem, .place, .keepSystemCover, .cancelTimerFrame, .number]
            if self == .open { out.append(.focus) }
            return out
        case .hidden(let min):
            hidden = true
            covered = false
            minimized = min
        case .shown(let cov, let min):
            hidden = false
            covered = cov
            minimized = min
        }
        if self == .cached {
            if hidden { out = [.applyFrame, .place] }
            out.append(contentsOf: [.orderIn(focus: true), .shown(live: true), .cancelTimerFrame, .number, .redrawIfMoving])
            return out
        }
        let restores = (self == .open) && minimized
        out.append(.readSystem)
        if hidden || restores {
            out.append(.build)
        }
        out.append(.place)
        if hidden {
            out.append(.orderIn(focus: false))
        }
        if restores {
            out.append(.unminimize)
        }
        if hidden || covered || restores {
            out.append(.settle)
        }
        let staysMinimized = minimized && !restores && !isMacOS
        out.append(contentsOf: [.shown(live: !staysMinimized), .cancelTimerFrame, .number])
        if self == .open {
            out.append(.focus)
        }
        out.append(.redraw)
        return out
    }
}

// MARK: - Window WakeWork (`window/wake.rs`)

public enum WakeWork: Equatable, Sendable {
    case nothing
    case hiddenFrame
    case coveredFrame
    case paint
}

public struct WakeFacts: Equatable, Sendable {
    public var window: Bool
    public var launcher: Bool
    public var visible: Bool
    public var wasShown: Bool
    public var changed: Bool
    public var quiet: Bool
    public var covered: Bool

    public init(
        window: Bool = false,
        launcher: Bool = false,
        visible: Bool = false,
        wasShown: Bool = false,
        changed: Bool = false,
        quiet: Bool = false,
        covered: Bool = false
    ) {
        self.window = window
        self.launcher = launcher
        self.visible = visible
        self.wasShown = wasShown
        self.changed = changed
        self.quiet = quiet
        self.covered = covered
    }
}

extension WakeWork {
    public static func of(_ facts: WakeFacts, minimized: () -> Bool) -> WakeWork {
        if !facts.window { return .nothing }
        if facts.launcher && !facts.visible {
            return facts.changed ? .hiddenFrame : .nothing
        }
        if facts.quiet { return .nothing }
        let asked = facts.launcher ? (facts.changed || (facts.wasShown && facts.visible)) : facts.visible
        if !asked { return .nothing }
        if (!facts.launcher && facts.covered) || minimized() {
            return .coveredFrame
        }
        return .paint
    }
}

// MARK: - Window Minimize (`window/minimize.rs`)

public enum WindowMinimize: Equatable, Sendable {
    case none
    case asked
    case held(field: Bool)

    public var latched: Bool {
        self != .none
    }

    public var field: Bool {
        switch self {
        case .none: return false
        case .asked: return true
        case .held(let field): return field
        }
    }

    public static func step(_ state: inout WindowMinimize, event: MinimizeEvent) -> [MinimizeEffect] {
        switch (state, event) {
        case (.none, .asked):
            state = .asked
            return []
        case (.none, _):
            return []
        case (.asked, .asked):
            return []
        case (.asked, .heldForShow):
            state = .held(field: false)
            return []
        case (.held(field: true), .heldForShow):
            state = .held(field: false)
            return []
        case (.held(field: false), .heldForShow):
            state = .none
            return []
        case (.held(let field), .asked):
            _ = field
            state = .held(field: true)
            return []
        case (.asked, .taken):
            state = .none
            return [.minimize]
        case (.held(field: true), .taken):
            state = .held(field: false)
            return [.minimize]
        case (.held(field: false), .taken):
            return []
        case (.held, .returned):
            state = .asked
            return []
        case (.asked, .returned):
            return []
        case (.asked, .lost):
            state = .none
            return []
        case (.held, .lost):
            state = .held(field: false)
            return []
        }
    }
}

public enum MinimizeEvent: Equatable, Sendable {
    case asked
    case heldForShow
    case returned
    case taken
    case lost
}

public enum MinimizeEffect: Equatable, Sendable {
    case minimize
}

extension AppDrainedRequests {
    var showsWindow: Bool { window == .show || window == .open }
}

extension Runtime {
    /// A show request must see the state produced by the hidden poll. Keep
    /// that poll's minimize request for the shown window, but allow a popup
    /// dismissal or another shell callback to submit its own request now.
    /// Return false if the shell closed the window or began termination.
    func pollHiddenBeforeShow(at now: Double, applyShell: () -> Bool) -> Bool {
        _ = pollHidden(at: now)
        _ = takeHoldFrame()
        let poll = WindowHiddenPoll(shows: true)
        poll.enter(self)
        defer { poll.leave(self) }
        var dismissed = 0
        while applyShell() {
            guard hasPopup, dismissed < 64 else { return true }
            clearPopupFallback()
            guard (try? resolvePopup(nil)) != nil else { return true }
            dismissed += 1
        }
        return false
    }
}

/// Guards a hidden poll's minimize ask across its shell in a show turn (`window/state/minimize.rs::HiddenPoll`).
public struct WindowHiddenPoll: Sendable {
    public let shows: Bool

    public init(shows: Bool) {
        self.shows = shows
    }

    public func enter<S>(_ runtime: Runtime<S>) {
        if shows {
            _ = runtime.minimizeStep(.heldForShow)
        }
    }

    public func leave<S>(_ runtime: Runtime<S>) {
        if shows {
            _ = runtime.minimizeStep(.returned)
        }
    }
}

// MARK: - Window Pacing, Missed, Backoff & TimerFrame (`window/pacing.rs`, `window/backoff.rs`)

public enum WindowPacingConstants {
    public static let occludedRetry: Double = 0.250
    public static let occludedMax: Double = 2.0
    public static let timeoutRetry: Double = 0.016
    public static let timerFrame: Double = 0.016_667
    public static let timerFrameStall: Double = occludedRetry
    public static let readyFallback: Double = 1.0

    /// Sub-millisecond tolerance (500 µs) so display-rate timers (such as 60 fps loops computed in
    /// Float as `1.0 / 60.0 = 16.666668 ms` against a `16.666666 ms` display period, or 59.94 Hz
    /// panels) stay locked to the display link instead of coasting into coalesced OS timers.
    public static let timerTickSlack: Double = 0.000_500

    /// Returns `true` when `wakeDue` falls on or within `timerTickSlack` of `nextFrame`
    /// (`window/surface/pacing.rs::timer_wants_frame_core`, `#3002`).
    public static func timerWantsFrame(
        wakeDue: Double?,
        nextFrame: Double?,
        timeScale: Double = 1.0
    ) -> Bool {
        guard let due = wakeDue, let next = nextFrame else { return false }
        return due <= next + timerTickSlack * max(0.0, timeScale)
    }
}

public enum WindowMissed: Error, Equatable, Sendable {
    case occluded
    case timeout
    case outdated
    case unconfigured

    public func retry(paced: Bool, now: Double, occludedWait: inout Double) -> Double? {
        switch self {
        case .occluded:
            let clamped = min(max(occludedWait, WindowPacingConstants.occludedRetry), WindowPacingConstants.occludedMax)
            let at = now + clamped
            occludedWait = min(occludedWait * 2.0, WindowPacingConstants.occludedMax)
            return at
        case .timeout where paced:
            return nil
        case .timeout:
            return now + WindowPacingConstants.timeoutRetry
        case .outdated, .unconfigured:
            return now + WindowPacingConstants.occludedRetry
        }
    }
}

public enum BackoffEvent: Equatable, Sendable {
    case missed(WindowMissed, paced: Bool, now: Double)
    case hiddenMissed(preparing: Bool, now: Double)
    case at(Double)
    case lapsed
    case uncovered
    case revealed
    case overlayUncovered(immediateWake: Double?)
    case presented
}

public enum BackoffEffect: Equatable, Sendable {
    case stopPacing
}

public struct WindowBackoff: Equatable, Sendable {
    public private(set) var at: Double?
    private var occlusionDeadline = false
    public private(set) var occluded: Double
    public private(set) var hidden: Double

    public init(
        at: Double? = nil,
        occluded: Double = WindowPacingConstants.occludedRetry,
        hidden: Double = WindowPacingConstants.timeoutRetry
    ) {
        self.at = at
        self.occluded = occluded
        self.hidden = hidden
    }

    public static func seeded(occluded: Double, hidden: Double) -> WindowBackoff {
        WindowBackoff(at: nil, occluded: occluded, hidden: hidden)
    }

    public var deadline: Double? { at }

    public func waiting(now: Double) -> Bool {
        at.map { $0 > now } ?? false
    }

    @discardableResult
    public mutating func step(_ event: BackoffEvent) -> [BackoffEffect] {
        switch event {
        case .missed(let missed, let paced, let now):
            at = missed.retry(paced: paced, now: now, occludedWait: &occluded)
            occlusionDeadline = missed == .occluded && at != nil
            return at != nil ? [.stopPacing] : []
        case .hiddenMissed(let preparing, let now):
            occlusionDeadline = false
            at = preparing ? nil : (now + hidden)
            if !preparing {
                hidden = min(hidden * 2.0, WindowPacingConstants.occludedMax)
            }
            return []
        case .at(let target):
            occlusionDeadline = false
            at = target
            return []
        case .lapsed:
            occlusionDeadline = false
            at = nil
            return []
        case .uncovered:
            occlusionDeadline = false
            at = nil
            occluded = WindowPacingConstants.occludedRetry
            return []
        case .revealed:
            occluded = WindowPacingConstants.occludedRetry
            return []
        case .overlayUncovered(let wake):
            occluded = WindowPacingConstants.occludedRetry
            if occlusionDeadline, let deadline = at {
                at = wake.map { min(deadline, $0) }
                occlusionDeadline = at != nil
            }
            return []
        case .presented:
            occlusionDeadline = false
            at = nil
            occluded = WindowPacingConstants.occludedRetry
            hidden = WindowPacingConstants.timeoutRetry
            return []
        }
    }
}

/// A timer owns a deadline debt. A quiet app wake can compare pixels
/// once, independently of that debt.
public enum QuietOrigin: Equatable, Sendable {
    case timer, app
}

/// Unified timer-frame state machine (`window/surface/pacing.rs::TimerFrame`, `r492`).
public struct WindowTimerFrame: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case idle
        case quietPending(asked: Double)
        case owed(asked: Double)
        case quietLatched
        case quietApp
    }

    public private(set) var phase: Phase

    public var owed: Double? {
        switch phase {
        case .quietPending(let asked), .owed(let asked): return asked
        case .idle, .quietLatched, .quietApp: return nil
        }
    }

    public var isQuiet: Bool {
        switch phase {
        case .quietPending, .quietLatched, .quietApp: return true
        case .idle, .owed: return false
        }
    }

    public init(owed: Double? = nil, isQuiet: Bool = false) {
        switch (owed, isQuiet) {
        case (let asked?, true): self.phase = .quietPending(asked: asked)
        case (let asked?, false): self.phase = .owed(asked: asked)
        case (nil, true): self.phase = .quietLatched
        case (nil, false): self.phase = .idle
        }
    }

    public var isIdle: Bool { phase == .idle }

    public mutating func askedQuiet(now: Double) {
        switch phase {
        case .idle, .quietLatched:
            phase = .quietPending(asked: now)
        case .quietPending(let asked), .owed(let asked):
            phase = .quietPending(asked: asked)
        case .quietApp:
            phase = .owed(asked: now)
        }
    }

    public mutating func askedQuietApp() {
        switch phase {
        case .idle:
            phase = .quietApp
        case .quietPending(let asked), .owed(let asked):
            phase = .owed(asked: asked)
        case .quietLatched, .quietApp:
            phase = .idle
        }
    }

    public mutating func stalledAgain(now: Double) {
        switch phase {
        case .idle, .owed, .quietApp:
            phase = .owed(asked: now)
        case .quietPending, .quietLatched:
            phase = .quietPending(asked: now)
        }
    }

    public mutating func drawn() {
        switch phase {
        case .idle, .owed:
            phase = .idle
        case .quietPending, .quietLatched:
            phase = .quietLatched
        case .quietApp:
            break
        }
    }

    public mutating func noLongerQuiet() {
        switch phase {
        case .idle, .quietLatched, .quietApp:
            phase = .idle
        case .quietPending(let asked), .owed(let asked):
            phase = .owed(asked: asked)
        }
    }

    /// Reaches the frame's draw decision: returns `true` if only a timer asked (`TimerFrameEvent::Decide`).
    public mutating func decide() -> Bool {
        takeQuietOrigin() != nil
    }

    public mutating func takeQuietOrigin() -> QuietOrigin? {
        switch phase {
        case .idle, .owed:
            return nil
        case .quietLatched:
            phase = .idle
            return .timer
        case .quietPending(let asked):
            phase = .owed(asked: asked)
            return .timer
        case .quietApp:
            phase = .idle
            return .app
        }
    }

    public mutating func takeQuiet() -> Bool {
        decide()
    }

    public func stalled(now: Double) -> Bool {
        guard let asked = owed else { return false }
        return now >= asked + WindowPacingConstants.timerFrameStall
    }

    public func wait(due: Double?, now: Double) -> Double? {
        if let due, let asked = owed, due <= now {
            return asked + WindowPacingConstants.timerFrameStall
        }
        return due
    }
}

// MARK: - Window Prime (window/native.rs)

/// Whether a frame may presume a new macOS window on screen before AppKit reports it (`window/native.rs::Prime`).
public enum WindowPrime: Equatable, Sendable {
    case launching(left: UInt8)
    case steady

    public static func launching() -> WindowPrime { .launching(left: 2) }

    /// A panel ordered back in can report its old occluded state until
    /// the current AppKit transaction commits.
    public mutating func arm() { self = .launching() }

    mutating func occluded(reported: Bool) -> Bool {
        if !reported { stop() }
        return reported && !presumes
    }

    public var presumes: Bool {
        if case .launching = self { return true }
        return false
    }

    /// A frame drew presuming the window shown.
    public mutating func spend() {
        if case .launching(let left) = self {
            self = left > 1 ? .launching(left: left - 1) : .steady
        }
    }

    public mutating func stop() {
        self = .steady
    }
}

// MARK: - Window FirstFrame (window/first_frame.rs)

public enum FirstFrameEvent: Sendable {
    case prepare(now: Double)
    case retry(retry: Double)
    case requestReveal(stale: Bool, visible: Bool, now: Double)
    case hide
    case expire
    case gpuDone
    case complete
    case notified
    case skipped(now: Double)
    case takeReady
}

public enum FirstFrameEffect: Equatable, Sendable {
    case show
    case runOnReady
}

/// First-frame readiness, launcher reveal holding/cancellation, and `on_ready` fallback (`window/first_frame.rs::FirstFrame`).
public struct WindowFirstFrame: Equatable, Sendable {
    public static let prepareFor: Double = 2.0

    public enum FrameState: Equatable, Sendable {
        case stale
        case preparing(retry: Double, until: Double)
        case drawn(retry: Double?, until: Double?)

        var preparingBounds: (Double, Double)? {
            switch self {
            case .stale:
                return nil
            case let .preparing(retry, until):
                return (retry, until)
            case let .drawn(retry, until):
                if let r = retry, let u = until { return (r, u) }
                return nil
            }
        }
    }

    public enum RevealState: Equatable, Sendable {
        case idle
        case wanted
    }

    public enum NoticeState: Equatable, Sendable {
        case owed
        case sent
    }

    public enum OnReadyState: Equatable, Sendable {
        case waiting(fallback: Double?)
        case ran
    }

    public private(set) var frame: FrameState
    public private(set) var reveal: RevealState
    public private(set) var notice: NoticeState
    public private(set) var onReady: OnReadyState

    public init(
        frame: FrameState = .stale,
        reveal: RevealState = .idle,
        notice: NoticeState = .owed,
        onReady: OnReadyState = .waiting(fallback: nil)
    ) {
        self.frame = frame
        self.reveal = reveal
        self.notice = notice
        self.onReady = onReady
    }

    public static func opened(at now: Double) -> WindowFirstFrame {
        WindowFirstFrame(onReady: .waiting(fallback: now + WindowPacingConstants.readyFallback))
    }

    public static func drawnNotified() -> WindowFirstFrame {
        WindowFirstFrame(frame: .drawn(retry: nil, until: nil), notice: .sent)
    }

    @discardableResult
    public mutating func step(_ event: FirstFrameEvent) -> [FirstFrameEffect] {
        switch event {
        case .prepare(let now):
            let retry = now
            let until = now + Self.prepareFor
            switch frame {
            case .drawn:
                frame = .drawn(retry: retry, until: until)
            case .stale, .preparing:
                frame = .preparing(retry: retry, until: until)
            }
            return []

        case .retry(let retry):
            switch frame {
            case .preparing(_, let until):
                frame = .preparing(retry: retry, until: until)
            case .drawn(_, let until?) :
                frame = .drawn(retry: retry, until: until)
            case .drawn, .stale:
                break
            }
            return []

        case .requestReveal(_, visible: true, _):
            return [.show]

        case .requestReveal(let stale, visible: false, let now):
            if stale { unready() }
            if ready { return [.show] }
            reveal = .wanted
            if deadline == nil { _ = step(.prepare(now: now)) }
            return []

        case .hide:
            reveal = .idle
            if notice == .sent {
                frame = .drawn(retry: nil, until: nil)
            }
            return []

        case .expire:
            switch frame {
            case .preparing, .stale:
                frame = .stale
            case .drawn:
                frame = .drawn(retry: nil, until: nil)
            }
            if notice == .owed { return [] }
            frame = .drawn(retry: nil, until: nil)
            return takeReveal()

        case .gpuDone:
            switch frame {
            case .stale:
                frame = .drawn(retry: nil, until: nil)
            case let .preparing(retry, until):
                frame = .drawn(retry: retry, until: until)
            case .drawn:
                break
            }
            return []

        case .complete:
            frame = .drawn(retry: nil, until: nil)
            return takeReveal()

        case .notified:
            notice = .sent
            return []

        case .skipped(let now):
            if case .waiting(let existing) = onReady {
                let next = existing.map { min($0, now) } ?? now
                onReady = .waiting(fallback: next)
            }
            return []

        case .takeReady:
            switch onReady {
            case .waiting:
                onReady = .ran
                return [.runOnReady]
            case .ran:
                return []
            }
        }
    }

    private mutating func unready() {
        switch frame {
        case let .drawn(retry?, until?):
            frame = .preparing(retry: retry, until: until)
        case .drawn(nil, _), .drawn(_, nil):
            frame = .stale
        case .stale, .preparing:
            break
        }
    }

    private mutating func takeReveal() -> [FirstFrameEffect] {
        let prev = reveal
        reveal = .idle
        return prev == .wanted ? [.show] : []
    }

    public var ready: Bool {
        if case .drawn = frame { return true }
        return false
    }

    public var deadline: (Double, Double)? {
        frame.preparingBounds
    }

    public var revealing: Bool { reveal == .wanted }
    public var notified: Bool { notice == .sent }
    public var settles: Bool { !(revealing && notified) }
    public var pending: Bool { ready && (!notified || revealing) }

    public var readyDeadline: Double? {
        if case .waiting(let fallback) = onReady { return fallback }
        return nil
    }

    public func readyDue(at now: Double) -> Bool {
        readyDeadline.map { $0 <= now } ?? false
    }

    @discardableResult
    public mutating func takeReady() -> Bool {
        !step(.takeReady).isEmpty
    }

    public mutating func skipped(at now: Double) {
        _ = step(.skipped(now: now))
    }

    @discardableResult
    public mutating func requestReveal(stale: Bool, visible: Bool, now: Double) -> Bool {
        step(.requestReveal(stale: stale, visible: visible, now: now)).contains(.show)
    }

    public mutating func hide() {
        _ = step(.hide)
    }

    @discardableResult
    public mutating func expire() -> Bool {
        step(.expire).contains(.show)
    }

    public mutating func missed() {
        unready()
    }

    public mutating func prepare(now: Double) {
        _ = step(.prepare(now: now))
    }

    public mutating func retryAt(_ retry: Double) {
        _ = step(.retry(retry: retry))
    }

    public mutating func gpuDone() {
        _ = step(.gpuDone)
    }

    public mutating func notify() {
        _ = step(.notified)
    }

    @discardableResult
    public mutating func complete() -> Bool {
        step(.complete).contains(.show)
    }
}

// MARK: - Window Rest Idle Poll Helper (`window/state/rest.rs`)

extension WindowRestMachine {
    /// Whether an idle rest should perform one non-blocking GPU poll (`should_poll_on_idle_rest`).
    public static func shouldPollOnIdleRest(isMacOS: Bool, hasOversizedUploadsInFlight: Bool) -> Bool {
        isMacOS || hasOversizedUploadsInFlight
    }
}

// MARK: - Non-Blocking Frame Hold (`window/state/hold.rs`, #2810)

/// Upper safety bound on a single `Tx.holdFrame` hold (1 second).
public let maxFrameHoldSeconds: Double = 1.0

/// Folds a requested hold duration into an optional pending hold, keeping the shortest non-zero
/// duration clamped to `maxFrameHoldSeconds` (`merge_hold_duration`).
public func mergeHoldDuration(current: Double?, asked: Double) -> Double? {
    guard asked > 0, asked.isFinite else { return current }
    let clamped = min(asked, maxFrameHoldSeconds)
    if let prev = current {
        return min(prev, clamped)
    }
    return clamped
}

/// Host conditions determining whether an off-draw dispatch may defer its redraw (`HoldFacts`).
public struct HoldFacts: Equatable, Sendable {
    public var drawable: Bool
    public var waiting: Bool
    public var paced: Bool
    public var animating: Bool
    public var windowFramePending: Bool
    public var idle: Bool
    public var alreadyHolding: Bool

    public init(
        drawable: Bool = false,
        waiting: Bool = false,
        paced: Bool = false,
        animating: Bool = false,
        windowFramePending: Bool = false,
        idle: Bool = false,
        alreadyHolding: Bool = false
    ) {
        self.drawable = drawable
        self.waiting = waiting
        self.paced = paced
        self.animating = animating
        self.windowFramePending = windowFramePending
        self.idle = idle
        self.alreadyHolding = alreadyHolding
    }

    public var canHold: Bool {
        drawable && !waiting && !paced && !animating && !windowFramePending && (idle || alreadyHolding)
    }
}

public enum FrameHoldState: Equatable, Sendable {
    case idle
    case holding(until: Double)

    public var isHolding: Bool {
        if case .holding = self { return true }
        return false
    }

    public var deadline: Double? {
        if case .holding(let until) = self { return until }
        return nil
    }
}

public enum FrameHoldEvent: Equatable, Sendable {
    case arm(asked: Double?, canHold: Bool, now: Double)
    case release
    case tick(now: Double)
    case reset
}

public enum FrameHoldEffect: Equatable, Sendable {
    case requestRedraw
}

@discardableResult
public func stepFrameHold(state: inout FrameHoldState, event: FrameHoldEvent) -> [FrameHoldEffect] {
    switch (state, event) {
    case (_, .arm(let asked?, true, let now)) where asked > 0 && asked.isFinite:
        let clamped = min(asked, maxFrameHoldSeconds)
        let until = now + clamped
        if until.isFinite {
            state = .holding(until: until)
            return []
        } else {
            state = .idle
            return [.requestRedraw]
        }
    case (_, .arm):
        state = .idle
        return [.requestRedraw]
    case (.holding, .release):
        state = .idle
        return [.requestRedraw]
    case (.idle, .release):
        return []
    case (.holding(let until), .tick(let now)) where now >= until:
        state = .idle
        return [.requestRedraw]
    case (_, .tick):
        return []
    case (_, .reset):
        state = .idle
        return []
    }
}

// MARK: - Guarded Rest Heap Trimming (`window/state/heap_trim.rs`, #2407, #2701)

public let heapTrimMinGapSeconds: Double = 30.0

public enum HeapTrimState: Equatable, Sendable {
    case idle(lastDone: Double?)
    case running
}

public enum HeapTrimEvent: Equatable, Sendable {
    case rested(now: Double)
    case finished(now: Double)
}

public enum HeapTrimEffect: Equatable, Sendable {
    case trim
}

/// Pure transition for process-wide background heap trimming (`window/state/heap_trim.rs::step`).
@discardableResult
public func stepHeapTrim(state: inout HeapTrimState, event: HeapTrimEvent) -> [HeapTrimEffect] {
    switch (state, event) {
    case (.idle(lastDone: nil), .rested):
        state = .running
        return [.trim]
    case (.idle(lastDone: let prev?), .rested(let now)) where max(0.0, now - prev) >= heapTrimMinGapSeconds:
        state = .running
        return [.trim]
    case (.running, .finished(let now)):
        state = .idle(lastDone: now)
        return []
    case (.idle, .rested), (.running, .rested), (.idle, .finished):
        return []
    }
}

/// Parses `RUNE_MALLOC_TRIM`: `"0"`, `"false"`, `"off"`, `"no"` disable trimming.
public func envAllowsHeapTrim(_ raw: String?) -> Bool {
    guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
        return true
    }
    switch trimmed.lowercased() {
    case "0", "false", "off", "no": return false
    default: return true
    }
}

/// Process-wide configuration flags for rest heap trimming (`App.trimHeapAtRest`, `App.trimCHeapAtRest`).
public enum HeapTrimSettings {
    #if os(Linux) && canImport(Glibc)
    static let platformDefault = true
    #else
    static let platformDefault = false
    #endif
    private static let lock = NSLock()
    nonisolated(unsafe) private static var enabledFlag: Bool = true
    nonisolated(unsafe) private static var cHeapFlag: Bool = false

    public static func setTrimEnabled(_ enabled: Bool) {
        lock.withLock { enabledFlag = enabled }
    }

    public static func setTrimCHeap(_ enabled: Bool) {
        lock.withLock { cHeapFlag = enabled }
    }

    public static var isTrimCHeapEnabled: Bool {
        lock.withLock { cHeapFlag }
    }

    public static func isTrimEnabled(env: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        let flag = lock.withLock { enabledFlag }
        return flag && envAllowsHeapTrim(env["RUNE_MALLOC_TRIM"])
    }
}

/// Explicit window hides can arrive from a shell request during a frame,
/// including a nested AppKit/Win32 event loop. Release the surface once, at
/// the outer draw boundary, after the last frame has relinquished it.
struct HiddenWindowGraphics {
    private var drawing = 0
    private var pending = false
    private(set) var released = false

    mutating func beginFrame() { drawing += 1 }

    mutating func endFrame() -> Bool {
        drawing -= 1
        return pending && drawing == 0
    }

    mutating func hide() -> Bool {
        guard !released else { return false }
        pending = drawing != 0
        if !pending { released = true }
        return released
    }

    mutating func show() {
        pending = false
        released = false
    }
}

// MARK: - Hidden Drawable Shrinking (`window/surface/hidden_drawable.rs`, #2687)

/// Tracks shrinking a hidden macOS `CAMetalLayer.drawableSize` to 1×1 while hidden and restoring on wake.
public enum HiddenDrawableState: Equatable, Sendable {
    case full
    case shrunk

    public enum Event: Equatable, Sendable {
        case hide
        case wake
        case configured
    }

    public enum Effect: Equatable, Sendable {
        case shrink
        case restore
    }

    @discardableResult
    public mutating func step(_ event: Event) -> [Effect] {
        switch (self, event) {
        case (.full, .hide):
            self = .shrunk
            return [.shrink]
        case (.shrunk, .wake):
            self = .full
            return [.restore]
        case (.shrunk, .configured):
            self = .full
            return []
        case (.shrunk, .hide), (.full, .wake), (.full, .configured):
            return []
        }
    }

    public static func shouldShrinkWindow(launcher: Bool, releaseGpu: Bool) -> Bool {
        !launcher && !releaseGpu
    }

    public static func shouldShrinkOverlay(drawing: Bool, releaseNow: Bool) -> Bool {
        !drawing && !releaseNow
    }
}

// MARK: - Poll Refresh-Grid Pacer (`window/surface/poll_pace.rs`, #1807, #2765)

public struct VSyncGrid: Equatable, Sendable {
    public var timebase: Double
    public var interval: Double

    public init(timebase: Double, interval: Double) {
        self.timebase = timebase
        self.interval = interval
    }
}

public enum PollPaceConstants {
    public static let refreshTTL: Double = 1.0
    public static let judderGuard: Double = 0.000_500
    public static let minRefresh: Double = 0.001
    public static let maxRefresh: Double = 0.100

    public static func isValidPeriod(_ period: Double) -> Bool {
        period.isFinite && period >= minRefresh && period <= maxRefresh
    }

    public static func periodsMatch(_ a: Double, _ b: Double) -> Bool {
        let diff = abs(a - b)
        let mx = max(a, b)
        return mx > 0 && diff * 20.0 <= mx
    }

    /// Snaps `after` onto the next vblank grid tick strictly beyond `after + judderGuard`.
    public static func nextTick(after: Double, grid: VSyncGrid) -> Double {
        guard isValidPeriod(grid.interval) else { return after + WindowPacingConstants.timerFrame }
        let target = after + min(judderGuard, grid.interval / 4)
        if target < grid.timebase {
            let steps = floor((grid.timebase - target) / grid.interval)
            let candidate = grid.timebase - steps * grid.interval
            return candidate > target ? candidate : candidate + grid.interval
        }
        let elapsed = target - grid.timebase
        let steps = floor(elapsed / grid.interval) + 1.0
        return grid.timebase + steps * grid.interval
    }
}

public enum PollPaceEvent: Equatable, Sendable {
    case sync(now: Double, active: Bool, polled: Double?, due: Double?)
    case grid(now: Double, polled: Double, due: Double, grid: VSyncGrid?)
    case reset
    case displayChanged
}

public enum PollPaceEffect: Equatable, Sendable {
    case sampleGrid(polled: Double, due: Double)
}

public enum PollPace: Equatable, Sendable {
    case idle
    case cached(grid: VSyncGrid, sampledAt: Double)
    case armed(polled: Double, due: Double, at: Double, grid: VSyncGrid, sampledAt: Double)
    case fallback(sampledAt: Double)

    public var previousGrid: VSyncGrid? {
        switch self {
        case .cached(let grid, _), .armed(_, _, _, let grid, _): return grid
        case .idle, .fallback: return nil
        }
    }

    @discardableResult
    public mutating func step(_ event: PollPaceEvent) -> [PollPaceEffect] {
        switch event {
        case .reset, .displayChanged:
            self = .idle
            return []
        case .sync(_, active: false, _, _):
            self = .idle
            return []
        case .sync(let now, active: true, polled: nil, due: _),
             .sync(let now, active: true, polled: _, due: nil):
            self = Self.demoteToCached(self, now: now)
            return []
        case .sync(let now, active: true, polled: let polled?, due: let due?):
            if due >= polled + WindowPacingConstants.timerFrame {
                self = Self.demoteToCached(self, now: now)
                return []
            }
            switch self {
            case .armed(let armedPolled, let armedDue, _, let grid, let sampledAt):
                if armedPolled == polled && armedDue == due {
                    return []
                }
                if now < sampledAt + PollPaceConstants.refreshTTL {
                    let at = Self.paceDeadline(polled: polled, due: due, grid: grid)
                    self = .armed(polled: polled, due: due, at: at, grid: grid, sampledAt: sampledAt)
                    return []
                }
                return [.sampleGrid(polled: polled, due: due)]
            case .cached(let grid, let sampledAt) where now < sampledAt + PollPaceConstants.refreshTTL:
                let at = Self.paceDeadline(polled: polled, due: due, grid: grid)
                self = .armed(polled: polled, due: due, at: at, grid: grid, sampledAt: sampledAt)
                return []
            case .fallback(let sampledAt) where now < sampledAt + PollPaceConstants.refreshTTL:
                return []
            case .idle, .cached, .fallback:
                return [.sampleGrid(polled: polled, due: due)]
            }
        case .grid(let now, let polled, let due, let grid):
            if let grid, PollPaceConstants.isValidPeriod(grid.interval) {
                let at = Self.paceDeadline(polled: polled, due: due, grid: grid)
                self = .armed(polled: polled, due: due, at: at, grid: grid, sampledAt: now)
            } else {
                self = .fallback(sampledAt: now)
            }
            return []
        }
    }

    private static func demoteToCached(_ current: PollPace, now: Double) -> PollPace {
        switch current {
        case .armed(_, _, _, let grid, let sampledAt) where now < sampledAt + PollPaceConstants.refreshTTL,
             .cached(let grid, let sampledAt) where now < sampledAt + PollPaceConstants.refreshTTL:
            return .cached(grid: grid, sampledAt: sampledAt)
        case .fallback(let sampledAt) where now < sampledAt + PollPaceConstants.refreshTTL:
            return .fallback(sampledAt: sampledAt)
        default:
            return .idle
        }
    }

    private static func paceDeadline(polled: Double, due: Double, grid: VSyncGrid) -> Double {
        due < polled + grid.interval ? PollPaceConstants.nextTick(after: polled, grid: grid) : due
    }
}

// MARK: - Non-Blocking GPU Retirement (`window/retire.rs`, r517)

public enum GpuRetireState: Equatable, Sendable {
    case idle
    case pending(due: Double, delay: Double)

    public static let initialRetry: Double = 0.016
    public static let maxRetry: Double = 0.250

    public enum Event: Equatable, Sendable {
        case busy(now: Double)
        case due(now: Double, completed: Bool)
        case stillBusy(now: Double, completed: Bool)
        case finished
    }

    public enum Effect: Equatable, Sendable {
        case pollNow
    }

    public var deadline: Double? {
        if case .pending(let due, _) = self { return due }
        return nil
    }

    @discardableResult
    public mutating func step(_ event: Event) -> [Effect] {
        switch (self, event) {
        case (_, .busy(let now)):
            self = .pending(due: now + Self.initialRetry, delay: Self.initialRetry)
            return []
        case (.idle, .due):
            return []
        case (.pending, .due(_, completed: true)):
            self = .idle
            return []
        case (.pending(let due, _), .due(let now, completed: false)) where due <= now:
            return [.pollNow]
        case (.pending, .due):
            return []
        case (.pending, .stillBusy(_, completed: true)):
            self = .idle
            return []
        case (.pending(_, let delay), .stillBusy(let now, completed: false)):
            let nextDelay = min(delay * 2.0, Self.maxRetry)
            self = .pending(due: now + nextDelay, delay: nextDelay)
            return []
        case (.idle, .stillBusy):
            return []
        case (_, .finished):
            self = .idle
            return []
        }
    }

    /// Whether a released window's shared GPU device still has live owners (`Arc::strong_count > 1`)
    /// after dropping the window's `Renderer` and compositor GPU references (`window/host/lifecycle/close.rs`, `r574`).
    public static func shouldRetireSharedDevice(strongCount: Int) -> Bool {
        strongCount > 1
    }
}

/// Ordered GPU window creation stages verifying that pre-announcement setup runs before
/// `announceCreated` (`window/host/create/mod.rs` & `window/chrome/tests.rs`, `r574`).
public enum WindowCreateStage: Int, CaseIterable, Equatable, Comparable, Sendable {
    case firstFramePrepare = 0
    case setRendererKindGpu = 1
    case applyWindowColorScheme = 2
    case syncWindowBackdrop = 3
    case applyPlacement = 4
    case showMacPanel = 5
    case announceCreated = 6
    case firstFrameAfterCreate = 7

    public static func < (lhs: WindowCreateStage, rhs: WindowCreateStage) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// Full ordered sequence for GPU window creation.
    public static let gpuSequence: [WindowCreateStage] = allCases

    /// Returns whether `observed` preserves all required pre-announcement ordering invariants.
    public static func isValidGpuCreateOrder(_ observed: [WindowCreateStage]) -> Bool {
        guard let announceIdx = observed.firstIndex(of: .announceCreated) else { return false }
        let requiredBefore: [WindowCreateStage] = [
            .firstFramePrepare,
            .setRendererKindGpu,
            .applyWindowColorScheme,
            .syncWindowBackdrop,
            .applyPlacement,
            .showMacPanel,
        ]
        var lastIdx = -1
        for stage in requiredBefore {
            guard let idx = observed.firstIndex(of: stage), idx > lastIdx, idx < announceIdx else {
                return false
            }
            lastIdx = idx
        }
        guard let afterIdx = observed.firstIndex(of: .firstFrameAfterCreate), afterIdx > announceIdx else {
            return false
        }
        return true
    }
}

// MARK: - Reopen Frame Preservation (`window/state/reopen.rs`, #2057)

public enum RestoredWindowSize: Equatable, Sendable {
    case logical(Float, Float)
    case physical(UInt32, UInt32)
}

public enum RestoredWindowPosition: Equatable, Sendable {
    case logical(Double, Double)
    case physical(Int32, Int32)
}

public struct LiveWindowState: Equatable, Sendable {
    public var maximized: Bool
    public var fullScreen: Bool
    public var minimized: Bool
    public var logicalSize: (Float, Float)?
    public var physicalSize: (UInt32, UInt32)?
    public var position: RestoredWindowPosition?
    public var restoreFrame: ((Int32, Int32), (UInt32, UInt32))?

    public init(
        maximized: Bool = false,
        fullScreen: Bool = false,
        minimized: Bool = false,
        logicalSize: (Float, Float)? = nil,
        physicalSize: (UInt32, UInt32)? = nil,
        position: RestoredWindowPosition? = nil,
        restoreFrame: ((Int32, Int32), (UInt32, UInt32))? = nil
    ) {
        self.maximized = maximized
        self.fullScreen = fullScreen
        self.minimized = minimized
        self.logicalSize = logicalSize
        self.physicalSize = physicalSize
        self.position = position
        self.restoreFrame = restoreFrame
    }

    public static func == (lhs: LiveWindowState, rhs: LiveWindowState) -> Bool {
        lhs.maximized == rhs.maximized &&
            lhs.fullScreen == rhs.fullScreen &&
            lhs.minimized == rhs.minimized &&
            lhs.logicalSize?.0 == rhs.logicalSize?.0 &&
            lhs.logicalSize?.1 == rhs.logicalSize?.1 &&
            lhs.physicalSize?.0 == rhs.physicalSize?.0 &&
            lhs.physicalSize?.1 == rhs.physicalSize?.1 &&
            lhs.position == rhs.position &&
            lhs.restoreFrame?.0.0 == rhs.restoreFrame?.0.0 &&
            lhs.restoreFrame?.0.1 == rhs.restoreFrame?.0.1 &&
            lhs.restoreFrame?.1.0 == rhs.restoreFrame?.1.0 &&
            lhs.restoreFrame?.1.1 == rhs.restoreFrame?.1.1
    }
}

public struct WindowCreatePlan: Equatable, Sendable {
    public var openAs: OpenAs
    public var size: RestoredWindowSize?
    public var position: RestoredWindowPosition?

    public init(openAs: OpenAs, size: RestoredWindowSize?, position: RestoredWindowPosition?) {
        self.openAs = openAs
        self.size = size
        self.position = position
    }
}

public struct ReopenState: Equatable, Sendable {
    public private(set) var openAs: OpenAs
    private var maximizedBeforeFullScreen: Bool
    public private(set) var restoredSize: RestoredWindowSize?
    public private(set) var restoredPosition: RestoredWindowPosition?

    public init(initial: OpenAs = .normal) {
        self.openAs = initial
        self.maximizedBeforeFullScreen = initial.maximizes
        self.restoredSize = nil
        self.restoredPosition = nil
    }

    public mutating func recordLive(
        _ state: LiveWindowState,
        usePhysicalSize: Bool,
        allowPosition: Bool,
        trackSize: Bool
    ) {
        if state.minimized {
            applyRestoreFrame(state.restoreFrame, allowPosition: allowPosition, trackSize: trackSize)
            return
        }
        if state.fullScreen {
            let maxFlag = state.maximized || maximizedBeforeFullScreen
            openAs = .fullScreen(maximized: maxFlag)
            return
        }
        if state.maximized {
            openAs = .maximized
            maximizedBeforeFullScreen = true
            applyRestoreFrame(state.restoreFrame, allowPosition: allowPosition, trackSize: trackSize)
            return
        }
        openAs = .normal
        maximizedBeforeFullScreen = false
        if trackSize {
            if usePhysicalSize, let (w, h) = state.physicalSize, w > 0, h > 0 {
                restoredSize = .physical(w, h)
            } else if !usePhysicalSize, let (w, h) = state.logicalSize, w > 0, h > 0, w.isFinite, h.isFinite {
                restoredSize = .logical(w, h)
            }
        }
        if allowPosition, let pos = state.position {
            restoredPosition = pos
        }
    }

    private mutating func applyRestoreFrame(
        _ frame: ((Int32, Int32), (UInt32, UInt32))?,
        allowPosition: Bool,
        trackSize: Bool
    ) {
        guard let ((x, y), (w, h)) = frame else { return }
        if allowPosition { restoredPosition = .physical(x, y) }
        if trackSize && w > 0 && h > 0 { restoredSize = .physical(w, h) }
    }

    public mutating func clearSize() { restoredSize = nil }
    public mutating func clearPosition() { restoredPosition = nil }

    public mutating func seedInitial(position: RestoredWindowPosition?, size: RestoredWindowSize?) {
        if let position { restoredPosition = position }
        if let size { restoredSize = size }
    }

    public func createPlan(resizable: Bool, panel: Bool) -> WindowCreatePlan {
        WindowCreatePlan(
            openAs: (resizable && !panel) ? openAs : .normal,
            size: restoredSize,
            position: restoredPosition
        )
    }
}

// MARK: - Event-Loop Panic / Error Trap (`window/panic_trap.rs`, #1855)

/// Captures the first uncaught error across event-loop callbacks and identifies nested macOS run-loop modes.
public struct PanicTrap: Sendable {
    public private(set) var capturedError: (any Error & Sendable)?

    public init() {}

    public var isTriggered: Bool { capturedError != nil }

    @discardableResult
    public mutating func record(_ error: any Error & Sendable) -> Bool {
        if capturedError != nil { return false }
        capturedError = error
        return true
    }

    public mutating func guardBlock(onError: () -> Void, _ body: () throws -> Void) {
        if capturedError != nil { return }
        do {
            try body()
        } catch {
            if record(error) { onError() }
        }
    }

    public mutating func take() -> (any Error & Sendable)? {
        let out = capturedError
        capturedError = nil
        return out
    }

    /// Returns whether `mode` is a nested run-loop mode (e.g. `NSEventTrackingRunLoopMode`).
    public static func isNestedRunLoopMode(_ mode: String?) -> Bool {
        guard let mode else { return false }
        return mode != "kCFRunLoopDefaultMode"
    }

    #if os(macOS)
    public static func nestedRunLoopMode() -> String? {
        guard let cfMode = CFRunLoopCopyCurrentMode(CFRunLoopGetMain()) else { return nil }
        let name = cfMode.rawValue as String
        return isNestedRunLoopMode(name) ? name : nil
    }
    #endif
}

// MARK: - Symmetric Window Native Lifecycle Hooks (`window/geometry.rs::WindowHooks`, `#2970`)

/// Per-window native lifecycle hooks (`onCreated`, `onWindow`, `onWindowReleased`, `onReady`)
/// and the live-announcement flag keeping `onWindow` and `onWindowReleased` strictly 1:1.
public struct WindowHooks {
    public var onCreated: ((WindowHandle) -> Void)?
    public var onWindow: ((WindowHandle) -> Void)?
    public var onWindowReleased: ((WindowHandle) -> Void)?
    public var onReady: ((WindowHandle) -> Void)?
    public private(set) var announced: Bool = false

    public init(
        onCreated: ((WindowHandle) -> Void)? = nil,
        onWindow: ((WindowHandle) -> Void)? = nil,
        onWindowReleased: ((WindowHandle) -> Void)? = nil,
        onReady: ((WindowHandle) -> Void)? = nil
    ) {
        self.onCreated = onCreated
        self.onWindow = onWindow
        self.onWindowReleased = onWindowReleased
        self.onReady = onReady
    }

    /// Marks the native window announced and runs `onCreated` (once) followed by `onWindow`.
    public mutating func announce(_ handle: WindowHandle) {
        if let created = onCreated {
            onCreated = nil
            created(handle)
        }
        announced = true
        onWindow?(handle)
    }

    /// Runs `onWindowReleased` once for the current live native window while its handle is still
    /// valid. Idempotent until the next `announce(_:)`.
    public mutating func release(_ handle: WindowHandle, hasWindow: Bool) {
        guard announced && hasWindow else { return }
        announced = false
        onWindowReleased?(handle)
    }

    /// Runs `onReady` once per native creation.
    public func runReady(_ handle: WindowHandle) {
        onReady?(handle)
    }
}

// MARK: - Zero-Sized Surface Configure/Acquire Guards & Stale Config Sync (`#2971`)

extension WindowMissed {
    /// Converts `WindowMissed` to `SurfaceMissed` for `SurfaceMeter` accounting.
    public var surfaceMissed: SurfaceMissed {
        switch self {
        case .occluded: return .occluded
        case .timeout: return .timeout
        case .outdated: return .outdated
        case .unconfigured: return .unconfigured
        }
    }
}

/// Failure category returned by `validateSurfaceConfigSize` / surface configuration (`ConfigureErrorKind`, `#2971`).
public enum SurfaceConfigureErrorKind: Equatable, Sendable {
    case deviceLost
    case refused
    case outOfMemory
    case other
}

/// Structured surface configuration error (`ConfigureError`, `#2971`).
public struct SurfaceConfigureError: Error, Equatable, Sendable {
    public var kind: SurfaceConfigureErrorKind
    public var message: String

    public init(kind: SurfaceConfigureErrorKind, message: String) {
        self.kind = kind
        self.message = message
    }
}

/// Rejects zero-width or zero-height surface configurations before calling the GPU backend
/// (`window/surface/configure.rs::validate_config_size`, `#2971`).
public func validateSurfaceConfigSize(
    width: UInt32,
    height: UInt32,
    format: String = "Bgra8UnormSrgb",
    alphaMode: String = "Opaque",
    presentMode: String = "AutoVsync"
) -> Result<Void, SurfaceConfigureError> {
    if width == 0 || height == 0 {
        return .failure(SurfaceConfigureError(
            kind: .refused,
            message: "surface cannot be configured with zero width or height (\(width)x\(height), format=\(format), alpha=\(alphaMode), present=\(presentMode))"
        ))
    }
    return .success(())
}

/// Drawable-size clamping matching `window/surface.rs::drawable_size` (`#2971`).
public enum WindowDrawableSize {
    /// Largest 2D surface side accepted while no GPU device is attached yet (`CPU_MAX_SURFACE_DIM`).
    public static let cpuMaxSurfaceDim: UInt32 = 16_384

    /// Computes the physical drawable size for a platform-reported extent under `maxDim`.
    /// When `current` is present, a zero or out-of-range size (e.g. Windows wrapped negative client
    /// extents such as `65527` for `-9`) keeps `current` clamped to `1...maxDim`.
    public static func clamp(
        current: (UInt32, UInt32)?,
        reported: (UInt32, UInt32),
        maxDim: UInt32 = cpuMaxSurfaceDim
    ) -> (UInt32, UInt32) {
        let limit = max(UInt32(1), maxDim)
        if reported.0 > 0 && reported.1 > 0 && reported.0 <= limit && reported.1 <= limit {
            return reported
        }
        if let prev = current {
            return (min(max(prev.0, 1), limit), min(max(prev.1, 1), limit))
        }
        return (min(max(reported.0, 1), limit), min(max(reported.1, 1), limit))
    }
}

/// Pre-acquire readiness decision for a window surface (`window/host/draw.rs::AcquirePrep`, `#2971`).
public enum WindowAcquirePrep: Equatable, Sendable {
    /// Window is minimized or has a zero-sized client rect: skip as occluded without touching the GPU.
    case skipOccluded
    /// Config already matches the clamped drawable size (or the surface is already unconfigured).
    case ready
    /// Config is stale relative to `innerSize` and must be reconfigured before acquiring.
    case reconfigure(UInt32, UInt32)
}

/// Checks minimized / zero-sized window state and stale surface config dimensions before acquire
/// (`window/host/draw.rs::prepare_window_acquire`, `#2971`).
public func prepareWindowAcquire(
    minimized: Bool,
    innerSize: (UInt32, UInt32),
    configSize: (UInt32, UInt32),
    surfaceOk: Bool,
    maxDim: UInt32 = WindowDrawableSize.cpuMaxSurfaceDim
) -> WindowAcquirePrep {
    if minimized || innerSize.0 == 0 || innerSize.1 == 0 {
        return .skipOccluded
    }
    if !surfaceOk {
        return .ready
    }
    let target = WindowDrawableSize.clamp(current: configSize, reported: innerSize, maxDim: maxDim)
    if target != configSize {
        return .reconfigure(target.0, target.1)
    }
    return .ready
}

/// Clears a speculative surface-occluded cover and its retry backoff once a non-minimized window
/// receives a non-zero resize, leaving explicit OS/compositor covers (`.system`, `.windows`)
/// untouched (`window/host/events/window/geometry.rs::clear_surface_cover_on_resize`, `#2971`).
@discardableResult
public func clearSurfaceCoverOnResize(
    life: inout WindowLife,
    backoff: inout WindowBackoff,
    size: (UInt32, UInt32),
    minimized: Bool
) -> Bool {
    if size.0 > 0 && size.1 > 0 && !minimized && life.isCoveredBy(.surface) {
        _ = life.cover(.surface, on: false)
        _ = backoff.step(.uncovered)
        return true
    }
    return false
}

public enum SurfaceTimeoutCause: Equatable, Sendable {
    case slotBusy, nextDrawableNil, other
}

/// Counts an occupied Metal slot as a skipped acquisition. A failed
/// nextDrawable call means the driver timed out after admission.
func recordSurfaceMiss(_ missed: WindowMissed, meter: SurfaceMeter, skipOccludedFailure: Bool,
                       timeout: SurfaceTimeoutCause = .other) {
    if missed == .occluded && skipOccludedFailure || missed == .timeout && timeout == .slotBusy {
        _ = meter.skipped()
    } else {
        _ = meter.failed(missed.surfaceMissed)
    }
}

/// Acquires a drawable with device-loss, zero-size, occlusion, and bounded reconfigure retry guards
/// (`window/surface/pacing.rs::acquire_checked_with`, `#2971`).
public func acquireSurfaceCheckedWith<T>(
    gpuLost: Bool,
    width: UInt32,
    height: UInt32,
    configured: Bool,
    reconfigures: UInt32,
    meter: SurfaceMeter,
    occluded: Bool,
    skipOccludedFailure: Bool = false,
    classifyTimeout: () -> SurfaceTimeoutCause = { .other },
    onTimeout: (SurfaceTimeoutCause) -> Void = { _ in },
    getTexture: () -> Result<T, WindowMissed>,
    reconfigure: () -> Result<Void, SurfaceConfigureError>
) -> Result<T, WindowMissed> {
    if gpuLost || !configured {
        _ = meter.failed(.unconfigured)
        return .failure(.unconfigured)
    }
    // A zero-sized surface cannot produce a swap-chain drawable; skip before calling the GPU
    // backend so minimize / transient 0x0 never escalates into validation or device-loss retries.
    if width == 0 || height == 0 {
        _ = meter.failed(.occluded)
        return .failure(.occluded)
    }
    if occluded {
        _ = meter.skipped()
        return .failure(.occluded)
    }
    var remaining = reconfigures
    while true {
        let status = getTexture()
        if case .failure(let missed) = status {
            let cause: SurfaceTimeoutCause = missed == .timeout ? classifyTimeout() : .other
            if missed == .timeout { onTimeout(cause) }
            recordSurfaceMiss(missed, meter: meter, skipOccludedFailure: skipOccludedFailure, timeout: cause)
        }
        switch status {
        case .success(let texture):
            if remaining < reconfigures { LiveFrameLog.current?.reconfigured() }
            return .success(texture)
        case .failure(.outdated) where remaining > 0:
            if case .failure = reconfigure() {
                return .failure(.unconfigured)
            }
            meter.configured()
            remaining -= 1
        case .failure(.outdated):
            if case .failure = reconfigure() {
                return .failure(.unconfigured)
            }
            meter.configured()
            return .failure(.outdated)
        case .failure(let other):
            return .failure(other)
        }
    }
}
