import Testing
@testable import Rune

@Suite("Borrowed and detached memo dependencies")
struct MemoDerivedDependenciesTests {
    @Test func failedBorrowCanReturnToItsPriorKey() throws {
        enum Fault: Error { case stopped }
        let a = RuneSelector<Int>(), b = RuneSelector<Int>()
        let source = Tracked(4)
        let (answer, reads) = trackedReads {
            do {
                _ = try a.checkedGet(0) { try b.checkedGet(0) { try a.checkedGet(0) { 0 } } }
                Issue.record("Recursion must unwind both recorders")
            } catch {
                #expect(error is SelectorError)
            }
            return a.get { source.value }
        }
        #expect(answer == 4)
        #expect(!reads.changed())
        source.value += 1
        #expect(reads.changed())
        #expect(a.get { source.value } == 5)
        #expect(b.get { 8 } == 8)
        #expect(throws: SelectorError.self) {
            try a.checkedGet(9) { try a.checkedGet(0) { 7 } }
        }
        #expect(try a.checkedGet(0) { throw Fault.stopped } == 5)
        #expect(throws: Fault.stopped) {
            try a.checkedGet(10, { 12 }, eq: { _, _ in throw Fault.stopped })
        }
        #expect(try a.checkedGet(0) { throw Fault.stopped } == 5)
        #expect(throws: Fault.stopped) {
            try a.checkedGet(12) { a.invalidate(); throw Fault.stopped }
        }
        #expect(a.isDirty())
        #expect(a.get { 17 } == 17)
    }

    @Test func warmedNestedSelectorReplaysThroughARegion() {
        let cache = MemoCache()
        let source = Tracked(3), irrelevant = Tracked(20)
        let inner = RuneSelector<Int>(), outer = RuneSelector<Int>()
        func read() -> Int { outer.get { inner.get { source.value } + 1 } }
        func draw(_ key: Int) -> El<Void> {
            MemoScope.enter(cache: cache, envHash: 0) {
                regionWith("parent", inputs: key) { text(String(read())) }
            }
        }
        #expect(read() == 4)
        for key in [0, 1, 1] { #expect(draw(key).plainText == "4") }
        #expect(cache.builds == 2)
        irrelevant.touch()
        #expect(draw(1).plainText == "4")
        #expect(cache.builds == 2)
        source.value = 7
        #expect(draw(1).plainText == "8")
        #expect(cache.builds == 3)
        #expect(inner.evaluations == 2)
        #expect(outer.evaluations == 2)
    }

    @Test func contextTokensInvalidateOnlyTheirCapability() {
        struct Names {
            let people: TrackedToken
            let teams: TrackedToken
        }
        let people = Tracked(1), teams = Tracked(2)
        let context = Names(people: people.token(), teams: teams.token())
        let cache = MemoCache()
        func draw() {
            MemoScope.enter(cache: cache, envHash: 0) {
                let _: El<Void> = region("people") { context.people.record(); return text("people") }
                let _: El<Void> = region("teams") { context.teams.record(); return text("teams") }
            }
        }
        draw()
        draw()
        #expect(cache.builds == 2)
        people.modify { $0 += 1 }
        draw()
        #expect(cache.builds == 3)
        teams.touch()
        draw()
        #expect(cache.builds == 4)
        withExtendedLifetime((people, teams)) {}
    }

    @Test func recordingADeadSignalNeverPinsAStaleBranch() {
        let cache = MemoCache()
        var source: Tracked<Int>? = Tracked(1)
        let token = source!.token()
        func draw() {
            let _: El<Void> = MemoScope.enter(cache: cache, envHash: 0) {
                region("orphan") { token.record(); return text("item") }
            }
        }
        draw()
        draw()
        #expect(cache.builds == 1)
        source = nil
        let other = Tracked(1)
        draw()
        draw()
        #expect(cache.builds == 3)
        #expect(other.token() != token)
    }
}
