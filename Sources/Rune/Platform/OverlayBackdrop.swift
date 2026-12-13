/// One platform settings update. Nil components are left unchanged.
struct OverlayAppearance: Sendable, Equatable {
    var dark: Bool?
    var bars: SystemScrollBars?
    var accent: SystemAccent?
    var highContrast: Bool?
    var preferences: SystemPreferences?
    var reducedTransparency: Bool?
    var textScale: Float?
    var forceReducedMotion = false

    /// Read all settings together so a hidden panel cannot miss a change
    /// that only affected text size, contrast or transparency.
    static func current(dark: Bool? = nil, forceReducedMotion: Bool = false) -> Self {
        let prefs = SystemPreferences.current()
        return Self(dark: dark ?? prefs.darkMode, bars: .current(), accent: prefs.accent,
                    highContrast: SystemPreferences.increasedContrast(), preferences: prefs,
                    reducedTransparency: SystemPreferences.reducedTransparency(),
                    textScale: SystemTextScale.current(), forceReducedMotion: forceReducedMotion)
    }
}

// Whole-surface backdrops for transparent overlay hosts. Losing material
// support must keep the surrounding overlay transparent.
#if os(Linux) || os(Windows)
extension Runtime {
    func syncOverlayBackdrop(window: OpaquePointer, requested: WindowBackdrop, viewport: Vec2) {
        #if os(Linux)
        let wayland = windowEffects.wayland
        guard wayland.observeOverlay(window, requested: requested, viewport: viewport) else { return }
        let previous = wayland.materialsEnabled
        let applied = wayland.synchronize(transparent: true, overlay: true)
        setSupportedWindowBackdrops(wayland.supported)
        setWindowBackdrop(applied.active)
        if previous != applied.materialBlurEnabled || applied.needsCommit { markNeedsCommit() }
        #elseif os(Windows)
        let dwm = windowEffects.windowsBackdrop
        dwm.frame.isOverlay = true
        let changed = dwm.observe(window, cpu: rendererKind() == .cpu, dark: systemDark)
        guard changed || requested != windowEffects.requestedBackdrop else { return }
        windowEffects.requestedBackdrop = requested
        let applied = dwm.synchronize(window, requested: requested, transparent: true)
        setSupportedWindowBackdrops(dwm.supported(transparent: true))
        setWindowBackdrop(applied.active)
        #endif
    }

    #if os(Linux)
    func releaseOverlayBackdrop() {
        let wayland = windowEffects.wayland
        if wayland.materialsEnabled { markNeedsCommit() }
        wayland.close()
        setSupportedWindowBackdrops([])
        setWindowBackdrop(.none)
    }
    #endif
}
#endif
