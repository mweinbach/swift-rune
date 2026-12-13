import Foundation
#if !os(WASI) && canImport(CoreFoundation)
import CoreFoundation
#endif

// Undo steps as changes (`crates/rune/src/edit/history.rs`, #990): each step stores the text it
// replaced and the selection, marks and blocks on either side (`Change`), not two whole copies of
// the document. A history keeps its newest step however large, so a paste of a whole file can
// always be undone. Stored histories are version 2 (`history_json`); version 1 still reads.

extension TextEdit {
    /// What a document holds besides its text, either side of a `HistoryChange` (`history::Meta`).
    internal struct HistoryMeta: Sendable, Equatable {
        var anchor: Int
        var cursor: Int
        var secondary: [Caret] = []
        var marks: [TextMark]
        var richMarks: [RichMarkRange]
        var blocks: SparseBlocks
        var softBreaks: [Int]

        static func of(_ s: Snapshot) -> HistoryMeta {
            HistoryMeta(
                anchor: s.anchor,
                cursor: s.cursor,
                secondary: s.secondary,
                marks: s.marks,
                richMarks: s.richMarks,
                blocks: s.blocks,
                softBreaks: s.softBreaks
            )
        }

        // Keep these estimates in sync with the on-device Rust history budget.
        static let secondaryBytes = 16
        static let markRangeBytes = 40
        static let blockRunBytes = 12
        static let softBreakBytes = 4

        /// Addresses are only compared while the arrays are alive. Empty arrays
        /// have no cost. The histories themselves retain the copy-on-write buffers.
        private static func storageID<Element>(_ array: [Element]) -> UInt {
            guard !array.isEmpty else { return 0 }
            return array.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) }
        }

        func unsharedCost(with other: Self?) -> Int {
            func cost<Element>(_ values: [Element], _ previous: [Element]?, _ size: Int) -> Int {
                guard !values.isEmpty else { return 0 }
                if let previous, Self.storageID(values) == Self.storageID(previous) { return 0 }
                return values.count * size
            }
            return cost(secondary, other?.secondary, Self.secondaryBytes)
                + cost(richMarks, other?.richMarks, Self.markRangeBytes)
                + cost(blocks.runs, other?.blocks.runs, Self.blockRunBytes)
                + cost(softBreaks, other?.softBreaks, Self.softBreakBytes)
        }

        func uniqueCost(_ seen: inout Set<UInt>) -> Int {
            func cost<Element>(_ values: [Element], _ size: Int) -> Int {
                guard !values.isEmpty, seen.insert(Self.storageID(values)).inserted else { return 0 }
                return values.count * size
            }
            return cost(secondary, Self.secondaryBytes)
                + cost(richMarks, Self.markRangeBytes)
                + cost(blocks.runs, Self.blockRunBytes)
                + cost(softBreaks, Self.softBreakBytes)
        }

        var byteCost: Int { unsharedCost(with: nil) }

        /// JSON has no shared storage, and styled lines expand back out to
        /// at least four bytes per line. Plain documents encode an empty list.
        var jsonByteCost: Int {
            secondary.count * Self.secondaryBytes
                + richMarks.count * Self.markRangeBytes
                + (blocks.isPlain ? 0 : blocks.count * 4)
                + softBreaks.count * Self.softBreakBytes
        }
    }

    /// One undo step (`history::Change`): UTF-8 bytes `at..<at + removed.utf8.count` of the document
    /// before it became `inserted`, and what the document held besides its text before and after.
    /// Its strings are copy-on-write, so a field cloned for a view and edited after copies none.
    internal struct HistoryChange: Sendable, Equatable {
        var at: Int
        var removed: String
        var inserted: String
        /// The text's UTF-8 length before and after, to tell a document the app replaced from this one.
        var lens: (Int, Int)
        var before: HistoryMeta
        var after: HistoryMeta
        /// Forward raw edits when they differ from the single diff span `(at, removed, inserted)`,
        /// for rebasing display transforms on undo/redo (`Change::shifts`, upstream 888cd328d).
        var shifts: [TransformShift] = []

        static func == (l: HistoryChange, r: HistoryChange) -> Bool {
            l.at == r.at && HistoryText.sameBytes(l.removed, r.removed) && HistoryText.sameBytes(l.inserted, r.inserted)
                && l.lens == r.lens && l.before == r.before && l.after == r.after
        }

        var textByteCost: Int { removed.utf8.count + inserted.utf8.count + shifts.count * 24 }
        var byteCost: Int { textByteCost + before.byteCost + after.unsharedCost(with: before) }
        var jsonByteCost: Int {
            removed.utf8.count + inserted.utf8.count + before.jsonByteCost + after.jsonByteCost
        }

        func uniqueCost(_ seen: inout Set<UInt>) -> Int {
            textByteCost + before.uniqueCost(&seen) + after.uniqueCost(&seen)
        }

        /// The step from `before` to `after` (`Change::between`).
        static func between(_ before: Snapshot, _ after: Snapshot) -> HistoryChange {
            toText(before, after.text, after: HistoryMeta.of(after))
        }

        /// The step from `before` to text `b` with `after` besides (`Change::to_text`).
        static func toText(_ before: Snapshot, _ b: String, after: HistoryMeta, rawShifts: [TransformShift] = []) -> HistoryChange {
            let a = before.text
            let (at, removed, inserted) = HistoryText.diff(a, b)
            return HistoryChange(
                at: at,
                removed: HistoryText.slice(a, at, at + removed),
                inserted: HistoryText.slice(b, at, at + inserted),
                lens: (a.utf8.count, b.utf8.count),
                before: HistoryMeta.of(before),
                after: after,
                shifts: DisplayTransforms.normalize(rawShifts, at: at, del: removed, ins: inserted)
            )
        }

        /// Whether `text` is this step's document after it (`after`) or before it: its length, and
        /// the bytes the step wrote there (`Change::leads_to`).
        func leadsTo(_ text: String, after: Bool) -> Bool {
            let (len, there) = after ? (lens.1, inserted) : (lens.0, removed)
            return text.utf8.count == len && HistoryText.bytes(of: text, at: at, equal: there)
        }

        /// `next`, from this step's document after (`mid`), folded into this step: one step from
        /// this one's before to `next`'s after (`Change::join`).
        mutating func join(mid: String, next: HistoryChange) {
            DisplayTransforms.join(
                &shifts,
                first: TransformShift(at: at, del: removed.utf8.count, ins: inserted.utf8.count),
                next: next.shifts,
                second: TransformShift(at: next.at, del: next.removed.utf8.count, ins: next.inserted.utf8.count)
            )
            let saturatingAdd = { (a: Int, b: Int) -> Int in
                let (sum, of) = a.addingReportingOverflow(b)
                return of ? Int.max : sum
            }
            let insEnd = saturatingAdd(at, inserted.utf8.count)
            let nextRemEnd = saturatingAdd(next.at, next.removed.utf8.count)
            let s = min(at, next.at)
            let e = max(insEnd, nextRemEnd)
            var newRemoved = HistoryText.slice(mid, s, at)
            newRemoved += removed
            newRemoved += HistoryText.slice(mid, insEnd, max(e, insEnd))
            var newInserted = HistoryText.slice(mid, s, next.at)
            newInserted += next.inserted
            newInserted += HistoryText.slice(mid, min(nextRemEnd, e), e)
            (at, removed, inserted) = (s, newRemoved, newInserted)
            lens.1 = next.lens.1
            after = next.after
        }
    }
}

/// UTF-8 byte helpers for history changes: offsets are byte offsets on scalar boundaries.
internal enum HistoryText {
    /// Whether `a` and `b` hold the same bytes (Rust's `str` equality). Swift's `==` compares
    /// canonical equivalence, so NFC and NFD forms of one text would compare equal.
    static func sameBytes(_ a: String, _ b: String) -> Bool {
        a.utf8.count == b.utf8.count && a.utf8.elementsEqual(b.utf8)
    }

    static func withBytes<R>(_ s: String, _ body: (UnsafeBufferPointer<UInt8>) -> R) -> R {
        if let r = s.utf8.withContiguousStorageIfAvailable(body) { return r }
        let copy = Array(s.utf8)
        return copy.withUnsafeBufferPointer(body)
    }

    /// Whether byte `i` of `p` starts a scalar (or is its end).
    static func isBoundary(_ p: UnsafeBufferPointer<UInt8>, _ i: Int) -> Bool {
        i >= 0 && (i == p.count || (i < p.count && (p[i] & 0xC0) != 0x80))
    }

    static func isBoundary(_ s: String, _ i: Int) -> Bool {
        withBytes(s) { isBoundary($0, i) }
    }

    /// Where `a` and `b` differ: the byte both share up to (a character boundary), and how many
    /// bytes of each follow before what they share at the end (`history::diff`).
    static func diff(_ a: String, _ b: String) -> (Int, Int, Int) {
        withBytes(a) { x in
            withBytes(b) { y in
                let n = min(x.count, y.count)
                // In blocks first: a long document's comparison is a few memcmps.
                var pre = 0
                while pre + 4096 <= n && memcmp(x.baseAddress! + pre, y.baseAddress! + pre, 4096) == 0 { pre += 4096 }
                while pre < n && x[pre] == y[pre] { pre += 1 }
                while !isBoundary(x, pre) { pre -= 1 }
                let room = n - pre
                var suf = 0
                while suf + 4096 <= room
                    && memcmp(x.baseAddress! + (x.count - suf - 4096), y.baseAddress! + (y.count - suf - 4096), 4096) == 0 { suf += 4096 }
                while suf < room && x[x.count - 1 - suf] == y[y.count - 1 - suf] { suf += 1 }
                while !isBoundary(x, x.count - suf) || !isBoundary(y, y.count - suf) { suf -= 1 }
                return (pre, x.count - pre - suf, y.count - pre - suf)
            }
        }
    }

    /// `s`'s UTF-8 bytes `a..<b` (both on scalar boundaries) as a string.
    static func slice(_ s: String, _ a: Int, _ b: Int) -> String {
        guard b > a else { return "" }
        let u = s.utf8
        let i = u.index(u.startIndex, offsetBy: a)
        let j = u.index(i, offsetBy: b - a)
        return String(decoding: u[i..<j], as: UTF8.self)
    }

    /// Whether `text`'s bytes from `at` are exactly `there`'s.
    static func bytes(of text: String, at: Int, equal there: String) -> Bool {
        withBytes(text) { t in
            withBytes(there) { w in
                guard at >= 0 else { return false }
                let (end, overflow) = at.addingReportingOverflow(w.count)
                guard !overflow, end <= t.count else { return false }
                guard isBoundary(t, at), isBoundary(t, end) else { return false }
                return w.count == 0 || memcmp(t.baseAddress! + at, w.baseAddress!, w.count) == 0
            }
        }
    }

    /// `s`'s UTF-8 bytes `at..<at + len` become `with`.
    static func replace(_ s: inout String, _ at: Int, _ len: Int, with: String) {
        let u = s.utf8
        let i = u.index(u.startIndex, offsetBy: at)
        let j = u.index(i, offsetBy: len)
        s.unicodeScalars.replaceSubrange(i..<j, with: with.unicodeScalars)
    }
}

// MARK: - Stored histories (`history_json`)

extension TextEdit {
    /// Whether `undo` leads back from `doc` step by step, and `redo` forward, every offset on a
    /// character boundary of the document it's in (`history::chain_holds`).
    static func historyChainHolds(_ doc: String, undo: [HistoryChange], redo: [HistoryChange]) -> Bool {
        var text = doc
        for c in undo.reversed() {
            guard c.leadsTo(text, after: true), historyMetaHolds(c.after, text) else { return false }
            HistoryText.replace(&text, c.at, c.inserted.utf8.count, with: c.removed)
            guard historyMetaHolds(c.before, text) else { return false }
        }
        text = doc
        for c in redo.reversed() {
            guard c.leadsTo(text, after: false), historyMetaHolds(c.before, text) else { return false }
            HistoryText.replace(&text, c.at, c.removed.utf8.count, with: c.inserted)
            guard historyMetaHolds(c.after, text) else { return false }
        }
        return true
    }

    /// Whether `m`'s offsets are on character boundaries of `text`, its blocks one a line (or
    /// none) and its soft breaks inside it (`history::meta_holds`).
    static func historyMetaHolds(_ m: HistoryMeta, _ text: String) -> Bool {
        HistoryText.withBytes(text) { t in
            let at = { (n: Int) in HistoryText.isBoundary(t, n) }
            let lines = 1 + t.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) }
            return at(m.anchor) && at(m.cursor)
                && m.secondary.allSatisfy { at($0.anchor) && at($0.focus) }
                && m.richMarks.allSatisfy { at($0.start) && at($0.end) && $0.start < $0.end }
                && m.marks.allSatisfy { at($0.utf8Range.lowerBound) && at($0.utf8Range.upperBound) }
                && (m.blocks.count == 0 || m.blocks.count == lines)
                && (m.blocks.runs.last?.end ?? 0) <= lines
                && m.softBreaks.allSatisfy { $0 > 0 && $0 < lines }
        }
    }

    static func historyChangeJSON(_ c: HistoryChange) -> [String: Any] {
        [
            "at": c.at,
            "r": c.removed,
            "i": c.inserted,
            "bl": c.lens.0,
            "al": c.lens.1,
            "b": historyMetaJSON(c.before),
            "a": historyMetaJSON(c.after),
        ]
    }

    static func historyMetaJSON(_ m: HistoryMeta) -> [String: Any] {
        let marksJSON: [Any] = m.richMarks.map { r in
            let kind: Any
            switch r.mark {
            case .bold: kind = "b"
            case .italic: kind = "i"
            case .underline: kind = "u"
            case .strike: kind = "s"
            case .code: kind = "c"
            case .link(let url): kind = ["l", url]
            case .pill(let id): kind = ["p", id]
            case .color(let hex): kind = ["fg", hex]
            }
            return [r.start, r.end, kind]
        }
        let blocksJSON: [Any] = m.blocks.isPlain ? [] : m.blocks.dense().map { b in
            switch b {
            case .paragraph: return "p"
            case .quote: return "q"
            case .code: return "c"
            case .rule: return "r"
            case .bullet(let l): return ["b", Int(l)]
            case .numbered(let l): return ["n", Int(l)]
            case .heading(let l): return ["h", Int(l)]
            }
        }
        var out: [String: Any] = ["a": m.anchor, "f": m.cursor, "m": marksJSON, "k": blocksJSON, "s": m.softBreaks]
        if !m.secondary.isEmpty {
            out["sc"] = m.secondary.map { [$0.anchor, $0.focus] }
        }
        return out
    }

    static func historyChangeFrom(_ obj: Any) -> HistoryChange? {
        guard let d = obj as? [String: Any],
              let at = historyInt(d["at"]),
              let removed = d["r"] as? String,
              let inserted = d["i"] as? String,
              let bl = historyInt(d["bl"]),
              let al = historyInt(d["al"]),
              let before = historyMetaFrom(d["b"]),
              let after = historyMetaFrom(d["a"]) else { return nil }
        return HistoryChange(at: at, removed: removed, inserted: inserted, lens: (bl, al), before: before, after: after)
    }

    /// A stored document's selection, marks, blocks and soft breaks, as numbers: `historyMetaHolds`
    /// checks them against the text they're for (`history::meta_from`).
    static func historyMetaFrom(_ obj: Any?) -> HistoryMeta? {
        guard let dict = obj as? [String: Any],
              let anchor = historyInt(dict["a"]),
              let focus = historyInt(dict["f"]),
              let rawMarks = dict["m"] as? [Any],
              let rawBlocks = dict["k"] as? [Any],
              let rawSoft = dict["s"] as? [Any] else { return nil }
        var richMarks: [RichMarkRange] = []
        richMarks.reserveCapacity(rawMarks.count)
        for item in rawMarks {
            guard let arr = item as? [Any], arr.count >= 3,
                  let start = historyInt(arr[0]),
                  let end = historyInt(arr[1]) else { return nil }
            let mark: RichMark
            if let k = arr[2] as? String {
                switch k {
                case "b": mark = .bold
                case "i": mark = .italic
                case "u": mark = .underline
                case "s": mark = .strike
                case "c": mark = .code
                default: return nil
                }
            } else if let pair = arr[2] as? [Any], pair.count >= 2,
                      let tag = pair[0] as? String, let payload = pair[1] as? String {
                switch tag {
                case "l": mark = .link(payload)
                case "p": mark = .pill(payload)
                case "fg":
                    guard let norm = HTMLColor.normalizeHex(payload) else { return nil }
                    mark = .color(norm)
                default: return nil
                }
            } else {
                return nil
            }
            richMarks.append(RichMarkRange(start: start, end: end, mark: mark))
        }
        var blocks: [Block] = []
        blocks.reserveCapacity(rawBlocks.count)
        for item in rawBlocks {
            if let b = item as? String {
                switch b {
                case "p": blocks.append(.paragraph)
                case "q": blocks.append(.quote)
                case "c": blocks.append(.code)
                case "r": blocks.append(.rule)
                default: return nil
                }
            } else if let pair = item as? [Any], pair.count >= 2,
                      let tag = pair[0] as? String, let lvl = historyInt(pair[1]) {
                let byte = UInt8(truncatingIfNeeded: lvl)
                let clamped = min(byte, Block.maxListLevel)
                switch tag {
                case "b": blocks.append(.bullet(clamped))
                case "n": blocks.append(.numbered(clamped))
                case "h": blocks.append(.heading(min(max(byte, 1), Block.maxHeadingLevel)))
                default: return nil
                }
            } else {
                return nil
            }
        }
        var softBreaks: [Int] = []
        softBreaks.reserveCapacity(rawSoft.count)
        for item in rawSoft {
            guard let n = historyInt(item), UInt32(exactly: n) != nil else { return nil }
            softBreaks.append(n)
        }
        var secondary: [Caret] = []
        if let rawSecondary = dict["sc"], !(rawSecondary is NSNull) {
            guard let scArr = rawSecondary as? [Any] else { return nil }
            secondary.reserveCapacity(scArr.count)
            for item in scArr {
                guard let pair = item as? [Any], pair.count >= 2,
                      let a = historyInt(pair[0]),
                      let f = historyInt(pair[1]) else { return nil }
                secondary.append(Caret(anchor: a, focus: f))
            }
        }
        return HistoryMeta(anchor: anchor, cursor: focus, secondary: secondary, marks: [], richMarks: richMarks, blocks: SparseBlocks(blocks), softBreaks: softBreaks)
    }

    /// A version-1 snapshot, when every offset in it is on a character boundary of its text
    /// (`history::snapshot_from`).
    static func historySnapshotFrom(_ obj: Any?) -> Snapshot? {
        guard let dict = obj as? [String: Any], let text = dict["t"] as? String,
              let m = historyMetaFrom(obj), historyMetaHolds(m, text) else { return nil }
        return Snapshot(text: text, cursor: m.cursor, anchor: m.anchor, secondary: m.secondary, marks: m.marks, richMarks: m.richMarks, blocks: m.blocks, softBreaks: m.softBreaks)
    }

    /// Version 2: the document as written, and each step's change (`history::read_v2`).
    static func historyReadV2(_ dict: [String: Any]) -> (String, [HistoryChange], [HistoryChange])? {
        guard let doc = dict["d"] as? String,
              let undoArr = dict["undo"] as? [Any],
              let redoArr = dict["redo"] as? [Any] else { return nil }
        var undo: [HistoryChange] = []
        for item in undoArr {
            guard let c = historyChangeFrom(item) else { return nil }
            undo.append(c)
        }
        var redo: [HistoryChange] = []
        for item in redoArr {
            guard let c = historyChangeFrom(item) else { return nil }
            redo.append(c)
        }
        return (doc, undo, redo)
    }

    /// Version 1: each step the document before and after it; the document as written is the
    /// newest undo step's after (or the next redo step's before) (`history::read_v1`).
    static func historyReadV1(_ dict: [String: Any]) -> (String, [HistoryChange], [HistoryChange])? {
        func read(_ key: String) -> [(Snapshot, Snapshot)]? {
            guard let arr = dict[key] as? [Any] else { return nil }
            var out: [(Snapshot, Snapshot)] = []
            for item in arr {
                guard let c = item as? [String: Any],
                      let b = historySnapshotFrom(c["b"]),
                      let a = historySnapshotFrom(c["a"]) else { return nil }
                out.append((b, a))
            }
            return out
        }
        guard let undo = read("undo"), let redo = read("redo") else { return nil }
        guard let doc = undo.last.map({ $0.1.text }) ?? redo.last.map({ $0.0.text }) else { return nil }
        return (doc, undo.map { HistoryChange.between($0.0, $0.1) }, redo.map { HistoryChange.between($0.0, $0.1) })
    }

    static func historyInt(_ value: Any?) -> Int? {
        guard let num = value as? NSNumber else { return nil }
        #if !os(WASI) && canImport(CoreFoundation)
        if CFGetTypeID(num) == CFBooleanGetTypeID() { return nil }
        #else
        if type(of: num) == type(of: NSNumber(value: true)) { return nil }
        #endif
        // serde_json's as_u64 rejects 1.0 and 1e0 even when the value is
        // numerically integral. Preserve that distinction for byte offsets.
        let kind = String(cString: num.objCType)
        guard kind != "d" && kind != "f" else { return nil }
        let d = num.doubleValue
        guard d.isFinite, d >= 0, d.rounded(.towardZero) == d else { return nil }
        // `Double(Int.max)` rounds up to 2^63 in IEEE 754, so reject values >= 2^63 cleanly
        // and use integer extraction when available (`46dfcd834`).
        if let exact = Int(exactly: num.int64Value), exact >= 0, Double(exact) == d {
            // Confirm unsigned values > Int.max weren't wrapped into a negative or mismatched int64Value.
            if num.uint64Value > UInt64(Int.max) { return nil }
            return exact
        }
        return nil
    }
}
