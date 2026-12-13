import Testing
@testable import Rune

private let linkPressRed = Color.rgba8(255, 0, 0)
private let linkHoverBlue = Color.rgba8(0, 0, 255)
private let linkRuleGreen = Color.rgba8(0, 255, 0)
private let linkRingYellow = Color.rgba8(255, 255, 0)

@Suite("Pressed links on glyphless pages and shaped text")
@MainActor
struct PositionedLinkPressTests {
    private struct Model {
        var clicks = [String]()
        var hovers = [String?]()
    }

    private func document(selectable: Bool = true) -> Runtime<Model> {
        let source = "Hello link world\nwrap\nnext"
        var x: Float = 20
        var y: Float = 20
        let boxes: [[Float]] = source.map { c in
            if c == "\n" {
                x = 20
                y = y == 20 ? 44 : 64
                return [0, 0, 0, 0]
            }
            defer { x += 8 }
            return [x, y, 8, 14]
        }
        let page = PositionedText.new(source, rects: boxes).viewBox(240, 400)
        let rt = Runtime(state: Model(), viewport: Vec2(240, 120), pixelScale: 1) { _, _ in
            col().key("scroller").size(240, 120).scroll(ScrollSpec(stickBottom: false)).child(
                col().key("page").size(240, 400).child(
                    positionedText(page).key("pdf").sizeFull().selectable(selectable)
                        .link(TextLink(6..<10, id: "fn-0", pressed: LinkPaint().bg(linkPressRed)))
                        .link(TextLink(17..<26, id: "multi", hover: LinkPaint().bg(linkHoverBlue).underline(linkRuleGreen),
                                       focused: LinkPaint().ring(linkRingYellow, width: 2)))
                        .onLink { state, id, _ in state.clicks.append(id) }
                        .onLinkHover { state, id, _, _ in state.hovers.append(id) }))
        }
        rt.setSrgbBlend(false)
        rt.dispatchFocus(true, at: 0)
        _ = rt.renderFrame(at: 0)
        return rt
    }

    private func fills(_ rt: Runtime<Model>, at time: Double, ink: Color = linkPressRed) -> [SIMD4<Float>] {
        let frame = rt.renderFrame(at: time)
        return frame.instances.filter { $0.params.y == KIND_RECT && $0.fill == ink.simd4(srgb: false) }.map(\.rect)
    }

    @Test func positionedMouseHoverPressAndFocusReportOnlyPageAnnotations() {
        let rt = document()
        rt.pointerMove(to: Vec2(36, 51), at: 0.01)
        let blue = fills(rt, at: 0.02, ink: linkHoverBlue)
        #expect(blue == [SIMD4(18, 44, 36, 14), SIMD4(18, 64, 36, 14)])
        let rules = fills(rt, at: 0.03, ink: linkRuleGreen)
        #expect(rules == [SIMD4(20, 57, 32, 1), SIMD4(20, 77, 32, 1)])
        let reference = rt.frame(at: 0.04).primitives
        #expect(reference.filter { $0.fill == linkHoverBlue.simd4(srgb: false) }.map(\.rect) == blue)
        #expect(reference.filter { $0.fill == linkRuleGreen.simd4(srgb: false) }.map(\.rect) == rules)

        let point = Vec2(84, 27)
        rt.pointerMove(to: point, at: 0.05)
        #expect(fills(rt, at: 0.06, ink: linkHoverBlue).isEmpty)
        rt.pointerDown(at: point, at: 0.07)
        #expect(fills(rt, at: 0.08) == [SIMD4(66, 20, 36, 14)])
        rt.pointerMove(to: Vec2(20, 27), at: 0.09)
        #expect(fills(rt, at: 0.10).isEmpty)
        rt.pointerUp(at: Vec2(20, 27), at: 0.11)
        #expect(rt.state.clicks.isEmpty)
        rt.pointerMove(to: point, at: 0.12)
        rt.pointerDown(at: point, at: 0.13)
        #expect(!fills(rt, at: 0.14).isEmpty)
        rt.pointerUp(at: point, at: 0.15)
        #expect(fills(rt, at: 0.16).isEmpty)
        #expect(rt.state.clicks == ["fn-0"])
        rt.pointerMove(to: Vec2(2, 2), at: 0.17)
        _ = rt.keyDown(KeyEvent(key: .tab), at: 0.18)
        if rt.focusedLinkIndex != 1 { _ = rt.keyDown(KeyEvent(key: .tab), at: 0.19) }
        let frame = rt.renderFrame(at: 0.20)
        #expect(rt.focusedLinkIndex == 1)
        #expect(!frame.instances.contains { $0.params.y == KIND_GLYPH })
        let ring = frame.instances.filter { $0.border == linkRingYellow.simd4(srgb: false) }
        #expect(ring.map(\.rect) == blue)
        #expect(ring.allSatisfy { $0.params.x == 2 && $0.radii == SIMD4(repeating: 4) })
        #expect(rt.frame(at: 0.21).primitives.filter { $0.border == linkRingYellow.simd4(srgb: false) }.map(\.rect) == blue)
    }

    @Test(arguments: [true, false])
    func positionedTouchHasNoHoverAndCancelsOnSlidePanOrRelease(_ selectable: Bool) {
        let rt = document(selectable: selectable)
        let point = Vec2(84, 27)
        rt.touchDown(id: 1, at: point, time: 0.01)
        #expect(!fills(rt, at: 0.02).isEmpty)
        #expect(rt.hoveredLink == nil)
        rt.touchUp(id: 1, at: point, time: 0.04)
        #expect(fills(rt, at: 0.05).isEmpty)
        #expect(rt.state.clicks == ["fn-0"])
        rt.touchDown(id: 2, at: Vec2(99, 27), time: 0.11)
        #expect(!fills(rt, at: 0.12).isEmpty)
        rt.touchMove(id: 2, at: Vec2(104, 27), time: 0.13)
        #expect(fills(rt, at: 0.14).isEmpty)
        rt.touchUp(id: 2, at: Vec2(104, 27), time: 0.15)
        rt.touchDown(id: 3, at: point, time: 0.21)
        #expect(!fills(rt, at: 0.22).isEmpty)
        rt.touchCancel(id: 3, at: point, time: 0.23)
        #expect(fills(rt, at: 0.24).isEmpty)
        rt.touchDown(id: 4, at: point, time: 0.31)
        #expect(!fills(rt, at: 0.32).isEmpty)
        rt.touchMove(id: 4, at: Vec2(84, 13), time: 0.33)
        #expect(fills(rt, at: 0.34).isEmpty)
        rt.touchUp(id: 4, at: Vec2(84, 13), time: 0.35)
        #expect(rt.state.clicks == ["fn-0"])
        #expect(rt.state.hovers.isEmpty)
    }

    @Test func positionedLongPressEndsLinkFeedback() {
        let rt = document()
        let point = Vec2(84, 27)
        rt.touchDown(id: 1, at: point, time: 0)
        #expect(!fills(rt, at: 0.01).isEmpty)
        #expect(fills(rt, at: 0.7).isEmpty)
        rt.touchUp(id: 1, at: point, time: 0.75)
        #expect(rt.state.clicks.isEmpty)
    }

    @Test func underlineCannotExceedHalfPointLineBoxAt2x() {
        let page = PositionedText.new("link", rects: (0..<4).map { [10 + Float($0) * 8, 20, 8, 0.5] })
            .viewBox(100, 60)
        let rt = Runtime(state: Model(), viewport: Vec2(100, 60), pixelScale: 2) { _, _ in
            positionedText(page).sizeFull()
                .link(TextLink(0..<4, id: "thin", hover: LinkPaint().underline(linkRuleGreen)))
        }
        rt.setSrgbBlend(false)
        _ = rt.renderFrame(at: 0)
        rt.pointerMove(to: Vec2(18, 20.2), at: 0.01)
        #expect(fills(rt, at: 0.02, ink: linkRuleGreen) == [SIMD4(20, 40, 64, 1)])
    }

    @Test func shapedTouchPressTracksTheFingerIndependentlyOfMouseHover() throws {
        let rt = Runtime(state: Model(), viewport: Vec2(240, 120), pixelScale: 1) { _, _ in
            col().sizeFull().scroll(ScrollSpec(stickBottom: false)).child(
                text("Touch this link").key("doc").size(240, 400).font(TextStyle(size: 16))
                    .link(TextLink(6..<15, id: "doc-link", hover: LinkPaint().bg(linkHoverBlue),
                                   pressed: LinkPaint().bg(linkPressRed)))
                    .onLink { state, id, _ in state.clicks.append(id) }
                    .onLinkHover { state, id, _, _ in state.hovers.append(id) })
        }
        rt.setSrgbBlend(false)
        _ = rt.renderFrame(at: 0)
        let (path, boxes) = try #require(rt.linkBoxesByPath.first)
        let box = try #require(boxes.first?.windowUnion)
        let point = Vec2(box.x + box.z * 0.5, box.y + box.w * 0.5)
        rt.touchDown(id: 1, at: point, time: 0.01)
        #expect(!fills(rt, at: 0.02).isEmpty)
        #expect(rt.activeLinkPress(on: path) == 0 && rt.hoveredLink == nil)
        #expect(fills(rt, at: 0.021, ink: linkHoverBlue).isEmpty)
        rt.touchMove(id: 1, at: Vec2(point.x + 1, point.y), time: 0.03)
        #expect(!fills(rt, at: 0.04).isEmpty)
        rt.touchUp(id: 1, at: Vec2(point.x + 1, point.y), time: 0.05)
        #expect(fills(rt, at: 0.06).isEmpty)
        #expect(rt.state.clicks == ["doc-link"])
        let edge = Vec2(box.x + box.z - 1.5, point.y)
        rt.touchDown(id: 2, at: edge, time: 0.11)
        #expect(!fills(rt, at: 0.12).isEmpty)
        rt.touchMove(id: 2, at: Vec2(edge.x + 5, edge.y), time: 0.13)
        #expect(fills(rt, at: 0.14).isEmpty)
        rt.touchUp(id: 2, at: Vec2(edge.x + 5, edge.y), time: 0.15)
        #expect(rt.state.clicks == ["doc-link"])
        #expect(rt.state.hovers.isEmpty)
        rt.pointerMove(to: point, at: 0.21)
        #expect(!fills(rt, at: 0.22, ink: linkHoverBlue).isEmpty)
        #expect(rt.state.hovers == ["doc-link"])
        rt.pointerDown(at: point, at: 0.23)
        #expect(!fills(rt, at: 0.24).isEmpty)
        #expect(fills(rt, at: 0.25, ink: linkHoverBlue).isEmpty)
    }
}
