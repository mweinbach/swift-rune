extension Runecap {
    /// Discard old observations in the same order as the native v1 writer. The
    /// interval series is kept last so timing spikes survive a large view tree.
    mutating func fit(budget: Int) throws {
        enforceLimits()
        syncCounts()
        if fits(budget) { return }
        if trim(\.semanticDeltas, reason: .semanticDeltasBudget, dropped: \.droppedSemanticDeltas,
                budget: budget, write: { $0.semanticDelta($1) }) { return }
        if trim(\.observedEvents, reason: .eventsBudget, dropped: \.droppedEvents,
                budget: budget, write: { $0.observedEvent($1) }) { return }
        if trimTimeline(budget) { return }
        if trim(\.timelineElements, reason: .timelineBudget, oldestFirst: false,
                budget: budget, write: { $0.timelineElement($1) }) { return }
        if trim(\.semantic.nodes, reason: .semanticNodesBudget, dropped: \.droppedSemanticNodes,
                oldestFirst: false, budget: budget, write: { $0.semanticNode($1) }) { return }
        if trim(\.perfObservations, reason: .perfObservationsBudget, dropped: \.droppedPerfObservations,
                budget: budget, write: { $0.perfObservation($1) }) { return }
        if trim(\.frameIntervals, reason: .intervalsBudget, dropped: \.droppedIntervals,
                budget: budget, write: { $0.frameInterval($1) }) { return }
        if fits(budget) { return }

        // A retry with exactly the reported minimum must fit. Both the budget
        // and the reported encoded size contribute digits to the envelope.
        let base = measured() - String(budget).count - String(truncation.encodedBytes).count
        var minimum = base
        while true {
            let next = base + 2 * String(minimum).count
            if next == minimum { break }
            minimum = next
        }
        throw RunecapError.budgetTooSmall(required: minimum, limit: budget)
    }

    private mutating func syncCounts() {
        coverage.retainedFrames = UInt32(clamping: timelineFrames.count)
        coverage.retainedElements = UInt32(clamping: timelineElements.count)
        coverage.retainedSemanticNodes = UInt32(clamping: semantic.nodes.count)
        coverage.retainedSemanticDeltas = UInt32(clamping: semanticDeltas.count)
        coverage.retainedIntervals = UInt32(clamping: frameIntervals.count)
        coverage.retainedPerfObservations = UInt32(clamping: perfObservations.count)
        coverage.retainedEvents = UInt32(clamping: observedEvents.count)
        let ms = max(0, (timelineFrames.last?.relMS ?? 0) - (timelineFrames.first?.relMS ?? 0))
        if ms < 1e15 {
            coverage.retainedWindowSecs = (ms * 100).rounded() / 100_000
        } else {
            coverage.retainedWindowSecs = ms.isFinite ? ms / 1_000 : 0
        }
    }

    private mutating func enforceLimits() {
        discardExcess(\.semanticDeltas, max: Self.maxSemanticDeltas,
                      reason: .semanticDeltasBudget, dropped: \.droppedSemanticDeltas)
        discardExcess(\.observedEvents, max: Self.maxObservedEvents,
                      reason: .eventsBudget, dropped: \.droppedEvents)
        discardExcess(\.frameIntervals, max: Self.maxIntervals,
                      reason: .intervalsBudget, dropped: \.droppedIntervals)
        discardExcess(\.perfObservations, max: Self.maxPerfObservations,
                      reason: .perfObservationsBudget, dropped: \.droppedPerfObservations)
        if timelineFrames.count > Self.maxFrames {
            fold(frames: timelineFrames.count - Self.maxFrames)
            truncation.mark(.timelineBudget)
        }
        if timelineElements.count > Self.maxElements {
            timelineElements.removeLast(timelineElements.count - Self.maxElements)
            let known = Set(timelineElements.map(\.id))
            for i in timelineFrames.indices {
                timelineFrames[i].deltas.removeAll { !known.contains($0.id) }
            }
            truncation.mark(.timelineBudget)
        }
        discardExcess(\.semantic.nodes, max: Self.maxSemanticNodes, reason: .semanticNodesBudget,
                      dropped: \.droppedSemanticNodes, oldestFirst: false)
        if unsupportedFeatures.count > Self.maxUnsupportedFeatures {
            unsupportedFeatures.removeLast(unsupportedFeatures.count - Self.maxUnsupportedFeatures)
            truncation.truncated = true
        }
    }

    private mutating func discardExcess<T>(
        _ path: WritableKeyPath<Runecap, [T]>, max count: Int, reason: TruncationReason,
        dropped: WritableKeyPath<Coverage, UInt64>, oldestFirst: Bool = true
    ) {
        let n = self[keyPath: path].count - count
        if n > 0 { discard(path, n, reason, dropped, oldestFirst) }
    }

    private mutating func discard<T>(
        _ path: WritableKeyPath<Runecap, [T]>, _ n: Int, _ reason: TruncationReason,
        _ dropped: WritableKeyPath<Coverage, UInt64>?, _ oldestFirst: Bool
    ) {
        if oldestFirst { self[keyPath: path].removeFirst(n) }
        else { self[keyPath: path].removeLast(n) }
        if let dropped { coverage[keyPath: dropped].addClamped(n) }
        truncation.mark(reason)
    }

    private func measured(limit: Int = .max) -> Int {
        var writer = RunecapJSONWriter(limit: max(0, limit - Self.headerLength))
        writer.runecap(self)
        return writer.count + Self.headerLength
    }

    private func total(limit: Int = .max) -> Int {
        let count = measured(limit: limit)
        let base = count - String(truncation.encodedBytes).count
        var result = base + 1
        while true {
            let next = base + String(result).count
            if next == result { return result }
            result = next
        }
    }

    private mutating func fits(_ budget: Int) -> Bool {
        let count = total(limit: budget)
        if count > budget { return false }
        truncation.encodedBytes = count
        return true
    }

    private func overhead(_ reason: TruncationReason, _ budget: Int) -> Int {
        let newReason = truncation.reasons.contains(reason) ? 0 :
            reason.rawValue.utf8.count + 2 + (truncation.reasons.isEmpty ? 0 : 1) - (truncation.truncated ? 0 : 1)
        return newReason + max(0, String(budget).count - String(truncation.encodedBytes).count)
    }

    private mutating func trim<T>(
        _ path: WritableKeyPath<Runecap, [T]>, reason: TruncationReason,
        dropped: WritableKeyPath<Coverage, UInt64>? = nil, oldestFirst: Bool = true, budget: Int,
        write: (inout RunecapJSONWriter, T) -> Void
    ) -> Bool {
        let n = self[keyPath: path].count
        guard n > 0 else { return false }
        var other = self
        other[keyPath: path] = []
        let overheadBytes = other.measured(limit: budget + 64)
        var keep = 0
        if overheadBytes <= budget + 64 {
            let available = budget - overheadBytes - overhead(reason, budget)
            var used = 0
            for i in 0..<n {
                var item = RunecapJSONWriter(limit: max(0, available - used))
                write(&item, self[keyPath: path][oldestFirst ? n - 1 - i : i])
                used += item.count + (i == 0 ? 0 : 1)
                if used > available { break }
                keep += 1
            }
        }
        discard(path, max(1, n - keep), reason, dropped, oldestFirst)
        syncCounts()
        while !fits(budget) {
            let count = self[keyPath: path].count
            guard count > 0 else { return false }
            let excess = total() - budget
            var bytes = 0
            var drop = 0
            for i in 0..<count {
                var item = RunecapJSONWriter()
                write(&item, self[keyPath: path][oldestFirst ? i : count - i - 1])
                bytes += item.count + (i + 1 == count ? 0 : 1)
                drop += 1
                if bytes >= excess { break }
            }
            discard(path, drop, reason, dropped, oldestFirst)
            syncCounts()
        }
        return true
    }

    /// Apply each discarded change to the initial vector. IDs can be sparse,
    /// so the index scales with the number of entries rather than the largest ID.
    private mutating func fold(frames count: Int) {
        var index: [UInt32: Int] = [:]
        index.reserveCapacity(timelineElements.count)
        for (i, el) in timelineElements.enumerated() where index[el.id] == nil { index[el.id] = i }
        for frame in timelineFrames.prefix(count) {
            for delta in frame.deltas {
                guard let i = index[delta.id] else { continue }
                timelineElements[i].initialQ = delta.applying(to: timelineElements[i].initialQ)
            }
        }
        timelineFrames.removeFirst(count)
        coverage.droppedOldestFrames.addClamped(count)
        var keep = Set<UInt32>()
        for el in timelineElements where el.initialQ != nil { keep.insert(el.id) }
        for frame in timelineFrames {
            for delta in frame.deltas { keep.insert(delta.id) }
        }
        timelineElements.removeAll { !keep.contains($0.id) }
    }

    private mutating func trimTimeline(_ budget: Int) -> Bool {
        guard !timelineFrames.isEmpty else { return false }
        var other = self
        other.timelineFrames = []
        other.timelineElements = []
        let fixed = other.measured(limit: budget + 64)
        if fixed > budget + 64 {
            coverage.droppedOldestFrames.addClamped(timelineFrames.count)
            timelineFrames = []
            timelineElements = []
            truncation.mark(.timelineBudget)
            syncCounts()
            return false
        }
        let available = budget + 64 - fixed
        var used = 0
        var sizes: [Int] = []
        for frame in timelineFrames.reversed() {
            var item = RunecapJSONWriter(limit: available - used)
            item.timelineFrame(frame)
            used += item.count + (sizes.isEmpty ? 0 : 1)
            if used > available { break }
            sizes.append(item.count)
        }
        if sizes.count < timelineFrames.count {
            fold(frames: timelineFrames.count - sizes.count)
            truncation.mark(.timelineBudget)
            syncCounts()
        }

        var previous = Int.max
        var slow = 0
        while !fits(budget) {
            let remaining = timelineFrames.count
            guard remaining > 0 else { return false }
            let current = total()
            let excess = current - budget
            let target = excess + overhead(.timelineBudget, budget)
            var freed = 0
            var drop = 0
            while drop < remaining && freed < target {
                freed += sizes[remaining - drop - 1] + (drop + 1 < remaining ? 1 : 0)
                drop += 1
            }
            // One-bit changes can grow the initial vector faster than old
            // frames shrink. Bound the work even for such adversarial input.
            if previous != .max {
                slow = current >= previous || (previous - current) * 4 < excess ? slow + 1 : 0
                if current >= previous || slow >= 3 { drop = max(drop, remaining / 2) }
            }
            previous = current
            fold(frames: max(1, drop))
            truncation.mark(.timelineBudget)
            syncCounts()
        }
        return true
    }
}

extension UInt64 {
    mutating func addClamped(_ n: Int) {
        let (value, overflow) = addingReportingOverflow(UInt64(clamping: n))
        self = overflow ? .max : value
    }
}
