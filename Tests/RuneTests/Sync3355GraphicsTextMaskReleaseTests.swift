import Foundation
import Testing
@testable import Rune

/// Upstream 72250ec39 (rune-text part): release glyph masks with the GPU surface of a hidden
/// overlay (`atlas/tests.rs::released_masks_free_every_page_and_no_old_slot_matches_again`,
/// `system` release test, `outline/store.rs` release).
@Suite("Sync3355GraphicsText: glyph mask release")
struct Sync3355GraphicsTextMaskReleaseTests {

    @Test("Released masks free every page and no old slot matches again")
    func releasedMasksFreeEveryPage() throws {
        let atlas = GlyphAtlas()
        let slot0 = try #require(atlas.putBordered(px: 12, coverage: [UInt8](repeating: 7, count: 144)))
        #expect(slot0.page == 0)
        let fill0 = try #require(atlas.placeMask(width: 2040, height: 2020, bitmap: [UInt8](repeating: 3, count: 2040 * 2020)))
        #expect(fill0.page == 0)
        let slot1 = try #require(atlas.putBordered(px: 12, coverage: [UInt8](repeating: 9, count: 144)))
        #expect(slot1.page == 1)
        #expect(atlas.pageCount == 2)
        #expect(atlas.hasAllocatedBacking)
        let resetsBefore = atlas.resets
        let gen0Before = atlas.pageGen(0)

        atlas.releaseMasks()

        // One empty page left; backing and maps are freed.
        #expect(atlas.pageCount == 1)
        #expect(!atlas.hasAllocatedBacking)
        #expect(atlas.allocatedBackingBytes == 0)
        #expect(atlas.cachedEntryCount == 0)
        #expect(atlas.cachedIconCount == 0)
        #expect(atlas.colorGlyphEntryCount == 0)
        #expect(atlas.dirtyRows(0) == nil)
        #expect(atlas.resets > resetsBefore)
        #expect(atlas.pageGen(0) != gen0Before)

        // Invalidating an empty released atlas leaves no bogus dirty uploads.
        atlas.invalidate()
        #expect(atlas.dirtyRows(0) == nil || atlas.dirtyRows(0).map { $0.1 <= $0.0 } == true)

        // Stale slots on both pages are refused.
        #expect(!atlas.writeBordered(slot: slot0, px: 12, coverage: [UInt8](repeating: 1, count: 144)))
        #expect(!atlas.writeBordered(slot: slot1, px: 12, coverage: [UInt8](repeating: 1, count: 144)))

        // The atlas places masks again from a clean page.
        let fresh = try #require(atlas.putBordered(px: 12, coverage: [UInt8](repeating: 5, count: 144)))
        #expect(fresh.page == 0)
        #expect(atlas.hasAllocatedBacking)
        #expect(atlas.writeBordered(slot: fresh, px: 12, coverage: [UInt8](repeating: 6, count: 144)))
        #expect(!atlas.writeBordered(slot: slot0, px: 12, coverage: [UInt8](repeating: 1, count: 144)))
    }

    @Test("OutlineStore.release frees records but keeps support and the reserved texel")
    func outlineStoreRelease() throws {
        let store = OutlineStore()
        store.setSupport(.drawn)
        store.setMaxTextureRows(64)
        let first = store.hint([Double](repeating: 1, count: 11))
        #expect(first == 1)
        #expect(store.hasRecords)
        let generation = store.generation

        store.release()

        #expect(!store.hasRecords)
        #expect(store.rows == 0)
        #expect(store.usedTexels().isEmpty)
        #expect(store.cachedGlyphCount == 0)
        #expect(store.support == .drawn)
        #expect(store.maxTextureRows == 64)
        #expect(store.generation != generation)
        #expect(store.takeDirty() == nil)
        store.invalidate()
        #expect(store.takeDirty() == nil, "an empty store marks no zero-row upload")
        #expect(store.snapshot() == nil)

        // The next record still lands after the reserved zero texel.
        let again = store.hint([Double](repeating: 2, count: 11))
        #expect(again == 1)
        #expect(store.texel(0) == .zero)
        #expect(store.hasRecords)
        #expect(store.takeDirty() != nil)
    }

    @Test("TextSystem.releaseMasks frees glyph masks and the next draw repopulates them")
    func textSystemReleaseMasks() {
        let text = TextSystem()
        let style = TextStyle(size: 14)
        let first = text.shape(text: "Release me", style: style, maxWidth: nil, pixelScale: 1, emitGlyphs: true)
        #expect(!first.glyphs.isEmpty)
        #expect(text.glyphAtlas.hasAllocatedBacking)
        let resetsBefore = text.glyphAtlas.resets

        text.releaseMasks()

        #expect(!text.glyphAtlas.hasAllocatedBacking)
        #expect(text.glyphAtlas.cachedEntryCount == 0)
        #expect(text.glyphAtlas.colorGlyphEntryCount == 0)
        #expect(text.glyphAtlas.pageCount == 1)
        #expect(text.glyphAtlas.resets > resetsBefore)

        let second = text.shape(text: "Release me", style: style, maxWidth: nil, pixelScale: 1, emitGlyphs: true)
        #expect(second.glyphs.count == first.glyphs.count)
        #expect(text.glyphAtlas.hasAllocatedBacking)
        #expect(second.size == first.size)
    }
}
