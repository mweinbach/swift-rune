/// A renderer can retire atlas pages or a cached layer while binding a
/// freshly built frame. Sampling only revisions avoids retaining paint arrays.
struct PaintUploadEpoch {
    let pages: UInt64
    let outlines: UInt64
    let residents: Int
}

extension Runtime {
    func beginPaintUpload() -> PaintUploadEpoch {
        let atlas = textSystem.glyphAtlas
        return PaintUploadEpoch(pages: atlas.placementClock, outlines: atlas.residentOutlineGeneration,
                                residents: residentCacheTracker.count)
    }

    func finishPaintUpload(_ epoch: PaintUploadEpoch) {
        let atlas = textSystem.glyphAtlas
        if epoch.pages != atlas.placementClock || epoch.outlines != atlas.residentOutlineGeneration
            || (epoch.residents > 0 && residentCacheTracker.count < epoch.residents) {
            // Resource invalidation is local to this renderer. Leave the
            // shared model untouched even when a window needs new geometry.
            idlePaint.invalidate()
            markNeedsCommit()
        }
    }
}
