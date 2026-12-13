import Foundation
import RuneRef

// =============================================================================
// Win32 Window & Service State Machines:
// OLE Drop Session, Modal Size-Move Tick, Synchronized Drag Resize,
// DXGI Presentation Timestamps, Waitable Swap-Chain Slot, Video-Layer Visuals,
// Credential Manager, Power/Session Events, Drag Format Cache, Tray Helpers,
// and UIA Focus Reentrancy Machine
// (`platform/win32/{drop_target/session,dpi_drag}.rs`,
//  `window/win32/{modal_tick,resize_sync/machine,present_time,slot,video_layer}.rs`,
//  `credentials/windows.rs`, `power.rs`, `drag_out/windows.rs`,
//  `tray/win32.rs`, `a11y/windows.rs`)
// =============================================================================

// MARK: - Win32 OLE Drop Session (`platform/win32/drop_target/session.rs`)

public enum Win32DropSession {
    public static let effectNone: UInt32 = 0
    public static let effectCopy: UInt32 = 1
    public static let effectMove: UInt32 = 2
    public static let effectLink: UInt32 = 4

    public struct MoveKey: Sendable, Equatable {
        public var x: Float
        public var y: Float
        public var mods: Mods
        public var allowed: DragOperations

        public init(x: Float, y: Float, mods: Mods, allowed: DragOperations) {
            self.x = x
            self.y = y
            self.mods = mods
            self.allowed = allowed
        }
    }

    public struct Session<D: Sendable>: Sendable {
        public var attempt: AttemptToken
        public var helperActive: Bool
        public var data: D?
        public var files: Bool
        public var lastPt: (Int32, Int32)
        public var lastAllowed: UInt32
        public var lastEffect: UInt32
        public var lastPushed: MoveKey?
        public var feedback: DropFeedback?
        public var wroteDescription: Bool
        public var appliedDescription: DropDescription?
    }

    public enum SessionState<D: Sendable>: Sendable {
        case idle
        case active(Session<D>)
    }

    public struct EndedSession<D: Sendable>: Sendable {
        public var files: Bool
        public var helperActive: Bool
        public var data: D?
        public var feedback: DropFeedback?
        public var wroteDescription: Bool
    }

    public struct EnterInput<D: Sendable>: Sendable {
        public var attempt: AttemptToken
        public var data: D?
        public var files: Bool
        public var pt: (Int32, Int32)
        public var allowed: UInt32
        public var chosen: UInt32
        public var pushed: MoveKey?

        public init(
            attempt: AttemptToken,
            data: D? = nil,
            files: Bool,
            pt: (Int32, Int32),
            allowed: UInt32,
            chosen: UInt32,
            pushed: MoveKey? = nil
        ) {
            self.attempt = attempt
            self.data = data
            self.files = files
            self.pt = pt
            self.allowed = allowed
            self.chosen = chosen
            self.pushed = pushed
        }
    }

    public enum HelperEnterPost: Sendable, Equatable {
        case failed
        case activated
        case orphanedLeaveHelper
        case superseded
    }

    public struct OverPlan<D: Sendable>: Sendable {
        public var attempt: AttemptToken
        public var files: Bool
        public var chosen: UInt32
        public var helperActive: Bool
        public var data: D?
        public var desired: DropDescription?
        public var descChanged: Bool
    }

    public struct FeedbackPlan<D: Sendable>: Sendable {
        public var attempt: AttemptToken
        public var data: D?
        public var lastPt: (Int32, Int32)
        public var newEffect: UInt32
        public var desired: DropDescription?
        public var descChanged: Bool
    }

    public enum DescriptionPost: Sendable, Equatable {
        case applied
        case cleared
        case failed
        case staleUndo
        case staleIgnored
    }

    public static func effectBitsForOperation(_ op: DragOperation?, allowed: UInt32) -> UInt32 {
        guard let op else { return effectNone }
        var want = effectNone
        if op.contains(.copy) { want |= effectCopy }
        if op.contains(.move) { want |= effectMove }
        if op.contains(.link) { want |= effectLink }
        return want & allowed
    }

    public static func resolveEffectBits(
        hasFiles: Bool,
        allowed: UInt32,
        feedback: DropFeedback?
    ) -> UInt32 {
        guard hasFiles else { return effectNone }
        if let fb = feedback {
            return effectBitsForOperation(fb.resolvedOperation(.none), allowed: allowed)
        }
        return effectCopy & allowed
    }

    /// Monotonically fenced STA-reentrancy-safe OLE drag-session state machine.
    public struct SessionMachine<D: Sendable>: Sendable {
        private var seq = Seq()
        public private(set) var state: SessionState<D> = .idle

        public init() {}

        public mutating func beginEnter() -> (AttemptToken, EndedSession<D>?) {
            let attempt = seq.nextAttempt()
            let prior = takeActive()
            return (attempt, prior)
        }

        public mutating func commitEnter(_ input: EnterInput<D>) -> Bool {
            guard seq.currentAttempt == input.attempt else { return false }
            if case .active = state { return false }
            state = .active(Session(
                attempt: input.attempt,
                helperActive: false,
                data: input.data,
                files: input.files,
                lastPt: input.pt,
                lastAllowed: input.allowed,
                lastEffect: input.chosen,
                lastPushed: input.pushed,
                feedback: nil,
                wroteDescription: false,
                appliedDescription: nil
            ))
            return true
        }

        public mutating func finishHelperEnter(attempt: AttemptToken, ok: Bool) -> HelperEnterPost {
            guard ok else { return .failed }
            switch state {
            case .active(var s) where s.attempt == attempt:
                s.helperActive = true
                state = .active(s)
                return .activated
            case .idle:
                return .orphanedLeaveHelper
            case .active:
                return .superseded
            }
        }

        public mutating func beginOver(pt: (Int32, Int32), allowed: UInt32) -> OverPlan<D>? {
            guard case .active(var s) = state else { return nil }
            let chosen = Win32DropSession.resolveEffectBits(
                hasFiles: s.files,
                allowed: allowed,
                feedback: s.feedback
            )
            s.lastPt = pt
            s.lastAllowed = allowed
            s.lastEffect = chosen
            let desired: DropDescription? = s.files ? s.feedback?.description : nil
            let descChanged = (desired != s.appliedDescription) && (desired != nil || s.wroteDescription)
            state = .active(s)
            return OverPlan(
                attempt: s.attempt,
                files: s.files,
                chosen: chosen,
                helperActive: s.helperActive,
                data: s.data,
                desired: desired,
                descChanged: descChanged
            )
        }

        public mutating func setFeedback(_ feedback: DropFeedback?) -> FeedbackPlan<D>? {
            guard case .active(var s) = state else { return nil }
            s.feedback = feedback
            guard s.helperActive else {
                state = .active(s)
                return nil
            }
            let newEffect = Win32DropSession.resolveEffectBits(
                hasFiles: s.files,
                allowed: s.lastAllowed,
                feedback: s.feedback
            )
            let desired: DropDescription? = s.files ? s.feedback?.description : nil
            let descChanged = (desired != s.appliedDescription) && (desired != nil || s.wroteDescription)
            let effectChanged = (newEffect != s.lastEffect)
            if !descChanged && !effectChanged {
                state = .active(s)
                return nil
            }
            s.lastEffect = newEffect
            state = .active(s)
            return FeedbackPlan(
                attempt: s.attempt,
                data: s.data,
                lastPt: s.lastPt,
                newEffect: newEffect,
                desired: desired,
                descChanged: descChanged
            )
        }

        public mutating func finishDescription(
            attempt: AttemptToken,
            desired: DropDescription?,
            ok: Bool
        ) -> DescriptionPost {
            if case .active(var s) = state, s.attempt == attempt {
                if let desc = desired {
                    if ok {
                        s.wroteDescription = true
                        s.appliedDescription = desc
                        state = .active(s)
                        return .applied
                    }
                    return .failed
                } else {
                    s.wroteDescription = false
                    s.appliedDescription = nil
                    state = .active(s)
                    return .cleared
                }
            }
            return (ok && desired != nil) ? .staleUndo : .staleIgnored
        }

        public func helperOverTarget(attempt: AttemptToken) -> ((Int32, Int32), UInt32)? {
            if case .active(let s) = state, s.attempt == attempt, s.helperActive {
                return (s.lastPt, s.lastEffect)
            }
            return nil
        }

        public mutating func commitOverMove(attempt: AttemptToken, key: MoveKey) -> Bool {
            guard case .active(var s) = state, s.attempt == attempt, s.files else { return false }
            if s.lastPushed == key { return false }
            s.lastPushed = key
            state = .active(s)
            return true
        }

        public mutating func endSession() -> EndedSession<D>? {
            _ = seq.nextAttempt()
            return takeActive()
        }

        private mutating func takeActive() -> EndedSession<D>? {
            let prev = state
            state = .idle
            guard case .active(let s) = prev else { return nil }
            return EndedSession(
                files: s.files,
                helperActive: s.helperActive,
                data: s.data,
                feedback: s.feedback,
                wroteDescription: s.wroteDescription
            )
        }
    }
}

// MARK: - Win32 Modal Size-Move Loop Tick (`dpi_drag.rs`, `window/win32/modal_tick.rs`)

public enum Win32ModalTick {
    public static let modalTickIntervalMs: UInt32 = 8
    public static let modalTickMaxMs: UInt32 = 0x7FFF_FFFF
    private static let scheduledLateToleranceSeconds: Double = 0.002

    public enum ModalDemand: Sendable, Equatable {
        case idle
        case continuous
        case at(Double)
    }

    public enum TimerMode: Sendable, Equatable {
        case continuous
        case scheduled(deadline: Double, intervalMs: UInt32, armedUntil: Double)
    }

    public enum State: Sendable, Equatable {
        case outside(demand: ModalDemand)
        case inLoopIdle
        case inLoopArmed(mode: TimerMode)

        public static let initial: State = .outside(demand: .idle)

        public var inSizeMove: Bool {
            switch self {
            case .inLoopIdle, .inLoopArmed: return true
            case .outside: return false
            }
        }
    }

    public enum Event: Sendable, Equatable {
        case enterSizeMove(now: Double)
        case exitSizeMove
        case setDemand(demand: ModalDemand, now: Double)
        case timerTick(now: Double)
        case destroy
    }

    public enum Effect: Sendable, Equatable {
        case armTimer(intervalMs: UInt32)
        case disarmTimer
        case invalidate
    }

    public struct DemandInputs: Sendable, Equatable {
        public var drawable: Bool
        public var resizeSyncPriming: Bool
        public var activeMotion: Bool
        public var redrawPending: Bool
        public var nextDeadline: Double?

        public init(
            drawable: Bool = true,
            resizeSyncPriming: Bool = false,
            activeMotion: Bool = false,
            redrawPending: Bool = false,
            nextDeadline: Double? = nil
        ) {
            self.drawable = drawable
            self.resizeSyncPriming = resizeSyncPriming
            self.activeMotion = activeMotion
            self.redrawPending = redrawPending
            self.nextDeadline = nextDeadline
        }
    }

    public static func computeModalDemand(_ inputs: DemandInputs) -> ModalDemand {
        guard inputs.drawable else { return .idle }
        if inputs.resizeSyncPriming || inputs.activeMotion || inputs.redrawPending {
            return .continuous
        }
        if let deadline = inputs.nextDeadline {
            return .at(deadline)
        }
        return .idle
    }

    private static func scheduledIntervalMs(deadline: Double, now: Double) -> UInt32 {
        let remaining = max(deadline - now, 0.0)
        let ms = ceil(remaining * 1000.0)
        return UInt32(min(max(ms, Double(modalTickIntervalMs)), Double(modalTickMaxMs)))
    }

    private static func armForDemand(_ demand: ModalDemand, now: Double) -> (State, Effects<Effect>) {
        switch demand {
        case .idle:
            return (.inLoopIdle, .none)
        case .continuous:
            return (.inLoopArmed(mode: .continuous), .one(.armTimer(intervalMs: modalTickIntervalMs)))
        case .at(let deadline):
            let ms = scheduledIntervalMs(deadline: deadline, now: now)
            let armedUntil = now + Double(ms) / 1000.0
            return (
                .inLoopArmed(mode: .scheduled(deadline: deadline, intervalMs: ms, armedUntil: armedUntil)),
                .one(.armTimer(intervalMs: ms))
            )
        }
    }

    public static func step(state: inout State, event: Event) -> Effects<Effect> {
        switch (state, event) {
        case (.outside(let demand), .enterSizeMove(let now)):
            let (next, effects) = armForDemand(demand, now: now)
            state = next
            return effects
        case (.inLoopIdle, .enterSizeMove), (.inLoopArmed, .enterSizeMove):
            return .none

        case (.outside, .setDemand(let demand, _)):
            state = .outside(demand: demand)
            return .none
        case (.inLoopIdle, .setDemand(let demand, let now)):
            let (next, effects) = armForDemand(demand, now: now)
            state = next
            return effects
        case (.inLoopArmed(let mode), .setDemand(let demand, let now)):
            switch (mode, demand) {
            case (_, .idle):
                state = .inLoopIdle
                return .one(.disarmTimer)
            case (.continuous, .continuous):
                return .none
            case (.scheduled, .continuous):
                state = .inLoopArmed(mode: .continuous)
                return .one(.armTimer(intervalMs: modalTickIntervalMs))
            case (.continuous, .at(let deadline)):
                let (next, effects) = armForDemand(.at(deadline), now: now)
                state = next
                return effects
            case (.scheduled(_, let oldInterval, let armedUntil), .at(let newDeadline)):
                let newInterval = scheduledIntervalMs(deadline: newDeadline, now: now)
                let targetFire = now + Double(newInterval) / 1000.0
                let onTime = armedUntil <= targetFire + scheduledLateToleranceSeconds
                let notTooEarly = armedUntil + scheduledLateToleranceSeconds >= newDeadline
                if onTime && notTooEarly {
                    state = .inLoopArmed(mode: .scheduled(
                        deadline: newDeadline,
                        intervalMs: oldInterval,
                        armedUntil: armedUntil
                    ))
                    return .none
                } else {
                    state = .inLoopArmed(mode: .scheduled(
                        deadline: newDeadline,
                        intervalMs: newInterval,
                        armedUntil: targetFire
                    ))
                    return .one(.armTimer(intervalMs: newInterval))
                }
            }

        case (.inLoopArmed(let mode), .timerTick(let now)):
            if case .scheduled(let deadline, let intervalMs, _) = mode {
                state = .inLoopArmed(mode: .scheduled(
                    deadline: deadline,
                    intervalMs: intervalMs,
                    armedUntil: now + Double(intervalMs) / 1000.0
                ))
            }
            return .one(.invalidate)

        case (.outside, .timerTick), (.inLoopIdle, .timerTick):
            return .one(.disarmTimer)

        case (.outside, .exitSizeMove):
            return .none
        case (.inLoopIdle, .exitSizeMove):
            state = .outside(demand: .idle)
            return .none
        case (.inLoopArmed(let mode), .exitSizeMove):
            let demand: ModalDemand
            switch mode {
            case .continuous: demand = .continuous
            case .scheduled(let deadline, _, _): demand = .at(deadline)
            }
            state = .outside(demand: demand)
            return .one(.disarmTimer)

        case (.inLoopArmed, .destroy):
            state = .outside(demand: .idle)
            return .one(.disarmTimer)
        case (.outside, .destroy), (.inLoopIdle, .destroy):
            state = .outside(demand: .idle)
            return .none
        }
    }
}

// MARK: - Win32 Synchronized Drag Resize (`window/win32/resize_sync/machine.rs`)

public enum Win32ResizeSync {
    public static let leavingTimeout: TimeInterval = 0.500
    public static let detachDwmFrames: UInt64 = 2

    public enum DcompPhase: Sendable, Equatable {
        case priming(presentedAt: UInt64)
        case detached
    }

    public struct Eligibility: Sendable, Equatable {
        public var optIn: Bool
        public var opaque: Bool
        public var overlay: Bool
        public var dxgiFromVisual: Bool
        public var handedOver: Bool
        public var d3d12Live: Bool
        public var hardwareAdapter: Bool
        public var supportedFormat: Bool

        public init(
            optIn: Bool = false,
            opaque: Bool = true,
            overlay: Bool = false,
            dxgiFromVisual: Bool = true,
            handedOver: Bool = true,
            d3d12Live: Bool = true,
            hardwareAdapter: Bool = true,
            supportedFormat: Bool = true
        ) {
            self.optIn = optIn
            self.opaque = opaque
            self.overlay = overlay
            self.dxgiFromVisual = dxgiFromVisual
            self.handedOver = handedOver
            self.d3d12Live = d3d12Live
            self.hardwareAdapter = hardwareAdapter
            self.supportedFormat = supportedFormat
        }

        public var allowed: Bool {
            optIn && opaque && !overlay && dxgiFromVisual && handedOver
                && d3d12Live && hardwareAdapter && supportedFormat
        }
    }

    public enum State: Sendable, Equatable {
        case idle
        case entering
        case dragging(width: UInt32, height: UInt32, dcomp: DcompPhase)
        case leaving(attempt: AttemptToken, deadline: Double)

        public var isDragging: Bool {
            if case .dragging = self { return true }
            return false
        }

        public var isPriming: Bool {
            if case .dragging(_, _, .priming) = self { return true }
            return false
        }

        public var isLeaving: Bool {
            if case .leaving = self { return true }
            return false
        }

        public var deadline: Double? {
            if case .leaving(_, let deadline) = self { return deadline }
            return nil
        }

        public var leavingAttempt: AttemptToken? {
            if case .leaving(let attempt, _) = self { return attempt }
            return nil
        }
    }

    public enum Event: Sendable, Equatable {
        case enterSizeMove(eligibility: Eligibility)
        /// Prepare the first copy-model frame before the first size change.
        case preprimeResize(width: UInt32, height: UInt32, eligibility: Eligibility)
        case resize(width: UInt32, height: UInt32, eligibility: Eligibility)
        case dragStarted(width: UInt32, height: UInt32, dwmFrame: UInt64)
        case dragFramePresented(dwmFrame: UInt64?)
        case dragFailed
        case redraw
        case exitSizeMove(now: Double)
        case exitFrameCompleted
        case timerDue(attempt: AttemptToken, now: Double)
        case handover
        case deviceLost
        case hide
        case destroy
    }

    public enum Effect: Sendable, Equatable {
        case beginDrag(width: UInt32, height: UInt32)
        case renderDragFrame(width: UInt32, height: UInt32)
        case detachDcomp
        case requestExitFrame
        case wakeAt(Double)
        case attachDcomp
        case releaseDragResources
    }

    public static func step(seq: inout Seq, state: inout State, event: Event) -> Effects<Effect> {
        switch (state, event) {
        case (.idle, .preprimeResize(let w, let h, let elig)),
             (.entering, .preprimeResize(let w, let h, let elig)),
             (.leaving, .preprimeResize(let w, let h, let elig)):
            var effects: Effects<Effect> = state.isLeaving ? .two(.attachDcomp, .releaseDragResources) : .none
            state = elig.allowed ? .entering : .idle
            if elig.allowed && w > 0 && h > 0 { effects.push(.beginDrag(width: w, height: h)) }
            return effects
        case (.idle, .enterSizeMove(let elig)):
            if elig.allowed { state = .entering }
            return .none
        case (.idle, _):
            return .none

        case (.entering, .resize(let w, let h, let elig)):
            if !elig.allowed || w == 0 || h == 0 {
                state = .idle
                return .none
            }
            return .one(.beginDrag(width: w, height: h))
        case (.entering, .dragStarted(let w, let h, let dwmFrame)):
            state = .dragging(width: w, height: h, dcomp: .priming(presentedAt: dwmFrame))
            return .none
        case (.entering, .dragFailed):
            state = .idle
            return .two(.attachDcomp, .releaseDragResources)
        case (.entering, .exitSizeMove), (.entering, .handover), (.entering, .hide),
             (.entering, .destroy), (.entering, .deviceLost):
            state = .idle
            return .none
        case (.entering, _):
            return .none

        case (.dragging(_, _, let dcomp), .resize(let w, let h, let elig)):
            if !elig.allowed || w == 0 || h == 0 {
                state = .idle
                return .two(.attachDcomp, .releaseDragResources)
            }
            state = .dragging(width: w, height: h, dcomp: dcomp)
            return .one(.renderDragFrame(width: w, height: h))
        case (.dragging(let w, let h, _), .redraw):
            return .one(.renderDragFrame(width: w, height: h))
        case (.dragging(let w, let h, .priming(let presentedAt)), .dragFramePresented(let dwmFrame)):
            guard let nowFrame = dwmFrame else {
                state = .idle
                return .two(.attachDcomp, .releaseDragResources)
            }
            if nowFrame < presentedAt {
                state = .dragging(width: w, height: h, dcomp: .priming(presentedAt: nowFrame))
                return .none
            }
            if nowFrame - presentedAt >= detachDwmFrames {
                state = .dragging(width: w, height: h, dcomp: .detached)
                return .one(.detachDcomp)
            }
            return .none
        case (.dragging, .exitSizeMove(let now)):
            let attempt = seq.nextAttempt()
            let deadline = now + leavingTimeout
            state = .leaving(attempt: attempt, deadline: deadline)
            return .two(.requestExitFrame, .wakeAt(deadline))
        case (.dragging, .dragFailed), (.dragging, .handover), (.dragging, .hide), (.dragging, .deviceLost):
            state = .idle
            return .two(.attachDcomp, .releaseDragResources)
        case (.dragging, .destroy):
            state = .idle
            return .one(.releaseDragResources)
        case (.dragging, _):
            return .none

        case (.leaving, .exitFrameCompleted):
            state = .idle
            return .two(.attachDcomp, .releaseDragResources)
        case (.leaving(let attempt, let deadline), .timerDue(let a, let now)):
            if a == attempt && now >= deadline {
                state = .idle
                return .two(.attachDcomp, .releaseDragResources)
            }
            return .none
        case (.leaving, .enterSizeMove(let elig)):
            state = elig.allowed ? .entering : .idle
            return .two(.attachDcomp, .releaseDragResources)
        case (.leaving, .handover), (.leaving, .hide), (.leaving, .deviceLost):
            state = .idle
            return .two(.attachDcomp, .releaseDragResources)
        case (.leaving, .destroy):
            state = .idle
            return .one(.releaseDragResources)
        case (.leaving, _):
            return .none
        }
    }

    /// Computes `(destValid, srcValid)` for `WM_NCCALCSIZE` `WVR_VALIDRECTS`.
    public static func validRects(
        newClient: [Int32],
        oldClient: [Int32]
    ) -> ([Int32], [Int32]) {
        guard newClient.count == 4, oldClient.count == 4 else {
            return ([0, 0, 0, 0], [0, 0, 0, 0])
        }
        let empty = [newClient[0], newClient[1], newClient[0], newClient[1]]
        if newClient[2] <= newClient[0] || newClient[3] <= newClient[1]
            || oldClient[2] <= oldClient[0] || oldClient[3] <= oldClient[1] {
            return (empty, empty)
        }
        let left = max(newClient[0], oldClient[0])
        let top = max(newClient[1], oldClient[1])
        let right = min(newClient[2], oldClient[2])
        let bottom = min(newClient[3], oldClient[3])
        if left < right && top < bottom {
            let overlap = [left, top, right, bottom]
            return (overlap, overlap)
        }
        return (empty, empty)
    }
}

// MARK: - Win32 DXGI Presentation Timestamps (`window/win32/present_time.rs`)

public protocol Win32DxgiStatsSeam {
    func lastPresentCount() -> UInt32?
    func frameStatistics() -> Win32PresentTime.StatsRead
    func qpcClock() -> (qpcNow: Int64, qpcFreq: Int64)?
}

public enum Win32PresentTime {
    public static let maxClockSkewSeconds: Double = 60.0
    public static let maxCountWindow: UInt32 = 1024
    public static let minPollIntervalSeconds: Double = 0.004
    public static let maxPollIntervalSeconds: Double = 0.008
    public static let settleTimeoutSeconds: Double = 0.150

    public struct RawDxgiStats: Sendable, Equatable {
        public var presentCount: UInt32
        public var syncQpcTime: Int64

        public init(presentCount: UInt32, syncQpcTime: Int64) {
            self.presentCount = presentCount
            self.syncQpcTime = syncQpcTime
        }
    }

    public enum StatsRead: Sendable, Equatable {
        case sample(RawDxgiStats)
        case pending
        case unsupported
    }

    public enum PollAction: Sendable, Equatable {
        case keepWaiting
        case completed
        case stopWaiting
    }

    /// Converts DXGI `SyncQPCTime` to monotonic seconds via paired `(now, qpcNow, qpcFreq)`.
    public static func qpcToInstant(
        now: Double,
        qpcNow: Int64,
        qpcFreq: Int64,
        syncQpc: Int64
    ) -> Double? {
        guard qpcFreq > 0, qpcNow > 0, syncQpc > 0 else { return nil }
        let deltaTicks = Double(syncQpc) - Double(qpcNow)
        let deltaSeconds = deltaTicks / Double(qpcFreq)
        guard deltaSeconds.isFinite, abs(deltaSeconds) <= maxClockSkewSeconds else { return nil }
        let result = now + deltaSeconds
        return result >= 0 ? result : nil
    }

    /// Half a display refresh clamped to `4...8 ms`.
    public static func pollInterval(refreshHz: Double?) -> Double {
        guard let hz = refreshHz, hz.isFinite, hz > 0 else { return maxPollIntervalSeconds }
        let halfPeriod = 0.5 / hz
        return min(max(halfPeriod, minPollIntervalSeconds), maxPollIntervalSeconds)
    }

    public struct DxgiPresentTracker: Sendable, Equatable {
        private enum State: Sendable, Equatable {
            case idle
            case waiting(lastSubmitted: Double, nextPoll: Double)
            case unsupported
        }

        private var state: State = .idle
        private var lastPresentRaw: (UInt32, UInt64)?
        private var lastStatsCount: UInt64?

        public init() {}

        public static func == (lhs: DxgiPresentTracker, rhs: DxgiPresentTracker) -> Bool {
            lhs.state == rhs.state
                && lhs.lastPresentRaw?.0 == rhs.lastPresentRaw?.0
                && lhs.lastPresentRaw?.1 == rhs.lastPresentRaw?.1
                && lhs.lastStatsCount == rhs.lastStatsCount
        }

        public var isUnsupported: Bool { state == .unsupported }

        public var nextDeadline: Double? {
            if case .waiting(_, let nextPoll) = state { return nextPoll }
            return nil
        }

        public mutating func clearWaiting() {
            if case .waiting = state { state = .idle }
        }

        public mutating func reset() {
            state = .idle
            lastPresentRaw = nil
            lastStatsCount = nil
        }

        public mutating func recordPresentWith<S: Win32DxgiStatsSeam>(
            seam: S,
            now: Double,
            refreshHz: Double?
        ) -> UInt64? {
            if state == .unsupported { return nil }
            guard let raw = seam.lastPresentCount() else { return nil }
            let unwrapped: UInt64
            if let (prevRaw, prevU64) = lastPresentRaw {
                let delta = raw &- prevRaw
                if delta == 0 || delta > maxCountWindow { return nil }
                unwrapped = prevU64 + UInt64(delta)
            } else {
                if raw == 0 { return nil }
                unwrapped = UInt64(raw)
            }
            lastPresentRaw = (raw, unwrapped)
            state = .waiting(
                lastSubmitted: now,
                nextPoll: now + Win32PresentTime.pollInterval(refreshHz: refreshHz)
            )
            return unwrapped
        }

        public mutating func pollWith<S: Win32DxgiStatsSeam>(
            seam: S,
            now: Double,
            refreshHz: Double?,
            pending: [UInt64],
            out: inout [(UInt64, Double?)]
        ) -> PollAction {
            if pending.isEmpty {
                if case .waiting = state { state = .idle }
                return .keepWaiting
            }
            if state == .unsupported { return .stopWaiting }

            switch seam.frameStatistics() {
            case .unsupported:
                state = .unsupported
                return .stopWaiting
            case .sample(let stats):
                if let statsU64 = unwrapStatsCount(stats),
                   (lastStatsCount == nil || statsU64 >= lastStatsCount!),
                   pending.contains(where: { $0 <= statsU64 }) {
                    let presentedAt: Double? = seam.qpcClock().flatMap { (qpcNow, qpcFreq) in
                        Win32PresentTime.qpcToInstant(
                            now: now,
                            qpcNow: qpcNow,
                            qpcFreq: qpcFreq,
                            syncQpc: stats.syncQpcTime
                        )
                    }
                    var allResolved = true
                    for p in pending {
                        if p == statsU64 {
                            out.append((p, presentedAt))
                        } else if p < statsU64 {
                            out.append((p, nil))
                        } else {
                            allResolved = false
                        }
                    }
                    lastStatsCount = statsU64
                    if allResolved {
                        state = .idle
                    } else if case .waiting(let lastSubmitted, _) = state {
                        let interval = Win32PresentTime.pollInterval(refreshHz: refreshHz)
                        state = .waiting(
                            lastSubmitted: lastSubmitted,
                            nextPoll: min(now + interval, lastSubmitted + settleTimeoutSeconds)
                        )
                    }
                    return .completed
                }
            case .pending:
                break
            }

            if case .waiting(let lastSubmitted, let nextPoll) = state {
                let expire = lastSubmitted + settleTimeoutSeconds
                if now >= expire {
                    state = .idle
                    return .stopWaiting
                }
                if now >= nextPoll {
                    state = .waiting(
                        lastSubmitted: lastSubmitted,
                        nextPoll: min(now + Win32PresentTime.pollInterval(refreshHz: refreshHz), expire)
                    )
                }
            }
            return .keepWaiting
        }

        private func unwrapStatsCount(_ stats: RawDxgiStats) -> UInt64? {
            guard stats.syncQpcTime > 0, let (lastRaw, lastU64) = lastPresentRaw else { return nil }
            if stats.presentCount == 0 && lastU64 <= UInt64(UInt32.max) { return nil }
            let signedDiff = Int32(bitPattern: stats.presentCount &- lastRaw)
            if signedDiff <= 0 {
                let behind = signedDiff == Int32.min ? UInt32.max : UInt32(-signedDiff)
                guard behind <= maxCountWindow, lastU64 >= UInt64(behind) else { return nil }
                return lastU64 - UInt64(behind)
            } else {
                let ahead = UInt32(signedDiff)
                guard ahead <= maxCountWindow else { return nil }
                return lastU64 + UInt64(ahead)
            }
        }
    }
}

// MARK: - Win32 Waitable Swap-Chain Slot (`window/win32/slot.rs`)

public protocol Win32WaitableSeam {
    mutating func pollSignalled() -> Bool
    mutating func registerWait() -> Bool
}

public enum Win32SwapChainSlot {
    public static let giveUpMs: UInt32 = 100
    public static let maxDrain: Int = 64

    public enum State: Sendable, Equatable {
        case free
        case owed
        case waiting
    }

    public enum Take: Sendable, Equatable {
        case draw
        case later
    }

    public struct SlotMachine: Sendable, Equatable {
        public private(set) var state: State = .free

        public init() {}

        public var isWaiting: Bool { state == .waiting }

        public mutating func take<S: Win32WaitableSeam>(
            hasWaitable: Bool,
            seam: inout S
        ) -> Take {
            switch state {
            case .free:
                return .draw
            case .waiting:
                if hasWaitable {
                    return .later
                } else {
                    state = .free
                    return .draw
                }
            case .owed:
                guard hasWaitable else {
                    state = .free
                    return .draw
                }
                if seam.pollSignalled() {
                    for _ in 0..<maxDrain {
                        if !seam.pollSignalled() { break }
                    }
                    state = .free
                    return .draw
                }
                if seam.registerWait() {
                    state = .waiting
                    return .later
                } else {
                    state = .free
                    return .draw
                }
            }
        }

        public mutating func cameBack() {
            if state == .waiting { state = .free }
        }

        public mutating func presented() {
            state = .owed
        }

        /// Successful in-place `ResizeBuffers` keeps the waitable semaphore and state; failure resets.
        public mutating func reconfigured(ok: Bool) {
            if !ok { reset() }
        }

        public mutating func reset() {
            state = .free
        }
    }
}

// MARK: - Win32 DirectComposition Video-Layer Visual Helpers (`window/win32/video_layer.rs`)

public enum Win32VideoLayerVisual {
    public struct LayerSurface: Sendable, Equatable {
        public var handle: UInt
        public var id: UInt64

        public init(handle: UInt, id: UInt64) {
            self.handle = handle
            self.id = id
        }
    }

    public enum Phase: Sendable, Equatable {
        case drawn
        case layered
    }

    /// Returns/rebuilds the DirectComposition visual keyed by monotonic `surface.id` (never recycled HANDLE).
    public static func visualFor<V>(
        kept: inout (visual: V, id: UInt64)?,
        surface: LayerSurface,
        make: (UInt) -> V?,
        remove: (V) -> Void
    ) -> V? {
        if kept == nil || kept!.id != surface.id {
            if let old = kept {
                kept = nil
                remove(old.visual)
            }
            guard let created = make(surface.handle) else { return nil }
            kept = (created, surface.id)
        }
        return kept?.visual
    }

    /// Immediately removes any retained DirectComposition visual when the clip transitions to `.drawn`.
    @discardableResult
    public static func retireDrawnVisual<V>(
        phase: Phase,
        kept: inout (visual: V, id: UInt64)?,
        remove: (V) -> Void
    ) -> Bool {
        if phase == .drawn, let old = kept {
            kept = nil
            remove(old.visual)
            return true
        }
        return false
    }
}

// MARK: - Win32 Credential Manager (`credentials/windows.rs`)

public enum Win32Credentials {
    public static let maxCredentialBlobSize: Int = 2560
    public static let maxGenericTargetNameLength: Int = 32_767
    public static let maxUsernameLength: Int = 513
    public static let errorAccessDenied: UInt32 = 5
    public static let errorNotFound: UInt32 = 1168

    /// The UTF-8 length separates embedded delimiters. The BLAKE3 suffix distinguishes
    /// differently cased names even under Credential Manager's case-insensitive lookup.
    public static func accountTargetName(service: String, account: String) -> String {
        var input = Array("rune:credentials:account:v1\0".utf8)
        for field in [service, account] {
            withUnsafeBytes(of: UInt64(field.utf8.count).littleEndian) { input.append(contentsOf: $0) }
            input.append(contentsOf: field.utf8)
        }
        let tag = Blake3.hashHex(input).prefix(32)
        return "rune:acct:\(service.utf8.count):\(service):\(account)#\(tag)"
    }

    /// Encodes `s` as NUL-terminated UTF-16 verifying the length fits in `maxUnitsWithNul`.
    public static func encodeWide(_ s: String, maxUnitsWithNul: Int) throws(CredentialError) -> [UInt16] {
        guard maxUnitsWithNul > 0 else { throw .invalid }
        var wide = [UInt16]()
        wide.reserveCapacity(min(s.utf8.prefix(maxUnitsWithNul).count, maxUnitsWithNul - 1) + 1)
        for unit in s.utf16 {
            guard wide.count < maxUnitsWithNul - 1 else { throw .invalid }
            wide.append(unit)
        }
        wide.append(0)
        return wide
    }

    public static func errorFromCode(call: String, code: UInt32) -> CredentialError {
        if code == errorAccessDenied { return .denied }
        return .failed("\(call) failed (\(code))")
    }

    static func deleteResult(fromError code: UInt32) throws(CredentialError) -> Bool {
        if code == errorNotFound { return false }
        throw errorFromCode(call: "CredDeleteW", code: code)
    }

    /// Validates credential inputs against Windows Credential Manager limits.
    public static func validateWrite(service: String, account: String, secretCount: Int) throws(CredentialError) {
        if service.isEmpty { throw .empty }
        if secretCount > maxCredentialBlobSize { throw .invalid }
        _ = try encodeWide(service, maxUnitsWithNul: maxGenericTargetNameLength)
        _ = try encodeWide(account, maxUnitsWithNul: maxUsernameLength)
    }

    /// Zeroes a secret byte buffer in place before release.
    public static func zeroize(_ buffer: inout [UInt8]) {
        LinuxSecretService.zeroize(&buffer)
    }
}

// MARK: - Win32 Power & Session Lock Events (`power.rs`, `power/win32.rs`)

public enum Win32PowerEvents {
    public static let pbtApmSuspend: UInt = 0x0004
    public static let pbtApmResumeSuspend: UInt = 0x0007
    public static let pbtApmResumeAutomatic: UInt = 0x0012
    public static let wtsSessionLock: UInt = 0x0007
    public static let wtsSessionUnlock: UInt = 0x0008

    public enum WinWakeState: Sendable, Equatable {
        case awake
        case sleeping
        case darkAwake
        case userWoke
    }

    /// Maps `WM_POWERBROADCAST` `wParam` with interactive vs dark-wake deduplication.
    public static func stepWinPower(
        state: inout WinWakeState,
        wparam: UInt,
        isResumeAutomatic: () -> Bool
    ) -> PowerEvent? {
        switch wparam {
        case pbtApmSuspend:
            state = .sleeping
            return .willSleep
        case pbtApmResumeAutomatic:
            let automatic = isResumeAutomatic()
            state = automatic ? .darkAwake : .userWoke
            return .didWake(user: !automatic)
        case pbtApmResumeSuspend:
            switch state {
            case .userWoke:
                state = .awake
                return nil
            case .awake, .sleeping, .darkAwake:
                state = .awake
                return .didWake(user: true)
            }
        default:
            return nil
        }
    }

    public static func mapWinSessionChange(wparam: UInt) -> PowerEvent? {
        switch wparam {
        case wtsSessionLock: return .screenLocked
        case wtsSessionUnlock: return .screenUnlocked
        default: return nil
        }
    }
}

// MARK: - Win32 Drag Format Cache & Tray Helpers (`drag_out/windows.rs`, `tray/win32.rs`)

public struct Win32DragFormatCache: Sendable, Equatable {
    public static let maxCustomFormats: Int = 256

    private var byName: [String: UInt16] = [:]

    public init() {}

    public var count: Int { byName.count }

    /// Case-insensitively caches custom clipboard formats up to `maxCustomFormats`.
    public mutating func getOrRegister(
        mime: String,
        register: (String) -> UInt16
    ) -> UInt16? {
        let key = mime.lowercased()
        if let id = byName[key] { return id }
        if byName.count >= Self.maxCustomFormats { return nil }
        let id = register(mime)
        guard id != 0 else { return nil }
        byName[key] = id
        return id
    }
}

public enum Win32TrayHelpers {
    public static let mfString: UInt32 = 0x0000_0000
    public static let mfGrayed: UInt32 = 0x0000_0001
    public static let mfUnchecked: UInt32 = 0x0000_0000
    public static let mfChecked: UInt32 = 0x0000_0008

    /// Converts Win32 `RECT` `[left, top, right, bottom]` into `[x, y, width, height]` if positive.
    public static func rectToXYWH(left: Int32, top: Int32, right: Int32, bottom: Int32) -> [Int32]? {
        let (w, ow) = right.subtractingReportingOverflow(left)
        let (h, oh) = bottom.subtractingReportingOverflow(top)
        guard !ow, !oh, w > 0, h > 0 else { return nil }
        return [left, top, w, h]
    }

    public static func menuItemFlags(enabled: Bool, checked: Bool?) -> UInt32 {
        var flags = mfString
        if !enabled { flags |= mfGrayed }
        if let isChecked = checked {
            flags |= isChecked ? mfChecked : mfUnchecked
        }
        return flags
    }

    /// 1-bit monochrome AND mask row stride for `CreateIconIndirect` (padded to 16-bit WORD boundary).
    public static func andMaskRowStride(width: Int) -> Int {
        guard width > 0 else { return 0 }
        let bytes = (width + 7) / 8
        return (bytes + 1) & ~1
    }

    /// Builds a 1-bit all-zero (opaque/alpha-driven) AND mask with WORD-aligned rows.
    public static func buildTransparentAndMask(width: Int, height: Int) -> [UInt8] {
        guard width > 0, height > 0 else { return [] }
        return [UInt8](repeating: 0, count: andMaskRowStride(width: width) * height)
    }
}

// MARK: - Win32 UIA Focus Reconciliation Machine (`a11y/windows.rs`)

public enum Win32UiaFocus {
    public static let wmSetFocus: UInt32 = 0x0007
    public static let wmKillFocus: UInt32 = 0x0008
    public static let wmActivate: UInt32 = 0x0006
    public static let wmActivateApp: UInt32 = 0x001C
    public static let waInactive: UInt32 = 0

    public struct NativeFocus: Sendable, Equatable {
        public var foreground: Bool
        public var threadFocus: Bool

        public init(foreground: Bool, threadFocus: Bool) {
            self.foreground = foreground
            self.threadFocus = threadFocus
        }

        public static func fromHandles(hwnd: Int, foreground: Int, focus: Int) -> NativeFocus {
            NativeFocus(
                foreground: hwnd != 0 && foreground == hwnd,
                threadFocus: hwnd != 0 && focus == hwnd
            )
        }

        public var isFocused: Bool { foreground && threadFocus }
    }

    public enum HostFocus: Sendable, Equatable {
        case unfocused
        case focused

        public static func fromNative(_ native: NativeFocus) -> HostFocus {
            native.isFocused ? .focused : .unfocused
        }

        public var isFocused: Bool { self == .focused }
    }

    public enum FocusEvent: Sendable, Equatable {
        case setFocus(NativeFocus)
        case killFocus
        case activateApp(NativeFocus)
        case deactivateApp
        case activate(NativeFocus)
        case deactivate
        case reconcile(NativeFocus)
    }

    public enum FocusEffect: Sendable, Equatable {
        case updateAdapter(Bool)
    }

    public static func step(state: inout HostFocus, event: FocusEvent) -> Effects<FocusEffect> {
        let next: HostFocus
        switch event {
        case .killFocus, .deactivateApp, .deactivate:
            next = .unfocused
        case .setFocus(let native), .activateApp(let native),
             .activate(let native), .reconcile(let native):
            next = .fromNative(native)
        }
        if state == next { return .none }
        state = next
        return .one(.updateAdapter(next.isFocused))
    }

    public static func focusEventForMessage(
        message: UInt32,
        wparam: UInt,
        sample: () -> NativeFocus
    ) -> FocusEvent? {
        switch message {
        case wmSetFocus:
            return .setFocus(sample())
        case wmKillFocus:
            return .killFocus
        case wmActivateApp:
            return wparam != 0 ? .activateApp(sample()) : .deactivateApp
        case wmActivate:
            let low = UInt32(wparam & 0xFFFF)
            let minimized = ((wparam >> 16) & 0xFFFF) != 0
            let active = (low != waInactive) && !minimized
            return active ? .activate(sample()) : .deactivate
        default:
            return nil
        }
    }

    /// Handles re-entrant Win32 focus/activation messages (matching upstream `Rc<SharedState>` /
    /// `RefCell<State>`) by keeping `busy == true` across adapter mutation so any nested focus
    /// message flags `reconcilePending` and drains via live state reconciliation once the borrow ends.
    public final class ReentrantController: @unchecked Sendable {
        private let lock = NSLock()
        private var _focus: HostFocus
        private var _busy: Bool = false
        private var _reconcilePending: Bool = false

        public var focus: HostFocus { lock.withLock { _focus } }
        public var busy: Bool { lock.withLock { _busy } }
        public var reconcilePending: Bool { lock.withLock { _reconcilePending } }

        public init(initial: NativeFocus) {
            self._focus = .fromNative(initial)
        }

        public func apply(
            event: FocusEvent,
            sample: () -> NativeFocus,
            onUpdate: (Bool) -> Void
        ) {
            let entered: Bool = lock.withLock {
                if _busy {
                    _reconcilePending = true
                    return false
                }
                _busy = true
                return true
            }
            guard entered else { return }
            let effects = lock.withLock { Win32UiaFocus.step(state: &_focus, event: event) }
            // Keep `busy == true` during adapter mutation so synchronous nested focus messages
            // observe the active borrow, record `reconcilePending = true`, and avoid re-entering.
            for eff in effects {
                if case .updateAdapter(let focused) = eff {
                    onUpdate(focused)
                }
            }
            lock.withLock { _busy = false }
            flushPending(sample: sample, onUpdate: onUpdate)
        }

        /// Executes `body` while holding the adapter borrow (`busy == true`, matching upstream
        /// `update_with` / `adapter.update_if_active`). Any nested `apply(...)` during `body`
        /// marks `reconcilePending = true` and is reconciled once `body` completes.
        @discardableResult
        public func withBusyAdapter(
            sample: () -> NativeFocus,
            onUpdate: (Bool) -> Void,
            body: () -> Void
        ) -> Bool {
            let entered: Bool = lock.withLock {
                if _busy {
                    _reconcilePending = true
                    return false
                }
                _busy = true
                return true
            }
            guard entered else { return false }
            body()
            lock.withLock { _busy = false }
            flushPending(sample: sample, onUpdate: onUpdate)
            return true
        }

        public func flushPending(
            sample: () -> NativeFocus,
            onUpdate: (Bool) -> Void
        ) {
            while true {
                let pending: Bool = lock.withLock {
                    guard _reconcilePending else { return false }
                    _reconcilePending = false
                    return true
                }
                guard pending else { return }
                let native = sample()
                let entered: Bool = lock.withLock {
                    if _busy {
                        _reconcilePending = true
                        return false
                    }
                    _busy = true
                    return true
                }
                guard entered else { return }
                let effects = lock.withLock {
                    Win32UiaFocus.step(state: &_focus, event: .reconcile(native))
                }
                for eff in effects {
                    if case .updateAdapter(let focused) = eff {
                        onUpdate(focused)
                    }
                }
                lock.withLock { _busy = false }
            }
        }
    }
}

// MARK: - Win32 DirectComposition Handover & Teardown (`platform/win32/dcomp_handover.rs`, `window/host/create/gpu.rs`, #2957, #2970)

/// DirectComposition handover target decision and teardown helpers (`#2957`, `#2970`).
public enum Win32DcompHandover {
    /// Whether `Host::create_gpu` creates a Rune-owned DirectComposition `Handover` on Windows
    /// and which of the HWND's two target slots (`topmost = false` or `topmost = true`) it claims.
    public enum Plan: Sendable, Equatable {
        /// Let the GPU surface attach directly to the HWND.
        case none
        /// Create a Rune-owned DirectComposition `Handover` in the requested `topmost` target slot.
        case create(topmost: Bool)
    }

    /// Pure DirectComposition handover target decision (`window/host/create/gpu.rs::dcomp_handover_plan`, #2970).
    ///
    /// Transparent windows with `WindowsWindowOptions.compositionTopmost == true` claim the
    /// `topmost = true` slot so callers own `topmost = false` exclusively; opaque windows ignore
    /// `compositionTopmost`. Non-`dxgiFromVisual` swap chains never create a `Handover`.
    public static func plan(
        transparent: Bool,
        launcher: Bool,
        resizeSyncEnabled: Bool,
        compositionTopmost: Bool,
        windowsSystemMaterialFeature: Bool,
        swapchainKind: Dx12SwapchainKind
    ) -> Plan {
        guard swapchainKind == .dxgiFromVisual else {
            return .none
        }
        if transparent && compositionTopmost {
            return .create(topmost: true)
        }
        if (resizeSyncEnabled && !transparent && !launcher)
            || (windowsSystemMaterialFeature && transparent)
        {
            return .create(topmost: false)
        }
        return .none
    }

    /// Runs the DirectComposition teardown sequence in order (`dcomp_handover.rs::teardown_with`, #2957):
    /// clear visual content, remove child visuals from the root, detach the root from the target,
    /// and commit to DWM. Each step is best-effort so an error on one (such as a destroyed HWND
    /// or lost device) never skips later cleanup steps.
    public static func teardownWith<E: Error>(
        clearContent: () -> Result<Void, E>,
        removeVisuals: () -> Result<Void, E>,
        clearRoot: () -> Result<Void, E>,
        commit: () -> Result<Void, E>
    ) {
        _ = clearContent()
        _ = removeVisuals()
        _ = clearRoot()
        _ = commit()
    }
}

// MARK: - Win32 Drop Target COM Guard (`platform/win32/drop_target.rs`, #2962)

/// Pure COM boundary guard helper ensuring an error/reentrancy inside an `IDropTarget` method
/// writes `DROPEFFECT_NONE` without corrupting active session state (#2962).
public enum Win32DropTargetComGuard {
    @discardableResult
    public static func guardEffect(_ effect: inout UInt32, body: () throws -> Void) -> Bool {
        do {
            try body()
            return true
        } catch {
            effect = Win32DropSession.effectNone
            return false
        }
    }
}
