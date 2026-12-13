/// Retain the previous paint identity without pinning glyph or paragraph buffers.
/// A settled paragraph list has its own generation. Use it independently of the
/// transient text-layout box, which can be replaced by an ordinary remeasure.
struct CommittedTextLayout: Equatable {
    private let identity: ObjectIdentifier?
    private let revision: UInt64

    init?(_ record: RetainedLayoutCoordinator.TextLayoutRecord) {
        let box = record.box
        guard !record.isInput, box.shaped.columns == nil else { return nil }
        if let paragraphs = box.paragraphs {
            guard !paragraphs.waiting else { return nil }
            identity = nil
            revision = paragraphs.id
        } else {
            identity = ObjectIdentifier(box)
            revision = box.shapeRevision
        }
    }
}

// A flattened node includes its current position and all the positions of its
// ancestors. They are deliberately absent from this comparison. Retained paint
// can move without rebuilding the contents, but changing local size invalidates it.
extension Runtime.FlatNode {
    @inline(never)
    func damageFromPrevious(_ previous: borrowing Self, inheritedMemo: Bool) -> CommitDamage {
        guard nodeId == previous.nodeId, isHidden == previous.isHidden,
              !el.hasEditLens, !previous.el.hasEditLens else { return .repainted }
        if inheritedMemo || el.memoRegionReused { return .reused }
        if let memo = el.memoLayoutChildren, previous.el.memoLayoutChildren === memo {
            return .reused
        }
        if let cold = el._cold, cold.memoInspection != nil, previous.el._cold === cold {
            return .reused
        }
        guard previous.localRect.width.bitPattern == localRect.width.bitPattern,
              previous.localRect.height.bitPattern == localRect.height.bitPattern,
              previous.effectiveInert == effectiveInert, previous.paintTraits == paintTraits,
              previous.flow == flow, previous.mirroredInRtl == mirroredInRtl,
              previous.screenScale == screenScale, previous.el.isScreenBox == el.isScreenBox, previous.key == key,
              previous.inheritedScale.bitPattern == inheritedScale.bitPattern,
              previous.zOrder == zOrder,
              el.matchesPaint(previous.el) else { return .repainted }
        return .rebuilt
    }
}

extension El {
    fileprivate func matchesPaint(_ old: borrowing Self) -> Bool {
        guard role == old.role, background == old.background, borderColor == old.borderColor,
              borderWidth == old.borderWidth, corners == old.corners, shadows == old.shadows,
              hoverBg == old.hoverBg, pressBg == old.pressBg,
              opacity == old.opacity, scale == old.scale, rotate == old.rotate,
              origin == old.origin, offset == old.offset, blur == old.blur, backdropBlur == old.backdropBlur,
              zIndex == old.zIndex, isolatedLayer == old.isolatedLayer, shapes == old.shapes,
              isModal == old.isModal, focusable == old.focusable, focusOptOut == old.focusOptOut,
              focusGroup == old.focusGroup, focusActivation == old.focusActivation,
              isLandmarkEntry == old.isLandmarkEntry, isHit == old.isHit, isSecure == old.isSecure,
              layout.clipOverflow == old.layout.clipOverflow, layout.padding == old.layout.padding,
              _cold?.textAlignY == old._cold?.textAlignY, layout.borderLayout == old.layout.borderLayout,
              textColor == old.textColor, textPathSpec == old.textPathSpec else { return false }
        switch (plainText, old.plainText) {
        case (nil, nil): break
        case let (.some(text), .some(other)):
            guard isByLine == old.isByLine, textStyle == old.textStyle,
                  text.utf8.elementsEqual(other.utf8) else { return false }
        default: return false
        }
        // A field's cursor, model or IME range and the current values of live
        // properties can change independently of the authored tree.
        if hasEditLens || old.hasEditLens || liveText != nil || old.liveText != nil ||
            !liveBindings.isEmpty || !old.liveBindings.isEmpty { return false }
        if _cold === old._cold { return true }
        guard let cold = _cold, let before = old._cold,
              a11yLabel == old.a11yLabel, a11yDescription == old.a11yDescription,
              a11yHelp == old.a11yHelp, a11yValue == old.a11yValue else { return false }
        return cold.matchesPaint(before)
    }
}

extension ElColdData {
    fileprivate func matchesPaint(_ old: ElColdData<State>) -> Bool {
        // Compare callback and externally-backed resources by identity. Two
        // distinct handlers are not interchangeable even if their roles match.
        guard handlersBox === old.handlersBox, pixelsPayload === old.pixelsPayload,
              matchesAppDrop(old, identity: true),
              imagePayload == nil && old.imagePayload == nil, iconPayload == nil && old.iconPayload == nil,
              surfacePayload == nil && old.surfacePayload == nil,
              shapeBuilder == nil && old.shapeBuilder == nil,
              inlineBoxes == nil && old.inlineBoxes == nil,
              positionedTextPayload == nil && old.positionedTextPayload == nil else { return false }
        return matchesPaintValues(old)
    }

    /// Authored values only. A memo probe uses fresh callback addresses and caches.
    func matchesPaintValues(_ old: ElColdData<State>) -> Bool {
        guard layoutAnim == old.layoutAnim,
              hoverWithin?.enter == old.hoverWithin?.enter,
              hoverWithin?.exit == old.hoverWithin?.exit,
              transition == old.transition, enterDelay == old.enterDelay, exitDelay == old.exitDelay,
              childExitMotionAnim == old.childExitMotionAnim, childExitOpacityMotionAnim == old.childExitOpacityMotionAnim,
              transitionMotionAnims?.enter == old.transitionMotionAnims?.enter,
              transitionMotionAnims?.exit == old.transitionMotionAnims?.exit,
              transitionOpacityMotionAnims?.enter == old.transitionOpacityMotionAnims?.enter,
              transitionOpacityMotionAnims?.exit == old.transitionOpacityMotionAnims?.exit else { return false }
        guard gradient == old.gradient, dotCycleSpec == old.dotCycleSpec, borderSides == old.borderSides, isHairline == old.isHairline,
              caretStyle == old.caretStyle,
              dashedBorder?.dash == old.dashedBorder?.dash, dashedBorder?.gap == old.dashedBorder?.gap,
              dashedBorder?.phase == old.dashedBorder?.phase,
              affine == old.affine, slant == old.slant, rotateY == old.rotateY, rotateX == old.rotateX,
              rotateYMotionAnim == old.rotateYMotionAnim, rotateXMotionAnim == old.rotateXMotionAnim,
              transform3D == old.transform3D, perspective == old.perspective,
              colorMatrix == old.colorMatrix, backdropColorMatrix == old.backdropColorMatrix,
              ignoresInvertColors == old.ignoresInvertColors,
              shadowOutside == old.shadowOutside, mask == old.mask, blendMode == old.blendMode,
              motionBlur == old.motionBlur, pixelSnapEnabled == old.pixelSnapEnabled,
              pixelSnapOffsetEnabled == old.pixelSnapOffsetEnabled,
              clipRadius == old.clipRadius, clipCorners == old.clipCorners,
              spanYOfKey == old.spanYOfKey,
              clipInScrollEnabled == old.clipInScrollEnabled,
              clipAxes == old.clipAxes, clipFade == old.clipFade, clipFadeOnlyWhileMoving == old.clipFadeOnlyWhileMoving,
              scrollFadeStyle == old.scrollFadeStyle,
              scrollEdgeFadeWidth == old.scrollEdgeFadeWidth, pixelsTint == old.pixelsTint,
              imageFilter == old.imageFilter, pixelsFitMode == old.pixelsFitMode,
              surfacePlace == old.surfacePlace, pixelsWrap?.rect == old.pixelsWrap?.rect,
              pixelsWrap?.mode == old.pixelsWrap?.mode else { return false }
        guard pressColor == old.pressColor,
              hoverFill == old.hoverFill, pressFill == old.pressFill, groupFill == old.groupFill,
              hoverBorder == old.hoverBorder, pressBorder == old.pressBorder, groupBorder == old.groupBorder,
              hoverRadius == old.hoverRadius, groupRadius == old.groupRadius, groupColor == old.groupColor,
              pressScaleFactor == old.pressScaleFactor, hoverScale == old.hoverScale, groupScale == old.groupScale,
              groupOpacity?.rest == old.groupOpacity?.rest, groupOpacity?.hovered == old.groupOpacity?.hovered,
              isHoverGroup == old.isHoverGroup, hoverGroupShare == old.hoverGroupShare,
              matchesFocusRingValues(old), focusHighlightColor == old.focusHighlightColor,
              tabAlways == old.tabAlways, tabIndex == old.tabIndex,
              keyboardFocusOnly == old.keyboardFocusOnly,
              largeContent == old.largeContent,
              focusFillColor == old.focusFillColor, a11yDisabled == old.a11yDisabled,
              isA11yHidden == old.isA11yHidden, a11yHref == old.a11yHref else { return false }
        guard lineFills == old.lineFills,
              (spanRings ?? []).elementsEqual(old.spanRings ?? [], by: ==),
              (spanBoxes ?? []).elementsEqual(old.spanBoxes ?? [], by: ==) else { return false }
        return richSpans == old.richSpans && compactColors == old.compactColors &&
            textHighlights == old.textHighlights &&
            textLinks == old.textLinks && textDecorations == old.textDecorations &&
            textIndent == old.textIndent && textReveal == old.textReveal &&
            selectionEnabled == old.selectionEnabled && selectionColor == old.selectionColor &&
            textDirByParagraph == old.textDirByParagraph
    }
}
