import RuneMotion

/// Authored observer roles stay the same throughout the lifetime of an immutable memo span.
/// Inertness, live pixel sizes and the value returned by an edit lens are resolved each commit.
struct LayoutObserverTraits {
    enum Role: Int {
        case liveSource, hoverTrack, hoverGroup, hoverChange, hoverCurve, keyboardHoverGroup
        case gestureArena, rawTouch
        case laidOut, drawn, drawnRect, visible, visibleRows
        case scrollReport, scrollAnchor, bottomViewport
        case focusRequest, focusReturn, focusFollowsSelection, autofocus, selectionChange
        case focusSelected, revealSelected
        case inputPills, groupOpacity, matchedFlight, heldLandingWidth, growthStack, filterContainer
        case shadow, childExit, rideTrailing, timeScale, wordReveal, extraCommitColor
        case pictureAspect, secureOrEditable, kitHoverDelay, scrollViewport, isolatedOrTransition
        case pressColor, pressScale, groupMotion, pressOffset, interactionScale, retainedLayer, nativeView
        case versionedShape, freezeSelection, portalRoot, retainedRegion, drawnHelp, pointerMove, interactionGeometry, dragHit, windowDrag, sticky
        case mount, countedLoop, keymap, traceKey, liveSample
    }

    private(set) var bits: UInt64 = 0

    private mutating func add(_ role: Role) { bits |= 1 << role.rawValue }
    func contains(_ role: Role) -> Bool { bits & (1 << role.rawValue) != 0 }

    init<State>(_ el: borrowing El<State>) {
        let scrolls = !el.layout.scrollAxes.isEmpty
        if scrolls { add(.scrollViewport) }
        if el._cold?.traceIdentity != nil { add(.traceKey) }
        if el._cold?.retainedLayerSpec != nil { add(.retainedLayer) }
        if el._cold?.nativeView != nil { add(.nativeView) }
        if el._cold?.portalData?.meta != nil { add(.portalRoot) }
        if el._cold?.retainedRegion != nil { add(.retainedRegion) }
        if el._cold?.shapeBuilder?.isVersioned == true { add(.versionedShape) }
        if el._cold != nil, el.a11yHelp != nil || (!el.isSecure && !el.hasEditLens &&
           (el.runtimeExtra("textHelpRanges") != nil ||
            el.textLinks.contains(where: { $0.help != nil }) ||
            el.inlineIcons.contains(where: { $0.help != nil }))) { add(.drawnHelp) }
        if el.isolatedLayer || el.transition != nil { add(.isolatedOrTransition) }
        el.withAuthoredHandlers { handlers in
            indexHandlers(handlers, scrolls: scrolls)
            if handlers.onHover != nil && el.kitHoverDelaysSpec != nil { add(.kitHoverDelay) }
            if el.hasEditLens && el.hasPillPresentation {
                add(.inputPills)
            }
        }
        if el.isSecure || el.hasEditLens { add(.secureOrEditable) }
        // Pixels and immutable texture bindings wake the subscription lane
        // without taking part in every animation tick. A node can have both.
        let samples = el.liveText != nil || !el.liveBindings.isEmpty ||
            el.elementShader?.hasLive == true || el._cold?.shapeBuilder?.source != nil ||
            el._cold?.liveRotationBinding != nil || el._cold?.liveRangeValueBinding != nil
        if samples { add(.liveSample) }
        if el.pixelsPayload != nil {
            add(.liveSource)
            if el.layout.aspectRatio == nil, (el.layout.width == .auto) != (el.layout.height == .auto) {
                add(.pictureAspect)
            }
        } else if samples || el.elementShader?.hasTextures == true
                    || (el._cold != nil && el.pillChips.contains { $0.pillPixels != nil || $0.inlineImage != nil }) {
            add(.liveSource)
        }
        if el._cold?.freezeWhileSelected == true { add(.freezeSelection) }
        if el.isFocusSelected { add(.focusSelected) }
        if el.isRevealSelected { add(.revealSelected) }
        if el.isFocusRequested { add(.focusRequest) }
        if el.isModal || el.focusReturnKey != nil { add(.focusReturn) }
        if el.focusGroup && el.isFocusFollowsSelection { add(.focusFollowsSelection) }
        if el.autofocus { add(.autofocus) }
        if el.opensHoverScope { add(.hoverTrack) }
        if el.isHoverAlone || el.hoverGroupShare != nil { add(.hoverGroup) }
        if (el.isHoverGroup || el.hoverGroupShare != nil) && el._cold?.hoverGroupPointer != true {
            add(.keyboardHoverGroup)
        }
        if el.tracksPressTint { add(.pressColor) }
        if el.pressScaleFactor != nil { add(.pressScale) }
        if el._cold?.hoverScale != nil || el._cold?.groupScale != nil { add(.interactionScale) }
        if el._cold?.groupMotionAnims != nil { add(.groupMotion) }
        if el._cold?.pressOffset != nil { add(.pressOffset) }
        if el.hoverWithinSpec != nil || el.hoverMotionSpec != nil { add(.hoverCurve) }
        if scrolls && el.layout.scrollAxes.contains(.vertical) {
            if el.scrollAnchorEnabled { add(.scrollAnchor) }
            if el.layout.stickBottom { add(.bottomViewport) }
        }
        if el.groupOpacity != nil { add(.groupOpacity) }
        if el.flightId != nil { add(.matchedFlight) }
        if el.holdLandingWidthEnabled { add(.heldLandingWidth) }
        if el.growthSpec != nil { add(.growthStack) }
        if el._cold?.loopTimesCount != nil { add(.countedLoop) }
        if el.kitFilterKeysValue != nil { add(.filterContainer) }
        if !el.shadows.isEmpty {
            add(.shadow)
            add(.extraCommitColor)
        }
        // A parent may override exit timing without a transition in runtimeExtras.
        if el.hasChildExitOverride { add(.childExit) }
        if el.runtimeExtraCount == 0 {
            if el.textReveal >= 0 { add(.wordReveal) }
        } else {
            if scrolls && (el.scrollSnapSpec?.type.isActive == true || el.scrollSnapReport != nil) {
                add(.scrollReport)
            }
            if el.hasSelectionChangeHandler { add(.selectionChange) }
            if el.isRideTrailing { add(.rideTrailing) }
            if el.elTimeScale != 1 { add(.timeScale) }
            if let fade = el.elRevealWordFade, fade >= 0 { add(.wordReveal) }
            if el.runtimeExtra(ShellElExtrasKey.revealCaret) != nil { add(.drawnRect) }
            if el.runtimeExtra(RenderExtrasKey.linearGradient) != nil ||
                el.runtimeExtra(RenderExtrasKey.radialGradient) != nil ||
                el.runtimeExtra(RenderExtrasKey.borderGradient) != nil {
                add(.extraCommitColor)
            }
        }
        let drag = el.explicitHit || el.hasAuthoredHandlers || el.isSelectable || el.isModal ||
            el.focusable || el.isWindowDrag || el.noWindowDrag || el._cold?.windowResizeEdge != nil || el.hasEditLens ||
            el._cold?.imageMenu != nil || scrolls
        if el.isWindowDrag { add(.windowDrag) }
        if el._cold != nil, el.stickyConfig != nil { add(.sticky) }
        if drag || contains(.drawnHelp) { add(.dragHit) }
        if drag || (el.storageKeyId != nil && el._cold?.hoverPassesBelow != true) ||
            contains(.drawnHelp) || contains(.hoverTrack) || contains(.hoverGroup) ||
            contains(.hoverCurve) || contains(.groupMotion) || contains(.interactionScale) ||
            contains(.pressColor) || contains(.pressScale) || contains(.pressOffset) ||
            el.slant != 0 || (el._cold != nil && !el.textLinks.isEmpty) {
            add(.interactionGeometry)
        }
    }

    private mutating func indexHandlers<State>(_ h: borrowing ElementHandlers<State>, scrolls: Bool) {
        if h.onMount != nil { add(.mount) }
        if h.keymap != nil { add(.keymap) }
        if h.onHoverChange != nil { add(.hoverChange) }
        if h.onPointerMove != nil { add(.pointerMove) }
        if h.onGestureArena != nil { add(.gestureArena) }
        if h.onTouch != nil { add(.rawTouch) }
        // Short-circuit autoclosures would consume the borrowed handler set.
        if h.onLayout != nil { add(.laidOut) }
        if h.onScreenLayout != nil { add(.laidOut) }
        if h.onDrawnLayout != nil { add(.drawn) }
        if h.drawnRectUpdate != nil { add(.drawnRect) }
        if h.onVisible != nil { add(.visible) }
        if h.onIntersection != nil { add(.visible) }
        if h.onVisibleRows != nil { add(.visibleRows) }
        if h.onFullyVisibleRows != nil { add(.visibleRows) }
        if h.onVisibleRowsDetail != nil { add(.visibleRows) }
        guard scrolls else { return }
        if h.scrollChrome != nil { add(.scrollReport) }
        if h.onScrollOffset != nil { add(.scrollReport) }
        if h.onScroll != nil { add(.scrollReport) }
        if h.nearTopReport != nil { add(.scrollReport) }
        if h.atBottomReport != nil { add(.scrollReport) }
        if h.farFromBottomReport != nil { add(.scrollReport) }
    }
}

extension Runtime.LayoutObservers {
    mutating func register(_ traits: LayoutObserverTraits, at i: Int, id: NodeId, inert: Bool) {
        var bits = traits.bits
        while bits != 0 {
            let bit = bits.trailingZeroBitCount
            bits &= bits - 1
            switch LayoutObserverTraits.Role(rawValue: bit)! {
            // Mount and routing metadata include hidden nodes, collected
            // before the visibility check in applyMeasurePass.
            case .mount, .countedLoop, .keymap, .traceKey: break
            case .gestureArena: hasGestureArena = true
            case .rawTouch: hasRawTouch = true
            case .drawnHelp: hasDrawnHelp = true
            case .pointerMove: if !inert { hasPointerMove = true }
            case .interactionGeometry: if !inert { interactionNodes.append(i) }
            case .dragHit: break
            case .windowDrag: if !inert { windowDragNodes.append(i) }
            case .laidOut: laidOut.append(i)
            case .drawn: drawn.append(i)
            case .drawnRect: drawnRect.append(i)
            case .visible: visible.append(i)
            case .visibleRows: visibleRows.append(i)
            case .sticky: sticky.append(i)
            case .scrollReport: scrollReports.append(i)
            case .scrollAnchor: scrollAnchors.append(i)
            case .bottomViewport:
                bottomViewports.append(i)
                bottomChildren[i] = []
            case .focusRequest: if !inert { focusRequests.append(i) }
            case .focusSelected: focusSelected.append(i)
            case .revealSelected: revealSelected.append(i)
            case .focusReturn: focusReturns.append(i)
            case .focusFollowsSelection: focusFollowsSelection.append(i)
            case .autofocus: autofocus.append(i)
            case .selectionChange: if !inert { selectionChanges.append(i) }
            case .hoverTrack: hoverTracks.append(i)
            case .pressColor: pressColors.append(i)
            case .pressScale: pressScales.append(i)
            case .interactionScale: interactionScales.append(i)
            case .groupMotion: groupMotions.append(i)
            case .pressOffset: pressOffsets.append(i)
            case .hoverGroup: hoverGroups.append(i)
            case .keyboardHoverGroup: if !inert { hasKeyboardHoverGroup = true }
            case .hoverChange: hoverChanges.append(i)
            case .kitHoverDelay: kitHoverDelays.append(i)
            case .hoverCurve: hasHoverCurves = true
            case .inputPills: inputPills.append(i)
            case .liveSource: liveSources.append(i)
            case .liveSample: liveSamples.append(i)
            case .groupOpacity: groupOpacity.append(i)
            case .matchedFlight: matchedFlights.append(i)
            case .heldLandingWidth: heldLandingWidths.append(i)
            case .growthStack: growthStacks.append(i)
            case .filterContainer: filterContainers.append(i)
            case .shadow: hasShadows = true
            case .childExit: hasChildExits = true
            case .retainedLayer: hasRetainedLayers = true
            case .nativeView: nativeViews.append(i)
            case .portalRoot: portalRoots.append(i)
            case .retainedRegion: retainedHosts.append(i)
            case .versionedShape: versionedShapes.append(i)
            case .freezeSelection: hasSelectionFreezing = true
            case .rideTrailing: rideTrailing.insert(id)
            case .timeScale: hasTimeScales = true
            case .wordReveal: wordReveals.append(i)
            case .extraCommitColor: extraCommitColors.append(i)
            case .pictureAspect, .secureOrEditable, .scrollViewport, .isolatedOrTransition: break
            }
        }
    }
}
