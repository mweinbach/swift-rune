import Rune

public let maxHostSpans = 16
public let maxSpanDepth = 16
public let exportTopSpans = 8

@inline(__always)
func nanosToUsRound64(_ nanoseconds: UInt64) -> UInt64 {
    nanoseconds / 1_000 + (nanoseconds % 1_000 >= 500 ? 1 : 0)
}

@inline(__always)
func nanosToUsRound(_ nanoseconds: UInt64) -> UInt32 {
    UInt32(clamping: nanosToUsRound64(nanoseconds))
}

public struct HostSpanId: RawRepresentable, Sendable, Hashable {
    public let rawValue: UInt8
    public var raw: UInt8 { rawValue }
    public var index: Int { Int(rawValue) }

    public init?(rawValue: UInt8) { self.init(Int(rawValue)) }

    public init?(_ index: Int) {
        guard (0..<maxHostSpans).contains(index) else { return nil }
        self.rawValue = UInt8(index)
    }
}

public enum HostSpanError: Error, Equatable, CustomStringConvertible {
    case emptyTable
    case tooManySpans(count: Int, max: Int)
    case emptyName(index: Int)
    case duplicateName(first: Int, duplicate: Int)

    public var description: String {
        switch self {
        case .emptyTable: "host span table must contain at least one name"
        case .tooManySpans(let n, let max): "host span table has \(n) entries, exceeding max \(max)"
        case .emptyName(let i): "host span name at index \(i) is empty"
        case .duplicateName(let i, let j): "duplicate host span name at indices \(i) and \(j)"
        }
    }
}

/// A fixed set of app-provided labels. The hot path records only numeric IDs.
public struct HostSpanTable: Equatable, Sendable {
    public static let empty = HostSpanTable()
    public let names: [String]

    private init() { names = [] }

    public init(_ names: [String]) throws(HostSpanError) {
        guard !names.isEmpty else { throw .emptyTable }
        guard names.count <= maxHostSpans else { throw .tooManySpans(count: names.count, max: maxHostSpans) }
        for (i, name) in names.enumerated() {
            guard !name.isEmpty else { throw .emptyName(index: i) }
            if let first = names[..<i].firstIndex(of: name) {
                throw .duplicateName(first: first, duplicate: i)
            }
        }
        self.names = names
    }

    public var count: Int { names.count }
    public var isEmpty: Bool { names.isEmpty }
    public func name(_ id: HostSpanId) -> String? { nameByIndex(id.index) }
    public func nameByIndex(_ index: Int) -> String? { names.indices.contains(index) ? names[index] : nil }
    public func contains(_ id: HostSpanId) -> Bool { id.index < names.count }
}

public enum HostSpanInvalidReason: Hashable, Sendable {
    case noAttempt, interrupted, sequenceMismatch, nonMonotonicTimestamp
    case spanDepthOverflow, stageDepthOverflow, unknownSpan, unbalancedSpan, unbalancedStage
}

public struct HostSpanEntry: Sendable, Equatable {
    public var stageIdx: UInt8
    public var spanId: UInt8
    public var us: UInt32

    public init(stageIdx: UInt8 = 0, spanId: UInt8 = 0, us: UInt32 = 0) {
        self.stageIdx = stageIdx
        self.spanId = spanId
        self.us = us
    }
}

/// Inline storage for the largest spans. Empty slots contain zero and do not
/// appear during iteration. Each stored span has a nonzero rounded duration.
public struct HostSpanEntries: RandomAccessCollection, Sendable, Equatable {
    private var slots = SIMD8<UInt64>.zero
    public init() {}
    init(packed: SIMD8<UInt32>, count: Int) {
        // Keep the recorded order even if clamping made two durations equal.
        for i in 0..<count {
            let entry = packed[i]
            slots[i] = UInt64(entry >> 27) << 40
                | UInt64((entry >> 23) & 15) << 32 | UInt64(entry & 0x7f_ffff)
        }
    }
    public var startIndex: Int { 0 }
    public var endIndex: Int {
        for i in 0..<exportTopSpans where slots[i] == 0 { return i }
        return exportTopSpans
    }
    public subscript(_ index: Int) -> HostSpanEntry {
        let value = slots[index]
        return .init(stageIdx: UInt8(truncatingIfNeeded: value >> 40),
                     spanId: UInt8(truncatingIfNeeded: value >> 32),
                     us: UInt32(truncatingIfNeeded: value))
    }

    mutating func insert(_ candidate: HostSpanEntry, omitted: inout UInt32) {
        guard candidate.us > 0 else { return }
        let n = endIndex
        var i = n
        while i > 0 {
            let previous = self[i - 1]
            guard candidate.us > previous.us ||
                    (candidate.us == previous.us &&
                     (candidate.stageIdx, candidate.spanId) < (previous.stageIdx, previous.spanId))
            else { break }
            i -= 1
        }
        guard i < exportTopSpans else {
            omitted = omitted.addingClamped(candidate.us)
            return
        }
        if n == exportTopSpans { omitted = omitted.addingClamped(self[n - 1].us) }
        var j = Swift.min(n, exportTopSpans - 1)
        while j > i { slots[j] = slots[j - 1]; j -= 1 }
        slots[i] = UInt64(candidate.stageIdx) << 40 | UInt64(candidate.spanId) << 32 | UInt64(candidate.us)
    }
}

/// Inline stage values in `stageNames` order.
public struct StageMicroseconds: RandomAccessCollection, Sendable, Equatable {
    private var firstValues = SIMD16<UInt32>.zero
    private var lastValues = SIMD4<UInt32>.zero
    private var fallback: UInt32 = 0
    private let length: UInt8

    init(count: Int = exportStageCount) {
        precondition((0...exportStageCount).contains(count))
        length = UInt8(count)
    }

    public var startIndex: Int { 0 }
    public var endIndex: Int { Int(length) }

    public internal(set) subscript(index: Int) -> UInt32 {
        get { index < 16 ? firstValues[index] : index < 20 ? lastValues[index - 16] : fallback }
        set {
            if index < 16 { firstValues[index] = newValue }
            else if index < 20 { lastValues[index - 16] = newValue }
            else { fallback = newValue }
        }
    }
}

public struct HostSpanSummary: Equatable, Sendable {
    public internal(set) var entries = HostSpanEntries()
    public internal(set) var omittedUs: UInt32 = 0
    public internal(set) var stageAttributedUs = StageMicroseconds(count: exportStageCount - 1)
    public internal(set) var runtimeAttributedNs: UInt64 = 0
    var nonPacingAttributedNs: UInt64 = 0
    public internal(set) var pollCount: UInt16 = 0
    public internal(set) var topSystem: String?
    public internal(set) var topSystemUs: UInt32 = 0

    public init() {}

    public var runtimeAttributedUs: UInt32 { stageAttributedUs[stageIndex(.runtime)] }
    public var totalMeasuredUs: UInt64 {
        entries.reduce(UInt64(omittedUs)) { $0 + UInt64($1.us) }
    }
    var nonPacingMeasuredUs: UInt64 { nanosToUsRound64(nonPacingAttributedNs) }
}

public enum HostAttribution: Equatable, Sendable {
    case available(HostSpanSummary)
    case unavailable(HostSpanInvalidReason)
}

/// Only the monitor and redraw attempt which created a token can finish it.
public struct HostSpanToken: Equatable, Sendable {
    let owner: HostSpanOwner
    let generation: UInt64
    let seq: UInt64
    let entryID: UInt32
    let depth: Int
}

/// Reference identity is unique even when an old token outlives its monitor.
final class HostSpanOwner: Equatable, Sendable {
    static func == (lhs: HostSpanOwner, rhs: HostSpanOwner) -> Bool { lhs === rhs }
}
