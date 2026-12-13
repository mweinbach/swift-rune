import Foundation
import Testing
@testable import Rune

@Suite("Startup marks and durations")
struct LaunchSpanTests {
    private let first = ("startup.ready.begin", "startup.ready.end")
    private let second = ("startup.hooks.begin", "startup.hooks.end")

    @Test func disabledStepsRunWithoutRecording() {
        LaunchMarks.withTestScope {
            #expect(!LaunchMarks.spansOn())
            #expect(LaunchMarks.spanStart() == nil)
            #expect(LaunchMarks.nextSpan([first]) == nil)
            #expect(LaunchMarks.timed(first) { 7 } == 7)
            LaunchMarks.spanNote("ready", "done")
            LaunchMarks.firstInput("key")
            #expect(LaunchMarks.marks().isEmpty)
            #expect(LaunchMarks.notes().isEmpty)
        }
    }

    @Test func firstCompletionWinsAndSlotsExhaust() {
        LaunchMarks.withTestScope {
            LaunchMarks.recordSpans()
            #expect(LaunchMarks.spansOn())
            let slots = [first, second]
            #expect(LaunchMarks.nextSpan(slots)?.0 == first.0)
            let a = LaunchMarks.spanStart()
            LaunchMarks.spanEnd(a, first)
            LaunchMarks.spanNote("ready", "done")
            let original = LaunchMarks.spans()
            #expect(original.count == 1)
            #expect(original.first?.begin == a)
            #expect(LaunchMarks.nextSpan(slots)?.0 == second.0)
            #expect(LaunchMarks.timed(first) { "reached" } == "reached")
            #expect(LaunchMarks.spans() == original)
            LaunchMarks.spanNote("ready", "second")
            #expect(LaunchMarks.notes().first?.value == "done")
            LaunchMarks.timed(second) {}
            #expect(LaunchMarks.nextSpan(slots) == nil)
            #expect(LaunchMarks.spans().map(\.name) == ["startup.ready", "startup.hooks"])
        }
    }

    @Test func nestedTimingAndInputsStayInTheirTestScope() {
        LaunchMarks.withTestScope {
            LaunchMarks.recordSpans()
            LaunchMarks.timed(first) {
                LaunchMarks.timed(second) {
                    LaunchMarks.firstInput("wheel")
                    LaunchMarks.firstInput("key")
                }
            }
            let marks = LaunchMarks.marks()
            let spans = LaunchMarks.spans()
            #expect(marks.first?.name == "startup.input.first")
            #expect(marks.filter { $0.name == "startup.input.first" }.count == 1)
            #expect(LaunchMarks.notes().first?.value == "wheel")
            #expect(spans.count == 2)
            if let outer = spans.first, let inner = spans.last, let firstInput = marks.first {
                #expect(outer.name == "startup.ready")
                #expect(inner.name == "startup.hooks")
                #expect(outer.contains(inner.begin))
                #expect(outer.contains(inner.end))
                #expect(inner.contains(firstInput.date))
            }
            LaunchMarks.withTestScope {
                #expect(!LaunchMarks.spansOn())
                #expect(LaunchMarks.spans().isEmpty)
                #expect(!LaunchMarks.onDisplayRecorded())
                LaunchMarks.onDisplay { Date() }
                #expect(LaunchMarks.onDisplayRecorded())
            }
            #expect(LaunchMarks.spans() == spans)
            #expect(!LaunchMarks.onDisplayRecorded())
        }
    }

    @Test func unpairedMarksAreSkippedAndDurationsSaturate() {
        let t0 = Date(timeIntervalSince1970: 100)
        let t1 = t0.addingTimeInterval(1)
        let t3 = t0.addingTimeInterval(3)
        let pairs = LaunchMarks.pairSpans([
            ("b.end", t3), ("b.begin", t0), ("short.begin", t0), ("short.end", t1),
            ("a.end", t3), ("a.begin", t0), ("dropped.begin", t0),
            ("again", t0), ("reverse.begin", t1), ("reverse.end", t0)
        ])
        #expect(pairs.map(\.name) == ["short", "a", "b", "reverse"])
        #expect(pairs.map(\.duration) == [1, 3, 3, 0])
        #expect(pairs.first?.contains(t1) == true)
        #expect(pairs.first?.contains(t3) == false)
    }
}
