import Foundation
import Rune

// Port of `crates/rune-kit/src/headless/floating.rs` (upstream `1dcbb2c30`): floating anchor
// positioning and viewport/boundary collision math (flip, align-flip, shift/clamp, rounding), plus
// `El` anchoring helpers.

/// Configuration for positioning a floating surface relative to an anchor rectangle
/// (`headless::FloatingPlacement`).
///
/// With its default settings (`flip = true`, `flipAlign = true`, `shift = true`,
/// `margin = 8.0`), `FloatingPlacement.compute` matches `PopoverAnchor.anchorRect` and
/// `El.anchored` while also reporting which side and alignment resolved after collision handling
/// (for custom arrows, transitions, or animations).
public struct FloatingPlacement: Sendable, Hashable {
    /// Default viewport margin in points, matching Rune's built-in `El.anchored` margin
    /// (`headless::DEFAULT_MARGIN`).
    public static let defaultMargin: Float = 8.0

    private var placementValue: Placement
    private var gapValue: Float
    private var marginValue: Float
    private var flipValue: Bool
    private var flipAlignValue: Bool
    private var shiftValue: Bool
    private var roundValue: Bool
    private var fitValue: Bool
    private var boundaryKey: String?

    /// Creates a floating placement config starting from `placement`, with a 4 pt gap, 8 pt
    /// viewport margin, side flip, alignment flip, shift, and viewport fit enabled.
    public init(_ placement: Placement = .bottomStart) {
        placementValue = placement
        gapValue = 4.0
        marginValue = Self.defaultMargin
        flipValue = true
        flipAlignValue = true
        shiftValue = true
        roundValue = false
        fitValue = true
        boundaryKey = nil
    }

    /// Change only the preferred side and alignment, retaining collision policy and boundary.
    internal func preferring(_ placement: Placement) -> Self {
        var copy = self
        copy.placementValue = placement
        return copy
    }

    /// Distance in points between the anchor edge and the floating surface (default `4.0`).
    public func gap(_ gap: Float) -> FloatingPlacement {
        var copy = self
        copy.gapValue = gap.isFinite ? gap : 0.0
        return copy
    }

    /// Minimum inset in points from viewport/boundary edges (default `8.0`).
    public func margin(_ margin: Float) -> FloatingPlacement {
        var copy = self
        copy.marginValue = margin.isFinite ? max(margin, 0.0) : 0.0
        return copy
    }

    /// Whether the surface flips to the opposite side when overflowing (default `true`).
    public func flip(_ flip: Bool) -> FloatingPlacement {
        var copy = self
        copy.flipValue = flip
        return copy
    }

    /// Whether `start`/`end` alignment flips to the opposite end when overflowing (default `true`).
    public func flipAlign(_ flipAlign: Bool) -> FloatingPlacement {
        var copy = self
        copy.flipAlignValue = flipAlign
        return copy
    }

    /// Whether the surface shifts along its axes to stay inside the viewport margin (default `true`).
    public func shift(_ shift: Bool) -> FloatingPlacement {
        var copy = self
        copy.shiftValue = shift
        return copy
    }

    /// Rounds the resolved origin to whole points (`Math.round`, halves up) (default `false`).
    public func round(_ round: Bool) -> FloatingPlacement {
        var copy = self
        copy.roundValue = round
        return copy
    }

    /// When applying to an `El`, uses `El.anchoredFit` so overflowing surfaces shrink instead of
    /// running off-screen (default `true`). Set to `false` for `El.anchored`.
    public func fit(_ fit: Bool) -> FloatingPlacement {
        var copy = self
        copy.fitValue = fit
        return copy
    }

    /// Confines `apply` to the element keyed `boundaryKey` via `El.anchoredIn`.
    public func boundary(_ boundaryKey: String) -> FloatingPlacement {
        var copy = self
        copy.boundaryKey = boundaryKey.isEmpty ? nil : boundaryKey
        return copy
    }

    /// Returns the configured preferred `Placement`.
    public func placement() -> Placement { placementValue }

    /// Returns the configured gap in points.
    public func gapPoints() -> Float { gapValue }

    /// Computes the floating rectangle against a window of `(width, height)`.
    public func compute(_ anchor: [Float], size: (Float, Float), window: (Float, Float)) -> FloatingRect {
        computeIn(anchor, size: size, bounds: [0.0, 0.0, window.0, window.1])
    }

    /// Computes the floating rectangle bounded inside `bounds` (`[x0, y0, x1, y1]`).
    public func computeIn(_ anchor: [Float], size: (Float, Float), bounds: [Float]) -> FloatingRect {
        let anchor = anchor.count >= 4 ? anchor : [0, 0, 0, 0]
        let bounds = bounds.count >= 4 ? bounds : [0, 0, 0, 0]
        let (w, h) = (max(size.0, 0.0), max(size.1, 0.0))
        let (origSide, origAlign) = placementValue.split()
        let (leftMin, topMin) = (bounds[0] + marginValue, bounds[1] + marginValue)
        let (rightMax, bottomMax) = (bounds[2] - marginValue, bounds[3] - marginValue)
        func along(_ lo: Float, _ hi: Float, _ len: Float, _ align: Align) -> Float {
            switch align {
            case .start: lo
            case .center: (lo + hi - len) * 0.5
            case .end: hi - len
            }
        }
        let gap = gapValue

        var side = origSide
        var align = origAlign
        var x: Float
        var y: Float
        switch side {
        case .top: (x, y) = (along(anchor[0], anchor[2], w, align), anchor[1] - h - gap)
        case .bottom: (x, y) = (along(anchor[0], anchor[2], w, align), anchor[3] + gap)
        case .left: (x, y) = (anchor[0] - w - gap, along(anchor[1], anchor[3], h, align))
        case .right: (x, y) = (anchor[2] + gap, along(anchor[1], anchor[3], h, align))
        }

        var flippedSide = false
        if flipValue {
            switch side {
            case .bottom where y + h > bottomMax && anchor[1] - h - gap >= topMin:
                y = anchor[1] - h - gap
                side = .top
                flippedSide = true
            case .top where y < topMin && anchor[3] + gap + h <= bottomMax:
                y = anchor[3] + gap
                side = .bottom
                flippedSide = true
            case .right where x + w > rightMax && anchor[0] - w - gap >= leftMin:
                x = anchor[0] - w - gap
                side = .left
                flippedSide = true
            case .left where x < leftMin && anchor[2] + gap + w <= rightMax:
                x = anchor[2] + gap
                side = .right
                flippedSide = true
            default:
                break
            }
        }

        let vertical = side == .top || side == .bottom
        var flippedAlign = false
        if flipAlignValue {
            var pos = vertical ? x : y
            let (lo, hi, len, bLo, bHi) = vertical
                ? (anchor[0], anchor[2], w, leftMin, rightMax)
                : (anchor[1], anchor[3], h, topMin, bottomMax)
            switch align {
            case .end where pos < bLo && lo + len <= bHi:
                pos = lo
                align = .start
                flippedAlign = true
            case .start where pos + len > bHi && hi - len >= bLo:
                pos = hi - len
                align = .end
                flippedAlign = true
            default:
                break
            }
            if vertical { x = pos } else { y = pos }
        }

        var shifted = false
        if shiftValue {
            let (origX, origY) = (x, y)
            if vertical {
                x = min(max(x, leftMin), max(rightMax - w, leftMin))
                y = max(y, topMin)
            } else {
                y = min(max(y, topMin), max(bottomMax - h, topMin))
                x = max(x, leftMin)
            }
            shifted = abs(x - origX) > Float.ulpOfOne || abs(y - origY) > Float.ulpOfOne
        }

        if roundValue {
            x = (x + 0.5).rounded(.down)
            y = (y + 0.5).rounded(.down)
        }

        return FloatingRect(
            rect: [x, y, x + w, y + h],
            side: side,
            align: align,
            placement: .fromParts(side, align),
            flippedSide: flippedSide,
            flippedAlign: flippedAlign,
            shifted: shifted
        )
    }

    /// Attaches Rune's live anchor positioning (`El.anchoredFit` or `El.anchored`, optional
    /// `El.anchoredRound`, and optional `El.anchoredIn`) to `content`.
    public func apply<State>(_ content: El<State>, anchorKey: String) -> El<State> {
        let (side, align) = placementValue.split()
        var el = fitValue
            ? content.anchoredFit(anchorKey, side: side.runeSide, align: align.runeAlign, gap: gapValue)
            : content.anchored(anchorKey, side: side.runeSide, align: align.runeAlign, gap: gapValue)
        if roundValue {
            el = el.anchoredRound()
        }
        if let boundaryKey {
            el = el.anchoredIn(boundaryKey)
        }
        return el
    }
}

/// The resolved position and collision outcome returned by `FloatingPlacement.compute`
/// (`headless::FloatingRect`).
public struct FloatingRect: Sendable, Hashable {
    /// Resolved rectangle `[x0, y0, x1, y1]` in the same coordinate space as the anchor.
    public var rect: [Float]
    /// Resolved primary side after any flip.
    public var side: Side
    /// Resolved cross-axis alignment after any align-flip.
    public var align: Align
    /// Combined resolved `Placement`.
    public var placement: Placement
    /// `true` when the primary side flipped to the opposite side to avoid clipping.
    public var flippedSide: Bool
    /// `true` when cross-axis alignment flipped between start and end to avoid clipping.
    public var flippedAlign: Bool
    /// `true` when the surface shifted to stay inside the viewport margin.
    public var shifted: Bool

    public init(
        rect: [Float],
        side: Side,
        align: Align,
        placement: Placement,
        flippedSide: Bool,
        flippedAlign: Bool,
        shifted: Bool
    ) {
        self.rect = rect
        self.side = side
        self.align = align
        self.placement = placement
        self.flippedSide = flippedSide
        self.flippedAlign = flippedAlign
        self.shifted = shifted
    }
}
