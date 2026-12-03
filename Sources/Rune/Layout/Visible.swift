import Foundation

/// Visibility / IntersectionObserver parity helpers (`crates/rune/src/runtime/visible.rs`).
enum VisibleGeometry {
    /// Whether `rect` (`[x, y, w, h]`) counts as on screen in a window `view` points big:
    /// half of what the window could show of it shows (all of it if it fits, or a window's
    /// height or width of it if it is taller or wider than the window) (upstream 0f5aea78a).
    static func onScreen(_ rect: [Float], view: (Float, Float)) -> Bool {
        guard rect.count == 4 else { return false }
        let w = min(rect[0] + rect[2], view.0) - max(rect[0], 0)
        let h = min(rect[1] + rect[3], view.1) - max(rect[1], 0)
        if w <= 0 || h <= 0 { return false }
        let need = 0.5 * min(rect[2], view.0) * min(rect[3], view.1)
        return w * h >= need
    }
}

extension El {
    /// Called with `true` when this element comes on screen and `false` when it leaves, as a
    /// web page's `IntersectionObserver` reports: on screen is half of it showing in the window
    /// (or, for an element taller or wider than the window, half of what the window could show
    /// of it). Starts off screen, so the first report is the first time it shows.
    public func onVisible(_ handler: @escaping (inout State, Bool, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onVisible = handler
        return copy
    }
}
