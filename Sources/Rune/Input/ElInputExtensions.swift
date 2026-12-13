import Foundation

/// Phase of a touch/pen event (`rune::TouchPhase`).
public enum TouchPhase: String, Sendable, Equatable, Hashable {
    case started
    case moved
    case ended
    case cancelled
}
