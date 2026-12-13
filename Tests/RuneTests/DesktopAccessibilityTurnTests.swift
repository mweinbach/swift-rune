import Testing
@testable import Rune

@MainActor
struct DesktopAccessibilityTurnTests {
    @Test func windowsRootNotificationsCoalesceAndResumeWithIndependentDeadlines() {
        var events = WindowsRootEvents()
        for step in 0..<100 {
            let turn = events.consume(structure: step == 2, moved: step % 2 == 0, moving: true,
                                      at: Double(step) * 0.01)
            #expect(!turn.reorder && !turn.moved)
            #expect(events.deadline == nil)
        }
        let settled = events.consume(moving: false, at: 1)
        #expect(settled.moved && settled.reorder)
        #expect(events.deadline == nil)
        let delayed = events.consume(moved: true, moving: false, at: 1.1)
        #expect(!delayed.moved && events.deadline == 1.25)
        let delivered = events.consume(moving: false, at: 1.25)
        #expect(delivered.moved)
        let structural = events.consume(structure: true, moved: true, moving: false, at: 1.3)
        #expect(structural.reorder && !structural.moved)
        #expect(events.deadline == 1.5)
        let pending = events.consume(structure: true, moving: false, at: 1.4)
        #expect(!pending.reorder && !pending.moved)
        #expect(events.deadline == 1.5)
        let first = events.consume(moving: false, at: 1.5)
        #expect(!first.reorder && first.moved && events.deadline == 1.55)
        let resume = events.consume(moving: true, at: 1.55)
        #expect(!resume.reorder && events.deadline == nil)
        let last = events.consume(moving: false, at: 2)
        #expect(last.reorder && !last.moved && events.deadline == nil)
        let extra = events.consume(moving: false, at: 2.1)
        #expect(!extra.reorder && !extra.moved)
    }

    @Test func slowDispatchStartsAnAdaptiveCooldownAfterCompletion() {
        #expect(DesktopAccessibilityPacer.adaptiveInterval(lastSyncDuration: 0) == 0.080)
        #expect(DesktopAccessibilityPacer.adaptiveInterval(lastSyncDuration: 0.020) == 0.080)
        #expect(DesktopAccessibilityPacer.adaptiveInterval(lastSyncDuration: 0.055) == 0.110)
        #expect(DesktopAccessibilityPacer.adaptiveInterval(lastSyncDuration: 0.101) == 0.202)
        #expect(DesktopAccessibilityPacer.adaptiveInterval(lastSyncDuration: 0.5) == 0.250)
        for background in [true, false] {
            var pacer = DesktopAccessibilityPacer.rest
            func turn(_ t: Double, urgent: Bool = false) -> Bool {
                pacer.turn(at: t, motion: !background, streaming: false, urgent: urgent,
                           pollCommit: background, interval: 0.202)
            }
            #expect(turn(0))
            pacer.recordSyncFinished(at: 0.101)
            #expect(!turn(0.110))
            let due = 0.101 + 0.202
            #expect(pacer.deadline == due)
            #expect(!turn(due - 0.001))
            #expect(turn(due))
            #expect(turn(due + 0.010, urgent: true))
            #expect(pacer.deadline == nil)
        }
    }

    @Test func unchangedTurnsHonorDemandAndReportOnlyDrawnStages() {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(320, 100)) { _, _ in text("Hello") }
        rt.frame(at: 0)
        let reports = FrameReports<Int>(trackSequence: true)
        var stages = [FrameStageEvent]()
        reports.host = HostObservability(WindowObservability(onFrameStage: { stages.append($0) }), windowKey: "main")
        #expect(reports.lastSeq == nil)
        reports.record(FrameEncoded())
        #expect(reports.lastSeq == 0)
        var pulls = 0
        func pull() -> Bool { pulls += 1; return true }
        #expect(!rt.desktopAccessibilityTurn(.unchanged, reports: reports, sync: pull))
        #expect(rt.desktopAccessibilityTurn(.unchanged, reports: reports, owed: true, sync: pull))
        rt.accessibilityActivity.nativeWake = true
        #expect(rt.desktopAccessibilityTurn(.unchanged, reports: reports, sync: pull))
        #expect(!rt.desktopAccessibilityTurn(.unchanged, reports: reports, sync: pull))
        rt.accessibilityActivity.readerIdleDeadline = 0
        #expect(rt.desktopAccessibilityTurn(.unchanged, reports: reports, sync: pull))
        rt.accessibilityActivity.readerIdleDeadline = nil
        #expect(stages.isEmpty)
        #expect(rt.desktopAccessibilityTurn(.drawn, reports: reports, sync: pull))
        #expect(pulls == 4)
        #expect(stages.map(\.stage) == [.a11y, .a11y])
        #expect(stages.map(\.boundary) == [.begin, .end])
        #expect(stages.allSatisfy { $0.window == "main" && $0.seq == 0 })
    }

    @Test func liveSizesStayPacedAndSpokenChangesFlushImmediately() throws {
        let width = Live<Float>(80)
        let words = LiveText("Reading")
        let rt = Runtime<Int>(state: 0, viewport: Vec2(640, 200)) { _, _ in
            col().sizeFull().itemsStart()
                .child(row().key("bar").role(.button).size(80, 20).liveWidth(width.smooth(.snappy)))
                .child(liveText(words).key("words"))
        }
        rt.frame(at: 0)
        let link = AccessibilityLink()
        link.activate()
        func service(_ time: Double) -> AccessibilityTreeUpdate? {
            link.service(runtime: rt, windowTitle: "Progress", now: time, paced: true)
        }
        _ = try #require(service(0))
        let revision = rt.accessibilityLiveRevision
        let layout = rt.liveLayoutGeneration
        width.set(220)
        rt.frame(at: 0.04)
        #expect(rt.hasLiveSizeSprings && rt.accessibilityMotionActive)
        #expect(rt.liveLayoutGeneration > layout)
        #expect(rt.accessibilityLiveRevision == revision)
        #expect(!rt.accessibilityUrgent)
        _ = try #require(service(0.04))
        rt.frame(at: 0.055)
        #expect(service(0.055) == nil)
        #expect(rt.accessibilityActivity.desktopDeadline == 0.04 + 0.08)
        words.set("Finished")
        rt.frame(at: 0.065)
        #expect(rt.accessibilityUrgent)
        _ = try #require(service(0.065))
        #expect(rt.accessibilityLiveRevision > revision)
        rt.frame(at: 1.5)
        #expect(!rt.hasLiveSizeSprings)
        let settled = try #require(service(1.5))
        #expect(settled.updatedNodes.contains { $0.id == "bar" && $0.frame.width == 220 })
    }

    @Test func activeWindowMotionHoldsOrdinaryCommitsButNotFocusedInput() throws {
        struct Form { var edit = TextEdit("hello"); var counter = 0 }
        let rt = Runtime(state: Form(), viewport: Vec2(320, 110)) { state, _ in
            col().sizeFull().child(textInput(key: "field", \Form.edit).size(200, 30))
                .child(text("Step \(state.counter)"))
        }
        rt.frame(at: 0)
        rt.setAccessibilityActive(true)
        rt.accessibilityActivity.windowMotionMoving = true
        #expect(rt.shouldSyncDesktopAccessibility(at: 0))
        rt.state.counter += 1
        rt.commitFor(why: CommitWhy.input, at: 0.005, cut: true)
        #expect(!rt.shouldSyncDesktopAccessibility(at: 0.005))
        rt.focusedPath = try #require(rt.flatNodes.first { $0.key == "field" }?.path)
        #expect(rt.shouldSyncDesktopAccessibility(at: 0.010))
        rt.state.edit.setSelectionRaw(anchor: 1, cursor: 3)
        #expect(rt.shouldSyncDesktopAccessibility(at: 0.015))
        rt.state.edit.setPreedit("京", cursor: 0..<3)
        #expect(rt.shouldSyncDesktopAccessibility(at: 0.020))
        rt.state.edit.setPreedit("明", cursor: 0..<3)
        #expect(rt.shouldSyncDesktopAccessibility(at: 0.025))
        #expect(!rt.shouldSyncDesktopAccessibility(at: 0.030))
        rt.accessibilityActivity.windowMotionMoving = false
        rt.isAnimating = false
        #expect(rt.shouldSyncDesktopAccessibility(at: 0.035))
        #expect(rt.accessibilityActivity.desktopDeadline == nil)
    }

    @Test func settlingPaintOnlyMotionSkipsProjectionButMovingBoundsDoNot() throws {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(320, 100)) { _, _ in
            row().key("badge").size(100, 30).role(.button).label("Status")
        }
        rt.frame(at: 0)
        rt.isAnimating = true
        let link = AccessibilityLink()
        link.activate()
        _ = try #require(link.service(runtime: rt, windowTitle: "Badge"))
        let cache = try #require(rt.accessibilityProjectionCache)
        let before = cache.completedRead
        rt.isAnimating = false
        #expect(link.service(runtime: rt, windowTitle: "Badge") == nil)
        #expect(cache.completedRead == before)
        let path = try #require(rt.flatNodes.first { $0.key == "badge" }?.path)
        rt.presentedRectByPath[path] = .fromXYWH(10, 10, 180, 30)
        let update = try #require(link.service(runtime: rt, windowTitle: "Badge"))
        #expect(update.changes.moved && cache.completedRead != before)
    }

    @Test func aLargeToSmallUpdateReleasesOversizedWalkAndSentBuffersWithoutRest() throws {
        let rt = Runtime(state: 660, viewport: Vec2(200, 500)) { count, _ in
            col().key("root").sizeFull().children((0..<count).map { i in
                row().key("child-\(i)").role(.button).size(120, 2)
            })
        }
        rt.frame(at: 0)
        let link = AccessibilityLink()
        link.activate()
        _ = try #require(link.service(runtime: rt, windowTitle: "Test"))
        let cache = try #require(rt.accessibilityProjectionCache)
        let sent = try #require(rt.accessibilityActivity.session?.tree)
        #expect(sent.sentCapacity > 512 && cache.retainedNodeCapacity > 512)
        rt.state = 3
        rt.commitFor(why: CommitWhy.input, at: 0.1, cut: true)
        rt.frame(at: 0.1)
        _ = try #require(link.service(runtime: rt, windowTitle: "Test"))
        #expect(sent.sentCapacity < 128 && cache.retainedNodeCapacity < 128)
        #expect(sent.memory.bytes == Int64(sent.estimatedBytes))
        #expect(cache.memory.bytes == Int64(cache.estimatedBytes))
        #expect(link.service(runtime: rt, windowTitle: "Test") == nil)
    }

    @Test func hiddenChildrenAreNotSampledForPositionOrEditorChanges() throws {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(200, 500)) { _, _ in
            let hidden: El<Int> = col().a11yHidden().children((0..<90).map { i in
                text("Row \(i)").key("row-\(i)").selectable()
            })
            return col().role(.group).sizeFull().child(hidden)
                .child(row().key("shown").role(.button).size(120, 4))
        }
        rt.frame(at: 0)
        let link = AccessibilityLink()
        link.activate()
        _ = try #require(link.service(runtime: rt, windowTitle: "Test"))
        let cache = try #require(rt.accessibilityProjectionCache)
        #expect(cache.stats.geometryReads < 10)
        #expect(link.service(runtime: rt, windowTitle: "Test") == nil)
        #expect(cache.frameIndex.scanned == 0)
    }
}
