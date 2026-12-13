import Foundation
import Rune
import RuneMotion

// MARK: - RollingText memory (`containers/rolling_text/memory.rs`)
//
// What a label remembers between builds, and the plan for this build: which columns stay,
// roll, enter or leave, where each new one slides out from and when it rises.
//
// Keys must survive between builds, so each label remembers its last columns by its
// `RollingText` key (per store, per key, bounded). Every build in one commit plans against the
// same previous label (`Rune.snapshot`), so a discarded layout pass never consumes a change.

public enum RollingTextMemory {
    /// Labels remembered per store; the least recently built go first. A label that was evicted
    /// and comes back starts over, without a roll.
    public static let maxLabels: Int = 512
    /// Bytes of remembered columns per store.
    public static let maxBytes: Int = 256 * 1024
    /// LCS only runs while `old × new` middle graphemes fit this budget; longer middles just cross.
    static let lcsBudget: Int = 48 * 48

    /// A digit column's wheel. Positions count faces; the reel draws face `p` at `(p − base)` lines.
    public struct Wheel: Sendable, Equatable {
        public var base: Int64
        public var target: Int64
        /// The last few targets: the reel can still be anywhere between them, so their faces stay.
        public var recent: [Int64]
        /// Faces the last roll travelled.
        public var moved: Int64
        /// Counts this wheel's rolls; a smear replays on each.
        public var rolls: UInt64
        /// The cascade's hold before this roll starts (`Cascade.start`/`.end` only).
        public var delay: Float

        /// The faces the reel draws, low and high.
        public func span() -> (lo: Int64, hi: Int64) {
            let lo = recent.min() ?? target
            let hi = recent.max() ?? target
            return recent.count <= 1 ? (lo, hi) : (lo - 1, hi + 1)
        }
    }

    /// One column of the plan.
    public struct Col: Sendable, Equatable {
        /// The token's key within the label (`n0d1`, `l7`).
        public var token: String
        /// The role a replacement shares (`n0s` for a sign).
        public var identity: String
        /// The element key's suffix: new for each column that mounts, so a leaving column is never
        /// revived by one that comes back.
        public var id: UInt64
        public var text: String
        public var kind: RollingTextTokens.Kind
        public var at: Int
        /// Its x and advance, from the label's leading edge (from its trailing edge for a trailing
        /// label, so negative).
        public var x: Float
        public var w: Float
        /// Mounts in this build with an entrance.
        public var enters: Bool
        /// The entrance's horizontal offset: where it slides out from, minus where it lands.
        public var dx: Float
        /// Its place in the cascade.
        public var delay: Float
        /// Crossfades in for a symbol in the same role.
        public var replaces: Bool
        public var wheel: Wheel?

        /// This column with its entrance spent (what the label remembers).
        var spent: Col {
            var c = self
            c.enters = false
            c.dx = 0
            c.delay = 0
            c.replaces = false
            return c
        }
    }

    /// What this build draws.
    public struct Plan: Sendable {
        public var cols: [Col]
        /// Symbols are replaced and no digit leaves: what leaves crossfades with a small kiss.
        public var kiss: Bool
    }

    /// How the label rolls.
    public struct Opts: Sendable, Equatable {
        public var duration: Float
        public var stagger: Float?
        public var cascade: Cascade
        public var trailing: Bool
        public var flip: Bool
        public var reduced: Bool

        public init(
            duration: Float = 0.5,
            stagger: Float? = nil,
            cascade: Cascade = .outward,
            trailing: Bool = false,
            flip: Bool = false,
            reduced: Bool = false
        ) {
            self.duration = duration
            self.stagger = stagger
            self.cascade = cascade
            self.trailing = trailing
            self.flip = flip
            self.reduced = reduced
        }
    }

    struct Memory: Sendable {
        var text: String = ""
        var font: TextStyle? = nil
        var cols: [Col] = []
        var literals: [[(String, UInt64)]] = []
        var numbers: [RollingTextTokens.Magnitude] = []
        var total: Float = 0
        var next: UInt64 = 0
        var seen: Bool = false
        var used: UInt64 = 0

        func bytes(_ key: String) -> Int {
            key.utf8.count + text.utf8.count + cols.reduce(0) { $0 + $1.token.utf8.count + $1.text.utf8.count + 120 }
        }
    }

    // MARK: Planning

    static func change(previous: Memory, next: inout Memory, text: String, font: TextStyle, o: Opts) -> Plan {
        let split = RollingTextTokens.split(text)
        var toks = split.tokens
        // Literal graphemes keep the ids they had in the same segment; a new one that takes a
        // removed one's place crossfades in for it.
        var paired: [Int: String] = [:]
        var literals: [[(String, UInt64)]] = []
        literals.reserveCapacity(split.segments.count)
        var litIndex: [Int] = []
        litIndex.reserveCapacity(split.segments.reduce(0) { $0 + $1.count })
        for i in toks.indices where toks[i].kind.isLiteral { litIndex.append(i) }
        var oStr: [String] = []
        var nStr: [String] = []
        var cursor = 0
        for (s, seg) in split.segments.enumerated() {
            let old: [(String, UInt64)] = s < previous.literals.count ? previous.literals[s] : []
            oStr.removeAll(keepingCapacity: true)
            nStr.removeAll(keepingCapacity: true)
            oStr.reserveCapacity(old.count)
            nStr.reserveCapacity(seg.count)
            for pair in old { oStr.append(pair.0) }
            for token in seg { nStr.append(token.text) }
            let matched = diff(old: oStr, new: nStr, trailing: o.trailing)
            let pairs = pairRuns(oldLen: old.count, matched: matched, trailing: o.trailing)
            var ids: [(String, UInt64)] = []
            ids.reserveCapacity(seg.count)
            for (j, g) in seg.enumerated() {
                let id: UInt64
                if let i = matched[j] {
                    id = old[i].1
                } else {
                    next.next += 1
                    id = next.next
                }
                ids.append((g.text, id))
                toks[litIndex[cursor + j]].key = "l\(id)"
                if let oi = pairs[j] {
                    paired[litIndex[cursor + j]] = "l\(old[oi].1)"
                }
            }
            cursor += seg.count
            literals.append(ids)
        }
        next.literals = literals
        next.numbers = split.numbers

        // Where each column lands, near enough to slide from: the columns themselves take their
        // slice of the whole label shaped once (`El.advanceIn`), kerning included.
        var xs: [Float] = []
        xs.reserveCapacity(toks.count)
        var total: Float = 0
        let cache = advances
        let epoch = fontEpoch()
        for t in toks {
            xs.append(total)
            total += advance(t.text, font, cache: cache, epoch: epoch)
        }
        func anchor(_ x: Float, _ total: Float) -> Float { o.trailing ? x - total : x }
        next.total = total

        let prev = Dictionary(previous.cols.map { ($0.token, $0) }, uniquingKeysWith: { a, _ in a })
        let byIdentity = Dictionary(
            previous.cols.filter { $0.kind == .symbol }.map { ($0.identity, $0) },
            uniquingKeysWith: { _, b in b }
        )
        let freshLabel = !previous.seen
        let trends: [Int] = split.numbers.enumerated().map { n, m in
            (n < previous.numbers.count ? previous.numbers[n].trend(m) : 0) * (o.flip ? -1 : 1)
        }
        let sweep = o.cascade == .start || o.cascade == .end
        let moving: [Bool] = toks.map { t in
            guard let c = prev[t.key] else { return true }
            return sweep && t.kind.digit != nil && c.text != t.text
        }
        let anchors: [Bool] = zip(toks, moving).map { t, m in t.kind.digit != nil && !m }
        let ranks = RollingTextWheel.entryRanks(anchors, o.cascade)
        let span = toks.indices.filter { moving[$0] }.map { max(ranks[$0] - 1, 0) }.max() ?? 0
        let d = o.duration
        let step: Float = o.reduced ? 0 : min(o.stagger ?? d * 0.045, d * 0.3 / Float(max(span, 1)))
        let keys = toks.map(\.key)
        let edge = anchor(0, previous.total)
        let starts = RollingTextWheel.collapse(keys, { k in prev[k].map { ($0.x, $0.w) } }, edge: edge)

        var cols: [Col] = []
        cols.reserveCapacity(toks.count)
        var kiss = false
        for (i, t) in toks.enumerated() {
            let x = anchor(xs[i], total)
            let w = (i + 1 < xs.count ? xs[i + 1] : total) - xs[i]
            let delay = Float(max(ranks[i] - 1, 0)) * step
            var trend = 0
            if t.key.hasPrefix("n") {
                let digits = t.key.dropFirst().prefix { $0.isASCII && $0.isNumber }
                if let n = Int(digits), n < trends.count { trend = trends[n] }
            }
            let col: Col
            if let c = prev[t.key] {
                var wheel: Wheel? = nil
                if let digit = t.kind.digit, let w = c.wheel {
                    let target = c.text == t.text ? w.target : RollingTextWheel.rollTarget(w.target, Int64(digit), trend)
                    var recent = w.recent
                    if target != w.target {
                        recent.append(target)
                        if recent.count > 3 { recent.removeFirst() }
                    }
                    let rolled = target != w.target
                    let moved = rolled ? target - w.target : w.moved
                    wheel = Wheel(
                        base: w.base,
                        target: target,
                        recent: recent,
                        moved: moved,
                        rolls: w.rolls + (rolled ? 1 : 0),
                        delay: sweep && rolled ? delay : 0
                    )
                }
                var kept = c
                kept.x = x
                kept.w = w
                kept.text = t.text
                kept.at = t.at
                kept.enters = false
                kept.dx = 0
                kept.delay = 0
                kept.replaces = false
                kept.wheel = wheel
                col = kept
            } else {
                next.next += 1
                var replaced: Col? = paired[i].flatMap { prev[$0] }
                if replaced == nil, t.kind == .symbol {
                    replaced = byIdentity[t.identity]
                }
                kiss = kiss || replaced != nil
                let from = replaced?.x ?? starts[i] ?? x
                let wheel = t.kind.digit.map { digit in
                    Wheel(base: Int64(digit), target: Int64(digit), recent: [Int64(digit)], moved: 0, rolls: 0, delay: 0)
                }
                col = Col(
                    token: t.key,
                    identity: t.identity,
                    id: next.next,
                    text: t.text,
                    kind: t.kind,
                    at: t.at,
                    x: x,
                    w: w,
                    enters: !freshLabel,
                    dx: o.reduced ? 0 : from - x,
                    delay: delay,
                    replaces: replaced != nil,
                    wheel: wheel
                )
            }
            cols.append(col)
        }
        let newTokens = Set(cols.map(\.token))
        let leavingDigit = previous.cols.contains { $0.wheel != nil && !newTokens.contains($0.token) }
        return Plan(cols: cols, kiss: kiss && !leavingDigit)
    }

    // MARK: Advances

    private final class AdvanceCache: @unchecked Sendable {
        let lock = NSLock()
        var fonts: [(font: TextStyle, epoch: UInt64, map: [String: Float])] = []
    }

    private static var advances: AdvanceCache {
        runtimeSlot(AdvanceCache.init, rest: { cache, _ in
            cache.lock.lock()
            cache.fonts.removeAll()
            cache.lock.unlock()
        }).value
    }

    /// Bound each runtime to 16 fonts and 4096 graphemes per font.
    private static func advance(_ g: String, _ font: TextStyle, cache: AdvanceCache, epoch: UInt64) -> Float {
        cache.lock.lock()
        let i: Int
        if let found = cache.fonts.firstIndex(where: { $0.font == font && $0.epoch == epoch }) {
            i = found
        } else {
            if cache.fonts.count >= 16 { cache.fonts.removeFirst() }
            cache.fonts.append((font, epoch, [:]))
            i = cache.fonts.count - 1
        }
        if let a = cache.fonts[i].map[g] {
            cache.lock.unlock()
            return a
        }
        cache.lock.unlock()
        let a = TextMeasure.advance(g, style: font)
        cache.lock.lock()
        if let j = cache.fonts.firstIndex(where: { $0.font == font && $0.epoch == epoch }), cache.fonts[j].map.count < 4096 {
            cache.fonts[j].map[g] = a
        }
        cache.lock.unlock()
        return a
    }

    // MARK: Prose matching

    /// For each grapheme of `new`, the index of the `old` grapheme it continues, if any. Matches
    /// keep order: the common prefix and suffix, then an LCS of the middle when it is short. Middle
    /// matches survive in runs of two or more, or alone when they hold their place (the ":" of
    /// "1:00" → "0:59"); a lone letter that would slide among changing neighbours changes too, so
    /// "Copy password" → "Copied, clears in" doesn't leave a stray "r" gliding across the label. A
    /// `trailing` label matches from the right.
    public static func diff(old: [String], new: [String], trailing: Bool) -> [Int?] {
        var out = [Int?](repeating: nil, count: new.count)
        let n = min(old.count, new.count)
        var suf = 0
        func suffix(_ pre: Int) {
            while suf < n - pre && old[old.count - 1 - suf].utf8.elementsEqual(new[new.count - 1 - suf].utf8) {
                out[new.count - 1 - suf] = old.count - 1 - suf
                suf += 1
            }
        }
        if trailing { suffix(0) }
        var pre = 0
        while pre < n - suf && old[pre].utf8.elementsEqual(new[pre].utf8) {
            out[pre] = pre
            pre += 1
        }
        if !trailing { suffix(pre) }
        let a = Array(old[pre..<(old.count - suf)])
        let b = Array(new[pre..<(new.count - suf)])
        if a.isEmpty || b.isEmpty || a.count > lcsBudget / b.count {
            return out
        }
        func shift(_ i: Int, _ j: Int) -> Int {
            let end = abs((a.count - i) - (b.count - j))
            return trailing ? end : abs(i - j)
        }
        // A weighted LCS (suffix table): each match scores more the less it slides, so among
        // equally long subsequences the one that stays in place wins.
        func weight(_ i: Int, _ j: Int) -> UInt32 { 8 - UInt32(min(shift(i, j), 7)) }
        let w = b.count + 1
        var t = [UInt32](repeating: 0, count: (a.count + 1) * w)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                let skip = max(t[(i + 1) * w + j], t[i * w + j + 1])
                t[i * w + j] = a[i].utf8.elementsEqual(b[j].utf8) ? max(skip, t[(i + 1) * w + j + 1] + weight(i, j)) : skip
            }
        }
        var pairs: [(Int, Int)] = []
        var i = 0
        var j = 0
        while i < a.count && j < b.count {
            if a[i].utf8.elementsEqual(b[j].utf8) && t[i * w + j] == t[(i + 1) * w + j + 1] + weight(i, j) {
                pairs.append((i, j))
                i += 1
                j += 1
            } else if t[(i + 1) * w + j] >= t[i * w + j + 1] {
                i += 1
            } else {
                j += 1
            }
        }
        for (k, p) in pairs.enumerated() {
            let (pi, pj) = p
            let prevRun = k > 0 && pairs[k - 1] == (pi - 1, pj - 1)
            let nextRun = k + 1 < pairs.count && pairs[k + 1] == (pi + 1, pj + 1)
            if prevRun || nextRun || shift(pi, pj) == 0 {
                out[pre + pj] = pre + pi
            }
        }
        return out
    }

    /// For each unmatched new grapheme, the removed old one it takes the place of, pairing within
    /// each changed run between matches (from the start, or from the end for a trailing label).
    public static func pairRuns(oldLen: Int, matched: [Int?], trailing: Bool) -> [Int?] {
        var out = [Int?](repeating: nil, count: matched.count)
        func gap(_ o: Range<Int>, _ n: Range<Int>) {
            let k = min(o.count, n.count)
            for p in 0..<k {
                let (oi, ni) = trailing ? (o.upperBound - k + p, n.upperBound - k + p) : (o.lowerBound + p, n.lowerBound + p)
                out[ni] = oi
            }
        }
        var po = 0
        var pn = 0
        for (ni, m) in matched.enumerated() {
            if let oi = m {
                gap(po..<max(po, oi), pn..<ni)
                po = oi + 1
                pn = ni + 1
            }
        }
        gap(po..<max(po, oldLen), pn..<matched.count)
        return out
    }
}

/// The per-store label memory behind `RollingText` (`memory.rs`'s thread-local `Store`).
public final class RollingTextLabels: @unchecked Sendable {
    private let lock = NSLock()
    private var labels: [String: RollingTextMemory.Memory] = [:]
    private var tick: UInt64 = 0
    private var bytes: Int = 0
    private let maxLabels: Int
    private let maxBytes: Int
    private lazy var scope = "RollingText.memory/\(UInt(bitPattern: ObjectIdentifier(self).hashValue))/"

    public init(maxLabels: Int = RollingTextMemory.maxLabels, maxBytes: Int = RollingTextMemory.maxBytes) {
        self.maxLabels = max(1, maxLabels)
        self.maxBytes = max(64, maxBytes)
    }

    /// Labels remembered and their bytes (`memory::stored`).
    public var stored: (labels: Int, bytes: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (labels.count, bytes)
    }

    public func contains(key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return labels[key] != nil
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        labels.removeAll()
        bytes = 0
    }

    /// Drops the least recently built labels until both bounds hold, never `keep` (the label
    /// being built, so one label bigger than the byte bound is still remembered).
    private func evict(keep: String) {
        if labels.count <= maxLabels && bytes <= maxBytes { return }
        let order = labels.filter { $0.key != keep }.map { ($0.value.used, $0.key) }.sorted { $0.0 < $1.0 }
        // Down to three quarters, so the sort isn't paid on every new label.
        func target(_ limit: Int) -> Int { limit - limit / 4 - (limit % 4 == 0 ? 0 : 1) }
        let (labelCap, byteCap) = (target(maxLabels), target(maxBytes))
        for (_, k) in order {
            if labels.count <= labelCap && bytes <= byteCap { break }
            if let m = labels.removeValue(forKey: k) {
                bytes -= m.bytes(k)
            }
        }
    }

    /// Plans this build of label `key` showing `text` and remembers it.
    public func plan(key: String, text: String, font: TextStyle, opts o: RollingTextMemory.Opts) -> RollingTextMemory.Plan {
        lock.lock()
        defer { lock.unlock() }
        tick += 1
        let known = labels[key] != nil
        var mem = labels[key] ?? RollingTextMemory.Memory()
        mem.used = tick
        if known {
            bytes -= mem.bytes(key)
        }
        let previous = Rune.snapshot(scope + key, mem)
        var next = previous
        next.used = tick
        let plan: RollingTextMemory.Plan
        if previous.seen && previous.text.utf8.elementsEqual(text.utf8) && previous.font == font {
            plan = RollingTextMemory.Plan(cols: previous.cols, kiss: false)
        } else {
            plan = RollingTextMemory.change(previous: previous, next: &next, text: text, font: font, o: o)
            next.seen = true
            next.text = text
            next.font = font
            // The last roll stays (a smear keeps playing through rebuilds). Entrances are spent.
            next.cols = plan.cols.map(\.spent)
        }
        labels[key] = next
        bytes += next.bytes(key)
        evict(keep: key)
        return plan
    }
}
