// crates/rune/src/runtime/commit/remount/boundary/validation_tests.rs
import Testing
@testable import Rune

#if DEBUG
@Suite("Bounded virtual solves with percentage sizes and baseline propagation", .serialized)
struct RemountBoundaryValidationTests {
    enum Fixture: CaseIterable {
        case percent, sidebar, shrinking, baselineSibling, baselineUncle, baselineRoot, smallBasis, changeAlignment
        var admitted: Bool { self == .percent || self == .sidebar || self == .changeAlignment }
    }
    private struct State {
        let fixture: Fixture
        var alignBaselines = false
    }

    private static func scene(_ state: State, _: inout Cx<State>) -> El<State> {
        let fixture = state.fixture
        var list: El<State> = col().key("rows").growth().virtualRows(
            count: 300, estimatedRowHeight: 28, key: { _, i in "row-\(i)" }
        ) { current, i in
            let item: El<State> = row().child(text("Item \(i)").font(TextStyle(size: 13, weight: 400)))
            if current.fixture == .smallBasis {
                return item.w(i < 12 ? 260 : 60).h(28)
            }
            return item.wFull().h(i % 2 == 0 ? 28 : 40)
        }
        if fixture != .smallBasis { list = list.wFull() }
        let vp: El<State> = col().key("vp").scroll(stickBottom: false).child(list)
        let shell: El<State> = col().size(400, 300)
        let band: El<State> = row().size(400, 300)
        let side: El<State> = col().key("side").size(80, 40).selfBaseline().child(text("Side"))
        switch fixture {
        case .percent, .sidebar:
            let port = vp.wFull().hFull().minWFrac(0).maxWFrac(1).minHFrac(0).maxHFrac(1)
            if fixture == .percent {
                return shell.child(col().key("shell").sizeFull().minHFrac(0).maxHFrac(1).child(port))
            }
            return shell.child(row().key("app-row").sizeFull()
                .child(col().key("sidebar").w(100).hFull().child(text("Nav")))
                .child(col().key("main").grow(1).minW(0).hFull().child(port)))
        case .shrinking:
            return shell.child(row().key("hdr").wFull().h(36).child(text("Header")))
                .child(col().key("shrunk").sizeFull().shrink(1)
                    .child(vp.wFull().grow(1).minH(0)))
        case .baselineSibling:
            return band.child(vp.size(320, 300)).child(side)
        case .baselineUncle:
            return band.child(col().key("pane").w(320).hFull().child(vp.size(320, 300))).child(side)
        case .baselineRoot:
            return band.itemsBaseline().child(col().key("pane").w(320).hFull().child(vp.size(320, 300)))
                .child(el().key("side").size(80, 40))
        case .smallBasis:
            return band.child(col().key("pane").wFrac(0.5).flexBasis(20).hFull().child(vp.sizeFull()))
        case .changeAlignment:
            return (state.alignBaselines ? band.itemsBaseline() : band)
                .child(col().key("pane").w(300).hFull().child(vp.sizeFull()))
                .child(col().key("side").size(100, 40).child(text("Side").font(TextStyle(size: 13, weight: 400))))
        }
    }

    @Test(arguments: Fixture.allCases)
    func candidateMatchesAFullSolve(_ fixture: Fixture) {
        let candidate = Runtime(state: State(fixture: fixture), viewport: Vec2(400, 300), view: Self.scene)
        let reference = Runtime(state: State(fixture: fixture), viewport: Vec2(400, 300), view: Self.scene)
        reference.retainedLayout.boundary.forceFullSolve = true
        var now = 0.0
        func step() {
            now += 1 / 120
            _ = candidate.frame(at: now)
            _ = reference.frame(at: now)
        }
        func settle() {
            step()
            for _ in 0..<60 where candidate.isAnimating || reference.isAnimating { step() }
        }
        func compare(_ label: String) {
            #expect(candidate.flatNodes.count == reference.flatNodes.count)
            for (a, b) in zip(candidate.flatNodes, reference.flatNodes) {
                if a.path != b.path || a.targetRect != b.targetRect || a.localRect != b.localRect ||
                    a.contentSize != b.contentSize || a.localSize != b.localSize || a.firstBaseline != b.firstBaseline {
                    Issue.record("\(fixture), \(label), \(a.path), \(a.localRect) vs \(b.localRect), baseline \(String(describing: a.firstBaseline)) vs \(String(describing: b.firstBaseline))")
                    break
                }
            }
            #expect(candidate.scrollOffset(forKey: "vp") == reference.scrollOffset(forKey: "vp"))
        }

        settle()
        let before = candidate.stats
        let x: Float = fixture == .smallBasis ? 25 : (fixture == .sidebar ? 250 : 150)
        for i in 0..<16 {
            for target in [candidate, reference] {
                target.wheel(WheelEvent(dx: 0, dy: -110), at: Vec2(x, 150), now: now)
            }
            step()
            compare("wheel \(i)")
        }
        let after = candidate.stats
        #expect(after.remounts > before.remounts)
        if candidate.retainedLayout.supportsSubtreeLayout {
            if fixture.admitted {
                #expect(after.boundedRemounts > before.boundedRemounts)
                #expect(after.remountBlockedBoundaryStyle == before.remountBlockedBoundaryStyle)
            } else {
                #expect(after.boundedRemounts == before.boundedRemounts)
                #expect(after.remountBlockedBoundaryStyle > before.remountBlockedBoundaryStyle)
            }
        }
        if fixture == .changeAlignment {
            for target in [candidate, reference] {
                target.update { state, tx in state.alignBaselines = true; tx.instant() }
            }
            settle()
            compare("enable baseline alignment")
        } else if fixture.admitted {
            for target in [candidate, reference] { target.setViewport(Vec2(480, 360), pixelScale: 1) }
            settle()
            compare("resize")
        }
    }
}
#endif
