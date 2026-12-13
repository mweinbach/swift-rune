import Foundation
import Testing
@testable import Rune
@testable import RuneKit

@Suite("Markdown stationary table cards")
struct MarkdownTableCardTests {
    private let word = "Pneumonoultramicroscopic"
    private var mega: String {
        let row = String(repeating: "| \(word) ", count: 10) + "|\n"
        return row + String(repeating: "|---", count: 10) + "|\n" + row
    }
    private let narrow = "| Who | Role |\n|---|---|\n| Ada | Writer |\n"

    private struct State {
        let source: String
        let style: MarkdownStyle
        let width: Float
        var streaming: Bool
        var clicked: [String] = []
    }
    private typealias Table = Runtime<State>

    private func make(
        _ src: String, _ style: MarkdownStyle,
        width: Float = 600, scale: Float = 1, streaming: Bool = false, wide: Bool = true
    ) -> Table {
        let state = State(source: src, style: style, width: width, streaming: streaming)
        let rt = Table(state: state, viewport: Vec2(width + 40, 600), pixelScale: scale) { d, _ in
            let md = Markdown(d.source).streaming(d.streaming).scrollWide(wide).view(for: State.self)
                .onLink { state, url in state.clicked.append(url) }
                .render(d.style).key("md")
            return col().wFull().child(col().w(d.width).child(md))
        }
        rt.srgbBlend = false
        _ = rt.frame(at: 0)
        return rt
    }

    private func node(_ rt: Table, _ key: String) throws -> ElementInfo {
        try #require(rt.element(byKey: key), "Expected table node \(key)")
    }

    private func outer(_ rt: Table) throws -> ElementInfo {
        try #require(rt.elements().first { $0.role == .table && !$0.exiting })
    }

    private func advance(_ rt: Table, _ frames: Int) -> RenderFrame {
        for _ in 1..<frames { _ = rt.frame(at: rt.currentTime + 1.0 / 60) }
        return rt.renderFrame(at: rt.currentTime + 1.0 / 60)
    }

    private func close(_ a: SIMD4<Float>, _ b: SIMD4<Float>, _ epsilon: Float = 0.001) -> Bool {
        (0..<4).allSatisfy { abs(a[$0] - b[$0]) < epsilon }
    }

    private func barStyle(_ kit: Kit, width: Float = 600) -> MarkdownStyle {
        MarkdownStyle.fromKit(kit).tableCard(kit).textWidth(width)
            .tableScrollBar(thumb: kit.c.borderMuted, thumbHover: kit.c.borderStrong)
    }

    private func fades(_ frame: RenderFrame, _ edge: Int) -> Bool {
        frame.instances.contains { unpackFade($0.fade).width[edge] > 0 }
    }

    @Test(arguments: [true, false])
    func cardRetainsPositionFillShadowAndCornersWhileRowsScroll(dark: Bool) throws {
        let kit = Kit.neutral(dark: dark)
        let rt = make(mega, barStyle(kit))
        let plain = make(mega, .fromKit(kit).tableCard(kit).textWidth(600))
        let card = try outer(rt).rect
        let bare = try outer(plain).rect
        #expect(abs(card[3] - bare[3]) < 0.01)
        let header = try node(rt, "th").rect
        let body = try node(rt, "tb")
        let box = body.rect
        #expect(body.radius == 4)
        #expect(body.fill == kit.c.bgBase)
        let raised = rt.presentedPose("tb")?.shadows
        #expect(raised == kit.shadowLayers(kit.elevation.raised))
        #expect(abs(box[0] - card[0] - 2) < 0.02)
        #expect(abs(box[1] - header[1] - header[3]) < 0.02)
        #expect(abs(card[0] + card[2] - box[0] - box[2] - 2) < 0.02)
        #expect(abs(card[1] + card[3] - box[1] - box[3] - 2) < 0.02)

        func checkFill(_ frame: RenderFrame) throws {
            let found = frame.instances.first { item in
                item.params.y == KIND_RECT && close(item.fill, kit.c.bgBase.premul())
                    && (0..<3).allSatisfy { abs(item.rect[$0] - box[$0]) < 0.5 }
            }
            let fill = try #require(found, "Stationary background fill")
            #expect(unpackFade(fill.fade).width == .zero)
            #expect(fill.radii == SIMD4<Float>(repeating: 4))
        }
        let initial = rt.renderFrame(at: 0)
        try checkFill(initial)
        #expect(fades(initial, 2))
        rt.wheelXY(300, box[1] + 10, dx: -240, dy: 0)
        let mid = advance(rt, 30)
        let midBox = try node(rt, "tb").rect
        let midHeader = try node(rt, "th").rect
        #expect(midBox == box)
        #expect(midHeader[0] < header[0] - 100)
        try checkFill(mid)
        #expect(fades(mid, 0) && fades(mid, 2))
        rt.wheelXY(300, box[1] + 10, dx: -4000, dy: 0)
        let end = advance(rt, 30)
        let endBox = try node(rt, "tb").rect
        #expect(endBox == box)
        try checkFill(end)
        #expect(!fades(end, 2))
    }

    @Test func fittingFlatAndContentWidthTables() throws {
        let kit = Kit.neutral(dark: true)
        let fit = make(narrow, barStyle(kit))
        let fitFrame = fit.renderFrame(at: 0)
        let bar = fit.element(byKey: "scroll-bar")
        #expect(bar == nil)
        #expect(!fades(fitFrame, 2))
        let body = try node(fit, "tb").rect
        let content = try node(fit, "tbc").rect
        #expect(body == content)
        let flat = make(mega, .neutral(dark: true).tableOutline(nil).textWidth(600))
        let flatCard = flat.element(byKey: "tb")
        let flatEnd = flat.element(byKey: "s-end")
        #expect(flatCard == nil)
        #expect(flatEnd != nil)
        let natural = make(mega, .fromKit(kit).tableCard(kit))
        let roles = natural.elements().filter { $0.role == .table }.count
        #expect(roles == 1)
        let viewport = natural.element(byKey: "scroll")
        #expect(viewport != nil)
    }

    @Test func overlayFollowsHoverAndLeavesBottomLinksInteractive() throws {
        let kit = Kit.neutral(dark: true)
        let hover = Color(r: 0.2, g: 0.5, b: 0.9, a: 0.5)
        let cols = String(repeating: " \(word) |", count: 4)
        let src = "| Multi line wrapped heading [docs](https://example.com/a) |\(cols)\n"
            + "|---|---|---|---|---|\n| first row |\(cols)\n"
            + "| last row | \(word) | [bottom-link](https://example.com/bottom) | \(word) | \(word) |\n"
        let style = barStyle(kit, width: 480).tableCellPadding(x: 12, y: 2)
            .linkIcons(14, 4).tableRowHover(hover)
        for (scale, streaming) in [(Float(1), false), (Float(2), false), (Float(2), true)] {
            let rt = make(src, style, width: 480, scale: scale, streaming: streaming)
            let header = try node(rt, "th").rect
            let box = try node(rt, "tb").rect
            #expect(header[3] > 40)
            #expect(abs(box[1] - header[1] - header[3]) < 0.01)
            if streaming { continue }
            let initial = try node(rt, "scroll-bar").opacity
            #expect(initial == 0)
            let row = try node(rt, "r1").rect
            rt.pointerMove(to: Vec2(row[0] + 24, row[1] + row[3] / 2), at: rt.currentTime)
            let hovered = advance(rt, 20)
            let shown = try node(rt, "scroll-bar").opacity
            #expect(shown > 0.9)
            let mask = try hoverMask(hovered, hover, y: row[1] * scale)
            let corners = unpackClipRadii(mask.fade.w)
            #expect(abs(corners.z - 4 * scale) < 0.01)
            #expect(abs(corners.w - 4 * scale) < 0.01)
            let link = try #require(rt.find("https://example.com/bottom"))
            rt.pointerMove(to: link, at: rt.currentTime)
            _ = advance(rt, 1)
            rt.pointerDown(at: link, at: rt.currentTime)
            rt.pointerUp(at: link, at: rt.currentTime)
            _ = advance(rt, 1)
            let clicks = rt.state.clicked
            #expect(clicks == ["https://example.com/bottom"])

            let slot = try node(rt, "thumb-slot").rect
            let point = Vec2(slot[0] + slot[2] * 0.5, slot[1] + slot[3] * 0.5)
            let end = Vec2(point.x + 80, point.y)
            rt.pointerMove(to: point, at: rt.currentTime)
            rt.pointerDown(at: point, at: rt.currentTime)
            rt.pointerMove(to: end, at: rt.currentTime)
            rt.pointerUp(at: end, at: rt.currentTime)
            _ = advance(rt, 1)
            let finalHeader = try node(rt, "th").rect
            let finalBox = try node(rt, "tb").rect
            #expect(finalHeader[0] < header[0] - 40)
            #expect(finalBox == box)
        }
    }
}

extension MarkdownTableCardTests {
    @Test func rowMetricsLiveInTheOwningRuntime() throws {
        final class Metrics {
            var cache: MarkdownTableWidthCaches?
        }
        let a = Metrics(), b = Metrics()
        let source = narrow
        func table(_ metrics: Metrics) -> Runtime<Bool> {
            let runtime = Runtime(state: true, viewport: Vec2(600, 300)) { visible, _ in
                metrics.cache = MarkdownTableWidthCaches.shared
                if visible { return Markdown(source).render(.neutral(dark: true)) }
                return col()
            }
            _ = runtime.frame(at: 0)
            return runtime
        }
        let first = table(a), second = table(b)
        let rows = try #require(a.cache)
        let moreRows = try #require(b.cache)
        #expect(rows !== moreRows)
        #expect(rows.widths.count == 1)
        #expect(rows.rowWidths.count == 2)
        #expect(moreRows.rowWidths.count == 2)
        first.update(at: 0) { visible, _ in visible = false }
        _ = first.frame(at: 1)
        first.rest()
        #expect(rows.widths.count == 0)
        #expect(rows.rowWidths.count == 0)
        _ = second.frame(at: 1)
        #expect(moreRows.widths.count == 1)
        #expect(moreRows.rowWidths.count == 2)
    }

    private func checkSeam<T>(_ rt: Runtime<T>, _ context: String) throws -> Float {
        let header = try #require(rt.element(byKey: "th")).rect
        let box = try #require(rt.element(byKey: "tb")).rect
        let content = try #require(rt.element(byKey: "tbc")).rect
        #expect(abs(box[1] - header[1] - header[3]) < 0.001, "\(context)")
        #expect(abs(box[1] - content[1]) < 0.001, "\(context)")
        #expect(abs(box[3] - content[3]) < 0.001, "\(context)")
        return header[3]
    }

    @Test func headersWithEmojiLinksAndBidiUseTheActualRowBoundary() throws {
        let kit = Kit.neutral(dark: true)
        func icon(_ w: Int, _ h: Int) -> Pixels {
            let pixels = Pixels()
            pixels.set(width: UInt32(w), height: UInt32(h), rgba: Array(repeating: 255, count: w * h * 4))
            return pixels
        }
        let small = icon(24, 24), wide = icon(160, 20)
        let favicon = RGBA8Atlas(width: 16, height: 16, texels: Array(repeating: 255, count: 16 * 16 * 4))
        let cols = String(repeating: " \(word) |", count: 3)
        let header = "| Status :very_long_emoji_shortcode_identifier_name: | Banner :wide_banner: ok |"
        let overflowing = header + cols + "\n|---|---|---|---|---|\n| green | ready |\(cols)\n"
        let fit = header + "\n|---|---|\n| green | ready |\n"
        let bidi = "| العنوان `pkg/mod.rs` https://example.com/path | Go to [alpha-beta](https://example.com/docs)"
            + " and [gh](https://github.com/org/repo) | \(word) | \(word) |\n"
            + "|---|---|---|---|\n| صف أول | تفاصيل | \(word) | \(word) |\n"
        let cases: [(String, [Float])] = [(overflowing, [420, 520]), (fit, [320, 640]), (bidi, [360, 410, 440, 470, 760])]
        for scale in [Float(1), 1.5, 2] {
            for (doc, widths) in cases {
                for width in widths {
                    let style = MarkdownStyle.fromKit(kit).tableCard(kit).textWidth(width).linkIcons(14, 4)
                    let rt = Runtime<Void>(state: (), viewport: Vec2(width + 40, 600), pixelScale: scale) { _, _ in
                        let md: El<Void> = Markdown(doc).scrollWide()
                            .emoji { name in
                                switch name {
                                case "very_long_emoji_shortcode_identifier_name": return small
                                case "wide_banner": return wide
                                default: return nil
                                }
                            }
                            .linkFavicon { $0.contains("example.com/docs") ? favicon : nil }
                            .render(style).key("md")
                        return col().wFull().child(col().w(width).child(md))
                    }
                    _ = rt.frame(at: 0)
                    _ = try checkSeam(rt, "scale \(scale), width \(width)")
                }
            }
        }
    }

    #if !os(WASI)
    @Test func pendingAndResolvedFormulasKeepTheHeaderSeam() throws {
        let kit = Kit.neutral(dark: true)
        let style = MarkdownStyle.fromKit(kit).tableCard(kit)
        let size = (style.tableFont ?? style.body).size * (Float(1.1) / 1.21)
        let raw = "$$\\frac{\\frac{a}{b}}{\\frac{c}{d}}$$"
        func warm(_ math: String) throws {
            for _ in 0..<1000 {
                switch KitMath.pollInline(math, bodyPt: size, ink: style.tableHeadText, scale: style.mathScale) {
                case .ready: return
                case .pending: Thread.sleep(forTimeInterval: 0.01)
                case .failed: throw NSError(domain: "Math render failed", code: 1)
                }
            }
            throw NSError(domain: "Timed out rendering math", code: 2)
        }
        let source = "| Live \(raw) | \(word) |\n|---|---|\n| 1 | \(word) |\n"
        let live = make(source, style.textWidth(480), width: 480, scale: 1.5)
        let before = try checkSeam(live, "pending formula")
        try warm(raw)
        live.invalidate()
        _ = live.frame(at: 1.0 / 60)
        let after = try checkSeam(live, "resolved formula")
        #expect(after > before + 0.5)
        let tall = "$$\\frac{\\sum_{i=1}^{n} x_i}{1 + \\frac{a}{b}}$$"
        let long = "$x_1 + x_2 + x_3 + x_4 + x_5 + x_6$"
        try warm(tall)
        try warm(long)
        let headers = "| Metric \(tall) | Formula \(long) |"
        let more = String(repeating: " \(word) |", count: 3)
        let overflow = headers + more + "\n|---|---|---|---|---|\n| 1 | 2 |\(more)\n"
        let fit = headers + "\n|---|---|\n| 1 | 2 |\n"
        for scale in [Float(1), 1.5, 2] {
            for (doc, width) in [(overflow, Float(480)), (fit, 640)] {
                let table = make(doc, style.textWidth(width), width: width, scale: scale)
                let height = try checkSeam(table, "resolved formula, width \(width), scale \(scale)")
                #expect(height > 32.5)
            }
        }
    }
    #endif
}

extension MarkdownTableCardTests {
    /// A fade shared by the row fill and its child text is applied once on
    /// their enclosing composite. In that case the layer owns the clip too.
    private func hoverMask(_ frame: RenderFrame, _ color: Color, y: Float) throws -> RenderInstance {
        var layers: [RenderInstance] = []
        for item in frame.instances {
            switch item.params.y {
            case KIND_LAYER:
                layers.append(item)
            case KIND_LAYER_END:
                _ = layers.popLast()
            case KIND_RECT where close(item.fill, color.premul()) && abs(item.rect.y - y) < 2:
                if item.clip == NO_CLIP, let layer = layers.last { return layer }
                return item
            default:
                break
            }
        }
        throw NSError(domain: "Missing hovered row fill at \(y)", code: 3)
    }

    private func coverage(_ x: Float, _ y: Float, clip: SIMD4<Float>, radii: SIMD4<Float>) -> Float {
        guard x >= clip.x, x <= clip.z, y >= clip.y, y <= clip.w else { return 0 }
        let w = (clip.z - clip.x) / 2, h = (clip.w - clip.y) / 2
        let dx = x - clip.x - w, dy = y - clip.y - h
        let corner = dy < 0 ? (dx < 0 ? 0 : 1) : (dx < 0 ? 3 : 2)
        let radius = min(abs(radii[corner]), min(w, h))
        let qx = abs(dx) - w + radius, qy = abs(dy) - h + radius
        let d = hypot(max(qx, 0), max(qy, 0)) + min(0, max(qx, qy)) - radius
        return min(1, max(0, 0.5 - d))
    }

    @Test(arguments: [false, true], [Float(1), 1.5, 2])
    func rowZeroHoverKeepsAllBodyCornersWhileScrolling(rtl: Bool, scale: Float) throws {
        let kit = Kit.neutral(dark: true)
        let hover = Color(r: 0.25, g: 0.55, b: 0.95, a: 0.6)
        let rtlTable = [
            " الاستسقاءالمجهريالطويلجداجدا ", "---", " البياناتالأولىالطويلةجداجدا ", " البياناتالثانيةالطويلةجداجدا ",
        ].map { String(repeating: "|" + $0, count: 8) + "|\n" }.joined()
        let style = MarkdownStyle.fromKit(kit).tableCard(kit).textWidth(500).tableFade(0).tableRowHover(hover)
        let table = make(rtl ? rtlTable : mega, style, width: 500, scale: scale)
        let body = try node(table, "tb").rect
        let initial = try node(table, "r0").rect
        let delta: Float = rtl ? 137.5 : -137.5
        for (i, dx) in [0, delta, delta * 20].enumerated() {
            if i != 0 {
                table.wheelXY(250, body[1] + 12, dx: dx, dy: 0)
                _ = advance(table, 30)
            }
            let card = try node(table, "tb").rect
            let row = try node(table, "r0").rect
            #expect(card == body)
            if i == 1 { #expect(abs(row[0] - initial[0]) > 80) }
            let point = Vec2(card[0] + card[2] * 0.5, row[1] + row[3] * 0.5)
            table.pointerMove(to: point, at: table.currentTime)
            let frame = advance(table, 20)
            let mismatches = table.paintKeepMismatches
            #expect(mismatches == 0)
            let mask = try hoverMask(frame, hover, y: row[1] * scale)
            let expected = SIMD4(card[0], card[1], card[0] + card[2], card[1] + card[3]) * scale
            let clip = mask.clip
            let radii = unpackClipRadii(mask.fade.w)
            #expect(close(clip, expected, 0.5))
            #expect(close(radii, SIMD4(repeating: 4 * scale), 0.01))
            #expect(coverage(expected.x + 0.5, expected.y + 0.5, clip: clip, radii: radii) == 0)
            #expect(coverage(expected.z - 0.5, expected.y + 0.5, clip: clip, radii: radii) == 0)
            #expect(coverage((expected.x + expected.z) * 0.5, expected.y + 4 * scale, clip: clip, radii: radii) == 1)
        }
    }
}
