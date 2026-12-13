import Foundation

/// Safety bound while draining if a device stops reporting decreasing latency (2 seconds, `DRAIN_STALL_PATIENCE`).
public let AUDIO_DRAIN_STALL_PATIENCE_SECONDS: Double = 2.0

/// Device-side action the worker must execute before writing the next audio quantum (`rune_media::audio::machine::PendingDevice`).
internal enum PendingAudioDevice: Sendable, Equatable {
    /// Discard all buffered device audio with no tail rewind (from `flush`).
    case flushOnly
    /// Query device latency, flush immediately, and rewind unheard frames from the tail buffer (from `pause`).
    case pauseRewind(totalWritten: UInt64, heardFloor: UInt64)
}

/// Pure playback lifecycle phase (`rune_media::audio::machine::Phase`).
internal enum AudioPhase: Sendable, Equatable {
    case paused(heard: UInt64, resumeDraining: Bool, pending: PendingAudioDevice?)
    case playing(
        heard: UInt64,
        written: UInt64,
        segmentBase: UInt64,
        latency: UInt64,
        anchorAt: Double,
        anchorHeard: UInt64,
        started: Bool,
        underrun: Bool,
        pending: PendingAudioDevice?
    )
    case draining(
        heard: UInt64,
        written: UInt64,
        segmentBase: UInt64,
        latency: UInt64,
        anchorAt: Double,
        anchorHeard: UInt64,
        drainProgressLatency: UInt64?,
        drainProgressSince: Double?,
        pending: PendingAudioDevice?
    )
    case ended(heard: UInt64)
    case deviceLost(heard: UInt64, reason: String)

    static var initial: AudioPhase {
        .paused(heard: 0, resumeDraining: false, pending: nil)
    }

    var publicState: AudioOutputState {
        switch self {
        case .paused: return .paused
        case .playing: return .playing
        case .draining: return .draining
        case .ended: return .ended
        case .deviceLost(_, let reason): return .deviceLost(reason)
        }
    }

    var isPlaying: Bool {
        switch self {
        case .playing, .draining: return true
        case .paused, .ended, .deviceLost: return false
        }
    }

    var rejectsPushDraining: Bool {
        switch self {
        case .draining, .ended: return true
        case .paused(_, let resumeDraining, _): return resumeDraining
        case .playing, .deviceLost: return false
        }
    }

    var isLost: Bool {
        if case .deviceLost = self { return true }
        return false
    }

    var pendingDevice: PendingAudioDevice? {
        switch self {
        case .paused(_, _, let p),
             .playing(_, _, _, _, _, _, _, _, let p),
             .draining(_, _, _, _, _, _, _, _, let p):
            return p
        case .ended, .deviceLost:
            return nil
        }
    }

    /// Accounts for frames written to the device by an in-flight `device.write` that ran concurrently
    /// with `pause()` (`crates/rune-media/src/audio/worker.rs` L340-353).
    mutating func noteInFlightWrite(_ accepted: UInt64) {
        guard accepted > 0 else { return }
        switch self {
        case .paused(let heard, let resumeDraining, pending: nil):
            let (sum, ov) = heard.addingReportingOverflow(accepted)
            self = .paused(
                heard: heard,
                resumeDraining: resumeDraining,
                pending: .pauseRewind(totalWritten: ov ? .max : sum, heardFloor: heard)
            )
        case .paused(let heard, let resumeDraining, pending: .pauseRewind(let totalWritten, let heardFloor)):
            let (sum, ov) = totalWritten.addingReportingOverflow(accepted)
            self = .paused(
                heard: heard,
                resumeDraining: resumeDraining,
                pending: .pauseRewind(totalWritten: ov ? .max : sum, heardFloor: heardFloor)
            )
        case .playing(let heard, let written, let segmentBase, let latency, let anchorAt, let anchorHeard, let started, let underrun, pending: .pauseRewind(let totalWritten, let heardFloor)):
            let (sum, ov) = totalWritten.addingReportingOverflow(accepted)
            self = .playing(
                heard: heard,
                written: written,
                segmentBase: segmentBase,
                latency: latency,
                anchorAt: anchorAt,
                anchorHeard: anchorHeard,
                started: started,
                underrun: underrun,
                pending: .pauseRewind(totalWritten: ov ? .max : sum, heardFloor: heardFloor)
            )
        case .draining(let heard, let written, let segmentBase, let latency, let anchorAt, let anchorHeard, let drainProgressLatency, let drainProgressSince, pending: .pauseRewind(let totalWritten, let heardFloor)):
            let (sum, ov) = totalWritten.addingReportingOverflow(accepted)
            self = .draining(
                heard: heard,
                written: written,
                segmentBase: segmentBase,
                latency: latency,
                anchorAt: anchorAt,
                anchorHeard: anchorHeard,
                drainProgressLatency: drainProgressLatency,
                drainProgressSince: drainProgressSince,
                pending: .pauseRewind(totalWritten: ov ? .max : sum, heardFloor: heardFloor)
            )
        default:
            break
        }
    }

    /// Monotonic heard frame count evaluated at `now` without mutating state.
    func heardAt(_ now: Double, sampleRate: UInt32) -> UInt64 {
        switch self {
        case .paused(let heard, _, _),
             .ended(let heard),
             .deviceLost(let heard, _):
            return heard
        case .playing(let heard, let written, let segmentBase, _, let anchorAt, let anchorHeard, let started, let underrun, let pending):
            if !started || underrun || pending != nil {
                return heard
            }
            let elapsed = AudioMachine.secondsToFrames(max(0.0, now - anchorAt), sampleRate: sampleRate)
            let cap = segmentBase + min(UInt64.max - segmentBase, written)
            let advanced = anchorHeard + min(UInt64.max - anchorHeard, elapsed)
            return max(heard, min(advanced, cap))
        case .draining(let heard, let written, let segmentBase, _, let anchorAt, let anchorHeard, _, _, let pending):
            if written == 0 || pending != nil {
                return heard
            }
            let elapsed = AudioMachine.secondsToFrames(max(0.0, now - anchorAt), sampleRate: sampleRate)
            let cap = segmentBase + min(UInt64.max - segmentBase, written)
            let advanced = anchorHeard + min(UInt64.max - anchorHeard, elapsed)
            return max(heard, min(advanced, cap))
        }
    }

    /// Current device latency estimate in frames at `now`.
    func latencyAt(_ now: Double, sampleRate: UInt32) -> UInt64 {
        switch self {
        case .paused, .ended, .deviceLost:
            return 0
        case .playing(_, let written, let segmentBase, let latency, _, _, let started, let underrun, let pending):
            if !started || underrun || pending != nil {
                return 0
            }
            let heardNow = heardAt(now, sampleRate: sampleRate)
            let total = segmentBase + min(UInt64.max - segmentBase, written)
            let remaining = total > heardNow ? (total - heardNow) : 0
            return min(remaining, latency)
        case .draining(_, let written, let segmentBase, let latency, _, _, _, _, let pending):
            if written == 0 || pending != nil {
                return 0
            }
            let heardNow = heardAt(now, sampleRate: sampleRate)
            let total = segmentBase + min(UInt64.max - segmentBase, written)
            let remaining = total > heardNow ? (total - heardNow) : 0
            return min(remaining, latency)
        }
    }

    var heardFloor: UInt64 {
        switch self {
        case .paused(let heard, _, _), .playing(let heard, _, _, _, _, _, _, _, _),
             .draining(let heard, _, _, _, _, _, _, _, _), .ended(let heard), .deviceLost(let heard, _):
            return heard
        }
    }

    var acceptedFrames: UInt64 {
        switch self {
        case .playing(let heard, let written, let base, _, _, _, _, _, let pending),
             .draining(let heard, let written, let base, _, _, _, _, _, let pending):
            if case .flushOnly = pending { return 0 }
            return max(heard, base + min(UInt64.max - base, written))
        case .paused, .ended, .deviceLost:
            return heardFloor
        }
    }

    /// A default-device change destroys the platform buffer. Rewind unplayed PCM if still in the
    /// same format and otherwise discard it. Preserve the current transport and the heard floor.
    mutating func rebound(now: Double, oldRate: UInt32, rate: UInt32, channels: UInt16,
                          formatChanged: Bool) -> Effects<AudioMachineEffect> {
        let unheard: UInt64
        switch self {
        case .paused(let heard, let resume, let pending):
            if case .pauseRewind(let total, let floor) = pending {
                unheard = total - min(total, max(heard, floor))
            } else {
                unheard = 0
            }
            self = .paused(heard: heard, resumeDraining: resume, pending: nil)
        case .playing, .draining:
            let heard = heardAt(now, sampleRate: oldRate)
            let total: UInt64
            if case .pauseRewind(let written, _) = pendingDevice { total = written }
            else { total = acceptedFrames }
            unheard = total - min(total, heard)
            if case .draining = self {
                self = .draining(heard: heard, written: 0, segmentBase: heard, latency: 0,
                                 anchorAt: now, anchorHeard: heard, drainProgressLatency: nil,
                                 drainProgressSince: nil, pending: nil)
            } else {
                self = .playing(heard: heard, written: 0, segmentBase: heard, latency: 0,
                                anchorAt: now, anchorHeard: heard, started: false,
                                underrun: false, pending: nil)
            }
        case .ended, .deviceLost:
            return .none
        }
        let event = AudioMachineEffect.emit(.deviceChanged(sampleRate: rate, channels: channels))
        if formatChanged { return .two(.clearBuffer, event) }
        return unheard > 0 ? .two(.rewindTail(unheard), event) : .one(event)
    }

    /// Builds an `AudioPosition` snapshot at `now`.
    func position(at now: Double, sampleRate: UInt32, queuedFrames: UInt64) -> AudioPosition {
        let heardFrames = heardAt(now, sampleRate: sampleRate)
        let latencyFrames = latencyAt(now, sampleRate: sampleRate)
        return AudioPosition(
            heardFrames: heardFrames,
            acceptedFrames: acceptedFrames,
            sampleRate: sampleRate,
            queuedFrames: queuedFrames,
            latencyFrames: latencyFrames
        )
    }
}

/// Inputs to `AudioMachine.step` (`rune_media::audio::machine::Event`).
internal enum AudioMachineEvent: Sendable, Equatable {
    case play(now: Double)
    case pause(now: Double)
    case flush(now: Double)
    case finish(now: Double, hasBuffered: Bool)
    case pushed
    case observe(now: Double)
    case deviceFlushed
    case pauseFlushed(latency: UInt64)
    case wrote(frames: UInt64, latency: UInt64, now: Double)
    case dryPoll(latency: UInt64, now: Double)
    case deviceUnderrun(now: Double)
    case drainPoll(latency: UInt64, now: Double)
    case deviceRebound(now: Double, sampleRate: UInt32, channels: UInt16, formatChanged: Bool)
    case deviceLost(reason: String, now: Double)
}

/// Side effects requested by `AudioMachine.step` (`rune_media::audio::machine::Effect`).
internal enum AudioMachineEffect: Sendable, Equatable {
    case wakeWorker
    case clearBuffer
    case rewindTail(UInt64)
    case emit(AudioEvent)
}

/// Pure deterministic state machine for `AudioOutput` (`rune_media::audio::machine`).
internal enum AudioMachine {
    /// Array view used by deterministic transition traces.
    static func step(
        phase: inout AudioPhase,
        sampleRate: UInt32,
        event: AudioMachineEvent
    ) -> [AudioMachineEffect] {
        effects(phase: &phase, sampleRate: sampleRate, event: event).array
    }

    /// The worker consumes at most two inline effects per event, including flush.
    static func effects(
        phase: inout AudioPhase,
        sampleRate: UInt32,
        event: AudioMachineEvent
    ) -> Effects<AudioMachineEffect> {
        switch event {
        case .deviceRebound(let now, let rate, let channels, let changed):
            return phase.rebound(now: now, oldRate: sampleRate, rate: rate, channels: channels, formatChanged: changed)
        case .play(let now):
            guard case .paused(let heard, let resumeDraining, let pending) = phase else {
                return .none
            }
            if resumeDraining {
                phase = .draining(
                    heard: heard,
                    written: 0,
                    segmentBase: heard,
                    latency: 0,
                    anchorAt: now,
                    anchorHeard: heard,
                    drainProgressLatency: nil,
                    drainProgressSince: nil,
                    pending: pending
                )
            } else {
                phase = .playing(
                    heard: heard,
                    written: 0,
                    segmentBase: heard,
                    latency: 0,
                    anchorAt: now,
                    anchorHeard: heard,
                    started: false,
                    underrun: false,
                    pending: pending
                )
            }
            return .one(.wakeWorker)

        case .pause(let now):
            switch phase {
            case .playing(_, let written, let segmentBase, _, _, _, _, _, let pending):
                let snapped = phase.heardAt(now, sampleRate: sampleRate)
                let nextPending = pausePending(
                    existing: pending,
                    segmentBase: segmentBase,
                    written: written,
                    snappedHeard: snapped
                )
                phase = .paused(heard: snapped, resumeDraining: false, pending: nextPending)
                return nextPending != nil ? .one(.wakeWorker) : .none
            case .draining(_, let written, let segmentBase, _, _, _, _, _, let pending):
                let snapped = phase.heardAt(now, sampleRate: sampleRate)
                let nextPending = pausePending(
                    existing: pending,
                    segmentBase: segmentBase,
                    written: written,
                    snappedHeard: snapped
                )
                phase = .paused(heard: snapped, resumeDraining: true, pending: nextPending)
                return nextPending != nil ? .one(.wakeWorker) : .none
            case .paused, .ended, .deviceLost:
                return .none
            }

        case .flush(let now):
            switch phase {
            case .deviceLost:
                return .one(.clearBuffer)
            case .playing:
                phase = .playing(
                    heard: 0,
                    written: 0,
                    segmentBase: 0,
                    latency: 0,
                    anchorAt: now,
                    anchorHeard: 0,
                    started: false,
                    underrun: false,
                    pending: .flushOnly
                )
                return .two(.clearBuffer, .wakeWorker)
            case .paused, .draining, .ended:
                phase = .paused(heard: 0, resumeDraining: false, pending: .flushOnly)
                return .two(.clearBuffer, .wakeWorker)
            }

        case .finish(let now, let hasBuffered):
            switch phase {
            case .paused(let heard, _, let pending):
                if !hasBuffered && pending == nil {
                    phase = .ended(heard: heard)
                    return .one(.emit(.ended))
                }
                phase = .paused(heard: heard, resumeDraining: true, pending: pending)
                return .none
            case .playing(_, let written, let segmentBase, let latency, let anchorAt, let anchorHeard, _, _, let pending):
                let snapped = phase.heardAt(now, sampleRate: sampleRate)
                if !hasBuffered && written == 0 && pending == nil {
                    phase = .ended(heard: snapped)
                    return .one(.emit(.ended))
                }
                phase = .draining(
                    heard: snapped,
                    written: written,
                    segmentBase: segmentBase,
                    latency: latency,
                    anchorAt: anchorAt,
                    anchorHeard: max(anchorHeard, snapped),
                    drainProgressLatency: nil,
                    drainProgressSince: nil,
                    pending: pending
                )
                return .one(.wakeWorker)
            case .draining, .ended, .deviceLost:
                return .none
            }

        case .pushed:
            if case .playing = phase {
                return .one(.wakeWorker)
            }
            return .none

        case .observe(let now):
            let observed = phase.heardAt(now, sampleRate: sampleRate)
            switch phase {
            case .playing(let heard, let written, let segmentBase, let latency, let anchorAt, let anchorHeard, let started, let underrun, let pending):
                phase = .playing(
                    heard: max(heard, observed),
                    written: written,
                    segmentBase: segmentBase,
                    latency: latency,
                    anchorAt: anchorAt,
                    anchorHeard: anchorHeard,
                    started: started,
                    underrun: underrun,
                    pending: pending
                )
            case .draining(let heard, let written, let segmentBase, let latency, let anchorAt, let anchorHeard, let dpLat, let dpSince, let pending):
                phase = .draining(
                    heard: max(heard, observed),
                    written: written,
                    segmentBase: segmentBase,
                    latency: latency,
                    anchorAt: anchorAt,
                    anchorHeard: anchorHeard,
                    drainProgressLatency: dpLat,
                    drainProgressSince: dpSince,
                    pending: pending
                )
            case .paused, .ended, .deviceLost:
                break
            }
            return .none

        case .deviceFlushed:
            switch phase {
            case .paused(let heard, let resumeDraining, .flushOnly):
                phase = .paused(heard: heard, resumeDraining: resumeDraining, pending: nil)
            case .playing(let heard, let written, let segmentBase, let latency, let anchorAt, let anchorHeard, let started, let underrun, .flushOnly):
                phase = .playing(
                    heard: heard,
                    written: written,
                    segmentBase: segmentBase,
                    latency: latency,
                    anchorAt: anchorAt,
                    anchorHeard: anchorHeard,
                    started: started,
                    underrun: underrun,
                    pending: nil
                )
            case .draining(let heard, let written, let segmentBase, let latency, let anchorAt, let anchorHeard, let dpLat, let dpSince, .flushOnly):
                phase = .draining(
                    heard: heard,
                    written: written,
                    segmentBase: segmentBase,
                    latency: latency,
                    anchorAt: anchorAt,
                    anchorHeard: anchorHeard,
                    drainProgressLatency: dpLat,
                    drainProgressSince: dpSince,
                    pending: nil
                )
            default:
                break
            }
            return .none

        case .pauseFlushed(let latency):
            switch phase {
            case .paused(let heard, let resumeDraining, .pauseRewind(let totalWritten, let heardFloor)):
                let est = totalWritten > latency ? (totalWritten - latency) : 0
                let finalHeard = min(totalWritten, max(max(est, heardFloor), heard))
                let unheard = totalWritten > finalHeard ? (totalWritten - finalHeard) : 0
                phase = .paused(heard: finalHeard, resumeDraining: resumeDraining, pending: nil)
                return unheard > 0 ? .one(.rewindTail(unheard)) : .none
            case .playing(let heard, let written, _, let curLatency, let anchorAt, _, let started, let underrun, .pauseRewind(let totalWritten, let heardFloor)):
                let est = totalWritten > latency ? (totalWritten - latency) : 0
                let finalHeard = min(totalWritten, max(max(est, heardFloor), heard))
                let unheard = totalWritten > finalHeard ? (totalWritten - finalHeard) : 0
                phase = .playing(
                    heard: finalHeard,
                    written: written,
                    segmentBase: finalHeard,
                    latency: curLatency,
                    anchorAt: anchorAt,
                    anchorHeard: finalHeard,
                    started: started,
                    underrun: underrun,
                    pending: nil
                )
                return unheard > 0 ? .one(.rewindTail(unheard)) : .none
            case .draining(let heard, let written, _, let curLatency, let anchorAt, _, let dpLat, let dpSince, .pauseRewind(let totalWritten, let heardFloor)):
                let est = totalWritten > latency ? (totalWritten - latency) : 0
                let finalHeard = min(totalWritten, max(max(est, heardFloor), heard))
                let unheard = totalWritten > finalHeard ? (totalWritten - finalHeard) : 0
                phase = .draining(
                    heard: finalHeard,
                    written: written,
                    segmentBase: finalHeard,
                    latency: curLatency,
                    anchorAt: anchorAt,
                    anchorHeard: finalHeard,
                    drainProgressLatency: dpLat,
                    drainProgressSince: dpSince,
                    pending: nil
                )
                return unheard > 0 ? .one(.rewindTail(unheard)) : .none
            default:
                return .none
            }

        case .wrote(let frames, let latency, let now):
            switch phase {
            case .playing(let heard, let written, let segmentBase, _, _, _, let started, let underrun, let pending):
                guard pending == nil else { return .none }
                let nextWritten = written + min(UInt64.max - written, frames)
                let (_, nextHeard) = Self.advanceHeard(heard: heard, written: nextWritten, segmentBase: segmentBase, latency: latency)
                phase = .playing(
                    heard: nextHeard,
                    written: nextWritten,
                    segmentBase: segmentBase,
                    latency: latency,
                    anchorAt: now,
                    anchorHeard: nextHeard,
                    started: started || frames > 0,
                    underrun: frames > 0 ? false : underrun,
                    pending: nil
                )
                return .none
            case .draining(let heard, let written, let segmentBase, _, _, _, _, _, let pending):
                guard pending == nil else { return .none }
                let nextWritten = written + min(UInt64.max - written, frames)
                let (_, nextHeard) = Self.advanceHeard(heard: heard, written: nextWritten, segmentBase: segmentBase, latency: latency)
                phase = .draining(
                    heard: nextHeard,
                    written: nextWritten,
                    segmentBase: segmentBase,
                    latency: latency,
                    anchorAt: now,
                    anchorHeard: nextHeard,
                    drainProgressLatency: nil,
                    drainProgressSince: nil,
                    pending: nil
                )
                return .none
            case .paused, .ended, .deviceLost:
                return .none
            }

        case .dryPoll(let latency, let now):
            guard case .playing(let heard, let written, let segmentBase, _, _, _, let started, let underrun, let pending) = phase,
                  pending == nil else {
                return .none
            }
            let (_, nextHeard) = Self.advanceHeard(heard: heard, written: written, segmentBase: segmentBase, latency: latency)
            let emitUnderrun = started && latency == 0 && !underrun
            phase = .playing(
                heard: nextHeard,
                written: written,
                segmentBase: segmentBase,
                latency: latency,
                anchorAt: now,
                anchorHeard: nextHeard,
                started: started,
                underrun: underrun || emitUnderrun,
                pending: nil
            )
            return emitUnderrun ? .one(.emit(.underrun)) : .none

        case .deviceUnderrun(let now):
            switch phase {
            case .playing(let heard, let written, let segmentBase, _, _, _, let started, let underrun, let pending):
                guard pending == nil else { return .none }
                let total = segmentBase + min(UInt64.max - segmentBase, written)
                let nextHeard = max(heard, total)
                let emitUnderrun = started && !underrun
                phase = .playing(
                    heard: nextHeard,
                    written: written,
                    segmentBase: segmentBase,
                    latency: 0,
                    anchorAt: now,
                    anchorHeard: nextHeard,
                    started: started,
                    underrun: underrun || emitUnderrun,
                    pending: nil
                )
                return emitUnderrun ? .one(.emit(.underrun)) : .none
            case .draining(let heard, let written, let segmentBase, _, _, _, _, _, _):
                let finalHeard = max(heard, segmentBase + min(UInt64.max - segmentBase, written))
                phase = .ended(heard: finalHeard)
                return .one(.emit(.ended))
            case .paused, .ended, .deviceLost:
                return .none
            }

        case .drainPoll(let latency, let now):
            guard case .draining(let heard, let written, let segmentBase, _, _, _, let dpLat, let dpSince, let pending) = phase,
                  pending == nil else {
                return .none
            }
            let (total, nextHeard) = Self.advanceHeard(heard: heard, written: written, segmentBase: segmentBase, latency: latency)
            var nextDpLat = dpLat
            var nextDpSince = dpSince
            let stalled: Bool
            if let best = dpLat, let since = dpSince {
                if latency < best {
                    nextDpLat = latency
                    nextDpSince = now
                    stalled = false
                } else {
                    stalled = (now - since) >= AUDIO_DRAIN_STALL_PATIENCE_SECONDS
                }
            } else {
                nextDpLat = latency
                nextDpSince = now
                stalled = false
            }
            if latency == 0 || stalled {
                let finalHeard = max(nextHeard, total)
                phase = .ended(heard: finalHeard)
                return .one(.emit(.ended))
            }
            phase = .draining(
                heard: nextHeard,
                written: written,
                segmentBase: segmentBase,
                latency: latency,
                anchorAt: now,
                anchorHeard: nextHeard,
                drainProgressLatency: nextDpLat,
                drainProgressSince: nextDpSince,
                pending: nil
            )
            return .none

        case .deviceLost(let reason, let now):
            if phase.isLost { return .none }
            let finalHeard = phase.heardAt(now, sampleRate: sampleRate)
            phase = .deviceLost(heard: finalHeard, reason: reason)
            return .two(.clearBuffer, .emit(.deviceLost(reason)))
        }
    }

    private static func pausePending(
        existing: PendingAudioDevice?,
        segmentBase: UInt64,
        written: UInt64,
        snappedHeard: UInt64
    ) -> PendingAudioDevice? {
        if written > 0 {
            return .pauseRewind(
                totalWritten: segmentBase + min(UInt64.max - segmentBase, written),
                heardFloor: snappedHeard
            )
        }
        return existing
    }

    /// Computes monotonic `(total, nextHeard)` from device `latency` (`audio/machine.rs::advance_heard`, `f73a2eaa6`).
    private static func advanceHeard(
        heard: UInt64,
        written: UInt64,
        segmentBase: UInt64,
        latency: UInt64
    ) -> (total: UInt64, nextHeard: UInt64) {
        let total = segmentBase + min(UInt64.max - segmentBase, written)
        let estimated = total > latency ? (total - latency) : 0
        return (total, min(total, max(heard, estimated)))
    }

    /// Converts frames at `sampleRate` Hz into seconds.
    public static func framesToSeconds(_ frames: UInt64, sampleRate: UInt32) -> Double {
        guard sampleRate > 0, frames > 0 else { return 0.0 }
        return Double(frames) / Double(sampleRate)
    }

    /// Nanosecond media time. Dividing first keeps the remainder product
    /// within UInt64 even for the largest representable sample rate.
    static func framesToDuration(_ frames: UInt64, sampleRate: UInt32) -> Duration {
        guard sampleRate > 0 else { return .zero }
        let rate = UInt64(sampleRate)
        let (whole, rest) = frames.quotientAndRemainder(dividingBy: rate)
        return .seconds(whole) + .nanoseconds(rest * 1_000_000_000 / rate)
    }

    /// Converts a nanosecond media duration to whole frames, saturating on overflow.
    static func durationToFrames(_ duration: Duration, sampleRate: UInt32) -> UInt64 {
        guard duration > .zero, sampleRate > 0 else { return 0 }
        guard duration < .seconds(UInt64.max) else { return .max }
        // Extract the high bit separately so Duration.components always
        // receives a duration representable with a signed seconds component.
        let high: UInt64 = duration >= .seconds(UInt64(1) << 63) ? 1 << 63 : 0
        let (seconds, attoseconds) = (duration - .seconds(high)).components
        let rate = UInt64(sampleRate)
        let (whole, overflow) = (high + UInt64(seconds)).multipliedReportingOverflow(by: rate)
        if overflow { return .max }
        let nanos = UInt64(attoseconds) / 1_000_000_000
        let fraction = nanos * rate / 1_000_000_000
        return whole + min(UInt64.max - whole, fraction)
    }

    /// Converts whole seconds into whole frames at `sampleRate` Hz.
    public static func secondsToFrames(_ seconds: Double, sampleRate: UInt32) -> UInt64 {
        guard sampleRate > 0, seconds.isFinite, seconds > 0 else { return 0 }
        let frames = (seconds * Double(sampleRate)).rounded(.towardZero)
        if frames <= 0 { return 0 }
        if frames >= Double(UInt64.max) { return UInt64.max }
        return UInt64(frames)
    }
}
