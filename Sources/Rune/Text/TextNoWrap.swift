import Foundation

/// Inline no-wrap byte-range helpers (`crates/rune-text/src/layout/{hash,shape,pretty}.rs`,
/// `paragraphs/types.rs`, upstream `27807fd84` / `#3050`).
///
/// Mirrors CSS `white-space: nowrap` over authored UTF-8 byte ranges: every soft and emergency
/// line break strictly inside `start..<end` is suppressed, while breaks before `start`, after `end`,
/// at touching adjacent seams, and explicit `\n` newlines remain active.
public enum TextNoWrap {
    /// Domain tag mixed into layout and paragraph hashes (`hash.rs::mix_no_wrap_ranges`).
    public static let hashTag: UInt64 = 0x6e6f_7772_6170_0001

    /// Clamps and validates UTF-8 byte ranges against `text`, skipping empty, inverted,
    /// out-of-bounds, and mid-UTF-8-scalar boundaries. Sorts ascending and merges **overlapping**
    /// ranges (`next.lowerBound < prev.upperBound`) while keeping **touching adjacent** ranges
    /// (`next.lowerBound == prev.upperBound`) separate so a soft break at their seam remains allowed.
    public static func sanitize(_ ranges: [Range<Int>], in text: String) -> [Range<Int>] {
        guard !ranges.isEmpty else { return [] }
        let len = text.utf8.count
        var out: [Range<Int>] = []
        out.reserveCapacity(ranges.count)
        for r in ranges {
            guard r.lowerBound >= 0 else { continue }
            let start = min(r.lowerBound, len)
            let end = min(r.upperBound, len)
            guard start < end,
                  InlineIconLayout.isUTF8Boundary(start, in: text),
                  InlineIconLayout.isUTF8Boundary(end, in: text) else {
                continue
            }
            out.append(start..<end)
        }
        guard out.count > 1 else { return out }
        out.sort {
            $0.lowerBound != $1.lowerBound ? $0.lowerBound < $1.lowerBound : $0.upperBound < $1.upperBound
        }
        var merged: [Range<Int>] = []
        merged.reserveCapacity(out.count)
        for r in out {
            if let last = merged.last, r.lowerBound < last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, r.upperBound)
            } else {
                merged.append(r)
            }
        }
        return merged
    }

    /// Mixes `noWrapRanges` into a 64-bit shape key using FNV-1a (`hash.rs::mix_no_wrap_ranges`).
    /// Returns `key` unchanged when `ranges` is empty.
    public static func mixNoWrapRanges(key: UInt64, ranges: [Range<Int>]) -> UInt64 {
        guard !ranges.isEmpty else { return key }
        var h = key
        @inline(__always)
        func mixByte(_ b: UInt8) {
            h ^= UInt64(b)
            h = h &* 0x0000_0100_0000_01B3
        }
        @inline(__always)
        func mixU64(_ v: UInt64) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { raw in
                for b in raw { mixByte(b) }
            }
        }
        @inline(__always)
        func mixU32(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { raw in
                for b in raw { mixByte(b) }
            }
        }
        mixU64(hashTag)
        for r in ranges {
            mixU32(UInt32(clamping: max(0, r.lowerBound)))
            mixU32(UInt32(clamping: max(0, r.upperBound)))
        }
        return h
    }

    /// Clips `ranges` to content bytes `start..<end` and shifts them into paragraph-local
    /// `0..<(end - start)` byte coordinates (`paragraphs/types.rs::no_wrap_ranges_in`).
    public static func inSubrange(_ ranges: [Range<Int>], start a: Int, end b: Int) -> [Range<Int>] {
        guard !ranges.isEmpty, a < b else { return [] }
        var out: [Range<Int>] = []
        for r in ranges where r.lowerBound < b && a < r.upperBound && r.lowerBound < r.upperBound {
            let s = max(r.lowerBound, a) - a
            let e = min(r.upperBound, b) - a
            if s < e { out.append(s..<e) }
        }
        return out
    }

    /// Returns true when break offset `pos` falls strictly inside any sorted, non-overlapping range
    /// in `ranges` (`start < pos && pos < end`).
    @inline(__always)
    public static func isBreakSuppressed(at pos: Int, in ranges: [Range<Int>]) -> Bool {
        guard !ranges.isEmpty else { return false }
        var lo = 0
        var hi = ranges.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if ranges[mid].upperBound <= pos {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return lo < ranges.count && ranges[lo].lowerBound < pos && pos < ranges[lo].upperBound
    }

    /// Returns the enclosing range in sorted, non-overlapping `ranges` strictly containing `pos`
    /// (`r.lowerBound < pos && pos < r.upperBound`), or `nil` if `pos` is breakable.
    @inline(__always)
    public static func enclosingRange(at pos: Int, in ranges: [Range<Int>]) -> Range<Int>? {
        guard !ranges.isEmpty else { return nil }
        var lo = 0
        var hi = ranges.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if ranges[mid].upperBound <= pos {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        if lo < ranges.count && ranges[lo].lowerBound < pos && pos < ranges[lo].upperBound {
            return ranges[lo]
        }
        return nil
    }
}
