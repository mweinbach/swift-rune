/// A recognizer competition for a single sequence of pointer contacts.
/// Register participating members before dispatching the first contact.
/// A resolved winner can continue receiving movement until the sequence ends.
public final class GestureArena {
    private final class Entry {
        let id: ArenaMemberId
        let priorityOverride: Int?
        var member: any ArenaMember
        var status = ArenaMemberStatus.pending

        init(_ id: ArenaMemberId, _ member: any ArenaMember, priority: Int?) {
            self.id = id
            self.member = member
            self.priorityOverride = priority
        }

        var priority: Int { priorityOverride ?? member.priority }
        var pending: Bool { status == .pending }
        var active: Bool { pending || status == .accepted }

        static func precedes(_ a: Entry, _ b: Entry) -> Bool {
            let p = a.priority, q = b.priority
            return p == q ? a.id.rawValue < b.id.rawValue : p > q
        }
    }

    private var entries: [Entry] = []
    private var simultaneous: Set<UInt64> = []
    private var holds: Set<ArenaMemberId> = []
    private var hadRejection = false
    private var scratch: [RecognizerOutput] = []
    private var rejected: [Entry] = []
    private var accepted: [Entry] = []

    public private(set) var state = ArenaState.open
    public private(set) var contacts = ContactTracker()
    public private(set) var winners: [ArenaMemberId] = []
    public var winner: ArenaMemberId? { winners.first }
    public var memberCount: Int { entries.count }

    internal var holdingMembers: [ArenaMemberId] {
        entries.compactMap { $0.pending && $0.member.wantsHold ? $0.id : nil }
    }
    public var isHeld: Bool {
        !holds.isEmpty || entries.contains { $0.pending && $0.member.wantsHold }
    }

    public var nextDeadline: Double? {
        var result: Double?
        for entry in entries where entry.active {
            if let due = entry.member.nextDeadline, due.isFinite, due < (result ?? .infinity) {
                result = due
            }
        }
        return result
    }

    public init() {}

    @discardableResult
    public func add(_ member: any ArenaMember) -> ArenaMemberId {
        addBoxed(member, priorityOverride: nil)
    }

    @discardableResult
    public func addWithPriority(_ member: any ArenaMember, _ priority: Int) -> ArenaMemberId {
        addBoxed(member, priorityOverride: priority)
    }

    @discardableResult
    public func addBoxed(_ member: any ArenaMember, priorityOverride: Int? = nil) -> ArenaMemberId {
        let id = ArenaMemberId(rawValue: UInt32(entries.count))
        entries.append(Entry(id, member, priority: priorityOverride))
        return id
    }

    private func pair(_ a: ArenaMemberId, _ b: ArenaMemberId) -> UInt64 {
        UInt64(min(a.rawValue, b.rawValue)) << 32 | UInt64(max(a.rawValue, b.rawValue))
    }

    public func allowSimultaneous(_ a: ArenaMemberId, _ b: ArenaMemberId) {
        if a != b { simultaneous.insert(pair(a, b)) }
    }

    public func areSimultaneous(_ a: ArenaMemberId, _ b: ArenaMemberId) -> Bool {
        a == b || simultaneous.contains(pair(a, b))
    }

    private func entry(_ id: ArenaMemberId) -> Entry? {
        guard let i = Int(exactly: id.rawValue), i < entries.count else { return nil }
        return entries[i]
    }

    public func memberStatus(_ id: ArenaMemberId) -> ArenaMemberStatus? { entry(id)?.status }

    @discardableResult
    public func hold(_ id: ArenaMemberId) -> Bool {
        guard memberStatus(id) == .pending else { return false }
        holds.insert(id)
        if state == .closed { state = .held }
        return true
    }

    private var readyToSweep: Bool {
        contacts.isEmpty && !isHeld && (state == .held || state == .closed)
    }

    @discardableResult
    public func release(_ id: ArenaMemberId) -> [ArenaOutput] {
        holds.remove(id)
        var out: [ArenaOutput] = []
        if !isHeld {
            promoteSoleSurvivor(&out)
            if readyToSweep { sweep(into: &out) }
        }
        return out
    }

    @discardableResult
    public func resolve(_ id: ArenaMemberId, _ decision: ArenaDecision) -> [ArenaOutput] {
        guard let entry = entry(id), entry.pending else { return [] }
        var out: [ArenaOutput] = []
        switch decision {
        case .pending: break
        case .reject:
            reject(entry, &out)
            promoteSoleSurvivor(&out)
            if readyToSweep { sweep(into: &out) }
        case .accept:
            compete(entry, &out)
            promoteSoleSurvivor(&out)
            refreshState()
        }
        return out
    }

    @discardableResult
    public func close() -> [ArenaOutput] {
        if state == .open { state = isHeld ? .held : .closed }
        var out: [ArenaOutput] = []
        promoteSoleSurvivor(&out)
        refreshState()
        return out
    }

    @discardableResult
    public func sweep() -> [ArenaOutput] {
        var out: [ArenaOutput] = []
        sweep(into: &out)
        return out
    }

    @discardableResult
    public func cancel() -> [ArenaOutput] {
        var out: [ArenaOutput] = []
        cancel(into: &out)
        return out
    }

    @discardableResult
    public func advanceClock(_ now: Double) -> [ArenaOutput] { dispatch(.tick(now: now)) }

    @discardableResult
    public func blur(_ now: Double) -> [ArenaOutput] { dispatch(.blur(now: now)) }

    @discardableResult
    public func dispatch(_ event: ArenaEvent) -> [ArenaOutput] {
        var out: [ArenaOutput] = []
        switch event {
        case .blur:
            cancel(into: &out)
        case .tick(let now):
            guard now.isFinite else { return [] }
            step(event, accepting: true, into: &out)
            if readyToSweep { sweep(into: &out) } else { refreshState() }
        case .pointer(var ev):
            guard ev.time.isFinite else { return [] }
            let valid = ev.pos.x.isFinite && ev.pos.y.isFinite
            switch ev.kind {
            case .down:
                guard valid else { return [] }
                contacts.down(ev.contactId, ev.pos, ev.time)
            case .move:
                guard contacts.moveTo(ev.contactId, ev.pos, ev.time) else { return [] }
            case .up:
                guard let removed = contacts.up(ev.contactId) else { return [] }
                if !valid { ev.pos = removed.pos }
            case .cancel:
                let removed = contacts.up(ev.contactId)
                if !valid { ev.pos = removed?.pos ?? .zero }
            }
            step(.pointer(ev), accepting: ev.kind != .cancel, into: &out)
            if ev.kind == .up && contacts.isEmpty {
                if isHeld { state = .held } else { sweep(into: &out) }
            } else if ev.kind == .cancel && contacts.isEmpty {
                cancel(into: &out)
            } else {
                refreshState()
            }
        }
        return out
    }

    /// Reuse the registrations, priorities and simultaneous pairs for a new gesture.
    public func reset() {
        for entry in entries {
            entry.status = .pending
            entry.member.reset()
        }
        holds.removeAll(keepingCapacity: true)
        winners.removeAll(keepingCapacity: true)
        contacts.clear()
        state = .open
        hadRejection = false
        scratch.removeAll(keepingCapacity: true)
        rejected.removeAll(keepingCapacity: true)
        accepted.removeAll(keepingCapacity: true)
    }

    public func clear() {
        entries.removeAll(keepingCapacity: true)
        simultaneous.removeAll(keepingCapacity: true)
        reset()
    }

    /// Stage decisions first. Every active recognizer sees the same contact set,
    /// including candidates whose peers rejected themselves on this sample.
    private func step(_ event: ArenaEvent, accepting: Bool, into out: inout [ArenaOutput]) {
        for entry in entries where entry.active {
            let decision = entry.member.onEvent(event, contacts: contacts, out: &scratch)
            publish(entry.id, &out)
            guard entry.pending else { continue }
            switch decision {
            case .reject: rejected.append(entry)
            case .accept where accepting: accepted.append(entry)
            case .accept, .pending: break
            }
        }
        for entry in rejected { reject(entry, &out) }
        rejected.removeAll(keepingCapacity: true)
        accepted.sort(by: Entry.precedes)
        for entry in accepted where entry.pending { compete(entry, &out) }
        accepted.removeAll(keepingCapacity: true)
        if accepting { promoteSoleSurvivor(&out) }
    }

    private func publish(_ id: ArenaMemberId, _ out: inout [ArenaOutput]) {
        for output in scratch { out.append(ArenaOutput(member: id, output: output)) }
        scratch.removeAll(keepingCapacity: true)
    }

    private func compete(_ entry: Entry, _ out: inout [ArenaOutput]) {
        guard winners.allSatisfy({ areSimultaneous($0, entry.id) }) else {
            reject(entry, &out)
            return
        }
        accept(entry, &out)
        for other in entries where other.pending && !areSimultaneous(entry.id, other.id) {
            reject(other, &out)
        }
    }

    private func accept(_ entry: Entry, _ out: inout [ArenaOutput]) {
        holds.remove(entry.id)
        guard entry.pending else { return }
        winners.append(entry.id)
        settle(entry, .accepted, &out)
    }

    private func reject(_ entry: Entry, _ out: inout [ArenaOutput]) {
        holds.remove(entry.id)
        guard entry.pending else { return }
        hadRejection = true
        settle(entry, .rejected, &out)
    }

    private func settle(_ entry: Entry, _ resolution: ArenaResolution, _ out: inout [ArenaOutput]) {
        switch resolution {
        case .accepted: entry.status = .accepted
        case .rejected: entry.status = .rejected
        case .cancelled: entry.status = .cancelled
        }
        entry.member.onResolve(resolution, out: &scratch)
        publish(entry.id, &out)
    }

    private func promoteSoleSurvivor(_ out: inout [ArenaOutput]) {
        guard winners.isEmpty, !isHeld,
              hadRejection || state == .closed || state == .held else { return }
        var sole: Entry?
        for entry in entries where entry.pending {
            if sole != nil { return }
            sole = entry
        }
        if let sole {
            accept(sole, &out)
            refreshState()
        }
    }

    private func sweep(into out: inout [ArenaOutput]) {
        if isHeld { state = .held; return }
        if !winners.isEmpty {
            for entry in entries where entry.pending { reject(entry, &out) }
            state = .resolved
            return
        }
        if let best = entries.lazy.filter({ $0.pending }).min(by: Entry.precedes) {
            compete(best, &out)
            if contacts.isEmpty {
                for entry in entries where entry.pending { reject(entry, &out) }
            }
        }
        refreshState()
    }

    private func cancel(into out: inout [ArenaOutput]) {
        contacts.clear()
        holds.removeAll(keepingCapacity: true)
        winners.removeAll(keepingCapacity: true)
        for entry in entries where entry.active { settle(entry, .cancelled, &out) }
        state = .resolved
    }

    private func refreshState() {
        if !entries.contains(where: { $0.pending }) { state = .resolved }
        else if contacts.isEmpty && isHeld { state = .held }
    }
}
