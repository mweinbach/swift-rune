// crates/rune/src/runtime/{cx/window,system_settings}.rs

extension Cx {
    /// Whether this window currently has an operating-system menubar. On Linux
    /// this requires a live D-Bus export, a window address and a global menu host.
    public func hasNativeMenubar() -> Bool { envState.hasNativeMenubar }

    /// Settled rendering capability of this window. Pending and unclassified
    /// renderers have no tier, even when a CPU preview is already on screen.
    public func renderTier() -> RenderTier? { envState.renderTier }
}

extension Runtime {
    /// Fixed-scale translation can reuse atlas glyphs on low fill-rate
    /// devices. Actual scale changes may still use outlines.
    public func setOutlineGliding(_ enabled: Bool) {
        if textSystem.setOutlineGliding(enabled) { markNeedsCommit() }
    }

    public func outlineGliding() -> Bool { textSystem.outlineGliding }

    public func setHasNativeMenubar(_ value: Bool) {
        guard value != cxSettings.hasNativeMenubar else { return }
        cxSettings.hasNativeMenubar = value
        markNeedsCommit()
    }

    public func hasNativeMenubar() -> Bool { cxSettings.hasNativeMenubar }

    public func renderTier() -> RenderTier? { cxSettings.renderTier }

    /// Changing tier invalidates the view and memoized subtrees exactly once.
    /// The renderer currently serving frames remains independently selectable.
    @discardableResult
    public func setRenderTier(_ tier: RenderTier?) -> Bool {
        guard tier != cxSettings.renderTier else { return false }
        cxSettings.renderTier = tier
        markNeedsCommit()
        return true
    }
}
