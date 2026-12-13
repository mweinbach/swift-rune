import RuneMotion
import Testing
@testable import Rune

@Suite
struct LinkHoverGeometryTests {
    private struct Event {
        var id: String?
        var rect: [Float]?
        var held: Bool
        var owner: String
    }

    private struct Model {
        var events: [Event] = []
        var clicked: [Float]?
        var name = "alpha"
        var handler = true
        var installed = true
        var cover = false
        var through = false
        var disabled = false
    }

    private func frame(_ rt: Runtime<Model>, native: Bool, at time: Double) {
        if native { _ = rt.renderFrame(at: time) } else { _ = rt.frame(at: time) }
    }

    private func scene(_ state: Model) -> El<Model> {
        var content: El<Model> = col().size(340, 190).p(12)
        if state.installed {
            let owner = state.name
            var label: El<Model> = text("Alpha then Beta").key("label").size(246, 44)
                .font(TextStyle(size: 18).lh(24))
                .link(TextLink(0..<5, id: state.name)).link(TextLink(11..<15, id: "beta"))
                .onLink { data, _, tx in data.clicked = tx.linkRect() }.disabled(state.disabled)
            if state.handler {
                label = label.onLinkHover { data, id, rect, tx in
                    data.events.append(Event(id: id, rect: rect, held: tx.pressing(), owner: owner))
                }
            }
            content = content.child(label)
        }
        if state.cover {
            content = content.child(el().key("cover").size(300, 90).absolute(x: 0, y: 0)
                .hit().hoverPassesBelow(state.through).raise())
        }
        return content
    }

    private func make(_ native: Bool) -> Runtime<Model> {
        let rt = Runtime(state: Model(), viewport: Vec2(340, 190)) { data, _ in scene(data) }
        frame(rt, native: native, at: 0)
        return rt
    }

    private func rects(_ rt: Runtime<Model>, key: String = "label", index: Int = 0) throws -> [SIMD4<Float>] {
        let path = try #require(rt.flatNodes.first(where: { $0.key == key })?.path)
        let found = try #require(rt.linkBoxesByPath[path]?.first(where: { $0.linkIndex == index }))
        return found.windowRects
    }

    private func center(_ rect: SIMD4<Float>) -> Vec2 {
        Vec2(rect.x + rect.z * 0.5, rect.y + rect.w * 0.5)
    }

    @Test(arguments: [false, true])
    func hoverSwitchLeaveAndTouch(_ native: Bool) throws {
        let rt = make(native)
        let a = center(try #require(rects(rt).first))
        let b = center(try #require(rects(rt, index: 1).first))
        rt.pointerMove(to: a, at: 0.01)
        rt.pointerMove(to: Vec2(a.x + 1, a.y), at: 0.02)
        rt.pointerDown(at: a, at: 0.03)
        rt.pointerUp(at: a, at: 0.04)
        #expect(rt.state.events.count == 1)
        #expect(rt.state.clicked != nil)
        #expect(rt.state.clicked == rt.state.events.first?.rect)
        rt.pointerMove(to: b, at: 0.05)
        #expect(rt.state.events.map(\.id) == ["alpha", "beta"])
        rt.pointerLeave(at: 0.06)
        rt.pointerLeave(at: 0.07)
        #expect(rt.state.events.map(\.id) == ["alpha", "beta", nil])
        #expect(rt.state.events.last?.rect == nil)

        rt.pointerMove(to: a, at: 0.1)
        rt.touchDown(id: 1, at: a, time: 0.2)
        frame(rt, native: native, at: 0.21)
        rt.touchUp(id: 1, at: a, time: 0.22)
        frame(rt, native: native, at: 0.23)
        #expect(rt.state.events.map(\.id) == ["alpha", "beta", nil, "alpha", nil])
        #expect(rt.state.events.last?.held == false)

        let blank = Vec2(315, 130)
        rt.pointerDown(at: blank, at: 1)
        rt.pointerMove(to: a, at: 1.01)
        #expect(rt.state.events.last?.id == "alpha")
        #expect(rt.state.events.last?.held == true)
        rt.pointerMove(to: blank, at: 1.02)
        rt.pointerUp(at: blank, at: 1.03)
        #expect(rt.state.events.last?.id == nil)
        #expect(rt.state.events.last?.held == true)
    }

    @Test(arguments: [false, true])
    func repaintsUnderAStillPointerRefreshOrEndTheLiveCallback(_ native: Bool) throws {
        let rt = make(native)
        let a = center(try #require(rects(rt).first))
        rt.pointerMove(to: a, at: 0.01)
        func draw(_ time: Double) {
            rt.invalidate(at: time)
            for n in 0..<4 { frame(rt, native: native, at: time + Double(n) * 0.03) }
        }
        rt.state.name = "new"
        draw(1)
        #expect(rt.state.events.map(\.id) == ["alpha", "new"])
        rt.state.handler = false
        draw(2)
        #expect(rt.state.events.map(\.id) == ["alpha", "new", nil])
        #expect(rt.state.events.last?.owner == "new")
        rt.state.handler = true
        draw(3)
        rt.state.cover = true
        draw(4)
        #expect(rt.state.events.map(\.id) == ["alpha", "new", nil, "new", nil])
        rt.state.through = true
        draw(5)
        #expect(rt.state.events.last?.id == "new")
        rt.state.disabled = true
        draw(6)
        #expect(rt.state.events.last?.id == nil)
        rt.state.disabled = false
        draw(7)
        #expect(rt.state.events.last?.id == "new")
        rt.state.installed = false
        draw(8)
        #expect(rt.state.events.last?.id == nil)
        #expect(rt.state.events.count == 9)
    }

    @Test(arguments: [false, true])
    func wrappedLinksReportOnlyTheEnteredLineAndIgnoreGaps(_ native: Bool) throws {
        let raw = "One whole line and another line with words"
        let rt = Runtime(state: Model(), viewport: Vec2(320, 300), pixelScale: 2) { _, _ in
            text(raw).key("label").font(TextStyle(size: 16).lh(22)).wrap(.wrap).size(108, 240)
                .link(TextLink(0..<raw.utf8.count, id: "wrapped"))
                .onLinkHover { state, id, rect, tx in
                    state.events.append(Event(id: id, rect: rect, held: tx.pressing(), owner: "label"))
                }
        }
        frame(rt, native: native, at: 0)
        let lines = try rects(rt)
        let first = try #require(lines.first)
        let next = try #require(lines.last(where: { $0.y > first.y }))
        rt.pointerMove(to: center(next), at: 0.1)
        #expect(rt.state.events.first?.rect == [next.x, next.y, next.z, next.w])
        rt.pointerMove(to: center(first), at: 0.2)
        #expect(rt.state.events.count == 1)
        rt.pointerMove(to: Vec2(max(first.x + first.z, next.x + next.z) + 8, next.y + 4), at: 0.3)
        #expect(rt.state.events.map(\.id) == ["wrapped", nil])
    }

    @Test(arguments: [false, true])
    func selectableLinksKeepAHandOrTheirExplicitLinkCursor(_ native: Bool) throws {
        let rt = Runtime(state: Model(), viewport: Vec2(300, 100)) { _, _ in
            col().size(300, 100)
                .child(text("Docs").key("first").size(120, 32).selectable().cursor(.crosshair)
                    .link(TextLink(0..<4, id: "docs")))
                .child(text("More").key("second").size(120, 32).selectable()
                    .link(TextLink(0..<4, id: "more")).linkCursor(.default))
        }
        frame(rt, native: native, at: 0)
        rt.pointerMove(to: center(try #require(rects(rt, key: "first").first)), at: 0.1)
        #expect(rt.currentCursor() == .pointer)
        rt.pointerMove(to: center(try #require(rects(rt, key: "second").first)), at: 0.2)
        #expect(rt.currentCursor() == .default)
    }
}
