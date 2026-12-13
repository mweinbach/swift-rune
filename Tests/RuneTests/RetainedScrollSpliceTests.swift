// crates/rune/src/runtime/commit/retained/scroll_splice_tests.rs
import Testing
@testable import Rune

@MainActor
@Suite("Interior scrolling in retained regions")
struct RetainedScrollSpliceTests {
    private final class Model {
        let pane = RetainedRegion()
        var views = 0
        var revision = 0
    }

    private func make(axis: Int, hostScroll: Bool = false, hostSticky: Bool = false) -> Runtime<Model> {
        Runtime(state: Model(), viewport: Vec2(360, 220), pixelScale: 1) { model, _ in
            model.views += 1
            var pane: El<Model> = model.pane.view("pane") { (s: Model, _: inout Cx<Model>) in
                var viewport: El<Model> = col().key("scroll").size(240, 180).shrink(0)
                switch axis {
                case 0: viewport = viewport.scrollY(stickBottom: false)
                case 1: viewport = viewport.scrollX()
                default: viewport = viewport.scrollXY()
                }
                let header: El<Model> = text("v\(s.revision)").key("header").size(200, 28).shrink(0).bg(.white)
                var body: El<Model> = col().key("body").size(800, 900).shrink(0)
                if axis == 0 { body = body.growth() }
                if s.revision < 2 {
                    body = body.child(s.revision == 1 ? header.stickyTop(4) : header)
                }
                body = body.child(el().key("row").size(760, 370).bg(s.revision == 0 ? .black : .white))
                    .child(el().key("tail").size(760, 370))
                return viewport.child(body)
            }.size(240, 180).shrink(0)
            if hostScroll { pane = pane.scrollY(stickBottom: false) }
            if hostSticky { pane = pane.stickyTop() }
            return row().sizeFull().child(pane).child(el().key("outside").size(100, 120))
        }
    }

    @Test(arguments: [0, 1, 2])
    func axesAndStickyChangesTrackAnOrdinaryCommit(axis: Int) throws {
        let local = make(axis: axis)
        let full = make(axis: axis)
        for rt in [local, full] {
            _ = rt.frame(at: 0)
            rt.update(at: 0.1) { _, tx in
                tx.scrollToInstant("scroll", x: axis == 0 ? 0 : 82, y: axis == 1 ? 0 : 205)
            }
            _ = rt.frame(at: 0.11)
            _ = rt.frame(at: 1)
        }
        let initial = local.scrollOffset(forKey: "scroll")
        #expect(initial.x > 0 || initial.y > 0)
        let outside = try #require(local.flatNodes.first(where: { $0.key == "outside" })?.nodeId)
        let views = local.state.views
        for revision in 1...2 {
            let tick = Double(revision + 1)
            local.updateRetained(at: tick) { s, tx in
                s.revision = revision
                s.pane.invalidate()
                tx.instant()
            }
            full.update(at: tick) { s, tx in s.revision = revision; tx.instant() }
            _ = local.frame(at: tick)
            _ = full.frame(at: tick)
            #expect(local.retainedStats().splices == UInt64(revision))
            #expect(local.state.views == views)
            #expect(local.retainedStats().fallbacks == 0)
            #expect(local.scrollOffset(forKey: "scroll") == initial)
            #expect(local.scrollOffset(forKey: "scroll") == full.scrollOffset(forKey: "scroll"))
            #expect(local.scrollMax64(forKey: "scroll") == full.scrollMax64(forKey: "scroll"))
            #expect(local.flatNodes.first(where: { $0.key == "outside" })?.nodeId == outside)
            for key in ["header", "row", "tail", "outside"] {
                #expect(local.element(byKey: key)?.rect == full.element(byKey: key)?.rect)
                #expect(local.element(byKey: key)?.text == full.element(byKey: key)?.text)
            }
        }
    }

    @Test(arguments: [false, true])
    func scrollingOrStickyHostMustRebuild(sticky: Bool) {
        let rt = make(axis: 0, hostScroll: !sticky, hostSticky: sticky)
        _ = rt.frame(at: 0)
        rt.updateRetained { s, _ in s.revision += 1; s.pane.invalidate() }
        _ = rt.frame(at: 1)
        #expect(rt.retainedStats().lastFallback == .unsupportedSubtree)
        #expect(rt.retainedStats().splices == 0)
        #expect(rt.state.views == 2)
    }
}
