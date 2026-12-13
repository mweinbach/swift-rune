public let bottomTapeHeight: Float = 36
public let rightTapeWidth: Float = 52
public let bottomFullHeight: Float = 166
public let bottomFullMinHeight: Float = 156
public let bottomFullMaxFraction: Float = 0.48
public let bottomAutoTapeHeight: Float = 340
public let rightAutoTapeWidth: Float = 220
public let rightFullMinWidth: Float = 300
public let rightFullMaxWidth: Float = 340

public func bottomFullHeight(_ availableHeight: Float?) -> Float {
    guard let h = availableHeight, h.isFinite, h > 0 else { return bottomFullHeight }
    return min(bottomFullHeight, max(bottomFullMinHeight, (h * bottomFullMaxFraction).rounded(.down)))
}

public func rightFullWidth(_ availableWidth: Float) -> Float {
    let cap = max(120, (availableWidth - 280 - 8).rounded(.down))
    return min(availableWidth >= 1_200 ? rightFullMaxWidth : rightFullMinWidth, cap)
}

/// Saved placement and density. Temporary size constraints never overwrite
/// a preference for the full panel when the window grows again.
public enum PerfLayout: Hashable, Sendable, CaseIterable {
    case bottomTape, bottomFull, rightTape, rightFull

    public var next: Self {
        switch self {
        case .bottomTape: .bottomFull
        case .bottomFull: .rightTape
        case .rightTape: .rightFull
        case .rightFull: .bottomTape
        }
    }

    public var toggleCompact: Self {
        switch self {
        case .bottomTape: .bottomFull
        case .bottomFull: .bottomTape
        case .rightTape: .rightFull
        case .rightFull: .rightTape
        }
    }

    public var toggleEdge: Self {
        switch self {
        case .bottomTape: .rightTape
        case .bottomFull: .rightFull
        case .rightTape: .bottomTape
        case .rightFull: .bottomFull
        }
    }

    public var isCompact: Bool { self == .bottomTape || self == .rightTape }
    public var isBottom: Bool { self == .bottomTape || self == .bottomFull }
    public var isRight: Bool { !isBottom }

    public func isForcedCompact(width: Float, height: Float) -> Bool {
        isBottom ? height.isFinite && height > 0 && height < bottomAutoTapeHeight :
            width.isFinite && width > 0 && rightFullWidth(width) < rightAutoTapeWidth
    }

    public func effectiveForViewport(width: Float, height: Float) -> Self {
        !isCompact && isForcedCompact(width: width, height: height) ? toggleCompact : self
    }

    public var label: String {
        switch self {
        case .bottomTape: "Bottom tape"
        case .bottomFull: "Bottom full"
        case .rightTape: "Right tape"
        case .rightFull: "Right full"
        }
    }
}
