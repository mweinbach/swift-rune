// crates/rune/src/runtime/commit/remount/boundary_multi_tests.rs
import Testing
import RuneMotion
@testable import Rune

#if DEBUG
@MainActor
@Suite("Bounded remount with live exterior dimensions")
struct RemountExteriorLiveSizeTests {
    private struct Model {
        let width = Live<Float>(140)
        let height = Live<Float>(18)
        var smooth: Bool
    }

    private typealias App = Runtime<Model>

    private func make(smooth: Bool, full: Bool) -> App {
        let rt = App(state: Model(smooth: smooth), viewport: Vec2(520, 300)) { state, _ in
            var sidebar: El<Model> = col().key("sidebar").w(140).hFull().child(text("Sidebar"))
            sidebar = state.smooth ? sidebar.liveWidth(state.width.smooth(Spring(duration: 0.25, bounce: 0)))
                                   : sidebar.liveWidth(state.width)
            let header: El<Model> = row().key("hdr").wFull().h(36)
                .child(sidebar).child(el().key("badge").w(48).h(18).liveHeight(state.height))
                .child(row().grow(1).minW(0).hFull().child(text("Header")))
            let list: El<Model> = col().key("rows").wFull().growth(.default).virtualRows(
                count: 300, estimatedRowHeight: 28, key: { _, i in "ext-live-\(i)" }
            ) { _, i in row().wFull().h(28).child(text("Row \(i)")) }
            return col().size(520, 300).child(header)
                .child(col().key("vp").wFull().grow(1).minH(0).scroll(stickBottom: false).child(list))
        }
        rt.setWheelGlide(false)
        rt.retainedLayout.boundary.forceFullSolve = full
        _ = rt.frame(at: 0)
        for tick in 1...60 where rt.isAnimating || rt.hasPendingCommit {
            _ = rt.frame(at: Double(tick) / 120)
        }
        return rt
    }

    private func scrollAndCompare(_ rt: App, _ full: App, _ delta: Float) throws {
        for app in [rt, full] {
            app.wheel(WheelEvent(dx: 0, dy: delta), at: Vec2(260, 180), now: app.currentTime)
            _ = app.frame(at: app.currentTime + 1 / 120)
        }
        try #require(rt.flatNodes.count == full.flatNodes.count)
        for (node, other) in zip(rt.flatNodes, full.flatNodes) {
            if node.path != other.path || node.localRect != other.localRect || node.targetRect != other.targetRect
                || node.contentSize != other.contentSize || node.parentIndex != other.parentIndex {
                Issue.record("Geometry mismatch at \(node.path), expected \(other.path)")
                return
            }
        }
    }

    @Test func restingExteriorAdmitsBoundedLayoutAndKeepsExactGeometry() throws {
        let rt = make(smooth: false, full: false)
        let full = make(smooth: false, full: true)
        let before = rt.stats
        for _ in 0..<8 { try scrollAndCompare(rt, full, -150) }
        #expect(rt.stats.remounts > before.remounts)
        #if !BaselineTaffy
        #expect(rt.stats.boundedRemounts > before.boundedRemounts)
        #expect(rt.stats.remountBlockedCrossBoundary == before.remountBlockedCrossBoundary)
        #endif
    }

    @Test(arguments: [false, true])
    func dirtyOrMovingSizeNeedsFullSolveUntilSettled(smooth: Bool) throws {
        let rt = make(smooth: smooth, full: false)
        let full = make(smooth: smooth, full: true)
        let before = rt.stats
        for tick in 1...4 {
            rt.state.width.set(140 + Float(tick * 8))
            full.state.width.set(140 + Float(tick * 8))
            try scrollAndCompare(rt, full, -300)
        }
        #if !BaselineTaffy
        #expect(rt.stats.boundedRemounts == before.boundedRemounts)
        #expect(rt.stats.remountBlockers.crossBoundaryReasons.exteriorHazard >
                before.remountBlockers.crossBoundaryReasons.exteriorHazard)
        #endif
        for app in [rt, full] {
            for _ in 0..<150 { _ = app.frame(at: app.currentTime + 1 / 120) }
        }
        let settled = rt.stats
        for _ in 0..<8 { try scrollAndCompare(rt, full, -150) }
        #if !BaselineTaffy
        #expect(rt.stats.boundedRemounts > settled.boundedRemounts)
        #endif
    }
}
#endif
