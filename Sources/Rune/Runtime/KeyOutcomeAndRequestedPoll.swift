import Foundation
import RuneMotion

/// Result of routing a logical key press through handlers and built-in fallbacks
/// (`runtime/input.rs::KeyOutcome`, upstream `f80b6982d`).
///
/// The Swift key route returns whether the key was consumed (`Bool`) and dirties the commit
/// as a side effect of the handler that took it. Built-in keyboard scrolling is the one route
/// that consumes a key without changing view state: it reports `.scrolled`, so the key is still
/// consumed (no unhandled fallback, no system beep) but no view commit is asked for.
internal enum KeyOutcome: Sendable, Equatable {
    /// Nothing took the key.
    case ignored
    /// Built-in keyboard scrolling took the key without running an app handler or changing
    /// view state: the key is consumed, and no view commit is needed.
    case scrolled
    /// A handler or state-changing action took the key.
    case handled

    /// Whether the key was taken (`KeyOutcome::consumed`).
    @inline(__always)
    var consumed: Bool { self != .ignored }

    /// Whether taking it needs a view commit (`KeyOutcome::commits`).
    @inline(__always)
    var commits: Bool { self == .handled }
}

extension Runtime {
    /// Finishes a built-in keyboard scroll (`keys.rs::page_to` returning `KeyOutcome::Scrolled`):
    /// the offset already moved, so it lands as a wheel's does (`pointer.rs::wheel`). Only a
    /// virtual list whose window may shift, or a view that read a scroll offset, commits, for
    /// that cause alone (`scrollCommitWhy`, `external: false`): a virtual window remounts rows
    /// without rebuilding the app's view. Otherwise the painted rects follow the offset with
    /// no commit at all, and the key counts as no state change of the input's (#3298).
    internal func finishBuiltInKeyScroll(path: String, at now: Double) {
        frameMovedScrollPaths.insert(path)
        scrollMovedSinceLastFrame = true
        if scrollRequiresCommit {
            directScrolledPaths.insert(path)
            requestInstantGeometryCommit()
            dirtyCommit(at: now, external: false, why: scrollCommitWhy)
        } else {
            directScrolledPaths.remove(path)
            updateScrollPositions(at: now)
        }
    }
}

/// Upper bound on same-frame follow-up polls a `Tx.requestPoll` chain runs
/// (`frame/drain.rs::MAX_POLL_ROUNDS` = `mount::MAX_MOUNT_ROUNDS` = 4).
internal let requestedPollMaxRounds = 4

/// Shared by visible and hidden turns. Exhausting the last round is harmless
/// when it actually cleared the queue. Only work still due earns another wake.
internal enum TurnDrain {
    enum State: Equatable {
        case active
        case draining(rounds: Int)
        case done(capped: Bool)

        mutating func step(more: Bool) -> Effect? {
            let ran: Int
            switch self {
            case .active: ran = 0
            case .draining(let rounds): ran = rounds
            case .done: return nil
            }
            if !more {
                self = .done(capped: false)
                return nil
            }
            guard ran < requestedPollMaxRounds else {
                self = .done(capped: true)
                return .capped
            }
            self = .draining(rounds: ran + 1)
            return .followUp(round: ran + 1)
        }
    }

    enum Effect: Equatable {
        case followUp(round: Int)
        case capped
    }

    struct Outcome: Equatable {
        var rounds = 0
        var capped = false
    }

    static func run(hasMore: () -> Bool, followUp: (Int) -> Void) -> Outcome {
        var state = State.active
        var result = Outcome()
        while let effect = state.step(more: hasMore()) {
            switch effect {
            case .followUp(let round):
                result.rounds = round
                followUp(round)
            case .capped:
                result.capped = true
                return result
            }
        }
        return result
    }
}

extension Runtime {
    /// A handler asked for a follow-up `poll` (`Tx::request_poll`). That is a poll, not a
    /// commit: only a poll that reports a change commits (`run_poll_follow_ups`), so a
    /// `Tx.liveOnly` handler that hands its work to `poll` keeps the debug stale-view check
    /// armed until that poll answers (upstream `4e7faa49d`). The frame's own poll answers a
    /// request made between frames; one made inside the frame, after that poll, gets a
    /// same-frame follow-up (`runRequestedPollFollowUps`). The waker asks the host for the
    /// frame that runs it.
    internal func noteRequestedPoll() {
        sync2921.pendingPollRequested = true
        waker.wake()
    }

    private var followUpActionsPending: Bool {
        !pendingSentKeys.isEmpty || pasteDeliveryReady || !clipboardRouting.replies.isEmpty
            || accessibilityActivity.hasPendingActions || !pendingTouches.isEmpty
            || gestureBridge.hasPending || hasQueuedAppDragActions
    }

    /// Handle sent keys, paste replies and explicit poll requests at the same
    /// clock. Work queued by the last bounded round remains for the next wake.
    internal func runRequestedPollFollowUps(at now: Double) {
        let outcome = TurnDrain.run {
            guard !panicRecovery.caughtInFrame else { return false }
            let pollAgain = (inputHandlerRan || sync2921.pendingPollRequested) && poll != nil && !isPanicked
            return pollAgain || followUpActionsPending
        } followUp: { _ in
            let pollAgain = (inputHandlerRan || sync2921.pendingPollRequested) && poll != nil && !isPanicked
            inputHandlerRan = false
            sync2921.pendingPollRequested = false
            if pollAgain, runPoll(at: now) { framePollChanged() }
            guard !panicRecovery.caughtInFrame else { return }
            // A poll may fill or consume the queue. Attribute only the actions
            // left to dispatch, including work sent by a previous handler.
            let inputStage = FrameStageEmitter.isActive && followUpActionsPending
            if inputStage { FrameStageEmitter.emit(.input, .begin) }
            defer { if inputStage { FrameStageEmitter.emit(.input, .end) } }
            if accessibilityActivity.hasPendingActions { drainSemanticActions(at: now) }
            if !pendingTouches.isEmpty { dispatchPendingTouches() }
            if gestureBridge.hasPending { dispatchPendingArena(at: now) }
            if hasQueuedAppDragActions { flushAppDragFrameWork(at: now) }
            guard !panicRecovery.caughtInFrame else { return }
            if pasteDeliveryReady || !clipboardRouting.replies.isEmpty { flushPendingPasteRequests(at: now) }
            flushPendingSentKeys(at: now)
        }
        if outcome.capped {
            deferInputContinuation(at: now)
        } else if !panicRecovery.caughtInFrame {
            inputHandlerRan = false
            sync2921.pendingPollRequested = false
        }
    }

    internal func deferInputContinuation(at now: Double) {
        inputPollCapped = true
        PerfWarn.pollRoundCap(rounds: requestedPollMaxRounds)
        scheduleWakes(from: now, delays: [0])
        waker.wake()
    }
}
