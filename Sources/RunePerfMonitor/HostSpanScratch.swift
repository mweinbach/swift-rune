import Rune

/// Protected by the handle's lock. No app callback runs under that lock.
final class HostSpanScratch {
    private enum Phase {
        case idle, collecting, closed, invalid, detached
    }
    private let owner = HostSpanOwner()
    private var phase = Phase.idle
    private var stageStack = SIMD64<UInt8>.zero
    private var spanIDs = SIMD16<UInt8>.zero
    private var spanStages = SIMD16<UInt8>.zero
    private var spanEntries = SIMD16<UInt32>.zero
    private var accumulator: [SIMD16<UInt64>]?
    private var dirtyStages: UInt32 = 0

    private var sequence: UInt64 = 0
    private var generation: UInt64 = 0
    private var stageDepth = 0
    private var spanDepth = 0
    private var nextEntryID: UInt32 = 1
    private var timestamp: Double = 0
    private var summary = HostSpanSummary()
    private var topSystemNs: UInt64 = 0
    private var reason: HostSpanInvalidReason = .noAttempt

    private(set) var table: HostSpanTable

    init(_ table: HostSpanTable) { self.table = table }

    var isCollecting: Bool { phase == .collecting }
    var isAccumAllocated: Bool { accumulator != nil }

    func isTokenActive(_ token: HostSpanToken) -> Bool {
        phase == .collecting && token.owner === owner && token.generation == generation && token.seq == sequence
    }

    func reset() {
        guard phase != .detached else { return }
        clearDirty()
        generation = max(1, generation &+ 1)
        phase = .idle
    }

    func releaseScratch() {
        if phase == .idle { accumulator = nil }
    }

    func detach() {
        reset()
        accumulator = nil
        phase = .detached
    }

    func setTable(_ table: HostSpanTable) -> Bool {
        guard phase != .detached, self.table != table else { return false }
        reset()
        self.table = table
        if table.isEmpty { accumulator = nil }
        return true
    }

    private func clearDirty() {
        while dirtyStages != 0 {
            let slot = dirtyStages.trailingZeroBitCount
            dirtyStages &= dirtyStages - 1
            accumulator?[slot] = .zero
        }
    }

    private func invalidate(_ reason: HostSpanInvalidReason) {
        clearDirty()
        phase = .invalid
        self.reason = reason
    }

    /// A child Rune stage suspends its parent host span. An app may open a
    /// separate span while the nested stage runs and resume the parent later.
    private func charge(to at: Double) -> Bool {
        guard at.isFinite, at >= timestamp else {
            invalidate(.nonMonotonicTimestamp)
            return false
        }
        let nanos = elapsedNanos(timestamp, at)
        timestamp = at
        guard nanos > 0, spanDepth > 0, stageDepth > 0,
              spanStages[spanDepth - 1] == stageDepth else { return true }
        let stage = Int(stageStack[stageDepth - 1])
        let span = Int(spanIDs[spanDepth - 1])
        if accumulator == nil {
            accumulator = .init(repeating: .zero, count: exportStageCount)
        }
        let next = accumulator![stage][span].addingClamped(nanos)
        accumulator![stage][span] = next
        dirtyStages |= 1 << stage
        return true
    }

    private func finalize() {
        var omitted = summary.omittedUs
        while dirtyStages != 0 {
            let slot = dirtyStages.trailingZeroBitCount
            dirtyStages &= dirtyStages - 1
            var total: UInt64 = 0
            let row = accumulator![slot]
            accumulator![slot] = .zero
            for i in 0..<table.count where row[i] != 0 {
                total = total.addingClamped(row[i])
                summary.entries.insert(
                    HostSpanEntry(stageIdx: UInt8(slot), spanId: UInt8(i), us: nanosToUsRound(row[i])),
                    omitted: &omitted
                )
            }
            let stage = slot < monitorStages.count ? monitorStages[slot] : nil
            if let stage {
                summary.stageAttributedUs[slot] = nanosToUsRound(total)
                if stage == .runtime { summary.runtimeAttributedNs = total }
            }
            if stage.map(defaultStageGroup) != .pacing {
                summary.nonPacingAttributedNs = summary.nonPacingAttributedNs.addingClamped(total)
            }
        }
        summary.omittedUs = omitted
        summary.topSystemUs = nanosToUsRound(topSystemNs)
        phase = .closed
    }

    func onStage(_ event: FrameStageEvent) {
        guard phase != .detached, let seq = event.seq else { return }
        if event.stage == .redraw && event.boundary == .begin {
            reset()
            phase = .collecting
            sequence = seq
            stageStack[0] = UInt8(stageIndex(.redraw))
            stageDepth = 1
            timestamp = event.at
            spanDepth = 0
            nextEntryID = 1
            summary = .init()
            topSystemNs = 0
            if !timestamp.isFinite { invalidate(.nonMonotonicTimestamp) }
            return
        }
        guard phase == .collecting else { return }
        guard sequence == seq else { return invalidate(.sequenceMismatch) }
        guard charge(to: event.at) else { return }
        switch event.boundary {
        case .begin:
            guard stageDepth < AttemptReducer.maxDepth else { return invalidate(.stageDepthOverflow) }
            stageStack[stageDepth] = UInt8(stageIndex(event.stage))
            stageDepth += 1
        case .end:
            guard stageDepth > 0, stageStack[stageDepth - 1] == stageIndex(event.stage) else {
                return invalidate(.unbalancedStage)
            }
            if spanDepth > 0, spanStages[spanDepth - 1] >= stageDepth {
                return invalidate(.unbalancedSpan)
            }
            stageDepth -= 1
            if stageDepth == 0 {
                guard spanDepth == 0 else { return invalidate(.unbalancedSpan) }
                finalize()
            }
        }
    }

    func onInterrupted() {
        if phase == .collecting || phase == .closed { invalidate(.interrupted) }
    }

    func enter(_ id: HostSpanId, at: Double) -> HostSpanToken? {
        guard phase == .collecting else { return nil }
        guard table.contains(id) else {
            invalidate(.unknownSpan)
            return nil
        }
        guard spanDepth < maxSpanDepth else {
            invalidate(.spanDepthOverflow)
            return nil
        }
        guard charge(to: at) else { return nil }
        let entryID = nextEntryID
        nextEntryID = max(1, nextEntryID &+ 1)
        spanIDs[spanDepth] = id.raw
        spanStages[spanDepth] = UInt8(stageDepth)
        spanEntries[spanDepth] = entryID
        let token = HostSpanToken(owner: owner, generation: generation, seq: sequence,
                                  entryID: entryID, depth: spanDepth)
        spanDepth += 1
        return token
    }

    func exit(_ token: HostSpanToken, at: Double) {
        guard isTokenActive(token) else { return }
        guard spanDepth > 0, spanDepth - 1 == token.depth,
              spanEntries[token.depth] == token.entryID, spanStages[token.depth] == stageDepth else {
            return invalidate(.unbalancedSpan)
        }
        guard charge(to: at) else { return }
        spanDepth -= 1
    }

    func notePollPass() {
        guard phase == .collecting else { return }
        summary.pollCount = summary.pollCount.addingClamped(1)
    }

    func recordSystemSample(_ name: String, duration: Duration) {
        guard phase == .collecting && !name.isEmpty else { return }
        let nanos = duration.monitorNanoseconds
        if nanos > topSystemNs {
            summary.topSystem = name
            topSystemNs = nanos
        }
    }

    func takeForEncoded(_ seq: UInt64) -> HostAttribution {
        guard phase != .detached, phase != .idle else { return .unavailable(.noAttempt) }
        guard sequence == seq else { return .unavailable(.sequenceMismatch) }
        defer { phase = .idle }
        switch phase {
        case .closed: return .available(summary)
        case .invalid: return .unavailable(reason)
        case .collecting:
            clearDirty()
            return .unavailable(.unbalancedStage)
        case .idle, .detached: return .unavailable(.noAttempt)
        }
    }
}
