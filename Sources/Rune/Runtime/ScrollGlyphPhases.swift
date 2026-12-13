// The Swift frame API can paint a moving label with no device bound. In that
// case the host has no direct outline path, so retain the actual atlas masks
// observed on normal frames. Moving an arbitrary mask between phase bins
// would give the wrong bearing, extent and coverage.
import RuneMotion

struct ScrollGlyphPhases {
    struct Phase {
        let pixel: Float
        let index: UInt8
        init(_ y: Float) {
            let whole = y.rounded()
            (pixel, index) = TextBoxGeometry.glyphPenY(at: whole, glide: y - whole)
        }
    }

    private let scale: Float
    private let clip: SIMD4<Float>
    private let x: Float
    private let count: Int
    private let key: UInt64
    private let resets: UInt64
    private var variants: [UInt8: [Int: RenderInstance]]

    /// Called only for a static, unchanged subtree at the original pixel
    /// scale. The command owner also drops all variants on a view commit.
    init?(slot: borrowing ScrollSlot, previous: ScrollGlyphPhases?, text: TextSystem) {
        guard slot.hasAtlasGlyph, !slot.hasOutlineGlyph, slot.rigidGliding == .init(false, true),
              slot.commands.count <= 256, slot.origin.y.isFinite,
              !text.drawsOutlineGlides || text.outlineRendererSupport == nil else { return nil }
        let phase = Phase(slot.origin.y)
        var masks: [Int: RenderInstance] = [:]
        for (i, var draw) in slot.commands.enumerated() where draw.params.y == KIND_GLYPH {
            // The unclipped viewport masks use a fixed raster grid. Restrict
            // reuse to ordinary upright, single-channel page-zero glyphs.
            guard draw.radii == .zero, draw.params.x == 0, draw.params.z == 0,
                  draw.clip == slot.clip, draw.fade == .zero,
                  draw.rect.y == draw.rect.y.rounded() else { return nil }
            draw.rect.y -= phase.pixel
            masks[i] = draw
        }

        scale = slot.scale
        clip = slot.clip
        x = slot.origin.x
        count = slot.commands.count
        key = text.emitKey()
        resets = text.glyphAtlas.resets
        if let previous, previous.scale == scale, previous.clip == clip, previous.x == x,
           previous.count == count, previous.key == key, previous.resets == resets,
           previous.variants[phase.index].map({ $0 == masks }) ?? true,
           let sample = previous.variants.values.first, sample.count == masks.count,
           masks.allSatisfy({ i, draw in
               guard let old = sample[i] else { return false }
               // Rasterizing an accent in another vertical bin can move its
               // top bearing one pixel. Replay each bin's exact UV and extent.
               return old.fill == draw.fill && old.params == draw.params &&
                      old.rect.x == draw.rect.x && old.rect.z == draw.rect.z &&
                      abs(old.rect.y - draw.rect.y) <= 1
           }) {
            variants = previous.variants
        } else { variants = [:] }
        variants[phase.index] = masks
    }

    func contains(_ target: SIMD2<Float>, text: TextSystem) -> Bool {
        target.x == x && target.y.isFinite && variants[Phase(target.y).index] != nil
            && key == text.emitKey() && resets == text.glyphAtlas.resets
            && (!text.drawsOutlineGlides || text.outlineRendererSupport == nil)
    }

    func glyph(_ i: Int, at y: Float) -> RenderInstance? {
        let phase = Phase(y)
        guard var draw = variants[phase.index]?[i] else { return nil }
        draw.rect.y += phase.pixel
        return draw
    }
}
