import Rune

/// Shared modal shell for image and content previews. The close button
/// receives keyboard focus first, even when the body is interactive.
func previewRoot<State>(_ label: String?, _ returnKey: String?, auto: Bool = false) -> El<State> {
    var root: El<State> = el().key(ImageZoomKeys.preview).role(.dialog).label(label ?? "Preview")
        .wFull().hFull().focusable(true).noFocusRing()
    if auto {
        root = root.grow(1).minW(0).minH(0).clipSoft(0)
    } else {
        root = root.absolute(x: 0, y: 0)
    }
    if let returnKey { root = root.focusReturn(returnKey) }
    return root
}

/// The optional zoom controls for a preview containing arbitrary application content.
internal struct PreviewZoomControls<State> {
    let level: String
    let out: (inout State, inout Tx) -> Void
    let fit: (inout State, inout Tx) -> Void
    let into: (inout State, inout Tx) -> Void

    func handle(_ key: KeyEvent, state: inout State, tx: inout Tx) -> Bool {
        guard !key.mods.alt else { return false }
        let command: String
        switch key.key {
        case .command(let character) where key.mods.primaryAlone: command = String(character)
        case .text(let text) where key.mods.cmd || key.mods.ctrl: command = text
        default: return false
        }
        switch command {
        case "=", "+": into(&state, &tx)
        case "-", "_": out(&state, &tx)
        case "0": fit(&state, &tx)
        default: return false
        }
        return true
    }
}

/// Shared by image previews and custom-content frames. Equal flex slots keep
/// the controls centered even when only one accessory is present.
internal struct PreviewControls<State> {
    var icons: (minus: SVGIcon, plus: SVGIcon)?
    var zoomLabels: (out: String, fit: String, into: String)?
    var closeLabel: String?
    var transition: Transition?
    var leading: El<State>?
    var trailing: El<State>?
    var barFill: Color?

    static var padding: Float { 12 }

    static func band(_ k: Kit) -> Float {
        44 + max(k.textSize(24) - 24, k.iconSlot(.regular, 0))
    }

    func build(
        _ k: Kit, zoom: PreviewZoomControls<State>?,
        close: ((inout State, inout Tx) -> Void)?
    ) -> El<State> {
        var bar: El<State> = row()
            .key(ImageZoomKeys.controls)
            .gap(2).p(2).itemsCenter().rounded(k.imageZoomMetrics().barRadius)
            .bg(barFill ?? k.imageZoomMetrics().previewBarFill ?? k.c.layer01)
            .noWindowDrag()
            .onPointerDown { _, _, tx in tx.liveOnly() }
        if let transition { bar = bar.transition(transition) }
        bar = k.elevate(bar, k.elevation.floating)
        if let zoom {
            let labels = zoomLabels ?? (
                out: RuneLabels.shared.label(for: .zoomOut),
                fit: RuneLabels.shared.label(for: .zoomToFit),
                into: RuneLabels.shared.label(for: .zoomIn)
            )
            let glyphs = icons ?? Preview<State>.defaultIcons(k)
            let tnum = k.ty.ui.features("'tnum' 1")
            let level = zoom.level
            let fit = Button<State>(key: ImageZoomKeys.zoomLevel, labels.fit)
                .variant(.ghostMuted).size(.small).help(labels.fit)
                .labelWith { _, ink in text(level).font(tnum).color(ink) }
                .onPress(zoom.fit)
                .build(k)
                .minW(k.textSize(68))
            let minus = IconButton<State>(key: ImageZoomKeys.zoomOut, svg: glyphs.minus)
                .variant(.ghost).label(labels.out).onPress(zoom.out).build(k)
            let plus = IconButton<State>(key: ImageZoomKeys.zoomIn, svg: glyphs.plus)
                .variant(.ghost).label(labels.into).onPress(zoom.into).build(k)
            bar = bar.child(minus).child(fit).child(plus)
                .child(el().key(ImageZoomKeys.divider).size(1, k.textSize(16)).mx(2).bg(k.c.borderBase))
        }
        let dismiss = IconButton<State>(key: ImageZoomKeys.close, svg: k.glyph.close)
            .variant(.ghost)
            .label(closeLabel ?? RuneLabels.shared.label(for: .close))
            .onPress { state, tx in close?(&state, &tx) }
            .build(k).autofocus(true)
        bar = bar.child(dismiss)

        let strip: El<State> = row().pin(right: 0, bottom: Self.padding, left: 0)
        guard leading != nil || trailing != nil else { return strip.justifyCenter().child(bar) }

        func flank(_ accessory: El<State>?, key: String, leading: Bool) -> El<State> {
            let slot: El<State> = row().key(key).grow(1).minW(0).itemsCenter()
            let aligned = leading ? slot.justifyEnd() : slot.justifyStart()
            guard var accessory else { return aligned }
            if let transition { accessory = accessory.transition(transition) }
            // Only the accessory consumes a press. Empty space to either side
            // belongs to the backdrop, including gaps between the three slots.
            return aligned.child(el().noWindowDrag().onPointerDown { _, _, tx in tx.liveOnly() }.child(accessory))
        }
        return strip.itemsCenter().gap(8)
            .child(flank(leading, key: ImageZoomKeys.leading, leading: true))
            .child(bar)
            .child(flank(trailing, key: ImageZoomKeys.trailing, leading: false))
    }
}

/// A modal preview with app-owned content and optional zoom actions. The
/// content can handle its own input and use percentage sizes within the body.
public struct PreviewFrame<State> {
    private let content: El<State>
    private var dialogLabel: String?
    private var returnKey: String?
    public func label(_ text: String) -> Self { var c = self; c.dialogLabel = kitNonblank(text); return c }
    public func focusReturn(_ key: String) -> Self { var c = self; c.returnKey = kitNonblank(key); return c }

    private var controls = PreviewControls<State>()
    private var zoomControls: PreviewZoomControls<State>?
    private var closeHandler: ((inout State, inout Tx) -> Void)?
    private var keyHandler: ((inout State, KeyEvent, inout Tx) -> Bool)?

    public init(_ content: El<State>) { self.content = content }
    public init(content: El<State>) { self.init(content) }

    /// Adds a level readout and the corresponding fit, minus and plus actions.
    public func zoom(
        _ level: String, onZoomOut: @escaping (inout State, inout Tx) -> Void,
        onFit: @escaping (inout State, inout Tx) -> Void,
        onZoomIn: @escaping (inout State, inout Tx) -> Void
    ) -> Self {
        var copy = self
        copy.zoomControls = PreviewZoomControls(level: level, out: onZoomOut, fit: onFit, into: onZoomIn)
        return copy
    }

    public func controlsTransition(_ transition: Transition) -> Self {
        var copy = self
        copy.controls.transition = transition
        return copy
    }

    public func leading(_ accessory: El<State>) -> Self {
        var copy = self
        copy.controls.leading = accessory
        return copy
    }

    public func trailing(_ accessory: El<State>) -> Self {
        var copy = self
        copy.controls.trailing = accessory
        return copy
    }

    public func barFill(_ color: Color) -> Self {
        var copy = self
        copy.controls.barFill = color
        return copy
    }

    public func onClose(_ f: @escaping (inout State, inout Tx) -> Void) -> Self {
        var copy = self
        copy.closeHandler = f
        return copy
    }

    /// Runs before the frame handles Escape or a zoom shortcut.
    public func onKey(_ f: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> Self {
        var copy = self
        copy.keyHandler = f
        return copy
    }

    public func icons(minus: SVGIcon, plus: SVGIcon) -> Self {
        var copy = self
        copy.controls.icons = (minus, plus)
        return copy
    }

    public func labels(zoomOut: String, fit: String, zoomIn: String, close: String) -> Self {
        var copy = self
        copy.controls.zoomLabels = (zoomOut, fit, zoomIn)
        copy.controls.closeLabel = close
        return copy
    }

    public func closeLabel(_ label: String) -> Self {
        var copy = self
        copy.controls.closeLabel = label
        return copy
    }

    public func build(_ k: Kit) -> El<State> {
        let close = closeHandler, first = keyHandler, zoom = zoomControls
        let band = PreviewControls<State>.band(k), pad = PreviewControls<State>.padding
        let backdrop: El<State> = el().key(ImageZoomKeys.backdrop)
            .absolute(x: 0, y: 0).wFull().hFull()
            .onBackgroundPressTx { state, tx in
                tx.focus(ImageZoomKeys.preview, focusVisible: false)
                close?(&state, &tx)
            }
        let body: El<State> = col().key(ImageZoomKeys.body)
            .pin(top: band, right: pad, bottom: band, left: pad).center()
            .child(content.noWindowDrag())
        return previewRoot(dialogLabel, returnKey)
            .modalTx(clickOutside: true) { state, tx in close?(&state, &tx) }
            .onWheel { _, _, _ in true }
            .onKey { state, key, tx in
                if first?(&state, key, &tx) == true { return true }
                if key.key == .escape {
                    close?(&state, &tx)
                    return true
                }
                return zoom?.handle(key, state: &state, tx: &tx) ?? false
            }
            .child(backdrop)
            .child(body)
            .child(controls.build(k, zoom: zoom, close: close))
    }
}
