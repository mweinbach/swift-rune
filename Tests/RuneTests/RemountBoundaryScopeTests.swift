// crates/rune/src/runtime/commit/remount/boundary_scoping_tests.rs
import Testing
import RuneMotion
@testable import Rune

#if DEBUG
@MainActor
@Suite("Remount state and anchor scope")
struct RemountBoundaryScopeTests {
    enum Scenario: CaseIterable {
        case sidebar, anchoredSibling, trailingAnchor, unkeyed
        case frozenSelection, plainSelection, interiorAnchor
        var interior: Bool { self == .frozenSelection || self == .plainSelection || self == .interiorAnchor }
    }

    struct Model {
        let scenario: Scenario
        var wide = false
    }

    private typealias App = Runtime<Model>

    private static func view(_ state: Model, _: inout Cx<Model>) -> El<Model> {
        let scenario = state.scenario
        let list: El<Model> = col().key("rows").wFull().growth(.default).virtualRows(
            count: 400, estimatedRowHeight: 28, key: { _, i in "r-\(i)" }
        ) { _, i in
            let height: Float
            switch scenario {
            case .sidebar: height = i.isMultiple(of: 2) ? 28 : 40
            case .anchoredSibling: height = i.isMultiple(of: 3) ? 38 : 28
            case .trailingAnchor: height = i.isMultiple(of: 3) ? 44 : 28
            default: height = 28
            }
            return row().wFull().h(height).child(text("Row \(i)").font(TextStyle(size: 13)))
        }
        let header: El<Model> = row().key("hdr").wFull().h(32).child(text("Main"))
        if scenario.interior {
            let label: El<Model> = text("Inner Selectable Banner").key("banner").font(TextStyle(size: 14))
                .selectable().freezeWhileSelected(scenario == .frozenSelection)
            let port: El<Model> = col().key("vp").wFull().grow(1).minH(0).scroll(stickBottom: false)
                .child(row().key("trigger").wFull().h(28).child(label)).child(list)
            var root: El<Model> = col().size(440, 300).child(header).child(port)
            if scenario == .interiorAnchor {
                root = root.child(col().key("pop").size(120, 400).bg(.white)
                    .anchoredFit("trigger", side: .bottom, align: .start, gap: 4).child(text("Pinned")))
            }
            return root
        }
        let label: El<Model> = text("Alpha Beta Gamma").key("banner").font(TextStyle(size: 14))
            .selectable().freezeWhileSelected()
        if scenario == .unkeyed {
            let side: El<Model> = col().w(220).hFull().child(label)
            let port: El<Model> = col().grow(1).minW(0).hFull().scroll(stickBottom: false).child(list)
            return row().size(640, 300).children([side, port])
        }
        var port: El<Model> = col().key("vp").wFull()
        port = scenario == .trailingAnchor ? port.h(220) : port.grow(1).minH(0)
        let panel: El<Model> = col().key("panel").grow(1).minW(0).hFull()
            .child(header).child(port.scroll(stickBottom: false).child(list))
        if scenario == .sidebar {
            let side: El<Model> = el().key("side").w(state.wide ? 220 : 120).hFull().bg(.white)
            return col().size(640, 320).child(row().key("workspace").wFull()
                .grow(1).minH(0).children([side, panel]))
        }
        var sibling: El<Model> = col().key("sibling").w(220).hFull()
        if scenario == .anchoredSibling { sibling = sibling.gap(12).child(label) }
        sibling = sibling.child(el().key("trigger").size(80, 24).bg(.white))
            .child(col().key("pop").size(120, 400).bg(.white)
                .anchoredFit("trigger", side: .bottom, align: .start, gap: 4)
                .child(text("Popover").key("pop-label")))
        return scenario == .trailingAnchor
            ? row().sizeFull().children([panel, sibling])
            : row().size(640, 300).children([sibling, panel])
    }

    private func make(_ scenario: Scenario, forceFull: Bool) -> App {
        let size = Vec2(scenario.interior ? 440 : 640, scenario == .sidebar ? 320 : 300)
        let rt = App(state: Model(scenario: scenario), viewport: size, pixelScale: 1, view: Self.view)
        rt.setWheelGlide(false)
        rt.retainedLayout.boundary.forceFullSolve = forceFull
        _ = rt.frame(at: 0)
        for i in 1...60 where rt.isAnimating || rt.hasPendingCommit {
            _ = rt.frame(at: Double(i) / 120)
        }
        switch scenario {
        case .sidebar:
            rt.update { state, tx in
                state.wide = true
                tx.motion(Spring(duration: 0.8, bounce: 0))
            }
            _ = rt.frame(at: rt.currentTime + 1 / 120)
        case .anchoredSibling, .unkeyed, .plainSelection, .frozenSelection:
            rt.update { _, tx in tx.selectText("banner", range: 0..<5) }
            _ = rt.frame(at: rt.currentTime + 1 / 120)
            let expected = scenario.interior ? "Inner" : "Alpha"
            #expect(rt.selectedText() == expected)
            #expect(rt.frozenSelectionTexts.isEmpty == (scenario == .plainSelection))
        default: break
        }
        return rt
    }

    @Test(arguments: Scenario.allCases)
    func localStateAndExteriorGeometryMatchFullLayout(scenario: Scenario) throws {
        let live = make(scenario, forceFull: false)
        let full = make(scenario, forceFull: true)
        let panel = live.flatNodes.first(where: { $0.key == "panel" })?.nodeId
        let pop = live.flatNodes.firstIndex(where: { $0.key == "pop" })
        if scenario == .trailingAnchor {
            let height = try #require(live.element(byKey: "pop")?.rect[3])
            #expect(height < 300)
        }
        let before = live.stats
        var shifted = false
        for step in 0..<12 {
            if scenario == .sidebar {
                let id = try #require(panel)
                #expect(live.scene.store.isAnimating(id, Props.FRAME))
            }
            let point = Vec2(scenario.interior || scenario == .trailingAnchor ? 200 : 440, 180)
            for rt in [live, full] {
                rt.wheel(WheelEvent(dx: 0, dy: -140), at: point, now: rt.currentTime)
                _ = rt.frame(at: rt.currentTime + 1 / 120)
            }
            try #require(live.flatNodes.count == full.flatNodes.count)
            for (a, b) in zip(live.flatNodes, full.flatNodes) {
                if a.path != b.path || a.parentIndex != b.parentIndex || a.localRect != b.localRect ||
                    a.localSize != b.localSize || a.targetRect != b.targetRect || a.contentSize != b.contentSize {
                    Issue.record("Step \(step) \(a.path): \(a.targetRect), expected \(b.targetRect)")
                    return
                }
            }
            if scenario == .sidebar {
                #expect(live.element(byKey: "panel")?.rect == full.element(byKey: "panel")?.rect)
            }
            if scenario == .anchoredSibling || scenario == .unkeyed {
                #expect(live.selectedText() == "Alpha")
            }
            if scenario == .trailingAnchor,
               live.flatNodes.firstIndex(where: { $0.key == "pop" }) != pop { shifted = true }
        }
        let stats = live.stats
        #expect(stats.remounts > before.remounts)
        #if !BaselineTaffy
        if scenario.interior {
            #expect(stats.boundedRemounts == before.boundedRemounts)
            #expect(stats.remountBlockedCrossBoundary > before.remountBlockedCrossBoundary)
            #expect(stats.layoutCommitKind == "remount_full")
            if scenario != .interiorAnchor {
                let reasons = stats.remountBlockers.crossBoundaryReasons
                #expect(reasons.scrollportState > before.remountBlockers.crossBoundaryReasons.scrollportState)
            }
        } else {
            #expect(stats.boundedRemounts > before.boundedRemounts, "\(stats.remountBlockers)")
            #expect(stats.remountBoundaryBlockedTotal == before.remountBoundaryBlockedTotal,
                    "\(stats.remountBlockers)")
            #expect(stats.layoutCommitKind == "remount_bounded")
        }
        if scenario == .trailingAnchor {
            #expect(shifted)
            live.setViewport(Vec2(640, 520), pixelScale: 1)
            #expect(live.nextCommitKind() == .relayout)
            _ = live.frame(at: live.currentTime + 1 / 120)
            for _ in 1...90 where live.isAnimating || live.hasPendingCommit {
                _ = live.frame(at: live.currentTime + 1 / 120)
            }
            #expect(live.stats.relayouts > stats.relayouts)
            #expect(live.stats.rebuilds == stats.rebuilds)
            let height = try #require(live.element(byKey: "pop")?.rect[3])
            #expect(abs(height - 400) <= 0.001)
        }
        #endif
    }
}
#endif
