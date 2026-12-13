import RuneMotion

/// Remove pinch magnification before deriving a keyboard inset. While zoomed
/// the visible height is meaningful, but offsetTop is pan, not keyboard motion.
struct WebVisualViewport: Equatable {
    let top, bottom, layoutHeight: Float
    let zoomed: Bool

    init?(_ values: [Float]?) {
        guard let band = WebMath.parseVisualViewport(values) else { return nil }
        let scale = values.flatMap { $0.count > 3 ? $0[3] : nil } ?? 1
        guard scale.isFinite, scale > 0 else { return nil }
        layoutHeight = band.layoutHeight
        zoomed = scale > 1.01
        if zoomed {
            let height = (band.bottom - band.top) * scale
            guard height.isFinite, height < layoutHeight - 1 else { return nil }
            top = 0
            bottom = height
        } else {
            top = band.top
            bottom = min(layoutHeight, band.bottom)
            guard bottom > top else { return nil }
        }
    }

    var band: (top: Float, bottom: Float, layoutHeight: Float) { (top, bottom, layoutHeight) }
}

/// Unzoomed CSS viewport measurements from a full-window canvas.
struct WebViewportSample {
    var layout: Vec2
    var largeHeight: Float
    var visual: (top: Float, bottom: Float, layoutHeight: Float)?
    var embedded: Bool
    var hoverNone: Bool
    var textFocused: Bool
}

struct WebViewportResolution: Equatable {
    var visualViewportY: ClosedRange<Float>?
    var keyboardInset: Float = 0
    var unoccluded: Vec2?
    var keyboardResizes = false
}

/// Distinguishes resize-on-keyboard browsers from visual overlays and changes to browser chrome.
enum WebViewportKeyboard: Equatable {
    case unset
    case baseline(Vec2)
    case opening(Vec2, lastHeight: Float)
    // An unfocused resize inferred from 100lvh is provisional until the
    // browser updates that probe or a text editor acquires focus.
    case resized(Vec2, lastHeight: Float, inferred: Bool)

    var isResized: Bool {
        if case .resized = self { return true }
        return false
    }

    var lastHeight: Float? {
        switch self {
        case .unset: nil
        case .baseline(let size): size.y
        case .opening(_, let height), .resized(_, let height, _): height
        }
    }

    private static let epsilon: Float = 1
    private static let closeThreshold: Float = 80

    mutating func step(_ sample: WebViewportSample) -> WebViewportResolution {
        let visual = sample.visual.flatMap { v in
            v.top.isFinite && v.bottom.isFinite && v.layoutHeight.isFinite &&
                v.layoutHeight > 0 && v.bottom > v.top ? v : nil
        }
        let width = sample.layout.x
        let height = visual?.layoutHeight ?? sample.layout.y
        var next = WebViewportResolution()
        guard !sample.embedded, width.isFinite, height.isFinite, width > 0, height > 0 else {
            self = .unset
            return next
        }

        let eps = Self.epsilon
        let size = Vec2(width, height)
        if let visual {
            let top = max(0, min(height, visual.top))
            let bottom = max(top, min(height, visual.bottom))
            let inset = height - bottom
            if top > eps || inset > eps { next.visualViewportY = top...bottom }
            if inset > eps { next.keyboardInset = inset }
        }
        guard sample.hoverNone, next.keyboardInset <= eps else {
            self = .baseline(size)
            return next
        }
        switch self {
        case .unset:
            self = .baseline(size)
        case .baseline(let base), .opening(let base, _):
            if abs(width - base.x) > eps || height >= base.y - eps {
                self = .baseline(size)
                break
            }
            let shrink = base.y - height
            let stable = sample.largeHeight.isFinite && sample.largeHeight >= base.y - eps
            if sample.textFocused ? shrink >= 100 : (stable && shrink >= 150) {
                self = .resized(base, lastHeight: height, inferred: !sample.textFocused)
                next.unoccluded = Vec2(width, base.y)
                next.keyboardResizes = true
            } else {
                self = sample.textFocused ? .opening(base, lastHeight: height) : .baseline(size)
            }
        case .resized(let base, _, let inferred):
            let largeShrank = sample.largeHeight.isFinite && sample.largeHeight > 0 &&
                sample.largeHeight < base.y - eps
            if inferred && !sample.textFocused && largeShrank {
                self = .baseline(size)
            } else if !onSurfaceResize(size) {
                self = .resized(base, lastHeight: height, inferred: inferred && !sample.textFocused)
                next.unoccluded = Vec2(width, base.y)
                next.keyboardResizes = true
            }
        }
        return next
    }

    func followCaret(after previous: Self, sample: WebViewportSample, inset: Float, previousInset: Float) -> Bool {
        guard sample.textFocused, !sample.embedded, sample.hoverNone else { return false }
        if inset > previousInset + Self.epsilon || (isResized && !previous.isResized) { return true }
        guard let before = previous.lastHeight, let after = lastHeight, after < before - Self.epsilon else {
            return false
        }
        switch self {
        case .opening, .resized(_, _, inferred: false): return true
        default: return false
        }
    }

    func followCaretOnResize(from before: Float, to after: Float, embedded: Bool,
                             hoverNone: Bool, textFocused: Bool) -> Bool {
        isResized && !embedded && hoverNone && textFocused && before.isFinite && after.isFinite &&
            after > 0 && (after < before - Self.epsilon || before <= Self.epsilon)
    }

    mutating func onSurfaceResize(_ size: Vec2) -> Bool {
        guard size.x.isFinite, size.y.isFinite, size.x > 0, size.y > 0 else { return false }
        switch self {
        case .opening(let base, _):
            if abs(size.x - base.x) > Self.epsilon || size.y >= base.y - Self.epsilon {
                self = .baseline(size)
            }
            return false
        case .resized(let base, _, _):
            guard abs(size.x - base.x) > Self.epsilon || size.y >= base.y - Self.closeThreshold else { return false }
            self = .baseline(size)
            return true
        default:
            return false
        }
    }

    mutating func resetForHover() -> Bool {
        let wasResized = isResized
        switch self {
        case .opening, .resized: self = .unset
        default: break
        }
        return wasResized
    }
}

extension Runtime {
    @discardableResult
    func syncWebViewport(_ next: WebViewportResolution) -> Bool {
        // Caret follow is gated by the focused mobile host. Falling insets
        // during keyboard dismissal must not pull the selection back on screen.
        let insetChanged = keyboardInset() != next.keyboardInset && cxSettings.keyboard.setImmediate(next.keyboardInset)
        if insetChanged { keyboardMetricsChanged() }
        let before = cxSettings.viewportState
        let visualMoved = visualViewportY != next.visualViewportY
        visualViewportY = next.visualViewportY
        cxSettings.viewportState.setUnoccluded(next.unoccluded)
        cxSettings.viewportState.keyboardResizes = next.keyboardResizes
        let readChanged = windowReadAxes == .both && (visualMoved || cxSettings.viewportState != before)
        if readChanged && !insetChanged { markNeedsCommit() }
        let relayout = visualMoved && !readChanged && requestAnchorRelayout()
        return readChanged || insetChanged || relayout
    }

    func clearWebResizedViewport() {
        setUnoccludedViewportSize(nil)
        setKeyboardResizesViewport(false)
    }
}
