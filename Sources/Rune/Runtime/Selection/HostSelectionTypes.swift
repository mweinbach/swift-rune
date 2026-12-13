import Foundation

/// At a wrap or bidi boundary one byte index can denote two caret positions.
public typealias VirtualSelectionAffinity = TextAffinity

/// Stable selectable text address. Row indices are deliberately absent because
/// a data source can reorder its rows while the host has a selection.
public struct VirtualSelectionEndpoint: Hashable, Sendable {
    public let listPath: String
    public let rowKey: String
    public let childPath: String
    public let byteOffset: Int

    public init(listPath: String, rowKey: String, childPath: String = "", byteOffset: Int) {
        self.listPath = listPath
        self.rowKey = rowKey
        self.childPath = childPath
        self.byteOffset = max(0, byteOffset)
    }

    public init(_ listPath: String, _ rowKey: String, _ childPath: String, _ byteOffset: Int) {
        self.init(listPath: listPath, rowKey: rowKey, childPath: childPath, byteOffset: byteOffset)
    }

    public static func fromDocumentEndpoint(_ listPath: String, _ endpoint: VirtualDocumentEndpoint) -> Self {
        Self(listPath, endpoint.rowKey, endpoint.childPath, endpoint.byteOffset)
    }

    public func toDocumentEndpoint(_ rowIndex: Int) -> VirtualDocumentEndpoint {
        .init(rowIndex: rowIndex, rowKey: rowKey, childPath: childPath, byteOffset: byteOffset)
    }

    public func withByteOffset(_ offset: Int) -> Self {
        Self(listPath, rowKey, childPath, offset)
    }

    func sameElement(_ other: Self) -> Bool {
        listPath.utf8.elementsEqual(other.listPath.utf8)
            && rowKey.utf8.elementsEqual(other.rowKey.utf8)
            && childPath.utf8.elementsEqual(other.childPath.utf8)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.byteOffset == rhs.byteOffset && lhs.sameElement(rhs)
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(TextUTF8Key(listPath))
        hasher.combine(TextUTF8Key(rowKey))
        hasher.combine(TextUTF8Key(childPath))
        hasher.combine(byteOffset)
    }
}

public struct VirtualSelectionHit: Sendable, Equatable {
    public let endpoint: VirtualSelectionEndpoint
    public let affinity: VirtualSelectionAffinity
    public let direction: Direction
}

/// A missing address can no longer be resolved. An unmounted row still
/// exists and can be queried again after a scroll or remount.
public enum VirtualSelectionQuery<Value> {
    case ready(Value)
    case unmounted
    case missing

    public func ready() -> Value? {
        guard case let .ready(value) = self else { return nil }
        return value
    }

    public var isUnmounted: Bool {
        if case .unmounted = self { return true }
        return false
    }

    public var isMissing: Bool {
        if case .missing = self { return true }
        return false
    }
}

extension VirtualSelectionQuery: Sendable where Value: Sendable {}
extension VirtualSelectionQuery: Equatable where Value: Equatable {}

public enum VirtualEndpointState: Equatable, Sendable {
    case mounted
    case unmounted
    case missing
}

public struct VirtualEndpointGeometry: Sendable, Equatable {
    public let caretRect: SIMD4<Float>
    public let lineRect: SIMD4<Float>
    public let visible: Bool
    public let direction: Direction
    public let affinity: VirtualSelectionAffinity
    public let clampedByteOffset: Int
}

public struct VirtualSelectionRect: Sendable, Equatable {
    public let rect: SIMD4<Float>
    public let containsStart: Bool
    public let containsEnd: Bool
    public let direction: Direction
}

public struct VirtualRangeGeometry: Sendable, Equatable {
    public let rects: [VirtualSelectionRect]
    public let startState: VirtualEndpointState
    public let endState: VirtualEndpointState
    public let backward: Bool

    public var hasMissing: Bool { startState == .missing || endState == .missing }
}

public struct VirtualSelectionRange: Sendable, Equatable {
    public let anchor: VirtualSelectionEndpoint
    public let focus: VirtualSelectionEndpoint
    /// Unknown while different children of one offscreen row cannot be ordered.
    public let backward: Bool?
    public let hostOwned: Bool
    public let revision: UInt64

    public func ordered() -> (VirtualSelectionEndpoint, VirtualSelectionEndpoint)? {
        guard let backward else { return nil }
        return backward ? (focus, anchor) : (anchor, focus)
    }
}

public struct VirtualEdgeScrollStatus: Sendable, Equatable {
    public let active: Bool
    public let revision: UInt64
    public let delta: Vec2
}
