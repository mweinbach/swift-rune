/// State machine deciding when a transparent macOS window re-samples its shadow (`window_shape::Resample`).
public struct ShadowResampleState: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case idle
        case nextFrame
        case onScreen(UInt64)
    }

    public private(set) var state: State

    public init(state: State = .idle) {
        self.state = state
    }

    public mutating func shown(last: UInt64) {
        if state == .idle {
            state = last > 0 ? .onScreen(last) : .nextFrame
        }
    }

    public mutating func redraw() {
        state = .nextFrame
    }

    public mutating func presented(_ drawable: UInt64) {
        if state == .nextFrame {
            state = .onScreen(drawable)
        }
    }

    public mutating func hidden() {
        state = .idle
    }

    func due(onScreen: UInt64) -> Bool {
        if case .onScreen(let awaited) = state { return onScreen >= awaited }
        return false
    }

    public mutating func turn(onScreen: UInt64) -> Bool {
        if due(onScreen: onScreen) {
            state = .idle
            return true
        }
        return false
    }
}

/// A transactional drawable may reach the screen without a Metal presentation
/// callback. Acknowledge it after Core Animation commits on the main run loop.
/// Keep this separate from timed presentation accounting.
struct MacWindowShadowState: Equatable, Sendable {
    private var resample = ShadowResampleState()
    private var last: UInt64 = 0
    private var pendingCommit: UInt64 = 0
    private var committed: UInt64 = 0

    mutating func shown() { resample.shown(last: last) }
    mutating func redraw() { resample.redraw() }
    mutating func hidden() { resample.hidden() }

    mutating func presented(_ sequence: UInt64, transactional: Bool) {
        last = sequence
        if transactional { pendingCommit = max(pendingCommit, sequence) }
        resample.presented(sequence)
    }

    var watching: Bool { resample.state != .idle }

    func needsWake(landed: UInt64) -> Bool {
        resample.due(onScreen: max(landed, committed, pendingCommit))
    }

    mutating func turn(landed: UInt64) -> Bool {
        committed = max(committed, pendingCommit)
        return resample.turn(onScreen: max(landed, committed))
    }
}
