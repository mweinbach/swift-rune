/// A retained range in both preorder coordinate spaces. The previous
/// ranges need not be in order when the view reorders keyed children.
typealias FlatReuseRange = (current: Range<Int>, previous: Range<Int>)

/// Scan only previous nodes outside carried ranges. Keep the common ordered
/// path allocation-free, and sort a reusable index list for permutations.
struct UncarriedNodes {
    private let spans: [FlatReuseRange]
    private let oldCount: Int
    private let newCount: Int
    private var sorted: [Range<Int>] = []
    private var cursor = 0
    private var rangeIndex = 0
    private var nextGapEnd = 0

    init(previous oldCount: Int, current newCount: Int, spans: [FlatReuseRange], scratch: inout [Range<Int>]) {
        self.spans = spans
        self.oldCount = oldCount
        self.newCount = newCount
        var last = 0
        for span in spans where valid(span) {
            if span.previous.lowerBound < last {
                swap(&sorted, &scratch)
                sorted.removeAll(keepingCapacity: sorted.capacity / 2 <= spans.count)
                sorted.reserveCapacity(spans.count)
                for other in spans where valid(other) { sorted.append(other.previous) }
                sorted.sort { $0.lowerBound < $1.lowerBound }
                break
            }
            last = span.previous.lowerBound
        }
    }

    private func valid(_ span: FlatReuseRange) -> Bool {
        span.previous.lowerBound >= 0 && span.previous.upperBound <= oldCount &&
        span.current.lowerBound >= 0 && span.current.upperBound <= newCount &&
        !span.previous.isEmpty && span.previous.count == span.current.count
    }

    private mutating func takeRange() -> Range<Int>? {
        if !sorted.isEmpty {
            guard rangeIndex < sorted.count else { return nil }
            defer { rangeIndex += 1 }
            return sorted[rangeIndex]
        }
        while rangeIndex < spans.count {
            let span = spans[rangeIndex]
            rangeIndex += 1
            if valid(span) { return span.previous }
        }
        return nil
    }

    private var resume = 0

    @inline(__always)
    mutating func next() -> Int? {
        while cursor >= nextGapEnd {
            cursor = max(cursor, resume)
            guard cursor < oldCount else { return nil }
            guard let carried = takeRange() else {
                nextGapEnd = oldCount
                break
            }
            nextGapEnd = carried.lowerBound
            resume = carried.upperBound
        }
        defer { cursor += 1 }
        return cursor
    }

    mutating func recycle(into scratch: inout [Range<Int>]) {
        if !sorted.isEmpty {
            sorted.removeAll(keepingCapacity: true)
            swap(&sorted, &scratch)
        }
    }
}

/// Transfer the last sparse list without retaining handlers or large,
/// obsolete tables. The caller supplies an empty destination.
func reclaimMountBuffer<T>(_ source: inout [T], _ target: inout [T], live: Int) {
    guard !source.isEmpty, source.capacity / 2 <= live else { return }
    swap(&target, &source)
    target.removeAll(keepingCapacity: true)
}

func trimMountBuffer<T>(_ values: inout [T]) {
    if values.isEmpty { values = [] }
    else if values.capacity / 2 > max(32, values.count) { values = values.map { $0 } }
}

extension Runtime.LayoutObservers {
    mutating func trim() {
        input.trim()
        trimMountBuffer(&authored)
        trimMountBuffer(&registered)
        trimMountBuffer(&laidOut)
        trimMountBuffer(&drawn)
        trimMountBuffer(&drawnRect)
        trimMountBuffer(&visible)
        trimMountBuffer(&visibleRows)
        trimMountBuffer(&sticky)
        trimMountBuffer(&mounts)
        trimMountBuffer(&countedLoops)
        trimMountBuffer(&scrollReports)
        trimMountBuffer(&scrollAnchors)
        trimMountBuffer(&bottomViewports)
        trimMountBuffer(&liveSources)
        trimMountBuffer(&liveSamples)
        trimMountBuffer(&focusRequests)
        trimMountBuffer(&modelFocusRequests)
        trimMountBuffer(&focusSelected)
        trimMountBuffer(&revealSelected)
        trimMountBuffer(&focusReturns)
        trimMountBuffer(&focusFollowsSelection)
        trimMountBuffer(&autofocus)
        trimMountBuffer(&selectionChanges)
        trimMountBuffer(&hoverTracks)
        trimMountBuffer(&pressColors)
        trimMountBuffer(&pressScales)
        trimMountBuffer(&interactionScales)
        trimMountBuffer(&interactionNodes)
        trimMountBuffer(&windowDragNodes)
        trimMountBuffer(&groupMotions)
        trimMountBuffer(&pressOffsets)
        trimMountBuffer(&hoverGroups)
        trimMountBuffer(&hoverChanges)
        trimMountBuffer(&kitHoverDelays)
        trimMountBuffer(&inputPills)
        trimMountBuffer(&editors)
        trimMountBuffer(&groupOpacity)
        trimMountBuffer(&matchedFlights)
        trimMountBuffer(&heldLandingWidths)
        trimMountBuffer(&wordReveals)
        trimMountBuffer(&filterContainers)
        trimMountBuffer(&growthStacks)
        trimMountBuffer(&extraCommitColors)
        trimMountBuffer(&nativeViews)
        trimMountBuffer(&versionedShapes)
        trimMountBuffer(&portalRoots)
        trimMountBuffer(&retainedHosts)
    }

    /// Clear indices as well as the accumulated booleans. The second set
    /// of storage lets a commit read the current lists until publication.
    mutating func recycle(into next: inout Self, live: Int) {
        input.recycle(into: &next.input, live: live)
        reclaimMountBuffer(&authored, &next.authored, live: live)
        reclaimMountBuffer(&registered, &next.registered, live: live)
        reclaimMountBuffer(&laidOut, &next.laidOut, live: live)
        reclaimMountBuffer(&drawn, &next.drawn, live: live)
        reclaimMountBuffer(&drawnRect, &next.drawnRect, live: live)
        reclaimMountBuffer(&visible, &next.visible, live: live)
        reclaimMountBuffer(&visibleRows, &next.visibleRows, live: live)
        reclaimMountBuffer(&sticky, &next.sticky, live: live)
        reclaimMountBuffer(&mounts, &next.mounts, live: live)
        reclaimMountBuffer(&countedLoops, &next.countedLoops, live: live)
        reclaimMountBuffer(&scrollReports, &next.scrollReports, live: live)
        reclaimMountBuffer(&scrollAnchors, &next.scrollAnchors, live: live)
        reclaimMountBuffer(&bottomViewports, &next.bottomViewports, live: live)
        reclaimMountBuffer(&liveSources, &next.liveSources, live: live)
        reclaimMountBuffer(&liveSamples, &next.liveSamples, live: live)
        reclaimMountBuffer(&focusRequests, &next.focusRequests, live: live)
        reclaimMountBuffer(&modelFocusRequests, &next.modelFocusRequests, live: live)
        reclaimMountBuffer(&focusSelected, &next.focusSelected, live: live)
        reclaimMountBuffer(&revealSelected, &next.revealSelected, live: live)
        reclaimMountBuffer(&focusReturns, &next.focusReturns, live: live)
        reclaimMountBuffer(&focusFollowsSelection, &next.focusFollowsSelection, live: live)
        reclaimMountBuffer(&autofocus, &next.autofocus, live: live)
        reclaimMountBuffer(&selectionChanges, &next.selectionChanges, live: live)
        reclaimMountBuffer(&hoverTracks, &next.hoverTracks, live: live)
        reclaimMountBuffer(&pressColors, &next.pressColors, live: live)
        reclaimMountBuffer(&pressScales, &next.pressScales, live: live)
        reclaimMountBuffer(&interactionScales, &next.interactionScales, live: live)
        reclaimMountBuffer(&interactionNodes, &next.interactionNodes, live: live)
        reclaimMountBuffer(&windowDragNodes, &next.windowDragNodes, live: live)
        reclaimMountBuffer(&groupMotions, &next.groupMotions, live: live)
        reclaimMountBuffer(&pressOffsets, &next.pressOffsets, live: live)
        reclaimMountBuffer(&hoverGroups, &next.hoverGroups, live: live)
        reclaimMountBuffer(&hoverChanges, &next.hoverChanges, live: live)
        reclaimMountBuffer(&kitHoverDelays, &next.kitHoverDelays, live: live)
        reclaimMountBuffer(&inputPills, &next.inputPills, live: live)
        reclaimMountBuffer(&editors, &next.editors, live: live)
        reclaimMountBuffer(&groupOpacity, &next.groupOpacity, live: live)
        reclaimMountBuffer(&matchedFlights, &next.matchedFlights, live: live)
        reclaimMountBuffer(&heldLandingWidths, &next.heldLandingWidths, live: live)
        reclaimMountBuffer(&wordReveals, &next.wordReveals, live: live)
        reclaimMountBuffer(&filterContainers, &next.filterContainers, live: live)
        reclaimMountBuffer(&growthStacks, &next.growthStacks, live: live)
        reclaimMountBuffer(&extraCommitColors, &next.extraCommitColors, live: live)
        reclaimMountBuffer(&nativeViews, &next.nativeViews, live: live)
        reclaimMountBuffer(&versionedShapes, &next.versionedShapes, live: live)
        reclaimMountBuffer(&portalRoots, &next.portalRoots, live: live)
        reclaimMountBuffer(&retainedHosts, &next.retainedHosts, live: live)
        self = Self()
    }
}
