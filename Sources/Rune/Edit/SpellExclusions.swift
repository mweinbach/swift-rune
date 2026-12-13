/// Validated UTF-8 ranges in the editor model. Explicit exclusions coalesce
/// at adjacent boundaries. Atomic pills stay independent for the whole-slice
/// fast path, which skips even submitting a dictionary request.
internal struct SpellExclusions {
    let explicit: [Range<Int>]
    private let pills: [Range<Int>]

    init(edit: TextEdit, ranges: [Range<Int>]) {
        if ranges.isEmpty {
            explicit = []
        } else {
            let bytes = edit.text.utf8
            let limit = min(bytes.count, Int(clamping: UInt32.max))
            func boundary(_ offset: Int) -> Bool {
                offset == bytes.count || (bytes[bytes.index(bytes.startIndex, offsetBy: offset)] & 0xc0) != 0x80
            }
            var normalized = ranges.compactMap { range -> Range<Int>? in
                let lo = min(limit, range.lowerBound)
                let hi = min(limit, range.upperBound)
                guard lo >= 0, lo < hi, boundary(lo), boundary(hi) else { return nil }
                return lo..<hi
            }
            normalized.sort { $0.lowerBound < $1.lowerBound }
            var count = 0
            for range in normalized {
                if count > 0, normalized[count - 1].upperBound >= range.lowerBound {
                    let previous = normalized[count - 1]
                    normalized[count - 1] = previous.lowerBound..<max(previous.upperBound, range.upperBound)
                } else {
                    normalized[count] = range
                    count += 1
                }
            }
            normalized.removeLast(normalized.count - count)
            explicit = normalized
        }
        pills = edit.richMarks.isEmpty ? [] : edit.pills.map(\.range)
    }

    func explicitlyOverlaps(_ range: Range<Int>) -> Bool {
        guard !range.isEmpty && !explicit.isEmpty else { return false }
        let i = partitionPoint(explicit) { $0.upperBound <= range.lowerBound }
        return i < explicit.count && explicit[i].lowerBound < range.upperBound
    }

    func overlaps(_ range: Range<Int>) -> Bool {
        range.isEmpty || explicitlyOverlaps(range) || pills.contains { $0.overlaps(range) }
    }

    func fullyCovers(_ range: Range<Int>) -> Bool {
        guard !range.isEmpty else { return true }
        let i = partitionPoint(explicit) { $0.upperBound < range.upperBound }
        if i < explicit.count && explicit[i].lowerBound <= range.lowerBound { return true }
        return pills.contains { $0.lowerBound <= range.lowerBound && $0.upperBound >= range.upperBound }
    }
}

extension El {
    /// Exclude model byte ranges from spelling markers, menu suggestions
    /// and accessibility annotations. Repeated calls accumulate.
    public func spellcheckSkip(_ ranges: [Range<Int>]) -> Self {
        guard hasEditLens && !isSecure && !ranges.isEmpty else { return self }
        var copy = self
        copy.ensureCold().spellcheckSkippedRanges.append(contentsOf: ranges)
        return copy
    }

    public func spellcheckSkipRange(_ range: Range<Int>) -> Self { spellcheckSkip([range]) }

    /// A Swift lens supplies the actual text at use time. Validate against
    /// that text so a model swap cannot leave a range splitting a scalar.
    internal func spellExclusions(for edit: TextEdit) -> SpellExclusions {
        SpellExclusions(edit: edit, ranges: isSecure || edit.isSecure ? [] : _cold?.spellcheckSkippedRanges ?? [])
    }
}

extension Runtime {
    internal func spellPauseCaret(path: String, range: Range<Int>) -> Int? {
        SpellPause.waitingFor(fieldSpelling.watch, path: path, range: range)
    }

    internal var spellPauseSignature: UInt64 { SpellPause.stateSig(fieldSpelling.watch) }

    internal func activeMisspelledRanges(
        el: borrowing El<State>, edit: TextEdit, readOnly: Bool, pauseCaret: Int?
    ) -> [Range<Int>] {
        guard el.spellcheck || edit.spellcheckEnabled, !el.isSecure, !edit.isSecure,
              !readOnly, edit.preedit == nil else { return [] }
        let exclusions = el.spellExclusions(for: edit)
        let length = edit.textByteCount
        guard !exclusions.fullyCovers(0..<length) else { return [] }
        let checker = fieldSpelling.checker ?? .shared
        return checker.misspelledUTF8Ranges(in: edit.text, wake: fieldSpelling.arrival).filter { range in
            range.lowerBound >= 0 && range.upperBound <= length && !exclusions.overlaps(range) &&
                (pauseCaret.map { $0 < range.lowerBound || $0 > range.upperBound } ?? true)
        }
    }
}
