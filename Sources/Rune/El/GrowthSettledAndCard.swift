import Foundation

// MARK: - `El::on_growth_settled` / `El::growth_card` (upstream 0fe180b4b)
//
// `el/scroll.rs` (`on_growth_settled`, `on_growth_settled_tx`, stored in
// `Handlers::on_growth_settled`) and `el/pixel_snap.rs` (`growth_card`, stored in
// `VisualCold::growth_card`). Both live in the element's cold `runtimeExtras` here.

fileprivate let growthSettledKey = "rune.onGrowthSettled"
fileprivate let growthCardKey = "rune.growthCard"

extension El {
    /// On a row inside a growth stack, called once on the exact frame its `GrowTrack` finishes
    /// moving and its bottom feather clears to zero (never while climbing)
    /// (`El::on_growth_settled`).
    public func onGrowthSettled(_ handler: @escaping (inout State) -> Void) -> Self {
        onGrowthSettledTx { state, _ in handler(&state) }
    }

    /// Like `onGrowthSettled(_:)`, with `Tx` to schedule wakes or animations
    /// (`El::on_growth_settled_tx`).
    public func onGrowthSettledTx(_ handler: @escaping (inout State, inout Tx) -> Void) -> Self {
        var copy = self
        copy.runtimeExtras[growthSettledKey] = handler
        return copy
    }

    /// `Handlers::on_growth_settled`.
    internal var onGrowthSettledHandler: ((inout State, inout Tx) -> Void)? {
        runtimeExtras[growthSettledKey] as? (inout State, inout Tx) -> Void
    }

    /// Clamps this card's painted bottom to its enclosing streaming growth row's presented
    /// bottom minus `insetBottom` (clamped above `minH`), clearing the row's bottom feather on
    /// the card frame so its rounded bottom border stays complete and crisp while content
    /// streams inside (`El::growth_card`).
    public func growthCard(insetBottom: Float, minH: Float) -> Self {
        var copy = self
        copy.runtimeExtras[growthCardKey] = [max(0, insetBottom), max(0, minH)]
        return copy
    }

    /// Positional `growthCard(insetBottom:minH:)`, as upstream's `growth_card(inset_bottom, min_h)`.
    public func growthCard(_ insetBottom: Float, _ minH: Float) -> Self {
        growthCard(insetBottom: insetBottom, minH: minH)
    }

    /// `VisualCold::growth_card`: `[insetBottom, minH]` in points, both clamped to at least 0,
    /// or `nil` when this element is not a growth card. Consumed by paint.
    public var growthCard: [Float]? {
        runtimeExtras[growthCardKey] as? [Float]
    }
}
