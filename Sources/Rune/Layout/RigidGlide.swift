import RuneMotion

extension PixelSnap {
    static let rigidSettle = 0.08
    static let rigidEpsilon: Float = 1.0 / 256
    static let rigidReleasePx: Float = 1

    /// A rigid translation keeps its previous pixel rounding as motion starts,
    /// then releases it over the first device pixel of travel. Each axis can
    /// settle independently when a trackpad or wheel updates the other one.
    struct RigidAxis: Sendable {
        enum Phase: Sendable, Equatable {
            case rest
            case moving(from: Float, to: Float, travel: Float, release: Float, held: Bool)
            case settling(from: Float, since: Double)
        }
        var raw: Float
        var correction: Float
        var phase: Phase
        var snapped = false
        var active: Bool { phase != .rest }
        private var atRest: Float { PixelSnap.roundHalfUp(raw) - raw }

        init(_ raw: Float, moving: Bool, seed: Bool, held: Bool, target: Float?) {
            self.raw = raw
            let rest = PixelSnap.roundHalfUp(raw) - raw
            correction = seed ? 0 : moving ? Self.significant(rest) : rest
            if moving {
                let end = held ? Self.targetCorrection(target, fallback: correction) : 0
                let span = held ? Self.span(to: target, from: raw) : rigidReleasePx
                phase = .moving(from: correction, to: end, travel: seed ? rigidReleasePx : 0,
                                release: span, held: held)
            } else {
                phase = .rest
            }
        }

        private static func significant(_ correction: Float) -> Float {
            abs(correction) < rigidEpsilon ? 0 : correction
        }

        mutating func rest() {
            phase = .rest
            correction = atRest
        }

        mutating func snap() {
            rest()
            snapped = true
        }

        mutating func advance(_ value: Float) {
            raw = value
            if phase == .rest { correction = atRest }
        }

        mutating func settle(_ time: Double, easing: inout Bool) {
            guard case .moving = phase else { return }
            if abs(atRest - correction) < rigidEpsilon {
                rest()
            } else {
                phase = .settling(from: correction, since: time)
                easing = true
            }
        }

        /// Hold the entry grid phase if the endpoint is unknown. A known
        /// destination can have a different phase. Blend toward that one in
        /// the first pixel of travel (or half the distance left on a retarget).
        private static func span(to target: Float?, from previous: Float) -> Float {
            guard let target, target.isFinite else { return rigidReleasePx }
            return min(abs(target - previous) * 0.5, rigidReleasePx)
        }

        private static func targetCorrection(_ target: Float?, fallback: Float) -> Float {
            guard let target, target.isFinite else { return fallback }
            return significant(PixelSnap.roundHalfUp(target) - target)
        }

        private mutating func glide(from: Float, to: Float, travel: Float, release: Float,
                                    held: Bool, target: Float?) {
            let arrived = held && target.map { $0.isFinite && abs($0 - raw) < rigidEpsilon } == true
            let progress = arrived || release <= rigidEpsilon ? 1 : min(max(0, travel / release), 1)
            correction = Self.significant(from + (to - from) * progress)
            phase = .moving(from: from, to: to, travel: travel, release: release, held: held)
        }

        mutating func update(_ value: Float, moving: Bool, direct: Bool, reflowOnly: Bool,
                             holdCorrection: Bool, target: Float?, wakeDirect: Bool,
                             time: Double, easing: inout Bool) {
            let previous = raw
            raw = value
            let delta = abs(value - previous)
            if snapped {
                snapped = false
                guard moving else { rest(); return }
                if holdCorrection {
                    let start = Self.significant(atRest)
                    let end = Self.targetCorrection(target, fallback: start)
                    let span = Self.span(to: target, from: previous)
                    let travel = abs(end - start) < rigidEpsilon ? 0 : min(delta, span)
                    glide(from: start, to: end, travel: travel, release: span, held: true, target: target)
                } else {
                    // A small first step across a rounding boundary still
                    // starts on the last displayed integer after a wheel tick.
                    let small = delta < rigidReleasePx
                    let start = small ? Self.significant(PixelSnap.roundHalfUp(previous) - raw) : 0
                    glide(from: start, to: 0, travel: small ? 0 : rigidReleasePx, release: rigidReleasePx,
                          held: false, target: nil)
                }
                return
            }
            if reflowOnly && phase == .rest {
                correction = atRest
                return
            }
            // A held fold can finish on a large final sample. Only a real
            // direct input should turn that last delta into another glide.
            if !moving && !holdCorrection && !direct, case .moving(_, _, _, _, true) = phase {
                settle(time, easing: &easing)
                return
            }
            if moving || (delta > rigidEpsilon && !reflowOnly) {
                let span = holdCorrection ? Self.span(to: target, from: previous) : rigidReleasePx
                switch phase {
                case .rest, .settling:
                    let end = holdCorrection ? Self.targetCorrection(target, fallback: correction) : 0
                    let travel = abs(end - correction) < rigidEpsilon ? 0 : min(delta, span)
                    glide(from: correction, to: end, travel: travel, release: span, held: holdCorrection, target: target)
                case let .moving(from, to, travel, release, _):
                    let end = holdCorrection ? Self.targetCorrection(target, fallback: to) : 0
                    if abs(end - to) >= rigidEpsilon {
                        glide(from: correction, to: end, travel: min(delta, span), release: span,
                              held: holdCorrection, target: target)
                    } else {
                        let distance = abs(to - from) < rigidEpsilon ? 0 : min(travel + delta, release)
                        glide(from: from, to: to, travel: distance, release: release,
                              held: holdCorrection, target: target)
                    }
                }
                if !moving && wakeDirect && abs(atRest - correction) >= rigidEpsilon { easing = true }
                return
            }
            switch phase {
            case .rest: correction = atRest
            case .moving: settle(time, easing: &easing)
            case let .settling(from, since):
                let x = Float(min(1, max(0, (time - since) / rigidSettle)))
                let smooth = x * x * (3 - 2 * x)
                correction = from + (atRest - from) * smooth
                if x >= 1 || abs(atRest - correction) < rigidEpsilon { rest() }
                else { easing = true }
            }
        }
    }

    struct RigidTrack: Sendable {
        var x: RigidAxis
        var y: RigidAxis
        var seen: UInt32
        var snappedYFrame: UInt32?

        init(_ raw: SIMD2<Float>, _ moving: RigidAxes, frame: UInt32, seed: Bool = false,
             held: RigidAxes = .init(), target: (x: Float?, y: Float?) = (nil, nil)) {
            x = RigidAxis(raw.x, moving: moving.x, seed: seed, held: held.x, target: target.x)
            y = RigidAxis(raw.y, moving: moving.y, seed: seed, held: held.y, target: target.y)
            seen = frame
        }
        var active: Bool { x.active || y.active }
        var activeOrSnapped: Bool { x.snapped || y.snapped || active }
    }
}

extension PixelSnap.Glides {
    private var rigidAtRest: Bool { settled || reducedMotion || cpuIntegerRigid }

    mutating func rigidGlide(_ id: NodeId, raw: SIMD2<Float>, movingHint: PixelSnap.RigidAxes,
                             directHint: PixelSnap.RigidAxes = .init(),
                             reflowOnly: PixelSnap.RigidAxes = .init(),
                             holdCorrection: PixelSnap.RigidAxes = .init(),
                             targetRaw: (x: Float?, y: Float?) = (nil, nil), wakeDirect: Bool = false)
        -> (correction: SIMD2<Float>, gliding: PixelSnap.RigidAxes) {
        if rigidAtRest {
            restRigid(id, raw: raw)
            return (.zero, .init())
        }
        var track: PixelSnap.RigidTrack
        if let existing = rigidTracks[id] {
            track = existing
            track.seen = frame
            track.x.update(raw.x, moving: movingHint.x, direct: directHint.x, reflowOnly: reflowOnly.x,
                           holdCorrection: holdCorrection.x, target: targetRaw.x,
                           wakeDirect: wakeDirect, time: t, easing: &easing)
            if track.y.snapped && !movingHint.y {
                track.snappedYFrame = frame
                snappedY = true
            }
            track.y.update(raw.y, moving: movingHint.y, direct: directHint.y, reflowOnly: reflowOnly.y,
                           holdCorrection: holdCorrection.y, target: targetRaw.y,
                           wakeDirect: wakeDirect, time: t, easing: &easing)
        } else {
            track = .init(raw, movingHint, frame: frame, held: holdCorrection, target: targetRaw)
        }
        rigidTracks[id] = track
        return (SIMD2(track.x.active ? track.x.correction : 0, track.y.active ? track.y.correction : 0),
                .init(track.x.active, track.y.active))
    }

    /// Even when painting only integer scroll offsets, record raw device
    /// coordinates. Switching back to continuous motion starts at this phase.
    mutating func restRigid(_ id: NodeId, raw: SIMD2<Float>) {
        rigidTracks[id] = .init(raw, .init(), frame: frame)
    }

    mutating func settleRigid(_ id: NodeId) {
        guard var track = rigidTracks[id] else { return }
        if rigidAtRest {
            track.x.rest()
            track.y.rest()
        } else {
            track.x.settle(t, easing: &easing)
            track.y.settle(t, easing: &easing)
        }
        rigidTracks[id] = track
    }

    func anySnappedYThisFrame() -> Bool { snappedY }

    // Remount precedes paint. The frame marker below still refers to the
    // previous sample until rigidGlide consumes this one-shot request.
    func hasPendingRigidYSnap(_ id: NodeId) -> Bool {
        rigidTracks[id]?.y.snapped == true
    }

    func snappedYThisFrame(_ id: NodeId) -> Bool {
        snappedY && rigidTracks[id]?.snappedYFrame == frame
    }

    mutating func snapRigidX(_ id: NodeId) { rigidTracks[id]?.x.snap() }
    mutating func snapRigidY(_ id: NodeId) { rigidTracks[id]?.y.snap() }
    mutating func snapRigid(_ id: NodeId) {
        snapRigidX(id)
        snapRigidY(id)
    }

    mutating func advanceRigidRaw(_ id: NodeId, raw: SIMD2<Float>) {
        guard var track = rigidTracks[id] else { return }
        track.x.advance(raw.x)
        track.y.advance(raw.y)
        track.seen = frame
        rigidTracks[id] = track
    }

    func hasRigidTrack(_ id: NodeId) -> Bool { rigidTracks[id] != nil }
    func hasActiveRigid(_ id: NodeId) -> Bool { rigidTracks[id]?.active == true }
    func hasActiveOrSnappedRigid(_ id: NodeId) -> Bool { rigidTracks[id]?.activeOrSnapped == true }
    func hasAnyActiveRigid() -> Bool { rigidTracks.values.contains { $0.activeOrSnapped } }

    mutating func seedMovingRigid(_ id: NodeId, raw: SIMD2<Float>) {
        guard !rigidAtRest && rigidTracks[id] == nil else { return }
        rigidTracks[id] = .init(raw, .init(true, true), frame: frame, seed: true)
    }
}
