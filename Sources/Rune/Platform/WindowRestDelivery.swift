// A rest hook can change the shell, clipboard or timers even if its result is false.
// The frame that would ordinarily drain those effects may never arrive.
struct WindowRestDelivery {
    let effect: WindowRestMachine.Effect
    let ranHook: Bool
    var wake: (source: any HiddenFrameSource, clock: Double)?

    static func frameRequested(drawable: Bool, redraw: WindowRedraw?) -> Bool {
        guard drawable, let redraw else { return false }
        return redraw != .idle && redraw != .satisfied
    }

    /// Returns true if the shell ended the window or began application shutdown.
    @discardableResult
    func flush(shell: () -> Void, publish: () -> Void, ended: () -> Bool,
               frameRequested: () -> Bool, schedule: () -> Void) -> Bool {
        guard ranHook else { return false }
        // Runtime.applyTx delivers clipboard work synchronously, before we enter
        // the shell and on return from any nested close or hide callbacks.
        shell()
        publish()
        if ended() { return true }
        // A redraw queued before hiding can never carry this timer to a paint.
        if effect == .giveBackAll || !frameRequested() {
            // A hidden window's last rendered time may be arbitrarily old.
            // Anchor the hook's relative timers to its own transaction clock
            // before a host reads and arms its native wake deadline.
            if let wake { wake.source.schedulePendingWakes(from: wake.clock) }
            schedule()
        }
        return false
    }
}

extension Runtime {
    @discardableResult
    func runRestHook(at now: Double?, hostSchedules: Bool, wakeOnChange: Bool = true,
                     _ hook: (inout State, inout Tx) -> Bool) -> Bool {
        let before = nextWakeDeadline
        let changed = updateIf(at: now) { state, tx in
            let result = hook(&state, &tx)
            if hostSchedules && tx.requestPollRequested {
                // Outside a frame a requested poll belongs to this clock.
                // Let shell delivery arm it after close and quit decisions.
                tx.requestPollRequested = false
                tx.wakeAfter(0)
            }
            return result
        }
        if (changed && wakeOnChange) || (!hostSchedules && nextWakeDeadline != before) { waker.wake() }
        return changed
    }

    /// Desktop OS pressure. Keep launcher images and flush hook effects
    /// even for a hidden window or when neither callback requests a redraw.
    func memoryWarning(all: Bool, launcher: Bool, at now: Double) -> WindowRestDelivery {
        let unseen = all && !launcher
        let budgeted = ImageResidency.gpuBudgetActive()
        if budgeted {
            onMemoryPressure(critical: MemoryPressureWatch.shared.currentLevel == .critical, unseen: unseen)
        } else if unseen {
            dropImages()
        }
        trimRestCaches(unseenBudgeted: budgeted && unseen)
        let rest = onRest.map { runRestHook(at: now, hostSchedules: true, wakeOnChange: false, $0) }
        let warn = onMemoryWarning.map { runRestHook(at: now, hostSchedules: true, wakeOnChange: false, $0) }
        if !all && (rest == true || warn == true) { waker.wake() }
        return WindowRestDelivery(effect: all ? .giveBackAll : .giveBackUnused,
                                  ranHook: rest != nil || warn != nil, wake: (self, now))
    }

    func trimForWindowRest(_ effect: WindowRestMachine.Effect, at now: Double,
                           launcher: Bool = false) -> WindowRestDelivery {
        let ranHook: Bool
        if effect == .trimUnused {
            ranHook = onActiveTrim != nil
            trimWhileDrawing(at: now, hostSchedules: true)
        } else {
            ranHook = onRest != nil
            let unseen = effect == .giveBackAll && !launcher
            if unseen && ImageResidency.gpuBudgetActive() {
                restUnseen(at: now, hostSchedules: true)
            } else {
                if unseen { dropImages() }
                rest(at: now, hostSchedules: true)
            }
        }
        return WindowRestDelivery(effect: effect, ranHook: ranHook, wake: (self, now))
    }
}
