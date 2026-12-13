// crates/rune/src/runtime/frame/idle_paint.rs
import RuneMotion
import RuneRef

/// A quiet host tick still polls, samples motion, services timers and delivers
/// callbacks. Only the final paint walk may borrow the preceding output.
final class IdlePaint {
    struct Stamp: Equatable {
        var commit: UInt64
        var layout: UInt64
        var paint: UInt64
        var nodeCount: Int
        var inputs: UInt64
        var caret: CaretBlinkPhase
        var selection: SelectionPhase
    }

    var stamp: Stamp?
    var frame: RenderFrame?
    var reference: RefScene?
    var imageRevision: UInt64 = 0
    var unkeepableImage = false
    var hadInput = false
    // Survives idle invalidation so continuous pressure cannot spin the host.
    var prevFrameMissedGlyphs = false
    var idleSkips: UInt64 = 0
    var pixelsSkips: UInt64 = 0
    var ground: PaintedGround?
    var cycleSerial: UInt64?
    var loopPatches: UInt64 = 0

    func invalidate() {
        stamp = nil
        cycleSerial = nil
        frame = nil
        reference = nil
    }
}

extension Runtime {
    /// Request one more paint after the first incomplete frame. A clean
    /// frame arms recovery again. Offscreen renders never change the latch.
    func noteAtlasMissRecovery() {
        guard snapshotRecorder == nil else { return }
        let missed = textSystem.glyphAtlas.missedThisFrame
        if missed && !idlePaint.prevFrameMissedGlyphs {
            scheduleWakes(from: currentTime, delays: [0])
        }
        idlePaint.prevFrameMissedGlyphs = missed
    }

    var quietLoopPatches: UInt64 { idlePaint.loopPatches }
    var hasPullVideoSurface: Bool {
        surfaces.contains { $0.surface.videoAttachment != nil }
    }

    /// An ordinary step already sampled the scene. Only the slots still
    /// represented by this paint may now change without visiting the tree.
    private var quietLoopSlotsEligible: Bool {
        let hasLoops = cyclePaint.recordedLoopCount > 0 || dotPaint.waking > 0
        let hasIcons = !cyclePaint.iconSlots.isEmpty
        let hasPulse = caretBlinkMachine.isPulsing
        // A future hard blink keeps its timer. On the due frame a full
        // paint must re-evaluate the caret's visibility and slot count.
        if let due = caretBlinkWakeDeadline(), currentTime + 1e-9 >= due { return false }
        guard hasPulse == (cyclePaint.caretPulse != nil),
              !hasPulse || (caretBlinkEligible && systemCaretBlinkTiming != nil),
              hasLoops || hasIcons || hasPulse, !reducedMotion || (hasLoops && !hasIcons && !hasPulse),
              loopCheck == nil, liveVisible, timeScale > 0,
              !cyclePaint.mixed, !cyclePaint.retainedConflict, cyclePaint.generation == viewCommitCount,
              dotPaint.waking == dotPaint.slots.count,
              paintCommands?.opacity.isEmpty != false, paintCommands?.scrolls.isEmpty != false,
              !animatedIconsActive && !animatedIconsShown && iconAnimWake == nil || hasIcons,
              !activePaintedLoopsAnimating || hasLoops,
              animSources & ~(AnimSource.loop | AnimSource.iconAnim | AnimSource.caretPulse) == 0,
              rewindCanRecordUnchanged else { return false }
        return true
    }

    var idleBuildSkips: UInt64 { idlePaint.idleSkips }
    var pixelsBuildSkips: UInt64 { idlePaint.pixelsSkips }

    private func idlePaintStamp() -> IdlePaint.Stamp {
        var h = Hasher()
        h.combine(viewport)
        h.combine(pixelScale)
        h.combine(windowScale())
        h.combine(textDragDropCaret)
        h.combine(clearColor)
        h.combine(srgbBlend)
        h.combine(windowEffects.transparent)
        h.combine(nativeMaterials)
        h.combine(windowsAcrylicMaterials)
        h.combine(maxNativeMaterials)
        h.combine(nonactivatingOverlay)
        h.combine(windowFocused)
        h.combine(windowResting)
        // A covered paint records no loop, caret or image deadlines. Revisit
        // visible content on reveal even if the host clock has not advanced.
        h.combine(liveVisible)
        h.combine(reducedMotion)
        h.combine(invertColors())
        h.combine(timeScale)
        h.combine(cacheEnvironmentHash())
        if !elSliceRenderState.nodeCaches.isEmpty {
            let residency = residentCacheTracker.idleResidency()
            h.combine(residency.revision)
            h.combine(residency.available)
        }
        h.combine(textSystem.textEpoch)
        h.combine(textSystem.emitKey())
        h.combine(textSystem.glyphAtlas.rasterized)
        h.combine(textSystem.glyphAtlas.resets)
        h.combine(isPageMode)
        h.combine(pageScrollY)
        h.combine(pageWindow.start)
        h.combine(pageWindow.height)
        h.combine(systemCaretBlinkTiming)
        h.combine(caretBlinkEligible)
        h.combine(caretWindowFocused)
        h.combine(inputMachines.compositionGeneration)
        h.combine(selectionState.coordinator.touchSelectionRevision)
        h.combine(focusedPath)
        h.combine(focusVisible)
        h.combine(activeModalPath)
        // Moving over a passive region or a live-only observer is not
        // itself a paint change. Compare what actually contributes ink.
        // Swift field hover affordances still depend on the local pointer.
        if !layoutObservers.editors.isEmpty {
            h.combine(pointerPosition)
            // A typing pause expires without changing text or caret position.
            h.combine(spellPauseSignature)
        }
        h.combine(pressedPath)
        h.combine(hoverHold.held)
        h.combine(hoverHold.released)
        h.combine(activeHoverAlone)
        for id in hoverHold.activeTracks {
            h.combine(id)
            h.combine(hoverTarget(id))
            h.combine(scene.store.target(id, Props.GROUP_LIT))
            h.combine(scene.store.target(id, Props.HOVER_SCALE))
            h.combine(scene.store.target(id, Props.GROUP_SCALE))
        }
        h.combine(helpState.tipState.target?.path)
        h.combine(helpState.tipState.target?.link)
        h.combine(helpState.currentTip?.text)
        h.combine(helpState.currentTip?.rect)
        if case .open(_, let since) = helpState.tipState { h.combine(since) }
        h.combine(scrollOffsets)
        h.combine(inputScroll)
        if let bridge = presentBridge, bridge.hasActiveLayers {
            h.combine(bridge.baseStreamRev)
            h.combine(bridge.lastCompositedFrameId)
        }
        h.combine(windowOrigin)
        h.combine(pageOffset)
        h.combine(animatedImagesPaused)
        h.combine(ImageAtlasLimits.maxSide())
        h.combine(imagePacker.layoutGen)
        h.combine(textSystem.glyphAtlas.generation)
        h.combine(textSystem.glyphAtlas.withOutlineStore { $0.generation })
        h.combine(inputMachines.pressedLeft)
        h.combine(interactionFrame.textFillGen)
        h.combine(accessibilityLiveRevision)
        h.combine(selectionState.coordinator.revision)
        h.combine(focusKeyboard)
        h.combine(hoveredHighlightActive)
        h.combine(focusedLinkIndex)
        h.combine(hoveredLink?.path)
        h.combine(hoveredLink?.linkIndex)
        h.combine(pressedLink?.path)
        h.combine(pressedLink?.linkIndex)
        if let press = pressedLink { h.combine(activeLinkPress(on: press.path)) }
        for (path, offset) in scrollOffsets {
            h.combine(scrollCommands.offset(offset, path: path))
            h.combine(wideScrollLayouts[path]?.origin)
            h.combine(slice2State.scrollExtraYByPath[path])
        }
        for keep in scrollRequestsState.keeps {
            h.combine(keep.path)
            h.combine(keep.viewport)
            h.combine(keep.was.bitPattern)
            h.combine(keep.explicit)
            h.combine(keep.hold?.path)
            h.combine(keep.hold?.inset.bitPattern)
            h.combine(keep.hold?.justFinishedGive)
            h.combine(keep.hold?.justFinishedShut)
        }
        // Live bindings and fields can be edited without committing a view.
        // Inspect only the indexed inputs. A Pixels wake need not have changed
        // any of them, so an unchanged binding still permits an atlas refresh.
        for i in layoutObservers.liveSources {
            let el = flatNodes[i].el
            for binding in el.liveBindings {
                let sample = binding.source.readSnapshot()
                h.combine(sample.seq)
                h.combine(sample.lanes)
            }
            h.combine(el.liveText?.accessibilityRevision)
            h.combine(el._cold?.liveRotationBinding?.live.source.readSnapshot().seq)
            h.combine(el._cold?.liveRangeValueBinding?.live.source.readSnapshot().seq)
        }
        var checksSpelling = false
        for i in layoutObservers.editors {
            let node = flatNodes[i]
            guard let lens = node.el.handlers.editLens else { continue }
            let edit = lens.get(state)
            let checked = (node.el.spellcheck || edit.spellcheckEnabled)
                && !node.el.isSecure && !node.el.inheritsSecureText && !edit.isSecure && edit.preedit == nil
            h.combine(checked)
            checksSpelling = checksSpelling || checked
            h.combine(TextUTF8Key(edit.text))
            h.combine(edit.isSecure)
            h.combine(edit.isRevealed)
            h.combine(edit.focused)
            h.combine(edit.cursor)
            h.combine(edit.anchor)
            h.combine(edit.caretAffinity)
            h.combine(edit.preedit.map { TextUTF8Key($0.text) })
            h.combine(edit.preedit?.cursor)
            for caret in edit.secondaryCaretsStorage {
                h.combine(caret.anchor)
                h.combine(caret.focus)
                h.combine(caret.affinity)
            }
            for mark in edit.marks {
                h.combine(mark.utf8Range)
                h.combine(mark.textColor)
                h.combine(mark.background)
            }
            h.combine(edit.richMarks)
        }
        // Learning or ignoring a word changes underlines without editing the
        // field. Read the shared revision once, only for windows that use it.
        if checksSpelling { h.combine(Spell.revision()) }
        return .init(commit: commitCount, layout: layoutCommitGen, paint: paintCount,
                     nodeCount: flatNodes.count, inputs: UInt64(truncatingIfNeeded: h.finalize()),
                     caret: caretBlinkMachine.phase, selection: selectionState.coordinator.phase)
    }

    private var idlePaintEligible: Bool {
        guard !isAnimating, !activePaintedLoopsAnimating, activePaintedLoopWake == nil,
              cyclePaint.slots.isEmpty, cyclePaint.slides.isEmpty, cyclePaint.rotations.isEmpty,
              dotPaint.slots.isEmpty, !animatedIconsActive, !animatedIconsShown, iconAnimWake == nil else { return false }
        return idlePaintBaseEligible()
    }

    /// Keep only the settled base awaiting a threshold report. Every
    /// independently animated, armed or reprojected layer uses its normal
    /// presentation path. The idle stamp checks the exact frame and revision.
    var awaitingThresholdArm: Bool {
        guard let bridge = presentBridge, bridge.wantsLazyPoseArm,
              bridge.armedPoseLayer == nil, bridge.pendingPosePlan == nil,
              bridge.contents.count == 1, let content = bridge.contents.first,
              let index = nodeIndexById[content.rootNode] else { return false }
        let handlers = flatNodes[index].el.handlers
        return handlers.nearTopReport != nil || handlers.atBottomReport != nil ||
            handlers.farFromBottomReport != nil
    }

    /// A stationary keep can outlive motion while its bottom slack is held.
    /// Use the same drawn-space comparison as followKeeps before borrowing
    /// the previous frame. Missing or moving anchors require a regular paint.
    internal func scrollKeepsPassiveAndUnchanged() -> Bool {
        guard scrollRequestsState.hasKeeps else { return true }
        guard scrollRequestsState.activeGlide == nil, scrollRequestsState.reveals.isEmpty,
              pendingScrollReveals.isEmpty, !isTouchScrollActive, !hasActiveWheelGlides else { return false }
        for keep in scrollRequestsState.keeps {
            if let hold = keep.hold {
                guard !hold.justFinishedGive, !hold.justFinishedShut, !foldHeaderShutting(hold.path),
                      !foldHeaders.contains(where: {
                          $0.value == hold.path && growthRows[$0.key]?.track.give != nil
                      }) else { return false }
            }
            let path = keep.viewport
            guard let i = nodeByPath[keep.path], let viewport = flatNodes[i].enclosingVScrollIndex,
                  flatNodes[viewport].path == path,
                  let item = scrollKeepBounds(keep.path), let port = scrollKeepBounds(path),
                  let slack = slice2State.scrollSlacks[path], !slack.moving, slack.height != 0,
                  slack.holdWakeAt.map({ $0 > t }) ?? true,
                  scrollNudges[path]?.due() == nil,
                  !scrollGlidingPaths.contains(path) else { return false }
            if let mode = slice2State.scrollModes[path] {
                guard !mode.hand.scrolling, !mode.hand.direct, mode.coast() == 0 else { return false }
                if case .glide = mode { return false }
            }
            let scale = presentedScales[path]?.y ?? flatNodes[viewport].inheritedScale
            guard scale > 1e-4, scale.isFinite else { return false }
            let delta = (item.top - port.top) / scale - keep.was
            guard delta.isFinite, abs(delta) < 1.0 / 64.0 else { return false }
        }
        return true
    }

    private func idlePaintBaseEligible(allowPulse: Bool = false) -> Bool {
        // A jump can arm a deadline without a hovered target. The frame
        // that spends the hold still has to run the post-paint hover tick.
        if let due = scrollHoldWake, due <= currentTime { return false }
        if hasActiveRetainedLayers {
            guard awaitingThresholdArm, !isAnimating, !activePaintedLoopsAnimating,
                  idlePaint.cycleSerial == nil, !hasDirtyShapeForMode(), allShownPixelsCurrent else { return false }
        }
        guard snapshotRecorder == nil, !textSystem.glyphAtlas.missedThisFrame,
              motionRasterGlyphs == nil, passiveShapeMode != .peek,
              !isTracing, traceChannels == nil, !RasterCheck.enabled,
              !hasPendingFrameCaptures, !hasPendingSubtreeCaptures, !hasCaptureAnswers,
              !hasPendingGpuResourceReads, !hasPendingAfterPresented, !hasAfterPresentedAnswers,
              !hasPendingInput, !hasPendingActions, !layoutSettlePending, !isStale,
              !hasPostCompositeOverlays, activeTextFlights.isEmpty, !hasActiveExitingNodes,
              !hasBusyRetainedLayers, layoutObservers.nativeViews.isEmpty,
              !scene.store.running, !liveStore.isAnimating, !scrollStore.isAnimating,
              frameMovedScrollPaths.isEmpty, frameLandingHoldIds.isEmpty,
              !wordRevealStore.fading, !hasMovingScaleSettle, !pixelSnapGlides.isEasing,
              !elSliceRenderState.cacheScaleFramePending, scrollKeepsPassiveAndUnchanged(),
              hostDotCycles.isEmpty, allowPulse || cyclePaint.caretPulse == nil,
              !hasOtherPaintDeadline, !textFillDue, !idlePaint.unkeepableImage, !idleDynamicPixels,
              !hasPullVideoSurface, paintElementShaders.isEmpty, paintLayerFilters.isEmpty, !paintShaderClocksActive,
              !textSystem.hasPendingSmoothingChange(), allowPulse || !caretBlinkMachine.isPulsing,
              !inputMachines.appIme.isComposing, !pointerCaptured, activeDrag == nil, activeDragOut == nil,
              !hoverHold.held, !buttonHoldsPointer(), !draggingFiles(), kitHooks.titlebar.action == nil,
              !dragEndsPending, appDragState.isIdle, !appDragState.hasHover,
              !appDragState.store.isGloballyActive, pendingDragOutStart == nil,
              !autoscrollActive, !hasActiveSelectableEdgeScroll, !dragEdge.running, !isTouchScrollActive,
              !hasActiveWheelGlides, hoverDelays.isEmpty, !isTooltipWaiting, helpState.leaving == nil,
              kitHooks.pressRepeat.nextWakeDeadline(after: currentTime) == nil else { return false }
        if let due = caretBlinkWakeDeadline(), currentTime >= due { return false }
        if hoverHold.hoverDirty && (focusKeyboard || pointerPosition != Vec2(-10000, -10000) || !hoverHold.activeTracksEmpty) {
            return false
        }
        return true
    }

    private func canRememberPaint() -> Bool {
        idlePaintEligible && !hasDirtyActiveShape() && allShownPixelsCurrent
    }

    func rememberIdlePaint(_ frame: RenderFrame) {
        guard !frame.surfaces.contains(where: { $0.surface.videoAttachment != nil }) else { return }
        if canRememberPaint() {
            idlePaint.cycleSerial = nil
        } else {
            guard idlePaintBaseEligible(allowPulse: true), quietLoopSlotsEligible,
                  !hasDirtyShapeForMode(), allShownPixelsCurrent else { return }
            idlePaint.cycleSerial = cyclePaint.serial
        }
        idlePaint.stamp = idlePaintStamp()
        idlePaint.frame = frame
        idlePaint.imageRevision = frame.imageRevision
    }

    func rememberIdleReference(_ scene: RefScene) {
        guard canRememberPaint(), surfaces.isEmpty else { return }
        idlePaint.stamp = idlePaintStamp()
        idlePaint.reference = scene
        idlePaint.imageRevision = imagePacker.revision
    }

    private enum IdleChange { case unchanged, pixels, shapes(active: Bool) }

    private func idleChange(_ output: FrameOutput) -> IdleChange? {
        guard let prior = idlePaint.stamp, !frameHadCommitted, !lastWasSettled, !idlePaint.hadInput,
              output.changed.isEmpty, !output.isAnimating, idlePaint.imageRevision == imagePacker.revision,
              idlePaintEligible else { return nil }
        let change: IdleChange
        if allShownPixelsCurrent {
            if hasDirtyActiveShape() {
                // The receipt in VersionedShapeState records the exact revision
                // painted. The rest of the frame must match the same stamp as
                // a quiet timer tick, even if a wake was already consumed.
                guard idlePaint.frame != nil, !hasPendingCommit,
                      passiveShapeMode == .hold || !hasDirtyPassiveShape() else { return nil }
                change = .shapes(active: true)
            } else {
                // A consumed wake is not proof of a mutation. The paint
                // stamp below includes the sampled lanes and live revisions.
                guard !livePending else { return nil }
                if passiveShapeMode == .live && hasDirtyPassiveShape() {
                    guard idlePaint.frame != nil, !hasPendingCommit else { return nil }
                    change = .shapes(active: false)
                } else {
                    change = .unchanged
                }
            }
        } else {
            guard !hasDirtyShapeForMode() else { return nil }
            change = .pixels
        }
        return idlePaintStamp() == prior ? change : nil
    }

    private func didSkipPaint(_ change: IdleChange) {
        switch change {
        case .unchanged: idlePaint.idleSkips &+= 1
        case .pixels:
            idlePaint.imageRevision = imagePacker.revision
            idlePaint.pixelsSkips &+= 1
        case .shapes: break
        }
        switch change {
        case .unchanged, .pixels:
            paintKeepLastKept = flatNodes.count
            paintKeepLastMisses = 0
        case .shapes: break // The splice counts its own misses.
        }
        animSources = 0
        if let delay = textSystem.maskCacheFrame(false) {
            scheduleWakes(from: currentTime, delays: [delay])
        }
    }

    func tryIdlePaint(_ output: FrameOutput) -> RenderFrame? {
        guard var frame = idlePaint.frame else { return nil }
        if let serial = idlePaint.cycleSerial {
            // A versioned shape may have caused the live wake itself. The
            // normal stamp still checks every unrelated input, while the
            // cycle planner validates the exact prior range before mutation.
            let dirtyShapes = hasDirtyShapeForMode()
            guard let previous = idlePaint.stamp, !frameHadCommitted, !lastWasSettled, !idlePaint.hadInput,
                  !hasPendingCommit, !dirtyShapes || rewindRecorder == nil,
                  !livePending || (dirtyShapes && hasDirtyActiveShape()),
                  idlePaint.imageRevision == imagePacker.revision, allShownPixelsCurrent,
                  serial == cyclePaint.serial, quietLoopSlotsEligible, idlePaintBaseEligible(allowPulse: true),
                  output.changed.allSatisfy({ ownsSlideNode($0.id) }),
                  idlePaintStamp() == previous else { return nil }
            // Release this reference before in-place writes. A client holding
            // the last frame gets its own snapshot via Array's normal COW.
            idlePaint.frame = nil
            guard case .success(let patched) = patchQuietLoops(frame: &frame, serial: serial) else {
                idlePaint.invalidate()
                return nil
            }
            if !patched.isEmpty { idlePaint.loopPatches &+= 1 }
            didSkipPaint(.unchanged)
            if activePaintedLoopsAnimating { animSources |= AnimSource.loop }
            if animatedIconsActive { animSources |= AnimSource.iconAnim }
            if caretBlinkMachine.isPulsing { animSources |= AnimSource.caretPulse }
            isAnimating = animSources != 0
            idlePaint.cycleSerial = cyclePaint.serial
            idlePaint.imageRevision = frame.imageRevision
            idlePaint.frame = frame
            idlePaint.stamp = idlePaintStamp()
            return frame
        }
        guard let change = idleChange(output) else { return nil }
        if case .shapes(let active) = change {
            let spliced = active ? trySpliceActiveShapes() : trySplicePassiveFrame()
            guard spliced, let updated = versionedShapeFrame else { return nil }
            frame = updated
        } else if case .pixels = change {
            guard tryRefreshShownPixels(in: &frame) else { return nil }
            idlePaint.frame = frame
            versionedShapeState?.output = frame
        }
        didSkipPaint(change)
        return frame
    }

    func tryIdleReference(_ output: FrameOutput, startShapedCount: UInt64) -> RefScene? {
        guard var scene = idlePaint.reference, let change = idleChange(output) else { return nil }
        if case .shapes = change { return nil }
        if case .pixels = change {
            guard refreshShownPixelSlots() else { return nil }
            scene.images = imagePacker.atlas
            scene.imagePages = imagePacker.pageCount > 1 ? imagePacker.atlases : []
            idlePaint.reference = scene
        }
        didSkipPaint(change)
        // Preserve the number of submitted glyphs. Shaping work is per
        // frame, including any measurements made before the paint decision.
        FrameStatsSidecar.reused(self, shaped: UInt32(clamping: textSystem.shapedCallCount &- startShapedCount))
        return scene
    }
}
