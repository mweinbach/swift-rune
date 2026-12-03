import Foundation
import RuneMotion

// MARK: - Shared-Element Flight & Matched Geometry (`rune::flight`)

/// Key-path selector matching (`"body"` or `"msg-42/body"`).
public enum FlightSelector {
    /// Returns true if `selector` matches a node at `path` with optional `key`.
    public static func selects(_ selector: String, path: String, key: String?) -> Bool {
        guard let key else { return false }
        if selector == key { return true }
        let suffix = "/" + key
        let atSuffix = "/@" + key
        guard selector.hasSuffix(suffix) else { return false }
        let above: Substring
        if path.hasSuffix(atSuffix) {
            above = path.dropLast(atSuffix.count)
        } else if path.hasSuffix(suffix) {
            above = path.dropLast(suffix.count)
        } else {
            return false
        }
        let scope = selector.dropLast(suffix.count)
        let scopeParts = scope.split(separator: "/").reversed()
        let pathKeyed = above.split(separator: "/").compactMap { seg -> Substring? in
            if seg.hasPrefix("@") { return seg.dropFirst() }
            if seg.hasPrefix("#") || seg.allSatisfy(\.isNumber) { return nil }
            return seg
        }.reversed()
        var pathIter = pathKeyed.makeIterator()
        for seg in scopeParts {
            guard pathIter.next() == seg else { return false }
        }
        return true
    }
}

/// Active cross-container text or element flight interpolating between `source` and `destination`.
public struct TextFlightState: Sendable, Equatable {
    public static func == (lhs: TextFlightState, rhs: TextFlightState) -> Bool {
        lhs.sourceKey == rhs.sourceKey &&
        lhs.targetKey == rhs.targetKey &&
        lhs.source == rhs.source &&
        lhs.destination == rhs.destination &&
        lhs.presented == rhs.presented &&
        lhs.born == rhs.born &&
        lhs.unclipped == rhs.unclipped
    }
    public var sourceKey: String
    public var targetKey: String
    public var source: MotionRect
    public var destination: MotionRect
    public var presented: MotionRect
    public var born: Double
    public var unclipped: Bool
    private var progressAnim: Animated<Float>

    public init(
        sourceKey: String,
        targetKey: String,
        source: MotionRect,
        born: Double,
        unclipped: Bool = false,
        spring: Spring? = nil
    ) {
        self.sourceKey = sourceKey
        self.targetKey = targetKey
        self.source = source
        self.destination = source
        self.presented = source
        self.born = born
        self.unclipped = unclipped
        var anim = Animated<Float>(0, propClass: .opacity)
        anim.animateTo(1, anim: .spring(spring ?? GrowthCaps.growthSpring), at: born)
        self.progressAnim = anim
    }

    public func progress(at now: Double, reducedMotion: Bool) -> Float {
        if reducedMotion {
            return Float(min(1.0, max(0.0, (now - born) / 0.15)))
        }
        return min(1.0, max(0.0, progressAnim.sample(at: now)))
    }

    internal func isSettled(at now: Double, reducedMotion: Bool) -> Bool {
        reducedMotion ? progress(at: now, reducedMotion: true) >= 1.0 : progressAnim.isSettled(at: now)
    }

    /// Updates `destination` and interpolates `presented`; returns `true` when settled.
    @discardableResult
    public mutating func measure(target: MotionRect, now: Double, reducedMotion: Bool) -> Bool {
        self.destination = target
        let p = reducedMotion ? 1.0 : progress(at: now, reducedMotion: false)
        let from = source
        presented = MotionRect.fromXYWH(
            from.x + (target.x - from.x) * p,
            from.y + (target.y - from.y) * p,
            from.width + (target.width - from.width) * p,
            from.height + (target.height - from.height) * p
        )
        return isSettled(at: now, reducedMotion: reducedMotion)
    }

    public func alphas(target: MotionRect, now: Double, reducedMotion: Bool) -> (source: Float, target: Float) {
        let p = progress(at: now, reducedMotion: reducedMotion)
        if reducedMotion {
            return (1.0 - p, p)
        }
        let rewrap = abs(target.height - source.height) > 2.0
        let outEnd: Float = rewrap ? 0.25 : 0.4
        let inEnd: Float = rewrap ? 0.4 : 0.5
        let sAlpha = min(1.0, max(0.0, 1.0 - p / outEnd))
        let tAlpha: Float
        if rewrap {
            tAlpha = min(1.0, max(0.0, (p - 0.1) / (inEnd - 0.1)))
        } else {
            tAlpha = min(1.0, max(0.0, p / inEnd))
        }
        return (sAlpha, tAlpha)
    }
}

/// Cross-container matched-geometry flight registry keyed by `flightId`.
public final class MatchedFlightRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var previousRects: [String: MotionRect] = [:]
    private var activeFlights: [String: TextFlightState] = [:]

    public init() {}

    /// Records the previous frame's layout rect for `flightId`.
    public func recordPrevious(flightId: String, rect: MotionRect) {
        lock.lock()
        defer { lock.unlock() }
        previousRects[flightId] = rect
    }

    /// Starts or advances a matched-geometry flight for `flightId` toward `targetRect`.
    public func stepFlight(
        flightId: String,
        targetRect: MotionRect,
        now: Double,
        reducedMotion: Bool,
        unclipped: Bool = false
    ) -> MotionRect {
        lock.lock()
        defer { lock.unlock() }

        if var flight = activeFlights[flightId] {
            let settled = flight.measure(target: targetRect, now: now, reducedMotion: reducedMotion)
            if settled {
                activeFlights.removeValue(forKey: flightId)
                previousRects[flightId] = targetRect
                return targetRect
            }
            activeFlights[flightId] = flight
            return flight.presented
        }

        if let prev = previousRects[flightId],
           abs(prev.x - targetRect.x) > 0.5 ||
           abs(prev.y - targetRect.y) > 0.5 ||
           abs(prev.width - targetRect.width) > 0.5 ||
           abs(prev.height - targetRect.height) > 0.5 {
            var flight = TextFlightState(
                sourceKey: flightId,
                targetKey: flightId,
                source: prev,
                born: now,
                unclipped: unclipped
            )
            _ = flight.measure(target: targetRect, now: now, reducedMotion: reducedMotion)
            activeFlights[flightId] = flight
            previousRects[flightId] = targetRect
            return flight.presented
        }

        previousRects[flightId] = targetRect
        return targetRect
    }

    public var hasActiveFlights: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !activeFlights.isEmpty
    }
}

// MARK: - Motion Gate (`rune::motion_gate`)

/// Tracks active springs/flights and guards against infinite animation loops.
public final class MotionGate: @unchecked Sendable {
    private let lock = NSLock()
    private var activeCount: Int = 0
    private var lastFrameTime: Double = 0
    private var consecutiveAnimatedFrames: Int = 0
    public let maxContinuousFrames: Int

    public init(maxContinuousFrames: Int = 10_000) {
        self.maxContinuousFrames = maxContinuousFrames
    }

    public func beginFrame(now: Double, activeAnimations: Int) {
        lock.lock()
        defer { lock.unlock() }
        activeCount = activeAnimations
        if activeAnimations > 0 {
            consecutiveAnimatedFrames += 1
        } else {
            consecutiveAnimatedFrames = 0
        }
        lastFrameTime = now
    }

    public var isAnimating: Bool {
        lock.lock()
        defer { lock.unlock() }
        return activeCount > 0 && consecutiveAnimatedFrames <= maxContinuousFrames
    }

    public var didTripLoopGuard: Bool {
        lock.lock()
        defer { lock.unlock() }
        return consecutiveAnimatedFrames > maxContinuousFrames
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        activeCount = 0
        consecutiveAnimatedFrames = 0
    }
}

// MARK: - Subtree Memoization (`rune::memo`)

/// Cache storing memoized `El<State>` subtrees keyed by `id` and `Equatable` dependency snapshots.
public final class MemoCache: @unchecked Sendable {
    public static let shared = MemoCache()

    private struct Entry {
        var deps: Any
        var equals: (Any) -> Bool
        var srgbBlend: Bool
        var envHash: UInt64
        var reads: [MemoRead]
        var nestedIds: [String]
        var passBuilt: UInt64
        var element: Any
        var virtualRowBox: AnyObject?
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var entriesWithReadsCount: Int = 0
    private var generation: UInt64 = 0
    private var passCounter: UInt64 = 1
    private var viewReads: [MemoRead] = []
    private var viewReadsPass: UInt64 = 0
    private var buildCount: UInt64 = 0

    @inline(__always)
    private func setEntryLocked(_ key: String, _ entry: Entry) {
        if let old = entries.updateValue(entry, forKey: key), !old.reads.isEmpty {
            entriesWithReadsCount -= 1
        }
        if !entry.reads.isEmpty {
            entriesWithReadsCount += 1
        }
    }

    @inline(__always)
    private func removeEntryLocked(_ key: String) {
        if let old = entries.removeValue(forKey: key), !old.reads.isEmpty {
            entriesWithReadsCount -= 1
        }
    }

    /// Number of entries currently retained in the cache (`MemoCache::len`).
    public var len: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    /// Cumulative number of cache-miss subtree builds (`MemoCache::builds`).
    public var builds: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return buildCount
    }

    public init() {}

    @discardableResult
    public func advancePass() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        passCounter &+= 1
        return passCounter
    }

    /// Returns the pass number that the next `advancePass()` / `MemoScope.enter` will receive (`memo::next_pass`).
    public func nextPass() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return passCounter &+ 1
    }

    /// Current pass counter without advancing.
    public var currentPass: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return passCounter
    }

    /// Marks cached entries so the next build re-verifies against a new pass (`memo::as_next_build`).
    @discardableResult
    public func asNextBuild() -> UInt64 {
        advancePass()
    }

    /// Trims unused scratch/storage capacity at rest (`MemoCache::rest`).
    public func rest() {
        lock.lock()
        if entries.capacity > max(entries.count * 2, 64) {
            entries = Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0.value) })
        }
        lock.unlock()
    }

    /// Evicts entries not touched or built since `minPass` (`memo::keep_since`).
    public func keepSince(_ minPass: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        var evicted: [String] = []
        for (key, value) in entries where value.passBuilt < minPass {
            evicted.append(key)
        }
        for key in evicted {
            removeEntryLocked(key)
        }
    }

    /// Removes specific scoped cache entries by key.
    public func removeEntries(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        lock.lock()
        for id in ids {
            removeEntryLocked(id)
        }
        lock.unlock()
    }

    /// Marks cached entries used when their enclosing cached virtual row is reused directly (`keep_rows`, `25916a93`).
    func touchEntries(ids: Set<String>, pass: UInt64) {
        guard !ids.isEmpty else { return }
        lock.lock()
        for id in ids {
            if let index = entries.index(forKey: id), entries.values[index].passBuilt != pass {
                entries.values[index].passBuilt = pass
            }
        }
        lock.unlock()
    }

    public func getOrBuild<State, Deps: Equatable>(
        id: String,
        deps: Deps,
        file: String = #fileID,
        line: UInt = #line,
        column: UInt = #column,
        build: () -> El<State>
    ) -> (element: El<State>, hit: Bool) {
        getOrBuildMemo(
            rawId: id,
            deps: deps,
            ignoreDuplicateGuard: false,
            callerLocation: "\(file):\(line):\(column)",
            build: build
        )
    }

    func getOrBuildMemo<State, Deps: Equatable>(
        rawId: String,
        elementKey: String? = nil,
        deps: Deps,
        ignoreDuplicateGuard: Bool = false,
        callerLocation: String? = nil,
        site: String = "",
        callerFile: String? = nil,
        callerLine: UInt = 0,
        callerColumn: UInt = 0,
        onReuse: ((Deps) -> Void)? = nil,
        build: () -> El<State>
    ) -> (element: El<State>, hit: Bool) {
        let srgb = Theme.blendsSrgb()
        let scope = MemoScope.current
        let scopedId = scope?.scopedId(for: rawId) ?? rawId
        let env = scope?.envHash ?? MemoScope.activeEnvHash
        let curGeometry = scope?.geometry ?? MemoGeometry()

        func attachMemoKey(_ el: El<State>) -> El<State> {
            let key = elementKey ?? rawId
            guard !key.hasPrefix("cached:") else { return el }
            let existing = el.keyId
            if let existing, existing != key {
                let resolvedSite = !site.isEmpty ? site
                    : (callerLocation ?? callerFile.map { "\($0):\(callerLine)" } ?? "")
                PerfWarn.memoKeyReplaced(
                    id: key,
                    existing: existing,
                    site: resolvedSite
                )
            }
            var out = el
            if existing != key {
                if let callerFile {
                    out = out.key(key, file: callerFile, line: callerLine, column: callerColumn)
                } else {
                    out = out.key(key)
                    if let callerLocation { out.keyLocation = callerLocation }
                }
            }
            return out
        }

        // Same-pass duplicate memo IDs bypass caching (`memo.rs:1067`), but still propagate reads
        // made inside the colliding build to the enclosing memo.
        if !ignoreDuplicateGuard, let scope, !scope.isVerificationDryRun {
            if !scope.seenScopedIds.insert(scopedId).inserted {
                let savedTracked = TrackedRecorder.pause()
                scope.prefixStack.append(rawId)
                scope.readFrames.append([])
                scope.nestedFrames.append([])
                let built = attachMemoKey(build())
                TrackedRecorder.resume(savedTracked)
                let capturedReads = scope.readFrames.popLast() ?? []
                _ = scope.nestedFrames.popLast()
                _ = scope.prefixStack.popLast()
                for r in capturedReads { scope.record(r) }
                return (built, false)
            }
        }

        lock.lock()
        if let entryIndex = entries.index(forKey: scopedId),
           entries.values[entryIndex].srgbBlend == srgb,
           entries.values[entryIndex].envHash == env,
           entries.values[entryIndex].equals(deps),
           entries.values[entryIndex].reads.allSatisfy({ $0.matches(curGeometry) }),
           let cached = entries.values[entryIndex].element as? El<State> {
            let dryRun = scope?.isVerificationDryRun ?? false
            let recordedReads = entries.values[entryIndex].reads
            let cachedDeps = onReuse != nil ? (entries.values[entryIndex].deps as? Deps) : nil
            var singleNested: String?
            var touchedNested: Set<String> = []
            if !dryRun {
                let pass = scope?.pass ?? passCounter
                entries.values[entryIndex].passBuilt = pass
                let nested = entries.values[entryIndex].nestedIds
                if nested.count == 1, let childIndex = entries.index(forKey: nested[0]),
                   entries.values[childIndex].nestedIds.isEmpty {
                    entries.values[childIndex].passBuilt = pass
                    singleNested = nested[0]
                } else if !nested.isEmpty {
                    touchedNested = markNestedTouchedLocked(nested, pass: pass)
                }
            }
            lock.unlock()
            if !dryRun {
                if let onReuse, let cachedDeps { onReuse(cachedDeps) }
                if !recordedReads.isEmpty {
                    for r in recordedReads { scope?.record(r) }
                }
                scope?.recordNested(scopedId)
                scope?.allTouchedScopedIds.insert(scopedId)
                if let singleNested {
                    scope?.allTouchedScopedIds.insert(singleNested)
                } else if !touchedNested.isEmpty {
                    scope?.allTouchedScopedIds.formUnion(touchedNested)
                }
            }
            return (cached, true)
        }
        lock.unlock()

        let savedTracked = TrackedRecorder.pause()
        scope?.prefixStack.append(rawId)
        scope?.readFrames.append([])
        scope?.nestedFrames.append([])
        var built = attachMemoKey(build())
        if !built.children.isEmpty { built.memoLayoutChildren = MemoLayoutChildren(built.children) }
        TrackedRecorder.resume(savedTracked)
        let capturedReads = scope?.readFrames.popLast() ?? []
        let capturedNested = scope?.nestedFrames.popLast() ?? []
        _ = scope?.prefixStack.popLast()

        let pass = scope?.pass ?? passCounter
        lock.lock()
        buildCount &+= 1
        setEntryLocked(scopedId, Entry(
            deps: deps,
            equals: { other in (other as? Deps) == deps },
            srgbBlend: srgb,
            envHash: env,
            reads: capturedReads,
            nestedIds: capturedNested,
            passBuilt: pass,
            element: built
        ))
        lock.unlock()
        for r in capturedReads { scope?.record(r) }
        scope?.recordNested(scopedId)
        scope?.allTouchedScopedIds.insert(scopedId)
        return (built, false)
    }

    func getOrBuildRegion<State, Inputs: Equatable>(
        rawId: String,
        inputs: Inputs,
        build: () -> El<State>
    ) -> (element: El<State>, hit: Bool) {
        let srgb = Theme.blendsSrgb()
        let scope = MemoScope.current
        let scopedId = "region:\(scope?.scopedId(for: rawId) ?? rawId)"
        let env = scope?.envHash ?? MemoScope.activeEnvHash
        let curGeometry = scope?.geometry ?? MemoGeometry()

        // Same-pass duplicate region IDs bypass caching (`memo.rs:638,663-664`).
        if let scope, !scope.isVerificationDryRun {
            if !scope.seenScopedIds.insert(scopedId).inserted {
                var built = build()
                if !rawId.hasPrefix("cached:") && built.keyId == nil { built = built.key(rawId) }
                return (built, false)
            }
        }

        lock.lock()
        if let entryIndex = entries.index(forKey: scopedId),
           entries.values[entryIndex].srgbBlend == srgb,
           entries.values[entryIndex].envHash == env,
           entries.values[entryIndex].equals(inputs),
           entries.values[entryIndex].reads.allSatisfy({ $0.matches(curGeometry) }),
           let cached = entries.values[entryIndex].element as? El<State> {
            let dryRun = scope?.isVerificationDryRun ?? false
            let recordedReads = entries.values[entryIndex].reads
            var touchedNested: Set<String> = []
            if !dryRun {
                let pass = scope?.pass ?? passCounter
                entries.values[entryIndex].passBuilt = pass
                let nested = entries.values[entryIndex].nestedIds
                if !nested.isEmpty {
                    touchedNested = markNestedTouchedLocked(nested, pass: pass)
                }
            }
            lock.unlock()
            if !dryRun {
                if !recordedReads.isEmpty {
                    for r in recordedReads { scope?.record(r) }
                }
                scope?.recordNested(scopedId)
                scope?.allTouchedScopedIds.insert(scopedId)
                if !touchedNested.isEmpty {
                    scope?.allTouchedScopedIds.formUnion(touchedNested)
                }
                #if DEBUG
                let savedTracked = TrackedRecorder.pause()
                let prevDry = scope?.isVerificationDryRun ?? false
                scope?.isVerificationDryRun = true
                scope?.prefixStack.append("region:\(rawId)")
                scope?.readFrames.append([])
                scope?.nestedFrames.append([])
                MemoRegionWarningsStore.recordIfMismatch(id: rawId, reused: cached, rebuild: build)
                _ = scope?.nestedFrames.popLast()
                _ = scope?.readFrames.popLast()
                _ = scope?.prefixStack.popLast()
                scope?.isVerificationDryRun = prevDry
                TrackedRecorder.resume(savedTracked)
                #endif
            }
            var reused = cached
            reused.memoRegionReused = true
            reused.memoRegionEnvHash = env
            return (reused, true)
        }
        lock.unlock()

        TrackedRecorder.pushEmpty()
        scope?.prefixStack.append("region:\(rawId)")
        scope?.readFrames.append([])
        scope?.nestedFrames.append([])

        var built = build()
        if !rawId.hasPrefix("cached:") && built.keyId == nil { built = built.key(rawId) }

        if !built.children.isEmpty { built.memoLayoutChildren = MemoLayoutChildren(built.children) }
        let trackedDeps = TrackedRecorder.pop()
        var capturedReads = scope?.readFrames.popLast() ?? []
        let capturedNested = scope?.nestedFrames.popLast() ?? []
        _ = scope?.prefixStack.popLast()

        for (cellId, ver) in trackedDeps {
            capturedReads.append(.tracked(cellId: cellId, version: ver))
        }

        let pass = scope?.pass ?? passCounter
        lock.lock()
        buildCount &+= 1
        setEntryLocked(scopedId, Entry(
            deps: inputs,
            equals: { other in (other as? Inputs) == inputs },
            srgbBlend: srgb,
            envHash: env,
            reads: capturedReads,
            nestedIds: capturedNested,
            passBuilt: pass,
            element: built
        ))
        lock.unlock()
        for r in capturedReads { scope?.record(r) }
        scope?.recordNested(scopedId)
        scope?.allTouchedScopedIds.insert(scopedId)
        return (built, false)
    }

    @discardableResult
    private func markNestedTouchedLocked(_ nestedIds: [String], pass: UInt64) -> Set<String> {
        guard !nestedIds.isEmpty else { return [] }
        var queue = nestedIds
        var visited: Set<String> = []
        while let nid = queue.popLast() {
            guard visited.insert(nid).inserted, let idx = entries.index(forKey: nid) else { continue }
            entries.values[idx].passBuilt = pass
            let grandchildren = entries.values[idx].nestedIds
            if !grandchildren.isEmpty { queue.append(contentsOf: grandchildren) }
        }
        return visited
    }

    /// Returns `true` if any cached entry from the most recent pass read layout/caret geometry that differs in `geometry`.
    func setViewReads(_ reads: [MemoRead], pass: UInt64) {
        lock.lock()
        viewReads = reads
        viewReadsPass = pass
        lock.unlock()
    }

    func appendViewReads(_ reads: [MemoRead], pass: UInt64) {
        guard !reads.isEmpty else { return }
        lock.lock()
        if viewReadsPass != pass {
            viewReads = reads
            viewReadsPass = pass
        } else {
            viewReads.append(contentsOf: reads)
        }
        lock.unlock()
    }

    /// An unobserved frame does not need to assemble geometry for every mounted key.
    internal func hasInvalidatedReads(computing geometry: () -> MemoGeometry) -> Bool {
        let hasReads = lock.withLock {
            (viewReadsPass == passCounter && !viewReads.isEmpty)
                || (entriesWithReadsCount > 0 && entries.values.contains { $0.passBuilt == passCounter && !$0.reads.isEmpty })
        }
        return hasReads && hasInvalidatedReads(against: geometry())
    }

    public func hasInvalidatedReads(against geometry: [String: MemoElementGeometry]) -> Bool {
        hasInvalidatedReads(against: MemoGeometry(geometry))
    }

    private func hasInvalidatedReads(against geometry: MemoGeometry) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if viewReadsPass == passCounter {
            for r in viewReads where !r.matches(geometry) {
                return true
            }
        }
        if entriesWithReadsCount > 0 {
            for (_, entry) in entries where entry.passBuilt == passCounter && !entry.reads.isEmpty {
                for r in entry.reads where !r.matches(geometry) {
                    return true
                }
            }
        }
        return false
    }

    internal func observesTrackedCell(_ id: UInt32) -> Bool {
        func readsCell(_ reads: [MemoRead]) -> Bool {
            reads.contains { read in
                guard case .tracked(let cellId, _) = read else { return false }
                return cellId == id
            }
        }
        lock.lock()
        defer { lock.unlock() }
        return (viewReadsPass == passCounter && readsCell(viewReads))
            || (entriesWithReadsCount > 0 && entries.values.contains {
                $0.passBuilt == passCounter && readsCell($0.reads)
            })
    }

    /// Drops all cached subtrees (e.g. on hot reload or theme change).
    public func invalidateAll() {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll()
        entriesWithReadsCount = 0
        viewReads.removeAll()
        generation &+= 1
    }

    /// Alias matching `memo::MemoCache::clear`.
    public func clear() {
        invalidateAll()
    }

    public func invalidate(id: String) {
        lock.lock()
        defer { lock.unlock() }
        removeEntryLocked(id)
    }

    /// Removes all cached entries where the full key or any `/`-delimited segment starts with `prefix` (including `region:` segments).
    public func evictPrefix(_ prefix: String) {
        lock.lock()
        defer { lock.unlock() }
        var evicted: [String] = []
        for key in entries.keys {
            let matchesWhole = key.hasPrefix(prefix) || key.hasPrefix("region:\(prefix)")
            let matchesSegment = !matchesWhole && key.split(separator: "/").contains { seg in
                if seg.hasPrefix(prefix) { return true }
                if seg.hasPrefix("region:") {
                    return seg.dropFirst(7).hasPrefix(prefix)
                }
                return false
            }
            if matchesWhole || matchesSegment {
                evicted.append(key)
            }
        }
        for key in evicted {
            removeEntryLocked(key)
        }
        generation &+= 1
    }

    public func invalidateByPrefix(_ prefix: String) {
        evictPrefix(prefix)
    }

    public var currentGeneration: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return generation
    }

    /// Returns cached region element if all previously read `Tracked` cell versions still match.
    func getRegionIfValid<State>(id: String) -> El<State>? {
        let srgb = Theme.blendsSrgb()
        lock.lock()
        defer { lock.unlock() }
        guard let existing = entries["region:\(id)"],
              existing.srgbBlend == srgb,
              let cached = existing.element as? El<State> else {
            return nil
        }
        for r in existing.reads {
            if case .tracked(let cellId, let recordedVer) = r,
               TrackedIDGenerator.version(for: cellId) != recordedVer {
                return nil
            }
        }
        return cached
    }
}

/// Memoizes a declarative `El<State>` subtree by `deps` (`rune::memo`).
public func memo<State, Deps: Equatable>(
    _ id: String,
    deps: Deps,
    cache: MemoCache? = nil,
    file: String = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    build: () -> El<State>
) -> El<State> {
    let target = cache ?? MemoScope.activeCache ?? .shared
    return target.getOrBuildMemo(
        rawId: id,
        deps: deps,
        callerFile: file,
        callerLine: line,
        callerColumn: column,
        build: build
    ).element
}

/// Typed storage for a `memoizedVirtualRow` cache entry. Eliminates existential `Any` boxing,
/// dynamic casts, `:0`/`:1` key string allocations, and double-lock lookups on every row hit.
private final class VirtualRowMemoBox<State, Inputs: Equatable, Context: AnyObject> {
    struct VariantSlot {
        var element: El<State>
        var context: Context
        var reads: [MemoRead]
        var nestedIds: [String]
        var rowLayout: VirtualRowLayout<State>?
    }

    var deps: Inputs
    var srgbBlend: Bool
    var envHash: UInt64
    var primary: VariantSlot?
    var secondary: VariantSlot?

    init(deps: Inputs, srgbBlend: Bool, envHash: UInt64) {
        self.deps = deps
        self.srgbBlend = srgbBlend
        self.envHash = envHash
    }
}

extension MemoCache {
    fileprivate func getOrBuildVirtualRow<State, Inputs: Equatable, Context: AnyObject>(
        id: String,
        deps: Inputs,
        variant: Bool?,
        variantsShareLayout: Bool,
        scope: MemoBuildScope,
        callerFile: String,
        callerLine: UInt,
        callerColumn: UInt,
        makeContext: () -> Context,
        updateContext: (Context) -> Void,
        build: (Context) -> El<State>
    ) -> VirtualRowContent<State> {
        let srgb = Theme.blendsSrgb()
        let scopedId = scope.scopedId(for: id)
        let env = scope.envHash
        let curGeometry = scope.geometry
        let dryRun = scope.isVerificationDryRun
        let pass = scope.pass
        let useSecondary = (variant == true)

        func attachMemoKey(_ el: El<State>) -> El<State> {
            guard !id.hasPrefix("cached:") else { return el }
            let existing = el.keyId
            if let existing, existing != id {
                PerfWarn.memoKeyReplaced(id: id, existing: existing, site: "\(callerFile):\(callerLine)")
            }
            if existing == id { return el }
            return el.key(id, file: callerFile, line: callerLine, column: callerColumn)
        }

        // Same-pass duplicate IDs bypass caching (`memo.rs:1067`).
        if !dryRun, !scope.seenScopedIds.insert(scopedId).inserted {
            let built = attachMemoKey(build(makeContext()))
            return VirtualRowContent(built)
        }

        var existingBox: VirtualRowMemoBox<State, Inputs, Context>?
        var hitSlot: VirtualRowMemoBox<State, Inputs, Context>.VariantSlot?
        var otherLayout: VirtualRowLayout<State>?
        var singleNested: String?
        var touchedNested: Set<String> = []

        func touchNestedLocked(_ ids: [String]) {
            if ids.isEmpty { return }
            if ids.count == 1, let childIdx = entries.index(forKey: ids[0]),
               entries.values[childIdx].nestedIds.isEmpty {
                entries.values[childIdx].passBuilt = pass
                if singleNested == nil && touchedNested.isEmpty {
                    singleNested = ids[0]
                } else if singleNested != ids[0] {
                    if let prev = singleNested {
                        touchedNested.insert(prev)
                        singleNested = nil
                    }
                    touchedNested.insert(ids[0])
                }
            } else {
                let visited = markNestedTouchedLocked(ids, pass: pass)
                if !visited.isEmpty {
                    if let prev = singleNested {
                        touchedNested.insert(prev)
                        singleNested = nil
                    }
                    touchedNested.formUnion(visited)
                }
            }
        }

        lock.lock()
        if let entryIndex = entries.index(forKey: scopedId),
           let box = entries.values[entryIndex].virtualRowBox as? VirtualRowMemoBox<State, Inputs, Context>,
           box.srgbBlend == srgb,
           box.envHash == env,
           box.deps == deps {
            existingBox = box
            // Share the primary variant's layout projection when building or hitting secondary.
            if !dryRun, variantsShareLayout, useSecondary, var primary = box.primary,
               primary.reads.isEmpty, let memo = primary.element.memoLayoutChildren,
               memo.traits.isDisjoint(with: [.mutableLayout, .virtual, .growth, .duplicateKeys]) {
                if let retained = primary.rowLayout {
                    otherLayout = retained
                } else {
                    let layout = VirtualRowLayout(children: memo, owner: primary.context)
                    primary.rowLayout = layout
                    box.primary = primary
                    otherLayout = layout
                }
            }
            let active = useSecondary ? box.secondary : box.primary
            if let active, active.reads.allSatisfy({ $0.matches(curGeometry) }) {
                hitSlot = active
                if !dryRun {
                    entries.values[entryIndex].passBuilt = pass
                    let hadReads = !entries.values[entryIndex].reads.isEmpty
                    let hasReads = !active.reads.isEmpty
                    if hadReads != hasReads {
                        entriesWithReadsCount += hasReads ? 1 : -1
                    }
                    entries.values[entryIndex].reads = active.reads
                    touchNestedLocked(active.nestedIds)
                    if let alt = useSecondary ? box.primary : box.secondary,
                       alt.nestedIds != active.nestedIds {
                        touchNestedLocked(alt.nestedIds)
                    }
                }
            } else if !dryRun {
                // Keep dormant alternate's nested memos alive while building the active variant.
                entries.values[entryIndex].passBuilt = pass
                if let alt = useSecondary ? box.primary : box.secondary {
                    touchNestedLocked(alt.nestedIds)
                }
            }
        }
        lock.unlock()

        if let hit = hitSlot {
            if !dryRun {
                updateContext(hit.context)
                if !hit.reads.isEmpty {
                    for r in hit.reads { scope.record(r) }
                }
                scope.recordNested(scopedId)
                scope.allTouchedScopedIds.insert(scopedId)
                if let singleNested {
                    scope.allTouchedScopedIds.insert(singleNested)
                } else if !touchedNested.isEmpty {
                    scope.allTouchedScopedIds.formUnion(touchedNested)
                }
            }
            return VirtualRowContent(memoized: hit.element, owner: hit.context, layoutProjection: otherLayout)
        }

        // Cache miss for the active variant: build using the shared row prefix `id` so nested
        // memos (such as syntax-highlighted diff code) are shared across both variants.
        let savedTracked = TrackedRecorder.pause()
        scope.prefixStack.append(id)
        scope.readFrames.append([])
        scope.nestedFrames.append([])
        let context = makeContext()
        var built = attachMemoKey(build(context))
        if !built.children.isEmpty { built.memoLayoutChildren = MemoLayoutChildren(built.children) }
        TrackedRecorder.resume(savedTracked)
        let capturedReads = scope.readFrames.popLast() ?? []
        let capturedNested = scope.nestedFrames.popLast() ?? []
        _ = scope.prefixStack.popLast()

        let builtSlot = VirtualRowMemoBox<State, Inputs, Context>.VariantSlot(
            element: built, context: context, reads: capturedReads, nestedIds: capturedNested, rowLayout: nil
        )
        let box = existingBox ?? VirtualRowMemoBox<State, Inputs, Context>(deps: deps, srgbBlend: srgb, envHash: env)

        lock.lock()
        if useSecondary {
            box.secondary = builtSlot
        } else {
            box.primary = builtSlot
        }
        let allNested: [String]
        if let alt = useSecondary ? box.primary : box.secondary, !alt.nestedIds.isEmpty, alt.nestedIds != capturedNested {
            var merged = capturedNested
            for nid in alt.nestedIds where !merged.contains(nid) { merged.append(nid) }
            allNested = merged
        } else {
            allNested = capturedNested
        }
        buildCount &+= 1
        setEntryLocked(scopedId, Entry(
            deps: deps,
            equals: { other in (other as? Inputs) == deps },
            srgbBlend: srgb,
            envHash: env,
            reads: capturedReads,
            nestedIds: allNested,
            passBuilt: pass,
            element: built,
            virtualRowBox: box
        ))
        lock.unlock()

        for r in capturedReads { scope.record(r) }
        scope.recordNested(scopedId)
        scope.allTouchedScopedIds.insert(scopedId)
        if let singleNested {
            scope.allTouchedScopedIds.insert(singleNested)
        } else if !touchedNested.isEmpty {
            scope.allTouchedScopedIds.formUnion(touchedNested)
        }
        return VirtualRowContent(memoized: built, owner: context, layoutProjection: otherLayout)
    }
}

/// Retains the subtree's event context alongside its memo entry. Updating the author-supplied
/// callbacks on a cache hit preserves fresh closures without invalidating the layout subtree.
/// A boolean variant can retain both visited alternatives until the inputs change or the owner unmounts.
/// Set `variantsShareLayout` only for alternatives with the same keyed subtree, intrinsic text and
/// layout at every size. The input, accessibility and paint passes still receive the active alternative.
package func memoizedVirtualRow<State, Inputs: Equatable, Context: AnyObject>(
    _ id: String,
    deps: Inputs,
    variant: Bool? = nil,
    variantsShareLayout: Bool = false,
    makeContext: () -> Context,
    updateContext: @escaping (Context) -> Void,
    file: String = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    build: (Context) -> El<State>
) -> VirtualRowContent<State> {
    guard let scope = MemoScope.current else { return VirtualRowContent(build(makeContext())) }
    return scope.cache.getOrBuildVirtualRow(
        id: id, deps: deps, variant: variant, variantsShareLayout: variantsShareLayout,
        scope: scope, callerFile: file, callerLine: line, callerColumn: column,
        makeContext: makeContext, updateContext: updateContext, build: build
    )
}

/// Unlabelled `memo` convenience matching upstream `rune::memo("id", deps) { ... }`.
public func memo<State, Deps: Equatable>(
    _ id: String,
    _ deps: Deps,
    cache: MemoCache? = nil,
    file: String = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    build: () -> El<State>
) -> El<State> {
    memo(id, deps: deps, cache: cache, file: file, line: line, column: column, build: build)
}

/// Memoizes a declarative `El<State>` subtree by an explicit `UInt64` version hash (`rune::memo_with_hash`).
public func memoWithHash<State>(
    _ id: String,
    _ versionHash: UInt64,
    cache: MemoCache? = nil,
    file: String = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    build: () -> El<State>
) -> El<State> {
    memo(id, deps: versionHash, cache: cache, file: file, line: line, column: column, build: build)
}

// MARK: - Tracked State & Region Memoization (`rune::tracked`)

internal enum TrackedRecorder {
    private final class Box: @unchecked Sendable {
        var stack: [[UInt32: UInt64]] = []
    }

    #if os(WASI)
    // The Preview 1 reactor runs on a single WebAssembly instance thread.
    private static let box = Box()
    #else
    private static let threadKey = "rune.trackedRecorderStack"

    private static var box: Box {
        let dict = RuneExecutionContext.locals
        if let existing = dict[threadKey] as? Box {
            return existing
        }
        let created = Box()
        dict[threadKey] = created
        return created
    }

    #endif

    static func pushEmpty() {
        box.stack.append([:])
    }

    static func pop() -> [UInt32: UInt64] {
        box.stack.popLast() ?? [:]
    }

    static func record(id: UInt32, version: UInt64) {
        let b = box
        guard !b.stack.isEmpty else { return }
        b.stack[b.stack.count - 1][id] = version
    }

    static func replay(_ entries: [(id: UInt32, version: UInt64)]) {
        guard !entries.isEmpty else { return }
        let b = box
        guard let index = b.stack.indices.last else { return }
        for entry in entries {
            b.stack[index][entry.id] = TrackedIDGenerator.version(for: entry.id)
        }
    }

    static func pause() -> [[UInt32: UInt64]] {
        let b = box
        let saved = b.stack
        b.stack = []
        return saved
    }

    static func resume(_ saved: [[UInt32: UInt64]]) {
        box.stack = saved
    }
}

enum TrackedIDGenerator {
    static let lock = NSLock()
    nonisolated(unsafe) static var nextRawId: UInt32 = 1
    nonisolated(unsafe) static var versions: [UInt32: UInt64] = [:]

    static func next() -> UInt32 {
        lock.lock()
        defer { lock.unlock() }
        let id = nextRawId
        nextRawId &+= 1
        versions[id] = 0
        return id
    }

    static func setVersion(_ v: UInt64, for id: UInt32) {
        lock.lock()
        versions[id] = v
        lock.unlock()
    }

    static func version(for id: UInt32) -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return versions[id] ?? 0
    }

    static func remove(_ id: UInt32) {
        lock.lock()
        versions.removeValue(forKey: id)
        lock.unlock()
    }

    /// Checks whether every `(id, version)` pair still matches its cell's current version under
    /// a single lock acquisition (`rune_core::tracked::all_hold`).
    static func allHold(_ reads: [(id: UInt32, version: UInt64)]) -> Bool {
        if reads.isEmpty { return true }
        lock.lock()
        defer { lock.unlock() }
        for entry in reads {
            if (versions[entry.id] ?? 0) != entry.version {
                return false
            }
        }
        return true
    }
}

/// Hover is a paint input unless a view or virtual row explicitly reads its key.
internal final class HoverReadDependency {
    private var signal: Tracked<Bool>?

    func record() {
        guard let scope = MemoScope.current else { return }
        let tracked = signal ?? Tracked(false)
        signal = tracked
        scope.record(.tracked(cellId: tracked.id, version: tracked.version))
    }

    func changed(in cache: MemoCache) -> Bool {
        guard let signal else { return false }
        signal.touch()
        return cache.observesTrackedCell(signal.id)
    }
}

/// A value whose reads are recorded inside `region(_:)` blocks and whose writes bump a version (`rune::Tracked<T>`).
public final class Tracked<T>: @unchecked Sendable {
    public let id: UInt32
    private let lock = NSLock()
    private var storage: T
    private var _version: UInt64 = 0

    public init(_ value: T) {
        self.id = TrackedIDGenerator.next()
        self.storage = value
    }

    deinit {
        TrackedIDGenerator.remove(id)
    }

    /// Reads the value and records the dependency if inside a `region` build.
    public var value: T {
        get {
            lock.lock()
            let v = storage
            let ver = _version
            lock.unlock()

            TrackedRecorder.record(id: id, version: ver)
            return v
        }
        set {
            lock.lock()
            storage = newValue
            _version &+= 1
            let v = _version
            lock.unlock()
            TrackedIDGenerator.setVersion(v, for: id)
        }
    }

    public func modify(_ body: (inout T) -> Void) {
        lock.lock()
        body(&storage)
        _version &+= 1
        let v = _version
        lock.unlock()
        TrackedIDGenerator.setVersion(v, for: id)
    }

    /// Reads without recording a dependency.
    public var untracked: T {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    public func touch() {
        lock.lock()
        _version &+= 1
        let v = _version
        lock.unlock()
        TrackedIDGenerator.setVersion(v, for: id)
    }

    public var version: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return _version
    }

    /// Checks whether every `(id, version)` pair still matches its `Tracked` cell's current version
    /// under a single lock acquisition (`rune_core::tracked::all_hold`).
    public static func allHold(_ reads: [(id: UInt32, version: UInt64)]) -> Bool {
        TrackedIDGenerator.allHold(reads)
    }
}

/// Top-level convenience matching `rune_core::tracked::all_hold`.
public func trackedAllHold(_ reads: [(id: UInt32, version: UInt64)]) -> Bool {
    TrackedIDGenerator.allHold(reads)
}

/// The `Tracked` values a closure read, at the versions it read them (`trackedReads`),
/// for keeping a value derived from state outside a `region` while the state it came from is unchanged (`rune::Reads`).
public struct TrackedReads: Sendable {
    private let entries: [(id: UInt32, version: UInt64)]

    public init() {
        self.entries = []
    }

    internal init(entries: [(id: UInt32, version: UInt64)]) {
        self.entries = entries
    }

    var isEmpty: Bool { entries.isEmpty }

    /// Whether every recorded `(id, version)` still holds (`rune_core::tracked::all_hold`).
    public func allHold() -> Bool {
        TrackedIDGenerator.allHold(entries)
    }

    /// Whether any value read was written since.
    public func changed() -> Bool {
        !allHold()
    }

    /// Counts the values as read again by a `region` building around a caller that reuses what
    /// it derived from them instead of reading them directly (`Reads::read`).
    public func read() {
        TrackedRecorder.replay(entries)
    }

    internal var memoReads: [MemoRead] {
        entries.map { .tracked(cellId: $0.id, version: $0.version) }
    }
}

/// Rust alias for `TrackedReads` (`rune::Reads`).
public typealias Reads = TrackedReads

/// Runs `body`, recording which `Tracked` values it reads (`rune::tracked_reads`).
/// A `region` building around the call reads them too.
public func trackedReads<R>(_ body: () throws -> R) rethrows -> (R, TrackedReads) {
    TrackedRecorder.pushEmpty()
    var recorded: [UInt32: UInt64] = [:]
    let out: R
    do {
        out = try body()
        recorded = TrackedRecorder.pop()
    } catch {
        _ = TrackedRecorder.pop()
        throw error
    }
    let entries = recorded.keys.sorted().map { ($0, recorded[$0] ?? 0) }
    let reads = TrackedReads(entries: entries)
    reads.read()
    return (out, reads)
}

/// Builds and caches a region based on the `Tracked` values read during its build (`rune::region`).
public func region<State>(
    _ id: String,
    cache: MemoCache? = nil,
    build: () -> El<State>
) -> El<State> {
    regionWith(id, inputs: true, cache: cache, build: build)
}

/// Builds and caches a region keyed by both explicit `inputs` and any `Tracked` reads inside `build` (`rune::memo::region_with`).
public func regionWith<State, Inputs: Equatable>(
    _ id: String,
    inputs: Inputs,
    cache: MemoCache? = nil,
    build: () -> El<State>
) -> El<State> {
    let target = cache ?? MemoScope.activeCache ?? .shared
    return target.getOrBuildRegion(rawId: id, inputs: inputs, build: build).element
}

// MARK: - Latest-Wins Background Requests (`rune::latest`)

/// A latest-wins background request with optional debounce and stale-answer rejection (`rune::Latest<T>`).
public final class Latest<T: Sendable>: @unchecked Sendable {
    private let inner: LatestInner<T>
    private let pool: LatestPool
    private var debounceStorage: TimeInterval

    private static func clampedDebounce(_ seconds: TimeInterval) -> TimeInterval {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return min(seconds, Tx.maxWakeDelaySeconds)
    }

    public var debounceSeconds: TimeInterval {
        get {
            inner.cond.lock()
            defer { inner.cond.unlock() }
            return debounceStorage
        }
        set {
            inner.cond.lock()
            debounceStorage = Self.clampedDebounce(newValue)
            inner.cond.unlock()
        }
    }

    public init(
        waker: (@Sendable () -> Void)? = nil,
        debounceSeconds: TimeInterval = 0
    ) {
        self.pool = LatestPool.shared
        self.inner = LatestInner<T>(waker: waker)
        self.debounceStorage = Self.clampedDebounce(debounceSeconds)
    }

    internal init(
        pool: LatestPool,
        waker: (@Sendable () -> Void)? = nil,
        debounceSeconds: TimeInterval = 0
    ) {
        self.pool = pool
        self.inner = LatestInner<T>(waker: waker)
        self.debounceStorage = Self.clampedDebounce(debounceSeconds)
    }

    deinit {
        inner.cond.lock()
        let oldWaker = inner.slot.waker
        inner.slot.waker = nil
        let dropped = inner.slot.cancel()
        inner.cond.broadcast()
        inner.cond.unlock()
        _ = (oldWaker, dropped)
    }

    /// Builder-style debounce configuration (`latest.rs: debounce`).
    @discardableResult
    public func debounce(_ seconds: TimeInterval) -> Self {
        inner.cond.lock()
        debounceStorage = Self.clampedDebounce(seconds)
        inner.cond.unlock()
        return self
    }

    /// Whether a request is waiting out debounce or actively running.
    public var isPending: Bool {
        inner.cond.lock()
        defer { inner.cond.unlock() }
        return inner.slot.isPending
    }

    public func setWaker(_ waker: @escaping @Sendable () -> Void) {
        inner.cond.lock()
        let old = inner.slot.waker
        inner.slot.waker = waker
        inner.cond.unlock()
        _ = old
    }

    /// Submits a background task; only the newest request's result is retained.
    public func request<Input: Sendable>(
        _ input: Input,
        work: @escaping @Sendable (Input) -> T
    ) {
        requestOpt(input) { value in
            work(value)
        }
    }

    /// Submits a throwing background task; errors settle without landing or waking (`catch_unwind` parity).
    public func requestThrows<Input: Sendable>(
        _ input: Input,
        work: @escaping @Sendable (Input) throws -> T
    ) {
        inner.cond.lock()
        let oldKey = inner.slot.key
        inner.slot.key = nil
        let oldRequest = enqueueLocked(input, work: { value in try work(value) })
        _ = (oldKey, oldRequest)
    }

    /// Submits a background task that may settle with `nil` (superseding older answers without waking).
    public func requestOpt<Input: Sendable>(
        _ input: Input,
        work: @escaping @Sendable (Input) -> T?
    ) {
        inner.cond.lock()
        let oldKey = inner.slot.key
        inner.slot.key = nil
        let oldRequest = enqueueLocked(input, work: { value in work(value) })
        _ = (oldKey, oldRequest)
    }

    /// Submits `work` only if `key` differs from the previous request's key.
    public func requestIfChanged<Key: Hashable & Sendable>(
        key: Key,
        work: @escaping @Sendable (Key) -> T
    ) {
        inner.cond.lock()
        let wrapped = AnyHashable(key)
        if inner.slot.key == wrapped {
            inner.cond.unlock()
            return
        }
        let oldKey = inner.slot.key
        inner.slot.key = wrapped
        let oldRequest = enqueueLocked(key, work: { value in work(value) })
        _ = (oldKey, oldRequest)
    }

    private func enqueueLocked<Input: Sendable>(
        _ input: Input,
        work: @escaping @Sendable (Input) throws -> T?
    ) -> LatestSlot<T>.Request {
        let now = ProcessInfo.processInfo.systemUptime
        let rawDue = now + debounceStorage
        let due = rawDue.isFinite ? rawDue : now
        let oldRequest = inner.slot.wait(due: due, work: { try work(input) })
        let shouldSubmit = !inner.slot.driven
        if shouldSubmit {
            inner.slot.driven = true
        }
        inner.cond.broadcast()
        inner.cond.unlock()
        if shouldSubmit && !pool.submit(inner) {
            inner.cond.lock()
            inner.slot.driven = false
            inner.cond.unlock()
        }
        return oldRequest
    }

    /// Takes the latest completed result once, returning `nil` if none is ready.
    public func take() -> T? {
        inner.cond.lock()
        defer { inner.cond.unlock() }
        if case .settled(let out) = inner.slot.request {
            inner.slot.request = .settled(nil)
            return out
        }
        return nil
    }

    /// Cancels any in-flight or debounced request.
    public func cancel() {
        inner.cond.lock()
        let dropped = inner.slot.cancel()
        inner.cond.broadcast()
        inner.cond.unlock()
        _ = dropped
    }
}

// MARK: - Type-Erased Handler State Container (`rune::states`)

/// Holds primary app state and optional secondary stage state (`rune::States`).
public final class StatesContainer {
    private var primary: Any
    private var secondary: Any?

    public init(primary: Any, secondary: Any? = nil) {
        self.primary = primary
        self.secondary = secondary
    }

    public func read<S>(_ type: S.Type = S.self) -> S? {
        if let s = primary as? S { return s }
        return secondary as? S
    }

    public func mutate<S>(_ type: S.Type = S.self, _ body: (inout S) -> Void) -> Bool {
        if var s = primary as? S {
            body(&s)
            primary = s
            return true
        }
        if var s = secondary as? S {
            body(&s)
            secondary = s
            return true
        }
        return false
    }
}

// MARK: - Launch & Quit Marks (`rune::marks`)

/// Records process-level startup/shutdown milestones and pre-first-frame metrics (`rune::marks`),
/// with optional per-thread `TestScope` isolation (`rune_core::marks::TestScope`).
public final class LaunchMarks: @unchecked Sendable {
    public static let shared = LaunchMarks()

    fileprivate final class Store: @unchecked Sendable {
        var recordedMarks: [(name: String, date: Date)] = []
        var recordedMetrics: [(name: String, value: UInt64)] = []
        var recordedNotes: [(name: String, value: String)] = []
        var totalsDone: Bool = false
        var missed: Bool = false
        var textComplete: Bool = false
        var inputReady: Bool = false
        var onDisplayRecorded: Bool = false
        var keyArrived: Bool = false
        var keyHandled: Bool = false
        var pressArrived: Bool = false
        var pressHandled: Bool = false

        func recordMark(_ name: String, at date: Date) {
            if !recordedMarks.contains(where: { $0.name == name }) {
                recordedMarks.append((name, date))
            }
        }

        func addMetric(_ name: String, amount: UInt64) {
            guard !totalsDone else { return }
            if let idx = recordedMetrics.firstIndex(where: { $0.name == name }) {
                recordedMetrics[idx].value &+= amount
            } else {
                recordedMetrics.append((name, amount))
            }
        }

        func setNote(_ name: String, value: String, overwrite: Bool) {
            if let idx = recordedNotes.firstIndex(where: { $0.name == name }) {
                if overwrite {
                    recordedNotes[idx].value = value
                }
            } else {
                recordedNotes.append((name, value))
            }
        }

        func reset() {
            recordedMarks.removeAll()
            recordedMetrics.removeAll()
            recordedNotes.removeAll()
            totalsDone = false
            missed = false
            textComplete = false
            inputReady = false
            onDisplayRecorded = false
            keyArrived = false
            keyHandled = false
            pressArrived = false
            pressHandled = false
        }
    }

    /// Isolates launch marks, metrics, notes, and one-shot flags on the current thread for the
    /// lifetime of the scope (`rune_core::marks::TestScope`).
    public final class TestScope: @unchecked Sendable {
        private let previous: Store?
        private var finished = false

        fileprivate init(previous: Store?) {
            self.previous = previous
        }

        /// Restores the enclosing store immediately (also runs automatically in `deinit`).
        public func end() {
            guard !finished else { return }
            finished = true
            LaunchMarks.restoreLocalStore(previous)
        }

        deinit {
            end()
        }
    }

    /// RAII timer that records elapsed nanoseconds into `LaunchMarks` on `finish()` / `deinit` (`marks::Timed`).
    public final class Timed: @unchecked Sendable {
        private let name: String
        private let started: TimeInterval?
        private var recorded = false

        public init(_ name: String) {
            self.name = name
            self.started = LaunchMarks.shared.counting() ? ProcessInfo.processInfo.systemUptime : nil
        }

        public func finish() {
            guard !recorded, let started else { return }
            recorded = true
            let dt = max(0.0, ProcessInfo.processInfo.systemUptime - started)
            LaunchMarks.shared.addMetric(name, amount: UInt64(dt * 1_000_000_000.0))
        }

        deinit {
            finish()
        }
    }

    private static let scopeCountLock = NSLock()
    nonisolated(unsafe) private static var activeTestScopes: Int = 0
    #if os(WASI)
    nonisolated(unsafe) private static var wasiLocalStore: Store? = nil
    #else
    private static let threadLocalKey = "rune.launchMarks.localStore"
    #endif

    /// Installs a fresh thread-local launch-marks store until the returned `TestScope` is ended or deinitialized.
    public static func testScope() -> TestScope {
        scopeCountLock.lock()
        activeTestScopes += 1
        scopeCountLock.unlock()
        let prev = currentLocalStore()
        setLocalStore(Store())
        return TestScope(previous: prev)
    }

    /// Runs `body` inside an isolated thread-local launch-marks `TestScope`.
    public static func withTestScope<R>(_ body: () throws -> R) rethrows -> R {
        let scope = testScope()
        defer { scope.end() }
        return try body()
    }

    private static func currentLocalStore() -> Store? {
        #if os(WASI)
        return wasiLocalStore
        #else
        return RuneExecutionContext.locals[threadLocalKey] as? Store
        #endif
    }

    private static func setLocalStore(_ store: Store?) {
        #if os(WASI)
        wasiLocalStore = store
        #else
        if let store {
            RuneExecutionContext.locals[threadLocalKey] = store
        } else {
            RuneExecutionContext.locals.removeObject(forKey: threadLocalKey)
        }
        #endif
    }

    private static func restoreLocalStore(_ previous: Store?) {
        setLocalStore(previous)
        scopeCountLock.lock()
        activeTestScopes = max(0, activeTestScopes - 1)
        scopeCountLock.unlock()
    }

    private let lock = NSLock()
    private let globalStore = Store()

    public init() {}

    private func withActiveStore<R>(_ body: (Store) -> R) -> R {
        if self === LaunchMarks.shared {
            LaunchMarks.scopeCountLock.lock()
            let hasScopes = LaunchMarks.activeTestScopes > 0
            LaunchMarks.scopeCountLock.unlock()
            if hasScopes, let local = LaunchMarks.currentLocalStore() {
                return body(local)
            }
        }
        lock.lock()
        defer { lock.unlock() }
        return body(globalStore)
    }

    public func mark(_ name: String) {
        markAt(name, at: Date())
    }

    /// Records `name` at `date` unless already reached (`rune_core::marks::mark_at`).
    public func markAt(_ name: String, at date: Date) {
        withActiveStore { $0.recordMark(name, at: date) }
    }

    public func marks() -> [(name: String, date: Date)] {
        withActiveStore { $0.recordedMarks }
    }

    public func counting() -> Bool {
        withActiveStore { !$0.totalsDone }
    }

    public func addMetric(_ name: String, amount: UInt64) {
        withActiveStore { $0.addMetric(name, amount: amount) }
    }

    public func metrics() -> [(name: String, value: UInt64)] {
        withActiveStore { $0.recordedMetrics.sorted { $0.name < $1.name } }
    }

    public func setNote(_ name: String, value: String) {
        withActiveStore { $0.setNote(name, value: value, overwrite: true) }
    }

    /// Keeps the first `value` recorded for `key` (`rune_core::marks::note`).
    public func note(_ key: String, _ value: String) {
        withActiveStore { $0.setNote(key, value: value, overwrite: false) }
    }

    public func noted(_ key: String) -> Bool {
        withActiveStore { $0.recordedNotes.contains(where: { $0.name == key }) }
    }

    public func notes() -> [(name: String, value: String)] {
        withActiveStore { $0.recordedNotes.sorted { $0.name < $1.name } }
    }

    /// Records that a glyph missed the atlas in the current frame (`rune_core::marks::text_missed`).
    public func textMissed() {
        withActiveStore { $0.missed = true }
    }

    /// Records a frame presentation (`rune_core::marks::presented`).
    @discardableResult
    public func presented() -> Bool {
        let now = Date()
        return withActiveStore { s in
            let first = !s.totalsDone
            s.totalsDone = true
            let wasMissed = s.missed
            s.missed = false
            let complete = !wasMissed && !s.textComplete
            if complete { s.textComplete = true }
            if first { s.recordMark("frame.first.presented", at: now) }
            if complete { s.recordMark("text.complete", at: now) }
            return first
        }
    }

    /// Records the first presented drawable's real display time lazily (`rune_core::marks::on_display`).
    public func onDisplay(_ at: () -> Date) {
        let shouldRecord = withActiveStore { s -> Bool in
            guard !s.onDisplayRecorded else { return false }
            s.onDisplayRecorded = true
            return true
        }
        if shouldRecord {
            markAt("frame.first.on_display", at: at())
        }
    }

    public func inputArrived(key: Bool) {
        let now = Date()
        withActiveStore { s in
            if key {
                guard !s.keyArrived else { return }
                s.keyArrived = true
                s.recordMark("input.key.arrived", at: now)
            } else {
                guard !s.pressArrived else { return }
                s.pressArrived = true
                s.recordMark("input.press.arrived", at: now)
            }
        }
    }

    public func inputHandled(key: Bool) {
        let now = Date()
        withActiveStore { s in
            if key {
                guard !s.keyHandled else { return }
                s.keyHandled = true
                s.recordMark("input.key.handled", at: now)
            } else {
                guard !s.pressHandled else { return }
                s.pressHandled = true
                s.recordMark("input.press.handled", at: now)
            }
        }
    }

    public func loopWaits() {
        let now = Date()
        withActiveStore { s in
            guard s.totalsDone, !s.inputReady else { return }
            s.inputReady = true
            s.recordMark("input.ready", at: now)
        }
    }

    public func finishTotals() {
        withActiveStore { $0.totalsDone = true }
    }

    public func reset() {
        withActiveStore { $0.reset() }
    }

    // Static forwarding conveniences matching `rune::marks::*`
    public static func mark(_ name: String) { shared.mark(name) }
    public static func markAt(_ name: String, at date: Date) { shared.markAt(name, at: date) }
    public static func onDisplay(_ at: () -> Date) { shared.onDisplay(at) }
    @discardableResult
    public static func presented() -> Bool { shared.presented() }
    public static func textMissed() { shared.textMissed() }
    public static func inputArrived(key: Bool) { shared.inputArrived(key: key) }
    public static func inputHandled(key: Bool) { shared.inputHandled(key: key) }
    public static func loopWaits() { shared.loopWaits() }
    public static func counting() -> Bool { shared.counting() }
    public static func add(_ name: String, _ amount: UInt64) { shared.addMetric(name, amount: amount) }
    public static func note(_ key: String, _ value: String) { shared.note(key, value) }
    public static func noted(_ key: String) -> Bool { shared.noted(key) }
    public static func marks() -> [(name: String, date: Date)] { shared.marks() }
    public static func metrics() -> [(name: String, value: UInt64)] { shared.metrics() }
    public static func notes() -> [(name: String, value: String)] { shared.notes() }
}

/// Rust-parity alias for `LaunchMarks` (`rune::marks`).
public typealias Marks = LaunchMarks

// MARK: - Built-in UI Labels & Locale (`rune::labels`)

/// Built-in menu & field labels that Rune localizes via `RuneLabels` (`rune::Label`).
public enum RuneLabel: Sendable, Hashable {
    case cut
    case copy
    case paste
    case selectAll
    case undo
    case redo
    case learnSpelling
    case noGuesses
    case spellcheck
    case spellcheckLanguages
    case language(String)
    case menu(String)
    case minimize
    case maximize
    case restore
    case zoom
    case close
    case bringAllToFront
    case startDictation
    case emojiAndSymbols
    case about(String)
    case services
    case hide(String)
    case hideOthers
    case showAll
    case quit(String)
    /// A Markdown block's marker before `n` lines nested past the container bound (`Label::MoreNestedLines`, `#1122`).
    case moreNestedLines(Int)
    case openLink
    case copyLink
    case saveImageAs
    case copyImage
    case copyImageAddress
    case key(String)
    case clear
    case closeTab
    case working
    case needsAttention
    case unread
    case failed
    case loading
    case search(String?)
    case zoomIn
    case zoomOut
    case zoomToFit
    case contextMenu

    public var englishDefault: String {
        switch self {
        case .cut: return "Cut"
        case .copy: return "Copy"
        case .paste: return "Paste"
        case .selectAll: return "Select All"
        case .undo: return "Undo"
        case .redo: return "Redo"
        case .learnSpelling: return "Learn Spelling"
        case .noGuesses: return "No Guesses Found"
        case .spellcheck: return "Spellcheck"
        case .spellcheckLanguages: return "Spellcheck Languages"
        case .language(let tag): return tag
        case .menu(let name): return name
        case .minimize: return "Minimize"
        case .maximize: return "Maximize"
        case .restore: return "Restore"
        case .zoom: return "Zoom"
        case .close: return "Close"
        case .bringAllToFront: return "Bring All to Front"
        case .startDictation: return "Start Dictation…"
        case .emojiAndSymbols: return "Emoji & Symbols"
        case .about(let app): return "About \(app)"
        case .services: return "Services"
        case .hide(let app): return "Hide \(app)"
        case .hideOthers: return "Hide Others"
        case .showAll: return "Show All"
        case .quit(let app): return "Quit \(app)"
        case .moreNestedLines(1): return "1 more nested line"
        case .moreNestedLines(let n): return "\(n) more nested lines"
        case .openLink: return "Open Link"
        case .copyLink: return "Copy Link"
        case .saveImageAs: return "Save Image As…"
        case .copyImage: return "Copy Image"
        case .copyImageAddress: return "Copy Image Address"
        case .key(let word): return word
        case .clear: return "Clear"
        case .closeTab: return "Close tab"
        case .working: return "Working"
        case .needsAttention: return "Needs attention"
        case .unread: return "Unread"
        case .failed: return "Failed"
        case .loading: return "Loading"
        case .search(let name):
            if let name, !name.isEmpty { return "Search \(name)" }
            return "Search"
        case .zoomIn: return "Zoom in"
        case .zoomOut: return "Zoom out"
        case .zoomToFit: return "Zoom to fit"
        case .contextMenu: return "Context menu"
        }
    }
}

/// Global label & locale registry (`rune::labels`).
public final class RuneLabels: @unchecked Sendable {
    public static let shared = RuneLabels()

    private let lock = NSLock()
    private var namer: (@Sendable (RuneLabel) -> String?)?
    private var currentLocale: String?
    private var rtl: Bool = false

    public init() {}

    public func setLabels(_ namer: (@Sendable (RuneLabel) -> String?)?) {
        lock.lock()
        defer { lock.unlock() }
        self.namer = namer
    }

    public func setLocale(_ tag: String?) {
        lock.lock()
        defer { lock.unlock() }
        self.currentLocale = tag
    }

    public func setDirection(isRTL: Bool) {
        lock.lock()
        defer { lock.unlock() }
        self.rtl = isRTL
    }

    public var isRTL: Bool {
        lock.lock()
        defer { lock.unlock() }
        return rtl
    }

    public var locale: String? {
        lock.lock()
        defer { lock.unlock() }
        return currentLocale
    }

    public func label(for key: RuneLabel) -> String {
        lock.lock()
        let fn = namer
        lock.unlock()
        return fn?(key) ?? key.englishDefault
    }
}

// MARK: - Compositor Hook (`rune::compose`)

/// Unique identifier for a GPU device instance (`rune::compose::DeviceKey`).
public struct DeviceKey: Sendable, Hashable {
    public let rawValue: UInt64

    private static let lock = NSLock()
    nonisolated(unsafe) private static var nextValue: UInt64 = 1

    public static func next() -> DeviceKey {
        lock.lock()
        defer { lock.unlock() }
        let v = nextValue
        nextValue &+= 1
        return DeviceKey(rawValue: v)
    }
}

/// Frame metadata passed to a `RuneCompositor`.
public struct CompositorFrameInfo: Sendable {
    public var deviceKey: DeviceKey
    public var pixelSize: (width: Int, height: Int)
    public var dt: Double
    public var updateMilliseconds: Double
    public var srgbBlend: Bool

    public init(
        deviceKey: DeviceKey,
        pixelSize: (width: Int, height: Int),
        dt: Double,
        updateMilliseconds: Double,
        srgbBlend: Bool = false
    ) {
        self.deviceKey = deviceKey
        self.pixelSize = pixelSize
        self.dt = dt
        self.updateMilliseconds = updateMilliseconds
        self.srgbBlend = srgbBlend
    }
}

/// One `El.effect` slot present in a frame's laid-out instances (`rune::compose::EffectSlot`).
public struct EffectSlot: Sendable, Equatable {
    public var index: UInt32
    public var mark: UInt32
    public var data: SIMD4<Float>
    public var rect: SIMD4<Float>
    public var scale: Float
    public var opacity: Float
    public var bleed: Float
    public var backdrop: Bool

    public init(
        index: UInt32,
        mark: UInt32,
        data: SIMD4<Float> = .zero,
        rect: SIMD4<Float> = .zero,
        scale: Float = 1.0,
        opacity: Float = 1.0,
        bleed: Float = 0.0,
        backdrop: Bool = false
    ) {
        self.index = index
        self.mark = mark
        self.data = data
        self.rect = rect
        self.scale = scale
        self.opacity = opacity
        self.bleed = bleed
        self.backdrop = backdrop
    }
}

/// Custom compositor hook protocol (`rune::compose::Compositor`).
public protocol RuneCompositor: AnyObject {
    func render(frame: CompositorFrameInfo)
    /// Drops GPU resources owned by the compositor right before a lost device is recreated (`Compositor::release_gpu`).
    func releaseGpu()
    var isAnimating: Bool { get }
    var drawsOwnContent: Bool { get }
    func summary() -> String?
}

public extension RuneCompositor {
    func releaseGpu() {}
    var isAnimating: Bool { false }
    var drawsOwnContent: Bool { true }
    func summary() -> String? { nil }
}

extension Runtime {
    internal func beginPaintGlyphFrame(pinnedMask: UInt32) {
        // The reference painter also protects the previous frame's page working set. Those
        // transient atlas reads do not hold curve IDs beyond a frame; flight captures do.
        if textSystem.glyphAtlas.beginFrame(pinnedMask: pinnedMask | textFlightMaskPages, pinOutlines: !activeTextFlights.isEmpty) {
            // UVs, direct outline IDs, and their deferred fill recipes refer to one store generation.
            textSystem.forgetRasterState()
            textSystem.clearLayoutCaches()
            nodeTextLayouts.removeAll(keepingCapacity: true)
            exitingTextLayouts.removeAll(keepingCapacity: true)
        }
    }

    /// A flight keeps its captured source layout until landing. Its alpha pages must survive
    /// shelf recycling; its outline records stay pinned even when its source only has color ink.
    internal var textFlightMaskPages: UInt32 {
        activeTextFlights.reduce(into: UInt32(0)) { mask, flight in
            guard let layout = flight.sourceLayout else { return }
            for glyph in layout.shaped.glyphs where glyph.colorGlyphIndex == nil {
                mask |= 1 << min(UInt32(glyph.atlasPage), 31)
            }
        }
    }

    /// Draws both glyph runs in viewport coordinates while a text flight crosses its ancestors' clips.
    internal func forEachTextFlightGlyph(
        at now: Double,
        _ emit: (PositionedGlyph, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) -> Void
    ) {
        guard !activeTextFlights.isEmpty else { return }
        let scale = max(pixelScale, 0.5)
        let window = MotionRect.fromXYWH(0, 0, viewport.x, viewport.y)
        let defaultInk = cxSettings.viewDefaults.foreground ?? Tok.theme(dark: systemDark).text

        func draw(text: String, spans: [TextSpan]?, style: TextStyle, color: Color, alpha: Float,
                  extent: MotionRect, at current: MotionRect, clip: MotionRect, captured: TextLayoutBox? = nil) {
            guard alpha > 0.0005, extent.width > 0, !text.isEmpty || spans?.isEmpty == false else { return }
            let shaped: ShapedText
            if let captured {
                shaped = captured.hasGlyphs ? captured.shaped : textSystem.glyphsForCommittedLabel(captured).shaped
            } else {
                shaped = textSystem.shape(text: text, spans: spans, style: style, maxWidth: extent.width + 0.5,
                                          pixelScale: scale, emitGlyphs: true)
            }
            let lineOrigin = captured == nil ? 0 : shaped.lineExtent(scale: captured?.pixelScale ?? scale).lowerBound
            let zoom = current.width / extent.width
            let deviceClip = SIMD4<Float>(clip.x, clip.y, clip.width, clip.height) * scale
            for glyph in shaped.glyphs {
                let rect = SIMD4<Float>(
                    current.x + (glyph.rect.x - lineOrigin) * zoom, current.y + glyph.rect.y * zoom,
                    glyph.rect.z * zoom, glyph.rect.w * zoom
                ) * scale
                emit(glyph, rect, (glyph.color ?? color).scaleAlpha(alpha).simd4(srgb: srgbBlend), deviceClip)
            }
        }

        for entry in activeTextFlights {
            guard let target = mountedNode(entry.targetNodeId) else { continue }
            let flight = entry.state
            let alpha = flight.alphas(target: flight.destination, now: now, reducedMotion: reducedMotion)
            let sourceClip = intersectRects(entry.sourceClip, window)
            let current = flight.presented
            let zoom = flight.source.width > 0 ? current.width / flight.source.width : 1
            let p = flight.progress(at: now, reducedMotion: reducedMotion)
            let cropped = MotionRect.fromXYWH(
                current.x + (sourceClip.x - flight.source.x) * zoom,
                current.y + (sourceClip.y - flight.source.y) * zoom,
                sourceClip.width * zoom, sourceClip.height * zoom
            )
            let clip = MotionRect.fromEdges(
                cropped.left * (1 - p), cropped.top * (1 - p),
                cropped.right * (1 - p) + window.right * p, cropped.bottom * (1 - p) + window.bottom * p
            )
            let color = target.el.textColor ?? defaultInk
            draw(text: entry.sourceLayout?.authText ?? entry.sourceText ?? target.el.plainText ?? "", spans: entry.sourceSpans,
                 style: entry.sourceTextStyle, color: entry.sourceTextColor ?? color, alpha: alpha.source,
                 extent: flight.source, at: reducedMotion ? flight.source : current, clip: reducedMotion ? sourceClip : clip,
                 captured: entry.sourceLayout)
            draw(text: target.el.plainText ?? "", spans: target.el.richSpans, style: target.el.textStyle,
                 color: color, alpha: alpha.target, extent: flight.destination, at: current,
                 clip: reducedMotion ? intersectRects(target.clipRect, window) : clip)
        }
    }
}
