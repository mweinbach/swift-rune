/// The executor owns clocks and resources. This reducer only sequences commits,
/// wake tokens, invalidation, settlement and recovery effects.
public enum PresentState: Sendable, Equatable {
    case uninitialized
    case idle(sceneGen: SceneGeneration, surfaceGen: SurfaceGeneration, deviceGen: DeviceGeneration,
              expectedSeq: UInt64, lastFrame: FrameId?)
    case animating(sceneGen: SceneGeneration, surfaceGen: SurfaceGeneration, deviceGen: DeviceGeneration,
                   expectedSeq: UInt64, wakeAttempt: AttemptToken, nextTickS: Double, lastFrame: FrameId?)
    case needsSnapshot(reason: SnapshotReason, surfaceGen: SurfaceGeneration,
                       deviceGen: DeviceGeneration, expectedSeq: UInt64)
    case stopped

    public var nextWake: (attempt: AttemptToken, atS: Double)? {
        if case let .animating(_, _, _, _, token, time, _) = self { return (token, time) }
        return nil
    }

    public var isIdle: Bool { if case .idle = self { return true }; return false }
    public var isAnimating: Bool { nextWake != nil }
    public var needsSnapshot: Bool { if case .needsSnapshot = self { return true }; return false }
    public var isStopped: Bool { self == .stopped }

    fileprivate var generations: (surface: SurfaceGeneration, device: DeviceGeneration, expected: UInt64) {
        switch self {
        case .uninitialized, .stopped: (0, 0, 0)
        case let .idle(_, sg, dg, seq, _), let .animating(_, sg, dg, seq, _, _, _),
             let .needsSnapshot(_, sg, dg, seq): (sg, dg, seq)
        }
    }

    fileprivate var lastFrame: FrameId? {
        switch self {
        case let .idle(_, _, _, _, id), let .animating(_, _, _, _, _, _, id): id
        default: nil
        }
    }

    func acceptsSnapshot(surfaceGen: SurfaceGeneration, deviceGen: DeviceGeneration) -> Bool {
        !isStopped && surfaceGen >= generations.surface && deviceGen >= generations.device
    }

    func checkPatch(seqStart: UInt64, seqEnd: UInt64, surfaceGen: SurfaceGeneration,
                    deviceGen: DeviceGeneration) throws(PatchApplyError) {
        switch self {
        case .stopped: throw .stopped
        case .uninitialized: throw .needsSnapshot(.uninitialized)
        case let .needsSnapshot(reason, _, _, _): throw .needsSnapshot(reason)
        case .idle, .animating: break
        }
        let (surface, device, expected) = generations
        guard deviceGen == device else { throw .staleDevice(expected: device, got: deviceGen) }
        guard surfaceGen == surface else { throw .staleSurface(expected: surface, got: surfaceGen) }
        guard seqEnd >= seqStart, seqStart == expected else {
            throw .needsSnapshot(.sequenceGap(expected: expected, got: seqStart))
        }
    }

    mutating func recordEmittedFrame(_ id: FrameId) {
        switch self {
        case let .idle(scene, sg, dg, seq, _):
            self = .idle(sceneGen: scene, surfaceGen: sg, deviceGen: dg, expectedSeq: seq, lastFrame: id)
        case let .animating(scene, sg, dg, seq, token, time, _):
            self = .animating(sceneGen: scene, surfaceGen: sg, deviceGen: dg, expectedSeq: seq,
                              wakeAttempt: token, nextTickS: time, lastFrame: id)
        default: break
        }
    }
}

public enum PresentEvent: Sendable, Equatable {
    case applySnapshot(snapshotGen: SceneGeneration, surfaceGen: SurfaceGeneration, deviceGen: DeviceGeneration,
                       nextSeq: UInt64, hasMotion: Bool, nowS: Double, intervalS: Double)
    case applyPatch(seqStart: UInt64, seqEnd: UInt64, nextSceneGen: SceneGeneration, surfaceGen: SurfaceGeneration,
                    deviceGen: DeviceGeneration, hasMotion: Bool, nowS: Double, intervalS: Double)
    case channelOverflow
    case surfaceChanged(surfaceGen: SurfaceGeneration)
    case deviceLost(deviceGen: DeviceGeneration)
    case requestExplicitSnapshot
    case tick(attempt: AttemptToken, nowS: Double, frameId: FrameId, stillMoving: Bool, intervalS: Double)
    case presentConfirmed(frameId: FrameId, actualPresentS: Double)
    case presentDiscarded(frameId: FrameId)
    case shutdown
}

public enum PresentEffect: Sendable, Equatable {
    case commitSnapshot
    case emitFrame(nowS: Double)
    case scheduleTick(attempt: AttemptToken, atS: Double)
    case cancelTick
    case requestSnapshot(reason: SnapshotReason)
    case notifySettled(frameId: FrameId, atS: Double)
    case recordConfirmed(frameId: FrameId, actualPresentS: Double)
    case recordDiscarded(frameId: FrameId)
    case invalidateSurface(surfaceGen: SurfaceGeneration)
    case invalidateDevice(deviceGen: DeviceGeneration)
    case releaseAllResources
}

public func stepPresent(_ seq: inout Seq, state: inout PresentState, event: PresentEvent) -> Effects<PresentEffect> {
    var effects = Effects<PresentEffect>()
    guard !state.isStopped else { return effects }
    let wasAnimating = state.isAnimating
    let (surface, device, expected) = state.generations

    func park(_ reason: SnapshotReason, surfaceGen: SurfaceGeneration, deviceGen: DeviceGeneration,
              expectedSeq: UInt64, invalidate: PresentEffect? = nil) {
        if wasAnimating { effects.push(.cancelTick) }
        if let invalidate { effects.push(invalidate) }
        effects.push(.requestSnapshot(reason: reason))
        state = .needsSnapshot(reason: reason, surfaceGen: surfaceGen, deviceGen: deviceGen, expectedSeq: expectedSeq)
    }

    func schedule(_ scene: SceneGeneration, _ sg: SurfaceGeneration, _ dg: DeviceGeneration,
                  expectedSeq: UInt64, last: FrameId?, moving: Bool, time: Double, interval: Double) {
        if moving {
            let token = seq.nextAttempt()
            let deadline = time + PresenterConfig(frameIntervalS: interval).safeIntervalS
            state = .animating(sceneGen: scene, surfaceGen: sg, deviceGen: dg, expectedSeq: expectedSeq,
                               wakeAttempt: token, nextTickS: deadline, lastFrame: last)
            effects.push(.scheduleTick(attempt: token, atS: deadline))
        } else {
            state = .idle(sceneGen: scene, surfaceGen: sg, deviceGen: dg, expectedSeq: expectedSeq, lastFrame: last)
        }
    }

    switch event {
    case .shutdown:
        if wasAnimating { effects.push(.cancelTick) }
        effects.push(.releaseAllResources)
        state = .stopped
    case let .presentConfirmed(id, time):
        effects.push(.recordConfirmed(frameId: id, actualPresentS: time))
    case let .presentDiscarded(id):
        effects.push(.recordDiscarded(frameId: id))
    case let .deviceLost(gen):
        if state == .uninitialized || gen > device {
            park(.deviceLost(deviceGen: gen), surfaceGen: surface, deviceGen: gen,
                 expectedSeq: expected, invalidate: .invalidateDevice(deviceGen: gen))
        }
    case let .surfaceChanged(gen):
        if state == .uninitialized || gen > surface {
            park(.surfaceChanged(surfaceGen: gen), surfaceGen: gen, deviceGen: device,
                 expectedSeq: expected, invalidate: .invalidateSurface(surfaceGen: gen))
        }
    case .channelOverflow:
        if state.isIdle || wasAnimating {
            park(.channelOverflow(expectedSeq: expected), surfaceGen: surface, deviceGen: device, expectedSeq: expected)
        }
    case .requestExplicitSnapshot:
        park(.explicit, surfaceGen: surface, deviceGen: device, expectedSeq: expected)
    case let .applySnapshot(scene, sg, dg, next, motion, now, interval):
        guard state.acceptsSnapshot(surfaceGen: sg, deviceGen: dg) else { break }
        let time = now.isFinite ? now : 0
        if wasAnimating && !motion { effects.push(.cancelTick) }
        effects.push(.commitSnapshot)
        effects.push(.emitFrame(nowS: time))
        schedule(scene, sg, dg, expectedSeq: next, last: nil, moving: motion, time: time, interval: interval)
    case let .applyPatch(start, end, scene, sg, dg, motion, now, interval):
        if state == .uninitialized {
            park(.uninitialized, surfaceGen: sg, deviceGen: dg, expectedSeq: start)
            break
        }
        guard !state.needsSnapshot, sg == surface, dg == device else { break }
        guard end >= start, start == expected else {
            park(.sequenceGap(expected: expected, got: start), surfaceGen: surface,
                 deviceGen: device, expectedSeq: expected)
            break
        }
        let time = now.isFinite ? now : 0
        if wasAnimating && !motion { effects.push(.cancelTick) }
        effects.push(.emitFrame(nowS: time))
        schedule(scene, sg, dg, expectedSeq: end &+ 1, last: state.lastFrame,
                 moving: motion, time: time, interval: interval)
    case let .tick(attempt, now, id, moving, interval):
        guard case let .animating(scene, sg, dg, next, current, _, _) = state, attempt == current else { break }
        let time = now.isFinite ? now : 0
        schedule(scene, sg, dg, expectedSeq: next, last: id, moving: moving, time: time, interval: interval)
        if !moving {
            effects.push(.cancelTick)
            effects.push(.notifySettled(frameId: id, atS: time))
        }
    }
    return effects
}
