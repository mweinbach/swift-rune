import Testing
import RuneRef
@testable import Rune

@Suite("Indexed live layout", .serialized)
struct LiveLayoutIndexTests {
    private final class App {
        var builds = 0
        var compact = false
        let width = Live<Float>(140)
        let value = LiveText("One")
        let secondary = LiveText("Fixed")
    }

    private typealias View = El<App>

    private let body = "Interactive divider resize checks wrapping paragraphs, inline chips, trailing badges, aspect-fit boxes, and clamped overlays on every single frame."

    private func panes(_ app: App) -> View {
        app.builds += 1
        var side: View = col().key("side").w(140).hFull().liveWidth(app.width).p(8).gap(4)
        let lineCount = app.compact ? 2 : 24
        for i in 0..<lineCount {
            let line: View = row().key("spacer-\(i)").wFull().h(6).gap(4)
                .child(el().size(12, 6).bg(.black))
                .child(el().grow(1).h(6).bg(.white))
            side = side.child(line)
        }
        side = side.child(col().wFull().h(100).child(el().key("side-fit").aspectFit(2).bg(.black)))
        let paragraph: View = text("Prefix  suffix words that rewrap with inline child")
            .key("inline").wrap(.wrap).wFull().font(TextStyle(size: 13))
            .inline(at: 7, slot: InlineBox(width: 24, height: 14),
                    child: el().key("chip").bg(.black).radius(3))
        let trailing: View = text("Status text with trailing badge on the final line")
            .key("trailing").wrap(.wrap).wFull().font(TextStyle(size: 13))
            .trailingOnLastLine(6, el().key("badge").size(28, 14).bg(.black))
        let fitting: View = row().key("fit-row").wFull().h(120).gap(8)
            .child(el().key("row-fit").aspectFit(1.5).bg(.black))
            .child(text("Both text and aspect fit").key("both").aspectFit(1.3).wrap(.wrap))
        var main: View = col().key("main").grow(1).minW(0).hFull().p(10).gap(8)
            .child(text(body).key("prose").wrap(.wrap).wFull().font(TextStyle(size: 14)))
        if !app.compact { main = main.child(paragraph).child(trailing) }
        main = main.child(fitting).child(el().key("trigger").size(48, 22).bg(.black))
        let pop: View = col().key("pop").size(180, 48).bg(.white)
            .child(text("Clamped popover copy").wrap(.wrap).wFull())
            .anchoredFit("trigger", side: .right, align: .start, gap: 4)
        return el().sizeFull().child(row().sizeFull().child(side).child(main)).child(pop)
    }

    private func paneRuntime() -> Runtime<App> {
        Runtime(state: App(), viewport: Vec2(600, 420), pixelScale: 1) { app, _ in panes(app) }
    }

    private func pair(_ indexed: Runtime<App>, _ baseline: Runtime<App>, at time: Double) throws {
        // Explicitly discard the certificate to exercise the ordinary
        // sync/fallback path against the exact same retained Taffy setup.
        baseline.retainedLayout.rejectLiveIndex()
        let a = indexed.frame(at: time)
        let b = baseline.frame(at: time)
        let live = indexed.elements(), other = baseline.elements()
        try #require(live.count == other.count)
        let mismatch = zip(live, other).first { lhs, rhs in
            lhs.path != rhs.path || lhs.key != rhs.key || lhs.rect != rhs.rect || lhs.text != rhs.text
        }
        try #require(mismatch == nil, "geometry \(time) first mismatch \(mismatch?.0.path ?? "")")
        let paintMatches = a.primitives == b.primitives
        try #require(paintMatches, "primitive geometry and glyph UVs at \(time)")
        #expect(indexed.isAnimating == baseline.isAnimating)
    }

    @Test func dividerSweepIncludesInlineTrailingAspectFitAndOverlay() throws {
        let indexed = paneRuntime(), baseline = paneRuntime()
        try pair(indexed, baseline, at: 0)
        let count = indexed.commitCount
        let widths = Array(stride(from: 144, through: 360, by: 4)) + Array(stride(from: 356, through: 140, by: -4))
        var heights: Set<Float> = [], fitted: Set<Float> = []
        for (i, value) in widths.enumerated() {
            indexed.state.width.set(Float(value))
            baseline.state.width.set(Float(value))
            try pair(indexed, baseline, at: Double(i + 1) / 165)
            #expect(indexed.commitCount == count)
            if let h = indexed.element(byKey: "prose")?.rect[3] { heights.insert(h) }
            if let w = indexed.element(byKey: "row-fit")?.rect[2] { fitted.insert(w) }
        }
        #expect(heights.count > 1)
        #expect(fitted.count > 1)
        #expect(indexed.state.builds == 1)
        #expect(indexed.retainedLayout.indexedLiveSolves == UInt64(widths.count))
        #expect(indexed.retainedLayout.indexedLivePatches == 1)
        #expect(indexed.retainedLayout.indexedLiveBytes > 0)
        // Idle trim evicts glyphs that were absent on the last two
        // frames. Keep atlas histories identical for the exact UV check.
        indexed.rest()
        baseline.rest()
        #expect(indexed.retainedLayout.indexedLiveBytes == 0)
        indexed.state.width.set(200)
        baseline.state.width.set(200)
        try pair(indexed, baseline, at: 0.8)

        // A window idling independently can repack the same glyphs at
        // different atlas locations. Check every sampled pixel as well.
        indexed.rest()
        indexed.state.width.set(324)
        baseline.state.width.set(324)
        baseline.retainedLayout.rejectLiveIndex()
        let a = indexed.frame(at: 0.9)
        let b = baseline.frame(at: 0.9)
        try #require(a.primitives.count == b.primitives.count)
        let sameDraws = zip(a.primitives, b.primitives).allSatisfy { lhs, rhs in
            var draw = lhs
            if draw.kind == .glyph { draw.uv = rhs.uv }
            return draw == rhs
        }
        #expect(sameDraws)
        let samePixels = try RuneRef.render(a).rgba == RuneRef.render(b).rgba
        #expect(samePixels)
        #expect(indexed.commitCount == count)
    }

    @Test func remountsAndFontEpochAreFenced() throws {
        let indexed = paneRuntime(), baseline = paneRuntime()
        try pair(indexed, baseline, at: 0)
        for i in 1...6 {
            let t = Double(i)
            if i == 2 || i == 5 {
                for rt in [indexed, baseline] {
                    rt.update(at: t - 0.1) { s, tx in s.compact.toggle(); tx.instant() }
                }
            }
            indexed.state.width.set(152 + 12 * Float(i))
            baseline.state.width.set(152 + 12 * Float(i))
            try pair(indexed, baseline, at: t)
            #expect((indexed.element(byKey: "chip") == nil) == indexed.state.compact)
        }
        let (family, mono) = indexed.textSystem.families()
        let next = family == "monospace" ? "sans-serif" : "monospace"
        defer {
            for rt in [indexed, baseline] { _ = rt.textSystem.setFamilies(sans: family, mono: mono) }
        }
        for rt in [indexed, baseline] {
            _ = rt.textSystem.setFamilies(sans: next, mono: mono)
            rt.state.width.set(241)
        }
        try pair(indexed, baseline, at: 7)
        let solves = indexed.retainedLayout.indexedLiveSolves
        indexed.state.width.set(178)
        baseline.state.width.set(178)
        try pair(indexed, baseline, at: 8)
        #expect(indexed.retainedLayout.indexedLiveSolves == solves + 1)
    }

    @Test func separateBranchesAndAnchoredOverlaysKeepTheRootSolve() throws {
        func fixture(_ overlay: Bool) -> Runtime<App> {
            Runtime(state: App(), viewport: Vec2(452, 340), pixelScale: 1) { app, _ in
                let leading: View = col().size(215, 260).child(
                    text("One").key("source").wrap().wFull().liveTextReflow(app.value))
                let trailing: View = col().size(190, 260).child(
                    text("Fixed").key("secondary").wrap().wFull().liveTextReflow(app.secondary))
                var base = row().sizeFull().itemsStart().child(leading).child(trailing)
                if overlay {
                    base = base.child(el().key("menu").size(40, 32).anchoredFit("source", side: .bottom))
                }
                return base
            }
        }
        for overlay in [false, true] {
            let indexed = fixture(overlay), baseline = fixture(overlay)
            try pair(indexed, baseline, at: 0)
            for app in [indexed.state, baseline.state] {
                app.value.setInstant(body)
                if !overlay { app.secondary.setInstant("Another, much longer label in a separate box.") }
            }
            try pair(indexed, baseline, at: 0.02)
            #expect(indexed.retainedLayout.lastIndexedTextSubtree == nil)
        }
    }

    private enum Dependency: CaseIterable {
        case unrelated, earlierMatch, trigger, boundary, backdropBoundary, verticalSpan
        case localOverlay, localSpan, localFit
    }

    private func dependencyFixture(_ kind: Dependency, rows: Int) -> Runtime<App> {
        Runtime(state: App(), viewport: Vec2(500, 800), pixelScale: 1) { app, _ in
            app.builds += 1
            let label: View = text("One").key("lbl").font(TextStyle(size: 12)).liveTextReflow(app.value)
            var slot: View = row().key("slot").size(300, 32).shrink(0).gap(6)
                .child(row().key("pill").px(8).bg(.white).child(label))
                .child(el().key("badge").size(16, 16).bg(.black))
            let span: View = el().pin(top: 0, right: 0, bottom: 0).spanYOf("badge")
            let overlay: View = el().size(40, 14).above("badge", gutter: 4)
            var base: View = col().size(500, 800).pt(40).pl(20)
                .child(el().key("ext_trigger").size(40, 20).bg(.black))
            switch kind {
            case .unrelated:
                base = base
                    .child(el().key("root_bg").pin(top: 0, right: 0, bottom: 0).spanYOf("ext_trigger"))
                    .child(el().key("ext_tip").size(60, 18).above("ext_trigger", gutter: 4))
                    .child(el().key("ext_scrim").size(40, 40).anchoredBackdrop("ext_trigger"))
                    .child(col().key("ext_pic_box").size(120, 80)
                        .child(el().key("ext_pic").aspectFit(2).bg(.black)))
                    .child(col().key("ext_span_pane").size(120, 40)
                        .child(el().key("pane_bg").pin(top: 0, right: 0, bottom: 0).spanYOf("pane_body"))
                        .child(el().key("pane_body").size(80, 20)))
            case .earlierMatch:
                base = base.child(row().key("sibling").size(120, 30)
                    .child(el().key("badge").size(10, 20))).child(span.key("dep"))
            case .localOverlay: slot = slot.child(overlay.key("dep"))
            case .localSpan: slot = slot.child(span.key("dep"))
            case .localFit:
                slot = slot.child(col().grow(1).minW(0).hFull()
                    .child(el().key("dep").aspectFit(2).bg(.black)))
            case .trigger: base = base.child(overlay.key("dep"))
            case .boundary:
                base = base.child(el().key("dep").size(30, 12)
                    .anchored("ext_trigger", side: .bottom).anchoredIn("badge"))
            case .backdropBoundary:
                base = base.child(el().key("dep").size(40, 20)
                    .anchoredBackdrop("ext_trigger").anchoredIn("badge"))
            case .verticalSpan: base = base.child(span.key("dep"))
            }
            base = base.child(slot)
            for i in 0..<rows {
                base = base.child(row().key("row\(i)").size(200, 10).shrink(0)
                    .child(el().size(8, 8).bg(.black)))
            }
            return base
        }
    }

    @Test func onlyIntersectingAnchorsSpansAndFitsBlockSubtreeReflow() throws {
        for kind in Dependency.allCases {
            let rows = kind == .unrelated ? 500 : 0
            let indexed = dependencyFixture(kind, rows: rows)
            let full = dependencyFixture(kind, rows: rows)
            try pair(indexed, full, at: 0)
            let target = try #require(indexed.flatNodes.firstIndex { $0.key == "slot" })
            let before = indexed.commitCount
            for (step, value) in ["Agent inspecting", "Done"].enumerated() {
                // Swift totals every layout pass since the last view commit.
                // Subtract the initial full solve before checking this patch.
                let solved = indexed.stats.layoutSolverVisits
                indexed.state.value.setInstant(value)
                full.state.value.setInstant(value)
                try pair(indexed, full, at: Double(step + 1) / 60)
                #expect(indexed.commitCount == before)
                #if !BaselineTaffy
                if kind == .unrelated || kind == .earlierMatch {
                    #expect(indexed.retainedLayout.lastIndexedTextSubtree?.lowerBound == target)
                    if kind == .unrelated {
                        #expect(indexed.flatNodes.count > 1000)
                        let visits = indexed.stats.layoutSolverVisits - solved
                        #expect(visits > 0)
                        #expect(visits <= 12)
                    }
                } else {
                    #expect(indexed.retainedLayout.lastIndexedTextSubtree == nil, "\(kind)")
                }
                #endif
            }
        }
    }

    @Test func reflowOnlyRefreshesTheChangedLabel() throws {
        func fixture() -> Runtime<App> {
            Runtime(state: App(), viewport: Vec2(452, 340), pixelScale: 1) { app, _ in
                app.builds += 1
                return row().sizeFull().itemsStart()
                    .child(col().key("subtree").size(260, 300).shrink(0)
                        .child(text("One").key("dynamic").wFull().wrap(.wrap).liveTextReflow(app.value))
                        .child(text("Fixed").key("fixed").liveTextReflow(app.secondary))
                        .child(el().key("badge").size(20, 20)))
                    .child(text(body).key("outside").grow(1).minW(0).wrap(.wrap))
            }
        }
        let indexed = fixture(), baseline = fixture()
        try pair(indexed, baseline, at: 0)
        let count = indexed.commitCount
        let outsideID = try #require(indexed.flatNodes.first { $0.el.keyId == "outside" }?.nodeId)
        let outside = try #require(indexed.nodeTextLayouts[outsideID]?.box.cachedGeometry)
        let values = [body, "Tiny", "", "漢字\nשורה ثانية", body, "One"]
        for (i, value) in values.enumerated() {
            indexed.state.value.setInstant(value)
            baseline.state.value.setInstant(value)
            try pair(indexed, baseline, at: Double(i + 1) / 60)
            #expect(indexed.commitCount == count)
            #expect(indexed.element(byKey: "dynamic")?.text == value)
            #expect(indexed.retainedLayout.indexedLiveReflows == 1)
            #if !BaselineTaffy
            #expect(indexed.retainedLayout.lastIndexedTextSubtree == 1..<5)
            #endif
            let sameOutsideLayout = indexed.nodeTextLayouts[outsideID]?.box.cachedGeometry === outside
            #expect(sameOutsideLayout, "The subtree solve must preserve unrelated shaped text")
            #expect(indexed.prevNodeTextLayoutsForCommit == nil)
        }
        #expect(indexed.retainedLayout.indexedLiveSolves == UInt64(values.count))
        #expect(indexed.state.builds == 1)
    }
}
