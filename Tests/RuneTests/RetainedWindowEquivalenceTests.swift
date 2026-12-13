// crates/rune/src/runtime/commit/retained/virtual_splice_tests.rs
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Retained virtual windows compared with full view updates")
struct RetainedWindowEquivalenceTests {
    private final class State {
        let pane = RetainedRegion()
        let width = Live<Float>(320)
        var count = 120
        var revision = 1
        var views = 0
        var named = 0
        var cachedBuilds = 0
    }

    private enum Content {
        case memoRows, articles, autoHeight, readLayout, badEstimate, liveAncestor
    }

    private typealias App = Runtime<State>

    private static func memoRow(_ state: State, _ index: Int) -> El<State> {
        let stamp = index == 2 ? state.revision : 1
        let named: El<State> = memo("label", deps: stamp) {
            state.named += 1
            return text("m\(index):\(stamp)").key("m\(index)").size(120, 28)
        }
        let pure: El<State> = cached((UInt64(index + 1), UInt64(stamp))) {
            state.cachedBuilds += 1
            return text("c\(index):\(stamp)").key("c\(index)").size(120, 28)
        }
        return row().wFull().h(28).bg(.black).child(named).child(pure)
    }

    private func make(_ content: Content) -> App {
        let rt = App(state: State(), viewport: Vec2(320, 240), pixelScale: 1) { state, _ in
            state.views += 1
            let host: El<State> = state.pane.view("pane") { (s: State, cx: inout Cx<State>) in
                let mismatched = content == .badEstimate && s.revision > 1
                let count = s.count
                var rows: El<State> = col().key(mismatched ? "fresh" : "list").wFull().growth()
                    .virtualRows(count, mismatched ? 280 : 28, key: { _, i in "row-\(i)" }) { model, i in
                        if content == .memoRows { return Self.memoRow(model, i) }
                        let label: El<State> = text("Alpha-\(i)-v\(model.revision)").key("text-\(i)").selectable(true)
                        return el().role(.article).label("Article \(i)").wFull().h(28).bg(.black).child(label)
                    }
                if content == .articles {
                    rows = rows.role("feed").label("Messages").virtualRowSetPos { i in (i + 1, count) }
                }
                if mismatched { rows = rows.virtualOverscan(0, 0) }
                let viewport: El<State> = col().key("vp").wFull().h(168).shrink(0).scrollY(stickBottom: false)
                    .child(rows)
                if content == .autoHeight || content == .readLayout {
                    let seen = content == .readLayout ? cx.layout("head")?[3] ?? 0 : 0
                    let head: El<State> = text("\(seen)").key("head").wFull().h(s.revision == 1 ? 20 : 44).shrink(0)
                    return col().wFull().child(head).child(viewport)
                }
                return viewport
            }
            let pane = content == .autoHeight ? host.wFull() : host.size(320, content == .readLayout ? 212 : 168)
            let root: El<State> = col().sizeFull().child(pane).child(el().key("tail").size(320, 20))
            return content == .liveAncestor ? root.liveWidth(state.width) : root
        }
        rt.setWheelGlide(false)
        rt.setPaintKeepStrict(true)
        rt.setPaintKeepCopies(true)
        return rt
    }

    private func compare(_ rt: App, _ full: App, frames: Int = 20) throws {
        for _ in 0..<frames {
            let time = rt.currentTime + 1 / 60
            let a = rt.renderFrame(at: time)
            let b = full.renderFrame(at: time)
            try #require(a.instances == b.instances && a.marks == b.marks)
            try #require(rt.paintKeepMismatches == 0 && full.paintKeepMismatches == 0)
        }
        #expect(rt.lastElements.map(\.path) == full.lastElements.map(\.path))
        #expect(rt.lastElements.map(\.rect) == full.lastElements.map(\.rect))
        #expect(rt.lastElements.map(\.visible) == full.lastElements.map(\.visible))
        #expect(rt.scrollOffset(forKey: "vp") == full.scrollOffset(forKey: "vp"))
        #expect(rt.scrollMax64(forKey: "vp") == full.scrollMax64(forKey: "vp"))
    }

    private func revise(_ rt: App, _ full: App, count: Int) {
        rt.updateRetained { s, tx in
            s.count = count
            s.revision += 1
            s.pane.invalidate()
            tx.instant()
        }
        full.update { s, tx in
            s.count = count
            s.revision += 1
            tx.instant()
        }
    }

    @Test func oneChangedRowRebuildsOnlyItsOwnNamedAndCachedEntries() throws {
        let rt = make(.memoRows), full = make(.memoRows)
        try compare(rt, full)
        let views = rt.state.views, named = rt.state.named, pure = rt.state.cachedBuilds
        let row = try #require(rt.flatNodes.first { $0.key == "row-0" }?.nodeId)
        revise(rt, full, count: 120)
        try compare(rt, full)
        #expect(rt.retainedStats().splices == 1)
        #expect(rt.state.views == views)
        #expect(rt.state.named == named + 1)
        #expect(rt.state.cachedBuilds == pure + 1)
        #expect(rt.flatNodes.first { $0.key == "row-0" }?.nodeId == row)
        #expect(rt.element(byKey: "c2")?.text == "c2:2")
        for _ in 0..<5 {
            for app in [rt, full] {
                app.wheel(WheelEvent(dy: -80), at: Vec2(140, 84), now: app.currentTime)
            }
            try compare(rt, full, frames: 1)
        }
        try compare(rt, full)
        #expect(rt.state.views == views)
        for app in [rt, full] {
            app.update { _, tx in tx.scrollToInstant("vp", x: 0, y: 0) }
        }
        try compare(rt, full)
        revise(rt, full, count: 4)
        try compare(rt, full)
        #expect(rt.retainedStats().splices == 2)
        #expect(rt.memo.liveLen == 8)
        #expect(rt.memo.liveLen == full.memo.liveLen)
    }

    @Test func offscreenSelectionRemainsPinnedAsTheFeedGrows() throws {
        let rt = make(.articles), full = make(.articles)
        try compare(rt, full)
        for app in [rt, full] {
            app.update { _, tx in tx.selectText("text-0", range: 0..<7) }
        }
        try compare(rt, full, frames: 2)
        #expect(rt.selectedText() == "Alpha-0")
        for app in [rt, full] {
            app.update { _, tx in tx.scrollToInstant("vp", x: 0, y: 1_400) }
        }
        try compare(rt, full)
        #expect(rt.selectedText() == "Alpha-0")
        let views = rt.state.views
        revise(rt, full, count: 135)
        try compare(rt, full)
        #expect(rt.retainedStats().splices == 1)
        #expect(rt.state.views == views)
        #expect(rt.selectedText() == "Alpha-0")
        #expect(rt.selectedText() == full.selectedText())
        func feed(_ node: AccessibilityNode) -> AccessibilityNode? {
            if node.id == "list" { return node }
            for child in node.children {
                if let found = feed(child) { return found }
            }
            return nil
        }
        #expect(feed(rt.accessibilitySnapshot())?.sizeOfSet == 135)
    }

    @Test func rejectedChangesRestoreThePriorWindowBeforeAFullPass() throws {
        for mode in [Content.autoHeight, .readLayout, .badEstimate, .liveAncestor] {
            let rt = make(mode), full = make(mode)
            try compare(rt, full)
            for app in [rt, full] {
                app.update { _, tx in tx.scrollToInstant("vp", x: 0, y: 400) }
            }
            try compare(rt, full)
            revise(rt, full, count: 125)
            try compare(rt, full)
            #expect(rt.retainedStats().splices == 0, "Mode \(mode)")
            #expect(rt.retainedStats().fallbacks == 1, "Mode \(mode)")
            #expect(rt.retainedStats().lastFallback == (mode == .liveAncestor ? .unsupportedSubtree : .layoutBoundsChanged))
            #expect(rt.activeVirtualPaths == full.activeVirtualPaths)
            let path = try #require(rt.activeVirtualPaths.first)
            #expect(rt.virtualLists[path]?.lastKeys == full.virtualLists[path]?.lastKeys)
            #expect(rt.virtualLists[path]?.lastMountedRange == full.virtualLists[path]?.lastMountedRange)
        }
    }
}
