import Foundation

// Paint side of upstream 0fe180b4b (`runtime/paint/{build,inh,soft_edges}.rs`): `El::growth_card`
// cards inside a streaming growth row keep a complete, crisp bottom border while content streams.
// The El builder (`El.growthCard(insetBottom:minH:)`) and its storage live with S1
// (El/GrowthSettledAndCard.swift, key "rune.growthCard"); paint reads the same storage here.

/// Pure pieces of the growth-card paint rules, shared by the renderer and its tests.
enum GrowthCardPaint {
    /// `El.growthCard` storage key (`VisualCold::growth_card`), written by S1's builder.
    static let storageKey = "rune.growthCard"

    /// The card's clamped painted bottom (device px), or `nil` when it needs no clamp: the
    /// enclosing row's presented bottom `growthBottom` less `insetBottom`, never above
    /// `top + minH` (both in points, times `scale`); applied only when the card reaches more than
    /// half a pixel past it (`build.rs` growth_card block).
    static func clampedBottom(top: Float, bottom: Float, growthBottom: Float, insetBottom: Float, minH: Float, scale: Float) -> Float? {
        let target = max(growthBottom - insetBottom * scale, top + minH * scale)
        guard bottom > target + 0.5, target >= top else { return nil }
        return target
    }

    /// Whether a growth row hands its presented bottom to the cards inside it: it clips (its
    /// mask applies) and it streams or still climbs on its stream's pace.
    static func rowSetsGrowthBottom(clip: Bool, overflow: Bool, streaming: Bool, paced: Bool) -> Bool {
        let live = streaming || paced
        return clip && !(overflow && live) && live
    }

    /// Keep the inherited ramp until the inner one ends at least as far
    /// inside without making the active clip boundary brighter. Once the
    /// clip has passed the inherited ramp there is no competing edge.
    static func ownFadeTakesOver(own o: Float, inherited w: Float, outerDistance: Float, innerDistance: Float) -> Bool {
        guard o > 0, o.isFinite else { return false }
        guard w > 0, w.isFinite, outerDistance < w else { return true }
        let outer = max(0, outerDistance), inner = max(0, innerDistance)
        return inner < o && inner * w <= outer * o && o - inner >= w - outer
    }
}

extension El {
    /// `[insetBottom, minH]` (points) from `El.growthCard`, as paint reads it.
    var paintGrowthCard: (insetBottom: Float, minH: Float)? {
        guard let v = runtimeExtra(GrowthCardPaint.storageKey) as? [Float], v.count == 2 else { return nil }
        return (max(0, v[0]), max(0, v[1]))
    }
}
