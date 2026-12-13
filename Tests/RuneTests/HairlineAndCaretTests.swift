import Testing
import RuneMotion
@testable import Rune

@Suite("Paint-only hairlines and insertion bars")
@MainActor
struct HairlineAndCaretTests {
    @Test func hairlineCoverageInBothOrientations() {
        for (extent, inset, width, alpha): (Float, Float, Float, Float) in [
            (1, 0, 1, 0.5), (1.5, 0.375, 1, 1), (2, 0.5, 1, 1), (3, 0.75, 1.5, 1)
        ] {
            let (h, ha) = PixelSnap.hairline(SIMD4(10, 20, 90, 20 + extent.rounded()),
                                            exact: SIMD4(10, 20, 90, 20 + extent))
            let (v, va) = PixelSnap.hairline(SIMD4(10, 20, 10 + extent.rounded(), 90),
                                            exact: SIMD4(10, 20, 10 + extent, 90))
            #expect(h == SIMD4(10, 20 + inset, 90, 20 + inset + width))
            #expect(v == SIMD4(10 + inset, 20, 10 + inset + width, 90))
            #expect(ha == alpha && va == alpha)
        }
    }

    @Test func paintedRuleKeepsItsFullLayoutAndAccessibilityBox() throws {
        for scale: Float in [1, 1.5, 2] {
            let rt = Runtime(state: 0, viewport: Vec2(100, 40), pixelScale: scale) { _, _ in
                col().key("root").sizeFull().child(hairline(.white).w(60).key("rule"))
            }
            let frame = rt.frame(at: 0)
            let rule = try #require(rt.element(byKey: "rule"))
            #expect(rule.rect == [0, 0, 60, 1])
            #expect(rt.accessibilitySnapshot().children.first?.frame == .fromXYWH(0, 0, 60, 1))
            let ink = try #require(frame.primitives.first { $0.fill.w > 0 && $0.rect.z == 60 * scale })
            #expect(ink.rect == SIMD4(0, scale == 1 ? 0 : scale * 0.25, 60 * scale, 1))
            #expect(ink.fill.w == (scale == 1 ? 0.5 : 1))
        }
    }

    @Test func unstyledCaretKeepsSwiftGeometryAndExplicitDefaultUsesRuneGeometry() {
        let field = textInput(key: "notes", \TextEdit.self)
        let styled = field.caretStyle(.default)
        let line = SIMD4<Float>(4, 8, 1.5, 20)
        let plainBar = DrawnCaret(line: line, originX: 0, scale: Vec2(1, 1), pixelScale: 2,
                                  style: field._cold?.caretStyle)
        let styledBar = DrawnCaret(line: line, originX: 0, scale: Vec2(1, 1), pixelScale: 2,
                                   style: styled._cold?.caretStyle)
        #expect(plainBar.rect == SIMD4(8, 16, 3, 40))
        #expect(styledBar.rect == SIMD4(8, 20, 3, 32))
        #expect(styledBar.radius == 0)
        let fractional = DrawnCaret(line: SIMD4(0, 0, 1.5, 16.25), originX: 0, scale: Vec2(1, 1),
                                    pixelScale: 2, style: .default)
        #expect(abs(fractional.rect.y - 3.3) < 1e-5)
        #expect(abs(fractional.rect.w - 26.4) < 1e-5)
    }
}
