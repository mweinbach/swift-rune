import RuneMotion
import RunePerf

enum RingDelta: Sendable {
    case push(PresentedFrame)
    case confirm(frameId: FrameId, actualPresentS: Double)
    case discard(frameId: FrameId)
    case setTargetPresent(frameId: FrameId, targetPresentS: Double)
    case invalidateSurface(SurfaceGeneration)
    case invalidateDevice(DeviceGeneration)
    case drainAll
}

/// A slot keeps the original submitted snapshot separate from the timestamp
/// and status updated by asynchronous presentation callbacks.
private struct PresenterFrameSlot: Sendable {
    let frame: PresentedFrame
    var status: FrameStatus
    var timing: PresenterFrameTiming

    init(_ frame: PresentedFrame) {
        self.frame = frame
        status = frame.status
        timing = frame.timing
        timing.kind = status == .confirmed ? .confirmed : .predicted
    }

    var trust: HitTimestampTrust { status == .confirmed ? .confirmed : .predicted }
    var materialized: PresentedFrame {
        var copy = frame
        copy.status = status
        copy.timing = timing
        return copy
    }

    func hit(_ capture: CapturedGesture, point: Vec2, origin: Vec2, trust: HitTimestampTrust) -> HitOutcome {
        .hit(HitResult(target: capture.target, targetGeneration: capture.targetGeneration, layer: capture.layer,
                       layerGeneration: capture.layerGeneration, frameId: frame.frameId, sceneGen: frame.sceneGen,
                       surfaceGen: frame.surfaceGen, deviceGen: frame.deviceGen, dpiScale: frame.dpiScale,
                       windowPoint: point, localPoint: Vec2(point.x - origin.x, point.y - origin.y), trust: trust))
    }
}

/// Bounded display history. Selection prefers a confirmed frame until its
/// confirmation lags too far behind a more recent predicted frame.
public struct PresentedFrameRing: Sendable {
    private static let gauge = MemoryGauge.heap("rune.present.history")
    private var lease = MemoryLease.empty(gauge: Self.gauge)
    private var slots: [PresenterFrameSlot] = []
    private var evictedAny = false
    private var currentSurfaceGen: SurfaceGeneration = 0
    private var currentDeviceGen: DeviceGeneration = 0
    private let maxExtrapolationS: Double
    private let maxConfirmLagS: Double
    private let countSharedFrames: Bool
    public let capacity: Int

    public init(capacity: Int = DEFAULT_HISTORY_CAPACITY,
                maxExtrapolationS: Double = DEFAULT_MAX_EXTRAPOLATION_S,
                maxConfirmLagS: Double = DEFAULT_MAX_CONFIRM_LAG_S, countSharedFrames: Bool = true) {
        let config = PresenterConfig(historyCapacity: capacity, maxConfirmLagS: maxConfirmLagS,
                                     maxExtrapolationS: maxExtrapolationS)
        self.capacity = config.safeHistoryCapacity
        self.maxExtrapolationS = config.safeMaxExtrapolationS
        self.maxConfirmLagS = config.safeMaxConfirmLagS
        self.countSharedFrames = countSharedFrames
        slots.reserveCapacity(self.capacity)
    }

    public var count: Int { slots.count }
    public var isEmpty: Bool { slots.isEmpty }
    public var latest: PresentedFrame? { slots.last?.frame }

    private func slot(_ id: FrameId) -> PresenterFrameSlot? { slots.last { $0.frame.frameId == id } }

    private func submittedIndex(_ id: FrameId) -> Int? {
        guard let i = slots.lastIndex(where: { $0.frame.frameId == id }), slots[i].status == .submitted
        else { return nil }
        return i
    }

    public func get(_ id: FrameId) -> PresentedFrame? { slot(id)?.frame }
    public func statusOf(_ id: FrameId) -> FrameStatus? { slot(id)?.status }
    public func timingOf(_ id: FrameId) -> PresenterFrameTiming? { slot(id)?.timing }
    func materializeAll() -> [PresentedFrame] { slots.map(\.materialized) }

    @discardableResult
    public mutating func push(_ frame: PresentedFrame) -> PresentedFrame? {
        currentSurfaceGen = max(currentSurfaceGen, frame.surfaceGen)
        currentDeviceGen = max(currentDeviceGen, frame.deviceGen)
        let evicted: PresentedFrame?
        if slots.count >= capacity {
            evictedAny = true
            evicted = slots.removeFirst().frame
        } else {
            evicted = nil
        }
        slots.append(PresenterFrameSlot(frame))
        updateGauge()
        return evicted
    }

    @discardableResult
    public mutating func setTargetPresent(_ frameId: FrameId, targetPresentS: Double) -> Bool {
        guard targetPresentS.isFinite, let i = submittedIndex(frameId) else { return false }
        slots[i].timing.targetPresentS = targetPresentS
        return true
    }

    @discardableResult
    public mutating func confirm(_ frameId: FrameId, actualPresentS: Double) -> Bool {
        guard actualPresentS.isFinite, let i = submittedIndex(frameId) else { return false }
        slots[i].status = .confirmed
        slots[i].timing.confirmedPresentS = actualPresentS
        slots[i].timing.kind = .confirmed
        return true
    }

    @discardableResult
    public mutating func discard(_ frameId: FrameId) -> Bool {
        guard let i = submittedIndex(frameId) else { return false }
        slots[i].status = .discarded
        return true
    }

    public mutating func invalidateSurface(_ generation: SurfaceGeneration) {
        currentSurfaceGen = max(currentSurfaceGen, generation)
        let target = currentSurfaceGen
        slots.removeAll { $0.frame.surfaceGen != target }
        updateGauge()
    }

    public mutating func invalidateDevice(_ generation: DeviceGeneration) {
        currentDeviceGen = max(currentDeviceGen, generation)
        let target = currentDeviceGen
        slots.removeAll { $0.frame.deviceGen != target }
        updateGauge()
    }

    public mutating func clear() {
        slots.removeAll(keepingCapacity: true)
        updateGauge()
    }

    mutating func applyDelta(_ delta: RingDelta) {
        switch delta {
        case let .push(frame): push(frame)
        case let .confirm(id, time): confirm(id, actualPresentS: time)
        case let .discard(id): discard(id)
        case let .setTargetPresent(id, time): setTargetPresent(id, targetPresentS: time)
        case let .invalidateSurface(gen): invalidateSurface(gen)
        case let .invalidateDevice(gen): invalidateDevice(gen)
        case .drainAll: clear()
        }
    }

    private func validateGenerations(_ device: DeviceGeneration?, _ surface: SurfaceGeneration?)
        throws(HitRejectReason) {
        if let device, device != currentDeviceGen {
            throw .staleDeviceGeneration(expected: device, actual: currentDeviceGen)
        }
        if let surface, surface != currentSurfaceGen {
            throw .staleSurfaceGeneration(expected: surface, actual: currentSurfaceGen)
        }
    }

    private func checkQuery(_ query: HitQuery) throws(HitRejectReason) {
        guard query.point.x.isFinite, query.point.y.isFinite, query.eventTimeS.isFinite else { throw .invalidInput }
        try validateGenerations(query.expectedDeviceGen, query.expectedSurfaceGen)
    }

    private func selectSlot(_ query: HitQuery) throws(HitRejectReason) -> PresenterFrameSlot {
        if let id = query.frameHint {
            guard let chosen = slot(id) else { throw .frameNotFound(frameId: id) }
            guard chosen.status != .discarded else { throw .frameDiscarded(frameId: id) }
            try validateGenerations(chosen.frame.deviceGen, chosen.frame.surfaceGen)
            guard chosen.status == .confirmed || query.allowPredictedFallback else { throw .unconfirmedFrameOnly }
            let time = chosen.timing.displayTimeS
            if time > query.eventTimeS {
                throw .futureFrameHint(frameId: id, eventTimeS: query.eventTimeS, frameTimeS: time)
            }
            return chosen
        }

        var confirmed: PresenterFrameSlot?, submitted: PresenterFrameSlot?, oldest: Double?
        for candidate in slots {
            guard candidate.status != .discarded, candidate.frame.surfaceGen == currentSurfaceGen,
                  candidate.frame.deviceGen == currentDeviceGen else { continue }
            let time = candidate.timing.displayTimeS
            oldest = min(oldest ?? time, time)
            if time > query.eventTimeS { continue }
            func better(than other: PresenterFrameSlot?) -> Bool {
                guard let other else { return true }
                return (candidate.frame.frameId, time) > (other.frame.frameId, other.timing.displayTimeS)
            }
            switch candidate.status {
            case .confirmed where better(than: confirmed): confirmed = candidate
            case .submitted where better(than: submitted): submitted = candidate
            default: break
            }
        }
        if let confirmed {
            if query.allowPredictedFallback, let submitted, submitted.frame.frameId > confirmed.frame.frameId,
               query.eventTimeS - confirmed.timing.displayTimeS > maxConfirmLagS { return submitted }
            return confirmed
        }
        if let submitted {
            guard query.allowPredictedFallback else { throw .unconfirmedFrameOnly }
            return submitted
        }
        if let oldest, evictedAny, query.eventTimeS < oldest {
            throw .historyEvicted(eventTimeS: query.eventTimeS, oldestTimeS: oldest)
        }
        throw .noPresentedFrame
    }

    func selectFrameForQuery(_ query: HitQuery) throws(HitRejectReason) -> (PresentedFrame, HitTimestampTrust) {
        try checkQuery(query)
        let selected = try selectSlot(query)
        return (selected.frame, selected.trust)
    }

    public func hitTest(_ query: HitQuery, targets: TargetRegistry) -> HitOutcome {
        do {
            try checkQuery(query)
            let rejectStale = query.staleness == .rejectStaleTargets
            if rejectStale {
                if let (target, expected) = query.expectedTarget { try targets.checkTarget(target, expected: expected) }
                if case let .capturedMove(capture) = query.kind {
                    try targets.checkLayer(capture.layer, expected: capture.layerGeneration)
                    try targets.checkTarget(capture.target, expected: capture.targetGeneration)
                }
            }
            let selected = try selectSlot(query)
            if case let .capturedMove(capture) = query.kind {
                return try resolveCapture(capture, at: selected, query: query)
            }
            for entry in selected.frame.hitOrder where entry.clippedRect.contains(query.point) {
                if rejectStale {
                    try targets.checkLayer(entry.layer, expected: entry.layerGeneration)
                    try targets.checkTarget(entry.target, expected: entry.targetGeneration)
                }
                let capture = CapturedGesture(target: entry.target, targetGeneration: entry.targetGeneration,
                                              layer: entry.layer, layerGeneration: entry.layerGeneration)
                return selected.hit(capture, point: query.point, origin: entry.localOrigin, trust: selected.trust)
            }
            return .miss(frameId: selected.frame.frameId, trust: selected.trust)
        } catch {
            return .rejected(error)
        }
    }

    /// Captured motion can continue outside a visible clip. Extrapolate the
    /// captured target only and stop scrolling at committed content boundaries.
    private func resolveCapture(_ capture: CapturedGesture, at slot: PresenterFrameSlot, query: HitQuery)
        throws(HitRejectReason) -> HitOutcome {
        let frame = slot.frame
        let sample = frame.layer(capture.layer)
        var origin: Vec2
        func checkLayer(_ current: TargetGeneration) throws(HitRejectReason) {
            if current != capture.layerGeneration {
                throw .staleLayerGeneration(layer: capture.layer, expected: capture.layerGeneration, current: current)
            }
        }
        if let hit = frame.hitOrder.first(where: { $0.layer == capture.layer && $0.target == capture.target }) {
            try checkLayer(hit.layerGeneration)
            guard hit.targetGeneration == capture.targetGeneration else {
                throw .staleTargetGeneration(target: capture.target, expected: capture.targetGeneration,
                                             current: hit.targetGeneration)
            }
            origin = hit.localOrigin
        } else if let local = query.capturedLocalRect, let sample {
            try checkLayer(sample.generation)
            origin = Vec2(sample.screenBounds.x - sample.snappedScrollOffset.x + local.x,
                          sample.screenBounds.y - sample.snappedScrollOffset.y + local.y)
        } else {
            return .miss(frameId: frame.frameId, trust: slot.trust)
        }
        let elapsed = max(0, query.eventTimeS - slot.timing.displayTimeS)
        let dt = min(elapsed, maxExtrapolationS)
        var trust = slot.trust
        if dt > 0, let sample, !sample.pinnedForComposition {
            let translation = Vec2(sample.translationVelocity.x * Float(dt), sample.translationVelocity.y * Float(dt))
            var scroll = Vec2.zero
            if let populated = sample.populatedScroll {
                let raw = Vec2(sample.scrollOffset.x + sample.scrollVelocity.x * Float(dt),
                               sample.scrollOffset.y + sample.scrollVelocity.y * Float(dt))
                let clamped = populated.clampOffset(raw, viewport: sample.localBounds.size).offset
                scroll = Vec2(clamped.x - sample.scrollOffset.x, clamped.y - sample.scrollOffset.y)
            }
            if translation != .zero || scroll != .zero {
                origin = Vec2(origin.x + translation.x - scroll.x, origin.y + translation.y - scroll.y)
                trust = .extrapolated(clampedDtS: dt, wasClamped: elapsed > maxExtrapolationS,
                                      baseConfirmed: slot.status == .confirmed)
            }
        }
        return slot.hit(capture, point: query.point, origin: origin, trust: trust)
    }

    public var approxHeapBytes: Int {
        let table = slots.capacity * MemoryLayout<PresenterFrameSlot>.stride
        return countSharedFrames ? slots.reduce(table) { $0 + $1.frame.approxHeapBytes } : table
    }

    private mutating func updateGauge() {
        if !isKnownUniquelyReferenced(&lease) { lease = .empty(gauge: Self.gauge) }
        lease.set(Int64(approxHeapBytes))
    }
}
