/// Correlates a batch of one-shot callbacks with a platform presentation
/// token. Wayland commits can supersede one another, so all in-flight
/// tokens for a batch remain eligible until the first successful feedback.
struct AfterPresentedTracker {
    enum Wait: Equatable {
        case waylandPresentation(UInt64)
        case waylandFrame(UInt64)
        case drawable(UInt64)
        case nextTurn(ready: Bool)

        static func waylandLayer(presentation: UInt64?, frame: UInt64?) -> Self? {
            presentation.map(Self.waylandPresentation) ?? frame.map(Self.waylandFrame)
        }
    }

    private enum Tracked {
        case wayland(sequences: [UInt64], retries: UInt8)
        case frame(UInt64)
        case drawable(UInt64)
        case nextTurn(ready: Bool)

        init(_ wait: Wait) {
            switch wait {
            case .waylandPresentation(let seq): self = .wayland(sequences: [seq], retries: 0)
            case .waylandFrame(let id): self = .frame(id)
            case .drawable(let seq): self = .drawable(seq)
            case .nextTurn(let ready): self = .nextTurn(ready: ready)
            }
        }
    }

    typealias Answer = AfterPresentedQueue.Answer
    static let maxPending = 64
    private struct Batch {
        var wait: Tracked
        let ids: [UInt64]
    }
    private var batches: [Batch] = []
    var isEmpty: Bool { batches.isEmpty }
    var count: Int { batches.count }
    var hasPendingWaylandPresentation: Bool {
        batches.contains { if case .wayland = $0.wait { true } else { false } }
    }
    var hasInFlightWaylandPresentation: Bool {
        batches.contains { entry in
            if case .wayland(let seqs, _) = entry.wait { !seqs.isEmpty } else { false }
        }
    }
    var hasPendingDrawable: Bool {
        batches.contains { if case .drawable = $0.wait { true } else { false } }
    }

    /// Evictions are returned so the owner can deliver `.discarded`.
    mutating func push(_ wait: Wait, ids: [UInt64]) -> [UInt64] {
        guard !ids.isEmpty else { return [] }
        let evicted = batches.count == Self.maxPending ? batches.removeFirst().ids : []
        batches.append(Batch(wait: Tracked(wait), ids: ids))
        return evicted
    }

    mutating func rearmWaylandPresentation(_ seq: UInt64) {
        for i in batches.indices {
            guard case .wayland(var sequences, let retries) = batches[i].wait,
                  !sequences.contains(seq) else { continue }
            if sequences.count == Self.maxPending { sequences.removeFirst() }
            sequences.append(seq)
            batches[i].wait = .wayland(sequences: sequences, retries: retries)
        }
    }

    /// Coalesce all abandoned batches into one retry, and only when no
    /// other real compositor feedback can still resolve them.
    mutating func claimWaylandDiscardRetry() -> Bool {
        guard !hasInFlightWaylandPresentation else { return false }
        var claimed = false
        for i in batches.indices {
            guard case .wayland(let sequences, 0) = batches[i].wait, sequences.isEmpty else { continue }
            batches[i].wait = .wayland(sequences: [], retries: 1)
            claimed = true
        }
        return claimed
    }

    mutating func onNewTurn() {
        for i in batches.indices {
            if case .nextTurn = batches[i].wait { batches[i].wait = .nextTurn(ready: true) }
        }
    }

    mutating func takeReadyNextTurn(into answers: inout [Answer]) {
        complete(.presented(nil), into: &answers) {
            if case .nextTurn(true) = $0 { true } else { false }
        }
    }

    mutating func completeWaylandPresentation(_ seq: UInt64, outcome: PresentedOutcome, into answers: inout [Answer]) {
        if outcome.isPresented {
            complete(outcome, into: &answers) { wait in
                if case .wayland(let sequences, _) = wait { sequences.contains(seq) } else { false }
            }
        } else {
            for i in batches.indices {
                guard case .wayland(var sequences, let retries) = batches[i].wait,
                      let index = sequences.firstIndex(of: seq) else { continue }
                sequences.remove(at: index)
                batches[i].wait = .wayland(sequences: sequences, retries: retries)
            }
        }
    }

    mutating func completeWaylandFrame(_ id: UInt64, into answers: inout [Answer]) {
        complete(.presented(nil), into: &answers) {
            if case .frame(id) = $0 { true } else { false }
        }
    }

    mutating func completeDrawable(_ seq: UInt64, outcome: PresentedOutcome, into answers: inout [Answer]) {
        complete(outcome, into: &answers) {
            if case .drawable(seq) = $0 { true } else { false }
        }
    }

    func extendWaitingDrawables(_ drawables: inout [UInt64]) {
        for entry in batches {
            if case .drawable(let seq) = entry.wait, !drawables.contains(seq) { drawables.append(seq) }
        }
    }

    mutating func resolveDrawablesWithoutClock(into answers: inout [Answer]) {
        complete(.presented(nil), into: &answers) {
            if case .drawable = $0 { true } else { false }
        }
    }

    mutating func discardAll(into answers: inout [Answer]) {
        complete(.discarded, into: &answers) { _ in true }
    }

    mutating func clear() { batches.removeAll() }

    private mutating func complete(_ outcome: PresentedOutcome, into answers: inout [Answer],
                                   matching: (Tracked) -> Bool) {
        batches.removeAll { entry in
            guard matching(entry.wait) else { return false }
            for id in entry.ids { answers.append((id, outcome)) }
            return true
        }
    }
}
