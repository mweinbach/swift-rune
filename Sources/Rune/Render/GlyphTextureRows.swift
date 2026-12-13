import RuneRef

/// Minimum physical height for an empty or secondary GPU glyph page.
public let ATLAS_START_ROWS: UInt32 = 256

/// Pre-size the first desktop page to avoid re-uploading dense code views
/// during startup. An explicit trim can still reach the common floor.
#if os(iOS) || os(Android) || arch(wasm32)
public let ATLAS_PAGE0_START_ROWS: UInt32 = ATLAS_START_ROWS
#else
public let ATLAS_PAGE0_START_ROWS: UInt32 = 1024
#endif

/// Shelf rows include each mask's clear gutter. Caller-owned rows have no
/// shelf reservation and survive acknowledgements, resend and device changes.
struct GlyphPageRows: Sendable, Equatable {
    var shelf: Int
    var external: Int
    var pending: Int

    var required: Int { max(shelf, external, pending) }
}

/// Physical R8 heights are per device. Glyph UVs remain in atlas texels and a
/// CPU replay keeps the complete logical page, even when only its prefix has
/// been allocated on a particular GPU.
struct GlyphTextureRows {
    private(set) var pages: [Page] = []

    struct Page: Equatable {
        let width: Int
        let height: Int
        let used: Int
        let target: Int
        let external: Bool
        var trimCandidate: Bool { height / 4 >= target }
    }

    mutating func prepare(_ frame: RenderFrame) {
        let count = max(1, frame.baseGlyphPages.count)
        if pages.count > count { pages.removeLast(pages.count - count) }
        for index in 0..<count {
            let base = frame.baseGlyphPages.isEmpty ? frame.baseGlyphAtlas : frame.baseGlyphPages[index]
            let rows = frame.glyphPageRows.count == count ? frame.glyphPageRows[index] : nil
            prepare(index, width: base.width, height: base.height, rows: rows)
        }
    }

    mutating func prepare(_ index: Int, width: Int, height: Int, rows: GlyphPageRows?) {
        let previous = pages.indices.contains(index) ? pages[index] : nil
        let next: Page
        if let rows, rows.required >= 0, rows.required <= height {
            var target = min(height, Int(ATLAS_START_ROWS))
            while target < rows.required {
                target = target > height / 2 ? height : target * 2
            }
            // Do not resize a nonempty page on every shelf recycle. On
            // copy-capable backends trimUnused can preserve a small live
            // prefix once the previous high-water mark is at least 4× larger.
            let prior = previous?.width == width ? previous?.height ?? 0 : 0
            let floor = Int(index == 0 ? ATLAS_PAGE0_START_ROWS : ATLAS_START_ROWS)
            let capacity: Int
            if prior < target {
                // Initial allocation or growth after a deliberate trim.
                capacity = min(height, max(floor, target))
            } else if rows.required == 0 {
                // Retain the startup reservation through empty warmup frames.
                // Releasing caller-owned rows and explicit trimUnused still
                // allow the common smaller floor until new rows need it.
                capacity = previous?.external == true ? target : min(height, prior, floor)
            } else {
                capacity = min(height, prior)
            }
            let used = rows.external > 0 ? capacity : rows.required
            next = Page(width: width, height: capacity, used: used,
                        target: rows.external > 0 ? capacity : target, external: rows.external > 0)
        } else {
            // Caller-built frames can address every texel.
            next = Page(width: width, height: height, used: height, target: height, external: true)
        }
        if previous == nil { pages.append(next) }
        else if previous != next { pages[index] = next }
    }

    mutating func trimmed(_ index: Int) {
        let page = pages[index]
        pages[index] = Page(width: page.width, height: page.target, used: page.used, target: page.target, external: page.external)
    }

    func height(_ index: Int, limit: Int) -> Int {
        guard pages.indices.contains(index) else { return limit }
        return min(limit, pages[index].height)
    }
}
