/// The normal upload ring tolerates short bursts and keeps smaller chunks
/// after a sustained run of lightweight frames. Padding between writes does
/// not count toward a frame's demand.
enum StagingRing {
    static let largeChunk = 512 << 10
    static let activeSmallFlushBytes = Staging.chunkSize
    static let activeSmallFlushes = 12
    static let activeSmallKeepBytes = 1 << 20

    enum State: Equatable, Sendable {
        case burst
        case quietCounting(smallFlushes: Int)
        case smallActive

        var keepBytes: Int { self == .smallActive ? activeSmallKeepBytes : Staging.keepBytes }
        var preferSmallest: Bool { self == .smallActive }
    }

    enum Event: Equatable, Sendable {
        case largeWrite
        case flush(uploadedBytes: Int)
        case trim
    }

    enum Effect: Equatable, Sendable {
        case trimToSmallActive
    }

    @discardableResult
    static func step(_ state: inout State, event: Event) -> Effect? {
        guard case let .flush(uploadedBytes) = event, uploadedBytes <= activeSmallFlushBytes else {
            state = .burst
            return nil
        }
        switch state {
        case .burst:
            state = .quietCounting(smallFlushes: 1)
        case let .quietCounting(count):
            if count + 1 >= activeSmallFlushes {
                state = .smallActive
                return .trimToSmallActive
            }
            state = .quietCounting(smallFlushes: count + 1)
        case .smallActive:
            break
        }
        return nil
    }

    /// Drop stepping-stone buffers as the working set grows. One small
    /// companion avoids churn when a frame alternates large and small writes.
    static func consolidate(_ free: inout [ChunkState], keepSmallest: Bool,
                            retired: inout [ChunkState]) {
        let keep = keepSmallest
            ? free.indices.min(by: { free[$0].buffer.length < free[$1].buffer.length })
            : nil
        for i in free.indices.reversed() where i != keep && free[i].buffer.length < largeChunk {
            free.swapAt(i, free.count - 1)
            retired.append(free.removeLast())
        }
    }

    /// Retirements are released after unlocking the staging pool. A native
    /// buffer can own completion callbacks that re-enter the uploader.
    static func insertFree(_ chunk: ChunkState, in free: inout [ChunkState], state: State,
                           retired: inout [ChunkState]) {
        let size = chunk.buffer.length
        let budget = state.keepBytes
        guard size <= budget else { retired.append(chunk); return }
        if size >= largeChunk && !state.preferSmallest {
            let hasLarge = free.contains { $0.buffer.length >= largeChunk }
            consolidate(&free, keepSmallest: !hasLarge, retired: &retired)
        }
        var kept = free.reduce(0) { $0 + $1.buffer.length }
        while !free.isEmpty && (free.count >= Staging.keepChunks || kept + size > budget) {
            let index: Int
            if state.preferSmallest {
                guard let largest = free.indices.max(by: { free[$0].buffer.length < free[$1].buffer.length }),
                      free[largest].buffer.length > size else { break }
                index = largest
            } else {
                guard let smallest = free.indices.min(by: { free[$0].buffer.length < free[$1].buffer.length })
                else { break }
                index = smallest
            }
            kept -= free[index].buffer.length
            free.swapAt(index, free.count - 1)
            retired.append(free.removeLast())
        }
        if free.count < Staging.keepChunks && kept + size <= budget {
            free.append(chunk)
        } else {
            retired.append(chunk)
        }
    }

    static func trimFree(_ free: inout [ChunkState], maxChunks: Int, maxBytes: Int,
                         retired: inout [ChunkState]) {
        guard free.count > maxChunks || free.reduce(0, { $0 + $1.buffer.length }) > maxBytes else { return }
        free.sort { $0.buffer.length < $1.buffer.length }
        var remaining = maxBytes
        var keep = 0
        while keep < min(free.count, maxChunks), free[keep].buffer.length <= remaining {
            remaining -= free[keep].buffer.length
            keep += 1
        }
        retired.append(contentsOf: free[keep...])
        free.removeSubrange(keep...)
    }

    /// Count both warm and currently staged chunks against the small-active
    /// budget. Active chunks win ties so the next write can reuse them.
    static func trimActiveFree(_ free: inout [ChunkState], active: [ChunkState],
                               keepBytes: Int, retired: inout [ChunkState]) {
        free.sort { $0.buffer.length < $1.buffer.length }
        let ordered = active.indices
            .filter { active[$0].recyclable && active[$0].buffer.length <= keepBytes }
            .sorted { active[$0].buffer.length < active[$1].buffer.length }
        var remaining = keepBytes
        var ai = 0
        var fi = 0
        while ai + fi < Staging.keepChunks, fi < free.count || ai < ordered.count {
            let a = ai < ordered.count ? active[ordered[ai]].buffer.length : Int.max
            let f = fi < free.count ? free[fi].buffer.length : Int.max
            let size = min(a, f)
            guard size <= remaining else { break }
            remaining -= size
            if a <= f { ai += 1 } else { fi += 1 }
        }
        retired.append(contentsOf: free[fi...])
        free.removeSubrange(fi...)
        for index in ordered[ai...] { active[index].recyclable = false }
    }
}
