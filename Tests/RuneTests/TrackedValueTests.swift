import Foundation
import Testing
@testable import Rune

@Suite("Tracked identities and observable value operations")
struct TrackedValueTests {
    @Test func logicalIDsCrossUInt32WithoutTouchingGlobalState() throws {
        let boundary = UInt64(UInt32.max)
        var counter = TrackedIDCounter(next: boundary - 1)
        let ids = try (0..<4).map { _ in
            let id = counter.allocate()
            return try #require(id)
        }
        #expect(ids == [boundary - 1, boundary, boundary + 1, boundary + 2])
        #expect(counter.next == boundary + 3)

        var exhausted = TrackedIDCounter(next: UInt64.max - 1)
        let last = exhausted.allocate()
        let pastEnd = exhausted.allocate()
        #expect(last == UInt64.max - 1)
        #expect(pastEnd == nil)
        #expect(exhausted.next == UInt64.max)
        let wrapped = TrackedIDGenerator.nextVersion(after: UInt64.max >> 1)
        #expect(wrapped == 0)
        #expect(TrackedIDGenerator.nextVersion(after: wrapped) == 1)

        // Full-width identities must remain distinct even with identical low bits.
        let low: UInt64 = 1
        let high = ids[3]
        var frame = OrderedTrackedFrame()
        frame.record(low, 3)
        frame.record(high, 4)
        frame.record(low, 5)
        #expect(frame.entries.map(\.id) == [low, high])
        #expect(frame.entries.map(\.version) == [5, 4])
        let (_, replay) = trackedReads { TrackedReads(entries: frame.entries).read() }
        #expect(replay.count == 2)
        #expect(replay.memoReads.last == .tracked(cellId: high, version: .max))
        try TrackedRecorder.enterSelector(low, name: "first")
        defer { TrackedRecorder.leaveSelector() }
        try TrackedRecorder.enterSelector(high, name: "second")
        defer { TrackedRecorder.leaveSelector() }
        #expect(throws: SelectorError.cycle(["first", "second", "first"])) {
            try TrackedRecorder.enterSelector(low, name: "first")
        }
    }

    @Test func validationNeverTruncatesLogicalIDs() {
        let source = Tracked(17)
        let id: UInt64 = source.id
        #expect(source.token().id == id)
        let high = id ^ (1 << 63)
        #expect(!trackedAllHold([(high, source.version)]))
        #expect(!Tracked<Int>.allHold([(high, source.version)]))
        #expect(trackedAllHold([]))
        #expect(MemoRead.tracked(cellId: high, version: 0) != .tracked(cellId: id, version: 0))
        if let oldID = UInt32(exactly: id) {
            let legacy: [(UInt32, UInt64)] = [(oldID, source.version)]
            #expect(MemoRead.tracked(cellId: oldID, version: 0) == .tracked(cellId: id, version: 0))
            #expect(Tracked<Int>.allHold(legacy))
            #expect(TrackedReads(entries: legacy).allHold())
            #expect(trackedAllHold(legacy))
            source.touch()
            #expect(!trackedAllHold(legacy))
        }
    }

    @Test func deferredRowsCheckFullIDsInTheOverflowBuffer() {
        let sources = (0...8).map { Tracked($0) }
        let row = sources[8]
        let group = DeferredMemoReads()
        group.insert(MemoReadSet(immediate: [.tracked(cellId: row.id, version: row.version)]), at: 0)
        let immediate = sources.dropLast().map { MemoRead.tracked(cellId: $0.id, version: $0.version) }
        let owner = MemoReadSet(immediate: immediate, deferred: [group])
        let geometry = MemoGeometry()
        let alias = row.id ^ (1 << 32)
        #expect(owner.holds(against: nil))
        #expect(owner.observes(row.id))
        #expect(!owner.observes(alias))
        #expect(owner.checkInline(geometry, epoch: TrackedIDGenerator.epoch) == .holds)
        group.insert(MemoReadSet(immediate: [.tracked(cellId: alias, version: row.version)]), at: 0)
        #expect(!owner.holds(against: nil))
        #expect(!owner.observes(row.id))
        #expect(owner.observes(alias))
        #expect(owner.checkInline(geometry, epoch: TrackedIDGenerator.epoch) == .missed)
        withExtendedLifetime(sources) {}
    }

    @Test func inPlaceEditsAreWritesWithoutGetterSubscriptions() {
        let scalar = Tracked(0)
        let list = Tracked([1, 2])
        let (_, before) = trackedReads { (scalar.value, list.value) }
        let (_, during) = trackedReads {
            scalar.value += 1
            list.value.append(3)
        }
        #expect(during.isEmpty)
        #expect(before.changed())
        #expect(scalar.untracked == 1)
        #expect(list.untracked == [1, 2, 3])
        #expect(scalar.version == 1)
        #expect(list.version == 1)
    }

    @Test func droppingAndReplacingACellDuringRecordingKeepsDistinctEdges() {
        var first: Tracked<Int>? = Tracked(10)
        let old = first!.token()
        let (second, both) = trackedReads {
            old.record()
            first = nil
            let replacement = Tracked(10)
            replacement.token().record()
            return replacement
        }
        #expect(second.id > old.id)
        #expect(second.version == 0)
        #expect(both.count == 2)
        #expect(both.changed())
        #expect(both.checkInline(TrackedIDGenerator.epoch) == .missed)
        #expect(old.version == .max)
        let (_, stale) = trackedReads { old.record() }
        let (_, current) = trackedReads { second.token().record() }
        #expect(stale.changed())
        #expect(!current.changed())
        second.touch()
        #expect(current.changed())
        #expect(old.version == .max)
    }

    @MainActor
    @Test func writesOnAnotherThreadInvalidateTokensAndSelectors() async {
        let source = Tracked(1)
        let token = source.token()
        let (_, reads) = trackedReads { token.record() }
        let cache = RuneSelector.computed { source == 1 }
        #expect(cache.read())
        let changed = await Task.detached { source.set(2) }.value
        #expect(changed)
        #expect(token.version == 1)
        #expect(reads.changed())
        #expect(!cache.read())
        let (_, updated) = trackedReads { source.value }
        let equalWrite = await Task.detached { source.set(2) }.value
        #expect(!equalWrite)
        #expect(!updated.changed())
        #expect(!cache.read())
        #expect(cache.evaluations == 2)
    }

    @Test func equalityTracksBothOperandsEvenWhenUnequal() {
        let a = Tracked(1)
        let b = Tracked(1)
        let unrelated = Tracked(99)
        let (same, first) = trackedReads { a == b }
        #expect(same)
        #expect(first.count == 2)
        unrelated.value = 100
        #expect(!first.changed())
        a.value = 2
        #expect(first.changed())

        let (again, second) = trackedReads { a == b }
        #expect(!again)
        b.value = 2
        #expect(second.changed())
        let (different, third) = trackedReads { a != b }
        #expect(!different)
        #expect(third.count == 2)
        let (_, scalar) = trackedReads { a == 2 && 1 != a }
        #expect(scalar.count == 1)
        b.value = 3
        #expect(third.changed())
        #expect(!scalar.changed())
        a.value = 3
        #expect(scalar.changed())
        let (_, selfReads) = trackedReads { a == a }
        #expect(selfReads.count == 1)
    }

    @Test func selectorInvalidatesForEitherOperandAndClonesHaveIndependentIDs() {
        let a = Tracked(1)
        let b = Tracked(1)
        let equal = RuneSelector.computed { a == b }
        #expect(equal.read())
        a.value = 2
        #expect(!equal.read())
        b.value = 2
        #expect(equal.read())
        #expect(equal.evaluations == 3)

        let cache = RuneSelector<Tracked<Int>>()
        let first = cache.get { a.clone() }
        first.value = 40
        #expect(cache.get { a.clone() } === first)
        a.value = 3
        let second = cache.get { a.clone() }
        #expect(first.id != second.id)
        #expect(second.untracked == 3)
        #expect(second.version == 0)
    }

    @Test func plainEncodingObservesEveryPayloadAndDecodingMakesFreshCells() throws {
        let label = Tracked("alpha")
        let unrelated = Tracked(0)
        let (json, reads) = try trackedReads { try JSONEncoder().encode(label) }
        #expect(String(decoding: json, as: UTF8.self) == "\"alpha\"")
        unrelated.value = 1
        #expect(!reads.changed())
        label.value = "beta"
        #expect(reads.changed())

        let a = Tracked(3)
        let b = Tracked(4)
        let (pair, pairReads) = try trackedReads { try JSONEncoder().encode([a, b]) }
        #expect(String(decoding: pair, as: UTF8.self) == "[3,4]")
        #expect(pairReads.count == 2)
        #expect(!pairReads.changed())
        let (decoded, decoding) = try trackedReads { try JSONDecoder().decode([Tracked<Int>].self, from: pair) }
        #expect(decoding.isEmpty)
        #expect(decoded == [a, b])
        #expect(decoded[0].id != a.id && decoded[1].id != b.id)
        #expect(decoded[0].version == 0)
        decoded[0].value = 0
        #expect(!pairReads.changed())
        b.value = 5
        #expect(pairReads.changed())
    }

    @Test func serializationInvalidatesASelectorAndHonorsCodingStrategies() throws {
        let count = Tracked(7)
        let cache = RuneSelector<Data>()
        func encoded() throws -> Data {
            try cache.checkedGet(0) { try JSONEncoder().encode(count) }
        }
        let first = try encoded()
        let second = try encoded()
        #expect(first == second)
        #expect(cache.evaluations == 1)
        count.value = 8
        let third = try encoded()
        #expect(String(decoding: third, as: UTF8.self) == "8")
        #expect(cache.evaluations == 2)

        let date = Tracked(Date(timeIntervalSince1970: 42))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let json = try encoder.encode(date)
        #expect(String(decoding: json, as: UTF8.self) == "42")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let copy = try decoder.decode(Tracked<Date>.self, from: json)
        #expect(copy == date)
        #expect(copy.id != date.id)
    }

    @Test func hashingAndIterationObserveValuesWhileDiagnosticsAndSetDoNot() {
        let numbers = Tracked<[Int]>(collecting: 1...3)
        let (hash, hashes) = trackedReads { numbers.hashValue }
        #expect(hash == numbers.untracked.hashValue)
        let (sum, iteration) = trackedReads { numbers.reduce(0, +) }
        #expect(sum == 6)
        let (description, logging) = trackedReads { String(reflecting: numbers) }
        #expect(description == "[1, 2, 3]")
        #expect(logging.isEmpty)
        numbers.modify { $0.append(4) }
        #expect(hashes.changed())
        #expect(iteration.changed())

        let outer = Tracked(numbers)
        let (same, checks) = trackedReads { outer.set(Tracked([1, 2, 3, 4])) }
        #expect(!same)
        #expect(checks.isEmpty)
        #expect(outer.version == 0)
        let (changed, otherChecks) = trackedReads { outer.set(Tracked([0])) }
        #expect(changed)
        #expect(otherChecks.isEmpty)
        #expect(outer.version == 1)
    }
}
