// crates/rune/src/input/keymap/{machine_tests,../keymap_tests}.rs
import Testing
@testable import Rune

@Suite("Buffered shortcut attempts")
struct ChordMachineTests {
    let scope = PendingScope(focusGeneration: 4, focusPath: "editor", context: KeyContext().withTag("Editor"))
    let g = BufferedKey(KeyEvent(key: .text("g")), physicalKey: .keyG, keyBase: "g",
                        keyFallback: .menu, chord: KeySequence("g").chords[0])
    let c = BufferedKey(KeyEvent(key: .text("c")), chord: KeySequence("c").chords[0])

    @Test func staleOrEarlyWakeCannotFlushANewerAttempt() throws {
        var machine = ChordMachine()
        #expect(!machine.isPending && machine.pendingDeadline == nil)
        let first = machine.step(.buffer(key: g, hasExactMatch: true, scope: scope, now: 1, timeoutSeconds: 0.5))
        #expect(first.array == [.wakeAt(1.5), .pendingChanged])
        let old = try #require(machine.pendingAttempt)
        let second = machine.step(.buffer(key: c, hasExactMatch: false, scope: scope, now: 1.2, timeoutSeconds: 0.5))
        #expect(second.array == [.wakeAt(1.7), .pendingChanged])
        let attempt = try #require(machine.pendingAttempt)
        #expect(old != attempt && machine.pendingScope == scope)
        #expect(machine.pendingSequence?.description == "g c")
        #expect(machine.pendingLastExactLength == 1)
        for (token, now) in [(old, 2.0), (attempt, 1.69), (attempt, Double.nan)] {
            let before = machine
            let effects = machine.step(.due(attempt: token, now: now, scopeMatches: true))
            #expect(effects.isEmpty && machine == before)
        }
        let flushed = machine.step(.due(attempt: attempt, now: 1.7, scopeMatches: true))
        #expect(flushed.array == [.flush(keys: [g, c], exactLength: 1), .pendingChanged])
        #expect(machine.state == .idle && machine.pendingAttempt == nil)
        for event in [ChordEvent.cancel, .completed, .mismatch(scopeMatches: true), .pop(now: 4, timeoutSeconds: 1),
                      .due(attempt: attempt, now: 5, scopeMatches: true)] {
            let effects = machine.step(event)
            #expect(effects.isEmpty)
        }
    }

    @Test func popRestoresPreviousExactMatchAndCanDisableTheTimer() throws {
        var machine = ChordMachine()
        for (key, exact) in [(g, true), (c, false), (c, true)] {
            machine.step(.buffer(key: key, hasExactMatch: exact, scope: scope, now: 0, timeoutSeconds: 1))
        }
        #expect(machine.pendingLastExactLength == 3)
        let pop = machine.step(.pop(now: 0.1, timeoutSeconds: .infinity))
        #expect(pop.array == [.pendingChanged])
        #expect(machine.pendingLastExactLength == 1 && machine.pendingDeadline == nil)
        let token = try #require(machine.pendingAttempt)
        let ignored = machine.step(.due(attempt: token, now: .infinity, scopeMatches: true))
        #expect(ignored.isEmpty && machine.isPending)
        let rearmed = machine.step(.pop(now: 1.5, timeoutSeconds: 1))
        #expect(rearmed.array == [.wakeAt(2.5), .pendingChanged])
        #expect(machine.pendingAttempt != token && machine.pendingKeys == [g])
        let clear = machine.step(.pop(now: 2, timeoutSeconds: 1))
        #expect(clear.array == [.pendingChanged] && machine.state == .idle)
    }

    @Test func mismatchesFlushOnlyInsideTheOriginalScope() throws {
        var machine = ChordMachine()
        for event in [ChordEvent.cancel, .completed, .mismatch(scopeMatches: false)] {
            machine.step(.buffer(key: g, hasExactMatch: true, scope: scope, now: 1, timeoutSeconds: 1))
            let effects = machine.step(event)
            #expect(effects.array == [.pendingChanged] && !machine.isPending)
        }
        machine.step(.buffer(key: g, hasExactMatch: true, scope: scope, now: 1, timeoutSeconds: 1))
        let token = try #require(machine.pendingAttempt)
        let dropped = machine.step(.due(attempt: token, now: 2, scopeMatches: false))
        #expect(dropped.array == [.pendingChanged] && !machine.isPending)
        machine.step(.buffer(key: g, hasExactMatch: false, scope: scope, now: 3, timeoutSeconds: 1))
        let mismatch = machine.step(.mismatch(scopeMatches: true))
        #expect(mismatch.array == [.flush(keys: [g], exactLength: nil), .pendingChanged])
    }

    @Test func invalidDeadlinesAndOverflowRemainComparable() {
        for now in [Double.nan, -Double.infinity, Double.infinity, 0] {
            for duration in [Double.nan, -Double.infinity, 0, -1] {
                var machine = ChordMachine()
                let effects = machine.step(.buffer(key: g, hasExactMatch: false, scope: scope, now: now, timeoutSeconds: duration))
                #expect(effects.array == [.wakeAt(1), .pendingChanged])
                let copy = machine
                #expect(machine == copy)
            }
        }
        var machine = ChordMachine()
        machine.step(.buffer(key: g, hasExactMatch: true, scope: scope, now: .greatestFiniteMagnitude,
                             timeoutSeconds: .greatestFiniteMagnitude))
        #expect(machine.pendingDeadline == .greatestFiniteMagnitude)
    }

    @Test func maximumBufferedLengthCancelsCleanly() {
        var machine = ChordMachine()
        let event = ChordEvent.buffer(key: g, hasExactMatch: true, scope: scope, now: 0, timeoutSeconds: 1)
        for length in 1...ChordMachine.maxPendingStrokes {
            machine.step(event)
            #expect(machine.pendingLength == length && machine.pendingLastExactLength == length)
        }
        let effects = machine.step(event)
        #expect(effects.array == [.pendingChanged])
        #expect(machine.state == .idle)
        machine.step(event)
        #expect(machine.pendingLength == 1)
    }
}
