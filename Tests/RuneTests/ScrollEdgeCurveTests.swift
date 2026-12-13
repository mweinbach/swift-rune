import RuneMotion
import Testing
@testable import Rune

@Suite("Scroll edge curves and sticky section handoff", .serialized)
struct ScrollEdgeCurveTests {
    @Test("Partial ramps invert the actual piecewise-linear opacity curve")
    func partialCurve() {
        let curve = ScrollFade.strength(28).linear().fullAt(20).stops([
            (.nan, 0.1), (0.8, 0.5), (0.25, 0.125), (0.90, 0.9), (0.95, 0.95)
        ])
        #expect(!curve.style.linear)
        #expect(curve.style.stops == [ScrollFadeStop(0.25, 0.125), ScrollFadeStop(0.8, 0.5), ScrollFadeStop(0.9, 0.9)])
        #expect(curve.linear().style.stops == nil)
        #expect(curve.stops([(0.25, 0.7), (0.6, 0.1)]).style.stops == [
            ScrollFadeStop(0.25, 0.7), ScrollFadeStop(0.6, 0.7), ScrollFadeStop(1, 1)
        ])
        for (hidden, expectedOffset) in [(10.0, Float(0.8)), (17.5, 0.25), (18.75, 0.125), (20, 0), (24, 0)] {
            let ramp = ScrollEdgeMath.edgeRamp(style: curve.style, width: 28, hidden: hidden, scale: 1)
            #expect(abs(ramp.offset - expectedOffset) < 0.0001)
            #expect(abs((1 - ramp.offset) * ramp.width - 28) < 0.001)
        }
        let feather = ScrollFade.feather(10).stops([(0.2, 0.1)])
        let ramp = ScrollEdgeMath.edgeRamp(style: feather.style, width: 20, hidden: 4, scale: 2)
        #expect(ramp.width == 8)
        #expect(ramp.offset == 0)
        #expect(ScrollFade.strength(100_000).width == 65504)
        #expect(ScrollFade.feather(.infinity).width == 65504)
        #expect(ScrollEdgeMath.edgeRamp(style: curve.style, width: 6000, hidden: 0.001, scale: 1).width == 65504)
    }

    @MainActor
    @Test("An explicit linear end does not reuse the start's stop tag")
    func distinctEnd() throws {
        let fade = ScrollFade.strength(28).fullAt(20).stops([(0.8, 0.5)]).withEnd(.strength(14).linear())
        let runtime = Runtime(state: (), viewport: Vec2(200, 200), pixelScale: 2) { _, _ in
            col().key("scroll").size(200, 200).scrollY().scrollFade(fade)
                .child(el().size(200, 500).shrink(0).bg(.white))
        }
        _ = runtime.renderFrame(at: 0)
        runtime.update { _, tx in tx.scrollToInstant("scroll", x: 0, y: 10) }
        let frame = runtime.renderFrame(at: 0.1)
        let child = try #require(frame.instances.first { $0.fill.x > 0.9 })
        let edge = unpackFade(child.fade)
        #expect(edge.width.y == 280)
        #expect(abs(edge.offset.y - 0.8) < 0.004)
        #expect(child.fade.z & 0x8000 != 0)
        #expect(child.fade.z & 0x80000000 == 0)
        #expect(edge.width.w == -28)
        #expect(frame.fadeStops == packFadeStops([ScrollFadeStop(0.8, 0.5)]))
    }

    @MainActor
    @Test("A transformed sticky header keeps an unsnapped clip at fractional scales", arguments: [Float(0), 0.15])
    func tiltedHeader(_ tilt: Float) throws {
        let runtime = Runtime(state: (), viewport: Vec2(200, 200), pixelScale: 1.25) { _, _ in
            col().key("scroll").size(200, 200).scrollY().scrollFade(.strength(28).belowSticky())
                .child(col().wFull().shrink(0)
                    .child(el().key("hdr").wFull().h(27).shrink(0).bg(.black).stickyTop(2).rotateX(tilt))
                    .child(el().wFull().h(500).shrink(0).bg(Color(r: 0, g: 1, b: 0, a: 1))))
        }
        _ = runtime.renderFrame(at: 0)
        runtime.update { _, tx in tx.scrollToInstant("scroll", x: 0, y: 105.5) }
        let frame = runtime.renderFrame(at: 0)
        let row = try #require(frame.instances.first { $0.fill.y > 0.9 && $0.fill.x == 0 })
        let expected: Float = tilt == 0 ? 36 : 36.25
        #expect(abs(row.clip.y - expected) < 0.001)
    }

    private static func section(_ key: String, header: Color, row: Color) -> El<Void> {
        var section: El<Void> = col().key("sec-" + key).wFull().shrink(0)
            .child(el().key("hdr-" + key).wFull().h(28).shrink(0).bg(header).stickyTop(0))
        for i in 0..<10 {
            section = section.child(el().key("\(key)-\(i)").wFull().h(28).shrink(0).bg(row))
        }
        return section
    }

    @MainActor
    @Test("Rows fade beneath a pinned header and stay clipped during push-off", arguments: [Float(1), 2])
    func handoff(scale: Float) throws {
        let runtime = Runtime(state: (), viewport: Vec2(200, 200), pixelScale: scale) { _, _ in
            col().key("scroll").size(200, 200).scrollY()
                .scrollFade(.strength(28).belowSticky().withEnd(.strength(16)))
                .child(col().key("list").wFull().shrink(0)
                    .child(Self.section("a", header: Color(r: 1, g: 0, b: 0, a: 1), row: Color(r: 0, g: 1, b: 0, a: 1)))
                    .child(Self.section("b", header: Color(r: 0, g: 0, b: 1, a: 1), row: Color(r: 1, g: 1, b: 0, a: 1))))
        }
        _ = runtime.renderFrame(at: 0)
        for offset: Float in [140, 284, 294, 304, 140] {
            runtime.update { _, tx in tx.scrollToInstant("scroll", x: 0, y: offset) }
            let frame = runtime.renderFrame(at: 0)
            let header = try #require(frame.instances.first { $0.fill.x > 0.9 && $0.fill.y == 0 })
            #expect(header.clip.y == 0)
            #expect(unpackFade(header.fade).width.y == 0)
            let rows = frame.instances.filter { $0.fill.y > 0.9 && $0.fill.x == 0 }
            if offset == 140 {
                #expect(!rows.isEmpty)
                for row in rows {
                    #expect(abs(row.clip.y - 28 * scale) < 0.5)
                    #expect(unpackFade(row.fade).width.y == 28 * scale)
                }
            } else {
                let bottom = (308 - offset) * scale
                #expect(abs(header.rect.y + header.rect.w - bottom) < 0.5)
                #expect(rows.isEmpty)
                let next = try #require(frame.instances.first { $0.fill.z > 0.9 && $0.fill.y == 0 })
                #expect(next.clip.y == 0)
                #expect(unpackFade(next.fade).width.y == 0)
                #expect(abs(next.rect.y - bottom) < 0.5)
            }
        }
    }
}
