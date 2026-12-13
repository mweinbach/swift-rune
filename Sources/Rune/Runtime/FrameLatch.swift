// crates/rune/src/runtime/frame/latch.rs

/// Only newly queued work invalidates a resting poll or a clean update.
/// A selector recheck can arm immediately when both snapshots agree.
struct FrameLatchSnapshot {
    var dirty: Bool
    var picks: Int
    var queued: Int
    var rechecks: Int
}

extension Tx {
    /// Without a frame handler to drain it, a follow-up poll is due as
    /// soon as this update or standalone poll reaches the host.
    mutating func scheduleStandalonePoll() {
        if requestPollRequested {
            requestPollRequested = false
            wakeAfter(0)
        }
    }

    /// Frame-only effects still have to run after an update that returns false.
    /// A standalone timer request only schedules a future poll.
    internal var requestsFrameWork: Bool {
        if !stopScrollKeys.isEmpty || !scrollReleaseKeys.isEmpty || !scrollRevealRequests.isEmpty ||
            !scrollBottomRequests.isEmpty || !scrollPageRequests.isEmpty || !scrollOffsetRequests.isEmpty ||
            !keepOnScreenKeys.isEmpty || !textFlights.isEmpty || !launches.isEmpty || followEdgeRequested {
            return true
        }
        if !hapticRequests.isEmpty || hasAfterPresentedRequest || !dropFinishes.isEmpty ||
            fieldMenuResolution != nil || popupMenuResolution != nil || recoverPanicRequested ||
            !retainedInvalidations.isEmpty || runtimeActions[CaptureRegistry.orphanKey] != nil ||
            runtimeActions[Self.highlightReadsKey] != nil { return true }
        return pendingSelectTextRequest != nil || pendingSelectAllTextKey != nil || clearTextSelectionRequested
    }
}

extension Runtime {
    private var latchQueueCount: Int {
        var count = pendingSentKeys.count + clipboardRouting.replies.count
        count += pendingFileDialogAnswers.count + pendingTouches.count
        if hasShareAnswers { count += 1 }
        if inputMachines.pendingKeysLost { count += 1 }
        if inputMachines.pendingKeysLostComposition { count += 1 }
        if gestureBridge.hasPending { count += 1 }
        if accessibilityActivity.hasPendingActions { count += 1 }
        if hasQueuedAppDragActions { count += 1 }
        if pasteDeliveryReady { count += 1 }
        return count
    }

    var latchSnapshot: FrameLatchSnapshot {
        FrameLatchSnapshot(dirty: needsCommit, picks: pendingPickReads.count,
                           queued: latchQueueCount, rechecks: kitHooks.heldDragRechecks.count)
    }

    private var hasPointerActivity: Bool {
        if !pointerHasLeft && pointerPosition.x > -9000 && pointerPosition.y > -9000 { return true }
        return pointerCaptured || isPointerLocked || pendingDragOutStart != nil || isDraggingOut
            || slice2State.autoscroll.active != nil || holdDeadline != nil
            || gestureBridge.hasMouse || gestureBridge.hasTouch || draggingFiles()
            || !appDragState.isIdle || appDragState.hasHover || dragEdgeScrollActive
    }

    /// Compare requested settings before applying the transaction. A setting
    /// that already has its requested value must not keep an idle window awake.
    func changesFrameSettings(_ tx: Tx, fromUpdate: Bool) -> Bool {
        if tx.isForceCommitRequested || !tx.invalidateMemoPrefixes.isEmpty ||
            tx.requestedFocusKey != nil || tx.followEdgeRequested ||
            (tx.blurFocusRequested && (focusedPath != nil || focusedKey != nil)) { return true }
        if tx.srgbBlendRequest.map({ $0 != srgbBlend }) == true ||
            tx.wideColorDepthRequest.map({ $0 != wideColorDepth() }) == true ||
            tx.systemChromeRequest.map({ $0 != systemChrome() }) == true ||
            tx.fontSmoothingRequest.map({ $0 != fontSmoothing }) == true ||
            tx.textDisplayPolicyRequest.map({ $0 != textDisplayPolicy }) == true ||
            tx.animatedImagesPausedRequest.map({ $0 != animatedImagesPaused }) == true { return true }
        if tx.familyFeatureUpdates.contains(where: { familyFeatures($0.key) != $0.features }) { return true }
        if let (sans, mono) = tx.runtimeActions["fontFamilies"] as? (String, String) {
            let active = fontFamilies
            if sans != active.sans || mono != active.mono { return true }
        }
        guard fromUpdate else { return false }
        // A live-only intent does not produce a frame by itself. A Swift
        // subscription can still repaint without a view commit.
        if (tx.liveOnlyRequested && !liveSubscriptions.isEmpty) ||
            tx.hasWindowAppearanceRequest || tx.runtimeActions["windowFrameRequest"] != nil ||
            txWheelSettingsStale(tx) || changesWindowPointer(tx) ||
            (tx.cancelPointerRequested && hasPointerActivity) ||
            (tx.runtimeActions["appDrag.handoff"] != nil && ownsActiveAppDrag) { return true }
        if kitHooks.titlebar.caption != nil, let requested = tx.colorSchemeRequest {
            let app = appColorScheme()
            let next = windowAppearance.override ?? requested.effectiveForWindow(app)
            if next.isDark(systemDark) != captionDarkWithApp(app) { return true }
        }
        return false
    }

    func finishFrameLatch(
        _ before: FrameLatchSnapshot, changed: Bool, frameWork: Bool, settings: Bool, at now: Double
    ) -> Bool {
        let queued = latchQueueCount
        let stale = changed || frameWork || settings || (!before.dirty && needsCommit) || queued > before.queued ||
            pendingPickReads.count > before.picks || retainedRegions.pending
        guard !changed, !hasPendingCommit, !frameWork, queued == before.queued else { return stale }
        let armed = armHeldDragRechecks(since: before.rechecks, at: now)
        return stale || armed
    }
}
