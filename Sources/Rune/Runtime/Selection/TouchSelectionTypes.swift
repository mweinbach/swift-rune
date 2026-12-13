import Foundation

public enum TouchSelectionHandle: Equatable, Sendable {
    case start, end, caret
}

public struct TouchHandleAnchor: Equatable, Sendable {
    public let x: Float
    public let top: Float
    public let bottom: Float
    public let visible: Bool

    static let hidden = Self(x: 0, top: 0, bottom: 0, visible: false)
}

public enum TouchSelectionKind: Equatable, Sendable {
    case fieldCaret, fieldRange, selectableRange
}

/// Geometry and commands for native handles and contextual editing menus.
/// Positions are in logical points in the window.
public struct TouchSelectionSnapshot: Equatable, Sendable {
    public let kind: TouchSelectionKind
    public let start: TouchHandleAnchor
    public let end: TouchHandleAnchor?
    /// Left, top, right and bottom in zoomed window points.
    public let contentRect: SIMD4<Float>
    public let editable: Bool
    public let canCopy: Bool
    public let canSelectAll: Bool
    public let revision: UInt64
}

internal enum SelectionHandleDrag {
    case idle
    case field(path: String, handle: TouchSelectionHandle, fixed: Int, pos: Vec2)
    case selectable(handle: TouchSelectionHandle, pos: Vec2)
    case host(groupPath: String, pos: Vec2)

    var isHost: Bool {
        if case .host = self { return true }
        return false
    }

    var position: Vec2? {
        switch self {
        case .idle: return nil
        case let .field(_, _, _, pos), let .selectable(_, pos), let .host(_, pos): return pos
        }
    }
}
