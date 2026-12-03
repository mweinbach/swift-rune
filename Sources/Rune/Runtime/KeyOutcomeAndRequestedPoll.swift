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
            pendingCommitKind = pendingCommitKind.instant()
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

    /// Runs bounded same-frame follow-up polls for `Tx.requestPoll` asks made after the frame's
    /// own poll (`frame/drain.rs::run_poll_follow_ups`, at most `requestedPollMaxRounds`). A
    /// follow-up poll that reports a change dirties the commit as `POLL`, which drops a pending
    /// `Tx.liveOnly` check (`ran_other = true`): the view it built is the poll's, not stale.
    /// One that reports none leaves the check to compare the view the commit builds.
    internal func runRequestedPollFollowUps(at now: Double) {
        guard poll != nil else {
            sync2921.pendingPollRequested = false
            return
        }
        var rounds = 0
        while sync2921.pendingPollRequested {
            guard rounds < requestedPollMaxRounds else {
                PerfWarn.pollRoundCap(rounds: rounds)
                // Leave the ask for the next frame, as upstream schedules a zero wake.
                waker.wake()
                return
            }
            rounds += 1
            sync2921.pendingPollRequested = false
            _ = runPoll(at: now)
            flushPendingSentKeys(at: now)
        }
    }
}
