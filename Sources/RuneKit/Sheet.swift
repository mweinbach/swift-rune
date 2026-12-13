import Rune
import RuneMotion

/// A bottom sheet on narrow windows. Wide windows use a dialog unless the
/// configured presentation selects a sheet or a popover with a trigger.
public struct Sheet<State> {
    private let key: String
    private let state: SheetState
    private var title: String?
    private var label: String?
    private var detail: String?
    private var trigger: El<State>?
    private var placement = Placement.bottom
    private var body: [El<State>] = []
    private var footer: El<State>?
    private var grabber = true
    private var closeButton: Bool?
    private var closeLabel: String?
    private var grabberLabel: String?
    private var desktopMode: SheetDesktopPresentation?
    private var breakpoint: Float?
    private var dialogWidth: Float = 480
    private var popoverWidth: Float?
    private var padding: Float = 16
    private var outsideDismiss = true
    private var reduced = false
    private var motion: Spring?
    private var actions = SheetActions<State>()
    private var focusReturn: String?

    public init(_ key: String, _ state: SheetState) {
        self.key = key
        self.state = state
    }

    public init(key: String, _ state: SheetState) { self.init(key, state) }

    private func with(_ update: (inout Self) -> Void) -> Self {
        var copy = self
        update(&copy)
        return copy
    }

    public func title(_ title: String) -> Self { with { $0.title = kitNonblank(title) } }
    public func label(_ label: String) -> Self { with { $0.label = kitNonblank(label) } }
    public func description(_ description: String) -> Self { with { $0.detail = kitNonblank(description) } }
    public func trigger(_ trigger: El<State>) -> Self { with { $0.trigger = trigger } }
    public func placement(_ placement: Placement) -> Self { with { $0.placement = placement } }
    public func child(_ child: El<State>) -> Self { with { $0.body.append(child) } }
    public func children(_ children: some Sequence<El<State>>) -> Self { with { $0.body.append(contentsOf: children) } }
    public func footer(_ footer: El<State>) -> Self { with { $0.footer = footer } }
    public func grabber(_ shown: Bool) -> Self { with { $0.grabber = shown } }
    public func closeButton(_ shown: Bool) -> Self { with { $0.closeButton = shown } }
    public func closeLabel(_ label: String) -> Self { with { $0.closeLabel = kitNonblank(label) } }
    public func grabberLabel(_ label: String) -> Self { with { $0.grabberLabel = kitNonblank(label) } }
    public func desktopPresentation(_ mode: SheetDesktopPresentation) -> Self { with { $0.desktopMode = mode } }

    public func desktopBreakpoint(_ width: Float) -> Self {
        width.isFinite ? with { $0.breakpoint = max(0, width) } : self
    }
    public func dialogWidth(_ width: Float) -> Self {
        width.isFinite && width > 0 ? with { $0.dialogWidth = width } : self
    }
    public func popoverWidth(_ width: Float) -> Self {
        width.isFinite && width > 0 ? with { $0.popoverWidth = width } : self
    }
    public func padding(_ padding: Float) -> Self {
        padding.isFinite ? with { $0.padding = max(0, padding) } : self
    }

    public func outsideDismiss(_ enabled: Bool) -> Self { with { $0.outsideDismiss = enabled } }
    public func reducedMotion(_ reduced: Bool = true) -> Self { with { $0.reduced = reduced } }
    public func motion(_ spring: Spring) -> Self { with { $0.motion = spring } }
    public func focusReturn(_ key: String) -> Self { with { $0.focusReturn = kitNonblank(key) } }
    public func bind(_ path: WritableKeyPath<State, SheetState>) -> Self { bindLens(.init(path)) }
    public func bindLens(_ lens: Headless.Lens<SheetState>) -> Self { with { $0.actions.lens = lens } }
    public func onClose(_ callback: @escaping (inout State) -> Void) -> Self { onCloseHandler(TxHandler(callback)) }
    public func onCloseTx(_ callback: @escaping (inout State, inout Tx) -> Void) -> Self {
        onCloseHandler(TxHandler(callback))
    }
    public func onCloseHandler(_ callback: TxHandler) -> Self { with { $0.actions.onClose = callback } }
    public func onDetent(_ callback: @escaping (inout State, SheetDetent, inout Tx) -> Void) -> Self {
        with { $0.actions.onDetent = callback }
    }

    private var effectiveConfig: SheetConfig {
        var cfg = state.config
        if let desktopMode { cfg.desktopPresentation = desktopMode }
        if let breakpoint { cfg.desktopBreakpoint = breakpoint }
        return cfg
    }

    public func resolvedPresentation(_ viewportWidth: Float) -> SheetPresentation {
        let presentation = effectiveConfig.resolvePresentation(viewportWidth)
        if presentation == .popover, trigger == nil { return .dialog }
        return presentation
    }

    public func build(kit: Kit, cx: Cx<State>, layer: inout [El<State>]) { build(kit, cx, &layer) }

    public func build(_ kit: Kit, _ cx: Cx<State>, _ layer: inout [El<State>]) {
        _ = buildWithTrigger(kit, cx, &layer)
    }

    public func buildWithTrigger(kit: Kit, cx: Cx<State>, layer: inout [El<State>]) -> El<State> {
        buildWithTrigger(kit, cx, &layer)
    }

    public func buildWithTrigger(_ kit: Kit, _ cx: Cx<State>, _ layer: inout [El<State>]) -> El<State> {
        let (w, h) = cx.windowSize()
        let metrics = SheetMetrics(viewport: Vec2(w, h), safeArea: cx.safeArea(), keyboardInset: cx.keyboardInset())
        let disableMotion = reduced || state.reducedMotion || cx.isReducedMotion()
        let presentation = resolvedPresentation(metrics.viewportWidth)
        let slot = LiveSheet.current(key)
        let anchorKey = triggerKey(key)
        if !state.isOpen || presentation != .sheet {
            slot.dragging = false
            slot.snapRest()
        }
        if state.isOpen, presentation == .popover {
            return buildPopover(kit, config: effectiveConfig, cx: cx, layer: &layer)
        }
        let anchor: El<State> = trigger == nil ? el() : anchorTrigger(anchorKey, trigger)
        guard state.isOpen else { return anchor }
        let target = focusReturn ?? (trigger == nil ? nil : anchorKey)
        if presentation == .dialog {
            buildDialog(kit, config: effectiveConfig, reduced: disableMotion, focus: target, layer: &layer)
        } else {
            buildSheet(kit, metrics: metrics, config: effectiveConfig, reduced: disableMotion,
                       slot: slot, focus: target, layer: &layer)
        }
        return anchor
    }

    private func buildSheet(
        _ kit: Kit, metrics: SheetMetrics, config: SheetConfig, reduced: Bool, slot: LiveSheet,
        focus: String?, layer: inout [El<State>]
    ) {
        let detent = config.clampDetent(state.detent)
        let layout = metrics.layout(detent, config: config)
        let animation: Anim<Float> = reduced ? .instant : .spring(motion ?? kit.motion.disclosure)
        let radius = max(16, kit.radius.xl)
        if !state.isDragging {
            slot.dragging = false
            slot.restore(reduced: reduced)
        }
        let close = config.dismissible ? actions.closeHandler(slot) : nil
        let drag = actions.dragHandler(metrics: metrics, config: config, reduced: reduced, slot: slot)
        var panel: El<State> = col().wFull().h(layout.height).minH(0)
            .bg(kit.c.layer01).corners(radius, radius, 0, 0)
            .borderSides(top: 1, right: 1, left: 1, color: kit.c.borderBase)
            .child(dialogFocusShield())
        if grabber {
            panel = panel.child(grabberView(kit, detent: detent, config: config, drag: drag, close: close))
        }
        if let header = headerView(kit, desktop: false, drag: drag, close: close) {
            panel = panel.child(header)
        }
        let bodyPadding = padding + (footer == nil ? layout.contentBottomPadding : 0)
        panel = panel.child(col().key("body").wFull().grow().shrink(1).minH(0).scroll()
            .px(padding).pt(4).pb(bodyPadding).children(body))
        if let footer {
            panel = panel.child(row().key("footer").wFull().px(padding).pt(12)
                .pb(12 + layout.contentBottomPadding).itemsCenter().justifyEnd()
                .borderSides(top: kit.dividerThickness(), color: kit.c.borderBase).child(footer))
        }
        // Cover the space exposed below the panel during an upward drag.
        let apron = max(0, layout.highestHeight - layout.height) + 72
        panel = panel.child(el().key("apron").pin(top: layout.height, right: 0, left: 0).h(apron)
            .bg(kit.c.layer01).inert().a11yHidden())
        var surface = kit.elevate(panel, kit.elevation.overlay).key(sheetKey(key)).role(.dialog)
            .pin(right: 0, bottom: layout.bottomOffset, left: 0)
            .liveOffset(slot.offset.smoothWith(animation))
        if let name = title ?? label { surface = surface.label(name) }
        if let detail { surface = surface.description(detail) }
        if let focus { surface = surface.focusReturn(focus) }
        var backdrop: El<State> = el().key(scrimKey(key)).absolute(x: 0, y: 0).wFull().hFull()
            .bg(kit.c.scrim).liveOpacity(slot.opacity.smoothWith(animation)).a11yHidden()
        if reduced {
            surface = surface.transition(.none)
            backdrop = backdrop.transition(.none)
        } else {
            surface = surface.transition(.offset(x: 0, y: max(1, layout.height)))
                .transitionMotion(animation, animation)
            backdrop = backdrop.transition(.opacity).transitionMotion(animation, animation)
        }
        if let close { surface = surface.modalHandler(outsideDismiss, close) }
        else { surface = surface.modalTrap() }
        layer.append(backdrop)
        layer.append(el().key(sheetLayerKey(key)).absolute(x: 0, y: 0).wFull().hFull().clipSoft(0).child(surface))
    }

    private func grabberView(
        _ kit: Kit, detent: SheetDetent, config: SheetConfig, drag: DragHandler?, close: TxHandler?
    ) -> El<State> {
        var handle: El<State> = row().key(sheetGrabberKey(key)).wFull().h(24).center()
            .cursor(.grab).role(.button).label(grabberLabel ?? "Resize sheet").focusable(true)
            .touchDragAxis(false)
            .child(el().key("pill").size(36, 4).rounded(2).bg(kit.c.borderStrong).a11yHidden())
        if let drag { handle = handle.onDragHandler(drag) }
        if let toggle = actions.detentHandler() { handle = handle.onPress(toggle) }
        if config.hasBothDetents {
            let expand = detent == .medium
            if let action = actions.detentHandler(expand ? .large : .medium) {
                handle = handle.a11yActionHandler(expand ? "expand" : "collapse",
                                                  label: expand ? "Expand sheet" : "Collapse sheet", action)
            }
        }
        if let close {
            handle = handle.a11yActionHandler("dismiss", label: closeLabel ?? RuneLabels.shared.label(for: .close), close)
        }
        return handle
    }

    private func headerView(_ kit: Kit, desktop: Bool, drag: DragHandler?, close: TxHandler?) -> El<State>? {
        let showClose = closeButton ?? desktop
        guard title != nil || detail != nil || (showClose && close != nil) else { return nil }
        let metrics = kit.dialogMetrics()
        var labels: El<State> = col().grow().shrink(1).gap(4)
        if let title {
            var style = kit.ty.uiMedium.lh(kit.textSize(desktop ? 16 : 18))
            if detail != nil {
                style.size = kit.textSize(15)
                style.letterSpacing = kit.textSize(-0.13)
                style = style.lh(kit.textSize(20))
            }
            if desktop, let custom = metrics.title { style = custom }
            labels = labels.child(text(title).font(style).color(kit.c.textBase).wrapText().wFull())
        }
        if let detail {
            labels = labels.child(text(detail).font(kit.ty.ui.lh(kit.textSize(20)))
                .color(kit.c.textMuted).wrapText().wFull())
        }
        var header: El<State> = row().key("header").wFull().itemsStart().child(labels)
        if desktop {
            header = header.p(metrics.padding)
        } else {
            header = header.px(padding).pt(grabber ? 4 : padding).pb(8).gap(8)
                .touchDragAxis(false).claimsDragAxis(false)
            if let drag { header = header.onDragHandler(drag) }
        }
        if showClose, let close {
            var button = IconButton<State>(key: "close", svg: kit.glyph.close)
                .variant(.ghost).controlSize(.regular)
                .label(closeLabel ?? RuneLabels.shared.label(for: .close))
                .onPress(close).build(kit)
            if desktop { button = button.size(kit.textSize(20), kit.textSize(20)).mt(-2).mr(-2) }
            header = header.child(button)
        }
        return header
    }

    private func buildDialog(
        _ kit: Kit, config: SheetConfig, reduced: Bool, focus: String?, layer: inout [El<State>]
    ) {
        let metrics = kit.dialogMetrics()
        let close = config.dismissible ? actions.closeHandler() : nil
        var panel: El<State> = col().child(dialogFocusShield())
        let header = headerView(kit, desktop: true, drag: nil, close: close)
        if let header { panel = panel.child(header) }
        var content: El<State> = col().key("body").wFull().shrink(1).minH(0).px(padding).pb(padding)
        if header == nil { content = content.pt(padding) }
        panel = panel.child(content.children(body))
        if let footer {
            panel = panel.child(row().key("footer").wFull().p(metrics.padding).itemsCenter().justifyEnd()
                .borderSides(top: kit.dividerThickness(), color: kit.c.borderBase).child(footer))
        }
        var styled = kit.elevate(panel.wFull().maxW(dialogWidth).shrink(1).minH(0)
            .rounded(metrics.radius).bg(kit.c.layer01), kit.elevation.overlay)
        var backdrop: El<State> = el().bg(kit.c.scrim)
        if reduced {
            styled = styled.transition(.none)
            backdrop = backdrop.transition(.none)
        } else {
            styled = styled.tokenMotion(kit.motion.overlay)
            backdrop = backdrop.tokenMotion(kit.motion.overlay)
        }
        var dialog = Headless.Dialog<State>(key).open().modal()
            .clickOutside(outsideDismiss && config.dismissible).closeDisabled(!config.dismissible)
            .label(title ?? label ?? "").description(detail ?? "")
            .scrim(backdrop).layerBox(col().p(16).center()).content(styled)
        if let focus { dialog = dialog.focusReturn(focus) }
        if let close { dialog = dialog.onCloseHandler(close) }
        dialog.build(&layer)
    }

    private func buildPopover(
        _ kit: Kit, config: SheetConfig, cx: Cx<State>, layer: inout [El<State>]
    ) -> El<State> {
        var popover = Popover<State>(key).open(true).placement(placement).padding(12)
        if let trigger { popover = popover.trigger(trigger) }
        if let title { popover = popover.title(title) }
        else if let label { popover = popover.label(label) }
        if let detail { popover = popover.description(detail) }
        if let popoverWidth { popover = popover.width(popoverWidth) }
        for child in body { popover = popover.child(child) }
        if let footer {
            popover = popover.child(row().key("footer").wFull().pt(8).itemsCenter().justifyEnd()
                .borderSides(top: kit.dividerThickness(), color: kit.c.borderBase).child(footer))
        }
        if config.dismissible, let close = actions.closeHandler() {
            popover = popover.onCloseTx { state, tx in close.call(&state, &tx) }
        }
        return popover.build(kit: kit, layer: &layer, cx: cx)
    }
}
