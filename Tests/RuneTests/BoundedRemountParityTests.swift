import Testing
@testable import Rune

#if DEBUG
@Suite("Bounded virtual remounts", .serialized)
struct BoundedRemountParityTests {
    enum Mode {
        case inFlow, pinned, sticky, absolute, flex, baseline, intrinsic
        case emptyOverlay, flowOverlay, sizedOverlay, populatedOverlay, duplicateOverlay
        case portal
    }

    final class Counts {
        var views = 0
        var bottom: [Bool] = []
        var far: [Bool] = []
        var clicks = 0
    }

    struct Config {
        var mode: Mode
        var rtl = false
        var tail = false
        var portalRow: Int?
        var editor = TextEdit("Reply")
        let counts = Counts()
    }

    func scene(_ state: Config, _: inout Cx<Config>) -> El<Config> {
        state.counts.views += 1
        let side: El<Config> = col().size(90, 216).key("side").children((0..<75).map {
            text("View \($0)").key("nav-\($0)").wFull().h(18)
        })
        let inspector: El<Config> = col().size(70, 216).key("inspector").children((0..<68).map {
            text("Info \($0)").key("info-\($0)").wFull().h(18)
        })
        let list: El<Config> = col().wFull().key("timeline").growth(.default).virtualRows(
            count: 340, estimatedRowHeight: 34, key: { _, i in "msg-\(i)" }
        ) { model, i in
            let title = i % 3 == 0 ? "A wider diagnostic transcript that wraps into several lines" : "Compact"
            var line: El<Config> = row().wFull().p(4).gap(6)
                .child(el().key("dot").size(14, 14).bg(.white))
                .child(text("\(i) \(title)").key("line").w(176).wrap(.wrap))
            switch model.mode {
            case .sticky: line = line.stickyTop(0)
            case .absolute: line = line.child(el().key("abs").size(4, 4).pin(top: -2, left: -2))
            case .portal where model.portalRow == i:
                line = line.portal("pop", el().key("menu").size(12, 12))
            default: break
            }
            return line
        }
        var port: El<Config> = col().key("viewport").size(240, 216).p(6)
            .border(1, .white).scroll(stickBottom: state.tail)
            .onAtBottomIf { app, at in app.counts.bottom.append(at); return false }
            .onFarFromBottomIf(80) { app, far in app.counts.far.append(far); return false }
            .child(list)
        if state.mode == .flex { port = port.grow() }
        var band: El<Config> = row().key("band").size(400, 216)
        if state.mode == .intrinsic { band = row().key("band").w(400) }
        if state.mode == .baseline { band = band.itemsBaseline() }
        if state.mode == .pinned { band = band.children([side, inspector]) }
        else { band = band.children([side, port, inspector]) }
        var root: El<Config> = col().key("root").size(400, 280)
            .child(row().key("titlebar").size(400, 30)
                .child(text("Workspace").key("caption"))
                .child(el().key("action").size(70, 24).focusable(true).onPress { app in app.counts.clicks += 1 }))
            .child(band)
            .child(row().size(400, 34)
                .child(textInput(key: "composer", \Config.editor).label("Reply").size(260, 32))
                .child(text("Footer").key("status").size(140, 34)))
        let empty: El<Config> = col().key("overlay").overlayTarget("pop").pin(top: 0, right: 0, bottom: 0, left: 0)
        switch state.mode {
        case .pinned: root = root.child(port.pin(top: 30, left: 90))
        case .emptyOverlay, .portal: root = root.child(empty)
        case .flowOverlay: root = root.child(col().size(400, 280).overlayTarget("pop"))
        case .sizedOverlay: root = root.child(col().key("overlay").size(400, 280).overlayTarget("pop").pin(top: 0, left: 0))
        case .populatedOverlay: root = root.child(empty.child(el().size(2, 2)))
        case .duplicateOverlay: root = root.child(empty).child(empty.key("other"))
        default: break
        }
        return state.rtl ? root.dir(.rtl) : root
    }

    private func exercise(
        _ mode: Mode, rtl: Bool = false, scale: Float = 1, tail: Bool = false, steps: Int = 10
    ) throws -> FrameStats {
        let viewport = Vec2(400, 280)
        let live = Runtime(state: Config(mode: mode, rtl: rtl, tail: tail), viewport: viewport, pixelScale: scale, view: scene)
        let full = Runtime(state: Config(mode: mode, rtl: rtl, tail: tail), viewport: viewport, pixelScale: scale, view: scene)
        full.retainedLayout.boundary.forceFullSolve = true
        var t = 0.0
        func tick() {
            t += 1 / 120.0
            _ = live.frame(at: t)
            _ = full.frame(at: t)
        }
        tick()
        for _ in 0..<40 where live.isAnimating || full.isAnimating { tick() }
        let views = live.state.counts.views
        let before = live.stats
        var smaller = false
        for step in 0..<steps {
            let event = WheelEvent(dx: 0, dy: tail ? 123 : -123)
            live.wheel(event, at: Vec2(190, 155), now: t)
            full.wheel(event, at: Vec2(190, 155), now: t)
            tick()
            let stats = live.stats
            if stats.layoutCommitKind == "remount_bounded" {
                if stats.layoutPlacedNodes < full.stats.layoutPlacedNodes &&
                    stats.layoutTextVisitedNodes < full.stats.layoutTextVisitedNodes { smaller = true }
                #expect(stats.layoutNodes == stats.layoutTotalNodes)
            }
            try #require(live.flatNodes.count == full.flatNodes.count)
            for (a, b) in zip(live.flatNodes, full.flatNodes) {
                if a.path != b.path || a.targetRect != b.targetRect || a.localRect != b.localRect ||
                    a.localSize != b.localSize || a.contentSize != b.contentSize ||
                    a.parentIndex != b.parentIndex || a.flow != b.flow {
                    Issue.record("Step \(step) \(mode), RTL=\(rtl), scale=\(scale), \(a.path): \(a.targetRect), expected \(b.targetRect)")
                    return live.stats
                }
            }
            #expect(live.scrollOffset(forKey: "viewport") == full.scrollOffset(forKey: "viewport"))
            #expect(live.state.counts.bottom == full.state.counts.bottom)
            #expect(live.state.counts.far == full.state.counts.far)
        }
        #expect(live.state.counts.views == views)
        #expect(live.stats.remounts > before.remounts)
        #expect(full.stats.boundedRemounts == 0)
        let stats = live.stats
        if stats.boundedRemounts > before.boundedRemounts {
            #expect(smaller, "The bounded trial must save placement and text work.")
        }
        return stats
    }

    @Test func independentBranchMatchesOrdinaryRemountAcrossPositionsAndScales() throws {
        for mode in [Mode.inFlow, .flex, .pinned, .emptyOverlay, .sizedOverlay] {
            for rtl in [false, true] {
                let stats = try exercise(mode, rtl: rtl, scale: rtl ? 1.25 : 2)
                #if !BaselineTaffy
                #expect(stats.boundedRemounts > 0, "\(mode), rtl=\(rtl), \(stats.remountBlockers)")
                #expect(stats.remountBoundaryBlockedTotal == 0)
                #expect(stats.layoutCommitKind == "remount_bounded")
                #endif
            }
        }
    }

    @Test func bottomPinnedAndUnpinnedNotificationsMatchOrdinaryRemount() throws {
        let stats = try exercise(.inFlow, scale: 1.5, tail: true, steps: 14)
        #if !BaselineTaffy
        #expect(stats.boundedRemounts > 0)
        #endif
    }

    @Test func fallbackHazardsCannotPublishTrialGeometry() throws {
        for mode in [Mode.sticky, .absolute, .baseline, .intrinsic, .flowOverlay, .populatedOverlay, .duplicateOverlay] {
            let stats = try exercise(mode, steps: 5)
            #expect(stats.boundedRemounts == 0, "\(mode)")
            #expect(stats.remountBoundaryBlockedTotal > 0)
            #expect(stats.layoutCommitKind == "remount_full")
            #if !BaselineTaffy
            switch mode {
            case .sticky, .absolute: #expect(stats.remountBlockedInteriorHazard > 0)
            case .baseline, .intrinsic: #expect(stats.remountBlockedBoundaryStyle > 0)
            default: #expect(stats.remountBlockedCrossBoundary > 0)
            }
            #endif
        }
    }

    @Test func telemetrySumsFittingPassesAndRetainsFinalTreeSize() {
        let rt = Runtime(state: 0, viewport: Vec2(240, 160), pixelScale: 1) { _, _ in
            col().size(240, 160)
                .child(col().key("media-box").size(200, 80).child(el().key("pic").aspectFit(16 / 9).bg(.white)))
                .child(el().key("anchor-btn").size(60, 24).bg(.white))
                .child(col().key("clamped-pop").size(400, 300).bg(.white)
                    .anchoredFit("anchor-btn", side: .bottom, gap: 4))
                .child(text("Telemetry check").key("lbl"))
        }
        _ = rt.frame(at: 0)
        let n = rt.flatNodes.count
        let stats = rt.stats
        #expect(stats.layoutNodes == n)
        #expect(stats.layoutTotalNodes == n)
        #expect(stats.layoutCommitKind == "rebuild")
        #expect(stats.layoutPlacedNodes == n * 2)
        #expect(stats.layoutTextVisitedNodes == 1)
        #if !BaselineTaffy
        #expect(stats.layoutSolverVisits > n)
        #endif
    }
}
#endif
