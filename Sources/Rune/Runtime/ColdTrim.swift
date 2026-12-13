// Post-frame reclamation for Tx.requestColdTrim. The host waits for
// presentation or a no-draw turn without a pending commit.
protocol WindowColdTrimTarget: AnyObject {
    func finishWindowColdTrim(framed: Bool, releaseSurfaces: () -> Void)
}

extension Runtime: WindowColdTrimTarget {
    /// A producer may close a view without requesting a redraw. In that
    /// case wait for any pending edits to commit before flushing memos.
    internal func finishWindowColdTrim(framed: Bool, releaseSurfaces: () -> Void) {
        guard companions.coldTrim, framed || (!hasPendingCommit && !hasPendingInput),
              applyPendingColdTrim() else { return }
        releaseSurfaces()
        scheduleHeapTrimIfRequested()
    }

    /// Swift's embedded hosts own presentation outside the desktop window loop.
    /// Honor the same one-shot request there only after a successful submission.
    /// A retry or a mutation queued while drawing still needs its closing frame.
    internal func finishEmbeddedColdTrim(releaseSurfaces: () -> Void = {}) {
        guard companions.coldTrim, !hasPendingCommit, !hasPendingInput else { return }
        finishWindowColdTrim(framed: true, releaseSurfaces: releaseSurfaces)
    }

    #if canImport(CRuneGL) && (os(Linux) || os(Windows) || os(Android))
    internal func trimEmbeddedSpareLayers(_ renderer: PortableGLRenderer) {
        renderer.trimSpareToWarm()
        publishGpuSnapshots(renderer.gpuResourceUsage(windowID: runtimeId))
    }
    #endif

    #if canImport(Metal) && canImport(QuartzCore)
    internal func trimEmbeddedSpareLayers(_ renderer: MetalRenderer) {
        renderer.trimSpareToWarm()
        publishGpuSnapshots(renderer.gpuResourceUsage(windowID: runtimeId))
    }
    #endif

    internal func takeColdTrim() -> Bool { companions.takeColdTrim() }

    /// Only a placement-changing trim invalidates the painted frame.
    /// Ordinary quiet sweeps continue to leave the mounted view untouched.
    internal func invalidateReclaimedGlyphPaint() {
        cyclePaint.bumpPaint()
        paintCommands = nil
        idlePaint.invalidate()
        versionedShapeState?.output = nil
        uploadPrefixTracker.invalidate()
        clearRetainedPaint()
        dirtyCommit(at: currentTime, external: false)
    }

    internal func trimAfterViewClose() {
        trimActiveCaches(afterViewClose: true)
    }

    @discardableResult
    internal func applyPendingColdTrim() -> Bool {
        // Consume first. If a callback requests another trim it belongs to
        // the following turn, and a reentrant poll has nothing to consume.
        guard takeColdTrim() else { return false }
        trimAfterViewClose()
        return true
    }
}
