/// Windows owns the message pump during title-bar moves and interactive
/// resizes. A single HWND timer takes over from the normal frame queue until
/// WM_EXITSIZEMOVE, even when the copy-model resize path is disabled.
internal final class WindowsModalFrames {
    private typealias Tick = Win32ModalTick
    private let resize: WindowsResizeSession?
    private let timer: (Int32) -> Bool
    private var state = Tick.State.initial
    private var active = false
    private var deadline: Double?

    init(resize: WindowsResizeSession?, timer: @escaping (Int32) -> Bool) {
        self.resize = resize
        self.timer = timer
    }

    /// Returns whether the modal timer took over scheduling this frame.
    func frame(now: Double, drawable: Bool, motion: Bool, delay: Int32?) -> Bool {
        active = drawable && motion
        deadline = drawable ? delay.map { now + Double($0) / 1000 } : nil
        return sync(now: now, drawable: drawable) && drawable && state.inSizeMove
    }

    func enter(now: Double, drawable: Bool, pending: Bool) -> Bool {
        guard sync(now: now, drawable: drawable, pending: pending) else { return false }
        return apply(.enterSizeMove(now: now)) && drawable
    }

    func tick(now: Double, drawable: Bool, pending: Bool) -> Bool {
        let effects = Tick.step(state: &state, event: .timerTick(now: now))
        guard drawable else { pause(); return false }
        for effect in effects {
            if effect == .invalidate {
                if let resize, resize.state.isPriming {
                    let needsFrame = pending || active || deadline.map { $0 <= now } == true
                    if resize.prime(needsFrame: needsFrame) { return true }
                    // DWM detached without a render. Restore a stepped wake
                    // that may have been temporarily masked by priming.
                    return !sync(now: now, drawable: drawable)
                }
                return true
            }
            if effect == .disarmTimer { _ = timer(-1) }
        }
        return false
    }

    /// Resume the ordinary frame queue. A negative delay asks the host
    /// to invalidate now, zero leaves an idle HWND untouched.
    func exit(now: Double) -> Int32 {
        guard state.inSizeMove else { return 0 }
        _ = apply(.exitSizeMove)
        if active { return -1 }
        guard let deadline else { return 0 }
        if deadline <= now { return -1 }
        return Int32(min(Double(Int32.max), ((deadline - now) * 1000).rounded(.up)))
    }

    func pause() {
        active = false
        deadline = nil
        _ = apply(.setDemand(demand: .idle, now: 0))
    }

    func destroy() {
        _ = apply(.destroy)
    }

    private func sync(now: Double, drawable: Bool, pending: Bool = false) -> Bool {
        let demand = Tick.computeModalDemand(.init(
            drawable: drawable, resizeSyncPriming: resize?.state.isPriming == true,
            activeMotion: active, redrawPending: pending, nextDeadline: deadline
        ))
        return apply(.setDemand(demand: demand, now: now))
    }

    private func apply(_ event: Tick.Event) -> Bool {
        for effect in Tick.step(state: &state, event: event) {
            switch effect {
            case .armTimer(let interval):
                if !timer(Int32(interval)) {
                    // Allow the ordinary frame path to retry. Never leave
                    // DirectComposition priming with no way to poll DWM.
                    pause()
                    if resize?.state.isPriming == true { resize?.cancel(.dragFailed) }
                    return false
                }
            case .disarmTimer: _ = timer(-1)
            case .invalidate: break // Delivered only by tick().
            }
        }
        return true
    }
}
