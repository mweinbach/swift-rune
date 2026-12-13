import Foundation
import RuneMotion

// MARK: - Cx.windowSize (`runtime/cx/window.rs`, `61151c174`)

extension Cx {
    /// The window's content size in view points `(width, height)` that this commit lays out into
    /// (the headless viewport in headless runs, the stage size in an open playground, or the
    /// browser layout viewport in page mode, divided by `Cx.zoom`) (`Cx::window_size`).
    ///
    /// Available on the very first pass, so width-dependent layouts (such as collapsing side
    /// panes when narrow) render correctly on pass 1 without an `El.onLayout` round trip or
    /// headless `--settle`. Views and `memo` closures that read this rebuild automatically when
    /// the window resizes, while views and memos that do not keep fast resize relayout and cache
    /// reuse.
    ///
    /// ```swift
    /// let rt = Runtime(state: (), viewport: Vec2(800, 870)) { _, cx in
    ///     let (w, _) = cx.windowSize()
    ///     return col().child(el().key(w < 600 ? "narrow" : "wide").w(100).h(20))
    /// }
    /// ```
    public func windowSize() -> (Float, Float) {
        let size = envState.windowSize ?? untrackedViewport
        layoutCollector.windowSizeRead = true
        MemoScope.recordLayoutRead(.windowSize(width: size.x, height: size.y))
        return (size.x, size.y)
    }

    /// A nested stage's window size, as the stage lays it out (`Cx::set_window_size`).
    internal mutating func setWindowSize(_ size: Vec2) {
        envState.windowSize = size
        envState.viewportMetrics = ViewportMetrics(windowSize: size)
    }
}

extension ResizeCachedViewBuild {
    /// Records the `Cx.windowSize` the build was made at (`Reuse::built`'s `window_size`) and
    /// whether the view read it (`CommitState::set_window_size_read`).
    func noteWindowSize(_ size: Vec2, read: Bool) {
        windowSize = size
        windowSizeRead = read
    }
}

extension Runtime {
    /// The window's content size in view points for `Cx.windowSize` (`RuntimeCore::cx_window_size`):
    /// the viewport, except in page mode where the viewport's height is the overscan band and the
    /// layout viewport's height is `page.view / zoom`.
    internal func cxWindowSize() -> Vec2 {
        if let page = documentPage, page.view > 0 {
            return Vec2(viewport.x, page.view / max(cxSettings.zoomState.k, 1e-4))
        }
        return viewport
    }

    /// Whether the last build read `Cx.windowSize` and it has changed since (`commit_kind`'s
    /// `window_size_read && window_size != cx_window_size()`): such a commit runs the view.
    internal func windowSizeMovedSinceBuild(_ cached: ResizeCachedViewBuild<State>) -> Bool {
        cached.windowSizeRead && cached.windowSize != cxWindowSize()
    }

    /// Whether the last committed view (or a memo it reused) read `Cx.windowSize`
    /// (`CommitState::window_size_read`).
    public var windowSizeRead: Bool { cachedResizeBuild?.windowSizeRead ?? lastViewWindowSizeRead }

    /// Page-mode hook (`runtime/web/page.rs::set_band`): a layout-viewport height change commits
    /// when the view reads `Cx.windowSize`, so it rebuilds at the new height. A band-only change
    /// leaves it alone.
    internal func noteDocumentPageView(from old: Float, to new: Float) {
        guard old != new, windowSizeRead else { return }
        needsCommit = true
        commitWhyPending |= CommitWhy.relayout
    }
}
