// rune/src/runtime/commit/remount/boundary/reads_tests.rs
import Testing
@testable import Rune

#if DEBUG
@MainActor
@Suite("Virtual list layout read admission")
struct RemountReadParityTests {
    private enum Scenario {
        case projection, unprojected, movingWidth, exterior, shadowed, overlay, nestedScroller, stickyAncestor, focused
    }

    private func make(_ mode: Scenario, full: Bool) -> Runtime<Void> {
        let rt = Runtime(state: (), viewport: Vec2(400, 300), pixelScale: 1.25) { _, cx in
            let width = cx.layoutWith("rows") { $0[2] } ?? 0
            if mode == .unprojected { _ = cx.layout("rows") }
            if mode == .exterior || mode == .shadowed { _ = cx.layout("later") }
            var list: El<Void> = col().key("rows").growth().virtualRows(
                count: 300, estimatedRowHeight: 28, key: { _, i in "row-\(i)" }
            ) { _, i in
                var row: El<Void> = el().size(80 + Float(i), 28)
                if mode == .shadowed && i >= 40 { row = row.child(el().key("later").size(14, 4)) }
                if mode == .nestedScroller { row = row.scroll() }
                return row
            }
            list = mode == .movingWidth ? list.selfStart() : list.wFull()
            var port: El<Void> = col().key("vp").grow(1).minH(0).scroll(stickBottom: false).child(list)
            if mode == .focused { port = port.focusable(true) }
            let indicator: El<Void> = el().key("indicator").size(width, 32)
            var exterior: El<Void> = el().key("later").size(14, 8)
            if mode == .overlay { exterior = exterior.overlayTarget("pop") }
            if mode == .movingWidth {
                return col().size(400, 300).child(indicator).child(port.wFull())
            }
            var box: El<Void> = col().wFull().grow(1).minH(0).child(port.pin(top: 0, right: 0, bottom: 0, left: 0))
            if mode == .stickyAncestor { box = box.stickyTop(0) }
            return col().size(400, 300).child(indicator).child(box).child(exterior)
        }
        rt.retainedLayout.boundary.forceFullSolve = full
        return rt
    }

    private func exercise(_ mode: Scenario) throws -> FrameStats {
        let rt = make(mode, full: false), reference = make(mode, full: true)
        var t = 0.0
        func step() {
            _ = rt.frame(at: t)
            _ = reference.frame(at: t)
            t += 1.0 / 60
        }
        step()
        for _ in 0..<25 where rt.isAnimating || reference.isAnimating { step() }
        if mode == .focused {
            for candidate in [rt, reference] { candidate.update { _, tx in tx.focus("vp") } }
            step()
            #expect(rt.focusedKey == "vp")
        }
        let initial = try #require(rt.flatNodes.first { $0.key == "rows" }?.localSize.x)
        for _ in 0..<16 {
            for candidate in [rt, reference] {
                candidate.wheel(WheelEvent(dy: -110), at: Vec2(190, 150), now: t)
            }
            step()
            try #require(rt.flatNodes.count == reference.flatNodes.count)
            for (a, b) in zip(rt.flatNodes, reference.flatNodes) {
                try #require(a.nodeId == b.nodeId && a.localSize == b.localSize && a.targetRect == b.targetRect,
                             "\(mode) \(a.path) \(a.targetRect) vs \(b.targetRect)")
            }
        }
        if mode == .movingWidth {
            let list = try #require(rt.flatNodes.first { $0.key == "rows" })
            let indicator = try #require(rt.flatNodes.first { $0.key == "indicator" })
            #expect(list.localSize.x > initial)
            #expect(indicator.localSize.x.bitPattern == list.localSize.x.bitPattern)
        }
        if mode != .movingWidth { #expect(rt.stats.remounts > 0) }
        let reasons = rt.stats.remountBlockers.crossBoundaryReasons
        let total = reasons.layoutRead + reasons.scrollportState + reasons.exteriorHazard +
            reasons.interiorHazard + reasons.ancestorHazard + reasons.overlayPortal + reasons.shadowCheck
        #expect(total == rt.stats.remountBlockedCrossBoundary)
        return rt.stats
    }

    @Test func aStableListProjectionAndUnshadowedExteriorPermitBoundedSolves() throws {
        for mode in [Scenario.projection, .exterior, .focused] {
            let stats = try exercise(mode)
            #if !BaselineTaffy
            #expect(stats.boundedRemounts > 0, "\(mode), \(stats.remountBlockers)")
            #endif
        }
    }

    @Test func changedWidthAndWholeRectSubscribersFallBackBeforePublishing() throws {
        for mode in [Scenario.movingWidth, .unprojected] {
            let stats = try exercise(mode)
            #if !BaselineTaffy
            #expect(stats.remountBlockers.crossBoundaryReasons.layoutRead > 0, "\(mode), \(stats.remountBlockers)")
            #endif
        }
    }

    @Test func incomingRowsCannotShadowALaterExteriorTarget() throws {
        let stats = try exercise(.shadowed)
        #if !BaselineTaffy
        #expect(stats.remountBlockers.crossBoundaryReasons.shadowCheck > 0, "\(stats.remountBlockers)")
        #endif
    }

    @Test func rejectingEachHazardCountsOnlyTheFirstReason() throws {
        for mode in [Scenario.overlay, .nestedScroller, .stickyAncestor] {
            let stats = try exercise(mode)
            #if !BaselineTaffy
            let reasons = stats.remountBlockers.crossBoundaryReasons
            switch mode {
            case .overlay: #expect(reasons.overlayPortal > 0, "\(stats.remountBlockers)")
            case .nestedScroller: #expect(reasons.interiorHazard > 0, "\(stats.remountBlockers)")
            case .stickyAncestor: #expect(reasons.ancestorHazard > 0, "\(stats.remountBlockers)")
            default: break
            }
            #endif
        }
    }
}
#endif
