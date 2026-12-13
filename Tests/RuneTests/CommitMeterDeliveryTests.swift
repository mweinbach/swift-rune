#if DEBUG
import Testing
import RuneMotion
@testable import Rune

@Suite("Commit warnings from mounted elements", PerfWarningScope())
struct CommitMeterDeliveryTests {
    private func rows(
        _ watch: (El<Int>, Int) -> El<Int> = { element, _ in element }
    ) -> El<Int> {
        var list: El<Int> = col().key("rows").wFull()
        for index in 0..<40 {
            let element: El<Int> = row().key("r\(index)").wFull().h(20).shrink(0).bg(.white)
            list = list.child(watch(element, index))
        }
        return col().size(200, 200)
            .child(col().key("scroll").size(200, 200).scroll(stickBottom: false).child(list))
    }

    private func runtime(_ view: @escaping Runtime<Int>.ViewFn) -> Runtime<Int> {
        let rt = Runtime(state: 0, viewport: Vec2(200, 200), pixelScale: 1, view: view)
        _ = rt.frame(at: 0)
        _ = rt.frame(at: 1.0 / 120.0)
        return rt
    }

    private func scroll(_ rt: Runtime<Int>) -> [String] {
        for index in 2..<22 {
            let now = Double(index) / 120.0
            rt.wheel(WheelEvent(dx: 0, dy: -4), at: Vec2(100, 100), now: now)
            _ = rt.frame(at: now)
        }
        return PerfWarn.takeTestLog().filter { $0.contains("of a scroll") }
    }

    @Test func scrollFramesAttributePollAndHandlerCommitSites() throws {
        let polling = runtime { _, _ in rows() }
        polling.poll = { state, _, _ in state += 1; return true }
        let pollWarnings = scroll(polling)
        try #require(pollWarnings.count == 1)
        #expect(pollWarnings[0].contains("`poll` returned true"))

        for live in [false, true] {
            PerfWarn.resetForTesting()
            let rt = runtime { _, _ in
                rows { r, i in
                    guard i == 3 else { return r }
                    return r.onLayoutTx { n, _, tx in
                        n += 1
                        if live { tx.liveOnly() }
                    }
                }
            }
            let layoutWarnings = scroll(rt)
            if live {
                #expect(layoutWarnings.isEmpty)
            } else {
                try #require(layoutWarnings.count == 1)
                #expect(layoutWarnings[0].contains("on_layout_tx"))
                #expect(layoutWarnings[0].contains("r3"))
                #expect(layoutWarnings[0].contains("CommitMeterDeliveryTests.swift:"))
                #expect(layoutWarnings[0].contains("live_only"))
            }
        }
    }

    @Test func movingWindowLayoutReadNamesTheCallerAndTarget() throws {
        let rt = runtime { _, cx in
            _ = cx.windowLayout("r5")
            return rows()
        }
        let messages = scroll(rt)
        try #require(messages.count == 1)
        #expect(messages[0].contains("window_layout"))
        #expect(messages[0].contains("read of \"r5\" at "))
        #expect(messages[0].contains("CommitMeterDeliveryTests.swift:"))
        #expect(messages[0].contains("layout_size"))
    }

    @Test func onlyCommittingHoverCallbacksCountTowardTheRowWarning() throws {
        for live in [true, false] {
            PerfWarn.resetForTesting()
            let rt = runtime { _, _ in
                rows { r, i in
                    r.onHoverChange { selected, inside, tx in
                        selected = inside ? i : -1
                        if live { tx.liveOnly() }
                    }
                }
            }
            for row in 0..<10 {
                let now = Double(row + 2) / 120
                rt.pointerMove(to: Vec2(100, Float(row * 20 + 10)), at: now)
                _ = rt.frame(at: now)
            }
            let messages = PerfWarn.takeTestLog().filter { $0.contains("for 8 elements") }
            if live {
                #expect(messages.isEmpty)
            } else {
                try #require(messages.count == 1)
                #expect(messages[0].contains("on_hover_change"))
                #expect(messages[0].contains("CommitMeterDeliveryTests.swift:"))
                #expect(messages[0].contains("El::hover"))
            }
        }
    }

    @Test func instantScrollingWarnsOnlyForViewRebuilds() throws {
        for committing in [false, true] {
            PerfWarn.resetForTesting()
            let rt = runtime { _, _ in rows() }
            rt.poll = { n, _, tx in
                n += 10
                tx.scrollToInstant("scroll", x: 0, y: Float(n))
                tx.wakeAfter(0)
                return committing
            }
            for i in 2..<14 { _ = rt.frame(at: Double(i) / 120) }
            let warnings = PerfWarn.takeTestLog().filter { $0.contains("an instant scroll") }
            #expect(warnings.count == (committing ? 1 : 0))
            if committing {
                let warning = try #require(warnings.first)
                #expect(warning.contains("\"scroll\""))
                #expect(warning.contains("scroll_to_with"))
            }
        }
    }

    private struct VirtualState {
        var seen: Range<Int>?
        let commit: Bool
    }

    @Test func remountsDoNotCountButChangesToVisibleRowsCanCommit() throws {
        for committing in [false, true] {
            PerfWarn.resetForTesting()
            let viewport = committing ? "vp-virtual-commit" : "vp-virtual-quiet"
            let rt = Runtime(state: VirtualState(commit: committing), viewport: Vec2(200, 200), pixelScale: 1) { _, _ in
                let list: El<VirtualState> = col().key("list").wFull().growth()
                    .virtualRows(count: 1000, estimatedRowHeight: 20, key: { _, i in "r\(i)" }) { _, _ in
                        row().wFull().h(20)
                    }
                    .onVisibleRows { state, range in
                        let changed = state.seen != range
                        state.seen = range
                        return state.commit && changed
                    }
                return col().size(200, 200)
                    .child(col().key(viewport).size(200, 200).scroll(stickBottom: false).child(list))
            }
            for i in 0...10 { _ = rt.frame(at: Double(i) / 120) }
            let beforeViews = rt.presentViewCommits()
            let beforeCommits = rt.commitCount
            for index in 1...10 {
                _ = rt.updateIf { _, tx in
                    tx.scrollToInstant(viewport, x: 0, y: 1250 * Float(index))
                    return false
                }
                _ = rt.frame(at: Double(index + 10) / 120)
            }
            #expect(rt.state.seen != nil)
            #expect(rt.presentViewCommits() - beforeViews == (committing ? 10 : 0))
            let notices = PerfWarn.takeTestLog()
            if committing {
                let instant = notices.filter { $0.contains("an instant scroll") }
                try #require(instant.count == 1)
                #expect(instant[0].contains("\"vp-virtual-commit\""))
                #expect(notices.filter { $0.contains("of a scroll") && $0.contains("on_visible_rows") }.count == 1)
            } else {
                #expect(rt.commitCount - beforeCommits == 10)
                #expect(!notices.contains { $0.contains("of a scroll") || $0.contains("an instant scroll") })
            }
        }
    }
}
#endif
