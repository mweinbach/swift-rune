import Foundation

// MARK: - Hot setup re-run (`fde24b224`: `RuntimeHooks::setup`, `frame.rs` hot branch)

extension Runtime {
    /// The app's `setup` as the runtime keeps it for live edits (`RuntimeHooks::setup`): set from
    /// `AppSpec.setup` when the runtime starts. Upstream keeps it only under `rune/hot`; Swift's
    /// hot swaps are host-driven (`Runtime.hotSwap`), so it is kept whenever setup exists.
    public var hotSetupHook: ((Waker) -> Void)? {
        get { hotSetup }
        set { hotSetup = newValue }
    }

    /// Bind setup to this particular window. The window owns the hot-edit
    /// closure, so the closure must not keep the window alive.
    internal func runInitialSetup(
        _ stateSetup: ((inout State, Waker) -> Void)?, then setup: ((Waker) -> Void)?, waker: Waker
    ) {
        if let stateSetup {
            hotSetup = { [weak self] wake in
                guard let self else { return }
                stateSetup(&self.state, wake)
                setup?(wake)
            }
        } else {
            hotSetup = setup
        }
        if let hotSetup {
            enterWindowTurn()
            defer { leaveWindowTurn() }
            TextMeasure.withLentSystem(textSystem) { hotSetup(waker) }
        }
    }

    /// Whether a hot swap re-runs `setup` (`AppDriver::has_hot_setup`).
    public var hasHotSetup: Bool { hotSetup != nil }

    /// Re-runs `setup` with the runtime's waker after a live edit, before the patched view
    /// recommits, so theme, font and state setup edits take effect without a restart
    /// (`frame.rs`: `if self.frame.hot_changed() { if app.has_hot_setup() { ... } }`).
    ///
    /// The window's `TextSystem` is lent for the call, so setup measures with the window's
    /// fonts, and a font-family choice setup makes is followed at once (`follow_font_families`).
    /// `sceneHover` / `sceneFocus` recorded by setup apply after the commit, like a scene's.
    ///
    /// Upstream runs the patched setup through the patch table and falls back to the startup
    /// setup if the patched body panics (`patched_or_original!`). Swift has no unwinding: a trap
    /// in a swapped setup ends the process; hosts that can fail should validate before swapping.
    internal func rerunHotSetup(at now: Double) {
        guard let setup = hotSetup else { return }
        enterWindowTurn()
        defer { leaveWindowTurn() }
        let waker = self.waker
        runHotSetupBody { TextMeasure.withLentSystem(textSystem) { setup(waker) } }
        if textSystem.followWindowFontFamilies() {
            invalidateFontFamilyLayout(at: now)
        }
    }

    /// Runs a setup body, collecting the scene hover/focus it records (`with_scene_setup` +
    /// `merge_scene_setup`).
    private func runHotSetupBody(_ body: () -> Void) {
        let ((), setup) = withSceneSetup(body)
        mergeSceneSetup(setup)
    }
}
