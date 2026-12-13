/// A lossless 16-byte identity for every built-in DiffView row. Rendering,
/// navigation and virtual-row callbacks share the same UTF-8 spelling.
struct CompactDiffKey: Hashable, Sendable {
    enum Kind: UInt8, Sendable, CaseIterable {
        case file, note, gap, context, old, new, edit
    }

    let file: UInt32
    let number: UInt32
    var duplicate: UInt32
    let kind: Kind

    init(_ file: UInt32, _ kind: Kind, _ number: UInt32 = 0, duplicate: UInt32 = 0) {
        self.file = file
        self.number = number
        self.duplicate = duplicate
        self.kind = kind
    }

    private struct Writer {
        let bytes: UnsafeMutableBufferPointer<UInt8>
        var count = 0

        mutating func byte(_ value: UInt8) {
            bytes[count] = value
            count += 1
        }

        mutating func literal(_ value: StaticString) {
            value.withUTF8Buffer { buffer in
                for byte in buffer { self.byte(byte) }
            }
        }

        mutating func decimal(_ value: UInt32) {
            let start = count
            var number = value
            repeat {
                byte(UInt8(ascii: "0") + UInt8(number % 10))
                number /= 10
            } while number != 0
            var lo = start, hi = count - 1
            while lo < hi {
                let previous = bytes[lo]
                bytes[lo] = bytes[hi]
                bytes[hi] = previous
                lo += 1
                hi -= 1
            }
        }
    }

    /// At most 35 bytes for "df", three full-width UInt32s, the two-byte
    /// kind and duplicate marker. Reserve room for Swift's view prefix too.
    func withUTF8<R>(prefix: String? = nil, _ use: (UnsafeBufferPointer<UInt8>) -> R) -> R {
        // Even a long view prefix goes directly into the writer. The
        // runtime chooses stack or heap storage according to the size.
        let capacity = max(128, (prefix?.utf8.count ?? 0) + 36)
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: capacity) { bytes in
            var out = Writer(bytes: bytes)
            if let prefix {
                for b in prefix.utf8 { out.byte(b) }
                out.byte(UInt8(ascii: "-"))
            }
            out.literal("df")
            out.decimal(file)
            switch kind {
            case .file: break
            case .note: out.literal(".note")
            case .edit: out.literal(".edit")
            case .gap: out.literal(".g"); out.decimal(number)
            case .context: out.literal(".c"); out.decimal(number)
            case .old: out.literal(".o"); out.decimal(number)
            case .new: out.literal(".n"); out.decimal(number)
            }
            if duplicate > 0 {
                out.byte(UInt8(ascii: "#"))
                out.decimal(duplicate)
            }
            return use(UnsafeBufferPointer(start: bytes.baseAddress, count: out.count))
        }
    }

    var string: String { withUTF8 { String(decoding: $0, as: UTF8.self) } }
}

/// User-issued annotation IDs are arbitrary strings. They keep their
/// original spelling, including the suffix on repeated annotations.
enum DiffRowIdentity: Hashable, Sendable {
    case compact(CompactDiffKey)
    case annotation(file: Int, key: String)

    var file: Int {
        switch self {
        case let .compact(key): Int(key.file)
        case let .annotation(file, _): file
        }
    }

    var string: String {
        switch self {
        case let .compact(key): key.string
        case let .annotation(_, key): key
        }
    }

    func emit(prefix: String, _ emit: (UnsafeBufferPointer<UInt8>) -> Void) {
        switch self {
        case let .compact(key): key.withUTF8(prefix: prefix, emit)
        case let .annotation(_, key):
            var joined = prefix + "-" + key
            joined.withUTF8(emit)
        }
    }
}

extension DiffRowIndex {
    /// Normal files use the existing line index and a binary search among
    /// gaps. Restrict the fallback scan to one file when a patch repeats
    /// hunk line numbers or includes custom annotations.
    func findRow(_ identity: DiffRowIdentity) -> Int? {
        let file = identity.file
        guard sections.indices.contains(file) else { return nil }
        let section = sections[file]
        let start = section.first
        let end = file + 1 < sections.count ? sections[file + 1].first : entries.count
        guard start < end else { return nil }
        guard case let .compact(key) = identity, key.duplicate == 0, section.monotonic else {
            return entries[start..<end].firstIndex { $0.identity == identity }
        }
        let candidate: Int?
        switch key.kind {
        case .file: candidate = start
        case .note: candidate = start + 1
        case .edit: candidate = section.editRow
        case .context, .old, .new:
            // A malformed or hand-built line can have no number. Its
            // zero sentinel is not present in the line-number index.
            guard key.number > 0 else {
                return entries[start..<end].firstIndex { $0.identity == identity }
            }
            let side: DiffSide = key.kind == .new ? .new : .old
            candidate = section.lineIndex[DiffLineRef(side: side, line: key.number)].map { start + 1 + $0 }
        case .gap:
            var lower = 0, upper = section.gaps.count
            while lower < upper {
                let mid = (lower + upper) / 2
                if section.gaps[mid].number < key.number { lower = mid + 1 }
                else { upper = mid }
            }
            candidate = lower < section.gaps.count ? section.gaps[lower].row : nil
        }
        guard let candidate, candidate < end, entries[candidate].identity == identity else { return nil }
        return candidate
    }

    func findKeyRow(_ key: CompactDiffKey) -> Int? { findRow(.compact(key)) }
}
