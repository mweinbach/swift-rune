import Foundation
import RuneMotion

/// Sampled presentation values from an active `LoopTrack`.
struct LoopSampleResult {
    var opacity: Float = 1.0
    var scale: Float = 1.0
    var rotation: Float = 0.0
    var offset: Vec2 = .zero
    var conicAngle: Float = 0
    var dashPhase: Float = 0
}

extension LoopTrack {
    /// An essential track can run under reduced motion. A held one may
    /// still need a frame while its cooling envelope lands.
    func runs(at now: Double, reducedMotion: Bool) -> Bool {
        held(reducedMotion) ? !heldStill(at: now, reducedMotion: reducedMotion) : isActive(at: now)
    }
}

/// Tracks active `LoopSpec` / `Cycle` / `MotionSequence` presentation tracks for mounted nodes.
struct LoopRuntime {
    internal var entries: [NodeId: LoopSpec] = [:]
    internal var timesEntries: [NodeId: UInt32] = [:]
    var tracks: [NodeId: LoopTrack] = [:]

    mutating func sync(
        specs: [(id: NodeId, spec: LoopSpec)],
        times: [NodeId: UInt32] = [:],
        startFor: (NodeId) -> Double,
        timeFor: (NodeId) -> Double? = { _ in nil },
        sceneContains: (NodeId) -> Bool,
        reducedMotion: Bool,
        cut: Bool
    ) {
        entries = entries.filter { sceneContains($0.key) }
        timesEntries = timesEntries.filter { sceneContains($0.key) }
        tracks = tracks.filter { sceneContains($0.key) }
        var seen = Set<NodeId>(minimumCapacity: specs.count)
        for (id, spec) in specs {
            seen.insert(id)
            let nodeStart = startFor(id)
            let limit = times[id]
            var track: LoopTrack
            if let existing = tracks[id] {
                track = existing
                // Only slides, conic sweeps and dashes use the repeat count.
                // Retiming an unrelated loop preserves its phase.
                let now = timeFor(id) ?? nodeStart
                track.retimeWithTimesAt(spec: spec, times: limit, at: now, start: nodeStart)
                track.setEnabled(true, at: now, snap: cut || track.held(reducedMotion))
            } else if let limit {
                track = LoopTrack.withTimes(spec, times: limit, now: nodeStart)
            } else {
                track = LoopTrack(spec: spec, now: nodeStart)
            }
            if cut || track.held(reducedMotion) { track.finish() }
            entries[id] = spec
            timesEntries[id] = track.times
            tracks[id] = track
        }
        for id in Array(tracks.keys) where !seen.contains(id) {
            if sceneContains(id) {
                let nodeStart = timeFor(id) ?? startFor(id)
                let snap = cut || held(id, reducedMotion: reducedMotion)
                tracks[id]?.setEnabled(false, at: nodeStart, snap: snap)
                if cut { tracks[id]?.finish() }
            } else {
                tracks.removeValue(forKey: id)
                entries.removeValue(forKey: id)
                timesEntries.removeValue(forKey: id)
            }
        }
    }

    func held(_ id: NodeId, reducedMotion: Bool) -> Bool {
        reducedMotion && tracks[id]?.spec.essential != true
    }

    func runs(_ id: NodeId, at now: Double, reducedMotion: Bool) -> Bool {
        tracks[id]?.runs(at: now, reducedMotion: reducedMotion) == true
    }

    mutating func settleAll(at now: Double) {
        _ = now
        for id in tracks.keys {
            tracks[id]?.finish()
        }
    }

    func sample(id: NodeId, nodeSize: Vec2, at now: Double, wall: Double? = nil, reducedMotion: Bool) -> LoopSampleResult? {
        guard let spec = entries[id], let track = tracks[id] else { return nil }
        let val = track.sampleAt(now: now, wall: wall ?? now, reduced: reducedMotion)
        var res = LoopSampleResult()
        switch spec.kind {
        case .rotation, .rotationPaced:
            res.rotation = val
        case .conicAngle, .conicAnglePaced:
            res.conicAngle = val
        case .dashPhase, .dashPhasePaced:
            res.dashPhase = val
        case .opacity, .opacityCycle:
            res.opacity = val
        case .sequence:
            res.opacity = val
            res.scale = track.pose(at: now, reduced: reducedMotion)?.scale ?? 1.0
        case .scale, .scalePaced:
            res.scale = track.scale(at: now, reduced: reducedMotion) ?? 1.0
        case .shadow:
            // Shadow keyframes drive the first box shadow (`shadowPose`), not the node pose.
            break
        case .slide, .slideEased, .slidePaced:
            if let frac = track.offset(at: now, reduced: reducedMotion) {
                res.offset = Vec2(frac.x * nodeSize.x, frac.y * nodeSize.y)
            }
        }
        return res
    }

    func hasActiveLoops(nodeTime: (NodeId) -> Double, wall: Double, reducedMotion: Bool) -> Bool {
        for (id, track) in tracks {
            if case .opacityCycle = entries[id]?.kind {
                continue
            }
            if track.runs(at: nodeTime(id), reducedMotion: reducedMotion) {
                return true
            }
        }
        _ = wall
        return false
    }

    func isSlideActive(id: NodeId, nodeTime: Double, reducedMotion: Bool) -> Bool {
        guard let spec = entries[id], let track = tracks[id] else { return false }
        switch spec.kind {
        case .slide, .slideEased, .slidePaced:
            return track.runs(at: nodeTime, reducedMotion: reducedMotion)
        default:
            return false
        }
    }

    func nextFrameInterval(reducedMotion: Bool) -> Double? {
        var best: Double? = nil
        for (id, track) in tracks {
            if track.held(reducedMotion) { continue }
            if let interval = track.frameInterval() {
                best = best.map { min($0, interval) } ?? interval
            } else if case .sequence = entries[id]?.kind {
                let step = 1.0 / 60.0
                best = best.map { min($0, step) } ?? step
            }
        }
        return best
    }
}
