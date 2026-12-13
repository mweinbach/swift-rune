import Foundation

/// Lifetime of the current epoch of packed curves. A pinned draw list may
/// still read those curves even when all of its cached masks have been filled.
enum OutlineEpochState: Sendable, Equatable {
    case empty
    case filling
    case pinned
    case settled(idleTrims: UInt8)

    enum Event {
        case cleared
        case fillQueued
        case fillsDrained(hasRecords: Bool)
        case beginFrame(pinned: Bool, hasPending: Bool, hasRecords: Bool)
        case trimUnused(canRelease: Bool)
        case rest(canRelease: Bool)
    }

    /// Returns true when all settled GPU masks can drop their curve addresses.
    @discardableResult
    mutating func step(_ event: Event) -> Bool {
        switch event {
        case .cleared: self = .empty
        case .fillQueued:
            if self != .pinned { self = .filling }
        case let .fillsDrained(hasRecords):
            if self != .pinned { self = hasRecords ? .settled(idleTrims: 0) : .empty }
        case let .beginFrame(pinned, pending, records):
            if pinned { self = .pinned }
            else if pending { self = .filling }
            else if !records { self = .empty }
            else if case .settled = self {} // A quiet frame keeps earlier trims.
            else { self = .settled(idleTrims: 0) }
        case .trimUnused(true), .rest(true):
            guard case .settled(let trims) = self else { break }
            if case .trimUnused = event, trims == 0 {
                self = .settled(idleTrims: 1)
            } else {
                self = .empty
                return true
            }
        case .trimUnused(false), .rest(false):
            break
        }
        return false
    }
}

/// Shared only by plans for one page and one exact set of curve addresses.
/// A late completion from a previous frame cannot retire a new reservation.
final class OutlineMaskReceipt: @unchecked Sendable {
    private let lock = NSLock()
    private var complete = false
    var acknowledged: Bool { lock.withLock { complete } }
    func acknowledge() { lock.withLock { complete = true } }
}
