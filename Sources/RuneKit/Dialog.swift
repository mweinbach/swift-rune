import Rune

public extension KitIcons {
    /// Two strokes at the bottom trailing corner. Mirror the icon for RTL panels.
    static let resizeGrip = SVGIcon(
        viewBox: 16, paths: ["M5.5 13L13 5.5", "M9.5 13L13 9.5"], strokeWidth: 1.25,
        body: #"<path d="M5.5 13L13 5.5" stroke="currentColor" stroke-width="1.25" stroke-linecap="round"/><path d="M9.5 13L13 9.5" stroke="currentColor" stroke-width="1.25" stroke-linecap="round"/>"#
    )
}

private final class DialogDrag: KitGestureSlot {
    var dragging = false
}

private func dialogOffset(_ offset: Vec2) -> Vec2 {
    Vec2(offset.x.isFinite ? offset.x : 0, offset.y.isFinite ? offset.y : 0)
}

private func dialogSize(_ size: Vec2, fallback: Vec2) -> Vec2 {
    Vec2(size.x.isFinite ? max(0, size.x) : fallback.x,
         size.y.isFinite ? max(0, size.y) : fallback.y)
}

/// A centered dialog with optional chrome, footer and scrollable body.
/// Modals trap focus and block the background. A nonmodal dialog keeps
/// the surrounding controls interactive and participates in Escape routing.
public struct Dialog<State> {
    private let key: String
    private let title: String
    private var description: String?
    private var body: [El<State>] = []
    private var isOpen = false
    private var modal = true
    private var outside = true
    private var width: Float = 480
    private var height: Float? = 368
    private var margin: Float = 16
    private var padded = false
    private var scrollable = false
    private var header = true
    private var headerActions: [El<State>] = []
    private var closeLabel: String?
    private var closeDisabled = false
    private var closeButton = true
    private var closeVariant = IconButtonVariant.ghost
    private var closeHandler: TxHandler?
    private var footer: El<State>?
    private var footerFill: Color?
    private var preserveFocus = true
    private var move: (offset: Vec2, action: (inout State, Vec2) -> Void)?
    private var resize: (size: Vec2, action: (inout State, Vec2) -> Vec2)?

    public init(_ key: String, _ title: String) {
        self.key = key
        self.title = title
    }

    private func with(_ update: (inout Self) -> Void) -> Self {
        var copy = self
        update(&copy)
        return copy
    }

    public func open(_ enabled: Bool = true) -> Self { with { $0.isOpen = enabled } }
    public func modal(_ enabled: Bool = true) -> Self { with { $0.modal = enabled } }
    public func description(_ detail: String) -> Self { with { $0.description = detail } }
    public func child(_ item: El<State>) -> Self { with { $0.body.append(item) } }
    public func width(_ width: Float) -> Self { with { $0.width = width } }
    public func height(_ height: Float) -> Self { with { if height.isFinite { $0.height = max(0, height) } } }
    public func fit() -> Self { with { $0.height = nil } }
    public func layerMargin(_ margin: Float) -> Self { with { if margin.isFinite { $0.margin = margin > 0 ? margin : 0 } } }
    public func bodyPadded(_ enabled: Bool = true) -> Self { with { $0.padded = enabled } }
    public func bodyScrollable(_ enabled: Bool = true) -> Self { with { $0.scrollable = enabled } }
    public func header(_ shown: Bool) -> Self { with { $0.header = shown } }
    /// Appends a control to the trailing edge of the header, before the close button.
    public func headerAction(_ action: El<State>) -> Self { with { $0.headerActions.append(action) } }
    /// Preserves action order across single and multiple additions. A hidden header omits all its controls.
    public func headerActions(_ actions: some Sequence<El<State>>) -> Self {
        with { $0.headerActions.append(contentsOf: actions) }
    }
    public func clickOutside(_ enabled: Bool) -> Self { with { $0.outside = enabled } }
    public func closeLabel(_ label: String) -> Self { with { $0.closeLabel = kitNonblank(label) } }
    public func closeDisabled(_ disabled: Bool = true) -> Self { with { $0.closeDisabled = disabled } }
    public func closeButton(_ shown: Bool) -> Self { with { $0.closeButton = shown } }
    public func closeVariant(_ variant: IconButtonVariant) -> Self { with { $0.closeVariant = variant } }
    public func footer(_ content: El<State>) -> Self { with { $0.footer = content } }
    public func footerFill(_ fill: Color) -> Self { with { $0.footerFill = fill } }
    public func preserveFocusOnBodyPress(_ preserve: Bool = true) -> Self { with { $0.preserveFocus = preserve } }

    /// The offset is in window coordinates relative to the centered position.
    /// Keeps the header reachable within the layer margin. The callback may
    /// impose a tighter, app-specific limit on the accepted offset.
    public func movable(_ offset: Vec2, onMove: @escaping (inout State, Vec2) -> Void) -> Self {
        with { $0.move = (dialogOffset(offset), onMove) }
    }

    /// The callback stores and returns the accepted size. On a movable dialog
    /// that size keeps the opposite corner fixed even at an app-defined limit.
    public func resizable(_ size: Vec2, onResize: @escaping (inout State, Vec2) -> Vec2) -> Self {
        with { $0.resize = (size, onResize) }
    }

    public func onClose(_ close: @escaping (inout State) -> Void) -> Self { onCloseHandler(TxHandler(close)) }
    public func onCloseTx(_ close: @escaping (inout State, inout Tx) -> Void) -> Self {
        onCloseHandler(TxHandler(close))
    }
    public func onCloseHandler(_ close: TxHandler) -> Self { with { $0.closeHandler = close } }

    public func build(kit k: Kit, layer: inout [El<State>]) {
        let drag = DialogDrag.current(key)
        if !isOpen || !header || move == nil { drag.dragging = false }
        guard isOpen else { return }

        // Use measured, untransformed bounds so dragging never feeds the
        // previous frame's translation back into the next frame's limits.
        let layerRect = move != nil ? layoutRect(dialogLayerKey(key)) : nil
        let panelRect = move != nil ? layoutRect(dialogKey(key)) : nil
        let bounds = DialogMoveBounds(layer: layerRect, panel: panelRect, margin: margin)
        let offset = move.map { bounds?.clamp($0.offset) ?? $0.offset }

        let dm = k.dialogMetrics()
        let fallback = Vec2(width.isFinite ? max(0, width) : 480, height ?? 368)
        let start = resize.map { dialogSize($0.size, fallback: fallback) }
        let fixedHeight = start?.y ?? height
        let bodyCol = makeBody(padding: dm.padding)
        var panel: El<State> = col()
        if let fixedHeight { panel = panel.h(fixedHeight) }
        if preserveFocus { panel = panel.child(dialogFocusShield()) }
        if header { panel = panel.child(makeHeader(k, dm, drag: drag, offset: offset, bounds: bounds)) }
        panel = panel.child(fixedHeight == nil ? bodyCol : bodyCol.grow(1))
        if let footer {
            var band: El<State> = row().key("footer").wFull().p(dm.padding).itemsCenter().justifyEnd()
                .borderSides(top: k.dividerThickness(), color: k.c.borderBase)
            // A painted footer can occlude the panel's shield. Keep a shield
            // above the band and below its controls to preserve blank presses.
            if preserveFocus { band = band.child(dialogFocusShield()) }
            if let footerFill { band = band.bg(footerFill).corners(0, 0, dm.radius, dm.radius) }
            panel = panel.child(band.child(footer))
        }
        if let start, let resize {
            panel = panel.child(resizeGrip(k, start, resize.action, offset: offset, layer: layerRect))
        }
        panel = panel.wFull().maxW(start?.x ?? fallback.x).shrink(1).minH(0)
            .rounded(dm.radius).bg(dm.fill ?? k.c.layer01).tokenMotion(k.motion.overlay)
        let border = dm.borderColor ?? k.c.borderBase
        if dm.borderWidth > 0 && border.a > 0 { panel = panel.border(dm.borderWidth, border) }
        panel = k.elevate(panel, k.elevation.overlay)
        if let offset { panel = panel.offset(offset.x, offset.y).offsetMotion(.instant) }
        var dialog = Headless.Dialog<State>(key).open().modal(modal).clickOutside(outside)
            .closeDisabled(closeDisabled).label(title)
            .scrim(el().bg(k.c.scrim).tokenMotion(k.motion.overlay).z(45))
            .layerBox(col().p(margin).center().z(46)).content(panel)
        if let description { dialog = dialog.description(description) }
        if let closeHandler { dialog = dialog.onCloseHandler(closeHandler) }
        dialog.build(&layer)
    }

    private func makeBody(padding: Float) -> El<State> {
        func pad(_ node: El<State>) -> El<State> {
            let paddedBody = node.px(padding).pb(padding)
            return header ? paddedBody : paddedBody.pt(padding)
        }
        let outer: El<State> = col().key("body").wFull().shrink(1).minH(0)
        if scrollable && padded {
            return outer.scroll().child(pad(col().wFull()).children(body))
        }
        let container = scrollable ? outer.scroll() : (padded ? pad(outer) : outer)
        return container.children(body)
    }

    private func makeHeader(
        _ k: Kit, _ dm: DialogMetrics, drag: DialogDrag, offset: Vec2?, bounds: DialogMoveBounds?
    ) -> El<State> {
        let titleFont: TextStyle = dm.title ?? {
            if description != nil {
                var style = k.ty.uiMedium.lh(k.textSize(20))
                style.size = k.textSize(15)
                style.letterSpacing = k.textSize(-0.13)
                return style
            }
            return k.ty.uiMedium.lh(k.textSize(16))
        }()
        var titleCol: El<State> = col().grow(1).shrink(1).gap(4)
            .child(text(title).font(titleFont).color(k.c.textBase).wrapText().wFull().a11yHidden())
        if let description {
            titleCol = titleCol.child(text(description).font(k.ty.ui.lh(k.textSize(20)))
                .color(k.c.textMuted).wrapText().wFull().a11yHidden())
        }
        var header: El<State> = row().key("header").wFull().p(dm.padding).itemsStart()
        if let move {
            if preserveFocus { header = header.preserveFocusOnPress() }
            let handle: El<State> = el().key("header-drag").role(.presentation)
                .pin(top: 0, right: 0, bottom: 0, left: 0).a11yHidden().focusable(false)
                .cursor(drag.dragging ? .grabbing : .grab)
                .onDrag { (state: inout State, event: inout Drag, tx: inout Tx) in
                    switch event.phase {
                    case .down:
                        drag.dragging = true
                        event.dataXY = offset ?? move.offset
                    case .move:
                        tx.instant()
                        let base = event.dataXY
                        let offset = Vec2(base.x + event.delta.x, base.y + event.delta.y)
                        move.action(&state, bounds?.clamp(offset) ?? dialogOffset(offset))
                    case .up:
                        drag.dragging = false
                        if event.cancelled() {
                            tx.instant()
                            move.action(&state, bounds?.clamp(event.dataXY) ?? dialogOffset(event.dataXY))
                        }
                    }
                }
            header = header.child(handle)
        }
        header = header.child(titleCol)
        var trailing: El<State>?
        if !headerActions.isEmpty {
            header = header.gap(8)
            var actions: El<State> = row().gap(4).itemsCenter()
            for action in headerActions {
                // A noninteractive or disabled control must still shield the header's drag handle.
                actions = actions.child(move == nil ? action : action.hit())
            }
            trailing = actions
        }
        if closeButton, let closeHandler {
            let label = closeLabel ?? RuneLabels.shared.label(for: .close)
            var button = IconButton<State>(key: "close", svg: k.glyph.close)
                .variant(closeVariant).controlSize(dm.closeButtonSize ?? .regular).label(label)
                .disabled(closeDisabled).build(k).key("close")
            if closeDisabled {
                if move != nil { button = button.hit() }
            } else {
                if modal { button = button.autofocus(true) }
                button = button.onPress(closeHandler)
            }
            // A scaled default table still uses the compact, optically aligned close control.
            let customButton = k.metrics.iconButton.map { table in
                let standard = IconButtonMetrics.kit(k).regular
                let icon = Float(Double(standard.icon) * Double(k.textScale()))
                let size = Float(Double(standard.size) + (Double(icon) - Double(standard.icon)))
                return abs(table.regular.size - size) > 1e-3 || abs(table.regular.icon - icon) > 1e-3
                    || abs(table.regular.radius - standard.radius) > 1e-3
            } ?? false
            if dm.closeButtonSize == nil && !customButton {
                let side = k.textSize(20)
                button = button.size(side, side)
                if let actions = trailing {
                    trailing = actions.mt(-2).mr(-2)
                } else {
                    button = button.mt(-2).mr(-2)
                }
            }
            if let actions = trailing { trailing = actions.child(button) }
            else { header = header.child(button) }
        }
        if let trailing { header = header.child(trailing) }
        return header
    }

    private func resizeGrip(
        _ k: Kit, _ size: Vec2, _ resize: @escaping (inout State, Vec2) -> Vec2,
        offset: Vec2?, layer: [Float]?
    ) -> El<State> {
        var handle: El<State> = icon(KitIcons.resizeGrip, size: 16).key("resize")
            .pin(right: 0, bottom: 0).color(k.c.iconMuted).cursor(.resizeNwse).mirrorInRtl().a11yHidden()
        if preserveFocus { handle = handle.preserveFocusOnPress() }
        let start = offset ?? .zero
        let move = move?.action
        let margin = margin
        func bounded(_ offset: Vec2, for size: Vec2) -> Vec2 {
            DialogMoveBounds(layer: layer, size: size, margin: margin)?.clamp(offset) ?? dialogOffset(offset)
        }
        return handle.onDrag { (state: inout State, event: inout Drag, tx: inout Tx) in
            switch event.phase {
            case .down:
                event.dataRect = SIMD4(size.x, size.y, start.x, start.y)
            case .move, .up:
                let rect = event.dataRect
                let origin = Vec2(rect.z, rect.w)
                let original = Vec2(rect.x, rect.y)
                if event.phase == .up {
                    if event.cancelled() {
                        tx.instant()
                        _ = resize(&state, original)
                        move?(&state, bounded(origin, for: original))
                    }
                    return
                }
                let sign: Float = event.direction == .rtl ? -1 : 1
                let scale: Float = move == nil ? 2 : 1
                let proposed = Vec2(original.x + event.delta.x * sign * scale, original.y + event.delta.y * scale)
                tx.instant()
                let accepted = resize(&state, dialogSize(proposed, fallback: original))
                if let move {
                    let result = dialogSize(accepted, fallback: original)
                    let offset = Vec2(
                        origin.x + (result.x - original.x) * sign * 0.5,
                        origin.y + (result.y - original.y) * 0.5
                    )
                    move(&state, bounded(offset, for: result))
                }
            }
        }
    }
}
