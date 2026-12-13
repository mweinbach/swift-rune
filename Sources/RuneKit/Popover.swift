import Foundation
import Rune

extension Kit {
    func resolvePopupBorder() -> (Float, Color) {
        let metrics = popoverMetrics()
        let fallback = c.stdBorder.a > 0 ? c.stdBorder : c.borderBase
        return (metrics.borderWidth, metrics.borderColor ?? alpha(fallback, 0.5))
    }
}
import RuneMotion

/// Cardinal side relative to an anchor element (`rune::Side`).
public enum Side: String, Sendable, Hashable {
    case top
    case bottom
    case left
    case right

    public var runeSide: Rune.Side {
        switch self {
        case .top: .top
        case .bottom: .bottom
        case .left: .left
        case .right: .right
        }
    }
}

/// Alignment along the cross axis of an anchored overlay (`rune::Align`).
public enum Align: String, Sendable, Hashable {
    case start
    case center
    case end

    public var runeAlign: Rune.Align {
        switch self {
        case .start: .start
        case .center: .center
        case .end: .end
        }
    }
}

/// Where an overlay sits relative to its trigger (Kobalte/Floating UI's 12 placements, `rune_kit::Placement`).
public enum Placement: String, Sendable, Hashable {
    case top
    case topStart
    case topEnd
    case bottom
    case bottomStart
    case bottomEnd
    case left
    case leftStart
    case leftEnd
    case right
    case rightStart
    case rightEnd

    public func split() -> (Side, Align) {
        switch self {
        case .top: (.top, .center)
        case .topStart: (.top, .start)
        case .topEnd: (.top, .end)
        case .bottom: (.bottom, .center)
        case .bottomStart: (.bottom, .start)
        case .bottomEnd: (.bottom, .end)
        case .left: (.left, .center)
        case .leftStart: (.left, .start)
        case .leftEnd: (.left, .end)
        case .right: (.right, .center)
        case .rightStart: (.right, .start)
        case .rightEnd: (.right, .end)
        }
    }

    public static func from(side: Side, align: Align) -> Placement {
        switch (side, align) {
        case (.top, .center): .top
        case (.top, .start): .topStart
        case (.top, .end): .topEnd
        case (.bottom, .center): .bottom
        case (.bottom, .start): .bottomStart
        case (.bottom, .end): .bottomEnd
        case (.left, .center): .left
        case (.left, .start): .leftStart
        case (.left, .end): .leftEnd
        case (.right, .center): .right
        case (.right, .start): .rightStart
        case (.right, .end): .rightEnd
        }
    }

    /// Reconstructs a `Placement` from its `Side` and `Align` (`Placement::from_parts`, `1dcbb2c30`).
    public static func fromParts(_ side: Side, _ align: Align) -> Placement {
        from(side: side, align: align)
    }

    /// Returns this placement flipped to the opposite side while preserving alignment
    /// (`Placement::opposite_side`, `1dcbb2c30`).
    public func oppositeSide() -> Placement {
        let (side, align) = split()
        let opp: Side = switch side {
        case .top: .bottom
        case .bottom: .top
        case .left: .right
        case .right: .left
        }
        return .fromParts(opp, align)
    }
}

/// Sanitize a non-negative finite float (matching `tokens::metrics::non_neg`).
@inline(__always)
internal func overlayNonNeg(_ v: Float) -> Float {
    (v.isFinite && v > 0.0) ? v : 0.0
}

/// Building blocks for anchored surfaces (`rune_kit::popover` & `rune_kit::overlay`).
public enum PopoverAnchor {
    public static let viewportMargin: Float = 8.0

    /// Origin factor inside the overlay element for directional reveal scaling.
    public static func anchorOrigin(side: Side, align: Align) -> Vec2 {
        let along: Float = switch align {
        case .start: 0.0
        case .center: 0.5
        case .end: 1.0
        }
        return switch side {
        case .top: Vec2(along, 1.0)
        case .bottom: Vec2(along, 0.0)
        case .left: Vec2(1.0, along)
        case .right: Vec2(0.0, along)
        }
    }

    /// Computes `[x0, y0, x1, y1]` for a surface of `size` `(width, height)` next to `trigger`
    /// `[x0, y0, x1, y1]` inside `window` `(width, height)` with `gap` points separation.
    /// Flips to the opposite side or alignment when outside `[8, window - 8]` and clamps inside.
    public static func anchorRect(
        trigger: [Float],
        size: (Float, Float),
        placement: Placement,
        gap: Float,
        window: (Float, Float)
    ) -> [Float] {
        guard trigger.count >= 4 else { return [0, 0, size.0, size.1] }
        let (side, align) = placement.split()
        return Rune.anchorRect(
            trigger,
            size: size,
            side: side.runeSide,
            align: align.runeAlign,
            gap: gap,
            window: window
        )
    }

    /// Anchors `content` with `El.anchoredFit` on all four sides so overflowing dropdowns and
    /// side-placed submenus shrink and scroll inside the window (`popover::fit`).
    internal static func fit<State>(
        _ content: El<State>,
        anchor: String,
        side: Side,
        align: Align,
        gap: Float
    ) -> El<State> {
        content.anchoredFit(anchor, side: side.runeSide, align: align.runeAlign, gap: gap)
    }

    /// Positions `content` next to `anchor` via `El.anchoredFit` and applies the overlay
    /// scale-and-fade entrance from the trigger side (`overlay::anchor_at`).
    internal static func anchorAt<State>(
        motion: Spring,
        content: El<State>,
        anchor: String,
        side: Side,
        align: Align,
        gap: Float
    ) -> El<State> {
        fit(content, anchor: anchor, side: side, align: align, gap: gap)
            .transition(Transition.scale(0.96, anchor: anchorOrigin(side: side, align: align)))
            .tokenMotion(motion)
    }

    /// Convenience wrapper around `anchorAt` taking a `Placement` (`overlay::anchor_with`).
    internal static func anchorWith<State>(
        motion: Spring,
        content: El<State>,
        anchor: String,
        placement: Placement,
        gap: Float
    ) -> El<State> {
        let (side, align) = placement.split()
        return anchorAt(motion: motion, content: content, anchor: anchor, side: side, align: align, gap: gap)
    }

    /// Surface chrome for popovers, menus, and selects (`popover::raised`).
    public static func raised<State>(_ k: Kit, _ element: El<State>, radius: Float? = nil) -> El<State> {
        raisedWith(k, element, radius: radius ?? k.radius.md, backdropBlur: nil, surfaceFill: nil)
    }

    /// Surface chrome with optional per-instance `backdropBlur` and `surfaceFill` overrides
    /// (`popover::raised_with`).
    public static func raisedWith<State>(
        _ k: Kit,
        _ element: El<State>,
        radius: Float,
        backdropBlur: Float?,
        surfaceFill: Color?
    ) -> El<State> {
        let (width, border) = k.resolvePopupBorder()
        let elev = k.elevation.md.isEmpty ? k.elevation.floating : k.elevation.md
        let surfaced = k.applyPopupSurface(
            element.rounded(radius),
            baseFill: k.c.surfaceRaised,
            overrideSigma: backdropBlur,
            overrideFill: surfaceFill
        )
        let framed = width > 0 && border.a > 0 ? surfaced.border(width, border) : surfaced
        return k.elevate(framed, elev)
            .onPointerDown { _, _, _ in }
    }

    /// A scroll viewport for long popup lists that shrinks cleanly with its surface, fading edges
    /// by 16pt (`popover::fit_scroll`).
    public static func fitScroll<State>(_ rows: El<State>, key: String = "scroll") -> El<State> {
        let fade: Float = 16.0
        return col()
            .key(key)
            .wFull()
            .shrink(1.0)
            .minH(0.0)
            .scrollY()
            .scrollEdgeFade(fade)
            .scrollMargin(fade)
            .child(rows)
    }

    /// Scrollbar area key matching `popover::scroll_area_key`.
    internal static func scrollAreaKey(_ key: String) -> String {
        "\(key)-scroll-area"
    }

    /// Wraps `fitScroll(rows)` with a RuneKit overlay scrollbar (`popover::fit_scroll_bar`).
    internal static func fitScrollBar<State>(_ k: Kit, key: String, _ rows: El<State>) -> El<State> {
        fitScroll(rows)
            .popupScrollBar(k, area: scrollAreaKey(key))
            .wFull()
            .shrink(1.0)
            .minH(0.0)
    }

    /// Mounts a full-window transparent press scrim that dismisses an open overlay on primary
    /// or secondary press (`overlay::scrim`).
    public static func scrim<State>(key: String, onClose: @escaping (inout State) -> Void) -> El<State> {
        scrimTx(key: key) { s, _ in onClose(&s) }
    }

    /// `scrim` whose close callback receives the change's `Tx` (`overlay::scrim_tx`).
    public static func scrimTx<State>(
        key: String,
        onClose: @escaping (inout State, inout Tx) -> Void
    ) -> El<State> {
        el()
            .key(key)
            .role(.presentation)
            .a11yHidden()
            .absolute(x: 0.0, y: 0.0)
            .wFull()
            .hFull()
            .onClick { s, tx in onClose(&s, &tx) }
            .onSecondaryClick { s, _, tx in onClose(&s, &tx) }
            .focusable(false)
    }

    /// Dismiss closure paired with a scrim and modal wrapper (`overlay::dismissal`).
    internal static func dismissal<State>(
        key: String,
        close: @escaping (inout State) -> Void
    ) -> (scrim: El<State>, modal: (El<State>) -> El<State>) {
        dismissalTx(key: key) { s, _ in close(&s) }
    }

    /// `dismissal` whose close callback receives `Tx` (`overlay::dismissal_tx`).
    internal static func dismissalTx<State>(
        key: String,
        close: @escaping (inout State, inout Tx) -> Void
    ) -> (scrim: El<State>, modal: (El<State>) -> El<State>) {
        let scrimEl = scrimTx(key: key, onClose: close)
        let modalWrap: (El<State>) -> El<State> = { el in
            el.modalTx(clickOutside: true, dismiss: close)
        }
        return (scrimEl, modalWrap)
    }

    /// Mounts a modal dismissal's scrim, applies its modal trap (and optional `modalWheelOutside` /
    /// `modalSecondaryRepost`) directly to `surface`, and pushes the anchored surface into `layer`
    /// (`overlay::push_anchored_modal`).
    internal static func pushAnchoredModal<State>(
        _ k: Kit,
        layer: inout [El<State>],
        dismiss: (scrim: El<State>, modal: (El<State>) -> El<State>)?,
        surface: El<State>,
        anchor: String,
        placement: Placement,
        gutter: Float,
        wheelOutside: Bool = false,
        secondaryRepost: Bool? = nil,
        window: Vec2? = nil,
        z: Int = 60
    ) {
        var mountedSurface = surface
        if let (scrimEl, modalWrap) = dismiss {
            layer.append(scrimEl.z(z))
            mountedSurface = modalWrap(mountedSurface)
            if let repost = secondaryRepost {
                mountedSurface = mountedSurface.modalSecondaryRepost(repost)
            }
            if wheelOutside {
                mountedSurface = mountedSurface.modalWheelOutside(true)
            }
        }
        layer.append(
            anchored(
                k,
                mountedSurface,
                anchor: anchor,
                placement: placement,
                gap: gutter,
                window: window
            ).z(z + 1)
        )
    }

    /// Pushes an optional outside-press scrim and a raised surface anchored with `anchorAt`
    /// (`overlay::push_raised_anchored`).
    internal static func pushRaisedAnchored<State>(
        _ k: Kit,
        layer: inout [El<State>],
        dismiss: El<State>?,
        content: El<State>,
        anchor: String,
        side: Side,
        align: Align,
        gutter: Float,
        backdrop: (blur: Float?, fill: Color?) = (nil, nil),
        instant: Bool = false,
        z: Int = 60
    ) {
        if let dismiss {
            layer.append(dismiss.z(z))
        }
        var surface = raisedWith(k, content, radius: k.radius.md, backdropBlur: backdrop.blur, surfaceFill: backdrop.fill)
        if instant {
            surface = surface.instantChanges()
        }
        layer.append(
            anchorAt(motion: k.motion.overlay, content: surface, anchor: anchor, side: side, align: align, gap: gutter)
                .z(z + 1)
        )
    }

    /// Wraps an overlay's optional scrim and surface inside a single `.modal(true)` container.
    /// Kept for backward compatibility with legacy callers.
    public static func modalOverlay<State>(
        key: String,
        z: Int = 60,
        scrim: El<State>?,
        content: El<State>
    ) -> El<State> {
        let fade = Transition.asymmetric(insertion: .identity, removal: .opacity)
            .springs(SpringPair(enter: MotionTokens.INSTANT, exit: Spring(duration: 0.25, bounce: 0.0)))
        var wrapper: El<State> = el()
            .key("\(key)-modal")
            .absolute(x: 0.0, y: 0.0)
            .wFull()
            .hFull()
            .z(z)
            .modal(true)
            .transition(fade)
        if let scrim {
            wrapper = wrapper.child(scrim.z(z))
        }
        wrapper = wrapper.child(content.z(z + 1))
        return wrapper
    }

    /// Mounts an anchored overlay surface into the window layer (`popover::anchored`).
    /// Uses `El.anchoredFit` on all four sides so overflowing menus and submenus shrink and scroll.
    public static func anchored<State>(
        _ k: Kit,
        _ content: El<State>,
        anchor anchorKey: String,
        placement: Placement,
        gap: Float = 4.0,
        at point: (x: Float, y: Float)? = nil,
        window: Vec2? = nil,
        estimatedSize: (Float, Float) = (260.0, 200.0),
        instant: Bool = true,
        animateLayout: Bool = true
    ) -> El<State> {
        let fade = Transition.asymmetric(insertion: .identity, removal: .opacity)
            .springs(SpringPair(enter: MotionTokens.INSTANT, exit: Spring(duration: 0.25, bounce: 0.0)))
        var styled = content
            .transition(fade)
            .motionIntent(.cut)
            .z(60)
        if animateLayout {
            styled = styled.tokenMotion(k.motion.overlay)
        }
        if instant {
            styled = styled.instantChanges()
        }
        if let point {
            let win = window ?? Vec2(800, 600)
            let rect = anchorRect(
                trigger: [point.x, point.y, point.x, point.y],
                size: estimatedSize,
                placement: placement,
                gap: gap,
                window: (win.x, win.y)
            )
            return styled.absolute(x: rect[0], y: rect[1])
        }
        let (side, align) = placement.split()
        return fit(styled, anchor: anchorKey, side: side, align: align, gap: gap)
    }
}

/// Top-level `scrim` helper matching `rune_kit::scrim`.
public func scrim<State>(_ key: String, onClose: @escaping (inout State) -> Void) -> El<State> {
    PopoverAnchor.scrim(key: key, onClose: onClose)
}

/// Top-level `scrim_tx` helper matching `rune_kit::scrim_tx`.
public func scrimTx<State>(_ key: String, onClose: @escaping (inout State, inout Tx) -> Void) -> El<State> {
    PopoverAnchor.scrimTx(key: key, onClose: onClose)
}

/// Mounts the primary body and any floating overlay `layer` items at the root (`rune_kit::root`).
public func root<State>(_ body: El<State>, _ layer: [El<State>]) -> El<State> {
    let ordered = layer.enumerated().sorted { a, b in
        if a.element.zIndex != b.element.zIndex {
            return a.element.zIndex < b.element.zIndex
        }
        return a.offset < b.offset
    }.map(\.element)
    return Kit.root(body, overlays: ordered)
}

extension Kit {
    /// Mounts the primary body and any floating overlay `layer` items at the root (`rune_kit::root`).
    public func root<State>(_ body: El<State>, _ layer: [El<State>]) -> El<State> {
        RuneKit.root(body, layer)
    }
}

/// Anchored popover surface (`rune_kit::overlay::Popover`).
public struct Popover<State> {
    private enum AnchorTarget {
        case trigger
        case key(String)
        case point(Vec2)
    }
    private let key: String
    private var anchor = AnchorTarget.trigger
    private var triggerEl: El<State>?
    private var titleText: String?
    private var labelText: String?
    private var descriptionText: String?
    private var body: [El<State>] = []
    private var isOpen: Bool = false
    private var boundaryKey = ""
    private var placementValue: Placement = .bottom
    private var gutterValue: Float = 4.0
    private var paddingValue: Float = 12.0
    private var widthOverride: Float?
    private var minimumWidth: Float?
    private var maximumWidth: Float?
    private var showArrow = false
    private var arrowSize = defaultPopoverArrowSize
    private var passThrough = false
    private var backdropBlurSigma: Float?
    private var surfaceFillColor: Color?
    private var modalWheelOutsideEnabled: Bool = false
    private var shouldAnimateContent: Bool = false
    private var closeHandler: ((inout State, inout Tx) -> Void)?

    public init(_ key: String) {
        self.key = key
    }

    public func trigger(_ el: El<State>) -> Popover<State> {
        var copy = self
        copy.triggerEl = el
        return copy
    }

    /// Attach the overlay to an external element. An empty key restores the trigger.
    public func anchorKey(_ key: String) -> Self {
        var copy = self
        copy.anchor = key.isEmpty ? .trigger : .key(key)
        return copy
    }

    /// Attach the overlay to a point in logical window coordinates.
    public func at(_ x: Float, _ y: Float) -> Self {
        var copy = self
        copy.anchor = .point(Vec2(x.isFinite ? x : 0, y.isFinite ? y : 0))
        return copy
    }

    public func arrow(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.showArrow = enabled
        return copy
    }

    public func arrowSize(_ size: Float) -> Self {
        var copy = self
        copy.arrowSize = overlayNonNeg(size)
        return copy
    }

    public func minWidth(_ width: Float) -> Self {
        var copy = self
        copy.minimumWidth = overlayNonNeg(width)
        return copy
    }

    public func maxWidth(_ width: Float) -> Self {
        var copy = self
        copy.maximumWidth = overlayNonNeg(width)
        return copy
    }

    /// Observe outside presses while leaving the hit target underneath interactive.
    public func nonBlockingDismiss(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.passThrough = enabled
        return copy
    }

    public func padding(_ p: Float) -> Popover<State> {
        var copy = self
        copy.paddingValue = p
        return copy
    }

    public func title(_ t: String) -> Popover<State> {
        var copy = self
        copy.titleText = t
        return copy
    }

    public func label(_ l: String) -> Popover<State> {
        var copy = self
        copy.labelText = l
        return copy
    }

    public func description(_ d: String) -> Popover<State> {
        var copy = self
        copy.descriptionText = d
        return copy
    }

    public func child(_ c: El<State>) -> Popover<State> {
        var copy = self
        copy.body.append(c)
        return copy
    }

    public func open(_ o: Bool) -> Popover<State> {
        var copy = self
        copy.isOpen = o
        return copy
    }

    public func placement(_ p: Placement) -> Popover<State> {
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

    public func gutter(_ g: Float) -> Popover<State> {
        var copy = self
        copy.gutterValue = g
        return copy
    }

    /// Blurs what the window draws behind the popover surface (`Popover::backdrop_blur`).
    public func backdropBlur(_ sigma: Float) -> Popover<State> {
        var copy = self
        copy.backdropBlurSigma = overlayNonNeg(sigma)
        return copy
    }

    /// Replaces the popover's surface fill color (`Popover::surface_fill`).
    public func surfaceFill(_ fill: Color) -> Popover<State> {
        var copy = self
        copy.surfaceFillColor = fill
        return copy
    }

    /// Fixes the surface width in points in place of the default `PopoverMetrics` clamp (`Popover::width`).
    public func width(_ w: Float) -> Popover<State> {
        var copy = self
        copy.widthOverride = overlayNonNeg(w)
        return copy
    }

    public func animate(_ on: Bool = true) -> Popover<State> {
        var copy = self
        copy.shouldAnimateContent = on
        return copy
    }

    public func onClose(_ f: @escaping (inout State) -> Void) -> Popover<State> {
        var copy = self
        copy.closeHandler = { s, _ in
            f(&s)
        }
        return copy
    }

    public func onCloseTx(_ f: @escaping (inout State, inout Tx) -> Void) -> Popover<State> {
        var copy = self
        copy.closeHandler = f
        return copy
    }

    /// Dismisses the popover on a non-momentum wheel event outside its surface and forwards that
    /// wheel to what lies beneath (`Popover::modal_wheel_outside`, `#2921`).
    public func modalWheelOutside(_ enabled: Bool) -> Popover<State> {
        var copy = self
        copy.modalWheelOutsideEnabled = enabled
        return copy
    }

    public func buildTrigger(_ kit: Kit) -> El<State> {
        anchorTrigger(triggerKey(key), triggerEl?.expanded(isOpen))
    }

    public func buildOverlay(_ kit: Kit, _ layer: inout [El<State>]) {
        buildOverlay(kit: kit, layer: &layer)
    }

    public func buildOverlay(kit k: Kit, layer: inout [El<State>], cx: Cx<State>? = nil) {
        guard isOpen else { return }
        let panelKey = contentKey(key)
        let anchorKey: String
        let returnKey: String
        switch anchor {
        case .trigger:
            anchorKey = triggerKey(key)
            returnKey = triggerEl?.keyId ?? anchorKey
        case .key(let external):
            anchorKey = external
            returnKey = external
        case .point(let point):
            anchorKey = "\(key)-point"
            returnKey = triggerEl?.keyId ?? triggerKey(key)
            layer.append(el().key(anchorKey).absolute(x: point.x, y: point.y)
                .size(0, 0).unmirrored().a11yHidden())
        }
        let activeArrow = showArrow && arrowSize > 0
        var (resolvedSide, resolvedAlign) = placementValue.split()
        if activeArrow, let placement = Rune.anchorPlacement(panelKey) {
            resolvedSide = Side(rawValue: placement.0.rawValue) ?? resolvedSide
            resolvedAlign = Align(rawValue: placement.1.rawValue) ?? resolvedAlign
        }
        let c = k.c
        let strong = c.textStrong.a > 0 ? c.textStrong : c.textBase
        let descColor = c.stdText.a > 0 ? c.stdText : c.textMuted
        let pm = k.popoverMetrics()

        var content: El<State> = col()
            .key(panelKey)
            .role(.dialog)
            .focusReturn(returnKey)
        if let fixedW = widthOverride {
            content = content.w(fixedW)
        } else {
            let lower = minimumWidth ?? min(pm.minWidth, maximumWidth ?? pm.minWidth)
            let upper = max(lower, maximumWidth ?? pm.maxWidth)
            content = content.minW(lower).maxW(upper)
        }
        content = content.child(dialogFocusShield())
        if passThrough, let close = closeHandler {
            let observer: El<State> = el().key("dismiss-observer")
                .pin(top: 0, right: 0, bottom: 0, left: 0).a11yHidden()
                .onAnyPress { state, _, point, tx in
                    if point.x < 0 || point.y < 0 || point.x > point.w || point.y > point.h {
                        close(&state, &tx)
                    }
                }
            content = content.child(observer)
        }

        if let name = (titleText ?? labelText).flatMap(kitNonblank) {
            content = content.label(name)
        }
        if let desc = descriptionText {
            content = content.description(desc)
        }

        if let title = titleText {
            let closeBtn: El<State> = k.iconButton(
                key: "\(key)-close",
                svg: k.glyph.close,
                label: RuneLabels.shared.label(for: .close),
                size: .regular,
                variant: .ghost
            ) { s, tx in
                closeHandler?(&s, &tx)
                tx.focus(returnKey, focusVisible: tx.byKeys || tx.isFocusVisible)
            }.key("close")
            content = content.child(
                row()
                    .key("header")
                    .p(12.0)
                    .pb(0.0)
                    .gap(8.0)
                    .itemsCenter()
                    .justifyBetween()
                    .child(text(title).key("title").font(k.ty.bodyMedium).color(strong).truncate().a11yHidden())
                    .child(closeBtn)
            )
        }

        if let desc = descriptionText {
            let maxDescW = max(0, (widthOverride ?? max(minimumWidth ?? 0, maximumWidth ?? pm.maxWidth)) - 24)
            content = content.child(
                row()
                    .key("description")
                    .px(12.0)
                    .child(text(desc).font(k.ty.textSmall).color(descColor).wrapText().shrink().maxW(maxDescW).a11yHidden())
            )
        }

        var bodyCol: El<State> = col().key("body").p(paddingValue).shrink().minH(0.0)
        for childEl in body {
            bodyCol = bodyCol.child(childEl)
        }
        content = content.child(bodyCol)
        if activeArrow {
            let (width, border) = k.resolvePopupBorder()
            let arrow = PopoverArrow(
                side: resolvedSide, align: resolvedAlign, size: arrowSize, radius: k.radius.md,
                fill: k.resolvePopupFill(baseFill: k.c.surfaceRaised, override: surfaceFillColor),
                border: border, borderWidth: width
            )
            if let tip: El<State> = arrow.build(anchor: anchorKey, panel: panelKey) {
                content = content.child(tip)
            }
        }
        if shouldAnimateContent {
            content = content.animate(k.motion.overlay)
        } else {
            content = content.instantChanges()
        }

        if let close = closeHandler {
            if !passThrough {
                var backdrop: El<State> = PopoverAnchor.scrimTx(key: scrimKey(key)) { state, tx in
                    close(&state, &tx)
                    tx.focus(returnKey, focusVisible: tx.byKeys || tx.isFocusVisible)
                }
                backdrop = backdrop.anchoredBackdrop(anchorKey)
                if modalWheelOutsideEnabled {
                    backdrop = backdrop.wheelDismissBelow().onWheel { state, event, tx in
                        guard !event.momentum && (event.dx != 0 || event.dy != 0) else { return true }
                        close(&state, &tx)
                        return false
                    }
                }
                layer.append(backdrop.z(60))
            }
            if k.popoverEscape { content = content.onEscape(close) }
        }

        var surface = PopoverAnchor.raisedWith(k, content, radius: k.radius.md,
                                               backdropBlur: backdropBlurSigma, surfaceFill: surfaceFillColor)
        if !shouldAnimateContent { surface = surface.instantChanges() }
        let origin = PopoverAnchor.anchorOrigin(side: resolvedSide, align: resolvedAlign)
        surface = surface.transition(.scale(0.96, anchor: origin)).tokenMotion(k.motion.overlay)
        let floating = FloatingPlacement(placementValue).gap(gutterValue + (activeArrow ? arrowSize : 0)).boundary(boundaryKey)
        layer.append(floating.apply(surface, anchorKey: anchorKey).z(61))
    }

    public func build(_ kit: Kit, _ layer: inout [El<State>]) -> El<State> {
        build(kit: kit, layer: &layer)
    }

    public func build(kit k: Kit, layer: inout [El<State>], cx: Cx<State>? = nil) -> El<State> {
        let trigger = buildTrigger(k)
        buildOverlay(kit: k, layer: &layer, cx: cx)
        return trigger
    }
}
