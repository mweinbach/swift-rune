/// Physical edge from which the user started a predictive Back gesture.
public enum BackSwipeEdge: Sendable, Hashable {
    case left, right

    public static func fromAndroidEdge(_ edge: Int32) -> Self { edge == 1 ? .right : .left }
}

/// Predictive Back phases. A host may send a commit without progress,
/// for example when the user presses a dedicated Back button.
public enum BackGestureEvent: Sendable, Hashable {
    case started(touchY: Float, edge: BackSwipeEdge)
    case progressed(progress: Float, touchY: Float, edge: BackSwipeEdge)
    case cancelled
    case committed

    public var progress: Float? {
        if case let .progressed(amount, _, _) = self { return amount }
        return nil
    }

    public var touchY: Float? {
        switch self {
        case let .started(y, _), let .progressed(_, y, _): y
        case .cancelled, .committed: nil
        }
    }

    public var edge: BackSwipeEdge? {
        switch self {
        case let .started(_, edge), let .progressed(_, _, edge): edge
        case .cancelled, .committed: nil
        }
    }

    public var isCommit: Bool { self == .committed }

    public func sanitized() -> Self? {
        func coordinate(_ value: Float) -> Float { value.isFinite && value != 0 ? value : 0 }
        switch self {
        case let .started(y, edge):
            return .started(touchY: coordinate(y), edge: edge)
        case let .progressed(progress, y, edge):
            guard !progress.isNaN else { return nil }
            let value: Float = progress <= 0 ? 0 : min(1, progress)
            return .progressed(progress: value, touchY: coordinate(y), edge: edge)
        case .committed, .cancelled:
            return self
        }
    }
}
