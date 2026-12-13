import Foundation
import Rune
import RuneMotion

// MARK: - RollingText (`rune_kit::rolling_text`)
//
// A label whose numbers roll like Kit's rolling-number (`kitlangton/rolling-number`): each digit
// place is a wheel of faces 0–9 behind a soft-edged slot, rolling the way the number moved on a
// critically damped spring, while the columns around it slide to their new places.
//
// The label is split into tokens (`RollingTextTokens`): each number's digits keyed by place
// around the decimal point (so "5" → "15" keeps the ones wheel, "$9.9" → "$10.9" the tenths),
// its grouping separators, decimal point, sign and currency, and the graphemes of the prose
// around it. On a change (`RollingTextMemory`):
//
// - A digit that stays rolls through only the faces between its old and new place, up as the
//   displayed number grows and down as it shrinks; one that doesn't change holds still. Every
//   wheel rolls on rolling-number's spring, `x(t) = target + (d + (v + 10d)·t)·e^(−10t)` over
//   the duration (500 ms by default), and a newer value retargets it from where it is, with its
//   velocity (`RollingTextWheel`).
// - Columns slide to their new x on the same spring and the label's width follows, so the text
//   around it glides with it.
// - A new digit slides out from where its neighbour was (`collapsePositions`), holds below its
//   slot for the first 14 % while room opens, then rises and fades in. New glyphs cascade
//   outward from the digits that stay, inside 30 % of the duration. A new grouping separator
//   waits for that hold, then fades in quickly.
// - A digit that goes fades out in place over 65 % of the duration, a symbol over 180 ms. A
//   sign, currency or prose glyph that changes crossfades in place with a small scale.
//
// Text with right-to-left or bidi controls shows as one text, unanimated. Each label remembers
// its last columns by its key (per store, bounded); rebuilding with the same text is a no-op.
//
// `RollingTextDiff`, `RollingSlot` and `RollingTextStore.update(...)` are the previous
// per-grapheme engine, kept for source compatibility; `RollingText.build()` no longer uses them.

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

    /// The label memory `RollingText.build()` plans against (`rolling_text/memory.rs`).
    /// A shared builder can be created outside a window. Resolve the
    /// window's ledger when planning, so same-key counters stay independent.
    /// Explicit stores remain shareable for callers managing their own scope.
    public var labels: RollingTextLabels {
        if self === Self.shared { return runtimeSlot { RollingTextLabels() }.value }
        return localLabels
    }

    private let localLabels: RollingTextLabels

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
        self.localLabels = RollingTextLabels(maxLabels: maxLabels, maxBytes: maxBytes)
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
        labels.clear()
    }

    public func contains(key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return entries[key] != nil || labels.contains(key: key)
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

/// rolling-number's defaults (`RollingText::DURATION`, `RollingText::SPRING`), outside the generic
/// builder so they read without a `State`.
public enum RollingTextDefaults {
    /// rolling-number's default duration, in seconds (`RollingText::DURATION`).
    public static let duration: Float = 0.5
    /// The roll and slide spring for `duration`: critically damped at `ω = 10 / 0.5 s`,
    /// rolling-number's own curve. A row around the label slides with it on this spring
    /// (`RollingText::SPRING`).
    public static let spring: Spring = Spring(duration: duration * 2 * Float.pi / 10.0, bounce: 0.0)
}

/// A label whose numbers roll, digit by digit, like Kit's rolling-number
/// (`rune_kit::rolling_text::RollingText`).
///
/// ```swift
/// RollingText<S>(key: "tools", value: "Used \(tools) tools", kit: k).font(k.ty.uiMedium).build()
/// RollingText<S>(key: "secs", value: "\(secs)s", kit: k).duration(0.36).trailing().build()
/// ```
public struct RollingText<State> {
    /// The pre-rolling-number default spring (`0.30, 0.0`), kept for callers that size rows
    /// around a label with it. The label itself now rolls on `RollingText.rollingSpring`.
    public static var defaultSpring: Spring { Spring(duration: 0.30, bounce: 0.0) }
    /// rolling-number's default duration, in seconds (`RollingText::DURATION`).
    public static var defaultDuration: Float { RollingTextDefaults.duration }
    /// The roll and slide spring for `defaultDuration` (`RollingText::SPRING`).
    public static var rollingSpring: Spring { RollingTextDefaults.spring }

    public var key: String
    public var value: String
    /// Kept so callers needn't change; wheels roll the way the displayed number moved.
    public var numericValue: Double?
    public var font: TextStyle?
    public var color: Color?
    public var trailing: Bool
    public var slideFrom: RollingSlideEdge
    public var spring: Spring
    public var duration: Float
    public var stagger: Float?
    public var cascade: Cascade
    public var motionBlur: Bool
    public var reducedMotion: Bool
    public var edgeFade: Float?
    public var store: RollingTextStore

    /// The cascade's longest gap between new glyphs, in seconds (`stagger` or 4.5 % of the duration).
    public var staggerSeconds: Float { stagger ?? duration * 0.045 }

    /// `key` names this label (it keys the row and remembers the previous text); `value` is what
    /// it shows now.
    public init(
        key: String,
        value: String,
        numericValue: Double? = nil,
        font: TextStyle? = nil,
        color: Color? = nil,
        trailing: Bool = false,
        slideFrom: RollingSlideEdge = .bottom,
        spring: Spring? = nil,
        stagger: Float? = nil,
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
        self.spring = RollingTextDefaults.spring
        self.duration = RollingTextDefaults.duration
        self.stagger = nil
        self.cascade = .outward
        self.motionBlur = false
        self.reducedMotion = false
        self.edgeFade = nil
        self.store = store
        if let spring {
            self.spring = spring
            self.duration = RollingTextWheel.durationOf(spring)
        }
        if let stagger {
            self.stagger = stagger.isFinite ? max(0.0, stagger) : 0.0
        }
    }

    /// The number the label shows. Wheels roll the way the displayed number moved, as
    /// rolling-number's `direction: "auto"` does (by magnitude, so −5 → −6 rolls up like its
    /// digits), so the value only documents the call; kept so callers needn't change.
    public func value(_ numeric: Double) -> Self {
        var copy = self; copy.numericValue = numeric; return copy
    }

    public func font(_ value: TextStyle) -> Self {
        var copy = self; copy.font = value; return copy
    }

    public func color(_ value: Color) -> Self {
        var copy = self; copy.color = value; return copy
    }

    /// The label sits against its trailing edge (right-aligned), so it widens to the left. The
    /// label and its columns ride their parent's trailing edge (`El.rideTrailing`): "9s" →
    /// "10s" rolls the "0" in beside the "s" and the "1" in to its left, whatever spring the row
    /// around it slides on.
    public func trailing(_ enabled: Bool = true) -> Self {
        var copy = self; copy.trailing = enabled; return copy
    }

    /// The edge new digits rise from. Default `.bottom`: wheels roll up as the number grows.
    /// `.top` turns both around.
    public func from(_ edge: RollingSlideEdge) -> Self {
        var copy = self; copy.slideFrom = edge; return copy
    }

    /// How long a change takes, in seconds (default 0.5): the wheels' and columns' spring, and
    /// the entrance, fades and cascade scaled to it. 0.36 s suits small inline counters.
    public func duration(_ secs: Float) -> Self {
        var copy = self
        let secs = secs.isFinite ? min(max(secs, 0.01), 10.0) : RollingTextDefaults.duration
        copy.duration = secs
        copy.spring = RollingTextWheel.spring(secs)
        return copy
    }

    /// The roll and slide spring (default `RollingText.rollingSpring`). The entrance, fades and
    /// cascade scale to the duration it stands for (its period × 10 / 2π).
    public func spring(_ value: Spring) -> Self {
        var copy = self
        copy.spring = value
        copy.duration = RollingTextWheel.durationOf(value)
        return copy
    }

    /// The longest gap between one new glyph and the next in the cascade, in seconds (default
    /// 4.5 % of the duration). The whole cascade still fits in 30 % of the duration.
    public func stagger(_ secs: Float) -> Self {
        var copy = self; copy.stagger = secs.isFinite ? max(0.0, secs) : 0.0; return copy
    }

    /// The order new glyphs cascade in (default `Cascade.outward`).
    public func cascade(_ cascade: Cascade) -> Self {
        var copy = self; copy.cascade = cascade; return copy
    }

    /// A faint vertical smear on fast rolls, as rolling-number's `motionBlur` (default off,
    /// razor sharp).
    public func motionBlur(_ on: Bool) -> Self {
        var copy = self; copy.motionBlur = on; return copy
    }

    /// Land changes at once: wheels swap without rolling and nothing cascades or holds. Pass
    /// `cx.systemReducedMotion`; Rune already turns entrances into short fades under Reduce Motion.
    public func reducedMotion(_ on: Bool) -> Self {
        var copy = self; copy.reducedMotion = on; return copy
    }

    /// Height in points of the top and bottom linear edge mask on each digit slot.
    /// Defaults to `0.12 em` with a `2.5 pt` floor (clamped clear of resting cap height).
    public func edgeFade(_ pt: Float) -> Self {
        var copy = self; copy.edgeFade = max(pt, 0.0); return copy
    }

    public func store(_ value: RollingTextStore) -> Self {
        var copy = self; copy.store = value; return copy
    }

    public func build() -> El<State> {
        let font = self.font ?? TextStyle()
        let color = self.color ?? Kit.neutral(dark: true).c.textBase
        if RollingTextTokens.bidi(value) {
            var plain: El<State> = text(value).key(key).font(font).color(color)
            // Swift keeps the label's own direction on the one text (`Direction.of`).
            if Direction.of(value) == .rtl {
                plain = plain.dir(.rtl)
            }
            return plain
        }
        let opts = RollingTextMemory.Opts(
            duration: duration,
            stagger: stagger,
            cascade: cascade,
            trailing: trailing,
            flip: slideFrom == .top,
            reduced: reducedMotion
        )
        let plan = store.labels.plan(key: key, text: value, font: font, opts: opts)
        let look = RollingTextLook<State>(
            font: font,
            color: color,
            h: font.linePx(),
            d: duration,
            rise: opts.flip ? -1.0 : 1.0,
            run: TextRun(value),
            spring: spring,
            reduced: reducedMotion,
            blur: motionBlur,
            trailing: trailing,
            edge: edgeFade
        )
        // Digits and Latin read left to right even in a right-to-left window, so 12 never reads 21.
        var e: El<State> = row()
            .key(key)
            .dir(.ltr)
            .role(.text)
            .label(value)
            .h(look.h)
            .motion(spring)
        e = look.lead(e)
        if plan.kiss {
            // A replaced symbol leaves growing a little as its replacement settles in.
            let q = look.quick()
            e = e.childExit(
                Transition.asymmetric(insertion: .identity, removal: .scale(1.04))
                    .springs(SpringPair(enter: q, exit: q))
            )
        }
        for c in plan.cols {
            let colKey = "\(key).\(c.id)"
            if let w = c.wheel {
                e = e.child(look.wheel(colKey, c, w))
            } else {
                e = e.child(look.symbol(colKey, c))
            }
        }
        return e
    }
}

/// How one `RollingText` build draws its columns (`rolling_text.rs::Look`).
struct RollingTextLook<State> {
    var font: TextStyle
    var color: Color
    var h: Float
    var d: Float
    var rise: Float
    var run: TextRun
    var spring: Spring
    var reduced: Bool
    var blur: Bool
    var trailing: Bool
    var edge: Float?

    /// rolling-number's short fade for symbols: `min(duration, 180 ms)`.
    func quick() -> Spring {
        RollingTextWheel.spring(min(d, 0.18))
    }

    /// A trailing label's columns ride its trailing edge; a leading one's lead with their width
    /// (`El.widthLeads`), as a button or row sliding around the label does.
    func lead(_ e: El<State>) -> El<State> {
        trailing ? e.rideTrailing() : e.widthLeads()
    }

    /// The column's own entrance: sliding out from where its neighbour was.
    func slide(_ c: RollingTextMemory.Col) -> Transition {
        c.enters && abs(c.dx) > 0.01 ? Transition.offset(x: c.dx, y: 0) : .identity
    }

    /// The reel moves by whole lines from its base; face `p` sits at line `p − base` of it for
    /// the wheel's life, so faces come and go without anything moving, a face's baseline is the
    /// same at rest and in flight, and the reel lands exactly.
    func reel(_ k: String, _ dy: Float, _ w: RollingTextMemory.Wheel) -> El<State> {
        let roll: Anim<Vec2> = reduced ? .instant : Anim<Vec2>(spring: spring, delay: w.delay)
        let (lo, hi) = w.span()
        var r: El<State> = el()
            .key(k)
            .absolute(x: 0, y: 0)
            .wFull()
            .h(h)
            .frameMotion(Anim<Float>.instant)
            .pixelSnapOffset(false)
            .offset(0, -Float(w.target - w.base) * h + dy)
            .offsetMotion(roll)
            .transition(.identity)
        for p in lo...hi {
            r = r.child(
                text(RollingTextWheel.faceString(p))
                    .key("\(k).\(p)")
                    .font(font)
                    .color(color)
                    .noWrap()
                    .absolute(x: 0, y: Float(p - w.base) * h)
                    .wFull()
                    .textAlign(.center)
                    .transition(.none)
                    .a11yHidden()
            )
        }
        return r
    }

    /// A digit: a wheel of faces in a slot that clips and softens only its top and bottom (0.12
    /// em each), padded 0.15 em each side so an italic overhang is never cut.
    func wheel(_ key: String, _ c: RollingTextMemory.Col, _ w: RollingTextMemory.Wheel) -> El<State> {
        let size = font.size
        let side = size * 0.15
        let clear = max((h - 0.73 * size) * 0.5 - 0.5, 0.0)
        let fade = edge ?? min(max(size * 0.12, 2.5), clear)
        let sharp = reel("\(key).t", 0, w)
        // The slot takes the digit's slice of the label shaped as one line; the faces centre in it.
        let sizeTo: El<State> = text(c.text)
            .key("\(key).w")
            .font(font)
            .noWrap()
            .advanceIn(run, at: c.at)
            .opacity(0)
            .transition(.identity)
            .a11yHidden()
        var riseEl: El<State> = el().key("\(key).r").h(h).child(sizeTo)
        if blur && !reduced {
            let (fadeSeq, layer) = smear(key, w)
            // A sequence on the reel itself would hold its offset, so the fade sits around it.
            var wrap: El<State> = el().key("\(key).k").absolute(x: 0, y: 0).wFull().hFull().transition(.identity)
            if let fadeSeq {
                wrap = wrap.sequence(fadeSeq)
            }
            riseEl = riseEl.child(wrap.child(sharp)).child(layer)
        } else {
            riseEl = riseEl.child(sharp)
        }
        if c.enters {
            riseEl = riseEl
                .transition(Transition.asymmetric(insertion: .offset(x: 0, y: rise * h), removal: .identity))
                .transitionMotion(
                    Anim<Float>.tween(duration: d, easing: .piecewise(RollingTextWheel.entrance)),
                    Anim<Float>.instant
                )
                .enterDelay(c.delay)
        } else {
            riseEl = riseEl.transition(.identity)
        }
        let enter: Transition = c.enters ? slide(c).combined(with: .opacity) : .identity
        // Rune lets a child under an entering parent ride its entrance, so the rise sits under a
        // spacer that is simply there.
        let spacer: El<State> = el().key("\(key).s").h(h).transition(.identity).child(riseEl)
        var slot: El<State> = el()
            .key(key)
            .h(h)
            .a11yHidden()
            .px(side)
            .ml(-side)
            .mr(-side)
            .transition(
                Transition.asymmetric(insertion: enter, removal: .opacity)
                    .springs(SpringPair(enter: spring, exit: RollingTextWheel.spring(d * 0.65)))
            )
            .child(spacer)
        if !reduced && fade > 0 {
            slot = slot.clipFadeLinear(left: 0, top: fade, right: 0, bottom: fade).clipFadeWhileMoving()
        } else {
            slot = slot.clipSoft(0)
        }
        return lead(slot)
    }

    /// A sign, currency, separator, decimal point or prose glyph: it slides and crossfades over
    /// `min(duration, 180 ms)`, a replacement with a small scale.
    func symbol(_ key: String, _ c: RollingTextMemory.Col) -> El<State> {
        let quick = self.quick()
        // A new separator waits for the digit beside it to rise.
        let hold: Float = c.kind == .group && !c.replaces && !reduced ? RollingTextWheel.hold * d : 0
        let wait = c.delay + hold
        let fade: Transition = c.replaces ? .scale(0.96) : .opacity
        var glyph: El<State> = text(c.text)
            .key("\(key).t")
            .font(font)
            .color(color)
            .noWrap()
            .advanceIn(run, at: c.at)
            .transition(.identity)
            .a11yHidden()
        // The row reads the whole label; its columns are only drawing.
        var col: El<State> = el().key(key).h(h).a11yHidden()
        if !c.enters {
            col = col.transition(
                Transition.asymmetric(insertion: .identity, removal: .opacity).springs(SpringPair(enter: quick, exit: quick))
            )
        } else if abs(c.dx) <= 0.01 {
            col = col
                .transition(Transition.asymmetric(insertion: fade, removal: .opacity).springs(SpringPair(enter: quick, exit: quick)))
                .enterDelay(wait)
        } else {
            // It slides on the column's spring at once; its glyph fades in on the short one once
            // its turn in the cascade comes. (A delay of its own keeps Rune from folding the fade
            // into the sliding parent's entrance.)
            glyph = glyph
                .transition(Transition.asymmetric(insertion: fade, removal: .identity).springs(SpringPair(enter: quick, exit: quick)))
                .enterDelay(max(wait, 1e-4))
            col = col.transition(
                Transition.asymmetric(
                    insertion: Transition.offset(x: c.dx, y: 0).combined(with: .opacity),
                    removal: .opacity
                ).springs(SpringPair(enter: spring, exit: quick))
            )
        }
        let spacer: El<State> = el().key("\(key).s").h(h).transition(.identity).child(glyph)
        return lead(col.child(spacer))
    }

    /// rolling-number's opt-in smear: the strip softened vertically (σ 0.035 line), blended in as
    /// the reel passes 4 rows a second and fully by 24, while the sharp strip gives way. Rune's
    /// blur is round, so the smear stacks four faint copies a fraction of a line apart rather
    /// than blurring sideways too.
    func smear(_ key: String, _ w: RollingTextMemory.Wheel) -> (MotionSequence?, El<State>) {
        let sigma = 0.035 * h
        let beats = RollingTextWheel.blurBeats(rows: w.moved.magnitude, duration: d)
        // A new spec replays a one-shot sequence; the parity keeps a rebuild from replaying it.
        func replay(_ s: [Beat]) -> MotionSequence {
            MotionSequence(frames: s).delay(Double(w.delay) + Double(w.rolls % 2) * 1e-6)
        }
        var layer: El<State> = el()
            .key("\(key).m")
            .absolute(x: 0, y: 0)
            .wFull()
            .hFull()
            .transition(.identity)
            .opacity(0)
        if w.rolls > 0, let smearBeats = beats.smear {
            layer = layer.opacity(1).sequence(replay(smearBeats))
        }
        for (i, dy) in [Float(-1.5), -0.5, 0.5, 1.5].enumerated() {
            layer = layer.child(reel("\(key).m\(i)", dy * sigma, w).opacity(0.3))
        }
        let sharp = w.rolls > 0 ? beats.sharp.map(replay) : nil
        return (sharp, layer)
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
