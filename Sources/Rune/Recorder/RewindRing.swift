// crates/rune/src/rewind/tape/ring.rs

/// The live tape uses compact frame marks. Its public view still presents the
/// original sequential index, seconds and length of the decoded UInt32 stream.
struct RewindPackedMark: Sendable, Equatable {
    var deltaUS: UInt32
    var byteCount: UInt32
}

/// A circular array with no optional discriminator on each mark. Vacated
/// slots are replaced immediately so retired chunks release their backing.
struct RewindDeque<Element: Sendable>: Sendable {
    private var storage: [Element] = []
    private var start = 0
    private(set) var count = 0

    var capacity: Int { storage.capacity }
    var isEmpty: Bool { count == 0 }
    var heapBytes: Int { storage.capacity * MemoryLayout<Element>.stride }

    @inline(__always)
    private func slot(_ i: Int) -> Int {
        let index = start + i
        return index < storage.count ? index : index - storage.count
    }

    subscript(index: Int) -> Element {
        _read {
            precondition(index >= 0 && index < count)
            yield storage[slot(index)]
        }
        _modify {
            precondition(index >= 0 && index < count)
            let position = slot(index)
            yield &storage[position]
        }
    }

    mutating func append(_ element: Element) {
        if count < storage.count {
            let position = slot(count)
            storage[position] = element
        } else {
            if start != 0 { rebuild(capacity: max(4, count * 2)) }
            storage.append(element)
        }
        count += 1
    }

    mutating func popFirst(replacingWith empty: Element) {
        precondition(count > 0)
        storage[start] = empty
        count -= 1
        start = count == 0 || start + 1 == storage.count ? 0 : start + 1
    }

    mutating func popLast(replacingWith empty: Element) {
        precondition(count > 0)
        count -= 1
        let position = slot(count)
        storage[position] = empty
        if count == 0 { start = 0 }
    }

    private mutating func rebuild(capacity: Int) {
        var live: [Element] = []
        live.reserveCapacity(capacity)
        for i in 0..<count { live.append(self[i]) }
        storage = live
        start = 0
    }

    mutating func trimForBudget(minimum: Int) {
        let floor = max(count, minimum)
        if capacity > floor * 2 { rebuild(capacity: floor) }
    }

    mutating func trim(minimum: Int = 0, exact: Bool = false) {
        let trigger = exact ? count : max(minimum, count + count / 2)
        if capacity > trigger {
            rebuild(capacity: exact ? count : max(minimum, count + count / 4))
        }
    }
}

/// Round elapsed time from the common anchor instead of rounding successive
/// frame intervals. This avoids accumulating drift at 60 Hz and 120 Hz.
struct RewindFrameClock: Sendable {
    private struct Anchor: Sendable {
        let sequence: UInt64
        let time: Double
    }

    private var anchors = RewindDeque<Anchor>()
    private(set) var baseTime: Double = 0
    private var lastAnchor: Double = 0
    private var elapsedUS: UInt64 = 0
    private var frontSequence: UInt64 = 0
    private var nextSequence: UInt64 = 0

    var anchorCount: Int { anchors.count }
    var bytes: Int { anchors.count * MemoryLayout<Anchor>.stride }
    var heapBytes: Int { anchors.heapBytes }
    var lastTime: Double { lastAnchor + Double(elapsedUS) / 1_000_000 }

    func sanitized(_ t: Double, empty: Bool) -> Double {
        t.isFinite ? t : (empty ? 0 : lastTime)
    }

    mutating func push(_ time: Double, empty: Bool) -> UInt32 {
        let t = sanitized(time, empty: empty)
        let sequence = nextSequence
        nextSequence &+= 1
        if empty {
            baseTime = t
            frontSequence = sequence
            lastAnchor = t
            elapsedUS = 0
            anchors = RewindDeque()
            return 0
        }
        let delta = ((t - lastAnchor) * 1_000_000).rounded() - Double(elapsedUS)
        if !delta.isFinite || delta > Double(UInt32.max) {
            anchors.append(Anchor(sequence: sequence, time: t))
            lastAnchor = t
            elapsedUS = 0
            return 0
        }
        guard delta > 0 else { return 0 }
        let step = UInt32(delta)
        elapsedUS = min(UInt64.max - UInt64(step), elapsedUS) + UInt64(step)
        return step
    }

    mutating func popFront(next: inout RewindPackedMark) {
        frontSequence &+= 1
        let step = UInt64(next.deltaUS)
        next.deltaUS = 0
        if !anchors.isEmpty && anchors[0].sequence == frontSequence {
            let anchor = anchors[0]
            anchors.popFirst(replacingWith: anchor)
            baseTime = anchor.time
        } else {
            baseTime += Double(step) / 1_000_000
            if anchors.isEmpty {
                lastAnchor = baseTime
                elapsedUS -= min(elapsedUS, step)
            }
        }
    }

    func forEachTime(in frames: RewindDeque<RewindPackedMark>, _ body: (Int, Double) -> Void) {
        var index = 0, start = baseTime
        var elapsed: UInt64 = 0
        for k in 0..<frames.count {
            if index < anchors.count && anchors[index].sequence == frontSequence &+ UInt64(k) {
                start = anchors[index].time
                elapsed = 0
                index += 1
            } else {
                elapsed += UInt64(frames[k].deltaUS)
            }
            body(k, start + Double(elapsed) / 1_000_000)
        }
    }

    mutating func trim(exact: Bool) { anchors.trim(exact: exact) }
    mutating func trimForBudget() { anchors.trimForBudget(minimum: 4) }
}
