import Testing
import RuneMotion
import RuneRef
@testable import Rune

@Suite("Glyph atlas capacity and frame recovery")
struct GlyphAtlasRecoveryTests {
    private static let dot = SVGIcon(
        viewBox: 16, body: #"<circle cx="8" cy="8" r="6" fill="currentColor"/>"#
    )
    private static let pages = GlyphAtlas.maxOverflowPages
    private static let dt = 1.0 / 60.0

    @Test(arguments: [false, true])
    func onlyExhaustedPagesRecordMisses(sparse: Bool) throws {
        let atlas = GlyphAtlas(width: 128, height: 128)
        if sparse { atlas.setBacking(.gpu) }
        #expect(atlas.missed == 0)
        #expect(!atlas.missedThisFrame)
        #expect(atlas.placeMask(width: 0, height: 8, bitmap: []) == nil)
        #expect(atlas.placeMask(width: 128, height: 8, bitmap: [UInt8](repeating: 1, count: 128 * 8)) == nil)
        #expect(atlas.missed == 0)
        #expect(!atlas.missedThisFrame)

        let fill = [UInt8](repeating: 128, count: 126 * 126)
        for page in 0..<Self.pages {
            let mask = try #require(atlas.placeMask(width: 126, height: 126, bitmap: fill))
            #expect(Int(mask.page) == page)
        }
        #expect(atlas.missed == 0)
        #expect(!atlas.missedThisFrame)
        let epoch = atlas.resets
        #expect(atlas.placeMask(width: 16, height: 16, bitmap: fill) == nil)
        #expect(atlas.missed == 1)
        #expect(atlas.missedThisFrame)
        #expect(atlas.resets == epoch)
        atlas.beginFrame()
        #expect(atlas.missed == 1)
        #expect(!atlas.missedThisFrame)
        atlas.releaseMasksKeepingBacking()
        #expect(atlas.missed == 1)
        #expect(!atlas.missedThisFrame)
    }

    private func glyphs<State>(_ runtime: Runtime<State>, native: Bool, at now: Double = Self.dt) -> Int {
        if native {
            return runtime.renderFrame(at: now).instances.filter { $0.params.y == KIND_GLYPH }.count
        }
        return runtime.frame(at: now).primitives.filter { $0.kind == .glyph }.count
    }

    /// One tiny icon per page, followed by a dense filler occupying the rest
    /// of its shelf. The last page has no room but is not yet marked full.
    private func packPages(_ system: TextSystem, spareRows: Int = 0) throws {
        for page in 0..<Self.pages {
            let side = 16 + page
            let mask = try #require(system.iconQuad(Self.dot, pixelSize: Float(side)))
            try #require(Int(mask.atlasPage) == page)
            let h = 187 - side - (page == Self.pages - 1 ? spareRows : 0)
            let filler = try #require(system.glyphAtlas.placeMask(
                width: 190, height: h, bitmap: [UInt8](repeating: 160, count: h * 190)))
            try #require(Int(filler.page) == page)
        }
        #expect(system.glyphAtlas.pageCount == Self.pages)
        #expect(system.glyphAtlas.missed == 0)
        #expect(system.glyphAtlas.resets == 0)
    }

    @Test(arguments: [false, true])
    func transientMissSchedulesOneRecoveryWithoutAnUpdate(native: Bool) throws {
        let atlas = GlyphAtlas(width: 192, height: 192)
        let system = TextSystem(glyphAtlas: atlas)
        let rt = Runtime(state: false, viewport: Vec2(480, 200), pixelScale: 1,
                         reducedMotion: true, textSystem: system) { shown, _ in
            var root: El<Bool> = col().wFull().hFull().bg(.black)
            if shown {
                for p in 0..<Self.pages {
                    root = root.child(icon(Self.dot, size: Float(16 + p)).key("anchor-\(p)")
                        .color(.white).absolute(x: Float(p * 32), y: 0))
                }
                root = root.child(text("MMMM").key("target").font(TextStyle(size: 38, weight: 400))
                    .color(.white).absolute(x: 0, y: 80))
            }
            return root
        }
        _ = glyphs(rt, native: native, at: 0)
        try packPages(system)
        rt.update { shown, tx in
            shown = true
            tx.settle()
        }
        let partial = glyphs(rt, native: native)
        #expect(!rt.isAnimating)
        #expect(atlas.missedThisFrame)
        #expect(atlas.missed > 0)
        #expect(partial == Self.pages)
        #expect(rt.nextWake() == 0)
        #expect(rt.idlePaint.prevFrameMissedGlyphs)

        // A due recovery uses the regular frame path. A resting host must
        // not swallow the deadline by polling without obtaining a drawable.
        let pollOnly = rt.restingWake()
        #expect(pollOnly == nil)
        #expect(rt.nextWake() == 0)
        let recovered = glyphs(rt, native: native)
        #expect(!rt.isAnimating)
        #expect(!atlas.missedThisFrame)
        #expect(recovered == Self.pages + 4)
        #expect(rt.nextWake() == nil)
        #expect(!rt.idlePaint.prevFrameMissedGlyphs)
    }

    @Test(arguments: [false, true])
    func persistentMissStopsWakingUntilACleanFrame(native: Bool) {
        let atlas = GlyphAtlas(width: 128, height: 128)
        let rt = Runtime(state: Self.pages + 1, viewport: Vec2(150, 150), pixelScale: 1,
                         reducedMotion: true, textSystem: TextSystem(glyphAtlas: atlas)) { count, _ in
            var root: El<Int> = col().wFull().hFull().bg(.black)
            for i in 0..<count {
                root = root.child(icon(Self.dot, size: Float(82 + i)).key("large-\(i)")
                    .color(.white).absolute(x: 0, y: 0))
            }
            return root
        }
        for pass in 1...2 {
            let drawn = glyphs(rt, native: native)
            #expect(drawn == Self.pages)
            #expect(atlas.missed == UInt64(pass))
            #expect(atlas.missedThisFrame)
            #expect(rt.idlePaint.prevFrameMissedGlyphs)
            #expect(!rt.isAnimating)
            #expect(rt.nextWake() == (pass == 1 ? 0 : nil))
        }
        // Land Swift's insertion and removal fades so only atlas recovery
        // can request a follow-up frame.
        rt.update { count, tx in
            count = 2
            tx.settle()
        }
        let clean = glyphs(rt, native: native)
        #expect(clean == 2)
        #expect(!atlas.missedThisFrame)
        #expect(!rt.idlePaint.prevFrameMissedGlyphs)
        #expect(rt.nextWake() == nil)

        rt.update { count, tx in
            count = Self.pages + 1
            tx.settle()
        }
        let later = glyphs(rt, native: native)
        #expect(later == Self.pages)
        #expect(atlas.missedThisFrame)
        #expect(rt.idlePaint.prevFrameMissedGlyphs)
        #expect(rt.nextWake() == 0)
        #expect(!rt.isAnimating)
    }

    @Test(arguments: [false, true])
    func failedLayoutAndReplayAreNeverCachedAsACompletedRun(sparse: Bool) throws {
        let atlas = GlyphAtlas(width: 128, height: 128)
        if sparse { atlas.setBacking(.gpu) }
        let system = TextSystem(glyphAtlas: atlas)
        let fill = [UInt8](repeating: 255, count: 126 * 126)
        for _ in 0..<Self.pages { _ = try #require(atlas.placeMask(width: 126, height: 126, bitmap: fill)) }
        let style = TextStyle(size: 24, weight: 400)
        func draw() -> TextLayoutBox {
            let box = system.layoutKeyed(text: "M", style: style, maxWidth: nil, pixelScale: 1, emitGlyphs: true)
            _ = system.glyphCache.paintedBand(box.shaped, owner: box, keep: .cached,
                                             top: 0, bottom: 80, resets: atlas.resets)
            return box
        }

        let first = draw()
        try #require(atlas.missedThisFrame)
        #expect(!first.hasGlyphs)
        #expect(system.glyphCache.len == 0)
        // Runtime paint and owned paragraphs may bypass the layout store.
        // Neither may publish a glyph-complete mounted layout after a miss.
        let direct = system.layoutKeyed(
            text: "direct", style: style, maxWidth: nil, pixelScale: 1,
            emitGlyphs: true, keep: .cached, countAsRebreak: false)
        let owned = system.layoutKeyed(
            text: "owned", style: style, maxWidth: nil, pixelScale: 1,
            emitGlyphs: true, keep: .owned, countAsRebreak: false)
        #expect(!direct.hasGlyphs)
        #expect(!owned.hasGlyphs)
        let misses = atlas.missed
        let epoch = atlas.resets

        // Even if every page remains pinned and the generation stays the
        // same, this is a fresh placement attempt, never a cached absence.
        atlas.beginFrame(pinnedMask: .max)
        let second = draw()
        #expect(atlas.resets == epoch)
        #expect(atlas.missed > misses)
        #expect(!second.hasGlyphs)
        #expect(system.glyphCache.len == 0)

        atlas.beginFrame()
        let clean = draw()
        #expect(!atlas.missedThisFrame)
        #expect(clean.hasGlyphs)
        #expect(clean.shaped.glyphs.count == 1)
        #expect(system.glyphCache.len == 1)
    }

    @Test func snapshotCannotConsumeOrRearmTheRetry() throws {
        let atlas = GlyphAtlas(width: 64, height: 64)
        let rt = Runtime(state: (), viewport: Vec2(32, 32), pixelScale: 1,
                         textSystem: TextSystem(glyphAtlas: atlas)) { _, _ in el().sizeFull().bg(.white) }
        let dense = [UInt8](repeating: 255, count: 62 * 62)
        for _ in 0..<Self.pages { _ = try #require(atlas.placeMask(width: 62, height: 62, bitmap: dense)) }
        try #require(atlas.placeMask(width: 16, height: 16, bitmap: dense) == nil)
        _ = rt.frameSnapshot(at: 0)
        #expect(!rt.idlePaint.prevFrameMissedGlyphs)
        #expect(rt.nextWake() == nil)

        rt.idlePaint.prevFrameMissedGlyphs = true
        atlas.releaseMasksKeepingBacking()
        _ = rt.frameSnapshot(at: Self.dt)
        #expect(rt.idlePaint.prevFrameMissedGlyphs)
        #expect(rt.nextWake() == nil)
    }

    @Test func partiallyPlacedGlyphRunIsNotKeptAsComplete() throws {
        let atlas = GlyphAtlas(width: 192, height: 192)
        let system = TextSystem(glyphAtlas: atlas)
        system.smoothing = .off
        let rt = Runtime(state: false, viewport: Vec2(480, 200), pixelScale: 1,
                         reducedMotion: true, textSystem: system) { shown, _ in
            var root: El<Bool> = col().wFull().hFull().bg(.black)
            if shown {
                for p in 0..<Self.pages {
                    root = root.child(icon(Self.dot, size: Float(16 + p)).key("anchor-\(p)")
                        .color(.white).absolute(x: Float(p * 32), y: 0))
                }
                root = root.child(rich([TextSpan("x", size: 12), TextSpan("W", size: 72)])
                    .key("partial").color(.white).absolute(x: 0, y: 50))
            }
            return root
        }
        _ = rt.renderFrame(at: 0)
        // A short glyph still fits in the final shelf tail. The large W cannot.
        try packPages(system, spareRows: 25)
        rt.update { shown, tx in
            shown = true
            tx.settle()
        }
        let partial = glyphs(rt, native: true)
        let id = try #require(rt.flatNodes.first { $0.key == "partial" }?.nodeId)
        try #require(atlas.missedThisFrame)
        #expect(partial == Self.pages + 1)
        #expect(rt.labelDraws[id] == nil)
        let recovered = glyphs(rt, native: true)
        #expect(!atlas.missedThisFrame)
        #expect(recovered == Self.pages + 2)
    }

    @Test func incompleteLayerCannotSealItsBackgroundWithoutTheText() throws {
        let atlas = GlyphAtlas(width: 192, height: 192)
        let system = TextSystem(glyphAtlas: atlas)
        let rt = Runtime(state: false, viewport: Vec2(480, 200), pixelScale: 1,
                         reducedMotion: true, textSystem: system) { shown, _ in
            var root: El<Bool> = col().wFull().hFull().bg(.black)
            if shown {
                for p in 0..<Self.pages {
                    root = root.child(icon(Self.dot, size: Float(16 + p)).key("anchor-\(p)")
                        .color(.white).absolute(x: Float(p * 32), y: 0))
                }
                root = root.child(el().key("cache").cache().size(230, 80).bg(.black)
                    .child(text("MMMM").font(TextStyle(size: 38, weight: 400)).color(.white))
                    .absolute(x: 0, y: 80))
            }
            return root
        }
        _ = rt.renderFrame(at: 0)
        try packPages(system)
        rt.update { shown, tx in
            shown = true
            tx.settle()
        }
        let partial = rt.renderFrame(at: Self.dt)
        let id = try #require(rt.flatNodes.first { $0.key == "cache" }?.nodeId)
        try #require(atlas.missedThisFrame)
        #expect(partial.instances.filter { $0.params.y == KIND_GLYPH }.count == Self.pages)
        #expect(rt.elSliceRenderState.nodeCaches[id] == nil)
        let recovered = rt.renderFrame(at: Self.dt)
        #expect(!atlas.missedThisFrame)
        #expect(recovered.instances.filter { $0.params.y == KIND_GLYPH }.count == Self.pages + 4)
        #expect(rt.elSliceRenderState.nodeCaches[id] != nil)
    }

    @Test func onlyTheIncompleteRetainedCaptureRelinquishesItsPins() throws {
        let atlas = GlyphAtlas(width: 192, height: 192)
        let system = TextSystem(glyphAtlas: atlas)
        let rt = Runtime(state: false, viewport: Vec2(480, 200), pixelScale: 1,
                         reducedMotion: true, textSystem: system) { shown, _ in
            var root: El<Bool> = col().wFull().hFull().bg(.black)
            if shown {
                root = root.child(el().key("stable").size(32, 32)
                    .child(icon(Self.dot, size: 16).color(.white))
                    .retainedLayer(RetainedLayerSpec(id: 11)))
                var layer: El<Bool> = el().key("crowded").absolute(x: 40, y: 0).size(425, 200)
                for p in 1..<Self.pages {
                    layer = layer.child(icon(Self.dot, size: Float(16 + p)).key("anchor-\(p)")
                        .color(.white).absolute(x: Float(p * 32), y: 0))
                }
                layer = layer.child(text("MMMM").key("target").font(TextStyle(size: 38, weight: 400))
                    .color(.white).absolute(x: 0, y: 80))
                root = root.child(layer.retainedLayer(RetainedLayerSpec(id: 12)))
            }
            return root
        }
        _ = rt.renderFrame(at: 0)
        try packPages(system)
        rt.update { shown, tx in
            shown = true
            tx.settle()
        }
        _ = rt.renderFrame(at: Self.dt)
        try #require(atlas.missedThisFrame)
        let bridge = try #require(rt.presentBridge)
        #expect(bridge.contents.count == 2)
        #expect(bridge.pinnedGlyphPages == 1)
        let before = try #require(bridge.contents.first { $0.layerId == 12 })
        #expect(before.glyphPagesMask == 0)
        #expect(before.instances.filter { $0.params.y == KIND_GLYPH }.count == Self.pages - 1)
        #expect(rt.nextWake() == 0)
        _ = rt.renderFrame(at: Self.dt)
        #expect(!atlas.missedThisFrame)
        let after = try #require(bridge.contents.first { $0.layerId == 12 })
        #expect(after.glyphPagesMask != 0)
        #expect(after.instances.filter { $0.params.y == KIND_GLYPH }.count == Self.pages - 1 + 4)
    }

    @Test func terminalRowsRetryOmittedTextWithoutReusingTheDraw() throws {
        let atlas = GlyphAtlas(width: 192, height: 192)
        let system = TextSystem(glyphAtlas: atlas)
        let row = TerminalGridRow(text: "MMMM", spans: [], style: TextStyle(size: 38, weight: 400))
            .fill(start: 0, end: 4, color: .black)
        let rt = Runtime(state: false, viewport: Vec2(480, 200), pixelScale: 1,
                         reducedMotion: true, textSystem: system) { shown, _ in
            var root: El<Bool> = col().wFull().hFull().bg(.black)
            if shown {
                for p in 0..<Self.pages {
                    root = root.child(icon(Self.dot, size: Float(16 + p)).key("anchor-\(p)")
                        .color(.white).absolute(x: Float(p * 32), y: 0))
                }
                root = root.child(terminalGrid(columns: 8, cellWidth: 40, cellHeight: 60, rows: [row])
                    .size(320, 60).absolute(x: 0, y: 80))
            }
            return root
        }
        _ = rt.renderFrame(at: 0)
        try packPages(system)
        rt.update { shown, tx in
            shown = true
            tx.settle()
        }
        _ = rt.renderFrame(at: Self.dt)
        try #require(atlas.missedThisFrame)
        #expect(row.cache.drawnStorage == nil)
        let recovered = rt.renderFrame(at: Self.dt)
        #expect(!atlas.missedThisFrame)
        #expect(row.cache.drawnStorage != nil)
        #expect(recovered.instances.filter { $0.params.y == KIND_GLYPH }.count == Self.pages + 4)
    }
}
