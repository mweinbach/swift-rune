let maxPresenterFeedback = 1_024
let maxReleasedFences = 4_096

public enum PresenterFeedback: Sendable, Equatable {
    case snapshotRequested(reason: SnapshotReason)
    case resourcesReleased(fences: [ResourceFence])
    case scrollUpdated(ScrollReport)
    case prefetchRequested(PrefetchHint)
    case layerFallback(FallbackRejection)
    case settled(frameId: FrameId, atS: Double)

    fileprivate var priority: Int {
        switch self {
        case .scrollUpdated, .prefetchRequested: 0
        case .settled, .layerFallback: 1
        case .snapshotRequested: 2
        case .resourcesReleased: 3
        }
    }
}

/// A busy scroll must not evict the only snapshot request or release notification.
func pushPresenterFeedback(_ item: PresenterFeedback, into queue: inout [PresenterFeedback],
                           limit: Int = maxPresenterFeedback) {
    if queue.count >= max(1, limit) {
        if let i = queue.firstIndex(where: { $0.priority == 0 }) ?? queue.firstIndex(where: { $0.priority == 1 }) {
            queue.remove(at: i)
        } else if item.priority >= 2 {
            queue.remove(at: queue.firstIndex(where: { $0.priority == 2 }) ?? 0)
        } else {
            return
        }
    }
    queue.append(item)
}

/// The release channel is lossless. A soft cap applies backpressure instead of
/// losing identifiers when the host temporarily stops draining. Recheck pins
/// at drain time because a subsequent snapshot may have reused a fence.
struct ReleasedFenceQueue: Sendable {
    private var pending: [ResourceFence] = []
    private var softCap = maxReleasedFences

    var hasBackpressure: Bool { pending.count > softCap }
    var pendingCount: Int { pending.count }
    var pendingCapacity: Int { pending.capacity }

    mutating func pushFiltering(_ incoming: [ResourceFence], softCap: Int = maxReleasedFences,
                                isReleased: (ResourceFence) -> Bool) {
        guard !incoming.isEmpty else { return }
        self.softCap = max(1, softCap)
        let overflowed = hasBackpressure
        pending.append(contentsOf: incoming)
        if pending.count > 64 || overflowed { pending = dedupFences(pending) }
        if hasBackpressure || overflowed { pending.removeAll { !isReleased($0) } }
    }

    mutating func retain(softCap: Int = maxReleasedFences, isReleased: (ResourceFence) -> Bool) {
        self.softCap = max(1, softCap)
        pending.removeAll { !isReleased($0) }
    }

    mutating func drainAll(isReleased: (ResourceFence) -> Bool) -> [ResourceFence] {
        guard !pending.isEmpty else { return [] }
        let all = dedupFences(pending)
        pending = []
        return all.filter(isReleased)
    }

    mutating func drainBatch(_ limit: Int, softCap: Int = maxReleasedFences,
                             isReleased: (ResourceFence) -> Bool) -> [ResourceFence] {
        guard limit > 0, !pending.isEmpty else { return [] }
        self.softCap = max(1, softCap)
        pending = dedupFences(pending).filter(isReleased)
        let batch = Array(pending.prefix(limit))
        pending.removeFirst(batch.count)
        // Rebuilding an Array from its full-range slice can retain capacity.
        if pending.capacity > 256 && pending.count <= 64 { pending = pending.map { $0 } }
        return batch
    }
}
