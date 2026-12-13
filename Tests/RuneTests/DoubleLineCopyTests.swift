import Testing
@testable import Rune

@Suite struct DoubleLineCopyTests {
    @Test func strokesRemainSeparatedAtFractionalScales() throws {
        for scale: Float in [1, 1.25, 1.5, 2] {
            let rt = Runtime(state: (), viewport: Vec2(240, 80), pixelScale: scale) { _, _ in
                col().p(12).child(
                    rich([TextSpan("TOTAL", weight: 700), TextSpan("     VOID")])
                        .key("p").font(TextStyle(size: 14).lh(24))
                        .overline(0..<5, .srgb(0, 0, 1))
                        .doubleUnderlines([(0..<5, .srgb(1, 0, 0)), (3..<3, .white)])
                        .doubleStrike(5..<14, .srgb(0, 1, 0)))
            }
            let frame = rt.renderFrame(at: 0)
            func lines(_ channel: Int) -> [SIMD4<Float>] {
                frame.instances.filter { instance in
                    let color = instance.fill
                    return color[channel] > 0.98 && color[(channel + 1) % 3] < 0.02 &&
                        color[(channel + 2) % 3] < 0.02
                }.map(\.rect).sorted { $0.y < $1.y }
            }
            let over = lines(2), strike = lines(1), under = lines(0)
            try #require(over.count == 1 && strike.count == 2 && under.count == 2)
            #expect(over[0].y < strike[0].y)
            #expect(strike[1].y < under[0].y)
            for pair in [under, strike] {
                let first = pair[0], second = pair[1]
                #expect(first.x == second.x && first.z == second.z)
                #expect(first.w == second.w && first.w >= 1)
                #expect(first.y == first.y.rounded() && second.y == second.y.rounded())
                #expect(second.y - (first.y + first.w) >= 1)
            }
            var transparent = frame
            transparent.clearColor = .zero
            var target = CpuBootTarget(width: frame.width, height: frame.height)
            _ = try CpuBoot.paint(.init(frame: transparent), into: &target, threads: 1)
            let pixels = target.toRGBA8Tight()
            for pair in [under, strike] {
                let x = Int(pair[0].x) + 2
                let gap = Int(pair[0].y + pair[0].w)
                let top = Int(pair[0].y)
                let bottom = Int(pair[1].y)
                func alpha(_ y: Int) -> UInt8 { pixels[(y * frame.width + x) * 4 + 3] }
                #expect(alpha(top) == 255)
                #expect(alpha(gap) == 0)
                #expect(alpha(bottom) == 255)
            }
        }
    }

    @Test func selectionExportsSemanticStrikeAndStyledCSS() throws {
        let rt = Runtime(state: (), viewport: Vec2(300, 100), pixelScale: 1) { _, _ in
            col().key("doc").selectionGroup().child(
                rich([TextSpan("old", weight: 700), TextSpan(" error ok")])
                    .key("line").selectable(true)
                    .textDecoration(.strikethrough(0..<3).dashed())
                    .textDecoration(.underline(4..<9).wavy().color(.srgb(1, 0, 0))
                        .thickness(1.5).offset(2)))
        }
        _ = rt.frame(at: 0)
        rt.update { _, tx in tx.selectAllText("doc") }
        _ = rt.frame(at: 0)
        #expect(rt.copySelectionHTML() == "<p><strong><s>old</s></strong> error ok</p>")
        let html = rt.exportHTMLNodes().map(\.inner).joined()
        #expect(html.contains("text-decoration-line:line-through;"))
        #expect(html.contains(#"text-decoration-style:dashed">old</span>"#))
        #expect(html.contains("text-decoration-style:wavy;"))
        #expect(html.contains(#"text-underline-offset:2px">error</span>"#))
    }
}
