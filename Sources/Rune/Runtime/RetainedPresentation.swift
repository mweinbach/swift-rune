import Foundation
import RuneMotion

extension El {
    /// Independently sample the translation, opacity and scroll of this
    /// subtree. Unsupported descendants fall back to normal paint in place.
    public func retainedLayer(_ spec: RetainedLayerSpec) -> Self {
        var copy = self
        copy.ensureCold().retainedLayerSpec = spec
        return copy
    }
}

extension Runtime {
    internal func clearRetainedPaint() {
        idlePaint.invalidate()
        retainedFrameReady = false
        retainedFrame = nil
        retainedPaint = nil
        retainedOverlayHits.removeAll(keepingCapacity: false)
    }

    internal var hasActiveRetainedLayers: Bool { presentBridge?.hasActiveLayers == true }
    internal var hasBusyRetainedLayers: Bool { presentBridge?.hasBusyLayers == true || wheelEasePoseActive }
    internal var hasManualRetainedLayers: Bool { presentBridge?.isManualActive == true }
    internal var presentViewport: PresentRect { PresentRect(0, 0, viewport.x, viewport.y) }

    internal var presentClockS: Double {
        guard wallStart != nil, let bridge = presentBridge else { return currentTime }
        return bridge.wallNowS
    }

    internal var presentEventTimeS: Double {
        guard wallStart != nil, let bridge = presentBridge else { return currentTime }
        return bridge.secsForInstant(InputTime.current())
    }

    internal func ensurePresentBridge(_ preferThreaded: Bool = false) -> PresentBridge {
        if let presentBridge { return presentBridge }
        let bridge = PresentBridge(viewport: presentViewport, dpiScale: pixelScale, virtualClock: wallStart == nil,
                                   preferThreaded: preferThreaded, epoch: wallStart ?? ProcessInfo.processInfo.systemUptime)
        bridge.attachHostWaker(waker)
        presentBridge = bridge
        return bridge
    }

    internal func hasNonVisibleRowsObserver(_ el: borrowing El<State>, viewportRoot: Bool = false,
                                           orthogonalScroll: Bool = false) -> Bool {
        // These two Swift observers live in extras, including on elements
        // with no boxed handlers. A pose-only move would skip both callbacks.
        if (!orthogonalScroll && el.scrollSnapReport != nil) || el.runtimeExtra(ShellElExtrasKey.revealCaret) != nil { return true }
        guard let h = el._cold?.handlersBox?.value else { return false }
        // The ordinary overlap certificate has no information about occlusion
        // or full containment. Only the legacy observer can reuse it.
        if h.onFullyVisibleRows != nil || h.onVisibleRowsDetail != nil { return true }
        if h.drawnRectUpdate != nil && h.drawnRectSink?.hasActiveSubscribers != false { return true }
        if h.onIntersection != nil || h.onVisible != nil || h.onDrawnLayout != nil { return true }
        if orthogonalScroll { return h.onVisibleRows != nil }
        if h.onScrollOffset != nil || h.onScroll != nil { return true }
        if viewportRoot { return h.onVisibleRows != nil }
        return h.atBottomReport != nil || h.farFromBottomReport != nil || h.nearTopReport != nil
    }

    internal func coverageAllowsRefillArm(_ coverage: PaintedCoverage, instanceCount: Int) -> Bool {
        instanceCount > 0 && instanceCount <= POSE_MAX_RETAINED_INSTANCES &&
            coverage.enclosingLayerDepth == 0 && !coverage.hasInnerLayersOrEffects &&
            coverage.clipProvenance == .provenFixedRect
    }
}
