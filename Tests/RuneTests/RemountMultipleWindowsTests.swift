// crates/rune/src/runtime/commit/remount/boundary_multi_tests.rs
import Testing
import RuneMotion
@testable import Rune

#if DEBUG
@MainActor
@Suite("Scrollport-scoped virtual windows")
struct RemountMultipleWindowsTests {
    private final class Items: WindowedVirtualItems {
        var generation: UInt64 = 0
        var order: [String]
        init(_ name: String, count: Int = 2) { order = (0..<count).map { "\(name)-\($0)" } }
        func version() -> UInt64 { generation }
        func keys() -> [String] { order }
        func build(_ key: String) -> El<Model> {
            row().wFull().h(22).child(text(key).font(TextStyle(size: 12)))
        }
        func append(_ name: String) {
            generation += 1
            order.append("\(name)-\(order.count)")
        }
    }

    private final class SettledItems: WindowedVirtualItems {
        func version() -> UInt64 { 1 }
        func keys() -> [String] { ["acc-0", "acc-1", "acc-2"] }
        func build(_ key: String) -> El<Model> { row().wFull().h(20).child(text(key)) }
    }

    private struct Model {
        let settled = SettledItems()
        let nested = Items("ni")
        let sibling = Items("si")
    }

    private typealias App = Runtime<Model>

    private func pair(
        _ size: Vec2, _ view: @escaping (Model) -> El<Model>
    ) -> (App, App) {
        func build(forceFull: Bool) -> App {
            let rt = App(state: Model(), viewport: size, pixelScale: 1) { state, _ in view(state) }
            rt.setWheelGlide(false)
            rt.retainedLayout.boundary.forceFullSolve = forceFull
            for i in 0..<60 {
                _ = rt.frame(at: Double(i) / 60)
                if !rt.isAnimating && rt.nextWakeDeadline == nil { break }
            }
            return rt
        }
        return (build(forceFull: false), build(forceFull: true))
    }

    private func compare(_ candidate: App, _ reference: App) throws {
        let live = candidate.renderFrame(at: candidate.currentTime + 1 / 60)
        let full = reference.renderFrame(at: reference.currentTime + 1 / 60)
        try #require(candidate.flatNodes.count == reference.flatNodes.count)
        for (a, b) in zip(candidate.flatNodes, reference.flatNodes) {
            if a.path != b.path || a.nodeId != b.nodeId || a.parentIndex != b.parentIndex ||
                a.targetRect != b.targetRect || a.localRect != b.localRect ||
                a.contentSize != b.contentSize || a.localSize != b.localSize || a.firstBaseline != b.firstBaseline {
                Issue.record("Layout differs at \(a.path) with \(a.targetRect) vs \(b.targetRect), baseline \(String(describing: a.firstBaseline)) vs \(String(describing: b.firstBaseline))")
                return
            }
        }
        try #require(live.instances.count == full.instances.count)
        let equalInk = zip(live.instances, full.instances).allSatisfy {
            $0.params == $1.params && $0.rect == $1.rect && $0.fill == $1.fill && $0.clip == $1.clip
        }
        #expect(equalInk)
    }

    @Test func versionOnlyRemountAvoidsTheSolverAndDoesNotCountAsBounded() throws {
        let (rt, full) = pair(Vec2(400, 260)) { state in
            let items: El<Model> = col().key("items").wFull().virtualItems(state.sibling)
            let port = col().key("vp").wFull().grow(1).minH(0).scroll(stickBottom: false).child(items)
            return col().size(400, 260)
                .child(row().key("hdr").wFull().h(32).child(text("Header"))).child(port)
        }
        let before = rt.stats
        for app in [rt, full] { app.state.sibling.generation += 1 }
        try compare(rt, full)
        let stats = rt.stats
        #expect(stats.rebuilds == before.rebuilds)
        #expect(stats.remounts == before.remounts + 1)
        #expect(stats.boundedRemounts == before.boundedRemounts)
        #expect(stats.remountBlockers.multiOrItems == before.remountBlockers.multiOrItems)
        #if !BaselineTaffy
        #expect(stats.layoutCommitKind == "remount_empty")
        #expect(stats.layoutSolverVisits == 0)
        #expect(stats.layoutPlacedNodes == 0)
        #endif
    }

    @Test func emptyRemountStillResolvesAnAnchorThatScrolled() throws {
        let (rt, full) = pair(Vec2(400, 220)) { state in
            var port: El<Model> = col().key("vp").wFull().h(220).scroll(stickBottom: false)
            for i in 0..<16 {
                var line: El<Model> = row().wFull().h(28).child(text("Line \(i)"))
                if i == 4 { line = line.key("anchor-row") }
                port = port.child(line)
            }
            port = port.child(col().key("items").wFull().virtualItems(state.sibling))
            return col().size(400, 220).child(port).child(el().key("tip").size(80, 20).above("anchor-row", gutter: 4))
        }
        let y = try #require(rt.flatNodes.first { $0.key == "tip" }).targetRect.y
        for app in [rt, full] {
            app.wheel(WheelEvent(dy: -40), at: Vec2(200, 100), now: app.currentTime)
        }
        try compare(rt, full)
        let before = rt.stats
        for app in [rt, full] { app.state.sibling.generation += 1 }
        try compare(rt, full)
        let newY = try #require(rt.flatNodes.first { $0.key == "tip" }).targetRect.y
        #expect(abs(newY - y) > 10)
        #expect(rt.stats.rebuilds == before.rebuilds)
        #expect(rt.stats.remountBlockers.multiOrItems == before.remountBlockers.multiOrItems)
        #expect(rt.stats.layoutCommitKind == "remount_full")
    }

    @Test func horizontalWrapperPreservesIntrinsicHeightInANonstretchingRow() throws {
        let rt = Runtime(state: (), viewport: Vec2(400, 200), pixelScale: 1) { _, _ in
            let strip: El<Void> = row().key("hstrip").grow(1).scrollX()
                .child(el().key("wide-content").size(600, 44))
            let wrapper = strip.wrapScrollArea()
            let bar = row().key("bar").wFull().itemsStart().child(el().size(60, 20))
                .child(wrapper.outer.key("hstrip-outer").child(wrapper.viewport))
            return col().size(400, 200).child(bar)
        }
        _ = rt.frame(at: 0)
        let outer = try #require(rt.flatNodes.first { $0.key == "hstrip-outer" })
        let inner = try #require(rt.flatNodes.first { $0.key == "hstrip" })
        #expect(abs(outer.localSize.y - 44) < 0.001)
        #expect(abs(inner.localSize.y - 44) < 0.001)
        #expect(abs(inner.localSize.x - 340) < 0.001)
    }

    private static func nested(_ model: Model) -> El<Model> {
        let outer: El<Model> = col().key("outer-rows").wFull().growth()
            .virtualOverscan(0.25, 0.1).virtualRows(180, 32, key: { _, i in "turn-\(i)" }) { app, i in
                if i == 0 {
                    let items: El<Model> = col().key("nested-items").wFull().virtualItems(app.nested)
                    return col().wFull().child(el().wFull().h(20).child(text("Turn 0"))).child(items)
                }
                if i == 1 {
                    let nested: El<Model> = col().key("inner-list").wFull().growth()
                        .virtualOverscan(0.25, 0.1).virtualRows(16, 24, key: { _, i in "sub-\(i)" }) { _, j in
                            row().wFull().h(24).child(text("Nested \(j)"))
                        }
                    return col().wFull().child(nested)
                }
                return row().wFull().h(32).child(text("Outer turn \(i)"))
            }
        let sibling: El<Model> = col().key("sib-rows").wFull().growth()
            .virtualOverscan(0.25, 0.1).virtualRows(60, 26, key: { _, i in "sib-\(i)" }) { _, i in
                row().wFull().h(26).child(text("Sibling \(i)"))
            }
        let items: El<Model> = col().key("sib-items").wFull().virtualItems(model.sibling)
        let port: El<Model> = col().key("shared-vp").wFull().grow(1).minH(0).scroll(stickBottom: false)
            .child(items).child(outer).child(sibling)
        let area = port.wrapScrollArea()
        return col().size(480, 320).child(row().key("top-hdr").wFull().h(32).child(text("Header")))
            .child(area.outer.child(area.viewport))
    }

    @Test func simultaneousNestedListsAndItemWindowsShareOneSolve() throws {
        let (rt, full) = pair(Vec2(480, 320), Self.nested)
        func range(_ key: String) throws -> Range<Int> {
            let path = try #require(rt.flatNodes.first { $0.key == key }).path
            return try #require(rt.virtualLists[path]).lastMountedRange
        }
        let start = rt.stats
        var bothMoved = false
        for _ in 0..<3 {
            let outer = try range("outer-rows")
            let inner = try range("inner-list")
            let count = rt.stats.boundedRemounts
            for app in [rt, full] {
                app.wheel(WheelEvent(dy: -150), at: Vec2(240, 180), now: app.currentTime)
            }
            try compare(rt, full)
            let newOuter = try range("outer-rows")
            let newInner = try range("inner-list")
            if newOuter != outer && newInner != inner {
                #if !BaselineTaffy
                #expect(rt.stats.boundedRemounts > count, "\(rt.stats.remountBlockers)")
                #endif
                bothMoved = true
                break
            }
        }
        #expect(bothMoved)
        let before = rt.stats
        for app in [rt, full] {
            app.state.nested.append("ni")
            app.state.sibling.append("si")
        }
        try compare(rt, full)
        #expect(rt.stats.remounts > before.remounts)
        #if !BaselineTaffy
        #expect(rt.stats.boundedRemounts > before.boundedRemounts, "\(rt.stats.remountBlockers)")
        #expect(rt.stats.remountBlockers.multiOrItems == start.remountBlockers.multiOrItems)
        #expect(rt.stats.remountBlockers.boundaryStyle == start.remountBlockers.boundaryStyle)
        #endif
    }

    // Also exercise boundary_fallback_tests.rs with both an indexed list
    // and a settled item window outside the moving scrollport.
    @Test func stationaryListAndItemsOutsideTheViewportStayEligible() throws {
        let (rt, full) = pair(Vec2(640, 320)) { state in
            let side: El<Model> = col().key("side-rows").wFull().growth().virtualRows(
                80, 24, key: { _, i in "s-\(i)" }
            ) { _, i in row().wFull().h(24).child(text("Side \(i)")) }
            let rows: El<Model> = col().key("main-rows").wFull().growth().virtualRows(
                400, 30, key: { _, i in "m-\(i)" }
            ) { _, i in row().wFull().h(i.isMultiple(of: 3) ? 42 : 30).child(text("Main row \(i)")) }
            let sidebar: El<Model> = col().key("side-vp").w(180).hFull().scroll(stickBottom: false).child(side)
            let main: El<Model> = col().key("main-pane").grow(1).minW(0).hFull()
                .child(row().key("main-hdr").wFull().h(32).child(text("Header")))
                .child(col().key("main-vp").wFull().grow(1).minH(0).scroll(stickBottom: false).child(rows))
            let items: El<Model> = col().key("settled-items").w(120).hFull().virtualItems(state.settled)
            return col().size(640, 320)
                .child(row().key("top-bar").wFull().h(28).child(text("Workspace")))
                .child(row().key("body").wFull().grow(1).minH(0).children([sidebar, main, items]))
        }
        let before = rt.stats
        for _ in 0..<16 {
            for app in [rt, full] {
                app.wheel(WheelEvent(dy: -120), at: Vec2(320, 180), now: app.currentTime)
            }
            try compare(rt, full)
        }
        let after = rt.stats
        #expect(after.remounts > before.remounts)
        if rt.retainedLayout.supportsSubtreeLayout {
            #expect(after.boundedRemounts > before.boundedRemounts)
            #expect(after.remountBlockers.multiOrItems == before.remountBlockers.multiOrItems)
            #expect(after.remountBoundaryBlockedTotal == before.remountBoundaryBlockedTotal,
                    "\(after.remountBlockers)")
        }
    }

    @Test func onlySimultaneousChangesAcrossSeparatePanesRequireAFullSolve() throws {
        let (rt, full) = pair(Vec2(480, 240)) { state in
            let a: El<Model> = col().key("vp-a").w(240).hFull().scroll(stickBottom: false)
                .child(col().key("items-a").wFull().virtualItems(state.nested))
            let b: El<Model> = col().key("vp-b").w(240).hFull().scroll(stickBottom: false)
                .child(col().key("items-b").wFull().virtualItems(state.sibling))
            return row().size(480, 240).child(a).child(b)
        }
        for app in [rt, full] { app.state.nested.append("ni") }
        let before = rt.stats
        try compare(rt, full)
        let single = rt.stats
        #if !BaselineTaffy
        #expect(single.boundedRemounts > before.boundedRemounts, "\(single.remountBlockers)")
        #endif
        for app in [rt, full] {
            app.state.nested.append("ni")
            app.state.sibling.append("si")
        }
        try compare(rt, full)
        #expect(rt.stats.boundedRemounts == single.boundedRemounts)
        #expect(rt.stats.remountBlockers.multiOrItems > single.remountBlockers.multiOrItems)
    }
}
#endif
