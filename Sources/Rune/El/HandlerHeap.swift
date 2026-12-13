/// Estimates closure storage retained beyond the fields already included
/// in ElementHandlers. The table lives only while a subtree is sealed or
/// sampled. It never keeps a user callback or a capture alive.
struct HandlerHeap {
    private var objects: Set<ObjectIdentifier> = []
    private var contexts: Set<UInt> = []
    private(set) var bytes = 0

    // The stable Swift thick-function representation contains a code word
    // and a context word. Use the latter only as an opaque deduplication key.
    // Count a context header and one closure-sized payload. Swift does not
    // expose the allocation size of opaque captures. Do not follow pointers
    // or charge referenced application object graphs to the renderer.
    @inline(__always)
    private mutating func record<F>(_ callback: F?) {
        guard let callback else { return }
        let word = MemoryLayout<UInt>.stride
        guard MemoryLayout<F>.size == 2 * word else { return }
        let context = withUnsafeBytes(of: callback) { $0.loadUnaligned(fromByteOffset: word, as: UInt.self) }
        guard context != 0, contexts.insert(context).inserted else { return }
        bytes += 2 * word + MemoryLayout<F>.size
    }

    private mutating func recordBox(_ handler: AnyObject?, extraWords: Int = 0) {
        guard let handler, objects.insert(ObjectIdentifier(handler)).inserted else { return }
        // TxHandler and EventHandler own one erased function, an optional
        // typed function in Any and one erasure context.
        bytes += (2 + extraWords) * MemoryLayout<UInt>.stride + MemoryLayout<Any?>.stride
            + MemoryLayout<() -> Void>.stride * 3
    }

    mutating func include<State>(_ box: ElHandlersBox<State>) {
        guard objects.insert(ObjectIdentifier(box)).inserted else { return }
        bytes += 2 * MemoryLayout<UInt>.stride
        inspect(box.value)
    }

    /// Some Swift modifiers keep their erased handlers in cold extras, even
    /// on nodes with no ElementHandlers box. Share the pointer census with
    /// the regular fields, including callbacks shared by multiple drop types.
    mutating func include<State>(_ data: ElColdData<State>) {
        if !data.memoShared.contains(.handlers), let box = data.handlersBox { include(box) }
        guard !data.memoShared.contains(.extras) else { return }
        let extras = data.runtimeExtras
        guard !extras.isEmpty else { return }
        for (key, value) in extras {
            switch key {
            case AppDragSourceSpec<State>.extraKey:
                if let drag = value as? AppDragSourceSpec<State> {
                    record(drag.payload)
                    record(drag.previewBuilder)
                    record(drag.onStart)
                    record(drag.onEnd)
                }
            case AppDropSpec<State>.extraKey:
                if let drop = value as? AppDropSpec<State> {
                    record(drop.accepts)
                    record(drop.onHover)
                    switch drop.drops {
                    case .none: break
                    case .untyped(let handler), .typed(_, let handler): recordPayload(handler)
                    case .multiple(let entries):
                        // MemoFootprint already includes this array's capacity.
                        for entry in entries { recordPayload(entry.handler) }
                    }
                }
            case "kitWindowFocusHandlers":
                typealias Callback = (inout Any, Bool, inout Tx) -> Void
                if let handlers = value as? [Callback] {
                    bytes += handlers.capacity * MemoryLayout<Callback>.stride
                    for handler in handlers { record(handler) }
                }
            case "scroll.snapReport":
                record(value as? (inout State, String?) -> Bool)
            case "rune.onGrowthSettled":
                record(value as? (inout State, inout Tx) -> Void)
            case "rune.virtualDocumentCopy":
                if let provider = value as? VirtualDocumentCopy { record(provider.read) }
            case El<State>.onSelectionChangeExtraKey, El<State>.selectionCopyExtraKey,
                 El<State>.selectionCopyHtmlExtraKey:
                // SelectionChangeBox and SelectionCopyBox each store one function.
                recordSingleFunction(value as AnyObject)
            default: break
            }
        }
    }

    private mutating func recordSingleFunction(_ box: AnyObject) {
        guard objects.insert(ObjectIdentifier(box)).inserted else { return }
        bytes += 2 * MemoryLayout<UInt>.stride + MemoryLayout<() -> Void>.stride
    }

    private mutating func recordPayload(_ handler: PayloadDropHandler) {
        // A PairEventHandler is a one-reference wrapper around an EventHandler.
        recordBox(handler, extraWords: 3)
    }

    private mutating func inspectDrop<State>(_ drop: borrowing DropSpec<State>) {
        record(drop.accepts)
        record(drop.acceptsDrag)
        record(drop.dropFeedback)
        record(drop.onDropFiles)
        record(drop.onDropText)
        record(drop.onDropHover)
        record(drop.onDropHoverWithin)
        record(drop.onDropMove)
        record(drop.onDropMoveWithin)
        record(drop.onDropRejected)
        record(drop.onDropRejectedHover)
    }

    private mutating func inspect<State>(_ h: borrowing ElementHandlers<State>) {
        recordBox(h.onPress)
        for binding in h.modifiedPresses { recordBox(binding.handler) }
        for key in h.menuKeys.values { recordBox(key) }
        for edge in h.edgeDrags.values { record(edge.handler) }
        for action in h.onA11yActions {
            record(action.handler)
            bytes += action.name.utf8.count + action.label.utf8.count
        }
        bytes += h.modifiedPresses.capacity * MemoryLayout<ModifiedPress>.stride
        bytes += h.menuKeys.capacity * (MemoryLayout<(MenuKeyRoute, KeyHandler)>.stride + 1)
        bytes += h.onA11yActions.capacity * (2 * MemoryLayout<String>.stride + MemoryLayout<() -> Void>.stride)
        bytes += h.edgeDrags.capacity * (MemoryLayout<(SwipeEdge, Float, () -> Void)>.stride + 1)
        if let keymap = h.keymap {
            bytes += keymap.actions.capacity * MemoryLayout<(String, ActionHandler)>.stride
            for action in keymap.actions {
                recordSingleFunction(action.handler)
                if action.id.utf8.count >= MemoryLayout<String>.size { bytes += action.id.utf8.count }
            }
        }
        if let drop = h.drop { inspectDrop(drop) }
        if let file = h.dropFileHandles {
            record(file.pathDrop)
            record(file.pathReject)
            record(file.onDropFileHandles)
            record(file.onDropRejectedFileHandles)
        }
        if let observer = h.onIntersection {
            recordSingleFunction(observer)
            record(observer.handler)
        }
        if let menu = h.systemContextMenu {
            recordBox(menu.build)
            recordBox(menu.onAction)
        }
        if let menu = h.onFieldMenu {
            record(menu.build)
            record(menu.onPick)
        }
        // Field-specific adapters capture the original model lens. Include
        // both layers, deduplicating models shared by several inputs.
        if let model = h.modelEditLens {
            record(model.get)
            record(model.set)
        }
        if let edit = h.editLens {
            record(edit.get)
            record(edit.set)
        }
        if let near = h.nearTopReport { record(near.handler) }
        if let far = h.farFromBottomReport { record(far.handler) }
        record(h.onAnimComplete)
        record(h.onPressingChange)
        record(h.onClickPress)
        record(h.onDoubleClick)
        record(h.onSecondaryClick)
        record(h.onMiddlePress)
        record(h.onPointerDown)
        record(h.onPointerUp)
        record(h.onPointerMove)
        record(h.onHover)
        record(h.onHoverChange)
        record(h.onDrag)
        record(h.mutableDrag)
        record(h.onDragEnd)
        record(h.dragOut)
        record(h.onDragStart)
        record(h.onDragOutEnd)
        record(h.onKey)
        record(h.onKeyUp)
        record(h.onPhysicalInput)
        record(h.gestureArenaSetup)
        record(h.onGestureArena)
        record(h.onTouch)
        record(h.onLongPress)
        record(h.onLongPressDrag)
        record(h.onWheel)
        record(h.onMagnify)
        record(h.onRotate)
        record(h.onSmartMagnify)
        record(h.onButton)
        record(h.editIsAvailable)
        record(h.onInputPress)
        record(h.onInputKey)
        record(h.onTextChange)
        record(h.onTextSubmit)
        record(h.onLink)
        record(h.onLinkSecondary)
        record(h.onPillSecondary)
        record(h.modalDismiss)
        record(h.onEscape)
        record(h.onBackGesture)
        record(h.onMagicTap)
        record(h.keyLayer)
        record(h.keyLayerUp)
        record(h.onStep)
        record(h.onStepLimit)
        record(h.atBottomReport)
        record(h.onScrollOffset)
        record(h.onScroll)
        record(h.onVisibleRows)
        record(h.onFullyVisibleRows)
        record(h.onVisibleRowsDetail)
        record(h.onDrawnLayout)
        record(h.onVisible)
        record(h.onPaste)
        record(h.onPasteContent)
        record(h.onInputPaste)
        record(h.onLayout)
        record(h.onScreenLayout)
        record(h.drawnRectUpdate)
        record(h.onBackgroundPress)
        record(h.onInputChange)
        record(h.onSpellcheck)
        record(h.onSpellcheckLanguages)
        record(h.onFocusLost)
        record(h.onFocusChange)
        record(h.onFocusWithinChange)
        record(h.onKeyPreview)
        record(h.onAnyPress)
        record(h.onMount)
        record(h.onSetValue)
        record(h.onInputCopy)
        record(h.onInputSelection)
        record(h.onPillPress)
        record(h.onLinkHover)
        record(h.onLinkFocus)
        record(h.pointerLockHandler)
        record(h.onPathBind)
    }
}
