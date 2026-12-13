// crates/rune/src/runtime/paint/{keep_rebuilt_tests,keep_raise_tests}.rs
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Retaining commands across view rebuilds")
struct RebuiltPaintKeepTests {
    private typealias App = Runtime<Int>

    private func runtime(copy: Bool, scale: Float, overlay: Int = 0) -> App {
        let rt = App(state: 0, viewport: Vec2(380, 180), pixelScale: scale) { step, _ in
            let ink = step == 3 ? Color.black : .white
            let label = step >= 4 ? "Open" : "Save"
            let card: El<Int> = row().key("card").size(140, 50).bg(.black).opacity(0.75)
                .child(text(label).key("title").color(ink).size(100, 32).pl(8))
            let target: El<Int> = col().key("target").size(140, 40).bg(.white)
                .focusable().child(text("Menu").key("trigger").color(.black).size(110, 32).pl(8))
            var root: El<Int> = col().sizeFull().gap(6)
            if overlay != 0 {
                var toast: El<Int> = el().key("toast").size(104, 32).bg(.white)
                    .child(text("Toast").key("message").color(.black).size(92, 24).pl(8))
                if overlay == 1 {
                    toast = toast.absolute(x: step == 2 ? 184 : 194, y: 24).raise()
                } else {
                    toast = toast.anchored("target", side: .bottom, align: .start, gap: 4)
                }
                root = root.child(toast)
            }
            let folded: El<Int> = el().key("folded").size(step == 2 ? 52 : 75, 15).opacity(0.7)
                .child(el().key("stroke").sizeFull().bg(.black))
            return root.child(card).child(target).child(folded)
                .child(text("Count \(step)").key("counter").size(140, 24).pl(8))
        }
        rt.setPaintKeepStrict(true)
        rt.setPaintKeepCopies(copy)
        rt.textSystem.smoothing = .off
        return rt
    }

    private func draws(_ runtime: App, _ key: String) throws -> [RetainedLabelDraws.Draw] {
        let node = try #require(runtime.flatNodes.first { $0.key == key })
        return try #require(runtime.labelDraws[node.nodeId]?.draws)
    }

    private func shares(_ a: [RetainedLabelDraws.Draw], _ b: [RetainedLabelDraws.Draw]) -> Bool {
        !a.isEmpty && a.withUnsafeBufferPointer { prior in
            b.withUnsafeBufferPointer { prior.baseAddress == $0.baseAddress }
        }
    }

    @Test(arguments: [Float(1), 1.25, 2], [0, 1, 2])
    func unchangedLabelsSurviveWhileChangedInksAndLiftedPassesRepaint(_ scale: Float, _ overlay: Int) throws {
        let copy = runtime(copy: true, scale: scale, overlay: overlay)
        let strict = runtime(copy: false, scale: scale, overlay: overlay)
        let fresh = runtime(copy: false, scale: scale, overlay: overlay)
        var last: [RetainedLabelDraws.Draw] = []
        for step in 0...5 {
            let now = Double(step) / 10
            if step > 0 {
                for rt in [strict, copy, fresh] { rt.update(at: now) { $0 = step; $1.instant() } }
            }
            fresh.labelDraws.removeAll()
            fresh.paintCommands = nil
            let baseline = fresh.renderFrame(at: now)
            for rt in [copy, strict] {
                let frame = rt.renderFrame(at: now)
                let equal = frame.instances == baseline.instances && frame.marks == baseline.marks
                #expect(equal, "paint at rebuild \(step)")
                #expect(rt.paintKeepMismatches == 0)
                #expect(rt.lastElements.map(\.rect) == fresh.lastElements.map(\.rect))
                for key in ["card", "target", "toast", "title", "trigger", "stroke"] {
                    let path = rt.flatNodes.first { $0.key == key }?.path ?? ""
                    #expect(rt.hitGeometryByPath[path]?.rect == fresh.hitGeometryByPath[path]?.rect)
                    #expect(rt.hitGeometryByPath[path]?.clipRect == fresh.hitGeometryByPath[path]?.clipRect)
                }
                if overlay != 0, let id = rt.flatNodes.first(where: { $0.key == "message" })?.nodeId {
                    #expect(rt.labelDraws[id] == nil)
                }
            }
            if PaintKeepSettings.process.enabled {
                let current = try draws(copy, "title")
                if step > 0 {
                    #expect(copy.paintKeepLastKept > 0)
                    #expect(shares(last, current) == (step != 3 && step != 4), "rebuild \(step)")
                }
                last = current
            } else {
                #expect(copy.labelDraws.isEmpty && copy.paintKeepLastKept == 0)
            }
        }
    }

    @Test func aPageRecycledMidPaintRebuildsOnlyTheAffectedLabel() throws {
        guard PaintKeepSettings.process.enabled else { return }
        final class Probe {
            var evicted = false
        }
        let probe = Probe()
        let atlas = GlyphAtlas(width: 192, height: 192)
        let system = TextSystem(glyphAtlas: atlas)
        system.smoothing = .off
        let rt = App(state: 0, viewport: Vec2(240, 90), pixelScale: 1,
                     reducedMotion: true, textSystem: system) { step, _ in
            var root: El<Int> = col().sizeFull().bg(.black)
                .child(text("ABC").key("prefix").color(.white).size(96, 26))
                .child(el().key("middle").size(10, 10).shapeWithRev({ UInt64(step) }) { _, _, _ in
                    if step == 2 && !probe.evicted {
                        probe.evicted = true
                        atlas.evictPage(1)
                    }
                    return Shape()
                })
            if step > 0 {
                root = root.child(text("xyz").key("suffix").color(.white).size(96, 26))
            }
            return root
        }
        rt.setPaintKeepStrict(true)
        rt.setPaintKeepCopies(true)
        _ = rt.renderFrame(at: 0)

        // Seal the first shelf before the second label arrives. Explicit retirement between
        // the two labels keeps this independent of font availability and glyph mask packing.
        let row = [UInt8](repeating: 170, count: 190)
        for _ in 0..<192 where atlas.pageCount == 1 {
            _ = try #require(atlas.placeMask(width: row.count, height: 1, bitmap: row))
        }
        try #require(atlas.pageCount == 2)
        func pixels(_ step: Int) throws -> [UInt8] {
            let t = Double(step) / 60
            rt.update(at: t) { $0 = step; $1.instant() }
            let frame = rt.renderFrame(at: t)
            var target = CpuBootTarget(width: 240, height: 90)
            _ = try CpuBoot.paint(CpuBootScene(frame: frame), into: &target, threads: 1)
            return target.pixels
        }

        let before = try pixels(1)
        let prefix = try draws(rt, "prefix")
        let suffix = try draws(rt, "suffix")
        try #require(Set(prefix.map(\.page)) == [0])
        try #require(Set(suffix.map(\.page)) == [1])
        let resets = atlas.resets
        let after = try pixels(2)
        let kept = try draws(rt, "prefix")
        let redrawn = try draws(rt, "suffix")
        #expect(probe.evicted)
        #expect(atlas.resets == resets + 1)
        #expect(shares(prefix, kept))
        #expect(!shares(suffix, redrawn))
        #expect(rt.paintKeepMismatches == 0)
        #expect(before.elementsEqual(after))
    }

    @Test func keptGlyphsSurviveAnUnrelatedAtlasPageRecycle() throws {
        guard PaintKeepSettings.process.enabled else { return }
        let rt = runtime(copy: true, scale: 1)
        let atlas = rt.textSystem.glyphAtlas
        _ = rt.renderFrame(at: 0)
        let original = try draws(rt, "title")
        let before = rt.textSystem.emitKeyGlobal()
        let full = rt.textSystem.emitKey()
        let side = GlyphAtlas.atlasSize - 2
        let spare = try #require(atlas.placeMask(width: side, height: side,
                                                  bitmap: [UInt8](repeating: 64, count: side * side)))
        #expect(spare.page == 1)
        atlas.evictPage(1)
        #expect(rt.textSystem.emitKeyGlobal() == before)
        #expect(rt.textSystem.emitKey() != full)
        rt.update(at: 0.01) { $0 = 1; $1.instant() }
        _ = rt.renderFrame(at: 0.01)
        let after = try draws(rt, "title")
        #expect(shares(original, after))
        #expect(rt.paintKeepMismatches == 0)

        // The page actually sampled by the label must never be reused after its retirement.
        atlas.evictPage(0)
        rt.update(at: 0.02) { $0 = 2; $1.instant() }
        _ = rt.renderFrame(at: 0.02)
        let replaced = try draws(rt, "title")
        #expect(!shares(after, replaced))
        #expect(rt.paintKeepMismatches == 0)
    }

    @Test func snapshotsAndSkippedCommitsCannotReplaceLiveGlyphs() throws {
        guard PaintKeepSettings.process.enabled else { return }
        let rt = runtime(copy: true, scale: 1)
        _ = rt.renderFrame(at: 0)
        let original = try draws(rt, "title")
        let current = rt.stepToFrameOutput(at: 0.01)
        _ = rt.buildRenderFrame(frameOut: current, now: 0.01, freshRaster: true)
        let after = try draws(rt, "title")
        #expect(shares(original, after))
        rt.update { $0 = 3; $1.instant() }
        _ = rt.stepToFrameOutput(at: 0.1)
        rt.update { $0 = 4; $1.instant() }
        _ = rt.renderFrame(at: 0.2)
        let replaced = try draws(rt, "title")
        #expect(!shares(original, replaced))
    }

    @Test func environmentFlagsAreIndependent() {
        let defaults = PaintKeepSettings([:])
        #expect(defaults.enabled && !defaults.strict && defaults.logLevel == 0)
        let off = PaintKeepSettings(["RUNE_PAINT_KEEP": "0", "RUNE_PAINT_KEEP_LOG": "2",
                                     "RUNE_PAINT_KEEP_STRICT": "1"])
        #expect(!off.enabled && off.strict && off.logLevel == 2)
        #expect(PaintKeepSettings(["RUNE_PAINT_KEEP_LOG": ""]).logLevel == 1)
        #expect(PaintKeepSettings(["RUNE_PAINT_KEEP_LOG": "0"]).logLevel == 0)
        #expect(PaintKeepSettings(["RUNE_PAINT_KEEP": "false"]).enabled)
    }
}

extension RebuiltPaintKeepTests {
    @Test func linksRepaintOnlyActiveInksAndDropTheirGeometryOnRemoval() throws {
        func make() -> App {
            let app = App(state: 0, viewport: Vec2(320, 200)) { step, _ in
                var root: El<Int> = col().sizeFull().gap(6).p(8)
                for index in (step == 1 ? 1 : 0)..<3 {
                    func link(_ range: Range<Int>, _ id: String) -> TextLink {
                        TextLink(range, id: "\(id)-\(index)")
                            .hover(LinkPaint(color: .srgb(0, 1, 0)))
                            .pressed(LinkPaint(color: .srgb(1, 0, 0)))
                            .focused(LinkPaint(color: .srgb(0, 0, 1)))
                    }
                    let body: El<Int> = text("Read alpha and beta today")
                        .key("body-\(index)").size(240, 28).pl(6).color(.white)
                        .link(link(5..<10, "a")).link(link(15..<19, "b")).onLink { _, _ in }
                    root = root.child(el().key("card-\(index)").size(260, 32).bg(.black).child(body))
                }
                return root
            }
            app.textSystem.smoothing = .off
            app.setPaintKeepStrict(true)
            return app
        }
        let rt = make(), fresh = make()
        rt.setPaintKeepCopies(true)
        var time = 0.0
        @discardableResult
        func step(_ input: (App) -> Void = { _ in }, source: SourceLocation = #_sourceLocation) -> [RenderInstance] {
            input(rt)
            input(fresh)
            fresh.labelDraws.removeAll()
            fresh.paintCommands = nil
            let a = rt.renderFrame(at: time), b = fresh.renderFrame(at: time)
            time += 0.04
            let same = a.instances == b.instances && a.marks == b.marks
            #expect(same, sourceLocation: source)
            #expect(rt.paintKeepMismatches == 0, sourceLocation: source)
            #expect(rt.linkBoxesByPath.keys.sorted() == fresh.linkBoxesByPath.keys.sorted(), sourceLocation: source)
            return a.instances
        }
        step()
        let baseline = step()
        let idle = rt.paintKeepLastKept
        if PaintKeepSettings.process.enabled { #expect(idle >= 6) }
        let body = try #require(rt.flatNodes.first { $0.key == "body-0" })
        func point(_ link: String) throws -> Vec2 {
            let rect = try #require(rt.linkBoxesByPath[body.path]?.first { $0.link.id == link }?.windowRects.first)
            return Vec2(rect.x + rect.z / 2, rect.y + rect.w / 2)
        }
        let first = try point("a-0")
        let second = try point("b-0")
        let hovered = step { $0.pointerMove(to: first, at: time) }
        if PaintKeepSettings.process.enabled { #expect(rt.paintKeepLastKept >= 4) }
        let hoverChanged = hovered != baseline
        #expect(hoverChanged)
        let pressed = step { $0.pointerDown(at: first, at: time) }
        if PaintKeepSettings.process.enabled { #expect(rt.paintKeepLastKept >= 4) }
        let pressedChanged = pressed != hovered
        #expect(pressedChanged)
        step { $0.pointerUp(at: first, at: time); $0.pointerMove(to: second, at: time) }
        let restored = step { $0.pointerLeave(at: time) } == baseline
        #expect(restored)
        step()
        #expect(rt.paintKeepLastKept == idle)
        step { _ = $0.keyDown(KeyEvent(key: .tab), at: time) }
        if PaintKeepSettings.process.enabled { #expect(rt.paintKeepLastKept >= 4) }
        step { _ = $0.keyDown(KeyEvent(key: .tab), at: time) }
        let blurred = step { $0.update(at: time) { _, tx in tx.blur() } } == baseline
        #expect(blurred)
        step()
        #expect(rt.paintKeepLastKept == idle)
        step { _ = $0.keyDown(KeyEvent(key: .tab), at: time) }
        let other = try #require(rt.flatNodes.first { $0.key == "body-1" })
        let box = try #require(rt.linkBoxesByPath[other.path]?.first?.windowRects.first)
        step { $0.pointerMove(to: Vec2(box.x + box.z / 2, box.y + box.w / 2), at: time) }
        step { $0.update(at: time) { $0 = 1; $1.instant() } }
        #expect(rt.linkBoxesByPath[body.path] == nil)
        #expect(rt.labelDraws[body.nodeId] == nil)
    }
}

// crates/rune/src/runtime/paint/{keep_scan_tests,content/text/reveal_tests}.rs
extension RebuiltPaintKeepTests {
    @Test func backgroundOnlyMarksAndSelectionsRepaintThroughFoldedLayers() throws {
        func make(_ copy: Bool) -> Runtime<[SelectionMark]> {
            let rt = Runtime(state: [SelectionMark](), viewport: Vec2(320, 320), pixelScale: 2) { marks, cx in
                cx.markTexts(marks)
                var rows: El<[SelectionMark]> = col().sizeFull().gap(4).p(8)
                for index in 0..<6 {
                    let dot: El<[SelectionMark]> = el().key("dot-\(index)").size(8, 8).bg(.white)
                    let folded: El<[SelectionMark]> = el().opacity(0.5).child(el().opacity(0.8).child(dot))
                    var label: El<[SelectionMark]> = text("row\(index) text").key("t\(index)")
                        .size(120, 20).selectable()
                    if index == 1 { label = label.selectionStyle(.chromium) }
                    rows = rows.child(col().key("row-\(index)").gap(2).child(folded).child(label))
                }
                return rows
            }
            rt.textSystem.smoothing = .off
            rt.setPaintKeepCopies(copy)
            rt.setPaintKeepStrict(true)
            return rt
        }
        let rt = make(true), fresh = make(false)
        var t: Double = 0
        @discardableResult
        func frame(_ source: SourceLocation = #_sourceLocation) -> [RenderInstance] {
            fresh.paintCommands = nil
            fresh.labelDraws.removeAll()
            let a = rt.renderFrame(at: t), b = fresh.renderFrame(at: t)
            t += 1.0 / 60
            let same = a.instances == b.instances && a.marks == b.marks
            #expect(same, sourceLocation: source)
            #expect(rt.paintKeepMismatches == 0, sourceLocation: source)
            #expect(rt.lastElements.map(\.rect) == fresh.lastElements.map(\.rect), sourceLocation: source)
            return a.instances
        }
        let plain = frame()
        let recolored = try #require(rt.flatNodes.first { $0.key == "t1" })
        let marked = try #require(rt.flatNodes.first { $0.key == "t2" })
        let selected = try #require(rt.flatNodes.first { $0.key == "t4" })
        let untouched = try #require(rt.flatNodes.first { $0.key == "t5" })
        let mark = SelectionMark(path: marked.path, range: 0..<4, text: "row2")
        for app in [rt, fresh] { app.update(at: t) { $0 = [mark]; $1.instant() } }
        let withMark = frame()
        let sawMark = withMark != plain
        #expect(sawMark)
        // Background marks and selections are painted independently. Only
        // settled glyphs may be replayed, never a whole highlighted row.
        func expectGlyphsOnly(_ id: NodeId) throws {
            guard PaintKeepSettings.process.enabled else { return }
            let run = try #require(rt.labelDraws[id])
            #expect(!run.draws.isEmpty)
            let masksOnly = run.draws.allSatisfy {
                $0.materialize(rect: $0.rect, clip: .zero, fade: .zero).primitiveKind == .glyph
            }
            #expect(masksOnly)
        }
        frame()
        try expectGlyphsOnly(marked.nodeId)
        for app in [rt, fresh] { app.update(at: t) { _, tx in tx.selectText("t4", range: 0..<4) } }
        let sawSelection = frame() != withMark
        #expect(sawSelection)
        #expect(rt.currentTextSelection()?.texts.first?.text == "row4")
        for _ in 0..<4 {
            frame()
            try expectGlyphsOnly(marked.nodeId)
            try expectGlyphsOnly(selected.nodeId)
            if PaintKeepSettings.process.enabled {
                #expect(rt.labelDraws[untouched.nodeId] != nil && rt.paintKeepLastKept > 0)
            }
        }
        for app in [rt, fresh] { app.update(at: t) { _, tx in tx.selectText("t1", range: 0..<4) } }
        frame()
        #expect(rt.currentTextSelection()?.texts.first?.text == "row1")
        frame()
        #expect(rt.labelDraws[recolored.nodeId] == nil)
        try expectGlyphsOnly(selected.nodeId)
        try expectGlyphsOnly(marked.nodeId)
        for app in [rt, fresh] {
            app.update(at: t) { marks, tx in marks = []; tx.clearTextSelection(); tx.instant() }
        }
        let restored = frame() == plain
        #expect(restored)
        frame()
        if PaintKeepSettings.process.enabled {
            try expectGlyphsOnly(recolored.nodeId)
            try expectGlyphsOnly(marked.nodeId)
            try expectGlyphsOnly(selected.nodeId)
        }
    }
}
