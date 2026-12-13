import Foundation
import RuneMotion

private final class LiftedVirtualItems<State, Parent>: VirtualItems {
    private let source: AnyVirtualItems<State>
    private let isValid: () -> Bool
    private let get: () -> State?
    private let set: (State) -> Void

    init(
        source: AnyVirtualItems<State>,
        isValid: @escaping () -> Bool,
        get: @escaping () -> State?,
        set: @escaping (State) -> Void
    ) {
        self.source = source
        self.isValid = isValid
        self.get = get
        self.set = set
    }

    var count: Int { source.count }
    func key(at index: Int) -> String { source.key(at: index) }
    func estimatedHeight(at index: Int) -> Float { source.estimatedHeight(at: index) }
    func build(at index: Int) -> El<Parent> {
        source.build(at: index).liftHandlers(isValid: isValid, get: get, set: set)
    }
}

private struct HandlerLifter<State, Parent> {
    let visualOnly: Bool
    let isValid: () -> Bool
    let get: () -> State?
    let set: (State) -> Void

    func liftDragExtras(_ extras: inout [String: Any]) {
        let sourceKey = AppDragSourceSpec<State>.extraKey
        let targetKey = AppDropSpec<State>.extraKey
        let isValid = self.isValid, get = self.get, set = self.set
        if let source = extras[sourceKey] as? AppDragSourceSpec<State> {
            var lifted = AppDragSourceSpec<Parent>()
            lifted.preview = source.preview
            if let payload = source.payload {
                lifted.payload = { _ in
                    guard isValid(), let child = get() else { return nil }
                    return payload(child)
                }
            }
            if let preview = source.previewBuilder {
                lifted.previewBuilder = { _ in
                    guard isValid(), let child = get() else { return El<Parent>() }
                    return preview(child).liftHandlers(isValid: isValid, get: get, set: set)
                }
            }
            var has = false
            lifted.onStart = wrap1(source.onStart, &has)
            lifted.onEnd = wrap1(source.onEnd, &has)
            extras[sourceKey] = lifted
        }
        if let target = extras[targetKey] as? AppDropSpec<State> {
            var lifted = AppDropSpec<Parent>()
            lifted.accepts = { _, payload in
                guard isValid(), let child = get() else { return false }
                return target.accepts?(child, payload) ?? true
            }
            var has = false
            lifted.onHover = wrap1(target.onHover, &has)
            lifted.drops = target.drops.mapHandlers { handler in
                PayloadDropHandler { (_: inout Parent, payload, point, tx) in
                    guard isValid(), var child = get() else { return }
                    handler.call(&child, payload, point, &tx)
                    set(child)
                }
            }
            extras[targetKey] = lifted
        }
    }

    func wrap(
        _ fn: ((inout State, inout Tx) -> Void)?,
        _ hasHandler: inout Bool
    ) -> ((inout Parent, inout Tx) -> Void)? {
        guard let fn else { return nil }
        hasHandler = true
        let isValid = self.isValid, get = self.get, set = self.set
        return { _, tx in
            guard isValid(), var child = get() else { return }
            fn(&child, &tx)
            set(child)
        }
    }

    func wrap1<Arg>(
        _ fn: ((inout State, Arg, inout Tx) -> Void)?,
        _ hasHandler: inout Bool
    ) -> ((inout Parent, Arg, inout Tx) -> Void)? {
        guard let fn else { return nil }
        hasHandler = true
        let isValid = self.isValid, get = self.get, set = self.set
        return { _, arg, tx in
            guard isValid(), var child = get() else { return }
            fn(&child, arg, &tx)
            set(child)
        }
    }

    func wrap2<Arg1, Arg2>(
        _ fn: ((inout State, Arg1, Arg2, inout Tx) -> Void)?,
        _ hasHandler: inout Bool
    ) -> ((inout Parent, Arg1, Arg2, inout Tx) -> Void)? {
        guard let fn else { return nil }
        hasHandler = true
        let isValid = self.isValid, get = self.get, set = self.set
        return { _, arg1, arg2, tx in
            guard isValid(), var child = get() else { return }
            fn(&child, arg1, arg2, &tx)
            set(child)
        }
    }

    func wrapBool1<Arg>(
        _ fn: ((inout State, Arg, inout Tx) -> Bool)?,
        _ hasHandler: inout Bool
    ) -> ((inout Parent, Arg, inout Tx) -> Bool)? {
        guard let fn else { return nil }
        hasHandler = true
        let isValid = self.isValid, get = self.get, set = self.set
        return { _, arg, tx in
            guard isValid(), var child = get() else { return false }
            let handled = fn(&child, arg, &tx)
            set(child)
            return handled
        }
    }

    func wrapBool2<Arg1, Arg2>(
        _ fn: ((inout State, Arg1, Arg2, inout Tx) -> Bool)?,
        _ hasHandler: inout Bool
    ) -> ((inout Parent, Arg1, Arg2, inout Tx) -> Bool)? {
        guard let fn else { return nil }
        hasHandler = true
        let isValid = self.isValid, get = self.get, set = self.set
        return { _, arg1, arg2, tx in
            guard isValid(), var child = get() else { return false }
            let handled = fn(&child, arg1, arg2, &tx)
            set(child)
            return handled
        }
    }
}

private struct LiftFrame<State, Parent> {
    var out: El<Parent>
    let sourceChildren: [El<State>]
    let rebuildLayoutMemo: Bool
    var nextChild: Int
    let hasInlineBoxes: Bool
    let sourceInlineBoxes: [(offset: Int, slot: InlineBox, child: El<State>)]
    var nextInlineBox: Int
    var liftedInlineBoxes: [(offset: Int, slot: InlineBox, child: El<Parent>)]
}

extension El {
    /// Public state-mapping projection that lifts an `El<State>` tree into `El<Parent>`
    /// so isolated subtrees or hot-reloaded plugins with independent state can mount inside
    /// a stable host `Runtime<Parent>`.
    public func mapState<Parent>(
        isValid: @escaping () -> Bool = { true },
        get: @escaping () -> State?,
        set: @escaping (State) -> Void
    ) -> El<Parent> {
        liftHandlers(isValid: isValid, get: get, set: set)
    }

    /// Converts `El<State>` (with handlers over `State`) into `El<Parent>` whose handlers
    /// safely read and mutate the child state provided by `(get, set)` while `isValid()` holds.
    ///
    /// Uses an explicit heap stack and out-of-line `@inline(never)` section helpers so debug
    /// builds keep stack usage O(1) (~a few KB) even on deeply nested trees on 512 KB worker threads.
    internal func liftHandlers<Parent>(
        isValid: @escaping () -> Bool,
        get: @escaping () -> State?,
        set: @escaping (State) -> Void,
        visualOnly: Bool = false
    ) -> El<Parent> {
        let lifter = HandlerLifter<State, Parent>(visualOnly: visualOnly, isValid: isValid, get: get, set: set)
        var stack: [LiftFrame<State, Parent>] = [makeLiftFrame(lifter: lifter)]
        while true {
            let topIdx = stack.count - 1
            if stack[topIdx].nextInlineBox < stack[topIdx].sourceInlineBoxes.count {
                let boxIdx = stack[topIdx].nextInlineBox
                let child = stack[topIdx].sourceInlineBoxes[boxIdx].child
                stack.append(child.makeLiftFrame(lifter: lifter))
                continue
            }
            if stack[topIdx].nextChild < stack[topIdx].sourceChildren.count {
                let childIdx = stack[topIdx].nextChild
                let child = stack[topIdx].sourceChildren[childIdx]
                stack.append(child.makeLiftFrame(lifter: lifter))
                continue
            }

            var finished = stack.removeLast()
            if finished.hasInlineBoxes {
                finished.out.ensureCold().inlineBoxes = finished.liftedInlineBoxes
            }
            if finished.rebuildLayoutMemo {
                // Memo validity depends on the exact child storage. A mapped
                // subtree owns different children and different callbacks.
                finished.out.memoLayoutChildren = MemoLayoutChildren(finished.out.children)
            }
            guard !stack.isEmpty else {
                return finished.out
            }

            let parentIdx = stack.count - 1
            if stack[parentIdx].nextInlineBox < stack[parentIdx].sourceInlineBoxes.count {
                let boxIdx = stack[parentIdx].nextInlineBox
                let boxMeta = stack[parentIdx].sourceInlineBoxes[boxIdx]
                stack[parentIdx].liftedInlineBoxes.append(
                    (offset: boxMeta.offset, slot: boxMeta.slot, child: finished.out)
                )
                stack[parentIdx].nextInlineBox = boxIdx + 1
            } else {
                let childIdx = stack[parentIdx].nextChild
                stack[parentIdx].out.children.append(finished.out)
                stack[parentIdx].nextChild = childIdx + 1
            }
        }
    }

    @inline(never)
    private func makeLiftFrame<Parent>(
        lifter: HandlerLifter<State, Parent>
    ) -> LiftFrame<State, Parent> {
        var out = liftShallowNode(lifter: lifter)
        if !children.isEmpty {
            out.children.reserveCapacity(children.count)
        }
        let rawBoxes = _cold?.inlineBoxes
        let boxes = rawBoxes ?? []
        var liftedBoxes: [(offset: Int, slot: InlineBox, child: El<Parent>)] = []
        if !boxes.isEmpty {
            liftedBoxes.reserveCapacity(boxes.count)
        }
        return LiftFrame(
            out: out,
            sourceChildren: children,
            rebuildLayoutMemo: memoLayoutChildren?.matches(children) == true,
            nextChild: 0,
            hasInlineBoxes: rawBoxes != nil,
            sourceInlineBoxes: boxes,
            nextInlineBox: 0,
            liftedInlineBoxes: liftedBoxes
        )
    }

    @inline(never)
    private func liftShallowNode<Parent>(
        lifter: HandlerLifter<State, Parent>
    ) -> El<Parent> {
        var out = El<Parent>(direction: layout.direction)
        copyHotProperties(to: &out)
        if !lifter.visualOnly {
            out.memoRegionReused = memoRegionReused
            out.memoRegionEnvHash = memoRegionEnvHash
        }

        if let src = _cold {
            let dst = out.ensureCold()
            Self.copyColdLayoutAndInteraction(from: src, to: dst, lifter: lifter)
            Self.copyColdA11yAndText(from: src, to: dst)
            Self.copyColdVisualAndMotionCore(from: src, to: dst)
            Self.copyColdWave1VisualAndScroll(from: src, to: dst, lifter: lifter)
            Self.copyColdWave1MotionInputAndA11y(from: src, to: dst, lifter: lifter)

            if lifter.visualOnly {
                // A detached visual tree borrows no application callbacks or host services.
                // Freeze field contents before discarding their lenses.
                var frozenWidgetText: String?
                if let value = lifter.get(), let lens = src.handlersBox?.value.activeEditLens(in: value) {
                    var field = lens.get(value)
                    field.isSecure = field.isSecure || isSecure
                    field.isRevealed = revealedOverride ?? field.isRevealed
                    // Custom drag previews solve a new layout. Freeze only the
                    // displayed bytes and offsets, never the original editor or
                    // its history. A source snapshot already positions each
                    // child absolutely and lifts this node without children.
                    if !children.isEmpty, !field.isSecure, hasLineWidgets {
                        let display = field.displayWithRichPreedit().text
                        dst.runtimeExtras[LineWidgetExtrasKey.runs] = displayLineWidgetRuns(edit: field, displayText: display)
                        frozenWidgetText = display
                        out.plainText = display
                    } else {
                        out.plainText = field.displayString
                    }
                    out.isSecure = false
                    out.revealedOverride = nil
                } else if let live = dst.liveText {
                    out.plainText = live.get()
                }
                dst.liveText = nil
                dst.nativeView = nil
                dst.retainedLayerSpec = nil
                dst.virtualRowsSource = nil
                dst.virtualItemsSource = nil
                dst.liveBindings = nil
                dst.liveRotationBinding = nil
                dst.liveRangeValueBinding = nil
                dst.anchor = nil
                dst.loopingSpec = nil
                dst.growthSpec = nil
                dst.kitFilterKeys = nil
                dst.drawMark = nil
                dst.selectionEnabled = false
                if let frozenWidgetText {
                    // Reuse the input layout path for the detached, inert
                    // preview. This read-only lens has no link to the app.
                    let frozen = TextEdit(frozenWidgetText)
                    out.handlers.editLens = (get: { _ in frozen }, set: { _, _ in })
                }
            } else if let srcBox = src.handlersBox {
                Self.liftHandlersBox(
                    from: srcBox,
                    into: &out,
                    savedFieldSingleLine: src.fieldSingleLine,
                    lifter: lifter
                )
            }
        }

        if lifter.visualOnly {
            out.isInert = true
            out.isHit = false
            out.isModal = false
            out.focusable = false
            out.autofocus = false
            out.layout.sticky = nil
            if !out.layout.scrollAxes.isEmpty {
                out.layout.scrollAxes = []
                out.layout.clipOverflow = true
            }
        }
        return out
    }

    @inline(never)
    private func copyHotProperties<Parent>(to out: inout El<Parent>) {
        out.copyKeyIdentity(from: self)
        out.role = role
        out.layout = layout

        // Hot properties
        out.textContent = textContent
        out.textStyleRef = textStyleRef
        out.textColor = textColor
        out.shapes = shapes
        out.visual = visual
        out.shadows = shadows
        out.scale = scale
        out.rotate = rotate
        out.origin = origin
        out.offset = offset
        out.blur = blur
        out.backdropBlur = backdropBlur
        out.zIndex = zIndex
        out.isolatedLayer = isolatedLayer
        out.copyFocusSource(from: self)
        out.focusOptOut = focusOptOut
        out.autofocus = autofocus
        out.focusGroup = focusGroup
        out.isModal = isModal
        out.isInert = isInert
        out.isHit = isHit
        out.isSecure = isSecure
        out.revealedOverride = revealedOverride
    }

    @inline(never)
    private static func copyColdLayoutAndInteraction<Parent>(
        from src: ElColdData<State>,
        to dst: ElColdData<Parent>,
        lifter: HandlerLifter<State, Parent>
    ) {
        dst.fixedUnifiedLineKind = src.fixedUnifiedLineKind
        dst.pixelSnapEnabled = src.pixelSnapEnabled
        dst.pixelSnapOffsetEnabled = src.pixelSnapOffsetEnabled
        dst.clipRadius = src.clipRadius
        dst.clipCorners = src.clipCorners
        dst.spanYOfKey = src.spanYOfKey
        #if DEBUG
        dst.scrollRegistration = src.scrollRegistration
        #endif
        dst.clipInScrollEnabled = src.clipInScrollEnabled
        dst.followsHandScrollForSelection = src.followsHandScrollForSelection
        dst.clipFade = src.clipFade
        dst.clipFadeOnlyWhileMoving = src.clipFadeOnlyWhileMoving
        dst.scrollXWheelEnabled = src.scrollXWheelEnabled
        dst.overscrollX = src.overscrollX
        dst.overscrollY = src.overscrollY
        dst.keyboardDismissMode = src.keyboardDismissMode
        dst.scrollEdgeFadeWidth = src.scrollEdgeFadeWidth
        dst.scrollFadeStyle = src.scrollFadeStyle
        dst.scrollMarginPts = src.scrollMarginPts
        dst.scrollAnchorEnabled = src.scrollAnchorEnabled
        dst.wheelScrollsTarget = src.wheelScrollsTarget
        dst.stickyConfig = src.stickyConfig
        dst.growthSpec = src.growthSpec
        dst.isStreaming = src.isStreaming
        dst.isArrivesWhole = src.isArrivesWhole
        dst.joinedRowFaceKey = src.joinedRowFaceKey
        dst.growthReveal = src.growthReveal
        dst.textReveal = src.textReveal
        dst.foldGlideSpec = src.foldGlideSpec
        dst.virtualEstimate = src.virtualEstimate
        if !lifter.visualOnly, let region = src.retainedRegion, let owner = region.owner {
            let isValid = lifter.isValid, get = lifter.get, set = lifter.set
            dst.retainedRegion = withProvided(region.provided) {
                RetainedSpec<Parent>(owner) { _, cx in
                    guard isValid(), let child = get() else { return El<Parent>() }
                    var nested: Cx<State> = cx.retype()
                    let element = region.build(child, &nested)
                    cx.absorb(nested)
                    return element.liftHandlers(isValid: isValid, get: get, set: set)
                }
            }
            dst.retainedPathBinding = src.retainedPathBinding
            dst.retainedChildIndex = src.retainedChildIndex
        }
        if !lifter.visualOnly, let portal = src.portalData {
            let isValid = lifter.isValid, get = lifter.get, set = lifter.set
            var lifted = ElementPortal<Parent>()
            lifted.overlayTarget = portal.overlayTarget
            lifted.escapeBand = portal.escapeBand
            lifted.meta = portal.meta
            lifted.ownsPortal = portal.ownsPortal
            lifted.entries = portal.entries.map { entry in
                (entry.target, entry.content.liftHandlers(isValid: isValid, get: get, set: set))
            }
            if !lifted.entries.isEmpty { MemoScope.current?.sawPortal = true }
            dst.portalData = lifted
        }
        if let rows = src.virtualRowsSource {
            let isValid = lifter.isValid, get = lifter.get, set = lifter.set
            dst.virtualRowsSource = VirtualRowSource<Parent>(
                count: rows.count,
                byteExactKeys: rows.byteExactKeys,
                deferredReads: rows.deferredReads,
                keySource: rows.keySource.lifted { isValid() ? get() : nil },
                buildContent: { _, index in
                    guard isValid(), let child = get() else { return VirtualRowContent(El<Parent>()) }
                    let row: El<Parent> = rows.build(child, index).liftHandlers(isValid: isValid, get: get, set: set)
                    return VirtualRowContent(row)
                }
            )
        }
        dst.authoredByteExactKey = src.authoredByteExactKey
        dst.traceIdentity = src.traceIdentity
        dst.implicitFieldClip = src.implicitFieldClip
        dst.memoInspection = src.memoInspection
        dst.memoLabelKey = src.memoLabelKey
        dst.nativeView = src.nativeView
        dst.retainedLayerSpec = src.retainedLayerSpec
        dst.dotCycleSpec = src.dotCycleSpec
        dst.virtualRowsVersion = src.virtualRowsVersion
        dst.focusSelected = src.focusSelected
        dst.revealSelected = src.revealSelected

        dst.pressColor = src.pressColor
        dst.pressScaleFactor = src.pressScaleFactor
        dst.isHoverGroup = src.isHoverGroup
        dst.hoverGroupShare = src.hoverGroupShare
        dst.isHoverAlone = src.isHoverAlone
        dst.hoverMotion = src.hoverMotion
        dst.hoverWithin = src.hoverWithin
        dst.groupOpacity = src.groupOpacity
        dst.groupColor = src.groupColor
        dst.groupFill = src.groupFill
        dst.groupBorder = src.groupBorder
        dst.groupRadius = src.groupRadius
        dst.groupScale = src.groupScale
        dst.hoverRadius = src.hoverRadius
        dst.hoverScale = src.hoverScale
        dst.isDissolve = src.isDissolve
        dst.drawnRectLive = src.drawnRectLive
        dst.tabAlways = src.tabAlways
        dst.focusRingAlways = src.focusRingAlways
        dst.focusRingExclusions = src.focusRingExclusions
        dst.focusRingColor = src.focusRingColor
        dst.focusRingWidth = src.focusRingWidth
        dst.focusRingOffset = src.focusRingOffset
        dst.focusReturnKey = src.focusReturnKey
        dst.modalClickOutside = src.modalClickOutside
        dst.tabIndex = src.tabIndex
        dst.isDefaultButton = src.isDefaultButton
        dst.noFocusRing = src.noFocusRing
        dst.focusRequested = src.focusRequested
        dst.focusHighlightColor = src.focusHighlightColor
        dst.focusWithinRing = src.focusWithinRing
        dst.focusWithinKeyboard = src.focusWithinKeyboard
        dst.focusWithinFlat = src.focusWithinFlat
        dst.focusFollows = src.focusFollows
    }

    @inline(never)
    private static func copyColdA11yAndText<Parent>(
        from src: ElColdData<State>,
        to dst: ElColdData<Parent>
    ) {
        dst.textDecorations = src.textDecorations
        dst.clipAxes = src.clipAxes
        dst.imePurpose = src.imePurpose
        dst.caretBlinkEnabled = src.caretBlinkEnabled
        dst.helpAnchorKey = src.helpAnchorKey
        dst.fieldMenuDisabled = src.fieldMenuDisabled
        dst.fieldInputBudget = src.fieldInputBudget
        dst.fieldSubstitutions = src.fieldSubstitutions
        dst.fieldReturnInsertsNewline = src.fieldReturnInsertsNewline
        dst.trailingSpaceOnDoubleClick = src.trailingSpaceOnDoubleClick
        dst.caretStyle = src.caretStyle
        dst.textGeometryLines = src.textGeometryLines
        dst.trailingLastLine = src.trailingLastLine
        dst.a11yLabelStorage = src.a11yLabelStorage
        dst.a11yHelp = src.a11yHelp
        dst.helpWhenTruncated = src.helpWhenTruncated
        dst.helpSide = src.helpSide
        dst.helpOpen = src.helpOpen
        dst.a11ySelected = src.a11ySelected
        dst.a11yExpanded = src.a11yExpanded
        dst.a11yLevel = src.a11yLevel
        dst.itemSelected = src.itemSelected
        dst.a11yDescriptionStorage = src.a11yDescriptionStorage
        dst.a11yValue = src.a11yValue
        dst.largeContent = src.largeContent
        dst.a11yRange = src.a11yRange
        dst.a11yChecked = src.a11yChecked
        dst.a11yDisabled = src.a11yDisabled
        dst.isA11yHidden = src.isA11yHidden
        dst.a11yActiveDescendant = src.a11yActiveDescendant
        dst.a11yLabelledByStorage = src.a11yLabelledByStorage
        dst.a11yDescribedByStorage = src.a11yDescribedByStorage
        dst.a11yBusy = src.a11yBusy
        dst.a11yInvalid = src.a11yInvalid
        dst.a11yReadOnly = src.a11yReadOnly
        dst.a11ySorted = src.a11ySorted
        dst.a11yLive = src.a11yLive
        dst.a11yPosInSet = src.a11yPosInSet
        dst.a11yShortcutHint = src.a11yShortcutHint
        dst.a11yHref = src.a11yHref

        dst.richSpans = src.richSpans
        dst.textHighlights = src.textHighlights
        dst.textLinks = src.textLinks
        dst.liveText = src.liveText
        dst.liveTextLayout = src.liveTextLayout
        dst.freezeWhileSelected = src.freezeWhileSelected
        dst.placeholder = src.placeholder
        dst.placeholderColor = src.placeholderColor
        dst.placeholderFontBox = src.placeholderFontBox
        dst.outsideListDiscFontBox = src.outsideListDiscFontBox
        dst.wrapGreedy = src.wrapGreedy
        dst.byLine = src.byLine
        dst.caretColor = src.caretColor
        dst.selectionColor = src.selectionColor
        dst.iconPayload = src.iconPayload
        dst.imagePayload = src.imagePayload
        dst.pixelsPayload = src.pixelsPayload
        dst.pixelsFitMode = src.pixelsFitMode
        dst.surfacePayload = src.surfacePayload
        dst.surfacePlace = src.surfacePlace
        dst.gradient = src.gradient
        dst.borderSides = src.borderSides
        dst.dashedBorder = src.dashedBorder
    }

    @inline(never)
    private static func copyColdVisualAndMotionCore<Parent>(
        from src: ElColdData<State>,
        to dst: ElColdData<Parent>
    ) {
        dst.mask = src.mask
        dst.motionBlur = src.motionBlur
        dst.blendMode = src.blendMode
        dst.backdropColorMatrix = src.backdropColorMatrix
        dst.colorMatrix = src.colorMatrix
        dst.ignoresInvertColors = src.ignoresInvertColors
        dst.shadowOutside = src.shadowOutside
        dst.screenUnits = src.screenUnits
        dst.childExitOpacityMotionAnim = src.childExitOpacityMotionAnim
        dst.childExitMotionAnim = src.childExitMotionAnim
        dst.transitionOpacityMotionAnims = src.transitionOpacityMotionAnims
        dst.exitDelay = src.exitDelay
        dst.hasInstantEntrances = src.hasInstantEntrances
        dst.slant = src.slant
        dst.perspective = src.perspective
        dst.rotateYMotionAnim = src.rotateYMotionAnim
        dst.rotateXMotionAnim = src.rotateXMotionAnim
        dst.rotateY = src.rotateY
        dst.rotateX = src.rotateX
        dst.transform3D = src.transform3D
        dst.affine = src.affine
        dst.anchor = src.anchor
        dst.layoutAnim = src.layoutAnim
        dst.styleSpring = src.styleSpring
        dst.transition = src.transition
        dst.enterDelay = src.enterDelay
        dst.hasInstantChanges = src.hasInstantChanges
        dst.hasAnimatedChanges = src.hasAnimatedChanges
        dst.loopingSpec = src.loopingSpec
        dst.flightId = src.flightId
        dst.flightCrop = src.flightCrop
        dst.flightSpring = src.flightSpring
        dst.terminalGridPayload = src.terminalGridPayload
        dst.explicitDir = src.explicitDir
        dst.isUnmirrored = src.isUnmirrored
        dst.mirrorInRtl = src.mirrorInRtl
        dst.textDirByParagraph = src.textDirByParagraph
        dst.focusFillColor = src.focusFillColor
        dst.pressFocusesBelow = src.pressFocusesBelow
        dst.noWindowDrag = src.noWindowDrag
        dst.isImeCursor = src.isImeCursor
        dst.spellcheck = src.spellcheck
        dst.spellcheckSkippedRanges = src.spellcheckSkippedRanges
        dst.richStyle = src.richStyle
        dst.pillColors = src.pillColors
        dst.pillIconLookup = src.pillIconLookup
        dst.pillStyleLookup = src.pillStyleLookup
        dst.fieldSingleLine = src.fieldSingleLine
        dst.editAccessWithheld = src.editAccessWithheld
        dst.animateEditLayoutEnabled = src.animateEditLayoutEnabled
        dst.isIconOneColor = src.isIconOneColor
        dst.iconRotation = src.iconRotation
        dst.isWidthLeads = src.isWidthLeads
        dst.holdLandingWidthEnabled = src.holdLandingWidthEnabled
        dst.paintContain = src.paintContain
        dst.motionSnapsEnabled = src.motionSnapsEnabled
        dst.isRaised = src.isRaised
        dst.offsetMotionAnim = src.offsetMotionAnim
        dst.opacityMotionAnim = src.opacityMotionAnim
        dst.scaleMotionAnim = src.scaleMotionAnim
        dst.rotateMotionAnim = src.rotateMotionAnim
        dst.blurMotionOverride = src.blurMotionOverride
        dst.textCaseValue = src.textCaseValue
        dst.spanRings = src.spanRings
        dst.advanceInRun = src.advanceInRun
        dst.isTruncateFadeEnabled = src.isTruncateFadeEnabled
        dst.truncateFadeEm = src.truncateFadeEm
        dst.isolates = src.isolates
        dst.liveBindings = src.liveBindings
        dst.kitFilterKeys = src.kitFilterKeys
        dst.drawMark = src.drawMark
    }

    @inline(never)
    private static func copyColdWave1VisualAndScroll<Parent>(
        from src: ElColdData<State>,
        to dst: ElColdData<Parent>,
        lifter: HandlerLifter<State, Parent>
    ) {
        // Wave 1A/1B cold properties: paint / visual / icon / image / scroll / virtual
        // Note: `inlineBoxes` children are lifted iteratively by `liftHandlers`.
        dst.cutoutCircles = src.cutoutCircles
        dst.iconStrokeScale = src.iconStrokeScale
        dst.effectAppliesOpacity = src.effectAppliesOpacity
        dst.lineFills = src.lineFills
        dst.spanBoxes = src.spanBoxes
        dst.textIndent = src.textIndent
        dst.textAlignY = src.textAlignY
        dst.linkCursor = src.linkCursor
        dst.linkMenuEnabled = src.linkMenuEnabled
        dst.selectionEnabled = src.selectionEnabled
        dst.pixelsTint = src.pixelsTint
        dst.imageFilter = src.imageFilter
        dst.pixelsWrap = src.pixelsWrap
        dst.webImageUrl = src.webImageUrl
        dst.imageMenu = src.imageMenu
        dst.hoverFill = src.hoverFill
        dst.pressFill = src.pressFill
        dst.hoverBorder = src.hoverBorder
        dst.pressBorder = src.pressBorder
        dst.hoverTracksBounds = src.hoverTracksBounds
        dst.hoverTargetOnly = src.hoverTargetOnly
        dst.hoverGroupPointer = src.hoverGroupPointer
        dst.noScrollAnchor = src.noScrollAnchor
        dst.virtualOverscan = src.virtualOverscan
        dst.virtualVisibleInset = src.virtualVisibleInset
        dst.virtualRowsAppendOnly = src.virtualRowsAppendOnly
        dst.virtualSelectedRow = src.virtualSelectedRow
        if let window = src.virtualItemsSource?.window {
            let valid = lifter.isValid, read = lifter.get, write = lifter.set
            dst.virtualItemsSource = AnyVirtualItems(window: window.map {
                $0.liftHandlers(isValid: valid, get: read, set: write)
            })
        } else if let items = src.virtualItemsSource {
            dst.virtualItemsSource = AnyVirtualItems(
                LiftedVirtualItems<State, Parent>(
                    source: items,
                    isValid: lifter.isValid,
                    get: lifter.get,
                    set: lifter.set
                )
            )
        }
        dst.positionedTextPayload = src.positionedTextPayload
        dst.shapeBuilder = src.shapeBuilder
        dst.isHairline = src.isHairline
        dst.systemMaterialParams = src.systemMaterialParams
        dst.windowResizeEdge = src.windowResizeEdge
        dst.optionAsAltMode = src.optionAsAltMode
        dst.userData = src.userData
        dst.rideBottomMinTop = src.rideBottomMinTop
    }

    @inline(never)
    private static func copyColdWave1MotionInputAndA11y<Parent>(
        from src: ElColdData<State>,
        to dst: ElColdData<Parent>,
        lifter: HandlerLifter<State, Parent>
    ) {
        // Wave 1A/1B cold properties: motion
        dst.liveRotationBinding = src.liveRotationBinding
        dst.liveRangeValueBinding = src.liveRangeValueBinding
        dst.pressOffset = src.pressOffset
        dst.loopTimesCount = src.loopTimesCount
        dst.frameMotionAnim = src.frameMotionAnim
        dst.transitionMotionAnims = src.transitionMotionAnims
        dst.matchedMotionAnim = src.matchedMotionAnim
        dst.pressMotionAnims = src.pressMotionAnims
        dst.pressMotionIsDefault = src.pressMotionIsDefault
        dst.groupMotionAnims = src.groupMotionAnims
        dst.groupFocusKey = src.groupFocusKey
        dst.hoverMotionIsDefault = src.hoverMotionIsDefault
        dst.enterInInstant = src.enterInInstant
        dst.matchedInPlace = src.matchedInPlace
        dst.interpolateMatchedClip = src.interpolateMatchedClip

        // Wave 1A/1B cold properties: input / focus / touch / tooltip / modal
        dst.directionalFocus = src.directionalFocus
        dst.focusRingFor = src.focusRingFor
        dst.focusRingRadius = src.focusRingRadius
        dst.keyboardFocusOnly = src.keyboardFocusOnly
        dst.focusBorderColor = src.focusBorderColor
        dst.pressOnReturn = src.pressOnReturn
        dst.hoverPassesBelow = src.hoverPassesBelow
        dst.wheelDismissBelow = src.wheelDismissBelow
        dst.touchDragHorizontal = src.touchDragHorizontal
        dst.claimsDragAxis = src.claimsDragAxis
        dst.caretBrowsing = src.caretBrowsing
        dst.caretRowStops = src.caretRowStops
        dst.modalWheelOutside = src.modalWheelOutside
        dst.modalSecondaryRepost = src.modalSecondaryRepost
        dst.modalTrap = src.modalTrap
        dst.helpDelaySeconds = src.helpDelaySeconds
        dst.helpKeyChips = src.helpKeyChips
        dst.revealCaretOnFocus = src.revealCaretOnFocus
        dst.lineHomeEnd = src.lineHomeEnd
        dst.inputMode = src.inputMode
        dst.enterKeyHint = src.enterKeyHint
        dst.autofill = src.autofill
        dst.pillImageLookup = src.pillImageLookup
        dst.pillInlineImageLookup = src.pillInlineImageLookup
        dst.pillCopyTextLookup = src.pillCopyTextLookup
        dst.dragSelectionEnabled = src.dragSelectionEnabled

        // Wave 1A/1B cold properties: ARIA / A11y
        dst.a11yRoleDescriptionStorage = src.a11yRoleDescriptionStorage
        dst.a11yAriaDisabled = src.a11yAriaDisabled
        dst.a11yMultiselectable = src.a11yMultiselectable
        dst.a11yRequired = src.a11yRequired
        dst.a11yHasPopup = src.a11yHasPopup
        dst.a11yOrientation = src.a11yOrientation
        dst.a11yAutoComplete = src.a11yAutoComplete
        dst.a11yCurrent = src.a11yCurrent
        dst.a11yControls = src.a11yControls
        dst.a11yOwns = src.a11yOwns
        dst.a11yListStart = src.a11yListStart
        dst.a11yTestId = src.a11yTestId
        dst.a11yRowCount = src.a11yRowCount
        dst.a11yColumnCount = src.a11yColumnCount
        dst.a11yRowIndex = src.a11yRowIndex
        dst.a11yColumnIndex = src.a11yColumnIndex
        dst.a11yUnselectable = src.a11yUnselectable

        // Runtime extras (including selection-change handler and a11y delegate boxes)
        if lifter.visualOnly, let colors = src.compactSpans {
            dst.runtimeExtras["compactColorSpans"] = colors
        }
        if !lifter.visualOnly && !src.runtimeExtras.isEmpty {
            var extras = src.runtimeExtras
            lifter.liftDragExtras(&extras)
            if let label = extras["virtualRowLabels"] as? (State, Int) -> String {
                let lifted: (Parent, Int) -> String = { [isValid = lifter.isValid, get = lifter.get] _, index in
                    guard isValid(), let child = get() else { return "" }
                    return label(child, index)
                }
                extras["virtualRowLabels"] = lifted
            }
            if let report = extras["scroll.snapReport"] as? (inout State, String?) -> Bool {
                let mapped: (inout Parent, String?) -> Bool = {
                    [isValid = lifter.isValid, get = lifter.get, set = lifter.set] _, key in
                    guard isValid(), var child = get() else { return false }
                    let changed = report(&child, key)
                    set(child)
                    return changed
                }
                extras["scroll.snapReport"] = mapped
            }
            for key in ["virtualRowHeights", "virtualRowEstimates"] {
                if let height = extras[key] as? (State, Int) -> Float? {
                    let read: (Parent, Int) -> Float? = { [isValid = lifter.isValid, get = lifter.get] _, index in
                        guard isValid(), let child = get() else { return nil }
                        return height(child, index)
                    }
                    extras[key] = read
                }
            }
            if let mapped = El<State>.liftSelectionChangeBox(
                to: Parent.self,
                from: extras[El<State>.onSelectionChangeExtraKey],
                isValid: lifter.isValid,
                get: lifter.get,
                set: lifter.set
            ) {
                extras[El<Parent>.onSelectionChangeExtraKey] = mapped
            }
            if let mappedDelegate = El<State>.liftA11yActionDelegateBox(
                to: Parent.self,
                from: extras[El<State>.a11yDelegateExtraKey],
                isValid: lifter.isValid,
                get: lifter.get,
                set: lifter.set
            ) {
                extras[El<Parent>.a11yDelegateExtraKey] = mappedDelegate
            }
            dst.runtimeExtras = extras
        }
    }

    @inline(never)
    private static func liftHandlersBox<Parent>(
        from srcBox: ElHandlersBox<State>,
        into out: inout El<Parent>,
        savedFieldSingleLine: Bool?,
        lifter: HandlerLifter<State, Parent>
    ) {
        let dstBox = ElHandlersBox<Parent>(ElementHandlers<Parent>())
        var hasHandler = false

        dstBox.value.onAnimComplete = lifter.wrap2(srcBox.value.onAnimComplete, &hasHandler)
        liftPointerAndDropHandlers(from: srcBox, into: dstBox, hasHandler: &hasHandler, lifter: lifter)
        liftInputAndScrollHandlers(from: srcBox, into: dstBox, hasHandler: &hasHandler, lifter: lifter)
        liftWave1Handlers(from: srcBox, into: dstBox, hasHandler: &hasHandler, lifter: lifter)

        if hasHandler {
            out.handlers = dstBox.value
        }
        if let savedFieldSingleLine {
            out.isSingleLineInput = savedFieldSingleLine
        }
    }

    @inline(never)
    private static func liftDropSpec<Parent>(
        _ drop: DropSpec<State>,
        lifter: HandlerLifter<State, Parent>
    ) -> DropSpec<Parent> {
        let isValid = lifter.isValid, get = lifter.get
        var ignored = false
        let liftedAcceptsDrag: ((Parent, DropInfo) -> Bool)? = drop.acceptsDrag.map { fn in
            { _, info in
                guard isValid(), let child = get() else { return false }
                return fn(child, info)
            }
        }
        let liftedFeedback: ((Parent, DropInfo) -> DropFeedback)? = drop.dropFeedback.map { fn in
            { _, info in
                guard isValid(), let child = get() else { return DropFeedback.none() }
                return fn(child, info)
            }
        }
        return DropSpec<Parent>(
            accepts: drop.accepts,
            acceptsDrag: liftedAcceptsDrag,
            dropFeedback: liftedFeedback,
            onDropFiles: lifter.wrap1(drop.onDropFiles, &ignored),
            onDropText: lifter.wrap1(drop.onDropText, &ignored),
            onDropHover: lifter.wrap1(drop.onDropHover, &ignored),
            onDropHoverWithin: lifter.wrap1(drop.onDropHoverWithin, &ignored),
            onDropMove: lifter.wrap1(drop.onDropMove, &ignored),
            onDropMoveWithin: lifter.wrap1(drop.onDropMoveWithin, &ignored),
            onDropRejected: lifter.wrap1(drop.onDropRejected, &ignored),
            onDropRejectedHover: lifter.wrap1(drop.onDropRejectedHover, &ignored)
        )
    }

    @inline(never)
    private static func liftPointerAndDropHandlers<Parent>(
        from srcBox: ElHandlersBox<State>,
        into dstBox: ElHandlersBox<Parent>,
        hasHandler: inout Bool,
        lifter: HandlerLifter<State, Parent>
    ) {
        let isValid = lifter.isValid, get = lifter.get
        dstBox.value.onClick = lifter.wrap(srcBox.value.onClick, &hasHandler)
        dstBox.value.onPressingChange = lifter.wrap1(srcBox.value.onPressingChange, &hasHandler)
        for entry in srcBox.value.modifiedPresses {
            if let action = lifter.wrap(entry.handler.action(), &hasHandler) {
                dstBox.value.modifiedPresses.append(ModifiedPress(mods: entry.mods, handler: TxHandler(action)))
            }
        }
        dstBox.value.onClickPress = lifter.wrap1(srcBox.value.onClickPress, &hasHandler)
        dstBox.value.onDoubleClick = lifter.wrap(srcBox.value.onDoubleClick, &hasHandler)
        dstBox.value.onSecondaryClick = lifter.wrap1(srcBox.value.onSecondaryClick, &hasHandler)
        if let menu = srcBox.value.systemContextMenu {
            let call: (inout State, String, inout Tx) -> Void = menu.onAction.call
            if let action = lifter.wrap1(call, &hasHandler) {
                dstBox.value.systemContextMenu = SystemContextMenuSpec(build: .new { (_: Parent) in
                    guard isValid(), let child = get() else { return PopupMenu() }
                    return menu.build.call(child)
                }, onAction: .new(action))
            }
        }
        dstBox.value.onMiddlePress = lifter.wrap(srcBox.value.onMiddlePress, &hasHandler)
        dstBox.value.onPointerDown = lifter.wrap1(srcBox.value.onPointerDown, &hasHandler)
        dstBox.value.onPointerUp = lifter.wrap1(srcBox.value.onPointerUp, &hasHandler)
        dstBox.value.onPointerMove = lifter.wrap1(srcBox.value.onPointerMove, &hasHandler)
        dstBox.value.onHover = lifter.wrap1(srcBox.value.onHover, &hasHandler)
        dstBox.value.onHoverChange = lifter.wrap1(srcBox.value.onHoverChange, &hasHandler)
        #if DEBUG
        dstBox.value.registrationSites = srcBox.value.registrationSites
        #endif
        if srcBox.value.hoverDelay != (0, 0) {
            hasHandler = true
            dstBox.value.hoverDelay = srcBox.value.hoverDelay
        }
        dstBox.value.onDrag = lifter.wrap1(srcBox.value.onDrag, &hasHandler)
        if let fn = srcBox.value.mutableDrag {
            let isValid = lifter.isValid, get = lifter.get, set = lifter.set
            dstBox.value.mutableDrag = { _, drag, tx in
                guard isValid(), var child = get() else { return }
                fn(&child, &drag, &tx)
                set(child)
            }
        }
        dstBox.value.onDragEnd = lifter.wrap1(srcBox.value.onDragEnd, &hasHandler)
        if let drop = srcBox.value.drop {
            hasHandler = true
            dstBox.value.drop = liftDropSpec(drop, lifter: lifter)
        }
        if let handles = srcBox.value.dropFileHandles {
            hasHandler = true
            var lifted = DropFileHandlesSpec<Parent>(
                onDropFileHandles: lifter.wrap1(handles.onDropFileHandles, &hasHandler),
                onDropRejectedFileHandles: lifter.wrap1(handles.onDropRejectedFileHandles, &hasHandler)
            )
            lifted.pathDrop = lifter.wrap1(handles.pathDrop, &hasHandler)
            lifted.pathReject = lifter.wrap1(handles.pathReject, &hasHandler)
            dstBox.value.dropFileHandles = lifted
        }
        if let dragOut = srcBox.value.dragOut {
            hasHandler = true
            dstBox.value.dragOut = { _ in
                guard isValid(), let child = get() else { return nil }
                return dragOut(child)
            }
        }
        if let thresh = srcBox.value.dragThreshold {
            hasHandler = true
            dstBox.value.dragThreshold = thresh
        }
        if srcBox.value.touchAtOnce {
            hasHandler = true
            dstBox.value.touchAtOnce = true
        }
        if srcBox.value.controlClickPresses {
            hasHandler = true
            dstBox.value.controlClickPresses = true
        }
        if srcBox.value.pressOnDown {
            hasHandler = true
            dstBox.value.pressOnDown = true
        }
        dstBox.value.onDragStart = lifter.wrap(srcBox.value.onDragStart, &hasHandler)
        dstBox.value.onDragOutEnd = lifter.wrap1(srcBox.value.onDragOutEnd, &hasHandler)
        dstBox.value.onKey = lifter.wrapBool1(srcBox.value.onKey, &hasHandler)
        if let spec = srcBox.value.keymap {
            hasHandler = true
            var lifted = ElementKeymap()
            lifted.context = spec.context
            for (id, action) in spec.actions {
                lifted.set(id, .any { tx in
                    guard isValid(), var child = get() else { return false }
                    let handled = action.call(&child, &tx)
                    lifter.set(child)
                    return handled
                })
            }
            dstBox.value.keymap = lifted
        }
        dstBox.value.onKeyUp = lifter.wrapBool1(srcBox.value.onKeyUp, &hasHandler)
        dstBox.value.onPhysicalInput = lifter.wrapBool1(srcBox.value.onPhysicalInput, &hasHandler)
        dstBox.value.onLongPress = lifter.wrap1(srcBox.value.onLongPress, &hasHandler)
        dstBox.value.longPressDelay = srcBox.value.longPressDelay
        dstBox.value.clickSlop = srcBox.value.clickSlop
        if let fn = srcBox.value.onLongPressDrag {
            hasHandler = true
            let isValid = lifter.isValid, get = lifter.get, set = lifter.set
            dstBox.value.onLongPressDrag = { _, drag, tx in
                guard isValid(), var child = get() else { return }
                fn(&child, &drag, &tx)
                set(child)
            }
        }
        dstBox.value.gestureArenaSetup = srcBox.value.gestureArenaSetup
        dstBox.value.onGestureArena = lifter.wrap1(srcBox.value.onGestureArena, &hasHandler)
        dstBox.value.onTouch = lifter.wrapBool1(srcBox.value.onTouch, &hasHandler)
        dstBox.value.onWheel = lifter.wrapBool1(srcBox.value.onWheel, &hasHandler)
        dstBox.value.onMagnify = lifter.wrapBool1(srcBox.value.onMagnify, &hasHandler)
        dstBox.value.onButton = lifter.wrapBool1(srcBox.value.onButton, &hasHandler)
        dstBox.value.onRotate = lifter.wrapBool1(srcBox.value.onRotate, &hasHandler)
        dstBox.value.onSmartMagnify = lifter.wrapBool2(srcBox.value.onSmartMagnify, &hasHandler)
        if let buttons = srcBox.value.pointerButtons {
            hasHandler = true
            dstBox.value.pointerButtons = buttons
        }
    }

    @inline(never)
    private static func liftInputAndScrollHandlers<Parent>(
        from srcBox: ElHandlersBox<State>,
        into dstBox: ElHandlersBox<Parent>,
        hasHandler: inout Bool,
        lifter: HandlerLifter<State, Parent>
    ) {
        let isValid = lifter.isValid, get = lifter.get, set = lifter.set
        if let lens = srcBox.value.modelEditLens {
            hasHandler = true
            dstBox.value.editLens = (
                get: { _ in
                    guard isValid(), let child = get() else { return TextEdit() }
                    return lens.get(child)
                },
                set: { _, updated in
                    guard isValid(), var child = get() else { return }
                    lens.set(&child, updated)
                    set(child)
                }
            )
        }
        dstBox.value.fieldInputBudget = srcBox.value.fieldInputBudget
        dstBox.value.fieldSubstitutionSource = srcBox.value.fieldSubstitutionSource
        dstBox.value.fieldReturnInsertsNewline = srcBox.value.fieldReturnInsertsNewline
        if let available = srcBox.value.editIsAvailable {
            hasHandler = true
            dstBox.value.editIsAvailable = { _ in
                guard isValid(), let child = get() else { return false }
                return available(child)
            }
        }
        dstBox.value.onInputPress = lifter.wrapBool1(srcBox.value.onInputPress, &hasHandler)
        dstBox.value.onInputKey = lifter.wrapBool1(srcBox.value.onInputKey, &hasHandler)
        dstBox.value.onInputChange = lifter.wrapBool1(srcBox.value.onInputChange, &hasHandler)
        dstBox.value.onTextChange = lifter.wrap1(srcBox.value.onTextChange, &hasHandler)
        dstBox.value.onTextSubmit = lifter.wrap1(srcBox.value.onTextSubmit, &hasHandler)
        dstBox.value.onLink = lifter.wrap1(srcBox.value.onLink, &hasHandler)
        dstBox.value.onLinkSecondary = lifter.wrap2(srcBox.value.onLinkSecondary, &hasHandler)
        dstBox.value.onPillSecondary = lifter.wrapBool2(srcBox.value.onPillSecondary, &hasHandler)
        dstBox.value.modalDismiss = lifter.wrap(srcBox.value.modalDismiss, &hasHandler)
        dstBox.value.onEscape = lifter.wrap(srcBox.value.onEscape, &hasHandler)
        dstBox.value.onBackGesture = lifter.wrapBool1(srcBox.value.onBackGesture, &hasHandler)
        if let handler = srcBox.value.onMagicTap {
            hasHandler = true
            dstBox.value.onMagicTap = { _, tx in
                guard isValid(), var child = get() else { return false }
                let result = handler(&child, &tx)
                set(child)
                return result
            }
        }
        dstBox.value.onStep = lifter.wrap1(srcBox.value.onStep, &hasHandler)
        dstBox.value.onStepLimit = lifter.wrap1(srcBox.value.onStepLimit, &hasHandler)
        if let near = srcBox.value.nearTopReport {
            hasHandler = true
            dstBox.value.nearTopReport = (threshold: near.threshold, handler: { _, value in
                guard isValid(), var child = get() else { return false }
                let changed = near.handler(&child, value)
                set(child)
                return changed
            })
        }
        if let report = srcBox.value.atBottomReport {
            hasHandler = true
            dstBox.value.atBottomReport = { _, at in
                guard isValid(), var child = get() else { return false }
                let changed = report(&child, at)
                set(child)
                return changed
            }
        }
        if let far = srcBox.value.farFromBottomReport {
            hasHandler = true
            dstBox.value.farFromBottomReport = (min: far.min, frameKey: far.frameKey, handler: { _, isFar in
                guard isValid(), var child = get() else { return false }
                let changed = far.handler(&child, isFar)
                set(child)
                return changed
            })
        }
        if let onScrollOffset = srcBox.value.onScrollOffset {
            hasHandler = true
            dstBox.value.onScrollOffset = onScrollOffset
            dstBox.value.onScrollOffsetToken = srcBox.value.onScrollOffsetToken
        }
        dstBox.value.onScroll = lifter.wrap1(srcBox.value.onScroll, &hasHandler)
        if let chrome = srcBox.value.scrollChrome {
            hasHandler = true
            dstBox.value.scrollChrome = chrome
        }
        if let onVisibleRows = srcBox.value.onVisibleRows {
            hasHandler = true
            dstBox.value.onVisibleRows = { _, range in
                guard isValid(), var child = get() else { return false }
                let dirty = onVisibleRows(&child, range)
                set(child)
                return dirty
            }
        }
        if let onFullyVisibleRows = srcBox.value.onFullyVisibleRows {
            hasHandler = true
            dstBox.value.onFullyVisibleRows = { _, range in
                guard isValid(), var child = get() else { return false }
                let dirty = onFullyVisibleRows(&child, range)
                set(child)
                return dirty
            }
        }
        if let onVisibleRowsDetail = srcBox.value.onVisibleRowsDetail {
            hasHandler = true
            dstBox.value.onVisibleRowsDetail = { _, range in
                guard isValid(), var child = get() else { return false }
                let dirty = onVisibleRowsDetail(&child, range)
                set(child)
                return dirty
            }
        }
        dstBox.value.onDrawnLayout = lifter.wrap1(srcBox.value.onDrawnLayout, &hasHandler)
        dstBox.value.onVisible = lifter.wrap1(srcBox.value.onVisible, &hasHandler)
        if let observer = srcBox.value.onIntersection,
           let handler = lifter.wrap1(observer.handler, &hasHandler) {
            dstBox.value.onIntersection = IntersectionObserver(observer.spec, handler)
        }
        dstBox.value.onPaste = lifter.wrap1(srcBox.value.onPaste, &hasHandler)
        dstBox.value.onPasteContent = lifter.wrap1(srcBox.value.onPasteContent, &hasHandler)
        dstBox.value.onInputPaste = lifter.wrapBool1(srcBox.value.onInputPaste, &hasHandler)
        dstBox.value.onLayout = lifter.wrap1(srcBox.value.onLayout, &hasHandler)
        dstBox.value.onLayoutExact = srcBox.value.onLayoutExact
        dstBox.value.onScreenLayout = lifter.wrap1(srcBox.value.onScreenLayout, &hasHandler)
        if let drawnRectUpdate = srcBox.value.drawnRectUpdate {
            hasHandler = true
            dstBox.value.drawnRectUpdate = drawnRectUpdate
            dstBox.value.drawnRectSink = srcBox.value.drawnRectSink
        }
        dstBox.value.onBackgroundPress = lifter.wrap1(srcBox.value.onBackgroundPress, &hasHandler)
        if let enabled = srcBox.value.onSpellcheckEnabled {
            hasHandler = true
            dstBox.value.onSpellcheckEnabled = enabled
        }
        dstBox.value.onSpellcheck = lifter.wrap1(srcBox.value.onSpellcheck, &hasHandler)
        dstBox.value.onSpellcheckLanguages = lifter.wrap1(srcBox.value.onSpellcheckLanguages, &hasHandler)
    }

    @inline(never)
    private static func liftWave1Handlers<Parent>(
        from srcBox: ElHandlersBox<State>,
        into dstBox: ElHandlersBox<Parent>,
        hasHandler: inout Bool,
        lifter: HandlerLifter<State, Parent>
    ) {
        let isValid = lifter.isValid, get = lifter.get, set = lifter.set
        // Wave 1A/1B handler slots
        dstBox.value.onFocusLost = lifter.wrap(srcBox.value.onFocusLost, &hasHandler)
        dstBox.value.onFocusChange = lifter.wrap1(srcBox.value.onFocusChange, &hasHandler)
        dstBox.value.onFocusWithinChange = lifter.wrap1(srcBox.value.onFocusWithinChange, &hasHandler)
        dstBox.value.onKeyPreview = lifter.wrapBool1(srcBox.value.onKeyPreview, &hasHandler)
        dstBox.value.keyLayer = lifter.wrapBool1(srcBox.value.keyLayer, &hasHandler)
        dstBox.value.keyLayerUp = lifter.wrapBool1(srcBox.value.keyLayerUp, &hasHandler)
        if !srcBox.value.menuKeys.isEmpty {
            dstBox.value.menuBarKey = lifter.wrapBool1(srcBox.value.menuBarKey, &hasHandler)
            dstBox.value.menuShortcut = lifter.wrapBool1(srcBox.value.menuShortcut, &hasHandler)
            dstBox.value.menuShortcutFallback = lifter.wrapBool1(srcBox.value.menuShortcutFallback, &hasHandler)
        }
        dstBox.value.onAnyPress = lifter.wrap2(srcBox.value.onAnyPress, &hasHandler)
        if !srcBox.value.edgeDrags.isEmpty {
            hasHandler = true
            var liftedEdges: [SwipeEdge: (width: Float, handler: (inout Parent, inout Drag, inout Tx) -> Void)] = [:]
            liftedEdges.reserveCapacity(srcBox.value.edgeDrags.count)
            for (edge, entry) in srcBox.value.edgeDrags {
                let fn = entry.handler
                liftedEdges[edge] = (width: entry.width, handler: { _, drag, tx in
                    guard isValid(), var child = get() else { return }
                    fn(&child, &drag, &tx)
                    set(child)
                })
            }
            dstBox.value.edgeDrags = liftedEdges
        }
        dstBox.value.onMount = lifter.wrap(srcBox.value.onMount, &hasHandler)
        dstBox.value.onSetValue = lifter.wrap1(srcBox.value.onSetValue, &hasHandler)
        if let onInputCopy = srcBox.value.onInputCopy {
            hasHandler = true
            dstBox.value.onInputCopy = { _, isCut, tx in
                guard isValid(), var child = get() else { return nil }
                let content = onInputCopy(&child, isCut, &tx)
                set(child)
                return content
            }
        }
        dstBox.value.onInputSelection = lifter.wrap(srcBox.value.onInputSelection, &hasHandler)
        dstBox.value.onPillPress = lifter.wrapBool2(srcBox.value.onPillPress, &hasHandler)
        dstBox.value.onLinkHover = lifter.wrap2(srcBox.value.onLinkHover, &hasHandler)
        dstBox.value.onLinkFocus = lifter.wrap2(srcBox.value.onLinkFocus, &hasHandler)
        if let fieldMenu = srcBox.value.onFieldMenu {
            hasHandler = true
            dstBox.value.onFieldMenu = (
                build: { _, ctx, menu in
                    guard isValid(), var child = get() else { return menu }
                    let built = fieldMenu.build(&child, ctx, menu)
                    set(child)
                    return built
                },
                onPick: { _, id, ctx, tx in
                    guard isValid(), var child = get() else { return }
                    fieldMenu.onPick(&child, id, ctx, &tx)
                    set(child)
                }
            )
        }
        if !srcBox.value.onA11yActions.isEmpty {
            hasHandler = true
            dstBox.value.onA11yActions = srcBox.value.onA11yActions.map { entry in
                let fn = entry.handler
                return (
                    name: entry.name,
                    label: entry.label,
                    handler: { _, tx in
                        guard isValid(), var child = get() else { return }
                        fn(&child, &tx)
                        set(child)
                    }
                )
            }
        }
        dstBox.value.pointerLockHandler = lifter.wrap1(srcBox.value.pointerLockHandler, &hasHandler)
        if let onPathBind = srcBox.value.onPathBind {
            hasHandler = true
            dstBox.value.onPathBind = { path, parentBind in
                var childBind = PathBind<State>()
                onPathBind(path, &childBind)
                if let chrome = childBind.scrollChrome { parentBind.scrollChrome = chrome }
                if let move = childBind.onPointerMove {
                    parentBind.onPointerMoveAny(move)
                }
                if let hover = childBind.onHoverChange {
                    parentBind.onHoverChangeAny(hover)
                    #if DEBUG
                    parentBind.hoverSite = childBind.hoverSite
                    #endif
                }
                if let scroll = childBind.onScrollOffset {
                    parentBind.onScrollOffset(scroll)
                }
                for childEl in childBind.children {
                    parentBind.child(childEl.liftHandlers(isValid: isValid, get: get, set: set))
                }
            }
        }
    }
}
