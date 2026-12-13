import Testing
@testable import Rune

@Suite struct TextFillFrameTests {
    private func deferred() throws -> Runtime<String> {
        let body = (0..<300).map { "line \($0) ok" }.joined(separator: "\n")
        let rt = Runtime(state: body, viewport: Vec2(320, 240), pixelScale: 1) { doc, _ in
            func wrap(_ id: String) -> El<String> {
                let label: El<String> = text(doc).key("doc-" + id)
                    .font(TextStyle(size: 12, weight: 400).mono()).w(260).wrap(.wrap).byLine()
                return col().key("wrap-" + id).label("Section " + id).size(280, 100).onPress { _ in }
                    .child(col().key("scroll-" + id).size(280, 100).scroll().child(label))
            }
            return col().size(320, 240)
                .child(el().key("sidebar").label("Sidebar").size(120, 28).fill(Color.white).onPress { _ in })
                .child(wrap("a")).child(wrap("b"))
        }
        _ = rt.frame(at: 0)
        _ = rt.updateIf(at: 0.01) { _, tx in
            tx.scrollTo("scroll-a", offset: Vec2(0, 1400), animated: false)
            tx.scrollTo("scroll-b", offset: Vec2(0, 1400), animated: false)
            return false
        }
        _ = rt.frame(at: 1.0 / 60)
        try #require(rt.textFillDue)
        return rt
    }

    private func shaped(_ rt: Runtime<String>, _ key: String) throws -> Int {
        let id = try #require(rt.flatNodes.first { $0.key == key }?.nodeId)
        let record = try #require(rt.nodeTextLayouts[id])
        #expect(!record.isInput)
        let layout = try #require(record.box.paragraphs)
        return layout.paragraphs.filter { $0.shaped }.count
    }

    @Test func beforeInputOnlyItsOwnScrollSubtreeIsPrepared() throws {
        let rt = try deferred()
        let a = try shaped(rt, "doc-a"), b = try shaped(rt, "doc-b")
        var events: [FrameStageEvent] = []
        let observer = HostObservability(.init(onFrameStage: { events.append($0) }))
        let side = try #require(rt.flatNodes.firstIndex { $0.key == "sidebar" })
        let wrap = try #require(rt.flatNodes.firstIndex { $0.key == "wrap-a" })
        observer.withScopedStages(seq: 1) { rt.fillTextNearNode(side) }
        #expect(events.isEmpty)
        observer.withScopedStages(seq: 2) { rt.fillTextNearNode(wrap) }
        #expect(events.map(\.stage) == [.text, .text])
        #expect(events.map(\.boundary) == [.begin, .end])
        let aa = try shaped(rt, "doc-a"), bb = try shaped(rt, "doc-b")
        #expect(aa > a && bb == b)
    }

    @Test func physicalKeyOnlyReadsTheFocusedSubtreeWhenItsFallbackNeedsLayout() throws {
        let rt = try deferred()
        let a = try shaped(rt, "doc-a"), b = try shaped(rt, "doc-b")
        rt.focusedPath = try #require(rt.flatNodes.first { $0.key == "wrap-a" }?.path)
        _ = rt.physicalInput(.key(key: .keyA, mods: .none, pressed: true, repeat: false),
                             fallbackKey: KeyEvent(key: .text("a")), at: 0.02)
        _ = rt.physicalInput(.key(key: .keyA, mods: .none, pressed: false, repeat: false), at: 0.03)
        #expect(try shaped(rt, "doc-a") == a)
        #expect(try shaped(rt, "doc-b") == b)
        _ = rt.physicalInput(.key(key: .arrowRight, mods: .none, pressed: true, repeat: false),
                             fallbackKey: KeyEvent(key: .arrowRight), at: 0.04)
        #expect(try shaped(rt, "doc-a") > a)
        #expect(try shaped(rt, "doc-b") == b)
    }

    @Test func queuedTextPicksOnlyFillValidTargets() throws {
        let rt = try deferred()
        let a = try shaped(rt, "doc-a"), b = try shaped(rt, "doc-b")
        var tx = Tx()
        var answers: [Int?] = []
        tx.textOffsetAt("doc-b", x: .nan, y: 160) { (_: inout String, offset, _) in
            answers.append(offset)
        }
        tx.textOffsetAt("doc-a", x: 12, y: 56) { (_: inout String, offset, _) in
            answers.append(offset)
        }
        rt.runPickReads(&tx)
        try #require(answers.count == 2)
        #expect(answers[0] == nil && answers[1] != nil)
        #expect(try shaped(rt, "doc-a") > a)
        #expect(try shaped(rt, "doc-b") == b)
    }

    @Test func zeroBudgetStillRotatesAcrossVisibleBlocks() throws {
        let rt = try deferred()
        let a = try shaped(rt, "doc-a"), b = try shaped(rt, "doc-b")
        #expect(rt.fillTextWithin(budget: 0))
        let aa = try shaped(rt, "doc-a"), bb = try shaped(rt, "doc-b")
        #expect(aa > a && bb == b)
        #expect(rt.textFillCursor == 1)
        #expect(rt.fillTextWithin(budget: 0))
        let bbb = try shaped(rt, "doc-b")
        #expect(bbb > bb)
    }

    @Test func actionFollowUpsHaveOwnStageAndPollRoundsStayOutside() {
        let rt = Runtime(state: 0, viewport: Vec2(120, 50), pixelScale: 1) { _, _ in
            el().key("target").size(120, 50)
        }
        var log: [String] = []
        let observer = HostObservability(.init(onFrameStage: { event in
            if event.stage == .input { log.append(event.boundary == .begin ? "begin" : "end") }
        }))
        rt.globalOnKey = { _, event, tx in
            guard case .text(let key) = event.key else { return false }
            log.append(key)
            if key == "first" { tx.sendKey(KeyEvent(key: .text("second"))) }
            return true
        }
        _ = rt.frame(at: 0)
        rt.poll = { _, _, _ in log.append("poll"); return false }
        rt.update { _, tx in tx.sendKey(KeyEvent(key: .text("first"))) }
        observer.withScopedStages(seq: 3) { _ = rt.frame(at: 0.01) }
        #expect(log == ["poll", "begin", "first", "end", "poll", "begin", "second", "end", "poll"])
    }

    @Test func motionIncludesOnlyNeededTextAndEmptyQueuesSkipInput() throws {
        let rt = try deferred()
        var recorded: [FrameStageEvent] = []
        let observer = HostObservability(.init(onFrameStage: { recorded.append($0) }))
        func frame(_ seq: UInt64) -> [FrameStage] {
            recorded.removeAll()
            observer.withScopedStages(seq: seq) {
                FrameStageEmitter.withStage(.runtime) { _ = rt.frame(at: 1.0 / 60) }
            }
            var stack: [FrameStage] = []
            var fillInMotion = false
            for event in recorded {
                if event.boundary == .begin {
                    if event.stage == .text {
                        #expect(!stack.contains(.text))
                        if stack.last == .motion { fillInMotion = true }
                    }
                    stack.append(event.stage)
                } else {
                    let top = stack.popLast()
                    #expect(top == event.stage)
                }
            }
            #expect(stack.isEmpty)
            #expect(fillInMotion == (seq == 1))
            return recorded.map(\.stage)
        }
        _ = rt.updateIf(at: 1.0 / 60) { _, tx in tx.sendKey(KeyEvent(key: .text("a"))); return false }
        let first = frame(1)
        #expect(first.contains(.input) && first.contains(.motion) && first.contains(.text))
        for _ in 0..<64 where rt.textFillDue { _ = rt.frame(at: 1.0 / 60) }
        #expect(!rt.textFillDue)
        let idle = frame(2)
        #expect(idle.contains(.motion))
        #expect(!idle.contains(.input) && !idle.contains(.text))
    }
}
