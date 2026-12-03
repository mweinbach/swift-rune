import Foundation

// Upstream `RuntimeCore::a11y_scroll_active` (crates/rune/src/runtime/layout_read.rs), read by the
// iOS / Android accessibility adapters (f64ce275d) to hold off tree pushes while content scrolls.
extension Runtime {
    /// Whether any scroll is in motion for accessibility scheduling: a touch-scroll drag or coast,
    /// an animating scroll offset (coast / glide / programmatic scroll), an active wheel glide, or a
    /// selection edge-autoscroll. Unlike the one-step `hand.scrolling` latch this does not stay true
    /// after a scroll finishes and no later frame steps it.
    public var a11yScrollActive: Bool {
        isTouchScrollActive
            || scrollStore.isAnimating
            || hasActiveWheelGlides
            || hasActiveSelectableEdgeScroll
    }
}
