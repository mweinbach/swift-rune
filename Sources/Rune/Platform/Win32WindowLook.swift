/// Win32's compositor does not send a notification when another window covers or uncovers ours.
/// Visible frames reuse a recent z-order query. Only a covered window with visible looping
/// content keeps asking when it may resume (window/look.rs).
enum Win32WindowLook: Equatable {
    case due
    case seen(at: Double)
    case covered(again: Double?, delay: Double)

    func shouldLook(at time: Double) -> Bool {
        if case let .seen(at) = self { return time >= at + 0.25 }
        return true
    }

    mutating func found(seen: Bool, moving: Bool, at time: Double) {
        guard !seen else { self = .seen(at: time); return }
        var delay = 0.25
        if case let .covered(.some, previous) = self { delay = min(1, previous * 2) }
        self = .covered(again: moving ? time + delay : nil, delay: delay)
    }

    var deadline: Double? {
        if case let .covered(again, _) = self { return again }
        return nil
    }

    /// Covered re-look wake deadline, guarded by whether the window is still covered
    /// (`window/win32/look.rs::Look::deadline`) so hiding or uncovering drops stale wakes.
    func deadline(covered: Bool) -> Double? {
        guard covered else { return nil }
        return deadline
    }
}

extension Runtime {
    /// An occluded window must eventually check for exposure if its last
    /// submitted picture contains a moving loop. Offscreen, stopped and
    /// expired tracks do not keep a window awake.
    var loopsShown: Bool {
        if shaderClocksActive || caretBlinkMachine.isPulsing { return true }
        guard !reducedMotion else { return false }
        if animatedIconsShown { return true }
        guard !loopRuntime.tracks.isEmpty else { return false }
        if let commands = paintCommands, commands.serial == cyclePaint.serial {
            return commands.visibleLoops.contains { id in
                loopRuntime.tracks[id]?.isActive(at: scene.store.nodeTime(id)) == true
            }
        }
        return loopRuntime.tracks.contains { id, track in
            kitHooks.unseenPresence.frameById[id]?.inView == true &&
            track.isActive(at: scene.store.nodeTime(id))
        }
    }
}

/// Window changes received while covered still reach the compositor after a quiet period.
/// The upper bound keeps a continuous producer from postponing that settled picture indefinitely.
enum Win32CoveredDraw: Equatable {
    case current
    case owed(first: Double, at: Double)
    case drawing

    init() { self = .current }

    var deadline: Double? {
        if case let .owed(_, at) = self { return at }
        return nil
    }

    mutating func asked(at time: Double) {
        switch self {
        case .current: self = .owed(first: time, at: time + 0.25)
        case .owed(let first, _): self = .owed(first: first, at: min(first + 1, time + 0.25))
        case .drawing: break
        }
    }

    func isDue(at time: Double) -> Bool { deadline.map { time >= $0 } ?? false }

    /// Once due, keep the frame eligible while waiting for a DXGI slot. Input received
    /// during this wait belongs in the same frame and must not restart the quiet period.
    mutating func beginIfDue(at time: Double) -> Bool {
        if isDue(at: time) { self = .drawing }
        return self == .drawing
    }

    mutating func drawn() { self = .current }

    mutating func takeDue(at time: Double) -> Bool {
        guard beginIfDue(at: time) else { return false }
        drawn()
        return true
    }
}
