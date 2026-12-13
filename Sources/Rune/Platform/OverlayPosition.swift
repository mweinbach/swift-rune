// SPDX-License-Identifier: MIT

/// A dragged overlay keeps its screen location across content, style, size and
/// display updates until the app asks for a new placement.
enum OverlayPositionOwner: Sendable, Equatable {
    case managed, dragging, user
    enum Event {
        case dragStarted, dragMoved, windowMoved, leftReleased, placementRequested, windowReleased
    }

    mutating func step(_ event: Event) {
        switch (self, event) {
        case (.managed, .dragStarted): self = .dragging
        case (_, .dragMoved), (.dragging, .windowMoved): self = .user
        case (.dragging, .leftReleased), (_, .placementRequested), (_, .windowReleased): self = .managed
        default: break
        }
    }
}

/// Manual refollow moves on a second sample over the same different display.
struct OverlayRefollow: Sendable {
    private(set) var away: Int?
    mutating func sample(current: Int?, pointer: Int?, underPointer: Bool) -> Int? {
        guard underPointer, let pointer, let current, pointer != current else {
            away = nil
            return nil
        }
        if pointer == away { away = nil; return pointer }
        away = pointer
        return nil
    }
}

#if os(Linux) || os(Windows)
/// Sub-frame application polls can wait for the display clock. Animation,
/// callbacks and user input still wake at their own deadlines.
struct OverlayPollPace {
    private var pace: PollPace = .idle

    mutating func reset() { pace.step(.reset) }

    mutating func next(now: Double, due: Double?, other: Double?, active: Bool,
                       sample: (_ previous: VSyncGrid?, _ anchor: Double) -> VSyncGrid?) -> Double? {
        let last = due == nil ? nil : now
        pace.sync(now: now, active: active, polled: last, due: due, sample: sample)
        return pace.deadline(polled: last, due: due, motion: other, active: active)
    }
}
#endif
