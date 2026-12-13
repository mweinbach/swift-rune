import Foundation

enum ResidencyEvent: Sendable {
    case headEvicted(scope: UInt64, sourceID: UInt64, generation: UInt64)
    case sourceDropped(sourceID: UInt64)
}
#if os(Windows) || os(Linux)
import Synchronization
#endif

/// The process coordinator owns only registrations. Pixel lifetimes are
/// weak and GPU storage belongs to the backend controls. No backend or
/// client code runs with the coordinator lock held.
final class ImageBudgetCoordinator: @unchecked Sendable {
    private struct Key: Hashable {
        var scope: UInt64
        let source: UInt64
    }

    private struct Page: Hashable {
        let atlas: UInt64
        let page: UInt64
    }

    private final class Source {
        weak var pixels: Pixels?
        init(_ pixels: Pixels) { self.pixels = pixels }
    }

    private final class Head {
        var generation: UInt64
        var allocID: UInt64 = 0
        var bytes: UInt64
        var touched: UInt64
        var state = HeadState.resident
        var source: Source?
        var drawn: Set<UInt64> = []
        var pinned: Set<UInt64> = []
        var shown: Set<UInt64> = []
        var control: (any GpuHeadControl)?
        var purgeable: Bool
        var purged = false

        init(_ registration: HeadRegistration, clock: UInt64, purgeable: Bool) {
            generation = registration.generation
            bytes = registration.bytes
            touched = clock
            source = registration.live.map(Source.init)
            control = registration.control
            self.purgeable = purgeable
        }

        var protected: Bool { !drawn.isEmpty || !pinned.isEmpty }
        var offscreen: Bool { !protected && shown.isEmpty }

        func hide(_ atlas: UInt64) {
            drawn.remove(atlas)
            pinned.remove(atlas)
            shown.remove(atlas)
        }
    }

    private enum Action {
        case release(any GpuHeadControl)
        case makeVolatile(Key, UInt64, any GpuHeadControl)
        // Keep replaced references alive through unlock even when the
        // renderer will reclaim the texture via its ordinary frame sweep.
        case detach(any GpuHeadControl)
    }

    #if DEBUG
    let uploaders = ImageUploaders()
    #endif
    private let lock = NSLock()
    private var budget: GpuBudget?
    private var clock: UInt64 = 0
    private var heads: [Key: Head] = [:]
    private var tails: [Page: UInt64] = [:]
    private var unmanaged: [Page: UInt64] = [:]
    private var deviceTails: [Page: UInt64] = [:]
    private var nextAllocID: UInt64 = 0
    private var resident = Queue()
    private var volatile = Queue()
    private var residentByScope: [UInt64: UInt64] = [:]
    private var bySource: [UInt64: Set<Key>] = [:]
    private var dead: Set<Key> = []
    private var drawn: [UInt64: Set<Key>] = [:]
    private var pinned: [UInt64: Set<Key>] = [:]
    private var shown: [UInt64: Set<Key>] = [:]
    private var events: [ResidencyEvent] = []
    private var sequence: UInt64 = 0
    private static let capacity = 16_384
    private var simulatePurgeable = false
    private var nextID: UInt64 = 0

    #if os(Windows) || os(Linux)
    private let activeFlag = Atomic<Bool>(false)
    var active: Bool { activeFlag.load(ordering: .acquiring) }
    #else
    var active: Bool { lock.withLock { budget != nil } }
    #endif

    func nextAtlasID() -> UInt64 {
        lock.withLock {
            nextID = max(1, ImageResidency.atlasScope(nextID &+ 1))
            return nextID
        }
    }

    private func tick() -> UInt64 {
        if clock < .max { clock += 1 }
        return clock
    }

    private static func add(_ a: UInt64, _ b: UInt64) -> UInt64 {
        let (value, overflow) = a.addingReportingOverflow(b)
        return overflow ? .max : value
    }

    private func totals() -> GpuStats {
        var result = GpuStats()
        result.textures = tails.count + deviceTails.count + heads.count
        result.tailBytes = deviceTails.values.reduce(tails.values.reduce(0, Self.add), Self.add)
        result.unmanagedBytes = unmanaged.values.reduce(0, Self.add)
        result.residentBytes = resident.bytes
        result.volatileBytes = volatile.bytes
        return result
    }

    func devicePage(device: UInt64, pageID: UInt64, bytes: UInt64?) {
        lock.withLock {
            deviceTails[Page(atlas: device, page: pageID)] = bytes
        }
    }

    func evictTails(device: UInt64) {
        lock.withLock {
            for key in deviceTails.keys where key.atlas == device { deviceTails.removeValue(forKey: key) }
        }
    }

    var gpuBudget: GpuBudget? { lock.withLock { budget } }
    var stats: GpuStats { lock.withLock { totals() } }

    /// A backend callback can read stats or replace the texture. Re-check
    /// identity and generation after returning from a purgeability change.
    private func update<T>(_ operation: (inout [Action]) -> T) -> T {
        var actions: [Action] = []
        let value = lock.withLock { operation(&actions) }
        for action in actions {
            switch action {
            case .detach: break
            case .release(let control): control.release()
            case let .makeVolatile(key, generation, control):
                guard !control.setVolatile() else { continue }
                let removed = lock.withLock {
                    guard let head = heads[key], head.generation == generation, head.state == .volatile,
                          head.control === control else { return false }
                    _ = remove(key, evicted: true)
                    return true
                }
                if removed { control.release() }
            }
        }
        return value
    }

    // One indexed min-heap per state. Repeatedly touching a hot source never
    // leaves duplicate keys behind, even when thousands of other heads are cold.
    private struct Queue {
        private struct Entry {
            let key: Key
            let time: UInt64
            let bytes: UInt64

            func precedes(_ other: Entry) -> Bool {
                (time, key.source, key.scope) < (other.time, other.key.source, other.key.scope)
            }
        }
        private var entries = [Entry]()
        private var position = [Key: Int]()
        private(set) var bytes: UInt64 = 0
        var first: Key? { entries.first?.key }

        private mutating func repair(_ index: Int) {
            let moving = entries[index]
            var i = index
            while i > 0 {
                let parent = (i - 1) / 2
                guard moving.precedes(entries[parent]) else { break }
                entries[i] = entries[parent]
                position[entries[i].key] = i
                i = parent
            }
            if i == index {
                while i < entries.count / 2 {
                    var child = 2 * i + 1
                    if child + 1 < entries.count, entries[child + 1].precedes(entries[child]) { child += 1 }
                    guard entries[child].precedes(moving) else { break }
                    entries[i] = entries[child]
                    position[entries[i].key] = i
                    i = child
                }
            }
            entries[i] = moving
            position[moving.key] = i
        }

        mutating func insert(_ key: Key, _ head: Head) {
            precondition(position[key] == nil)
            bytes = ImageBudgetCoordinator.add(bytes, head.bytes)
            entries.append(Entry(key: key, time: head.touched, bytes: head.bytes))
            repair(entries.count - 1)
        }

        mutating func touch(_ key: Key, _ head: Head) {
            guard let i = position[key] else { return }
            entries[i] = Entry(key: key, time: head.touched, bytes: head.bytes)
            repair(i)
        }

        mutating func remove(_ key: Key) {
            guard let i = position.removeValue(forKey: key) else { return }
            let size = entries[i].bytes
            let end = entries.removeLast()
            if i < entries.count {
                entries[i] = end
                repair(i)
            }
            bytes = bytes == .max
                ? entries.reduce(0) { ImageBudgetCoordinator.add($0, $1.bytes) }
                : bytes - size
        }
    }

    private func allocationID() -> UInt64 {
        nextAllocID = max(1, nextAllocID &+ 1)
        return nextAllocID
    }

    private func clearHeads() {
        heads.removeAll()
        resident = Queue()
        volatile = Queue()
        residentByScope.removeAll()
        bySource.removeAll()
        dead.removeAll()
        drawn.removeAll()
        pinned.removeAll()
        shown.removeAll()
    }

    private func index(_ key: Key, _ head: Head) {
        if head.state == .volatile {
            volatile.insert(key, head)
        } else {
            resident.insert(key, head)
            residentByScope[key.scope] = Self.add(residentByScope[key.scope] ?? 0, head.bytes)
        }
    }

    private func unindex(_ key: Key, _ head: Head) {
        if head.state == .volatile {
            volatile.remove(key)
        } else {
            resident.remove(key)
            let value = residentByScope[key.scope] ?? 0
            if value == .max {
                var sum: UInt64 = 0
                for (other, entry) in heads where other.scope == key.scope && other != key && entry.state == .resident {
                    sum = Self.add(sum, entry.bytes)
                }
                residentByScope[key.scope] = sum
            } else {
                residentByScope[key.scope] = value <= head.bytes ? nil : value - head.bytes
            }
        }
    }

    private func retouch(_ key: Key, _ head: Head, _ clock: UInt64) {
        head.touched = clock
        if head.state == .resident { resident.touch(key, head) }
        else { volatile.touch(key, head) }
    }

    private func noteDrawn(_ key: Key, _ head: Head, _ atlas: UInt64) {
        if head.drawn.insert(atlas).inserted { drawn[atlas, default: []].insert(key) }
    }

    private func record(_ event: ResidencyEvent) {
        let index = Int(sequence % UInt64(Self.capacity))
        if events.count < Self.capacity { events.append(event) }
        else { events[index] = event }
        sequence &+= 1
    }

    var cursor: UInt64 { lock.withLock { sequence } }

    /// Returns nil when the consumer has missed an entire journal. Only
    /// that case requires the consumer to recheck every tracked source.
    func changes(since cursor: inout UInt64, scope: UInt64) -> [ResidencyEvent]? {
        lock.withLock {
            defer { cursor = sequence }
            guard cursor <= sequence, sequence - cursor <= UInt64(events.count) else { return nil }
            var output: [ResidencyEvent] = []
            for seq in cursor..<sequence {
                let event = events[Int(seq % UInt64(Self.capacity))]
                if case .headEvicted(let affected, _, _) = event, scope != affected { continue }
                output.append(event)
            }
            return output
        }
    }

    func sourceDropped(_ sourceID: UInt64) {
        guard active else { return }
        update { actions in
            guard budget != nil else { return }
            for key in bySource[sourceID] ?? [] {
                guard let head = heads[key] else { continue }
                if head.protected { dead.insert(key) }
                else { drop(key, &actions, evicted: false) }
            }
            record(.sourceDropped(sourceID: sourceID))
        }
    }

    private func remove(_ key: Key, evicted: Bool) -> Head? {
        guard let head = heads.removeValue(forKey: key) else { return nil }
        unindex(key, head)
        bySource[key.source]?.remove(key)
        if bySource[key.source]?.isEmpty == true { bySource.removeValue(forKey: key.source) }
        for id in head.drawn { drawn[id]?.remove(key) }
        for id in head.shown { shown[id]?.remove(key) }
        for id in head.pinned { pinned[id]?.remove(key) }
        dead.remove(key)
        if evicted { record(.headEvicted(scope: key.scope, sourceID: key.source, generation: head.generation)) }
        return head
    }

    private func drop(_ key: Key, _ actions: inout [Action], evicted: Bool = true) {
        if let control = remove(key, evicted: evicted)?.control { actions.append(.release(control)) }
    }

    private func reap(_ actions: inout [Action]) {
        for key in dead where heads[key]?.protected != true { drop(key, &actions) }
    }

    private func demote(_ key: Key, _ actions: inout [Action]) {
        guard let head = heads[key], head.state == .resident else { return }
        guard head.purgeable, let budget, budget.volatile > 0 else {
            drop(key, &actions)
            return
        }
        unindex(key, head)
        head.state = .volatile
        index(key, head)
        if let control = head.control { actions.append(.makeVolatile(key, head.generation, control)) }
    }

    @discardableResult
    private func enforce(_ actions: inout [Action], protecting protected: Key? = nil) -> UInt64 {
        guard let budget else { return 0 }
        reap(&actions)
        var held = [(Key, Head)]()
        var heldBytes: UInt64 = 0
        while Self.add(resident.bytes, heldBytes) > budget.resident,
              let key = resident.first, let head = heads[key] {
            if key == protected || head.protected {
                held.append((key, head))
                heldBytes = Self.add(heldBytes, head.bytes)
                resident.remove(key)
            } else {
                demote(key, &actions)
            }
        }
        for (key, head) in held { resident.insert(key, head) }
        while volatile.bytes > budget.volatile, let key = volatile.first {
            drop(key, &actions)
        }
        // Tails are accounted separately. They survive a zero head budget.
        return 0
    }

    func setBudget(_ value: GpuBudget?) {
        update { actions in
            budget = value
            #if os(Windows) || os(Linux)
            activeFlag.store(value != nil, ordering: .releasing)
            #endif
            if value != nil {
                enforce(&actions)
            } else {
                for head in heads.values {
                    if let control = head.control { actions.append(.detach(control)) }
                }
                clearHeads()
                tails.removeAll()
            }
        }
    }

    func register(_ registration: HeadRegistration) -> UInt64 {
        guard active else { return 0 }
        let key = Key(scope: registration.scope, source: registration.sourceID)
        return update { actions in
            guard budget != nil else { return 0 }
            let purgeable = registration.supportsPurgeable || (registration.control == nil && simulatePurgeable)
            let touch = tick()
            let head: Head
            if let existing = heads[key] {
                head = existing
                unindex(key, head)
                let replaced = head.generation != registration.generation
                if replaced || registration.control != nil {
                    head.allocID = allocationID()
                    if let old = head.control, old !== registration.control {
                        actions.append(.release(old))
                    }
                    head.control = registration.control
                    head.purgeable = purgeable
                }
                head.generation = registration.generation
                head.bytes = registration.bytes
                head.touched = touch
                head.state = .resident
                if replaced || registration.live != nil { head.source = registration.live.map(Source.init) }
                head.purged = false
            } else {
                head = Head(registration, clock: touch, purgeable: purgeable)
                head.allocID = allocationID()
                heads[key] = head
                bySource[key.source, default: []].insert(key)
            }
            index(key, head)
            if let atlas = registration.atlasID { noteDrawn(key, head, atlas) }
            enforce(&actions, protecting: registration.atlasID == nil ? nil : key)
            return head.allocID
        }
    }

    func attach(
        scope: UInt64, sourceID: UInt64, generation: UInt64, bytes: UInt64,
        control: any GpuHeadControl, supportsPurgeable: Bool
    ) {
        guard active else { return }
        update { actions in
            let key = Key(scope: scope, source: sourceID)
            guard let head = heads[key], head.generation == generation else { return }
            if let old = head.control, old !== control { actions.append(.release(old)) }
            unindex(key, head)
            head.control = control
            head.bytes = bytes
            index(key, head)
            head.purgeable = supportsPurgeable
        }
    }

    func allocation(scope: UInt64, sourceID: UInt64, generation: UInt64) -> UInt64 {
        lock.withLock {
            guard let head = heads[Key(scope: scope, source: sourceID)], head.generation == generation else { return 0 }
            return head.allocID
        }
    }

    func state(scope: UInt64, sourceID: UInt64, generation: UInt64, allocID: UInt64 = 0) -> HeadState? {
        guard active else { return nil }
        return lock.withLock {
            guard let head = heads[Key(scope: scope, source: sourceID)], head.generation == generation else { return nil }
            guard allocID == 0 || head.allocID == allocID else { return nil }
            return head.state
        }
    }

    func touch(scope: UInt64, sourceID: UInt64, generation: UInt64, atlasID: UInt64?) -> HeadLookup {
        guard active else { return .missing }
        let key = Key(scope: scope, source: sourceID)
        let result = lock.withLock { () -> (HeadLookup?, (any GpuHeadControl)?) in
            guard let head = heads[key], head.generation == generation else { return (.missing, nil) }
            if head.state == .resident {
                retouch(key, head, tick())
                if let atlasID { noteDrawn(key, head, atlasID) }
                return (.resident, nil)
            }
            if head.purged && head.control == nil {
                _ = remove(key, evicted: true)
                return (.purged, nil)
            }
            return (nil, head.control)
        }
        if let immediate = result.0 { return immediate }
        let intact = result.1?.makeNonVolatile() ?? true
        return update { actions in
            guard let head = heads[key], head.generation == generation,
                  head.control === result.1 else { return .missing }
            if !intact {
                drop(key, &actions)
                return .purged
            }
            unindex(key, head)
            head.state = .resident
            head.touched = tick()
            index(key, head)
            if let atlasID { noteDrawn(key, head, atlasID) }
            enforce(&actions, protecting: atlasID == nil ? nil : key)
            return .resident
        }
    }

    func warm(_ sourceID: UInt64) {
        guard active else { return }
        let targets = lock.withLock { () -> [(UInt64, UInt64)] in
            let clock = tick()
            var targets = [(UInt64, UInt64)]()
            for key in bySource[sourceID] ?? [] {
                guard let head = heads[key] else { continue }
                retouch(key, head, clock)
                if head.state == .volatile { targets.append((key.scope, head.generation)) }
            }
            return targets
        }
        for (scope, generation) in targets {
            _ = touch(scope: scope, sourceID: sourceID, generation: generation, atlasID: nil)
        }
    }

    func finish(atlasID: UInt64, deferUnpinUntilSubmit: Bool) -> EndFrameBudgetPlan {
        guard active else { return .init() }
        return update { actions in
            unpin(atlasID)
            let excess = enforce(&actions)
            for key in shown.removeValue(forKey: atlasID) ?? [] { heads[key]?.shown.remove(atlasID) }
            let next = drawn.removeValue(forKey: atlasID) ?? []
            for key in next {
                guard let head = heads[key], head.drawn.remove(atlasID) != nil else { continue }
                head.shown.insert(atlasID)
                if deferUnpinUntilSubmit { head.pinned.insert(atlasID) }
            }
            if !next.isEmpty {
                shown[atlasID] = next
                if deferUnpinUntilSubmit { pinned[atlasID] = next }
            }
            return EndFrameBudgetPlan(excessTailBytes: excess)
        }
    }

    private func unpin(_ id: UInt64) {
        for key in pinned.removeValue(forKey: id) ?? [] { heads[key]?.pinned.remove(id) }
    }

    private func forget(_ id: UInt64) {
        unpin(id)
        for key in shown.removeValue(forKey: id) ?? [] { heads[key]?.shown.remove(id) }
        for key in drawn.removeValue(forKey: id) ?? [] { heads[key]?.drawn.remove(id) }
    }

    func pin(_ id: UInt64, enabled: Bool) {
        guard active else { return }
        lock.withLock {
            unpin(id)
            if enabled, let keys = shown[id] {
                pinned[id] = keys
                for key in keys { heads[key]?.pinned.insert(id) }
            }
        }
    }

    func rest(atlasID: UInt64, scope: UInt64, unseen: Bool, critical: Bool) {
        guard active else { return }
        update { actions in
            guard budget != nil else { return }
            if !critical { reap(&actions) }
            if unseen { forget(atlasID) }
            let keys = heads.compactMap { key, head -> Key? in
                if critical && head.state == .volatile { return key }
                guard head.state == .resident, head.offscreen, key.scope == scope else { return nil }
                return key
            }
            for key in keys {
                if critical { drop(key, &actions) }
                else { demote(key, &actions) }
            }
            if !critical { enforce(&actions) }
        }
    }

    func evict(scope: UInt64) {
        update { actions in
            let keys = heads.keys.filter { $0.scope == scope }
            for key in keys { drop(key, &actions) }
        }
    }

    func migrate(oldScope: UInt64, newScope: UInt64) {
        guard oldScope != newScope, active else { return }
        update { actions in
            let keys = heads.keys.filter { $0.scope == oldScope }
            for old in keys {
                let wasDead = dead.contains(old)
                guard let record = remove(old, evicted: false) else { continue }
                let new = Key(scope: newScope, source: old.source)
                if let current = heads[new] {
                    retouch(new, current, max(current.touched, record.touched))
                    current.drawn.formUnion(record.drawn)
                    current.pinned.formUnion(record.pinned)
                    current.shown.formUnion(record.shown)
                    if current.control == nil && current.generation == record.generation {
                        current.control = record.control
                        current.purgeable = record.purgeable
                    } else if let handle = record.control, current.control !== handle {
                        actions.append(.release(handle))
                    }
                } else {
                    heads[new] = record
                    bySource[new.source, default: []].insert(new)
                    index(new, record)
                }
                if wasDead { dead.insert(new) }
                for id in record.drawn { drawn[id, default: []].insert(new) }
                for id in record.pinned { pinned[id, default: []].insert(new) }
                for id in record.shown { shown[id, default: []].insert(new) }
            }
            enforce(&actions)
        }
    }

    func unregister(atlasID: UInt64, scope: UInt64, evictScopeOffscreen: Bool) {
        update { actions in
            removePages(atlasID)
            forget(atlasID)
            let local = ImageResidency.atlasScope(atlasID)
            let keys = heads.compactMap { key, record -> Key? in
                let offscreen = evictScopeOffscreen && key.scope == scope && record.offscreen
                return key.scope == local || offscreen ? key : nil
            }
            for key in keys { drop(key, &actions) }
        }
    }

    private func removePages(_ atlas: UInt64) {
        for key in tails.keys where key.atlas == atlas { tails.removeValue(forKey: key) }
        for key in unmanaged.keys where key.atlas == atlas { unmanaged.removeValue(forKey: key) }
    }

    func syncPages(atlasID: UInt64, tails next: [(UInt64, UInt64)], unmanaged others: [(UInt64, UInt64)]) {
        lock.withLock {
            removePages(atlasID)
            for (id, bytes) in next { tails[Page(atlas: atlasID, page: id)] = bytes }
            for (id, bytes) in others { unmanaged[Page(atlas: atlasID, page: id)] = bytes }
        }
    }

    func residentBytes(atlasID: UInt64, scope: UInt64) -> UInt64 {
        lock.withLock { residentByScope[scope] ?? 0 }
    }

    func setMockPurgeableForTest(_ value: Bool) { lock.withLock { simulatePurgeable = value } }

    func purgeAllVolatileForTest() -> Int {
        let controls = lock.withLock { () -> [(any GpuHeadControl)?] in
            var result: [(any GpuHeadControl)?] = []
            for head in heads.values where head.state == .volatile {
                if head.control == nil { head.purged = true }
                result.append(head.control)
            }
            return result
        }
        return controls.reduce(0) { $0 + (($1?.purgeEmptyForTest() ?? true) ? 1 : 0) }
    }

    func headStateForTest(_ sourceID: UInt64) -> HeadState? {
        lock.withLock { heads.first(where: { $0.key.source == sourceID })?.value.state }
    }

    func resetForTest() {
        update { actions in
            budget = nil
            #if os(Windows) || os(Linux)
            activeFlag.store(false, ordering: .releasing)
            #endif
            clock = 0
            simulatePurgeable = false
            tails.removeAll()
            unmanaged.removeAll()
            deviceTails.removeAll()
            for key in heads.keys { drop(key, &actions) }
            clearHeads()
            sequence = 0
            events.removeAll()
        }
    }
}
