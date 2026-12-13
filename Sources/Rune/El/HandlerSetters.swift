import Foundation

/// The prebuilt forms share the same slots and runtime dispatch as typed callbacks.
public extension El {
    func onMountHandler(_ f: TxHandler) -> Self { onMount(f.action()) }
    func onGrowthSettledHandler(_ f: TxHandler) -> Self { onGrowthSettledTx(f.action()) }
    func onEscapeHandler(_ f: TxHandler) -> Self { onEscape(f.action()) }
    func modalHandler(_ clickOutside: Bool, _ dismiss: TxHandler) -> Self {
        modalTx(clickOutside: clickOutside, dismiss: dismiss.action())
    }
    func onFocusLostHandler(_ f: TxHandler) -> Self { onFocusLost(f.action()) }
    func onFocusChangeHandler(_ f: BoolHandler) -> Self { onFocusChange(f.action()) }
    func onFocusWithinChangeHandler(_ f: BoolHandler) -> Self { onFocusWithinChange(f.action()) }
    func onHoverHandler(_ f: BoolHandler) -> Self { onHover(f.action()) }
    func onPressingChangeHandler(_ f: BoolHandler) -> Self { onPressingChange(f.action()) }
    func onHoverChangeHandler(_ f: BoolHandler) -> Self { onHoverChange(f.action()) }
    func onVisibleHandler(_ f: BoolHandler) -> Self { onVisible(f.action()) }
    func onWindowFocusHandler(_ f: BoolHandler) -> Self { onWindowFocus(f.action()) }
    func onLayoutHandler(_ f: LayoutHandler) -> Self { onLayoutTx(f.action()) }
    func onDrawnLayoutHandler(_ f: LayoutHandler) -> Self { onDrawnLayoutTx(f.action()) }
    func onScreenLayoutHandler(_ f: LayoutHandler) -> Self { onScreenLayoutTx(f.action()) }
    func onKeyHandler(_ f: KeyHandler) -> Self { onKey(f.action()) }
    func onKeyPreviewHandler(_ f: KeyHandler) -> Self { onKeyPreview(f.action()) }
    func onKeyUpHandler(_ f: KeyHandler) -> Self { onKeyUp(f.action()) }
    func onPhysicalInputHandler(_ f: PhysicalInputHandler) -> Self { onPhysicalInput(f.call) }
    func onStepHandler(_ f: StepHandler) -> Self { onStep(f.action()) }
    func onStepLimitHandler(_ f: BoolHandler) -> Self { onStepLimit(f.action()) }
    func onSetValueHandler(_ f: ValueHandler) -> Self { onSetValue(f.action()) }
    func keyLayerHandler(_ f: KeyHandler) -> Self { var e = self; e.handlers.keyLayer = f.action(); return e }
    func keyLayerUpHandler(_ f: KeyHandler) -> Self { var e = self; e.handlers.keyLayerUp = f.action(); return e }

    func onTouchHandler(_ f: TouchHandler) -> Self { onTouch(f.action()) }
    func chainOnTouchHandler(_ f: TouchHandler) -> Self {
        onTouch(firstConsumed(handlers.onTouch, f.action()))
    }
    func onWheelHandler(_ f: WheelHandler) -> Self { onWheel(f.action()) }
    func onMagnifyHandler(_ f: MagnifyHandler) -> Self { onMagnify(f.action()) }
    func onRotateHandler(_ f: RotateHandler) -> Self { onRotate(f.action()) }
    func onSmartMagnifyHandler(_ f: SmartMagnifyHandler) -> Self { onSmartMagnify(f.call) }
    func onButtonHandler(_ f: ButtonHandler) -> Self { onButton(f.call) }
    func onDragHandler(_ f: DragHandler) -> Self { onDrag(f.action()) }
    func onEdgeDragHandler(_ edge: SwipeEdge, width: Float, _ f: DragHandler) -> Self {
        onEdgeDrag(edge, width: width, f.action())
    }
    func onDragStartHandler(_ f: TxHandler) -> Self { onDragStart(f.action()) }
    func onDragEndHandler(_ f: DragEndHandler) -> Self { onDragOutEnd(f.action()) }
    func onDropFilesHandler(_ f: DropFilesHandler) -> Self { onDropFiles(f.action()) }
    func onDropTextHandler(_ f: DropTextHandler) -> Self { onDropText(f.action()) }
    func onDropMoveHandler(_ f: PointerHandler) -> Self { onDropMove(f.action()) }
    func onDropHoverHandler(_ f: BoolHandler) -> Self { onDropHover(f.action()) }
    func onDropHoverWithinHandler(_ f: BoolHandler) -> Self { onDropHoverWithin(f.action()) }
    func onDropRejectedHoverHandler(_ f: BoolHandler) -> Self { onDropRejectedHover(f.action()) }
    func onDropMoveWithinHandler(_ f: PointerHandler) -> Self { onDropMoveWithin(f.action()) }
    func onAnyPressHandler(_ f: AnyPressHandler) -> Self { onAnyPress(f.call) }
    func onPointerMoveLocalHandler(_ f: PointerHandler) -> Self { onPointerMove(pointerAction(f)) }
    func onSecondaryPressLocalHandler(_ f: PointerHandler) -> Self { onSecondaryClick(pointerAction(f)) }
    func onSelectionChangeHandler(_ f: SelectionChangeHandler) -> Self { onSelectionChange(f.action()) }
    func onVisibleRowsHandler(_ f: VisibleRowsHandler) -> Self { onVisibleRows(f.call) }
    func onNearTopHandler(_ threshold: Float, _ f: ScrollBoolHandler) -> Self {
        onNearTopIf(threshold, f.call)
    }
    func onNearTopIfHandler(_ threshold: Float, _ f: ScrollBoolHandler) -> Self {
        onNearTopHandler(threshold, f)
    }
    func onAtBottomHandler(_ f: ScrollBoolHandler) -> Self { onAtBottomIf(f.call) }
    func onFarFromBottomHandler(_ min: Float, _ f: ScrollBoolHandler) -> Self { onFarFromBottomIf(min, f.call) }
    func onFarFromBottomUnderHandler(_ min: Float, frame: String, _ f: ScrollBoolHandler) -> Self {
        onFarFromBottomIf(min, frame: frame, f.call)
    }
    func onFarFromBottomIfHandler(_ min: Float, frame: String? = nil, _ f: ScrollBoolHandler) -> Self {
        onFarFromBottomIf(min, frame: frame, f.call)
    }

    func onLinkHandler(_ f: LinkHandler) -> Self { onLink(f.action()) }
    func onLinkHoverHandler(_ f: LinkHoverHandler) -> Self { onLinkHover(f.call) }
    func onLinkFocusHandler(_ f: LinkFocusHandler) -> Self { onLinkFocus(f.call) }
    func onLinkSecondaryHandler(_ f: LinkSecondaryHandler) -> Self { onLinkSecondary(f.call) }
    func onPasteHandler(_ f: PasteHandler) -> Self { onPaste(f.action()) }
    func onPasteContentHandler(_ f: PasteContentHandler) -> Self { onPasteContent(f.action()) }
    func onSpellcheckHandler(_ enabled: Bool, _ f: BoolHandler) -> Self { onSpellcheck(enabled, f.action()) }
    func onSpellcheckLanguagesHandler(_ f: SpellcheckLanguagesHandler) -> Self { onSpellcheckLanguages(f.action()) }
    func onEditHandler(_ lens: EditLens) -> Self {
        handlers.editLens == nil ? self : onEditOpt(lens.accessor())
    }
    func onInputKeyHandler(_ f: KeyHandler) -> Self {
        handlers.editLens == nil ? self : onInputKey(f.action())
    }
    func onInputChangeHandler(_ f: TxHandler) -> Self {
        handlers.editLens == nil ? self : onChange { state, _, tx in f.call(&state, &tx) }
    }
    func onSubmitHandler(_ f: TxHandler) -> Self {
        handlers.editLens == nil ? self : onSubmit { state, _, tx in f.call(&state, &tx) }
    }
    func onInputSelectionHandler(_ f: TxHandler) -> Self {
        handlers.editLens == nil ? self : onInputSelection(f.action())
    }
    func onInputPasteHandler(_ f: InputPasteHandler) -> Self {
        handlers.editLens == nil ? self : onInputPaste(f.action())
    }
    func onInputCopyHandler(_ f: InputCopyHandler) -> Self {
        handlers.editLens == nil ? self : onInputCopy(f.action())
    }
    func onInputPressHandler(_ f: InputPressHandler) -> Self {
        handlers.editLens == nil ? self : onInputPress(f.action())
    }
    func onPillPressHandler(_ f: PillPressHandler) -> Self {
        handlers.editLens == nil ? self : onPillPress(f.call)
    }
    func onPillSecondaryHandler(_ f: PillPressHandler) -> Self {
        handlers.editLens == nil ? self : onPillSecondary(f.call)
    }
    func fieldMenuHandler(_ build: FieldMenuBuildHandler, onPick: FieldMenuPickHandler) -> Self {
        handlers.editLens == nil ? self : fieldMenu(build.call, onPick: onPick.call)
    }

    func onA11yActionHandler(_ f: A11yActionHandler) -> Self { onA11yAction(f.call) }
    func a11yActionHandler(_ id: String, label: String, _ f: TxHandler) -> Self {
        a11yAction(id, label: label, f.action())
    }

    private func pointerAction(_ f: PointerHandler) -> (inout State, PointerPress, inout Tx) -> Void {
        { state, point, tx in
            let event = point.event(pressing: tx.pressing())
            f.call(&state, event, &tx)
        }
    }
}

// MARK: - Chaining

/// A chain of notifications can skip shared or live invalidation only if both
/// callbacks consent. Declining a consuming callback retracts its flags.
private func notifyBoth<S>(
    _ previous: ((inout S, inout Tx) -> Void)?,
    _ next: @escaping (inout S, inout Tx) -> Void
) -> (inout S, inout Tx) -> Void {
    guard let previous else { return next }
    return { state, tx in
        previous(&state, &tx)
        let flags = tx.takeChainFlags()
        next(&state, &tx)
        tx.mergeChainFlags(flags)
    }
}

private func notifyBoth<S, Event>(
    _ previous: ((inout S, Event, inout Tx) -> Void)?,
    _ next: @escaping (inout S, Event, inout Tx) -> Void
) -> (inout S, Event, inout Tx) -> Void {
    guard let previous else { return next }
    return { state, event, tx in
        previous(&state, event, &tx)
        let flags = tx.takeChainFlags()
        next(&state, event, &tx)
        tx.mergeChainFlags(flags)
    }
}

private func firstConsumed<S, Event>(
    _ previous: ((inout S, Event, inout Tx) -> Bool)?,
    _ next: @escaping (inout S, Event, inout Tx) -> Bool
) -> (inout S, Event, inout Tx) -> Bool {
    guard let previous else { return next }
    return { state, event, tx in
        if Tx.took(previous(&state, event, &tx), &tx) { return true }
        return Tx.took(next(&state, event, &tx), &tx)
    }
}

/// Preview keys run from newest to oldest. The caller of the chain handles
/// the final key result, so only a mid-chain decline retracts transaction flags.
private func dispatchKeys<S>(
    _ previous: ((inout S, KeyEvent, inout Tx) -> Bool)?,
    _ next: @escaping (inout S, KeyEvent, inout Tx) -> Bool,
    preview: Bool = false
) -> (inout S, KeyEvent, inout Tx) -> Bool {
    guard let previous else { return next }
    let (first, second) = preview ? (next, previous) : (previous, next)
    return { state, event, tx in
        if Tx.took(first(&state, event, &tx), &tx) { return true }
        return second(&state, event, &tx)
    }
}

public extension El {
    func chainOnEscapeHandler(_ f: TxHandler) -> Self {
        onEscape(notifyBoth(handlers.onEscape, f.action()))
    }
    func chainOnFocusChangeHandler(_ f: BoolHandler) -> Self {
        onFocusChange(notifyBoth(handlers.onFocusChange, f.action()))
    }
    func chainOnFocusWithinChangeHandler(_ f: BoolHandler) -> Self {
        onFocusWithinChange(notifyBoth(handlers.onFocusWithinChange, f.action()))
    }
    func chainOnPressingChangeHandler(_ f: BoolHandler) -> Self {
        onPressingChange(notifyBoth(handlers.onPressingChange, f.action()))
    }
    func chainOnHoverChangeHandler(_ f: BoolHandler) -> Self {
        onHoverChange(notifyBoth(handlers.onHoverChange, f.action()))
    }
    func chainOnSubmitHandler(_ f: TxHandler) -> Self {
        guard handlers.editLens != nil else { return self }
        return onSubmit(notifyBoth(handlers.onTextSubmit) { state, _, tx in f.call(&state, &tx) })
    }
    func chainOnInputChangeHandler(_ f: TxHandler) -> Self {
        guard handlers.editLens != nil else { return self }
        return onChange(notifyBoth(handlers.onTextChange) { state, _, tx in f.call(&state, &tx) })
    }
    func chainOnInputSelectionHandler(_ f: TxHandler) -> Self {
        guard handlers.editLens != nil else { return self }
        return onInputSelection(notifyBoth(handlers.onInputSelection, f.action()))
    }
    func chainOnKeyHandler(_ f: KeyHandler) -> Self {
        onKey(dispatchKeys(handlers.onKey, f.action()))
    }
    func chainOnKeyPreviewHandler(_ f: KeyHandler) -> Self {
        onKeyPreview(dispatchKeys(handlers.onKeyPreview, f.action(), preview: true))
    }
    func chainOnKeyUpHandler(_ f: KeyHandler) -> Self {
        onKeyUp(dispatchKeys(handlers.onKeyUp, f.action()))
    }
    func chainOnInputKeyHandler(_ f: KeyHandler) -> Self {
        guard handlers.editLens != nil else { return self }
        return onInputKey(dispatchKeys(handlers.onInputKey, f.action()))
    }
    func chainOnPhysicalInputHandler(_ f: PhysicalInputHandler) -> Self {
        onPhysicalInput(firstConsumed(handlers.onPhysicalInput, f.call))
    }
    func chainOnWheelHandler(_ f: WheelHandler) -> Self {
        onWheel(firstConsumed(handlers.onWheel, f.action()))
    }
    func chainOnMagnifyHandler(_ f: MagnifyHandler) -> Self {
        onMagnify(firstConsumed(handlers.onMagnify, f.action()))
    }
    func chainOnLayoutHandler(_ f: LayoutHandler) -> Self {
        var copy = onLayoutTx(notifyBoth(handlers.onLayout, f.action()))
        copy.handlers.onLayoutExact = handlers.onLayoutExact
        return copy
    }
    func chainOnDrawnLayoutHandler(_ f: LayoutHandler) -> Self {
        onDrawnLayoutTx(notifyBoth(handlers.onDrawnLayout, f.action()))
    }
    func chainOnPointerMoveLocalHandler(_ f: PointerHandler) -> Self {
        onPointerMove(notifyBoth(handlers.onPointerMove, pointerAction(f)))
    }
    func chainOnSecondaryPressLocalHandler(_ f: PointerHandler) -> Self {
        onSecondaryClick(notifyBoth(handlers.onSecondaryClick, pointerAction(f)))
    }
    func chainOnA11yActionHandler(_ f: A11yActionHandler) -> Self {
        guard let previous = a11yActionDelegate else { return onA11yActionHandler(f) }
        return onA11yAction { state, key, action, tx in
            if Tx.took(previous.handle(&state, key, action, &tx), &tx) { return true }
            return Tx.took(f.call(&state, key, action, &tx), &tx)
        }
    }
}
