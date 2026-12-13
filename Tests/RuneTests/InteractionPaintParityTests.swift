import Testing
@testable import Rune
@testable import RuneMotion
@testable import RuneRef

@Suite("Group paint and corner interaction")
struct InteractionPaintParityTests {
    private struct Box {
        let rect, fill, border, radii: SIMD4<Float>
        let gradient: Bool
    }

    private func draw(_ rt: Runtime<Void>, _ t: Double, _ native: Bool) -> [Box] {
        if native {
            return rt.renderFrame(at: t).instances.compactMap {
                guard $0.params.y == KIND_RECT || $0.params.y == KIND_RADIAL else { return nil }
                return Box(rect: $0.rect, fill: $0.fill, border: $0.border, radii: $0.radii, gradient: $0.params.y == KIND_RADIAL)
            }
        }
        let rounded = Float(PrimitiveKind.roundedRect.rawValue)
        let gradient = Float(PrimitiveKind.multiGradient.rawValue)
        return rt.frame(at: t).primitives.compactMap {
            guard $0.params.y == rounded || $0.params.y == gradient else { return nil }
            return Box(rect: $0.rect, fill: $0.fill, border: $0.border, radii: $0.radii, gradient: $0.params.y == gradient)
        }
    }

    private static let red = Color(r: 1, g: 0, b: 0)
    private static let green = Color(r: 0, g: 1, b: 0)
    private static let blue = Color(r: 0, g: 0, b: 1)
    private static let redPx = red.simd4(srgb: true)
    private static let greenPx = green.simd4(srgb: true)
    private static let bluePx = blue.simd4(srgb: true)

    @Test("Replacements are independent and transparent overrides erase the resting box", arguments: [false, true])
    func transparent(_ native: Bool) throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(360, 120), pixelScale: 1) { _, _ in
            col().size(360, 120).child(
                el().key("group").size(340, 80).hoverGroup().hoverMotion(.instant, .instant).children([
                    el().absolute(x: 10, y: 10).size(60, 40).bg(Self.red).groupFill(Self.green)
                        .border(2, .white).groupBorder(Self.blue),
                    el().absolute(x: 80, y: 10).size(60, 40).groupFill(.white)
                        .border(1, .transparent).groupBorder(Self.green),
                    el().absolute(x: 150, y: 10).size(60, 40).bg(Self.blue).groupFill(.transparent)
                        .border(2, .black).groupBorder(.transparent),
                    el().absolute(x: 220, y: 10).size(60, 40).groupBorder(Self.red)
                ]))
        }
        let rest = draw(rt, 0, native)
        let count = rt.commitCount
        #expect(rest.first { $0.rect.x == 10 }?.fill == Self.redPx)
        #expect(rest.first { $0.rect.x == 150 }?.fill == Self.bluePx)
        #expect(!rest.contains { $0.rect.x == 80 || $0.rect.x == 220 })
        rt.pointerMove(to: Vec2(310, 30), at: 0.01)
        let lit = draw(rt, 0.02, native)
        #expect(lit.contains { $0.rect.x == 10 && $0.fill == Self.greenPx })
        #expect(lit.contains { $0.rect.x == 10 && $0.border == Self.bluePx })
        #expect(lit.contains { $0.rect.x == 80 && $0.border == Self.greenPx })
        #expect(!lit.contains { $0.rect.x == 150 || $0.rect.x == 220 })
        rt.pointerMove(to: Vec2(310, 100), at: 0.03)
        let again = draw(rt, 0.04, native)
        #expect(again.first { $0.rect.x == 10 }?.fill == Self.redPx)
        #expect(rt.commitCount == count)
    }

    @Test("Local hover and press outrank the group, corner changes leave hit geometry alone", arguments: [false, true])
    func precedence(_ native: Bool) throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(240, 100), pixelScale: 1) { _, _ in
            row().key("scope").size(240, 100).hoverGroup().hoverMotion(.instant, .instant)
                .child(el().key("tile").size(100, 80).bg(.black).border(2, .white).rounded(2)
                    .groupFill(Self.green).groupRadius(9).groupBorder(Self.red)
                    .hoverFill(Self.red).hoverRadius(0).hoverBorder(Self.green)
                    .pressFill(Self.blue).pressBorder(.black)
                    .hoverMotion(.instant, .instant).pressMotion(.instant, .instant)
                    .onClick { _, _ in })
        }
        let rest = try #require(draw(rt, 0, native).first { $0.rect.z == 100 })
        #expect(rest.radii == SIMD4(repeating: 2))
        let rect = try #require(rt.element(byKey: "tile")).rect
        rt.pointerMove(to: Vec2(170, 20), at: 0.1)
        let group = try #require(draw(rt, 0.1, native).first { $0.rect.z == 100 })
        #expect(group.fill == Self.greenPx)
        #expect(group.radii == SIMD4(repeating: 9))
        rt.pointerMove(to: Vec2(40, 20), at: 0.2)
        let hover = try #require(draw(rt, 0.2, native).first { $0.rect.z == 100 })
        #expect(hover.fill == Self.redPx)
        #expect(hover.radii == .zero)
        rt.pointerDown(at: Vec2(40, 20), at: 0.3)
        let press = try #require(draw(rt, 0.3, native).first { $0.rect.z == 100 })
        #expect(press.fill == Self.bluePx)
        rt.pointerUp(at: Vec2(40, 20), at: 0.4)
        let up = try #require(draw(rt, 0.4, native).first { $0.rect.z == 100 })
        #expect(up.fill == Self.redPx)
        #expect(rt.element(byKey: "tile")?.rect == rect)
        #expect(rt.hitTest(at: Vec2(1, 1))?.node.key == "tile")
    }

    @Test("Group motion fades each gradient span, then suppresses them all", arguments: [false, true])
    func gradient(_ native: Bool) throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(240, 120), pixelScale: 1) { _, _ in
            let slow = Anim<Float>(curve: .linear(0.2))
            return row().size(240, 100).hoverGroup().hoverMotion(.instant, .instant)
                .child(el().key("tile").size(100, 80).groupFill(Self.green).groupMotion(slow, slow)
                    .linearGradient(angle: 0, stops: [
                        GradientStop(Self.red, at: 0), GradientStop(.black, at: 0.35), GradientStop(Self.blue, at: 1)
                    ]))
        }
        let rest = draw(rt, 0, native)
        #expect(rest.filter(\.gradient).count == 2)
        rt.pointerMove(to: Vec2(180, 20), at: 0)
        _ = draw(rt, 0, native)
        let mid = draw(rt, 0.1, native)
        #expect(mid.filter(\.gradient).count == 2)
        for box in mid where box.gradient { #expect(abs(box.fill.w - 0.5) < 0.01) }
        let solid = try #require(mid.first { !$0.gradient && $0.rect.z == 100 })
        // The legacy rectangle ABI stores straight RGBA. RenderInstance stores
        // premultiplied RGBA. Both must supply the same half-green contribution.
        let contribution = native ? solid.fill.y : solid.fill.y * solid.fill.w
        #expect(abs(contribution - 0.5) < 0.01)
        #expect(abs(solid.fill.w - 0.5) < 0.01)
        let full = draw(rt, 0.3, native)
        #expect(!full.contains { $0.gradient })
        #expect(full.contains { $0.fill == Self.greenPx })
    }

    @Test("A named ancestor lights a sibling on keyboard focus, hover-alone hides pointer group", arguments: [false, true])
    func namedFocus(_ native: Bool) throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(320, 100), pixelScale: 1) { _, _ in
            row().size(320, 100).children([
                row().key("scope").size(200, 80).hoverGroup().hoverMotion(.instant, .instant).children([
                    el().key("field").size(80, 50).bg(.black).focusable(true).hoverAlone(),
                    el().key("icon").size(40, 40).bg(Self.red)
                        .groupFill(Self.green).groupFocusWithin("scope").groupRadius(10)
                ]),
                el().size(80, 50).focusable(true)
            ])
        }
        _ = draw(rt, 0, native)
        rt.pointerMove(to: Vec2(150, 20), at: 0.01)
        let lit = draw(rt, 0.02, native)
        #expect(lit.first { $0.rect.z == 40 }?.fill == Self.greenPx)
        rt.pointerMove(to: Vec2(20, 20), at: 0.03)
        let alone = draw(rt, 0.2, native)
        #expect(alone.first { $0.rect.z == 40 }?.fill == Self.redPx)
        rt.pointerMove(to: Vec2(310, 90), at: 0.3)
        _ = rt.keyDown(KeyEvent(key: .tab), at: 0.4)
        let focus = draw(rt, 0.41, native)
        let icon = try #require(focus.first { $0.rect.z == 40 })
        #expect(icon.fill == Self.greenPx)
        #expect(icon.radii == SIMD4(repeating: 10))
    }

    @Test("Nonfinite radii sanitize to zero without changing authored clips")
    func sanitize() {
        let tile = El<Void>().rounded(4).hoverRadius(.nan).groupRadius(-1)
        #expect(tile._cold?.hoverRadius == 0)
        #expect(tile._cold?.groupRadius == 0)
        let tracks = InteractionPaint(group: 1, hover: 0.001, press: 0)
        #expect(tracks.radius(tile) == 0)
    }
}
