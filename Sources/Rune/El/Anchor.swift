import Foundation
import RuneMotion

/// Which side of its anchor an `El.anchored` overlay sits on (`crates/rune/src/el/anchor.rs`).
public enum Side: String, Sendable, Hashable, Codable {
    case top
    case bottom
    case left
    case right
}

/// Alignment along the anchored edge (`crates/rune/src/el.rs`).
public enum Align: String, Sendable, Hashable, Codable {
    case start
    case center
    case end
}

/// Configuration for `El.anchored`, `El.anchoredFit`, and `El.above`.
public struct Anchor: Sendable, Equatable, Codable {
    public var key: String
    public var side: Side
    public var align: Align
    public var gap: Float
    /// `El.anchoredFit`: bound length along side axis to available room.
    public var fit: Bool
    /// `El.anchoredUnscaled`: keep overlay at window scale instead of anchor's zoom.
    public var unscaled: Bool
    /// `El.anchoredRound`: round placed coordinates to whole points.
    public var round: Bool
    /// `El.anchoredIn`: optional boundary container key to keep the overlay inside instead of the full window.
    public var boundaryKey: String?
    public var margin: Float
    public var backdrop: Bool

    public static let defaultMargin: Float = 8

    static func sanitize(_ margin: Float) -> Float {
        margin.isFinite ? (margin > 0 ? margin : 0) : Self.defaultMargin
    }

    var effectiveMargin: Float { Self.sanitize(margin) }

    public init(
        key: String,
        side: Side,
        align: Align = .start,
        gap: Float = 0,
        fit: Bool = false,
        unscaled: Bool = false,
        round: Bool = false,
        boundaryKey: String? = nil,
        margin: Float = Anchor.defaultMargin,
        backdrop: Bool = false
    ) {
        self.key = key
        self.side = side
        self.align = align
        self.gap = gap
        self.fit = fit
        self.unscaled = unscaled
        self.round = round
        self.boundaryKey = boundaryKey
        self.margin = Self.sanitize(margin)
        self.backdrop = backdrop
    }

    /// Legacy Swift captures predate backdrop and margin.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(key: values.decode(String.self, forKey: .key), side: values.decode(Side.self, forKey: .side),
                      align: values.decode(Align.self, forKey: .align), gap: values.decode(Float.self, forKey: .gap),
                      fit: values.decode(Bool.self, forKey: .fit), unscaled: values.decode(Bool.self, forKey: .unscaled),
                      round: values.decode(Bool.self, forKey: .round), boundaryKey: values.decodeIfPresent(String.self, forKey: .boundaryKey),
                      margin: values.decodeIfPresent(Float.self, forKey: .margin) ?? Anchor.defaultMargin,
                      backdrop: values.decodeIfPresent(Bool.self, forKey: .backdrop) ?? false)
    }
}

/// Computes `[x, y]` for an anchored overlay of `size` beside `trigger` (`[x0, y0, x1, y1]`)
/// inside `viewport` (`(w, h)`), flipping sides/alignment when overflowing and keeping 8 pt margin.
/// Matches `crates/rune/src/runtime/anchor.rs:21-60`.
public func anchorPosition(
    _ anchor: Anchor,
    trigger t: [Float],
    size: (Float, Float),
    viewport vp: (Float, Float)
) -> (Float, Float) {
    precondition(t.count >= 4, "anchor trigger rect must have 4 components [x0, y0, x1, y1]")
    let placed = AnchorLayoutHelper.anchorPositionInBounds(
        anchor, trigger: t, size: size, bounds: [0, 0, vp.0, vp.1])
    return (placed.x, placed.y)
}

/// Computes the longest length allowed for an `anchoredFit` overlay `length` long beside `trigger`
/// (`[x0, y0, x1, y1]`) when it fits on neither side, or `nil` if it fits.
/// Matches `crates/rune/src/runtime/anchor.rs:65-75`.
public func anchorFitBound(
    _ anchor: Anchor,
    trigger t: [Float],
    length: Float,
    viewport vp: (Float, Float)
) -> Float? {
    precondition(t.count >= 4, "anchor trigger rect must have 4 components [x0, y0, x1, y1]")
    return AnchorLayoutHelper.fitBoundInBounds(
        anchor, trigger: t, length: length, bounds: [0, 0, vp.0, vp.1])
}

/// Pure anchor placement helper returning `[x0, y0, x1, y1]` (`crates/rune/src/el/anchor.rs:92-96`).
public func anchorRect(
    _ trigger: [Float],
    size: (Float, Float),
    side: Side,
    align: Align,
    gap: Float,
    window: (Float, Float)
) -> [Float] {
    let a = Anchor(key: "", side: side, align: align, gap: gap)
    let (x, y) = anchorPosition(a, trigger: trigger, size: size, viewport: window)
    return [x, y, x + size.0, y + size.1]
}

/// `MotionRect` / `Vec2` convenience overload matching Rune Swift geometry types.
public func anchorRect(
    trigger: MotionRect,
    size: Vec2,
    side: Side,
    align: Align,
    gap: Float,
    window: Vec2
) -> MotionRect {
    let r = anchorRect(
        [trigger.left, trigger.top, trigger.right, trigger.bottom],
        size: (size.x, size.y),
        side: side,
        align: align,
        gap: gap,
        window: (window.x, window.y)
    )
    return MotionRect(left: r[0], top: r[1], right: r[2], bottom: r[3])
}

/// Pure anchor placement bounded to an arbitrary rectangle `bounds` (`[x0, y0, x1, y1]`)
/// instead of `[0, 0, windowW, windowH]` (`crates/rune/src/el/anchor.rs::anchor_rect_in`).
public func anchorRectIn(
    _ trigger: [Float],
    size: (Float, Float),
    side: Side,
    align: Align,
    gap: Float,
    bounds: [Float]
) -> [Float] {
    precondition(trigger.count >= 4 && bounds.count >= 4, "anchorRectIn requires 4-component rects [x0, y0, x1, y1]")
    let ox = bounds[0]
    let oy = bounds[1]
    let bw = max(0, bounds[2] - bounds[0])
    let bh = max(0, bounds[3] - bounds[1])
    let shiftedTrigger = [trigger[0] - ox, trigger[1] - oy, trigger[2] - ox, trigger[3] - oy]
    let local = anchorRect(shiftedTrigger, size: size, side: side, align: align, gap: gap, window: (bw, bh))
    return [local[0] + ox, local[1] + oy, local[2] + ox, local[3] + oy]
}

/// `MotionRect` / `Vec2` overload of `anchorRectIn`.
public func anchorRectIn(
    trigger: MotionRect,
    size: Vec2,
    side: Side,
    align: Align,
    gap: Float,
    bounds: MotionRect
) -> MotionRect {
    let r = anchorRectIn(
        [trigger.left, trigger.top, trigger.right, trigger.bottom],
        size: (size.x, size.y),
        side: side,
        align: align,
        gap: gap,
        bounds: [bounds.left, bounds.top, bounds.right, bounds.bottom]
    )
    return MotionRect(left: r[0], top: r[1], right: r[2], bottom: r[3])
}
