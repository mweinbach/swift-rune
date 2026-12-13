import Testing
@testable import Rune

@Suite("Bounded glyph replay")
struct GlyphReplayCacheTests {
    private func key(_ text: String = "Rune", width: Float = 200) -> GlyphReplayKey {
        let shape = TextShapeKey(authText: text, spans: nil, pills: [], style: TextStyle(size: 16),
                                 pixelScale: 1, fontEpoch: 0, languageTag: nil, maxWidth: nil)
        return GlyphReplayKey(shapeKey: shape, maxWidth: width, glidePx: .zero)
    }

    private func glyph(_ i: Int) -> PositionedGlyph {
        PositionedGlyph(rect: SIMD4(Float(i) * 0.25, -1.5, 9.25, 15.5),
                        uv: SIMD4(1, 6, 21, 53) / 2048, color: i.isMultiple(of: 2) ? .white : nil,
                        atlasPage: UInt16(truncatingIfNeeded: i), utf8Offset: i * 3)
    }

    private func simple(_ i: Int = 0) -> GlyphReplayCache.BuildResult {
        ([glyph(i)], [0..<1], 12)
    }

    @Test func packedLargeRunPreservesOffsetsPagesInkAndExactUVs() throws {
        let cache = GlyphReplayCache()
        let positions = (0..<8_192).map(glyph)
        let ranges = (0..<64).map { ($0 * 128)..<(($0 + 1) * 128) }
        let first = cache.glyphsInBandCached(key: key(), keep: .cached, bandTopPt: 12, bandBottomPt: 24) {
            (positions, ranges, 12)
        }
        #expect(first.elementsEqual(positions[128..<256]))
        #expect(MemoryLayout<PackedReplayGlyph>.stride == 32)
        #expect(cache.len == 1 && cache.flattened == 1)
        #expect(cache.bytes < positions.count * 36)
        let replay = cache.glyphsInLinesCached(key: key(), keep: .cached, lines: 4..<8) {
            Issue.record("line replay rebuilt a cached layout")
            return simple()
        }
        #expect(replay.elementsEqual(positions[512..<1_024]))
        let last = cache.glyphsInLinesCached(key: key(), keep: .cached, lines: 63..<Int.max) { simple() }
        #expect(last.elementsEqual(positions.suffix(128)))
        let upper = cache.glyphsInBandCached(key: key(), keep: .cached, bandTopPt: -.infinity, bandBottomPt: .infinity) { simple() }
        #expect(upper.elementsEqual(positions))

        var edge = glyph(65_535)
        edge.utf8Offset = Int(clamping: UInt32.max)
        let packed = try #require(PackedReplayGlyph(edge, ink: 0))
        #expect(packed.unpack([]) == edge)
        edge.uv.x = 0.00123
        #expect(PackedReplayGlyph(edge, ink: 0) == nil)
        edge = glyph(3)
        edge.maskShiftY = 0.25
        #expect(PackedReplayGlyph(edge, ink: 0) == nil)
        edge = glyph(3)
        edge.colorGlyphIndex = 123
        #expect(PackedReplayGlyph(edge, ink: 0) == nil)
    }

    @Test func evictingOnePageRebuildsOnlyTheMissingLines() throws {
        let atlas = GlyphAtlas(width: 128, height: 128)
        let bitmap = [UInt8](repeating: 208, count: 96 * 96)
        for page in 0...1 {
            let slot = try #require(atlas.placeMask(width: 96, height: 96, bitmap: bitmap))
            #expect(Int(slot.page) == page)
        }
        let cache = GlyphReplayCache(atlas: atlas)
        let positions = [glyph(0), glyph(1)]
        let all: GlyphReplayCache.BuildResult = (positions, [0..<1, 1..<2], 12)
        _ = cache.glyphsInLinesCached(key: key("mixed"), keep: .cached, lines: 0..<2) { all }
        _ = cache.glyphsInLinesCached(key: key("shelf 1"), keep: .cached, lines: 0..<1) { simple(1) }
        let before = atlas.resets
        atlas.evictPage(0)
        #expect(atlas.pagesAreIntact([1], since: before))
        #expect(!atlas.pagesAreIntact([0], since: before))
        let old = cache.flattened
        let second = cache.glyphsInLinesCached(key: key("mixed"), keep: .cached,
                                               lines: 1..<2, sinceAtlasResets: atlas.resets) {
            Issue.record("The visible line references only the surviving page")
            return all
        }
        #expect(second.first == positions[1])
        let survivor = cache.glyphsInLinesCached(key: key("shelf 1"), keep: .cached, lines: 0..<1) {
            Issue.record("An unrelated eviction forced a complete rebuild")
            return simple(1)
        }
        #expect(survivor.first == positions[1])
        #expect(cache.flattened == old)

        // A hidden stale glyph stays retired even after the updated receipt has been read.
        let first = cache.glyphsInLinesCached(key: key("mixed"), keep: .cached, lines: 0..<1) {
            ([positions[1], positions[1]], all.1, 12)
        }
        #expect(first.first == positions[1])
        #expect(cache.flattened == old + 1)
        atlas.evictPage(1)
        let changed = cache.glyphsInLinesCached(key: key("shelf 1"), keep: .cached, lines: 0..<1) {
            simple(0)
        }
        #expect(changed.first == positions[0])
        #expect(cache.flattened == old + 2)
    }

    @Test func colourAndBlankPlacementsDoNotDependOnThePageZeroMask() {
        let atlas = GlyphAtlas()
        let cache = GlyphReplayCache(atlas: atlas)
        var colour = glyph(0), blank = glyph(0)
        colour.colorGlyphIndex = 42
        blank.uv = .zero
        let all: GlyphReplayCache.BuildResult = ([colour, blank], [0..<2], 15)
        _ = cache.glyphsInLinesCached(key: key(), keep: .cached, lines: 0..<1) { all }
        atlas.evictPage(0)
        let replay = cache.glyphsInLinesCached(key: key(), keep: .cached, lines: 0..<1) {
            Issue.record("Non-mask placements lost on a single mask-page recycle")
            return all
        }
        #expect(replay.elementsEqual([colour, blank]))
    }

    @Test func reentrantInvalidationNeverReinstallsAStaleEntry() {
        let cache = GlyphReplayCache()
        let keep: TextKeep = .cached
        _ = cache.glyphsInLinesCached(key: key(), keep: keep, lines: 0..<1) {
            cache.release()
            return simple(1)
        }
        #expect(cache.isEmpty && cache.retainedBytes == 0)
        _ = cache.glyphsInLinesCached(key: key(), keep: keep, lines: 0..<1) {
            cache.forget(shapeKey: key().shapeKey)
            return simple(1)
        }
        #expect(cache.isEmpty)
        for mode in [TextKeep.secret, .owned] {
            let result = cache.glyphsInLinesCached(key: key(), keep: mode, lines: -1..<8) { simple(3) }
            #expect(result.first == glyph(3))
            #expect(cache.isEmpty)
        }
        _ = cache.glyphsInLinesCached(key: key(), keep: keep, lines: 0..<1, sinceAtlasResets: 1) { simple(3) }
        let current = cache.glyphsInLinesCached(key: key(), keep: keep, lines: 0..<1, sinceAtlasResets: 2) { simple(7) }
        #expect(current.first == glyph(7))
        #expect(cache.len == 1)
    }

    @Test func softTrimReclaimsStaleCacheOnlyLayoutsAndIdleRestKeepsVisibleOnes() {
        let system = TextSystem()
        let cache = system.glyphCache
        let layouts = (0..<3).map { i in
            system.layoutKeyed(text: "Layout \(i)", style: TextStyle(size: 14), maxWidth: 120,
                               pixelScale: 1, emitGlyphs: false)
        }
        for (index, layout) in layouts.enumerated() {
            _ = cache.glyphsInLinesCached(key: key(layout.authText), keep: .cached, lines: 0..<1, owner: layout) { simple(index) }
        }
        #expect(cache.len == 3)
        for _ in 0..<GlyphReplayCache.staleFrames { cache.beginFrame() }
        let stale: Set<ObjectIdentifier> = [ObjectIdentifier(layouts[0])]
        cache.trim(idleRest: false, cacheOnly: stale)
        #expect(cache.len == 3)
        cache.beginFrame()
        cache.trim(idleRest: false, cacheOnly: stale)
        #expect(cache.len == 2)
        system.touchGlyphCacheLayout(layouts[1])
        cache.trim(idleRest: true)
        #expect(cache.len == 1)
        let retained = cache.glyphsInLinesCached(key: key(layouts[1].authText), keep: .cached, lines: 0..<1,
                                                  owner: layouts[1]) { simple(99) }
        #expect(retained.first == glyph(1))
        system.rest()
        #expect(cache.len == 1)
        cache.beginFrame()
        system.rest()
        #expect(cache.isEmpty)
        #expect(cache.retainedBytes == 0)
    }

    @Test func activeTrimRetiresMountedOffscreenGlyphsAtFrame180WhileKeepingVisibleInk() {
        let system = TextSystem()
        let box = system.layoutKeyed(text: "Still mounted", style: TextStyle(size: 14), maxWidth: 120,
                                     pixelScale: 1, emitGlyphs: false)
        let cache = system.glyphCache
        _ = cache.glyphsInLinesCached(key: key("cold"), keep: .cached, lines: 0..<1, owner: box) { simple(4) }
        for _ in 0..<179 { cache.beginFrame() }
        _ = cache.glyphsInLinesCached(key: key("hot"), keep: .cached, lines: 0..<1, owner: box) { simple(8) }
        cache.trim(idleRest: false)
        #expect(cache.len == 2 && cache.gaugeBytes == cache.retainedBytes)
        cache.beginFrame()
        cache.trim(idleRest: false)
        #expect(cache.len == 1 && cache.gaugeBytes == cache.retainedBytes)
        let kept = cache.glyphsInLinesCached(key: key("hot"), keep: .cached, lines: 0..<1, owner: box) { simple(5) }
        #expect(kept.first == glyph(8))
        let reloaded = cache.glyphsInLinesCached(key: key("cold"), keep: .cached, lines: 0..<1, owner: box) { simple(9) }
        #expect(reloaded.first == glyph(9))
        withExtendedLifetime(box) {}
    }

    @Test func activeBudgetEvictsOnlyOldestEligibleEntriesAndPreservesThe120FrameBoundary() {
        let cache = GlyphReplayCache()
        let count = 5120
        func place(_ index: Int) {
            _ = cache.glyphsInLinesCached(key: key("large-\(index)"), keep: .cached, lines: 0..<1) {
                ([PositionedGlyph](repeating: glyph(index), count: count), [0..<count], 12)
            }
        }
        place(1)
        cache.beginFrame()
        place(2)
        cache.beginFrame()
        place(3)
        place(4)
        for _ in 0..<118 { cache.beginFrame() }
        #expect(cache.bytes > GlyphReplayCache.activeSoftBytes)
        cache.trim(idleRest: false)
        #expect(cache.len == 4)
        cache.beginFrame()
        cache.beginFrame()
        cache.trim(idleRest: false)
        #expect(cache.len == 3)
        #expect(cache.bytes <= GlyphReplayCache.activeSoftBytes)
        #expect(cache.gaugeBytes == cache.retainedBytes)
        for i in 1...4 {
            let ink = cache.glyphsInLinesCached(key: key("large-\(i)"), keep: .cached, lines: 0..<1) { simple(10) }
            #expect(ink.first == glyph(i == 1 ? 10 : i))
        }
    }

    @Test func tableTrimsWithHeadroomAndDoesNotOscillateAtCapacity() {
        let cache = GlyphReplayCache()
        func place(_ i: Int) {
            _ = cache.glyphsInLinesCached(key: key("row-\(i)"), keep: .cached, lines: 0..<1) { simple(i) }
        }
        for i in 0..<320 { place(i) }
        let peak = cache.entryCapacity
        for i in 120..<320 { cache.forget(key("row-\(i)")) }
        cache.trim(idleRest: false)
        let smaller = cache.entryCapacity
        #expect(smaller < peak && smaller >= 150)
        #expect(cache.gaugeBytes == cache.retainedBytes)
        for i in 120...smaller { place(i) }
        let grown = cache.entryCapacity
        for _ in 0..<6 {
            cache.forget(key("row-\(smaller)"))
            cache.trim(idleRest: true)
            #expect(cache.entryCapacity == grown && cache.gaugeBytes == cache.retainedBytes)
            place(smaller)
        }
        cache.beginFrame()
        cache.trim(idleRest: true)
        #expect(cache.entryCapacity == 0 && cache.gaugeBytes == 0)
    }

    @Test func idleBudgetsAndSlackAndReleaseAreIndependent() {
        let cache = GlyphReplayCache()
        var data: [PositionedGlyph] = []
        data.reserveCapacity(128)
        data.append(glyph(1))
        _ = cache.glyphsInLinesCached(key: key("spare"), keep: .cached, lines: 0..<1) { (data, [0..<1], 12) }
        let before = cache.retainedBytes
        cache.trim(idleRest: false)
        #expect(cache.retainedBytes < before)
        for width in 1...2_100 {
            _ = cache.glyphsInLinesCached(key: key(width: Float(width)), keep: .cached, lines: 0..<1) { simple(width) }
        }
        #expect(cache.len <= GlyphReplayCache.maxEntries)
        #expect(cache.len > GlyphReplayCache.idleEntries)
        cache.trim(idleRest: true)
        #expect(cache.len == GlyphReplayCache.idleEntries)
        #expect(cache.bytes <= GlyphReplayCache.idleBytes)
        cache.clear()
        #expect(cache.isEmpty && cache.bytes == 0 && cache.retainedBytes > 0)
        cache.release()
        #expect(cache.retainedBytes == 0)
    }

    @Test func hiddenSystemRebuildsWithoutDisturbingEarlierSnapshots() {
        let system = TextSystem()
        func layout() -> TextLayoutBox {
            system.layoutKeyed(text: "Resume", style: TextStyle(size: 18), maxWidth: 180,
                               pixelScale: 1, emitGlyphs: true)
        }
        let saved = layout()
        let count = saved.shaped.lineCount
        #expect(count > 0 && system.cachedLayoutCount > 0)
        let old = system.glyphAtlas.resets
        system.glyphAtlas.releaseCPUPages()
        system.releaseMasksKeepingBacking()
        #expect(system.glyphAtlas.backing == .gpu)
        #expect(system.cachedLayoutCount > 0)
        system.releaseHidden()
        #expect(system.glyphAtlas.backing == .cpu)
        #expect(system.cachedLayoutCount == 0 && system.cachedShapeCount == 0)
        #expect(system.glyphCache.retainedBytes == 0)
        #expect(system.glyphAtlas.resets > old)
        let current = layout()
        #expect(current !== saved)
        #expect(current.shaped.lineCount == count && saved.shaped.lineCount == count)
        #expect(current.shaped.lineGlyphRanges == saved.shaped.lineGlyphRanges)
    }
}
