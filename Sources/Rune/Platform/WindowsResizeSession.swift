import Foundation

/// DXGI can recover through WGL before the host observes the slot result.
/// Keep the resize diagnostic keyed to the actual swap-chain operation.
final class WindowsSurfaceConfiguration {
    private var rejected = false

    func observe(_ outcome: Int32, window: String, resize: WindowsResizeSession?) {
        guard outcome <= 0 else { return }
        if outcome == 0 {
            if rejected {
                rejected = false
                Diagnostic.resetCodeForWindow(.surfaceConfigureFailed, window: window)
            }
            return
        }
        rejected = true
        let phase = resize?.state.isLeaving == true ? "post-drag" :
            (resize?.copyFrame == true ? "fallback drag" : "requested")
        Diagnostic.emit(.surface, .error, .surfaceConfigureFailed, window: window,
                        message: "a window's surface refused its \(phase) size: HRESULT 0x\(String(UInt32(bitPattern: outcome), radix: 16))")
    }
}

/// Drives the native swap chains from the same resize state machine used by
/// the platform tests. All calls are on the window thread. Dispatch effects
/// only after returning the exclusive borrow of the machine's state.
internal final class WindowsResizeSession {
    typealias Sync = Win32ResizeSync
    enum Command: Equatable {
        case eligible, begin, active, detach, exit, attach, release
    }

    private let perform: (Command) -> Bool
    private let compositionFrame: () -> UInt64?
    private let schedule: (Int32) -> Bool
    private var sequence = Seq()
    private(set) var state = Sync.State.idle
    private var starting = false
    private var ticket: AttemptToken?

    init(perform: @escaping (Command) -> Bool, compositionFrame: @escaping () -> UInt64?,
         schedule: @escaping (Int32) -> Bool) {
        self.perform = perform
        self.compositionFrame = compositionFrame
        self.schedule = schedule
    }

    var copyFrame: Bool { starting || state.isDragging }
    var needsSurface: Bool { copyFrame || state.isLeaving }

    func enter(sizing: Bool, configured: (Int32, Int32)?, client: (Int32, Int32), drawable: Bool) {
        guard !copyFrame else { return }
        let eligible = Sync.Eligibility(optIn: perform(.eligible))
        let target = Sync.preprimeTarget(
            allowed: eligible.allowed, sizing: sizing, exited: false, inSizeMove: true, drawable: drawable,
            configured: (UInt32(clamping: configured?.0 ?? 0), UInt32(clamping: configured?.1 ?? 0)),
            client: (UInt32(clamping: client.0), UInt32(clamping: client.1))
        )
        if let (width, height) = target {
            drive(.preprimeResize(width: width, height: height, eligibility: eligible))
        } else {
            drive(.enterSizeMove(eligibility: eligible))
        }
    }

    func resize(width: Int32, height: Int32) {
        guard state == .entering || state.isDragging else { return }
        let eligibility = Sync.Eligibility(optIn: perform(.eligible))
        if starting {
            // The resize arrived before the pre-prime presentation. Its
            // render target follows the actual client on acquisition.
            if !eligibility.allowed || width <= 0 || height <= 0 { drive(.dragFailed) }
            return
        }
        drive(.resize(width: UInt32(clamping: width), height: UInt32(clamping: height), eligibility: eligibility))
    }

    func presented(width: UInt32, height: UInt32) {
        if state.isLeaving {
            drive(.exitFrameCompleted)
            return
        }
        guard starting || state.isDragging else { return }
        guard perform(.active) else { drive(.dragFailed); return }
        if starting {
            guard let frame = compositionFrame() else { drive(.dragFailed); return }
            starting = false
            drive(.dragStarted(width: width, height: height, dwmFrame: frame))
        } else if state.isPriming {
            drive(.dragFramePresented(dwmFrame: compositionFrame()))
        }
    }

    @discardableResult
    func exit(now: Double) -> Bool {
        if starting { drive(.dragFailed); return true }
        let request = state.isDragging
        drive(.exitSizeMove(now: now), now: now)
        return request
    }

    func prime(needsFrame: Bool) -> Bool {
        if case .dragging(_, _, .priming(let at)) = state {
            let frame = compositionFrame()
            switch Sync.primingAction(needsFrame: needsFrame, presentedAt: at, dwmFrame: frame) {
            case .detachWithoutRender: drive(.dragFramePresented(dwmFrame: frame))
            case .abortUnavailable: drive(.dragFailed); return true
            case .renderAndPoll: return true
            }
        }
        return false
    }

    func timeout(now: Double) -> Bool {
        if let attempt = ticket, let deadline = state.deadline {
            drive(.timerDue(attempt: attempt, now: now))
            if state.isLeaving { armExit(at: deadline, now: now) }
            else { return true }
        }
        return false
    }

    func cancel(_ event: Sync.Event) {
        if starting { drive(.dragFailed) }
        drive(event)
    }

    private func armExit(at deadline: Double, now: Double) {
        ticket = state.leavingAttempt
        let milliseconds = min(Double(Int32.max), max(1, ((deadline - now) * 1000).rounded(.up)))
        if !schedule(Int32(milliseconds)), let ticket {
            drive(.timerDue(attempt: ticket, now: deadline))
        }
    }

    private func drive(_ event: Sync.Event, now: Double = 0) {
        let effects = Sync.step(seq: &sequence, state: &state, event: event)
        for effect in effects {
            switch effect {
            case .beginDrag:
                starting = true
                if !perform(.begin) { drive(.dragFailed) }
            case .renderDragFrame:
                // WM_SIZE posts a paint and calls UpdateWindow in the modal
                // loop. Acquisition sizes the copy chain for that paint.
                if !perform(.active) { drive(.dragFailed) }
            case .detachDcomp:
                if !perform(.detach) { drive(.dragFailed) }
            case .requestExitFrame:
                _ = perform(.exit)
            case .wakeAt(let deadline):
                armExit(at: deadline, now: now)
            case .attachDcomp:
                _ = perform(.attach)
            case .releaseDragResources:
                if ticket != nil { _ = schedule(-1) }
                ticket = nil
                starting = false
                _ = perform(.release)
            }
        }
    }
}

#if os(Windows)
import CRuneWin32

extension WindowsResizeSession {
    convenience init?(window: OpaquePointer, policy: ResizeSync) {
        guard policy.effective.enabled, rune_win_resize_sync(window, RUNE_WIN_SYNC_ENABLE) != 0 else { return nil }
        self.init(perform: { action in
            let native: RuneWinResizeCommand = switch action {
            case .eligible: RUNE_WIN_SYNC_ELIGIBLE
            case .begin: RUNE_WIN_SYNC_BEGIN
            case .active: RUNE_WIN_SYNC_ACTIVE
            case .detach: RUNE_WIN_SYNC_DETACH
            case .exit: RUNE_WIN_SYNC_EXIT
            case .attach: RUNE_WIN_SYNC_ATTACH
            case .release: RUNE_WIN_SYNC_RELEASE
            }
            return rune_win_resize_sync(window, native) != 0
        }, compositionFrame: {
            var frame: UInt64 = 0
            return rune_win_composition_frame(&frame) != 0 ? frame : nil
        }, schedule: { delay in rune_win_resize_timer(window, delay) != 0 })
    }
}
#endif
