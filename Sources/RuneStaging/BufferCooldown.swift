/// Growth and shrink decisions are independent of the GPU implementation.
/// Return values are element capacities. Replacing a live allocation invalidates
/// bindings and its uploaded contents, so the smaller 2× case waits for demand.
package struct BufferCooldown: Sendable {
    static let shrinkTicks = 4

    enum State: Equatable, Sendable {
        case active
        case quiet(streak: Int)
        case readyToShrink(targetCapacity: Int)
    }
    enum Plan: Equatable, Sendable {
        case none
        case immediate(Int)
        case cooldown(Int)
    }

    private(set) var state: State = .active
    package init() {}
    package var hasDeferredShrink: Bool {
        if case .readyToShrink = state { return true }
        return false
    }

    @inline(__always)
    static func bytes(_ count: Int, stride: Int) -> Int {
        let (size, overflow) = count.multipliedReportingOverflow(by: stride)
        return overflow ? Int.max : size
    }

    static func shrinkPlan(currentBytes: Int, usedBytes: Int, minBytes: Int,
                           allocationFloor: Int, stride: Int) -> Plan {
        guard stride > 0, usedBytes >= 0 else { return .none }
        let floor = max(minBytes, allocationFloor, stride)
        guard currentBytes > floor else { return .none }
        let needed = max(usedBytes, floor)
        let target = nextPowerOfTwoCount(needed)
        let capacity = (target - 1) / stride + 1
        guard max(bytes(capacity, stride: stride), allocationFloor) < currentBytes else { return .none }
        if needed <= currentBytes / 4 { return .immediate(capacity) }
        return target <= currentBytes / 2 ? .cooldown(capacity) : .none
    }

    package mutating func reallocated() {
        state = .active
    }

    @inline(__always)
    package mutating func demand(count: Int, currentBytes: Int, stride: Int, allocationFloor: Int) -> Int? {
        if case .active = state { return nil }
        if stride <= 0 || count < 0 || Self.bytes(count, stride: stride) > currentBytes / 2 {
            state = .active
            return nil
        }
        guard case let .readyToShrink(minimum) = state else { return nil }
        state = .active
        let target = max(nextPowerOfTwoCount(count), minimum)
        return max(Self.bytes(target, stride: stride), allocationFloor) < currentBytes ? target : nil
    }

    /// A large spill can be reclaimed now. Smaller excess waits for a quiet
    /// streak and, if still in use, for the next caller to refresh the data.
    package mutating func trim(currentBytes: Int, usedBytes: Int, minBytes: Int,
                               allocationFloor: Int = 0, stride: Int) -> Int? {
        switch Self.shrinkPlan(currentBytes: currentBytes, usedBytes: usedBytes, minBytes: minBytes,
                               allocationFloor: allocationFloor, stride: stride) {
        case .none:
            state = .active
            return nil
        case let .immediate(capacity):
            state = .active
            return capacity
        case let .cooldown(capacity):
            switch state {
            case .active:
                state = .quiet(streak: 1)
                return nil
            case let .quiet(streak) where streak + 1 < Self.shrinkTicks:
                state = .quiet(streak: streak + 1)
                return nil
            case .quiet, .readyToShrink:
                if usedBytes == 0 {
                    state = .active
                    return capacity
                }
                state = .readyToShrink(targetCapacity: capacity)
                return nil
            }
        }
    }
}
