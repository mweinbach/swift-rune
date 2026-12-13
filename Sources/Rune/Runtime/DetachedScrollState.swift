import RuneMotion

extension Runtime {
    /// Run only after publishing a complete commit or retiring a completed
    /// exit. A failed layout attempt and a temporary paint projection must
    /// never discard scroll state. A mounted hidden viewport keeps its camera.
    internal func pruneDetachedScrollState() {
        retireDetachedVirtualLists()
        for path in inputMachines.inputScroll.keys {
            if let i = nodeByPath[path] {
                if flatNodes[i].el.hasEditLens && flatNodes[i].el.fieldSingleLine != false { continue }
            } else if exitingSnapshots.values.contains(where: { $0.path == path && scene.contains($0.nodeId) }) {
                // Never read a lens from a departing model. Its text snapshot
                // can still need the last caret-aligned camera for the fade.
                continue
            }
            inputMachines.inputScroll.removeValue(forKey: path)
        }
        guard !scrollOffsets.isEmpty else { return }
        var exiting: Set<String>?
        var detached: [String] = []
        for path in scrollOffsets.keys {
            if let i = nodeByPath[path] {
                if !flatNodes[i].el.layout.scrollAxes.isEmpty { continue }
            } else if !exitingSnapshots.isEmpty {
                if exiting == nil {
                    exiting = Set(exitingSnapshots.values.compactMap {
                        $0.el.layout.scrollAxes.isEmpty || !scene.contains($0.nodeId) ? nil : $0.path
                    })
                }
                if exiting?.contains(path) == true { continue }
            }
            detached.append(path)
        }
        guard !detached.isEmpty else { return }
        // History is attached to a live viewport. A tab may keep its
        // camera parked, but must deliver first reports again on remount.
        func detachedViewport(_ id: NodeId) -> Bool {
            if let i = nodeIndexById[id] { return flatNodes[i].el.layout.scrollAxes.isEmpty }
            return exitingSnapshots[id] == nil || !scene.contains(id)
        }
        for id in nearTopStates.keys where detachedViewport(id) { nearTopStates.removeValue(forKey: id) }
        for id in atBottomStates.keys where detachedViewport(id) { atBottomStates.removeValue(forKey: id) }
        for id in farFromBottomStates.keys where detachedViewport(id) { farFromBottomStates.removeValue(forKey: id) }
        for path in detached {
            // The bounded virtual-list cache can revive this camera when a
            // tab reopens. Retain position only, never a glide or callback.
            let parked = nodeByPath[path] == nil && recentVirtuals.ownsViewport(path)
            if !parked {
                scrollOffsets.removeValue(forKey: path)
                scrollCommands.wideOffsets.removeValue(forKey: path)
                wasPinnedToBottom.remove(path)
                scrollCommands.released.remove(path)
            }
            scrollMaxExtents.removeValue(forKey: path)
            scrollContentSizes.removeValue(forKey: path)
            scrollViewportSizes.removeValue(forKey: path)
            wideScrollLayouts.removeValue(forKey: path)
            virtualFillLastScrollOffsets.removeValue(forKey: path)
            scrollStore.removeNode(.hash("scroll:" + path))
            wheelCurvesX.removeValue(forKey: path)
            wheelCurvesY.removeValue(forKey: path)
            scrollGlidingPaths.remove(path)
            scrollOffsetAims.removeValue(forKey: path)
            scrollCommands.bottomGlides.remove(path)
            scrollCommands.pendingSources.removeValue(forKey: path)
            if retainedScrollDeferred == path { retainedScrollDeferred = nil }
            sync2921.scrollSources.removeValue(forKey: path)
            directScrolledPaths.remove(path)
            scrollMovedByHand.remove(path)
            pendingScrollJumpPaths.remove(path)
            frameMovedScrollPaths.remove(path)
            scrollWatchBindings.removeValue(forKey: path)
            lastScrollOffsetReports.removeValue(forKey: path)
            lastScrollObserverOffsets.removeValue(forKey: path)
            scrollSnaps.removeValue(forKey: path)
            if snapPhases[path] != nil { concealSnapPhase(viewport: path) }
            if scrollNudges[path] != nil || scrollHands[path] != nil {
                cancelActiveScrollHolds(forPath: path)
            }
            slice2State.scrollModes.removeValue(forKey: path)
            slice2State.userDirectScrolls.remove(path)
            slice2State.userScrolling.remove(path)
            slice2State.scrollSlacks.removeValue(forKey: path)
            slice2State.scrollHeldByPath.removeValue(forKey: path)
            slice2State.scrollExtraYByPath.removeValue(forKey: path)
            slice2State.growthGrownByScrollPath.removeValue(forKey: path)
            slice2State.scrollWatches.removeValue(forKey: path)
            slice2State.pixelHolds.removeValue(forKey: path)
            slice2State.scrollHorizontalVelocities.removeValue(forKey: path)
            slice2State.touchOverscrollX.removeValue(forKey: path)
            slice2State.touchOverscrollY.removeValue(forKey: path)
            slice2State.unclampedBottomByPath.removeValue(forKey: path)
            slice2State.liveTailWindows.removeValue(forKey: path)
        }
        // A smooth reveal has a persistent owner even after other requests
        // finish. A replacement with the same key must not inherit its target.
        if let glide = scrollRequestsState.activeGlide, detached.contains(glide.viewport) {
            scrollRequestsState.stepStop(viewport: glide.viewport)
        }
    }
}
