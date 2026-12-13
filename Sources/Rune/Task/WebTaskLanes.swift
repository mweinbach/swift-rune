import Foundation

/// Cooperative work shared by the canvases in one browser instance. A
/// suspended Swift task keeps its slot, just as a suspended JSPI stack does.
struct WebTaskLanes<Work: Sendable, Drain: Sendable> {
    static var sharedCount: Int { 12 }
    static var foregroundReserve: Int { 4 }
    static var burstLimit: Int { 8 }

    enum Lane: Sendable { case foreground, background }
    enum Item: Sendable {
        case work(Work)
        case drain(Int, Drain)
    }
    struct Claim: Sendable {
        let slot: Int
        let item: Item
    }

    private enum Channel {
        case ready(Drain, pending: Bool)
        case running(pending: Bool)
        case closed
    }

    private var foreground = QueueDeque<Work>()
    private var background = QueueDeque<Work>()
    private var foregroundBurst = 0
    private var channels: [Channel] = []
    private var cursor = 0
    private var activeChannels = 0
    private var idle: UInt16 = .max

    var idleShared: Int { (idle & Self.sharedMask).nonzeroBitCount }
    var idleForeground: Int { (idle & ~Self.sharedMask).nonzeroBitCount }
    private static var sharedMask: UInt16 { (1 << sharedCount) - 1 }

    mutating func push(_ work: Work, lane: Lane) {
        switch lane {
        case .foreground: foreground.pushBack(work)
        case .background: background.pushBack(work)
        }
    }

    mutating func register(_ drain: Drain) {
        channels.append(.ready(drain, pending: true))
    }

    /// A send can arrive while a handler is suspended. Remember the wake
    /// on that channel without admitting another copy of the same handler.
    @discardableResult
    mutating func pump() -> Int {
        var count = 0
        for i in channels.indices {
            switch channels[i] {
            case let .ready(drain, _):
                channels[i] = .ready(drain, pending: true)
                count += 1
            case .running: channels[i] = .running(pending: true)
            case .closed: break
            }
        }
        return count
    }

    private mutating func claimChannel() -> Item? {
        guard !channels.isEmpty else { return nil }
        for offset in channels.indices {
            let index = (cursor + offset) % channels.count
            if case let .ready(drain, true) = channels[index] {
                channels[index] = .running(pending: false)
                activeChannels += 1
                cursor = (index + 1) % channels.count
                return .drain(index, drain)
            }
        }
        return nil
    }

    /// On shared slots, consecutive foreground jobs count towards the
    /// fairness limit only while a background job is actually waiting.
    mutating func popShared() -> Work? {
        if !background.isEmpty && foregroundBurst >= Self.burstLimit {
            foregroundBurst = 0
            return background.popFront()
        }
        if let item = foreground.popFront() {
            foregroundBurst = background.isEmpty ? 0 : foregroundBurst + 1
            return item
        }
        foregroundBurst = 0
        return background.popFront()
    }

    mutating func claim() -> Claim? {
        guard idle != 0 else { return nil }
        // Use a shared runner first. Background work never borrows a
        // foreground slot, even if all twelve shared runners are parked.
        let slot = idle.trailingZeroBitCount
        let item: Item
        if let channel = claimChannel() {
            item = channel
        } else if slot < Self.sharedCount {
            guard let work = popShared() else { return nil }
            item = .work(work)
        } else {
            guard let work = foreground.popFront() else { return nil }
            item = .work(work)
        }
        idle &= ~(1 << slot)
        return Claim(slot: slot, item: item)
    }

    /// The caller retains the claim until after releasing its lock. Dropping a
    /// handler can run user destructors which send messages to other queues.
    mutating func finish(_ claim: Claim, done: Bool = false, more: Bool = false) {
        let bit: UInt16 = 1 << claim.slot
        precondition(idle & bit == 0)
        idle |= bit
        guard case let .drain(index, handler) = claim.item else {
            pump()
            return
        }
        guard case let .running(pending) = channels[index] else { preconditionFailure("channel is not running") }
        channels[index] = done ? .closed : .ready(handler, pending: pending || more)
        activeChannels -= 1
        // Indices held by siblings remain valid across arbitrary suspensions.
        if activeChannels == 0 {
            channels.removeAll { if case .closed = $0 { true } else { false } }
            cursor = channels.isEmpty ? 0 : cursor % channels.count
        }
    }
}

/// Drive Swift continuations on the browser's cooperative executor. The
/// executor still owns the per-frame time budget and the page's next wake.
final class WebTaskPool: @unchecked Sendable {
    static let shared = WebTaskPool()
    typealias Work = @Sendable () async -> Void
    typealias Drain = @Sendable () async -> DrainResult
    enum DrainResult: Sendable { case idle, more, done }
    typealias Lanes = WebTaskLanes<Work, Drain>

    private let lock = NSLock()
    private var lanes = Lanes()

    func submit(_ lane: Lanes.Lane, _ work: @escaping Work) {
        lock.withLock { lanes.push(work, lane: lane) }
        schedule()
    }

    func serve(_ drain: @escaping Drain) {
        lock.withLock { lanes.register(drain) }
        schedule()
    }

    func pump() {
        if lock.withLock({ lanes.pump() }) > 0 { schedule() }
    }

    private func schedule() {
        while let claim = lock.withLock({ lanes.claim() }) {
            // Lane arbitration happens above. Use the same Swift priority
            // so the executor cannot starve an admitted background job.
            Task.detached(priority: .userInitiated) { [self] in
                let result: DrainResult
                switch claim.item {
                case let .work(work):
                    await work()
                    result = .done
                case let .drain(_, handler):
                    result = await handler()
                }
                lock.withLock { lanes.finish(claim, done: result == .done, more: result == .more) }
                schedule()
            }
        }
    }
}
