import Testing
import RuneMotion
@testable import Rune

@Suite("Clip-relative soft edges")
struct SoftEdgeInheritanceTests {
    private typealias Edges = SIMD4<Float>

    @Test func inheritedWidthsUseTheActiveClipOnEachEdge() {
        let base = Edges(0, 0, 200, 200)
        let inner = Edges(10, 10, 190, 190)
        let outer = Edges(20, 20, 180, 180)
        func check(
            inherited: Float, origin: Edges = base, clip: Edges, rect: Edges,
            own: Edges, replaces: Bool
        ) {
            let original = Edges(repeating: inherited)
            var width = original, active = origin
            inheritFade(width: &width, origin: &active, clip: clip, rect: rect, own: own)
            #expect(width == (replaces ? own : original))
            #expect(active == (replaces ? rect : origin))
        }
        check(inherited: 20, clip: Edges(30, 30, 170, 170), rect: Edges(-96, -96, 296, 296),
              own: Edges(repeating: 150), replaces: true)
        check(inherited: 20, clip: inner, rect: base, own: Edges(repeating: 40), replaces: true)
        let brighter = Edges(-20, -20, 220, 220)
        check(inherited: 20, clip: inner, rect: brighter, own: Edges(repeating: 40), replaces: false)
        var width = Edges(repeating: 10), active = outer
        inheritFade(width: &width, origin: &active, clip: outer, rect: Edges(13, 13, 187, 187),
                    own: Edges(repeating: -25))
        #expect(width == Edges(repeating: 18) && active == outer)
        check(inherited: 0, origin: NO_CLIP, clip: outer, rect: outer, own: Edges(8, -8, 8, -8), replaces: true)
        check(inherited: STOP_FADE_BIAS + 20, clip: inner, rect: brighter,
              own: Edges(repeating: STOP_FADE_BIAS + 40), replaces: false)
        width = Edges(repeating: -20)
        active = base
        inheritFade(width: &width, origin: &active, clip: inner, rect: base,
                    own: Edges(repeating: STOP_FADE_BIAS + 40))
        #expect(width == Edges(repeating: -40) && active == base)
    }

    @Test(arguments: [Float(20), 6])
    func partialScrollRetainsOffsetAcrossNestedClip(padding: Float) throws {
        let rt = Runtime<Float>(state: padding, viewport: Vec2(240, 240), pixelScale: 2) { pad, _ in
            var content: El<Float> = col().w(400)
            for row in 0..<20 {
                content = content.child(el().key("r\(row)").size(400, 20).bg(.white))
            }
            return col().size(240, 240).p(pad).clipFade(left: 12, top: 12, right: 12, bottom: 12)
                .child(col().key("inner-scroll").sizeFull().scrollXY().scrollEdgeFade(24).child(content))
        }
        _ = rt.renderFrame(at: 0)
        let hidden: Float = padding >= 12 ? 3 : 9
        rt.update(at: 0) { _, tx in tx.scrollToInstant("inner-scroll", x: hidden, y: hidden) }
        let frame = rt.renderFrame(at: 1.0 / 60)
        let tile = try #require(frame.instances.first { $0.fill.w > 0.99 })
        let (width, offset) = unpackFade(tile.fade)
        for axis in [0, 1] {
            #expect(offset[axis] > 0.05 && offset[axis] < 0.95)
            #expect(abs((1 - offset[axis]) * width[axis] - 48) < 1)
        }
        for axis in [2, 3] {
            #expect(abs(width[axis] - 48) < 0.5)
            #expect(offset[axis] < 0.02)
        }
    }

    @Test func growingRowKeepsItsFeatherAcrossOverflowAndInnerWheelOverlap() throws {
        let rt = Runtime<Bool>(state: false, viewport: Vec2(200, 160), pixelScale: 2) { mounted, _ in
            var rows: El<Bool> = col().key("rows").wFull().growth().child(el().key("head").wFull().h(40))
            if mounted {
                let wheel: El<Bool> = el().key("wheel").h(20).clipFadeLinear(top: 1.5, bottom: 1.5)
                    .child(text("1").font(TextStyle(size: 14, weight: 500)).color(.white))
                let cmd: El<Bool> = row().key("cmd").wFull().h(30).pt(5)
                    .foldGlide(Spring(duration: 0.26, bounce: 0)).foldFeather(10).child(wheel)
                rows = rows.child(cmd)
            }
            return col().size(200, 160).scrollY(stickBottom: true).child(rows)
        }
        _ = rt.renderFrame(at: 0)
        rt.update(at: 0) { state, tx in
            state = true
            tx.growVisibleTail("rows")
        }
        var overflow = false
        var overlap = false
        for i in 1...30 {
            let frame = rt.renderFrame(at: Double(i) / 120)
            let height = try #require(rt.element(byKey: "cmd")?.rect[3])
            // Mixed curves isolate the smooth feather on an enclosing layer.
            var enclosing: [Float] = []
            var glyphs: [Float] = []
            for instance in frame.instances {
                switch instance.params.y {
                case KIND_LAYER: enclosing.append(unpackFade(instance.fade).width.w)
                case KIND_LAYER_END: _ = enclosing.popLast()
                case KIND_GLYPH: glyphs.append(enclosing.reduce(unpackFade(instance.fade).width.w, max))
                default: break
                }
            }
            guard !glyphs.isEmpty else { continue }
            if height >= 12 && height < 24.5 {
                overflow = true
                #expect(glyphs.allSatisfy { $0 > 6 }, "wheel exceeds height \(height) with widths \(glyphs)")
            }
            if height >= 25.1 && height < 27 {
                overlap = true
                #expect(glyphs.allSatisfy { $0 > 6 }, "wheel intersects feather at \(height) with widths \(glyphs)")
            }
        }
        #expect(overflow && overlap)
    }
}
