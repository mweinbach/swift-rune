import Foundation
import Testing
@testable import Rune
@testable import RuneKit

@Suite("Streaming Markdown table motion")
struct MarkdownTableMotionTests {
    private struct Document {
        var source: String
        var style: MarkdownStyle = .neutral(dark: true)
        var width: Float = 680
        var streaming = true
        var motion = true
        var wide = false
    }

    private typealias Table = Runtime<Document>
    private let kit = Kit.neutral(dark: true)
    private let step = 1.0 / 120

    private func make(_ doc: Document, scale: Float = 1) -> Table {
        let rt = Table(state: doc, viewport: Vec2(max(480, doc.width + 40), 800), pixelScale: scale) { state, _ in
            let md: El<Document> = Markdown(state.source).streaming(state.streaming)
                .streamingMotion(state.motion).scrollWide(state.wide).render(state.style).key("md")
            let reply: El<Document> = col().key("reply").w(state.width)
                .streaming(state.streaming && state.motion).child(md)
            return col().sizeFull().child(col().key("stack").wFull().growth().child(reply))
        }
        _ = rt.frame(at: 0)
        return rt
    }

    private func append(_ rt: Table, _ source: String, _ t: Double) {
        rt.update(at: t - step) { doc, tx in tx.instant(); doc.source += source }
    }

    private func outer(_ rt: Table) throws -> ElementInfo {
        try #require(rt.elements().first { !$0.exiting && $0.role == .table })
    }

    private func node(_ rt: Table, _ path: String) throws -> ElementInfo {
        let suffix = "/@" + path.replacingOccurrences(of: "/", with: "/@")
        return try #require(rt.elements().first { !$0.exiting && $0.path.hasSuffix(suffix) })
    }

    @Test func liveHeaderRulesAndColumnsFollowOneSpring() throws {
        let rt = make(Document(source: "| Key | Value |\n|---|---|\n| a | 1 |\n"))
        let initial = try outer(rt).rect[2]
        let initialColumn = try node(rt, "th/c0").rect[2]
        append(rt, "| crates/rune-kit/src/markdown/table.rs | smooth width glide", step)
        _ = rt.frame(at: step)
        let incomplete = try outer(rt).rect[2]
        let incompleteColumn = try node(rt, "th/c0").rect[2]
        #expect(abs(incomplete - initial) < 0.05)
        #expect(abs(incompleteColumn - initialColumn) < 0.05)
        append(rt, " |\n", 2 * step)
        var previous = initial
        var previousColumn = initialColumn
        var middle = 0
        var goal = initial
        for i in 2...121 {
            _ = rt.frame(at: Double(i) * step)
            let root = try outer(rt)
            goal = root.target[2]
            let width = root.rect[2]
            let head = try node(rt, "th").rect[2]
            let rule = try node(rt, "s0").rect[2]
            let col = try node(rt, "th/c0")
            let right = try node(rt, "th/c1").rect[2]
            if i == 2 {
                #expect(goal > initial + 140)
                #expect(width > initial + 0.5 && width < initial + (goal - initial) * 0.35)
                #expect(col.rect[2] > initialColumn + 0.5)
                #expect(col.rect[2] < initialColumn + (col.target[2] - initialColumn) * 0.35)
            }
            #expect(width + 0.02 >= previous)
            #expect(col.rect[2] + 0.02 >= previousColumn)
            #expect(abs(head - (width - 1)) < 0.15)
            #expect(abs(rule - (width - 1)) < 0.15)
            #expect(abs(col.rect[2] + right - head) < 0.15)
            previous = width
            previousColumn = col.rect[2]
            if width < goal - 1 { middle += 1 }
        }
        #expect(middle >= 6)
        #expect(abs(previous - goal) < 0.2)
        _ = rt.frame(at: rt.currentTime + step)
        let idle = !rt.isAnimating
        #expect(idle, "animating \(rt.animSources), commits \(rt.viewCommitCount)")
    }

    @Test func stationaryCardAndScrollViewportWidenTogether() throws {
        let style = MarkdownStyle.fromKit(kit).tableCard(kit).tableFullWidth(false).textWidth(680)
        let rt = make(Document(source: "| Col A | Col B |\n|---|---|\n| x | y |\n", style: style, wide: true))
        let start = try outer(rt).rect[2]
        append(rt, "| wide_card_column_identifier_alpha | second_column_beta_value |\n", step)
        var middle = 0
        for i in 1...120 {
            _ = rt.frame(at: Double(i) * step)
            let decor = try outer(rt)
            let goal = decor.target[2]
            let card = try node(rt, "tb").rect
            let viewport = try node(rt, "scroll").rect
            let head = try node(rt, "th").rect
            let body = try node(rt, "tbc").rect
            if i == 1 {
                #expect(goal > start + 120 && goal < 680)
                #expect(decor.rect[2] > start + 0.5 && decor.rect[2] < start + (goal - start) * 0.35)
            }
            #expect(abs(card[0] - (decor.rect[0] + 2)) < 0.15)
            #expect(abs(card[2] - (decor.rect[2] - 4)) < 0.15)
            #expect(abs(viewport[2] - (decor.rect[2] - 4)) < 0.15)
            #expect(abs(head[2] - body[2]) < 0.15)
            if decor.rect[2] < goal - 1 { middle += 1 }
        }
        #expect(middle >= 6)
        _ = rt.frame(at: rt.currentTime + step)
        let idle = !rt.isAnimating
        #expect(idle, "animating \(rt.animSources), commits \(rt.viewCommitCount)")
    }

    private func tick(_ rt: Table, _ frames: Int = 1) {
        for _ in 0..<frames { _ = rt.frame(at: rt.currentTime + step) }
    }

    private func settle(_ rt: Table, goal: Float) throws {
        tick(rt, 120)
        let width = try outer(rt).rect[2]
        #expect(abs(width - goal) < 0.2)
        let idle = !rt.isAnimating
        #expect(idle, "animating \(rt.animSources), commits \(rt.viewCommitCount)")
    }

    @Test func centeredBreakoutExpandsInBothDirections() throws {
        let style = MarkdownStyle.fromKit(kit).tableCard(kit)
            .textWidth(840).proseWidth(360).proseCenter(true)
        let rt = make(Document(source: "| Name | Note |\n|---|---|\n| Ada | ok |\n",
                               style: style, width: 840, wide: true))
        let start = try outer(rt).rect
        #expect(abs(start[2] - 360) < 0.5 && abs(start[0] - 240) < 0.5)
        append(rt, "| breakout_identifier_column_alpha_beta | breakout_description_column_gamma_delta_epsilon |\n", step)
        tick(rt)
        let goal = try outer(rt).target
        #expect(goal[2] > 500 && goal[2] < 840)
        for i in 0..<120 {
            let frame = try outer(rt).rect
            if i == 0 { #expect(frame[0] < 239.5 && frame[0] > goal[0] + 30) }
            #expect(abs(frame[0] + 0.5 * frame[2] - 420) < 0.5)
            tick(rt)
        }
        let width = try outer(rt).rect[2]
        #expect(abs(width - goal[2]) < 0.2)
        let idle = !rt.isAnimating
        #expect(idle)
    }

    @Test func widestFinalRowGlidesAsTableCloses() throws {
        let rt = make(Document(source: "| Stage | Detail |\n|---|---|\n| init | ok |\n| final_widest_row_in_the_entire_table_by_far | done"))
        let start = try outer(rt).rect[2]
        let cell = try node(rt, "th/c0").rect[2]
        append(rt, " |\n\nAll checks passed.\n", step)
        tick(rt)
        let root = try outer(rt)
        let col = try node(rt, "th/c0")
        let goal = root.target[2]
        #expect(goal > start + 150)
        #expect(root.rect[2] > start + 0.5 && root.rect[2] < start + (goal - start) * 0.35)
        #expect(col.rect[2] > cell + 0.5 && col.rect[2] < cell + (col.target[2] - cell) * 0.35)
        try settle(rt, goal: goal)
        let end = try node(rt, "th/c0").rect[2]
        #expect(abs(end - col.target[2]) < 0.2)
    }

    @Test func tableAndStreamEndPreserveInFlightSprings() throws {
        for eof in [false, true] {
            let rt = make(Document(source: eof
                ? "| A | B |\n|---|---|\n| s | 1 |\n| widest_final_row_right_before_stream_end | 2"
                : "| A | B |\n|---|---|\n| very_wide_row_zero_already_arriving | 1"))
            let start = try outer(rt).rect[2]
            append(rt, eof ? " |\n" : " |\n| short | 2", step)
            tick(rt, eof ? 1 : 2)
            let mid = try outer(rt)
            let w = mid.rect[2]
            let goal = mid.target[2]
            #expect(w > start + (eof ? 1 : 5) && goal - w > 80)
            if eof {
                rt.update { doc, tx in tx.instant(); doc.streaming = false }
            } else {
                append(rt, " |\n\nClosed.\n", rt.currentTime + step)
            }
            tick(rt)
            let after = try outer(rt).rect[2]
            #expect(after > w && goal - after > 50)
            if !eof { #expect(after - w < 30) }
            try settle(rt, goal: goal)
        }
    }

    @Test func overflowKeepsWrappersAndMotionContinuous() throws {
        let style = MarkdownStyle.fromKit(kit).tableCard(kit).tableFullWidth(false)
            .textWidth(420).tableScrollBar(thumb: kit.c.borderMuted, thumbHover: kit.c.borderStrong)
        let rt = make(Document(source: "| Col 0 | Col 1 | Col 2 |\n|---|---|---|\n| a | b | c |\n",
                               style: style, width: 420, wide: true), scale: 2)
        func hasBar() -> Bool { rt.elements().contains { !$0.exiting && $0.key == "scroll-bar" } }
        func paths() throws -> [String] {
            try ["scroll", "th", "tbc", "tb", "th/c0", "r0/c0"].map { try node(rt, $0).path }
        }
        #expect(!hasBar())
        let before = try paths()
        append(rt, "| medium_alpha_token | medium_beta_token | c |\n", step)
        tick(rt, 2)
        let mid = try outer(rt).rect[2]
        let thMid = try node(rt, "th").rect[2]
        #expect(mid < 360)
        append(rt, "| Pneumonoultramicroscopic_alpha | Pneumonoultramicroscopic_beta | Pneumonoultramicroscopic_gamma |\n", rt.currentTime + step)
        tick(rt)
        #expect(hasBar())
        let after = try paths()
        #expect(before == after)
        let cross = try outer(rt).rect[2]
        let th = try node(rt, "th")
        #expect(th.target[2] > 500)
        #expect(cross > mid && cross < 405)
        #expect(th.rect[2] > thMid && th.rect[2] < th.target[2] - 80)
        try settle(rt, goal: 420)
        let last = try node(rt, "th").rect[2]
        #expect(abs(last - th.target[2]) < 0.2)
    }
}

private extension MarkdownTableMotionTests {
    struct Ink {
        let left: Float
        let right: Float
    }

    func ink(_ frame: RenderFrame, cell: [Float], scale: Float = 1) throws -> Ink {
        let x = cell[0] * scale, y = cell[1] * scale, w = cell[2] * scale, h = cell[3] * scale
        var left: Float?
        var right: Float?
        let pages = frame.glyphPages
        for item in frame.instances where item.params.y == KIND_GLYPH {
            let r = item.rect
            let center = r.x + r.z * 0.5
            guard r.y >= y - scale, r.y + r.w <= y + h + scale,
                  center >= x, center <= x + w else { continue }
            var l = r.x, end = r.x + r.z
            if item.radii.w == 0 {
                // Native masks can have a transparent filter apron. Compare the visible
                // ink without counting those guard pixels as part of its advance.
                let page = Int(item.params.z)
                let mask = pages.indices.contains(page) ? pages[page] : frame.glyphs
                let x0 = Int(item.uv.x.rounded()), y0 = Int(item.uv.y.rounded())
                let nx = item.radii.x == 1 || item.radii.x == 2 ? 3 : 1
                let ny = item.radii.x == 3 || item.radii.x == 4 ? 3 : 1
                let nw = item.uv.z > 0 ? Int(item.uv.z.rounded()) : Int(r.z.rounded()) * nx
                let nh = item.uv.w > 0 ? Int(item.uv.w.rounded()) : Int(r.w.rounded()) * ny
                let texels = mask.texels
                guard x0 >= 0, y0 >= 0, x0 + nw <= mask.width, y0 + nh <= mask.height else { continue }
                func painted(_ i: Int) -> Bool {
                    for j in 0..<nh where texels[(y0 + j) * mask.width + x0 + i] != 0 { return true }
                    return false
                }
                guard let first = (0..<nw).first(where: painted), let last = (0..<nw).last(where: painted) else { continue }
                l = r.x + r.z * Float(first) / Float(nw)
                end = r.x + r.z * Float(last + 1) / Float(nw)
            }
            left = min(left ?? .infinity, l / scale)
            right = max(right ?? -.infinity, end / scale)
        }
        return try Ink(left: #require(left, "No glyphs inside cell \(cell)"), right: #require(right))
    }
}

extension MarkdownTableMotionTests {
    @Test(arguments: [false, true], [false, true])
    func alignedInkFollowsCellsWithoutClippingOrReversal(rtl: Bool, endWhileMoving: Bool) throws {
        let source: String
        let extra: String
        let rightPaths: [String]
        let centerPaths: [String]
        if rtl {
            source = endWhileMoving
                ? "| المسار | القيمة |\n|---|---|\n| src/lib.rs | ١٠ |\n"
                : "| الاسم | القيمة |\n|---|---|\n| أول | ١٠ |\n"
            extra = endWhileMoving
                ? "| crates/rune-kit/src/markdown/table/measure.rs | قيمة عربية طويلة جدا لتوسيع العمود الثاني |\n"
                : "| ثاني | قيمة عربية طويلة جدا لتوسيع العمود الثاني بسلاسة |\n"
            rightPaths = endWhileMoving ? ["th/c1", "r0/c1", "r0/c0"] : ["th/c1", "r0/c1"]
            centerPaths = []
        } else {
            source = "| Metric | State | Count |\n|:---|:---:|---:|\n" + (endWhileMoving
                ? "| code | `ok` | `42` |\n| raw | ok | 7 |\n| rtl | تم | ألف |\n"
                : "| hits | ok | 42 |\n")
            extra = "| total | steady_centered_column_expansion | 1,234,567,890,123,456 |\n"
            rightPaths = endWhileMoving ? ["r0/c2", "r1/c2", "r2/c2"] : ["r0/c2"]
            centerPaths = endWhileMoving ? ["r0/c1", "r1/c1", "r2/c1"] : ["r0/c1"]
        }
        let style = MarkdownStyle.neutral(dark: true).tableColumnRules(rtl && !endWhileMoving ? .white : nil)
        let rt = make(Document(source: source, style: style, wide: true))
        let initial = rt.renderFrame(at: 0)
        let pads: [Float] = try rightPaths.map { suffix in
            let cell = try node(rt, suffix).rect
            return endWhileMoving && !rtl ? cell[0] + cell[2] - (try ink(initial, cell: cell)).right : 10
        }
        append(rt, extra, step)
        var previousRight: Float = -.infinity
        if endWhileMoving {
            _ = rt.renderFrame(at: step)
            let mid = rt.renderFrame(at: 2 * step)
            let c = try node(rt, rtl ? "r0/c1" : "r0/c2")
            #expect(c.target[2] - c.rect[2] > 60)
            if !rtl { previousRight = try ink(mid, cell: c.rect).right }
            rt.update(at: rt.currentTime) { d, tx in tx.instant(); d.streaming = false }
        }
        var issues: [String] = []
        for frame in 0..<120 {
            let rendered = rt.renderFrame(at: rt.currentTime + step)
            for path in centerPaths {
                let cell = try node(rt, path).rect
                let glyphs = try ink(rendered, cell: cell)
                let drift = (glyphs.left + glyphs.right - cell[2]) * 0.5 - cell[0]
                if abs(drift) >= 2.5 { issues.append("center \(frame) \(path) drift \(drift)") }
            }
            for (i, path) in rightPaths.enumerated() {
                let cell = try node(rt, path).rect
                let right = try ink(rendered, cell: cell).right
                let drift = (cell[0] + cell[2] - right) - pads[i]
                if abs(drift) >= (endWhileMoving && !rtl ? Float(2) : 2.5) {
                    issues.append("right \(frame) \(path) drift \(drift) from pad \(pads[i])")
                }
                if i == 0 && !rtl && endWhileMoving {
                    if right + 0.25 < previousRight { issues.append("reversal \(frame): \(previousRight) to \(right)") }
                    previousRight = right
                }
                if i == 0 && rtl && !endWhileMoving {
                    let rule = try node(rt, "th/c1/rule").rect
                    if abs(rule[0] + rule[2] - cell[0] - cell[2]) >= 0.2 { issues.append("detached rule \(frame)") }
                }
            }
        }
        let idle = !rt.isAnimating
        #expect(idle)
        let passed = issues.isEmpty
        #expect(passed, "\(issues.count) mismatches, first \(issues.prefix(4))")
    }
}

extension MarkdownTableMotionTests {
    @Test func shrinkingCardKeepsMarginsAndWrapsDecoratedLinks() throws {
        let style = MarkdownStyle.fromKit(kit).tableCard(kit).textWidth(640).linkIcons(14, 4)
        let source = "| Summary | State | Code | Count |\n|:---|:---:|---:|---:|\n"
            + "| boot | `ready_ok` | `12,345` | 987,654 |\n| warm | ok | `42` | 7 |\n"
        let rt = make(Document(source: source, style: style, width: 640, wide: true), scale: 2)
        let initial = rt.renderFrame(at: 0)
        let paths = ["th/c2", "r0/c2", "r1/c2", "th/c3", "r0/c3", "r1/c3"]
        let widths = try (1...3).map { try node(rt, "r0/c\($0)").rect[2] }
        let margins: [Float] = try paths.map { path in
            let cell = try node(rt, path).rect
            return cell[0] + cell[2] - (try ink(initial, cell: cell, scale: 2)).right
        }
        append(rt, "| A detailed multi-word streaming explanation that claims most of the full-width card budget | ok | `42` | 7 |\n", step)
        var issues: [String] = []
        for frame in 0..<120 {
            let rendered = rt.renderFrame(at: rt.currentTime + step)
            if frame == 0 {
                for (i, width) in widths.enumerated() {
                    let c = try node(rt, "r0/c\(i + 1)")
                    #expect(c.target[2] < width - 35)
                    if i == 1 {
                        #expect(c.rect[2] < width - 0.5)
                        #expect(c.rect[2] > c.target[2] + 15)
                    }
                }
            }
            for path in ["th/c1", "r0/c1", "r1/c1"] {
                let cell = try node(rt, path).rect
                let glyphs = try ink(rendered, cell: cell, scale: 2)
                let drift = (glyphs.left + glyphs.right - cell[2]) * 0.5 - cell[0]
                if abs(drift) >= 2.5 { issues.append("center \(frame) \(path) drift \(drift)") }
            }
            for (path, margin) in zip(paths, margins) {
                let cell = try node(rt, path).rect
                let right = try ink(rendered, cell: cell, scale: 2).right
                let drift = cell[0] + cell[2] - right - margin
                if abs(drift) >= 2 { issues.append("right \(frame) \(path) drift \(drift)") }
            }
        }
        let passed = issues.isEmpty
        #expect(passed, "\(issues.count) mismatches, first \(issues.prefix(4))")
        let idle = !rt.isAnimating
        #expect(idle)

        let pills = "| Summary | Links |\n|:---|---:|\n"
            + "| Pneumonoultramicroscopic_column_zero_forcing_wrap | Visit [docs](https://example.com/a) and [chip](https://example.com/pill) |\n"
        let pillRT = Runtime<Void>(state: (), viewport: Vec2(400, 400), pixelScale: 2) { _, _ in
            let md: El<Void> = Markdown(pills).scrollWide(true)
                .linkPill { url -> PillStyle? in url.hasSuffix("/pill") ? PillStyle() : nil }
                .render(style.textWidth(360))
            return col().w(360).child(md)
        }
        _ = pillRT.frame(at: 0)
        let header = try #require(pillRT.element(byKey: "th")).rect
        let body = try #require(pillRT.element(byKey: "tb")).rect
        let content = try #require(pillRT.element(byKey: "tbc")).rect
        #expect(content[3] > 40)
        #expect(abs(body[1] - header[1] - header[3]) < 0.001)
        #expect(abs(body[3] - content[3]) < 0.001)
    }

    @Test func settledDisabledAndReducedMotionSnapWithoutAnExtraFrame() {
        let narrow = "| Col A | Col B |\n|---|---|\n| a | b |\n"
        let row = "| very_wide_settled_column_value_alpha_beta | second_column_value |\n"
        func assertLanded(_ rt: Table, _ label: String) {
            let idle = !rt.isAnimating
            #expect(idle, "\(label) scheduled an extra frame")
            let moving = rt.elements().filter { e in
                !e.exiting && (0..<4).contains { abs(e.rect[$0] - e.target[$0]) >= 0.01 }
            }.map(\.path)
            #expect(moving.isEmpty, "\(label) still moving \(moving.prefix(5))")
        }
        let settled = make(Document(source: narrow, streaming: false))
        assertLanded(settled, "settled mount")
        settled.update(at: settled.currentTime) { doc, _ in
            doc.source = "| Col A | Col B |\n|---|---|\n| very_wide_settled_column_value_alpha_beta | b |\n"
        }
        _ = settled.frame(at: step)
        assertLanded(settled, "settled widen")
        append(settled, row, 2 * step)
        _ = settled.frame(at: 2 * step)
        assertLanded(settled, "settled append")
        settled.update(at: settled.currentTime) { doc, _ in
            doc.source = narrow + "| even_wider_unterminated_static_table_row_alpha_beta_gamma | second_column_value |"
        }
        _ = settled.frame(at: 3 * step)
        assertLanded(settled, "settled unterminated widen")
        let disabled = make(Document(source: narrow, motion: false))
        append(disabled, row, step)
        _ = disabled.frame(at: step)
        assertLanded(disabled, "streaming motion disabled")
        let reduced = make(Document(source: narrow))
        reduced.setSystemReducedMotion(true)
        append(reduced, row, step)
        _ = reduced.frame(at: step)
        assertLanded(reduced, "reduced motion")
    }

    @Test func streamingOverflowPassesMotionGateAt120Hz() {
        let style = MarkdownStyle.fromKit(kit).tableCard(kit).tableFullWidth(false).textWidth(460)
            .tableScrollBar(thumb: kit.c.borderMuted, thumbHover: kit.c.borderStrong)
        let rt = make(Document(source: "| File | Status |\n|---|---|\n| mod.rs | ok |\n",
                               style: style, width: 460, wide: true), scale: 2)
        let run = MotionGateRun(rt, hz: 120)
        run.idle(0.1)
        run.step()
        for chunk in [
            "| crates/rune-kit/src/markdown", "/table.rs | smooth", " |\n",
            "| crates/rune-kit/src/markdown/table/measure_and_column_solver_overflowing_identifier.rs | ",
            "scrolling_smoothly_across_overflow_threshold", " |\n\n", "Done.\n",
        ] {
            append(rt, chunk, rt.currentTime + step)
            run.play(0.08)
        }
        rt.state.streaming = false
        rt.invalidate()
        run.play(0.8)
        let idle = !rt.isAnimating
        #expect(idle)
        let unacceptable: Set<String> = [
            "jump", "step-snap", "jerk", "reversal", "overshoot", "jiggle", "pixel-jitter",
            "remount", "appear-then-jump", "never-settles",
        ]
        let issues = motionGateCheck(run.rec).filter { unacceptable.contains($0.kind) }
        let passed = issues.isEmpty
        #expect(passed, "\(issues.count) motion findings, first \(issues.prefix(3))")
    }
}
