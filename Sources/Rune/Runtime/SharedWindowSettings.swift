// crates/rune/src/window/host/shared.rs
import Foundation

/// Host configuration kept on an owned runtime before it acquires its
/// first peer. An AppHandle can request that promotion on a later turn.
struct SharedWindowSettings {
    var vsync = true
    var ambientFps: Float?
    var unfocusedFps: Float?
    var prewarm: PrewarmEffects = .none
    var prewarmShaders: [ShaderSpec] = []
    var wideColorDepth: WideColorDepth = .float16
    var fonts: [Data] = []
    var families: [String] = []
    var familyFeatures: FamilyFeatureMap = [:]

    init() {}

    init<S>(_ app: App<S>) {
        vsync = app.vsyncEnabled
        ambientFps = app.ambientFpsValue
        unfocusedFps = app.unfocusedFpsValue
        prewarm = app.prewarmEffectsValue
        prewarmShaders = app.prewarmShaderSpecs
        wideColorDepth = app.wideColorDepthValue
        fonts = app.fontData
        families = app.fontFamilies
        familyFeatures = app.familyFeatureDefaults
    }

    init<S>(_ spec: AppSpec<S>) {
        ambientFps = spec.ambientFpsValue
        unfocusedFps = spec.unfocusedFpsValue
        wideColorDepth = spec.wideColorDepth
        fonts = spec.fonts
        families = spec.families
        familyFeatures = spec.familyFeatureDefaults
    }

    init<S>(_ window: AppWindowSpec<S>) {
        vsync = window.vsync
        ambientFps = window.ambientFpsValue
        unfocusedFps = window.unfocusedFpsValue
        prewarm = window.prewarmEffects
        prewarmShaders = window.prewarmShaderSpecs
        wideColorDepth = window.wideColorDepth
        fonts = window.appSpec.fonts
        families = window.appSpec.families
        familyFeatures = window.appSpec.familyFeatureDefaults
    }
}

/// A startup spec can be registered before the last change to the primary
/// App. Bind its defaults again when the primary installs the model. Only
/// remember the overrides, so a released spec cannot keep handlers alive.
struct SharedWindowOverrides<State> {
    weak var entry: TypedHostedWindowEntry<State>?
    private let vsync: Bool?
    private let ambient: Float?
    private let unfocused: Float?
    private let srgbBlend: Bool?
    private let loss: GpuLossPolicy?
    private let shaders: [ShaderSpec]?

    init(_ entry: TypedHostedWindowEntry<State>, _ spec: SharedWindowSpec<State>) {
        self.entry = entry
        vsync = spec.vsync
        ambient = spec.ambientFps
        unfocused = spec.unfocusedFps
        srgbBlend = spec.srgbBlend
        loss = spec.gpuLossPolicy
        shaders = spec.prewarmShaderSpecs
    }

    func apply(_ defaults: SharedWindowDefaults) {
        entry?.applySharedDefaults { window in
            let host = defaults.settings
            window.vsync = vsync ?? host.vsync
            // An explicit invalid rate clears the cap. Resolve the override
            // before conversion to a period, independently on each channel.
            window.ambientFpsValue = ambient ?? host.ambientFps
            window.unfocusedFpsValue = unfocused ?? host.unfocusedFps
            window.prewarmEffects = host.prewarm
            window.prewarmShaderSpecs = shaders ?? host.prewarmShaders
            window.appSpec.fonts = host.fonts
            window.appSpec.families = host.families
            window.appSpec.familyFeatureDefaults = host.familyFeatures
            window.appSpec.srgbBlend = srgbBlend ?? defaults.srgbBlend
            window.gpuLossPolicy = loss ?? defaults.gpuLossPolicy
            window.appSpec.gpuLossPolicy = window.gpuLossPolicy
            window.maxNativeMaterials = defaults.maxNativeMaterials
            window.appSpec.maxNativeMaterials = defaults.maxNativeMaterials
            window.textDisplayPolicy = defaults.textDisplayPolicy
        }
    }
}

extension Runtime {
    /// Configure properties the native host and headless runner both use.
    /// The platform-specific defaults for unspecified options stay intact.
    func setSharedWindowSettings(_ app: App<State>) {
        sharedWindowSettings = SharedWindowSettings(app)
        seedSystemChrome(app.systemChromeValue)
        configureFamilyFeatures(app.familyFeatureDefaults)
        appStats = app.devStatsSummary
        setTestIdAttribute(app.testIdAttributeName)
        setWheelGlide(app.wheelGlideEnabled)
        setWheelCurve(app.wheelCurveSetting)
        setRevealFps(app.revealFpsValue ?? 0)
        setWheelLine(app.wheelLinePoints)
        if let momentum = app.trackpadMomentumEnabled { setTrackpadMomentum(momentum) }
        if let emoji = app.emojiFamilyName { setEmojiFamily(emoji) }
        if !app.scriptFallbackMap.isEmpty {
            if textSystem.isIsolated {
                _ = textSystem.setScriptFallbackMap(app.scriptFallbackMap)
            } else {
                _ = ScriptFontsRegistry.choose(app.scriptFallbackMap)
                _ = textSystem.followScriptFonts()
            }
        }
        for batch in app.lazyPUAFontBatches { registerLazyPUAFonts(batch) }
        if let sans = app.fontFamilies.first {
            setFontFamilies(sans, app.fontFamilies.dropFirst().first ?? fontFamilies.mono)
        }
    }
}
