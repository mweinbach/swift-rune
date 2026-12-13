import Testing
import RuneMotion
import RunePerf
@testable import Rune

@Suite("Developer warning attribution", PerfWarningScope())
struct PerfAttributionTests {
    @Test func handlerSiteStripsOnlyAsciiDigitsEvenInsideCombiningClusters() {
        let site = PerfWarn.handlerSite(name: "on_press", path: "#10/行٢/1\u{301}/23/end9")
        #expect(site.utf8.elementsEqual("on_press #/行٢/\u{301}//end".utf8))
    }

    @Test func eachVisibleRowObserverNamesItsOwnRegistration() {
        let meter = CommitMeter()
        let names = ["on_visible_rows", "on_fully_visible_rows", "on_visible_rows_detail"]
        for _ in 0..<CommitMeter.commitsThreshold {
            for name in names { meter.handler(name: name, path: "rows", at: "viewport.swift:22:9") }
            meter.frameEnds(scrolling: true, committed: true)
        }
        let notices = PerfWarn.takeTestLog()
        for name in names {
            let site = notices.filter { $0.contains("`\(name)`") }
            #expect(site.count == 1)
            #expect(site.first?.contains("return true only when the visible range changed") == true)
        }
    }

    @Test func aMajorFaultSuppressesOnlyThatCallbackWindow() throws {
        let clock = PerfWarn.FakeStallClockBox()
        try PerfWarn.$fakeStallClock.withValue(clock) {
            let outer = PerfWarn.Stall.start()
            clock.advance(wallMs: 20, cpuMs: 0.5, majorFaults: 1)
            let inner = PerfWarn.Stall.start()
            clock.advance(wallMs: 25, cpuMs: 1)
            inner.end { ("inner", "unrelated IO") }
            outer.end { ("outer", "slow page") }
            let first = PerfWarn.takeTestLog()
            try #require(first.count == 1)
            #expect(first[0].contains("unrelated IO blocked 25 ms"))

            let later = PerfWarn.Stall.start()
            clock.advance(wallMs: 20, cpuMs: 2)
            later.end { ("outer", "real IO") }
            let second = PerfWarn.takeTestLog()
            try #require(second.count == 1)
            #expect(second[0].contains("real IO blocked 20 ms"))
        }
    }

    @Test func faultsInAnInnerCallbackAlsoExplainTheOuterDelay() {
        let clock = PerfWarn.FakeStallClockBox()
        PerfWarn.$fakeStallClock.withValue(clock) {
            let parent = PerfWarn.Stall.start()
            let child = PerfWarn.Stall.start()
            clock.advance(wallMs: 11, cpuMs: 0.3, majorFaults: 3)
            child.end { ("nested", "nested") }
            parent.end { ("parent", "parent") }
            #expect(PerfWarn.takeTestLog().isEmpty)
        }
    }

    @Test func aMissingCounterCannotSuppressRealBlocking() {
        let clock = PerfWarn.FakeStallClockBox()
        PerfWarn.$fakeStallClock.withValue(clock) {
            let stall = PerfWarn.Stall.start()
            clock.advance(wallMs: 40, cpuMs: 1, majorFaults: nil)
            stall.end { ("work", "work") }
            #expect(PerfWarn.takeTestLog().count == 1)
        }
        #expect(PerfRunQ.majorPageFaultsDelta(before: nil, after: 8) == 0)
        #expect(PerfRunQ.majorPageFaultsDelta(before: 6, after: nil) == 0)
        #expect(PerfRunQ.majorPageFaultsDelta(before: 6, after: 4) == 0)
        #expect(PerfRunQ.majorPageFaultsDelta(before: 6, after: 7) == 1)
        #expect(PerfRunQ.blockedMs(wallMs: 50, cpuMs: 2, waitMs: 47, loaded: false) == nil)
    }

    @Test func launchAgeIgnoresInheritedWorkBeforeExec() throws {
        func age(_ tick: Double?, _ start: Double?, _ now: Double = 101.0) -> Double? {
            PerfLaunch.linuxProcessAge(startTicks: tick, ticksPerSecond: 100, ran: 0.9998,
                                       neverBlocked: true, bootNow: now, imageStart: start)
        }
        let inherited = try #require(age(10_000, 100.992))
        #expect(abs(inherited - 0.008) < 1e-10)
        #expect(try #require(age(10_000, 100.015)) == 0.9998)
        #expect(age(10_000, nil) == 0.9998)
        #expect(age(nil, 100.5) == 0.5)
        #expect(age(nil, 101.5) == 0)
        #expect(age(nil, nil) == nil)
        #expect(age(0, 0, .infinity) == nil)
        #expect(age(-1, 100.75) == 0.25)
        #if os(Linux)
        #expect(try #require(ProcessTimingProbes.imageStartBoottime()) > 0)
        #expect(try #require(PerfLaunch.processAge()) > 0)
        #expect(PerfRunQ.majorPageFaults() != nil)
        #endif
    }

    @Test func launchAndBudgetReportOnlyFirstSamplesAndBreakTiesLikeRust() throws {
        var launch = PerfLaunch.Measurement()
        launch.begin(now: 1_000_000, age: 0.05)
        launch.begin(now: 2_000_000, age: 1.0)
        launch.recordInit(milliseconds: 50)
        launch.recordInit(milliseconds: 45)
        launch.recordView(milliseconds: 50)
        launch.recordView(milliseconds: 70)
        let report = launch.finish(now: 111_000_000)
        let first = try #require(report)
        #expect(first.contains("first frame took 160 ms"))
        #expect(first.contains("the slowest is the first"))
        #expect(first.contains("window and GPU 10 ms"))
        let second = launch.finish(now: 220_000_000)
        #expect(second == nil)
        #expect(PerfLaunch.report(setupMs: 25, initMs: 25, viewMs: 50, totalMs: 400) == nil)
        let line = CommitBudget.report(totalMs: 24, budgetMs: 16, phases: [6, 0, 12, 6, 0, 6],
                                       why: CommitWhy.input | CommitWhy.retained, leftOut: 1)
        #expect(line.contains("most in apply (25%)"))
        #expect(line.contains("input") && line.contains("retained"))
    }

    @Test func bothFramePathsCountOnlyActualViewCallsAndWarnOnUnchangedPolls() {
        for gpu in [false, true] {
            PerfWarn.resetForTesting()
            let runtime = Runtime(state: 0, viewport: Vec2(80, 40), pixelScale: 1) { _, _ in
                el().key("fixed").size(30, 20).bg(.white)
            }
            func advance(_ i: Int) {
                if gpu { _ = runtime.renderFrame(at: Double(i) / 60) }
                else { _ = runtime.frame(at: Double(i) / 60) }
            }
            #expect(runtime.presentViewCommits() == 0)
            advance(0)
            #expect(runtime.presentViewCommits() == 1)
            advance(1)
            #expect(runtime.presentViewCommits() == 1)
            runtime.poll = { _, _, _ in true }
            for i in 2..<42 { advance(i) }
            #expect(runtime.presentViewCommits() == UInt64(runtime.viewCallCount))
            let lines = PerfWarn.takeTestLog().filter { $0.contains("30 frames in a row") }
            #expect(lines.count == 1)
        }
    }

    #if DEBUG
    @Test func conflictingLiveTextModifiersNameTheBindingAndPreserveAuthoredText() throws {
        let live = LiveText("updated")
        let rt = Runtime(state: 0, viewport: Vec2(280, 280), pixelScale: 1) { _, _ in
            col()
                .child(text("spanned").spans([RichSpan(0..<4).italic()]).liveText(live))
                .child(text("linked").link(TextLink(0..<4, id: "link")).liveText(live))
                .child(text("chip").pill(0..<4, PillStyle.default).liveText(live))
                .child(text("hi").textHighlight(TextHighlight(0..<2, bg: .white)).liveText(live))
                .child(text("rev").reveal(0.2).liveText(live))
                .child(text("authored").secure().liveText(live))
                .child(text("protected").liveText(live).secure())
                .child(text("fallback").key("later").liveText(live).reveal(0.1))
                .child(el().liveText(live))
                .child(text("supported").key("supported").maxLines(1).liveText(live))
        }
        _ = rt.frame(at: 0)
        let notices = PerfWarn.takeTestLog().filter { $0.contains("ignored .liveText") }
        #expect(notices.count == 9)
        #expect(notices.allSatisfy { $0.contains("PerfAttributionTests.swift:") })
        #expect(notices.filter { $0.contains("secure()") }.count == 2)
        #expect(notices.filter { $0.contains("streaming") }.count == 2)
        #expect(notices.contains { $0.contains("inline .link") })
        #expect(notices.contains { $0.contains("rich spans") })
        #expect(notices.contains { $0.contains("textHighlight") })
        #expect(notices.contains { $0.contains("pill") })
        #expect(notices.contains { $0.contains("no text") })
        let node = try #require(rt.flatNodes.first { $0.key == "later" })
        #expect(node.el.liveText == nil)
        #expect(node.el.plainText == "fallback")
        rt.update { state, _ in state += 1 }
        _ = rt.frame(at: 1)
        #expect(!PerfWarn.takeTestLog().contains { $0.contains("ignored .liveText") })
        PerfWarn.resetForTesting()
        PerfWarn.testEnabledOverride = false
        rt.update { state, _ in state += 1 }
        _ = rt.frame(at: 2)
        #expect(PerfWarn.takeTestLog().isEmpty)
    }
    #endif
}
