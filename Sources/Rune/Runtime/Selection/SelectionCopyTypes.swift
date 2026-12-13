import Foundation

/// A positive budget allows at least one row. The budget is checked at row
/// boundaries, independently of the hard limits on the resulting clipboard.
public struct SelectionCopyBudget: Sendable, Equatable {
    public var maxRows: Int
    public var maxBytes: Int

    public init(maxRows: Int = 64, maxBytes: Int = 256 * 1024) {
        self.maxRows = max(0, maxRows)
        self.maxBytes = max(0, maxBytes)
    }

    public static func rows(_ maxRows: Int) -> Self {
        Self(maxRows: maxRows, maxBytes: .max)
    }

    public static func bytes(_ maxBytes: Int) -> Self {
        Self(maxRows: .max, maxBytes: maxBytes)
    }
}

public struct SelectionCopyProgress: Sendable, Equatable {
    public internal(set) var rowsProcessed = 0
    public internal(set) var totalRows = 0
    public internal(set) var unbuiltRowsBuilt = 0
    public internal(set) var bytesCollected = 0
}

public enum SelectionCopyInvalidated: Equatable, Sendable {
    case selectionCleared
    case endpointsMoved
    case virtualKeysChanged
    case finished
}

public struct SelectionCopyResult: Sendable, Equatable {
    public let text: String
    public let html: String?
    public let selection: TextSelection
    public let rowLimitReached: Bool
    public let byteLimitReached: Bool

    public func intoParts() -> (String, String?) { (text, html) }
    public func truncated() -> Bool { selection.truncated() }
}

public enum SelectionCopyStep: Sendable, Equatable {
    case pending(SelectionCopyProgress)
    case complete(SelectionCopyResult)
    case invalidated(SelectionCopyInvalidated)
}
