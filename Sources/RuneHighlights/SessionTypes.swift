/// A stable identifier for a particular lexical interpretation of a document.
/// A revision is scoped to a session, so caches should also be keyed by document.
public struct SessionStamp: Sendable, Hashable {
    public let lexerDigest: String
    public let language: Language
    public let revision: UInt64
    public var lang: Language { language }
}

public struct SessionConfig: Sendable, Equatable {
    public static let defaultMaxLineBytes = 20 * 1024
    /// Long lines still advance lexical state but can be rendered without styling.
    /// Use nil to collect token runs even for very long lines.
    public var maxLineBytes: Int?
    public init(maxLineBytes: Int? = Self.defaultMaxLineBytes) {
        self.maxLineBytes = maxLineBytes
    }
    public func withMaxLineBytes(_ limit: Int?) -> Self { .init(maxLineBytes: limit) }
}

public enum LineEnding: String, Sendable, Hashable {
    case none = ""
    case lf = "\n"
    case crlf = "\r\n"
    case cr = "\r"

    public var lenBytes: Int { self == .crlf ? 2 : self == .none ? 0 : 1 }
    public var lenUTF16: Int { lenBytes }
    public var asStr: String { rawValue }

    internal init(flags: Int32) {
        switch flags & 3 {
        case 0: self = .none
        case 2: self = .crlf
        default: self = flags & 16 == 0 ? .lf : .cr
        }
    }
}

public enum SessionPhase: Sendable, Equatable {
    case ready
    case pending(nextLine: Int, midLine: Bool)
    case evicted
    case faulted
}

public enum LineStatus: Sendable, Equatable {
    case pending, plain, ready
}

public struct LineTokens: Sendable, Equatable {
    public let revision: UInt64
    public let status: LineStatus
    /// Line-relative UTF-8 ranges. Pending lines may retain the previous
    /// revision's runs until the scanner has reached them again.
    public let runs: [HighlightSpan]
}

public struct StepBudget: Sendable, Equatable {
    public var maxLines: Int
    public var maxBytes: Int
    public init(maxLines: Int = 256, maxBytes: Int = 64 * 1024) {
        self.maxLines = maxLines
        self.maxBytes = maxBytes
    }
    public static let unbounded = Self(maxLines: .max, maxBytes: .max)
    public static let `default` = Self()
    public static func lines(_ limit: Int) -> Self { .init(maxLines: limit, maxBytes: .max) }
    public static func bytes(_ limit: Int) -> Self { .init(maxLines: .max, maxBytes: limit) }
}

public struct StepResult: Sendable, Equatable {
    public let revision: UInt64
    public let linesProcessed: Int
    public let bytesProcessed: Int
    public let viewportReady: Bool
    public let pending: Bool
    public let nextPendingLine: Int?
    /// Lines passed by the pending cursor. After an edit, state convergence
    /// can move the cursor past many more lines than were scanned.
    public let settledLines: Range<Int>?
}

public struct LineBytePos: Sendable, Hashable, Comparable {
    public var line: Int
    public var byte: Int
    public init(line: Int, byte: Int) { self.line = line; self.byte = byte }
    public init(_ line: Int, _ byte: Int) { self.init(line: line, byte: byte) }
    public static func < (lhs: Self, rhs: Self) -> Bool { (lhs.line, lhs.byte) < (rhs.line, rhs.byte) }
}

public struct Utf16Pos: Sendable, Hashable, Comparable {
    public var line: Int
    public var unit: Int
    public init(line: Int, unit: Int) { self.line = line; self.unit = unit }
    public init(_ line: Int, _ unit: Int) { self.init(line: line, unit: unit) }
    public static func < (lhs: Self, rhs: Self) -> Bool { (lhs.line, lhs.unit) < (rhs.line, rhs.unit) }
}

/// Both endpoints refer to the version before any edit in this batch.
public struct SessionEdit: Sendable, Equatable {
    enum Coordinates: Sendable, Equatable {
        case bytes(LineBytePos, LineBytePos)
        case utf16(Utf16Pos, Utf16Pos)
    }
    let coordinates: Coordinates
    public let newText: String
    public static func fromLineBytes(_ start: LineBytePos, _ end: LineBytePos, _ newText: String) -> Self {
        .init(coordinates: .bytes(start, end), newText: newText)
    }
    public static func fromUTF16(_ start: Utf16Pos, _ end: Utf16Pos, _ newText: String) -> Self {
        .init(coordinates: .utf16(start, end), newText: newText)
    }
}

public struct LineChange: Sendable, Equatable {
    public let oldLines: Range<Int>
    public let newLines: Range<Int>
    public init(oldLines: Range<Int>, newLines: Range<Int>) {
        self.oldLines = oldLines
        self.newLines = newLines
    }
}

public struct EditReport: Sendable, Equatable {
    public let revision: UInt64
    public let changed: Bool
    public let previousLineCount: Int
    public let lineCount: Int
    public let pending: Bool
    public let nextPendingLine: Int?
    public let lineChanges: [LineChange]
}

public enum EditError: Error, Sendable, Equatable {
    case evicted, faulted
    case lineOutOfBounds(line: Int, lineCount: Int)
    case columnOutOfBounds(line: Int, column: Int, lineLen: Int)
    case byteOutOfBounds(offset: Int, len: Int)
    case invalidCharBoundary(offset: Int)
    case splitsSurrogatePair(line: Int, unit: Int)
    case invertedRange, overlappingEdits, tooLarge
}
