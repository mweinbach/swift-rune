import Foundation
import Rune
import RuneMotion

/// Anchored hover card preview with configurable placement, gutter, width, surface hover,
/// backdrop blur/tint, and ARIA attributes (`rune_kit::overlays::hover_card::HoverCard`).
public struct HoverCard<State> {
    private let key: String
    private var triggerEl: El<State>?
    private var body: [El<State>] = []
    private var isOpen: Bool = false
    private var boundaryKey = ""
    private var placementValue: Placement = .bottom
    private var gutterValue: Float = 4.0
    private var minWidthValue: Float = 200.0
    private var maxWidthValue: Float = 320.0
    private var widthOverride: Float?
    private var hoverHandler: ((inout State, Bool, inout Tx) -> Void)?
    private var roleValue: ElementRole?
    private var labelValue: String?
    private var backdropBlurSigma: Float?
    private var surfaceFillColor: Color?

    public init(_ key: String) {
        self.key = key
    }

    public func trigger(_ t: El<State>) -> HoverCard<State> {
        var copy = self
        copy.triggerEl = t
        return copy
    }

    public func child(_ c: El<State>) -> HoverCard<State> {
        var copy = self
        copy.body.append(c)
        return copy
    }

    public func open(_ o: Bool) -> HoverCard<State> {
        var copy = self
        copy.isOpen = o
        return copy
    }

    public func placement(_ p: Placement) -> HoverCard<State> {
        var copy = self
        copy.placementValue = p
        return copy
    }

    /// Confine the surface to a keyed pane. Clear with an empty key to use the window.
    public func boundary(_ key: String) -> Self {
        var copy = self
        copy.boundaryKey = key
        return copy
    }

    /// Gap in points between the trigger and the card surface (default 4).
    public func gutter(_ g: Float) -> HoverCard<State> {
        var copy = self
        copy.gutterValue = g
        return copy
    }

    /// Minimum width of the card surface in points (default 200). Overridden by `width(_:)`.
    public func minWidth(_ w: Float) -> HoverCard<State> {
        var copy = self
        copy.minWidthValue = w
        return copy
    }

    /// Maximum width of the card surface in points (default 320). Overridden by `width(_:)`.
    public func maxWidth(_ w: Float) -> HoverCard<State> {
        var copy = self
        copy.maxWidthValue = w
        return copy
    }

    /// Fixes the card surface width in points, overriding `minWidth` and `maxWidth`.
    public func width(_ w: Float) -> HoverCard<State> {
        var copy = self
        copy.widthOverride = w
        return copy
    }

    /// Called with `true` when the pointer enters the open card surface and `false` when it leaves
    /// (descendants included).
    public func onHover(_ f: @escaping (inout State, Bool) -> Void) -> HoverCard<State> {
        var copy = self
        copy.hoverHandler = { s, over, _ in f(&s, over) }
        return copy
    }

    /// `onHover` with transaction access for cancelling or scheduling close timers.
    public func onHoverTx(_ f: @escaping (inout State, Bool, inout Tx) -> Void) -> HoverCard<State> {
        var copy = self
        copy.hoverHandler = f
        return copy
    }

    /// Accessible role for the open card surface (`"dialog"`, `"region"`, etc.).
    public func role(_ r: ElementRole) -> HoverCard<State> {
        var copy = self
        copy.roleValue = r
        return copy
    }

    /// String-based accessible role matching upstream `HoverCard::role(&'static str)`.
    /// Blank strings clear the role override (leaving the default `"group"` role).
    public func role(_ r: String) -> HoverCard<State> {
        var copy = self
        let trimmed = r.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            copy.roleValue = nil
            return copy
        }
        copy.roleValue = ElementRole(rawValue: trimmed) ?? {
            switch trimmed.lowercased() {
            case "dialog": return .dialog
            case "alertdialog": return .alertDialog
            case "region": return .region
            case "note": return .group
            case "tooltip": return .tooltip
            case "status": return .status
            case "group": return .group
            case "none", "presentation": return .presentation
            default: return .group
            }
        }()
        return copy
    }

    /// Accessible name for the open card surface (ARIA `aria-label`). Blank values are ignored.
    public func label(_ l: String) -> HoverCard<State> {
        var copy = self
        copy.labelValue = kitNonblank(l)
        return copy
    }

    /// Blurs what the window draws behind the card surface (`HoverCard::backdrop_blur`).
    public func backdropBlur(_ sigma: Float) -> HoverCard<State> {
        var copy = self
        copy.backdropBlurSigma = overlayNonNeg(sigma)
        return copy
    }

    /// Replaces the card's surface fill color (`HoverCard::surface_fill`).
    public func surfaceFill(_ fill: Color) -> HoverCard<State> {
        var copy = self
        copy.surfaceFillColor = fill
        return copy
    }

    public func build(kit k: Kit, layer: inout [El<State>]) -> El<State> {
        var card = Headless.HoverCard<State>(key)
            .open(isOpen)
            .floating(FloatingPlacement(placementValue).gap(gutterValue).boundary(boundaryKey))
        if let triggerEl { card = card.trigger(triggerEl) }
        guard isOpen else { return card.build(&layer).wFull() }
        if let labelValue { card = card.label(labelValue) }
        if let hoverHandler { card = card.onHoverTx(hoverHandler) }

        var content: El<State> = col()
        if let widthOverride {
            content = content.w(overlayNonNeg(widthOverride))
        } else {
            content = content.minW(overlayNonNeg(minWidthValue)).maxW(overlayNonNeg(maxWidthValue))
        }
        if let roleValue { content = content.role(roleValue) }
        content = content.child(col().p(4).children(body))

        let (side, align) = placementValue.split()
        let origin = PopoverAnchor.anchorOrigin(side: side, align: align)
        let surface = PopoverAnchor.raisedWith(
            k, content, radius: k.radius.lg, backdropBlur: backdropBlurSigma, surfaceFill: surfaceFillColor
        )
        .transition(Transition.scale(0.96, anchor: origin))
        .tokenMotion(k.motion.overlay)
        .z(60)
        return card.content(surface).build(&layer).wFull()
    }
}
