import Foundation

// MARK: - Virtual Fill Bounded Resume Machine (`crates/rune/src/runtime/virtual/fill.rs`)

internal struct VirtualFillStateMachine: Equatable, Sendable {
    static let fillFrames: UInt16 = 12
    static let resumeWait: Double = 3.0 / 60.0
    static let resumeLimit: UInt8 = 3

    enum Phase: Equatable, Sendable {
        case idle
        case filling(frames: UInt16, best: Int, resumes: UInt8)
        case waiting(attempt: UInt64, due: Double, best: Int, resumes: UInt8)
        case stalled
    }

    enum Event: Equatable, Sendable {
        case frame(now: Double, wanted: Bool, missing: Int, moved: Bool)
        case due(attempt: UInt64, now: Double)
    }

    enum Effect: Equatable, Sendable {
        case draw
        case wakeAt(Double)
    }

    struct ArmedWake: Equatable, Sendable {
        var attempt: UInt64
        var due: Double
    }

    private(set) var phase: Phase = .idle
    private var nextSeq: UInt64 = 0
    private(set) var armedWake: ArmedWake? = nil

    /// Retained presentation must wait for scheduled resumes as well as
    /// active drawing. Stalled work may resume after a scroll or replacement.
    var isActive: Bool { phase != .idle || armedWake != nil }

    var isFilling: Bool {
        if case .filling = phase { return true }
        return false
    }

    var atBound: Bool {
        if case .filling(let frames, _, _) = phase {
            return frames >= Self.fillFrames
        }
        return false
    }

    mutating func wake(at now: Double) -> UInt64? {
        guard let armed = armedWake, now >= armed.due else { return nil }
        armedWake = nil
        return armed.attempt
    }

    func resuming(at now: Double) -> Bool {
        guard let armed = armedWake else { return false }
        return now >= armed.due
    }

    @discardableResult
    mutating func step(_ event: Event) -> Effect? {
        let effect = transition(event)
        if case .waiting = phase {
            // Waiting owns `armedWake`.
        } else {
            armedWake = nil
        }
        return effect
    }

    private mutating func transition(_ event: Event) -> Effect? {
        switch (phase, event) {
        case (_, .frame(_, wanted: false, _, _)):
            phase = .idle
            return nil

        case (_, .frame(_, wanted: true, _, moved: true)):
            phase = .filling(frames: 1, best: Int.max, resumes: 0)
            return .draw

        case (.idle, .frame(_, wanted: true, _, moved: false)):
            phase = .filling(frames: 1, best: Int.max, resumes: 0)
            return .draw

        case (.filling(let frames, let prevBest, let prevResumes), .frame(let now, wanted: true, let missing, moved: false)):
            let nextFrames = min(Self.fillFrames + 1, frames &+ 1)
            if nextFrames <= Self.fillFrames {
                phase = .filling(frames: nextFrames, best: prevBest, resumes: prevResumes)
                return .draw
            }
            let (best, resumes) = missing < prevBest ? (missing, UInt8(0)) : (prevBest, prevResumes)
            if missing == 0 {
                phase = .idle
                return nil
            }
            if resumes >= Self.resumeLimit {
                phase = .stalled
                return nil
            }
            nextSeq &+= 1
            let attempt = nextSeq
            let nextResumes = resumes + 1
            let shift = Double(UInt32(1) << (nextResumes - 1))
            let due = now + Self.resumeWait * shift
            phase = .waiting(attempt: attempt, due: due, best: best, resumes: nextResumes)
            armedWake = ArmedWake(attempt: attempt, due: due)
            return .wakeAt(due)

        case (.waiting, .frame(_, wanted: true, _, _)),
             (.stalled, .frame(_, wanted: true, _, _)):
            return nil

        case (.waiting(let attempt, let due, let best, let resumes), .due(let a, let now)) where attempt == a && now >= due:
            phase = .filling(frames: 1, best: best, resumes: resumes)
            return .draw

        default:
            return nil
        }
    }
}

// MARK: - Runtime Virtual Windowing (`crates/rune/src/el/virtual_list.rs`)

internal struct RuntimeVirtualListState: Sendable {
    static let overscanMultiplier: Float = 2.0
    static let indexedEdgeMultiplier: Float = 1.75
    static let indexedBudgetMultiplier: Float = 0.5
    static let indexedPacedBudgetMultiplier: Float = 0.15
    static let nonIndexedEdgeMultiplier: Float = 0.5
    static let pinnedRows: Int = 32
    /// Explicit overscan applies to both the initial mount and later edge
    /// checks. Pinning keeps the default guard only without an override.
    var overscanOverride: (overscan: Float, edge: Float)?
    var overscanScreens: Float { overscanOverride?.overscan ?? Self.overscanMultiplier }
    var edgeScreens: Float {
        overscanOverride?.edge ?? (isIndexed ? Self.indexedEdgeMultiplier : Self.nonIndexedEdgeMultiplier)
    }

    struct VirtualMountedSnapshot: Equatable, Sendable {
        var mountedKeys: [String]
        var range: Range<Int>
        var topSpacerH: Float
        var botSpacerH: Float
        var padTop: Float
        var padBottom: Float
        /// The out-of-window sticky header mounted beside `range` and its logical top
        /// (`Mounted::pinned_header` / `pinned_top`, 4cea3d170).
        var pinnedHeader: Int? = nil
        var pinnedTop: Float? = nil
    }

    var measuredByKey = VirtualRowMeasurements()
    private(set) var rowPlaces = VirtualRowPlaces<String>([])

    var lastKeys: [String] {
        get { rowPlaces.keys }
        set { replaceRowPlaces(VirtualRowPlaces(newValue)) }
    }

    mutating func replaceRowPlaces(_ places: VirtualRowPlaces<String>) {
        rowPlaces = places
        // On a layout retry the prior window is restored along with the new measurements.
        if places.keys != measuredByKey.places.keys {
            if !excludedAnchorKeys.isEmpty {
                let items = axis.isGrid ? axis.gridTiles : places
                excludedAnchorKeys = excludedAnchorKeys.filter { items.index(of: $0) != nil }
            }
            if measuredByKey.hasStaleExtents { finishDeferredHeights() }
            measuredByKey.replacePlaces(places)
        }
    }
    var lastKeysVersion: UInt64? = nil
    var lastMountedRange: Range<Int> = 0..<0
    var reportedVisibleRange: Range<Int>?
    var reportedFullyVisible: Range<Int>?
    var reportedVisibleDetail: VisibleRows?
    var lastSelectedKey: String? = nil
    var noAnchor = false
    var excludedAnchorKeys: Set<String> = []
    var lastAnchorKey: String? = nil
    var lastAnchorLocalY: Float = 0
    var lastAnchorPrefixY: Double = 0
    var lastCommittedOffsetY: Float? = nil
    var wantsMoreFrames: Bool = false
    /// A restored or replaced list may have landed its viewport before the
    /// surrounding rows were hydrated. Keep filling even with a zero edge.
    /// Recheck the measured bounds after the last estimated batch.
    var deferredOverscan = false
    var missingOverscanRows: Int = 0
    var isIndexed: Bool = false
    // An unchanged selection must not pull a reader back after manual scroll.
    var selectedRow: String?
    var lastMountedSnapshot: VirtualMountedSnapshot? = nil
    /// The path of the scroll viewport the list windows against (`VirtualList::scroll_path`).
    var scrollPath: String = ""
    /// That viewport's height, as last laid out (`VirtualList::viewport`).
    var viewport: Float = 0
    /// Last solved scrollport and the window that constrained it. Retained
    /// across a tab switch, unlike the active viewport and row handles.
    var lastMeasuredViewport: Float = 0
    var measuredInWindow: Vec2 = .zero

    mutating func rememberViewport(_ extent: Float, in window: Vec2) {
        guard extent.isFinite && extent > 0 else { return }
        viewport = extent
        lastMeasuredViewport = extent
        measuredInWindow = window
    }
    /// Where the list starts in its viewport's content, as last laid out (`VirtualList::top`).
    var top: Float = 0
    /// The list lies in a row of another virtual list with the same scroll viewport (an open
    /// section of a long list, itself long): it windows against that viewport where the row
    /// places it (`top`), and only that viewport, not this list, is pinned to its end
    /// (`locate`) (`VirtualList::nested`).
    var nested: Bool = false
    /// How far the viewport's content runs on under a nested list, as last laid out: where its
    /// window stands while the viewport is pinned to its end (`VirtualList::tail`).
    var tail: Float = 0
    /// A nested list wholly above the viewport's top holds no reader, so it anchors nothing:
    /// its rows changing height move the rows under it, which the list around it anchors
    /// (`VirtualList::passed`).
    private(set) var passed: Bool = false
    /// The list's own top and bottom padding (`VirtualList::pad_top` / `pad_bottom`).
    var padTop: Float = 0
    var padBottom: Float = 0
    /// The list's own left and right padding (`VirtualList::pad_left` / `pad_right`).
    var padLeft: Float = 0
    var padRight: Float = 0
    /// Sorted, deduplicated sticky section header rows (`El.virtualStickyHeaders`).
    var stickyHeaders: [Int]? = nil
    /// The out-of-window sticky header row mounted alongside the window (always below its
    /// start), if any (`VirtualList::pinned_header`).
    var pinnedHeader: Int? = nil
    var gap: Float = 0
    /// `El.virtualRowSetPos` callback and eager `virtualize` item ordinals (`VirtualList::{set_pos,
    /// eager_set_items}`, upstream 42b15002b; see Accessibility/VirtualRowSetPos.swift).
    var setPos: VirtualRowSetPos? = nil
    var eagerSetItems: VirtualEagerSetItems? = nil
    /// Horizontal / 2D-grid windowing (`VirtualList::{horizontal, grid_cols}`, Runtime/VirtualAxis.swift).
    var axis = VirtualListAxisState()
    var heightScans: [VirtualHeightInput: VirtualHeightScan] = [:]
    var measuredCross: Float?

    func parkedCopy() -> Self {
        var result = Self()
        result.rowPlaces = rowPlaces
        result.measuredByKey = measuredByKey
        result.lastKeysVersion = lastKeysVersion
        result.isIndexed = isIndexed
        result.axis = axis
        result.measuredCross = measuredCross
        result.lastMeasuredViewport = viewport.isFinite && viewport > 0 ? viewport : lastMeasuredViewport
        result.measuredInWindow = measuredInWindow
        result.heightScans = heightScans
        result.reconciliation = reconciliation
        if result.measuredByKey.hasStaleExtents { result.finishDeferredHeights() }
        return result
    }
    var reconciliation = VirtualReconciliation()

    /// The rows' extent, their padding included, for rows totalling `total` (`VirtualList::extent`).
    func extent(total: Float) -> Float {
        padTop + total + padBottom
    }

    /// The list's own scroll offset, and whether its window is pinned to its end, for its
    /// viewport scrolled to `scroll` (`pinned`: the viewport holds its end). A nested list
    /// is never pinned itself: it stands where the viewport's end leaves it (`VirtualList::at`).
    func at(_ scroll: Float, pinned: Bool, total: Float) -> (offset: Float, pinned: Bool) {
        if !nested {
            return (max(0, scroll - top), pinned)
        }
        let offset = pinned ? extent(total: total) + tail - viewport : scroll - top
        return (max(0, offset), false)
    }

    /// `at`, noting whether a nested list lies wholly above the viewport's top and so anchors
    /// nothing (`select`, `hold` and the commits that anchor the reader) (`VirtualList::locate`).
    mutating func locate(_ scroll: Float, pinned: Bool, total: Float) -> (offset: Float, pinned: Bool) {
        let at = self.at(scroll, pinned: pinned, total: total)
        passed = nested && at.offset >= extent(total: total)
        return at
    }

    /// The top of row `end`, or the list's extent when all rows are included (`VirtualList::prefix`).
    func prefix(_ end: Int, estimated: Float) -> Float {
        let prefix = measuredByKey.offsets(estimated: max(1, estimated), gap: gap)
        return prefix[min(prefix.count - 1, max(0, end))]
    }

    func rowHeight(forKey key: String, estimated: Float) -> Float {
        rowPlaces.index(of: key).flatMap { measuredByKey.resolved(at: $0) } ?? max(1, estimated)
    }

    func computeOffsets(estimated: Float) -> (prefix: VirtualOffsets, total: Float) {
        let prefix = measuredByKey.offsets(estimated: max(1, estimated), gap: gap)
        return (prefix, prefix.last ?? 0)
    }

    /// The bottom of the last included row, before the gap to the next row.
    func rowEnd(_ end: Int, prefix: some VirtualPrefix) -> Float {
        guard !prefix.isEmpty else { return 0 }
        let clamped = min(max(0, end), min(lastKeys.count, prefix.count - 1))
        return clamped > 0 && clamped < lastKeys.count ? prefix[clamped] - gap : prefix[clamped]
    }

    /// Spacer nodes participate in the stack's flex gap alongside the mounted rows.
    func spacerHeights(mounted: Range<Int>, prefix: some VirtualPrefix, total: Float) -> (top: Float, bottom: Float) {
        let top = mounted.lowerBound > 0 ? max(0, prefix[mounted.lowerBound] - gap) : 0
        let bottom = mounted.upperBound < lastKeys.count ? max(0, total - rowEnd(mounted.upperBound, prefix: prefix) - gap) : 0
        return (top, bottom)
    }

    func revealWindowOffset(row: Int?, prefix: some VirtualPrefix, viewport: Float, from offset: Float) -> Float {
        guard let row else { return offset }
        let top = padTop + prefix[row]
        let bottom = padTop + rowEnd(row + 1, prefix: prefix)
        guard top > offset + viewport || bottom < offset else { return offset }
        return max(0, top - max(0, viewport - (bottom - top)) * 0.5)
    }

    /// Layout still uses Float. Keep the camera's fractional part when the
    /// caller passes the projected value back from the viewport.
    var camera: Double?
    var lastCommittedCamera: Double?
    var layoutOrigin: Double = 0
    var tailOmitted: Double = 0
    var isRebased: Bool { layoutOrigin != 0 || tailOmitted != 0 }

    func preciseOffset(_ projected: Float) -> Double {
        if let camera, Float(camera) == projected { return camera }
        return Double(projected)
    }

    func rowEndWide(_ end: Int, prefix: some VirtualPrefix) -> Double {
        let last = min(lastKeys.count, prefix.count - 1)
        let row = min(last, max(0, end))
        guard row > 0 else { return 0 }
        return prefix.wide(row) - (row < last ? Double(gap) : 0)
    }

    func maxOffset(viewport: Float, prefix: some VirtualPrefix) -> Double {
        max(0, Double(padTop) + prefix.wide(prefix.count - 1) + Double(padBottom) - Double(viewport))
    }

    private func effectiveOffset(
        _ offset: Float, viewport: Float, prefix: some VirtualPrefix, pinned: Bool
    ) -> Double {
        let maximum = maxOffset(viewport: viewport, prefix: prefix)
        return pinned ? maximum : min(maximum, max(0, preciseOffset(offset)))
    }

    func visibleRange(offset: Float, viewport: Float, prefix: some VirtualPrefix, count: Int, pinned: Bool = false) -> Range<Int> {
        guard count > 0, viewport > 0 else { return 0..<0 }
        let lo = effectiveOffset(offset, viewport: viewport, prefix: prefix, pinned: pinned) - Double(padTop)
        return intersectingRows(from: lo, to: lo + Double(viewport), prefix: prefix, count: count)
    }

    /// Use the raw camera here. Clamping at either edge would report rows outside
    /// the rubber-banded viewport or behind content following a pinned list.
    func visibleRowsWithInset(scroll: Double, pinned: Bool, prefix: some VirtualPrefix,
                              leading: Float, trailing: Float) -> VisibleRows {
        let view = Double(viewport)
        let lead = leading.isFinite ? Double(max(0, leading)) : 0
        let trail = trailing.isFinite ? Double(max(0, trailing)) : 0
        guard !lastKeys.isEmpty, view.isFinite, lead + trail < view else { return VisibleRows() }
        let offset = scroll.isFinite ? scroll : 0
        let base: Double
        if pinned {
            let end = Double(padTop) + prefix.wide(prefix.count - 1) + Double(padBottom)
            base = nested ? end + Double(tail) - view : max(offset, max(0, Double(top) + end - view)) - Double(top)
        } else {
            base = offset - Double(top)
        }
        let lo = base + lead - Double(padTop)
        let hi = base + view - trail - Double(padTop)
        let overlap = intersectingRows(from: lo, to: hi, prefix: prefix, count: lastKeys.count)
        guard !overlap.isEmpty else { return VisibleRows() }
        // Prefix extents are monotonic. Locate both containment boundaries in
        // logarithmic time even when many consecutive rows have zero height.
        var a = overlap.lowerBound
        var b = overlap.upperBound
        while a < b {
            let mid = a + (b - a) / 2
            if prefix.wide(mid) < lo - 1 { a = mid + 1 } else { b = mid }
        }
        let first = a
        b = overlap.upperBound
        while a < b {
            let mid = a + (b - a) / 2
            if rowEndWide(mid + 1, prefix: prefix) <= hi + 1 { a = mid + 1 } else { b = mid }
        }
        return VisibleRows(overlapping: axis.itemRange(ofRows: overlap),
                           fullyVisible: first < a ? axis.itemRange(ofRows: first..<a) : 0..<0)
    }

    /// The half-open interval excludes a row ending at the top and a row starting at the bottom.
    private func intersectingRows(from lo: Double, to hi: Double, prefix: some VirtualPrefix, count: Int) -> Range<Int> {
        if let index = prefix.indexTree, index.count == count {
            let start = index.firstEnding(after: lo)
            let end = index.firstStarting(atOrAfter: hi)
            return start..<max(start, end)
        }
        var start = 0
        var end = count
        while start < end {
            let mid = start + (end - start) / 2
            if rowEndWide(mid + 1, prefix: prefix) <= lo { start = mid + 1 } else { end = mid }
        }
        let first = start
        end = count
        while start < end {
            let mid = start + (end - start) / 2
            if prefix.wide(mid) < hi { start = mid + 1 } else { end = mid }
        }
        return first..<start
    }

    func overscanBounds(
        offset: Float,
        viewport: Float,
        prefix: some VirtualPrefix,
        count: Int,
        pinned: Bool
    ) -> (effOffset: Double, targetLo: Int, targetHi: Int, edgeLo: Double, edgeHi: Double) {
        let effOffset = effectiveOffset(offset, viewport: viewport, prefix: prefix, pinned: pinned)
        let view = Double(viewport)
        let overscan = Double(overscanScreens)
        let lo = effOffset - view * overscan - Double(padTop)
        let hi = effOffset + view * (1 + overscan) - Double(padTop)
        let rows = intersectingRows(from: lo, to: hi, prefix: prefix, count: count)
        var targetLo = rows.lowerBound
        let targetHi = rows.upperBound
        if pinned && overscanOverride == nil {
            // Keep the compact-row floor without mounting dozens of screens of
            // tall rows or an unusually expensive oversized row above the view.
            let minimum = max(0, targetHi - Self.pinnedRows)
            let ceiling = max(1200, view * (1 + overscan))
            let end = rowEndWide(targetHi, prefix: prefix)
            while targetLo > minimum && end - prefix.wide(targetLo - 1) <= ceiling {
                targetLo -= 1
            }
        }
        let edgeLo = effOffset - view * Double(edgeScreens) - Double(padTop)
        let edgeHi = effOffset + view * (1 + Double(edgeScreens)) - Double(padTop)
        return (effOffset, targetLo, targetHi, edgeLo, edgeHi)
    }

    private func windowNeed(
        chosenLo: Int,
        chosenHi: Int,
        targetLo: Int,
        targetHi: Int,
        edgeLo: Double,
        edgeHi: Double,
        prefix: some VirtualPrefix,
        count: Int,
        pinned: Bool
    ) -> (wantedMore: Bool, missing: Int) {
        let overlap = max(0, min(chosenHi, targetHi) - max(chosenLo, targetLo))
        let missing = targetHi - targetLo - overlap
        let edgeWanted = pinned
            ? (chosenHi < count || (missing > 0 && chosenLo > targetLo))
            : ((chosenLo > 0 && rowEndWide(chosenLo, prefix: prefix) > edgeLo) || (chosenHi < count && prefix.wide(chosenHi) < edgeHi))
        return (missing > 0 && (edgeWanted || deferredOverscan), missing)
    }

    /// When the initial estimate is too tall, a newly measured row can expose
    /// more of the viewport. Price the uncovered portion at the average stride
    /// of its measured neighbours. Otherwise each retry could add only one
    /// estimated row before the last-resort pass mounted the entire document.
    private func expandForUndershoot(
        _ range: Range<Int>, offset: Double, viewport: Float,
        prefix: some VirtualPrefix, count: Int, pinned: Bool, estimated: Float
    ) -> Range<Int> {
        guard estimated > 0, viewport > 0, count > 0 else { return range }
        let pad = Double(padTop)
        let end = offset + Double(viewport)
        let visible = intersectingRows(from: offset - pad, to: end - pad, prefix: prefix, count: count)
        var measured = 0, first = count, last = 0
        var height: Double = 0, covered: Double = 0
        for row in visible {
            if let resolved = measuredByKey.heights[row] {
                measured += 1
                height += Double(resolved)
                first = min(first, row)
                last = row
            } else if !measuredByKey.hasKnownHeight(at: row) {
                continue
            }
            let start = max(offset, pad + prefix.wide(row))
            covered += max(0, min(end, pad + prefix.wide(row + 1)) - start)
        }
        guard measured > 0 else { return range }
        let average = height / Double(measured)
        let remaining = Double(viewport) - covered
        guard remaining > 0.5, average < Double(estimated) else { return range }
        let stride = max(4, average + Double(gap))
        let safety: Double = overscanScreens > 0 ? 2 : 0
        let need = Int(min(256, (remaining / stride).rounded(.up) + safety))
        if pinned {
            return min(range.lowerBound, max(0, first - need))..<range.upperBound
        }
        let upper = max(range.upperBound, min(count, last + 1 + need))
        // At the tail there may be less room below than the projected fill.
        let above = upper == count ? max(0, need - (upper - last - 1)) : 0
        let lower = above > 0 ? min(range.lowerBound, max(0, first - above)) : range.lowerBound
        return lower..<upper
    }

    func overscanWindow(
        offset: Float,
        viewport: Float,
        prefix: some VirtualPrefix,
        count: Int,
        indexed: Bool,
        pinnedIndices: Set<Int>,
        pinned: Bool = false,
        spreadPinned: Bool = false,
        estimated: Float = 0,
        retry: Bool = false,
        estimateFromLimit: Bool = false,
        bypassBudget: Bool = false,
        fastNotch: Bool = false,
        forceAll: Bool = false
    ) -> (mounted: Range<Int>, wantedMore: Bool, missing: Int) {
        guard count > 0, viewport > 0 else { return (0..<0, false, 0) }
        if forceAll {
            return (0..<count, false, 0)
        }
        let bounds = overscanBounds(offset: offset, viewport: viewport, prefix: prefix, count: count, pinned: pinned)
        let effOffset = bounds.effOffset
        var targetLo = bounds.targetLo
        var targetHi = bounds.targetHi

        // Preserve pinned indices near edges within overscan.
        for idx in pinnedIndices where idx >= 0 && idx < count {
            if idx < targetLo && (prefix.wide(targetLo) - prefix.wide(idx)) <= Double(viewport * overscanScreens) {
                targetLo = min(targetLo, idx)
            }
            if idx >= targetHi && (rowEndWide(idx + 1, prefix: prefix) - rowEndWide(targetHi, prefix: prefix)) <= Double(viewport * overscanScreens) {
                targetHi = max(targetHi, idx + 1)
            }
        }

        let firstPass = spreadPinned && (pinned || deferredOverscan)
        let fillingPinned = pinned && wantsMoreFrames && !firstPass && !retry
        let budgeted = firstPass || (pinned ? fillingPinned : !bypassBudget || deferredOverscan)
        guard targetLo < targetHi, indexed, budgeted else {
            let full = targetLo..<targetHi
            if lastMountedSnapshot == nil {
                return (expandForUndershoot(full, offset: effOffset, viewport: viewport,
                                            prefix: prefix, count: count, pinned: pinned, estimated: estimated),
                        false, 0)
            }
            return (full, false, 0)
        }

        // Keep the visible area whole. The first landing pass takes a small
        // guard, then later passes grow toward the full window at a bounded
        // cost. A surviving visible key identifies an already committed list.
        let visRange = intersectingRows(
            from: effOffset - Double(padTop), to: effOffset - Double(padTop) + Double(viewport),
            prefix: prefix, count: count
        )
        let first = max(targetLo, visRange.lowerBound)
        let last = min(targetHi, max(first, visRange.upperBound))
        let shown = Set(lastMountedSnapshot?.mountedKeys ?? [])
        if firstPass && (first..<last).contains(where: { shown.contains(lastKeys[$0]) }) {
            return (targetLo..<targetHi, false, 0)
        }
        // Build a newly exposed viewport immediately. Once both moving
        // edges have a sufficient buffer, pace speculative rows to avoid
        // a burst of offscreen work every time we cross the refill edge.
        var factor = firstPass ? 0.05 : Double(Self.indexedBudgetMultiplier)
        // A measured leading window can already cover a full screen below
        // the viewport, even before the first scroll. Pace that fill too.
        if !pinned, !firstPass, !fastNotch, !shown.isEmpty {
            let view = Double(viewport)
            let floor = view * min(1, Double(overscanScreens) * 0.5)
            let start = min(count, lastMountedRange.lowerBound)
            let end = min(count, lastMountedRange.upperBound)
            let before = effOffset - Double(padTop) - rowEndWide(start, prefix: prefix)
            let after = Double(padTop) + prefix.wide(end) - (effOffset + view)
            let low = (targetLo < start && before < floor) || (end < targetHi && after < floor)
            if !low, !leavesVisibleGap(offset: offset, viewport: viewport, prefix: prefix, pinned: false),
               (first..<last).allSatisfy({ shown.contains(lastKeys[$0]) }) {
                factor = Double(Self.indexedPacedBudgetMultiplier)
            }
        }
        var budget = Double(viewport) * min(factor, Double(overscanScreens))
        if fillingPinned && budget > 0 { budget = max(150, budget) }
        var spent: Double = 0
        var mountedNew = false
        func affordable(_ row: Int) -> Bool {
            if shown.contains(lastKeys[row]) { return true }
            let step = rowEndWide(row + 1, prefix: prefix) - prefix.wide(row) + Double(gap)
            // A content-sized popover starts with a maximum height,
            // before measurement. Its initial guard rounds up.
            // Everywhere else, charge the whole next row before adding it.
            let estimateOnly = !firstPass && estimateFromLimit && !pinned && lastMountedSnapshot == nil &&
                measuredByKey.resolved(at: row) == nil
            guard budget > 0, spent < budget, !mountedNew || spent + step <= budget || (estimateOnly && step <= budget) else {
                return false
            }
            mountedNew = true
            spent += step
            return true
        }
        var chosenLo = first
        while chosenLo > targetLo && affordable(chosenLo - 1) { chosenLo -= 1 }
        spent = 0
        mountedNew = false
        var chosenHi = last
        while chosenHi < targetHi && affordable(chosenHi) { chosenHi += 1 }
        if firstPass {
            let expanded = expandForUndershoot(chosenLo..<chosenHi, offset: effOffset, viewport: viewport,
                                               prefix: prefix, count: count, pinned: pinned, estimated: estimated)
            chosenLo = expanded.lowerBound
            chosenHi = expanded.upperBound
        }
        for index in pinnedIndices where index >= targetLo && index < targetHi {
            chosenLo = min(chosenLo, index)
            chosenHi = max(chosenHi, index + 1)
        }

        let need = windowNeed(
            chosenLo: chosenLo,
            chosenHi: chosenHi,
            targetLo: targetLo,
            targetHi: targetHi,
            edgeLo: bounds.edgeLo,
            edgeHi: bounds.edgeHi,
            prefix: prefix,
            count: count,
            pinned: pinned
        )
        return (chosenLo..<chosenHi, need.wantedMore, need.missing)
    }

    /// A measurement retry must fill visible pixels now. Overscan fills on its own frame budget.
    func leavesVisibleGap(offset: Float, viewport: Float, prefix: some VirtualPrefix, pinned: Bool) -> Bool {
        guard !lastKeys.isEmpty else { return false }
        let start = lastMountedRange.lowerBound
        let end = lastMountedRange.upperBound
        let top = effectiveOffset(offset, viewport: viewport, prefix: prefix, pinned: pinned)
        return (start > 0 && top < Double(padTop) + rowEndWide(start, prefix: prefix)) ||
            (end < lastKeys.count && top + Double(viewport) > Double(padTop) + prefix.wide(end))
    }

    func postMeasureWindowNeed(
        offset: Float,
        viewport: Float,
        prefix: some VirtualPrefix,
        count: Int,
        mounted: Range<Int>,
        indexed: Bool,
        pinned: Bool
    ) -> (wantedMore: Bool, missing: Int) {
        guard indexed && count > 0 && viewport > 0 else { return (false, 0) }
        let bounds = overscanBounds(offset: offset, viewport: viewport, prefix: prefix, count: count, pinned: pinned)
        return windowNeed(
            chosenLo: mounted.lowerBound,
            chosenHi: mounted.upperBound,
            targetLo: bounds.targetLo,
            targetHi: bounds.targetHi,
            edgeLo: bounds.edgeLo,
            edgeHi: bounds.edgeHi,
            prefix: prefix,
            count: count,
            pinned: pinned
        )
    }

    /// Re-evaluates overscan fill demand against post-commit measured row heights (`window.rs:52-87`, `r368`, `r380`).
    func fillDemand(
        offset: Float,
        viewport: Float,
        prefix: some VirtualPrefix,
        count: Int,
        pinned: Bool = false
    ) -> (wanted: Bool, missing: Int) {
        guard count > 0, viewport > 0 else { return (false, 0) }
        let lo = max(0, lastMountedRange.lowerBound)
        let hi = min(count, lastMountedRange.upperBound)
        guard lo <= hi, hi < prefix.count else { return (false, 0) }

        let need = postMeasureWindowNeed(
            offset: offset,
            viewport: viewport,
            prefix: prefix,
            count: count,
            mounted: lo..<hi,
            indexed: true,
            pinned: pinned
        )
        return (need.wantedMore, need.wantedMore ? need.missing : 0)
    }


}
