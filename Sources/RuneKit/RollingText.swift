import Foundation
import Rune
import RuneMotion

// MARK: - RollingText (`rune_kit::rolling_text`)

public enum RollingTextLimits {
    public static let lcsBudget: Int = 48 * 48
    public static let staggerSeconds: Double = 0.03
    public static let staggerCap: Int = 6
    public static let maxLabels: Int = 512
    public static let maxBytes: Int = 256 * 1024
}

/// Direction from which entering glyphs slide in.
public enum RollingSlideEdge: Sendable, Equatable {
    case bottom
    case top

    public var opposite: RollingSlideEdge {
        switch self {
        case .bottom: return .top
        case .top: return .bottom
        }
    }

    var transitionEdge: MotionEdge {
        switch self {
        case .bottom: return .bottom
        case .top: return .top
        }
    }
}

/// How a glyph arrives in a `RollingText` build (`containers/rolling_text.rs::Enter`).
public enum RollingSlotEnter: Sendable, Equatable {
    /// Kept its identity (or the label is fresh): no entrance transition.
    case kept
    /// Newly added with no removed partner in its changed run: fades in place at the baseline.
    case faded
    /// Newly added, paired with a removed glyph in the same changed run: rolls in.
    case rolled
}

/// A single rendered grapheme slot produced by `RollingTextStore` / `RollingTextDiff`.
public struct RollingSlot: Sendable, Equatable {
    public let key: String
    public let glyph: String
    public let retained: Bool
    public let enter: RollingSlotEnter
    public let enterDelay: Double

    public init(key: String, glyph: String, retained: Bool, enterDelay: Double) {
        self.key = key
        self.glyph = glyph
        self.retained = retained
        self.enter = retained ? .kept : .rolled
        self.enterDelay = enterDelay
    }

    public init(key: String, glyph: String, enter: RollingSlotEnter, enterDelay: Double) {
        self.key = key
        self.glyph = glyph
        self.retained = (enter == .kept)
        self.enter = enter
        self.enterDelay = enterDelay
    }
}

/// Pure per-grapheme weighted-LCS + odometer diff engine (`rune_kit::rolling_text::diff`).
public enum RollingTextDiff {
    /// Computes next slot identities from a previous `(glyph, key)` array into `newValue`.
    public static func transition(
        labelKey: String,
        previous: [(glyph: String, key: String)],
        to newValue: String,
        trailing: Bool = false,
        nextSeq: inout UInt64
    ) -> [RollingSlot] {
        let newGlyphs = newValue.map { String($0) }
        guard !newGlyphs.isEmpty else { return [] }

        @inline(__always)
        func freshKey() -> String {
            let id = nextSeq
            nextSeq &+= 1
            return "\(labelKey)#\(id)"
        }

        if previous.isEmpty {
            return newGlyphs.enumerated().map { idx, glyph in
                let step = min(idx, RollingTextLimits.staggerCap)
                return RollingSlot(
                    key: freshKey(),
                    glyph: glyph,
                    enter: .faded,
                    enterDelay: Double(step) * RollingTextLimits.staggerSeconds
                )
            }
        }

        // Fast path for identical text
        if previous.count == newGlyphs.count && zip(previous, newGlyphs).allSatisfy({ $0.glyph == $1 }) {
            return previous.map { RollingSlot(key: $0.key, glyph: $0.glyph, enter: .kept, enterDelay: 0) }
        }

        let oldGlyphs = previous.map(\.glyph)
        let matchedOldIndex: [Int?] = matchIndices(
            old: oldGlyphs,
            new: newGlyphs,
            trailing: trailing
        )
        let replaced = replacedRuns(oldCount: oldGlyphs.count, matched: matchedOldIndex, trailing: trailing)

        var insertRank = 0
        var result: [RollingSlot] = []
        result.reserveCapacity(newGlyphs.count)

        for (j, glyph) in newGlyphs.enumerated() {
            if let oldIdx = matchedOldIndex[j] {
                result.append(RollingSlot(
                    key: previous[oldIdx].key,
                    glyph: glyph,
                    enter: .kept,
                    enterDelay: 0
                ))
            } else {
                let step = min(insertRank, RollingTextLimits.staggerCap)
                insertRank += 1
                result.append(RollingSlot(
                    key: freshKey(),
                    glyph: glyph,
                    enter: replaced[j] ? .rolled : .faded,
                    enterDelay: Double(step) * RollingTextLimits.staggerSeconds
                ))
            }
        }
        return result
    }

    /// Marks which unmatched new glyphs in each changed run between matched anchors replace a
    /// removed old glyph (`containers/rolling_text.rs::replaced_runs`).
    static func replacedRuns(oldCount: Int, matched: [Int?], trailing: Bool) -> [Bool] {
        var out = Array(repeating: false, count: matched.count)
        var prevOld = 0
        var prevNew = 0

        func markGap(oldStart: Int, oldEnd: Int, newStart: Int, newEnd: Int) {
            let removed = max(0, oldEnd - oldStart)
            let entered = max(0, newEnd - newStart)
            let paired = min(removed, entered)
            guard paired > 0 else { return }
            let range = trailing ? (newEnd - paired)..<newEnd : newStart..<(newStart + paired)
            for idx in range {
                out[idx] = true
            }
        }

        for (ni, m) in matched.enumerated() {
            if let oi = m {
                markGap(oldStart: prevOld, oldEnd: oi, newStart: prevNew, newEnd: ni)
                prevOld = oi + 1
                prevNew = ni + 1
            }
        }
        markGap(oldStart: prevOld, oldEnd: oldCount, newStart: prevNew, newEnd: matched.count)
        return out
    }

    private static func isAsciiDigit(_ cluster: String) -> Bool {
        !cluster.isEmpty && cluster.utf8.allSatisfy { $0 >= 48 && $0 <= 57 }
    }

    /// Maps each index in `new` to the matched index in `old` (or `nil` if newly inserted),
    /// matching `rune_kit::rolling_text::diff`.
    static func matchIndices(old: [String], new: [String], trailing: Bool) -> [Int?] {
        let n = old.count
        let m = new.count
        let minLen = min(n, m)
        var mapping: [Int?] = Array(repeating: nil, count: m)
        if n == 0 || m == 0 { return mapping }

        var prefix = 0
        var suffix = 0

        if trailing {
            while suffix < minLen - prefix && old[n - 1 - suffix] == new[m - 1 - suffix] {
                mapping[m - 1 - suffix] = n - 1 - suffix
                suffix += 1
            }
        }

        while prefix < minLen - suffix
            && old[prefix] == new[prefix]
            && !(trailing && isAsciiDigit(new[prefix]))
        {
            mapping[prefix] = prefix
            prefix += 1
        }

        if !trailing {
            while suffix < minLen - prefix && old[n - 1 - suffix] == new[m - 1 - suffix] {
                mapping[m - 1 - suffix] = n - 1 - suffix
                suffix += 1
            }
        }

        let subOldStart = prefix
        let subOldEnd = n - suffix
        let subNewStart = prefix
        let subNewEnd = m - suffix
        let sn = subOldEnd - subOldStart
        let sm = subNewEnd - subNewStart
        if sn <= 0 || sm <= 0 {
            return mapping
        }

        // Budget guard: skip O(sn*sm) DP above budget (2304 cells); prefix/suffix trim above is already kept.
        if sn * sm > RollingTextLimits.lcsBudget {
            return mapping
        }

        @inline(__always)
        func shift(_ i: Int, _ j: Int) -> Int {
            let end = abs((sn - i) - (sm - j))
            return trailing ? end : min(abs(i - j), end)
        }

        @inline(__always)
        func weight(_ i: Int, _ j: Int) -> Int64 {
            Int64(8 - min(shift(i, j), 7))
        }

        let cols = sm + 1
        var dp = Array(repeating: Int64(0), count: (sn + 1) * cols)

        for i in (0..<sn).reversed() {
            for j in (0..<sm).reversed() {
                let skip = max(dp[(i + 1) * cols + j], dp[i * cols + (j + 1)])
                if old[subOldStart + i] == new[subNewStart + j] {
                    dp[i * cols + j] = max(skip, dp[(i + 1) * cols + (j + 1)] + weight(i, j))
                } else {
                    dp[i * cols + j] = skip
                }
            }
        }

        var pairs: [(Int, Int)] = []
        var i = 0
        var j = 0
        while i < sn && j < sm {
            if old[subOldStart + i] == new[subNewStart + j]
                && dp[i * cols + j] == dp[(i + 1) * cols + (j + 1)] + weight(i, j)
            {
                pairs.append((i, j))
                i += 1
                j += 1
            } else if dp[(i + 1) * cols + j] >= dp[i * cols + (j + 1)] {
                i += 1
            } else {
                j += 1
            }
        }

        // Keep middle matches in runs of >= 2, or alone only when shift == 0.
        for k in pairs.indices {
            let (pi, pj) = pairs[k]
            let prevRun = k > 0 && pairs[k - 1] == (pi - 1, pj - 1)
            let nextRun = k + 1 < pairs.count && pairs[k + 1] == (pi + 1, pj + 1)
            if prevRun || nextRun || shift(pi, pj) == 0 {
                mapping[subNewStart + pj] = subOldStart + pi
            }
        }

        return mapping
    }
}

/// Bounded LRU-style label history store (`MAX_LABELS = 512`, `MAX_BYTES = 256 KiB`).
public final class RollingTextStore: @unchecked Sendable {
    public static let shared = RollingTextStore()

    struct Entry {
        var value: String
        var numericValue: Double?
        var slots: [RollingSlot]
        var hasSeenGlyphs: Bool
        var byteCost: Int
    }

    private struct CommitSnapshotState {
        var previous: [(glyph: String, key: String)]
        var numericValue: Double?
        var nextSeq: UInt64
        var isFresh: Bool
    }

    private let lock = NSLock()
    private let maxLabels: Int
    private let maxBytes: Int
    private var entries: [String: Entry] = [:]
    private var lruOrder: [String] = []
    private var totalBytes: Int = 0
    private var nextSeq: UInt64 = 1

    public init(maxLabels: Int = RollingTextLimits.maxLabels, maxBytes: Int = RollingTextLimits.maxBytes) {
        self.maxLabels = max(1, maxLabels)
        self.maxBytes = max(64, maxBytes)
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    public var storedBytes: Int {
        lock.lock()
        defer { lock.unlock() }
        return totalBytes
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll()
        lruOrder.removeAll()
        totalBytes = 0
    }

    public func contains(key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return entries[key] != nil
    }

    /// Computes and stores the next slot layout for `key`, evicting oldest entries when over bounds.
    public func update(key: String, value: String, trailing: Bool = false) -> [RollingSlot] {
        updateWithDirection(key: key, value: value, numericValue: nil, trailing: trailing).slots
    }

    /// Computes next slots along with whether a finite `numericValue` fell below the previous finite value.
    public func updateWithDirection(
        key: String,
        value: String,
        numericValue: Double?,
        trailing: Bool = false
    ) -> (slots: [RollingSlot], falling: Bool) {
        lock.lock()
        defer { lock.unlock() }

        let prevEntry = entries[key]
        let entryIsFresh = prevEntry.map { !$0.hasSeenGlyphs && $0.slots.isEmpty } ?? true
        let snap = Rune.snapshot(
            "RollingTextStore::\(key)",
            CommitSnapshotState(
                previous: prevEntry?.slots.map { (glyph: $0.glyph, key: $0.key) } ?? [],
                numericValue: prevEntry?.numericValue,
                nextSeq: nextSeq,
                isFresh: entryIsFresh
            )
        )
        let previous = snap.previous
        let prevNumeric = snap.numericValue
        nextSeq = snap.nextSeq

        var slots = RollingTextDiff.transition(
            labelKey: key,
            previous: previous,
            to: value,
            trailing: trailing,
            nextSeq: &nextSeq
        )
        if snap.isFresh {
            slots = slots.map {
                RollingSlot(key: $0.key, glyph: $0.glyph, enter: .kept, enterDelay: 0)
            }
        }

        let falling: Bool
        if let old = prevNumeric, let cur = numericValue, cur.isFinite, cur < old {
            falling = true
        } else {
            falling = false
        }
        let nextNumeric: Double? = (numericValue?.isFinite == true) ? numericValue : prevNumeric

        let entryBytes = estimateBytes(key: key, value: value, slots: slots)
        if let existing = entries[key] {
            totalBytes -= existing.byteCost
        }
        entries[key] = Entry(
            value: value,
            numericValue: nextNumeric,
            slots: slots,
            hasSeenGlyphs: !snap.isFresh || !slots.isEmpty,
            byteCost: entryBytes
        )
        totalBytes += entryBytes
        touchLRU(key)
        evictIfNeeded(keeping: key)
        return (slots, falling)
    }

    private func estimateBytes(key: String, value: String, slots: [RollingSlot]) -> Int {
        var bytes = key.utf8.count + value.utf8.count
        for slot in slots {
            bytes += slot.key.utf8.count + slot.glyph.utf8.count + 24
        }
        return max(1, bytes)
    }

    private func touchLRU(_ key: String) {
        if let idx = lruOrder.firstIndex(of: key) {
            lruOrder.remove(at: idx)
        }
        lruOrder.append(key)
    }

    private func evictIfNeeded(keeping activeKey: String) {
        while (entries.count > maxLabels || totalBytes > maxBytes), lruOrder.count > 1 {
            guard let oldest = lruOrder.first else { break }
            if oldest == activeKey {
                if lruOrder.count > 1 {
                    let second = lruOrder.remove(at: 1)
                    if let removed = entries.removeValue(forKey: second) {
                        totalBytes -= removed.byteCost
                    }
                    continue
                }
                break
            }
            lruOrder.removeFirst()
            if let removed = entries.removeValue(forKey: oldest) {
                totalBytes -= removed.byteCost
            }
        }
    }
}

/// Fluent animated rolling text builder (`rune_kit::rolling_text::RollingText`).
public struct RollingText<State> {
    /// Default roll and slide spring: quick, critically damped so digits never dip past baseline (`0.30, 0.0`).
    public static var defaultSpring: Spring { Spring(duration: 0.30, bounce: 0.0) }

    public var key: String
    public var value: String
    public var numericValue: Double?
    public var font: TextStyle?
    public var color: Color?
    public var trailing: Bool
    public var slideFrom: RollingSlideEdge
    public var spring: Spring
    public var staggerSeconds: Float
    public var store: RollingTextStore

    public init(
        key: String,
        value: String,
        numericValue: Double? = nil,
        font: TextStyle? = nil,
        color: Color? = nil,
        trailing: Bool = false,
        slideFrom: RollingSlideEdge = .bottom,
        spring: Spring? = nil,
        stagger: Float = Float(RollingTextLimits.staggerSeconds),
        kit: Kit = Kit.neutral(dark: true),
        store: RollingTextStore = .shared
    ) {
        self.key = key
        self.value = value
        self.numericValue = numericValue
        self.font = font ?? kit.ty.ui
        self.color = color ?? kit.c.textBase
        self.trailing = trailing
        self.slideFrom = slideFrom
        self.spring = spring ?? Self.defaultSpring
        self.staggerSeconds = max(0.0, stagger)
        self.store = store
    }

    public func value(_ numeric: Double) -> Self {
        var copy = self; copy.numericValue = numeric; return copy
    }

    public func font(_ value: TextStyle) -> Self {
        var copy = self; copy.font = value; return copy
    }

    public func color(_ value: Color) -> Self {
        var copy = self; copy.color = value; return copy
    }

    public func trailing(_ enabled: Bool = true) -> Self {
        var copy = self; copy.trailing = enabled; return copy
    }

    public func from(_ edge: RollingSlideEdge) -> Self {
        var copy = self; copy.slideFrom = edge; return copy
    }

    public func spring(_ value: Spring) -> Self {
        var copy = self; copy.spring = value; return copy
    }

    /// Extra spring duration added per changed glyph left to right (default 30 ms, `RollingText::stagger`).
    public func stagger(_ secs: Float) -> Self {
        var copy = self; copy.staggerSeconds = max(0.0, secs); return copy
    }

    public func store(_ value: RollingTextStore) -> Self {
        var copy = self; copy.store = value; return copy
    }

    public func build() -> El<State> {
        let (slots, falling) = store.updateWithDirection(
            key: key,
            value: value,
            numericValue: numericValue,
            trailing: trailing
        )
        let effectiveFrom = falling ? slideFrom.opposite : slideFrom
        let resolvedStyle = font ?? TextStyle()
        let edge = max(3.0, resolvedStyle.linePx() * 0.25)
        let side = max(2.0, resolvedStyle.size * 0.3)
        let roll = Transition.roll(edge: effectiveFrom.transitionEdge)
        let exit = roll.springs(SpringPair(enter: spring, exit: spring))
        let dir: Direction = Direction.of(value) == .rtl ? .rtl : .ltr

        var container: El<State> = row()
            .key(key)
            .dir(dir)
            .role(.text)
            .label(value)
            .h(resolvedStyle.linePx() + 2.0 * edge)
            .px(side)
            .py(edge)
            .ml(-side)
            .mr(-side)
            .mt(-edge)
            .mb(-edge)
            .clipFade(left: side, top: edge, right: side, bottom: edge)
            .childExit(exit)
        container = trailing
            ? container.rideTrailing().animateLayout(spring)
            : container.animateLayout(LayoutAnim.widthLeads(spring))

        let run = TextRun(value)
        var byteOffset = 0
        var rank = 0
        for slot in slots {
            let enterSpring: Spring
            if slot.enter == .kept {
                enterSpring = spring
            } else {
                let extra = staggerSeconds * Float(min(rank, RollingTextLimits.staggerCap))
                rank += 1
                enterSpring = Spring(duration: spring.duration + extra, bounce: spring.bounce)
            }
            let slotTransition: Transition
            switch slot.enter {
            case .kept:
                slotTransition = Transition.asymmetric(insertion: .identity, removal: roll)
            case .faded:
                slotTransition = Transition.asymmetric(insertion: .opacity, removal: roll)
                    .springs(SpringPair(enter: enterSpring, exit: spring))
            case .rolled:
                slotTransition = roll.springs(SpringPair(enter: enterSpring, exit: spring))
            }

            var glyphEl: El<State> = text(slot.glyph)
                .key(slot.key)
                .noWrap()
                .advanceIn(run, at: byteOffset)
                .a11yHidden()
                .animate(enterSpring)
                .transition(slotTransition)
            glyphEl = trailing
                ? glyphEl.rideTrailing()
                : glyphEl.animateLayout(LayoutAnim.widthLeads(enterSpring))
            byteOffset += slot.glyph.utf8.count
            if let font {
                glyphEl = glyphEl.font(font)
            }
            if let color {
                glyphEl = glyphEl.color(color)
            }
            container = container.child(glyphEl)
        }
        return container
    }
}

extension Kit {
    /// Builder overload supporting odometer trailing alignment and slide direction.
    public func rollingText<State>(
        key: String,
        _ value: String,
        font: TextStyle? = nil,
        color: Color? = nil,
        trailing: Bool,
        from edge: RollingSlideEdge = .bottom
    ) -> El<State> {
        RollingText<State>(
            key: key,
            value: value,
            font: font,
            color: color,
            trailing: trailing,
            slideFrom: edge,
            kit: self
        ).build()
    }
}
