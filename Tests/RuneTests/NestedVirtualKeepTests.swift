import Testing
@testable import Rune

@Suite("Nested virtual windows inside a retained memo", .serialized)
struct NestedVirtualKeepTests {
    private final class State {
        let tick = Tracked(0)
        let note = Tracked(0)
        let outerNote = Tracked(0)
        let tab = Tracked(0)
        let width = Tracked<Float>(400)
        let tall = Tracked(false)
        let stick = Tracked(false)
        var outerBuilds = 0, outerMemos = 0, innerBuilds = 0, innerMemos = 0
        var neighbourBuilds = 0, heightCalls = 0, siblingBuilds = 0
        var editor = TextEdit("")
        func reset() {
            outerBuilds = 0
            outerMemos = 0
            innerBuilds = 0
            innerMemos = 0
            neighbourBuilds = 0
            heightCalls = 0
            siblingBuilds = 0
        }
        var noBuilds: Bool {
            outerBuilds == 0 && innerBuilds == 0 && outerMemos == 0 && innerMemos == 0
                && neighbourBuilds == 0 && siblingBuilds == 0
        }
    }

    private typealias View = El<State>

    private func shared(innerKnownHeights: Bool = false, explicitMemo: Bool = false) -> Runtime<State> {
        Runtime(state: State(), viewport: Vec2(440, 400), pixelScale: 1) { app, _ in
            let scrollWidth = app.width.value
            let timeline = {
                col().key("timeline").wFull().growth(.default).virtualRows(
                    80, 32, key: { _, i in i == 1 ? "group" : "o-\(i)" }
                ) { (app: State, i: Int) -> View in
                    app.outerBuilds += 1
                    if i == 0 {
                        return text("Outer-0 note=\(app.outerNote.value)").wFull().h(32)
                    }
                    if i == 1 {
                        var inner: View = col().key("inner").wFull().growth(.default)
                            .virtualRows(60, 22, key: { _, j in "step-\(j)" }) { s, j -> View in
                                s.innerBuilds += 1
                                let n = j == 0 ? s.note.value : 0
                                return memo("step-memo-\(j)", UInt64(n)) {
                                    s.innerMemos += 1
                                    return text("Step-\(j) n=\(n)").wFull().h(22)
                                }
                            }
                        if innerKnownHeights {
                            inner = inner.virtualRowHeights { value, _ in
                                value.heightCalls += 1
                                return 22
                            }.virtualRowHeightsVersion(1)
                        }
                        return col().wFull().child(text("Group").key("ghdr").h(24)).child(inner)
                    }
                    return memo("outer-memo-\(i)", 1) {
                        app.outerMemos += 1
                        return text("Outer-\(i)").wFull().h(32)
                    }
                }
            }
            let rows: View = explicitMemo ? memo("timeline", 0, build: timeline)
                : region("timeline", build: timeline)
            return col().wFull().hFull()
                .child(region("header") { text("c=\(app.tick.value)").h(24) })
                .child(col().key("feed").w(scrollWidth).grow().minH(0).scroll(stickBottom: false).child(rows))
        }
    }

    private func warm(_ rt: Runtime<State>) {
        _ = rt.frame(at: 0)
        rt.settleAll()
        _ = rt.frame(at: 0.01)
        // Rust's settle helper drains up to 80 frames before measuring memo
        // reuse. Finish the new incremental overscan fill before counting
        // builds for unrelated mutations. Keep the authored times below.
        for step in 1...80 {
            guard rt.virtualLists.values.contains(where: { $0.wantsMoreFrames }) else { break }
            _ = rt.frame(at: 0.01 + Double(step) / 10_000)
        }
        #expect(!rt.virtualLists.values.contains(where: { $0.wantsMoreFrames }))
        tick(rt, at: 0.02)
        rt.state.reset()
    }

    private func tick(_ rt: Runtime<State>, at t: Double) {
        rt.update(at: t) { s, _ in s.tick.value += 1 }
        _ = rt.frame(at: t)
    }

    private func list(_ rt: Runtime<State>, _ key: String) throws -> String {
        try #require(rt.virtualLists.keys.first { $0.hasSuffix("/@" + key) })
    }

    @Test func sharedWindowKeepsRowsAndNestedMemosThenRetiresTheInnerList() throws {
        let rt = shared()
        warm(rt)
        let path = try list(rt, "inner")
        #expect(rt.virtualLists[path]?.nested == true)
        for i in 1...8 {
            tick(rt, at: 0.02 + Double(i) / 60)
            #expect(rt.virtualLists[path] != nil)
            #expect(rt.recentVirtuals.lookup(path) == nil)
        }
        #expect(rt.state.noBuilds)
        rt.update(at: 0.2) { s, _ in s.outerNote.value = 7 }
        _ = rt.frame(at: 0.2)
        #expect(rt.state.outerBuilds > 0)
        #expect(rt.elements().contains { $0.text == "Outer-0 note=7" })
        #expect(rt.state.innerMemos == 0)
        rt.state.reset()
        rt.update(at: 0.25) { s, _ in s.note.value = 42 }
        _ = rt.frame(at: 0.25)
        #expect(rt.state.innerBuilds > 0)
        #expect(rt.state.innerMemos == 1)
        #expect(rt.elements().contains { $0.text == "Step-0 n=42" })
        rt.settleAll()
        _ = rt.frame(at: 0.26)
        rt.state.reset()
        tick(rt, at: 0.27)
        #expect(rt.state.noBuilds)
        rt.update(at: 0.30) { s, tx in
            s.tick.value += 1
            tx.scrollToInstant("feed", x: 0, y: 3_200)
        }
        _ = rt.frame(at: 0.30)
        rt.settleAll()
        _ = rt.frame(at: 0.35)
        #expect(rt.virtualLists[path] == nil)
        #expect(!rt.memo.observesTrackedCell(rt.state.note.id))
    }

    @Test func rawTrackedChangesInsidePlainMemoRebuildNestedRows() throws {
        let rt = shared(explicitMemo: true)
        rt.state.note.value = 1
        warm(rt)
        #expect(rt.elements().contains { $0.text == "Step-0 n=1" })
        rt.update(at: 0.03) { s, _ in s.note.value = 99 }
        _ = rt.frame(at: 0.03)
        #expect(rt.state.innerBuilds > 0)
        #expect(rt.elements().contains { $0.text == "Step-0 n=99" })
    }

    @Test func nestedHeightInputsUseTheCurrentCrossAxisBound() throws {
        let rt = shared(innerKnownHeights: true)
        warm(rt)
        tick(rt, at: 0.03)
        #expect(rt.state.noBuilds)
        #expect(rt.state.heightCalls == 0)
        rt.update(at: 0.04) { s, _ in s.width.value = 280 }
        _ = rt.frame(at: 0.04)
        #expect(rt.state.heightCalls > 0)
    }

    private func splitWindow(measured: Bool = false, innerHeight: Float = 150) -> Runtime<State> {
        Runtime(state: State(), viewport: Vec2(440, 400), pixelScale: 1) { s, _ in
            let content: View = region("split") {
                let a: View = col().key("vp-a").size(140, 340).scroll(stickBottom: false).child(
                    col().key("list-a").wFull().growth(.default)
                        .virtualRows(200, 20, key: { _, i in "a-\(i)" }) { state, i -> View in
                            state.siblingBuilds += 1
                            return text("a \(i)").h(20)
                        })
                let rows: View = col().key("outer").wFull().growth(.default)
                    .virtualRows(2, 150, key: { _, i in "o-\(i)" }) { app, i -> View in
                        app.outerBuilds += 1
                        if i == 0 {
                            var log: View = col().key("log").wFull().growth(.default)
                                .virtualRows(150, 20, key: { _, i in "line-\(i)" }) { app, j -> View in
                                    app.innerBuilds += 1
                                    return text("log \(j)").h(20)
                                }
                            if measured {
                                log = log.virtualRowHeights { app, _ in
                                    app.heightCalls += 1
                                    return app.tall.value ? 60 : nil
                                }.virtualRowHeightsVersion(1)
                            }
                            return col().wFull().h(innerHeight).scroll(stickBottom: false).child(log)
                        }
                        return col().wFull().h(150).scrollXY().child(
                            col().key("diff").w(720).shrink(0).growth(.default)
                                .virtualRows(150, 20, key: { state, j in "kg-\(state.tab.value)-\(j)" }) { app, j -> View in
                                    app.neighbourBuilds += 1
                                    return text("diff \(j)").h(20)
                                })
                    }
                let b: View = col().key("vp-b").size(300, 340).scroll(stickBottom: false).child(rows)
                return row().size(440, 340).children([a, b])
            }
            return col().sizeFull().child(text("c=\(s.tick.value)").h(20)).child(content)
        }
    }

    private func scroll(
        _ target: String, in rt: Runtime<State>, at t: Double, x: Float = 0, y: Float = 0
    ) {
        rt.update(at: t) { s, tx in
            s.tick.value += 1
            tx.scrollToInstant(target, x: x, y: y)
        }
        _ = rt.frame(at: t)
    }

    @Test func independentScrollAndTwoAxisWindowsStayIndependent() throws {
        let rt = splitWindow()
        warm(rt)
        let log = try list(rt, "log")
        let diff = try list(rt, "diff")
        #expect(rt.virtualLists[log]?.nested == false)
        #expect(rt.virtualLists[diff]?.nested == false)
        tick(rt, at: 0.03)
        #expect(rt.state.noBuilds)
        scroll("o-1", in: rt, at: 0.04, x: 180)
        #expect(rt.scrollOffset(forKey: "o-1").x > 100)
        #expect(rt.state.noBuilds)
        scroll("o-0", in: rt, at: 0.05, y: 1_200)
        #expect(rt.state.innerBuilds > 0)
        #expect((rt.virtualLists[log]?.lastMountedRange.lowerBound ?? 0) > 20)
        rt.settleAll()
        _ = rt.frame(at: 0.06)
        rt.state.reset()
        tick(rt, at: 0.07)
        #expect(rt.state.noBuilds)
    }

    @Test func siblingScrollingKeepsTheOtherWindowAndItsNestedLists() throws {
        let rt = splitWindow()
        warm(rt)
        let log = try list(rt, "log")
        scroll("vp-a", in: rt, at: 0.1, y: 1_800)
        #expect(rt.state.siblingBuilds > 0)
        #expect(rt.state.outerBuilds == 0)
        #expect(rt.state.innerBuilds == 0)
        #expect(rt.state.neighbourBuilds == 0)
        #expect(rt.virtualLists[log] != nil)
        scroll("o-0", in: rt, at: 0.2, y: 1_100)
        #expect(rt.state.innerBuilds > 0)
    }

    @Test(arguments: [Float(100), 150])
    func allNilVersionedHeightsAndUnversionedKeysRetainTheirReads(innerHeight: Float) throws {
        let rt = splitWindow(measured: true, innerHeight: innerHeight)
        warm(rt)
        let log = try list(rt, "log")
        let diff = try list(rt, "diff")
        let first = try #require(rt.virtualLists[log])
        let before = first.computeOffsets(estimated: 20).prefix.wide(150)
        tick(rt, at: 0.03)
        #expect(rt.state.noBuilds)
        #expect(rt.state.heightCalls == 0)
        rt.update(at: 0.04) { s, _ in s.tall.value = true }
        _ = rt.frame(at: 0.04)
        #expect(rt.state.heightCalls >= 150)
        let taller = try #require(rt.virtualLists[log])
        #expect(taller.computeOffsets(estimated: 20).prefix.wide(150) > before + 1_000)
        // The taller window needs more than one overscan budget
        // interval. Drive its scheduled resume as a host would. A pause
        // with a timer still pending is not the final mounted window.
        for i in 1...80 {
            _ = rt.frame(at: 0.04 + Double(i) / 60)
            if !rt.isAnimating && rt.nextWakeDeadline(after: rt.currentTime) == nil { break }
        }
        #expect(rt.nextWakeDeadline(after: rt.currentTime) == nil)
        #expect(rt.nextWakeDeadline == nil)
        #expect(!rt.isAnimating)
        // The reference test uses a 100-point viewport. For the larger
        // Swift fixture, explicitly finish its last two overscan rows
        // beyond the automatic refill threshold before testing reuse.
        if innerHeight > 100 {
            rt.settleAll()
            _ = rt.frame(at: 1.45)
        }
        tick(rt, at: 1.5)
        let settled = try #require(rt.virtualLists[log])
        #expect(settled.lastMountedRange == 0..<Int((innerHeight * 3 / 20).rounded(.up)))
        rt.state.reset()
        tick(rt, at: 1.6)
        #expect(rt.state.outerBuilds == 0)
        #expect(rt.state.innerBuilds == 0)
        #expect(rt.state.neighbourBuilds == 0)
        #expect(rt.state.siblingBuilds == 0)
        #expect(rt.state.heightCalls == 0)
        rt.update(at: 1.7) { s, _ in s.tab.value = 1 }
        _ = rt.frame(at: 1.7)
        #expect(rt.state.neighbourBuilds > 0)
        #expect(rt.virtualLists[diff]?.lastKeys.first == "kg-1-0")
    }

    @Test func pinnedTabFillsIncrementallyThroughOuterMemoHits() throws {
        let rt = Runtime(state: State(), viewport: Vec2(480, 400), pixelScale: 1) { app, _ in
            let pane: View = region("pane") {
                let list: View = col().key("outer").wFull().growth(.default)
                    .virtualRows(10, 320, key: { _, i in "o-\(i)" }) { state, i -> View in
                        state.outerBuilds += 1
                        if i != 0 { return text("Outer \(i)").h(32) }
                        let tab = state.tab.value
                        let items: View = col().key("inner-\(tab)").wFull().growth(.default)
                            .virtualRows(100, 30, key: { _, j in "t\(tab)-r\(j)" }) { state, j -> View in
                                state.innerBuilds += 1
                                return text("T\(tab) R\(j)").h(30)
                            }
                        return col().wFull().h(300).scroll(stickBottom: true).child(items)
                    }
                return col().wFull().grow().minH(0).scroll(stickBottom: false).child(list)
            }
            return col().sizeFull().child(text("c=\(app.tick.value)").h(20)).child(pane)
        }
        warm(rt)
        rt.update(at: 0.03) { s, tx in s.tab.value = 1; tx.settle() }
        _ = rt.frame(at: 0.03)
        let path = try list(rt, "inner-1")
        #expect(rt.isAnimating)
        #expect(rt.virtualLists[path]?.lastMountedRange == 89..<100)
        #expect(rt.virtualLists[path]?.wantsMoreFrames == true)
        #expect(rt.contentHeight() > 0)
        #expect(rt.virtualLists[path]?.wantsMoreFrames == true)
        tick(rt, at: 0.04)
        #expect(rt.virtualLists[path]?.lastMountedRange == 84..<100)
        #expect(rt.virtualLists[path]?.wantsMoreFrames == true)
        #expect(rt.isAnimating)
        for i in 1...10 { _ = rt.frame(at: 0.04 + Double(i) / 120) }
        #expect(rt.virtualLists[path]?.lastMountedRange == 68..<100)
        #expect(rt.virtualLists[path]?.wantsMoreFrames == false)
        rt.state.reset()
        tick(rt, at: 0.20)
        #expect(rt.state.noBuilds)
    }

    @Test func threeLevelsInvalidateOnReadOrScrollPolicyAndKeepOffscreenEditors() throws {
        let rt = Runtime(state: State(), viewport: Vec2(480, 400), pixelScale: 1) { app, _ in
            let outer: View = region("outer") {
                col().key("outer").wFull().growth(.default)
                    .virtualRows(2, 180, key: { _, i in "outer-\(i)" }) { state, i -> View in
                        state.outerBuilds += 1
                        if i == 1 {
                            return col().wFull().child(col().key("shared").wFull().growth(.default)
                                .virtualRows(10, 20, key: { _, j in "s-\(j)" }) { _, j in text("S\(j)").h(20) })
                        }
                        let mid: View = col().key("mid").wFull().growth(.default)
                            .virtualRows(20, 60, key: { _, m in "m-\(m)" }) { app, m -> View in
                                app.neighbourBuilds += 1
                                if m > 0 { return text("M \(m)").h(24) }
                                let deep: View = col().key("deep").wFull().growth(.default)
                                    .virtualRows(120, 20, key: { _, n in "d-\(n)" }) { app, n -> View in
                                        app.innerBuilds += 1
                                        if n > 0 { return text("D \(n)").h(20) }
                                        return row().h(20).child(text("Deep=\(app.note.value)"))
                                            .child(textInput(key: "deep-input", \State.editor).size(100, 20))
                                    }
                                return col().wFull().child(deep)
                            }
                        return col().wFull().h(150).scroll(stickBottom: false).child(mid)
                    }
            }
            return col().sizeFull().child(text("c=\(app.tick.value)").h(20))
                .child(col().wFull().grow().minH(0).scroll(stickBottom: app.stick.value).child(outer))
        }
        warm(rt)
        let mid = try list(rt, "mid")
        let deep = try list(rt, "deep")
        #expect(rt.virtualLists[mid]?.nested == false)
        #expect(rt.virtualLists[deep]?.nested == true)
        tick(rt, at: 0.03)
        #expect(rt.state.noBuilds)
        rt.update(at: 0.04) { s, _ in s.note.value = 9 }
        _ = rt.frame(at: 0.04)
        #expect(rt.state.innerBuilds > 0)
        #expect(rt.elements().contains { $0.text == "Deep=9" })
        rt.state.reset()
        rt.update(at: 0.05) { s, _ in s.stick.value = true }
        _ = rt.frame(at: 0.05)
        #expect(rt.state.outerBuilds > 0)
        rt.update(at: 0.06) { s, tx in s.stick.value = false; tx.focus("deep-input") }
        _ = rt.frame(at: 0.06)
        #expect(rt.focusedKey == "deep-input")
        scroll("outer-0", in: rt, at: 0.08, y: 1_800)
        rt.settleAll()
        _ = rt.frame(at: 0.09)
        #expect(rt.element(byKey: "deep-input") == nil)
        tick(rt, at: 0.1)
        _ = rt.keyDown(KeyEvent(key: .text("Z")), at: 0.11)
        _ = rt.frame(at: 0.12)
        #expect(rt.state.editor.text.contains("Z"))
    }
}
