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

extension El {
    /// Converts `El<State>` (with handlers over `State`) into `El<Parent>` whose handlers
    /// safely read and mutate the child state provided by `(get, set)` while `isValid()` holds.
    internal func liftHandlers<Parent>(
        isValid: @escaping () -> Bool,
        get: @escaping () -> State?,
        set: @escaping (State) -> Void
    ) -> El<Parent> {
        var out = El<Parent>(direction: layout.direction)
        out.storageKeyId = storageKeyId
        if let authoredByteExactKey { out.authoredByteExactKey = authoredByteExactKey }
        out.role = role
        out.layout = layout

        // Hot properties
        out.plainText = plainText
        out.textStyle = textStyle
        out.textColor = textColor
        out.shapes = shapes
        out.background = background
        out.borderColor = borderColor
        out.borderWidth = borderWidth
        out.corners = corners
        out.shadows = shadows
        out.opacity = opacity
        out.scale = scale
        out.rotate = rotate
        out.origin = origin
        out.offset = offset
        out.blur = blur
        out.backdropBlur = backdropBlur
        out.zIndex = zIndex
        out.isolatedLayer = isolatedLayer
        out.focusable = focusable
        out.focusOptOut = focusOptOut
        out.autofocus = autofocus
        out.focusGroup = focusGroup
        out.isModal = isModal
        out.isInert = isInert
        out.isHit = isHit
        out.isSecure = isSecure
        out.revealedOverride = revealedOverride

        // Cold properties: copy directly when `_cold` is allocated so no Wave 1A/1B field is ever dropped.
        var savedFieldSingleLine: Bool? = nil
        if let src = _cold {
            let dst = out.ensureCold()
            dst.fixedUnifiedLineKind = src.fixedUnifiedLineKind
            dst.pixelSnapEnabled = src.pixelSnapEnabled
            dst.clipRadius = src.clipRadius
            dst.clipCorners = src.clipCorners
            dst.clipFade = src.clipFade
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
            if let rows = src.virtualRowsSource {
                dst.virtualRowsSource = VirtualRowSource<Parent>(
                    count: rows.count,
                    key: { _, index in
                        guard isValid(), let child = get() else { return "vrow-\(index)" }
                        return rows.key(child, index)
                    },
                    build: { _, index in
                        guard isValid(), let child = get() else { return El<Parent>() }
                        return rows.build(child, index).liftHandlers(isValid: isValid, get: get, set: set)
                    }
                )
            }
            dst.authoredByteExactKey = src.authoredByteExactKey
            dst.virtualRowsVersion = src.virtualRowsVersion
            dst.focusSelected = src.focusSelected
            dst.revealSelected = src.revealSelected

            dst.hoverBg = src.hoverBg
            dst.pressBg = src.pressBg
            dst.pressColor = src.pressColor
            dst.pressScaleFactor = src.pressScaleFactor
            dst.isHoverGroup = src.isHoverGroup
            dst.hoverGroupShare = src.hoverGroupShare
            dst.isHoverAlone = src.isHoverAlone
            dst.hoverMotion = src.hoverMotion
            dst.hoverWithin = src.hoverWithin
            dst.groupOpacity = src.groupOpacity
            dst.groupColor = src.groupColor
            dst.isDissolve = src.isDissolve
            dst.drawnRectLive = src.drawnRectLive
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
            dst.optionAsAlt = src.optionAsAlt
            dst.spellcheck = src.spellcheck
            dst.richStyle = src.richStyle
            dst.pillColors = src.pillColors
            dst.pillIconLookup = src.pillIconLookup
            dst.pillStyleLookup = src.pillStyleLookup
            dst.fieldSingleLine = src.fieldSingleLine
            savedFieldSingleLine = src.fieldSingleLine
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

            // Wave 1A/1B cold properties: paint / visual / icon / image / scroll / virtual
            dst.cutoutCircles = src.cutoutCircles
            dst.iconStrokeScale = src.iconStrokeScale
            dst.effectAppliesOpacity = src.effectAppliesOpacity
            dst.lineFills = src.lineFills
            if let boxes = src.inlineBoxes {
                dst.inlineBoxes = boxes.map { item in
                    (
                        offset: item.offset,
                        slot: item.slot,
                        child: item.child.liftHandlers(isValid: isValid, get: get, set: set)
                    )
                }
            }
            dst.spanBoxes = src.spanBoxes
            dst.overlines = src.overlines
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
            dst.hoverGroupPointer = src.hoverGroupPointer
            dst.noScrollAnchor = src.noScrollAnchor
            dst.virtualOverscan = src.virtualOverscan
            dst.virtualRowsAppendOnly = src.virtualRowsAppendOnly
            dst.virtualSelectedRow = src.virtualSelectedRow
            if let items = src.virtualItemsSource {
                dst.virtualItemsSource = AnyVirtualItems(
                    LiftedVirtualItems<State, Parent>(
                        source: items,
                        isValid: isValid,
                        get: get,
                        set: set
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
            dst.caretBrowsing = src.caretBrowsing
            dst.modalWheelOutside = src.modalWheelOutside
            dst.modalSecondaryRepost = src.modalSecondaryRepost
            dst.modalTrap = src.modalTrap
            dst.helpDelaySeconds = src.helpDelaySeconds
            dst.helpKeyChips = src.helpKeyChips
            dst.revealCaretOnFocus = src.revealCaretOnFocus
            dst.lineHomeEnd = src.lineHomeEnd
            dst.inputMode = src.inputMode
            dst.autofill = src.autofill
            dst.pillImageLookup = src.pillImageLookup
            dst.pillInlineImageLookup = src.pillInlineImageLookup
            dst.pillCopyTextLookup = src.pillCopyTextLookup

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
            dst.a11yRowCount = src.a11yRowCount
            dst.a11yColumnCount = src.a11yColumnCount
            dst.a11yRowIndex = src.a11yRowIndex
            dst.a11yColumnIndex = src.a11yColumnIndex
            dst.a11yUnselectable = src.a11yUnselectable

            // Runtime extras (including selection-change handler box)
            if !src.runtimeExtras.isEmpty {
                var extras = src.runtimeExtras
                if let mapped = El<State>.liftSelectionChangeBox(
                    to: Parent.self,
                    from: extras[El<State>.onSelectionChangeExtraKey],
                    isValid: isValid,
                    get: get,
                    set: set
                ) {
                    extras[El<Parent>.onSelectionChangeExtraKey] = mapped
                }
                if let mappedDelegate = El<State>.liftA11yActionDelegateBox(
                    to: Parent.self,
                    from: extras[El<State>.a11yDelegateExtraKey],
                    isValid: isValid,
                    get: get,
                    set: set
                ) {
                    extras[El<Parent>.a11yDelegateExtraKey] = mappedDelegate
                }
                dst.runtimeExtras = extras
            }
        }

        // Lift ElementHandlers<State> -> ElementHandlers<Parent>
        if let h = _cold?.handlersBox?.value {
            var lifted = ElementHandlers<Parent>()
            var hasHandler = false

            func wrap(_ fn: ((inout State, inout Tx) -> Void)?) -> ((inout Parent, inout Tx) -> Void)? {
                guard let fn else { return nil }
                hasHandler = true
                return { _, tx in
                    guard isValid(), var child = get() else { return }
                    fn(&child, &tx)
                    set(child)
                }
            }

            func wrap1<Arg>(_ fn: ((inout State, Arg, inout Tx) -> Void)?) -> ((inout Parent, Arg, inout Tx) -> Void)? {
                guard let fn else { return nil }
                hasHandler = true
                return { _, arg, tx in
                    guard isValid(), var child = get() else { return }
                    fn(&child, arg, &tx)
                    set(child)
                }
            }

            func wrap2<Arg1, Arg2>(_ fn: ((inout State, Arg1, Arg2, inout Tx) -> Void)?) -> ((inout Parent, Arg1, Arg2, inout Tx) -> Void)? {
                guard let fn else { return nil }
                hasHandler = true
                return { _, arg1, arg2, tx in
                    guard isValid(), var child = get() else { return }
                    fn(&child, arg1, arg2, &tx)
                    set(child)
                }
            }

            func wrapBool1<Arg>(_ fn: ((inout State, Arg, inout Tx) -> Bool)?) -> ((inout Parent, Arg, inout Tx) -> Bool)? {
                guard let fn else { return nil }
                hasHandler = true
                return { _, arg, tx in
                    guard isValid(), var child = get() else { return false }
                    let handled = fn(&child, arg, &tx)
                    set(child)
                    return handled
                }
            }

            func wrapBool2<Arg1, Arg2>(_ fn: ((inout State, Arg1, Arg2, inout Tx) -> Bool)?) -> ((inout Parent, Arg1, Arg2, inout Tx) -> Bool)? {
                guard let fn else { return nil }
                hasHandler = true
                return { _, arg1, arg2, tx in
                    guard isValid(), var child = get() else { return false }
                    let handled = fn(&child, arg1, arg2, &tx)
                    set(child)
                    return handled
                }
            }

            lifted.onClick = wrap(h.onClick)
            lifted.onClickPress = wrap1(h.onClickPress)
            lifted.onDoubleClick = wrap(h.onDoubleClick)
            lifted.onSecondaryClick = wrap1(h.onSecondaryClick)
            lifted.onMiddlePress = wrap(h.onMiddlePress)
            lifted.onPointerDown = wrap1(h.onPointerDown)
            lifted.onPointerUp = wrap1(h.onPointerUp)
            lifted.onPointerMove = wrap1(h.onPointerMove)
            lifted.onHover = wrap1(h.onHover)
            lifted.onHoverChange = wrap1(h.onHoverChange)
            if h.hoverDelay != (0, 0) {
                hasHandler = true
                lifted.hoverDelay = h.hoverDelay
            }
            lifted.onDrag = wrap1(h.onDrag)
            lifted.onDragEnd = wrap1(h.onDragEnd)
            if let drop = h.drop {
                hasHandler = true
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
                lifted.drop = DropSpec<Parent>(
                    accepts: drop.accepts,
                    acceptsDrag: liftedAcceptsDrag,
                    dropFeedback: liftedFeedback,
                    onDropFiles: wrap1(drop.onDropFiles),
                    onDropHover: wrap1(drop.onDropHover),
                    onDropHoverWithin: wrap1(drop.onDropHoverWithin),
                    onDropMove: wrap1(drop.onDropMove),
                    onDropMoveWithin: wrap1(drop.onDropMoveWithin),
                    onDropRejected: wrap1(drop.onDropRejected),
                    onDropRejectedHover: wrap1(drop.onDropRejectedHover)
                )
            }
            if let dragOut = h.dragOut {
                hasHandler = true
                lifted.dragOut = { _ in
                    guard isValid(), let child = get() else { return nil }
                    return dragOut(child)
                }
            }
            if let thresh = h.dragThreshold {
                hasHandler = true
                lifted.dragThreshold = thresh
            }
            if h.touchAtOnce {
                hasHandler = true
                lifted.touchAtOnce = true
            }
            if h.pressOnDown {
                hasHandler = true
                lifted.pressOnDown = true
            }
            lifted.onDragStart = wrap(h.onDragStart)
            lifted.onDragOutEnd = wrap1(h.onDragOutEnd)
            lifted.onKey = wrapBool1(h.onKey)
            lifted.onKeyUp = wrapBool1(h.onKeyUp)
            lifted.onPhysicalInput = wrapBool1(h.onPhysicalInput)
            lifted.onWheel = wrapBool1(h.onWheel)
            lifted.onMagnify = wrapBool1(h.onMagnify)
            lifted.onRotate = wrapBool1(h.onRotate)
            lifted.onSmartMagnify = wrapBool2(h.onSmartMagnify)
            if let buttons = h.pointerButtons {
                hasHandler = true
                lifted.pointerButtons = buttons
            }
            if let lens = h.editLens {
                hasHandler = true
                lifted.editLens = (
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
            lifted.onInputKey = wrapBool1(h.onInputKey)
            lifted.onInputChange = wrapBool1(h.onInputChange)
            lifted.onTextChange = wrap1(h.onTextChange)
            lifted.onTextSubmit = wrap1(h.onTextSubmit)
            lifted.onLink = wrap1(h.onLink)
            lifted.onLinkSecondary = wrap2(h.onLinkSecondary)
            lifted.onPillSecondary = wrapBool2(h.onPillSecondary)
            lifted.modalDismiss = wrap(h.modalDismiss)
            lifted.onStep = wrap1(h.onStep)
            lifted.onStepLimit = wrap1(h.onStepLimit)
            if let report = h.atBottomReport {
                hasHandler = true
                lifted.atBottomReport = { _, at in
                    guard isValid(), var child = get() else { return false }
                    let changed = report(&child, at)
                    set(child)
                    return changed
                }
            }
            if let far = h.farFromBottomReport {
                hasHandler = true
                lifted.farFromBottomReport = (min: far.min, frameKey: far.frameKey, handler: { _, isFar in
                    guard isValid(), var child = get() else { return false }
                    let changed = far.handler(&child, isFar)
                    set(child)
                    return changed
                })
            }
            if let onScrollOffset = h.onScrollOffset {
                hasHandler = true
                lifted.onScrollOffset = onScrollOffset
                lifted.onScrollOffsetToken = h.onScrollOffsetToken
            }
            lifted.onScroll = wrap1(h.onScroll)
            if let onVisibleRows = h.onVisibleRows {
                hasHandler = true
                lifted.onVisibleRows = { _, range in
                    guard isValid(), var child = get() else { return false }
                    let dirty = onVisibleRows(&child, range)
                    set(child)
                    return dirty
                }
            }
            lifted.onDrawnLayout = wrap1(h.onDrawnLayout)
            lifted.onVisible = wrap1(h.onVisible)
            lifted.onPaste = wrap1(h.onPaste)
            lifted.onPasteContent = wrap1(h.onPasteContent)
            lifted.onInputPaste = wrapBool1(h.onInputPaste)
            lifted.onLayout = wrap1(h.onLayout)
            lifted.onScreenLayout = wrap1(h.onScreenLayout)
            if let drawnRectUpdate = h.drawnRectUpdate {
                hasHandler = true
                lifted.drawnRectUpdate = drawnRectUpdate
            }
            lifted.onBackgroundPress = wrap1(h.onBackgroundPress)
            if let enabled = h.onSpellcheckEnabled {
                hasHandler = true
                lifted.onSpellcheckEnabled = enabled
            }
            lifted.onSpellcheck = wrap1(h.onSpellcheck)
            lifted.onSpellcheckLanguages = wrap1(h.onSpellcheckLanguages)

            // Wave 1A/1B handler slots
            lifted.onFocusLost = wrap(h.onFocusLost)
            lifted.onFocusChange = wrap1(h.onFocusChange)
            lifted.onFocusWithinChange = wrap1(h.onFocusWithinChange)
            lifted.onKeyPreview = wrapBool1(h.onKeyPreview)
            lifted.onAnyPress = wrap2(h.onAnyPress)
            if !h.edgeDrags.isEmpty {
                hasHandler = true
                var liftedEdges: [SwipeEdge: (width: Float, handler: (inout Parent, inout Drag, inout Tx) -> Void)] = [:]
                liftedEdges.reserveCapacity(h.edgeDrags.count)
                for (edge, entry) in h.edgeDrags {
                    let fn = entry.handler
                    liftedEdges[edge] = (width: entry.width, handler: { _, drag, tx in
                        guard isValid(), var child = get() else { return }
                        fn(&child, &drag, &tx)
                        set(child)
                    })
                }
                lifted.edgeDrags = liftedEdges
            }
            lifted.onMount = wrap(h.onMount)
            lifted.onSetValue = wrap1(h.onSetValue)
            if let onInputCopy = h.onInputCopy {
                hasHandler = true
                lifted.onInputCopy = { _, isCut, tx in
                    guard isValid(), var child = get() else { return nil }
                    let content = onInputCopy(&child, isCut, &tx)
                    set(child)
                    return content
                }
            }
            lifted.onInputSelection = wrap(h.onInputSelection)
            lifted.onPillPress = wrapBool2(h.onPillPress)
            lifted.onLinkHover = wrap2(h.onLinkHover)
            if let fieldMenu = h.onFieldMenu {
                hasHandler = true
                lifted.onFieldMenu = (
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
            if !h.onA11yActions.isEmpty {
                hasHandler = true
                lifted.onA11yActions = h.onA11yActions.map { entry in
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
            lifted.pointerLockHandler = wrap1(h.pointerLockHandler)
            if let onPathBind = h.onPathBind {
                hasHandler = true
                lifted.onPathBind = { path, parentBind in
                    var childBind = PathBind<State>()
                    onPathBind(path, &childBind)
                    if let move = childBind.onPointerMove {
                        parentBind.onPointerMoveAny(move)
                    }
                    if let hover = childBind.onHoverChange {
                        parentBind.onHoverChangeAny(hover)
                    }
                    if let scroll = childBind.onScrollOffset {
                        parentBind.onScrollOffset(scroll)
                    }
                    for childEl in childBind.children {
                        parentBind.child(childEl.liftHandlers(isValid: isValid, get: get, set: set))
                    }
                }
            }

            if hasHandler {
                out.handlers = lifted
            }
            if let savedFieldSingleLine {
                out.isSingleLineInput = savedFieldSingleLine
            }
        }

        if !children.isEmpty {
            out.children = children.map { $0.liftHandlers(isValid: isValid, get: get, set: set) }
        }
        return out
    }
}
