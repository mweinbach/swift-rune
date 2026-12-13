import RuneMotion

/// View points for one build. A nested stage gets its own window-sized defaults.
internal struct ViewportMetrics: Equatable, Sendable {
    var visible: SIMD4<Float>
    var unoccluded: Vec2
    var keyboardResizes: Bool

    init(windowSize size: Vec2) {
        unoccluded = cleanSize(size)
        visible = [0, 0, unoccluded.x, unoccluded.y]
        keyboardResizes = false
    }
}

private func dimension(_ value: Float) -> Float {
    value.isFinite && value > 0 ? value : 0
}

private func cleanSize(_ size: Vec2) -> Vec2 {
    Vec2(dimension(size.x), dimension(size.y))
}

/// Host values are in unzoomed window points. Keep absence distinct from an explicit empty rect.
internal struct HostViewportState: Equatable, Sendable {
    private var origin = Vec2.zero
    private var size = Vec2.zero
    private var ideal = Vec2.zero
    private var hasVisible = false
    private var hasUnoccluded = false
    var keyboardResizes = false

    mutating func setVisible(_ rect: SIMD4<Float>?) {
        hasVisible = rect != nil
        let r = rect ?? .zero
        origin = cleanSize(Vec2(r.x, r.y))
        size = cleanSize(Vec2(r.z, r.w))
    }

    mutating func setUnoccluded(_ next: Vec2?) {
        hasUnoccluded = next != nil
        ideal = cleanSize(next ?? .zero)
    }

    func resolve(windowSize: Vec2, zoom: Float, keyboardInset: Float,
                 visualViewportY band: ClosedRange<Float>?) -> ViewportMetrics {
        var result = ViewportMetrics(windowSize: windowSize)
        let k = zoom.isFinite && zoom > 1e-3 ? zoom : 1
        let w = result.unoccluded.x, h = result.unoccluded.y
        if hasVisible {
            let x = min(origin.x / k, w), y = min(origin.y / k, h)
            result.visible = [x, y, min(size.x / k, w - x), min(size.y / k, h - y)]
        } else if let band, band.lowerBound.isFinite, band.upperBound.isFinite,
                  band.upperBound > band.lowerBound {
            let top = min(dimension(band.lowerBound) / k, h)
            let bottom = min(dimension(band.upperBound) / k, h)
            result.visible = [0, top, w, dimension(bottom - top)]
        } else if keyboardInset.isFinite, keyboardInset > 0 {
            result.visible.w = dimension(h - keyboardInset / k)
        }
        if hasUnoccluded {
            result.unoccluded = Vec2(ideal.x / k, ideal.y / k)
        }
        result.keyboardResizes = keyboardResizes
        return result
    }
}

extension Cx {
    private var viewportMetrics: ViewportMetrics {
        layoutCollector.windowSizeRead = true
        return envState.viewportMetrics ?? ViewportMetrics(windowSize: envState.windowSize ?? viewport)
    }

    /// The unobscured rectangle in view points as `[x, y, width, height]`, including visual viewport pan.
    public func visibleViewport() -> SIMD4<Float> {
        envState.keyboardRead?.record()
        let rect = viewportMetrics.visible
        MemoScope.recordLayoutRead(.visibleViewport(rect))
        return rect
    }

    /// The layout size before a software keyboard covered or resized the content.
    public func unoccludedViewportSize() -> (Float, Float) {
        let size = viewportMetrics.unoccluded
        MemoScope.recordLayoutRead(.unoccludedViewportSize(size))
        return (size.x, size.y)
    }

    /// True when the keyboard has already reduced the layout height. The keyboard inset stays zero in this mode.
    public func keyboardResizesViewport() -> Bool {
        let resizes = viewportMetrics.keyboardResizes
        MemoScope.recordLayoutRead(.keyboardResizesViewport(resizes))
        return resizes
    }
}

extension Runtime {
    internal func cxViewportMetrics() -> ViewportMetrics {
        cxSettings.viewportState.resolve(windowSize: cxWindowSize(), zoom: zoom(),
                                         keyboardInset: keyboardInset(), visualViewportY: visualViewportY)
    }

    private func updateViewport(_ update: (inout HostViewportState) -> Void) {
        let previous = cxSettings.viewportState
        update(&cxSettings.viewportState)
        if cxSettings.viewportState != previous && windowReadAxes == .both { markNeedsCommit() }
    }

    /// Overrides the visible window rect in unzoomed points. Pass `nil` to derive it from the visual viewport or keyboard.
    public func setVisibleViewport(_ rect: SIMD4<Float>?) {
        let previous = cxSettings.viewportState
        updateViewport { $0.setVisible(rect) }
        guard cxSettings.viewportState != previous else { return }
        if windowReadAxes == .both || requestAnchorRelayout() {
            cxSettings.keyboardRead.geometryPending = true
        }
    }

    /// Overrides the pre-keyboard layout size in unzoomed points. Pass `nil` to use the current window.
    public func setUnoccludedViewportSize(_ size: Vec2?) {
        updateViewport { $0.setUnoccluded(size) }
    }

    /// Reports whether the host reduces the layout viewport for an on-screen keyboard.
    public func setKeyboardResizesViewport(_ resizes: Bool) {
        updateViewport { $0.keyboardResizes = resizes }
    }
}
